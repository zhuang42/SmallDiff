import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SmallDiffCore

private final class StubVoiceHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _capturedRequests: [URLRequest] = []
    let handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    var capturedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _capturedRequests
    }

    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        _capturedRequests.append(request)
        lock.unlock()
        return try handler(request)
    }
}

final class VoiceCoreTests: XCTestCase {
    func testVoiceAudioGateRejectsEmptyShortAndPureSilenceAudio() {
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: [])) { error in
            XCTAssertEqual(error as? VoiceError, .emptyAudio)
        }

        let tooShort = [Int16](repeating: 4_000, count: 1_600) // 0.10s < 0.25s
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: tooShort)) { error in
            XCTAssertEqual(error as? VoiceError, .audioTooShort)
        }

        let silence = [Int16](repeating: 10, count: 16_000) // 1.0s silence
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: silence)) { error in
            XCTAssertEqual(error as? VoiceError, .silenceOnly)
        }

        let speech = (0..<16_000).map { idx -> Int16 in
            Int16(sin(Double(idx) * 0.08) * 10_000)
        }
        let assessment = try? VoiceAudioGate.validateForCloudUpload(samples: speech)
        XCTAssertNotNil(assessment)
        XCTAssertTrue(assessment?.hasSpeech == true)
        XCTAssertEqual(assessment?.durationSeconds ?? 0, 1.0, accuracy: 0.01)
    }

    func testVoiceConfigManagerPersistsEnginesConsentAndSharedGeminiKey() throws {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()

        // Shared Gemini Refine key is automatically reused for Gemini Live Voice.
        try secrets.saveSecret("gemini-shared-key", forAccount: SmallDiffStorageKeys.apiKeyAccount)
        let refineCfg = ServiceConfig.googleGeminiDefault
        storage.set(try JSONEncoder().encode(refineCfg), forKey: SmallDiffStorageKeys.activeServiceConfig)

        let manager = VoiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .macOSDefault)
        XCTAssertEqual(manager.effectiveAPIKey(), "gemini-shared-key")
        XCTAssertTrue(manager.requiresConsent())

        // OpenAI Refine config must never leak its sk- key into Google Gemini Voice.
        try secrets.saveSecret("sk-openai-refine-key", forAccount: SmallDiffStorageKeys.apiKeyAccount)
        storage.set(try JSONEncoder().encode(ServicePreset.openAI.config), forKey: SmallDiffStorageKeys.activeServiceConfig)
        XCTAssertNil(manager.effectiveAPIKey())

        // Dedicated voice key overrides shared key cleanly and persists across reload.
        try manager.save(config: .macOSDefault, dedicatedAPIKey: "gemini-dedicated-key", updateAPIKey: true)
        let reloaded = VoiceConfigManager(storage: storage, secretStore: secrets, defaultConfig: .macOSDefault)
        XCTAssertEqual(reloaded.effectiveAPIKey(), "gemini-dedicated-key")

        let origin = try XCTUnwrap(reloaded.activeConfig.originKey)
        reloaded.recordConsent(forOrigin: origin)
        XCTAssertFalse(reloaded.requiresConsent())

        // Switching to Apple On-Device requires neither API key nor external consent.
        let offline = VoiceEngineKind.appleOnDevice.defaultConfig(preserving: reloaded.activeConfig)
        try reloaded.save(config: offline)
        XCTAssertNil(reloaded.effectiveAPIKey())
        XCTAssertFalse(reloaded.requiresConsent())
    }

    func testGeminiVoiceConnectionTesterVerifiesGeminiLiveAndOfflineAppleSpeech() async throws {
        let transport = StubVoiceHTTPTransport { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(#"{"name":"models/gemini-transcribe-live-1"}"#.utf8), response)
        }
        let tester = GeminiVoiceConnectionTester(transport: transport)

        // 1. Gemini Live verifies GET /v1beta/models/gemini-transcribe-live-1 with x-goog-api-key.
        let liveResult = try await tester.testVoiceConnection(config: .macOSDefault, apiKey: "gemini-test-key")
        XCTAssertEqual(liveResult.modelName, "gemini-transcribe-live-1")
        XCTAssertTrue(liveResult.detail.contains("Gemini Live API verified"))

        let req = try XCTUnwrap(transport.capturedRequests.first)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-live-1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "gemini-test-key")

        // 2. Missing key for external Gemini Live throws .missingAPIKey without hitting network.
        do {
            _ = try await tester.testVoiceConnection(config: .macOSDefault, apiKey: nil)
            XCTFail("Expected .missingAPIKey")
        } catch let error as VoiceError {
            guard case .missingAPIKey = error else {
                return XCTFail("Expected .missingAPIKey, got \(error)")
            }
        }
        XCTAssertEqual(transport.capturedRequests.count, 1)

        // 3. Apple On-Device succeeds immediately offline without hitting network.
        let appleCfg = VoiceEngineKind.appleOnDevice.defaultConfig(preserving: .macOSDefault)
        let appleResult = try await tester.testVoiceConnection(config: appleCfg, apiKey: nil)
        XCTAssertEqual(appleResult.locality, .loopback)
        XCTAssertEqual(transport.capturedRequests.count, 1)
    }

    func testSanitizedVocabularyHintsDeduplicatesAndCaps() {
        let hints = VoiceServiceConfig.sanitizedVocabularyHints(
            ["  SmallDiff ", "smalldiff", "", "QuickNote", "蓝舟", "PR"],
            limit: 3
        )
        XCTAssertEqual(hints, ["SmallDiff", "QuickNote", "蓝舟"])
    }
}
