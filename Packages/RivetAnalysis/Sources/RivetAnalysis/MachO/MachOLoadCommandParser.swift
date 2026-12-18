import Foundation
import RivetCore

struct SliceLoadCommandState {
    var segments: [MachOSegmentInfo] = []
    var linkedLibraries: [MachODylibDependency] = []
    var rpaths: [String] = []
    var uuid: String?
    var installName: String?
    var sourceVersion: String?
    var entryPoint: MachOEntryPointInfo?
    var buildVersion: MachOBuildVersionInfo?
    var encryptionInfo: MachOEncryptionInfo?
    var symtab: (symoff: UInt64, nsyms: UInt32, stroff: UInt64, strsize: UInt64)?
    var codeSig: MachOLinkeditDataRange?
    var chainedFixups: MachOLinkeditDataRange?
    var exportsTrie: MachOLinkeditDataRange?
    var functionStarts: MachOLinkeditDataRange?
    var loadCommands: [MachOLoadCommandSummary] = []
    var warnings: [AnalysisWarning] = []
}

/// Internal load-command table decoder (`LC_SEGMENT_64`, `LC_UUID`, `LC_BUILD_VERSION`,
/// `LC_ENCRYPTION_INFO_64`, `LC_DYLD_CHAINED_FIXUPS`, `LC_DYLD_EXPORTS_TRIE`, `LC_FUNCTION_STARTS`,
/// `LC_MAIN`, `LC_SOURCE_VERSION`, `LC_ID_DYLIB`, dylibs, rpaths, symtab, and code signature).
enum MachOLoadCommandParser {
    private static let lcSymtab: UInt32 = 0x0000_0002
    private static let lcLoadDylib: UInt32 = 0x0000_000C
    private static let lcIdDylib: UInt32 = 0x0000_000D
    private static let lcSegment64: UInt32 = 0x0000_0019
    private static let lcUUID: UInt32 = 0x0000_001B
    private static let lcCodeSignature: UInt32 = 0x0000_001D
    private static let lcLazyLoadDylib: UInt32 = 0x0000_0020
    private static let lcVersionMinMacOSX: UInt32 = 0x0000_0024
    private static let lcVersionMinIPhoneOS: UInt32 = 0x0000_0025
    private static let lcFunctionStarts: UInt32 = 0x0000_0026
    private static let lcSourceVersion: UInt32 = 0x0000_002A
    private static let lcEncryptionInfo64: UInt32 = 0x0000_002C
    private static let lcVersionMinTVOS: UInt32 = 0x0000_002F
    private static let lcVersionMinWatchOS: UInt32 = 0x0000_0030
    private static let lcBuildVersion: UInt32 = 0x0000_0032
    private static let lcLoadWeakDylib: UInt32 = 0x8000_0018
    private static let lcRpath: UInt32 = 0x8000_001C
    private static let lcReexportDylib: UInt32 = 0x8000_001F
    private static let lcLoadUpwardDylib: UInt32 = 0x8000_0023
    private static let lcMain: UInt32 = 0x8000_0028
    private static let lcDyldExportsTrie: UInt32 = 0x8000_0033
    private static let lcDyldChainedFixups: UInt32 = 0x8000_0034

