import Foundation

/// Resolves symbolic targets and sliding `ADRP + ADD / LDR` register pairs across a disassembled
/// ARM64/arm64e instruction stream, attaching `; _symbol` and `; "string"` annotations.
public enum ARM64SymbolicAnnotator {
    private static let maxAnnotatedStringChars = 96

    /// Annotates `instructions` against VM-address-keyed `symbols` and `strings` tables.
    /// Tracks sliding `ADRP` page-base values per register so `ADRP Xd, page` followed by
    /// `ADD Xd, Xd, #imm` or `LDR Xt, [Xd, #imm]` resolves its exact target VM address.
    public static func annotate(
        _ instructions: [ARM64InstructionLine],
        symbols: [UInt64: String],
        strings: [UInt64: String]
    ) -> [ARM64InstructionLine] {
        guard !instructions.isEmpty else { return [] }
        var adrpPages: [UInt32: UInt64] = [:]
        var result: [ARM64InstructionLine] = []
        result.reserveCapacity(instructions.count)

        for line in instructions {
            let word = line.rawWord
            var resolvedSymbol = line.resolvedSymbol
            var resolvedComment = line.resolvedComment
            var effectiveTargetVM = line.branchTargetVM

            // 1. Track ADRP Xd, pageVM
            if (word & 0x9F00_0000) == 0x9000_0000 {
                let rd = word & 0x1F
                if rd < 31, let pageVM = line.branchTargetVM {
                    adrpPages[rd] = pageVM
                }
                if let pageVM = line.branchTargetVM {
                    applyResolution(
                        targetVM: pageVM,
                        symbols: symbols,
                        strings: strings,
                        symbol: &resolvedSymbol,
                        comment: &resolvedComment
                    )
                }
            }
            // 2. Pair ADRP Xn + ADD (immediate) Xd, Xn, #imm12{, lsl #12}
            else if (word & 0xFF80_0000) == 0x9100_0000 {
                let shift12 = ((word >> 22) & 1) == 1
                let imm12 = UInt64((word >> 10) & 0xFFF)
                let addend = shift12 ? (imm12 << 12) : imm12
                let rn = (word >> 5) & 0x1F
                let rd = word & 0x1F

                if rn < 31, let pageVM = adrpPages[rn] {
                    let (targetVM, overflow) = pageVM.addingReportingOverflow(addend)
                    if !overflow {
                        effectiveTargetVM = targetVM
                        applyResolution(
                            targetVM: targetVM,
                            symbols: symbols,
                            strings: strings,
                            symbol: &resolvedSymbol,
                            comment: &resolvedComment
                        )
                    }
                }
                if rd < 31 {
                    adrpPages.removeValue(forKey: rd)
                }
            }
            // 3. Pair ADRP Xn + unsigned-offset LDR/LDRB/LDRH/LDRSW Rt, [Xn, #imm]
            else if let loadInfo = parseUnsignedOffsetLoad(word) {
                if loadInfo.rn < 31, let pageVM = adrpPages[loadInfo.rn] {
                    let (targetVM, overflow) = pageVM.addingReportingOverflow(loadInfo.byteOffset)
                    if !overflow {
                        effectiveTargetVM = targetVM
                        applyResolution(
                            targetVM: targetVM,
                            symbols: symbols,
                            strings: strings,
                            symbol: &resolvedSymbol,
                            comment: &resolvedComment
                        )
                    }
                }
                if loadInfo.rt < 31 {
                    adrpPages.removeValue(forKey: loadInfo.rt)
                }
            }
            // 4. Direct branch / ADR / literal LDR targets
            else {
                if let targetVM = line.branchTargetVM {
                    applyResolution(
                        targetVM: targetVM,
                        symbols: symbols,
                        strings: strings,
                        symbol: &resolvedSymbol,
                        comment: &resolvedComment
                    )
                }
                invalidateClobberedRegisters(word: word, mnemonic: line.mnemonic, adrpPages: &adrpPages)
            }

            result.append(
                ARM64InstructionLine(
                    id: line.id,
                    vmAddress: line.vmAddress,
                    fileOffset: line.fileOffset,
                    rawWord: line.rawWord,
                    mnemonic: line.mnemonic,
                    operands: line.operands,
                    branchTargetVM: effectiveTargetVM,
                    resolvedSymbol: resolvedSymbol,
                    resolvedComment: resolvedComment
                )
            )
        }

        return result
    }

