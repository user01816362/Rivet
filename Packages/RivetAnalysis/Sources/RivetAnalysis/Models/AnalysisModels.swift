import Foundation
import RivetCore

/// Shared constants for `RivetAnalysis`.
public enum RivetAnalysisConstants {
    public static let parserVersion = "rivet-analysis/1.0"
}

/// Structural classification of an inspected file or artifact.
public enum ArtifactFileKind: String, CaseIterable, Codable, Hashable, Sendable {
    case ipa
    case zip
    case machOThin
    case machOFat
    case staticArchive
    case plist
    case crashReportIPS
    case firmwareManifest
    case sourceTree
    case unknown
}

/// Domain errors thrown by `RivetAnalysis` parsers, archive readers, search indexes, and exporters.
public enum RivetAnalysisError: Error, LocalizedError, Equatable, Sendable {
    // Archive / ZIP errors
    case notAZipArchive(path: String)
    case malformedZipArchive(reason: String)
    case zipEntryCountExceeded(count: Int, limit: Int)
    case zipExpandedSizeExceeded(expandedBytes: UInt64, limit: UInt64)
    case zipCompressionRatioExceeded(path: String, ratio: Double, limit: Double)
    case zipUnsupportedCompressionMethod(path: String, method: UInt16)
    case zipEncryptedEntry(path: String)
    case zipEntryTooLarge(path: String, size: UInt64, limit: Int)
    case zipEntryNotFound(path: String)
    case zipCRCMismatch(path: String, expected: UInt32, actual: UInt32)
    case unsafeArchivePath(path: String)
    case zipSymlinkEntry(path: String)
    case decompressionFailed(path: String, reason: String)
    case invalidStaticArchive(reason: String)

    // Mach-O parsing errors
    case invalidMachOMagic(magic: UInt32)
    case malformedMachO(reason: String)
    case truncatedMachO(context: String)
    case unsupportedMachOFormat(reason: String)
    case arithmeticOverflow(context: String)

    // Inventory & sniffing errors
    case unsupportedArtifact(path: String, reason: String)
    case invalidPropertyList(path: String, reason: String)
    case invalidProvisioningProfile(reason: String)
    case invalidPattern(reason: String)

    // Search index errors
    case sqliteError(operation: String, code: Int32, message: String)
    case indexBuildFailed(reason: String)

    // Crash report & firmware manifest errors
    case invalidCrashReport(reason: String)
    case invalidFirmwareManifest(reason: String)

    // Export & handoff errors
    case exportFailed(path: String, reason: String)
    case handoffVerificationFailed(expectedDigest: String, actualDigest: String)

