import Foundation

public enum EndpointLocality: String, Equatable, Sendable {
    case loopback
    case localNetwork
    case external
}

public enum EndpointTrust {
    public static func normalizedOrigin(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        if let port = url.port {
            let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            return isDefaultPort ? "\(scheme)://\(formattedHost)" : "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    public static func classify(url: URL) -> EndpointLocality {
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return .external
        }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost

        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" {
            return .loopback
        }

        if let ipv4 = parseIPv4(host) {
            if ipv4.0 == 127 {
                return .loopback
            }
            if ipv4.0 == 10 {
                return .localNetwork
            }
            if ipv4.0 == 172 && (16...31).contains(ipv4.1) {
                return .localNetwork
            }
            if ipv4.0 == 192 && ipv4.1 == 168 {
                return .localNetwork
            }
            if ipv4.0 == 169 && ipv4.1 == 254 {
                return .localNetwork
            }
            return .external
        }

        if host.hasSuffix(".local") || host == "local" {
            return .localNetwork
        }

        if isLocalIPv6(host) {
            return .localNetwork
        }

        return .external
    }

    public static func requiresExternalConsent(for url: URL) -> Bool {
        classify(url: url) == .external
    }

    private static func parseIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, let value = UInt8(part) else { return nil }
            octets.append(value)
        }
        return (octets[0], octets[1], octets[2], octets[3])
    }

    private static func isLocalIPv6(_ host: String) -> Bool {
        let stripped = host
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: "%", maxSplits: 1)
            .first
            .map(String.init) ?? host

        guard stripped.contains(":") else { return false }
        let lower = stripped.lowercased()
        // Link-local fe80::/10 (fe80..febf) or Unique Local fc00::/7 (fc.. / fd..)
        if lower.hasPrefix("fc") || lower.hasPrefix("fd") {
            return true
        }
        if lower.hasPrefix("fe8") || lower.hasPrefix("fe9") || lower.hasPrefix("fea") || lower.hasPrefix("feb") {
            return true
        }
        return false
    }
}
