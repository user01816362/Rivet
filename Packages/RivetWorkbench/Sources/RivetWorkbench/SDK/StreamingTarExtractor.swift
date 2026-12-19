import Darwin
import Foundation
import RivetCore

/// Streaming USTAR / PAX / GNU TAR extractor enforcing strict path & symlink containment
/// inside `canonicalRoot` and bounded memory usage.
internal final class StreamingTarExtractor {
    private enum State {
        case header([UInt8])
        case fileData(fd: Int32, remaining: UInt64, pad: Int)
        case specialData(kind: UInt8, buffer: Data, remaining: Int, pad: Int)
        case skipPadding(Int)
        case finished
    }

    private let canonicalRoot: URL
    private let onProgress: (@Sendable (Int, UInt64) -> Void)?
    private var state: State = .header([])
    private var zeroBlocks = 0

    // Pending PAX / GNU overrides for the next regular/link/dir entry
    private var paxPath: String?
    private var paxLinkPath: String?
    private var paxSize: UInt64?
    private var gnuLongName: String?
    private var gnuLongLink: String?

    private(set) var fileCount = 0
    private(set) var symlinkCount = 0
    private(set) var totalBytes: UInt64 = 0
    private var entryCount = 0

    init(canonicalRoot: URL, onProgress: (@Sendable (Int, UInt64) -> Void)?) {
        self.canonicalRoot = canonicalRoot
        self.onProgress = onProgress
    }

    deinit {
        if case .fileData(let fd, _, _) = state, fd >= 0 {
            Darwin.close(fd)
        }
    }

