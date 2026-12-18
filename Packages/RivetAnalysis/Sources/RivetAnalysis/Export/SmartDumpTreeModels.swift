import Foundation

/// Controls how much detail `SmartDumpTreeExporter` materializes into the dump tree.
public enum DumpProfile: String, CaseIterable, Codable, Hashable, Sendable {
    case quickTriage
    case standard
    case fullBundle
}

/// Compact per-target summary stored inside `manifest.json` (< 20 KiB cap).
public struct SmartDumpTargetSummary: Codable, Hashable, Sendable {
    public let slug: String
    public let relativePath: String
    public let architectures: [String]
    public let isEncrypted: Bool
    public let symbolCount: Int
    public let objcClassCount: Int
    public let swiftTypeCount: Int
    public let stringCount: Int

    public init(
        slug: String,
        relativePath: String,
        architectures: [String],
        isEncrypted: Bool,
        symbolCount: Int,
        objcClassCount: Int,
        swiftTypeCount: Int,
        stringCount: Int
    ) {
        self.slug = slug
        self.relativePath = relativePath
        self.architectures = architectures
        self.isEncrypted = isEncrypted
        self.symbolCount = symbolCount
        self.objcClassCount = objcClassCount
        self.swiftTypeCount = swiftTypeCount
        self.stringCount = stringCount
    }
}

/// Lightweight manifest written to `Evidence/<artifactDigest>/<parserSlug>/manifest.json` (< 20 KiB).
public struct SmartDumpManifest: Codable, Hashable, Sendable {
    public let toolName: String
    public let artifactName: String
    public let artifactDigest: String
    public let parserVersion: String
    public let parserSlug: String
    public let profile: DumpProfile
    public let generatedAt: Date
    public let bundleIdentifier: String?
    public let shortVersion: String?
    public let warningCount: Int
    public let encryptionBoundaryCount: Int
    public let totalTargetCount: Int
    public let targets: [SmartDumpTargetSummary]
    public let topLevelFiles: [String]

    public init(
        toolName: String = "Rivet",
        artifactName: String,
        artifactDigest: String,
        parserVersion: String,
        parserSlug: String,
        profile: DumpProfile,
        generatedAt: Date,
        bundleIdentifier: String?,
        shortVersion: String?,
        warningCount: Int,
        encryptionBoundaryCount: Int,
        totalTargetCount: Int,
        targets: [SmartDumpTargetSummary],
        topLevelFiles: [String]
    ) {
        self.toolName = toolName
        self.artifactName = artifactName
        self.artifactDigest = artifactDigest
        self.parserVersion = parserVersion
        self.parserSlug = parserSlug
        self.profile = profile
        self.generatedAt = generatedAt
        self.bundleIdentifier = bundleIdentifier
        self.shortVersion = shortVersion
        self.warningCount = warningCount
        self.encryptionBoundaryCount = encryptionBoundaryCount
        self.totalTargetCount = totalTargetCount
        self.targets = targets
        self.topLevelFiles = topLevelFiles
    }
}

/// Receipt returned after atomically committing a smart organized dump tree.
public struct SmartDumpTreeReceipt: Equatable, Hashable, Sendable {
    public let rootDirectoryURL: URL
    public let skillMarkdownURL: URL
    public let manifestURL: URL
    public let targetDirectories: [String: URL]
    public let zipExportURL: URL?
    public let manifest: SmartDumpManifest

    public init(
        rootDirectoryURL: URL,
        skillMarkdownURL: URL,
        manifestURL: URL,
        targetDirectories: [String: URL],
        zipExportURL: URL?,
        manifest: SmartDumpManifest
    ) {
        self.rootDirectoryURL = rootDirectoryURL
        self.skillMarkdownURL = skillMarkdownURL
        self.manifestURL = manifestURL
        self.targetDirectories = targetDirectories
        self.zipExportURL = zipExportURL
        self.manifest = manifest
    }
}

/// Compact per-target JSON representation written to `targets/<slug>/macho.json`.
struct CompactMachOTargetDump: Codable, Sendable {
    struct SliceDump: Codable, Sendable {
        let architecture: String
        let fileType: String
        let sliceOffset: UInt64
        let sliceSize: UInt64
        let uuid: String?
        let installName: String?
        let sourceVersion: String?
        let buildVersion: MachOBuildVersionInfo?
        let encryptionInfo: MachOEncryptionInfo?
        let hardening: MachOHardeningPosture?
        let rpaths: [String]
        let linkedLibraries: [MachODylibDependency]
        let segments: [MachOSegmentInfo]
        let symbolCount: Int
        let exportedSymbolCount: Int
        let functionStartCount: Int
        let objcClassCount: Int
        let swiftTypeCount: Int
        let stringCount: Int
    }

    let relativePath: String
    let isUniversalFat: Bool
    let totalBytes: UInt64
    let slices: [SliceDump]
}
