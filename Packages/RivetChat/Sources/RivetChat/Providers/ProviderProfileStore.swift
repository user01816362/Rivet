import Foundation

/// Errors thrown by `ProviderProfileStore` operations.
public enum ProviderProfileStoreError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case profileNotFound(UUID)
    case duplicateProfileID(UUID)
    case cannotDeleteLastProfile
    case invalidProfileName

    public var errorDescription: String? {
        switch self {
        case .profileNotFound(let id):
            return "Provider profile '\(id.uuidString)' was not found."
        case .duplicateProfileID(let id):
            return "A provider profile with ID '\(id.uuidString)' already exists."
        case .cannotDeleteLastProfile:
            return "Cannot delete the last remaining provider profile."
        case .invalidProfileName:
            return "Provider profile display name cannot be empty."
        }
    }
}

/// Serializable disk snapshot persisted by `ProviderProfileStore`.
public struct ProviderProfileStoreSnapshot: Codable, Hashable, Sendable {
    public var profiles: [ProviderProfile]
    public var routing: ProviderRoutingConfig

    public init(profiles: [ProviderProfile], routing: ProviderRoutingConfig) {
        self.profiles = profiles
        self.routing = routing
    }
}

/// Persistent multi-profile provider store (`actor`) supporting built-in defaults
/// plus unlimited custom/local and multi-account cloud provider profiles.
public actor ProviderProfileStore {
    public static let appleOnDeviceProfileID = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01))
    public static let anthropicProfileID     = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02))
    public static let openAIProfileID        = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03))
    public static let geminiProfileID        = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04))
    public static let openRouterProfileID    = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05))
    public static let deepSeekProfileID      = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x06))
    public static let awsBedrockProfileID    = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07))
    public static let azureOpenAIProfileID   = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08))
    public static let ollamaLocalProfileID   = UUID(uuid: (0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09))

    private let fileURL: URL
    private var profiles: [ProviderProfile]
    private var routing: ProviderRoutingConfig

    public init(fileURL: URL? = nil) {
        let resolvedURL = fileURL ?? Self.defaultStorageURL()
        self.fileURL = resolvedURL

        if let loaded = Self.loadSnapshot(from: resolvedURL), !loaded.profiles.isEmpty {
            self.profiles = loaded.profiles
            var loadedRouting = loaded.routing
            if !loaded.profiles.contains(where: { $0.id == loadedRouting.activeProfileID }) {
                loadedRouting.activeProfileID = loaded.profiles[0].id
            }
            loadedRouting.maxToolTurns = ProviderRoutingConfig.clampToolTurns(loadedRouting.maxToolTurns)
            self.routing = loadedRouting
        } else {
            let defaults = Self.defaultBuiltInProfiles()
            self.profiles = defaults
            self.routing = ProviderRoutingConfig(activeProfileID: Self.appleOnDeviceProfileID)
        }
    }

    /// Sensible default built-in provider profiles seeded on first launch.
    public static func defaultBuiltInProfiles() -> [ProviderProfile] {
        [
            ProviderProfile(
                id: appleOnDeviceProfileID,
                displayName: "Apple On-Device",
                preset: .appleOnDevice,
                supportsTools: true,
                supportsVision: false,
                contextWindowTokens: nil,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: anthropicProfileID,
                displayName: "Anthropic",
                preset: .anthropic,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 200_000,
                anthropicPromptCaching: true,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: openAIProfileID,
                displayName: "OpenAI",
                preset: .openAI,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 1_000_000,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: geminiProfileID,
                displayName: "Google Gemini",
                preset: .gemini,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 1_048_576,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: openRouterProfileID,
                displayName: "OpenRouter",
                preset: .openRouter,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 200_000,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: deepSeekProfileID,
                displayName: "DeepSeek",
                preset: .deepSeek,
                supportsTools: true,
                supportsVision: false,
                contextWindowTokens: 128_000,
                isBuiltIn: true
            ),
            ProviderProfile(
                id: awsBedrockProfileID,
                displayName: "AWS Bedrock",
                preset: .awsBedrock,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 200_000,
                awsRegion: "us-east-1",
                isBuiltIn: true
            ),
            ProviderProfile(
                id: azureOpenAIProfileID,
                displayName: "Azure OpenAI",
                preset: .azureOpenAI,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 1_000_000,
                azureAPIVersion: "2025-03-01-preview",
                isBuiltIn: true
            ),
            ProviderProfile(
                id: ollamaLocalProfileID,
                displayName: "Ollama Local",
                preset: .ollama,
                supportsTools: true,
                supportsVision: true,
                contextWindowTokens: 128_000,
                isBuiltIn: true
            )
        ]
    }

    // MARK: - Queries

    public func snapshot() -> ProviderProfileStoreSnapshot {
        ProviderProfileStoreSnapshot(profiles: profiles, routing: routing)
    }

    public func allProfiles() -> [ProviderProfile] {
        profiles
    }

    public func profile(id: UUID) -> ProviderProfile? {
        profiles.first(where: { $0.id == id })
    }

    public func activeProfile() -> ProviderProfile {
        if let active = profiles.first(where: { $0.id == routing.activeProfileID }) {
            return active
        }
        return profiles[0]
    }

    public func routingConfig() -> ProviderRoutingConfig {
        routing
    }

    // MARK: - Mutations (Unlimited Custom / Multi-Account Cloud Profiles)

    @discardableResult
    public func addProfile(_ profile: ProviderProfile) throws -> ProviderProfile {
        let trimmedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProviderProfileStoreError.invalidProfileName
        }
        guard !profiles.contains(where: { $0.id == profile.id }) else {
            throw ProviderProfileStoreError.duplicateProfileID(profile.id)
        }
        var stored = profile
        stored.displayName = trimmedName
        profiles.append(stored)
        try persist()
        return stored
    }

    @discardableResult
    public func updateProfile(_ profile: ProviderProfile) throws -> ProviderProfile {
        let trimmedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProviderProfileStoreError.invalidProfileName
        }
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else {
            throw ProviderProfileStoreError.profileNotFound(profile.id)
        }
        var updated = profile
        updated.displayName = trimmedName
        profiles[index] = updated
        try persist()
        return updated
    }

    @discardableResult
    public func duplicateProfile(id: UUID, newDisplayName: String? = nil) throws -> ProviderProfile {
        guard let source = profiles.first(where: { $0.id == id }) else {
            throw ProviderProfileStoreError.profileNotFound(id)
        }
        let proposedName = newDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if let proposedName, !proposedName.isEmpty {
            resolvedName = proposedName
        } else {
            resolvedName = "\(source.displayName) Copy"
        }

        var copy = source
        copy.id = UUID()
        copy.displayName = resolvedName
        copy.isBuiltIn = false
        copy.lastTestedAt = nil
        copy.lastTestLatencyMs = nil
        profiles.append(copy)
        try persist()
        return copy
    }

    public func deleteProfile(id: UUID) throws {
        guard profiles.count > 1 else {
            throw ProviderProfileStoreError.cannotDeleteLastProfile
        }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw ProviderProfileStoreError.profileNotFound(id)
        }
        profiles.remove(at: index)

        if routing.activeProfileID == id {
            routing.activeProfileID = profiles[0].id
        }
        if routing.fallbackProfileID == id {
            routing.fallbackProfileID = nil
            routing.fallbackModelID = nil
        }
        try persist()
    }

    public func setActiveProfile(id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else {
            throw ProviderProfileStoreError.profileNotFound(id)
        }
        routing.activeProfileID = id
        try persist()
    }

    public func setFallback(profileID: UUID?, modelID: String?) throws {
        if let profileID {
            guard profiles.contains(where: { $0.id == profileID }) else {
                throw ProviderProfileStoreError.profileNotFound(profileID)
            }
        }
        routing.fallbackProfileID = profileID
        let trimmedModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        routing.fallbackModelID = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        try persist()
    }

    public func updateRoutingSettings(
        maxToolTurns: Int? = nil,
        enableAutoCheckpoint: Bool? = nil
    ) throws {
        if let maxToolTurns {
            routing.maxToolTurns = ProviderRoutingConfig.clampToolTurns(maxToolTurns)
        }
        if let enableAutoCheckpoint {
            routing.enableAutoCheckpoint = enableAutoCheckpoint
        }
        try persist()
    }

    public func recordTestResult(
        profileID: UUID,
        testedAt: Date = Date(),
        latencyMs: Int?
    ) throws {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw ProviderProfileStoreError.profileNotFound(profileID)
        }
        profiles[index].lastTestedAt = testedAt
        profiles[index].lastTestLatencyMs = latencyMs.map { max(0, $0) }
        try persist()
    }

    public func reload() throws {
        guard let loaded = Self.loadSnapshot(from: fileURL), !loaded.profiles.isEmpty else {
            return
        }
        profiles = loaded.profiles
        var nextRouting = loaded.routing
        if !profiles.contains(where: { $0.id == nextRouting.activeProfileID }) {
            nextRouting.activeProfileID = profiles[0].id
        }
        nextRouting.maxToolTurns = ProviderRoutingConfig.clampToolTurns(nextRouting.maxToolTurns)
        routing = nextRouting
    }

    // MARK: - Persistence Helpers

    private func persist() throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(ProviderProfileStoreSnapshot(profiles: profiles, routing: routing))
        try data.write(to: fileURL, options: [.atomic])
    }

    private static func loadSnapshot(from url: URL) -> ProviderProfileStoreSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ProviderProfileStoreSnapshot.self, from: data)
    }

    private static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Rivet", isDirectory: true)
            .appendingPathComponent("provider-profiles.json")
    }
}
