import Foundation

/// Parsed single-architecture Mach-O slice with `vmaddr <-> fileOffset` translation helpers
/// and deep static analysis metadata (hardening, chained fixups, exports, functions, ObjC/Swift).
public struct MachOSliceReport: Codable, Hashable, Sendable {
    public let architecture: String
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let fileType: String
    public let fileTypeCode: UInt32
    public let sliceOffset: UInt64
    public let sliceSize: UInt64
    public let uuid: String?
    public let buildVersion: MachOBuildVersionInfo?
    public let encryptionInfo: MachOEncryptionInfo?
    public let segments: [MachOSegmentInfo]
    public let linkedLibraries: [MachODylibDependency]
    public let rpaths: [String]
    public let symbols: [MachOSymbolRecord]
    public let hasSymtab: Bool
    public let declaredSymbolCount: Int
    public let metadataSummary: MachOMetadataSummary
    public let codeSignature: MachOCodeSignatureInfo?
    public let warnings: [AnalysisWarning]

    // Wave 2A deep reverse-engineering fields (defaulted for full backward compatibility)
    public let headerFlags: UInt32
    public let installName: String?
    public let sourceVersion: String?
    public let entryPoint: MachOEntryPointInfo?
    public let hardening: MachOHardeningPosture?
    public let chainedFixups: MachOChainedFixupsSummary?
    public let exportedSymbols: [MachOExportedSymbol]
    public let functionStarts: [UInt64]
    public let loadCommands: [MachOLoadCommandSummary]
    public let extractedStrings: [ExtractedBinaryString]
    public let objcMetadata: ObjCMetadataDump?
    public let swiftMetadata: SwiftMetadataDump?

    public init(
        architecture: String,
        cpuType: UInt32,
        cpuSubtype: UInt32,
        fileType: String,
        fileTypeCode: UInt32,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        uuid: String?,
        buildVersion: MachOBuildVersionInfo?,
        encryptionInfo: MachOEncryptionInfo?,
        segments: [MachOSegmentInfo],
        linkedLibraries: [MachODylibDependency],
        rpaths: [String],
        symbols: [MachOSymbolRecord],
        hasSymtab: Bool,
        declaredSymbolCount: Int,
        metadataSummary: MachOMetadataSummary,
        codeSignature: MachOCodeSignatureInfo?,
        warnings: [AnalysisWarning],
        headerFlags: UInt32 = 0,
        installName: String? = nil,
        sourceVersion: String? = nil,
        entryPoint: MachOEntryPointInfo? = nil,
        hardening: MachOHardeningPosture? = nil,
        chainedFixups: MachOChainedFixupsSummary? = nil,
        exportedSymbols: [MachOExportedSymbol] = [],
        functionStarts: [UInt64] = [],
        loadCommands: [MachOLoadCommandSummary] = [],
        extractedStrings: [ExtractedBinaryString] = [],
        objcMetadata: ObjCMetadataDump? = nil,
        swiftMetadata: SwiftMetadataDump? = nil
    ) {
        self.architecture = architecture
        self.cpuType = cpuType
        self.cpuSubtype = cpuSubtype
        self.fileType = fileType
        self.fileTypeCode = fileTypeCode
        self.sliceOffset = sliceOffset
        self.sliceSize = sliceSize
        self.uuid = uuid
        self.buildVersion = buildVersion
        self.encryptionInfo = encryptionInfo
        self.segments = segments
        self.linkedLibraries = linkedLibraries
        self.rpaths = rpaths
        self.symbols = symbols
        self.hasSymtab = hasSymtab
        self.declaredSymbolCount = declaredSymbolCount
        self.metadataSummary = metadataSummary
        self.codeSignature = codeSignature
        self.warnings = warnings
        self.headerFlags = headerFlags
        self.installName = installName
        self.sourceVersion = sourceVersion
        self.entryPoint = entryPoint
        self.hardening = hardening
        self.chainedFixups = chainedFixups
        self.exportedSymbols = exportedSymbols
        self.functionStarts = functionStarts
        self.loadCommands = loadCommands
        self.extractedStrings = extractedStrings
        self.objcMetadata = objcMetadata
        self.swiftMetadata = swiftMetadata
    }

