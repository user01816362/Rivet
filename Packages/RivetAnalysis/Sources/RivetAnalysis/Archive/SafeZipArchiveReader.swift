import Foundation
import RivetCore

/// Pure-Swift bounded ZIP reader enforcing path-traversal checks, zip-bomb caps,
/// overflow-safe offset math, and non-crashing encrypted entry detection.
public final class SafeZipArchiveReader: Sendable {
    public let reader: BoundedFileReader
    public let limits: ZipSafetyLimits

    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let centralDirSignature: UInt32 = 0x0201_4B50
    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let maxEOCDSearchWindow = 65_557 // 22 + 65,535 max comment

    public init(url: URL, limits: ZipSafetyLimits = .default) throws {
        self.reader = try BoundedFileReader(url: url)
        self.limits = limits
    }

    public init(reader: BoundedFileReader, limits: ZipSafetyLimits = .default) {
        self.reader = reader
        self.limits = limits
    }

    /// Parses the central directory without decompressing entries, enforcing entry count,
    /// expanded size, compression ratio, and `SafePath` traversal checks.
    public func listEntries() throws -> ZipArchiveListing {
        guard reader.fileSize >= 22 else {
            throw RivetAnalysisError.notAZipArchive(path: reader.url.path)
        }

        let directoryInfo = try locateCentralDirectory()
        guard directoryInfo.entryCount <= UInt64(limits.maxEntryCount) else {
            throw RivetAnalysisError.zipEntryCountExceeded(
                count: Int(min(directoryInfo.entryCount, UInt64(Int.max))),
                limit: limits.maxEntryCount
            )
        }

        let (cdEnd, cdOverflow) = directoryInfo.offset.addingReportingOverflow(directoryInfo.size)
        guard !cdOverflow, cdEnd <= reader.fileSize else {
            throw RivetAnalysisError.malformedZipArchive(reason: "central directory exceeds file size")
        }

        var entries: [ZipEntryRecord] = []
        entries.reserveCapacity(min(Int(directoryInfo.entryCount), 1024))
        var seenPaths: Set<String> = []
        seenPaths.reserveCapacity(min(Int(directoryInfo.entryCount), 1024))
        var warnings: [AnalysisWarning] = []
        var totalCompressed: UInt64 = 0
        var totalExpanded: UInt64 = 0

        var cursor = directoryInfo.offset
        var parsedCount: UInt64 = 0

        while parsedCount < directoryInfo.entryCount {
            let (headerEnd, hdrOverflow) = cursor.addingReportingOverflow(46)
            guard !hdrOverflow, headerEnd <= cdEnd else {
                throw RivetAnalysisError.malformedZipArchive(reason: "truncated central directory header")
            }

            let fixed = try reader.readData(offset: cursor, count: 46)
            guard fixed.rivetReadUInt32(at: 0) == Self.centralDirSignature else {
                throw RivetAnalysisError.malformedZipArchive(reason: "invalid central directory signature at \(cursor)")
            }

            let flags = fixed.rivetReadUInt16(at: 8) ?? 0
            let method = fixed.rivetReadUInt16(at: 10) ?? 0
            let crc32 = fixed.rivetReadUInt32(at: 16) ?? 0
            let comp32 = fixed.rivetReadUInt32(at: 20) ?? 0
            let uncomp32 = fixed.rivetReadUInt32(at: 24) ?? 0
            let nameLen = Int(fixed.rivetReadUInt16(at: 28) ?? 0)
            let extraLen = Int(fixed.rivetReadUInt16(at: 30) ?? 0)
            let commentLen = Int(fixed.rivetReadUInt16(at: 32) ?? 0)
            let externalAttr = fixed.rivetReadUInt32(at: 38) ?? 0
            let localOff32 = fixed.rivetReadUInt32(at: 42) ?? 0

            let variableLen = nameLen + extraLen + commentLen
            let (nextCursor, nextOverflow) = headerEnd.addingReportingOverflow(UInt64(variableLen))
            guard !nextOverflow, nextCursor <= cdEnd else {
                throw RivetAnalysisError.malformedZipArchive(reason: "central directory variable fields out of bounds")
            }

            let nameData = try reader.readData(offset: headerEnd, count: nameLen)
            let rawPath = String(decoding: nameData, as: UTF8.self)
            let cleanPath = try Self.validateArchivePath(rawPath)

            var compressedSize = UInt64(comp32)
            var uncompressedSize = UInt64(uncomp32)
            var localHeaderOffset = UInt64(localOff32)

            if extraLen > 0, (comp32 == UInt32.max || uncomp32 == UInt32.max || localOff32 == UInt32.max) {
                let extraData = try reader.readData(offset: headerEnd + UInt64(nameLen), count: extraLen)
                ZipInflateHelper.parseZip64ExtraField(
                    extraData,
                    uncompressedSize: &uncompressedSize,
                    compressedSize: &compressedSize,
                    localHeaderOffset: &localHeaderOffset,
                    needUncompressed: uncomp32 == UInt32.max,
                    needCompressed: comp32 == UInt32.max,
                    needOffset: localOff32 == UInt32.max
                )
            }

            guard localHeaderOffset < reader.fileSize else {
                throw RivetAnalysisError.malformedZipArchive(reason: "local header offset out of bounds for '\(cleanPath)'")
            }

            let isEncrypted = (flags & 0x0001) != 0
            let isDirectory = rawPath.hasSuffix("/")

            let (nextExpanded, expOverflow) = totalExpanded.addingReportingOverflow(uncompressedSize)
            if expOverflow || nextExpanded > limits.maxExpandedBytes {
                throw RivetAnalysisError.zipExpandedSizeExceeded(
                    expandedBytes: expOverflow ? UInt64.max : nextExpanded,
                    limit: limits.maxExpandedBytes
                )
            }
            totalExpanded = nextExpanded

            let (nextComp, compOverflow) = totalCompressed.addingReportingOverflow(compressedSize)
            totalCompressed = compOverflow ? UInt64.max : nextComp

            if !isEncrypted, method != 0, uncompressedSize > 0 {
                try ZipInflateHelper.verifyCompressionRatio(
                    path: cleanPath,
                    compressed: compressedSize,
                    uncompressed: uncompressedSize,
                    limit: limits.maxCompressionRatio
                )
            }

            let record = ZipEntryRecord(
                path: cleanPath,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                compressionMethod: method,
                crc32: crc32,
                isEncrypted: isEncrypted,
                isDirectory: isDirectory,
                localHeaderOffset: localHeaderOffset,
                externalAttributes: externalAttr,
                generalPurposeFlags: flags
            )
            entries.append(record)

            if !seenPaths.insert(cleanPath).inserted {
                warnings.append(
                    AnalysisWarning(
                        code: "zip.duplicate-entry",
                        relativePath: cleanPath,
                        message: "ZIP central directory contains duplicate entry path '\(cleanPath)'."
                    )
                )
            }

            if isEncrypted {
                warnings.append(
                    AnalysisWarning(
                        code: "zip.encrypted-entry",
                        relativePath: cleanPath,
                        message: "ZIP entry '\(cleanPath)' has general-purpose encryption bit set; skipping extraction.",
                        isEncryptionBoundary: true
                    )
                )
            }
            if record.isSymlink {
                warnings.append(
                    AnalysisWarning(
                        code: "zip.symlink-entry",
                        relativePath: cleanPath,
                        message: "ZIP entry '\(cleanPath)' is marked as a symbolic link and will not be followed.",
                        isEncryptionBoundary: false
                    )
                )
            }

            cursor = nextCursor
            parsedCount += 1
        }

        return ZipArchiveListing(
            entries: entries,
            warnings: warnings,
            totalCompressedBytes: totalCompressed,
            totalUncompressedBytes: totalExpanded
        )
    }

