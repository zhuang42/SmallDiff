import AVFoundation
import Foundation
import Observation
import SmallDiffCore

enum MacVoiceHUDState: Equatable {
    case idle
    case awaitingExternalConsent(destination: String, originKey: String, sourceText: String?)
    case connecting(sourceText: String?)
    case listening(
        sourceText: String?,
        interimText: String,
        finalizedText: String,
        audioLevel: Float,
        elapsedSeconds: Double
    )
    case finalizing(sourceText: String?, interimText: String)
    case error(message: String, isMissingKey: Bool, sourceText: String?)

    var isVisible: Bool {
        if case .idle = self { return false }
        return true
    }

    var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    var isConnectingOrListening: Bool {
        switch self {
        case .connecting, .listening:
            return true
        default:
            return false
        }
    }

    var sourceText: String? {
        switch self {
        case .idle:
            return nil
        case .awaitingExternalConsent(_, _, let source),
             .connecting(let source),
             .listening(let source, _, _, _, _),
             .finalizing(let source, _),
             .error(_, _, let source):
            return source
        }
    }
}

/// Real-time 16 kHz mono PCM16 audio capturer & Gemini Live / Cloud Voice engine for macOS.
/// Streams 100 ms raw PCM chunks to `GeminiLiveTranscribeSession` while keeping a RAM-only copy
/// for automatic zero-data-retention fallback (`gemini-transcribe-1`) if a proxy blocks WebSockets.
@MainActor
@Observable
final class MacVoiceRecorder {
    private(set) var hudState: MacVoiceHUDState = .idle {
        didSet {
            if oldValue != hudState {
                onStateChange?(hudState)
            }
        }
    }

    var onStateChange: ((MacVoiceHUDState) -> Void)?

    private let voiceConfigManager: VoiceConfigManager
    private let cloudClient: CloudVoiceClient

    private var audioEngine: AVAudioEngine?
    private var liveSession: GeminiLiveTranscribeSession?
    private var elapsedTimer: Timer?
    private var startedAt: Date?

    private let samplesLock = NSLock()
    private var recordedSamples: [Int16] = []
    private var streamChunkBuffer: [Int16] = []

    private var currentSourceText: String?
    private var currentContextTerms: [String] = []
    private var currentConfig: VoiceServiceConfig = .macOSDefault
    private var currentAPIKey: String?
    private var latestInterimText: String = ""
    private var latestFinalizedText: String = ""
    private var latestAudioLevel: Float = 0
    private var activeTurnID: UUID?

    init(
        voiceConfigManager: VoiceConfigManager,
        cloudClient: CloudVoiceClient = CloudVoiceClient()
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.cloudClient = cloudClient
    }

    func requestConsentOrStart(sourceText: String?, contextSnippet: String? = nil) {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig

        if config.engine.requiresNetwork && voiceConfigManager.requiresConsent(for: config),
           let origin = config.originKey {
            currentSourceText = sourceText
            currentContextTerms = ContextTermExtractor.extractTerms(from: contextSnippet ?? sourceText ?? "")
            hudState = .awaitingExternalConsent(
                destination: config.displayDestination,
                originKey: origin,
                sourceText: sourceText
            )
            return
        }

        startRecording(sourceText: sourceText, contextSnippet: contextSnippet)
    }

    func approveConsentAndStart() {
        guard case .awaitingExternalConsent(_, let originKey, let sourceText) = hudState else { return }
        voiceConfigManager.recordConsent(forOrigin: originKey)
        startRecording(sourceText: sourceText)
    }

