import Darwin
import Foundation

public struct EndpointOrigin: Sendable, Codable, Hashable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init(scheme: String, host: String, port: Int) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        self.port = port
    }
}

public struct ValidatedEndpoint: Sendable, Codable, Hashable {
    public let url: URL
    public let origin: EndpointOrigin
    public let host: String

    public init(url: URL, origin: EndpointOrigin, host: String) {
        self.url = url
        self.origin = origin
        self.host = host
    }
}

public struct RedirectDecision: Sendable, Codable, Hashable {
    public let allowed: Bool
    public let stripCredentials: Bool
    public let originChanged: Bool
    public let previousOrigin: EndpointOrigin
    public let nextOrigin: EndpointOrigin?
    public let reason: String?

    public init(
        allowed: Bool,
        stripCredentials: Bool,
        originChanged: Bool,
        previousOrigin: EndpointOrigin,
        nextOrigin: EndpointOrigin?,
        reason: String? = nil
    ) {
        self.allowed = allowed
        self.stripCredentials = stripCredentials
        self.originChanged = originChanged
        self.previousOrigin = previousOrigin
        self.nextOrigin = nextOrigin
        self.reason = reason
    }
}

/// Validates external URLs for HTTPS-only access, SSRF private/loopback blocking,
/// and credential-stripping cross-origin redirect protection (P5).
public enum EndpointValidator: Sendable {
    public static func validateExternalHTTPS(_ url: URL) throws -> ValidatedEndpoint {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              !rawScheme.isEmpty else {
            throw VelaError.networkBlocked(
                summary: "The URL is missing a valid scheme.",
                code: "ENDPOINT_MISSING_SCHEME"
            )
        }

        guard rawScheme == "https" else {
            throw VelaError.networkBlocked(
                summary: "Only HTTPS connections are allowed (blocked '\(rawScheme)').",
                code: "ENDPOINT_INSECURE_SCHEME"
            )
        }

        if components.user != nil || components.password != nil {
            throw VelaError.networkBlocked(
                summary: "URLs containing embedded credentials are not allowed.",
                code: "ENDPOINT_EMBEDDED_CREDENTIALS"
            )
        }

        guard let rawHost = components.host, !rawHost.isEmpty else {
            throw VelaError.networkBlocked(
                summary: "The URL is missing a host name.",
                code: "ENDPOINT_MISSING_HOST"
            )
        }

        let normalizedHost = normalizeHost(rawHost)
        guard !normalizedHost.isEmpty else {
            throw VelaError.networkBlocked(
                summary: "The URL host name is empty.",
                code: "ENDPOINT_EMPTY_HOST"
            )
        }

        if isBlockedHostName(normalizedHost) {
            throw VelaError.networkBlocked(
                summary: "Connections to local or internal network addresses are blocked.",
                code: "ENDPOINT_SSRF_HOSTNAME"
            )
        }

        if let ipv4 = parseIPv4Address(normalizedHost) {
            if isBlockedIPv4(ipv4) {
                throw VelaError.networkBlocked(
                    summary: "Connections to private, loopback, or link-local IPv4 addresses are blocked.",
                    code: "ENDPOINT_SSRF_IPV4"
                )
            }
        } else if let ipv6Bytes = parseIPv6Bytes(normalizedHost) {
            if isBlockedIPv6(ipv6Bytes) {
                throw VelaError.networkBlocked(
                    summary: "Connections to private, loopback, or link-local IPv6 addresses are blocked.",
                    code: "ENDPOINT_SSRF_IPV6"
                )
            }
        }

        let port = components.port ?? 443
        guard (1...65535).contains(port) else {
            throw VelaError.networkBlocked(
                summary: "The URL specifies an invalid port.",
                code: "ENDPOINT_INVALID_PORT"
            )
        }

        let origin = EndpointOrigin(scheme: rawScheme, host: normalizedHost, port: port)
        return ValidatedEndpoint(url: url, origin: origin, host: normalizedHost)
    }

