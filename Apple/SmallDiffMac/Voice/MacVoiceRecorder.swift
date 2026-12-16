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

/// Real-time 16 kHz mono PCM16 audio capturer & unified SayKey dictation controller for macOS.
/// Streams 100 ms raw PCM16 chunks into any `VoiceDictationSession` (Google Gemini Transcribe Live 1
/// or Apple On-Device SpeechAnalyzer / SFSpeechRecognizer) with zero hidden cross-engine fallback.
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
    private let dictationProvider: any VoiceDictationProvider

    private var audioEngine: AVAudioEngine?
    private var activeSession: (any VoiceDictationSession)?
    private var sessionStartTask: Task<Void, Never>?
    private var sessionStartError: VoiceError?
    private var elapsedTimer: Timer?
    private var startedAt: Date?

    private let samplesLock = NSLock()
    private var streamChunkBuffer: [Int16] = []
    private var totalSampleCount: Int = 0

    private var currentSourceText: String?
    private var pendingVocabularyContext: VocabularyContext = VocabularyContext()
    private var currentContextTerms: [String] = []
    private var currentConfig: VoiceServiceConfig = .macOSDefault
    private var latestInterimText: String = ""
    private var latestFinalizedText: String = ""
    private var latestAudioLevel: Float = 0
    private var activeTurnID: UUID?

    init(
        voiceConfigManager: VoiceConfigManager,
        dictationProvider: any VoiceDictationProvider = AppleOnDeviceDictationSession.makeProvider()
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.dictationProvider = dictationProvider
    }

    func requestConsentOrStart(
        sourceText: String?,
        vocabularyContext: VocabularyContext = VocabularyContext()
    ) {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        let effectiveSourceText = config.engine.supportsVoiceEditing ? sourceText : nil

        if config.engine.requiresNetwork && voiceConfigManager.requiresConsent(for: config),
           let origin = config.originKey {
            currentSourceText = effectiveSourceText
            pendingVocabularyContext = vocabularyContext
            currentContextTerms = vocabularyContext.liveTerms
            hudState = .awaitingExternalConsent(
                destination: config.displayDestination,
                originKey: origin,
                sourceText: effectiveSourceText
            )
            return
        }

        startRecording(sourceText: effectiveSourceText, vocabularyContext: vocabularyContext)
    }

    func approveConsentAndStart() {
        guard case .awaitingExternalConsent(_, let originKey, let sourceText) = hudState else { return }
        voiceConfigManager.recordConsent(forOrigin: originKey)
        let savedContext = pendingVocabularyContext
        startRecording(sourceText: sourceText, vocabularyContext: savedContext)
    }

    func startRecording(
        sourceText: String?,
        vocabularyContext: VocabularyContext = VocabularyContext()
    ) {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        let apiKey = voiceConfigManager.effectiveAPIKey()
        let effectiveSourceText = config.engine.supportsVoiceEditing ? sourceText : nil

        if config.engine.requiresNetwork {
            do {
                let url = try config.validatedURL()
                if EndpointTrust.classify(url: url) == .external && (apiKey == nil || apiKey?.isEmpty == true) {
                    hudState = .error(
                        message: "Add your \(config.engine.keyLabel) in Voice or Model Settings to use SayKey.",
                        isMissingKey: true,
                        sourceText: effectiveSourceText
                    )
                    return
                }
            } catch let error as VoiceError {
                hudState = .error(message: error.userMessage, isMissingKey: false, sourceText: effectiveSourceText)
                return
            } catch {
                hudState = .error(message: error.localizedDescription, isMissingKey: false, sourceText: effectiveSourceText)
                return
            }
        }

        var liveTerms = vocabularyContext.liveTerms
        if let sourceText, !sourceText.isEmpty {
            let sourceTerms = AppleNaturalLanguageVocabulary.extractTerms(from: sourceText, limit: 40)
            liveTerms.insert(contentsOf: sourceTerms, at: 0)
        }
        let enrichedContext = VocabularyContext(
            appBundleID: vocabularyContext.appBundleID,
            topicKeys: vocabularyContext.topicKeys,
            liveTerms: liveTerms
        )

        if config.adaptiveVocabularyEnabled && !liveTerms.isEmpty {
            voiceConfigManager.recordAdaptiveTerms(
                liveTerms,
                source: .windowContext,
                appBundleID: enrichedContext.appBundleID,
                topicKeys: enrichedContext.topicKeys
            )
        }

        let rankedTerms = voiceConfigManager.resolvedVocabulary(for: enrichedContext)
        let localeID = config.simplifiedChinesePreferred ? "zh-CN" : "en-US"
        let request = VoiceDictationRequest(
            config: config,
            apiKey: apiKey,
            sourceText: effectiveSourceText,
            contextTerms: rankedTerms,
            locale: localeID
        )

        let session: any VoiceDictationSession
        do {
            session = try dictationProvider.makeSession(request: request)
        } catch let error as VoiceError {
            hudState = .error(message: error.userMessage, isMissingKey: false, sourceText: effectiveSourceText)
            return
        } catch {
            hudState = .error(message: error.localizedDescription, isMissingKey: false, sourceText: effectiveSourceText)
            return
        }

        let turnID = UUID()
        activeTurnID = turnID
        currentConfig = config
        currentSourceText = effectiveSourceText
        pendingVocabularyContext = enrichedContext
        currentContextTerms = rankedTerms
        activeSession = session
        sessionStartError = nil
        latestInterimText = ""
        latestFinalizedText = ""
        latestAudioLevel = 0
        resetSampleBuffers()

        hudState = .connecting(sourceText: effectiveSourceText)

        Task { @MainActor [weak self] in
            guard let self, self.activeTurnID == turnID else { return }
            let granted = await self.requestMicrophoneAccess()
            guard self.activeTurnID == turnID else { return }
            guard granted else {
                await session.cancel()
                self.activeSession = nil
                self.hudState = .error(
                    message: "Microphone access is required for SayKey. Enable SmallDiff in System Settings → Privacy & Security → Microphone.",
                    isMissingKey: false,
                    sourceText: effectiveSourceText
                )
                return
            }

            // Start backend session in parallel with mic capture so t=0ms opening audio is buffered and never clipped.
            self.sessionStartTask = Task { [weak self] in
                do {
                    try await session.start { [weak self] event in
                        Task { @MainActor [weak self] in
                            self?.handleStreamEvent(event, turnID: turnID)
                        }
                    }
                } catch let voiceError as VoiceError {
                    await MainActor.run {
                        guard let self, self.activeTurnID == turnID else { return }
                        self.sessionStartError = voiceError
                        self.stopAudioEngineAndTimer()
                        self.activeSession = nil
                        let isMissing = {
                            if case .missingAPIKey = voiceError { return true }
                            return false
                        }()
                        self.hudState = .error(
                            message: voiceError.userMessage,
                            isMissingKey: isMissing,
                            sourceText: effectiveSourceText
                        )
                    }
                } catch {
                    await MainActor.run {
                        guard let self, self.activeTurnID == turnID else { return }
                        let mapped = VoiceError.webSocketError(error.localizedDescription)
                        self.sessionStartError = mapped
                        self.stopAudioEngineAndTimer()
                        self.activeSession = nil
                        self.hudState = .error(
                            message: mapped.userMessage,
                            isMissingKey: false,
                            sourceText: effectiveSourceText
                        )
                    }
                }
            }

            do {
                try self.startAudioEngine(turnID: turnID)
                self.startedAt = Date()
                // Avoid overwriting an immediate session start error if startup already failed synchronously.
                guard self.activeTurnID == turnID, self.sessionStartError == nil else {
                    self.stopAudioEngineAndTimer()
                    return
                }
                self.hudState = .listening(
                    sourceText: effectiveSourceText,
                    interimText: "",
                    finalizedText: "",
                    audioLevel: 0.08,
                    elapsedSeconds: 0
                )
                self.startElapsedTimer(turnID: turnID)
            } catch {
                await session.cancel()
                self.activeSession = nil
                self.hudState = .error(
                    message: "Could not start microphone: \(error.localizedDescription)",
                    isMissingKey: false,
                    sourceText: effectiveSourceText
                )
            }
        }
    }

    func stopAndFinalize() async -> Result<VoiceTranscriptionResult, VoiceError> {
        guard let turnID = activeTurnID else {
            return .failure(.cancelled)
        }

        stopAudioEngineAndTimer()
        let remainingChunk = drainStreamChunkBuffer()
        let duration = VoiceAudioFormat.durationSeconds(sampleCount: currentTotalSampleCount())
        let sourceText = currentSourceText

        hudState = .finalizing(
            sourceText: sourceText,
            interimText: latestInterimText.isEmpty ? latestFinalizedText : latestInterimText
        )

        // Wait for session startup to finish before calling finish() so we never race start vs finish.
        if let startTask = sessionStartTask {
            await startTask.value
            sessionStartTask = nil
        }

        guard activeTurnID == turnID else {
            return .failure(.cancelled)
        }

        if let startError = sessionStartError {
            return .failure(startError)
        }

        guard let session = activeSession else {
            return .failure(.cancelled)
        }
        activeSession = nil

        if !remainingChunk.isEmpty {
            await session.feedPCM16(VoicePCM16Codec.encodeLittleEndian(remainingChunk))
        }

        do {
            let result = try await session.finish(audioDurationSeconds: duration)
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
            let mapped = VoiceError.networkUnavailable(error.localizedDescription)
            hudState = .error(message: mapped.userMessage, isMissingKey: false, sourceText: sourceText)
            return .failure(mapped)
        }
    }

    func cancel() {
        activeTurnID = nil
        sessionStartTask?.cancel()
        sessionStartTask = nil
        sessionStartError = nil
        stopAudioEngineAndTimer()
        let session = activeSession
        activeSession = nil
        Task {
            await session?.cancel()
        }
        resetSampleBuffers()
        latestInterimText = ""
        latestFinalizedText = ""
        currentSourceText = nil
        pendingVocabularyContext = VocabularyContext()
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
            sampleRate: Double(VoiceAudioFormat.sampleRate),
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw VoiceError.invalidConfiguration("Could not initialize 16 kHz mono audio converter.")
        }

        let targetSampleRate = Double(VoiceAudioFormat.sampleRate)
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
            self.totalSampleCount += chunk.count
            self.streamChunkBuffer.append(contentsOf: chunk)
            // Stream ~100 ms chunks (1,600 samples = 3,200 bytes) into the active VoiceDictationSession.
            if self.streamChunkBuffer.count >= 1_600 {
                chunkToSend = VoicePCM16Codec.encodeLittleEndian(self.streamChunkBuffer)
                self.streamChunkBuffer.removeAll(keepingCapacity: true)
            }
            self.samplesLock.unlock()

            Task { @MainActor [weak self] in
                guard let self, self.activeTurnID == turnID else { return }
                self.latestAudioLevel = (self.latestAudioLevel * 0.45) + (scaledLevel * 0.55)
                if let chunkToSend, let session = self.activeSession {
                    Task {
                        await session.feedPCM16(chunkToSend)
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

    private func handleStreamEvent(_ event: VoiceStreamEvent, turnID: UUID) {
        guard activeTurnID == turnID else { return }
        switch event {
        case .connected:
            refreshListeningHUDState()
        case .interim(let text):
            latestInterimText = text
            refreshListeningHUDState()
        case .finalized(let text, _, _):
            latestFinalizedText = text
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
        streamChunkBuffer.removeAll(keepingCapacity: false)
        totalSampleCount = 0
        samplesLock.unlock()
    }

    private func drainStreamChunkBuffer() -> [Int16] {
        samplesLock.lock()
        let copy = streamChunkBuffer
        streamChunkBuffer.removeAll(keepingCapacity: false)
        samplesLock.unlock()
        return copy
    }

    private func currentTotalSampleCount() -> Int {
        samplesLock.lock()
        let count = totalSampleCount
        samplesLock.unlock()
        return count
    }
}
