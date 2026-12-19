import Foundation
import RivetCore

/// Validation and loading errors for official Apple `.xip` byte-offset SDK indexes.
public enum AppleXIPIndexError: Error, LocalizedError, Equatable, Sendable {
    case malformed(String)
    case unsupportedFormat(Int)
    case invalidXIPMetadata(String)
    case invalidChunk(Int, String)
    case invalidEntry(String, String)
    case unsafePath(String)
    case escapingSymlink(path: String, target: String)
    case uncoveredEntry(String)
    case indexNotFound(String)
    case indexDigestMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let reason):
            return "Malformed SDK index JSON: \(reason)"
        case .unsupportedFormat(let version):
            return "Unsupported SDK index format version \(version)."
        case .invalidXIPMetadata(let reason):
            return "Invalid XIP metadata in SDK index: \(reason)"
        case .invalidChunk(let index, let reason):
            return "Invalid pbzx chunk \(index) in SDK index: \(reason)"
        case .invalidEntry(let path, let reason):
            return "Invalid SDK index entry '\(path)': \(reason)"
        case .unsafePath(let path):
            return "Rejected unsafe path '\(path)' in SDK index."
        case .escapingSymlink(let path, let target):
            return "Rejected escaping symlink '\(path)' -> '\(target)' in SDK index."
        case .uncoveredEntry(let path):
            return "SDK index entry '\(path)' is not fully covered by listed pbzx chunks."
        case .indexNotFound(let name):
            return "Bundled SDK index '\(name).json' was not found."
        case .indexDigestMismatch(let expected, let actual):
            return "SDK index SHA-256 mismatch: expected \(expected), got \(actual)."
        }
    }
}

/// Byte-offset index describing where every file of an iOS SDK slice resides inside an
/// official Apple Xcode `.xip` (format 1). Contains zero Apple SDK bytes.
public struct AppleXIPSDKIndex: Codable, Equatable, Sendable {
    public static let supportedFormat = 1
    public static let pbzxChunkHeaderLength = 16

    public let format: Int
    public let sdkName: String
    public let sdkVersion: String
    public let xcodeBuild: String
    public let xip: XIPMetadata
    public let sdkPrefix: String
    public let totals: Totals
    public let chunks: [Chunk]
    public let entries: [Entry]

    public struct XIPMetadata: Codable, Equatable, Sendable {
        public let url: URL
        public let size: Int
        public let contentOffset: Int
        public let contentLength: Int

        public init(url: URL, size: Int, contentOffset: Int, contentLength: Int) {
            self.url = url
            self.size = size
            self.contentOffset = contentOffset
            self.contentLength = contentLength
        }
    }

    public struct Totals: Codable, Equatable, Sendable {
        public let downloadBytes: Int
        public let installedBytes: Int
        public let files: Int

        public init(downloadBytes: Int, installedBytes: Int, files: Int) {
            self.downloadBytes = downloadBytes
            self.installedBytes = installedBytes
            self.files = files
        }
    }

    public struct Chunk: Codable, Equatable, Sendable {
        public let i: Int
        public let off: Int
        public let clen: Int
        public let ulen: Int
        public let uoff: Int
        public let raw: Bool

        public init(i: Int, off: Int, clen: Int, ulen: Int, uoff: Int, raw: Bool) {
            self.i = i
            self.off = off
            self.clen = clen
            self.ulen = ulen
            self.uoff = uoff
            self.raw = raw
        }
    }

    public enum Kind: String, Codable, Sendable {
        case file
        case dir
        case symlink
    }

    public enum Transform: String, Codable, Sendable {
        case tbdArm64 = "tbd-arm64"
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let kind: Kind
        public let mode: Int?
        public let target: String?
        public let chunk: Int?
        public let hdr: Int?
        public let size: Int?
        public let sha256: String?
        public let src: String?
        public let transform: Transform?