    func startRecording(sourceText: String?, contextSnippet: String? = nil) {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        let apiKey = voiceConfigManager.effectiveAPIKey()

        if config.engine.requiresNetwork {
            do {
                let url = try config.validatedURL()
                if EndpointTrust.classify(url: url) == .external && (apiKey == nil || apiKey?.isEmpty == true) {
                    hudState = .error(
                        message: "Add your \(config.engine.keyLabel) in Voice or Model Settings to use SayKey.",
                        isMissingKey: true,
                        sourceText: sourceText
                    )
                    return
                }
            } catch let error as VoiceError {
                hudState = .error(message: error.userMessage, isMissingKey: false, sourceText: sourceText)
                return
            } catch {
                hudState = .error(message: error.localizedDescription, isMissingKey: false, sourceText: sourceText)
                return
            }
        } else {
            hudState = .error(
                message: "Select Google Gemini Live 1 or a Cloud ASR engine in Voice Settings on macOS.",
                isMissingKey: false,
                sourceText: sourceText
            )
            return
        }

        let turnID = UUID()
        activeTurnID = turnID
        currentConfig = config
        currentAPIKey = apiKey
        currentSourceText = sourceText
        currentContextTerms = ContextTermExtractor.extractTerms(from: contextSnippet ?? sourceText ?? "")
        latestInterimText = ""
        latestFinalizedText = ""
        latestAudioLevel = 0
        resetSampleBuffers()

        hudState = .connecting(sourceText: sourceText)

        Task { @MainActor [weak self] in
            guard let self, self.activeTurnID == turnID else { return }
            let granted = await self.requestMicrophoneAccess()
            guard self.activeTurnID == turnID else { return }
            guard granted else {
                self.hudState = .error(
                    message: "Microphone access is required for SayKey. Enable SmallDiff in System Settings → Privacy & Security → Microphone.",
                    isMissingKey: false,
                    sourceText: sourceText
                )
                return
            }

            // Launch Gemini Live WebSocket in parallel so audio capture starts at t=0ms with zero clipped syllables.
            if config.engine.supportsLiveStreaming {
                let session = GeminiLiveTranscribeSession(
                    config: config,
                    apiKey: apiKey,
                    sourceText: sourceText,
                    contextTerms: self.currentContextTerms,
                    onEvent: { [weak self] event in
                        Task { @MainActor [weak self] in
                            self?.handleLiveStreamEvent(event, turnID: turnID)
                        }
                    }
                )
                self.liveSession = session
                Task { [weak self] in
                    do {
                        try await session.startConnection()
                    } catch {
                        // Do not abort recording immediately; stopAndFinalize will fall back seamlessly to unary ZDR Gemini 1.
                        await MainActor.run {
                            guard let self, self.activeTurnID == turnID else { return }
                            self.liveSession = nil
                        }
                    }
                }
            }

            do {
                try self.startAudioEngine(turnID: turnID)
                self.startedAt = Date()
                self.hudState = .listening(
                    sourceText: sourceText,
                    interimText: "",
                    finalizedText: "",
                    audioLevel: 0.08,
                    elapsedSeconds: 0
                )
                self.startElapsedTimer(turnID: turnID)
            } catch {
                await self.liveSession?.cancel()
                self.liveSession = nil
                self.hudState = .error(
                    message: "Could not start microphone: \(error.localizedDescription)",
                    isMissingKey: false,
                    sourceText: sourceText
                )
            }
        }
    }

    func stopAndFinalize() async -> Result<VoiceTranscriptionResult, VoiceError> {
        guard let turnID = activeTurnID else {
            return .failure(.cancelled)
        }

        stopAudioEngineAndTimer()
        let samples = drainRecordedSamples()
        let remainingChunk = drainStreamChunkBuffer()
        let duration = WAVEncoder.durationSeconds(sampleCount: samples.count)

        let sourceText = currentSourceText
        let config = currentConfig
        let apiKey = currentAPIKey
        let contextTerms = currentContextTerms
        let session = liveSession
        liveSession = nil

        hudState = .finalizing(sourceText: sourceText, interimText: latestInterimText.isEmpty ? latestFinalizedText : latestInterimText)

        // Validate audio gate locally before waiting on cloud (eliminates silence hallucinations).
        do {
            _ = try VoiceAudioGate.validateForCloudUpload(samples: samples)
        } catch let error as VoiceError {
            await session?.cancel()
            guard activeTurnID == turnID else { return .failure(.cancelled) }
            hudState = .error(message: error.userMessage, isMissingKey: false, sourceText: sourceText)
            return .failure(error)
        } catch {
            await session?.cancel()
            return .failure(.emptyAudio)
        }

        // 1. Primary path: finish Gemini Live WebSocket turn (~420ms finalization)
        if let session {
            if !remainingChunk.isEmpty {
                await session.sendPCM16Chunk(Self.encodeRawPCM16(remainingChunk))
            }
            do {
                let result = try await session.finishTurn(audioDurationSeconds: duration)
                guard activeTurnID == turnID else { return .failure(.cancelled) }
                activeTurnID = nil
                hudState = .idle
                return .success(result)
            } catch let error as VoiceError {
                guard activeTurnID == turnID else { return .failure(.cancelled) }
                if error == .cancelled || error.isAuthError {
                    hudState = .error(message: error.userMessage, isMissingKey: false, sourceText: sourceText)
                    return .failure(error)
                }
                // Automatic graceful fallback to unary ZDR `gemini-transcribe-1` if WebSocket was blocked by proxy/network.
            } catch {
                guard activeTurnID == turnID else { return .failure(.cancelled) }
            }
        }

        // 2. Unary batch path (or automatic fallback from Live WebSocket)
        let wavData = WAVEncoder.encodePCM16Mono(samples: samples)
        do {
            let result = try await cloudClient.transcribe(
                audioWAVData: wavData,
                audioDurationSeconds: duration,
                config: config,
                apiKey: apiKey,
                sourceText: sourceText,
                contextTerms: contextTerms
            )
            guard activeTurnID == turnID else { return .failure(.cancelled) }
            activeTurnID = nil
            hudState = .idle
            return .success(result)
        } catch let error as VoiceError {
            guard activeTurnID == turnID else { return .failure(.cancelled) }
            let isMissing = {
                if case .missingAPIKey = error { return true }
                return false
            }()
            hudState = .error(message: error.userMessage, isMissingKey: isMissing, sourceText: sourceText)
            return .failure(error)
        } catch {
            guard activeTurnID == turnID else { return .failure(.cancelled) }
            hudState = .error(message: error.localizedDescription, isMissingKey: false, sourceText: sourceText)
            return .failure(.networkUnavailable(error.localizedDescription))
        }
    }

