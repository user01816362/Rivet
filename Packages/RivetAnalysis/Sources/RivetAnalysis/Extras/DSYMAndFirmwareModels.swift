import Foundation

/// Single stack frame extracted from a crashing thread in an `.ips` crash report.
public struct CrashFrameRecord: Codable, Hashable, Sendable {
    public let frameIndex: Int
    public let imageIndex: Int?
    public let imageName: String?
    public let imageUUID: String?
    public let imageOffset: UInt64?
    public let symbol: String?
    public let symbolLocation: UInt64?

    public init(
        frameIndex: Int,
        imageIndex: Int?,
        imageName: String?,
        imageUUID: String?,
        imageOffset: UInt64?,
        symbol: String?,
        symbolLocation: UInt64?
    ) {
        self.frameIndex = frameIndex
        self.imageIndex = imageIndex
        self.imageName = imageName
        self.imageUUID = imageUUID
        self.imageOffset = imageOffset
        self.symbol = symbol
        self.symbolLocation = symbolLocation
    }
}

/// Binary image entry listed in an `.ips` report's `usedImages` array.
public struct CrashBinaryImage: Codable, Hashable, Sendable {
    public let name: String
    public let path: String?
    public let uuid: String
    public let architecture: String?
    public let baseAddress: UInt64?
    public let size: UInt64?

    public init(
        name: String,
        path: String?,
        uuid: String,
        architecture: String?,
        baseAddress: UInt64?,
        size: UInt64?
    ) {
        self.name = name
        self.path = path
        self.uuid = uuid
        self.architecture = architecture
        self.baseAddress = baseAddress
        self.size = size
    }
}

/// UUID + architecture slice match result between an `.ips` binary image and a `.dSYM`/Mach-O.
public struct CrashUUIDMatch: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(imageName):\(uuid):\(architecture ?? "any")" }
    public let imageName: String
    public let uuid: String
    public let architecture: String?
    public let matchedPath: String?
    public let matchedSliceOffset: UInt64?
    public let isMatched: Bool
    public let hasDWARFSections: Bool
    public let limitationNote: String
    public let certainty: EvidenceCertainty

    public init(
        imageName: String,
        uuid: String,
        architecture: String?,
        matchedPath: String?,
        matchedSliceOffset: UInt64?,
        isMatched: Bool,
        hasDWARFSections: Bool,
        limitationNote: String,
        certainty: EvidenceCertainty
    ) {
        self.imageName = imageName
        self.uuid = uuid
        self.architecture = architecture
        self.matchedPath = matchedPath
        self.matchedSliceOffset = matchedSliceOffset
        self.isMatched = isMatched
        self.hasDWARFSections = hasDWARFSections
        self.limitationNote = limitationNote
        self.certainty = certainty
    }
}

/// Result of correlating an `.ips` JSON crash report against `.dSYM` / Mach-O UUIDs.
public struct CrashCorrelationReport: Codable, Hashable, Sendable {
    public let incidentID: String?
    public let appName: String?
    public let osVersion: String?
    public let crashingThreadIndex: Int?
    public let crashingFrames: [CrashFrameRecord]
    public let usedImages: [CrashBinaryImage]
    public let matches: [CrashUUIDMatch]
    public let warnings: [AnalysisWarning]

    public init(
        incidentID: String?,
        appName: String?,
        osVersion: String?,
        crashingThreadIndex: Int?,
        crashingFrames: [CrashFrameRecord],
        usedImages: [CrashBinaryImage],
        matches: [CrashUUIDMatch],
        warnings: [AnalysisWarning]
    ) {
        self.incidentID = incidentID
        self.appName = appName
        self.osVersion = osVersion
        self.crashingThreadIndex = crashingThreadIndex
        self.crashingFrames = crashingFrames
        self.usedImages = usedImages
        self.matches = matches
        self.warnings = warnings
    }
}

