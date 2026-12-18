import Compression
import Foundation
import RivetCore

/// Streams a single validated ZIP entry (stored method 0 or raw-DEFLATE method 8)
/// directly to disk in 64 KiB chunks with incremental IEEE CRC-32 verification and
/// strict expanded-size and zip-bomb ratio enforcement.
enum ZipStreamingExtractor {
    private static let chunkBytes = 65_536
    private static let localHeaderSignature: UInt32 = 0x0403_4B50

    static func resolveLocalDataOffset(
        reader: BoundedFileReader,
        for entry: ZipEntryRecord
    ) throws -> (dataOffset: UInt64, localFlags: UInt16) {
        let (lfhEnd, lfhOverflow) = entry.localHeaderOffset.addingReportingOverflow(30)
        guard !lfhOverflow, lfhEnd <= reader.fileSize else {
            throw RivetAnalysisError.malformedZipArchive(reason: "truncated local header for '\(entry.path)'")
        }
        let lfh = try reader.readData(offset: entry.localHeaderOffset, count: 30)
        guard lfh.rivetReadUInt32(at: 0) == localHeaderSignature else {
            throw RivetAnalysisError.malformedZipArchive(reason: "invalid local header signature for '\(entry.path)'")
        }
        let localFlags = lfh.rivetReadUInt16(at: 6) ?? 0
        if (localFlags & 0x0001) != 0 {
            throw RivetAnalysisError.zipEncryptedEntry(path: entry.path)
        }

        let nameLen = UInt64(lfh.rivetReadUInt16(at: 26) ?? 0)
        let extraLen = UInt64(lfh.rivetReadUInt16(at: 28) ?? 0)
        let (varLen, varOverflow) = nameLen.addingReportingOverflow(extraLen)
        guard !varOverflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "local header variable length")
        }
        let (dataOffset, offOverflow) = lfhEnd.addingReportingOverflow(varLen)
        guard !offOverflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "local header data offset")
        }
        let (dataEnd, endOverflow) = dataOffset.addingReportingOverflow(entry.compressedSize)
        guard !endOverflow, dataEnd <= reader.fileSize else {
            throw RivetAnalysisError.malformedZipArchive(reason: "entry payload out of bounds for '\(entry.path)'")
        }
        return (dataOffset, localFlags)
    }

    static func extractToFile(
        reader: BoundedFileReader,
        entry: ZipEntryRecord,
        dataOffset: UInt64,
        localFlags: UInt16,
        destinationURL: URL,
        maxUncompressedBytes: UInt64,
        limits: ZipSafetyLimits
    ) throws -> UInt64 {
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        guard FileManager.default.createFile(atPath: destinationURL.path, contents: nil) else {
            throw RivetAnalysisError.exportFailed(
                path: destinationURL.path,
                reason: "Unable to create extraction file"
            )
        }

        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let handle = try FileHandle(forWritingTo: destinationURL)
        let result: (written: UInt64, crc32: UInt32)
        do {
            switch entry.compressionMethod {
            case 0:
                result = try streamStored(
                    reader: reader,
                    entry: entry,
                    dataOffset: dataOffset,
                    handle: handle,
                    maxUncompressedBytes: maxUncompressedBytes,
                    limits: limits
                )
            case 8:
                result = try streamDeflate(
                    reader: reader,
                    entry: entry,
                    dataOffset: dataOffset,
                    handle: handle,
                    maxUncompressedBytes: maxUncompressedBytes,
                    limits: limits
                )
            default:
                try? handle.close()
                throw RivetAnalysisError.zipUnsupportedCompressionMethod(
                    path: entry.path,
                    method: entry.compressionMethod
                )
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        let hasUnpatchedDataDescriptor = (((entry.generalPurposeFlags | localFlags) & 0x0008) != 0) && entry.crc32 == 0
        if !hasUnpatchedDataDescriptor && result.crc32 != entry.crc32 {
            throw RivetAnalysisError.zipCRCMismatch(
                path: entry.path,
                expected: entry.crc32,
                actual: result.crc32
            )
        }

        succeeded = true
        return result.written
    }

    // MARK: - Method 0 (Stored)

    private static func streamStored(
        reader: BoundedFileReader,
        entry: ZipEntryRecord,
        dataOffset: UInt64,
        handle: FileHandle,
        maxUncompressedBytes: UInt64,
        limits: ZipSafetyLimits
    ) throws -> (written: UInt64, crc32: UInt32) {
        var readOffset = dataOffset
        var remaining = entry.compressedSize
        var totalWritten: UInt64 = 0
        var runningCRC: UInt32 = 0

        while remaining > 0 {
            let step = Int(min(remaining, UInt64(chunkBytes)))
            let chunk = try reader.readData(offset: readOffset, count: step)
            let (nextWritten, ov) = totalWritten.addingReportingOverflow(UInt64(chunk.count))
            if ov || nextWritten > maxUncompressedBytes {
                throw RivetAnalysisError.zipExpandedSizeExceeded(
                    expandedBytes: ov ? UInt64.max : nextWritten,
                    limit: maxUncompressedBytes
                )
            }
            if nextWritten > limits.maxExpandedBytes {
                throw RivetAnalysisError.zipExpandedSizeExceeded(
                    expandedBytes: nextWritten,
                    limit: limits.maxExpandedBytes
                )
            }
            runningCRC = MinimalZipBuilder.crc32Update(runningCRC, data: chunk)
            try handle.write(contentsOf: chunk)
            totalWritten = nextWritten
            readOffset += UInt64(chunk.count)
            remaining -= UInt64(chunk.count)
        }
        return (totalWritten, runningCRC)
    }

    // MARK: - Method 8 (Raw DEFLATE)

    private static func streamDeflate(
        reader: BoundedFileReader,
        entry: ZipEntryRecord,
        dataOffset: UInt64,
        handle: FileHandle,
        maxUncompressedBytes: UInt64,
        limits: ZipSafetyLimits
    ) throws -> (written: UInt64, crc32: UInt32) {
        if entry.compressedSize == 0 {
            if entry.uncompressedSize == 0 {
                return (0, 0)
            }
            throw RivetAnalysisError.decompressionFailed(
                path: entry.path,
                reason: "empty compressed stream for non-empty entry"
            )
        }

        let rawStream = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<compression_stream>.size,
            alignment: MemoryLayout<compression_stream>.alignment
        )
        defer { rawStream.deallocate() }
        rawStream.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<compression_stream>.size)
        let streamPtr = rawStream.assumingMemoryBound(to: compression_stream.self)

        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
            throw RivetAnalysisError.decompressionFailed(
                path: entry.path,
                reason: "compression_stream_init failed"
            )
        }
        defer { _ = compression_stream_destroy(streamPtr) }

        var readOffset = dataOffset
        var remainingCompressed = entry.compressedSize
        var outChunk = [UInt8](repeating: 0, count: chunkBytes)
        var totalWritten: UInt64 = 0
        var runningCRC: UInt32 = 0
        var streamEnded = false

        while remainingCompressed > 0 && !streamEnded {
            let step = Int(min(remainingCompressed, UInt64(chunkBytes)))
            let inData = try reader.readData(offset: readOffset, count: step)
            readOffset += UInt64(inData.count)
            remainingCompressed -= UInt64(inData.count)
            let isFinalChunk = (remainingCompressed == 0)
            let flags: Int32 = isFinalChunk ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

            try inData.withUnsafeBytes { rawSrc in
                guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                    throw RivetAnalysisError.decompressionFailed(
                        path: entry.path,
                        reason: "empty source buffer"
                    )
                }
                streamPtr.pointee.src_ptr = srcBase
                streamPtr.pointee.src_size = inData.count

                while true {
                    var produced = 0
                    let status: compression_status = try outChunk.withUnsafeMutableBufferPointer { dstBuf in
                        guard let dstBase = dstBuf.baseAddress else {
                            throw RivetAnalysisError.decompressionFailed(
                                path: entry.path,
                                reason: "empty output buffer"
                            )
                        }
                        streamPtr.pointee.dst_ptr = dstBase
                        streamPtr.pointee.dst_size = dstBuf.count
                        let rc = compression_stream_process(streamPtr, flags)
                        produced = dstBuf.count - streamPtr.pointee.dst_size
                        return rc
                    }

                    if produced > 0 {
                        let (nextWritten, ov) = totalWritten.addingReportingOverflow(UInt64(produced))
                        if ov || nextWritten > maxUncompressedBytes {
                            throw RivetAnalysisError.zipExpandedSizeExceeded(
                                expandedBytes: ov ? UInt64.max : nextWritten,
                                limit: maxUncompressedBytes
                            )
                        }
                        if nextWritten > limits.maxExpandedBytes {
                            throw RivetAnalysisError.zipExpandedSizeExceeded(
                                expandedBytes: nextWritten,
                                limit: limits.maxExpandedBytes
                            )
                        }
                        try ZipInflateHelper.verifyCompressionRatio(
                            path: entry.path,
                            compressed: entry.compressedSize,
                            uncompressed: nextWritten,
                            limit: limits.maxCompressionRatio
                        )
                        let producedData = Data(outChunk[0..<produced])
                        runningCRC = MinimalZipBuilder.crc32Update(runningCRC, data: producedData)
                        try handle.write(contentsOf: producedData)
                        totalWritten = nextWritten
                    }

                    if status == COMPRESSION_STATUS_END {
                        streamEnded = true
                        break
                    }
                    if status == COMPRESSION_STATUS_ERROR {
                        throw RivetAnalysisError.decompressionFailed(
                            path: entry.path,
                            reason: "deflate stream error"
                        )
                    }
                    if streamPtr.pointee.src_size == 0 {
                        if isFinalChunk {
                            if produced == 0 {
                                throw RivetAnalysisError.decompressionFailed(
                                    path: entry.path,
                                    reason: "truncated deflate stream"
                                )
                            }
                        } else {
                            break
                        }
                    }
                }
            }
        }

        guard streamEnded else {
            throw RivetAnalysisError.decompressionFailed(
                path: entry.path,
                reason: "deflate stream terminated before end marker"
            )
        }
        return (totalWritten, runningCRC)
    }
}
