import AVFoundation
import Speech
import SwiftUI
import UIKit
import SmallDiffCore

/// Thread-safe in-memory PCM16 capture buffer (16 kHz mono). Never persists audio to disk.
private final class PCM16CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Int16] = []
    private let maxSamples: Int

    init(maxDurationSeconds: Int = 60, sampleRate: Int = WAVEncoder.defaultSampleRate) {
        self.maxSamples = maxDurationSeconds * sampleRate
        self.samples.reserveCapacity(sampleRate * 10)
    }

    func append(_ pointer: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        let chunk = Array(UnsafeBufferPointer(start: pointer, count: count))
        let rms = VoiceAudioGate.normalizedRMS(samples: chunk)

        lock.lock()
        let remaining = maxSamples - samples.count
        if remaining > 0 {
            let takeCount = min(remaining, chunk.count)
            samples.append(contentsOf: chunk.prefix(takeCount))
        }
        lock.unlock()
        return rms
    }

    func drainAndClear() -> [Int16] {
        lock.lock()
        let copy = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
        return copy
    }

    func clear() {
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

/// Non-isolated audio tap installer for Apple On-Device Speech recognition.
private func attachOnDeviceSpeechTap(_ node: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest) {
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
        request.append(buffer)
    }
}

/// Non-isolated audio tap installer for 16 kHz mono PCM16 cloud ASR capture + live RMS meter.
private func attachCloudPCM16Tap(
    node: AVAudioInputNode,
    inputFormat: AVAudioFormat,
    targetFormat: AVAudioFormat,
    converter: AVAudioConverter,
    box: PCM16CaptureBox,
    onAudioLevel: @escaping @Sendable (Float) -> Void
) {
    let ratio = targetFormat.sampleRate / max(1.0, inputFormat.sampleRate)
    node.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
        let expectedFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 32))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: expectedFrames) else {
            return
        }
        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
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
        let rms = box.append(int16Ptr, count: Int(outputBuffer.frameLength))
        // Map typical speech RMS (0.004 ... 0.25) smoothly to 0 ... 1 for waveform display
        let scaled = min(1.0, max(0.0, (rms - 0.003) * 5.2))
        onAudioLevel(scaled)
    }
}

@MainActor
final class VoiceRecorder: ObservableObject {
    enum Phase: Equatable {
        case idle
        case authorizing
        case recording
        case transcribing
    }

    @Published private(set) var phase: Phase = .idle
    @Published var text: String = ""
    @Published var message: String?
    @Published var isErrorMessage: Bool = false
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var lastProviderBadge: String?
    @Published private(set) var lastLatencyMs: Int?
    @Published var pendingCloudConsentDestination: String?

    var onTranscriptReady: ((String, String) -> Void)?

    private let voiceConfigManager: VoiceConfigManager
    private let refineConfigManager: ServiceConfigManager
    private let voiceClient: VoiceTranscriptionClient

    private var token: UUID?
    private var engine: AVAudioEngine?
    private var captureBox: PCM16CaptureBox?
    private var activeCloudConfig: VoiceServiceConfig?
    private var activeCloudAPIKey: String?

    // Apple On-Device fallback state
    private var recognizer: SFSpeechRecognizer?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var timerTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var originalText: String = ""
    private var pendingLocaleAfterConsent: String = "zh-CN"

