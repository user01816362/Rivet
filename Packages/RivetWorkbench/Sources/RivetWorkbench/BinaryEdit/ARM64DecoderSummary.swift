import Foundation
import RivetCore

/// Lightweight read-only ARM64 (AArch64) 32-bit instruction decoder summary
/// for bounded hex and disassembly inspection of authorized developer binaries.
public enum ARM64DecoderSummary {
    /// Decodes a single 32-bit little-endian ARM64 instruction word at `address`.
    public static func decodeInstruction(_ word: UInt32, address: UInt64 = 0) -> String {
        if word == 0xD503_201F {
            return "nop"
        }

        // RET {Xn}
        if (word & 0xFFFF_FC1F) == 0xD65F_0000 {
            let rn = (word >> 5) & 0x1F
            return rn == 30 ? "ret" : "ret x\(rn)"
        }

        // BRK #imm16
        if (word & 0xFFE0_001F) == 0xD420_0000 {
            let imm16 = (word >> 5) & 0xFFFF
            return "brk #0x\(String(imm16, radix: 16))"
        }

        // SVC #imm16
        if (word & 0xFFE0_001F) == 0xD400_0001 {
            let imm16 = (word >> 5) & 0xFFFF
            return "svc #0x\(String(imm16, radix: 16))"
        }

        // B / BL target
        let branchOp = word & 0xFC00_0000
        if branchOp == 0x1400_0000 || branchOp == 0x9400_0000 {
            let mnemonic = branchOp == 0x9400_0000 ? "bl" : "b"
            let delta = signExtend(word & 0x03FF_FFFF, bits: 26) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            return "\(mnemonic) 0x\(hexPadded(target, width: 8))"
        }

        // CBZ / CBNZ Rt, target
        if (word & 0x7E00_0000) == 0x3400_0000 {
            let sf = (word >> 31) & 1
            let isNonZero = ((word >> 24) & 1) == 1
            let rt = word & 0x1F
            let delta = signExtend((word >> 5) & 0x7FFFF, bits: 19) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            let mnemonic = isNonZero ? "cbnz" : "cbz"
            return "\(mnemonic) \(registerName(sf: sf, reg: rt, useSP: false)), 0x\(hexPadded(target, width: 8))"
        }

        // MOVZ / MOVK Rd, #imm16{, lsl #shift}
        let movOp = word & 0x7F80_0000
        if movOp == 0x5280_0000 || movOp == 0x7280_0000 {
            let sf = (word >> 31) & 1
            let hw = (word >> 21) & 0x3
            let imm16 = (word >> 5) & 0xFFFF
            let rd = word & 0x1F
            let mnemonic = movOp == 0x5280_0000 ? "movz" : "movk"
            let shiftSuffix = hw > 0 ? ", lsl #\(hw * 16)" : ""
            return "\(mnemonic) \(registerName(sf: sf, reg: rd, useSP: false)), #0x\(String(imm16, radix: 16))\(shiftSuffix)"
        }

        // ADRP Xd, page
        if (word & 0x9F00_0000) == 0x9000_0000 {
            let immlo = (word >> 29) & 0x3
            let immhi = (word >> 5) & 0x7FFFF
            let imm21 = (immhi << 2) | immlo
            let pageDelta = signExtend(imm21, bits: 21) &* 4_096
            let pageBase = address & ~UInt64(0xFFF)
            let target = UInt64(bitPattern: Int64(bitPattern: pageBase) &+ pageDelta)
            let rd = word & 0x1F
            return "adrp \(registerName(sf: 1, reg: rd, useSP: false)), 0x\(hexPadded(target, width: 8))"
        }

        // ADD / SUB (immediate)
        if (word & 0x1F80_0000) == 0x1100_0000 {
            return decodeAddSubImmediate(word)
        }

        // ADD / SUB (shifted register)
        if (word & 0x1F20_0000) == 0x0B00_0000, ((word >> 22) & 0x3) != 3 {
            return decodeAddSubRegister(word)
        }

        // STP / LDP (32-bit / 64-bit)
        if let pairText = decodeLoadStorePair(word) {
            return pairText
        }

        // LDR / STR (unsigned immediate 32-bit / 64-bit)
        if let loadStoreText = decodeLoadStoreUnsignedImmediate(word) {
            return loadStoreText
        }

        return ".word 0x\(hexPadded(UInt64(word), width: 8))"
    }

    /// Produces formatted ARM64 instruction summary lines over `bytes` starting at `baseOffset`.
    /// Safely reads 4-byte little-endian words without assuming `bytes.startIndex == 0`.
    public static func summarize(bytes: Data, baseOffset: UInt64) -> [String] {
        guard bytes.count >= 4 else { return [] }
        var lines: [String] = []
        lines.reserveCapacity(bytes.count / 4)

        var offset = 0
        while offset + 4 <= bytes.count {
            guard let word = bytes.rivetReadUInt32(at: offset, bigEndian: false) else {
                break
            }
            let (addr, overflow) = baseOffset.addingReportingOverflow(UInt64(offset))
            let effectiveAddr = overflow ? baseOffset : addr
            let decoded = decodeInstruction(word, address: effectiveAddr)
            lines.append("0x\(hexPadded(effectiveAddr, width: 8)): \(hexPadded(UInt64(word), width: 8))  \(decoded)")
            offset += 4
        }
        return lines
    }

