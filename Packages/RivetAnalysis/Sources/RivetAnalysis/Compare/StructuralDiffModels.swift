import Foundation

/// Objective-C class, protocol, category, method, or property API delta between matched slices.
public struct ObjCAPIDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(symbolKind):\(identifier):\(changeKind.rawValue)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let symbolKind: String
    public let identifier: String
    public let changeKind: DeltaChangeKind
    public let detail: String?
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        symbolKind: String,
        identifier: String,
        changeKind: DeltaChangeKind,
        detail: String? = nil,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate? = nil,
        candidateCoordinate: EvidenceCoordinate? = nil
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.symbolKind = symbolKind
        self.identifier = identifier
        self.changeKind = changeKind
        self.detail = detail
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Swift nominal type (`struct`/`class`/`enum`/`protocol`/`actor`) structural delta between matched slices.
public struct SwiftTypeDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(typeName):\(changeKind.rawValue)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let typeName: String
    public let kind: SwiftTypeKind
    public let changeKind: DeltaChangeKind
    public let fieldChanges: [String]
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        typeName: String,
        kind: SwiftTypeKind,
        changeKind: DeltaChangeKind,
        fieldChanges: [String] = [],
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate? = nil,
        candidateCoordinate: EvidenceCoordinate? = nil
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.typeName = typeName
        self.kind = kind
        self.changeKind = changeKind
        self.fieldChanges = fieldChanges
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Property-list key/value drift across bundle `Info.plist` or framework `Info.plist` files.
public struct PlistDrift: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(plistPath):\(key)" }
    public let plistPath: String
    public let key: String
    public let changeKind: DeltaChangeKind
    public let baselineValue: String?
    public let candidateValue: String?
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        plistPath: String,
        key: String,
        changeKind: DeltaChangeKind,
        baselineValue: String?,
        candidateValue: String?,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate? = nil,
        candidateCoordinate: EvidenceCoordinate? = nil
    ) {
        self.plistPath = plistPath
        self.key = key
        self.changeKind = changeKind
        self.baselineValue = baselineValue
        self.candidateValue = candidateValue
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}

/// Binary security-hardening posture change between matched Mach-O slices.
public struct HardeningDelta: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(binaryRelativePath):\(architecture):\(attribute)" }
    public let binaryRelativePath: String
    public let architecture: String
    public let attribute: String
    public let baselineValue: String
    public let candidateValue: String
    public let isRegression: Bool
    public let certainty: EvidenceCertainty
    public let baselineCoordinate: EvidenceCoordinate?
    public let candidateCoordinate: EvidenceCoordinate?

    public init(
        binaryRelativePath: String,
        architecture: String,
        attribute: String,
        baselineValue: String,
        candidateValue: String,
        isRegression: Bool,
        certainty: EvidenceCertainty = .observed,
        baselineCoordinate: EvidenceCoordinate? = nil,
        candidateCoordinate: EvidenceCoordinate? = nil
    ) {
        self.binaryRelativePath = binaryRelativePath
        self.architecture = architecture
        self.attribute = attribute
        self.baselineValue = baselineValue
        self.candidateValue = candidateValue
        self.isRegression = isRegression
        self.certainty = certainty
        self.baselineCoordinate = baselineCoordinate
        self.candidateCoordinate = candidateCoordinate
    }
}
