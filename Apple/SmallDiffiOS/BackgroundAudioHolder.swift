import AVFoundation
import Foundation
import SmallDiffCore

// MARK: - Thread-Safe In-Memory PCM16 Stream Accumulator

/// In-memory 16 kHz mono PCM16 chunker (`100 ms = 1,600 samples` per emitted packet).
/// Audio stays strictly in RAM and is never persisted to disk.
final class PCM16StreamAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var streamBuffer: [Int16] = []
    private var totalSampleCount: Int = 0
    private let maxSamples: Int
    private let chunkSampleCount: Int = 1_600 // 100 ms @ 16 kHz

    init(maxDurationSeconds: Int = 60, sampleRate: Int = VoiceAudioFormat.sampleRate) {
        self.maxSamples = max(1, maxDurationSeconds) * sampleRate
        self.streamBuffer.reserveCapacity(chunkSampleCount * 2)
    }

    func append(_ pointer: UnsafePointer<Int16>, count: Int) -> (rms: Float, streamChunk: Data?) {
        guard count > 0 else { return (0, nil) }
        let chunk = Array(UnsafeBufferPointer(start: pointer, count: count))
        let rms = VoiceAudioGate.normalizedRMS(samples: chunk)

        var readyStreamData: Data?
        lock.lock()
        let remaining = maxSamples - totalSampleCount
        if remaining > 0 {
            let takeCount = min(remaining, chunk.count)
            totalSampleCount += takeCount
            streamBuffer.append(contentsOf: chunk.prefix(takeCount))
            if streamBuffer.count >= chunkSampleCount {
                readyStreamData = VoicePCM16Codec.encodeLittleEndian(streamBuffer)
                streamBuffer.removeAll(keepingCapacity: true)
            }
        }
        lock.unlock()
        return (rms, readyStreamData)
    }

    func drainRemaining() -> (chunk: Data?, totalSamples: Int) {
        lock.lock()
        let leftover = streamBuffer
        let samples = totalSampleCount
        streamBuffer.removeAll(keepingCapacity: false)
        totalSampleCount = 0
        lock.unlock()
        let data = leftover.isEmpty ? nil : VoicePCM16Codec.encodeLittleEndian(leftover)
        return (data, samples)
    }

    func clear() {
        lock.lock()
        streamBuffer.removeAll(keepingCapacity: false)
        totalSampleCount = 0
        lock.unlock()
    }
}

// MARK: - Testable Audio Session & Engine Seams

protocol IOSAudioSessionControlling: AnyObject, Sendable {
    /// Activates `.playAndRecord` with `.mixWithOthers` + `.defaultToSpeaker` + `.allowBluetoothHFP`
    /// (and iOS 26 `.bluetoothHighQualityRecording` when supported) so background keepalive and
    /// live recording never collide with other apps (`OSStatus 560557684`).
    func configureAndActivateForBackgroundHold() throws
    func deactivate()
}

protocol IOSAudioCaptureControlling: AnyObject, Sendable {
    var isRunning: Bool { get }
    func startIdleTap() throws
    func setCapturing(
        _ active: Bool,
        maxDurationSeconds: Int,
        onChunk: (@Sendable (Float, Data?) -> Void)?
    ) -> (leftoverChunk: Data?, totalSamples: Int)
    func stopTapAndEngine()
    func resetEngine()
}

// MARK: - Production iOS 26 Implementations

final class LiveIOSAudioSessionController: IOSAudioSessionControlling, @unchecked Sendable {
    private(set) var lastAppliedOptions: AVAudioSession.CategoryOptions = []

    func configureAndActivateForBackgroundHold() throws {
        let session = AVAudioSession.sharedInstance()
        let baseOptions: AVAudioSession.CategoryOptions = [
            .mixWithOthers,
            .defaultToSpeaker,
            .allowBluetoothHFP
        ]

        // Prefer iOS 26 Bluetooth high-quality recording when supported by the active route;
        // always keep `.mixWithOthers` so background re-activation never throws OSStatus 560557684.
        let highQualityOptions = baseOptions.union(.bluetoothHighQualityRecording)
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: highQualityOptions)
            lastAppliedOptions = highQualityOptions
        } catch {
            try session.setCategory(.playAndRecord, mode: .default, options: baseOptions)
            lastAppliedOptions = baseOptions
        }

        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true, options: [])
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Manages a single `AVAudioEngine` with `format: nil` tap installation and dynamic `AVAudioConverter`
/// rebuilding so Bluetooth route switches (AirPods / CarPlay / Speaker) never throw an ObjC NSException.
/// When not actively capturing, the tap exits immediately with zero allocations and near-zero CPU.
final class LiveIOSAudioEngineController: IOSAudioCaptureControlling, @unchecked Sendable {
    private let stateLock = NSLock()
    private var engine = AVAudioEngine()
    private var tapInstalled = false

