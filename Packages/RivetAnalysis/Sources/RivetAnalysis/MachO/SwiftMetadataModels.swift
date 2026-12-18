import Foundation

/// Kind of Swift nominal type extracted from `__swift5_types` / `__swift5_fieldmd`.
public enum SwiftTypeKind: String, Codable, Hashable, Sendable {
    case `struct`
    case `class`
    case `enum`
    case `protocol`
    case `actor`
}

/// Stored property or enum case extracted from a Swift `FieldDescriptor`.
public struct SwiftFieldInfo: Codable, Hashable, Sendable {
    public let name: String
    public let mangledTypeName: String?
    public let readableTypeName: String?
    public let isVar: Bool
    public let isIndirectCase: Bool

    public init(
        name: String,
        mangledTypeName: String? = nil,
        readableTypeName: String? = nil,
        isVar: Bool = false,
        isIndirectCase: Bool = false
    ) {
        self.name = name
        self.mangledTypeName = mangledTypeName
        self.readableTypeName = readableTypeName
        self.isVar = isVar
        self.isIndirectCase = isIndirectCase
    }
}

/// Decoded Swift nominal type (`struct`, `class`, `enum`, `actor`) with fields and conformances.
public struct SwiftTypeInfo: Codable, Hashable, Sendable {
    public let name: String
    public let qualifiedName: String
    public let kind: SwiftTypeKind
    public let vmAddress: UInt64
    public let fields: [SwiftFieldInfo]
    public let conformances: [String]

    public init(
        name: String,
        qualifiedName: String,
        kind: SwiftTypeKind,
        vmAddress: UInt64,
        fields: [SwiftFieldInfo] = [],
        conformances: [String] = []
    ) {
        self.name = name
        self.qualifiedName = qualifiedName
        self.kind = kind
        self.vmAddress = vmAddress
        self.fields = fields
        self.conformances = conformances
    }
}

/// Decoded Swift protocol descriptor from `__swift5_protos`.
public struct SwiftProtocolInfo: Codable, Hashable, Sendable {
    public let name: String
    public let qualifiedName: String
    public let vmAddress: UInt64
    public let associatedTypeNames: [String]

    public init(
        name: String,
        qualifiedName: String,
        vmAddress: UInt64,
        associatedTypeNames: [String] = []
    ) {
        self.name = name
        self.qualifiedName = qualifiedName
        self.vmAddress = vmAddress
        self.associatedTypeNames = associatedTypeNames
    }
}

/// Decoded Swift protocol conformance from `__swift5_proto`.
public struct SwiftConformanceInfo: Codable, Hashable, Sendable {
    public let typeName: String
    public let protocolName: String

    public init(typeName: String, protocolName: String) {
        self.typeName = typeName
        self.protocolName = protocolName
    }
}

/// Complete Swift 5/6 binary metadata extracted from `__swift5_*` Mach-O sections.
public struct SwiftMetadataDump: Codable, Hashable, Sendable {
    public let types: [SwiftTypeInfo]
    public let protocols: [SwiftProtocolInfo]
    public let conformances: [SwiftConformanceInfo]
    public let associatedTypeRecordCount: Int

    public static let empty = SwiftMetadataDump(
        types: [],
        protocols: [],
        conformances: [],
        associatedTypeRecordCount: 0
    )

    public var isEmpty: Bool {
        types.isEmpty && protocols.isEmpty && conformances.isEmpty
    }

    public init(
        types: [SwiftTypeInfo],
        protocols: [SwiftProtocolInfo],
        conformances: [SwiftConformanceInfo],
        associatedTypeRecordCount: Int = 0
    ) {
        self.types = types
        self.protocols = protocols
        self.conformances = conformances
        self.associatedTypeRecordCount = associatedTypeRecordCount
    }
}
