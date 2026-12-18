import Foundation

/// Safe, bounds-checked, slice-aware binary reading helpers on `Data`.
/// Every helper indexes relative to `self.startIndex` so sliced `Data` values
/// (`startIndex != 0`) never trap and unaligned reads never crash on ARM64.
extension Data {
    /// Returns a normalized (`startIndex == 0`) copy of the byte range `[offset, offset + count)`,
    /// or `nil` if `offset` or `count` is negative, overflows, or exceeds `self.count`.
    public func rivetSlice(offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0 else { return nil }
        let (endOffset, overflow) = offset.addingReportingOverflow(count)
        guard !overflow, endOffset <= self.count else { return nil }
        let start = self.startIndex + offset
        let end = start + count
        return Data(self[start..<end])
    }

    /// Safely reads a single byte at `offset` relative to `self.startIndex`.
    public func rivetReadUInt8(at offset: Int) -> UInt8? {
        guard offset >= 0, offset < self.count else { return nil }
        return self[self.startIndex + offset]
    }

    /// Safely reads an unsigned 16-bit integer at `offset` relative to `self.startIndex`.
    public func rivetReadUInt16(at offset: Int, bigEndian: Bool = false) -> UInt16? {
        guard offset >= 0 else { return nil }
        let (endOffset, overflow) = offset.addingReportingOverflow(2)
        guard !overflow, endOffset <= self.count else { return nil }

        let i = self.startIndex + offset
        let b0 = UInt16(self[i])
        let b1 = UInt16(self[i + 1])
        if bigEndian {
            return (b0 << 8) | b1
        }
        return b0 | (b1 << 8)
    }

    /// Safely reads an unsigned 32-bit integer at `offset` relative to `self.startIndex`.
    public func rivetReadUInt32(at offset: Int, bigEndian: Bool = false) -> UInt32? {
        guard offset >= 0 else { return nil }
        let (endOffset, overflow) = offset.addingReportingOverflow(4)
        guard !overflow, endOffset <= self.count else { return nil }

        let i = self.startIndex + offset
        let b0 = UInt32(self[i])
        let b1 = UInt32(self[i + 1])
        let b2 = UInt32(self[i + 2])
        let b3 = UInt32(self[i + 3])
        if bigEndian {
            return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        }
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    /// Safely reads an unsigned 64-bit integer at `offset` relative to `self.startIndex`.
    public func rivetReadUInt64(at offset: Int, bigEndian: Bool = false) -> UInt64? {
        guard offset >= 0 else { return nil }
        let (endOffset, overflow) = offset.addingReportingOverflow(8)
        guard !overflow, endOffset <= self.count else { return nil }

        let i = self.startIndex + offset
        let b0 = UInt64(self[i])
        let b1 = UInt64(self[i + 1])
        let b2 = UInt64(self[i + 2])
        let b3 = UInt64(self[i + 3])
        let b4 = UInt64(self[i + 4])
        let b5 = UInt64(self[i + 5])
        let b6 = UInt64(self[i + 6])
        let b7 = UInt64(self[i + 7])

        if bigEndian {
            return (b0 << 56) | (b1 << 48) | (b2 << 40) | (b3 << 32)
                | (b4 << 24) | (b5 << 16) | (b6 << 8) | b7
        }
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
            | (b4 << 32) | (b5 << 40) | (b6 << 48) | (b7 << 56)
    }

    /// Reads a NUL-terminated UTF-8 string starting at `offset`, capped at `maxLength` bytes.
    public func rivetReadCString(at offset: Int, maxLength: Int = 512) -> String? {
        guard offset >= 0, maxLength > 0, offset < self.count else { return nil }
        let start = self.startIndex + offset
        let available = self.count - offset
        let limit = Swift.min(available, maxLength)
        let searchEnd = start + limit

        var cursor = start
        while cursor < searchEnd && self[cursor] != 0 {
            cursor += 1
        }
        return String(decoding: self[start..<cursor], as: UTF8.self)
    }
}
