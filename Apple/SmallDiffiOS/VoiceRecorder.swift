import AVFoundation
import SwiftUI
import UIKit
import SmallDiffCore

/// Foreground SayKey scratchpad recorder for in-app dictation & single-pass voice editing.
/// Shares `BackgroundAudioHolder` with `SayKeyDictationHost` so foreground recording never
/// clashes with an armed background keyboard microphone session.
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

    private let voiceConfigManager: VoiceConfigManager
    private let refineConfigManager: ServiceConfigManager
    private let dictationProvider: any VoiceDictationProvider
    private let audioHolder: BackgroundAudioHolder
    private let isBackgroundHostHolding: @MainActor () -> Bool
    private let isBackgroundHostBusy: @MainActor () -> Bool

    private var token: UUID?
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
        audioHolder: BackgroundAudioHolder = BackgroundAudioHolder(),
        isBackgroundHostHolding: @escaping @MainActor () -> Bool = { false },
        isBackgroundHostBusy: @escaping @MainActor () -> Bool = { false },
        connectionTester: any VoiceConnectionTester = GeminiVoiceConnectionTester(),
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
        self.audioHolder = audioHolder
        self.isBackgroundHostHolding = isBackgroundHostHolding
        self.isBackgroundHostBusy = isBackgroundHostBusy
        self.dictationProvider = dictationProvider ?? AppleOnDeviceDictationSession.makeProvider(connectionTester: connectionTester)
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
        if isBackgroundHostBusy() {
            isErrorMessage = false
            message = "Keyboard dictation is currently in progress."
            return
        }

        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        let trimmedDraft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldEdit = editingDraft && !trimmedDraft.isEmpty && config.engine.supportsVoiceEditing

        var apiKey: String? = nil
        if config.engine.requiresNetwork {
            apiKey = voiceConfigManager.effectiveAPIKey(
                sharedRefineKey: refineConfigManager.effectiveAPIKey()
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
            await beginUnifiedCapture(id: id, session: session)
        }
    }

    private func beginUnifiedCapture(id: UUID, session: any VoiceDictationSession) async {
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

        do {
            try await audioHolder.beginCapture(maxDurationSeconds: Self.maxRecordingSeconds) { [weak self] level, streamChunk in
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
        } catch {
            cancel("Could not start microphone capture. Check permissions and try again.", isError: true)
            return
        }

        guard token == id, sessionStartError == nil else {
            _ = await audioHolder.endCapture(releaseAfter: !isBackgroundHostHolding())
            return
        }
        phase = .recording
        startElapsedTimer(id: id)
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
        audioLevel = 0

        guard let session = activeSession, let config = activeConfig else {
            reset()
            return
        }
        activeSession = nil
        let sourceTextToEdit = activeSourceTextForEdit
        let pendingStartTask = sessionStartTask
        sessionStartTask = nil
        let releaseAudioAfter = !isBackgroundHostHolding()

        phase = .transcribing
        message = nil
        isErrorMessage = false

        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            let (leftoverChunk, totalSamples) = await self.audioHolder.endCapture(releaseAfter: releaseAudioAfter)
            let duration = VoiceAudioFormat.durationSeconds(sampleCount: totalSamples)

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
                self.lastProviderBadge = sourceTextToEdit != nil ? "Gemini Voice Edit" : config.engine.shortBadge
                self.lastLatencyMs = config.engine.requiresNetwork ? result.latencyMilliseconds : nil
                self.isErrorMessage = false
                self.reset()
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

    private func reset() {
        let wasCapturing = (phase == .recording || phase == .authorizing)
        let releaseAudioAfter = !isBackgroundHostHolding()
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
        if wasCapturing && !isBackgroundHostBusy() {
            let holder = audioHolder
            Task {
                _ = await holder.endCapture(releaseAfter: releaseAudioAfter)
            }
        }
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
