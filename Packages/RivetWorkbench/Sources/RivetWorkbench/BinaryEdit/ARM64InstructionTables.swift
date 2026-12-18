import Foundation

/// Structured representation of a decoded ARM64/arm64e instruction with true VM address,
/// file offset, optional branch/PC-relative target VM address, and symbolic annotations.
public struct ARM64InstructionLine: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let vmAddress: UInt64
    public let fileOffset: UInt64
    public let rawWord: UInt32
    public let mnemonic: String
    public let operands: String
    public let branchTargetVM: UInt64?
    public let resolvedSymbol: String?
    public let resolvedComment: String?

    public init(
        id: String? = nil,
        vmAddress: UInt64,
        fileOffset: UInt64,
        rawWord: UInt32,
        mnemonic: String,
        operands: String,
        branchTargetVM: UInt64? = nil,
        resolvedSymbol: String? = nil,
        resolvedComment: String? = nil
    ) {
        self.id = id ?? "0x\(ARM64InstructionTables.hexPadded(vmAddress, width: 8))-\(fileOffset)"
        self.vmAddress = vmAddress
        self.fileOffset = fileOffset
        self.rawWord = rawWord
        self.mnemonic = mnemonic
        self.operands = operands
        self.branchTargetVM = branchTargetVM
        self.resolvedSymbol = resolvedSymbol
        self.resolvedComment = resolvedComment
    }

    /// Plain assembly text without leading address or trailing annotation comment.
    public var instructionText: String {
        operands.isEmpty ? mnemonic : "\(mnemonic) \(operands)"
    }

    /// Formatted disassembly line matching `ARM64DecoderSummary.summarize` layout,
    /// appending `; <comment>` when symbolic or string resolution succeeded.
    public var formattedLine: String {
        let addrHex = ARM64InstructionTables.hexPadded(vmAddress, width: 8)
        let wordHex = ARM64InstructionTables.hexPadded(UInt64(rawWord), width: 8)
        let commentSuffix: String
        if let comment = resolvedComment, !comment.isEmpty {
            let trimmed = comment.hasPrefix(";") ? comment : "; \(comment)"
            commentSuffix = " \(trimmed)"
        } else {
            commentSuffix = ""
        }
        return "0x\(addrHex): \(wordHex)  \(instructionText)\(commentSuffix)"
    }
}

/// Internal decoding result pairing mnemonic, operands, and optional target VM address.
struct ARM64DecodedParts: Sendable {
    let mnemonic: String
    let operands: String
    let branchTargetVM: UInt64?

    init(_ mnemonic: String, _ operands: String = "", branchTargetVM: UInt64? = nil) {
        self.mnemonic = mnemonic
        self.operands = operands
        self.branchTargetVM = branchTargetVM
    }

    var text: String {
        operands.isEmpty ? mnemonic : "\(mnemonic) \(operands)"
    }
}

/// Lookup tables and branch, PAC, PC-relative, and load/store decoders for Apple Silicon ARM64/arm64e.
enum ARM64InstructionTables {
    static let conditionCodes: [String] = [
        "eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc",
        "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"
    ]

    static let shiftNames: [String] = ["lsl", "lsr", "asr", "ror"]

    static func conditionName(_ code: UInt32) -> String {
        conditionCodes[Int(code & 0xF)]
    }

    static func registerName(sf: UInt32, reg: UInt32, useSP: Bool) -> String {
        if reg == 31 {
            if useSP {
                return sf == 1 ? "sp" : "wsp"
            }
            return sf == 1 ? "xzr" : "wzr"
        }
        return sf == 1 ? "x\(reg)" : "w\(reg)"
    }

    static func signExtend(_ value: UInt32, bits: Int) -> Int64 {
        let shift = 64 - bits
        return Int64(bitPattern: UInt64(value) << shift) >> shift
    }