        public init(
            path: String,
            kind: Kind,
            mode: Int? = nil,
            target: String? = nil,
            chunk: Int? = nil,
            hdr: Int? = nil,
            size: Int? = nil,
            sha256: String? = nil,
            src: String? = nil,
            transform: Transform? = nil
        ) {
            self.path = path
            self.kind = kind
            self.mode = mode
            self.target = target
            self.chunk = chunk
            self.hdr = hdr
            self.size = size
            self.sha256 = sha256
            self.src = src
            self.transform = transform
        }
    }

    /// Consecutive pbzx chunks coalesced into a single HTTP `Range` request.
    public struct ChunkRun: Equatable, Sendable {
        public let chunks: [Chunk]
        public let byteRange: Range<Int>
        public let files: [Entry]

        public var byteCount: Int { byteRange.count }

        public init(chunks: [Chunk], byteRange: Range<Int>, files: [Entry]) {
            self.chunks = chunks
            self.byteRange = byteRange
            self.files = files
        }
    }

    public init(
        format: Int = AppleXIPSDKIndex.supportedFormat,
        sdkName: String,
        sdkVersion: String,
        xcodeBuild: String,
        xip: XIPMetadata,
        sdkPrefix: String,
        totals: Totals,
        chunks: [Chunk],
        entries: [Entry]
    ) {
        self.format = format
        self.sdkName = sdkName
        self.sdkVersion = sdkVersion
        self.xcodeBuild = xcodeBuild
        self.xip = xip
        self.sdkPrefix = sdkPrefix
        self.totals = totals
        self.chunks = chunks
        self.entries = entries
    }

    /// Checks `format == 1` before full decode, then validates all security and coverage invariants.
    public static func decode(_ data: Data) throws -> AppleXIPSDKIndex {
        struct FormatHeader: Decodable { let format: Int }
        let header: FormatHeader
        do {
            header = try JSONDecoder().decode(FormatHeader.self, from: data)
        } catch {
            throw AppleXIPIndexError.malformed(error.localizedDescription)
        }
        guard header.format == supportedFormat else {
            throw AppleXIPIndexError.unsupportedFormat(header.format)
        }
        let decoded: AppleXIPSDKIndex
        do {
            decoded = try JSONDecoder().decode(AppleXIPSDKIndex.self, from: data)
        } catch {
            throw AppleXIPIndexError.malformed(error.localizedDescription)
        }
        try decoded.validate()
        return decoded
    }

    public var fileEntries: [Entry] {
        entries.filter { $0.kind == .file }
    }

    /// Archive member path stored in the cpio header (`./<src or sdkPrefix/path>`).
    public func archiveName(of entry: Entry) -> String {
        "./" + (entry.src ?? "\(sdkPrefix)/\(entry.path)")
    }

    /// Uncompressed stream byte offset just past `entry`'s data payload (overflow-checked).
    public func dataEnd(of entry: Entry) -> Int? {
        guard let hdr = entry.hdr, let size = entry.size, hdr >= 0, size >= 0 else { return nil }
        let nameLen = archiveName(of: entry).utf8.count
        let (a, o1) = hdr.addingReportingOverflow(ODCHeader.length)
        let (b, o2) = a.addingReportingOverflow(nameLen)
        let (c, o3) = b.addingReportingOverflow(1)
        let (end, o4) = c.addingReportingOverflow(size)
        guard !o1, !o2, !o3, !o4 else { return nil }
        return end
    }

    /// Validates format, XIP metadata, chunk monotonicity, path safety, symlink containment,
    /// and complete chunk coverage for every file entry.
    public func validate() throws {
        guard format == Self.supportedFormat else {
            throw AppleXIPIndexError.unsupportedFormat(format)
        }
        guard !sdkName.isEmpty, !sdkVersion.isEmpty, !sdkPrefix.isEmpty else {
            throw AppleXIPIndexError.malformed("sdkName, sdkVersion, and sdkPrefix must be non-empty.")
        }
        let (contentEnd, contentOverflow) = xip.contentOffset.addingReportingOverflow(xip.contentLength)
        guard xip.size > 0, xip.contentOffset >= 0, xip.contentLength >= 0,
              !contentOverflow, contentEnd <= xip.size else {
            throw AppleXIPIndexError.invalidXIPMetadata("contentOffset/contentLength out of range for xip.size")
        }

        try validateChunks()
        try validateEntries()
    }

