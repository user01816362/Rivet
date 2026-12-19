import Darwin
import Foundation
import RivetCore

/// Internal bounded-memory ZIP and streaming USTAR/PAX/GNU TAR archive readers.
internal enum SDKArchiveFormatReaders: Sendable {
    enum TarCompression: Sendable {
        case xz
        case gzip
    }

    // MARK: - ZIP Extraction (Stored + Deflate)

    static func extractZip(
        from zipURL: URL,
        to canonicalRoot: URL,
        onProgress: (@Sendable (Int, UInt64) -> Void)?
    ) throws -> SDKArchiveExtractionResult {
        let reader = try BoundedFileReader(url: zipURL)
        guard reader.fileSize >= 22 else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP file is shorter than 22-byte EOCD.")
        }

        let tailSize = Int(min(reader.fileSize, 65_557))
        let tailOffset = reader.fileSize - UInt64(tailSize)
        let tailBytes = Array(try reader.readData(offset: tailOffset, count: tailSize))

        guard let eocdIndex = findEOCD(in: tailBytes) else {
            throw SDKArchiveExtractionError.corruptArchive("End-of-Central-Directory record not found.")
        }

        var entryCount = UInt64(readUInt16LE(tailBytes, at: eocdIndex + 10))
        var cdSize = UInt64(readUInt32LE(tailBytes, at: eocdIndex + 12))
        var cdOffset = UInt64(readUInt32LE(tailBytes, at: eocdIndex + 16))