    // MARK: - Private Instruction Decoders

    private static func decodeAddSubImmediate(_ word: UInt32) -> String {
        let sf = (word >> 31) & 1
        let isSub = ((word >> 30) & 1) == 1
        let setsFlags = ((word >> 29) & 1) == 1
        let shift12 = ((word >> 22) & 1) == 1
        let imm12 = (word >> 10) & 0xFFF
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let mnemonic = isSub ? (setsFlags ? "subs" : "sub") : (setsFlags ? "adds" : "add")
        let rdName = registerName(sf: sf, reg: rd, useSP: !setsFlags)
        let rnName = registerName(sf: sf, reg: rn, useSP: true)
        let shiftSuffix = shift12 ? ", lsl #12" : ""
        return "\(mnemonic) \(rdName), \(rnName), #0x\(String(imm12, radix: 16))\(shiftSuffix)"
    }

    private static func decodeAddSubRegister(_ word: UInt32) -> String {
        let sf = (word >> 31) & 1
        let isSub = ((word >> 30) & 1) == 1
        let setsFlags = ((word >> 29) & 1) == 1
        let rm = (word >> 16) & 0x1F
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let mnemonic = isSub ? (setsFlags ? "subs" : "sub") : (setsFlags ? "adds" : "add")
        let rdName = registerName(sf: sf, reg: rd, useSP: false)
        let rnName = registerName(sf: sf, reg: rn, useSP: false)
        let rmName = registerName(sf: sf, reg: rm, useSP: false)
        return "\(mnemonic) \(rdName), \(rnName), \(rmName)"
    }

    private static func decodeLoadStorePair(_ word: UInt32) -> String? {
        guard (word & 0x3E00_0000) == 0x2800_0000 else { return nil }
        let opc = (word >> 30) & 0x3
        guard opc == 0b00 || opc == 0b10 else { return nil }
        let mode = (word >> 23) & 0x3
        guard mode >= 1 && mode <= 3 else { return nil }

        let sf: UInt32 = opc == 0b10 ? 1 : 0
        let scale: Int64 = sf == 1 ? 8 : 4
        let isLoad = ((word >> 22) & 1) == 1
        let imm = signExtend((word >> 15) & 0x7F, bits: 7) &* scale
        let rt2 = (word >> 10) & 0x1F
        let rn = (word >> 5) & 0x1F
        let rt = word & 0x1F

        let mnemonic = isLoad ? "ldp" : "stp"
        let rtName = registerName(sf: sf, reg: rt, useSP: false)
        let rt2Name = registerName(sf: sf, reg: rt2, useSP: false)
        let rnName = registerName(sf: 1, reg: rn, useSP: true)

        switch mode {
        case 1:
            return "\(mnemonic) \(rtName), \(rt2Name), [\(rnName)], #\(imm)"
        case 3:
            return "\(mnemonic) \(rtName), \(rt2Name), [\(rnName), #\(imm)]!"
        default:
            if imm == 0 {
                return "\(mnemonic) \(rtName), \(rt2Name), [\(rnName)]"
            }
            return "\(mnemonic) \(rtName), \(rt2Name), [\(rnName), #\(imm)]"
        }
    }

    private static func decodeLoadStoreUnsignedImmediate(_ word: UInt32) -> String? {
        guard (word & 0x3B00_0000) == 0x3900_0000 else { return nil }
        let size = (word >> 30) & 0x3
        let opc = (word >> 22) & 0x3
        guard (size == 0b10 || size == 0b11) && (opc == 0b00 || opc == 0b01) else {
            return nil
        }

        let sf: UInt32 = size == 0b11 ? 1 : 0
        let scale: UInt32 = sf == 1 ? 8 : 4
        let imm = ((word >> 10) & 0xFFF) &* scale
        let rn = (word >> 5) & 0x1F
        let rt = word & 0x1F
        let mnemonic = opc == 0b01 ? "ldr" : "str"
        let rtName = registerName(sf: sf, reg: rt, useSP: false)
        let rnName = registerName(sf: 1, reg: rn, useSP: true)

        if imm == 0 {
            return "\(mnemonic) \(rtName), [\(rnName)]"
        }
        return "\(mnemonic) \(rtName), [\(rnName), #0x\(String(imm, radix: 16))]"
    }

    private static func registerName(sf: UInt32, reg: UInt32, useSP: Bool) -> String {
        if reg == 31 {
            if useSP {
                return sf == 1 ? "sp" : "wsp"
            }
            return sf == 1 ? "xzr" : "wzr"
        }
        return sf == 1 ? "x\(reg)" : "w\(reg)"
    }

    private static func signExtend(_ value: UInt32, bits: Int) -> Int64 {
        let shift = 64 - bits
        return Int64(bitPattern: UInt64(value) << shift) >> shift
    }

    private static func hexPadded(_ value: UInt64, width: Int) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}
