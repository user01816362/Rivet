import CryptoKit
import Foundation

/// Builds compact, structurally valid 64-bit ARM64 Mach-O binaries for deterministic unit tests,
/// parser verification, comparison workflows, and Milestone 4 reversible binary patching.
public enum MachOFixtureBuilder {
    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let cpuTypeARM64: UInt32 = 0x0100_000C
    private static let cpuSubtypeARM64All: UInt32 = 0x0000_0000
    private static let mhHeaderFlags: UInt32 = 0x0020_0085 // NOUNDEFS | DYLDLINK | TWOLEVEL | PIE

    private static let lcSymtab: UInt32 = 0x0000_0002
    private static let lcLoadDylib: UInt32 = 0x0000_000C
    private static let lcUUID: UInt32 = 0x0000_001B
    private static let lcEncryptionInfo64: UInt32 = 0x0000_002C
    private static let lcBuildVersion: UInt32 = 0x0000_0032

    private static let platformIOS: UInt32 = 2
    private static let ios27Version: UInt32 = (27 << 16)
    private static let baseVMAddress: UInt64 = 0x0000_0001_0000_0000

    private struct SymbolSpec {
        let name: String
        let sectionIndex: UInt8
        let vmAddress: UInt64
    }

    /// Generates a deterministic 64-bit ARM64 Mach-O binary containing:
    /// - `mach_header_64` (`MH_MAGIC_64`, `CPU_TYPE_ARM64`)
    /// - `LC_SEGMENT_64` for `__TEXT` (`__text`, `__cstring`), `__DATA` (`__const`, `__data`), and `__LINKEDIT`
    /// - `LC_UUID`, `LC_BUILD_VERSION` (iOS 27.0), `LC_ENCRYPTION_INFO_64` (`cryptid = 0`)
    /// - `LC_LOAD_DYLIB` entries for each dylib in `linkedDylibs`
    /// - `LC_SYMTAB` with valid `nlist_64` entries and a NUL-terminated string table
    /// - Fixed-size `versionLabel` placed at the start of `__DATA,__const`.
    public static func buildTinyMachOBinary(
        versionLabel: String = "ATLAS_VER=48.0.0",
        extraPayloadBytes: Int = 0,
        extraSymbols: [String] = [],
        linkedDylibs: [String] = [
            "/usr/lib/libSystem.B.dylib",
            "/System/Library/Frameworks/Foundation.framework/Foundation"
        ],
        uuidBytes: [UInt8]? = nil,
        fileType: UInt32 = 0x0000_0002
    ) -> Data {
        let clampedExtraPayload = max(0, extraPayloadBytes)

        // 1. Build section contents.
        let baseFunctionSymbols = [
            "_main",
            "_$s9AtlasCore13VersionBannerV7summarySSvg",
            "_$s9AtlasCore12MetricEngineC7compute5inputS2d_tF",
            "-[AtlasViewController viewDidLoad]"
        ]
        let allFunctionSymbols = baseFunctionSymbols + extraSymbols

        var textBytes = Data()
        textBytes.reserveCapacity(allFunctionSymbols.count * 16)
        for index in 0..<allFunctionSymbols.count {
            let imm = UInt32(index & 0xFFFF)
            MachOBinaryEncoder.appendUInt32LE(0xD280_0000 | (imm << 5), to: &textBytes)
            MachOBinaryEncoder.appendUInt32LE(0xD503_201F, to: &textBytes) // nop
            MachOBinaryEncoder.appendUInt32LE(0xD503_201F, to: &textBytes) // nop
            MachOBinaryEncoder.appendUInt32LE(0xD65F_03C0, to: &textBytes) // ret
        }

        var cstringBytes = Data()
        for text in ["AtlasRuntime", "com.rivet.fixtures.atlas", versionLabel, "AtlasDiagnosticEngine"] {
            cstringBytes.append(contentsOf: text.utf8)
            cstringBytes.append(0)
        }

        var constBytes = Data(versionLabel.utf8)
        constBytes.append(0)
        let constTargetSize = max(32, MachOBinaryEncoder.align(constBytes.count, to: 16))
        if constBytes.count < constTargetSize {
            constBytes.append(Data(count: constTargetSize - constBytes.count))
        }

        var dataBytes = Data(repeating: 0, count: 64)
        for i in 0..<64 {
            dataBytes[i] = UInt8((i * 17 + 0xA5) & 0xFF)
        }
        if clampedExtraPayload > 0 {
            dataBytes.append(deterministicBytes(count: clampedExtraPayload, seed: 0x4154_4C41_5334_3901))
        }

        // 2. Compute exact load-command sizes and file/VM layout.
        let dylibCommands: [(path: String, cmdSize: Int)] = linkedDylibs.map { path in
            (path, MachOBinaryEncoder.align(24 + path.utf8.count + 1, to: 8))
        }
        let dylibCommandsTotalSize = dylibCommands.reduce(0) { $0 + $1.cmdSize }

        let ncmds = UInt32(7 + dylibCommands.count)
        let sizeofcmds = UInt32(232 + 232 + 72 + 24 + 24 + 24 + 24 + dylibCommandsTotalSize)

        let headersEnd = 32 + Int(sizeofcmds)
        let textSecOffset = MachOBinaryEncoder.align(headersEnd, to: 16)
        let cstringSecOffset = MachOBinaryEncoder.align(textSecOffset + textBytes.count, to: 16)
        let textSegFileSize = MachOBinaryEncoder.align(cstringSecOffset + cstringBytes.count, to: 4096)

        let dataSegFileOff = textSegFileSize
        let constSecOffset = dataSegFileOff
        let dataSecOffset = MachOBinaryEncoder.align(constSecOffset + constBytes.count, to: 16)
        let dataSegFileSize = MachOBinaryEncoder.align(
            (dataSecOffset + dataBytes.count) - dataSegFileOff,
            to: 4096
        )
        let linkeditSegFileOff = dataSegFileOff + dataSegFileSize

        // 3. Build symbol table (`nlist_64`) and string table for `__LINKEDIT`.
        var symbolSpecs: [SymbolSpec] = allFunctionSymbols.enumerated().map { idx, symName in
            SymbolSpec(
                name: symName,
                sectionIndex: 1,
                vmAddress: baseVMAddress + UInt64(textSecOffset + idx * 16)
            )
        }
        symbolSpecs.append(
            SymbolSpec(
                name: "_atlas_version_label",
                sectionIndex: 3,
                vmAddress: baseVMAddress + UInt64(constSecOffset)
            )
        )
        symbolSpecs.append(
            SymbolSpec(
                name: "_OBJC_CLASS_$_AtlasViewController",
                sectionIndex: 4,
                vmAddress: baseVMAddress + UInt64(dataSecOffset)
            )
        )

        var stringTable = Data([0x20, 0x00])
        var nlistData = Data()
        nlistData.reserveCapacity(symbolSpecs.count * 16)
        for spec in symbolSpecs {
            let strx = UInt32(stringTable.count)
            stringTable.append(contentsOf: spec.name.utf8)
            stringTable.append(0)

            MachOBinaryEncoder.appendUInt32LE(strx, to: &nlistData)
            nlistData.append(0x0F) // N_SECT | N_EXT
            nlistData.append(spec.sectionIndex)
            MachOBinaryEncoder.appendUInt16LE(0, to: &nlistData)
            MachOBinaryEncoder.appendUInt64LE(spec.vmAddress, to: &nlistData)
        }
        MachOBinaryEncoder.padToAlignment(&stringTable, alignment: 8)

        let linkeditFileSize = nlistData.count + stringTable.count
        let linkeditVMSize = MachOBinaryEncoder.align(max(linkeditFileSize, 1), to: 4096)

        // 4. Resolve deterministic 16-byte UUID.
        let resolvedUUID = resolveUUIDBytes(
            provided: uuidBytes,
            versionLabel: versionLabel,
            extraPayloadBytes: clampedExtraPayload,
            extraSymbols: extraSymbols,
            linkedDylibs: linkedDylibs,
            fileType: fileType
        )

        // 5. Serialize mach_header_64 + load commands + segments.
        var binary = Data()
        binary.reserveCapacity(linkeditSegFileOff + linkeditFileSize)

        MachOBinaryEncoder.appendUInt32LE(mhMagic64, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(cpuTypeARM64, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(cpuSubtypeARM64All, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(fileType, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(ncmds, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(sizeofcmds, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(mhHeaderFlags, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)

        MachOBinaryEncoder.appendSegment64(
            name: "__TEXT", vmAddr: baseVMAddress, vmSize: UInt64(textSegFileSize),
            fileOff: 0, fileSize: UInt64(textSegFileSize), maxProt: 5, initProt: 5,
            sectionCount: 2, to: &binary
        )
        MachOBinaryEncoder.appendSection64(
            sectName: "__text", segName: "__TEXT",
            addr: baseVMAddress + UInt64(textSecOffset), size: UInt64(textBytes.count),
            offset: UInt32(textSecOffset), alignPower: 2, flags: 0x8000_0400, to: &binary
        )
        MachOBinaryEncoder.appendSection64(
            sectName: "__cstring", segName: "__TEXT",
            addr: baseVMAddress + UInt64(cstringSecOffset), size: UInt64(cstringBytes.count),
            offset: UInt32(cstringSecOffset), alignPower: 0, flags: 0x0000_0002, to: &binary
        )

        MachOBinaryEncoder.appendSegment64(
            name: "__DATA", vmAddr: baseVMAddress + UInt64(dataSegFileOff),
            vmSize: UInt64(dataSegFileSize), fileOff: UInt64(dataSegFileOff),
            fileSize: UInt64(dataSegFileSize), maxProt: 3, initProt: 3,
            sectionCount: 2, to: &binary
        )
        MachOBinaryEncoder.appendSection64(
            sectName: "__const", segName: "__DATA",
            addr: baseVMAddress + UInt64(constSecOffset), size: UInt64(constBytes.count),
            offset: UInt32(constSecOffset), alignPower: 2, flags: 0, to: &binary
        )
        MachOBinaryEncoder.appendSection64(
            sectName: "__data", segName: "__DATA",
            addr: baseVMAddress + UInt64(dataSecOffset), size: UInt64(dataBytes.count),
            offset: UInt32(dataSecOffset), alignPower: 2, flags: 0, to: &binary
        )

        MachOBinaryEncoder.appendSegment64(
            name: "__LINKEDIT", vmAddr: baseVMAddress + UInt64(linkeditSegFileOff),
            vmSize: UInt64(linkeditVMSize), fileOff: UInt64(linkeditSegFileOff),
            fileSize: UInt64(linkeditFileSize), maxProt: 1, initProt: 1,
            sectionCount: 0, to: &binary
        )

        // LC_UUID (24 bytes)
        MachOBinaryEncoder.appendUInt32LE(lcUUID, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(24, to: &binary)
        binary.append(contentsOf: resolvedUUID)

        // LC_BUILD_VERSION (24 bytes)
        MachOBinaryEncoder.appendUInt32LE(lcBuildVersion, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(24, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(platformIOS, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(ios27Version, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(ios27Version, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)

        // LC_ENCRYPTION_INFO_64 (24 bytes, cryptid = 0)
        MachOBinaryEncoder.appendUInt32LE(lcEncryptionInfo64, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(24, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(0, to: &binary)

        // LC_SYMTAB (24 bytes)
        MachOBinaryEncoder.appendUInt32LE(lcSymtab, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(24, to: &binary)
        MachOBinaryEncoder.appendUInt32LE(UInt32(linkeditSegFileOff), to: &binary)
        MachOBinaryEncoder.appendUInt32LE(UInt32(symbolSpecs.count), to: &binary)
        MachOBinaryEncoder.appendUInt32LE(UInt32(linkeditSegFileOff + nlistData.count), to: &binary)
        MachOBinaryEncoder.appendUInt32LE(UInt32(stringTable.count), to: &binary)

        // LC_LOAD_DYLIB entries
        for entry in dylibCommands {
            MachOBinaryEncoder.appendUInt32LE(lcLoadDylib, to: &binary)
            MachOBinaryEncoder.appendUInt32LE(UInt32(entry.cmdSize), to: &binary)
            MachOBinaryEncoder.appendUInt32LE(24, to: &binary)
            MachOBinaryEncoder.appendUInt32LE(2, to: &binary)
            MachOBinaryEncoder.appendUInt32LE(0x0001_0000, to: &binary)
            MachOBinaryEncoder.appendUInt32LE(0x0001_0000, to: &binary)
            let nameBytes = Data(entry.path.utf8)
            binary.append(nameBytes)
            binary.append(0)
            let written = 24 + nameBytes.count + 1
            if entry.cmdSize > written {
                binary.append(Data(count: entry.cmdSize - written))
            }
        }

        MachOBinaryEncoder.padToOffset(&binary, targetOffset: textSecOffset)
        binary.append(textBytes)
        MachOBinaryEncoder.padToOffset(&binary, targetOffset: cstringSecOffset)
        binary.append(cstringBytes)
        MachOBinaryEncoder.padToOffset(&binary, targetOffset: constSecOffset)
        binary.append(constBytes)
        MachOBinaryEncoder.padToOffset(&binary, targetOffset: dataSecOffset)
        binary.append(dataBytes)
        MachOBinaryEncoder.padToOffset(&binary, targetOffset: linkeditSegFileOff)
        binary.append(nlistData)
        binary.append(stringTable)

        return binary
    }

    /// Generates deterministic high-entropy bytes using a seeded xorshift64 generator.
    public static func deterministicBytes(count: Int, seed: UInt64) -> Data {
        MachOBinaryEncoder.deterministicBytes(count: count, seed: seed)
    }

    private static func resolveUUIDBytes(
        provided: [UInt8]?,
        versionLabel: String,
        extraPayloadBytes: Int,
        extraSymbols: [String],
        linkedDylibs: [String],
        fileType: UInt32
    ) -> [UInt8] {
        if let provided, provided.count == 16 {
            return provided
        }
        var hasher = SHA256()
        hasher.update(data: Data(versionLabel.utf8))
        hasher.update(data: Data("\(extraPayloadBytes)|\(fileType)|".utf8))
        for sym in extraSymbols {
            hasher.update(data: Data(sym.utf8))
            hasher.update(data: Data([0]))
        }
        for dylib in linkedDylibs {
            hasher.update(data: Data(dylib.utf8))
            hasher.update(data: Data([0]))
        }
        var bytes = Array(hasher.finalize().prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return bytes
    }
}
