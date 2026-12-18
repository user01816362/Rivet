import Compression
import Foundation
import RivetCore

/// Safety bounds enforced by `SafeZipArchiveReader` against zip bombs and pathological archives.
public struct ZipSafetyLimits: Equatable, Hashable, Sendable {
    public let maxExpandedBytes: UInt64
    public let maxEntryCount: Int
    public let maxCompressionRatio: Double

    public static let `default` = ZipSafetyLimits(
        maxExpandedBytes: 2 * 1024 * 1024 * 1024,
        maxEntryCount: 50_000,
        maxCompressionRatio: 100.0
    )

    public init(
        maxExpandedBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maxEntryCount: Int = 50_000,
        maxCompressionRatio: Double = 100.0
    ) {
        self.maxExpandedBytes = maxExpandedBytes
        self.maxEntryCount = maxEntryCount
        self.maxCompressionRatio = maxCompressionRatio
    }
}

/// Metadata for a single validated entry in a ZIP archive central directory.
public struct ZipEntryRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let compressionMethod: UInt16
    public let crc32: UInt32
    public let isEncrypted: Bool
    public let isDirectory: Bool
    public let localHeaderOffset: UInt64
    public let externalAttributes: UInt32
    public let generalPurposeFlags: UInt16

    public var isSymlink: Bool {
        let unixMode = (externalAttributes >> 16) & 0o170000
        return unixMode == 0o120000
    }

    public init(
        path: String,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        compressionMethod: UInt16,
        crc32: UInt32,
        isEncrypted: Bool,
        isDirectory: Bool,
        localHeaderOffset: UInt64,
        externalAttributes: UInt32 = 0,
        generalPurposeFlags: UInt16 = 0
    ) {
        self.path = path
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.compressionMethod = compressionMethod
        self.crc32 = crc32
        self.isEncrypted = isEncrypted
        self.isDirectory = isDirectory
        self.localHeaderOffset = localHeaderOffset
        self.externalAttributes = externalAttributes
        self.generalPurposeFlags = generalPurposeFlags
    }

    private enum CodingKeys: String, CodingKey {
        case path, compressedSize, uncompressedSize, compressionMethod, crc32
        case isEncrypted, isDirectory, localHeaderOffset, externalAttributes, generalPurposeFlags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try c.decode(String.self, forKey: .path)
        self.compressedSize = try c.decode(UInt64.self, forKey: .compressedSize)
        self.uncompressedSize = try c.decode(UInt64.self, forKey: .uncompressedSize)
        self.compressionMethod = try c.decode(UInt16.self, forKey: .compressionMethod)
        self.crc32 = try c.decode(UInt32.self, forKey: .crc32)
        self.isEncrypted = try c.decode(Bool.self, forKey: .isEncrypted)
        self.isDirectory = try c.decode(Bool.self, forKey: .isDirectory)
        self.localHeaderOffset = try c.decode(UInt64.self, forKey: .localHeaderOffset)
        self.externalAttributes = try c.decodeIfPresent(UInt32.self, forKey: .externalAttributes) ?? 0
        self.generalPurposeFlags = try c.decodeIfPresent(UInt16.self, forKey: .generalPurposeFlags) ?? 0
    }
}

/// Complete central directory listing plus non-fatal warnings (e.g., encrypted entries).
public struct ZipArchiveListing: Equatable, Hashable, Sendable {
    public let entries: [ZipEntryRecord]
    public let warnings: [AnalysisWarning]
    public let totalCompressedBytes: UInt64
    public let totalUncompressedBytes: UInt64

    public init(
        entries: [ZipEntryRecord],
        warnings: [AnalysisWarning],
        totalCompressedBytes: UInt64,
        totalUncompressedBytes: UInt64
    ) {
        self.entries = entries
        self.warnings = warnings
        self.totalCompressedBytes = totalCompressedBytes
        self.totalUncompressedBytes = totalUncompressedBytes
    }
}

/// Internal bounded streaming raw-DEFLATE inflater and ZIP64 extra-field parser.
enum ZipInflateHelper {
    /// Minimum uncompressed entry size (1 MiB) before applying compression-ratio zip-bomb checks,
    /// so legitimate small `.plist`/`.strings` files in real IPAs are never falsely rejected.
    static let minBytesForRatioCheck: UInt64 = 1_048_576

