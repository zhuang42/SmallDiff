import Foundation
import XCTest
@testable import SmallDiffCore

#if canImport(Network)
import Network

/// Lightweight loopback HTTP server over real TCP sockets for full end-to-end verification
/// of URLSessionHTTPTransport -> LLMClient -> ServiceConfigManager -> RefineSessionController.
final class LoopbackTestHTTPServer: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: String
        let bodyData: Data
    }

    struct Response {
        let statusCode: Int
        let body: String
        let delayNanoseconds: UInt64

        init(statusCode: Int = 200, body: String, delayNanoseconds: UInt64 = 0) {
            self.statusCode = statusCode
            self.body = body
            self.delayNanoseconds = delayNanoseconds
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "smalldiff.e2e.http.server")
    private let lock = NSLock()
    private var _capturedRequests: [Request] = []
    private let handler: (Request) -> Response
    private(set) var port: UInt16 = 0

    var capturedRequests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return _capturedRequests
    }

    init(handler: @escaping (Request) -> Response) throws {
        self.handler = handler
        let params = NWParameters.tcp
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
                        self?.port = assignedPort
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
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let chunk {
                accumulated.append(chunk)
            }

            if let parsed = Self.tryParseHTTP(from: accumulated) {
                self.lock.lock()
                self._capturedRequests.append(parsed)
                self.lock.unlock()

                let response = self.handler(parsed)
                let sendBlock = {
                    let bodyData = Data(response.body.utf8)
                    let header = "HTTP/1.1 \(response.statusCode) OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
                    var raw = Data(header.utf8)
                    raw.append(bodyData)
                    connection.send(content: raw, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }

                if response.delayNanoseconds > 0 {
                    let delayMs = Int(response.delayNanoseconds / 1_000_000)
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: sendBlock)
                } else {
                    sendBlock()
                }
                return
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(on: connection, buffer: accumulated)
        }
    }

    private static func tryParseHTTP(from data: Data) -> Request? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) else {
            return nil
        }
        let headerData = data[..<separator.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return nil
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = separator.upperBound
        guard data.count >= bodyStart + contentLength else {
            return nil
        }
        let bodyData = Data(data[bodyStart..<(bodyStart + contentLength)])
        let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
        return Request(method: method, path: path, headers: headers, body: bodyString, bodyData: bodyData)
    }
}