    /// Reads and verifies a single entry's uncompressed bytes with a strict `maxBytes` cap.
    public func readEntry(_ entry: ZipEntryRecord, maxBytes: Int = 16 * 1024 * 1024) throws -> Data {
        guard maxBytes >= 0 else {
            throw RivetAnalysisError.zipEntryTooLarge(path: entry.path, size: entry.uncompressedSize, limit: maxBytes)
        }
        guard !entry.isEncrypted else {
            throw RivetAnalysisError.zipEncryptedEntry(path: entry.path)
        }
        guard !entry.isSymlink else {
            throw RivetAnalysisError.zipSymlinkEntry(path: entry.path)
        }
        if entry.isDirectory {
            return Data()
        }
        guard entry.uncompressedSize <= UInt64(maxBytes) else {
            throw RivetAnalysisError.zipEntryTooLarge(path: entry.path, size: entry.uncompressedSize, limit: maxBytes)
        }
        guard entry.uncompressedSize <= limits.maxExpandedBytes else {
            throw RivetAnalysisError.zipExpandedSizeExceeded(
                expandedBytes: entry.uncompressedSize,
                limit: limits.maxExpandedBytes
            )
        }

        let (dataOffset, localFlags) = try ZipStreamingExtractor.resolveLocalDataOffset(
            reader: reader,
            for: entry
        )

        guard entry.compressedSize <= UInt64(BoundedFileReader.maxSingleReadBytes) else {
            throw RivetAnalysisError.zipEntryTooLarge(
                path: entry.path,
                size: entry.compressedSize,
                limit: BoundedFileReader.maxSingleReadBytes
            )
        }

        let rawPayload = try reader.readData(offset: dataOffset, count: Int(entry.compressedSize))
        let output: Data
        switch entry.compressionMethod {
        case 0:
            guard rawPayload.count <= maxBytes else {
                throw RivetAnalysisError.zipEntryTooLarge(
                    path: entry.path,
                    size: UInt64(rawPayload.count),
                    limit: maxBytes
                )
            }
            output = rawPayload
        case 8:
            output = try ZipInflateHelper.inflateBounded(
                rawPayload,
                path: entry.path,
                maxBytes: maxBytes,
                compressedBytes: entry.compressedSize,
                limits: limits
            )
        default:
            throw RivetAnalysisError.zipUnsupportedCompressionMethod(
                path: entry.path,
                method: entry.compressionMethod
            )
        }

        let actualCRC = MinimalZipBuilder.crc32(output)
        let hasUnpatchedDataDescriptor = (((entry.generalPurposeFlags | localFlags) & 0x0008) != 0) && entry.crc32 == 0
        if !hasUnpatchedDataDescriptor && actualCRC != entry.crc32 {
            throw RivetAnalysisError.zipCRCMismatch(
                path: entry.path,
                expected: entry.crc32,
                actual: actualCRC
            )
        }
        return output
    }

