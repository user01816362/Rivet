import Foundation

/// Actor-isolated JSON store for SSH connection profiles persisted in
/// `Application Support/Rivet/ssh-profiles.json`.
/// Enforces TOFU (Trust-On-First-Use) host-key fingerprint pinning and never stores secrets.
public actor SSHProfileStore {
    public let fileURL: URL
    private var storedProfiles: [SSHConnectionProfile]

    /// Creates a store backed by `fileURL`. Defaults to `Application Support/Rivet/ssh-profiles.json`.
    public init(fileURL: URL? = nil) throws {
        let resolvedURL = try fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        self.storedProfiles = try Self.loadFromDisk(at: resolvedURL)
    }

    /// Returns the default `Application Support/Rivet/ssh-profiles.json` URL.
    public static func defaultFileURL() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base
            .appendingPathComponent("Rivet", isDirectory: true)
            .appendingPathComponent("ssh-profiles.json", isDirectory: false)
    }

    public func profiles() -> [SSHConnectionProfile] {
        storedProfiles.sorted { lhs, rhs in
            if lhs.name.localizedCaseInsensitiveCompare(rhs.name) != .orderedSame {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public func profile(id: UUID) -> SSHConnectionProfile? {
        storedProfiles.first { $0.id == id }
    }

    public func reload() throws -> [SSHConnectionProfile] {
        let loaded = try Self.loadFromDisk(at: fileURL)
        storedProfiles = loaded
        return profiles()
    }

    @discardableResult
    public func add(_ profile: SSHConnectionProfile) throws -> SSHConnectionProfile {
        try profile.validate()
        var draft = storedProfiles
        draft.removeAll { $0.id == profile.id }
        draft.append(profile)
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
        return profile
    }

    @discardableResult
    public func update(_ profile: SSHConnectionProfile) throws -> SSHConnectionProfile {
        try profile.validate()
        guard let index = storedProfiles.firstIndex(where: { $0.id == profile.id }) else {
            throw SSHError.profileNotFound(id: profile.id)
        }
        var draft = storedProfiles
        draft[index] = profile
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
        return profile
    }

    public func delete(id: UUID) throws {
        var draft = storedProfiles
        draft.removeAll { $0.id == id }
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
    }

    /// Persists a trusted SHA-256 host key fingerprint for `profileID`.
    @discardableResult
    public func recordHostKeyFingerprint(
        _ fingerprint: String,
        for profileID: UUID
    ) throws -> SSHConnectionProfile {
        guard let index = storedProfiles.firstIndex(where: { $0.id == profileID }) else {
            throw SSHError.profileNotFound(id: profileID)
        }
        var draft = storedProfiles
        draft[index].trustedHostKeyFingerprint = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
        return draft[index]
    }

    /// Clears a pinned host key fingerprint after out-of-band verification of a rebuilt server.
    @discardableResult
    public func clearHostKeyFingerprint(for profileID: UUID) throws -> SSHConnectionProfile {
        guard let index = storedProfiles.firstIndex(where: { $0.id == profileID }) else {
            throw SSHError.profileNotFound(id: profileID)
        }
        var draft = storedProfiles
        draft[index].trustedHostKeyFingerprint = nil
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
        return draft[index]
    }

    /// Records the most recent successful SSH connection timestamp for `profileID`.
    @discardableResult
    public func recordConnected(
        profileID: UUID,
        at date: Date = Date()
    ) throws -> SSHConnectionProfile {
        guard let index = storedProfiles.firstIndex(where: { $0.id == profileID }) else {
            throw SSHError.profileNotFound(id: profileID)
        }
        var draft = storedProfiles
        draft[index].lastConnectedAt = date
        try Self.saveToDisk(draft, at: fileURL)
        storedProfiles = draft
        return draft[index]
    }

    /// Evaluates TOFU host key trust for `profileID`:
    /// - If no fingerprint is recorded yet, pins `fingerprint` and returns `true` (first connection).
    /// - If the recorded fingerprint matches `fingerprint`, returns `false`.
    /// - If the recorded fingerprint differs, throws `SSHError.hostKeyMismatch` without overwriting!
    public func verifyOrTrustHostKey(
        fingerprint: String,
        for profileID: UUID
    ) throws -> Bool {
        guard let existing = storedProfiles.first(where: { $0.id == profileID }) else {
            throw SSHError.profileNotFound(id: profileID)
        }
        let normalized = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trusted = existing.trustedHostKeyFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trusted.isEmpty {
            guard trusted == normalized else {
                throw SSHError.hostKeyMismatch(
                    host: existing.host,
                    expected: trusted,
                    actual: normalized
                )
            }
            return false
        }
        _ = try recordHostKeyFingerprint(normalized, for: profileID)
        return true
    }

    // MARK: - Disk Persistence

    private static func loadFromDisk(at url: URL) throws -> [SSHConnectionProfile] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([SSHConnectionProfile].self, from: data)
        } catch {
            throw SSHError.persistenceFailed(path: url.path, reason: error.localizedDescription)
        }
    }

    private static func saveToDisk(_ profiles: [SSHConnectionProfile], at url: URL) throws {
        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(profiles)
            try data.write(to: url, options: .atomic)
        } catch {
            throw SSHError.persistenceFailed(path: url.path, reason: error.localizedDescription)
        }
    }
}