    public static func evaluateRedirect(
        from originalURL: URL,
        to destinationURL: URL,
        approvedHosts: Set<String>? = nil
    ) -> RedirectDecision {
        let previousOrigin = extractOriginFallback(from: originalURL)

        guard let validatedDestination = try? validateExternalHTTPS(destinationURL) else {
            return RedirectDecision(
                allowed: false,
                stripCredentials: true,
                originChanged: true,
                previousOrigin: previousOrigin,
                nextOrigin: nil,
                reason: "Redirect destination failed HTTPS or network safety validation."
            )
        }

        let originChanged = previousOrigin != validatedDestination.origin
        if let approvedHosts {
            let lowerApproved = Set(approvedHosts.map { normalizeHost($0) })
            if !lowerApproved.contains(validatedDestination.host) {
                return RedirectDecision(
                    allowed: false,
                    stripCredentials: true,
                    originChanged: originChanged,
                    previousOrigin: previousOrigin,
                    nextOrigin: validatedDestination.origin,
                    reason: "Redirect destination host '\(validatedDestination.host)' is outside the approved source policy."
                )
            }
        }

        // Cross-origin redirects must NEVER carry the previous session's credentials (P5).
        return RedirectDecision(
            allowed: true,
            stripCredentials: originChanged,
            originChanged: originChanged,
            previousOrigin: previousOrigin,
            nextOrigin: validatedDestination.origin,
            reason: originChanged ? "Origin changed; session credentials stripped." : nil
        )
    }

    private static func extractOriginFallback(from url: URL) -> EndpointOrigin {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = normalizeHost(url.host ?? "")
        let defaultPort = scheme == "https" ? 443 : 80
        return EndpointOrigin(scheme: scheme, host: host, port: url.port ?? defaultPort)
    }

    private static func normalizeHost(_ host: String) -> String {
        var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        if let zoneIndex = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<zoneIndex])
        }
        return trimmed
    }

    private static func isBlockedHostName(_ host: String) -> Bool {
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".arpa")
            || host == "metadata.google.internal" {
            return true
        }
        return false
    }

    /// Parses standard dotted-quad as well as single-integer / hex / octal IPv4 forms
    /// so obfuscated loopback addresses (e.g. `2130706433`, `0x7f000001`, `0177.0.0.1`) are caught.
    private static func parseIPv4Address(_ host: String) -> UInt32? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 {
            return UInt32(bigEndian: addr.s_addr)
        }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }

        var numericParts: [UInt64] = []
        numericParts.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty else { return nil }
            let str = String(part)
            let parsed: UInt64?
            if str.hasPrefix("0x") {
                parsed = UInt64(str.dropFirst(2), radix: 16)
            } else if str.hasPrefix("0"), str.count > 1 {
                parsed = UInt64(str.dropFirst(), radix: 8)
            } else {
                parsed = UInt64(str, radix: 10)
            }
            guard let value = parsed else { return nil }
            numericParts.append(value)
        }

        switch numericParts.count {
        case 1:
            guard numericParts[0] <= UInt64(UInt32.max) else { return nil }
            return UInt32(numericParts[0])
        case 2:
            guard numericParts[0] <= 0xFF, numericParts[1] <= 0xFF_FFFF else { return nil }
            return (UInt32(numericParts[0]) << 24) | UInt32(numericParts[1])
        case 3:
            guard numericParts[0] <= 0xFF, numericParts[1] <= 0xFF, numericParts[2] <= 0xFFFF else { return nil }
            return (UInt32(numericParts[0]) << 24) | (UInt32(numericParts[1]) << 16) | UInt32(numericParts[2])
        case 4:
            guard numericParts.allSatisfy({ $0 <= 0xFF }) else { return nil }
            return (UInt32(numericParts[0]) << 24)
                | (UInt32(numericParts[1]) << 16)
                | (UInt32(numericParts[2]) << 8)
                | UInt32(numericParts[3])
        default:
            return nil
        }
    }

    private static func isBlockedIPv4(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xFF
        let b = (ip >> 16) & 0xFF
        if a == 0 { return true }                       // 0.0.0.0/8 (unspecified)
        if a == 10 { return true }                      // 10.0.0.0/8 (RFC 1918)
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 (CGNAT)
        if a == 127 { return true }                     // 127.0.0.0/8 (loopback)
        if a == 169 && b == 254 { return true }         // 169.254.0.0/16 (link-local / metadata)
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12 (RFC 1918)
        if a == 192 && b == 168 { return true }         // 192.168.0.0/16 (RFC 1918)
        if a >= 224 { return true }                     // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved
        return false
    }

    private static func parseIPv6Bytes(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else {
            return nil
        }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func isBlockedIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        // :: (unspecified)
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        // ::1 (loopback)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        // fc00::/7 (unique local)
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // fe80::/10 (link-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // ff00::/8 (multicast)
        if bytes[0] == 0xFF { return true }
        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        let isIPv4Mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isIPv4Mapped {
            let embeddedIPv4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isBlockedIPv4(embeddedIPv4)
        }
        return false
    }
}
