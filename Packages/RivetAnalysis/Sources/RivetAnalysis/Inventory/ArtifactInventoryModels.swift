import Foundation

/// High-level resource classification for bundle inventory size breakdowns.
public enum ResourceCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case executables
    case frameworks
    case assetsAndResources
    case localizations
    case metadata
    case extensions
    case other
}

/// Aggregated file count, compressed bytes, and expanded bytes per resource category.
public struct ResourceCategorySummary: Codable, Hashable, Sendable {
    public let category: ResourceCategory
    public let fileCount: Int
    public let compressedBytes: UInt64
    public let expandedBytes: UInt64

    public init(
        category: ResourceCategory,
        fileCount: Int,
        compressedBytes: UInt64,
        expandedBytes: UInt64
    ) {
        self.category = category
        self.fileCount = fileCount
        self.compressedBytes = compressedBytes
        self.expandedBytes = expandedBytes
    }
}

/// Single file entry recorded in an artifact inventory.
public struct InventoryFileEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let category: ResourceCategory
    public let fileKind: ArtifactFileKind
    public let compressedBytes: UInt64
    public let expandedBytes: UInt64
    public let isEncrypted: Bool
    public let coordinate: EvidenceCoordinate

    public init(
        relativePath: String,
        category: ResourceCategory,
        fileKind: ArtifactFileKind,
        compressedBytes: UInt64,
        expandedBytes: UInt64,
        isEncrypted: Bool,
        coordinate: EvidenceCoordinate
    ) {
        self.relativePath = relativePath
        self.category = category
        self.fileKind = fileKind
        self.compressedBytes = compressedBytes
        self.expandedBytes = expandedBytes
        self.isEncrypted = isEncrypted
        self.coordinate = coordinate
    }
}

/// Parsed `.lproj/*.strings` localization summary.
public struct LocalizationSummary: Codable, Hashable, Sendable {
    public let locale: String
    public let relativePath: String
    public let keyCount: Int
    public let keys: [String]
    public let expandedBytes: UInt64
    public let coordinate: EvidenceCoordinate

    public init(
        locale: String,
        relativePath: String,
        keyCount: Int,
        keys: [String],
        expandedBytes: UInt64,
        coordinate: EvidenceCoordinate
    ) {
        self.locale = locale
        self.relativePath = relativePath
        self.keyCount = keyCount
        self.keys = keys
        self.expandedBytes = expandedBytes
        self.coordinate = coordinate
    }
}

/// Parsed `PrivacyInfo.xcprivacy` manifest summary.
public struct PrivacyManifestSummary: Codable, Hashable, Sendable {
    public let relativePath: String
    public let trackingEnabled: Bool?
    public let trackingDomains: [String]
    public let collectedDataTypes: [String]
    public let accessedAPITypes: [String: [String]]
    public let coordinate: EvidenceCoordinate

    public init(
        relativePath: String,
        trackingEnabled: Bool?,
        trackingDomains: [String],
        collectedDataTypes: [String],
        accessedAPITypes: [String: [String]],
        coordinate: EvidenceCoordinate
    ) {
        self.relativePath = relativePath
        self.trackingEnabled = trackingEnabled
        self.trackingDomains = trackingDomains
        self.collectedDataTypes = collectedDataTypes
        self.accessedAPITypes = accessedAPITypes
        self.coordinate = coordinate
    }
}

/// Parsed bundle `Info.plist` metadata for an app or embedded framework.
public struct BundleMetadata: Codable, Hashable, Sendable {
    public let rootPath: String
    public let bundleIdentifier: String?
    public let displayName: String?
    public let executableName: String?
    public let shortVersion: String?
    public let buildVersion: String?
    public let minimumOSVersion: String?
    public let packageType: String?
    public let rawInfoPlist: [String: String]

    public init(
        rootPath: String,
        bundleIdentifier: String?,
        displayName: String?,
        executableName: String?,
        shortVersion: String?,
        buildVersion: String?,
        minimumOSVersion: String?,
        packageType: String?,
        rawInfoPlist: [String: String]
    ) {
        self.rootPath = rootPath
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.executableName = executableName
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.minimumOSVersion = minimumOSVersion
        self.packageType = packageType
        self.rawInfoPlist = rawInfoPlist
    }
}