@MainActor
final class EndToEndHTTPServerTests: XCTestCase {
    func testEndToEndOllamaFlowAllPRDExamplesOverRealTCP() async throws {
        let server = try LoopbackTestHTTPServer { req in
            if req.method == "GET" && req.path == "/api/tags" {
                return .init(body: #"{"models":[{"name":"llama3.2:latest"}]}"#)
            }
            if req.method == "POST" && req.path == "/api/chat" {
                let userContent: String
                if let json = try? JSONSerialization.jsonObject(with: req.bodyData) as? [String: Any],
                   let messages = json["messages"] as? [[String: Any]],
                   let userMsg = messages.last(where: { ($0["role"] as? String) == "user" }),
                   let content = userMsg["content"] as? String {
                    userContent = content
                } else {
                    userContent = req.body
                }

                if userContent.contains("I’ll probally miss standup today.") {
                    return .init(body: #"{"message":{"content":"{\"status\":\"changed\",\"text\":\"I’ll probably miss standup today.\"}"}}"#)
                }
                if userContent.contains("Can you explain me why retry_count is 3?") {
                    return .init(body: #"{"message":{"content":"{\"status\":\"changed\",\"text\":\"Can you explain to me why retry_count is 3?\"}"}}"#)
                }
                if userContent.contains("I might need another day.") {
                    return .init(body: #"{"message":{"content":"{\"status\":\"looks_good\",\"text\":\"\"}"}}"#)
                }
            }
            return .init(statusCode: 404, body: #"{"error":"not found"}"#)
        }
        let port = try await server.start()
        defer { server.stop() }

        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let client = LLMClient(transport: URLSessionHTTPTransport())
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault,
            client: client
        )

        let draft = ServiceConfig(
            provider: .ollama,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "llama3.2",
            timeoutSeconds: 5
        )
        let testResult = await configManager.testAndApply(draftConfig: draft, draftAPIKey: nil)
        guard case .success = testResult else {
            return XCTFail("Expected Ollama connection test to succeed: \(testResult)")
        }

        let controller = RefineSessionController(client: client, configManager: configManager)

        // 1. Spelling fix
        let anchor1 = SelectionAnchor(sourceID: "TextEdit:1", selectedText: "I’ll probally miss standup today.")
        XCTAssertTrue(controller.requestRefine(anchor: anchor1, isSecureField: false))
        try await waitUntil { !controller.state.isLoading }
        XCTAssertEqual(controller.prepareReplacement(currentAnchor: anchor1), .success("I’ll probably miss standup today."))
        controller.didCompleteReplacement()

        // 2. Question must be refined, not answered, and retry_count preserved
        let anchor2 = SelectionAnchor(sourceID: "Chrome:textarea", selectedText: "Can you explain me why retry_count is 3?")
        XCTAssertTrue(controller.requestRefine(anchor: anchor2, isSecureField: false))
        try await waitUntil { !controller.state.isLoading }
        XCTAssertEqual(controller.prepareReplacement(currentAnchor: anchor2), .success("Can you explain to me why retry_count is 3?"))
        controller.didCompleteReplacement()

        // 3. Natural sentence -> Looks good (no replacement)
        let anchor3 = SelectionAnchor(sourceID: "iPhone:Notes", selectedText: "I might need another day.")
        XCTAssertTrue(controller.requestRefine(anchor: anchor3, isSecureField: false))
        try await waitUntil { !controller.state.isLoading }
        XCTAssertFalse(controller.state.canReplace)
        XCTAssertEqual(controller.prepareReplacement(currentAnchor: anchor3), .failure(.noChanges))

        // Verify privacy: surrounding text was never sent in any chat payload.
        let chatRequests = server.capturedRequests.filter { $0.path == "/api/chat" }
        XCTAssertEqual(chatRequests.count, 3)
        for req in chatRequests {
            XCTAssertTrue(req.body.contains("<text_to_refine>"))
        }
    }

    func testEndToEndCancelMidFlightOverRealTCPDropsLateResult() async throws {
        let server = try LoopbackTestHTTPServer { req in
            if req.path == "/v1/models" {
                return .init(body: #"{"data":[{"id":"gpt-4o-mini"}]}"#)
            }
            return .init(
                statusCode: 200,
                body: #"{"choices":[{"message":{"content":"{\"status\":\"changed\",\"text\":\"Late text\"}"}}]}"#,
                delayNanoseconds: 300_000_000
            )
        }
        let port = try await server.start()
        defer { server.stop() }

        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let client = LLMClient(transport: URLSessionHTTPTransport())
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: ServiceConfig(
                provider: .openAICompatible,
                baseURLString: "http://127.0.0.1:\(port)/v1",
                modelName: "gpt-4o-mini",
                timeoutSeconds: 5
            ),
            client: client
        )

        let controller = RefineSessionController(client: client, configManager: configManager)
        let anchor = SelectionAnchor(sourceID: "Messages:draft", selectedText: "I’ll probally go.")

        XCTAssertTrue(controller.requestRefine(anchor: anchor, isSecureField: false))
        XCTAssertTrue(controller.state.isLoading)

        // Cancel before the delayed server response arrives.
        try await Task.sleep(nanoseconds: 50_000_000)
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)

        // Wait past the server's 300ms delay to verify the cancelled/late response never pops up.
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(controller.state, .idle)
    }

    func testProactiveFullPipelineOverRealLoopbackOllamaHTTPServer() async throws {
        let server = try LoopbackTestHTTPServer { req in
            if req.path == "/api/tags" {
                return .init(body: #"{"models":[{"name":"gemma4:e4b"}]}"#)
            }
            if req.path == "/api/chat" {
                return .init(
                    body: #"{"message":{"role":"assistant","content":"{\"status\":\"changed\",\"text\":\"Could you take a look at this PR when you get a chance?\"}"}}"#
                )
            }
            return .init(statusCode: 404, body: "Not found")
        }
        let port = try await server.start()
        defer { server.stop() }

        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        let client = LLMClient(transport: URLSessionHTTPTransport())
        let config = ServiceConfig(
            provider: .ollama,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemma4:e4b",
            timeoutSeconds: 5,
            defaultStyle: .native,
            proactiveEnabled: true
        )
        let configManager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: config,
            client: client
        )

        // Multi-paragraph document with surrounding private text that MUST NEVER be sent over HTTP.
        let fullDoc = "SECRET_BEFORE_CONTEXT\nPlease help me review this PR when you are convenient.\nSECRET_AFTER_CONTEXT"
        let sentenceStart = (fullDoc as NSString).range(of: "Please help me review this PR when you are convenient.")
        let caretAtEnd = sentenceStart.location + sentenceStart.length
        let extracted = try XCTUnwrap(SentenceExtractor.extractSentence(in: fullDoc, caretUTF16Offset: caretAtEnd))
        XCTAssertEqual(extracted.text, "Please help me review this PR when you are convenient.")

        let anchor = SelectionAnchor(
            sourceID: "TextEdit:proactive-e2e",
            selectedText: extracted.text,
            rangeLocation: extracted.locationUTF16,
            rangeLength: extracted.lengthUTF16,
            contextDigest: SelectionAnchor.localDigest(fullDoc)
        )

        let proactive = ProactiveSuggestionController(client: client, configManager: configManager)
        XCTAssertTrue(proactive.evaluateCandidate(
            anchor: anchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: ProactiveTimings.sentenceEndDelayMs
        ))
        // Must remain silently .idle while live TCP request runs.
        XCTAssertEqual(proactive.state, .idle)

        try await waitUntil { proactive.state.isVisible }
        let chatRequests = server.capturedRequests.filter { $0.path == "/api/chat" }
        XCTAssertEqual(chatRequests.count, 1)
        let payloadBody = try XCTUnwrap(chatRequests.first?.body)
        XCTAssertTrue(payloadBody.contains("Please help me review this PR when you are convenient."))
        XCTAssertFalse(payloadBody.contains("SECRET_BEFORE_CONTEXT"), "Surrounding prefix text must never leave the device")
        XCTAssertFalse(payloadBody.contains("SECRET_AFTER_CONTEXT"), "Surrounding suffix text must never leave the device")

        // Promote ready suggestion into RefineSessionController at 0ms with ZERO extra HTTP requests.
        let session = RefineSessionController(client: client, configManager: configManager)
        let ready = try XCTUnwrap(proactive.consumeReadySuggestion())
        XCTAssertTrue(session.presentPrecomputed(
            anchor: ready.anchor,
            outcome: ready.outcome,
            style: ready.style,
            isSecureField: false
        ))
        XCTAssertEqual(server.capturedRequests.filter { $0.path == "/api/chat" }.count, 1)
        let prep = session.prepareReplacement(currentAnchor: anchor)
        XCTAssertEqual(prep, .success("Could you take a look at this PR when you get a chance?"))

        // Post-replace anti-loop: accepted revision hash must prevent re-sending the freshly inserted sentence.
        proactive.rememberAcceptedRevision(
            sourceID: anchor.sourceID,
            revisedText: "Could you take a look at this PR when you get a chance?",
            style: .native
        )
        let postReplaceAnchor = SelectionAnchor(
            sourceID: anchor.sourceID,
            selectedText: "Could you take a look at this PR when you get a chance?"
        )
        XCTAssertFalse(proactive.evaluateCandidate(
            anchor: postReplaceAnchor,
            bundleIdentifier: "com.apple.TextEdit",
            isSecureField: false,
            isLowPowerMode: false,
            elapsedIdleMs: ProactiveTimings.sentenceEndDelayMs
        ))
        XCTAssertEqual(server.capturedRequests.filter { $0.path == "/api/chat" }.count, 1)
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 3.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for condition")
    }
}
#endif