    /// Groups consecutive pbzx chunks into byte-range requests, keeping multi-chunk files intact.
    public func groupedChunkRuns(
        excludingCompletedPaths completed: Set<String> = [],
        maxRunBytes: Int = 32 * 1024 * 1024
    ) -> [ChunkRun] {
        let pendingFiles = fileEntries.filter { !completed.contains($0.path) }

        let activeChunks: [Chunk]
        if fileEntries.isEmpty {
            activeChunks = chunks
        } else {
            if pendingFiles.isEmpty { return [] }
            var neededChunkIDs = Set<Int>()
            for file in pendingFiles {
                for id in coveringChunkIndices(for: file) {
                    neededChunkIDs.insert(id)
                }
            }
            activeChunks = chunks.filter { neededChunkIDs.contains($0.i) }
        }

        guard !activeChunks.isEmpty else { return [] }

        // Build contiguous runs where consecutive chunks are adjacent in both compressed and uncompressed streams.
        var runs: [[Chunk]] = []
        var current: [Chunk] = [activeChunks[0]]

        for next in activeChunks.dropFirst() {
            let prev = current[current.count - 1]
            let prevCompEnd = prev.off + prev.clen + Self.pbzxChunkHeaderLength
            let prevUncompEnd = prev.uoff + prev.ulen
            let isConsecutive = (next.i == prev.i + 1) && (next.off == prevCompEnd) && (next.uoff == prevUncompEnd)

            if isConsecutive {
                let proposedSpan = (next.off + next.clen) - current[0].off
                let boundaryHasSpanningFile = hasFileSpanningBoundary(atUncompressedOffset: prevUncompEnd, in: pendingFiles)
                if proposedSpan <= maxRunBytes || boundaryHasSpanningFile {
                    current.append(next)
                    continue
                }
            }
            runs.append(current)
            current = [next]
        }
        runs.append(current)

        return runs.map { runChunks in
            let lo = runChunks[0].off
            let last = runChunks[runChunks.count - 1]
            let hi = last.off + last.clen
            let uStart = runChunks[0].uoff
            let uEnd = last.uoff + last.ulen
            let runFiles = pendingFiles.filter { entry in
                guard let hdr = entry.hdr, let end = dataEnd(of: entry) else { return false }
                return hdr >= uStart && end <= uEnd
            }
            return ChunkRun(chunks: runChunks, byteRange: lo..<hi, files: runFiles)
        }
    }

    // MARK: - Private Validation Helpers

    private func validateChunks() throws {
        var previous: Chunk?
        for chunk in chunks {
            guard chunk.i >= 0, chunk.off >= 0, chunk.clen > 0, chunk.ulen > 0, chunk.uoff >= 0 else {
                throw AppleXIPIndexError.invalidChunk(chunk.i, "negative offset or non-positive length")
            }
            let (compEnd, cOver) = chunk.off.addingReportingOverflow(chunk.clen)
            let (_, uOver) = chunk.uoff.addingReportingOverflow(chunk.ulen)
            guard !cOver, !uOver, compEnd <= xip.size else {
                throw AppleXIPIndexError.invalidChunk(chunk.i, "chunk exceeds xip.size or overflows")
            }
            if chunk.raw, chunk.clen != chunk.ulen {
                throw AppleXIPIndexError.invalidChunk(chunk.i, "raw chunk must have clen == ulen")
            }
            if let prev = previous {
                guard chunk.i > prev.i else {
                    throw AppleXIPIndexError.invalidChunk(chunk.i, "chunks must be strictly sorted by i")
                }
                let prevCompEnd = prev.off + prev.clen
                let prevUncompEnd = prev.uoff + prev.ulen
                guard chunk.off >= prevCompEnd, chunk.uoff >= prevUncompEnd else {
                    throw AppleXIPIndexError.invalidChunk(chunk.i, "overlapping chunk offsets")
                }
                if chunk.i == prev.i + 1 {
                    let (expectedOff, hOver) = prevCompEnd.addingReportingOverflow(Self.pbzxChunkHeaderLength)
                    guard !hOver, chunk.off == expectedOff, chunk.uoff == prevUncompEnd else {
                        throw AppleXIPIndexError.invalidChunk(chunk.i, "consecutive chunks must align across 16-byte pbzx header")
                    }
                }
            }
            previous = chunk
        }
    }