    static func hexPadded(_ value: UInt64, width: Int) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }

    // MARK: - System, PAC & Register Branches

    static func decodeSystemOrBranchRegister(_ word: UInt32) -> ARM64DecodedParts? {
        switch word {
        case 0xD503_201F: return ARM64DecodedParts("nop")
        case 0xD503_233F: return ARM64DecodedParts("paciasp")
        case 0xD503_237F: return ARM64DecodedParts("pacibsp")
        case 0xD503_23BF: return ARM64DecodedParts("autiasp")
        case 0xD503_23FF: return ARM64DecodedParts("autibsp")
        case 0xD503_241F: return ARM64DecodedParts("bti")
        case 0xD503_245F: return ARM64DecodedParts("bti", "c")
        case 0xD503_249F: return ARM64DecodedParts("bti", "j")
        case 0xD503_24DF: return ARM64DecodedParts("bti", "jc")
        case 0xD65F_0BFF: return ARM64DecodedParts("retaa")
        case 0xD65F_0FFF: return ARM64DecodedParts("retab")
        default: break
        }

        // BRK #imm16 / SVC #imm16
        if (word & 0xFFE0_001F) == 0xD420_0000 {
            let imm16 = (word >> 5) & 0xFFFF
            return ARM64DecodedParts("brk", "#0x\(String(imm16, radix: 16))")
        }
        if (word & 0xFFE0_001F) == 0xD400_0001 {
            let imm16 = (word >> 5) & 0xFFFF
            return ARM64DecodedParts("svc", "#0x\(String(imm16, radix: 16))")
        }

        let rn = (word >> 5) & 0x1F
        let rm = word & 0x1F
        let rn64 = registerName(sf: 1, reg: rn, useSP: false)

        if (word & 0xFFFF_FC1F) == 0xD65F_0000 {
            return rn == 30 ? ARM64DecodedParts("ret") : ARM64DecodedParts("ret", rn64)
        }
        if (word & 0xFFFF_FC1F) == 0xD61F_0000 { return ARM64DecodedParts("br", rn64) }
        if (word & 0xFFFF_FC1F) == 0xD63F_0000 { return ARM64DecodedParts("blr", rn64) }

        // Zero-modifier authenticated branches (BRAAZ / BRABZ / BLRAAZ / BLRABZ)
        if (word & 0xFFFF_FC1F) == 0xD61F_081F { return ARM64DecodedParts("braaz", rn64) }
        if (word & 0xFFFF_FC1F) == 0xD61F_0C1F { return ARM64DecodedParts("brabz", rn64) }
        if (word & 0xFFFF_FC1F) == 0xD63F_081F { return ARM64DecodedParts("blraaz", rn64) }
        if (word & 0xFFFF_FC1F) == 0xD63F_0C1F { return ARM64DecodedParts("blrabz", rn64) }

        // Authenticated branches with modifier register (BRAA / BRAB / BLRAA / BLRAB)
        let rm64 = registerName(sf: 1, reg: rm, useSP: true)
        if (word & 0xFFFF_FC00) == 0xD71F_0800 { return ARM64DecodedParts("braa", "\(rn64), \(rm64)") }
        if (word & 0xFFFF_FC00) == 0xD71F_0C00 { return ARM64DecodedParts("brab", "\(rn64), \(rm64)") }
        if (word & 0xFFFF_FC00) == 0xD73F_0800 { return ARM64DecodedParts("blraa", "\(rn64), \(rm64)") }
        if (word & 0xFFFF_FC00) == 0xD73F_0C00 { return ARM64DecodedParts("blrab", "\(rn64), \(rm64)") }

        return nil
    }

    // MARK: - PC-Relative Branches & Addressing

    static func decodePCRelative(_ word: UInt32, address: UInt64) -> ARM64DecodedParts? {
        // B / BL target
        let branchOp = word & 0xFC00_0000
        if branchOp == 0x1400_0000 || branchOp == 0x9400_0000 {
            let mnemonic = branchOp == 0x9400_0000 ? "bl" : "b"
            let delta = signExtend(word & 0x03FF_FFFF, bits: 26) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            return ARM64DecodedParts(mnemonic, "0x\(hexPadded(target, width: 8))", branchTargetVM: target)
        }

        // B.cond target
        if (word & 0xFF00_0010) == 0x5400_0000 {
            let cond = conditionName(word & 0xF)
            let delta = signExtend((word >> 5) & 0x7FFFF, bits: 19) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            return ARM64DecodedParts("b.\(cond)", "0x\(hexPadded(target, width: 8))", branchTargetVM: target)
        }

        // CBZ / CBNZ Rt, target
        if (word & 0x7E00_0000) == 0x3400_0000 {
            let sf = (word >> 31) & 1
            let isNonZero = ((word >> 24) & 1) == 1
            let rt = word & 0x1F
            let delta = signExtend((word >> 5) & 0x7FFFF, bits: 19) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            let mnemonic = isNonZero ? "cbnz" : "cbz"
            let rtName = registerName(sf: sf, reg: rt, useSP: false)
            return ARM64DecodedParts(mnemonic, "\(rtName), 0x\(hexPadded(target, width: 8))", branchTargetVM: target)
        }

        // TBZ / TBNZ Rt, #bit, target
        if (word & 0x7E00_0000) == 0x3600_0000 {
            let b5 = (word >> 31) & 1
            let isNonZero = ((word >> 24) & 1) == 1
            let b40 = (word >> 19) & 0x1F
            let bitPos = (b5 << 5) | b40
            let rt = word & 0x1F
            let delta = signExtend((word >> 5) & 0x3FFF, bits: 14) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            let mnemonic = isNonZero ? "tbnz" : "tbz"
            let rtName = registerName(sf: b5, reg: rt, useSP: false)
            return ARM64DecodedParts(
                mnemonic,
                "\(rtName), #\(bitPos), 0x\(hexPadded(target, width: 8))",
                branchTargetVM: target
            )
        }

        // ADR / ADRP Xd, target
        let adrMask = word & 0x9F00_0000
        if adrMask == 0x1000_0000 || adrMask == 0x9000_0000 {
            let isPage = adrMask == 0x9000_0000
            let immlo = (word >> 29) & 0x3
            let immhi = (word >> 5) & 0x7FFFF
            let imm21 = (immhi << 2) | immlo
            let rd = word & 0x1F
            let rdName = registerName(sf: 1, reg: rd, useSP: false)
            if isPage {
                let pageDelta = signExtend(imm21, bits: 21) &* 4_096
                let pageBase = address & ~UInt64(0xFFF)
                let target = UInt64(bitPattern: Int64(bitPattern: pageBase) &+ pageDelta)
                return ARM64DecodedParts("adrp", "\(rdName), 0x\(hexPadded(target, width: 8))", branchTargetVM: target)
            }
            let delta = signExtend(imm21, bits: 21)
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            return ARM64DecodedParts("adr", "\(rdName), 0x\(hexPadded(target, width: 8))", branchTargetVM: target)
        }

        // Literal LDR (PC-relative 32-bit, 64-bit, signed 32->64)
        if (word & 0x3F00_0000) == 0x1800_0000 {
            let opc = (word >> 30) & 0x3
            guard opc <= 2 else { return nil }
            let rt = word & 0x1F
            let delta = signExtend((word >> 5) & 0x7FFFF, bits: 19) &* 4
            let target = UInt64(bitPattern: Int64(bitPattern: address) &+ delta)
            let mnemonic = opc == 2 ? "ldrsw" : "ldr"
            let sf: UInt32 = opc == 0 ? 0 : 1
            let rtName = registerName(sf: sf, reg: rt, useSP: false)
            return ARM64DecodedParts(mnemonic, "\(rtName), 0x\(hexPadded(target, width: 8))", branchTargetVM: target)
        }

        return nil
    }

    // MARK: - Load / Store Decoders

    static func decodeLoadStorePair(_ word: UInt32) -> ARM64DecodedParts? {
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

        let addrPart: String
        switch mode {
        case 1: addrPart = "[\(rnName)], #\(imm)"
        case 3: addrPart = "[\(rnName), #\(imm)]!"
        default: addrPart = imm == 0 ? "[\(rnName)]" : "[\(rnName), #\(imm)]"
        }
        return ARM64DecodedParts(mnemonic, "\(rtName), \(rt2Name), \(addrPart)")
    }

    static func decodeLoadStoreUnsignedImmediate(_ word: UInt32) -> ARM64DecodedParts? {
        guard (word & 0x3F00_0000) == 0x3900_0000 else { return nil }
        let size = (word >> 30) & 0x3
        let opc = (word >> 22) & 0x3
        let mnemonic: String
        let rtSF: UInt32
        let scale: UInt32

        switch (size, opc) {
        case (0b00, 0b00): (mnemonic, rtSF, scale) = ("strb", 0, 1)
        case (0b00, 0b01): (mnemonic, rtSF, scale) = ("ldrb", 0, 1)
        case (0b00, 0b10): (mnemonic, rtSF, scale) = ("ldrsb", 1, 1)
        case (0b00, 0b11): (mnemonic, rtSF, scale) = ("ldrsb", 0, 1)
        case (0b01, 0b00): (mnemonic, rtSF, scale) = ("strh", 0, 2)
        case (0b01, 0b01): (mnemonic, rtSF, scale) = ("ldrh", 0, 2)
        case (0b01, 0b10): (mnemonic, rtSF, scale) = ("ldrsh", 1, 2)
        case (0b01, 0b11): (mnemonic, rtSF, scale) = ("ldrsh", 0, 2)
        case (0b10, 0b00): (mnemonic, rtSF, scale) = ("str", 0, 4)
        case (0b10, 0b01): (mnemonic, rtSF, scale) = ("ldr", 0, 4)
        case (0b10, 0b10): (mnemonic, rtSF, scale) = ("ldrsw", 1, 4)
        case (0b11, 0b00): (mnemonic, rtSF, scale) = ("str", 1, 8)
        case (0b11, 0b01): (mnemonic, rtSF, scale) = ("ldr", 1, 8)
        default: return nil
        }

        let imm = ((word >> 10) & 0xFFF) &* scale
        let rn = (word >> 5) & 0x1F
        let rt = word & 0x1F
        let rtName = registerName(sf: rtSF, reg: rt, useSP: false)
        let rnName = registerName(sf: 1, reg: rn, useSP: true)
        let offsetPart = imm == 0 ? "[\(rnName)]" : "[\(rnName), #0x\(String(imm, radix: 16))]"
        return ARM64DecodedParts(mnemonic, "\(rtName), \(offsetPart)")
    }
}
