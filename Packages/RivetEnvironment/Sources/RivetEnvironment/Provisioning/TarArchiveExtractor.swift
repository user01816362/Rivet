import Compression
import Darwin
import Foundation
import RivetCore

/// Pure-Swift `.tar`, `.tar.gz`, and `.tar.xz` extractor backed by Apple's `Compression`
/// framework with strict `SafePath` root confinement (rejects path traversal, escaping symlinks,
/// and unsafe device nodes).
enum TarArchiveExtractor {
    private static let blockSize = 512
    private static let maxEntries = 200_000
    private static let chunkSize = 64 * 1024

    enum CompressionKind {
        case none
        case gzip
        case xz
    }

    static func detectCompression(at url: URL) throws -> CompressionKind {
        let reader = try BoundedFileReader(url: url)
        let magic = try reader.readUpTo(offset: 0, maxCount: 6)
        if magic.count >= 2,
           magic.rivetReadUInt8(at: 0) == 0x1F,
           magic.rivetReadUInt8(at: 1) == 0x8B {
            return .gzip
        }
        if magic.count >= 6,
           magic.rivetReadUInt8(at: 0) == 0xFD,
           magic.rivetReadUInt8(at: 1) == 0x37,
           magic.rivetReadUInt8(at: 2) == 0x7A,
           magic.rivetReadUInt8(at: 3) == 0x58,
           magic.rivetReadUInt8(at: 4) == 0x5A,
           magic.rivetReadUInt8(at: 5) == 0x00 {
            return .xz
        }
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .gzip }
        if lower.hasSuffix(".tar.xz") || lower.hasSuffix(".txz") { return .xz }
        if lower.hasSuffix(".tar") { return .none }
        throw LinuxProvisioningError.unsupportedArchiveFormat(url.lastPathComponent)
    }

    /// Decompresses (when `.tar.gz` or `.tar.xz`) and extracts a tar archive safely into `destinationRoot`.
    /// Returns the number of regular files, directories, and safe symlinks extracted.
    static func extractArchive(
        at archiveURL: URL,
        to destinationRoot: URL
    ) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let validatedRoot = try SafePath.validateInsideRoot(destinationRoot, root: destinationRoot)

        let kind = try detectCompression(at: archiveURL)
        switch kind {
        case .none:
            return try extractUncompressedTar(at: archiveURL, into: validatedRoot)
        case .gzip, .xz:
            let tempTarURL = validatedRoot
                .deletingLastPathComponent()
                .appendingPathComponent(".decompress-\(UUID().uuidString.lowercased()).tar", isDirectory: false)
            defer { try? fm.removeItem(at: tempTarURL) }
            try decompressToFile(sourceURL: archiveURL, destinationURL: tempTarURL, kind: kind)
            return try extractUncompressedTar(at: tempTarURL, into: validatedRoot)
        }
    }

    // MARK: - Streaming Decompression via Apple Compression

    private static func decompressToFile(
        sourceURL: URL,
        destinationURL: URL,
        kind: CompressionKind
    ) throws {
        let reader = try BoundedFileReader(url: sourceURL)
        let startOffset: UInt64
        let algorithm: compression_algorithm

        switch kind {
        case .gzip:
            startOffset = try parseGzipHeaderOffset(reader: reader)
            algorithm = COMPRESSION_ZLIB
        case .xz:
            startOffset = 0
            algorithm = COMPRESSION_LZMA
        case .none:
            return
        }

        let fm = FileManager.default
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }

        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        memset(streamPtr, 0, MemoryLayout<compression_stream>.stride)

        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            throw LinuxProvisioningError.decompressionFailed("Failed to initialize Compression decoder.")
        }
        defer { compression_stream_destroy(streamPtr) }

        var dstBuffer = [UInt8](repeating: 0, count: chunkSize)
        var emptyByte: UInt8 = 0
        var fileOffset = startOffset
        let endOffset: UInt64 = (kind == .gzip && reader.fileSize >= startOffset + 8)
            ? (reader.fileSize - 8)
            : reader.fileSize

        while true {
            try Task.checkCancellation()
            let remaining = fileOffset < endOffset ? Int(min(UInt64(chunkSize), endOffset - fileOffset)) : 0
            let chunk = remaining > 0 ? try reader.readData(offset: fileOffset, count: remaining) : Data()
            fileOffset += UInt64(chunk.count)
            let isEOF = fileOffset >= endOffset
            let flags = isEOF ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

            let status: compression_status = try withUnsafePointer(to: &emptyByte) { dummyPtr in
                try chunk.withUnsafeBytes { srcRaw in
                    streamPtr.pointee.src_ptr = srcRaw.bindMemory(to: UInt8.self).baseAddress ?? dummyPtr
                    streamPtr.pointee.src_size = chunk.count

                    while true {
                        let stepStatus: compression_status = dstBuffer.withUnsafeMutableBufferPointer { dstRaw in
                            guard let dstBase = dstRaw.baseAddress else {
                                return COMPRESSION_STATUS_ERROR
                            }
                            streamPtr.pointee.dst_ptr = dstBase
                            streamPtr.pointee.dst_size = chunkSize
                            return compression_stream_process(streamPtr, flags)
                        }

                        let produced = chunkSize - streamPtr.pointee.dst_size
                        if produced > 0 {
                            try outHandle.write(contentsOf: Data(dstBuffer[0..<produced]))
                        }

                        if stepStatus == COMPRESSION_STATUS_ERROR {
                            return COMPRESSION_STATUS_ERROR
                        }
                        if stepStatus == COMPRESSION_STATUS_END {
                            return COMPRESSION_STATUS_END
                        }
                        if streamPtr.pointee.src_size == 0 && streamPtr.pointee.dst_size > 0 {
                            return COMPRESSION_STATUS_OK
                        }
                        if produced == 0 && streamPtr.pointee.src_size == 0 {
                            return COMPRESSION_STATUS_OK
                        }
                    }
                }
            }

            if status == COMPRESSION_STATUS_ERROR {
                throw LinuxProvisioningError.decompressionFailed("Corrupt compressed stream in '\(sourceURL.lastPathComponent)'.")
            }
            if status == COMPRESSION_STATUS_END || (isEOF && chunk.isEmpty) {
                break
            }
        }
    }

    /// Parses RFC 1952 gzip header and returns the byte offset where the raw DEFLATE stream begins.
    private static func parseGzipHeaderOffset(reader: BoundedFileReader) throws -> UInt64 {
        guard reader.fileSize >= 18 else {
            throw LinuxProvisioningError.decompressionFailed("Gzip archive is truncated (< 18 bytes).")
        }
        let header = try reader.readData(offset: 0, count: 10)
        guard header.rivetReadUInt8(at: 0) == 0x1F,
              header.rivetReadUInt8(at: 1) == 0x8B,
              header.rivetReadUInt8(at: 2) == 0x08 else {
            throw LinuxProvisioningError.decompressionFailed("Invalid gzip magic or compression method.")
        }
        let flg = header.rivetReadUInt8(at: 3) ?? 0
        var offset: UInt64 = 10

        if (flg & 0x04) != 0 { // FEXTRA
            let xlen = try reader.readUInt16(offset: offset, bigEndian: false)
            let (next, ov) = offset.addingReportingOverflow(2 + UInt64(xlen))
            guard !ov, next <= reader.fileSize else {
                throw LinuxProvisioningError.decompressionFailed("Truncated gzip FEXTRA field.")
            }
            offset = next
        }
        if (flg & 0x08) != 0 { // FNAME (zero-terminated)
            offset = try advancePastNUL(reader: reader, from: offset)
        }
        if (flg & 0x10) != 0 { // FCOMMENT (zero-terminated)
            offset = try advancePastNUL(reader: reader, from: offset)
        }
        if (flg & 0x02) != 0 { // FHCRC
            let (next, ov) = offset.addingReportingOverflow(2)
            guard !ov, next <= reader.fileSize else {
                throw LinuxProvisioningError.decompressionFailed("Truncated gzip FHCRC field.")
            }
            offset = next
        }
        return offset
    }

    private static func advancePastNUL(reader: BoundedFileReader, from start: UInt64) throws -> UInt64 {
        var cursor = start
        while cursor < reader.fileSize {
            let slice = try reader.readUpTo(offset: cursor, maxCount: 256)
            if let nulPos = slice.firstIndex(of: 0) {
                return cursor + UInt64(nulPos - slice.startIndex) + 1
            }
            cursor += UInt64(slice.count)
        }
        throw LinuxProvisioningError.decompressionFailed("Unterminated string in gzip header.")
    }

    // MARK: - POSIX USTAR / PAX Tar Extractor

    private static func extractUncompressedTar(
        at tarURL: URL,
        into validatedRoot: URL
    ) throws -> Int {
        let reader = try BoundedFileReader(url: tarURL)
        let fm = FileManager.default
        var offset: UInt64 = 0
        var extractedCount = 0
        var nextLongPath: String?

        while offset + UInt64(blockSize) <= reader.fileSize {
            try Task.checkCancellation()
            let header = try reader.readData(offset: offset, count: blockSize)
            offset += UInt64(blockSize)

            if header.allSatisfy({ $0 == 0 }) {
                break
            }

            let rawName = readTarString(header, offset: 0, length: 100)
            let rawPrefix = readTarString(header, offset: 345, length: 155)
            let rawLinkName = readTarString(header, offset: 157, length: 100)
            let typeFlag = header.rivetReadUInt8(at: 156) ?? 0
            let fileSize = try parseTarSize(header, offset: 124, length: 12)

            let (paddedSize, padOv) = fileSize.addingReportingOverflow(UInt64(blockSize - 1))
            guard !padOv else {
                throw LinuxProvisioningError.tarFormatError("Tar entry size overflow.")
            }
            let alignedPayloadBytes = (paddedSize / UInt64(blockSize)) * UInt64(blockSize)
            let (nextOffset, endOv) = offset.addingReportingOverflow(alignedPayloadBytes)
            guard !endOv, nextOffset <= reader.fileSize else {
                throw LinuxProvisioningError.tarFormatError("Tar entry payload extends beyond EOF.")
            }

            // Handle GNU LongLink ('L') and PAX extended header ('x')
            if typeFlag == UInt8(ascii: "L") {
                let data = try reader.readData(offset: offset, count: Int(min(fileSize, 4_096)))
                let trimmed = data.prefix(while: { $0 != 0 })
                nextLongPath = String(decoding: trimmed, as: UTF8.self)
                offset = nextOffset
                continue
            }
            if typeFlag == UInt8(ascii: "x") || typeFlag == UInt8(ascii: "g") {
                let data = try reader.readData(offset: offset, count: Int(min(fileSize, 16_384)))
                if typeFlag == UInt8(ascii: "x"), let paxPath = parsePAXPath(data) {
                    nextLongPath = paxPath
                }
                offset = nextOffset
                continue
            }

            let combinedPath: String
            if let overridePath = nextLongPath {
                combinedPath = overridePath
                nextLongPath = nil
            } else if !rawPrefix.isEmpty {
                combinedPath = "\(rawPrefix)/\(rawName)"
            } else {
                combinedPath = rawName
            }

            let relativePath = try sanitizeTarRelativePath(combinedPath)
            guard !relativePath.isEmpty else {
                offset = nextOffset
                continue
            }

            extractedCount += 1
            guard extractedCount <= maxEntries else {
                throw LinuxProvisioningError.tarFormatError("Tar archive exceeds safety limit of \(maxEntries) entries.")
            }

            let targetURL: URL
            do {
                targetURL = try SafePath.resolve(relativePath: relativePath, inside: validatedRoot)
            } catch {
                throw LinuxProvisioningError.pathTraversalBlocked(combinedPath)
            }

            switch typeFlag {
            case UInt8(ascii: "5"): // Directory
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)

            case 0, UInt8(ascii: "0"): // Regular file
                let parent = targetURL.deletingLastPathComponent()
                _ = try SafePath.validateInsideRoot(parent, root: validatedRoot)
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try streamCopyRegularFile(reader: reader, offset: offset, size: fileSize, to: targetURL)

            case UInt8(ascii: "2"): // Symbolic link (strictly confined inside root)
                try createSafeSymlink(at: targetURL, rawDestination: rawLinkName, root: validatedRoot)

            default:
                // Skip special device nodes (FIFO/char/block) cleanly on iOS.
                break
            }

            offset = nextOffset
        }
        return extractedCount
    }

    private static func streamCopyRegularFile(
        reader: BoundedFileReader,
        offset: UInt64,
        size: UInt64,
        to destination: URL
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        fm.createFile(atPath: destination.path, contents: nil)
        guard size > 0 else { return }

        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var copied: UInt64 = 0
        while copied < size {
            let step = Int(min(UInt64(chunkSize), size - copied))
            let data = try reader.readData(offset: offset + copied, count: step)
            try handle.write(contentsOf: data)
            copied += UInt64(data.count)
        }
    }

    private static func createSafeSymlink(at linkURL: URL, rawDestination: String, root: URL) throws {
        guard !rawDestination.isEmpty, !rawDestination.hasPrefix("/"), !rawDestination.contains("\\") else {
            throw LinuxProvisioningError.pathTraversalBlocked(rawDestination)
        }
        let parent = linkURL.deletingLastPathComponent()
        let resolvedCandidate = parent.appendingPathComponent(rawDestination)
        do {
            _ = try SafePath.validateInsideRoot(resolvedCandidate, root: root)
        } catch {
            throw LinuxProvisioningError.pathTraversalBlocked(rawDestination)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: linkURL.path) {
            try fm.removeItem(at: linkURL)
        }
        try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: rawDestination)
    }

    private static func sanitizeTarRelativePath(_ raw: String) throws -> String {
        guard !raw.contains("\\"), !raw.utf8.contains(0) else {
            throw LinuxProvisioningError.pathTraversalBlocked(raw)
        }
        var trimmed = raw
        while trimmed.hasPrefix("./") { trimmed.removeFirst(2) }
        while trimmed.hasPrefix("/") { trimmed.removeFirst() }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed == "." || trimmed.isEmpty {
            return ""
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains("..") {
            throw LinuxProvisioningError.pathTraversalBlocked(raw)
        }
        return trimmed
    }

    private static func readTarString(_ header: Data, offset: Int, length: Int) -> String {
        guard let slice = header.rivetSlice(offset: offset, count: length) else { return "" }
        let bytes = slice.prefix(while: { $0 != 0 })
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseTarSize(_ header: Data, offset: Int, length: Int) throws -> UInt64 {
        guard let slice = header.rivetSlice(offset: offset, count: length) else {
            throw LinuxProvisioningError.tarFormatError("Missing tar size field.")
        }
        let first = slice.rivetReadUInt8(at: 0) ?? 0
        if (first & 0x80) != 0 {
            // GNU base-256 big-endian encoding
            var value: UInt64 = 0
            for idx in 1..<length {
                let b = UInt64(slice.rivetReadUInt8(at: idx) ?? 0)
                let (shifted, ov) = value.multipliedReportingOverflow(by: 256)
                guard !ov else { throw LinuxProvisioningError.tarFormatError("Base-256 tar size overflow.") }
                value = shifted | b
            }
            return value
        }
        let raw = readTarString(header, offset: offset, length: length)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0\t\r\n"))
        if raw.isEmpty { return 0 }
        guard let parsed = UInt64(raw, radix: 8) else {
            throw LinuxProvisioningError.tarFormatError("Invalid octal tar size '\(raw)'.")
        }
        return parsed
    }

    private static func parsePAXPath(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") {
            if let spaceIdx = line.firstIndex(of: " ") {
                let kv = line[line.index(after: spaceIdx)...]
                if kv.hasPrefix("path=") {
                    return String(kv.dropFirst(5))
                }
            }
        }
        return nil
    }
}
