import Darwin
import Foundation
import RivetCore

/// Outcome of magic-byte and structure sniffing for an artifact or file.
public struct SniffResult: Equatable, Hashable, Sendable {
    public let kind: ArtifactFileKind
    public let detail: String
    public let certainty: EvidenceCertainty

    public init(
        kind: ArtifactFileKind,
        detail: String,
        certainty: EvidenceCertainty = .observed
    ) {
        self.kind = kind
        self.detail = detail
        self.certainty = certainty
    }
}

/// Identifies artifact and file structure from magic bytes, header validation, and extensions.
public enum FileStructureSniffer {
    private static let sniffReadBytes = 4_096

    /// Sniffs a file or directory on disk without loading full files into memory.
    public static func sniff(url: URL) throws -> SniffResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw RivetCoreError.fileOpenFailed(path: url.path, errnoCode: ENOENT)
        }
        if isDir.boolValue {
            return sniffDirectory(at: url)
        }

        let reader = try BoundedFileReader(url: url)
        let header = try reader.readUpTo(offset: 0, maxCount: sniffReadBytes)
        return sniff(data: header, filename: url.lastPathComponent, totalFileSize: reader.fileSize)
    }

    /// Sniffs an in-memory buffer (safe for sliced `Data` with non-zero `startIndex`).
    public static func sniff(
        data: Data,
        filename: String = "",
        totalFileSize: UInt64? = nil
    ) -> SniffResult {
        let effectiveSize = totalFileSize ?? UInt64(data.count)
        let prefixCount = min(data.count, sniffReadBytes)
        let normalized = data.rivetSlice(offset: 0, count: prefixCount) ?? Data()
        let lowerExt = (filename as NSString).pathExtension.lowercased()
        let lowerName = filename.lowercased()

        // 1. ZIP / IPA / IPSW (`PK\x03\x04` or empty archive `PK\x05\x06`)
        if let magicBE = normalized.rivetReadUInt32(at: 0, bigEndian: true) {
            if magicBE == 0x504B_0304 || magicBE == 0x504B_0506 {
                if lowerExt == "ipa" {
                    return SniffResult(kind: .ipa, detail: "ipa-zip-archive")
                }
                if lowerExt == "ipsw" {
                    return SniffResult(kind: .zip, detail: "ipsw-zip-archive")
                }
                return SniffResult(kind: .zip, detail: "zip-archive")
            }

            // 2. Mach-O Thin 64-bit / 32-bit
            if magicBE == 0xFEED_FACF || magicBE == 0xCFFA_EDFE {
                if effectiveSize >= 32 {
                    return SniffResult(kind: .machOThin, detail: "macho-thin-64")
                }
            }
            if magicBE == 0xFEED_FACE || magicBE == 0xCEFA_EDFE {
                if effectiveSize >= 28 {
                    return SniffResult(kind: .machOThin, detail: "macho-thin-32")
                }
            }

            // 3. Mach-O Universal FAT / FAT64 vs Java `.class` (`0xCAFEBABE`)
            if magicBE == 0xCAFE_BABE || magicBE == 0xBEBA_FECA {
                let bigEndian = (magicBE == 0xCAFE_BABE)
                if isValidFatHeader(data: normalized, totalSize: effectiveSize, is64: false, bigEndian: bigEndian) {
                    return SniffResult(kind: .machOFat, detail: "macho-fat-32")
                }
                if magicBE == 0xCAFE_BABE, isLikelyJavaClass(data: normalized) {
                    return SniffResult(kind: .unknown, detail: "java-class-bytecode")
                }
            }
            if magicBE == 0xCAFE_BABF || magicBE == 0xBFBA_FECA {
                let bigEndian = (magicBE == 0xCAFE_BABF)
                if isValidFatHeader(data: normalized, totalSize: effectiveSize, is64: true, bigEndian: bigEndian) {
                    return SniffResult(kind: .machOFat, detail: "macho-fat-64")
                }
            }
        }

        // 4. Unix static archive (`!<arch>\n`)
        if let prefix8 = normalized.rivetSlice(offset: 0, count: 8) {
            if prefix8 == Data("!<arch>\n".utf8) {
                return SniffResult(kind: .staticArchive, detail: "unix-ar-archive")
            }
            // 5. Binary property list (`bplist00`)
            if prefix8 == Data("bplist00".utf8) {
                if isFirmwareManifestName(lowerName) {
                    return SniffResult(kind: .firmwareManifest, detail: "binary-firmware-manifest")
                }
                return SniffResult(kind: .plist, detail: "binary-plist")
            }
        }

        // 6. Text-based structures (XML plist, Firmware manifest, JSON `.ips` crash report)
        if let text = decodeTrimmedPrefix(normalized) {
            if text.hasPrefix("<?xml") || text.hasPrefix("<plist") {
                if text.contains("<plist") || lowerExt == "plist" || lowerExt == "xcprivacy" {
                    if isFirmwareManifestName(lowerName)
                        || text.contains("<key>BuildIdentities</key>")
                        || text.contains("<key>SupportedProductTypes</key>") {
                        return SniffResult(kind: .firmwareManifest, detail: "xml-firmware-manifest")
                    }
                    return SniffResult(kind: .plist, detail: "xml-plist")
                }
            }

            if text.hasPrefix("{") {
                let hasIPSKeys = text.contains("\"bug_type\"")
                    || (text.contains("\"incident_id\"") && (text.contains("\"app_name\"") || text.contains("\"procName\"")))
                    || (text.contains("\"os_version\"") && text.contains("\"app_name\""))
                if lowerExt == "ips" || hasIPSKeys {
                    return SniffResult(kind: .crashReportIPS, detail: "json-ips-crash-report")
                }
            }
        }

        if lowerExt == "plist" || lowerExt == "xcprivacy" {
            return SniffResult(kind: .plist, detail: "extension-plist", certainty: .inferred)
        }
        if lowerExt == "ips" {
            return SniffResult(kind: .crashReportIPS, detail: "extension-ips", certainty: .inferred)
        }

        return SniffResult(kind: .unknown, detail: "unrecognized-format", certainty: .inferred)
    }

    // MARK: - Private Helpers

    private static func sniffDirectory(at url: URL) -> SniffResult {
        let lowerExt = url.pathExtension.lowercased()
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []

        if contents.contains("Package.swift")
            || contents.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") })
            || contents.contains("Sources") {
            return SniffResult(kind: .sourceTree, detail: "swift-or-xcode-source-tree")
        }

        if lowerExt == "app" {
            return SniffResult(kind: .unknown, detail: "app-bundle-directory")
        }
        if lowerExt == "dsym" {
            return SniffResult(kind: .unknown, detail: "dsym-bundle-directory")
        }

        let hasSourceFile = contents.contains { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return ext == "swift" || ext == "c" || ext == "m" || ext == "mm" || ext == "h"
        }
        if hasSourceFile {
            return SniffResult(kind: .sourceTree, detail: "source-file-directory")
        }

        return SniffResult(kind: .sourceTree, detail: "directory", certainty: .inferred)
    }

    private static func isValidFatHeader(
        data: Data,
        totalSize: UInt64,
        is64: Bool,
        bigEndian: Bool
    ) -> Bool {
        guard let nfatArch = data.rivetReadUInt32(at: 4, bigEndian: bigEndian) else {
            return false
        }
        guard nfatArch >= 1, nfatArch <= 30 else {
            return false
        }

        let entrySize: UInt64 = is64 ? 32 : 20
        let (tableBytes, mulOverflow) = UInt64(nfatArch).multipliedReportingOverflow(by: entrySize)
        guard !mulOverflow else { return false }
        let (headerEnd, addOverflow) = UInt64(8).addingReportingOverflow(tableBytes)
        guard !addOverflow, headerEnd <= totalSize else { return false }

        if is64 {
            guard let sliceOffset = data.rivetReadUInt64(at: 16, bigEndian: bigEndian),
                  let sliceSize = data.rivetReadUInt64(at: 24, bigEndian: bigEndian) else {
                return false
            }
            // Reject FAT64 bit-63 set (negative signed off_t / malformed huge offset or size)
            guard (sliceOffset & (UInt64(1) << 63)) == 0,
                  (sliceSize & (UInt64(1) << 63)) == 0 else {
                return false
            }
            let (sliceEnd, endOverflow) = sliceOffset.addingReportingOverflow(sliceSize)
            return !endOverflow && sliceOffset >= headerEnd && sliceSize >= 28 && sliceEnd <= totalSize
        } else {
            guard let sliceOffset = data.rivetReadUInt32(at: 16, bigEndian: bigEndian),
                  let sliceSize = data.rivetReadUInt32(at: 20, bigEndian: bigEndian) else {
                return false
            }
            let (sliceEnd, endOverflow) = UInt64(sliceOffset).addingReportingOverflow(UInt64(sliceSize))
            return !endOverflow && UInt64(sliceOffset) >= headerEnd && sliceSize >= 28 && sliceEnd <= totalSize
        }
    }

    private static func isLikelyJavaClass(data: Data) -> Bool {
        guard let majorVersion = data.rivetReadUInt16(at: 6, bigEndian: true) else {
            return false
        }
        return majorVersion >= 45
    }

    private static func isFirmwareManifestName(_ lowerName: String) -> Bool {
        lowerName == "buildmanifest.plist" || lowerName == "restore.plist"
    }

    private static func decodeTrimmedPrefix(_ data: Data) -> String? {
        let clampedCount = min(data.count, sniffReadBytes)
        guard clampedCount > 0, var slice = data.rivetSlice(offset: 0, count: clampedCount) else {
            return nil
        }
        if slice.count >= 3,
           slice.rivetReadUInt8(at: 0) == 0xEF,
           slice.rivetReadUInt8(at: 1) == 0xBB,
           slice.rivetReadUInt8(at: 2) == 0xBF,
           let stripped = slice.rivetSlice(offset: 3, count: slice.count - 3) {
            slice = stripped
        }
        let decoded = String(decoding: slice, as: UTF8.self)
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
