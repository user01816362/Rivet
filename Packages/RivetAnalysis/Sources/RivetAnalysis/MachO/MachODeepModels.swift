import Foundation

/// Bounded linkedit byte range extracted from `LC_DYLD_CHAINED_FIXUPS`,
/// `LC_DYLD_EXPORTS_TRIE`, `LC_FUNCTION_STARTS`, or `LC_CODE_SIGNATURE`.
public struct MachOLinkeditDataRange: Codable, Hashable, Sendable {
    public let dataOffset: UInt64
    public let dataSize: UInt64

    public init(dataOffset: UInt64, dataSize: UInt64) {
        self.dataOffset = dataOffset
        self.dataSize = dataSize
    }
}

/// Entry point metadata parsed from `LC_MAIN`.
public struct MachOEntryPointInfo: Codable, Hashable, Sendable {
    public let entryOffset: UInt64
    public let stackSize: UInt64

    public init(entryOffset: UInt64, stackSize: UInt64) {
        self.entryOffset = entryOffset
        self.stackSize = stackSize
    }
}

/// Binary hardening and signing posture inferred from Mach-O header flags, segments,
/// imported symbols, and CodeDirectory metadata.
public struct MachOHardeningPosture: Codable, Hashable, Sendable {
    public let isPIE: Bool
    public let isTwoLevelNamespace: Bool
    public let hasStackCanary: Bool
    public let usesARC: Bool
    public let hasRestrictSegment: Bool
    public let codeDirectoryHashHex: String?
    public let teamIdentifier: String?

    public init(
        isPIE: Bool,
        isTwoLevelNamespace: Bool,
        hasStackCanary: Bool,
        usesARC: Bool,
        hasRestrictSegment: Bool,
        codeDirectoryHashHex: String? = nil,
        teamIdentifier: String? = nil
    ) {
        self.isPIE = isPIE
        self.isTwoLevelNamespace = isTwoLevelNamespace
        self.hasStackCanary = hasStackCanary
        self.usesARC = usesARC
        self.hasRestrictSegment = hasRestrictSegment
        self.codeDirectoryHashHex = codeDirectoryHashHex
        self.teamIdentifier = teamIdentifier
    }
}

/// Exported symbol entry decoded from `LC_DYLD_EXPORTS_TRIE`.
public struct MachOExportedSymbol: Codable, Hashable, Sendable {
    public let name: String
    public let readableName: String
    public let flags: UInt64
    public let addressOffset: UInt64
    public let vmAddress: UInt64?
    public let isReexport: Bool
    public let isStubAndResolver: Bool

    public init(
        name: String,
        readableName: String,
        flags: UInt64,
        addressOffset: UInt64,
        vmAddress: UInt64?,
        isReexport: Bool = false,
        isStubAndResolver: Bool = false
    ) {
        self.name = name
        self.readableName = readableName
        self.flags = flags
        self.addressOffset = addressOffset
        self.vmAddress = vmAddress
        self.isReexport = isReexport
        self.isStubAndResolver = isStubAndResolver
    }
}

/// Imported symbol decoded from `LC_DYLD_CHAINED_FIXUPS`.
public struct MachOChainedImport: Codable, Hashable, Sendable {
    public let libraryOrdinal: Int
    public let libraryPath: String?
    public let symbolName: String
    public let readableName: String
    public let isWeak: Bool
    public let addend: Int64

    public init(
        libraryOrdinal: Int,
        libraryPath: String?,
        symbolName: String,
        readableName: String,
        isWeak: Bool,
        addend: Int64
    ) {
        self.libraryOrdinal = libraryOrdinal
        self.libraryPath = libraryPath
        self.symbolName = symbolName
        self.readableName = readableName
        self.isWeak = isWeak
        self.addend = addend
    }
}

/// Summary of `LC_DYLD_CHAINED_FIXUPS` header, pointer format, and decoded imports.
public struct MachOChainedFixupsSummary: Codable, Hashable, Sendable {
    public let fixupsVersion: UInt32
    public let importsFormat: UInt32
    public let symbolsFormat: UInt32
    public let pointerFormat: UInt16?
    public let segmentCount: Int
    public let imports: [MachOChainedImport]

    public init(
        fixupsVersion: UInt32,
        importsFormat: UInt32,
        symbolsFormat: UInt32,
        pointerFormat: UInt16?,
        segmentCount: Int,
        imports: [MachOChainedImport]
    ) {
        self.fixupsVersion = fixupsVersion
        self.importsFormat = importsFormat
        self.symbolsFormat = symbolsFormat
        self.pointerFormat = pointerFormat
        self.segmentCount = segmentCount
        self.imports = imports
    }
}

/// Semantic category for extracted binary strings.
public enum BinaryStringCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case urls
    case schemes
    case paths
    case identifiers
    case general
}

/// Extracted binary string carrying exact file offset, virtual address, section name, and category.
public struct ExtractedBinaryString: Codable, Hashable, Sendable {
    public let value: String
    public let category: BinaryStringCategory
    public let sectionName: String
    public let fileOffset: UInt64
    public let virtualAddress: UInt64

    public init(
        value: String,
        category: BinaryStringCategory,
        sectionName: String,
        fileOffset: UInt64,
        virtualAddress: UInt64
    ) {
        self.value = value
        self.category = category
        self.sectionName = sectionName
        self.fileOffset = fileOffset
        self.virtualAddress = virtualAddress
    }
}

/// Compact representation of a Mach-O load command for `load_commands.txt` dumps and inspection.
public struct MachOLoadCommandSummary: Codable, Hashable, Sendable {
    public let command: UInt32
    public let name: String
    public let size: UInt32
    public let detail: String?

    public init(command: UInt32, name: String, size: UInt32, detail: String? = nil) {
        self.command = command
        self.name = name
        self.size = size
        self.detail = detail
    }
}
