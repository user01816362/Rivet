import Foundation

/// Classification result produced by `EndpointURLValidator`.
public enum EndpointClassification: Equatable, Hashable, Sendable {
    case httpsRemote
    case loopbackHTTP
    case localLANHTTP
    case invalid(reason: String)

    /// Returns `true` for `.httpsRemote`, `.loopbackHTTP`, and `.localLANHTTP`.
    public var isValid: Bool {
        switch self {
        case .httpsRemote, .loopbackHTTP, .localLANHTTP:
            return true
        case .invalid:
            return false
        }
    }

    /// Returns `true` only when the endpoint targets the local loopback interface over HTTP.
    public var isLoopbackHTTP: Bool {
        if case .loopbackHTTP = self { return true }
        return false
    }
}

/// Validates and classifies provider endpoint URLs under Rivet's transport security policy:
/// - `https://` is accepted for any valid non-empty host.
/// - `http://` is accepted ONLY for loopback (`localhost`, `127.0.0.0/8`, `::1`),
///   RFC1918 private LAN (`10/8`, `172.16/12`, `192.168/16`), link-local (`169.254/16`),
///   and mDNS `*.local` hosts.
/// - Rejects non-HTTP(S) schemes, missing hosts, embedded userinfo (`user:pass@`), and fragments (`#...`).
public enum EndpointURLValidator {
    /// Classifies a raw URL string without throwing.
    public static func classify(_ urlString: String) -> EndpointClassification {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "Endpoint URL cannot be empty.")
        }
        guard let url = URL(string: trimmed) else {
            return .invalid(reason: "Endpoint URL '\(trimmed)' is not a valid URL.")
        }
        return classify(url)
    }

    /// Classifies a parsed `URL` without throwing.
    public static func classify(_ url: URL) -> EndpointClassification {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .invalid(reason: "Endpoint URL could not be parsed.")
        }
        guard let rawScheme = components.scheme?.lowercased(), !rawScheme.isEmpty else {
            return .invalid(reason: "Endpoint URL must include an http:// or https:// scheme.")
        }
        guard rawScheme == "https" || rawScheme == "http" else {
            return .invalid(reason: "Unsupported URL scheme '\(rawScheme)'. Only https:// and local http:// are allowed.")
        }
        if components.user != nil || components.password != nil {
            return .invalid(reason: "Endpoint URL must not contain embedded userinfo credentials.")
        }
        if components.fragment != nil {
            return .invalid(reason: "Endpoint URL must not contain a URL fragment.")
        }
        guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            return .invalid(reason: "Endpoint URL must include a valid host.")
        }
        if rawHost.contains("..") || rawHost.contains(" ") || rawHost.contains("\t") {
            return .invalid(reason: "Endpoint URL host '\(rawHost)' is malformed.")
        }

        if rawScheme == "https" {
            return .httpsRemote
        }

        let host = stripIPv6Brackets(rawHost)
        if isLoopbackHost(host) {
            return .loopbackHTTP
        }
        if isLocalLANHost(host) {
            return .localLANHTTP
        }
        return .invalid(
            reason: "Plaintext http:// is only permitted for loopback, RFC1918 LAN, 169.254.x.x link-local, or *.local hosts (got '\(rawHost)')."
        )
    }

    /// Validates a URL string and returns the parsed `URL` and its classification,
    /// throwing `RivetChatError.insecureEndpointScheme` if rejected.
    public static func validate(_ urlString: String) throws -> (url: URL, classification: EndpointClassification) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw RivetChatError.insecureEndpointScheme(url: urlString)
        }
        let classification = try validate(url)
        return (url, classification)
    }

    /// Validates a parsed `URL`, throwing `RivetChatError.insecureEndpointScheme` if rejected.
    @discardableResult
    public static func validate(_ url: URL) throws -> EndpointClassification {
        let classification = classify(url)
        switch classification {
        case .httpsRemote, .loopbackHTTP, .localLANHTTP:
            return classification
        case .invalid:
            throw RivetChatError.insecureEndpointScheme(url: url.absoluteString)
        }
    }

    /// Returns `true` if the URL passes `EndpointURLValidator` (HTTPS, loopback HTTP, or private LAN HTTP).
    public static func isAllowedForCredentials(_ url: URL) -> Bool {
        classify(url).isValid
    }

    /// Returns `true` if the URL targets loopback (`localhost`, `127.0.0.0/8`, or `::1`) over `http` or `https`.
    public static func isLoopback(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        return isLoopbackHost(stripIPv6Brackets(rawHost))
    }

    /// Returns `true` for loopback OR private LAN / link-local / mDNS `.local` hosts over `http` or `https`.
    public static func isLocalNetworkEndpoint(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = stripIPv6Brackets(rawHost)
        return isLoopbackHost(host) || isLocalLANHost(host)
    }

    // MARK: - Private Host Classification Helpers

    private static func stripIPv6Brackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" {
            return true
        }
        if let octets = parseIPv4Octets(host) {
            return octets[0] == 127
        }
        return false
    }

    private static func isLocalLANHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") {
            let prefix = host.dropLast(".local".count)
            if !prefix.isEmpty && !prefix.hasPrefix(".") && !prefix.hasSuffix(".") && !host.contains("..") {
                return true
            }
        }
        guard let octets = parseIPv4Octets(host) else {
            return false
        }
        // RFC1918: 10.0.0.0/8
        if octets[0] == 10 { return true }
        // RFC1918: 172.16.0.0/12
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        // RFC1918: 192.168.0.0/16
        if octets[0] == 192 && octets[1] == 168 { return true }
        // Link-local: 169.254.0.0/16
        if octets[0] == 169 && octets[1] == 254 { return true }
        return false
    }

    private static func parseIPv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty,
                  part.count <= 3,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part),
                  (0...255).contains(value) else {
                return nil
            }
            // Reject leading zeros on multi-digit octets (e.g. 0127) to prevent octal ambiguity.
            if part.count > 1 && part.first == "0" {
                return nil
            }
            octets.append(value)
        }
        return octets
    }
}
