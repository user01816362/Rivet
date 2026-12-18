import Foundation
import RivetCore

/// Kind of static ARM64 cross-reference discovered inside `__TEXT,__text`.
public enum ARM64XRefKind: String, Codable, Hashable, Sendable {
    case branchLink
    case branch
    case adrpAdd
    case adrpLoad
}

/// Static ARM64 cross-reference match linking a call or page-relative reference to its
/// target virtual address and enclosing function (attributed via `LC_FUNCTION_STARTS` / `LC_SYMTAB`).
public struct ARM64XRefMatch: Codable, Hashable, Sendable {
    public let kind: ARM64XRefKind
    public let instructionVMAddress: UInt64
    public let fileOffset: UInt64
    public let targetVMAddress: UInt64
    public let enclosingFunctionAddress: UInt64?
    public let enclosingFunctionName: String?

    public init(
        kind: ARM64XRefKind,
        instructionVMAddress: UInt64,
        fileOffset: UInt64,
        targetVMAddress: UInt64,
        enclosingFunctionAddress: UInt64?,
        enclosingFunctionName: String?
    ) {
        self.kind = kind
        self.instructionVMAddress = instructionVMAddress
        self.fileOffset = fileOffset
        self.targetVMAddress = targetVMAddress
        self.enclosingFunctionAddress = enclosingFunctionAddress
        self.enclosingFunctionName = enclosingFunctionName
    }
}

/// Bounded 4 MiB chunked static ARM64 `__TEXT,__text` cross-reference scanner finding
/// `BL`/`B` callers of target function addresses and `ADRP+ADD` / `ADRP+LDR` references
/// to target strings or symbols, attributed to enclosing `LC_FUNCTION_STARTS` functions.
public enum ARM64XRefScanner {
    public static let defaultChunkBytes = 4 * 1024 * 1024
    private static let maxADRPWindowBytes: UInt64 = 64

    /// Scans `__TEXT,__text` via `BoundedFileReader` (`pread(2)`) in 4 MiB chunks.
    public static func scan(
        reader: BoundedFileReader,
        slice: MachOSliceReport,
        targetVMAddresses: Set<UInt64>,
        maxMatches: Int = 512,
        chunkSize: Int = defaultChunkBytes
    ) throws -> [ARM64XRefMatch] {
        try scan(
            source: .file(reader),
            slice: slice,
            targetVMAddresses: targetVMAddresses,
            maxMatches: maxMatches,
            chunkSize: chunkSize
        )
    }

    /// Scans `__TEXT,__text` in an in-memory `Data` slice (safe for non-zero `startIndex`).
    public static func scan(
        data: Data,
        slice: MachOSliceReport,
        targetVMAddresses: Set<UInt64>,
        maxMatches: Int = 512,
        chunkSize: Int = defaultChunkBytes
    ) throws -> [ARM64XRefMatch] {
        try scan(
            source: .memory(Data(data)),
            slice: slice,
            targetVMAddresses: targetVMAddresses,
            maxMatches: maxMatches,
            chunkSize: chunkSize
        )
    }

    // MARK: - Core Instruction Scanner

    private struct FunctionEntry {
        let address: UInt64
        let name: String?
    }

    private struct ADRPTrack {
        let page: UInt64
        let pc: UInt64
    }

