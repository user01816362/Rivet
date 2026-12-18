import Foundation
import RivetCore

/// Input artifact summary recorded inside a reproducible export's `manifest.json`.
public struct ReportInputArtifact: Codable, Hashable, Sendable {
    public let name: String
    public let role: String
    public let sha256: String
    public let kind: ArtifactFileKind
    public let compressedBytes: UInt64
    public let expandedBytes: UInt64

    public init(
        name: String,
        role: String,
        sha256: String,
        kind: ArtifactFileKind,
        compressedBytes: UInt64,
        expandedBytes: UInt64
    ) {
        self.name = name
        self.role = role
        self.sha256 = sha256
        self.kind = kind
        self.compressedBytes = compressedBytes
        self.expandedBytes = expandedBytes
    }
}

/// Machine-readable provenance manifest emitted as `manifest.json` alongside `report.md` and `evidence.jsonl`.
public struct ReportManifest: Codable, Hashable, Sendable {
    public let toolName: String
    public let parserVersion: String
    public let generatedAt: Date
    public let inputArtifacts: [ReportInputArtifact]
    public let warningCount: Int
    public let warnings: [AnalysisWarning]
    public let omissions: [String]
    public let reportFiles: [String]

    public init(
        toolName: String = "Rivet",
        parserVersion: String = RivetAnalysisConstants.parserVersion,
        generatedAt: Date = Date(),
        inputArtifacts: [ReportInputArtifact],
        warningCount: Int,
        warnings: [AnalysisWarning],
        omissions: [String],
        reportFiles: [String] = ["report.md", "evidence.jsonl", "manifest.json"]
    ) {
        self.toolName = toolName
        self.parserVersion = parserVersion
        self.generatedAt = generatedAt
        self.inputArtifacts = inputArtifacts
        self.warningCount = warningCount
        self.warnings = warnings
        self.omissions = omissions
        self.reportFiles = reportFiles
    }
}

/// Output locations and provenance metadata for an exported reproducible report folder.
public struct ReproducibleReportBundle: Equatable, Hashable, Sendable {
    public let directoryURL: URL
    public let markdownURL: URL
    public let evidenceJSONLURL: URL
    public let manifestURL: URL
    public let manifest: ReportManifest

    public init(
        directoryURL: URL,
        markdownURL: URL,
        evidenceJSONLURL: URL,
        manifestURL: URL,
        manifest: ReportManifest
    ) {
        self.directoryURL = directoryURL
        self.markdownURL = markdownURL
        self.evidenceJSONLURL = evidenceJSONLURL
        self.manifestURL = manifestURL
        self.manifest = manifest
    }
}

/// Metadata written to `HANDOFF-SUMMARY.json` for explicit Files handoff to Vela.
/// Never carries signing credentials or private keys.
public struct VelaHandoffSummary: Codable, Hashable, Sendable {
    public let artifactFilename: String
    public let summary: String
    public let bundleIdentifier: String?
    public let version: String?
    public let buildNumber: String?
    public let sourceSHA256: String
    public let copiedSHA256: String
    public let byteSize: UInt64
    public let handoffChannel: String
    public let containsPrivateKeys: Bool
    public let exportedAt: Date

    public init(
        artifactFilename: String,
        summary: String,
        bundleIdentifier: String? = nil,
        version: String? = nil,
        buildNumber: String? = nil,
        sourceSHA256: String,
        copiedSHA256: String,
        byteSize: UInt64,
        handoffChannel: String = "Files",
        containsPrivateKeys: Bool = false,
        exportedAt: Date = Date()
    ) {
        self.artifactFilename = artifactFilename
        self.summary = summary
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildNumber = buildNumber
        self.sourceSHA256 = sourceSHA256
        self.copiedSHA256 = copiedSHA256
        self.byteSize = byteSize
        self.handoffChannel = handoffChannel
        self.containsPrivateKeys = containsPrivateKeys
        self.exportedAt = exportedAt
    }
}

/// Verified receipt returned by `ReproducibleReportExporter.exportVelaFilesHandoff(...)`.
public struct VelaHandoffReceipt: Equatable, Hashable, Sendable {
    public let directoryURL: URL
    public let artifactCopyURL: URL
    public let summaryURL: URL
    public let sha256URL: URL
    public let summary: VelaHandoffSummary
    public let cloneOutcome: CloneOutcome

    public init(
        directoryURL: URL,
        artifactCopyURL: URL,
        summaryURL: URL,
        sha256URL: URL,
        summary: VelaHandoffSummary,
        cloneOutcome: CloneOutcome
    ) {
        self.directoryURL = directoryURL
        self.artifactCopyURL = artifactCopyURL
        self.summaryURL = summaryURL
        self.sha256URL = sha256URL
        self.summary = summary
        self.cloneOutcome = cloneOutcome
    }
}
