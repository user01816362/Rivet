import Foundation
import RivetCore

/// Bounded, overflow-safe Mach-O header inspector used by `ReversibleBinaryEditor`
/// and `MathLibraryProofFixture` to determine architecture, `cryptid`, and section offsets.
enum MachOPatchInspector {
    struct Summary: Sendable {
        let isMachO: Bool
        let architecture: String
        let isEncrypted: Bool
        let hasCodeSignature: Bool
    }

    private static let lcSegment64: UInt32 = 0x0000_0019
    private static let lcCodeSignature: UInt32 = 0x0000_001D
    private static let lcEncryptionInfo: UInt32 = 0x0000_0021
    private static let lcEncryptionInfo64: UInt32 = 0x0000_002C
    private static let maxLoadCommands: UInt32 = 4_096

    /// Inspects thin 32/64-bit Mach-O and FAT/FAT64 Universal binaries using bounded reads.
    static func inspect(reader: BoundedFileReader) -> Summary {
        guard reader.fileSize >= 28,
              let magicBE = try? reader.readUInt32(offset: 0, bigEndian: true) else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }

        switch magicBE {
        case 0xFEED_FACF, 0xCFFA_EDFE:
            return inspectThinSlice(
                reader: reader,
                sliceOffset: 0,
                sliceSize: reader.fileSize,
                is64: true,
                bigEndian: magicBE == 0xFEED_FACF
            )
        case 0xFEED_FACE, 0xCEFA_EDFE:
            return inspectThinSlice(
                reader: reader,
                sliceOffset: 0,
                sliceSize: reader.fileSize,
                is64: false,
                bigEndian: magicBE == 0xFEED_FACE
            )
        case 0xCAFE_BABE:
            return inspectFat(reader: reader, is64BitFat: false)
        case 0xCAFE_BABF:
            return inspectFat(reader: reader, is64BitFat: true)
        default:
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }
    }

    /// Locates the file offset of a named section inside a 64-bit little-endian Mach-O `Data` buffer.
    static func findSectionFileOffset(
        in data: Data,
        segmentName: String,
        sectionName: String
    ) -> UInt64? {
        guard data.count >= 32,
              let magic = data.rivetReadUInt32(at: 0, bigEndian: false),
              magic == 0xFEED_FACF,
              let ncmds = data.rivetReadUInt32(at: 16, bigEndian: false),
              let sizeofcmds = data.rivetReadUInt32(at: 20, bigEndian: false) else {
            return nil
        }

        let cappedCmds = min(ncmds, maxLoadCommands)
        let (headerEnd, headerOverflow) = UInt64(32).addingReportingOverflow(UInt64(sizeofcmds))
        guard !headerOverflow, headerEnd <= UInt64(data.count) else {
            return nil
        }

        var cursor = 32
        for _ in 0..<cappedCmds {
            guard let cmd = data.rivetReadUInt32(at: cursor, bigEndian: false),
                  let cmdsize = data.rivetReadUInt32(at: cursor + 4, bigEndian: false),
                  cmdsize >= 8 else {
                break
            }
            let (nextCursor, nextOverflow) = cursor.addingReportingOverflow(Int(cmdsize))
            guard !nextOverflow, UInt64(nextCursor) <= headerEnd else {
                break
            }

            if cmd == lcSegment64, cmdsize >= 72 {
                let segName = data.rivetReadCString(at: cursor + 8, maxLength: 16) ?? ""
                if segName == segmentName,
                   let nsects = data.rivetReadUInt32(at: cursor + 64, bigEndian: false) {
                    let sectionsStart = cursor + 72
                    for sectionIdx in 0..<Int(nsects) {
                        let (sectByteOffset, mulOverflow) = sectionIdx.multipliedReportingOverflow(by: 80)
                        guard !mulOverflow else { break }
                        let (sectOffset, addOverflow) = sectionsStart.addingReportingOverflow(sectByteOffset)
                        guard !addOverflow else { break }
                        let (sectEnd, endOverflow) = sectOffset.addingReportingOverflow(80)
                        guard !endOverflow, sectEnd <= nextCursor else { break }

                        let currentSectName = data.rivetReadCString(at: sectOffset, maxLength: 16) ?? ""
                        if currentSectName == sectionName,
                           let fileOffset = data.rivetReadUInt32(at: sectOffset + 48, bigEndian: false) {
                            return UInt64(fileOffset)
                        }
                    }
                }
            }
            cursor = nextCursor
        }
        return nil
    }

    // MARK: - Private Helpers

    private static func inspectFat(reader: BoundedFileReader, is64BitFat: Bool) -> Summary {
        guard let nfatArch = try? reader.readUInt32(offset: 4, bigEndian: true),
              nfatArch >= 1, nfatArch <= 30 else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }

        let entrySize: UInt64 = is64BitFat ? 32 : 20
        let (tableBytes, mulOverflow) = UInt64(nfatArch).multipliedReportingOverflow(by: entrySize)
        guard !mulOverflow else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }
        let (headerEnd, addOverflow) = UInt64(8).addingReportingOverflow(tableBytes)
        guard !addOverflow, headerEnd <= reader.fileSize else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }

        var architectures: [String] = []
        var anyEncrypted = false
        var anySigned = false

        for idx in 0..<UInt64(nfatArch) {
            let entryOffset = 8 + idx * entrySize
            let sliceOffset: UInt64
            let sliceSize: UInt64
            if is64BitFat {
                guard let off = try? reader.readUInt64(offset: entryOffset + 8, bigEndian: true),
                      let size = try? reader.readUInt64(offset: entryOffset + 16, bigEndian: true) else {
                    continue
                }
                sliceOffset = off
                sliceSize = size
            } else {
                guard let off = try? reader.readUInt32(offset: entryOffset + 8, bigEndian: true),
                      let size = try? reader.readUInt32(offset: entryOffset + 12, bigEndian: true) else {
                    continue
                }
                sliceOffset = UInt64(off)
                sliceSize = UInt64(size)
            }

            let (sliceEnd, endOverflow) = sliceOffset.addingReportingOverflow(sliceSize)
            guard !endOverflow, sliceOffset >= headerEnd, sliceSize >= 28, sliceEnd <= reader.fileSize else {
                continue
            }
            guard let magicBE = try? reader.readUInt32(offset: sliceOffset, bigEndian: true) else {
                continue
            }

            let sliceSummary: Summary
            switch magicBE {
            case 0xFEED_FACF, 0xCFFA_EDFE:
                sliceSummary = inspectThinSlice(
                    reader: reader,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    is64: true,
                    bigEndian: magicBE == 0xFEED_FACF
                )
            case 0xFEED_FACE, 0xCEFA_EDFE:
                sliceSummary = inspectThinSlice(
                    reader: reader,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    is64: false,
                    bigEndian: magicBE == 0xFEED_FACE
                )
            default:
                continue
            }

            if sliceSummary.isMachO {
                if !architectures.contains(sliceSummary.architecture) {
                    architectures.append(sliceSummary.architecture)
                }
                anyEncrypted = anyEncrypted || sliceSummary.isEncrypted
                anySigned = anySigned || sliceSummary.hasCodeSignature
            }
        }

        guard !architectures.isEmpty else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }
        let archLabel = architectures.count == 1 ? architectures[0] : "universal(\(architectures.joined(separator: ",")))"
        return Summary(
            isMachO: true,
            architecture: archLabel,
            isEncrypted: anyEncrypted,
            hasCodeSignature: anySigned
        )
    }

    private static func inspectThinSlice(
        reader: BoundedFileReader,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        is64: Bool,
        bigEndian: Bool
    ) -> Summary {
        let headerSize: UInt64 = is64 ? 32 : 28
        guard sliceSize >= headerSize,
              let headerData = try? reader.readSliceData(
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativeOffset: 0,
                count: Int(headerSize)
              ),
              let cpuType = headerData.rivetReadUInt32(at: 4, bigEndian: bigEndian),
              let ncmds = headerData.rivetReadUInt32(at: 16, bigEndian: bigEndian),
              let sizeofcmds = headerData.rivetReadUInt32(at: 20, bigEndian: bigEndian) else {
            return Summary(isMachO: false, architecture: "raw-binary", isEncrypted: false, hasCodeSignature: false)
        }

        let arch = cpuArchitectureName(cpuType)
        let (cmdsEnd, overflow) = headerSize.addingReportingOverflow(UInt64(sizeofcmds))
        guard !overflow, cmdsEnd <= sliceSize else {
            return Summary(isMachO: true, architecture: arch, isEncrypted: false, hasCodeSignature: false)
        }

        var isEncrypted = false
        var hasCodeSignature = false
        var cursor = headerSize
        let cappedCmds = min(ncmds, maxLoadCommands)

        for _ in 0..<cappedCmds {
            let (minEnd, minOverflow) = cursor.addingReportingOverflow(8)
            guard !minOverflow, minEnd <= cmdsEnd else { break }
            guard let cmdHeader = try? reader.readSliceData(
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativeOffset: cursor,
                count: 8
            ),
            let cmd = cmdHeader.rivetReadUInt32(at: 0, bigEndian: bigEndian),
            let cmdsize = cmdHeader.rivetReadUInt32(at: 4, bigEndian: bigEndian),
            cmdsize >= 8 else {
                break
            }

            let (nextCursor, nextOverflow) = cursor.addingReportingOverflow(UInt64(cmdsize))
            guard !nextOverflow, nextCursor <= cmdsEnd else { break }

            if cmd == lcCodeSignature {
                hasCodeSignature = true
            } else if (cmd == lcEncryptionInfo && cmdsize >= 20) || (cmd == lcEncryptionInfo64 && cmdsize >= 24) {
                if let encData = try? reader.readSliceData(
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    relativeOffset: cursor,
                    count: 20
                ),
                let cryptID = encData.rivetReadUInt32(at: 16, bigEndian: bigEndian),
                cryptID != 0 {
                    isEncrypted = true
                }
            }
            cursor = nextCursor
        }

        return Summary(
            isMachO: true,
            architecture: arch,
            isEncrypted: isEncrypted,
            hasCodeSignature: hasCodeSignature
        )
    }

    private static func cpuArchitectureName(_ cpuType: UInt32) -> String {
        switch cpuType {
        case 0x0100_000C: return "arm64"
        case 0x0200_000C: return "arm64_32"
        case 0x0100_0007: return "x86_64"
        case 0x0000_000C: return "arm"
        case 0x0000_0007: return "i386"
        default: return "cpu-0x\(String(cpuType, radix: 16))"
        }
    }
}