        if entryCount == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            let z64 = try parseZIP64EOCD(reader: reader, tailOffset: tailOffset, tailBytes: tailBytes, eocdIndex: eocdIndex)
            entryCount = z64.entryCount
            cdSize = z64.cdSize
            cdOffset = z64.cdOffset
        }

        guard entryCount <= UInt64(SDKArchiveExtractor.maxEntries) else {
            throw SDKArchiveExtractionError.extractionLimitExceeded("ZIP contains \(entryCount) entries.")
        }
        guard cdSize <= UInt64(BoundedFileReader.maxSingleReadBytes) else {
            throw SDKArchiveExtractionError.extractionLimitExceeded("ZIP central directory exceeds read limit.")
        }

        let cdBytes = Array(try reader.readData(offset: cdOffset, count: Int(cdSize)))
        var cursor = 0
        var fileCount = 0
        var symlinkCount = 0
        var totalBytes: UInt64 = 0
        let fm = FileManager.default

        for _ in 0..<entryCount {
            try Task.checkCancellation()
            guard cursor + 46 <= cdBytes.count, readUInt32LE(cdBytes, at: cursor) == 0x0201_4B50 else {
                throw SDKArchiveExtractionError.corruptArchive("Invalid ZIP central directory entry.")
            }
            let method = readUInt16LE(cdBytes, at: cursor + 10)
            let expectedCRC = readUInt32LE(cdBytes, at: cursor + 16)
            var compSize = UInt64(readUInt32LE(cdBytes, at: cursor + 20))
            var uncompSize = UInt64(readUInt32LE(cdBytes, at: cursor + 24))
            let nameLen = Int(readUInt16LE(cdBytes, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdBytes, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdBytes, at: cursor + 32))
            let extAttr = readUInt32LE(cdBytes, at: cursor + 38)
            var localHeaderOffset = UInt64(readUInt32LE(cdBytes, at: cursor + 42))

            let headerEnd = cursor + 46
            guard headerEnd + nameLen + extraLen + commentLen <= cdBytes.count else {
                throw SDKArchiveExtractionError.corruptArchive("Truncated ZIP central directory header.")
            }

            let rawName = String(decoding: cdBytes[headerEnd..<(headerEnd + nameLen)], as: UTF8.self)
            let extraSlice = Array(cdBytes[(headerEnd + nameLen)..<(headerEnd + nameLen + extraLen)])
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF {
                applyZIP64Extra(extraSlice, uncomp: &uncompSize, comp: &compSize, offset: &localHeaderOffset)
            }
            cursor = headerEnd + nameLen + extraLen + commentLen

            guard let sanitized = try SDKArchiveExtractor.sanitizeArchiveEntryPath(rawName) else {
                continue
            }

            let unixMode = (extAttr >> 16) & 0xFFFF
            let isSymlink = (unixMode & 0o170000) == 0o120000
            let isDir = rawName.hasSuffix("/") || (unixMode & 0o170000) == 0o040000

            if isDir && !isSymlink {
                let dirURL = try SDKArchiveExtractor.resolveContainedDestination(sanitized, inside: canonicalRoot)
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
                continue
            }

            guard method == 0 || method == 8 else {
                throw SDKArchiveExtractionError.corruptArchive("Unsupported ZIP compression method \(method) for \(sanitized).")
            }

            let lfh = Array(try reader.readData(offset: localHeaderOffset, count: 30))
            guard readUInt32LE(lfh, at: 0) == 0x0403_4B50 else {
                throw SDKArchiveExtractionError.corruptArchive("Invalid ZIP local file header for \(sanitized).")
            }
            let lfhNameLen = UInt64(readUInt16LE(lfh, at: 26))
            let lfhExtraLen = UInt64(readUInt16LE(lfh, at: 28))
            let (d1, o1) = localHeaderOffset.addingReportingOverflow(30)
            let (d2, o2) = d1.addingReportingOverflow(lfhNameLen)
            let (dataStart, o3) = d2.addingReportingOverflow(lfhExtraLen)
            let (dataEnd, o4) = dataStart.addingReportingOverflow(compSize)
            guard !o1, !o2, !o3, !o4, dataEnd <= reader.fileSize else {
                throw SDKArchiveExtractionError.corruptArchive("ZIP entry range out of bounds for \(sanitized).")
            }

            if isSymlink {
                guard uncompSize <= 4096 else {
                    throw SDKArchiveExtractionError.corruptArchive("Oversized symlink target in \(sanitized).")
                }
                let targetData = try readZipPayloadToData(
                    reader: reader,
                    start: dataStart,
                    compSize: compSize,
                    method: method,
                    expectedCRC: expectedCRC,
                    expectedSize: uncompSize
                )
                let target = String(decoding: targetData, as: UTF8.self)
                try SDKArchiveExtractor.createSafeSymlink(entryPath: sanitized, target: target, inside: canonicalRoot)
                symlinkCount += 1
            } else {
                let destURL = try SDKArchiveExtractor.resolveContainedDestination(sanitized, inside: canonicalRoot)
                try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let perms: mode_t = (unixMode & 0o777) != 0 ? mode_t(unixMode & 0o755) : 0o644
                let written = try streamZipPayloadToFile(
                    reader: reader,
                    start: dataStart,
                    compSize: compSize,
                    method: method,
                    expectedCRC: expectedCRC,
                    expectedSize: uncompSize,
                    destination: destURL,
                    mode: perms
                )
                fileCount += 1
                totalBytes = totalBytes.addingReportingOverflow(written).partialValue
                if totalBytes > SDKArchiveExtractor.maxTotalExtractedBytes {
                    throw SDKArchiveExtractionError.extractionLimitExceeded("ZIP exceeds maximum extracted byte cap.")
                }
                if fileCount % 64 == 0 {
                    onProgress?(fileCount, totalBytes)
                }
            }
        }

        onProgress?(fileCount, totalBytes)
        return SDKArchiveExtractionResult(
            format: .zip,
            extractedFileCount: fileCount,
            extractedSymlinkCount: symlinkCount,
            totalExtractedBytes: totalBytes
        )
    }

    // MARK: - ZIP Binary Helpers

    private static func findEOCD(in tail: [UInt8]) -> Int? {
        guard tail.count >= 22 else { return nil }
        var idx = tail.count - 22
        while idx >= 0 {
            if readUInt32LE(tail, at: idx) == 0x0605_4B50 {
                let commentLen = Int(readUInt16LE(tail, at: idx + 20))
                if idx + 22 + commentLen == tail.count {
                    return idx
                }
            }
            if idx == 0 { break }
            idx -= 1
        }
        return nil
    }

    private static func parseZIP64EOCD(
        reader: BoundedFileReader,
        tailOffset: UInt64,
        tailBytes: [UInt8],
        eocdIndex: Int
    ) throws -> (entryCount: UInt64, cdSize: UInt64, cdOffset: UInt64) {
        guard eocdIndex >= 20, readUInt32LE(tailBytes, at: eocdIndex - 20) == 0x0706_4B50 else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP64 EOCD locator missing.")
        }
        let z64Offset = readUInt64LE(tailBytes, at: eocdIndex - 12)
        let z64 = Array(try reader.readData(offset: z64Offset, count: 56))
        guard readUInt32LE(z64, at: 0) == 0x0606_4B50 else {
            throw SDKArchiveExtractionError.corruptArchive("Invalid ZIP64 EOCD signature.")
        }
        return (
            entryCount: readUInt64LE(z64, at: 32),
            cdSize: readUInt64LE(z64, at: 40),
            cdOffset: readUInt64LE(z64, at: 48)
        )
    }

    private static func applyZIP64Extra(
        _ extra: [UInt8],
        uncomp: inout UInt64,
        comp: inout UInt64,
        offset: inout UInt64
    ) {
        var pos = 0
        while pos + 4 <= extra.count {
            let tag = readUInt16LE(extra, at: pos)
            let len = Int(readUInt16LE(extra, at: pos + 2))
            pos += 4
            guard pos + len <= extra.count else { break }
            if tag == 0x0001 {
                var fieldPos = pos
                if uncomp == 0xFFFF_FFFF, fieldPos + 8 <= pos + len {
                    uncomp = readUInt64LE(extra, at: fieldPos); fieldPos += 8
                }
                if comp == 0xFFFF_FFFF, fieldPos + 8 <= pos + len {
                    comp = readUInt64LE(extra, at: fieldPos); fieldPos += 8
                }
                if offset == 0xFFFF_FFFF, fieldPos + 8 <= pos + len {
                    offset = readUInt64LE(extra, at: fieldPos)
                }
                return
            }
            pos += len
        }
    }

    private static func readZipPayloadToData(
        reader: BoundedFileReader,
        start: UInt64,
        compSize: UInt64,
        method: UInt16,
        expectedCRC: UInt32,
        expectedSize: UInt64
    ) throws -> Data {
        let compressed = try reader.readData(offset: start, count: Int(compSize))
        let plain = (method == 0) ? compressed : try StreamingXZDecoder.decodeAll(compressed, algorithm: .rawDeflate)
        guard UInt64(plain.count) == expectedSize else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP entry size mismatch.")
        }
        var crc: UInt32 = 0xFFFF_FFFF
        plain.withUnsafeBytes { crc = updateCRC32(crc, bytes: $0) }
        guard (crc ^ 0xFFFF_FFFF) == expectedCRC else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP entry CRC-32 mismatch.")
        }
        return plain
    }

    private static func streamZipPayloadToFile(
        reader: BoundedFileReader,
        start: UInt64,
        compSize: UInt64,
        method: UInt16,
        expectedCRC: UInt32,
        expectedSize: UInt64,
        destination: URL,
        mode: mode_t
    ) throws -> UInt64 {
        let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw SDKArchiveExtractionError.ioFailed("Failed to open '\(destination.lastPathComponent)' (errno \(errno)).")
        }
        var closed = false
        defer { if !closed { Darwin.close(fd) } }

        var crc: UInt32 = 0xFFFF_FFFF
        var written: UInt64 = 0

        func writeOut(_ raw: UnsafeRawBufferPointer) throws {
            crc = updateCRC32(crc, bytes: raw)
            written = written.addingReportingOverflow(UInt64(raw.count)).partialValue
            if written > expectedSize + 1 {
                throw SDKArchiveExtractionError.corruptArchive("ZIP entry expanded past declared uncompressed size.")
            }
            try writeAllPOSIX(fd: fd, raw: raw)
        }

        let decoder = (method == 8) ? try StreamingXZDecoder(algorithm: .rawDeflate) : nil
        var offset = start
        let end = start + compSize
        while offset < end {
            let take = Int(min(65_536, end - offset))
            let chunk = try reader.readData(offset: offset, count: take)
            try chunk.withUnsafeBytes { raw in
                if let decoder {
                    try decoder.feed(raw, emit: writeOut)
                } else {
                    try writeOut(raw)
                }
            }
            offset += UInt64(chunk.count)
        }
        if let decoder {
            try decoder.finish(emit: writeOut)
        }

        Darwin.close(fd)
        closed = true
        guard written == expectedSize else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP file size mismatch for '\(destination.lastPathComponent)'.")
        }
        guard (crc ^ 0xFFFF_FFFF) == expectedCRC else {
            throw SDKArchiveExtractionError.corruptArchive("ZIP CRC-32 mismatch for '\(destination.lastPathComponent)'.")
        }
        return written
    }

    internal static func writeAllPOSIX(fd: Int32, raw: UnsafeRawBufferPointer) throws {
        var rest = raw[...]
        while !rest.isEmpty {
            let n = Darwin.write(fd, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                throw SDKArchiveExtractionError.ioFailed("POSIX write failed with errno \(errno).")
            }
            rest = rest.dropFirst(n)
        }
    }

    private static func readUInt16LE(_ b: [UInt8], at i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }

    private static func readUInt32LE(_ b: [UInt8], at i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    private static func readUInt64LE(_ b: [UInt8], at i: Int) -> UInt64 {
        UInt64(readUInt32LE(b, at: i)) | (UInt64(readUInt32LE(b, at: i + 4)) << 32)
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { idx -> UInt32 in
            var c = UInt32(idx)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func updateCRC32(_ initial: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        var crc = initial
        for byte in bytes {
            crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc
    }
}