    public var structured: RivetStructuredError {
        switch self {
        case .notAZipArchive(let path):
            return RivetStructuredError(
                code: "analysis.zip.not-zip",
                stage: "zip-parse",
                message: "File '\(path)' is not a valid ZIP archive.",
                nextAction: "Verify the file magic bytes and archive integrity."
            )
        case .malformedZipArchive(let reason):
            return RivetStructuredError(
                code: "analysis.zip.malformed",
                stage: "zip-parse",
                message: "Malformed ZIP archive: \(reason).",
                nextAction: "Re-export or verify the archive was not truncated."
            )
        case .zipEntryCountExceeded(let count, let limit):
            return RivetStructuredError(
                code: "analysis.zip.entry-limit",
                stage: "zip-safety",
                message: "ZIP archive declares \(count) entries, exceeding safety limit \(limit).",
                nextAction: "Inspect only trusted archives within the entry count cap."
            )
        case .zipExpandedSizeExceeded(let expandedBytes, let limit):
            return RivetStructuredError(
                code: "analysis.zip.expanded-size-limit",
                stage: "zip-safety",
                message: "ZIP expanded size \(expandedBytes) bytes exceeds safety limit \(limit) bytes.",
                nextAction: "Reject oversized or zip-bomb archives."
            )
        case .zipCompressionRatioExceeded(let path, let ratio, let limit):
            return RivetStructuredError(
                code: "analysis.zip.ratio-limit",
                stage: "zip-safety",
                message: "Entry '\(path)' compression ratio \(String(format: "%.1f", ratio))x exceeds limit \(String(format: "%.1f", limit))x.",
                nextAction: "Reject suspicious high-ratio zip-bomb entries."
            )
        case .zipUnsupportedCompressionMethod(let path, let method):
            return RivetStructuredError(
                code: "analysis.zip.unsupported-method",
                stage: "zip-read",
                message: "Entry '\(path)' uses unsupported ZIP compression method \(method).",
                nextAction: "Only stored (0) and DEFLATE (8) entries are supported."
            )
        case .zipEncryptedEntry(let path):
            return RivetStructuredError(
                code: "analysis.zip.encrypted-entry",
                stage: "zip-read",
                message: "Entry '\(path)' is encrypted and cannot be extracted without decryption.",
                nextAction: "Inspect unencrypted metadata or provide an unencrypted owned build."
            )
        case .zipEntryTooLarge(let path, let size, let limit):
            return RivetStructuredError(
                code: "analysis.zip.entry-too-large",
                stage: "zip-read",
                message: "Entry '\(path)' size \(size) bytes exceeds read limit \(limit) bytes.",
                nextAction: "Inspect entry metadata without loading the full payload into memory."
            )
        case .zipEntryNotFound(let path):
            return RivetStructuredError(
                code: "analysis.zip.entry-not-found",
                stage: "zip-read",
                message: "Entry '\(path)' was not found in the archive.",
                nextAction: "Check the archive entry listing for the exact relative path."
            )
        case .zipCRCMismatch(let path, let expected, let actual):
            return RivetStructuredError(
                code: "analysis.zip.crc-mismatch",
                stage: "zip-read",
                message: "CRC-32 mismatch for '\(path)': expected 0x\(String(expected, radix: 16)), got 0x\(String(actual, radix: 16)).",
                nextAction: "Verify the archive was not corrupted in transit."
            )
        case .unsafeArchivePath(let path):
            return RivetStructuredError(
                code: "analysis.zip.unsafe-path",
                stage: "zip-safety",
                message: "Rejected unsafe archive entry path '\(path)'.",
                nextAction: "Archive entries must be clean relative paths without '..', leading '/', or '\\'."
            )
        case .zipSymlinkEntry(let path):
            return RivetStructuredError(
                code: "analysis.zip.symlink-entry",
                stage: "zip-safety",
                message: "Rejected symbolic link entry '\(path)' during archive extraction.",
                nextAction: "Symlink entries are never extracted or followed."
            )
        case .decompressionFailed(let path, let reason):
            return RivetStructuredError(
                code: "analysis.zip.decompression-failed",
                stage: "zip-read",
                message: "Failed to decompress '\(path)': \(reason).",
                nextAction: "Confirm the entry contains a valid raw DEFLATE stream."
            )
        case .invalidStaticArchive(let reason):
            return RivetStructuredError(
                code: "analysis.ar.invalid",
                stage: "static-archive-parse",
                message: "Invalid BSD static archive (.a): \(reason).",
                nextAction: "Provide a valid Unix ar archive starting with '!<arch>\\n'."
            )
        case .invalidMachOMagic(let magic):
            return RivetStructuredError(
                code: "analysis.macho.invalid-magic",
                stage: "macho-parse",
                message: "Unrecognized Mach-O magic value 0x\(String(magic, radix: 16, uppercase: true)).",
                nextAction: "Provide a valid 64-bit thin or Universal FAT Mach-O binary."
            )
        case .malformedMachO(let reason):
            return RivetStructuredError(
                code: "analysis.macho.malformed",
                stage: "macho-parse",
                message: "Malformed Mach-O structure: \(reason).",
                nextAction: "Inspect load command headers and slice bounds."
            )
        case .truncatedMachO(let context):
            return RivetStructuredError(
                code: "analysis.macho.truncated",
                stage: "macho-parse",
                message: "Truncated Mach-O data while reading \(context).",
                nextAction: "Verify the binary file is complete."
            )
        case .unsupportedMachOFormat(let reason):
            return RivetStructuredError(
                code: "analysis.macho.unsupported",
                stage: "macho-parse",
                message: "Unsupported Mach-O format: \(reason).",
                nextAction: "Provide a 64-bit Mach-O binary slice."
            )
        case .arithmeticOverflow(let context):
            return RivetStructuredError(
                code: "analysis.overflow",
                stage: "bounds-check",
                message: "Integer overflow while evaluating \(context).",
                nextAction: "Treat the input binary header or table as malformed."
            )
        case .unsupportedArtifact(let path, let reason):
            return RivetStructuredError(
                code: "analysis.inventory.unsupported",
                stage: "inventory",
                message: "Cannot analyze '\(path)': \(reason).",
                nextAction: "Supply an .ipa, .zip, .app bundle directory, or Mach-O binary."
            )
        case .invalidPropertyList(let path, let reason):
            return RivetStructuredError(
                code: "analysis.plist.invalid",
                stage: "plist-parse",
                message: "Failed to parse property list '\(path)': \(reason).",
                nextAction: "Check property list XML or binary syntax."
            )
        case .invalidProvisioningProfile(let reason):
            return RivetStructuredError(
                code: "analysis.provisioning.invalid",
                stage: "provisioning-parse",
                message: "Failed to parse .mobileprovision profile: \(reason).",
                nextAction: "Verify the file contains a CMS-wrapped Apple XML property list."
            )
        case .invalidPattern(let reason):
            return RivetStructuredError(
                code: "analysis.pattern.invalid",
                stage: "pattern-scan",
                message: "Invalid hex pattern: \(reason).",
                nextAction: "Provide space-separated hex bytes or '??' wildcards."
            )
        case .sqliteError(let operation, let code, let message):
            return RivetStructuredError(
                code: "analysis.search.sqlite",
                stage: "search-index",
                message: "SQLite \(operation) failed (code \(code)): \(message).",
                nextAction: "Rebuild the index from all.jsonl or use streaming JSONL fallback."
            )
        case .indexBuildFailed(let reason):
            return RivetStructuredError(
                code: "analysis.search.build-failed",
                stage: "search-index",
                message: "Failed to build search index: \(reason).",
                nextAction: "Check available disk space; canonical all.jsonl remains preserved."
            )
        case .invalidCrashReport(let reason):
            return RivetStructuredError(
                code: "analysis.crash.invalid",
                stage: "crash-parse",
                message: "Invalid .ips crash report: \(reason).",
                nextAction: "Provide a JSON-formatted Apple .ips crash log."
            )
        case .invalidFirmwareManifest(let reason):
            return RivetStructuredError(
                code: "analysis.firmware.invalid",
                stage: "firmware-parse",
                message: "Invalid firmware manifest: \(reason).",
                nextAction: "Provide a valid BuildManifest.plist or firmware metadata plist."
            )
        case .exportFailed(let path, let reason):
            return RivetStructuredError(
                code: "analysis.export.failed",
                stage: "export",
                message: "Export failed at '\(path)': \(reason).",
                nextAction: "Verify destination directory permissions and available disk space."
            )
        case .handoffVerificationFailed(let expectedDigest, let actualDigest):
            return RivetStructuredError(
                code: "analysis.handoff.digest-mismatch",
                stage: "vela-handoff",
                message: "Handoff artifact SHA-256 mismatch: expected \(expectedDigest), got \(actualDigest).",
                nextAction: "Retry export to a clean destination directory."
            )
        }
    }

    public var errorDescription: String? {
        structured.message
    }

    public var recoverySuggestion: String? {
        structured.nextAction
    }
}