    private func validateEntries() throws {
        var seenPaths = Set<String>()
        for entry in entries {
            try Self.validateRelativePath(entry.path)
            guard seenPaths.insert(entry.path).inserted else {
                throw AppleXIPIndexError.invalidEntry(entry.path, "duplicate entry path")
            }
            switch entry.kind {
            case .dir:
                break
            case .symlink:
                guard let target = entry.target, !target.isEmpty else {
                    throw AppleXIPIndexError.invalidEntry(entry.path, "symlink missing target")
                }
                try Self.validateContainedSymlink(path: entry.path, target: target)
            case .file:
                guard let hdr = entry.hdr, hdr >= 0, let size = entry.size, size >= 0 else {
                    throw AppleXIPIndexError.invalidEntry(entry.path, "file missing hdr or size")
                }
                guard let sha = entry.sha256, Self.isValidSHA256Hex(sha) else {
                    throw AppleXIPIndexError.invalidEntry(entry.path, "file missing valid 64-char hex sha256")
                }
                guard let end = dataEnd(of: entry) else {
                    throw AppleXIPIndexError.invalidEntry(entry.path, "entry range overflow")
                }
                guard isUncompressedRangeCovered(start: hdr, end: end) else {
                    throw AppleXIPIndexError.uncoveredEntry(entry.path)
                }
            }
        }
    }

    private func isUncompressedRangeCovered(start: Int, end: Int) -> Bool {
        guard start < end else { return true }
        var cursor = start
        for chunk in chunks {
            let chunkEnd = chunk.uoff + chunk.ulen
            if chunkEnd <= cursor { continue }
            if chunk.uoff > cursor { return false }
            cursor = min(end, chunkEnd)
            if cursor >= end { return true }
        }
        return cursor >= end
    }

    private func coveringChunkIndices(for entry: Entry) -> [Int] {
        guard let start = entry.hdr, let end = dataEnd(of: entry), start < end else { return [] }
        return chunks.compactMap { chunk in
            let chunkEnd = chunk.uoff + chunk.ulen
            return (chunkEnd > start && chunk.uoff < end) ? chunk.i : nil
        }
    }

    private func hasFileSpanningBoundary(atUncompressedOffset boundary: Int, in files: [Entry]) -> Bool {
        files.contains { entry in
            guard let start = entry.hdr, let end = dataEnd(of: entry) else { return false }
            return start < boundary && end > boundary
        }
    }

    internal static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("\\"),
              !path.contains("\\"),
              !path.utf8.contains(0) else {
            throw AppleXIPIndexError.unsafePath(path)
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            let s = String(seg)
            guard !s.isEmpty, s != ".", s != "..", SafePath.isSafeSingleComponent(s) else {
                throw AppleXIPIndexError.unsafePath(path)
            }
        }
    }

    internal static func validateContainedSymlink(path: String, target: String) throws {
        guard !target.hasPrefix("/"), !target.hasPrefix("\\"), !target.contains("\\"), !target.utf8.contains(0) else {
            throw AppleXIPIndexError.escapingSymlink(path: path, target: target)
        }
        var stack = path.split(separator: "/").map(String.init)
        if !stack.isEmpty { stack.removeLast() }
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if stack.isEmpty {
                    throw AppleXIPIndexError.escapingSymlink(path: path, target: target)
                }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
    }

    private static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
        }
    }
}
