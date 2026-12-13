import XCTest
@testable import SmallDiffCore

final class EndpointTrustTests: XCTestCase {
    func testLoopbackEndpointsDoNotRequireExternalConsent() throws {
        for raw in ["http://127.0.0.1:11434", "http://localhost:11434", "http://[::1]:11434"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(EndpointTrust.classify(url: url), .loopback)
            XCTAssertFalse(EndpointTrust.requiresExternalConsent(for: url))
        }
    }

    func testLocalNetworkEndpointsClassifiedAsLAN() throws {
        for raw in [
            "http://192.168.1.42:11434",
            "http://10.0.0.8:11434",
            "http://172.16.4.12:11434",
            "http://172.31.255.1:11434",
            "http://my-mac.local:11434"
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(EndpointTrust.classify(url: url), .localNetwork, "Failed for \(raw)")
            XCTAssertFalse(EndpointTrust.requiresExternalConsent(for: url))
        }
    }

    func testPublicEndpointsRequireExternalConsent() throws {
        for raw in [
            "https://api.openai.com/v1",
            "https://openrouter.ai/api/v1",
            "https://172.32.0.1/v1",
            "https://8.8.8.8/v1"
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(EndpointTrust.classify(url: url), .external, "Failed for \(raw)")
            XCTAssertTrue(EndpointTrust.requiresExternalConsent(for: url))
        }
    }

    func testOriginNormalizationStripsPathAndDefaultPort() throws {
        let url = try XCTUnwrap(URL(string: "https://API.OpenAI.com:443/v1/chat/completions"))
        XCTAssertEqual(EndpointTrust.normalizedOrigin(for: url), "https://api.openai.com")

        let customPort = try XCTUnwrap(URL(string: "https://proxy.example.com:8443/v1"))
        XCTAssertEqual(EndpointTrust.normalizedOrigin(for: customPort), "https://proxy.example.com:8443")
    }
}