    private var isCapturing = false
    private var accumulator: PCM16StreamAccumulator?
    private var chunkHandler: (@Sendable (Float, Data?) -> Void)?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?

    private let targetFormat: AVAudioFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(VoiceAudioFormat.sampleRate),
        channels: 1,
        interleaved: true
    )!

    var isRunning: Bool {
        engine.isRunning
    }

    func startIdleTap() throws {
        if engine.isRunning && tapInstalled {
            return
        }

        let inputNode = engine.inputNode
        if tapInstalled {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }

        // Installing with `format: nil` tracks dynamic hardware sample-rate & Bluetooth route changes safely.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.processIncomingAudioBuffer(buffer)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
            throw error
        }
    }

    func setCapturing(
        _ active: Bool,
        maxDurationSeconds: Int,
        onChunk: (@Sendable (Float, Data?) -> Void)?
    ) -> (leftoverChunk: Data?, totalSamples: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }

        if active {
            isCapturing = true
            accumulator = PCM16StreamAccumulator(maxDurationSeconds: maxDurationSeconds)
            chunkHandler = onChunk
            return (nil, 0)
        } else {
            isCapturing = false
            let drained = accumulator?.drainRemaining() ?? (nil, 0)
            accumulator = nil
            chunkHandler = nil
            converter = nil
            converterInputFormat = nil
            return drained
        }
    }

    func stopTapAndEngine() {
        _ = setCapturing(false, maxDurationSeconds: 1, onChunk: nil)
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
    }

    func resetEngine() {
        stopTapAndEngine()
        engine = AVAudioEngine()
    }

    private func processIncomingAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        // Fast idle path: zero allocations and zero resampling while held warm in background.
        let (activeAccumulator, activeHandler, activeConverter): (PCM16StreamAccumulator, @Sendable (Float, Data?) -> Void, AVAudioConverter)? = stateLock.withLock {
            guard isCapturing, let acc = accumulator, let handler = chunkHandler else {
                return nil
            }
            let inputFormat = buffer.format
            guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
                return nil
            }
            if converter == nil || converterInputFormat != inputFormat {
                converter = AVAudioConverter(from: inputFormat, to: targetFormat)
                converterInputFormat = inputFormat
            }
            guard let activeConv = converter else { return nil }
            return (acc, handler, activeConv)
        }

        guard let (acc, handler, conv) = activeAccumulator else { return }

        let ratio = targetFormat.sampleRate / max(1.0, buffer.format.sampleRate)
        let expectedFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 32))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: expectedFrames) else {
            return
        }

        var consumed = false
        var conversionError: NSError?
        let status = conv.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error,
              conversionError == nil,
              outputBuffer.frameLength > 0,
              let int16Ptr = outputBuffer.int16ChannelData?[0] else {
            return
        }

        let (rms, streamChunk) = acc.append(int16Ptr, count: Int(outputBuffer.frameLength))
        let scaled = min(1.0, max(0.0, (rms - 0.003) * 5.2))
        handler(scaled, streamChunk)
    }
}

// MARK: - BackgroundAudioHolder (Shared Serial-Queue Mic Keepalive)

