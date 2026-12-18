import Foundation
import RivetCore

/// Bounded 4 MiB streaming byte pattern scanner and hex-dump formatter used by `ReversibleBinaryEditor`.
enum BinaryByteScanner {
    static let chunkSizeBytes: Int = 4 * 1024 * 1024 // 4 MiB

    /// Scans `url` in bounded 4 MiB chunks with boundary overlap so matches spanning chunk
    /// edges are found accurately without loading the whole file into memory.
    static func findBytes(
        in url: URL,
        pattern: Data,
        maxMatches: Int = 50
    ) throws -> [UInt64] {
        guard !pattern.isEmpty, maxMatches > 0 else { return [] }
        let needle = Array(pattern)
        guard needle.count <= chunkSizeBytes else {
            throw RivetCoreError.readLimitExceeded(requested: needle.count, limit: chunkSizeBytes)
        }

        let reader = try BoundedFileReader(url: url)
        guard reader.fileSize >= UInt64(needle.count) else { return [] }

        var matches: [UInt64] = []
        matches.reserveCapacity(min(maxMatches, 64))

        let overlap = needle.count - 1
        var fileCursor: UInt64 = 0
        var carry: [UInt8] = []

        while fileCursor < reader.fileSize && matches.count < maxMatches {
            let chunkData = try reader.readUpTo(offset: fileCursor, maxCount: chunkSizeBytes)
            guard !chunkData.isEmpty else { break }

            let carryCount = carry.count
            var window: [UInt8]
            if carryCount > 0 {
                window = carry
                window.append(contentsOf: chunkData)
            } else {
                window = Array(chunkData)
            }

            let windowBaseOffset = fileCursor - UInt64(carryCount)
            let searchLimit = window.count - needle.count
            if searchLimit >= 0 {
                let firstByte = needle[0]
                var idx = 0
                while idx <= searchLimit && matches.count < maxMatches {
                    if window[idx] == firstByte {
                        var matched = true
                        if needle.count > 1 {
                            for j in 1..<needle.count where window[idx + j] != needle[j] {
                                matched = false
                                break
                            }
                        }
                        if matched {
                            let (matchOffset, overflow) = windowBaseOffset.addingReportingOverflow(UInt64(idx))
                            if !overflow {
                                matches.append(matchOffset)
                            }
                        }
                    }
                    idx += 1
                }
            }

            let (nextCursor, cursorOverflow) = fileCursor.addingReportingOverflow(UInt64(chunkData.count))
            guard !cursorOverflow else { break }
            fileCursor = nextCursor

            if overlap > 0 && window.count >= overlap {
                carry = Array(window.suffix(overlap))
            } else {
                carry = window
            }
        }

        return matches
    }

    static func formatHexLines(bytes: Data, baseOffset: UInt64) -> [String] {
        guard !bytes.isEmpty else { return [] }
        let normalized = Data(bytes)
        var lines: [String] = []
        lines.reserveCapacity((normalized.count + 15) / 16)

        var rowOffset = 0
        while rowOffset < normalized.count {
            let (addr, overflow) = baseOffset.addingReportingOverflow(UInt64(rowOffset))
            let rowAddr = overflow ? baseOffset : addr
            let addrHex = ARM64InstructionTables.hexPadded(rowAddr, width: 8)
            let rowCount = min(16, normalized.count - rowOffset)

            var hexPart = ""
            hexPart.reserveCapacity(49)
            var asciiPart = ""
            asciiPart.reserveCapacity(16)

            for col in 0..<16 {
                if col == 8 {
                    hexPart.append(" ")
                }
                if col < rowCount, let byte = normalized.rivetReadUInt8(at: rowOffset + col) {
                    hexPart.append(hexByte(byte))
                    hexPart.append(col == 15 ? "" : " ")
                    if byte >= 0x20 && byte <= 0x7E {
                        asciiPart.append(Character(UnicodeScalar(byte)))
                    } else {
                        asciiPart.append(".")
                    }
                } else {
                    hexPart.append(col == 15 ? "  " : "   ")
                }
            }

            lines.append("\(addrHex)  \(hexPart)  |\(asciiPart)|")
            rowOffset += 16
        }
        return lines
    }

    private static func hexByte(_ byte: UInt8) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: [digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]], as: UTF8.self)
    }
}