    private static func scan(
        source: MachOByteSource,
        slice: MachOSliceReport,
        targetVMAddresses: Set<UInt64>,
        maxMatches: Int,
        chunkSize: Int
    ) throws -> [ARM64XRefMatch] {
        guard !targetVMAddresses.isEmpty, maxMatches > 0 else { return [] }
        guard slice.encryptionInfo?.isEncrypted != true else { return [] }

        let textSections = slice.segments
            .filter { $0.name == "__TEXT" }
            .flatMap(\.sections)
            .filter { $0.sectionName == "__text" && $0.size >= 4 && $0.fileOffset < slice.sliceSize }

        guard !textSections.isEmpty else { return [] }

        let functions = buildSortedFunctionTable(for: slice)
        let alignedChunk = max(4, (min(chunkSize, BoundedFileReader.maxSingleReadBytes) / 4) * 4)

        var matches: [ARM64XRefMatch] = []
        matches.reserveCapacity(min(maxMatches, 64))

        for section in textSections {
            guard matches.count < maxMatches else { break }
            let clampedSize = min(section.size, slice.sliceSize - section.fileOffset)
            let alignedSize = (clampedSize / 4) * 4
            guard alignedSize >= 4 else { continue }

            var adrpRegisters = [ADRPTrack?](repeating: nil, count: 31)
            var offset: UInt64 = 0

            while offset < alignedSize && matches.count < maxMatches {
                let toRead = Int(min(alignedSize - offset, UInt64(alignedChunk)))
                let readBytes = (toRead / 4) * 4
                guard readBytes >= 4 else { break }

                let chunk = try source.readSlice(
                    sliceOffset: slice.sliceOffset,
                    sliceSize: slice.sliceSize,
                    relativeOffset: section.fileOffset + offset,
                    count: readBytes
                )

                var pos = 0
                while pos + 4 <= chunk.count && matches.count < maxMatches {
                    guard let insn = chunk.rivetReadUInt32(at: pos, bigEndian: false) else { break }
                    let insnRelOffset = offset + UInt64(pos)
                    let pc = section.vmAddress.addingReportingOverflow(insnRelOffset).partialValue
                    let absFileOff = slice.sliceOffset
                        .addingReportingOverflow(section.fileOffset)
                        .partialValue
                        .addingReportingOverflow(insnRelOffset)
                        .partialValue

                    decodeInstruction(
                        insn,
                        pc: pc,
                        fileOffset: absFileOff,
                        targets: targetVMAddresses,
                        functions: functions,
                        adrpRegisters: &adrpRegisters,
                        matches: &matches
                    )
                    pos += 4
                }
                offset += UInt64(readBytes)
            }
        }
        return matches
    }