    func feed(_ bytes: UnsafeRawBufferPointer) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            switch state {
            case .finished:
                return
            case .header(var buf):
                let take = min(512 - buf.count, rest.count)
                buf.append(contentsOf: rest.prefix(take))
                rest = rest.dropFirst(take)
                if buf.count < 512 {
                    state = .header(buf)
                } else {
                    state = .header([])
                    try processHeaderBlock(buf)
                }
            case .fileData(let fd, let remaining, let pad):
                let take = Int(min(UInt64(rest.count), remaining))
                let slice = UnsafeRawBufferPointer(rebasing: rest.prefix(take))
                try SDKArchiveFormatReaders.writeAllPOSIX(fd: fd, raw: slice)
                rest = rest.dropFirst(take)
                let nextRem = remaining - UInt64(take)
                if nextRem == 0 {
                    Darwin.close(fd)
                    state = pad > 0 ? .skipPadding(pad) : .header([])
                } else {
                    state = .fileData(fd: fd, remaining: nextRem, pad: pad)
                }
            case .specialData(let kind, var buffer, let remaining, let pad):
                let take = min(rest.count, remaining)
                buffer.append(contentsOf: rest.prefix(take))
                rest = rest.dropFirst(take)
                let nextRem = remaining - take
                if nextRem == 0 {
                    applySpecialRecord(kind: kind, data: buffer)
                    state = pad > 0 ? .skipPadding(pad) : .header([])
                } else {
                    state = .specialData(kind: kind, buffer: buffer, remaining: nextRem, pad: pad)
                }
            case .skipPadding(let remaining):
                let take = min(rest.count, remaining)
                rest = rest.dropFirst(take)
                state = (take == remaining) ? .header([]) : .skipPadding(remaining - take)
            }
        }
    }

    func finish() throws {
        switch state {
        case .finished:
            onProgress?(fileCount, totalBytes)
        case .header(let buf) where buf.isEmpty:
            onProgress?(fileCount, totalBytes)
        case .fileData(let fd, _, _):
            Darwin.close(fd)
            throw SDKArchiveExtractionError.corruptArchive("TAR stream ended mid-file.")
        default:
            throw SDKArchiveExtractionError.corruptArchive("TAR stream ended unexpectedly.")
        }
    }

    // MARK: - TAR Header Processing

    private func processHeaderBlock(_ block: [UInt8]) throws {
        if block.allSatisfy({ $0 == 0 }) {
            zeroBlocks += 1
            if zeroBlocks >= 2 { state = .finished }
            return
        }
        zeroBlocks = 0

        guard verifyChecksum(block) else {
            throw SDKArchiveExtractionError.corruptArchive("Invalid TAR header checksum.")
        }

        let typeFlag = block[156]
        let rawSize = try parseTarSize(block, range: 124..<136)
        let size = paxSize ?? rawSize
        let pad = Int((512 - (size % 512)) % 512)

        // PAX extended header ('x' / 'g') or GNU long name / link ('L' / 'K')
        if typeFlag == UInt8(ascii: "x") || typeFlag == UInt8(ascii: "g")
            || typeFlag == UInt8(ascii: "L") || typeFlag == UInt8(ascii: "K") {
            guard size <= 1_048_576 else {
                throw SDKArchiveExtractionError.extractionLimitExceeded("Oversized TAR extended header.")
            }
            let intSize = Int(size)
            if intSize == 0 {
                state = .header([])
            } else {
                state = .specialData(kind: typeFlag, buffer: Data(capacity: intSize), remaining: intSize, pad: pad)
            }
            return
        }

        let ustarName = parseTarString(block, range: 0..<100)
        let ustarPrefix = parseTarString(block, range: 345..<500)
        let combinedUstar = ustarPrefix.isEmpty ? ustarName : "\(ustarPrefix)/\(ustarName)"
        let rawName = paxPath ?? gnuLongName ?? combinedUstar
        let rawLink = paxLinkPath ?? gnuLongLink ?? parseTarString(block, range: 157..<257)
        let modeVal = parseOctal(block, range: 100..<108) ?? 0o644

        // Clear one-entry overrides immediately.
        paxPath = nil; paxLinkPath = nil; paxSize = nil
        gnuLongName = nil; gnuLongLink = nil

        entryCount += 1
        guard entryCount <= SDKArchiveExtractor.maxEntries else {
            throw SDKArchiveExtractionError.extractionLimitExceeded("TAR entry limit exceeded.")
        }

        guard let sanitized = try SDKArchiveExtractor.sanitizeArchiveEntryPath(rawName) else {
            if size > 0 {
                let totalSkip = size.addingReportingOverflow(UInt64(pad))
                guard !totalSkip.overflow, totalSkip.partialValue <= UInt64(Int.max) else {
                    throw SDKArchiveExtractionError.corruptArchive("TAR skip overflow.")
                }
                state = .skipPadding(Int(totalSkip.partialValue))
            }
            return
        }

        let fm = FileManager.default
        switch typeFlag {
        case UInt8(ascii: "5"): // Directory
            let dirURL = try SDKArchiveExtractor.resolveContainedDestination(sanitized, inside: canonicalRoot)
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if size > 0 { state = .skipPadding(Int(size) + pad) }
        case UInt8(ascii: "2"): // Symbolic link
            try SDKArchiveExtractor.createSafeSymlink(entryPath: sanitized, target: rawLink, inside: canonicalRoot)
            symlinkCount += 1
            if size > 0 { state = .skipPadding(Int(size) + pad) }
        case UInt8(ascii: "1"): // Hard link — resolve strictly inside root and copy/link
            guard let sanitizedTarget = try SDKArchiveExtractor.sanitizeArchiveEntryPath(rawLink) else {
                throw SDKArchiveExtractionError.unsafeEntryPath(rawLink)
            }
            let targetURL = try SDKArchiveExtractor.resolveContainedDestination(sanitizedTarget, inside: canonicalRoot)
            let destURL = try SDKArchiveExtractor.resolveContainedDestination(sanitized, inside: canonicalRoot)
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destURL.path) { try fm.removeItem(at: destURL) }
            if fm.fileExists(atPath: targetURL.path) {
                try fm.linkItem(at: targetURL, to: destURL)
            }
            fileCount += 1
            if size > 0 { state = .skipPadding(Int(size) + pad) }
        case UInt8(ascii: "0"), 0: // Regular file
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size)
            guard !overflow, nextTotal <= SDKArchiveExtractor.maxTotalExtractedBytes else {
                throw SDKArchiveExtractionError.extractionLimitExceeded("TAR exceeds max extracted byte limit.")
            }
            totalBytes = nextTotal
            fileCount += 1

            let destURL = try SDKArchiveExtractor.resolveContainedDestination(sanitized, inside: canonicalRoot)
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let perms = mode_t((modeVal & 0o755) != 0 ? (modeVal & 0o755) : 0o644)
            let fd = Darwin.open(destURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, perms)
            guard fd >= 0 else {
                throw SDKArchiveExtractionError.ioFailed("Unable to open TAR entry '\(sanitized)' (errno \(errno)).")
            }
            if size == 0 {
                Darwin.close(fd)
                state = .header([])
            } else {
                state = .fileData(fd: fd, remaining: size, pad: pad)
            }
            if fileCount % 64 == 0 {
                onProgress?(fileCount, totalBytes)
            }
        default:
            // Skip unknown metadata types (e.g. AppleDouble/FIFOs/devices) safely without creating special nodes.
            if size > 0 {
                let (skipTotal, over) = size.addingReportingOverflow(UInt64(pad))
                guard !over, skipTotal <= UInt64(Int.max) else {
                    throw SDKArchiveExtractionError.corruptArchive("TAR skip overflow.")
                }
                state = .skipPadding(Int(skipTotal))
            }
        }
    }

    private func applySpecialRecord(kind: UInt8, data: Data) {
        if kind == UInt8(ascii: "L") {
            gnuLongName = trimNullTerminatedUTF8(data)
        } else if kind == UInt8(ascii: "K") {
            gnuLongLink = trimNullTerminatedUTF8(data)
        } else if kind == UInt8(ascii: "x") {
            parsePAXRecords(data)
        }
    }

    private func parsePAXRecords(_ data: Data) {
        let bytes = Array(data)
        var pos = 0
        while pos < bytes.count {
            guard let spaceIdx = bytes[pos...].firstIndex(of: UInt8(ascii: " ")) else { break }
            let lenStr = String(decoding: bytes[pos..<spaceIdx], as: UTF8.self)
            guard let recordLen = Int(lenStr), recordLen > 0, pos + recordLen <= bytes.count else { break }
            let bodyStart = spaceIdx + 1
            let bodyEnd = pos + recordLen
            let lineBytes = bytes[bodyStart..<bodyEnd]
            let line = String(decoding: lineBytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            if let eq = line.firstIndex(of: "=") {
                let key = String(line[..<eq])
                let val = String(line[line.index(after: eq)...])
                switch key {
                case "path": paxPath = val
                case "linkpath": paxLinkPath = val
                case "size": paxSize = UInt64(val)
                default: break
                }
            }
            pos += recordLen
        }
    }

    private func trimNullTerminatedUTF8(_ data: Data) -> String {
        let bytes = Array(data)
        if let nul = bytes.firstIndex(of: 0) {
            return String(decoding: bytes[..<nul], as: UTF8.self)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func verifyChecksum(_ block: [UInt8]) -> Bool {
        guard let stored = parseOctal(block, range: 148..<156) else { return false }
        var unsignedSum = 0
        var signedSum = 0
        for i in 0..<512 {
            let b: UInt8 = (i >= 148 && i < 156) ? 32 : block[i]
            unsignedSum += Int(b)
            signedSum += Int(Int8(bitPattern: b))
        }
        return stored == unsignedSum || stored == signedSum
    }

    private func parseTarString(_ block: [UInt8], range: Range<Int>) -> String {
        let slice = block[range]
        if let nul = slice.firstIndex(of: 0) {
            return String(decoding: slice[..<nul], as: UTF8.self)
        }
        return String(decoding: slice, as: UTF8.self)
    }

    private func parseOctal(_ block: [UInt8], range: Range<Int>) -> Int? {
        var value = 0
        var sawDigit = false
        for b in block[range] {
            if b == 0 || b == 32 {
                if sawDigit { break }
                continue
            }
            guard b >= 48 && b <= 55 else { return nil }
            sawDigit = true
            let (mul, o1) = value.multipliedReportingOverflow(by: 8)
            let (sum, o2) = mul.addingReportingOverflow(Int(b - 48))
            guard !o1, !o2 else { return nil }
            value = sum
        }
        return sawDigit ? value : 0
    }

    private func parseTarSize(_ block: [UInt8], range: Range<Int>) throws -> UInt64 {
        let first = block[range.lowerBound]
        if (first & 0x80) != 0 {
            // GNU base-256 big-endian binary size
            var val: UInt64 = UInt64(first & 0x7F)
            for i in (range.lowerBound + 1)..<range.upperBound {
                val = (val << 8) | UInt64(block[i])
            }
            return val
        }
        guard let oct = parseOctal(block, range: range), oct >= 0 else {
            throw SDKArchiveExtractionError.corruptArchive("Invalid TAR entry size field.")
        }
        return UInt64(oct)
    }
}

extension SDKArchiveFormatReaders {
    static func extractTar(
        from archiveURL: URL,
        compression: TarCompression?,
        to canonicalRoot: URL,
        onProgress: (@Sendable (Int, UInt64) -> Void)?
    ) throws -> SDKArchiveExtractionResult {
        let reader = try BoundedFileReader(url: archiveURL)
        let tarExtractor = StreamingTarExtractor(canonicalRoot: canonicalRoot, onProgress: onProgress)
        let chunkSize = 64 * 1024

        switch compression {
        case nil:
            var offset: UInt64 = 0
            while offset < reader.fileSize {
                try Task.checkCancellation()
                let chunk = try reader.readUpTo(offset: offset, maxCount: chunkSize)
                if chunk.isEmpty { break }
                try chunk.withUnsafeBytes { try tarExtractor.feed($0) }
                offset += UInt64(chunk.count)
            }
        case .xz:
            let decoder = try StreamingXZDecoder(algorithm: .xz)
            var offset: UInt64 = 0
            while offset < reader.fileSize {
                try Task.checkCancellation()
                let chunk = try reader.readUpTo(offset: offset, maxCount: chunkSize)
                if chunk.isEmpty { break }
                try chunk.withUnsafeBytes { raw in
                    try decoder.feed(raw) { out in try tarExtractor.feed(out) }
                }
                offset += UInt64(chunk.count)
            }
            try decoder.finish { out in try tarExtractor.feed(out) }
        case .gzip:
            let payloadStart = try parseGzipHeaderEnd(reader: reader)
            let decoder = try StreamingXZDecoder(algorithm: .rawDeflate, allowTrailingBytes: true)
            var offset = payloadStart
            while offset < reader.fileSize {
                try Task.checkCancellation()
                let chunk = try reader.readUpTo(offset: offset, maxCount: chunkSize)
                if chunk.isEmpty { break }
                try chunk.withUnsafeBytes { raw in
                    try decoder.feed(raw) { out in try tarExtractor.feed(out) }
                }
                offset += UInt64(chunk.count)
            }
            try decoder.finish { out in try tarExtractor.feed(out) }
        }

        try tarExtractor.finish()
        let format: SDKArchiveFormat = switch compression {
        case nil: .tar
        case .xz: .tarXZ
        case .gzip: .tarGZ
        }
        return SDKArchiveExtractionResult(
            format: format,
            extractedFileCount: tarExtractor.fileCount,
            extractedSymlinkCount: tarExtractor.symlinkCount,
            totalExtractedBytes: tarExtractor.totalBytes
        )
    }

    private static func parseGzipHeaderEnd(reader: BoundedFileReader) throws -> UInt64 {
        guard reader.fileSize >= 18 else {
            throw SDKArchiveExtractionError.corruptArchive("GZIP archive is truncated.")
        }
        let head = Array(try reader.readData(offset: 0, count: 10))
        guard head[0] == 0x1F, head[1] == 0x8B, head[2] == 0x08 else {
            throw SDKArchiveExtractionError.corruptArchive("Invalid GZIP header magic or compression method.")
        }
        let flags = head[3]
        var pos: UInt64 = 10
        if (flags & 0x04) != 0 {
            let xlen = UInt64(try reader.readUInt16(offset: pos, bigEndian: false))
            pos += 2 + xlen
        }
        if (flags & 0x08) != 0 { pos = try skipGzipCString(reader: reader, from: pos) }
        if (flags & 0x10) != 0 { pos = try skipGzipCString(reader: reader, from: pos) }
        if (flags & 0x02) != 0 { pos += 2 }
        guard pos < reader.fileSize else {
            throw SDKArchiveExtractionError.corruptArchive("GZIP header exceeds file size.")
        }
        return pos
    }

    private static func skipGzipCString(reader: BoundedFileReader, from start: UInt64) throws -> UInt64 {
        var pos = start
        while pos < reader.fileSize {
            let chunk = Array(try reader.readUpTo(offset: pos, maxCount: 256))
            if let nul = chunk.firstIndex(of: 0) { return pos + UInt64(nul) + 1 }
            pos += UInt64(chunk.count)
        }
        throw SDKArchiveExtractionError.corruptArchive("Unterminated GZIP header string.")
    }
}
