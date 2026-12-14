import Foundation
import XCTest
@testable import SmallDiffCore

#if canImport(Network)
import Network

/// Lightweight loopback RFC 6455 WebSocket server built directly on Apple's `NWProtocolWebSocket`
/// to verify `GeminiLiveTranscribeSession` over real live TCP WebSocket connections.
final class LoopbackTestWebSocketServer: @unchecked Sendable {
    typealias FrameHandler = @Sendable (Data, @escaping @Sendable (Data) -> Void) -> Void

    private let listener: NWListener
    private let queue = DispatchQueue(label: "smalldiff.e2e.ws.server")
    private let onFrame: FrameHandler

    init(onFrame: @escaping FrameHandler) throws {
        self.onFrame = onFrame
        let params = NWParameters.tcp
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        self.listener = try NWListener(using: params, on: .any)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { [weak self] state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    if let assignedPort = self?.listener.port?.rawValue {
                        resumed = true
                        continuation.resume(returning: assignedPort)
                    }
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveNextFrame(on: connection)
    }

    private func receiveNextFrame(on connection: NWConnection) {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
               metadata.opcode == .close {
                connection.cancel()
                return
            }
            if let content, !content.isEmpty {
                let sendReply: @Sendable (Data) -> Void = { data in
                    let meta = NWProtocolWebSocket.Metadata(opcode: .text)
                    let ctx = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
                    connection.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
                }
                self.onFrame(content, sendReply)
            }
            self.receiveNextFrame(on: connection)
        }
    }
}
#endif

private final class LockedEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [VoiceStreamEvent] = []

    func append(_ event: VoiceStreamEvent) {
        lock.lock()
        _events.append(event)
        lock.unlock()
    }

    var events: [VoiceStreamEvent] {
        lock.lock()
        defer { lock.unlock() }
        return _events
    }
}

private final class LockedStreamProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var _setupHandled = false
    private var _sawActivityStart = false
    private var _audioFramesReceived = 0
    private var _lastMarker: UInt8 = 0

    func markSetupHandled() {
        lock.lock(); _setupHandled = true; lock.unlock()
    }
    var setupHandled: Bool {
        lock.lock(); defer { lock.unlock() }; return _setupHandled
    }
    func markActivityStart() {
        lock.lock(); _sawActivityStart = true; lock.unlock()
    }
    var sawActivityStart: Bool {
        lock.lock(); defer { lock.unlock() }; return _sawActivityStart
    }
    func incrementAudioFrames() -> Int {
        lock.lock(); defer { lock.unlock() }; _audioFramesReceived += 1; return _audioFramesReceived
    }
    var audioFramesReceived: Int {
        lock.lock(); defer { lock.unlock() }; return _audioFramesReceived
    }
    func setLastMarker(_ byte: UInt8) {
        lock.lock(); _lastMarker = byte; lock.unlock()
    }
    var lastMarker: UInt8 {
        lock.lock(); defer { lock.unlock() }; return _lastMarker
    }
}

private func encodeJSONFrame(_ dict: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{}".utf8)
}

final class GeminiLiveTranscribeTests: XCTestCase {
    func testWebSocketURLAndSetupPayloadConstruction() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://generativelanguage.googleapis.com"))
        let wsURL = try GeminiLiveTranscribeSession.makeWebSocketURL(baseURL: baseURL, apiKey: "AIza-demo-123")
        XCTAssertEqual(
            wsURL.absoluteString,
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=AIza-demo-123"
        )