/// Single restore component parsed from a read-only IPSW `BuildManifest.plist`.
public struct FirmwareComponentRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(boardConfig ?? "shared"):\(name)" }
    public let name: String
    public let boardConfig: String?
    public let path: String?
    public let digestHex: String?
    public let byteSize: UInt64?

    public init(
        name: String,
        boardConfig: String?,
        path: String?,
        digestHex: String?,
        byteSize: UInt64?
    ) {
        self.name = name
        self.boardConfig = boardConfig
        self.path = path
        self.digestHex = digestHex
        self.byteSize = byteSize
    }
}

/// Read-only parsed summary of an IPSW `BuildManifest.plist` or firmware metadata plist.
public struct FirmwareManifestSummary: Codable, Hashable, Sendable {
    public let productVersion: String?
    public let productBuildVersion: String?
    public let supportedProductTypes: [String]
    public let boardConfigs: [String]
    public let components: [FirmwareComponentRecord]
    public let isReadOnlyComparisonInput: Bool
    public let sourceDigest: String
    public let parserVersion: String

    public init(
        productVersion: String?,
        productBuildVersion: String?,
        supportedProductTypes: [String],
        boardConfigs: [String],
        components: [FirmwareComponentRecord],
        isReadOnlyComparisonInput: Bool = true,
        sourceDigest: String,
        parserVersion: String = RivetAnalysisConstants.parserVersion
    ) {
        self.productVersion = productVersion
        self.productBuildVersion = productBuildVersion
        self.supportedProductTypes = supportedProductTypes
        self.boardConfigs = boardConfigs
        self.components = components
        self.isReadOnlyComparisonInput = isReadOnlyComparisonInput
        self.sourceDigest = sourceDigest
        self.parserVersion = parserVersion
    }
}

/// Delta for a firmware manifest component across two builds.
public struct FirmwareComponentDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(boardConfig ?? "shared"):\(name)" }
    public let name: String
    public let boardConfig: String?
    public let changeKind: DeltaChangeKind
    public let baselinePath: String?
    public let candidatePath: String?
    public let baselineDigest: String?
    public let candidateDigest: String?
    public let baselineBytes: UInt64?
    public let candidateBytes: UInt64?
    public let certainty: EvidenceCertainty

    public init(
        name: String,
        boardConfig: String?,
        changeKind: DeltaChangeKind,
        baselinePath: String?,
        candidatePath: String?,
        baselineDigest: String?,
        candidateDigest: String?,
        baselineBytes: UInt64?,
        candidateBytes: UInt64?,
        certainty: EvidenceCertainty = .observed
    ) {
        self.name = name
        self.boardConfig = boardConfig
        self.changeKind = changeKind
        self.baselinePath = baselinePath
        self.candidatePath = candidatePath
        self.baselineDigest = baselineDigest
        self.candidateDigest = candidateDigest
        self.baselineBytes = baselineBytes
        self.candidateBytes = candidateBytes
        self.certainty = certainty
    }
}

/// Read-only comparison between two IPSW firmware manifests.
public struct FirmwareManifestComparison: Codable, Hashable, Sendable {
    public let baseline: FirmwareManifestSummary
    public let candidate: FirmwareManifestSummary
    public let addedProductTypes: [String]
    public let removedProductTypes: [String]
    public let addedBoardConfigs: [String]
    public let removedBoardConfigs: [String]
    public let componentDeltas: [FirmwareComponentDelta]
    public let isReadOnlyComparisonInput: Bool

    public init(
        baseline: FirmwareManifestSummary,
        candidate: FirmwareManifestSummary,
        addedProductTypes: [String],
        removedProductTypes: [String],
        addedBoardConfigs: [String],
        removedBoardConfigs: [String],
        componentDeltas: [FirmwareComponentDelta],
        isReadOnlyComparisonInput: Bool = true
    ) {
        self.baseline = baseline
        self.candidate = candidate
        self.addedProductTypes = addedProductTypes
        self.removedProductTypes = removedProductTypes
        self.addedBoardConfigs = addedBoardConfigs
        self.removedBoardConfigs = removedBoardConfigs
        self.componentDeltas = componentDeltas
        self.isReadOnlyComparisonInput = isReadOnlyComparisonInput
    }
}
