import Foundation

/// ARM64 data-processing instruction decoders: move wide, add/sub/cmp, logical (shifted & immediate),
/// conditional select (`csel`/`cset`), and multiply/divide (`mul`/`udiv`/`sdiv`).
enum ARM64DataProcessingDecoders {
    static func decode(_ word: UInt32) -> ARM64DecodedParts? {
        // MOVN / MOVZ / MOVK
        let movOp = word & 0x7F80_0000
        if movOp == 0x1280_0000 || movOp == 0x5280_0000 || movOp == 0x7280_0000 {
            let sf = (word >> 31) & 1
            let hw = (word >> 21) & 0x3
            if sf == 0 && hw >= 2 { return nil }
            let imm16 = (word >> 5) & 0xFFFF
            let rd = word & 0x1F
            let mnemonic: String
            switch movOp {
            case 0x1280_0000: mnemonic = "movn"
            case 0x5280_0000: mnemonic = "movz"
            default: mnemonic = "movk"
            }
            let shiftSuffix = hw > 0 ? ", lsl #\(hw * 16)" : ""
            let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)
            return ARM64DecodedParts(mnemonic, "\(rdName), #0x\(String(imm16, radix: 16))\(shiftSuffix)")
        }

        // ADD / SUB / ADDS / SUBS / CMP / CMN / MOV (immediate)
        if (word & 0x1F80_0000) == 0x1100_0000 {
            return decodeAddSubImmediate(word)
        }

        // ADD / SUB / ADDS / SUBS / CMP / CMN (shifted register)
        if (word & 0x1F20_0000) == 0x0B00_0000, ((word >> 22) & 0x3) != 3 {
            return decodeAddSubRegister(word)
        }

        // Logical (shifted register): AND / ORR / EOR / ANDS / TST / MOV / BIC / ORN / MVN / EON
        if (word & 0x1F00_0000) == 0x0A00_0000 {
            return decodeLogicalShiftedRegister(word)
        }

        // Logical (immediate): AND / ORR / EOR / ANDS / TST / MOV
        if (word & 0x1F80_0000) == 0x1200_0000 {
            return decodeLogicalImmediate(word)
        }

        // Conditional Select: CSEL / CSINC / CSET / CSINV / CSETM / CSNEG
        if (word & 0x3FE0_0800) == 0x1A80_0000 {
            return decodeConditionalSelect(word)
        }

