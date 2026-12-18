import Foundation
import RivetCore

/// Single byte-pattern match inside a Mach-O slice carrying file offset, virtual address,
/// section label, and concrete matched hex bytes.
public struct BinaryPatternMatch: Codable, Hashable, Sendable {
    public let fileOffset: UInt64
    public let virtualAddress: UInt64?
    public let sectionName: String?
    public let matchedHex: String

    public init(
        fileOffset: UInt64,
        virtualAddress: UInt64?,
        sectionName: String?,
        matchedHex: String
    ) {
        self.fileOffset = fileOffset
        self.virtualAddress = virtualAddress
        self.sectionName = sectionName
        self.matchedHex = matchedHex
    }
}

/// 4 MiB chunked `pread(2)` hex and `??` wildcard pattern scanner across `__TEXT`
/// or any specified Mach-O segment/section.
public enum BinaryPatternScanner {
    public static let defaultChunkBytes = 4 * 1024 * 1024
    private static let maxPatternBytes = 1_024

    /// Parses a hex pattern string (e.g. `"FD 7B ?? A9"` or `"DEADBEEF??01"`) into optional
    /// bytes where `nil` represents a `??` wildcard byte.
    public static func parsePattern(_ pattern: String) throws -> [UInt8?] {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RivetAnalysisError.invalidPattern(reason: "pattern must not be empty")
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        var bytes: [UInt8?] = []

        if tokens.count > 1 {
            for rawTok in tokens {
                let tok = String(rawTok)
                if tok == "??" || tok == "?" {
                    bytes.append(nil)
                } else if tok.count == 2, let value = UInt8(tok, radix: 16) {
                    bytes.append(value)
                } else {
                    try appendContiguousHex(tok, into: &bytes)
                }
            }
        } else {
            try appendContiguousHex(trimmed, into: &bytes)
        }

        guard !bytes.isEmpty else {
            throw RivetAnalysisError.invalidPattern(reason: "pattern parsed to 0 bytes")
        }
        guard bytes.count <= maxPatternBytes else {
            throw RivetAnalysisError.invalidPattern(reason: "pattern exceeds \(maxPatternBytes)-byte limit")
        }
        guard bytes.contains(where: { $0 != nil }) else {
            throw RivetAnalysisError.invalidPattern(reason: "pattern must contain at least one concrete byte")
        }
        return bytes
    }

    /// Scans a Mach-O slice backed by `BoundedFileReader` in 4 MiB chunks without full-file load.
    public static func scan(
        reader: BoundedFileReader,
        slice: MachOSliceReport,
        pattern: String,
        segmentName: String? = "__TEXT",
        sectionName: String? = nil,
        maxMatches: Int = 256,
        chunkSize: Int = defaultChunkBytes
    ) throws -> [BinaryPatternMatch] {
        try scan(
            source: .file(reader),
            slice: slice,
            pattern: pattern,
            segmentName: segmentName,
            sectionName: sectionName,
            maxMatches: maxMatches,
            chunkSize: chunkSize
        )
    }

    /// Scans a Mach-O slice backed by in-memory `Data` (safe for non-zero `startIndex`).
    public static func scan(
        data: Data,
        slice: MachOSliceReport,
        pattern: String,
        segmentName: String? = "__TEXT",
        sectionName: String? = nil,
        maxMatches: Int = 256,
        chunkSize: Int = defaultChunkBytes
    ) throws -> [BinaryPatternMatch] {
        try scan(
            source: .memory(Data(data)),
            slice: slice,
            pattern: pattern,
            segmentName: segmentName,
            sectionName: sectionName,
            maxMatches: maxMatches,
            chunkSize: chunkSize
        )
    }

    // MARK: - Chunked Scanner Core

    private struct ScanRange {
        let relOffset: UInt64
        let size: UInt64
        let vmBase: UInt64?
        let label: String?
    }

    private static func scan(
        source: MachOByteSource,
        slice: MachOSliceReport,
        pattern: String,
        segmentName: String?,
        sectionName: String?,
        maxMatches: Int,
        chunkSize: Int
    ) throws -> [BinaryPatternMatch] {
        guard maxMatches > 0 else { return [] }
        let compiled = try parsePattern(pattern)
        let effectiveChunk = max(compiled.count, min(chunkSize, BoundedFileReader.maxSingleReadBytes))
        let ranges = resolveScanRanges(slice: slice, segmentName: segmentName, sectionName: sectionName)

        var matches: [BinaryPatternMatch] = []
        matches.reserveCapacity(min(maxMatches, 64))

        for range in ranges {
            guard matches.count < maxMatches else { break }
            try scanRange(
                source: source,
                slice: slice,
                range: range,
                pattern: compiled,
                chunkBytes: effectiveChunk,
                maxMatches: maxMatches,
                into: &matches
            )
        }
        return matches
    }

