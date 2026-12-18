import Foundation

/// Persisted metadata for an installed, digest-verified SDK inside the Rivet SDK store.
public struct InstalledSDKRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let platform: String
    public let version: String
    public let targetTriple: String
    public let minimumOS: String
    public let provenance: String
    public let sha256: String
    public let installedPath: String
    public let byteSize: UInt64
    public let compilerPairing: String
    public let installedAt: Date
    public var isActive: Bool

    public init(
        id: String,
        name: String,
        platform: String,
        version: String,
        targetTriple: String,
        minimumOS: String,
        provenance: String,
        sha256: String,
        installedPath: String,
        byteSize: UInt64,
        compilerPairing: String,
        installedAt: Date,
        isActive: Bool
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.version = version
        self.targetTriple = targetTriple
        self.minimumOS = minimumOS
        self.provenance = provenance
        self.sha256 = sha256
        self.installedPath = installedPath
        self.byteSize = byteSize
        self.compilerPairing = compilerPairing
        self.installedAt = installedAt
        self.isActive = isActive
    }
}

/// Lifecycle phases for transactional SDK staging and atomic installation.
public enum SDKStagePhase: String, Codable, Hashable, Sendable {
    case idle
    case validatingManifest
    case staging
    case verifyingDigest
    case swappingAtomically
    case rolledBack
    case installed
}

/// Caller-supplied manifest metadata validated before staging an imported or authorized SDK.
public struct SDKManifestInput: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let platform: String
    public let version: String
    public let targetTriple: String
    public let minimumOS: String
    public let provenance: String
    public let expectedSHA256: String
    public let compilerPairing: String
    public let isProprietaryBundledAttempt: Bool

    public init(
        id: String,
        name: String,
        platform: String,
        version: String,
        targetTriple: String,
        minimumOS: String,
        provenance: String,
        expectedSHA256: String,
        compilerPairing: String,
        isProprietaryBundledAttempt: Bool = false
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.version = version
        self.targetTriple = targetTriple
        self.minimumOS = minimumOS
        self.provenance = provenance
        self.expectedSHA256 = expectedSHA256
        self.compilerPairing = compilerPairing
        self.isProprietaryBundledAttempt = isProprietaryBundledAttempt
    }
}
