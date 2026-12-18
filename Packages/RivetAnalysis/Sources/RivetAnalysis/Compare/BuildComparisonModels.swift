import Foundation

/// Standard change classification for resources, dependencies, sections, and entitlements.
public enum DeltaChangeKind: String, Codable, Hashable, Sendable {
    case added
    case removed
    case modified
}

/// Symbol-specific change kind distinguishing genuine removals from stripped symbol tables.
public enum SymbolDeltaKind: String, Codable, Hashable, Sendable {
    case added
    case removed
    case strippedMetadata
}

/// Separate compressed and expanded byte-size comparison metrics.
public struct SizeDeltaSummary: Codable, Hashable, Sendable {
    public let baselineCompressedBytes: UInt64
    public let candidateCompressedBytes: UInt64
    public let compressedDeltaBytes: Int64
    public let baselineExpandedBytes: UInt64
    public let candidateExpandedBytes: UInt64
    public let expandedDeltaBytes: Int64
    public let certainty: EvidenceCertainty

    public init(
        baselineCompressedBytes: UInt64,
        candidateCompressedBytes: UInt64,
        compressedDeltaBytes: Int64,
        baselineExpandedBytes: UInt64,
        candidateExpandedBytes: UInt64,
        expandedDeltaBytes: Int64,
        certainty: EvidenceCertainty = .observed
    ) {
        self.baselineCompressedBytes = baselineCompressedBytes
        self.candidateCompressedBytes = candidateCompressedBytes
        self.compressedDeltaBytes = compressedDeltaBytes
        self.baselineExpandedBytes = baselineExpandedBytes
        self.candidateExpandedBytes = candidateExpandedBytes
        self.expandedDeltaBytes = expandedDeltaBytes
        self.certainty = certainty
    }
}