/// Distinct inventory record for an embedded `PlugIns/*.appex` app extension.
public struct ExtensionInventoryRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let bundleIdentifier: String?
    public let displayName: String?
    public let executableName: String?
    public let extensionPointIdentifier: String?
    public let compressedBytes: UInt64
    public let expandedBytes: UInt64
    public let binaries: [MachOBinaryReport]
    public let coordinate: EvidenceCoordinate

    public init(
        relativePath: String,
        bundleIdentifier: String?,
        displayName: String?,
        executableName: String?,
        extensionPointIdentifier: String?,
        compressedBytes: UInt64,
        expandedBytes: UInt64,
        binaries: [MachOBinaryReport],
        coordinate: EvidenceCoordinate
    ) {
        self.relativePath = relativePath
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.executableName = executableName
        self.extensionPointIdentifier = extensionPointIdentifier
        self.compressedBytes = compressedBytes
        self.expandedBytes = expandedBytes
        self.binaries = binaries
        self.coordinate = coordinate
    }
}

/// Complete inventory-first analysis snapshot of an IPA, ZIP, `.app` bundle, or standalone Mach-O.
public struct ArtifactInventory: Codable, Hashable, Sendable {
    public let artifactName: String
    public let artifactDigest: String
    public let artifactKind: ArtifactFileKind
    public let parserVersion: String
    public let compressedBytes: UInt64
    public let expandedBytes: UInt64
    public let bundle: BundleMetadata?
    public let extensions: [ExtensionInventoryRecord]
    public let frameworks: [BundleMetadata]
    public let privacyManifests: [PrivacyManifestSummary]
    public let localizations: [LocalizationSummary]
    public let resourceBreakdown: [ResourceCategorySummary]
    public let entries: [InventoryFileEntry]
    public let binaries: [MachOBinaryReport]
    public let warnings: [AnalysisWarning]
    public let provisioningProfile: MobileProvisionSummary?

    public init(
        artifactName: String,
        artifactDigest: String,
        artifactKind: ArtifactFileKind,
        parserVersion: String = RivetAnalysisConstants.parserVersion,
        compressedBytes: UInt64,
        expandedBytes: UInt64,
        bundle: BundleMetadata?,
        extensions: [ExtensionInventoryRecord],
        frameworks: [BundleMetadata],
        privacyManifests: [PrivacyManifestSummary],
        localizations: [LocalizationSummary],
        resourceBreakdown: [ResourceCategorySummary],
        entries: [InventoryFileEntry],
        binaries: [MachOBinaryReport],
        warnings: [AnalysisWarning],
        provisioningProfile: MobileProvisionSummary? = nil
    ) {
        self.artifactName = artifactName
        self.artifactDigest = artifactDigest
        self.artifactKind = artifactKind
        self.parserVersion = parserVersion
        self.compressedBytes = compressedBytes
        self.expandedBytes = expandedBytes
        self.bundle = bundle
        self.extensions = extensions
        self.frameworks = frameworks
        self.privacyManifests = privacyManifests
        self.localizations = localizations
        self.resourceBreakdown = resourceBreakdown
        self.entries = entries
        self.binaries = binaries
        self.warnings = warnings
        self.provisioningProfile = provisioningProfile
    }

    private enum CodingKeys: String, CodingKey {
        case artifactName, artifactDigest, artifactKind, parserVersion
        case compressedBytes, expandedBytes, bundle, extensions, frameworks
        case privacyManifests, localizations, resourceBreakdown, entries, binaries
        case warnings, provisioningProfile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.artifactName = try c.decode(String.self, forKey: .artifactName)
        self.artifactDigest = try c.decode(String.self, forKey: .artifactDigest)
        self.artifactKind = try c.decode(ArtifactFileKind.self, forKey: .artifactKind)
        self.parserVersion = try c.decode(String.self, forKey: .parserVersion)
        self.compressedBytes = try c.decode(UInt64.self, forKey: .compressedBytes)
        self.expandedBytes = try c.decode(UInt64.self, forKey: .expandedBytes)
        self.bundle = try c.decodeIfPresent(BundleMetadata.self, forKey: .bundle)
        self.extensions = try c.decode([ExtensionInventoryRecord].self, forKey: .extensions)
        self.frameworks = try c.decode([BundleMetadata].self, forKey: .frameworks)
        self.privacyManifests = try c.decode([PrivacyManifestSummary].self, forKey: .privacyManifests)
        self.localizations = try c.decode([LocalizationSummary].self, forKey: .localizations)
        self.resourceBreakdown = try c.decode([ResourceCategorySummary].self, forKey: .resourceBreakdown)
        self.entries = try c.decode([InventoryFileEntry].self, forKey: .entries)
        self.binaries = try c.decode([MachOBinaryReport].self, forKey: .binaries)
        self.warnings = try c.decode([AnalysisWarning].self, forKey: .warnings)
        self.provisioningProfile = try c.decodeIfPresent(MobileProvisionSummary.self, forKey: .provisioningProfile)
    }
}