    private enum CodingKeys: String, CodingKey {
        case architecture, cpuType, cpuSubtype, fileType, fileTypeCode, sliceOffset, sliceSize
        case uuid, buildVersion, encryptionInfo, segments, linkedLibraries, rpaths, symbols
        case hasSymtab, declaredSymbolCount, metadataSummary, codeSignature, warnings
        case headerFlags, installName, sourceVersion, entryPoint, hardening, chainedFixups
        case exportedSymbols, functionStarts, loadCommands, extractedStrings, objcMetadata, swiftMetadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.architecture = try c.decode(String.self, forKey: .architecture)
        self.cpuType = try c.decode(UInt32.self, forKey: .cpuType)
        self.cpuSubtype = try c.decode(UInt32.self, forKey: .cpuSubtype)
        self.fileType = try c.decode(String.self, forKey: .fileType)
        self.fileTypeCode = try c.decode(UInt32.self, forKey: .fileTypeCode)
        self.sliceOffset = try c.decode(UInt64.self, forKey: .sliceOffset)
        self.sliceSize = try c.decode(UInt64.self, forKey: .sliceSize)
        self.uuid = try c.decodeIfPresent(String.self, forKey: .uuid)
        self.buildVersion = try c.decodeIfPresent(MachOBuildVersionInfo.self, forKey: .buildVersion)
        self.encryptionInfo = try c.decodeIfPresent(MachOEncryptionInfo.self, forKey: .encryptionInfo)
        self.segments = try c.decode([MachOSegmentInfo].self, forKey: .segments)
        self.linkedLibraries = try c.decode([MachODylibDependency].self, forKey: .linkedLibraries)
        self.rpaths = try c.decode([String].self, forKey: .rpaths)
        self.symbols = try c.decode([MachOSymbolRecord].self, forKey: .symbols)
        self.hasSymtab = try c.decode(Bool.self, forKey: .hasSymtab)
        self.declaredSymbolCount = try c.decode(Int.self, forKey: .declaredSymbolCount)
        self.metadataSummary = try c.decode(MachOMetadataSummary.self, forKey: .metadataSummary)
        self.codeSignature = try c.decodeIfPresent(MachOCodeSignatureInfo.self, forKey: .codeSignature)
        self.warnings = try c.decode([AnalysisWarning].self, forKey: .warnings)
        self.headerFlags = try c.decodeIfPresent(UInt32.self, forKey: .headerFlags) ?? 0
        self.installName = try c.decodeIfPresent(String.self, forKey: .installName)
        self.sourceVersion = try c.decodeIfPresent(String.self, forKey: .sourceVersion)
        self.entryPoint = try c.decodeIfPresent(MachOEntryPointInfo.self, forKey: .entryPoint)
        self.hardening = try c.decodeIfPresent(MachOHardeningPosture.self, forKey: .hardening)
        self.chainedFixups = try c.decodeIfPresent(MachOChainedFixupsSummary.self, forKey: .chainedFixups)
        self.exportedSymbols = try c.decodeIfPresent([MachOExportedSymbol].self, forKey: .exportedSymbols) ?? []
        self.functionStarts = try c.decodeIfPresent([UInt64].self, forKey: .functionStarts) ?? []
        self.loadCommands = try c.decodeIfPresent([MachOLoadCommandSummary].self, forKey: .loadCommands) ?? []
        self.extractedStrings = try c.decodeIfPresent([ExtractedBinaryString].self, forKey: .extractedStrings) ?? []
        self.objcMetadata = try c.decodeIfPresent(ObjCMetadataDump.self, forKey: .objcMetadata)
        self.swiftMetadata = try c.decodeIfPresent(SwiftMetadataDump.self, forKey: .swiftMetadata)
    }

    /// Translates a virtual memory address to a slice-relative file offset.
    public func fileOffset(forVMAddress vmAddress: UInt64) -> UInt64? {
        for segment in segments {
            if let mapped = segment.fileOffset(forVMAddress: vmAddress) {
                return mapped
            }
        }
        return nil
    }

    /// Translates a virtual memory address to an absolute file offset (adding `sliceOffset`).
    public func absoluteFileOffset(forVMAddress vmAddress: UInt64) -> UInt64? {
        guard let relOffset = fileOffset(forVMAddress: vmAddress) else { return nil }
        let (absOffset, overflow) = sliceOffset.addingReportingOverflow(relOffset)
        return overflow ? nil : absOffset
    }

    /// Translates a slice-relative file offset to its mapped virtual memory address.
    public func vmAddress(forFileOffset fileOffset: UInt64) -> UInt64? {
        for segment in segments {
            if let mapped = segment.vmAddress(forFileOffset: fileOffset) {
                return mapped
            }
        }
        return nil
    }

    public var hasDWARFSections: Bool {
        segments.contains { $0.name == "__DWARF" }
    }
}

/// Complete Mach-O inspection report covering a thin binary or Universal FAT container.
public struct MachOBinaryReport: Codable, Hashable, Sendable {
    public let relativePath: String
    public let artifactDigest: String
    public let isUniversalFat: Bool
    public let isFat64: Bool
    public let totalBytes: UInt64
    public let slices: [MachOSliceReport]
    public let warnings: [AnalysisWarning]

    public init(
        relativePath: String,
        artifactDigest: String,
        isUniversalFat: Bool,
        isFat64: Bool,
        totalBytes: UInt64,
        slices: [MachOSliceReport],
        warnings: [AnalysisWarning]
    ) {
        self.relativePath = relativePath
        self.artifactDigest = artifactDigest
        self.isUniversalFat = isUniversalFat
        self.isFat64 = isFat64
        self.totalBytes = totalBytes
        self.slices = slices
        self.warnings = warnings
    }
}