    func cancel() {
        activeTurnID = nil
        stopAudioEngineAndTimer()
        let session = liveSession
        liveSession = nil
        Task {
            await session?.cancel()
        }
        resetSampleBuffers()
        latestInterimText = ""
        latestFinalizedText = ""
        currentSourceText = nil
        hudState = .idle
    }

    // MARK: - Private Audio Capture

    private func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func startAudioEngine(turnID: UUID) throws {
        stopAudioEngineAndTimer()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw VoiceError.networkUnavailable("No active audio input device detected.")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(WAVEncoder.defaultSampleRate),
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw VoiceError.invalidConfiguration("Could not initialize 16 kHz mono audio converter.")
        }

        let targetSampleRate = Double(WAVEncoder.defaultSampleRate)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let ratio = targetSampleRate / max(1.0, inputFormat.sampleRate)
            let capacity = max(256, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

            var error: NSError?
            var consumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard error == nil,
                  converted.frameLength > 0,
                  let channelPtr = converted.int16ChannelData?.pointee else {
                return
            }

            let count = Int(converted.frameLength)
            let chunk = Array(UnsafeBufferPointer(start: channelPtr, count: count))
            let rms = VoiceAudioGate.normalizedRMS(samples: chunk)
            let scaledLevel = min(1.0, max(0.05, rms * 7.5))

            var chunkToSend: Data?
            self.samplesLock.lock()
            self.recordedSamples.append(contentsOf: chunk)
            self.streamChunkBuffer.append(contentsOf: chunk)
            // Stream ~100ms chunks (1,600 samples = 3,200 bytes) for ultra-low-latency live captions.
            if self.streamChunkBuffer.count >= 1_600 {
                chunkToSend = Self.encodeRawPCM16(self.streamChunkBuffer)
                self.streamChunkBuffer.removeAll(keepingCapacity: true)
            }
            self.samplesLock.unlock()

            Task { @MainActor [weak self] in
                guard let self, self.activeTurnID == turnID else { return }
                self.latestAudioLevel = (self.latestAudioLevel * 0.45) + (scaledLevel * 0.55)
                if let chunkToSend, let session = self.liveSession {
                    Task {
                        await session.sendPCM16Chunk(chunkToSend)
                    }
                }
                self.refreshListeningHUDState()
            }
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine
    }

    private func startElapsedTimer(turnID: UUID) {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeTurnID == turnID else { return }
                self.refreshListeningHUDState()
            }
        }
    }

    private func stopAudioEngineAndTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    private func handleLiveStreamEvent(_ event: VoiceStreamEvent, turnID: UUID) {
        guard activeTurnID == turnID else { return }
        switch event {
        case .connected:
            refreshListeningHUDState()
        case .interim(let text):
            latestInterimText = text
            refreshListeningHUDState()
        case .finalized(let text, _, _):
            latestFinalizedText = text
            // Once finalized text updates in dictation mode, clear stale interim preview.
            if currentSourceText == nil {
                latestInterimText = ""
            }
            refreshListeningHUDState()
        case .turnComplete, .goAway:
            break
        }
    }

    private func refreshListeningHUDState() {
        guard case .listening = hudState else { return }
        let elapsed = Date().timeIntervalSince(startedAt ?? Date())
        hudState = .listening(
            sourceText: currentSourceText,
            interimText: latestInterimText,
            finalizedText: latestFinalizedText,
            audioLevel: latestAudioLevel,
            elapsedSeconds: elapsed
        )
    }

    private func resetSampleBuffers() {
        samplesLock.lock()
        recordedSamples.removeAll(keepingCapacity: false)
        streamChunkBuffer.removeAll(keepingCapacity: false)
        samplesLock.unlock()
    }

    private func drainRecordedSamples() -> [Int16] {
        samplesLock.lock()
        let copy = recordedSamples
        recordedSamples.removeAll(keepingCapacity: false)
        samplesLock.unlock()
        return copy
    }

    private func drainStreamChunkBuffer() -> [Int16] {
        samplesLock.lock()
        let copy = streamChunkBuffer
        streamChunkBuffer.removeAll(keepingCapacity: false)
        samplesLock.unlock()
        return copy
    }

    private static func encodeRawPCM16(_ samples: [Int16]) -> Data {
        var data = Data()
        data.reserveCapacity(samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }
}

private extension VoiceError {
    var isAuthError: Bool {
        switch self {
        case .unauthorized, .missingAPIKey, .sourceTextTooLarge:
            return true
        default:
            return false
        }
    }
}