    static func parseLoadCommands(
        commandsData: Data,
        ncmds: Int,
        bigEndian: Bool,
        relativePath: String,
        state: inout SliceLoadCommandState
    ) throws {
        var cursor = 0
        for cmdIndex in 0..<ncmds {
            guard cursor + 8 <= commandsData.count else {
                throw RivetAnalysisError.truncatedMachO(context: "load command \(cmdIndex)")
            }
            let cmd = commandsData.rivetReadUInt32(at: cursor, bigEndian: bigEndian) ?? 0
            let cmdSize = Int(commandsData.rivetReadUInt32(at: cursor + 4, bigEndian: bigEndian) ?? 0)
            guard cmdSize >= 8 else {
                throw RivetAnalysisError.malformedMachO(reason: "load command \(cmdIndex) has cmdsize \(cmdSize) < 8")
            }
            let (nextCursor, cursorOverflow) = cursor.addingReportingOverflow(cmdSize)
            guard !cursorOverflow, nextCursor <= commandsData.count else {
                throw RivetAnalysisError.truncatedMachO(context: "load command \(cmdIndex) body")
            }

            var detail: String?
            switch cmd {
            case lcSegment64:
                let seg = try parseSegment64(commandsData: commandsData, cursor: cursor, cmdSize: cmdSize, bigEndian: bigEndian)
                state.segments.append(seg)
                detail = "\(seg.name) vm=0x\(String(seg.vmAddress, radix: 16)) size=\(seg.fileSize) (\(seg.sections.count) sections)"
            case lcUUID where cmdSize >= 24:
                if let bytes = commandsData.rivetSlice(offset: cursor + 8, count: 16) {
                    let formatted = MachOFormatHelpers.formatUUID(bytes)
                    state.uuid = formatted
                    detail = formatted
                }
            case lcIdDylib where cmdSize >= 24:
                let nameOff = Int(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                if nameOff >= 24, nameOff < cmdSize,
                   let installName = commandsData.rivetReadCString(at: cursor + nameOff, maxLength: cmdSize - nameOff) {
                    state.installName = installName
                    detail = installName
                }
            case lcSourceVersion where cmdSize >= 16:
                if let packed = commandsData.rivetReadUInt64(at: cursor + 8, bigEndian: bigEndian) {
                    let formatted = formatSourceVersion(packed)
                    state.sourceVersion = formatted
                    detail = formatted
                }
            case lcMain where cmdSize >= 24:
                let entryOff = commandsData.rivetReadUInt64(at: cursor + 8, bigEndian: bigEndian) ?? 0
                let stackSize = commandsData.rivetReadUInt64(at: cursor + 16, bigEndian: bigEndian) ?? 0
                state.entryPoint = MachOEntryPointInfo(entryOffset: entryOff, stackSize: stackSize)
                detail = "entryoff=0x\(String(entryOff, radix: 16)) stacksize=\(stackSize)"
            case lcBuildVersion where cmdSize >= 24:
                let pCode = commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0
                let minos = commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0
                let sdk = commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0
                let info = MachOBuildVersionInfo(
                    platform: MachOFormatHelpers.platformName(pCode),
                    platformCode: pCode,
                    minOS: MachOFormatHelpers.formatPackedVersion(minos),
                    sdkVersion: MachOFormatHelpers.formatPackedVersion(sdk)
                )
                state.buildVersion = info
                detail = "\(info.platform) minOS=\(info.minOS) sdk=\(info.sdkVersion)"
            case lcVersionMinMacOSX, lcVersionMinIPhoneOS, lcVersionMinTVOS, lcVersionMinWatchOS:
                if state.buildVersion == nil, cmdSize >= 16 {
                    let ver = commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0
                    let sdk = commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0
                    let pCode: UInt32 = (cmd == lcVersionMinMacOSX) ? 1 : (cmd == lcVersionMinIPhoneOS ? 2 : (cmd == lcVersionMinTVOS ? 3 : 4))
                    let info = MachOBuildVersionInfo(
                        platform: MachOFormatHelpers.platformName(pCode),
                        platformCode: pCode,
                        minOS: MachOFormatHelpers.formatPackedVersion(ver),
                        sdkVersion: MachOFormatHelpers.formatPackedVersion(sdk)
                    )
                    state.buildVersion = info
                    detail = "\(info.platform) minOS=\(info.minOS) sdk=\(info.sdkVersion)"
                }
            case lcEncryptionInfo64 where cmdSize >= 24:
                let off = UInt64(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                let sz = UInt64(commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0)
                let cid = commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0
                state.encryptionInfo = MachOEncryptionInfo(cryptOffset: off, cryptSize: sz, cryptID: cid)
                detail = "cryptid=\(cid) off=0x\(String(off, radix: 16)) size=\(sz)"
                if cid != 0 {
                    state.warnings.append(
                        AnalysisWarning(
                            code: "macho.encrypted-slice",
                            relativePath: relativePath,
                            message: "Slice reports LC_ENCRYPTION_INFO_64 cryptid=\(cid) over \(sz) bytes; readable metadata only.",
                            isEncryptionBoundary: true
                        )
                    )
                }
            case lcLoadDylib, lcLoadWeakDylib, lcReexportDylib, lcLazyLoadDylib, lcLoadUpwardDylib:
                if cmdSize >= 24 {
                    let nameOff = Int(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                    let curVer = commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0
                    let compatVer = commandsData.rivetReadUInt32(at: cursor + 20, bigEndian: bigEndian) ?? 0
                    if nameOff >= 24, nameOff < cmdSize,
                       let path = commandsData.rivetReadCString(at: cursor + nameOff, maxLength: cmdSize - nameOff) {
                        let kind: MachODylibKind = switch cmd {
                        case lcLoadWeakDylib: .weak
                        case lcReexportDylib: .reexport
                        case lcLazyLoadDylib: .lazyLoad
                        case lcLoadUpwardDylib: .upward
                        default: .load
                        }
                        state.linkedLibraries.append(
                            MachODylibDependency(
                                path: path,
                                kind: kind,
                                compatibilityVersion: MachOFormatHelpers.formatPackedVersion(compatVer),
                                currentVersion: MachOFormatHelpers.formatPackedVersion(curVer)
                            )
                        )
                        detail = path
                    }
                }
            case lcRpath where cmdSize >= 12:
                let pathOff = Int(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                if pathOff >= 12, pathOff < cmdSize,
                   let rpath = commandsData.rivetReadCString(at: cursor + pathOff, maxLength: cmdSize - pathOff) {
                    state.rpaths.append(rpath)
                    detail = rpath
                }
            case lcSymtab where cmdSize >= 24:
                let symoff = UInt64(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                let nsyms = commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0
                let stroff = UInt64(commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0)
                let strsize = UInt64(commandsData.rivetReadUInt32(at: cursor + 20, bigEndian: bigEndian) ?? 0)
                state.symtab = (symoff, nsyms, stroff, strsize)
                detail = "nsyms=\(nsyms) strsize=\(strsize)"
            case lcCodeSignature where cmdSize >= 16:
                let range = readLinkeditRange(commandsData, cursor: cursor, bigEndian: bigEndian)
                state.codeSig = range
                detail = "off=0x\(String(range.dataOffset, radix: 16)) size=\(range.dataSize)"
            case lcDyldChainedFixups where cmdSize >= 16:
                let range = readLinkeditRange(commandsData, cursor: cursor, bigEndian: bigEndian)
                state.chainedFixups = range
                detail = "off=0x\(String(range.dataOffset, radix: 16)) size=\(range.dataSize)"
            case lcDyldExportsTrie where cmdSize >= 16:
                let range = readLinkeditRange(commandsData, cursor: cursor, bigEndian: bigEndian)
                state.exportsTrie = range
                detail = "off=0x\(String(range.dataOffset, radix: 16)) size=\(range.dataSize)"
            case lcFunctionStarts where cmdSize >= 16:
                let range = readLinkeditRange(commandsData, cursor: cursor, bigEndian: bigEndian)
                state.functionStarts = range
                detail = "off=0x\(String(range.dataOffset, radix: 16)) size=\(range.dataSize)"
            default:
                break
            }

            state.loadCommands.append(
                MachOLoadCommandSummary(
                    command: cmd,
                    name: commandName(cmd),
                    size: UInt32(cmdSize),
                    detail: detail
                )
            )
            cursor = nextCursor
        }
    }

    private static func readLinkeditRange(_ data: Data, cursor: Int, bigEndian: Bool) -> MachOLinkeditDataRange {
        MachOLinkeditDataRange(
            dataOffset: UInt64(data.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0),
            dataSize: UInt64(data.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0)
        )
    }

    private static func formatSourceVersion(_ packed: UInt64) -> String {
        let a = (packed >> 40) & 0xFF_FFFF
        let b = (packed >> 30) & 0x3FF
        let c = (packed >> 20) & 0x3FF
        let d = (packed >> 10) & 0x3FF
        let e = packed & 0x3FF
        return "\(a).\(b).\(c).\(d).\(e)"
    }

    private static func commandName(_ cmd: UInt32) -> String {
        switch cmd {
        case lcSymtab: return "LC_SYMTAB"
        case lcLoadDylib: return "LC_LOAD_DYLIB"
        case lcIdDylib: return "LC_ID_DYLIB"
        case lcSegment64: return "LC_SEGMENT_64"
        case lcUUID: return "LC_UUID"
        case lcCodeSignature: return "LC_CODE_SIGNATURE"
        case lcLazyLoadDylib: return "LC_LAZY_LOAD_DYLIB"
        case lcVersionMinMacOSX: return "LC_VERSION_MIN_MACOSX"
        case lcVersionMinIPhoneOS: return "LC_VERSION_MIN_IPHONEOS"
        case lcFunctionStarts: return "LC_FUNCTION_STARTS"
        case lcSourceVersion: return "LC_SOURCE_VERSION"
        case lcEncryptionInfo64: return "LC_ENCRYPTION_INFO_64"
        case lcVersionMinTVOS: return "LC_VERSION_MIN_TVOS"
        case lcVersionMinWatchOS: return "LC_VERSION_MIN_WATCHOS"
        case lcBuildVersion: return "LC_BUILD_VERSION"
        case lcLoadWeakDylib: return "LC_LOAD_WEAK_DYLIB"
        case lcRpath: return "LC_RPATH"
        case lcReexportDylib: return "LC_REEXPORT_DYLIB"
        case lcLoadUpwardDylib: return "LC_LOAD_UPWARD_DYLIB"
        case lcMain: return "LC_MAIN"
        case lcDyldExportsTrie: return "LC_DYLD_EXPORTS_TRIE"
        case lcDyldChainedFixups: return "LC_DYLD_CHAINED_FIXUPS"
        default: return "LC_0x\(String(cmd, radix: 16, uppercase: true))"
        }
    }

    private static func parseSegment64(
        commandsData: Data,
        cursor: Int,
        cmdSize: Int,
        bigEndian: Bool
    ) throws -> MachOSegmentInfo {
        guard cmdSize >= 72 else {
            throw RivetAnalysisError.malformedMachO(reason: "LC_SEGMENT_64 cmdsize \(cmdSize) < 72")
        }
        let segName = commandsData.rivetReadCString(at: cursor + 8, maxLength: 16) ?? ""
        let vmAddr = commandsData.rivetReadUInt64(at: cursor + 24, bigEndian: bigEndian) ?? 0
        let vmSize = commandsData.rivetReadUInt64(at: cursor + 32, bigEndian: bigEndian) ?? 0
        let fileOff = commandsData.rivetReadUInt64(at: cursor + 40, bigEndian: bigEndian) ?? 0
        let fileSize = commandsData.rivetReadUInt64(at: cursor + 48, bigEndian: bigEndian) ?? 0
        let maxProt = Int32(bitPattern: commandsData.rivetReadUInt32(at: cursor + 56, bigEndian: bigEndian) ?? 0)
        let initProt = Int32(bitPattern: commandsData.rivetReadUInt32(at: cursor + 60, bigEndian: bigEndian) ?? 0)
        let nsects = Int(commandsData.rivetReadUInt32(at: cursor + 64, bigEndian: bigEndian) ?? 0)
        let flags = commandsData.rivetReadUInt32(at: cursor + 68, bigEndian: bigEndian) ?? 0

        let (sectBytes, mulOverflow) = nsects.multipliedReportingOverflow(by: 80)
        let (requiredBytes, addOverflow) = 72.addingReportingOverflow(sectBytes)
        guard !mulOverflow, !addOverflow, requiredBytes <= cmdSize else {
            throw RivetAnalysisError.malformedMachO(reason: "LC_SEGMENT_64 '\(segName)' nsects \(nsects) exceeds cmdsize")
        }

        var sections: [MachOSectionInfo] = []
        sections.reserveCapacity(nsects)
        for idx in 0..<nsects {
            let sOff = cursor + 72 + (idx * 80)
            sections.append(
                MachOSectionInfo(
                    segmentName: commandsData.rivetReadCString(at: sOff + 16, maxLength: 16) ?? segName,
                    sectionName: commandsData.rivetReadCString(at: sOff, maxLength: 16) ?? "",
                    vmAddress: commandsData.rivetReadUInt64(at: sOff + 32, bigEndian: bigEndian) ?? 0,
                    size: commandsData.rivetReadUInt64(at: sOff + 40, bigEndian: bigEndian) ?? 0,
                    fileOffset: UInt64(commandsData.rivetReadUInt32(at: sOff + 48, bigEndian: bigEndian) ?? 0),
                    alignmentPower: commandsData.rivetReadUInt32(at: sOff + 52, bigEndian: bigEndian) ?? 0,
                    flags: commandsData.rivetReadUInt32(at: sOff + 64, bigEndian: bigEndian) ?? 0
                )
            )
        }

        return MachOSegmentInfo(
            name: segName,
            vmAddress: vmAddr,
            vmSize: vmSize,
            fileOffset: fileOff,
            fileSize: fileSize,
            maxProtection: maxProt,
            initProtection: initProt,
            flags: flags,
            sections: sections
        )
    }
}
