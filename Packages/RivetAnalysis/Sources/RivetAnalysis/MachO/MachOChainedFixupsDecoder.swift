import Foundation
import RivetCore

/// Decoded chained-fixup pointer value from `__DATA` / `__DATA_CONST` / `__AUTH`.
public enum DecodedChainedPointer: Equatable, Hashable, Sendable {
    case rebase(vmAddress: UInt64, high8: UInt8, next: UInt16)
    case bind(ordinal: UInt32, addend: Int64, next: UInt16)
    case raw(UInt64)
}

/// Parses Apple `LC_DYLD_CHAINED_FIXUPS` headers, segment pointer formats, and import tables,
/// and decodes `DYLD_CHAINED_PTR_64`, `DYLD_CHAINED_PTR_64_OFFSET`, and `ARM64E*` pointers.
public enum MachOChainedFixupsDecoder {
    public static let ptrARM64E: UInt16 = 1
    public static let ptr64: UInt16 = 2
    public static let ptr64Offset: UInt16 = 6
    public static let ptrARM64EKernel: UInt16 = 7
    public static let ptrARM64EUserland: UInt16 = 9
    public static let ptrARM64EFirmware: UInt16 = 10
    public static let ptrARM64EUserland24: UInt16 = 12

    private static let maxFixupsBytes = 8 * 1024 * 1024
    private static let maxImports = 100_000