    static func verifyCompressionRatio(
        path: String,
        compressed: UInt64,
        uncompressed: UInt64,
        limit: Double
    ) throws {
        guard uncompressed >= minBytesForRatioCheck else {
            return
        }
        if compressed == 0 {
            throw RivetAnalysisError.zipCompressionRatioExceeded(
                path: path,
                ratio: .infinity,
                limit: limit
            )
        }
        let ratio = Double(uncompressed) / Double(compressed)
        if !ratio.isFinite || ratio > limit {
            throw RivetAnalysisError.zipCompressionRatioExceeded(
                path: path,
                ratio: ratio.isFinite ? ratio : .infinity,
                limit: limit
            )
        }
    }

    static func parseZip64ExtraField(
        _ extra: Data,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localHeaderOffset: inout UInt64,
        needUncompressed: Bool,
        needCompressed: Bool,
        needOffset: Bool
    ) {
        var pos = 0
        while pos + 4 <= extra.count {
            let headerID = extra.rivetReadUInt16(at: pos) ?? 0
            let dataSize = Int(extra.rivetReadUInt16(at: pos + 2) ?? 0)
            let fieldStart = pos + 4
            let (fieldEnd, overflow) = fieldStart.addingReportingOverflow(dataSize)
            guard !overflow, fieldEnd <= extra.count else { break }

            if headerID == 0x0001 {
                var fieldPos = fieldStart
                if needUncompressed, fieldPos + 8 <= fieldEnd, let val = extra.rivetReadUInt64(at: fieldPos) {
                    uncompressedSize = val
                    fieldPos += 8
                }
                if needCompressed, fieldPos + 8 <= fieldEnd, let val = extra.rivetReadUInt64(at: fieldPos) {
                    compressedSize = val
                    fieldPos += 8
                }
                if needOffset, fieldPos + 8 <= fieldEnd, let val = extra.rivetReadUInt64(at: fieldPos) {
                    localHeaderOffset = val
                }
                return
            }
            pos = fieldEnd
        }
    }

    static func inflateBounded(
        _ compressedData: Data,
        path: String,
        maxBytes: Int,
        compressedBytes: UInt64,
        limits: ZipSafetyLimits
    ) throws -> Data {
        let normalized = Data(compressedData)
        if normalized.isEmpty {
            return Data()
        }

        let rawStream = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<compression_stream>.size,
            alignment: MemoryLayout<compression_stream>.alignment
        )
        defer { rawStream.deallocate() }
        rawStream.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<compression_stream>.size)
        let streamPtr = rawStream.assumingMemoryBound(to: compression_stream.self)

        let initStatus = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw RivetAnalysisError.decompressionFailed(path: path, reason: "compression_stream_init failed")
        }
        defer { _ = compression_stream_destroy(streamPtr) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)

        try normalized.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                throw RivetAnalysisError.decompressionFailed(path: path, reason: "empty source pointer")
            }
            streamPtr.pointee.src_ptr = srcBase
            streamPtr.pointee.src_size = normalized.count

            while true {
                var produced = 0
                let status: compression_status = try chunk.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else {
                        throw RivetAnalysisError.decompressionFailed(path: path, reason: "empty destination buffer")
                    }
                    streamPtr.pointee.dst_ptr = dstBase
                    streamPtr.pointee.dst_size = dstBuf.count
                    let result = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    produced = dstBuf.count - streamPtr.pointee.dst_size
                    return result
                }

                if produced > 0 {
                    let (newCount, overflow) = output.count.addingReportingOverflow(produced)
                    if overflow || newCount > maxBytes {
                        throw RivetAnalysisError.zipEntryTooLarge(
                            path: path,
                            size: overflow ? UInt64.max : UInt64(newCount),
                            limit: maxBytes
                        )
                    }
                    if UInt64(newCount) > limits.maxExpandedBytes {
                        throw RivetAnalysisError.zipExpandedSizeExceeded(
                            expandedBytes: UInt64(newCount),
                            limit: limits.maxExpandedBytes
                        )
                    }
                    try verifyCompressionRatio(
                        path: path,
                        compressed: compressedBytes,
                        uncompressed: UInt64(newCount),
                        limit: limits.maxCompressionRatio
                    )
                    output.append(contentsOf: chunk[0..<produced])
                }

                if status == COMPRESSION_STATUS_END {
                    break
                }
                if status == COMPRESSION_STATUS_ERROR {
                    throw RivetAnalysisError.decompressionFailed(path: path, reason: "deflate stream error")
                }
                if produced == 0 && streamPtr.pointee.src_size == 0 {
                    throw RivetAnalysisError.decompressionFailed(path: path, reason: "truncated deflate stream")
                }
            }
        }
        return output
    }
}