/// Flags ambiguous binary pairings when `(relativePath, architecture)` matching cannot be resolved uniquely.
public struct AmbiguousBinaryMatch: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(reason):\(architecture):\(baselinePaths.joined(separator: ",")):\(candidatePaths.joined(separator: ","))" }
    public let architecture: String
    public let baselinePaths: [String]
    public let candidatePaths: [String]
    public let reason: String
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        architecture: String,
        baselinePaths: [String],
        candidatePaths: [String],
        reason: String,
        certainty: EvidenceCertainty = .inferred,
        baselineCoordinate: EvidenceCoordinate? = nil,
        candidateCoordinate: EvidenceCoordinate? = nil
    ) {
        self.architecture = architecture
        self.baselinePaths = baselinePaths
        self.candidatePaths = candidatePaths
        self.reason = reason
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// File-level resource size and presence delta between baseline and candidate artifacts.
public struct ResourceDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let category: ResourceCategory
    public let changeKind: DeltaChangeKind
    public let baselineCompressedBytes: UInt64
    public let candidateCompressedBytes: UInt64
    public let compressedDeltaBytes: Int64
    public let baselineExpandedBytes: UInt64
    public let candidateExpandedBytes: UInt64
    public let expandedDeltaBytes: Int64
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        relativePath: String,
        category: ResourceCategory,
        changeKind: DeltaChangeKind,
        baselineCompressedBytes: UInt64,
        candidateCompressedBytes: UInt64,
        compressedDeltaBytes: Int64,
        baselineExpandedBytes: UInt64,
        candidateExpandedBytes: UInt64,
        expandedDeltaBytes: Int64,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.relativePath = relativePath
        self.category = category
        self.changeKind = changeKind
        self.baselineCompressedBytes = baselineCompressedBytes
        self.candidateCompressedBytes = candidateCompressedBytes
        self.compressedDeltaBytes = compressedDeltaBytes
        self.baselineExpandedBytes = baselineExpandedBytes
        self.candidateExpandedBytes = candidateExpandedBytes
        self.expandedDeltaBytes = expandedDeltaBytes
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Added or removed CPU architecture slice for a given binary path.
public struct ArchitectureChange: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(relativePath):\(architecture):\(changeKind.rawValue)" }
    public let relativePath: String
    public let architecture: String
    public let changeKind: DeltaChangeKind
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        relativePath: String,
        architecture: String,
        changeKind: DeltaChangeKind,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.relativePath = relativePath
        self.architecture = architecture
        self.changeKind = changeKind
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Added, removed, or modified linked dylib dependency on a matched `(relativePath, architecture)`.
public struct DependencyDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(libraryPath)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let libraryPath: String
    public let changeKind: DeltaChangeKind
    public let baselineKind: MachODylibKind?
    public let candidateKind: MachODylibKind?
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        libraryPath: String,
        changeKind: DeltaChangeKind,
        baselineKind: MachODylibKind?,
        candidateKind: MachODylibKind?,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.libraryPath = libraryPath
        self.changeKind = changeKind
        self.baselineKind = baselineKind
        self.candidateKind = candidateKind
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Code or data section growth delta on a matched `(relativePath, architecture)`.
public struct SectionDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(qualifiedSectionName)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let qualifiedSectionName: String
    public let changeKind: DeltaChangeKind
    public let baselineBytes: UInt64
    public let candidateBytes: UInt64
    public let deltaBytes: Int64
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        qualifiedSectionName: String,
        changeKind: DeltaChangeKind,
        baselineBytes: UInt64,
        candidateBytes: UInt64,
        deltaBytes: Int64,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.qualifiedSectionName = qualifiedSectionName
        self.changeKind = changeKind
        self.baselineBytes = baselineBytes
        self.candidateBytes = candidateBytes
        self.deltaBytes = deltaBytes
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Symbol delta normalizing order, preserving raw + readable names, and distinguishing stripped metadata.
public struct SymbolDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(rawName):\(changeKind.rawValue)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let rawName: String
    public let readableName: String
    public let changeKind: SymbolDeltaKind
    public let baselineAddress: UInt64?
    public let candidateAddress: UInt64?
    public let baselineSection: String?
    public let candidateSection: String?
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        rawName: String,
        readableName: String,
        changeKind: SymbolDeltaKind,
        baselineAddress: UInt64?,
        candidateAddress: UInt64?,
        baselineSection: String?,
        candidateSection: String?,
        certainty: EvidenceCertainty,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.rawName = rawName
        self.readableName = readableName
        self.changeKind = changeKind
        self.baselineAddress = baselineAddress
        self.candidateAddress = candidateAddress
        self.baselineSection = baselineSection
        self.candidateSection = candidateSection
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Entitlement key drift between matched binary code signatures.
public struct EntitlementDrift: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(entitlementKey)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let entitlementKey: String
    public let changeKind: DeltaChangeKind
    public let baselineValue: String?
    public let candidateValue: String?
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        entitlementKey: String,
        changeKind: DeltaChangeKind,
        baselineValue: String?,
        candidateValue: String?,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate?,
        candidateCoordinate: EvidenceCoordinate?
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.entitlementKey = entitlementKey
        self.changeKind = changeKind
        self.baselineValue = baselineValue
        self.candidateValue = candidateValue
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Complete structured build comparison report linking baseline and candidate evidence side-by-side.
public struct BuildComparisonReport: Codable, Hashable, Sendable {
    public let baselineName: String
    public let candidateName: String
    public let baselineDigest: String
    public let candidateDigest: String
    public let parserVersion: String
    public let sizeDelta: SizeDeltaSummary
    public let matchedBinaryPairs: Int
    public let ambiguousMatches: [AmbiguousBinaryMatch]
    public let resourceDeltas: [ResourceDelta]
    public let architectureChanges: [ArchitectureChange]
    public let dependencyDeltas: [DependencyDelta]
    public let sectionDeltas: [SectionDelta]
    public let symbolDeltas: [SymbolDelta]
    public let entitlementDrift: [EntitlementDrift]
    public let warnings: [AnalysisWarning]
    public let objcAPIDeltas: [ObjCAPIDelta]
    public let swiftTypeDeltas: [SwiftTypeDelta]
    public let plistDrift: [PlistDrift]
    public let hardeningDeltas: [HardeningDelta]

    public init(
        baselineName: String,
        candidateName: String,
        baselineDigest: String,
        candidateDigest: String,
        parserVersion: String = RivetAnalysisConstants.parserVersion,
        sizeDelta: SizeDeltaSummary,
        matchedBinaryPairs: Int,
        ambiguousMatches: [AmbiguousBinaryMatch],
        resourceDeltas: [ResourceDelta],
        architectureChanges: [ArchitectureChange],
        dependencyDeltas: [DependencyDelta],
        sectionDeltas: [SectionDelta],
        symbolDeltas: [SymbolDelta],
        entitlementDrift: [EntitlementDrift],
        warnings: [AnalysisWarning],
        objcAPIDeltas: [ObjCAPIDelta] = [],
        swiftTypeDeltas: [SwiftTypeDelta] = [],
        plistDrift: [PlistDrift] = [],
        hardeningDeltas: [HardeningDelta] = []
    ) {
        self.baselineName = baselineName
        self.candidateName = candidateName
        self.baselineDigest = baselineDigest
        self.candidateDigest = candidateDigest
        self.parserVersion = parserVersion
        self.sizeDelta = sizeDelta
        self.matchedBinaryPairs = matchedBinaryPairs
        self.ambiguousMatches = ambiguousMatches
        self.resourceDeltas = resourceDeltas
        self.architectureChanges = architectureChanges
        self.dependencyDeltas = dependencyDeltas
        self.sectionDeltas = sectionDeltas
        self.symbolDeltas = symbolDeltas
        self.entitlementDrift = entitlementDrift
        self.warnings = warnings
        self.objcAPIDeltas = objcAPIDeltas
        self.swiftTypeDeltas = swiftTypeDeltas
        self.plistDrift = plistDrift
        self.hardeningDeltas = hardeningDeltas
    }

    private enum CodingKeys: String, CodingKey {
        case baselineName, candidateName, baselineDigest, candidateDigest, parserVersion
        case sizeDelta, matchedBinaryPairs, ambiguousMatches, resourceDeltas
        case architectureChanges, dependencyDeltas, sectionDeltas, symbolDeltas
        case entitlementDrift, warnings, objcAPIDeltas, swiftTypeDeltas, plistDrift, hardeningDeltas
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.baselineName = try c.decode(String.self, forKey: .baselineName)
        self.candidateName = try c.decode(String.self, forKey: .candidateName)
        self.baselineDigest = try c.decode(String.self, forKey: .baselineDigest)
        self.candidateDigest = try c.decode(String.self, forKey: .candidateDigest)
        self.parserVersion = try c.decode(String.self, forKey: .parserVersion)
        self.sizeDelta = try c.decode(SizeDeltaSummary.self, forKey: .sizeDelta)
        self.matchedBinaryPairs = try c.decode(Int.self, forKey: .matchedBinaryPairs)
        self.ambiguousMatches = try c.decode([AmbiguousBinaryMatch].self, forKey: .ambiguousMatches)
        self.resourceDeltas = try c.decode([ResourceDelta].self, forKey: .resourceDeltas)
        self.architectureChanges = try c.decode([ArchitectureChange].self, forKey: .architectureChanges)
        self.dependencyDeltas = try c.decode([DependencyDelta].self, forKey: .dependencyDeltas)
        self.sectionDeltas = try c.decode([SectionDelta].self, forKey: .sectionDeltas)
        self.symbolDeltas = try c.decode([SymbolDelta].self, forKey: .symbolDeltas)
        self.entitlementDrift = try c.decode([EntitlementDrift].self, forKey: .entitlementDrift)
        self.warnings = try c.decode([AnalysisWarning].self, forKey: .warnings)
        self.objcAPIDeltas = try c.decodeIfPresent([ObjCAPIDelta].self, forKey: .objcAPIDeltas) ?? []
        self.swiftTypeDeltas = try c.decodeIfPresent([SwiftTypeDelta].self, forKey: .swiftTypeDeltas) ?? []
        self.plistDrift = try c.decodeIfPresent([PlistDrift].self, forKey: .plistDrift) ?? []
        self.hardeningDeltas = try c.decodeIfPresent([HardeningDelta].self, forKey: .hardeningDeltas) ?? []
    }
}
