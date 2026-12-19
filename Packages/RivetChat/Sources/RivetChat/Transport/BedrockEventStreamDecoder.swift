import Foundation

/// Errors thrown while decoding AWS Binary EventStream (`application/vnd.amazon.eventstream`) frames.
public enum BedrockEventStreamError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case invalidFrameLength(UInt32)
    case invalidHeadersLength(UInt32, totalLength: UInt32)
    case preludeCRCMismatch(expected: UInt32, actual: UInt32)
    case messageCRCMismatch(expected: UInt32, actual: UInt32)
    case malformedHeader(String)
    case unsupportedHeaderValueType(UInt8)
    case truncatedFrame(remainingBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFrameLength(let length):
            return "Invalid AWS EventStream frame length: \(length) bytes."
        case .invalidHeadersLength(let headersLength, let totalLength):
            return "Invalid AWS EventStream headers length (\(headersLength)) for frame length \(totalLength)."
        case .preludeCRCMismatch(let expected, let actual):
            return String(format: "AWS EventStream prelude CRC32 mismatch (expected 0x%08X, actual 0x%08X).", expected, actual)
        case .messageCRCMismatch(let expected, let actual):
            return String(format: "AWS EventStream message CRC32 mismatch (expected 0x%08X, actual 0x%08X).", expected, actual)
        case .malformedHeader(let detail):
            return "Malformed AWS EventStream header: \(detail)"
        case .unsupportedHeaderValueType(let rawType):
            return "Unsupported AWS EventStream header value type: \(rawType)."
        case .truncatedFrame(let remainingBytes):
            return "AWS EventStream ended with \(remainingBytes) trailing byte(s) of an incomplete frame."
        }
    }
}

/// Decoded single AWS Binary EventStream frame containing typed headers and raw payload bytes.
public struct BedrockEventStreamFrame: Equatable, Hashable, Sendable {
    public let headers: [String: String]
    public let payload: Data

    public init(headers: [String: String], payload: Data) {
        self.headers = headers
        self.payload = payload
    }

    public var messageType: String? { headers[":message-type"] }
    public var eventType: String? { headers[":event-type"] }
    public var exceptionType: String? { headers[":exception-type"] }
    public var contentType: String? { headers[":content-type"] }
    public var errorCode: String? { headers[":error-code"] }
    public var errorMessage: String? { headers[":error-message"] }
}

/// Incremental, zero-dependency Swift 6 decoder for AWS Binary EventStream
/// (`application/vnd.amazon.eventstream`) with IEEE 802.3 CRC32 verification on both prelude and message.
public struct BedrockEventStreamDecoder: Sendable {
    public static let minimumFrameBytes: UInt32 = 16
    public static let maximumFrameBytes: UInt32 = 16 * 1024 * 1024

    private struct ValidatedPrelude: Sendable {
        let totalLength: Int
        let headersLength: Int
    }

    private var buffer: [UInt8] = []
    private var readOffset: Int = 0
    private var validatedPrelude: ValidatedPrelude?

    public init() {}

    public var bufferedByteCount: Int {
        buffer.count - readOffset
    }

    public var hasIncompleteData: Bool {
        bufferedByteCount > 0
    }

    /// Appends a single byte and returns a decoded frame if one just completed.
    public mutating func append(_ byte: UInt8) throws -> BedrockEventStreamFrame? {
        buffer.append(byte)
        return try decodeNextFrame()
    }

    /// Appends a chunk of bytes (normalizing slices) and returns all complete frames decoded.
    public mutating func append(_ chunk: Data) throws -> [BedrockEventStreamFrame] {
        guard !chunk.isEmpty else { return [] }
        buffer.reserveCapacity(buffer.count + chunk.count)
        buffer.append(contentsOf: chunk)
        var frames: [BedrockEventStreamFrame] = []
        while let frame = try decodeNextFrame() {
            frames.append(frame)
        }
        return frames
    }

    /// Validates that no incomplete trailing frame bytes remain at EOF.
    public func finish() throws {
        let remaining = bufferedByteCount
        if remaining > 0 {
            throw BedrockEventStreamError.truncatedFrame(remainingBytes: remaining)
        }
    }

