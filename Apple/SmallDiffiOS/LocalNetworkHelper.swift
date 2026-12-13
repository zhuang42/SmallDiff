import Foundation
import Network
import SmallDiffCore

enum LocalNetworkProbeOutcome: Equatable {
    case reachable
    case permissionDenied
    case unreachable(String)
}

/// Performs a brief foreground TCP probe using Network.framework when testing a LAN Ollama server.
/// Per Apple TN3179, running this inside the foreground host app triggers the system Local Network
/// privacy alert (which custom keyboard extensions cannot present themselves) and lets us detect
/// `NWPath.UnsatisfiedReason.localNetworkDenied`.
enum LocalNetworkHelper {
    static func probeIfLocalNetwork(url: URL) async -> LocalNetworkProbeOutcome? {
        guard EndpointTrust.classify(url: url) == .localNetwork,
              let host = url.host,
              !host.isEmpty else {
            return nil
        }

        let portValue = UInt16(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))
        guard let port = NWEndpoint.Port(rawValue: portValue) else {
            return .unreachable("Invalid port.")
        }

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.smalldiff.ios.lan.probe")
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
            let gate = ProbeCompletionGate { outcome in
                connection.cancel()
                continuation.resume(returning: outcome)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.finish(.reachable)
                case .waiting(let error):
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        gate.finish(.permissionDenied)
                    } else {
                        gate.finish(.unreachable(error.localizedDescription))
                    }
                case .failed(let error):
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        gate.finish(.permissionDenied)
                    } else {
                        gate.finish(.unreachable(error.localizedDescription))
                    }
                default:
                    break
                }
            }

            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .seconds(3)) {
                if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    gate.finish(.permissionDenied)
                } else {
                    gate.finish(.unreachable("Local network host \(host):\(portValue) did not respond."))
                }
            }
        }
    }
}

private final class ProbeCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let completion: (LocalNetworkProbeOutcome) -> Void

    init(completion: @escaping (LocalNetworkProbeOutcome) -> Void) {
        self.completion = completion
    }

    func finish(_ outcome: LocalNetworkProbeOutcome) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        lock.unlock()
        completion(outcome)
    }
}