    /// Parses `LC_DYLD_CHAINED_FIXUPS` from a bounded slice byte source.
    static func parse(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        dataOffset: UInt64,
        dataSize: UInt64,
        linkedLibraries: [MachODylibDependency],
        bigEndian: Bool,
        relativePath: String,
        warnings: inout [AnalysisWarning]
    ) -> MachOChainedFixupsSummary? {
        guard dataSize >= 28 else { return nil }
        let boundedSize = min(dataSize, UInt64(maxFixupsBytes))
        let (endOff, ov) = dataOffset.addingReportingOverflow(boundedSize)
        guard !ov, endOff <= sliceSize else {
            warnings.append(
                AnalysisWarning(
                    code: "macho.chained-fixups-out-of-bounds",
                    relativePath: relativePath,
                    message: "LC_DYLD_CHAINED_FIXUPS region falls outside slice bounds."
                )
            )
            return nil
        }
        guard let blob = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: dataOffset,
            count: Int(boundedSize)
        ) else {
            return nil
        }
        return parse(
            data: blob,
            linkedLibraries: linkedLibraries,
            bigEndian: bigEndian,
            relativePath: relativePath,
            warnings: &warnings
        )
    }

    /// Parses `dyld_chained_fixups_header` + imports table from normalized `Data`.
    public static func parse(
        data: Data,
        linkedLibraries: [MachODylibDependency] = [],
        bigEndian: Bool = false,
        relativePath: String = "",
        warnings: inout [AnalysisWarning]
    ) -> MachOChainedFixupsSummary? {
        let blob = Data(data)
        guard blob.count >= 28 else { return nil }

        let fixupsVersion = blob.rivetReadUInt32(at: 0, bigEndian: bigEndian) ?? 0
        let startsOffset = Int(blob.rivetReadUInt32(at: 4, bigEndian: bigEndian) ?? 0)
        let importsOffset = Int(blob.rivetReadUInt32(at: 8, bigEndian: bigEndian) ?? 0)
        let symbolsOffset = Int(blob.rivetReadUInt32(at: 12, bigEndian: bigEndian) ?? 0)
        let importsCountRaw = Int(blob.rivetReadUInt32(at: 16, bigEndian: bigEndian) ?? 0)
        let importsFormat = blob.rivetReadUInt32(at: 20, bigEndian: bigEndian) ?? 0
        let symbolsFormat = blob.rivetReadUInt32(at: 24, bigEndian: bigEndian) ?? 0

        let (segmentCount, pointerFormat) = parseStartsPointerFormat(
            in: blob,
            startsOffset: startsOffset,
            bigEndian: bigEndian
        )

        let importsCount = min(importsCountRaw, maxImports)
        if importsCountRaw > maxImports {
            warnings.append(
                AnalysisWarning(
                    code: "macho.chained-imports-truncated",
                    relativePath: relativePath,
                    message: "Chained fixups declare \(importsCountRaw) imports; parsed first \(maxImports)."
                )
            )
        }

        var imports: [MachOChainedImport] = []
        if symbolsFormat == 0, importsCount > 0, importsOffset < blob.count, symbolsOffset < blob.count {
            imports.reserveCapacity(min(importsCount, 4_096))
            for idx in 0..<importsCount {
                guard let parsed = decodeImportRecord(
                    in: blob,
                    index: idx,
                    importsOffset: importsOffset,
                    symbolsOffset: symbolsOffset,
                    importsFormat: importsFormat,
                    linkedLibraries: linkedLibraries,
                    bigEndian: bigEndian
                ) else {
                    break
                }
                imports.append(parsed)
            }
        }

        return MachOChainedFixupsSummary(
            fixupsVersion: fixupsVersion,
            importsFormat: importsFormat,
            symbolsFormat: symbolsFormat,
            pointerFormat: pointerFormat,
            segmentCount: segmentCount,
            imports: imports
        )
    }

    /// Decodes a raw 64-bit chained-fixup slot according to `pointerFormat`.
    public static func decodePointer(
        _ raw: UInt64,
        pointerFormat: UInt16,
        baseVMAddress: UInt64
    ) -> DecodedChainedPointer {
        switch pointerFormat {
        case ptr64, ptr64Offset:
            let isBind = ((raw >> 63) & 1) != 0
            let next = UInt16((raw >> 51) & 0x0FFF)
            if isBind {
                let ordinal = UInt32(raw & 0x00FF_FFFF)
                let addend = Int64((raw >> 24) & 0xFF)
                return .bind(ordinal: ordinal, addend: addend, next: next)
            } else {
                let target = raw & 0x000F_FFFF_FFFF // 36 bits
                let high8 = UInt8((raw >> 36) & 0xFF)
                let vmAddr = (pointerFormat == ptr64Offset)
                    ? baseVMAddress.addingReportingOverflow(target).partialValue
                    : target
                return .rebase(vmAddress: vmAddr, high8: high8, next: next)
            }

        case ptrARM64E, ptrARM64EKernel, ptrARM64EUserland, ptrARM64EFirmware, ptrARM64EUserland24:
            let isAuth = ((raw >> 63) & 1) != 0
            let isBind = ((raw >> 62) & 1) != 0
            let next = UInt16((raw >> 51) & 0x07FF)
            if isBind {
                let ordinalMask: UInt64 = (pointerFormat == ptrARM64EUserland24) ? 0x00FF_FFFF : 0xFFFF
                let ordinal = UInt32(raw & ordinalMask)
                return .bind(ordinal: ordinal, addend: 0, next: next)
            } else if isAuth {
                let targetOffset = raw & 0xFFFF_FFFF
                let vmAddr = baseVMAddress.addingReportingOverflow(targetOffset).partialValue
                return .rebase(vmAddress: vmAddr, high8: 0, next: next)
            } else {
                let target = raw & 0x07FF_FFFF_FFFF // 43 bits
                let high8 = UInt8((raw >> 43) & 0xFF)
                let vmAddr = (pointerFormat == ptrARM64E)
                    ? target
                    : baseVMAddress.addingReportingOverflow(target).partialValue
                return .rebase(vmAddress: vmAddr, high8: high8, next: next)
            }

        default:
            return .raw(raw)
        }
    }

    /// Resolves a 64-bit metadata pointer inside a Mach-O slice to a mapped virtual address,
    /// transparently handling both chained-fixup pointers and classic unchained VM addresses.
    public static func resolvePointerToVMAddress(
        _ raw: UInt64,
        pointerFormat: UInt16?,
        baseVMAddress: UInt64,
        segments: [MachOSegmentInfo]
    ) -> UInt64? {
        guard raw != 0 else { return nil }

        // 1. Direct mapped VM address (classic or pre-rebased pointer)
        let stripped = raw & 0x0000_FFFF_FFFF_FFFF
        if segments.contains(where: { $0.fileOffset(forVMAddress: raw) != nil }) {
            return raw
        }
        if stripped != raw, segments.contains(where: { $0.fileOffset(forVMAddress: stripped) != nil }) {
            return stripped
        }

        // 2. Chained fixup pointer decoding
        if let fmt = pointerFormat {
            switch decodePointer(raw, pointerFormat: fmt, baseVMAddress: baseVMAddress) {
            case .rebase(let vmAddr, _, _):
                if segments.contains(where: { $0.fileOffset(forVMAddress: vmAddr) != nil }) {
                    return vmAddr
                }
            case .bind:
                return nil
            case .raw:
                break
            }
        }

        // 3. Relative offset from baseVMAddress fallback (e.g. PTR_64_OFFSET without explicit format)
        let low36 = raw & 0x000F_FFFF_FFFF
        if low36 > 0 {
            let (candidate, ov) = baseVMAddress.addingReportingOverflow(low36)
            if !ov, segments.contains(where: { $0.fileOffset(forVMAddress: candidate) != nil }) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Private Helpers

    private static func parseStartsPointerFormat(
        in blob: Data,
        startsOffset: Int,
        bigEndian: Bool
    ) -> (segmentCount: Int, pointerFormat: UInt16?) {
        guard startsOffset >= 0,
              startsOffset + 4 <= blob.count,
              let segCountRaw = blob.rivetReadUInt32(at: startsOffset, bigEndian: bigEndian) else {
            return (0, nil)
        }
        let segCount = Int(min(segCountRaw, 64))
        for idx in 0..<segCount {
            let entryPos = startsOffset + 4 + idx * 4
            guard let segInfoRel = blob.rivetReadUInt32(at: entryPos, bigEndian: bigEndian),
                  segInfoRel > 0 else {
                continue
            }
            let (segInfoOff, ov) = startsOffset.addingReportingOverflow(Int(segInfoRel))
            guard !ov, segInfoOff + 10 <= blob.count else { continue }
            if let format = blob.rivetReadUInt16(at: segInfoOff + 8, bigEndian: bigEndian), format != 0 {
                return (segCount, format)
            }
        }
        return (segCount, nil)
    }

    private static func decodeImportRecord(
        in blob: Data,
        index: Int,
        importsOffset: Int,
        symbolsOffset: Int,
        importsFormat: UInt32,
        linkedLibraries: [MachODylibDependency],
        bigEndian: Bool
    ) -> MachOChainedImport? {
        let libOrdinal: Int
        let isWeak: Bool
        let nameOffset: Int
        let addend: Int64

        switch importsFormat {
        case 1: // DYLD_CHAINED_IMPORT (4 bytes)
            let (pos, ov) = importsOffset.addingReportingOverflow(index * 4)
            guard !ov, let raw = blob.rivetReadUInt32(at: pos, bigEndian: bigEndian) else { return nil }
            libOrdinal = Int(Int8(bitPattern: UInt8(raw & 0xFF)))
            isWeak = ((raw >> 8) & 1) != 0
            nameOffset = Int((raw >> 9) & 0x007F_FFFF)
            addend = 0

        case 2: // DYLD_CHAINED_IMPORT_ADDEND (8 bytes)
            let (pos, ov) = importsOffset.addingReportingOverflow(index * 8)
            guard !ov,
                  let raw = blob.rivetReadUInt32(at: pos, bigEndian: bigEndian),
                  let add32 = blob.rivetReadUInt32(at: pos + 4, bigEndian: bigEndian) else {
                return nil
            }
            libOrdinal = Int(Int8(bitPattern: UInt8(raw & 0xFF)))
            isWeak = ((raw >> 8) & 1) != 0
            nameOffset = Int((raw >> 9) & 0x007F_FFFF)
            addend = Int64(Int32(bitPattern: add32))

        case 3: // DYLD_CHAINED_IMPORT_ADDEND64 (16 bytes)
            let (pos, ov) = importsOffset.addingReportingOverflow(index * 16)
            guard !ov,
                  let raw = blob.rivetReadUInt64(at: pos, bigEndian: bigEndian),
                  let add64 = blob.rivetReadUInt64(at: pos + 8, bigEndian: bigEndian) else {
                return nil
            }
            libOrdinal = Int(Int16(bitPattern: UInt16(raw & 0xFFFF)))
            isWeak = ((raw >> 16) & 1) != 0
            nameOffset = Int((raw >> 32) & 0xFFFF_FFFF)
            addend = Int64(bitPattern: add64)

        default:
            return nil
        }

        let (symPos, symOv) = symbolsOffset.addingReportingOverflow(nameOffset)
        guard !symOv, symPos < blob.count,
              let symbolName = blob.rivetReadCString(at: symPos, maxLength: 1_024),
              !symbolName.isEmpty else {
            return nil
        }

        let libraryPath: String? = (libOrdinal >= 1 && libOrdinal <= linkedLibraries.count)
            ? linkedLibraries[libOrdinal - 1].path
            : nil

        return MachOChainedImport(
            libraryOrdinal: libOrdinal,
            libraryPath: libraryPath,
            symbolName: symbolName,
            readableName: SymbolDemangler.demangle(symbolName),
            isWeak: isWeak,
            addend: addend
        )
    }
}