    /// Computes standard IEEE 802.3 CRC32 (polynomial `0xEDB88320`) over `data`.
    public static func ieeeCRC32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        let normalized = Array(data)
        return ieeeCRC32(normalized[...])
    }

    /// Encodes a valid AWS EventStream frame with string (type 7) headers and IEEE 802.3 CRC32 checksums.
    public static func encodeFrame(
        headers: [(name: String, value: String)],
        payload: Data
    ) -> Data {
        var headerBytes: [UInt8] = []
        for (name, value) in headers {
            let nameUTF8 = Array(name.utf8)
            let valueUTF8 = Array(value.utf8)
            guard nameUTF8.count <= Int(UInt8.max), valueUTF8.count <= Int(UInt16.max) else { continue }
            headerBytes.append(UInt8(nameUTF8.count))
            headerBytes.append(contentsOf: nameUTF8)
            headerBytes.append(7) // UTF-8 String type
            let len = UInt16(valueUTF8.count)
            headerBytes.append(UInt8((len >> 8) & 0xFF))
            headerBytes.append(UInt8(len & 0xFF))
            headerBytes.append(contentsOf: valueUTF8)
        }

        let headersLen = UInt32(headerBytes.count)
        let totalLen = UInt32(12) + headersLen + UInt32(payload.count) + UInt32(4)

        var frameBytes: [UInt8] = []
        frameBytes.reserveCapacity(Int(totalLen))
        appendUInt32BE(totalLen, to: &frameBytes)
        appendUInt32BE(headersLen, to: &frameBytes)
        let preludeCRC = ieeeCRC32(frameBytes[0..<8])
        appendUInt32BE(preludeCRC, to: &frameBytes)
        frameBytes.append(contentsOf: headerBytes)
        frameBytes.append(contentsOf: payload)
        let messageCRC = ieeeCRC32(frameBytes[...])
        appendUInt32BE(messageCRC, to: &frameBytes)
        return Data(frameBytes)
    }

    // MARK: - Private CRC32 & Frame Parsing

    private static let crc32Table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    private static func ieeeCRC32(_ slice: ArraySlice<UInt8>) -> UInt32 {
        guard !slice.isEmpty else { return 0 }
        var crc: UInt32 = 0xFFFF_FFFF
        let table = crc32Table
        for byte in slice {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendUInt32BE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8((value >> 24) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8(value & 0xFF))
    }

    private mutating func decodeNextFrame() throws -> BedrockEventStreamFrame? {
        let available = buffer.count - readOffset

        if validatedPrelude == nil {
            guard available >= 12 else { return nil }
            let totalLength = readUInt32BE(at: readOffset)
            guard totalLength >= Self.minimumFrameBytes && totalLength <= Self.maximumFrameBytes else {
                throw BedrockEventStreamError.invalidFrameLength(totalLength)
            }
            let headersLength = readUInt32BE(at: readOffset + 4)
            guard headersLength <= totalLength - Self.minimumFrameBytes else {
                throw BedrockEventStreamError.invalidHeadersLength(headersLength, totalLength: totalLength)
            }
            let expectedPreludeCRC = readUInt32BE(at: readOffset + 8)
            let actualPreludeCRC = Self.ieeeCRC32(buffer[readOffset..<(readOffset + 8)])
            guard actualPreludeCRC == expectedPreludeCRC else {
                throw BedrockEventStreamError.preludeCRCMismatch(expected: expectedPreludeCRC, actual: actualPreludeCRC)
            }
            validatedPrelude = ValidatedPrelude(totalLength: Int(totalLength), headersLength: Int(headersLength))
        }

        guard let prelude = validatedPrelude, available >= prelude.totalLength else {
            return nil
        }

        let frameStart = readOffset
        let (frameEnd, endOverflow) = frameStart.addingReportingOverflow(prelude.totalLength)
        guard !endOverflow, frameEnd <= buffer.count else {
            throw BedrockEventStreamError.invalidFrameLength(UInt32(clamping: prelude.totalLength))
        }
        let messageCRCStart = frameEnd - 4
        let expectedMessageCRC = readUInt32BE(at: messageCRCStart)
        let actualMessageCRC = Self.ieeeCRC32(buffer[frameStart..<messageCRCStart])
        validatedPrelude = nil

        guard actualMessageCRC == expectedMessageCRC else {
            throw BedrockEventStreamError.messageCRCMismatch(expected: expectedMessageCRC, actual: actualMessageCRC)
        }

        let headersStart = frameStart + 12
        let (headersEnd, hdrOverflow) = headersStart.addingReportingOverflow(prelude.headersLength)
        guard !hdrOverflow, headersEnd <= messageCRCStart else {
            throw BedrockEventStreamError.invalidHeadersLength(
                UInt32(clamping: prelude.headersLength),
                totalLength: UInt32(clamping: prelude.totalLength)
            )
        }
        let headers = try parseHeaders(from: headersStart, to: headersEnd)
        let payload = Data(buffer[headersEnd..<messageCRCStart])

        readOffset = frameEnd
        compactBufferIfNeeded()
        return BedrockEventStreamFrame(headers: headers, payload: payload)
    }

    private mutating func compactBufferIfNeeded() {
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 4_096 && readOffset * 2 >= buffer.count {
            buffer.removeFirst(readOffset)
            readOffset = 0
        }
    }

    private func parseHeaders(from start: Int, to end: Int) throws -> [String: String] {
        var headers: [String: String] = [:]
        var cursor = start

        while cursor < end {
            let nameLength = Int(buffer[cursor])
            cursor += 1
            let (nameEnd, nameOverflow) = cursor.addingReportingOverflow(nameLength)
            guard nameLength > 0, !nameOverflow, nameEnd <= end else {
                throw BedrockEventStreamError.malformedHeader("Header name length \(nameLength) out of bounds.")
            }
            guard let name = String(bytes: buffer[cursor..<nameEnd], encoding: .utf8) else {
                throw BedrockEventStreamError.malformedHeader("Header name is not valid UTF-8.")
            }
            cursor = nameEnd

            guard cursor < end else {
                throw BedrockEventStreamError.malformedHeader("Missing value type for header '\(name)'.")
            }
            let valueType = buffer[cursor]
            cursor += 1

            switch valueType {
            case 0:
                headers[name] = "true"
            case 1:
                headers[name] = "false"
            case 2:
                guard cursor + 1 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated byte '\(name)'.") }
                headers[name] = String(Int8(bitPattern: buffer[cursor]))
                cursor += 1
            case 3:
                guard cursor + 2 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated short '\(name)'.") }
                headers[name] = String(Int16(bitPattern: readUInt16BE(at: cursor)))
                cursor += 2
            case 4:
                guard cursor + 4 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated int '\(name)'.") }
                headers[name] = String(Int32(bitPattern: readUInt32BE(at: cursor)))
                cursor += 4
            case 5:
                guard cursor + 8 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated long '\(name)'.") }
                headers[name] = String(Int64(bitPattern: readUInt64BE(at: cursor)))
                cursor += 8
            case 6:
                guard cursor + 2 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated bytes len '\(name)'.") }
                let len = Int(readUInt16BE(at: cursor))
                cursor += 2
                let (valEnd, ov) = cursor.addingReportingOverflow(len)
                guard !ov, valEnd <= end else { throw BedrockEventStreamError.malformedHeader("Truncated bytes '\(name)'.") }
                headers[name] = Data(buffer[cursor..<valEnd]).base64EncodedString()
                cursor = valEnd
            case 7:
                guard cursor + 2 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated string len '\(name)'.") }
                let len = Int(readUInt16BE(at: cursor))
                cursor += 2
                let (valEnd, ov) = cursor.addingReportingOverflow(len)
                guard !ov, valEnd <= end else { throw BedrockEventStreamError.malformedHeader("Truncated string '\(name)'.") }
                guard let val = String(bytes: buffer[cursor..<valEnd], encoding: .utf8) else {
                    throw BedrockEventStreamError.malformedHeader("Header '\(name)' string is not valid UTF-8.")
                }
                headers[name] = val
                cursor = valEnd
            case 8:
                guard cursor + 8 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated timestamp '\(name)'.") }
                headers[name] = String(Int64(bitPattern: readUInt64BE(at: cursor)))
                cursor += 8
            case 9:
                guard cursor + 16 <= end else { throw BedrockEventStreamError.malformedHeader("Truncated UUID '\(name)'.") }
                headers[name] = formatUUID(at: cursor)
                cursor += 16
            default:
                throw BedrockEventStreamError.unsupportedHeaderValueType(valueType)
            }
        }
        return headers
    }

    private func readUInt16BE(at index: Int) -> UInt16 {
        (UInt16(buffer[index]) << 8) | UInt16(buffer[index + 1])
    }

    private func readUInt32BE(at index: Int) -> UInt32 {
        (UInt32(buffer[index]) << 24)
            | (UInt32(buffer[index + 1]) << 16)
            | (UInt32(buffer[index + 2]) << 8)
            | UInt32(buffer[index + 3])
    }

    private func readUInt64BE(at index: Int) -> UInt64 {
        (UInt64(readUInt32BE(at: index)) << 32) | UInt64(readUInt32BE(at: index + 4))
    }

    private func formatUUID(at index: Int) -> String {
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var chars: [UInt8] = []
        chars.reserveCapacity(36)
        for offset in 0..<16 {
            if offset == 4 || offset == 6 || offset == 8 || offset == 10 { chars.append(0x2D) }
            let b = buffer[index + offset]
            chars.append(hex[Int(b >> 4)])
            chars.append(hex[Int(b & 0x0F)])
        }
        return String(decoding: chars, as: UTF8.self)
    }
}