    private static func decodeInstruction(
        _ insn: UInt32,
        pc: UInt64,
        fileOffset: UInt64,
        targets: Set<UInt64>,
        functions: [FunctionEntry],
        adrpRegisters: inout [ADRPTrack?],
        matches: inout [ARM64XRefMatch]
    ) {
        // RET / RETAA / RETAB clears transient page tracking across function boundaries
        if insn == 0xD65F_03C0 || insn == 0xD65F_0BFF || insn == 0xD65F_0FFF {
            for i in 0..<adrpRegisters.count { adrpRegisters[i] = nil }
            return
        }

        // 1. BL imm26 (0x94000000) / B imm26 (0x14000000)
        let branchOp = insn & 0xFC00_0000
        if branchOp == 0x9400_0000 || branchOp == 0x1400_0000 {
            let imm26 = Int64(insn & 0x03FF_FFFF)
            let signedImm26 = (imm26 << 38) >> 38
            let delta = signedImm26 &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: pc) &+ delta)
            if targets.contains(target) {
                let fn = enclosingFunction(for: pc, in: functions)
                matches.append(
                    ARM64XRefMatch(
                        kind: branchOp == 0x9400_0000 ? .branchLink : .branch,
                        instructionVMAddress: pc,
                        fileOffset: fileOffset,
                        targetVMAddress: target,
                        enclosingFunctionAddress: fn?.address,
                        enclosingFunctionName: fn?.name
                    )
                )
            }
            return
        }

        // 2. ADRP Xd, #page ((insn & 0x9F000000) == 0x90000000)
        if (insn & 0x9F00_0000) == 0x9000_0000 {
            let rd = Int(insn & 0x1F)
            if rd < 31 {
                let immlo = UInt64((insn >> 29) & 0x3)
                let immhi = UInt64((insn >> 5) & 0x7_FFFF)
                let imm21 = (immhi << 2) | immlo
                let signedImm21 = (Int64(bitPattern: imm21) << 43) >> 43
                let pageBase = pc & ~UInt64(0xFFF)
                let page = UInt64(bitPattern: Int64(bitPattern: pageBase) &+ (signedImm21 << 12))
                adrpRegisters[rd] = ADRPTrack(page: page, pc: pc)
            }
            return
        }

        // 3. ADD Xd, Xn, #imm12{, LSL #12} ((insn & 0xFF800000) == 0x91000000)
        if (insn & 0xFF80_0000) == 0x9100_0000 {
            let rd = Int(insn & 0x1F)
            let rn = Int((insn >> 5) & 0x1F)
            let shift = ((insn >> 22) & 1) == 1 ? 12 : 0
            let imm = UInt64((insn >> 10) & 0xFFF) << shift
            if rn < 31, let tracked = adrpRegisters[rn], pc >= tracked.pc, (pc - tracked.pc) <= maxADRPWindowBytes {
                let target = tracked.page &+ imm
                if targets.contains(target) {
                    let fn = enclosingFunction(for: pc, in: functions)
                    matches.append(
                        ARM64XRefMatch(
                            kind: .adrpAdd,
                            instructionVMAddress: pc,
                            fileOffset: fileOffset,
                            targetVMAddress: target,
                            enclosingFunctionAddress: fn?.address,
                            enclosingFunctionName: fn?.name
                        )
                    )
                }
            }
            if rd < 31 {
                adrpRegisters[rd] = nil
            }
            return
        }

        // 4. Unsigned-offset LDR Xt/Wt/Bt, [Xn, #pimm]
        let ldrOp = insn & 0xFFC0_0000
        if ldrOp == 0xF940_0000 || ldrOp == 0xB940_0000 || ldrOp == 0x3940_0000 {
            let rt = Int(insn & 0x1F)
            let rn = Int((insn >> 5) & 0x1F)
            let scale: UInt64 = (ldrOp == 0xF940_0000) ? 8 : ((ldrOp == 0xB940_0000) ? 4 : 1)
            let imm = UInt64((insn >> 10) & 0xFFF) * scale
            if rn < 31, let tracked = adrpRegisters[rn], pc >= tracked.pc, (pc - tracked.pc) <= maxADRPWindowBytes {
                let target = tracked.page &+ imm
                if targets.contains(target) {
                    let fn = enclosingFunction(for: pc, in: functions)
                    matches.append(
                        ARM64XRefMatch(
                            kind: .adrpLoad,
                            instructionVMAddress: pc,
                            fileOffset: fileOffset,
                            targetVMAddress: target,
                            enclosingFunctionAddress: fn?.address,
                            enclosingFunctionName: fn?.name
                        )
                    )
                }
            }
            if rt < 31 {
                adrpRegisters[rt] = nil
            }
        }
    }

    private static func buildSortedFunctionTable(for slice: MachOSliceReport) -> [FunctionEntry] {
        var byAddress: [UInt64: String?] = [:]
        for addr in slice.functionStarts {
            byAddress[addr] = byAddress[addr] ?? nil
        }
        for sym in slice.symbols where sym.isDefined && !sym.isDebugStab && sym.address > 0 {
            byAddress[sym.address] = sym.demangledName ?? sym.readableName
        }
        return byAddress.keys.sorted().map { addr in
            FunctionEntry(address: addr, name: byAddress[addr] ?? nil)
        }
    }

    private static func enclosingFunction(for pc: UInt64, in table: [FunctionEntry]) -> FunctionEntry? {
        guard !table.isEmpty else { return nil }
        var low = 0
        var high = table.count - 1
        var best: Int?

        while low <= high {
            let mid = low + ((high - low) / 2)
            if table[mid].address <= pc {
                best = mid
                low = mid + 1
            } else {
                if mid == 0 { break }
                high = mid - 1
            }
        }
        return best.map { table[$0] }
    }
}