    private static func resolveScanRanges(
        slice: MachOSliceReport,
        segmentName: String?,
        sectionName: String?
    ) -> [ScanRange] {
        var ranges: [ScanRange] = []

        if let sectionName {
            for seg in slice.segments {
                if let segmentName, seg.name != segmentName { continue }
                for sec in seg.sections where sec.sectionName == sectionName {
                    if sec.size > 0, sec.fileOffset < slice.sliceSize {
                        let clamped = min(sec.size, slice.sliceSize - sec.fileOffset)
                        ranges.append(ScanRange(
                            relOffset: sec.fileOffset,
                            size: clamped,
                            vmBase: sec.vmAddress,
                            label: sec.qualifiedName
                        ))
                    }
                }
            }
            return ranges
        }

        let candidateSegments = segmentName.map { target in
            slice.segments.filter { $0.name == target }
        } ?? slice.segments

        for seg in candidateSegments {
            if !seg.sections.isEmpty {
                for sec in seg.sections where sec.size > 0 && sec.fileOffset < slice.sliceSize {
                    let clamped = min(sec.size, slice.sliceSize - sec.fileOffset)
                    ranges.append(ScanRange(
                        relOffset: sec.fileOffset,
                        size: clamped,
                        vmBase: sec.vmAddress,
                        label: sec.qualifiedName
                    ))
                }
            } else if seg.fileSize > 0, seg.fileOffset < slice.sliceSize {
                let clamped = min(seg.fileSize, slice.sliceSize - seg.fileOffset)
                ranges.append(ScanRange(
                    relOffset: seg.fileOffset,
                    size: clamped,
                    vmBase: seg.vmAddress,
                    label: seg.name
                ))
            }
        }
        return ranges
    }

    private static func scanRange(
        source: MachOByteSource,
        slice: MachOSliceReport,
        range: ScanRange,
        pattern: [UInt8?],
        chunkBytes: Int,
        maxMatches: Int,
        into matches: inout [BinaryPatternMatch]
    ) throws {
        let patLen = pattern.count
        guard range.size >= UInt64(patLen) else { return }
        let overlap = patLen - 1

        var cursor: UInt64 = 0
        while cursor < range.size && matches.count < maxMatches {
            let remaining = range.size - cursor
            let toRead = Int(min(remaining, UInt64(chunkBytes)))
            if toRead < patLen { break }

            let buf = try source.readSlice(
                sliceOffset: slice.sliceOffset,
                sliceSize: slice.sliceSize,
                relativeOffset: range.relOffset + cursor,
                count: toRead
            )
            guard buf.count >= patLen else { break }

            let lastStart = buf.count - patLen
            buf.withUnsafeBytes { rawBuf in
                let bytes = rawBuf.bindMemory(to: UInt8.self)
                for idx in 0...lastStart {
                    var matched = true
                    for pIdx in 0..<patLen {
                        if let expected = pattern[pIdx], bytes[idx + pIdx] != expected {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        let relOff = range.relOffset + cursor + UInt64(idx)
                        let absOff = slice.sliceOffset.addingReportingOverflow(relOff).partialValue
                        let vmAddr: UInt64? = range.vmBase.flatMap { base in
                            let (sum, ov) = base.addingReportingOverflow(cursor + UInt64(idx))
                            return ov ? nil : sum
                        } ?? slice.vmAddress(forFileOffset: relOff)

                        var hexParts: [String] = []
                        hexParts.reserveCapacity(patLen)
                        for pIdx in 0..<patLen {
                            hexParts.append(String(format: "%02X", bytes[idx + pIdx]))
                        }
                        matches.append(
                            BinaryPatternMatch(
                                fileOffset: absOff,
                                virtualAddress: vmAddr,
                                sectionName: range.label,
                                matchedHex: hexParts.joined(separator: " ")
                            )
                        )
                        if matches.count >= maxMatches { return }
                    }
                }
            }

            if cursor + UInt64(buf.count) >= range.size {
                break
            }
            let step = max(1, buf.count - overlap)
            cursor += UInt64(step)
        }
    }

    private static func appendContiguousHex(_ token: String, into bytes: inout [UInt8?]) throws {
        var clean = token
        if clean.hasPrefix("0x") || clean.hasPrefix("0X") {
            clean = String(clean.dropFirst(2))
        }
        let chars = Array(clean)
        guard !chars.isEmpty, chars.count % 2 == 0 else {
            throw RivetAnalysisError.invalidPattern(reason: "hex token '\(token)' must have an even number of characters")
        }
        var idx = 0
        while idx < chars.count {
            let pair = String(chars[idx..<(idx + 2)])
            if pair == "??" {
                bytes.append(nil)
            } else if let byte = UInt8(pair, radix: 16) {
                bytes.append(byte)
            } else {
                throw RivetAnalysisError.invalidPattern(reason: "invalid hex byte '\(pair)'")
            }
            idx += 2
        }
    }
}
