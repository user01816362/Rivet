import Foundation
import RivetCore

/// Pure-Swift, `Data.startIndex`-safe, overflow-safe 64-bit Mach-O and Universal FAT/FAT64 parser.
public enum MachOBinaryParser {
    private static let maxFatSlices: UInt32 = 30
    private static let maxLoadCommands: UInt32 = 4_096
    private static let maxLoadCommandsBytes: UInt64 = 16 * 1024 * 1024

    /// Parses a Mach-O or Universal FAT binary from a `BoundedFileReader` without loading full files.
    public static func parse(
        reader: BoundedFileReader,
        relativePath: String,
        artifactDigest: String = ""
    ) throws -> MachOBinaryReport {
        try parse(source: .file(reader), relativePath: relativePath, artifactDigest: artifactDigest)
    }

    /// Parses a Mach-O or Universal FAT binary from an in-memory `Data` (safe for non-zero `startIndex`).
    public static func parse(
        data: Data,
        relativePath: String = "<memory>",
        artifactDigest: String = ""
    ) throws -> MachOBinaryReport {
        try parse(source: .memory(Data(data)), relativePath: relativePath, artifactDigest: artifactDigest)
    }

    // MARK: - Container & Slice Parsing

    private static func parse(
        source: MachOByteSource,
        relativePath: String,
        artifactDigest: String
    ) throws -> MachOBinaryReport {
        guard source.totalSize >= 4 else {
            throw RivetAnalysisError.truncatedMachO(context: "magic header")
        }
        let magicBytes = try source.read(offset: 0, count: 4)
        guard let magicBE = magicBytes.rivetReadUInt32(at: 0, bigEndian: true) else {
            throw RivetAnalysisError.truncatedMachO(context: "magic header")
        }

        switch magicBE {
        case 0xCAFE_BABE, 0xBEBA_FECA:
            return try parseFatContainer(
                source: source,
                relativePath: relativePath,
                artifactDigest: artifactDigest,
                isFat64: false,
                bigEndian: magicBE == 0xCAFE_BABE
            )
        case 0xCAFE_BABF, 0xBFBA_FECA:
            return try parseFatContainer(
                source: source,
                relativePath: relativePath,
                artifactDigest: artifactDigest,
                isFat64: true,
                bigEndian: magicBE == 0xCAFE_BABF
            )
        case 0xCFFA_EDFE, 0xFEED_FACF:
            let slice = try parseThin64Slice(
                source: source,
                sliceOffset: 0,
                sliceSize: source.totalSize,
                relativePath: relativePath
            )
            return MachOBinaryReport(
                relativePath: relativePath,
                artifactDigest: artifactDigest,
                isUniversalFat: false,
                isFat64: false,
                totalBytes: source.totalSize,
                slices: [slice],
                warnings: slice.warnings
            )
        case 0xCEFA_EDFE, 0xFEED_FACE:
            throw RivetAnalysisError.unsupportedMachOFormat(reason: "32-bit thin Mach-O slices are not supported")
        default:
            throw RivetAnalysisError.invalidMachOMagic(magic: magicBE)
        }
    }