    /// Convenience helper that disassembles `bytes` at `baseVMAddress` and annotates in one pass.
    public static func disassembleAndAnnotate(
        bytes: Data,
        baseVMAddress: UInt64,
        baseFileOffset: UInt64 = 0,
        symbols: [UInt64: String],
        strings: [UInt64: String]
    ) -> [ARM64InstructionLine] {
        let decoded = ARM64DecoderSummary.disassemble(
            bytes: bytes,
            baseVMAddress: baseVMAddress,
            baseFileOffset: baseFileOffset
        )
        return annotate(decoded, symbols: symbols, strings: strings)
    }

    // MARK: - Private Helpers

    private static func applyResolution(
        targetVM: UInt64,
        symbols: [UInt64: String],
        strings: [UInt64: String],
        symbol: inout String?,
        comment: inout String?
    ) {
        let matchedString = strings[targetVM]
        let matchedSymbol = symbols[targetVM]
        if let matchedSymbol {
            symbol = matchedSymbol
        }
        if let matchedString {
            let escaped = sanitizeDisplayString(matchedString)
            if let matchedSymbol {
                comment = "; \"\(escaped)\" (\(matchedSymbol))"
            } else {
                comment = "; \"\(escaped)\""
            }
        } else if let matchedSymbol {
            comment = "; \(matchedSymbol)"
        }
    }

    private static func parseUnsignedOffsetLoad(_ word: UInt32) -> (rt: UInt32, rn: UInt32, byteOffset: UInt64)? {
        guard (word & 0x3F00_0000) == 0x3900_0000 else { return nil }
        let size = (word >> 30) & 0x3
        let opc = (word >> 22) & 0x3
        guard opc != 0 else { return nil } // exclude stores
        guard !(size == 0b11 && opc >= 0b10), !(size == 0b10 && opc == 0b11) else { return nil }
        let scale: UInt64 = UInt64(1) << UInt64(size)
        let imm12 = UInt64((word >> 10) & 0xFFF)
        let rn = (word >> 5) & 0x1F
        let rt = word & 0x1F
        return (rt: rt, rn: rn, byteOffset: imm12 &* scale)
    }

    private static func invalidateClobberedRegisters(
        word: UInt32,
        mnemonic: String,
        adrpPages: inout [UInt32: UInt64]
    ) {
        if mnemonic == "bl" || mnemonic == "blr" || mnemonic == "blraa" || mnemonic == "blrab"
            || mnemonic == "blraaz" || mnemonic == "blrabz" {
            // AAPCS64 caller-saved registers x0...x18 may be clobbered across function calls.
            for reg: UInt32 in 0...18 {
                adrpPages.removeValue(forKey: reg)
            }
            return
        }
        if mnemonic == "ldp" {
            let rt = word & 0x1F
            let rt2 = (word >> 10) & 0x1F
            if rt < 31 { adrpPages.removeValue(forKey: rt) }
            if rt2 < 31 { adrpPages.removeValue(forKey: rt2) }
            return
        }
        let rd = word & 0x1F
        let nonWriting: Set<String> = [
            "nop", "ret", "retaa", "retab", "pacibsp", "paciasp", "autibsp", "autiasp",
            "bti", "brk", "svc", "b", "br", "braa", "brab", "braaz", "brabz",
            "cbz", "cbnz", "tbz", "tbnz", "cmp", "cmn", "tst", "str", "strb", "strh", "stp"
        ]
        if !nonWriting.contains(mnemonic), !mnemonic.hasPrefix("b."), rd < 31 {
            adrpPages.removeValue(forKey: rd)
        }
    }

    private static func sanitizeDisplayString(_ raw: String) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(min(raw.count, maxAnnotatedStringChars))
        var count = 0
        for scalar in raw.unicodeScalars {
            if count >= maxAnnotatedStringChars {
                cleaned.append("...")
                break
            }
            switch scalar.value {
            case 0x0A: cleaned.append("\\n")
            case 0x0D: cleaned.append("\\r")
            case 0x09: cleaned.append("\\t")
            case 0x22: cleaned.append("\\\"")
            case 0x00..<0x20, 0x7F: cleaned.append(".")
            default: cleaned.unicodeScalars.append(scalar)
            }
            count += 1
        }
        return cleaned
    }
}
