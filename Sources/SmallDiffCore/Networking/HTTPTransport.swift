import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse)
}

/// Ephemeral URLSession transport that never writes cache or cookies to disk
/// (maintaining SmallDiff's zero-content-persistence privacy guarantee).
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    public init() {}

    public func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout + 2, timeout)

        let session = URLSession(configuration: configuration)
        defer {
            session.finishTasksAndInvalidate()
        }

        var timedRequest = request
        timedRequest.timeoutInterval = timeout

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: timedRequest)
        } catch is CancellationError {
            throw RefineError.cancelled
        } catch let urlError as URLError {
            throw mapURLError(urlError, requestURL: request.url)
        } catch {
            throw RefineError.networkUnavailable(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RefineError.invalidResponse("Received a non-HTTP response.")
        }
        return (data, httpResponse)
    }

    private func mapURLError(_ error: URLError, requestURL: URL?) -> RefineError {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .timeout
        default:
            if let url = requestURL, EndpointTrust.classify(url: url) == .localNetwork {
                return .localNetworkUnavailable(
                    "Cannot reach local network server (\(url.host ?? "LAN")). Check Wi-Fi, Ollama host (0.0.0.0), and Local Network permission."
                )
            }
            if let url = requestURL, EndpointTrust.classify(url: url) == .loopback {
                return .networkUnavailable("Cannot connect to local server at \(url.absoluteString). Is Ollama running?")
            }
            return .networkUnavailable(error.localizedDescription)
        }
    }
}