/// Owns iOS background audio keepalive (`UIBackgroundModes = [audio]`) and zero-latency capture
/// on a dedicated serial queue so neither keyboard dictation nor foreground SayKey voice capture
/// ever blocks `@MainActor`, drops opening syllables, or fights over `AVAudioSession`.
final class BackgroundAudioHolder: @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "com.smalldiff.ios.backgroundAudio", qos: .userInitiated)
    private let sessionController: any IOSAudioSessionControlling
    private let captureController: any IOSAudioCaptureControlling
    private let notificationCenter: NotificationCenter
    private var observerTokens: [NSObjectProtocol] = []

    // Guarded strictly by `audioQueue`.
    private var isHeld = false
    private var isCapturing = false
    private var shouldResumeAfterInterruption = false

    private let callbackLock = NSLock()
    private var _onCaptureInterrupted: (@Sendable (String) -> Void)?
    private var _onSessionLost: (@Sendable (String) -> Void)?

    var onCaptureInterrupted: (@Sendable (String) -> Void)? {
        get { callbackLock.withLock { _onCaptureInterrupted } }
        set { callbackLock.withLock { _onCaptureInterrupted = newValue } }
    }

    var onSessionLost: (@Sendable (String) -> Void)? {
        get { callbackLock.withLock { _onSessionLost } }
        set { callbackLock.withLock { _onSessionLost = newValue } }
    }

    init(
        sessionController: any IOSAudioSessionControlling = LiveIOSAudioSessionController(),
        captureController: any IOSAudioCaptureControlling = LiveIOSAudioEngineController(),
        notificationCenter: NotificationCenter = .default,
        observeSystemNotifications: Bool = true
    ) {
        self.sessionController = sessionController
        self.captureController = captureController
        self.notificationCenter = notificationCenter

        if observeSystemNotifications {
            registerObservers()
        }
    }

    deinit {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    var isCurrentlyHeld: Bool {
        audioQueue.sync { isHeld }
    }

    /// Arms `.playAndRecord` + `.mixWithOthers` and starts the zero-CPU idle engine tap.
    func hold() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioQueue.async { [self] in
                do {
                    try sessionController.configureAndActivateForBackgroundHold()
                    try captureController.startIdleTap()
                    isHeld = true
                    shouldResumeAfterInterruption = false
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Starts streaming 16 kHz mono PCM16 chunks immediately (t=0ms if already held).
    func beginCapture(
        maxDurationSeconds: Int = 60,
        onChunk: @escaping @Sendable (Float, Data?) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioQueue.async { [self] in
                do {
                    if !isHeld || !captureController.isRunning {
                        try sessionController.configureAndActivateForBackgroundHold()
                        try captureController.startIdleTap()
                        isHeld = true
                    }
                    _ = captureController.setCapturing(
                        true,
                        maxDurationSeconds: maxDurationSeconds,
                        onChunk: onChunk
                    )
                    isCapturing = true
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Stops active capture and drains any remaining tail PCM16 samples while keeping the background
    /// audio engine warm (if `releaseIfNotHeld` is false) or releasing the microphone completely.
    func endCapture(releaseAfter: Bool = false) async -> (leftoverChunk: Data?, totalSamples: Int) {
        await withCheckedContinuation { continuation in
            audioQueue.async { [self] in
                let drained = captureController.setCapturing(false, maxDurationSeconds: 1, onChunk: nil)
                isCapturing = false
                if releaseAfter {
                    captureController.stopTapAndEngine()
                    sessionController.deactivate()
                    isHeld = false
                    shouldResumeAfterInterruption = false
                }
                continuation.resume(returning: drained)
            }
        }
    }

    /// Stops engine, removes tap, and deactivates `AVAudioSession` (clears iOS orange mic indicator).
    func release() async {
        await withCheckedContinuation { continuation in
            audioQueue.async { [self] in
                isCapturing = false
                isHeld = false
                shouldResumeAfterInterruption = false
                captureController.stopTapAndEngine()
                sessionController.deactivate()
                continuation.resume()
            }
        }
    }

    // MARK: - System Audio Lifecycle Handlers (Testable Directly)

    func handleInterruption(
        type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions = []
    ) {
        audioQueue.async { [self] in
            switch type {
            case .began:
                let wasCapturing = isCapturing
                if wasCapturing {
                    _ = captureController.setCapturing(false, maxDurationSeconds: 1, onChunk: nil)
                    isCapturing = false
                }
                shouldResumeAfterInterruption = isHeld
                if wasCapturing {
                    onCaptureInterrupted?("Audio interrupted by another app.")
                }

            case .ended:
                guard shouldResumeAfterInterruption, isHeld else { return }
                shouldResumeAfterInterruption = false
                // Re-arm even when some iOS callers omit `.shouldResume` if we were explicitly holding,
                // as long as `.mixWithOthers` succeeds; if iOS refuses, end the session cleanly.
                do {
                    try sessionController.configureAndActivateForBackgroundHold()
                    try captureController.startIdleTap()
                } catch {
                    isHeld = false
                    isCapturing = false
                    captureController.stopTapAndEngine()
                    sessionController.deactivate()
                    onSessionLost?("Microphone session paused after audio interruption.")
                }

            @unknown default:
                break
            }
        }
    }

    func handleMediaServicesReset() {
        audioQueue.async { [self] in
            let wasHeld = isHeld
            let wasCapturing = isCapturing
            isCapturing = false
            captureController.resetEngine()
            if wasCapturing {
                onCaptureInterrupted?("Audio system reset — tap Speak to continue.")
            }
            guard wasHeld else { return }
            do {
                try sessionController.configureAndActivateForBackgroundHold()
                try captureController.startIdleTap()
            } catch {
                isHeld = false
                sessionController.deactivate()
                onSessionLost?("Audio service reset — re-enable SayKey to continue.")
            }
        }
    }

    func handleEngineConfigurationChange() {
        audioQueue.async { [self] in
            guard isHeld else { return }
            guard !captureController.isRunning else { return }
            do {
                try sessionController.configureAndActivateForBackgroundHold()
                try captureController.startIdleTap()
            } catch {
                isHeld = false
                isCapturing = false
                captureController.stopTapAndEngine()
                sessionController.deactivate()
                onSessionLost?("Audio route changed — re-enable SayKey to continue.")
            }
        }
    }

    private func registerObservers() {
        let interruptionToken = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                return
            }
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            self.handleInterruption(type: type, options: options)
        }

        let mediaResetToken = notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMediaServicesReset()
        }

        let configChangeToken = notificationCenter.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleEngineConfigurationChange()
        }

        observerTokens = [interruptionToken, mediaResetToken, configChangeToken]
    }
}
