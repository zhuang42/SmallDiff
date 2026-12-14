import AVFoundation
import Speech
import SwiftUI
import UIKit
import SmallDiffCore

/// Thread-safe in-memory PCM16 capture buffer (16 kHz mono). Never persists audio to disk.
/// Simultaneously buffers full audio for local energy gating / unary fallback AND yields ~100ms
/// raw PCM16 chunks (`3,200 bytes`) for real-time Gemini Live WebSocket streaming.
private final class PCM16CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var streamBuffer: [Int16] = []
    private let maxSamples: Int
    private let streamChunkSampleCount: Int = 1_600 // 100 ms @ 16 kHz

    init(maxDurationSeconds: Int = 60, sampleRate: Int = WAVEncoder.defaultSampleRate) {
        self.maxSamples = maxDurationSeconds * sampleRate
        self.samples.reserveCapacity(sampleRate * 10)
        self.streamBuffer.reserveCapacity(streamChunkSampleCount * 2)
    }

    func append(_ pointer: UnsafePointer<Int16>, count: Int) -> (rms: Float, streamChunk: Data?) {
        guard count > 0 else { return (0, nil) }
        let chunk = Array(UnsafeBufferPointer(start: pointer, count: count))
        let rms = VoiceAudioGate.normalizedRMS(samples: chunk)

        var readyStreamData: Data?
        lock.lock()
        let remaining = maxSamples - samples.count
        if remaining > 0 {
            let takeCount = min(remaining, chunk.count)
            let slice = chunk.prefix(takeCount)
            samples.append(contentsOf: slice)
            streamBuffer.append(contentsOf: slice)
            if streamBuffer.count >= streamChunkSampleCount {
                readyStreamData = Self.encodeLittleEndianPCM16(streamBuffer)
                streamBuffer.removeAll(keepingCapacity: true)
            }
        }
        lock.unlock()
        return (rms, readyStreamData)
    }

    func drainRemainingStreamChunk() -> Data? {
        lock.lock()
        let leftover = streamBuffer
        streamBuffer.removeAll(keepingCapacity: false)
        lock.unlock()
        guard !leftover.isEmpty else { return nil }
        return Self.encodeLittleEndianPCM16(leftover)
    }

    func drainAndClear() -> [Int16] {
        lock.lock()
        let copy = samples
        samples.removeAll(keepingCapacity: false)
        streamBuffer.removeAll(keepingCapacity: false)
        lock.unlock()
        return copy
    }

    func clear() {
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        streamBuffer.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    private static func encodeLittleEndianPCM16(_ samples: [Int16]) -> Data {
        var data = Data()
        data.reserveCapacity(samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// Non-isolated audio tap installer for Apple On-Device Speech recognition.
private func attachOnDeviceSpeechTap(_ node: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest) {
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
        request.append(buffer)
    }
}

/// Non-isolated audio tap installer for 16 kHz mono PCM16 cloud ASR capture, live WebSocket chunking, and RMS meter.
private func attachCloudPCM16Tap(
    node: AVAudioInputNode,
    inputFormat: AVAudioFormat,
    targetFormat: AVAudioFormat,
    converter: AVAudioConverter,
    box: PCM16CaptureBox,
    onAudioChunk: @escaping @Sendable (Float, Data?) -> Void
) {
    let ratio = targetFormat.sampleRate / max(1.0, inputFormat.sampleRate)
    node.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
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
        let (rms, streamChunk) = box.append(int16Ptr, count: Int(outputBuffer.frameLength))
        // Map typical speech RMS (0.004 ... 0.25) smoothly to 0 ... 1 for waveform display
        let scaled = min(1.0, max(0.0, (rms - 0.003) * 5.2))
        onAudioChunk(scaled, streamChunk)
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
    @Published var liveInterimText: String = ""
    @Published private(set) var isVoiceEditingDraft: Bool = false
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
    private var activeLiveSession: GeminiLiveTranscribeSession?
    private var activeSourceTextForEdit: String?
    private var activeContextTerms: [String] = []
    private var liveFinalizedSoFar: String = ""

    // Apple On-Device fallback state
    private var recognizer: SFSpeechRecognizer?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var timerTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var originalText: String = ""
    private var pendingLocaleAfterConsent: String = "zh-CN"
    private var pendingEditingDraftAfterConsent: Bool = false

    static let maxRecordingSeconds = 60

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        voiceClient: VoiceTranscriptionClient = CloudVoiceClient(),
        initialText: String = "",
        initialProviderBadge: String? = nil,
        initialPhase: Phase = .idle,
        initialInterimText: String = "",
        initialIsVoiceEditing: Bool = false,
        initialAudioLevel: Float = 0,
        initialElapsedSeconds: Int = 0
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.voiceClient = voiceClient
        self.text = initialText
        self.lastProviderBadge = initialProviderBadge
        self.phase = initialPhase
        self.liveInterimText = initialInterimText
        self.isVoiceEditingDraft = initialIsVoiceEditing
        self.audioLevel = initialAudioLevel
        self.elapsedSeconds = initialElapsedSeconds
    }

    func start(onDeviceLocale: String = "zh-CN", editingDraft: Bool = false) {
        guard phase == .idle else { return }
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        let trimmedDraft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldEdit = editingDraft && !trimmedDraft.isEmpty && config.engine.supportsVoiceEditing

        if config.engine.requiresNetwork {
            // Check API key upfront for external cloud endpoints so we fail fast before recording.
            let apiKey = voiceConfigManager.effectiveAPIKey(
                fallbackRefineKey: refineConfigManager.effectiveAPIKey()
            )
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
                pendingEditingDraftAfterConsent = shouldEdit
                pendingCloudConsentDestination = "\(config.displayDestination) (\(config.modelName))"
                return
            }

            startCloudRecording(
                config: config,
                apiKey: apiKey,
                sourceTextToEdit: shouldEdit ? trimmedDraft : nil
            )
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
        start(onDeviceLocale: pendingLocaleAfterConsent, editingDraft: pendingEditingDraftAfterConsent)
    }

    func dismissCloudConsent() {
        pendingCloudConsentDestination = nil
    }

    // MARK: - Cloud Bilingual Recording (Gemini Live 1 Streaming / Gemini 1 ZDR / OpenAI gpt-transcribe)

    private func startCloudRecording(config: VoiceServiceConfig, apiKey: String?, sourceTextToEdit: String?) {
        let id = UUID()
        token = id
        phase = .authorizing
        originalText = text
        liveInterimText = ""
        liveFinalizedSoFar = ""
        isVoiceEditingDraft = (sourceTextToEdit != nil)
        activeSourceTextForEdit = sourceTextToEdit
        activeContextTerms = ContextTermExtractor.extractTerms(from: sourceTextToEdit ?? text)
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
            beginCloudCapture(id: id, config: config, apiKey: apiKey, sourceTextToEdit: sourceTextToEdit)
        }
    }

    private func beginCloudCapture(
        id: UUID,
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceTextToEdit: String?
    ) {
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

            // Start Gemini Live WebSocket in parallel so mic captures at t=0ms with zero clipped syllables.
            if config.engine.supportsLiveStreaming {
                let liveSession = GeminiLiveTranscribeSession(
                    config: config,
                    apiKey: apiKey,
                    sourceText: sourceTextToEdit,
                    contextTerms: activeContextTerms,
                    onEvent: { [weak self] event in
                        Task { @MainActor [weak self] in
                            self?.handleLiveStreamEvent(event, tokenID: id)
                        }
                    }
                )
                self.activeLiveSession = liveSession
                Task { [weak self] in
                    do {
                        try await liveSession.startConnection()
                    } catch {
                        // Silently drop live session; stop() will automatically fall back to unary ZDR gemini-transcribe-1.
                        await MainActor.run {
                            guard let self, self.token == id else { return }
                            self.activeLiveSession = nil
                        }
                    }
                }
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
            ) { [weak self] level, streamChunk in
                Task { @MainActor [weak self] in
                    guard let self, self.token == id, self.phase == .recording else { return }
                    self.audioLevel = (self.audioLevel * 0.45) + (level * 0.55)
                    if let streamChunk, let liveSession = self.activeLiveSession {
                        Task {
                            await liveSession.sendPCM16Chunk(streamChunk)
                        }
                    }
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

    private func handleLiveStreamEvent(_ event: VoiceStreamEvent, tokenID: UUID) {
        guard token == tokenID else { return }
        switch event {
        case .connected:
            break
        case .interim(let partial):
            if isVoiceEditingDraft {
                liveInterimText = partial
            } else if liveFinalizedSoFar.isEmpty {
                liveInterimText = partial
            } else {
                liveInterimText = liveFinalizedSoFar + " " + partial
            }
        case .finalized(let finalText, _, _):
            if isVoiceEditingDraft {
                // Keep document untouched until turn completes so user sees spoken edit command in caption.
                liveFinalizedSoFar = finalText
            } else {
                liveFinalizedSoFar = finalText
                liveInterimText = finalText
            }
        case .turnComplete, .goAway:
            break
        }
    }

    // MARK: - Apple On-Device Fallback

    private func startOnDeviceRecording(locale: String) {
        let id = UUID()
        token = id
        phase = .authorizing
        originalText = text
        liveInterimText = ""
        isVoiceEditingDraft = false
        activeSourceTextForEdit = nil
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
            return cancel("Apple On-Device speech is unavailable for this locale. Switch to Google Gemini Live in Settings.", isError: true)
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

    // MARK: - Stop & Finalize

    func stop() {
        guard phase == .recording, let id = token else { return }
        timerTask?.cancel()
        timerTask = nil
        stopAudio()
        audioLevel = 0

        if let cloudConfig = activeCloudConfig {
            let leftoverChunk = captureBox?.drainRemainingStreamChunk()
            let samples = captureBox?.drainAndClear() ?? []
            captureBox = nil
            let liveSession = activeLiveSession
            activeLiveSession = nil
            let sourceTextToEdit = activeSourceTextForEdit
            let contextTerms = activeContextTerms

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
                        let result: VoiceTranscriptionResult
                        if let liveSession {
                            if let leftoverChunk {
                                await liveSession.sendPCM16Chunk(leftoverChunk)
                            }
                            do {
                                result = try await liveSession.finishTurn(audioDurationSeconds: assessment.durationSeconds)
                            } catch let liveError as VoiceError {
                                if liveError == .cancelled {
                                    throw liveError
                                }
                                if case .unauthorized = liveError { throw liveError }
                                if case .missingAPIKey = liveError { throw liveError }
                                // Seamless unary ZDR fallback (`gemini-transcribe-1`) if WebSocket fails.
                                result = try await self.voiceClient.transcribe(
                                    audioWAVData: wavData,
                                    audioDurationSeconds: assessment.durationSeconds,
                                    config: cloudConfig,
                                    apiKey: apiKey,
                                    sourceText: sourceTextToEdit,
                                    contextTerms: contextTerms
                                )
                            }
                        } else {
                            result = try await self.voiceClient.transcribe(
                                audioWAVData: wavData,
                                audioDurationSeconds: assessment.durationSeconds,
                                config: cloudConfig,
                                apiKey: apiKey,
                                sourceText: sourceTextToEdit,
                                contextTerms: contextTerms
                            )
                        }

                        guard !Task.isCancelled, self.token == id else { return }
                        let finalOutput: String
                        if sourceTextToEdit != nil {
                            // Single-pass voice editing replaces the draft with the edited revision.
                            finalOutput = result.text
                        } else {
                            finalOutput = self.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? result.text
                                : self.originalText + "\n" + result.text
                        }

                        self.text = finalOutput
                        let badge = sourceTextToEdit != nil ? "Gemini Voice Edit" : cloudConfig.engine.shortBadge
                        self.lastProviderBadge = badge
                        self.lastLatencyMs = result.latencyMilliseconds
                        self.isErrorMessage = false
                        self.reset()
                        if !finalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.onTranscriptReady?(finalOutput, badge)
                        }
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
                Task { await liveSession?.cancel() }
                cancel(gateError.userMessage, isError: false)
            } catch {
                Task { await liveSession?.cancel() }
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
        let session = activeLiveSession
        activeLiveSession = nil
        if let session {
            Task { await session.cancel() }
        }
        stopAudio()
        captureBox?.clear()
        captureBox = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRequest = nil
        recognizer = nil
        activeCloudConfig = nil
        activeCloudAPIKey = nil
        activeSourceTextForEdit = nil
        activeContextTerms = []
        originalText = ""
        liveInterimText = ""
        liveFinalizedSoFar = ""
        isVoiceEditingDraft = false
        audioLevel = 0
        elapsedSeconds = 0
        phase = .idle
    }
}