    static let maxRecordingSeconds = 60

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        voiceClient: VoiceTranscriptionClient = CloudVoiceClient(),
        initialText: String = "",
        initialProviderBadge: String? = nil
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.voiceClient = voiceClient
        self.text = initialText
        self.lastProviderBadge = initialProviderBadge
    }

    func start(onDeviceLocale: String = "zh-CN") {
        guard phase == .idle else { return }
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig

        if config.engine.requiresNetwork {
            // Check API key upfront for external cloud endpoints so we fail fast before recording.
            let apiKey = voiceConfigManager.effectiveAPIKey(fallbackRefineKey: refineConfigManager.readAPIKey())
            if let url = config.normalizedBaseURL,
               EndpointTrust.classify(url: url) == .external,
               (apiKey?.isEmpty ?? true) {
                isErrorMessage = true
                message = VoiceError.missingAPIKey(config.engine.displayName).userMessage
                return
            }

            // Explicit first-time external cloud consent (SayKey PRD §6).
            if voiceConfigManager.requiresConsent(for: config) {
                pendingLocaleAfterConsent = onDeviceLocale
                pendingCloudConsentDestination = "\(config.displayDestination) (\(config.modelName))"
                return
            }

            startCloudRecording(config: config, apiKey: apiKey)
        } else {
            startOnDeviceRecording(locale: onDeviceLocale)
        }
    }

    func approveCloudConsentAndStart() {
        let config = voiceConfigManager.activeConfig
        if let origin = config.originKey {
            voiceConfigManager.recordConsent(forOrigin: origin)
        }
        pendingCloudConsentDestination = nil
        start(onDeviceLocale: pendingLocaleAfterConsent)
    }

    func dismissCloudConsent() {
        pendingCloudConsentDestination = nil
    }

    // MARK: - Cloud Bilingual Recording (OpenAI gpt-transcribe / Gemini Transcribe 1)

    private func startCloudRecording(config: VoiceServiceConfig, apiKey: String?) {
        let id = UUID()
        token = id
        phase = .authorizing
        originalText = text
        message = nil
        isErrorMessage = false
        audioLevel = 0
        elapsedSeconds = 0
        activeCloudConfig = config
        activeCloudAPIKey = apiKey

        Task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard token == id else { return }
            guard granted else {
                return cancel("Allow microphone access in iOS Settings to dictate.", isError: true)
            }
            guard UIApplication.shared.applicationState == .active else {
                return cancel("Tap Speak again when SmallDiff is active.", isError: false)
            }
            beginCloudCapture(id: id)
        }
    }

    private func beginCloudCapture(id: UUID) {
        let audioSession = AVAudioSession.sharedInstance()
        let audioEngine = AVAudioEngine()
        do {
            try audioSession.setCategory(.record, mode: .measurement)
            try audioSession.setActive(true)

            let inputNode = audioEngine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
                try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
                return cancel("No microphone is available on this device.", isError: true)
            }

            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(WAVEncoder.defaultSampleRate),
                channels: 1,
                interleaved: true
            ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
                return cancel("Could not initialize audio format converter.", isError: true)
            }

            let box = PCM16CaptureBox(maxDurationSeconds: Self.maxRecordingSeconds)
            self.captureBox = box
            self.engine = audioEngine

            attachCloudPCM16Tap(
                node: inputNode,
                inputFormat: inputFormat,
                targetFormat: targetFormat,
                converter: converter,
                box: box
            ) { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.token == id, self.phase == .recording else { return }
                    self.audioLevel = (self.audioLevel * 0.45) + (level * 0.55)
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            phase = .recording
            startElapsedTimer(id: id)
        } catch {
            cancel("Could not start microphone capture. Check permissions and try again.", isError: true)
        }
    }

    // MARK: - Apple On-Device Fallback

    private func startOnDeviceRecording(locale: String) {
        let id = UUID()
        token = id
        phase = .authorizing
        originalText = text
        message = nil
        isErrorMessage = false
        audioLevel = 0
        elapsedSeconds = 0
        activeCloudConfig = nil
        activeCloudAPIKey = nil

        Task {
            let allowed = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
            guard token == id else { return }
            guard allowed else {
                return cancel("Allow Speech Recognition in Settings for Apple On-Device mode.", isError: true)
            }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard token == id else { return }
            guard granted else {
                return cancel("Allow microphone access in Settings to dictate.", isError: true)
            }
            guard UIApplication.shared.applicationState == .active else {
                return cancel("Tap Speak again when SmallDiff is active.", isError: false)
            }
            beginOnDeviceCapture(id: id, locale: locale)
        }
    }

    private func beginOnDeviceCapture(id: UUID, locale: String) {
        guard let service = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              service.isAvailable,
              service.supportsOnDeviceRecognition else {
            return cancel("Apple On-Device speech is unavailable for this locale. Switch to Cloud GPT/Gemini in Settings.", isError: true)
        }
        let audio = AVAudioSession.sharedInstance()
        let input = AVAudioEngine()
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let node = input.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
                return cancel("No microphone is available.", isError: true)
            }
            let stream = SFSpeechAudioBufferRecognitionRequest()
            stream.requiresOnDeviceRecognition = true
            stream.shouldReportPartialResults = true
            stream.taskHint = .dictation
            engine = input
            recognizer = service
            speechRequest = stream
            attachOnDeviceSpeechTap(node, request: stream)
            phase = .recording
            recognitionTask = service.recognitionTask(with: stream) { [weak self] result, error in
                let transcript = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.token == id else { return }
                    if let transcript, !transcript.isEmpty {
                        self.text = self.originalText.isEmpty ? transcript : self.originalText + " " + transcript
                    }
                    if isFinal {
                        let finalText = self.text
                        let badge = VoiceEngineKind.appleOnDevice.shortBadge
                        self.lastProviderBadge = badge
                        self.lastLatencyMs = nil
                        self.reset()
                        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.onTranscriptReady?(finalText, badge)
                        }
                    } else if failed {
                        self.cancel("Could not finish on-device dictation. Try again.", isError: true)
                    }
                }
            }
            input.prepare()
            try input.start()
            startElapsedTimer(id: id)
        } catch {
            cancel("Could not start recording. Check the microphone and try again.", isError: true)
        }
    }

    // MARK: - Stop & Transcribe

    func stop() {
        guard phase == .recording, let id = token else { return }
        timerTask?.cancel()
        timerTask = nil
        stopAudio()
        audioLevel = 0

        if let cloudConfig = activeCloudConfig {
            let samples = captureBox?.drainAndClear() ?? []
            captureBox = nil
            do {
                let assessment = try VoiceAudioGate.validateForCloudUpload(samples: samples)
                let wavData = WAVEncoder.encodePCM16Mono(samples: samples)
                let apiKey = activeCloudAPIKey
                phase = .transcribing
                message = nil
                isErrorMessage = false

                transcriptionTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let result = try await self.voiceClient.transcribe(
                            audioWAVData: wavData,
                            audioDurationSeconds: assessment.durationSeconds,
                            config: cloudConfig,
                            apiKey: apiKey
                        )
                        guard !Task.isCancelled, self.token == id else { return }
                        let merged = self.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? result.text
                            : self.originalText + "\n" + result.text
                        self.text = merged
                        let badge = cloudConfig.engine.shortBadge
                        self.lastProviderBadge = badge
                        self.lastLatencyMs = result.latencyMilliseconds
                        self.isErrorMessage = false
                        self.reset()
                        self.onTranscriptReady?(merged, badge)
                    } catch let voiceError as VoiceError {
                        guard !Task.isCancelled, self.token == id else { return }
                        if voiceError == .cancelled {
                            self.reset()
                        } else {
                            self.cancel(voiceError.userMessage, isError: true)
                        }
                    } catch {
                        guard !Task.isCancelled, self.token == id else { return }
                        self.cancel(error.localizedDescription, isError: true)
                    }
                }
            } catch let gateError as VoiceError {
                cancel(gateError.userMessage, isError: false)
            } catch {
                cancel(error.localizedDescription, isError: true)
            }
        } else {
            // Apple On-Device finalization
            phase = .transcribing
            speechRequest?.endAudio()
            timerTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, self?.token == id {
                    self?.cancel("No final transcript received. Try again.", isError: true)
                }
            }
        }
    }

    func cancel(_ reason: String? = nil, isError: Bool = false) {
        if phase == .idle {
            if let reason {
                message = reason
                isErrorMessage = isError
            }
            return
        }
        text = originalText
        message = reason
        isErrorMessage = isError
        reset()
    }

    private func startElapsedTimer(id: UUID) {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            for second in 1...Self.maxRecordingSeconds {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.token == id, self.phase == .recording else { return }
                self.elapsedSeconds = second
                if second == Self.maxRecordingSeconds {
                    self.stop()
                    return
                }
            }
        }
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func reset() {
        token = nil
        timerTask?.cancel()
        timerTask = nil
        transcriptionTask?.cancel()
        transcriptionTask = nil
        stopAudio()
        captureBox?.clear()
        captureBox = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRequest = nil
        recognizer = nil
        activeCloudConfig = nil
        activeCloudAPIKey = nil
        originalText = ""
        audioLevel = 0
        elapsedSeconds = 0
        phase = .idle
    }
}
