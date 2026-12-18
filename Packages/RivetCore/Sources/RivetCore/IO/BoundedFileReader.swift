import Darwin
import Foundation

/// Thread-safe, bounded, offset-addressed POSIX `pread(2)` file reader.
/// Never loads an entire archive or binary into RAM at once and enforces strict
/// regular-file checks, single-read caps, and overflow-checked bounds.
public final class BoundedFileReader: @unchecked Sendable {
    /// Hard cap for any single bounded read operation (16 MiB).
    public static let maxSingleReadBytes: Int = 16 * 1024 * 1024

    public let fileSize: UInt64
    public let url: URL

    private let fileDescriptor: Int32

    public init(url: URL) throws {
        self.url = url
        let fd = url.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw RivetCoreError.fileOpenFailed(path: url.path, errnoCode: errno)
        }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw RivetCoreError.fileOpenFailed(path: url.path, errnoCode: err)
        }

        guard (st.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            throw RivetCoreError.notRegularFile(path: url.path)
        }

        guard st.st_size >= 0 else {
            Darwin.close(fd)
            throw RivetCoreError.arithmeticOverflow(context: "negative fstat size for \(url.path)")
        }

        self.fileDescriptor = fd
        self.fileSize = UInt64(st.st_size)
    }

    deinit {
        Darwin.close(fileDescriptor)
    }

    /// Reads exactly `count` bytes starting at `offset`. Throws on negative counts,
    /// limit violations, overflow, out-of-bounds ranges, or short reads.
    public func readData(offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: count, fileSize: fileSize)
        }
        guard count <= Self.maxSingleReadBytes else {
            throw RivetCoreError.readLimitExceeded(requested: count, limit: Self.maxSingleReadBytes)
        }
        let (endOffset, overflow) = offset.addingReportingOverflow(UInt64(count))
        guard !overflow else {
            throw RivetCoreError.arithmeticOverflow(context: "readData(offset: \(offset), count: \(count))")
        }
        guard endOffset <= fileSize else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: count, fileSize: fileSize)
        }
        if count == 0 {
            return Data()
        }
        guard endOffset <= UInt64(Int64.max) else {
            throw RivetCoreError.arithmeticOverflow(context: "off_t range exceeded at \(endOffset)")
        }

        var buffer = Data(count: count)
        var totalRead = 0

        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                throw RivetCoreError.readFailed(path: url.path, errnoCode: EINVAL)
            }
            while totalRead < count {
                let currentOffset = off_t(offset) + off_t(totalRead)
                let remaining = count - totalRead
                let bytesRead = Darwin.pread(
                    fileDescriptor,
                    baseAddress.advanced(by: totalRead),
                    remaining,
                    currentOffset
                )
                if bytesRead < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw RivetCoreError.readFailed(path: url.path, errnoCode: err)
                }
                if bytesRead == 0 {
                    throw RivetCoreError.shortRead(path: url.path, expected: count, actual: totalRead)
                }
                totalRead += bytesRead
            }
        }

        return buffer
    }

    /// Reads up to `maxCount` bytes starting at `offset`, clamping at EOF.
    /// Returns empty `Data` if `offset >= fileSize` or `maxCount == 0`.
    public func readUpTo(offset: UInt64, maxCount: Int) throws -> Data {
        guard maxCount >= 0 else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: maxCount, fileSize: fileSize)
        }
        guard maxCount <= Self.maxSingleReadBytes else {
            throw RivetCoreError.readLimitExceeded(requested: maxCount, limit: Self.maxSingleReadBytes)
        }
        guard offset < fileSize, maxCount > 0 else {
            return Data()
        }
        let available = fileSize - offset
        let toRead = Int(Swift.min(available, UInt64(maxCount)))
        return try readData(offset: offset, count: toRead)
    }

    /// Reads `count` bytes from within a bounded slice `[sliceOffset, sliceOffset + sliceSize)`
    /// at `relativeOffset`, verifying both slice bounds and file bounds with overflow checks.
    public func readSliceData(
        sliceOffset: UInt64,
        sliceSize: UInt64,
        relativeOffset: UInt64,
        count: Int
    ) throws -> Data {
        guard count >= 0 else {
            throw RivetCoreError.offsetOutOfBounds(offset: relativeOffset, requested: count, fileSize: sliceSize)
        }
        guard count <= Self.maxSingleReadBytes else {
            throw RivetCoreError.readLimitExceeded(requested: count, limit: Self.maxSingleReadBytes)
        }

        let (sliceEnd, sliceOverflow) = sliceOffset.addingReportingOverflow(sliceSize)
        guard !sliceOverflow else {
            throw RivetCoreError.arithmeticOverflow(context: "slice end (\(sliceOffset) + \(sliceSize))")
        }
        guard sliceEnd <= fileSize else {
            throw RivetCoreError.offsetOutOfBounds(
                offset: sliceOffset,
                requested: Int(Swift.min(sliceSize, UInt64(Int.max))),
                fileSize: fileSize
            )
        }

        let (relEnd, relOverflow) = relativeOffset.addingReportingOverflow(UInt64(count))
        guard !relOverflow else {
            throw RivetCoreError.arithmeticOverflow(context: "slice relative range (\(relativeOffset) + \(count))")
        }
        guard relEnd <= sliceSize else {
            throw RivetCoreError.offsetOutOfBounds(offset: relativeOffset, requested: count, fileSize: sliceSize)
        }

        let (absoluteOffset, absOverflow) = sliceOffset.addingReportingOverflow(relativeOffset)
        guard !absOverflow else {
            throw RivetCoreError.arithmeticOverflow(context: "absolute slice offset")
        }
        return try readData(offset: absoluteOffset, count: count)
    }

    /// Reads a NUL-terminated UTF-8 string starting at `offset`, capped at `maxLength` bytes.
    public func readCString(offset: UInt64, maxLength: Int = 512) throws -> String {
        guard maxLength > 0 else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: maxLength, fileSize: fileSize)
        }
        guard maxLength <= Self.maxSingleReadBytes else {
            throw RivetCoreError.readLimitExceeded(requested: maxLength, limit: Self.maxSingleReadBytes)
        }
        guard offset < fileSize else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: 1, fileSize: fileSize)
        }

        let chunk = try readUpTo(offset: offset, maxCount: maxLength)
        if let nulIndex = chunk.firstIndex(of: 0) {
            return String(decoding: chunk[chunk.startIndex..<nulIndex], as: UTF8.self)
        }
        return String(decoding: chunk, as: UTF8.self)
    }

    public func readUInt16(offset: UInt64, bigEndian: Bool = false) throws -> UInt16 {
        let data = try readData(offset: offset, count: 2)
        guard let value = data.rivetReadUInt16(at: 0, bigEndian: bigEndian) else {
            throw RivetCoreError.shortRead(path: url.path, expected: 2, actual: data.count)
        }
        return value
    }

    public func readUInt32(offset: UInt64, bigEndian: Bool = false) throws -> UInt32 {
        let data = try readData(offset: offset, count: 4)
        guard let value = data.rivetReadUInt32(at: 0, bigEndian: bigEndian) else {
            throw RivetCoreError.shortRead(path: url.path, expected: 4, actual: data.count)
        }
        return value
    }

    public func readUInt64(offset: UInt64, bigEndian: Bool = false) throws -> UInt64 {
        let data = try readData(offset: offset, count: 8)
        guard let value = data.rivetReadUInt64(at: 0, bigEndian: bigEndian) else {
            throw RivetCoreError.shortRead(path: url.path, expected: 8, actual: data.count)
        }
        return value
    }

    /// Identifies thin 32/64-bit Mach-O binaries and Mach-O Universal/FAT binaries while
    /// disambiguating `0xCAFEBABE` Java `.class` files (whose major version >= 45).
    public static func isMachOFile(at url: URL) -> Bool {
        guard let reader = try? BoundedFileReader(url: url), reader.fileSize >= 28 else {
            return false
        }
        guard let magicBE = try? reader.readUInt32(offset: 0, bigEndian: true) else {
            return false
        }

        switch magicBE {
        case 0xFEED_FACE, 0xCEFA_EDFE:
            // Thin 32-bit Mach-O (big-endian or little-endian)
            return reader.fileSize >= 28
        case 0xFEED_FACF, 0xCFFA_EDFE:
            // Thin 64-bit Mach-O (big-endian or little-endian)
            return reader.fileSize >= 32
        case 0xCAFE_BABE:
            return isValidFatHeader(reader: reader, entrySize: 20)
        case 0xCAFE_BABF:
            return isValidFatHeader(reader: reader, entrySize: 32)
        default:
            return false
        }
    }

    /// Validates a Mach-O FAT header and rejects Java `.class` files that share `0xCAFEBABE`.
    /// Java class files store `(minor_version << 16) | major_version` at bytes 4..7 where
    /// `major_version >= 45`, whereas Mach-O FAT binaries have `1 <= nfat_arch <= 30` and
    /// well-formed `fat_arch` slice offsets inside the file.
    private static func isValidFatHeader(reader: BoundedFileReader, entrySize: UInt64) -> Bool {
        guard let nfatArch = try? reader.readUInt32(offset: 4, bigEndian: true) else {
            return false
        }
        guard nfatArch >= 1, nfatArch <= 30 else {
            return false
        }
        let (tableBytes, mulOverflow) = UInt64(nfatArch).multipliedReportingOverflow(by: entrySize)
        guard !mulOverflow else { return false }
        let (headerEnd, addOverflow) = UInt64(8).addingReportingOverflow(tableBytes)
        guard !addOverflow, headerEnd <= reader.fileSize else { return false }

        // Validate first fat_arch slice offset and size fit inside the file.
        if entrySize == 20 {
            guard let sliceOffset = try? reader.readUInt32(offset: 16, bigEndian: true),
                  let sliceSize = try? reader.readUInt32(offset: 20, bigEndian: true) else {
                return false
            }
            let (sliceEnd, endOverflow) = UInt64(sliceOffset).addingReportingOverflow(UInt64(sliceSize))
            return !endOverflow && UInt64(sliceOffset) >= headerEnd && sliceSize > 0 && sliceEnd <= reader.fileSize
        } else {
            guard let sliceOffset = try? reader.readUInt64(offset: 16, bigEndian: true),
                  let sliceSize = try? reader.readUInt64(offset: 24, bigEndian: true) else {
                return false
            }
            let (sliceEnd, endOverflow) = sliceOffset.addingReportingOverflow(sliceSize)
            return !endOverflow && sliceOffset >= headerEnd && sliceSize > 0 && sliceEnd <= reader.fileSize
        }
    }
}