    /// Streams a single ZIP entry directly to `destinationURL` in bounded 64 KiB chunks with
    /// incremental CRC-32 verification, enabling low-RAM inspection of 50–500 MiB IPA Mach-O binaries.
    public func extractEntryToFile(
        _ entry: ZipEntryRecord,
        destinationURL: URL,
        maxUncompressedBytes: UInt64 = 512 * 1024 * 1024
    ) throws -> UInt64 {
        guard !entry.isEncrypted else {
            throw RivetAnalysisError.zipEncryptedEntry(path: entry.path)
        }
        guard !entry.isSymlink else {
            throw RivetAnalysisError.zipSymlinkEntry(path: entry.path)
        }
        if entry.isDirectory {
            return 0
        }
        guard entry.uncompressedSize <= maxUncompressedBytes else {
            throw RivetAnalysisError.zipExpandedSizeExceeded(
                expandedBytes: entry.uncompressedSize,
                limit: maxUncompressedBytes
            )
        }
        guard entry.uncompressedSize <= limits.maxExpandedBytes else {
            throw RivetAnalysisError.zipExpandedSizeExceeded(
                expandedBytes: entry.uncompressedSize,
                limit: limits.maxExpandedBytes
            )
        }

        let (dataOffset, localFlags) = try ZipStreamingExtractor.resolveLocalDataOffset(
            reader: reader,
            for: entry
        )
        return try ZipStreamingExtractor.extractToFile(
            reader: reader,
            entry: entry,
            dataOffset: dataOffset,
            localFlags: localFlags,
            destinationURL: destinationURL,
            maxUncompressedBytes: maxUncompressedBytes,
            limits: limits
        )
    }

    /// Looks up an entry by relative path and reads its bytes within `maxBytes`.
    public func readEntry(atPath path: String, maxBytes: Int = 16 * 1024 * 1024) throws -> Data {
        let listing = try listEntries()
        guard let entry = listing.entries.first(where: { $0.path == path }) else {
            throw RivetAnalysisError.zipEntryNotFound(path: path)
        }
        return try readEntry(entry, maxBytes: maxBytes)
    }

