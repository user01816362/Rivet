import Foundation

/// Origin category for an installed SDK inside the Rivet SDK store.
public enum SDKImportSourceKind: String, CaseIterable, Codable, Hashable, Sendable {
    case appleOfficialXIP
    case localArchive
    case localFolder
    case openSourceRepo
    case customHTTPS
}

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
    public let installedRelativeFolder: String
    public let canonicalName: String
    public let productBuildVersion: String?
    public let validDeploymentTargets: [String]
    public let hasSwiftTesting: Bool
    public let frameworkCount: Int
    public let tbdNormalizedForArm64: Bool
    public let sourceKind: SDKImportSourceKind
    public let sourceArchiveSHA256: String?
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
        isActive: Bool,
        installedRelativeFolder: String? = nil,
        canonicalName: String? = nil,
        productBuildVersion: String? = nil,
        validDeploymentTargets: [String] = [],
        hasSwiftTesting: Bool = false,
        frameworkCount: Int = 0,
        tbdNormalizedForArm64: Bool = false,
        sourceKind: SDKImportSourceKind = .localFolder,
        sourceArchiveSHA256: String? = nil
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
        self.installedRelativeFolder = installedRelativeFolder ?? id
        self.canonicalName = canonicalName ?? name.lowercased()
        self.productBuildVersion = productBuildVersion
        self.validDeploymentTargets = validDeploymentTargets
        self.hasSwiftTesting = hasSwiftTesting
        self.frameworkCount = frameworkCount
        self.tbdNormalizedForArm64 = tbdNormalizedForArm64
        self.sourceKind = sourceKind
        self.sourceArchiveSHA256 = sourceArchiveSHA256
        self.byteSize = byteSize
        self.compilerPairing = compilerPairing
        self.installedAt = installedAt
        self.isActive = isActive
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case platform
        case version
        case targetTriple
        case minimumOS
        case provenance
        case sha256
        case installedPath
        case installedRelativeFolder
        case canonicalName
        case productBuildVersion
        case validDeploymentTargets
        case hasSwiftTesting
        case frameworkCount
        case tbdNormalizedForArm64
        case sourceKind
        case sourceArchiveSHA256
        case byteSize
        case compilerPairing
        case installedAt
        case isActive
    }

    /// Backwards-compatible decoder supplying safe defaults for fields introduced after v1.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        self.id = id
        self.name = name
        self.platform = try c.decode(String.self, forKey: .platform)
        self.version = try c.decode(String.self, forKey: .version)
        self.targetTriple = try c.decode(String.self, forKey: .targetTriple)
        self.minimumOS = try c.decode(String.self, forKey: .minimumOS)
        self.provenance = try c.decode(String.self, forKey: .provenance)
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.installedPath = try c.decode(String.self, forKey: .installedPath)
        self.installedRelativeFolder = try c.decodeIfPresent(String.self, forKey: .installedRelativeFolder) ?? id
        self.canonicalName = try c.decodeIfPresent(String.self, forKey: .canonicalName) ?? name.lowercased()
        self.productBuildVersion = try c.decodeIfPresent(String.self, forKey: .productBuildVersion)
        self.validDeploymentTargets = try c.decodeIfPresent([String].self, forKey: .validDeploymentTargets) ?? []
        self.hasSwiftTesting = try c.decodeIfPresent(Bool.self, forKey: .hasSwiftTesting) ?? false
        self.frameworkCount = try c.decodeIfPresent(Int.self, forKey: .frameworkCount) ?? 0
        self.tbdNormalizedForArm64 = try c.decodeIfPresent(Bool.self, forKey: .tbdNormalizedForArm64) ?? false
        self.sourceKind = try c.decodeIfPresent(SDKImportSourceKind.self, forKey: .sourceKind) ?? .localFolder
        self.sourceArchiveSHA256 = try c.decodeIfPresent(String.self, forKey: .sourceArchiveSHA256)
        self.byteSize = try c.decode(UInt64.self, forKey: .byteSize)
        self.compilerPairing = try c.decode(String.self, forKey: .compilerPairing)
        self.installedAt = try c.decode(Date.self, forKey: .installedAt)
        self.isActive = try c.decode(Bool.self, forKey: .isActive)
    }

    /// Returns a copy with `installedPath` rebased to `newPath` (used across iOS container UUID rotations).
    public func withRebasedInstalledPath(_ newPath: String) -> InstalledSDKRecord {
        InstalledSDKRecord(
            id: id,
            name: name,
            platform: platform,
            version: version,
            targetTriple: targetTriple,
            minimumOS: minimumOS,
            provenance: provenance,
            sha256: sha256,
            installedPath: newPath,
            byteSize: byteSize,
            compilerPairing: compilerPairing,
            installedAt: installedAt,
            isActive: isActive,
            installedRelativeFolder: installedRelativeFolder,
            canonicalName: canonicalName,
            productBuildVersion: productBuildVersion,
            validDeploymentTargets: validDeploymentTargets,
            hasSwiftTesting: hasSwiftTesting,
            frameworkCount: frameworkCount,
            tbdNormalizedForArm64: tbdNormalizedForArm64,
            sourceKind: sourceKind,
            sourceArchiveSHA256: sourceArchiveSHA256
        )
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
