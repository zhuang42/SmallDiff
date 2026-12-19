import AVFoundation
import Foundation
import SmallDiffCore

/// Container-app background dictation host for Route A (no app-switching iOS keyboard dictation).
///
/// Lifecycle:
/// 1. User taps "Enable SayKey Mic" in the keyboard once (`smalldiff://dictate`), opening SmallDiff
///    and calling `activate(fromKeyboardLaunch: true)`.
/// 2. `BackgroundAudioHolder` arms `.playAndRecord + .mixWithOthers` with a zero-CPU idle tap,
///    keeping the app alive in the background while the user taps `◀ Back` to return to their app.
/// 3. From any app, tapping Speak/Stop/Cancel in SmallDiff Keyboard writes `command.json` + posts
///    a Darwin signal. `SayKeyDictationHost` starts `VoiceDictationSession` (Gemini Live 1 or
///    Apple `SpeechAnalyzer`) at t=0ms, streams live partial captions + RMS levels to `state.json`,
///    and publishes the final transcript for instant auto-insertion in the keyboard.
/// 4. After 5 minutes of inactivity (or when the user taps Stop in the app), `end()` cleanly
///    releases the microphone and clears the orange indicator.
@MainActor
final class SayKeyDictationHost: ObservableObject {
    nonisolated static let defaultHeartbeatIntervalSeconds: TimeInterval = 1.5
    nonisolated static let defaultHeartbeatTTLSeconds: TimeInterval = 4.5
    nonisolated static let defaultIdleTimeoutSeconds: TimeInterval = 5 * 60
    nonisolated static let defaultResultRetentionSeconds: TimeInterval = 15
    nonisolated static let maxRecordingSeconds: Int = 60
    nonisolated static let audioLevelPublishIntervalSeconds: TimeInterval = 0.1

    @Published private(set) var phase: SayKeyHostState.Phase = .off
    @Published private(set) var idleExpiresAt: Date?
    @Published private(set) var livePartialText: String = ""
    @Published private(set) var lastTranscriptPreview: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var showReturnToAppBanner: Bool = false
    @Published var pendingCloudConsentDestination: String?

    var isSessionActive: Bool {
        phase != .off
    }

    var isActivelyRecordingOrProcessing: Bool {
        phase == .recording || phase == .processing
    }

    private let voiceConfigManager: VoiceConfigManager
    private let refineConfigManager: ServiceConfigManager
    private let channel: SayKeyBridgeChannel
    let audioHolder: BackgroundAudioHolder
    private let dictationProvider: any VoiceDictationProvider
    private let requestMicPermission: @Sendable () async -> Bool
    private let idleTimeoutSeconds: TimeInterval
    private let heartbeatIntervalSeconds: TimeInterval
    private let heartbeatTTLSeconds: TimeInterval
    private let resultRetentionSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private let enableDarwinObserver: Bool

    private var lastProcessedCommandID: Int64 = 0
    private var currentResultID: Int64 = 0
    private var currentResultText: String?
    private var currentResultTimestamp: TimeInterval?
    private var currentAudioLevel: Float = 0
    private var lastAudioLevelPublishAt: TimeInterval = 0
    private var currentElapsedSeconds: Int = 0
    private var currentIsVoiceEdit: Bool = false
    private var currentErrorMessage: String?
    private var currentNeedsCloudConsent: Bool = false
    private var currentEngineBadge: String

    private var activeTurnID: UUID?
    private var activeSession: (any VoiceDictationSession)?
    private var activeConfig: VoiceServiceConfig?
    private var sessionStartTask: Task<Void, Never>?
    private var sessionStartError: VoiceError?
    private var finishTask: Task<Void, Never>?
    private var elapsedTimerTask: Task<Void, Never>?
    private var liveFinalizedSoFar: String = ""

    private var heartbeatTask: Task<Void, Never>?
    private var commandObserver: DarwinSignalObserver?
    private var ackObserver: DarwinSignalObserver?