    /// Validates a ZIP relative path against traversal, absolute paths, backslashes, and unsafe components.
    public static func validateArchivePath(_ rawPath: String) throws -> String {
        guard !rawPath.isEmpty,
              !rawPath.utf8.contains(0),
              !rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("\\"),
              !rawPath.contains("\\") else {
            throw RivetAnalysisError.unsafeArchivePath(path: rawPath)
        }

        var segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if rawPath.hasSuffix("/"), segments.count > 1, segments.last == "" {
            segments.removeLast()
        }
        guard !segments.isEmpty else {
            throw RivetAnalysisError.unsafeArchivePath(path: rawPath)
        }

        for segment in segments {
            guard SafePath.isSafeSingleComponent(segment) else {
                throw RivetAnalysisError.unsafeArchivePath(path: rawPath)
            }
        }
        return segments.joined(separator: "/")
    }

    // MARK: - Private Helpers

    private struct CentralDirectoryInfo {
        let entryCount: UInt64
        let size: UInt64
        let offset: UInt64
    }

    private func locateCentralDirectory() throws -> CentralDirectoryInfo {
        let windowSize = Int(min(reader.fileSize, UInt64(Self.maxEOCDSearchWindow)))
        let windowStart = reader.fileSize - UInt64(windowSize)
        let tail = try reader.readData(offset: windowStart, count: windowSize)

        var eocdLocalOffset: Int?
        var pos = tail.count - 22
        while pos >= 0 {
            if tail.rivetReadUInt32(at: pos) == Self.eocdSignature {
                let commentLen = Int(tail.rivetReadUInt16(at: pos + 20) ?? 0)
                if pos + 22 + commentLen == tail.count {
                    eocdLocalOffset = pos
                    break
                }
            }
            pos -= 1
        }

        guard let eocdPos = eocdLocalOffset else {
            throw RivetAnalysisError.notAZipArchive(path: reader.url.path)
        }

        let eocdFileOffset = windowStart + UInt64(eocdPos)
        let totalEntries16 = tail.rivetReadUInt16(at: eocdPos + 10) ?? 0
        let cdSize32 = tail.rivetReadUInt32(at: eocdPos + 12) ?? 0
        let cdOffset32 = tail.rivetReadUInt32(at: eocdPos + 16) ?? 0

        if totalEntries16 == UInt16.max || cdSize32 == UInt32.max || cdOffset32 == UInt32.max {
            return try locateZip64CentralDirectory(eocdFileOffset: eocdFileOffset)
        }

        return CentralDirectoryInfo(
            entryCount: UInt64(totalEntries16),
            size: UInt64(cdSize32),
            offset: UInt64(cdOffset32)
        )
    }

    private func locateZip64CentralDirectory(eocdFileOffset: UInt64) throws -> CentralDirectoryInfo {
        guard eocdFileOffset >= 20 else {
            throw RivetAnalysisError.malformedZipArchive(reason: "missing ZIP64 locator")
        }
        let locator = try reader.readData(offset: eocdFileOffset - 20, count: 20)
        guard locator.rivetReadUInt32(at: 0) == Self.zip64LocatorSignature,
              let zip64Offset = locator.rivetReadUInt64(at: 8) else {
            throw RivetAnalysisError.malformedZipArchive(reason: "invalid ZIP64 locator")
        }

        let (z64End, overflow) = zip64Offset.addingReportingOverflow(56)
        guard !overflow, z64End <= reader.fileSize else {
            throw RivetAnalysisError.malformedZipArchive(reason: "ZIP64 EOCD out of bounds")
        }
        let z64 = try reader.readData(offset: zip64Offset, count: 56)
        guard z64.rivetReadUInt32(at: 0) == Self.zip64EOCDSignature,
              let entryCount = z64.rivetReadUInt64(at: 32),
              let cdSize = z64.rivetReadUInt64(at: 40),
              let cdOffset = z64.rivetReadUInt64(at: 48) else {
            throw RivetAnalysisError.malformedZipArchive(reason: "invalid ZIP64 EOCD record")
        }
        return CentralDirectoryInfo(entryCount: entryCount, size: cdSize, offset: cdOffset)
    }
}
