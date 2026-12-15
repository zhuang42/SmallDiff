import AVFoundation
import SwiftUI
import UIKit
import SmallDiffCore

/// Thread-safe in-memory PCM16 chunker (16 kHz mono). Never persists audio to disk.
/// Yields ~100 ms raw PCM16 chunks (`3,200 bytes`) for any `VoiceDictationSession`
/// (Google Gemini Transcribe Live 1 or Apple On-Device SpeechAnalyzer / SFSpeechRecognizer).
private final class PCM16StreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var streamBuffer: [Int16] = []
    private var totalSampleCount: Int = 0
    private let maxSamples: Int
    private let streamChunkSampleCount: Int = 1_600 // 100 ms @ 16 kHz

    init(maxDurationSeconds: Int = 60, sampleRate: Int = WAVEncoder.defaultSampleRate) {
        self.maxSamples = maxDurationSeconds * sampleRate
        self.streamBuffer.reserveCapacity(streamChunkSampleCount * 2)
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
            let slice = chunk.prefix(takeCount)
            totalSampleCount += takeCount
            streamBuffer.append(contentsOf: slice)
            if streamBuffer.count >= streamChunkSampleCount {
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

/// Non-isolated audio tap installer for 16 kHz mono PCM16 capture and RMS meter.
private func attachUnifiedPCM16Tap(
    node: AVAudioInputNode,
    inputFormat: AVAudioFormat,
    targetFormat: AVAudioFormat,
    converter: AVAudioConverter,
    box: PCM16StreamBox,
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
    private let dictationProvider: any VoiceDictationProvider

    private var token: UUID?
    private var engine: AVAudioEngine?
    private var streamBox: PCM16StreamBox?
    private var activeConfig: VoiceServiceConfig?
    private var activeSession: (any VoiceDictationSession)?
    private var sessionStartTask: Task<Void, Never>?
    private var sessionStartError: VoiceError?
    private var activeSourceTextForEdit: String?
    private var liveFinalizedSoFar: String = ""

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
        dictationProvider: (any VoiceDictationProvider)? = nil,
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
        self.dictationProvider = dictationProvider ?? AppleOnDeviceDictationSession.makeProvider(cloudClient: voiceClient)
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

        var apiKey: String? = nil
        if config.engine.requiresNetwork {
            apiKey = voiceConfigManager.effectiveAPIKey(
                fallbackRefineKey: refineConfigManager.effectiveAPIKey()
            )
            if let url = config.normalizedBaseURL,
               EndpointTrust.classify(url: url) == .external,
               (apiKey?.isEmpty ?? true) {
                isErrorMessage = true
                message = VoiceError.missingAPIKey(config.engine.displayName).userMessage
                return
            }

            if voiceConfigManager.requiresConsent(for: config) {
                pendingLocaleAfterConsent = onDeviceLocale
                pendingEditingDraftAfterConsent = shouldEdit
                pendingCloudConsentDestination = "\(config.displayDestination) (\(config.modelName))"
                return
            }
        }

        startUnifiedRecording(
            config: config,
            apiKey: apiKey,
            sourceTextToEdit: shouldEdit ? trimmedDraft : nil,
            locale: onDeviceLocale
        )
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

    // MARK: - Unified Dictation Pipeline (Google Gemini Live 1 / Apple On-Device)

    private func startUnifiedRecording(
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceTextToEdit: String?,
        locale: String
    ) {
        let liveTerms = AppleNaturalLanguageVocabulary.extractTerms(from: sourceTextToEdit ?? text, limit: 60)
        let vocabContext = VocabularyContext(
            appBundleID: Bundle.main.bundleIdentifier,
            topicKeys: [],
            liveTerms: liveTerms
        )
        if config.adaptiveVocabularyEnabled && !liveTerms.isEmpty {
            voiceConfigManager.recordAdaptiveTerms(
                liveTerms,
                source: .windowContext,
                appBundleID: vocabContext.appBundleID
            )
        }
        let contextTerms = voiceConfigManager.resolvedVocabulary(for: vocabContext)
        let request = VoiceDictationRequest(
            config: config,
            apiKey: apiKey,
            sourceText: sourceTextToEdit,
            contextTerms: contextTerms,
            locale: locale
        )

        let session: any VoiceDictationSession
        do {
            session = try dictationProvider.makeSession(request: request)
        } catch let error as VoiceError {
            isErrorMessage = true
            message = error.userMessage
            return
        } catch {
            isErrorMessage = true
            message = error.localizedDescription
            return
        }

        let id = UUID()
        token = id
        phase = .authorizing
        originalText = text
        liveInterimText = ""
        liveFinalizedSoFar = ""
        isVoiceEditingDraft = (sourceTextToEdit != nil)
        activeSourceTextForEdit = sourceTextToEdit
        activeConfig = config
        activeSession = session
        sessionStartError = nil
        message = nil
        isErrorMessage = false
        audioLevel = 0
        elapsedSeconds = 0

        Task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard token == id else {
                await session.cancel()
                return
            }
            guard granted else {
                return cancel("Allow microphone access in iOS Settings to dictate.", isError: true)
            }
            guard UIApplication.shared.applicationState == .active else {
                return cancel("Tap Speak again when SmallDiff is active.", isError: false)
            }
            beginUnifiedCapture(id: id, session: session)
        }
    }

    private func beginUnifiedCapture(id: UUID, session: any VoiceDictationSession) {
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

            // Start backend session in parallel so mic captures at t=0ms with zero clipped opening syllables.
            sessionStartTask = Task { [weak self] in
                do {
                    try await session.start { [weak self] event in
                        Task { @MainActor [weak self] in
                            self?.handleStreamEvent(event, tokenID: id)
                        }
                    }
                } catch let voiceError as VoiceError {
                    await MainActor.run {
                        guard let self, self.token == id else { return }
                        self.sessionStartError = voiceError
                        self.cancel(voiceError.userMessage, isError: true)
                    }
                } catch {
                    await MainActor.run {
                        guard let self, self.token == id else { return }
                        let mapped = VoiceError.webSocketError(error.localizedDescription)
                        self.sessionStartError = mapped
                        self.cancel(mapped.userMessage, isError: true)
                    }
                }
            }

            let box = PCM16StreamBox(maxDurationSeconds: Self.maxRecordingSeconds)
            self.streamBox = box
            self.engine = audioEngine

            attachUnifiedPCM16Tap(
                node: inputNode,
                inputFormat: inputFormat,
                targetFormat: targetFormat,
                converter: converter,
                box: box
            ) { [weak self] level, streamChunk in
                Task { @MainActor [weak self] in
                    guard let self, self.token == id, self.phase == .recording else { return }
                    self.audioLevel = (self.audioLevel * 0.45) + (level * 0.55)
                    if let streamChunk, let activeSession = self.activeSession {
                        Task {
                            await activeSession.feedPCM16(streamChunk)
                        }
                    }
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            guard token == id, sessionStartError == nil else {
                stopAudio()
                return
            }
            phase = .recording
            startElapsedTimer(id: id)
        } catch {
            cancel("Could not start microphone capture. Check permissions and try again.", isError: true)
        }
    }

    private func handleStreamEvent(_ event: VoiceStreamEvent, tokenID: UUID) {
        guard token == tokenID else { return }
        switch event {
        case .connected:
            break
        case .interim(let partial):
            let cleanPartial = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if isVoiceEditingDraft {
                liveInterimText = cleanPartial
            } else if liveFinalizedSoFar.isEmpty {
                liveInterimText = cleanPartial
            } else if cleanPartial.isEmpty {
                liveInterimText = liveFinalizedSoFar
            } else {
                liveInterimText = liveFinalizedSoFar + " " + cleanPartial
            }
        case .finalized(let finalText, _, _):
            liveFinalizedSoFar = finalText
            if !isVoiceEditingDraft {
                liveInterimText = finalText
            }
        case .turnComplete, .goAway:
            break
        }
    }

    // MARK: - Stop & Finalize (Zero Hidden Cross-Engine Fallback)

    func stop() {
        guard phase == .recording, let id = token else { return }
        timerTask?.cancel()
        timerTask = nil
        stopAudio()
        audioLevel = 0

        let (leftoverChunk, totalSamples) = streamBox?.drainRemaining() ?? (chunk: nil, totalSamples: 0)
        streamBox = nil
        let duration = WAVEncoder.durationSeconds(sampleCount: totalSamples)

        guard let session = activeSession, let config = activeConfig else {
            reset()
            return
        }
        activeSession = nil
        let sourceTextToEdit = activeSourceTextForEdit
        let pendingStartTask = sessionStartTask
        sessionStartTask = nil

        phase = .transcribing
        message = nil
        isErrorMessage = false

        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            if let pendingStartTask {
                await pendingStartTask.value
            }
            guard !Task.isCancelled, self.token == id else { return }
            if let startError = self.sessionStartError {
                self.cancel(startError.userMessage, isError: true)
                return
            }

            if let leftover = leftoverChunk {
                await session.feedPCM16(leftover)
            }

            do {
                let result = try await session.finish(audioDurationSeconds: duration)
                guard !Task.isCancelled, self.token == id else { return }

                let finalOutput: String
                if sourceTextToEdit != nil {
                    finalOutput = result.text
                } else {
                    finalOutput = self.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? result.text
                        : self.originalText + "\n" + result.text
                }

                self.text = finalOutput
                let badge = sourceTextToEdit != nil ? "Gemini Voice Edit" : config.engine.shortBadge
                self.lastProviderBadge = badge
                self.lastLatencyMs = config.engine.requiresNetwork ? result.latencyMilliseconds : nil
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
                    let isHardError: Bool
                    switch voiceError {
                    case .emptyAudio, .audioTooShort, .silenceOnly:
                        isHardError = false
                    default:
                        isHardError = true
                    }
                    self.cancel(voiceError.userMessage, isError: isHardError)
                }
            } catch {
                guard !Task.isCancelled, self.token == id else { return }
                self.cancel(error.localizedDescription, isError: true)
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
        sessionStartTask?.cancel()
        sessionStartTask = nil
        sessionStartError = nil
        transcriptionTask?.cancel()
        transcriptionTask = nil
        let session = activeSession
        activeSession = nil
        if let session {
            Task { await session.cancel() }
        }
        stopAudio()
        streamBox?.clear()
        streamBox = nil
        activeConfig = nil
        activeSourceTextForEdit = nil
        originalText = ""
        liveInterimText = ""
        liveFinalizedSoFar = ""
        isVoiceEditingDraft = false
        audioLevel = 0
        elapsedSeconds = 0
        phase = .idle
    }
}