    init(
        voiceConfigManager: VoiceConfigManager,
        refineConfigManager: ServiceConfigManager,
        channel: SayKeyBridgeChannel = .shared,
        audioHolder: BackgroundAudioHolder = BackgroundAudioHolder(),
        dictationProvider: (any VoiceDictationProvider)? = nil,
        requestMicPermission: @escaping @Sendable () async -> Bool = {
            await AVAudioApplication.requestRecordPermission()
        },
        idleTimeoutSeconds: TimeInterval = SayKeyDictationHost.defaultIdleTimeoutSeconds,
        heartbeatIntervalSeconds: TimeInterval = SayKeyDictationHost.defaultHeartbeatIntervalSeconds,
        heartbeatTTLSeconds: TimeInterval = SayKeyDictationHost.defaultHeartbeatTTLSeconds,
        resultRetentionSeconds: TimeInterval = SayKeyDictationHost.defaultResultRetentionSeconds,
        now: @escaping @Sendable () -> Date = { Date() },
        enableDarwinObserver: Bool = true,
        initialPhase: SayKeyHostState.Phase = .off,
        initialShowReturnBanner: Bool = false,
        initialIdleExpiresAt: Date? = nil
    ) {
        self.voiceConfigManager = voiceConfigManager
        self.refineConfigManager = refineConfigManager
        self.channel = channel
        self.audioHolder = audioHolder
        self.dictationProvider = dictationProvider ?? AppleOnDeviceDictationSession.makeProvider()
        self.requestMicPermission = requestMicPermission
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.heartbeatIntervalSeconds = heartbeatIntervalSeconds
        self.heartbeatTTLSeconds = heartbeatTTLSeconds
        self.resultRetentionSeconds = resultRetentionSeconds
        self.now = now
        self.enableDarwinObserver = enableDarwinObserver
        self.currentEngineBadge = voiceConfigManager.activeConfig.engine.shortBadge
        self.phase = initialPhase
        self.showReturnToAppBanner = initialShowReturnBanner
        self.idleExpiresAt = initialIdleExpiresAt

        self.audioHolder.onCaptureInterrupted = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.handleAudioInterrupted(reason: reason)
            }
        }
        self.audioHolder.onSessionLost = { [weak self] reason in
            Task { @MainActor [weak self] in
                await self?.end(reason: reason)
            }
        }
    }

    deinit {
        heartbeatTask?.cancel()
        elapsedTimerTask?.cancel()
        sessionStartTask?.cancel()
        finishTask?.cancel()
        commandObserver?.invalidate()
        ackObserver?.invalidate()
    }

    // MARK: - Public Lifecycle

    /// Arms the background audio session so the keyboard can record directly without switching apps.
    func activate(fromKeyboardLaunch: Bool = false) async {
        voiceConfigManager.reloadFromStorage()
        refineConfigManager.reloadFromStorage()
        currentEngineBadge = voiceConfigManager.activeConfig.engine.shortBadge
        statusMessage = nil

        if phase != .off {
            renewIdleTimerIfActive()
            if fromKeyboardLaunch {
                showReturnToAppBanner = true
            }
            publishState(notify: true)
            return
        }

        let granted = await requestMicPermission()
        guard granted else {
            statusMessage = "Allow microphone access in iOS Settings to enable SayKey keyboard voice."
            currentErrorMessage = statusMessage
            currentNeedsCloudConsent = false
            phase = .off
            channel.writeState(.off(engineBadge: currentEngineBadge), notify: true)
            return
        }

        do {
            try await audioHolder.hold()
        } catch {
            statusMessage = "Could not arm microphone session. Try again when no call is active."
            currentErrorMessage = statusMessage
            phase = .off
            channel.writeState(.off(engineBadge: currentEngineBadge), notify: true)
            return
        }

        // Ignore any stale command file left on disk from an earlier session.
        lastProcessedCommandID = channel.readCommand()?.id ?? 0
        currentResultID = max(channel.readState()?.resultID ?? 0, channel.readAck()?.resultID ?? 0)
        currentResultText = nil
        currentResultTimestamp = nil
        currentErrorMessage = nil
        currentNeedsCloudConsent = false
        livePartialText = ""
        currentAudioLevel = 0
        currentElapsedSeconds = 0
        currentIsVoiceEdit = false
        showReturnToAppBanner = fromKeyboardLaunch
        phase = .ready
        resetIdleDeadline()

        startObserversAndHeartbeat()
        publishState(notify: true)
    }

    /// Cleanly releases background audio keepalive and marks keyboard dictation `.off`.
    func end(reason: String? = nil) async {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        commandObserver?.invalidate()
        commandObserver = nil
        ackObserver?.invalidate()
        ackObserver = nil

        await cancelActiveTurn(releaseAudioAfter: false)
        await audioHolder.release()

        phase = .off
        idleExpiresAt = nil
        showReturnToAppBanner = false
        livePartialText = ""
        currentAudioLevel = 0
        currentElapsedSeconds = 0
        currentIsVoiceEdit = false
        currentResultText = nil
        currentResultTimestamp = nil
        currentErrorMessage = nil
        currentNeedsCloudConsent = false
        statusMessage = reason

        channel.clearSessionFiles(engineBadge: currentEngineBadge)
    }

    /// Extends the 5-minute idle timer whenever the user foregrounds SmallDiff while armed.
    func renewIdleTimerIfActive() {
        guard phase != .off else { return }
        voiceConfigManager.reloadFromStorage()
        refineConfigManager.reloadFromStorage()
        currentEngineBadge = voiceConfigManager.activeConfig.engine.shortBadge
        resetIdleDeadline()
        publishState(notify: false)
    }

    /// Opens the one-time external cloud speech consent sheet (triggered via `smalldiff://consent`).
    func presentCloudConsentIfNeeded() {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        if config.engine.requiresNetwork && voiceConfigManager.requiresConsent(for: config) {
            pendingCloudConsentDestination = "\(config.displayDestination) (\(config.modelName))"
        } else {
            pendingCloudConsentDestination = nil
            Task { await activate(fromKeyboardLaunch: true) }
        }
    }

    func approveCloudConsent() async {
        voiceConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        if let origin = config.originKey {
            voiceConfigManager.recordConsent(forOrigin: origin)
        }
        pendingCloudConsentDestination = nil
        currentNeedsCloudConsent = false
        currentErrorMessage = nil
        if phase == .off {
            await activate(fromKeyboardLaunch: true)
        } else {
            phase = .ready
            showReturnToAppBanner = true
            resetIdleDeadline()
            publishState(notify: true)
        }
    }

    func switchToAppleOnDeviceAndArm() async {
        voiceConfigManager.reloadFromStorage()
        let offline = VoiceEngineKind.appleOnDevice.defaultConfig(preserving: voiceConfigManager.activeConfig)
        try? voiceConfigManager.save(config: offline)
        currentEngineBadge = offline.engine.shortBadge
        pendingCloudConsentDestination = nil
        currentNeedsCloudConsent = false
        currentErrorMessage = nil
        if phase == .off {
            await activate(fromKeyboardLaunch: true)
        } else {
            phase = .ready
            showReturnToAppBanner = true
            resetIdleDeadline()
            publishState(notify: true)
        }
    }

    func dismissCloudConsent() {
        pendingCloudConsentDestination = nil
    }

    // MARK: - Command & Ack Handling (Directly Testable)

    func pollPendingCommandIfNeeded() {
        guard phase != .off else { return }
        guard let command = channel.readCommand(),
              command.id > lastProcessedCommandID else {
            return
        }
        handleCommand(command)
    }

    func handleIncomingAck() {
        guard phase != .off else { return }
        reapConsumedOrExpiredResultIfNeeded()
    }

    func tickHeartbeat() async {
        guard phase != .off else { return }

        reapConsumedOrExpiredResultIfNeeded()

        if !isActivelyRecordingOrProcessing,
           let expiresAt = idleExpiresAt,
           now() >= expiresAt {
            await end(reason: "Keyboard mic auto-paused after 5 min idle.")
            return
        }

        pollPendingCommandIfNeeded()

        if phase != .off {
            publishState(notify: false)
        }
    }

    func handleCommand(_ command: SayKeyCommand) {
        guard phase != .off else { return }
        guard command.id > lastProcessedCommandID else { return }
        lastProcessedCommandID = command.id
        resetIdleDeadline()

        switch command.action {
        case .start:
            Task { await startTurn(from: command) }
        case .stop:
            Task { await stopActiveTurn() }
        case .cancel:
            Task {
                await cancelActiveTurn(releaseAudioAfter: false)
                if phase != .off {
                    phase = .ready
                    livePartialText = ""
                    currentAudioLevel = 0
                    currentElapsedSeconds = 0
                    currentIsVoiceEdit = false
                    currentErrorMessage = nil
                    currentNeedsCloudConsent = false
                    publishState(notify: true)
                }
            }
        }
    }

    // MARK: - Recording Turn Pipeline

    private func startTurn(from command: SayKeyCommand) async {
        await cancelActiveTurn(releaseAudioAfter: false)
        guard phase != .off else { return }

        voiceConfigManager.reloadFromStorage()
        refineConfigManager.reloadFromStorage()
        let config = voiceConfigManager.activeConfig
        currentEngineBadge = config.engine.shortBadge

        var apiKey: String? = nil
        if config.engine.requiresNetwork {
            apiKey = voiceConfigManager.effectiveAPIKey(
                sharedRefineKey: refineConfigManager.effectiveAPIKey()
            )
            if let url = config.normalizedBaseURL,
               EndpointTrust.classify(url: url) == .external,
               (apiKey?.isEmpty ?? true) {
                failTurn(
                    message: VoiceError.missingAPIKey(config.engine.displayName).userMessage,
                    needsCloudConsent: false
                )
                return
            }

            // INV-06: Never send audio to an unapproved external cloud host.
            if voiceConfigManager.requiresConsent(for: config) {
                failTurn(
                    message: "Approve cloud speech once in SmallDiff before dictating.",
                    needsCloudConsent: true
                )
                return
            }
        }

        let trimmedSelected = command.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceTextToEdit: String? = {
            guard let trimmedSelected, !trimmedSelected.isEmpty, config.engine.supportsVoiceEditing else {
                return nil
            }
            return trimmedSelected
        }()

        // Distill privacy-safe local vocabulary hints from the bounded pre-cursor suffix / selection.
        let contextMaterial = [command.contextBefore, sourceTextToEdit]
            .compactMap { $0 }
            .joined(separator: " ")
        let liveTerms = AppleNaturalLanguageVocabulary.extractTerms(from: contextMaterial, limit: 40)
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
            locale: command.locale
        )

        let session: any VoiceDictationSession
        do {
            session = try dictationProvider.makeSession(request: request)
        } catch let voiceError as VoiceError {
            failTurn(message: voiceError.userMessage, needsCloudConsent: false)
            return
        } catch {
            failTurn(message: error.localizedDescription, needsCloudConsent: false)
            return
        }

        let turnID = UUID()
        activeTurnID = turnID
        activeSession = session
        activeConfig = config
        sessionStartError = nil
        liveFinalizedSoFar = ""
        livePartialText = ""
        currentAudioLevel = 0
        currentElapsedSeconds = 0
        currentIsVoiceEdit = (sourceTextToEdit != nil)
        currentErrorMessage = nil
        currentNeedsCloudConsent = false
        currentResultText = nil
        currentResultTimestamp = nil
        lastAudioLevelPublishAt = 0

        // Start session handshake in parallel with zero-latency PCM16 capture so opening syllables never clip.
        sessionStartTask = Task { [weak self] in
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
                    Task {
                        await self.cancelActiveTurn(releaseAudioAfter: false)
                        self.failTurn(message: voiceError.userMessage, needsCloudConsent: false)
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.activeTurnID == turnID else { return }
                    let mapped = VoiceError.webSocketError(error.localizedDescription)
                    self.sessionStartError = mapped
                    Task {
                        await self.cancelActiveTurn(releaseAudioAfter: false)
                        self.failTurn(message: mapped.userMessage, needsCloudConsent: false)
                    }
                }
            }
        }

        do {
            try await audioHolder.beginCapture(maxDurationSeconds: Self.maxRecordingSeconds) { [weak self] level, chunk in
                Task { @MainActor [weak self] in
                    self?.handleCapturedAudio(level: level, chunk: chunk, turnID: turnID)
                }
            }
        } catch {
            await cancelActiveTurn(releaseAudioAfter: false)
            failTurn(message: "Could not start microphone capture.", needsCloudConsent: false)
            return
        }

        guard activeTurnID == turnID, sessionStartError == nil else {
            return
        }

        phase = .recording
        publishState(notify: true)
        startElapsedTimer(turnID: turnID)
    }

    private func handleCapturedAudio(level: Float, chunk: Data?, turnID: UUID) {
        guard activeTurnID == turnID, phase == .recording else { return }

        currentAudioLevel = (currentAudioLevel * 0.45) + (level * 0.55)
        if let chunk, let session = activeSession {
            Task {
                await session.feedPCM16(chunk)
            }
        }

        let currentTimestamp = now().timeIntervalSince1970
        if currentTimestamp - lastAudioLevelPublishAt >= Self.audioLevelPublishIntervalSeconds {
            lastAudioLevelPublishAt = currentTimestamp
            publishState(notify: true)
        }
    }

    private func handleStreamEvent(_ event: VoiceStreamEvent, turnID: UUID) {
        guard activeTurnID == turnID else { return }
        switch event {
        case .connected, .turnComplete, .goAway:
            break
        case .interim(let partial):
            let clean = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentIsVoiceEdit {
                livePartialText = clean
            } else if liveFinalizedSoFar.isEmpty {
                livePartialText = clean
            } else if clean.isEmpty {
                livePartialText = liveFinalizedSoFar
            } else {
                livePartialText = liveFinalizedSoFar + " " + clean
            }
            publishState(notify: true)
        case .finalized(let finalText, _, _):
            liveFinalizedSoFar = finalText
            if !currentIsVoiceEdit {
                livePartialText = finalText
                publishState(notify: true)
            }
        }
    }

    private func stopActiveTurn() async {
        guard phase == .recording, let turnID = activeTurnID else { return }
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil

        let (leftoverChunk, totalSamples) = await audioHolder.endCapture(releaseAfter: false)
        currentAudioLevel = 0
        let duration = VoiceAudioFormat.durationSeconds(sampleCount: totalSamples)

        guard activeTurnID == turnID, let session = activeSession, let config = activeConfig else {
            phase = .ready
            publishState(notify: true)
            return
        }

        let pendingStart = sessionStartTask
        sessionStartTask = nil
        activeSession = nil
        let wasVoiceEdit = currentIsVoiceEdit

        phase = .processing
        publishState(notify: true)

        finishTask = Task { [weak self] in
            guard let self else { return }
            if let pendingStart {
                await pendingStart.value
            }
            guard !Task.isCancelled, self.activeTurnID == turnID else { return }
            if let startError = self.sessionStartError {
                self.finishTurnStateReset()
                self.failTurn(message: startError.userMessage, needsCloudConsent: false)
                return
            }

            if let leftover = leftoverChunk {
                await session.feedPCM16(leftover)
            }

            do {
                let result = try await session.finish(audioDurationSeconds: duration)
                guard !Task.isCancelled, self.activeTurnID == turnID else { return }

                let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.finishTurnStateReset()
                self.resetIdleDeadline()

                guard !trimmed.isEmpty else {
                    self.phase = .ready
                    self.publishState(notify: true)
                    return
                }

                self.currentResultID += 1
                self.currentResultText = trimmed
                self.currentResultTimestamp = self.now().timeIntervalSince1970
                self.currentEngineBadge = wasVoiceEdit ? "Gemini Voice Edit" : config.engine.shortBadge
                self.currentIsVoiceEdit = wasVoiceEdit
                self.currentErrorMessage = nil
                self.currentNeedsCloudConsent = false
                self.lastTranscriptPreview = trimmed
                self.phase = .done
                self.publishState(notify: true)
            } catch let voiceError as VoiceError {
                guard !Task.isCancelled, self.activeTurnID == turnID else { return }
                self.finishTurnStateReset()
                if voiceError == .cancelled {
                    self.phase = .ready
                    self.publishState(notify: true)
                } else {
                    self.failTurn(message: voiceError.userMessage, needsCloudConsent: false)
                }
            } catch {
                guard !Task.isCancelled, self.activeTurnID == turnID else { return }
                self.finishTurnStateReset()
                self.failTurn(message: error.localizedDescription, needsCloudConsent: false)
            }
        }
    }

    private func cancelActiveTurn(releaseAudioAfter: Bool) async {
        activeTurnID = nil
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
        sessionStartTask?.cancel()
        sessionStartTask = nil
        finishTask?.cancel()
        finishTask = nil
        sessionStartError = nil
        activeConfig = nil
        liveFinalizedSoFar = ""

        let session = activeSession
        activeSession = nil
        if let session {
            await session.cancel()
        }
        if audioHolder.isCurrentlyHeld {
            _ = await audioHolder.endCapture(releaseAfter: releaseAudioAfter)
        }
    }

    private func finishTurnStateReset() {
        activeTurnID = nil
        activeSession = nil
        activeConfig = nil
        sessionStartTask = nil
        sessionStartError = nil
        finishTask = nil
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
        liveFinalizedSoFar = ""
        livePartialText = ""
        currentAudioLevel = 0
        currentElapsedSeconds = 0
    }

    private func failTurn(message: String, needsCloudConsent: Bool) {
        currentErrorMessage = message
        currentNeedsCloudConsent = needsCloudConsent
        currentResultText = nil
        currentResultTimestamp = nil
        livePartialText = ""
        currentAudioLevel = 0
        currentElapsedSeconds = 0
        phase = .failed
        resetIdleDeadline()
        publishState(notify: true)
    }

    private func handleAudioInterrupted(reason: String) {
        guard isActivelyRecordingOrProcessing else { return }
        Task {
            await cancelActiveTurn(releaseAudioAfter: false)
            guard phase != .off else { return }
            failTurn(message: reason, needsCloudConsent: false)
        }
    }

    private func startElapsedTimer(turnID: UUID) {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = Task { [weak self] in
            for second in 1...Self.maxRecordingSeconds {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.activeTurnID == turnID, self.phase == .recording else {
                    return
                }
                self.currentElapsedSeconds = second
                self.publishState(notify: true)
                if second == Self.maxRecordingSeconds {
                    await self.stopActiveTurn()
                    return
                }
            }
        }
    }

    // MARK: - Heartbeat & Result Retention Cleanup

    private func startObserversAndHeartbeat() {
        commandObserver?.invalidate()
        ackObserver?.invalidate()

        if enableDarwinObserver {
            commandObserver = DarwinSignalObserver(kind: .command) { [weak self] in
                self?.pollPendingCommandIfNeeded()
            }
            ackObserver = DarwinSignalObserver(kind: .ack) { [weak self] in
                self?.handleIncomingAck()
            }
        }

        heartbeatTask?.cancel()
        let interval = heartbeatIntervalSeconds
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                await self.tickHeartbeat()
            }
        }
    }

    private func reapConsumedOrExpiredResultIfNeeded() {
        guard currentResultText != nil else { return }
        let ackedID = channel.readAck()?.resultID ?? 0
        let nowEpoch = now().timeIntervalSince1970
        let expired = (currentResultTimestamp.map { nowEpoch - $0 >= resultRetentionSeconds } ?? true)
        guard ackedID >= currentResultID || expired else { return }

        currentResultText = nil
        currentResultTimestamp = nil
        currentIsVoiceEdit = false
        if phase == .done {
            phase = .ready
        }
        publishState(notify: true)
    }

    private func resetIdleDeadline() {
        idleExpiresAt = now().addingTimeInterval(idleTimeoutSeconds)
    }

    private func publishState(notify: Bool) {
        let nowEpoch = now().timeIntervalSince1970
        let state = SayKeyHostState(
            phase: phase,
            aliveUntil: phase == .off ? 0 : nowEpoch + heartbeatTTLSeconds,
            idleExpiresAt: idleExpiresAt?.timeIntervalSince1970,
            commandID: lastProcessedCommandID,
            audioLevel: currentAudioLevel,
            elapsedSeconds: currentElapsedSeconds,
            partialText: livePartialText,
            resultID: currentResultID,
            resultText: currentResultText,
            resultTimestamp: currentResultTimestamp,
            engineBadge: currentEngineBadge,
            isVoiceEdit: currentIsVoiceEdit,
            errorMessage: currentErrorMessage,
            needsCloudConsent: currentNeedsCloudConsent
        )
        channel.writeState(state, notify: notify)
    }
}
