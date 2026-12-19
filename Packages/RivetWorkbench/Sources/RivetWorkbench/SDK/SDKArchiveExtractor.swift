import Darwin
import Foundation
import RivetCore

/// Supported local SDK archive and directory formats.
public enum SDKArchiveFormat: String, Codable, Equatable, Hashable, Sendable {
    case zip
    case tarXZ
    case tarGZ
    case tar
    case directory
}

/// Errors thrown while extracting or copying a local SDK archive/directory.
public enum SDKArchiveExtractionError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedFormat(String)
    case corruptArchive(String)
    case unsafeEntryPath(String)
    case escapingSymlink(path: String, target: String)
    case extractionLimitExceeded(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let desc):
            return "Unsupported SDK archive format: \(desc)"
        case .corruptArchive(let reason):
            return "Corrupt SDK archive: \(reason)"
        case .unsafeEntryPath(let path):
            return "Rejected unsafe archive path '\(path)' (path traversal or absolute path)."
        case .escapingSymlink(let path, let target):
            return "Rejected symlink '\(path)' -> '\(target)' escaping staging root."
        case .extractionLimitExceeded(let reason):
            return "Archive extraction safety limit exceeded: \(reason)"
        case .ioFailed(let reason):
            return "Archive extraction I/O failed: \(reason)"
        }
    }
}

/// Result summary returned after safely extracting an archive or copying an `.sdk` directory.
public struct SDKArchiveExtractionResult: Equatable, Sendable {
    public let format: SDKArchiveFormat
    public let extractedFileCount: Int
    public let extractedSymlinkCount: Int
    public let totalExtractedBytes: UInt64

    public init(
        format: SDKArchiveFormat,
        extractedFileCount: Int,
        extractedSymlinkCount: Int,
        totalExtractedBytes: UInt64
    ) {
        self.format = format
        self.extractedFileCount = extractedFileCount
        self.extractedSymlinkCount = extractedSymlinkCount
        self.totalExtractedBytes = totalExtractedBytes
    }
}

/// Safely extracts `.zip`/`.sdk.zip`, `.tar.xz`/`.txz`, `.tar.gz`/`.tgz`, `.tar`, or copies
/// `.sdk` folders into a staging directory while enforcing strict path and symlink containment.
public enum SDKArchiveExtractor: Sendable {
    internal static let maxEntries = 200_000
    internal static let maxTotalExtractedBytes: UInt64 = 4 * 1024 * 1024 * 1024

    /// Detects the archive format from directory state, filename extension, and magic bytes.
    public static func detectFormat(at url: URL) throws -> SDKArchiveFormat {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw SDKArchiveExtractionError.ioFailed("Source does not exist at '\(url.path)'.")
        }
        if isDir.boolValue {
            return .directory
        }

        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.xz") || name.hasSuffix(".txz") { return .tarXZ }
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") { return .tarGZ }
        if name.hasSuffix(".zip") { return .zip }
        if name.hasSuffix(".tar") { return .tar }

