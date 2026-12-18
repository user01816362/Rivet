import Foundation
import RivetCore

struct SliceLoadCommandState {
    var segments: [MachOSegmentInfo] = []
    var linkedLibraries: [MachODylibDependency] = []
    var rpaths: [String] = []
    var uuid: String?
    var buildVersion: MachOBuildVersionInfo?
    var encryptionInfo: MachOEncryptionInfo?
    var symtab: (symoff: UInt64, nsyms: UInt32, stroff: UInt64, strsize: UInt64)?
    var codeSig: (dataoff: UInt64, datasize: UInt64)?
    var warnings: [AnalysisWarning] = []
}

/// Internal load-command table decoder (`LC_SEGMENT_64`, `LC_UUID`, `LC_BUILD_VERSION`,
/// `LC_ENCRYPTION_INFO_64`, dylibs, rpaths, symtab, and code signature pointers).
enum MachOLoadCommandParser {
    private static let lcSymtab: UInt32 = 0x0000_0002
    private static let lcLoadDylib: UInt32 = 0x0000_000C
    private static let lcSegment64: UInt32 = 0x0000_0019
    private static let lcUUID: UInt32 = 0x0000_001B
    private static let lcCodeSignature: UInt32 = 0x0000_001D
    private static let lcLazyLoadDylib: UInt32 = 0x0000_0020
    private static let lcVersionMinMacOSX: UInt32 = 0x0000_0024
    private static let lcVersionMinIPhoneOS: UInt32 = 0x0000_0025
    private static let lcEncryptionInfo64: UInt32 = 0x0000_002C
    private static let lcVersionMinTVOS: UInt32 = 0x0000_002F
    private static let lcVersionMinWatchOS: UInt32 = 0x0000_0030
    private static let lcBuildVersion: UInt32 = 0x0000_0032
    private static let lcLoadWeakDylib: UInt32 = 0x8000_0018
    private static let lcRpath: UInt32 = 0x8000_001C
    private static let lcReexportDylib: UInt32 = 0x8000_001F
    private static let lcLoadUpwardDylib: UInt32 = 0x8000_0023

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

            switch cmd {
            case lcSegment64:
                state.segments.append(
                    try parseSegment64(commandsData: commandsData, cursor: cursor, cmdSize: cmdSize, bigEndian: bigEndian)
                )
            case lcUUID where cmdSize >= 24:
                if let bytes = commandsData.rivetSlice(offset: cursor + 8, count: 16) {
                    state.uuid = MachOFormatHelpers.formatUUID(bytes)
                }
            case lcBuildVersion where cmdSize >= 24:
                let pCode = commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0
                let minos = commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0
                let sdk = commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0
                state.buildVersion = MachOBuildVersionInfo(
                    platform: MachOFormatHelpers.platformName(pCode),
                    platformCode: pCode,
                    minOS: MachOFormatHelpers.formatPackedVersion(minos),
                    sdkVersion: MachOFormatHelpers.formatPackedVersion(sdk)
                )
            case lcVersionMinMacOSX, lcVersionMinIPhoneOS, lcVersionMinTVOS, lcVersionMinWatchOS:
                if state.buildVersion == nil, cmdSize >= 16 {
                    let ver = commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0
                    let sdk = commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0
                    let pCode: UInt32 = (cmd == lcVersionMinMacOSX) ? 1 : (cmd == lcVersionMinIPhoneOS ? 2 : (cmd == lcVersionMinTVOS ? 3 : 4))
                    state.buildVersion = MachOBuildVersionInfo(
                        platform: MachOFormatHelpers.platformName(pCode),
                        platformCode: pCode,
                        minOS: MachOFormatHelpers.formatPackedVersion(ver),
                        sdkVersion: MachOFormatHelpers.formatPackedVersion(sdk)
                    )
                }
            case lcEncryptionInfo64 where cmdSize >= 24:
                let off = UInt64(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                let sz = UInt64(commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0)
                let cid = commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0
                state.encryptionInfo = MachOEncryptionInfo(cryptOffset: off, cryptSize: sz, cryptID: cid)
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
                    }
                }
            case lcRpath where cmdSize >= 12:
                let pathOff = Int(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0)
                if pathOff >= 12, pathOff < cmdSize,
                   let rpath = commandsData.rivetReadCString(at: cursor + pathOff, maxLength: cmdSize - pathOff) {
                    state.rpaths.append(rpath)
                }
            case lcSymtab where cmdSize >= 24:
                state.symtab = (
                    UInt64(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0),
                    commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0,
                    UInt64(commandsData.rivetReadUInt32(at: cursor + 16, bigEndian: bigEndian) ?? 0),
                    UInt64(commandsData.rivetReadUInt32(at: cursor + 20, bigEndian: bigEndian) ?? 0)
                )
            case lcCodeSignature where cmdSize >= 16:
                state.codeSig = (
                    UInt64(commandsData.rivetReadUInt32(at: cursor + 8, bigEndian: bigEndian) ?? 0),
                    UInt64(commandsData.rivetReadUInt32(at: cursor + 12, bigEndian: bigEndian) ?? 0)
                )
            default:
                break
            }
            cursor = nextCursor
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