    private static func parseFatContainer(
        source: MachOByteSource,
        relativePath: String,
        artifactDigest: String,
        isFat64: Bool,
        bigEndian: Bool
    ) throws -> MachOBinaryReport {
        guard source.totalSize >= 8 else {
            throw RivetAnalysisError.truncatedMachO(context: "fat_header")
        }
        let header = try source.read(offset: 0, count: 8)
        guard let nfatArch = header.rivetReadUInt32(at: 4, bigEndian: bigEndian) else {
            throw RivetAnalysisError.truncatedMachO(context: "fat_header nfat_arch")
        }
        guard nfatArch >= 1, nfatArch <= maxFatSlices else {
            throw RivetAnalysisError.malformedMachO(reason: "invalid fat slice count \(nfatArch)")
        }

        let entrySize: UInt64 = isFat64 ? 32 : 20
        let (tableBytes, mulOverflow) = UInt64(nfatArch).multipliedReportingOverflow(by: entrySize)
        guard !mulOverflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "fat_arch table size")
        }
        let (headerEnd, addOverflow) = UInt64(8).addingReportingOverflow(tableBytes)
        guard !addOverflow, headerEnd <= source.totalSize else {
            throw RivetAnalysisError.truncatedMachO(context: "fat_arch table")
        }

        let tableData = try source.read(offset: 8, count: Int(tableBytes))
        var slices: [MachOSliceReport] = []
        var warnings: [AnalysisWarning] = []

        for index in 0..<Int(nfatArch) {
            let entryPos = index * Int(entrySize)
            let sliceOffset: UInt64
            let sliceSize: UInt64

            if isFat64 {
                guard let off = tableData.rivetReadUInt64(at: entryPos + 8, bigEndian: bigEndian),
                      let sz = tableData.rivetReadUInt64(at: entryPos + 16, bigEndian: bigEndian) else {
                    throw RivetAnalysisError.truncatedMachO(context: "fat_arch_64[\(index)]")
                }
                guard (off & (UInt64(1) << 63)) == 0 else {
                    throw RivetAnalysisError.malformedMachO(reason: "FAT64 slice[\(index)] offset has bit 63 set")
                }
                guard (sz & (UInt64(1) << 63)) == 0 else {
                    throw RivetAnalysisError.malformedMachO(reason: "FAT64 slice[\(index)] size has bit 63 set")
                }
                sliceOffset = off
                sliceSize = sz
            } else {
                guard let off = tableData.rivetReadUInt32(at: entryPos + 8, bigEndian: bigEndian),
                      let sz = tableData.rivetReadUInt32(at: entryPos + 12, bigEndian: bigEndian) else {
                    throw RivetAnalysisError.truncatedMachO(context: "fat_arch[\(index)]")
                }
                sliceOffset = UInt64(off)
                sliceSize = UInt64(sz)
            }

            let (sliceEnd, endOverflow) = sliceOffset.addingReportingOverflow(sliceSize)
            guard !endOverflow else {
                throw RivetAnalysisError.arithmeticOverflow(context: "fat slice[\(index)] bounds")
            }
            guard sliceOffset >= headerEnd, sliceSize >= 28, sliceEnd <= source.totalSize else {
                throw RivetAnalysisError.malformedMachO(
                    reason: "fat slice[\(index)] range [\(sliceOffset), \(sliceEnd)) invalid for size \(source.totalSize)"
                )
            }

            let sliceMagic = try source.read(offset: sliceOffset, count: 4).rivetReadUInt32(at: 0, bigEndian: true) ?? 0
            if sliceMagic == 0xCEFA_EDFE || sliceMagic == 0xFEED_FACE {
                warnings.append(
                    AnalysisWarning(
                        code: "macho.32bit-slice-skipped",
                        relativePath: relativePath,
                        message: "Skipped legacy 32-bit slice at offset \(sliceOffset) inside Universal binary."
                    )
                )
                continue
            }

            let parsedSlice = try parseThin64Slice(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativePath: relativePath
            )
            slices.append(parsedSlice)
            warnings.append(contentsOf: parsedSlice.warnings)
        }

        return MachOBinaryReport(
            relativePath: relativePath,
            artifactDigest: artifactDigest,
            isUniversalFat: true,
            isFat64: isFat64,
            totalBytes: source.totalSize,
            slices: slices,
            warnings: warnings
        )
    }

    private static func parseThin64Slice(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        relativePath: String
    ) throws -> MachOSliceReport {
        guard sliceSize >= 32 else {
            throw RivetAnalysisError.truncatedMachO(context: "mach_header_64")
        }
        let header = try source.readSlice(sliceOffset: sliceOffset, sliceSize: sliceSize, relativeOffset: 0, count: 32)
        guard let magicBE = header.rivetReadUInt32(at: 0, bigEndian: true) else {
            throw RivetAnalysisError.truncatedMachO(context: "mach_header_64 magic")
        }

        let bigEndian: Bool
        switch magicBE {
        case 0xCFFA_EDFE: bigEndian = false
        case 0xFEED_FACF: bigEndian = true
        default: throw RivetAnalysisError.invalidMachOMagic(magic: magicBE)
        }

        let cpuType = header.rivetReadUInt32(at: 4, bigEndian: bigEndian) ?? 0
        let cpuSubtype = header.rivetReadUInt32(at: 8, bigEndian: bigEndian) ?? 0
        let fileTypeCode = header.rivetReadUInt32(at: 12, bigEndian: bigEndian) ?? 0
        let ncmds = header.rivetReadUInt32(at: 16, bigEndian: bigEndian) ?? 0
        let sizeofcmds = UInt64(header.rivetReadUInt32(at: 20, bigEndian: bigEndian) ?? 0)
        let headerFlags = header.rivetReadUInt32(at: 24, bigEndian: bigEndian) ?? 0

        guard ncmds <= maxLoadCommands else {
            throw RivetAnalysisError.malformedMachO(reason: "ncmds \(ncmds) exceeds safety limit \(maxLoadCommands)")
        }
        guard sizeofcmds <= maxLoadCommandsBytes else {
            throw RivetAnalysisError.malformedMachO(reason: "sizeofcmds \(sizeofcmds) exceeds safety limit")
        }
        let (cmdsEnd, cmdsOverflow) = UInt64(32).addingReportingOverflow(sizeofcmds)
        guard !cmdsOverflow, cmdsEnd <= sliceSize else {
            throw RivetAnalysisError.truncatedMachO(context: "load commands table")
        }

        let commandsData = try source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: 32,
            count: Int(sizeofcmds)
        )

        var state = SliceLoadCommandState()
        try MachOLoadCommandParser.parseLoadCommands(
            commandsData: commandsData,
            ncmds: Int(ncmds),
            bigEndian: bigEndian,
            relativePath: relativePath,
            state: &state
        )

        let orderedSections = state.segments.flatMap(\.sections)
        let symbols: [MachOSymbolRecord]
        if let st = state.symtab {
            symbols = MachODetailExtractors.extractSymbols(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                symoff: st.symoff,
                nsyms: st.nsyms,
                stroff: st.stroff,
                strsize: st.strsize,
                orderedSections: orderedSections,
                bigEndian: bigEndian,
                relativePath: relativePath,
                warnings: &state.warnings
            )
        } else {
            symbols = []
        }

        let isEncrypted = state.encryptionInfo?.isEncrypted ?? false
        let textBaseVM = state.segments.first(where: { $0.name == "__TEXT" })?.vmAddress ?? 0x1_0000_0000

        let metadataSummary = MachODetailExtractors.extractMetadataSummary(
            source: source,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            segments: state.segments,
            symbols: symbols,
            isEncrypted: isEncrypted
        )

        let codeSignature = state.codeSig.flatMap { cs in
            MachOCodeSignatureExtractor.extractCodeSignature(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                dataOffset: cs.dataOffset,
                dataSize: cs.dataSize,
                relativePath: relativePath,
                warnings: &state.warnings
            )
        }

        let chainedFixups = state.chainedFixups.flatMap { cf in
            MachOChainedFixupsDecoder.parse(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                dataOffset: cf.dataOffset,
                dataSize: cf.dataSize,
                linkedLibraries: state.linkedLibraries,
                bigEndian: bigEndian,
                relativePath: relativePath,
                warnings: &state.warnings
            )
        }

        let exportedSymbols: [MachOExportedSymbol] = state.exportsTrie.map { trie in
            MachOExportsAndFunctionsParser.parseExportsTrie(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                dataOffset: trie.dataOffset,
                dataSize: trie.dataSize,
                baseVMAddress: textBaseVM,
                relativePath: relativePath,
                warnings: &state.warnings
            )
        } ?? []

        let functionStarts: [UInt64] = state.functionStarts.map { fs in
            MachOExportsAndFunctionsParser.parseFunctionStarts(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                dataOffset: fs.dataOffset,
                dataSize: fs.dataSize,
                baseVMAddress: textBaseVM
            )
        } ?? []

        let extractedStrings = BinaryStringExtractor.extract(
            source: source,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            segments: state.segments,
            isEncrypted: isEncrypted
        )

        let objcDump = ObjCMetadataParser.parse(
            source: source,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            segments: state.segments,
            chainedFixups: chainedFixups,
            bigEndian: bigEndian,
            isEncrypted: isEncrypted
        )

        let swiftDump = SwiftMetadataParser.parse(
            source: source,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            segments: state.segments,
            bigEndian: bigEndian,
            isEncrypted: isEncrypted
        )

        let hardening = MachOCodeSignatureExtractor.computeHardeningPosture(
            headerFlags: headerFlags,
            segments: state.segments,
            symbols: symbols,
            chainedFixups: chainedFixups,
            codeSignature: codeSignature
        )

        return MachOSliceReport(
            architecture: MachOFormatHelpers.architectureName(cpuType: cpuType, cpuSubtype: cpuSubtype),
            cpuType: cpuType,
            cpuSubtype: cpuSubtype,
            fileType: MachOFormatHelpers.fileTypeName(fileTypeCode),
            fileTypeCode: fileTypeCode,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            uuid: state.uuid,
            buildVersion: state.buildVersion,
            encryptionInfo: state.encryptionInfo,
            segments: state.segments,
            linkedLibraries: state.linkedLibraries,
            rpaths: state.rpaths,
            symbols: symbols,
            hasSymtab: state.symtab != nil,
            declaredSymbolCount: Int(state.symtab?.nsyms ?? 0),
            metadataSummary: metadataSummary,
            codeSignature: codeSignature,
            warnings: state.warnings,
            headerFlags: headerFlags,
            installName: state.installName,
            sourceVersion: state.sourceVersion,
            entryPoint: state.entryPoint,
            hardening: hardening,
            chainedFixups: chainedFixups,
            exportedSymbols: exportedSymbols,
            functionStarts: functionStarts,
            loadCommands: state.loadCommands,
            extractedStrings: extractedStrings,
            objcMetadata: objcDump.isEmpty ? nil : objcDump,
            swiftMetadata: swiftDump.isEmpty ? nil : swiftDump
        )
    }
}
