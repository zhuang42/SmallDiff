import Foundation
import XCTest
@testable import SmallDiffCore

final class CloudVoiceTests: XCTestCase {
    private func makeSpeechSamples(durationSeconds: Double = 1.0, sampleRate: Int = 16_000, amplitude: Double = 0.25) -> [Int16] {
        let count = Int(durationSeconds * Double(sampleRate))
        var samples: [Int16] = []
        samples.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            // 440 Hz tone simulating voiced energy
            let val = sin(2.0 * .pi * 440.0 * t) * amplitude * Double(Int16.max)
            samples.append(Int16(max(Double(Int16.min), min(Double(Int16.max), val))))
        }
        return samples
    }

    func testWAVEncoderProducesValidRIFFHeaderAndPayloadSize() {
        let samples = makeSpeechSamples(durationSeconds: 0.5, sampleRate: 16_000)
        let wav = WAVEncoder.encodePCM16Mono(samples: samples, sampleRate: 16_000)

        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[12..<16], encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(WAVEncoder.durationSeconds(wavData: wav), 0.5, accuracy: 0.001)
    }

    func testVoiceAudioGateRejectsEmptyShortAndPureSilenceAudio() {
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: [])) { error in
            XCTAssertEqual(error as? VoiceError, .emptyAudio)
        }

        let tooShort = makeSpeechSamples(durationSeconds: 0.1)
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: tooShort)) { error in
            XCTAssertEqual(error as? VoiceError, .audioTooShort)
        }

        let silence = [Int16](repeating: 0, count: 16_000)
        XCTAssertThrowsError(try VoiceAudioGate.validateForCloudUpload(samples: silence)) { error in
            XCTAssertEqual(error as? VoiceError, .silenceOnly)
        }

        let speech = makeSpeechSamples(durationSeconds: 0.8)
        let assessment = try? VoiceAudioGate.validateForCloudUpload(samples: speech)
        XCTAssertNotNil(assessment)
        XCTAssertTrue(assessment?.hasSpeech == true)
    }

    func testBilingualPromptRespectsSimplifiedChineseAndOnlyCloudApprovedLexicon() {
        let config = VoiceServiceConfig(
            engine: .openAITranscribe,
            baseURLString: "https://api.openai.com/v1",
            modelName: "gpt-transcribe",
            transcriptionMode: .smart,
            simplifiedChinesePreferred: true,
            lexicon: [
                VoiceLexiconEntry(canonical: "QuickNote", aliases: ["quick note"], allowCloud: true),
                VoiceLexiconEntry(canonical: "SecretProjectX", aliases: [], allowCloud: false),
                VoiceLexiconEntry(canonical: "蓝舟", aliases: [], allowCloud: true)
            ]
        )

        XCTAssertEqual(config.cloudApprovedKeywords(), ["QuickNote", "蓝舟"])
        let prompt = config.bilingualSystemPrompt()
        XCTAssertTrue(prompt.contains("简体中文"))
        XCTAssertTrue(prompt.contains("QuickNote"))
        XCTAssertTrue(prompt.contains("蓝舟"))
        XCTAssertFalse(prompt.contains("SecretProjectX"), "Terms with allowCloud == false must never leave the device")
    }

    func testVoiceConfigManagerPersistenceLexiconAndUnifiedGeminiKey() throws {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()

        // 1. Default voice engine is Google Gemini Live 1; entering ONE Google Gemini key in Refine shares it automatically.
        let refineData = try JSONEncoder().encode(ServiceConfig.googleGeminiDefault)
        storage.set(refineData, forKey: SmallDiffStorageKeys.activeServiceConfig)
        try secrets.saveSecret("AIza-shared-gemini-key", forAccount: SmallDiffStorageKeys.apiKeyAccount)

        let manager = VoiceConfigManager(storage: storage, secretStore: secrets)
        XCTAssertEqual(manager.activeConfig.engine, .geminiLive)
        XCTAssertEqual(manager.activeConfig.modelName, "gemini-transcribe-live-1")
        XCTAssertEqual(manager.effectiveAPIKey(), "AIza-shared-gemini-key")
        XCTAssertTrue(manager.requiresConsent())

        // Record origin consent
        if let origin = manager.activeConfig.originKey {
            manager.recordConsent(forOrigin: origin)
        }
        XCTAssertFalse(manager.requiresConsent())

        // Lexicon operations persist across reload
        manager.addLexiconTerm("QuickNote", aliases: ["quick note"], allowCloud: true)
        manager.addLexiconTerm("InternalCodename", allowCloud: false)

        let reloaded = VoiceConfigManager(storage: storage, secretStore: secrets)
        XCTAssertEqual(reloaded.activeConfig.lexicon.count, 2)
        XCTAssertEqual(reloaded.activeConfig.cloudApprovedKeywords(), ["QuickNote"])

        // 2. Switching to OpenAI must NOT leak the Google Gemini Refine key!
        let openAICfg = VoiceServicePreset.openAIGPTTranscribe.config(preserving: reloaded.activeConfig)
        try reloaded.save(config: openAICfg, dedicatedAPIKey: "", updateAPIKey: true)
        XCTAssertNil(reloaded.effectiveAPIKey(), "Google Gemini Refine key must never leak to OpenAI voice endpoints")

        // 3. Reverse direction: a dedicated Gemini Voice key also powers Gemini 3.8 Flash Refine when Refine key is blank!
        try secrets.deleteSecret(forAccount: SmallDiffStorageKeys.apiKeyAccount)
        let geminiLiveCfg = VoiceServicePreset.geminiLive1.config(preserving: reloaded.activeConfig)
        try reloaded.save(config: geminiLiveCfg, dedicatedAPIKey: "AIza-voice-only-key", updateAPIKey: true)
        let serviceMgr = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .googleGeminiDefault
        )
        XCTAssertEqual(serviceMgr.effectiveAPIKey(), "AIza-voice-only-key")
    }

    #if canImport(Network)
    func testOpenAIGPTTranscribeOverRealLoopbackTCP() async throws {
        let samples = makeSpeechSamples(durationSeconds: 1.0)
        let wavData = WAVEncoder.encodePCM16Mono(samples: samples)

        let server = try LoopbackTestHTTPServer { req in
            if req.method == "GET" && req.path == "/v1/models" {
                XCTAssertEqual(req.headers["authorization"], "Bearer sk-openai-voice-test")
                return .init(body: #"{"data":[{"id":"gpt-transcribe"}]}"#)
            }
            if req.method == "POST" && req.path == "/v1/audio/transcriptions" {
                XCTAssertEqual(req.headers["authorization"], "Bearer sk-openai-voice-test")
                let contentType = req.headers["content-type"] ?? ""
                XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary=SmallDiffVoice-"))

                // Verify multipart fields in raw bytes (WAV payload contains arbitrary binary bytes)
                let latin1 = String(decoding: req.bodyData, as: UTF8.self)
                XCTAssertTrue(latin1.contains("name=\"model\"\r\n\r\ngpt-transcribe"))
                XCTAssertTrue(latin1.contains("name=\"response_format\"\r\n\r\njson"))
                XCTAssertTrue(latin1.contains("name=\"languages[]\"\r\n\r\nzh"))
                XCTAssertTrue(latin1.contains("name=\"languages[]\"\r\n\r\nen"))
                XCTAssertTrue(latin1.contains("name=\"keywords[]\"\r\n\r\nQuickNote"))
                XCTAssertTrue(latin1.contains("name=\"keywords[]\"\r\n\r\n蓝舟"))
                XCTAssertFalse(latin1.contains("LocalOnlySecret"))
                XCTAssertTrue(latin1.contains("filename=\"dictation.wav\""))
                XCTAssertNotNil(req.bodyData.range(of: Data("RIFF".utf8)))
                XCTAssertNotNil(req.bodyData.range(of: Data("WAVE".utf8)))

                return .init(body: #"{"text":"跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。","languages":["zh","en"]}"#)
            }
            return .init(statusCode: 404, body: #"{"error":{"message":"not found"}}"#)
        }

        let port = try await server.start()
        defer { server.stop() }

        let config = VoiceServiceConfig(
            engine: .openAITranscribe,
            baseURLString: "http://127.0.0.1:\(port)/v1",
            modelName: "gpt-transcribe",
            transcriptionMode: .smart,
            simplifiedChinesePreferred: true,
            lexicon: [
                VoiceLexiconEntry(canonical: "QuickNote", allowCloud: true),
                VoiceLexiconEntry(canonical: "蓝舟", allowCloud: true),
                VoiceLexiconEntry(canonical: "LocalOnlySecret", allowCloud: false)
            ]
        )

        let client = CloudVoiceClient()
        let check = try await client.testVoiceConnection(config: config, apiKey: "sk-openai-voice-test")
        XCTAssertEqual(check.modelName, "gpt-transcribe")

        let result = try await client.transcribe(
            audioWAVData: wavData,
            audioDurationSeconds: 1.0,
            config: config,
            apiKey: "sk-openai-voice-test"
        )
        XCTAssertEqual(result.text, "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。")
        XCTAssertEqual(result.detectedLanguages, ["zh", "en"])
    }

    func testGeminiTranscribe1ZDRAndVoiceEditingOverRealLoopbackTCP() async throws {
        let samples = makeSpeechSamples(durationSeconds: 1.2)
        let wavData = WAVEncoder.encodePCM16Mono(samples: samples)

        let server = try LoopbackTestHTTPServer { req in
            if req.method == "GET" && (req.path == "/v1beta/models/gemini-transcribe-1" || req.path == "/v1beta/models/gemini-transcribe-live-1") {
                XCTAssertEqual(req.headers["x-goog-api-key"], "AIza-test-gemini-key")
                return .init(body: #"{"name":"models/gemini-transcribe-1"}"#)
            }
            if req.method == "POST" && req.path == "/v1beta/interactions" {
                XCTAssertEqual(req.headers["x-goog-api-key"], "AIza-test-gemini-key")
                guard let json = try? JSONSerialization.jsonObject(with: req.bodyData) as? [String: Any] else {
                    return .init(statusCode: 400, body: #"{"error":{"message":"invalid json"}}"#)
                }
                XCTAssertEqual(json["model"] as? String, "gemini-transcribe-1")
                // Zero Data Retention guarantees
                XCTAssertEqual(json["store"] as? Bool, false)
                XCTAssertEqual(json["background"] as? Bool, false)

                let input = json["input"] as? [[String: Any]]
                XCTAssertEqual(input?.first?["type"] as? String, "audio")
                XCTAssertEqual(input?.first?["mime_type"] as? String, "audio/wav")
                XCTAssertEqual(input?.first?["data"] as? String, wavData.base64EncodedString())

                let genConfig = json["generation_config"] as? [String: Any]
                let tConfig = genConfig?["transcription_config"] as? [String: Any]
                let mode = tConfig?["mode"] as? [String: Any]
                XCTAssertEqual(mode?["type"] as? String, "smart")

                if let sourceText = mode?["source_text"] as? String {
                    XCTAssertEqual(sourceText, "The meeting is at 2 PM tomorrow.")
                    XCTAssertEqual(tConfig?["custom_vocabulary"] as? [String], ["SmallDiff", "cargo test", "retry_count"])
                    return .init(body: #"{"outputs":[{"type":"text","text":"The meeting is at 3:30 PM tomorrow."}],"detected_languages":["en"]}"#)
                }

                XCTAssertEqual(tConfig?["custom_vocabulary"] as? [String], ["SmallDiff", "cargo test"])
                return .init(body: #"{"outputs":[{"type":"text","text":"这个 PR 先跑一下 cargo test，然后合并到 SmallDiff main 分支。"}],"detected_languages":["zh","en"]}"#)
            }
            return .init(statusCode: 404, body: #"{"error":{"message":"not found"}}"#)
        }

        let port = try await server.start()
        defer { server.stop() }

        let config = VoiceServiceConfig(
            engine: .geminiTranscribe,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemini-transcribe-1",
            transcriptionMode: .smart,
            lexicon: [
                VoiceLexiconEntry(canonical: "SmallDiff", allowCloud: true),
                VoiceLexiconEntry(canonical: "cargo test", allowCloud: true),
                VoiceLexiconEntry(canonical: "PrivateOnly", allowCloud: false)
            ]
        )

        let client = CloudVoiceClient()
        let check = try await client.testVoiceConnection(config: config, apiKey: "AIza-test-gemini-key")
        XCTAssertEqual(check.modelName, "gemini-transcribe-1")

        let result = try await client.transcribe(
            audioWAVData: wavData,
            audioDurationSeconds: 1.2,
            config: config,
            apiKey: "AIza-test-gemini-key"
        )
        XCTAssertEqual(result.text, "这个 PR 先跑一下 cargo test，然后合并到 SmallDiff main 分支。")
        XCTAssertEqual(result.detectedLanguages, ["zh", "en"])

        // Single-pass Voice Editing (`source_text`) + automatic unary fallback from `.geminiLive`
        let liveFallbackConfig = VoiceServiceConfig(
            engine: .geminiLive,
            baseURLString: "http://127.0.0.1:\(port)",
            modelName: "gemini-transcribe-live-1",
            transcriptionMode: .smart,
            lexicon: config.lexicon
        )
        let liveCheck = try await client.testVoiceConnection(config: liveFallbackConfig, apiKey: "AIza-test-gemini-key")
        XCTAssertEqual(liveCheck.modelName, "gemini-transcribe-live-1")

        let editResult = try await client.transcribe(
            audioWAVData: wavData,
            audioDurationSeconds: 1.2,
            config: liveFallbackConfig,
            apiKey: "AIza-test-gemini-key",
            sourceText: "The meeting is at 2 PM tomorrow.",
            contextTerms: ["retry_count"]
        )
        XCTAssertEqual(editResult.text, "The meeting is at 3:30 PM tomorrow.")
    }

    func testCloudVoiceHandlesUnauthorizedAndHallucinationRejection() async throws {
        let samples = makeSpeechSamples(durationSeconds: 0.6)
        let wavData = WAVEncoder.encodePCM16Mono(samples: samples)

        let server = try LoopbackTestHTTPServer { req in
            if req.headers["authorization"] == "Bearer bad-key" {
                return .init(statusCode: 401, body: #"{"error":{"message":"Incorrect API key provided"}}"#)
            }
            // Return classic Whisper hallucination on sub-1.2s clip -> client must throw .emptyTranscript
            return .init(body: #"{"text":"Thank you for watching."}"#)
        }

        let port = try await server.start()
        defer { server.stop() }

        let config = VoiceServiceConfig(
            engine: .openAITranscribe,
            baseURLString: "http://127.0.0.1:\(port)/v1",
            modelName: "gpt-transcribe"
        )
        let client = CloudVoiceClient()

        do {
            _ = try await client.transcribe(audioWAVData: wavData, audioDurationSeconds: 0.6, config: config, apiKey: "bad-key")
            XCTFail("Expected unauthorized error")
        } catch let error as VoiceError {
            if case .unauthorized(let detail) = error {
                XCTAssertTrue(detail.contains("Incorrect API key"))
            } else {
                XCTFail("Expected .unauthorized, got \(error)")
            }
        }

        do {
            _ = try await client.transcribe(audioWAVData: wavData, audioDurationSeconds: 0.6, config: config, apiKey: "ok-key")
            XCTFail("Expected hallucination filter to throw .emptyTranscript")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .emptyTranscript)
        }
    }
    #endif
}
