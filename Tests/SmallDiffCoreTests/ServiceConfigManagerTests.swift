import XCTest
@testable import SmallDiffCore

private struct FailingClient: RefineServiceClient {
    let error: RefineError
    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        throw error
    }
    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        throw error
    }
}

private struct SucceedingClient: RefineServiceClient {
    func refine(selectedText: String, config: ServiceConfig, apiKey: String?) async throws -> RefineOutcome {
        .looksGood
    }
    func testConnection(config: ServiceConfig, apiKey: String?) async throws -> ConnectionTestResult {
        ConnectionTestResult(
            endpointDescription: config.displayDestination,
            modelName: config.modelName,
            locality: .external,
            detail: "OK"
        )
    }
}

final class ServiceConfigManagerTests: XCTestCase {
    func testFailedConnectionDoesNotSwitchActiveServiceOrAPIKey() async throws {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()
        try secrets.saveSecret("existing-key", forAccount: SmallDiffStorageKeys.apiKeyAccount)

        let manager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault,
            client: FailingClient(error: .unauthorized(401))
        )

        let badDraft = ServiceConfig(
            provider: .openAICompatible,
            baseURLString: "https://api.example.com/v1",
            modelName: "gpt-4o-mini"
        )
        let result = await manager.testAndApply(draftConfig: badDraft, draftAPIKey: "wrong-key")

        guard case .failure(.unauthorized(401)) = result else {
            return XCTFail("Expected unauthorized failure")
        }
        // Active config and Keychain key MUST remain untouched.
        XCTAssertEqual(manager.activeConfig, .macOSDefault)
        XCTAssertEqual(manager.readAPIKey(), "existing-key")
    }

    func testSuccessfulConnectionCommitsConfigAndKeyAtomically() async {
        let storage = InMemoryConfigStorage()
        let secrets = InMemorySecretStore()

        let manager = ServiceConfigManager(
            storage: storage,
            secretStore: secrets,
            defaultConfig: .macOSDefault,
            client: SucceedingClient()
        )

        let newDraft = ServiceConfig(
            provider: .openAICompatible,
            baseURLString: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini"
        )
        let result = await manager.testAndApply(draftConfig: newDraft, draftAPIKey: "sk-valid-key")

        guard case .success = result else {
            return XCTFail("Expected success")
        }
        XCTAssertEqual(manager.activeConfig, newDraft)
        XCTAssertEqual(manager.readAPIKey(), "sk-valid-key")
    }
}
