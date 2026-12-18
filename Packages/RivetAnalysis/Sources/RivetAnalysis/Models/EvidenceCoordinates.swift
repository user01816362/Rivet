import Foundation

/// Distinguishes directly observed facts from inferred conclusions in analysis outputs.
public enum EvidenceCertainty: String, Codable, Hashable, Sendable {
    case observed
    case inferred
}

/// Concrete location coordinate linking any analysis metric, warning, or search record
/// back to its source artifact bytes, virtual address, or source line.
public struct EvidenceCoordinate: Codable, Hashable, Sendable {
    public let artifactDigest: String
    public let relativePath: String
    public let architecture: String?
    public let parserVersion: String
    public let fileOffset: UInt64?
    public let virtualAddress: UInt64?
    public let sourceLine: Int?
    public let certainty: EvidenceCertainty

    public init(
        artifactDigest: String,
        relativePath: String,
        architecture: String? = nil,
        parserVersion: String = RivetAnalysisConstants.parserVersion,
        fileOffset: UInt64? = nil,
        virtualAddress: UInt64? = nil,
        sourceLine: Int? = nil,
        certainty: EvidenceCertainty = .observed
    ) {
        self.artifactDigest = artifactDigest
        self.relativePath = relativePath
        self.architecture = architecture
        self.parserVersion = parserVersion
        self.fileOffset = fileOffset
        self.virtualAddress = virtualAddress
        self.sourceLine = sourceLine
        self.certainty = certainty
    }
}

/// Non-fatal diagnostic emitted during artifact inspection, zip scanning, or binary parsing.
/// Encryption boundaries are explicitly flagged so callers continue inspecting readable metadata.
public struct AnalysisWarning: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let code: String
    public let relativePath: String
    public let message: String
    public let isEncryptionBoundary: Bool

    public init(
        id: String? = nil,
        code: String,
        relativePath: String,
        message: String,
        isEncryptionBoundary: Bool = false
    ) {
        self.id = id ?? "\(code):\(relativePath):\(message)"
        self.code = code
        self.relativePath = relativePath
        self.message = message
        self.isEncryptionBoundary = isEncryptionBoundary
    }
}
