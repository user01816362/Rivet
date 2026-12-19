import Foundation

/// Optional unsaved credential/endpoint override for testing or discovering models
/// without mutating Keychain or `ProviderProfileStore`.
public struct ProviderCredentialOverride: Sendable {
    public let apiKey: String?
    public let awsCredentials: AWSSigV4Credentials?
    public let authMode: ProviderAuthMode?
    public let customAuthHeaderName: String?
    public let baseURLString: String?
    public let awsRegion: String?

    public init(
        apiKey: String? = nil,
        awsCredentials: AWSSigV4Credentials? = nil,
        authMode: ProviderAuthMode? = nil,
        customAuthHeaderName: String? = nil,
        baseURLString: String? = nil,
        awsRegion: String? = nil
    ) {
        self.apiKey = apiKey
        self.awsCredentials = awsCredentials
        self.authMode = authMode
        self.customAuthHeaderName = customAuthHeaderName
        self.baseURLString = baseURLString
        self.awsRegion = awsRegion
    }
}

/// Outcome returned by `ProviderDiscoveryClient.testConnection(...)`.
public struct ProviderConnectionTestResult: Equatable, Hashable, Sendable {
    public let isSuccess: Bool
    public let latencyMs: Int
    public let models: [DiscoveredModel]
    public let usedProbeFallback: Bool
    public let message: String
    public let checkedAt: Date

    public init(
        isSuccess: Bool,
        latencyMs: Int,
        models: [DiscoveredModel] = [],
        usedProbeFallback: Bool = false,
        message: String,
        checkedAt: Date = Date()
    ) {
        self.isSuccess = isSuccess
        self.latencyMs = max(0, latencyMs)
        self.models = models
        self.usedProbeFallback = usedProbeFallback
        self.message = message
        self.checkedAt = checkedAt
    }
}

/// 5-minute disk-backed model discovery cache (`actor`) avoiding redundant `/models` fetches.
public actor ProviderModelCache {
    public static let defaultTTLSeconds: TimeInterval = 300

    private struct CacheEntry: Codable, Sendable {
        let fetchedAt: Date
        let models: [DiscoveredModel]
    }

    private let fileURL: URL
    private let ttlSeconds: TimeInterval
    private var entries: [String: CacheEntry]

    public init(
        fileURL: URL? = nil,
        ttlSeconds: TimeInterval = defaultTTLSeconds
    ) {
        let resolvedURL = fileURL ?? Self.defaultCacheURL()
        self.fileURL = resolvedURL
        self.ttlSeconds = max(1, ttlSeconds.isFinite ? ttlSeconds : Self.defaultTTLSeconds)
        self.entries = Self.loadEntries(from: resolvedURL)
    }

    public static func cacheKey(for profile: ProviderProfile) -> String {
        "\(profile.id.uuidString.lowercased())|\(profile.baseURLString.lowercased())|\(profile.effectiveStreamingProtocol.rawValue)|\(profile.normalizedAWSRegion.lowercased())"
    }

    public func cachedModels(for key: String, now: Date = Date()) -> [DiscoveredModel]? {
        guard let entry = entries[key] else { return nil }
        if now.timeIntervalSince(entry.fetchedAt) > ttlSeconds {
            entries.removeValue(forKey: key)
            persist()
            return nil
        }
        return entry.models
    }

    public func store(models: [DiscoveredModel], for key: String, now: Date = Date()) {
        entries[key] = CacheEntry(fetchedAt: now, models: models)
        persist()
    }

    public func invalidate(for key: String) {
        entries.removeValue(forKey: key)
        persist()
    }

    public func clearAll() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    private static func loadEntries(from url: URL) -> [String: CacheEntry] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: CacheEntry].self, from: data)) ?? [:]
    }

    private static func defaultCacheURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Rivet", isDirectory: true)
            .appendingPathComponent("provider-model-cache.json")
    }
}
