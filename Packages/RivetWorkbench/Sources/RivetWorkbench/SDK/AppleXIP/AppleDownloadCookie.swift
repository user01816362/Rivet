import Foundation

/// Redacted Apple Developer download authentication cookie.
/// Both `name` and `value` are private and never exposed through string interpolation,
/// `debugDescription`, or Swift reflection (`Mirror`).
public struct AppleDownloadCookie: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let name: String
    private let value: String

    public init(name: String = "ADCDownloadAuth", value: String) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEmpty: Bool {
        name.isEmpty || value.isEmpty
    }

    public var description: String {
        "<redacted>"
    }

    public var debugDescription: String {
        "<redacted>"
    }

    public var customMirror: Mirror {
        Mirror(self, children: [("redacted", "<redacted>")])
    }

    /// Raw HTTP `Cookie` header value (`name=value`). Internal so callers cannot accidentally log it.
    internal var cookieHeaderValue: String {
        "\(name)=\(value)"
    }

    /// Returns `true` only for `apple.com` or strict subdomains (`*.apple.com`),
    /// preventing cookie exfiltration to lookalike hosts such as `notapple.com`.
    public static func isAppleDomain(_ domain: String) -> Bool {
        let normalized = domain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return false }
        return normalized == "apple.com" || normalized.hasSuffix(".apple.com")
    }
}

/// Supplies an authenticated Apple Developer download session cookie on demand.
public protocol AppleSessionProvider: Sendable {
    func downloadCookie() async throws -> AppleDownloadCookie
}

/// Thread-safe in-memory Apple Developer session holding a single download cookie
/// (never persisted to disk or shared cookie storage).
public final class InMemoryAppleSession: AppleSessionProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var storedCookie: AppleDownloadCookie?

    public init(cookie: AppleDownloadCookie? = nil) {
        self.storedCookie = cookie
    }

    public var hasCookie: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let storedCookie else { return false }
        return !storedCookie.isEmpty
    }

    public func store(_ cookie: AppleDownloadCookie) {
        lock.lock()
        self.storedCookie = cookie
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        self.storedCookie = nil
        lock.unlock()
    }

    public func downloadCookie() async throws -> AppleDownloadCookie {
        lock.lock()
        let cookie = storedCookie
        lock.unlock()
        guard let cookie, !cookie.isEmpty else {
            throw AppleXIPInstallError.sessionExpired
        }
        return cookie
    }
}