        let reader = try BoundedFileReader(url: url)
        let header = try reader.readUpTo(offset: 0, maxCount: 264)
        let bytes = Array(header)
        if bytes.count >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && (bytes[2] == 0x03 || bytes[2] == 0x05) {
            return .zip
        }
        if bytes.count >= 6 && bytes[0] == 0xFD && bytes[1] == 0x37 && bytes[2] == 0x7A
            && bytes[3] == 0x58 && bytes[4] == 0x5A && bytes[5] == 0x00 {
            return .tarXZ
        }
        if bytes.count >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B {
            return .tarGZ
        }
        if bytes.count >= 262 && Array(bytes[257..<262]) == Array("ustar".utf8) {
            return .tar
        }
        throw SDKArchiveExtractionError.unsupportedFormat(url.lastPathComponent)
    }

    /// Extracts an archive or safely clones/copies a directory into `destinationRoot`.
    public static func extract(
        from sourceURL: URL,
        to destinationRoot: URL,
        onProgress: (@Sendable (Int, UInt64) -> Void)? = nil
    ) throws -> SDKArchiveExtractionResult {
        try Task.checkCancellation()
        let format = try detectFormat(at: sourceURL)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let canonicalRoot = destinationRoot.resolvingSymlinksInPath()

        switch format {
        case .directory:
            return try copyDirectorySafely(from: sourceURL, to: canonicalRoot, onProgress: onProgress)
        case .zip:
            return try SDKArchiveFormatReaders.extractZip(from: sourceURL, to: canonicalRoot, onProgress: onProgress)
        case .tar:
            return try SDKArchiveFormatReaders.extractTar(from: sourceURL, compression: nil, to: canonicalRoot, onProgress: onProgress)
        case .tarXZ:
            return try SDKArchiveFormatReaders.extractTar(from: sourceURL, compression: .xz, to: canonicalRoot, onProgress: onProgress)
        case .tarGZ:
            return try SDKArchiveFormatReaders.extractTar(from: sourceURL, compression: .gzip, to: canonicalRoot, onProgress: onProgress)
        }
    }

    // MARK: - Path & Symlink Containment Guards

    /// Normalizes a raw archive entry path (stripping harmless leading `./` and trailing `/`),
    /// returning `nil` for root-only `.` entries, and throwing `.unsafeEntryPath` on any traversal,
    /// absolute path, backslash, NUL byte, or unsafe component.
    internal static func sanitizeArchiveEntryPath(_ rawPath: String) throws -> String? {
        guard !rawPath.utf8.contains(0), !rawPath.contains("\\") else {
            throw SDKArchiveExtractionError.unsafeEntryPath(rawPath)
        }
        guard !rawPath.hasPrefix("/") else {
            throw SDKArchiveExtractionError.unsafeEntryPath(rawPath)
        }

        var working = rawPath
        while working.hasPrefix("./") {
            working.removeFirst(2)
        }
        while working.hasSuffix("/") {
            working.removeLast()
        }
        if working.isEmpty || working == "." {
            return nil
        }

        let segments = working.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var cleaned: [String] = []
        cleaned.reserveCapacity(segments.count)
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." || !SafePath.isSafeSingleComponent(seg) {
                throw SDKArchiveExtractionError.unsafeEntryPath(rawPath)
            }
            cleaned.append(seg)
        }
        return cleaned.joined(separator: "/")
    }

    /// Validates that a relative symlink target from `entryPath` stays strictly inside staging root.
    internal static func validateRelativeSymlink(entryPath: String, target: String) throws {
        guard !target.isEmpty,
              !target.hasPrefix("/"),
              !target.hasPrefix("\\"),
              !target.contains("\\"),
              !target.utf8.contains(0) else {
            throw SDKArchiveExtractionError.escapingSymlink(path: entryPath, target: target)
        }

        var stack = entryPath.split(separator: "/").map(String.init)
        if !stack.isEmpty { stack.removeLast() }

        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if stack.isEmpty {
                    throw SDKArchiveExtractionError.escapingSymlink(path: entryPath, target: target)
                }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
    }

    /// Resolves `sanitizedPath` inside `canonicalRoot` ensuring no existing symlink parent escapes root.
    internal static func resolveContainedDestination(
        _ sanitizedPath: String,
        inside canonicalRoot: URL
    ) throws -> URL {
        do {
            return try SafePath.resolve(relativePath: sanitizedPath, inside: canonicalRoot)
        } catch {
            throw SDKArchiveExtractionError.unsafeEntryPath(sanitizedPath)
        }
    }

    /// Creates a validated internal relative symlink at `destination` without following existing links.
    internal static func createSafeSymlink(
        entryPath: String,
        target: String,
        inside canonicalRoot: URL
    ) throws {
        try validateRelativeSymlink(entryPath: entryPath, target: target)
        let dest = try resolveContainedDestination(entryPath, inside: canonicalRoot)
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var st = stat()
        if dest.path.withCString({ Darwin.lstat($0, &st) }) == 0 {
            try fm.removeItem(at: dest)
        }
        try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: target)
    }

    // MARK: - Safe Directory Copy

    private static func copyDirectorySafely(
        from sourceDir: URL,
        to destinationRoot: URL,
        onProgress: (@Sendable (Int, UInt64) -> Void)?
    ) throws -> SDKArchiveExtractionResult {
        let fm = FileManager.default
        let destFolderName = SafePath.sanitizedFilename(sourceDir.lastPathComponent, fallback: "SDK.sdk")
        let targetRoot = try resolveContainedDestination(destFolderName, inside: destinationRoot)
        try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)

        var fileCount = 0
        var symlinkCount = 0
        var totalBytes: UInt64 = 0

        func walk(src: URL, relativePrefix: String) throws {
            try Task.checkCancellation()
            let children = try fm.contentsOfDirectory(atPath: src.path)
            for name in children {
                guard SafePath.isSafeSingleComponent(name) else {
                    throw SDKArchiveExtractionError.unsafeEntryPath(name)
                }
                let srcChild = src.appendingPathComponent(name)
                let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"

                var st = stat()
                guard srcChild.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
                let fileType = st.st_mode & S_IFMT

                if fileType == S_IFLNK {
                    let target = try fm.destinationOfSymbolicLink(atPath: srcChild.path)
                    try createSafeSymlink(entryPath: relPath, target: target, inside: targetRoot)
                    symlinkCount += 1
                } else if fileType == S_IFDIR {
                    let dstDir = try resolveContainedDestination(relPath, inside: targetRoot)
                    try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                    try walk(src: srcChild, relativePrefix: relPath)
                } else if fileType == S_IFREG {
                    let dstFile = try resolveContainedDestination(relPath, inside: targetRoot)
                    try fm.createDirectory(at: dstFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                    _ = try APFSStorageHelper.cloneOrCopy(from: srcChild, to: dstFile)
                    fileCount += 1
                    let size = st.st_size > 0 ? UInt64(st.st_size) : 0
                    totalBytes = totalBytes.addingReportingOverflow(size).partialValue
                    if totalBytes > maxTotalExtractedBytes || (fileCount + symlinkCount) > maxEntries {
                        throw SDKArchiveExtractionError.extractionLimitExceeded("Directory exceeds SDK extraction cap.")
                    }
                    if fileCount % 64 == 0 {
                        onProgress?(fileCount, totalBytes)
                    }
                }
            }
        }

        try walk(src: sourceDir, relativePrefix: "")
        onProgress?(fileCount, totalBytes)
        return SDKArchiveExtractionResult(
            format: .directory,
            extractedFileCount: fileCount,
            extractedSymlinkCount: symlinkCount,
            totalExtractedBytes: totalBytes
        )
    }
}