        let config = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "https://generativelanguage.googleapis.com",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .smart,
            lexicon: [
                VoiceLexiconEntry(canonical: "SmallDiff", allowCloud: true),
                VoiceLexiconEntry(canonical: "LocalOnlySecret", allowCloud: false)
            ]
        )

        let payload = try GeminiLiveTranscribeSession.makeSetupPayload(
            config: config,
            sourceText: "The meeting is at 2 PM.",
            contextTerms: ["QuickNote", "retry_count"]
        )
        let setup = try XCTUnwrap(payload["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-transcribe-live-1")

        let gen = try XCTUnwrap(setup["generationConfig"] as? [String: Any])
        XCTAssertEqual(gen["responseModalities"] as? [String], ["TEXT"])

        let rtConfig = try XCTUnwrap(setup["realtimeInputConfig"] as? [String: Any])
        let vad = try XCTUnwrap(rtConfig["automaticActivityDetection"] as? [String: Any])
        XCTAssertEqual(vad["disabled"] as? Bool, true)

        let transcription = try XCTUnwrap(setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertEqual(transcription["mode"] as? String, "SMART")
        XCTAssertEqual(transcription["sourceText"] as? String, "The meeting is at 2 PM.")
        XCTAssertEqual(transcription["customVocabulary"] as? [String], ["SmallDiff", "QuickNote", "retry_count"])
        XCTAssertNil(transcription["languageCodes"], "Omit languageCodes for automatic 88-language ZH+EN code-switching")

        // Exceeding 64 KiB sourceText ceiling must throw `.sourceTextTooLarge`
        let oversized = String(repeating: "a", count: GeminiLiveTranscribeSession.maxSourceTextBytes + 16)
        XCTAssertThrowsError(
            try GeminiLiveTranscribeSession.makeSetupPayload(config: config, sourceText: oversized, contextTerms: [])
        ) { error in
            XCTAssertEqual(error as? VoiceError, .sourceTextTooLarge(maxBytes: 65_536))
        }
    }

    func testContextTermExtractorExtractsIdentifiersAndSkipsPlainProse() {
        let snippet = "Please check SmallDiff and QuickNote in VoiceRecorder.swift where retry_count hits the PR API on iOS and macOS tomorrow at 12345."
        let terms = ContextTermExtractor.extractTerms(from: snippet)
        XCTAssertTrue(terms.contains("SmallDiff"))
        XCTAssertTrue(terms.contains("QuickNote"))
        XCTAssertTrue(terms.contains("VoiceRecorder.swift"))
        XCTAssertTrue(terms.contains("retry_count"))
        XCTAssertTrue(terms.contains("PR"))
        XCTAssertTrue(terms.contains("API"))
        XCTAssertTrue(terms.contains("iOS"))
        XCTAssertTrue(terms.contains("macOS"))
        XCTAssertFalse(terms.contains("Please"))
        XCTAssertFalse(terms.contains("tomorrow"))
        XCTAssertFalse(terms.contains("12345"))
    }

    #if canImport(Network)
    func testGeminiLiveSMARTModeBuffersEarlyAudioAndReplacesWithoutDuplication() async throws {
        let probe = LockedStreamProbeState()

        let server = try LoopbackTestWebSocketServer { frameData, send in
            guard let frame = try? JSONSerialization.jsonObject(with: frameData) as? [String: Any] else { return }

            if let setup = frame["setup"] as? [String: Any] {
                XCTAssertEqual(setup["model"] as? String, "models/gemini-transcribe-live-1")
                let tx = setup["inputAudioTranscription"] as? [String: Any]
                XCTAssertEqual(tx?["mode"] as? String, "SMART")
                XCTAssertEqual(tx?["customVocabulary"] as? [String], ["SmallDiff", "QuickNote"])

                // Delay setupComplete slightly to prove early PCM chunks are buffered until setupComplete!
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(80)) {
                    probe.markSetupHandled()
                    send(encodeJSONFrame(["setupComplete": [:]]))
                }
                return
            }

            if let rt = frame["realtimeInput"] as? [String: Any] {
                XCTAssertTrue(probe.setupHandled, "Client must NEVER send activityStart or audio before setupComplete!")

                if rt["activityStart"] != nil {
                    probe.markActivityStart()
                    return
                }

                if let audio = rt["audio"] as? [String: Any] {
                    XCTAssertEqual(audio["mimeType"] as? String, "audio/pcm;rate=16000")
                    XCTAssertFalse((audio["data"] as? String ?? "").isEmpty)
                    XCTAssertTrue(probe.sawActivityStart, "activityStart must precede audio frames")
                    let count = probe.incrementAudioFrames()

                    if count == 1 {
                        // Emit speculative interim caption + partial cumulative SMART transcript
                        send(encodeJSONFrame([
                            "serverContent": [
                                "interimInputTranscription": ["text": "帮我把 SmallDiff 的..."],
                                "inputTranscription": ["text": "帮我把 SmallDiff", "languageCodes": ["zh", "en"]]
                            ]
                        ]))
                    }
                    return
                }

                if rt["activityEnd"] != nil {
                    // Emit FULL cumulative SMART revision — client must REPLACE, NEVER concatenate!
                    send(encodeJSONFrame([
                        "serverContent": [
                            "inputTranscription": [
                                "text": "帮我把 SmallDiff 和 QuickNote 的 PR 合并一下。",
                                "languageCodes": ["zh", "en"]
                            ],
                            "turnComplete": true
                        ]
                    ]))
                }
            }
        }

        let port = try await server.start()
        defer { server.stop() }

        let recorder = LockedEventRecorder()
        let config = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .smart,
            lexicon: [VoiceLexiconEntry(canonical: "SmallDiff", allowCloud: true)]
        )

        let session = GeminiLiveTranscribeSession(
            config: config,
            apiKey: "AIza-loopback-test",
            contextTerms: ["QuickNote"],
            onEvent: { event in
                recorder.append(event)
            }
        )

        try await session.startConnection()

        // Immediately push an early 100ms PCM chunk BEFORE setupComplete returns!
        let earlyChunk = Data(repeating: 0x1A, count: 3_200)
        await session.sendPCM16Chunk(earlyChunk)

        try await session.waitForSetupComplete(timeoutSeconds: 5.0)
        // Push a second live chunk after setupComplete
        let secondChunk = Data(repeating: 0x2B, count: 3_200)
        await session.sendPCM16Chunk(secondChunk)

        let result = try await session.finishTurn(audioDurationSeconds: 1.4)
        XCTAssertEqual(result.text, "帮我把 SmallDiff 和 QuickNote 的 PR 合并一下。")
        XCTAssertEqual(result.detectedLanguages, ["zh", "en"])
        XCTAssertEqual(probe.audioFramesReceived, 2, "Both the early buffered chunk and live chunk must be delivered in order")

        let events = recorder.events
        XCTAssertTrue(events.contains(.connected))
        XCTAssertTrue(events.contains(.interim("帮我把 SmallDiff 的...")))
        XCTAssertTrue(events.contains(.turnComplete))
    }

    func testGeminiLiveVoiceEditAndFullDeletionOverRealWebSocket() async throws {
        let probe = LockedStreamProbeState()

        let server = try LoopbackTestWebSocketServer { frameData, send in
            guard let frame = try? JSONSerialization.jsonObject(with: frameData) as? [String: Any] else { return }

            if let setup = frame["setup"] as? [String: Any] {
                let tx = setup["inputAudioTranscription"] as? [String: Any]
                let source = tx?["sourceText"] as? String
                XCTAssertNotNil(source)
                send(encodeJSONFrame(["setupComplete": [:]]))
                return
            }
            if let rt = frame["realtimeInput"] as? [String: Any],
               let audio = rt["audio"] as? [String: Any],
               let b64 = audio["data"] as? String,
               let decoded = Data(base64Encoded: b64),
               let first = decoded.first {
                probe.setLastMarker(first)
                if first == 0x33 {
                    send(encodeJSONFrame(["serverContent": ["interimInputTranscription": ["text": "change 2 PM to 3:30 PM"]]]))
                }
                return
            }
            if let rt = frame["realtimeInput"] as? [String: Any], rt["activityEnd"] != nil {
                let marker = probe.lastMarker
                if marker == 0x33 {
                    send(encodeJSONFrame([
                        "serverContent": [
                            "inputTranscription": ["text": "The meeting is at 3:30 PM."],
                            "turnComplete": true
                        ]
                    ]))
                } else if marker == 0x44 {
                    // Simulate user saying "delete everything" -> `text` omitted in `inputTranscription`
                    send(encodeJSONFrame([
                        "serverContent": [
                            "inputTranscription": [:],
                            "turnComplete": true
                        ]
                    ]))
                }
            }
        }

        let port = try await server.start()
        defer { server.stop() }

        let config = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .smart
        )

        // 1. Single-pass Voice Edit
        let editSession = GeminiLiveTranscribeSession(
            config: config,
            apiKey: "AIza-edit-test",
            sourceText: "The meeting is at 2 PM."
        )
        try await editSession.startConnection()
        await editSession.sendPCM16Chunk(Data(repeating: 0x33, count: 320))
        let editResult = try await editSession.finishTurn(audioDurationSeconds: 0.9)
        XCTAssertEqual(editResult.text, "The meeting is at 3:30 PM.")

        // 2. Voice Edit full deletion (`inputTranscription: {}` -> empty string, NOT an error)
        let deleteSession = GeminiLiveTranscribeSession(
            config: config,
            apiKey: "AIza-edit-test",
            sourceText: "Delete this draft."
        )
        try await deleteSession.startConnection()
        await deleteSession.sendPCM16Chunk(Data(repeating: 0x44, count: 320))
        let deleteResult = try await deleteSession.finishTurn(audioDurationSeconds: 0.8)
        XCTAssertEqual(deleteResult.text, "")
    }

    func testGeminiLiveVerbatimModeAppendsSegmentsCleanly() async throws {
        let server = try LoopbackTestWebSocketServer { frameData, send in
            guard let frame = try? JSONSerialization.jsonObject(with: frameData) as? [String: Any] else { return }

            if let setup = frame["setup"] as? [String: Any] {
                let tx = setup["inputAudioTranscription"] as? [String: Any]
                XCTAssertEqual(tx?["mode"] as? String, "VERBATIM")
                XCTAssertNil(tx?["sourceText"], "sourceText must be omitted in VERBATIM mode")
                send(encodeJSONFrame(["setupComplete": [:]]))
                return
            }
            if let rt = frame["realtimeInput"] as? [String: Any], rt["activityEnd"] != nil {
                send(encodeJSONFrame(["serverContent": ["inputTranscription": ["text": "Hello"]]]))
                send(encodeJSONFrame(["serverContent": ["inputTranscription": ["text": "world!"], "turnComplete": true]]))
            }
        }

        let port = try await server.start()
        defer { server.stop() }

        let config = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .verbatim
        )

        let session = GeminiLiveTranscribeSession(
            config: config,
            apiKey: "AIza-verbatim-test",
            sourceText: "Ignored in verbatim mode"
        )
        try await session.startConnection()
        await session.sendPCM16Chunk(Data(repeating: 0x55, count: 320))
        let result = try await session.finishTurn(audioDurationSeconds: 1.0)
        XCTAssertEqual(result.text, "Hello world!")
    }
    #endif
}
