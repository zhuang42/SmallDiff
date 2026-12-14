import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SmallDiffCore

final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let handler: (URLRequest, TimeInterval) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping (URLRequest, TimeInterval) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    var recordedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        lock.unlock()
        return try await handler(request, timeout)
    }
}

final class LLMClientTests: XCTestCase {
    func testOllamaRefineSendsOnlySelectedTextWithoutSurroundingContext() async throws {
        let transport = MockHTTPTransport { request, _ in
            let responseJSON = #"{"message":{"content":"{\"status\":\"changed\",\"text\":\"I’ll probably miss standup today.\"}"}}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(responseJSON.utf8), http)
        }
        let client = LLMClient(transport: transport)
        let selected = "I’ll probally miss standup today."

        let outcome = try await client.refine(selectedText: selected, config: .macOSDefault, apiKey: nil)
        guard case .refined(_, let revised, _) = outcome else {
            return XCTFail("Expected refined result")
        }
        XCTAssertEqual(revised, "I’ll probably miss standup today.")

        let req = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(req.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
        let body = try XCTUnwrap(req.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[1]["role"], "user")
        XCTAssertEqual(messages[1]["content"], "<text_to_refine>\n\(selected)\n</text_to_refine>")
    }

    func testOpenAIUnauthorizedReturnsUnauthorizedError() async {
        let transport = MockHTTPTransport { request, _ in
            let http = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"error":{"message":"Invalid API key"}}"#.utf8), http)
        }
        let client = LLMClient(transport: transport)
        do {
            _ = try await client.refine(selectedText: "Hello world", config: .iOSDefault, apiKey: "bad-key")
            XCTFail("Expected unauthorized error")
        } catch let error as RefineError {
            XCTAssertEqual(error, .unauthorized(401))
            XCTAssertTrue(error.isRetryable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOpenAIRetriesWithoutResponseFormatWhenServerRejectsIt() async throws {
        var callCount = 0
        let transport = MockHTTPTransport { request, _ in
            callCount += 1
            if callCount == 1 {
                let http = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":{"message":"response_format is not supported by this model"}}"#.utf8), http)
            }
            let okBody = #"{"choices":[{"message":{"content":"{\"status\":\"looks_good\",\"text\":\"\"}"}}]}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(okBody.utf8), http)
        }

        let client = LLMClient(transport: transport)
        let outcome = try await client.refine(selectedText: "I might need another day.", config: .iOSDefault, apiKey: "sk-test")
        XCTAssertEqual(outcome, .looksGood)
        XCTAssertEqual(callCount, 2)
    }

    func testOllamaConnectionTestVerifiesInstalledModel() async throws {
        let transport = MockHTTPTransport { request, _ in
            let tagsBody = #"{"models":[{"name":"gemma4:e4b"},{"name":"qwen3.5:9b"}]}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(tagsBody.utf8), http)
        }
        let client = LLMClient(transport: transport)

        let ok = try await client.testConnection(config: .macOSDefault, apiKey: nil)
        XCTAssertEqual(ok.locality, .loopback)
        XCTAssertEqual(ok.modelName, "gemma4:e4b")

        let missingModelConfig = ServiceConfig(provider: .ollama, baseURLString: "http://127.0.0.1:11434", modelName: "missing-model")
        do {
            _ = try await client.testConnection(config: missingModelConfig, apiKey: nil)
            XCTFail("Expected invalidConfiguration when model is missing")
        } catch let RefineError.invalidConfiguration(message) {
            XCTAssertTrue(message.contains("missing-model"))
        }
    }

    func testOllamaRetriesWithoutThinkFlagOnOlderServer() async throws {
        var callCount = 0
        let transport = MockHTTPTransport { request, _ in
            callCount += 1
            if callCount == 1 {
                let body = try XCTUnwrap(request.httpBody)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(json["think"] as? Bool, false)
                let http = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":"model does not support think option"}"#.utf8), http)
            }
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertNil(json["think"])
            let okBody = #"{"message":{"content":"{\"status\":\"looks_good\",\"text\":\"\"}"}}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(okBody.utf8), http)
        }

        let client = LLMClient(transport: transport)
        let outcome = try await client.refine(selectedText: "I might need another day.", config: .macOSDefault, apiKey: nil)
        XCTAssertEqual(outcome, .looksGood)
        XCTAssertEqual(callCount, 2)
    }

    func testOllamaListModelsFormatsParameterSizeAndBytes() async throws {
        let transport = MockHTTPTransport { request, _ in
            let tagsBody = """
            {
              "models": [
                {"name": "qwen3:8b", "size": 5200000000, "details": {"parameter_size": "8.2B"}},
                {"name": "gemma4:e4b", "size": 2700000000, "details": {"parameter_size": "4.6B"}}
              ]
            }
            """
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(tagsBody.utf8), http)
        }

        let client = LLMClient(transport: transport)
        let models = try await client.listModels(config: .macOSDefault, apiKey: nil)
        XCTAssertEqual(models.map(\.id), ["gemma4:e4b", "qwen3:8b"])
        XCTAssertEqual(models[0].detail, "4.6B • 2.7 GB")
        XCTAssertEqual(models[1].detail, "8.2B • 5.2 GB")
    }

    func testOpenAIListModelsFiltersNonChatModelsAndMeasuresLatency() async throws {
        let transport = MockHTTPTransport { request, _ in
            let body = """
            {
              "data": [
                {"id": "models/gemini-3.8-flash"},
                {"id": "models/gemini-3.8-pro"},
                {"id": "models/imagen-4"},
                {"id": "text-embedding-3-small"},
                {"id": "whisper-1"},
                {"id": "tts-1"}
              ]
            }
            """
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), http)
        }

        let client = LLMClient(transport: transport)
        let models = try await client.listModels(config: .iOSDefault, apiKey: "AIza-test")
        XCTAssertEqual(models.map(\.id), ["gemini-3.8-flash", "gemini-3.8-pro"])

        let req = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/models")

        let testResult = try await client.testConnection(config: .iOSDefault, apiKey: "AIza-test")
        XCTAssertNotNil(testResult.latencyMilliseconds)
        XCTAssertEqual(ServiceConfig.iOSDefault.modelName, "gemini-3.8-flash")
        XCTAssertTrue(ServiceConfig.iOSDefault.isGoogleGeminiEndpoint)
    }
}
