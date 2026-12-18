import Compression
import Foundation

/// Pure-Swift deterministic ZIP archive builder with IEEE CRC-32 and Apple `Compression`
/// raw DEFLATE (method 8) plus uncompressed stored (method 0) entries.
public enum MinimalZipBuilder {
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            if (value & 1) != 0 {
                value = 0xEDB8_8320 ^ (value >> 1)
            } else {
                value >>= 1
            }
        }
        return value
    }

    /// Deterministic DOS timestamp (2025-01-01 00:00:00) so generated archives are byte-reproducible.
    private static let fixedModTime: UInt16 = 0x0000
    private static let fixedModDate: UInt16 = 0x5A21

    /// Computes standard IEEE 802.3 CRC-32 (polynomial `0xEDB88320`).
    public static func crc32(_ data: Data) -> UInt32 {
        crc32Update(0, data: data)
    }

    /// Incrementally updates a standard IEEE 802.3 CRC-32 checksum with `data`.
    /// Pass `0` as the initial `crc` for the first chunk.
    public static func crc32Update(_ crc: UInt32, data: Data) -> UInt32 {
        if data.isEmpty {
            return crc
        }
        return data.withUnsafeBytes { rawBuffer in
            var state = ~crc
            for byte in rawBuffer {
                let tableIndex = Int((state ^ UInt32(byte)) & 0xFF)
                state = crcTable[tableIndex] ^ (state >> 8)
            }
            return ~state
        }
    }

    /// Compresses `data` into raw RFC 1951 DEFLATE bytes (suitable for ZIP method 8)
    /// using Apple's `Compression` framework (`COMPRESSION_ZLIB`).
    public static func rawDeflate(_ data: Data) throws -> Data {
        if data.isEmpty {
            // Canonical 2-byte final empty fixed-Huffman raw deflate block.
            return Data([0x03, 0x00])
        }

        let dstCapacity = max(data.count + (data.count / 10) + 512, 512)
        var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)
        let normalized = Data(data)

        let encodedSize: Int = normalized.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return dstBuffer.withUnsafeMutableBufferPointer { dstPtr in
                guard let dstBase = dstPtr.baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    normalized.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }

        guard encodedSize > 0 else {
            throw RivetCoreError.compressionFailed(
                reason: "compression_encode_buffer failed for \(normalized.count) bytes"
            )
        }
        return Data(dstBuffer.prefix(encodedSize))
    }

    /// Decompresses raw RFC 1951 DEFLATE bytes (ZIP method 8) with a strict output cap.
    /// Allocates `maxOutputBytes + 1` bytes so an exact `maxOutputBytes` payload is never
    /// confused with silent truncation.
    public static func rawInflate(_ data: Data, maxOutputBytes: Int) throws -> Data {
        guard maxOutputBytes >= 0 else {
            throw RivetCoreError.compressionFailed(reason: "maxOutputBytes must be non-negative")
        }
        let normalized = Data(data)
        if normalized.isEmpty {
            return Data()
        }
        if normalized.count == 2,
           normalized.rivetReadUInt8(at: 0) == 0x03,
           normalized.rivetReadUInt8(at: 1) == 0x00 {
            return Data()
        }
        if maxOutputBytes == 0 {
            throw RivetCoreError.compressionFailed(
                reason: "decompressed output exceeded maxOutputBytes limit (0)"
            )
        }

        let (allocCapacity, capOverflow) = maxOutputBytes.addingReportingOverflow(1)
        guard !capOverflow else {
            throw RivetCoreError.compressionFailed(reason: "maxOutputBytes + 1 overflow")
        }

        var dstBuffer = [UInt8](repeating: 0, count: allocCapacity)
        let decodedSize: Int = normalized.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return dstBuffer.withUnsafeMutableBufferPointer { dstPtr in
                guard let dstBase = dstPtr.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    allocCapacity,
                    srcBase,
                    normalized.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }

        guard decodedSize > 0 else {
            throw RivetCoreError.compressionFailed(
                reason: "compression_decode_buffer returned 0 bytes"
            )
        }
        guard decodedSize <= maxOutputBytes else {
            throw RivetCoreError.compressionFailed(
                reason: "decompressed output exceeded maxOutputBytes limit (\(maxOutputBytes))"
            )
        }
        return Data(dstBuffer.prefix(decodedSize))
    }

    /// Builds a valid deterministic ZIP32 archive containing stored (method 0) and/or
    /// raw-deflated (method 8) entries.
    public static func buildArchive(
        entries: [(path: String, data: Data, compress: Bool)]
    ) throws -> Data {
        guard entries.count <= Int(UInt16.max) else {
            throw RivetCoreError.compressionFailed(reason: "Entry count exceeds ZIP32 limit")
        }

        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameBytes = Data(entry.path.utf8)
            guard nameBytes.count <= Int(UInt16.max) else {
                throw RivetCoreError.compressionFailed(
                    reason: "Entry path '\(entry.path)' exceeds ZIP filename length limit"
                )
            }

            let uncompressedData = Data(entry.data)
            let checksum = crc32(uncompressedData)
            let method: UInt16
            let payload: Data
            if entry.compress {
                method = 8
                payload = try rawDeflate(uncompressedData)
            } else {
                method = 0
                payload = uncompressedData
            }

            guard archive.count <= Int(UInt32.max),
                  payload.count <= Int(UInt32.max),
                  uncompressedData.count <= Int(UInt32.max) else {
                throw RivetCoreError.compressionFailed(reason: "Archive exceeds ZIP32 4 GiB limit")
            }

            let localHeaderOffset = UInt32(archive.count)
            let compressedSize = UInt32(payload.count)
            let uncompressedSize = UInt32(uncompressedData.count)
            let nameLength = UInt16(nameBytes.count)

            // Local File Header (30 bytes + filename)
            appendUInt32LE(0x0403_4B50, to: &archive)
            appendUInt16LE(20, to: &archive)         // Version needed (2.0)
            appendUInt16LE(0x0800, to: &archive)     // UTF-8 filename flag
            appendUInt16LE(method, to: &archive)     // Compression method (0 or 8)
            appendUInt16LE(fixedModTime, to: &archive)
            appendUInt16LE(fixedModDate, to: &archive)
            appendUInt32LE(checksum, to: &archive)
            appendUInt32LE(compressedSize, to: &archive)
            appendUInt32LE(uncompressedSize, to: &archive)
            appendUInt16LE(nameLength, to: &archive)
            appendUInt16LE(0, to: &archive)          // Extra field length
            archive.append(nameBytes)
            archive.append(payload)

            // Central Directory File Header (46 bytes + filename)
            let externalAttributes: UInt32 = entry.path.hasSuffix("/")
                ? (0o040755 << 16)
                : (0o100644 << 16)

            appendUInt32LE(0x0201_4B50, to: &centralDirectory)
            appendUInt16LE(0x0314, to: &centralDirectory) // Made by Unix (3), spec 2.0 (20)
            appendUInt16LE(20, to: &centralDirectory)     // Version needed (2.0)
            appendUInt16LE(0x0800, to: &centralDirectory) // UTF-8 filename flag
            appendUInt16LE(method, to: &centralDirectory)
            appendUInt16LE(fixedModTime, to: &centralDirectory)
            appendUInt16LE(fixedModDate, to: &centralDirectory)
            appendUInt32LE(checksum, to: &centralDirectory)
            appendUInt32LE(compressedSize, to: &centralDirectory)
            appendUInt32LE(uncompressedSize, to: &centralDirectory)
            appendUInt16LE(nameLength, to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)      // Extra field length
            appendUInt16LE(0, to: &centralDirectory)      // File comment length
            appendUInt16LE(0, to: &centralDirectory)      // Disk number start
            appendUInt16LE(0, to: &centralDirectory)      // Internal file attributes
            appendUInt32LE(externalAttributes, to: &centralDirectory)
            appendUInt32LE(localHeaderOffset, to: &centralDirectory)
            centralDirectory.append(nameBytes)
        }

        guard archive.count <= Int(UInt32.max),
              centralDirectory.count <= Int(UInt32.max) else {
            throw RivetCoreError.compressionFailed(reason: "Central directory exceeds ZIP32 limit")
        }

        let centralDirectoryOffset = UInt32(archive.count)
        let centralDirectorySize = UInt32(centralDirectory.count)
        let entryCount = UInt16(entries.count)

        archive.append(centralDirectory)

        // End of Central Directory Record (22 bytes)
        appendUInt32LE(0x0605_4B50, to: &archive)
        appendUInt16LE(0, to: &archive)                   // Disk number
        appendUInt16LE(0, to: &archive)                   // Start disk
        appendUInt16LE(entryCount, to: &archive)          // Records on this disk
        appendUInt16LE(entryCount, to: &archive)          // Total records
        appendUInt32LE(centralDirectorySize, to: &archive)
        appendUInt32LE(centralDirectoryOffset, to: &archive)
        appendUInt16LE(0, to: &archive)                   // Archive comment length

        return archive
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