        // Multiply: MUL / MADD / MNEG / MSUB
        if (word & 0x7FE0_0000) == 0x1B00_0000 {
            let sf = (word >> 31) & 1
            let o0 = (word >> 15) & 1
            let rm = (word >> 16) & 0x1F
            let ra = (word >> 10) & 0x1F
            let rn = (word >> 5) & 0x1F
            let rd = word & 0x1F
            let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)
            let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
            let rmName = ARM64InstructionTables.registerName(sf: sf, reg: rm, useSP: false)
            if ra == 31 {
                return ARM64DecodedParts(o0 == 0 ? "mul" : "mneg", "\(rdName), \(rnName), \(rmName)")
            }
            let raName = ARM64InstructionTables.registerName(sf: sf, reg: ra, useSP: false)
            return ARM64DecodedParts(o0 == 0 ? "madd" : "msub", "\(rdName), \(rnName), \(rmName), \(raName)")
        }

        // Divide: UDIV / SDIV
        if (word & 0x7FE0_F800) == 0x1AC0_0800 {
            let sf = (word >> 31) & 1
            let isSigned = ((word >> 10) & 1) == 1
            let rm = (word >> 16) & 0x1F
            let rn = (word >> 5) & 0x1F
            let rd = word & 0x1F
            let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)
            let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
            let rmName = ARM64InstructionTables.registerName(sf: sf, reg: rm, useSP: false)
            return ARM64DecodedParts(isSigned ? "sdiv" : "udiv", "\(rdName), \(rnName), \(rmName)")
        }

        return nil
    }

    // MARK: - Private Helpers

    private static func decodeAddSubImmediate(_ word: UInt32) -> ARM64DecodedParts {
        let sf = (word >> 31) & 1
        let isSub = ((word >> 30) & 1) == 1
        let setsFlags = ((word >> 29) & 1) == 1
        let shift12 = ((word >> 22) & 1) == 1
        let imm12 = (word >> 10) & 0xFFF
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let shiftSuffix = shift12 ? ", lsl #12" : ""
        let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: true)

        if setsFlags && rd == 31 {
            return ARM64DecodedParts(isSub ? "cmp" : "cmn", "\(rnName), #0x\(String(imm12, radix: 16))\(shiftSuffix)")
        }
        let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: !setsFlags)
        if !isSub && !setsFlags && imm12 == 0 && !shift12 && (rd == 31 || rn == 31) {
            return ARM64DecodedParts("mov", "\(rdName), \(rnName)")
        }
        let mnemonic = isSub ? (setsFlags ? "subs" : "sub") : (setsFlags ? "adds" : "add")
        return ARM64DecodedParts(mnemonic, "\(rdName), \(rnName), #0x\(String(imm12, radix: 16))\(shiftSuffix)")
    }

    private static func decodeAddSubRegister(_ word: UInt32) -> ARM64DecodedParts? {
        let sf = (word >> 31) & 1
        let isSub = ((word >> 30) & 1) == 1
        let setsFlags = ((word >> 29) & 1) == 1
        let shiftType = Int((word >> 22) & 0x3)
        let rm = (word >> 16) & 0x1F
        let imm6 = (word >> 10) & 0x3F
        if sf == 0 && imm6 >= 32 { return nil }
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
        let rmName = ARM64InstructionTables.registerName(sf: sf, reg: rm, useSP: false)
        let shiftSuffix = imm6 > 0 ? ", \(ARM64InstructionTables.shiftNames[shiftType]) #\(imm6)" : ""

        if setsFlags && rd == 31 {
            return ARM64DecodedParts(isSub ? "cmp" : "cmn", "\(rnName), \(rmName)\(shiftSuffix)")
        }
        let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)
        let mnemonic = isSub ? (setsFlags ? "subs" : "sub") : (setsFlags ? "adds" : "add")
        return ARM64DecodedParts(mnemonic, "\(rdName), \(rnName), \(rmName)\(shiftSuffix)")
    }

    private static func decodeLogicalShiftedRegister(_ word: UInt32) -> ARM64DecodedParts? {
        let sf = (word >> 31) & 1
        let opc = (word >> 29) & 0x3
        let shiftType = Int((word >> 22) & 0x3)
        let invert = ((word >> 21) & 1) == 1
        let rm = (word >> 16) & 0x1F
        let imm6 = (word >> 10) & 0x3F
        if sf == 0 && imm6 >= 32 { return nil }
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F

        let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)
        let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
        let rmName = ARM64InstructionTables.registerName(sf: sf, reg: rm, useSP: false)
        let shiftSuffix = imm6 > 0 ? ", \(ARM64InstructionTables.shiftNames[shiftType]) #\(imm6)" : ""

        if opc == 0b01 && !invert && rn == 31 && shiftType == 0 && imm6 == 0 {
            return ARM64DecodedParts("mov", "\(rdName), \(rmName)")
        }
        if opc == 0b01 && invert && rn == 31 {
            return ARM64DecodedParts("mvn", "\(rdName), \(rmName)\(shiftSuffix)")
        }
        if opc == 0b11 && !invert && rd == 31 {
            return ARM64DecodedParts("tst", "\(rnName), \(rmName)\(shiftSuffix)")
        }

        let mnemonic: String
        switch (opc, invert) {
        case (0b00, false): mnemonic = "and"
        case (0b00, true): mnemonic = "bic"
        case (0b01, false): mnemonic = "orr"
        case (0b01, true): mnemonic = "orn"
        case (0b10, false): mnemonic = "eor"
        case (0b10, true): mnemonic = "eon"
        case (0b11, false): mnemonic = "ands"
        default: mnemonic = "bics"
        }
        return ARM64DecodedParts(mnemonic, "\(rdName), \(rnName), \(rmName)\(shiftSuffix)")
    }

    private static func decodeLogicalImmediate(_ word: UInt32) -> ARM64DecodedParts? {
        let sf = (word >> 31) & 1
        let opc = (word >> 29) & 0x3
        let nBit = (word >> 22) & 1
        let immr = (word >> 16) & 0x3F
        let imms = (word >> 10) & 0x3F
        guard let imm = decodeBitmaskImmediate(sf: sf, nBit: nBit, immr: immr, imms: imms) else {
            return nil
        }
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
        let immHex = "#0x\(String(imm, radix: 16))"

        if opc == 0b11 && rd == 31 {
            return ARM64DecodedParts("tst", "\(rnName), \(immHex)")
        }
        let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: opc != 0b11)
        if opc == 0b01 && rn == 31 {
            return ARM64DecodedParts("mov", "\(rdName), \(immHex)")
        }
        let mnemonic: String
        switch opc {
        case 0b00: mnemonic = "and"
        case 0b01: mnemonic = "orr"
        case 0b10: mnemonic = "eor"
        default: mnemonic = "ands"
        }
        return ARM64DecodedParts(mnemonic, "\(rdName), \(rnName), \(immHex)")
    }

    private static func decodeConditionalSelect(_ word: UInt32) -> ARM64DecodedParts {
        let sf = (word >> 31) & 1
        let op = (word >> 30) & 1
        let rm = (word >> 16) & 0x1F
        let cond = (word >> 12) & 0xF
        let op2 = (word >> 10) & 1
        let rn = (word >> 5) & 0x1F
        let rd = word & 0x1F
        let rdName = ARM64InstructionTables.registerName(sf: sf, reg: rd, useSP: false)

        if rn == 31 && rm == 31 && (cond & 0xE) != 0xE {
            let inverted = ARM64InstructionTables.conditionName(cond ^ 1)
            if op == 0 && op2 == 1 {
                return ARM64DecodedParts("cset", "\(rdName), \(inverted)")
            }
            if op == 1 && op2 == 0 {
                return ARM64DecodedParts("csetm", "\(rdName), \(inverted)")
            }
        }

        let rnName = ARM64InstructionTables.registerName(sf: sf, reg: rn, useSP: false)
        let rmName = ARM64InstructionTables.registerName(sf: sf, reg: rm, useSP: false)
        let mnemonic: String
        switch (op, op2) {
        case (0, 0): mnemonic = "csel"
        case (0, 1): mnemonic = "csinc"
        case (1, 0): mnemonic = "csinv"
        default: mnemonic = "csneg"
        }
        return ARM64DecodedParts(
            mnemonic,
            "\(rdName), \(rnName), \(rmName), \(ARM64InstructionTables.conditionName(cond))"
        )
    }

    private static func decodeBitmaskImmediate(sf: UInt32, nBit: UInt32, immr: UInt32, imms: UInt32) -> UInt64? {
        if sf == 0 && nBit == 1 { return nil }
        let combined = (nBit << 6) | (~imms & 0x3F)
        guard combined > 0 else { return nil }
        let len = 31 - combined.leadingZeroBitCount
        guard len >= 1 else { return nil }
        let levels = UInt32((1 << len) - 1)
        let s = imms & levels
        let r = immr & levels
        guard s != levels else { return nil }

        let esize = 1 << len
        let mask: UInt64 = esize == 64 ? UInt64.max : ((UInt64(1) << esize) - 1)
        let welem: UInt64 = (s + 1 == 64) ? UInt64.max : ((UInt64(1) << (s + 1)) - 1)
        let rot = Int(r) % esize
        let rotated: UInt64 = rot == 0 ? welem : (((welem >> rot) | (welem << (esize - rot))) & mask)

        var result: UInt64 = 0
        let totalBits = sf == 1 ? 64 : 32
        var shift = 0
        while shift < totalBits {
            result |= rotated << shift
            shift += esize
        }
        return result
    }
}
