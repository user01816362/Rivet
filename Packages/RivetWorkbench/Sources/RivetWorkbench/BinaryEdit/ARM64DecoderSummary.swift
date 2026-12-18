import Foundation
import RivetCore

/// Read-only Apple Silicon ARM64 / arm64e (PAC) 32-bit instruction decoder and structured disassembler
/// for bounded hex and VM-address-aware disassembly inspection of authorized developer binaries.
public enum ARM64DecoderSummary {
    /// Decodes a single 32-bit little-endian ARM64/arm64e instruction word at `address`.
    public static func decodeInstruction(_ word: UInt32, address: UInt64 = 0) -> String {
        decodeParts(word, address: address).text
    }

    /// Decodes a single 32-bit ARM64/arm64e instruction into a structured `ARM64InstructionLine`
    /// carrying both its virtual address (`vmAddress`) and `fileOffset`.
    public static func decodeStructuredInstruction(
        _ word: UInt32,
        vmAddress: UInt64,
        fileOffset: UInt64
    ) -> ARM64InstructionLine {
        let parts = decodeParts(word, address: vmAddress)
        return ARM64InstructionLine(
            vmAddress: vmAddress,
            fileOffset: fileOffset,
            rawWord: word,
            mnemonic: parts.mnemonic,
            operands: parts.operands,
            branchTargetVM: parts.branchTargetVM
        )
    }

    /// Disassembles `bytes` into structured `ARM64InstructionLine` records using true `baseVMAddress`
    /// for PC-relative targets (`b`, `bl`, `b.cond`, `cbz`, `tbz`, `adr`, `adrp`, literal `ldr`).
    /// Safely reads 4-byte little-endian words without assuming `bytes.startIndex == 0`.
    public static func disassemble(
        bytes: Data,
        baseVMAddress: UInt64,
        baseFileOffset: UInt64 = 0
    ) -> [ARM64InstructionLine] {
        guard bytes.count >= 4 else { return [] }
        let normalized = Data(bytes)
        var lines: [ARM64InstructionLine] = []
        lines.reserveCapacity(normalized.count / 4)

        var offset = 0
        while offset + 4 <= normalized.count {
            guard let word = normalized.rivetReadUInt32(at: offset, bigEndian: false) else {
                break
            }
            let (vmAddr, vmOverflow) = baseVMAddress.addingReportingOverflow(UInt64(offset))
            let (fileOff, fileOverflow) = baseFileOffset.addingReportingOverflow(UInt64(offset))
            let effectiveVM = vmOverflow ? baseVMAddress : vmAddr
            let effectiveFile = fileOverflow ? baseFileOffset : fileOff
            lines.append(
                decodeStructuredInstruction(word, vmAddress: effectiveVM, fileOffset: effectiveFile)
            )
            offset += 4
        }
        return lines
    }

    /// Produces formatted ARM64 instruction summary lines over `bytes` starting at `baseOffset`.
    /// Safely reads 4-byte little-endian words without assuming `bytes.startIndex == 0`.
    public static func summarize(bytes: Data, baseOffset: UInt64) -> [String] {
        disassemble(bytes: bytes, baseVMAddress: baseOffset, baseFileOffset: baseOffset)
            .map(\.formattedLine)
    }

    // MARK: - Internal Unified Dispatch

    static func decodeParts(_ word: UInt32, address: UInt64) -> ARM64DecodedParts {
        if let sysOrRegBranch = ARM64InstructionTables.decodeSystemOrBranchRegister(word) {
            return sysOrRegBranch
        }
        if let pcRel = ARM64InstructionTables.decodePCRelative(word, address: address) {
            return pcRel
        }
        if let dataProc = ARM64DataProcessingDecoders.decode(word) {
            return dataProc
        }
        if let pair = ARM64InstructionTables.decodeLoadStorePair(word) {
            return pair
        }
        if let loadStore = ARM64InstructionTables.decodeLoadStoreUnsignedImmediate(word) {
            return loadStore
        }
        return ARM64DecodedParts(".word", "0x\(ARM64InstructionTables.hexPadded(UInt64(word), width: 8))")
    }
}
