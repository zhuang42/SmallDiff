import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Zero-dependency Apple-native Bidirectional WebSocket client for Google's
/// `gemini-transcribe-live-1` (`BidiGenerateContent` Live API).
///
/// Protocol guarantees implemented:
/// - Ephemeral `URLSessionConfiguration.ephemeral` (no cookies or disk cache).
/// - Exact `setup` handshake (`models/gemini-transcribe-live-1`, `responseModalities: ["TEXT"]`,
///   `realtimeInputConfig.automaticActivityDetection.disabled: true`, `inputAudioTranscription`
///   with `SMART` / `VERBATIM`, up to 1,000 zero-cost `customVocabulary` terms, and optional
///   `sourceText` ≤ 64 KiB for single-pass voice editing).
/// - Buffers early 16 kHz mono PCM16 chunks captured before `setupComplete` arrives, then sends
///   `activityStart` and flushes buffered audio in order so the opening syllable is never clipped.
/// - Dual-channel parsing: `interimInputTranscription` emits live `.interim` previews ONLY and
///   never mutates the finalized text buffer; `inputTranscription` REPLACES the buffer in `SMART`
///   mode (preventing duplicate concatenation and cleanly honoring full deletion when `text` is
///   omitted) and APPENDS in `VERBATIM` mode.
public actor GeminiLiveTranscribeSession {
    public static let maxSourceTextBytes: Int = 65_536
    public static let bidiWebSocketPath = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    private let config: VoiceServiceConfig
    private let apiKey: String?
    private let sourceText: String?
    private let contextTerms: [String]
    private let onEvent: @Sendable (VoiceStreamEvent) -> Void

    private var urlSession: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    private var startedAt: Date?
    private var isSetupComplete = false
    private var isActivityStarted = false
    private var isClosed = false
    private var terminalError: VoiceError?

    private var pendingAudioChunks: [Data] = []
    private var latestInterimText: String = ""
    private var finalizedBuffer: String = ""
    private var hasReceivedFinalized = false
    private var detectedLanguages: [String] = []
    private var isTurnComplete = false

    private var setupContinuations: [CheckedContinuation<Void, Error>] = []
    private var turnContinuations: [CheckedContinuation<Void, Error>] = []

    public init(
        config: VoiceServiceConfig,
        apiKey: String?,
        sourceText: String? = nil,
        contextTerms: [String] = [],
        onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void = { _ in }
    ) {
        self.config = config
        self.apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceText = sourceText
        self.contextTerms = contextTerms
        self.onEvent = onEvent
    }

    // MARK: - Public Lifecycle

    /// Builds the BidiGenerateContent WebSocket URL from a base HTTP(S) URL.
    public static func makeWebSocketURL(baseURL: URL, apiKey: String?) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw VoiceError.invalidConfiguration("Invalid Gemini Live base URL.")
        }
        let scheme = (components.scheme ?? "https").lowercased()
        switch scheme {
        case "https", "wss":
            components.scheme = "wss"
        case "http", "ws":
            components.scheme = "ws"
        default:
            throw VoiceError.invalidConfiguration("Unsupported scheme for Gemini Live WebSocket: \(scheme)")
        }

        if !components.path.contains("BidiGenerateContent") {
            let trimmedPath = components.path.hasSuffix("/")
                ? String(components.path.dropLast())
                : components.path
            components.path = trimmedPath + bidiWebSocketPath
        }

        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            var items = components.queryItems ?? []
            if !items.contains(where: { $0.name == "key" }) {
                items.append(URLQueryItem(name: "key", value: key))
            }
            components.queryItems = items
        }

        guard let wsURL = components.url else {
            throw VoiceError.invalidConfiguration("Could not construct Gemini Live WebSocket URL.")
        }
        return wsURL
    }

    /// Builds the exact Gemini Live `setup` JSON dictionary for testability and inspection.
    public static func makeSetupPayload(
        config: VoiceServiceConfig,
        sourceText: String?,
        contextTerms: [String]
    ) throws -> [String: Any] {
        if let sourceText, sourceText.utf8.count > maxSourceTextBytes {
            throw VoiceError.sourceTextTooLarge(maxBytes: maxSourceTextBytes)
        }

        let trimmedModel = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw VoiceError.invalidConfiguration("Enter a Gemini Live model name (e.g. gemini-transcribe-live-1).")
        }
        let normalizedModel = trimmedModel.hasPrefix("models/") ? trimmedModel : "models/\(trimmedModel)"

        var transcription: [String: Any] = [
            "mode": config.transcriptionMode == .smart ? "SMART" : "VERBATIM"
        ]

        // Omit `languageCodes` to enable automatic 88-language intra-sentence ZH+EN code-switching.
        let customVocab = config.cloudApprovedKeywords(mergingContextTerms: contextTerms, limit: 1_000)
        if !customVocab.isEmpty {
            transcription["customVocabulary"] = customVocab
        }

        if config.transcriptionMode == .smart,
           let sourceText,
           !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            transcription["sourceText"] = sourceText
        }

        return [
            "setup": [
                "model": normalizedModel,
                "generationConfig": [
                    "responseModalities": ["TEXT"]
                ],
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "disabled": true
                    ]
                ],
                "inputAudioTranscription": transcription
            ]
        ]
    }

    /// Opens the WebSocket connection and immediately sends the `setup` frame.
    /// Does not block audio capture: callers may stream PCM chunks via `sendPCM16Chunk(_:)` immediately,
    /// and they will be buffered until `setupComplete` + `activityStart` finish.
    public func startConnection() async throws {
        guard !isClosed else { throw VoiceError.cancelled }
        let baseURL = try config.validatedURL()
        let locality = EndpointTrust.classify(url: baseURL)
        if locality == .external && (apiKey == nil || apiKey?.isEmpty == true) {
            throw VoiceError.missingAPIKey(config.engine.displayName)
        }

        let setupPayload = try Self.makeSetupPayload(
            config: config,
            sourceText: sourceText,
            contextTerms: contextTerms
        )
        let setupData = try JSONSerialization.data(withJSONObject: setupPayload)
        guard let setupJSON = String(data: setupData, encoding: .utf8) else {
            throw VoiceError.invalidConfiguration("Failed to encode Gemini Live setup frame.")
        }

        let wsURL = try Self.makeWebSocketURL(baseURL: baseURL, apiKey: apiKey)
        var request = URLRequest(url: wsURL)
        request.timeoutInterval = max(10, config.timeoutSeconds)
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        sessionConfig.urlCache = nil
        sessionConfig.httpCookieStorage = nil
        sessionConfig.timeoutIntervalForRequest = max(15, config.timeoutSeconds)
        sessionConfig.timeoutIntervalForResource = max(60, config.timeoutSeconds * 4)

        let session = URLSession(configuration: sessionConfig)
        let wsTask = session.webSocketTask(with: request)

        self.urlSession = session
        self.webSocketTask = wsTask
        self.startedAt = Date()

        wsTask.resume()

        // Start receive loop BEFORE awaiting setupComplete so no server frame is missed.
        self.receiveTask = Task { [weak self] in
            await Self.runReceiveLoop(wsTask: wsTask, owner: self)
        }

        do {
            try await wsTask.send(.string(setupJSON))
        } catch {
            let mapped = Self.mapTransportError(error)
            failAllPending(with: mapped)
            teardownSocket(code: .abnormalClosure)
            throw mapped
        }
    }

    /// Waits until the server confirms `setupComplete` (with timeout).
    public func waitForSetupComplete(timeoutSeconds: TimeInterval = 8.0) async throws {
        if isSetupComplete { return }
        if let terminalError { throw terminalError }
        if isClosed { throw VoiceError.cancelled }

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.5, timeoutSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.handleTimeoutIfSetupIncomplete()
        }
        defer { timeoutTask.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if isSetupComplete {
                continuation.resume()
            } else if let terminalError {
                continuation.resume(throwing: terminalError)
            } else if isClosed {
                continuation.resume(throwing: VoiceError.cancelled)
            } else {
                setupContinuations.append(continuation)
            }
        }
    }

    /// Streams raw 16 kHz mono 16-bit signed little-endian PCM bytes.
    /// Automatically buffers chunks until `setupComplete` + `activityStart` have completed.
    public func sendPCM16Chunk(_ pcmData: Data) async {
        guard !pcmData.isEmpty, !isClosed, terminalError == nil else { return }

        if !isSetupComplete || !isActivityStarted {
            pendingAudioChunks.append(pcmData)
            return
        }

        await sendAudioFrame(pcmData)
    }

    /// Signals `activityEnd` (Push-to-Talk stop) and awaits the finalized `inputTranscription` + `turnComplete`.
    public func finishTurn(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isClosed else { throw VoiceError.cancelled }
        if let terminalError { throw terminalError }

        // Ensure setupComplete + activityStart + any buffered opening chunks are sent before activityEnd!
        if !isSetupComplete {
            try await waitForSetupComplete(timeoutSeconds: min(config.timeoutSeconds, 8.0))
        }

        // Flush any straggler buffered chunks.
        if !pendingAudioChunks.isEmpty {
            let chunks = pendingAudioChunks
            pendingAudioChunks.removeAll()
            for chunk in chunks {
                await sendAudioFrame(chunk)
            }
        }

        let activityEndFrame = #"{"realtimeInput":{"activityEnd":{}}}"#
        if let wsTask = webSocketTask {
            do {
                try await wsTask.send(.string(activityEndFrame))
            } catch {
                let mapped = Self.mapTransportError(error)
                failAllPending(with: mapped)
                teardownSocket(code: .abnormalClosure)
                throw mapped
            }
        }

        // Wait for `turnComplete` (or server finalization).
        if !isTurnComplete {
            let waitLimit = min(max(config.timeoutSeconds, 8.0), 15.0)
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(waitLimit * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.handleTimeoutIfTurnIncomplete()
            }
            defer { timeoutTask.cancel() }

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if isTurnComplete {
                    continuation.resume()
                } else if let terminalError {
                    continuation.resume(throwing: terminalError)
                } else if isClosed {
                    continuation.resume(throwing: VoiceError.cancelled)
                } else {
                    turnContinuations.append(continuation)
                }
            }
        }

        teardownSocket(code: .normalClosure)

        let isVoiceEdit = config.transcriptionMode == .smart
            && (sourceText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)

        let finalText: String
        if hasReceivedFinalized {
            finalText = finalizedBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            finalText = latestInterimText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if !isVoiceEdit && finalText.isEmpty {
            throw VoiceError.emptyTranscript
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))
        return VoiceTranscriptionResult(
            text: finalText,
            detectedLanguages: detectedLanguages,
            latencyMilliseconds: latencyMs,
            providerLabel: config.engine.displayName,
            audioDurationSeconds: audioDurationSeconds
        )
    }

    /// Cancels the live stream immediately and discards any in-flight responses.
    public func cancel() {
        guard !isClosed else { return }
        isClosed = true
        failAllPending(with: .cancelled)
        teardownSocket(code: .goingAway)
    }

    // MARK: - Internal Receive & Frame Handling

    private static func runReceiveLoop(
        wsTask: URLSessionWebSocketTask,
        owner: GeminiLiveTranscribeSession?
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await wsTask.receive()
                guard let owner else { return }
                await owner.handleWebSocketMessage(message)
            } catch {
                guard let owner else { return }
                await owner.handleReceiveError(error)
                return
            }
        }
    }

    private func handleWebSocketMessage(_ message: URLSessionWebSocketTask.Message) async {
        guard !isClosed else { return }

        let payloadData: Data
        switch message {
        case .string(let text):
            payloadData = Data(text.utf8)
        case .data(let data):
            payloadData = data
        @unknown default:
            return
        }

        guard let root = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return
        }

        // 1. Server error envelope
        if let errorObj = root["error"] as? [String: Any] {
            let code = errorObj["code"] as? Int
            let msg = (errorObj["message"] as? String) ?? "Gemini Live returned an error."
            let mapped: VoiceError
            if code == 401 || code == 403 {
                mapped = .unauthorized(msg)
            } else {
                mapped = .webSocketError(msg)
            }
            failAllPending(with: mapped)
            teardownSocket(code: .abnormalClosure)
            return
        }

        // 2. Handshake confirmation: `setupComplete`
        if root["setupComplete"] != nil {
            isSetupComplete = true
            onEvent(.connected)
            await beginActivityAndFlushPendingAudio()
            resumeSetupContinuations()
        }

        // 3. Session time-limit warning: `goAway`
        if let goAway = root["goAway"] as? [String: Any] {
            let timeLeft = goAway["timeLeft"] as? String
            onEvent(.goAway(timeLeft))
        }

        // 4. Dual-channel `serverContent`
        if let serverContent = root["serverContent"] as? [String: Any] {
            // Speculative interim channel — NEVER mutates `finalizedBuffer`!
            if let interim = serverContent["interimInputTranscription"] as? [String: Any],
               let text = interim["text"] as? String {
                latestInterimText = text
                onEvent(.interim(text))
            }

            // Authoritative finalized channel
            if let finalized = serverContent["inputTranscription"] as? [String: Any] {
                let text = (finalized["text"] as? String) ?? ""
                let langs = extractLanguages(from: finalized)
                if !langs.isEmpty {
                    detectedLanguages = langs
                }
                hasReceivedFinalized = true

                if config.transcriptionMode == .smart {
                    // CRITICAL: SMART mode emits the FULL cumulative/edited string -> REPLACE buffer.
                    finalizedBuffer = text
                    onEvent(.finalized(text: finalizedBuffer, isCumulativeReplacement: true, detectedLanguages: detectedLanguages))
                } else {
                    // VERBATIM mode emits segment deltas -> APPEND cleanly.
                    finalizedBuffer = Self.appendVerbatimSegment(existing: finalizedBuffer, segment: text)
                    onEvent(.finalized(text: finalizedBuffer, isCumulativeReplacement: false, detectedLanguages: detectedLanguages))
                }
            }

            let completed = (serverContent["turnComplete"] as? Bool == true)
                || (serverContent["generationComplete"] as? Bool == true)
            if completed {
                isTurnComplete = true
                onEvent(.turnComplete)
                resumeTurnContinuations()
            }
        }
    }

    private func beginActivityAndFlushPendingAudio() async {
        guard !isClosed, !isActivityStarted, let wsTask = webSocketTask else { return }
        let activityStartFrame = #"{"realtimeInput":{"activityStart":{}}}"#
        do {
            try await wsTask.send(.string(activityStartFrame))
            isActivityStarted = true
        } catch {
            let mapped = Self.mapTransportError(error)
            failAllPending(with: mapped)
            teardownSocket(code: .abnormalClosure)
            return
        }

        let queued = pendingAudioChunks
        pendingAudioChunks.removeAll()
        for chunk in queued {
            await sendAudioFrame(chunk)
        }
    }

    private func sendAudioFrame(_ pcmData: Data) async {
        guard !isClosed, let wsTask = webSocketTask else { return }
        let frame: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "data": pcmData.base64EncodedString(),
                    "mimeType": "audio/pcm;rate=16000"
                ]
            ]
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: frame),
              let jsonString = String(data: encoded, encoding: .utf8) else {
            return
        }
        do {
            try await wsTask.send(.string(jsonString))
        } catch {
            let mapped = Self.mapTransportError(error)
            failAllPending(with: mapped)
            teardownSocket(code: .abnormalClosure)
        }
    }

    private func handleReceiveError(_ error: Error) {
        guard !isClosed else { return }
        if isTurnComplete {
            return
        }
        // If we already received a finalized transcript and the server closed cleanly right after,
        // treat it as turn completion rather than an error.
        if hasReceivedFinalized && !turnContinuations.isEmpty {
            isTurnComplete = true
            onEvent(.turnComplete)
            resumeTurnContinuations()
            return
        }
        let mapped = Self.mapTransportError(error)
        failAllPending(with: mapped)
        teardownSocket(code: .abnormalClosure)
    }

    private func handleTimeoutIfSetupIncomplete() {
        guard !isSetupComplete, !isClosed else { return }
        failAllPending(with: .timeout)
        teardownSocket(code: .abnormalClosure)
    }

    private func handleTimeoutIfTurnIncomplete() {
        guard !isTurnComplete, !isClosed else { return }
        if hasReceivedFinalized {
            isTurnComplete = true
            onEvent(.turnComplete)
            resumeTurnContinuations()
            return
        }
        failAllPending(with: .timeout)
        teardownSocket(code: .abnormalClosure)
    }

    private func resumeSetupContinuations() {
        let waiting = setupContinuations
        setupContinuations.removeAll()
        for cont in waiting {
            cont.resume()
        }
    }

    private func resumeTurnContinuations() {
        let waiting = turnContinuations
        turnContinuations.removeAll()
        for cont in waiting {
            cont.resume()
        }
    }

    private func failAllPending(with error: VoiceError) {
        if terminalError == nil {
            terminalError = error
        }
        let setupWaiting = setupContinuations
        setupContinuations.removeAll()
        for cont in setupWaiting {
            cont.resume(throwing: error)
        }

        let turnWaiting = turnContinuations
        turnContinuations.removeAll()
        for cont in turnWaiting {
            cont.resume(throwing: error)
        }
    }

    private func teardownSocket(code: URLSessionWebSocketTask.CloseCode) {
        isClosed = true
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: code, reason: nil)
        webSocketTask = nil
        urlSession?.finishTasksAndInvalidate()
        urlSession = nil
    }

    private func extractLanguages(from dict: [String: Any]) -> [String] {
        if let codes = dict["languageCodes"] as? [String], !codes.isEmpty {
            return codes
        }
        if let single = dict["languageCode"] as? String, !single.isEmpty {
            return [single]
        }
        return []
    }

    private static func appendVerbatimSegment(existing: String, segment: String) -> String {
        let cleanExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSegment = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSegment.isEmpty else { return cleanExisting }
        guard !cleanExisting.isEmpty else { return cleanSegment }

        // Avoid inserting an ASCII space between CJK characters or double spaces across pauses.
        let lastScalar = cleanExisting.unicodeScalars.last
        let firstScalar = cleanSegment.unicodeScalars.first
        if let lastScalar, let firstScalar,
           (isCJK(lastScalar) || isCJK(firstScalar)) {
            return cleanExisting + cleanSegment
        }
        return cleanExisting + " " + cleanSegment
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3000...0x303F, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    private static func mapTransportError(_ error: Error) -> VoiceError {
        if let voiceError = error as? VoiceError {
            return voiceError
        }
        if error is CancellationError {
            return .cancelled
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorCancelled {
                return .cancelled
            }
            if nsError.code == NSURLErrorTimedOut {
                return .timeout
            }
            if nsError.code == NSURLErrorUserAuthenticationRequired {
                return .unauthorized("Check your Gemini API key.")
            }
            return .webSocketError(nsError.localizedDescription)
        }
        return .webSocketError(error.localizedDescription)
    }
}
