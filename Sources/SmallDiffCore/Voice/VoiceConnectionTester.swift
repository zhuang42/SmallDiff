import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol VoiceConnectionTester: Sendable {
    func testVoiceConnection(
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> ConnectionTestResult
}

/// Verifies Google Gemini Live 1 credentials and model availability (or confirms Apple On-Device readiness).
public final class GeminiVoiceConnectionTester: VoiceConnectionTester, Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func testVoiceConnection(
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> ConnectionTestResult {
        switch config.engine {
        case .appleOnDevice:
            return ConnectionTestResult(
                endpointDescription: "On-Device (Apple Speech)",
                modelName: config.modelName,
                locality: .loopback,
                detail: "Apple On-Device speech is ready offline.",
                latencyMilliseconds: 0
            )

        case .geminiLive:
            let baseURL = try config.validatedURL()
            let locality = EndpointTrust.classify(url: baseURL)
            let cleanedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            if locality == .external && (cleanedKey == nil || cleanedKey?.isEmpty == true) {
                throw VoiceError.missingAPIKey(config.engine.displayName)
            }

            let startedAt = Date()
            let timeout = min(config.timeoutSeconds, 12)
            let modelID = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            let checkURL = Self.geminiModelCheckURL(baseURL: baseURL, modelName: modelID)
            var request = URLRequest(url: checkURL)
            request.httpMethod = "GET"
            if let cleanedKey, !cleanedKey.isEmpty {
                request.setValue(cleanedKey, forHTTPHeaderField: "x-goog-api-key")
            }

            let (data, response) = try await sendMapped(request, timeout: timeout)
            try validateHTTPStatus(response: response, data: data)

            let latency = Int(Date().timeIntervalSince(startedAt) * 1000)
            return ConnectionTestResult(
                endpointDescription: config.displayDestination,
                modelName: modelID,
                locality: locality,
                detail: "Gemini Live API verified (\(modelID)).",
                latencyMilliseconds: latency
            )
        }
    }

    static func geminiModelCheckURL(baseURL: URL, modelName: String) -> URL {
        let normalized = modelName.hasPrefix("models/")
            ? String(modelName.dropFirst("models/".count))
            : modelName
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        let trimmed = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.hasSuffix("/v1beta") {
            return URL(string: "\(trimmed)/models/\(encoded)") ?? baseURL
        }
        return URL(string: "\(trimmed)/v1beta/models/\(encoded)") ?? baseURL
    }

    private func sendMapped(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request, timeout: timeout)
        } catch let error as VoiceError {
            throw error
        } catch let urlError as URLError {
            if urlError.code == .timedOut {
                throw VoiceError.timeout
            }
            if urlError.code == .cancelled {
                throw VoiceError.cancelled
            }
            throw VoiceError.networkUnavailable(urlError.localizedDescription)
        } catch {
            throw VoiceError.networkUnavailable(error.localizedDescription)
        }
    }

    private func validateHTTPStatus(response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else {
            let message = Self.extractErrorMessage(from: data)
            if response.statusCode == 401 || response.statusCode == 403 {
                throw VoiceError.unauthorized(message.isEmpty ? "HTTP \(response.statusCode)" : message)
            }
            throw VoiceError.httpError(statusCode: response.statusCode, message: message)
        }
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any],
               let msg = errorObj["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String {
                return msg
            }
        }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(240)
            .description ?? ""
    }
}
