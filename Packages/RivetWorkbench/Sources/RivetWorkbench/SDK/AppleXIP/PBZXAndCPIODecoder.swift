import Foundation

/// 76-byte POSIX cpio `odc` ("070707") header parser and encoder.
public struct ODCHeader: Equatable, Sendable {
    public static let length = 76
    public static let regularFileMode = 0o100000
    public static let fileTypeMask = 0o170000

    public let mode: Int
    public let nameSize: Int
    public let fileSize: Int

    public var isRegularFile: Bool {
        (mode & Self.fileTypeMask) == Self.regularFileMode
    }

    public init(mode: Int, nameSize: Int, fileSize: Int) {
        self.mode = mode
        self.nameSize = nameSize
        self.fileSize = fileSize
    }

    /// Returns `nil` unless `bytes` begins with a valid 76-byte octal `070707` header.
    public static func parse(_ bytes: some Collection<UInt8>) -> ODCHeader? {
        let buffer = Array(bytes.prefix(length))
        guard buffer.count == length,
              buffer.prefix(6).elementsEqual("070707".utf8),
              buffer.dropFirst(6).allSatisfy({ $0 >= 48 && $0 <= 55 }) else {
            return nil
        }

        func parseOctal(_ range: Range<Int>) -> Int? {
            var value: Int = 0
            for byte in buffer[range] {
                let (mul, o1) = value.multipliedReportingOverflow(by: 8)
                let (sum, o2) = mul.addingReportingOverflow(Int(byte - 48))
                guard !o1, !o2 else { return nil }
                value = sum
            }
            return value
        }

        guard let mode = parseOctal(18..<24),
              let nameSize = parseOctal(59..<65),
              let fileSize = parseOctal(65..<76) else {
            return nil
        }
        return ODCHeader(mode: mode, nameSize: nameSize, fileSize: fileSize)
    }

    /// Encodes a valid 76-byte `070707` cpio odc header (useful for fixtures and testing).
    public static func encode(
        mode: Int = 0o100644,
        nameSize: Int,
        fileSize: Int
    ) -> [UInt8] {
        func octal(_ value: Int, width: Int) -> String {
            let raw = String(max(0, value), radix: 8)
            if raw.count >= width {
                return String(raw.suffix(width))
            }
            return String(repeating: "0", count: width - raw.count) + raw
        }
        let headerString =
            "070707" +
            octal(0, width: 6) +          // dev
            octal(1, width: 6) +          // ino
            octal(mode, width: 6) +       // mode
            octal(0, width: 6) +          // uid
            octal(0, width: 6) +          // gid
            octal(1, width: 6) +          // nlink
            octal(0, width: 6) +          // rdev
            octal(0, width: 11) +         // mtime
            octal(nameSize, width: 6) +   // namesize
            octal(fileSize, width: 11)    // filesize
        return Array(headerString.utf8)
    }
}

/// Decodes one contiguous HTTP Range run of consecutive `pbzx` chunks separated by
/// 16-byte big-endian `(usize, csize)` headers. Verifies every inter-chunk header and
/// exact decompressed length against `AppleXIPSDKIndex.Chunk`.
public final class PBZXRunDecoder {
    public enum Failure: Error, Equatable, Sendable {
        case shortChunk(Int)
        case ulenMismatch(Int)
        case headerMismatch(Int)
        case trailingData
        case xzDecodeFailed(Int)
    }

    public enum Event {
        case data(offset: Int, bytes: UnsafeRawBufferPointer)
        case chunkCompleted(Int)
    }

    private enum Phase {
        case data(consumed: Int, produced: Int, xz: StreamingXZDecoder?)
        case header([UInt8])
        case done
    }

    private let chunks: [AppleXIPSDKIndex.Chunk]
    private var currentIndex = 0
    private var phase: Phase

    public init(chunks: [AppleXIPSDKIndex.Chunk]) {
        self.chunks = chunks
        self.phase = chunks.isEmpty ? .done : .data(consumed: 0, produced: 0, xz: nil)
    }

    public func feed(_ bytes: UnsafeRawBufferPointer, emit: (Event) throws -> Void) throws {
        var remaining = bytes[...]
        while !remaining.isEmpty {
            switch phase {
            case .done:
                throw Failure.trailingData
            case .header(var headerBuf):
                let needed = AppleXIPSDKIndex.pbzxChunkHeaderLength - headerBuf.count
                let take = min(needed, remaining.count)
                headerBuf.append(contentsOf: remaining.prefix(take))
                remaining = remaining.dropFirst(take)
                phase = .header(headerBuf)
                if headerBuf.count == AppleXIPSDKIndex.pbzxChunkHeaderLength {
                    try startNextChunk(header: headerBuf)
                }
            case .data(let consumed, let produced, let xz):
                let chunk = chunks[currentIndex]
                let take = min(chunk.clen - consumed, remaining.count)
                let piece = UnsafeRawBufferPointer(rebasing: remaining.prefix(take))
                remaining = remaining.dropFirst(take)
                let decoder: StreamingXZDecoder?
                if let existing = xz {
                    decoder = existing
                } else if chunk.raw {
                    decoder = nil
                } else {
                    do {
                        decoder = try StreamingXZDecoder(algorithm: .xz)
                    } catch {
                        throw Failure.xzDecodeFailed(chunk.i)
                    }
                }
                var totalProduced = produced
                try decode(piece, chunk: chunk, xz: decoder, produced: &totalProduced, emit: emit)
                phase = .data(consumed: consumed + take, produced: totalProduced, xz: decoder)
                if consumed + take == chunk.clen {
                    try completeChunk(produced: totalProduced, xz: decoder, emit: emit)
                }
            }
        }
    }

    public func finish() throws {
        guard case .done = phase else {
            let chunkID = currentIndex < chunks.count ? chunks[currentIndex].i : -1
            throw Failure.shortChunk(chunkID)
        }
    }

    private func decode(
        _ piece: UnsafeRawBufferPointer,
        chunk: AppleXIPSDKIndex.Chunk,
        xz: StreamingXZDecoder?,
        produced: inout Int,
        emit: (Event) throws -> Void
    ) throws {
        guard !piece.isEmpty else { return }
        if let xz {
            var total = produced
            do {
                try xz.feed(piece) { out in
                    try self.emitData(out, chunk: chunk, at: total, emit: emit)
                    total += out.count
                }
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.xzDecodeFailed(chunk.i)
            }
            produced = total
        } else {
            try emitData(piece, chunk: chunk, at: produced, emit: emit)
            produced += piece.count
        }
    }

    private func emitData(
        _ bytes: UnsafeRawBufferPointer,
        chunk: AppleXIPSDKIndex.Chunk,
        at produced: Int,
        emit: (Event) throws -> Void
    ) throws {
        let (nextProduced, pOver) = produced.addingReportingOverflow(bytes.count)
        let (offset, oOver) = chunk.uoff.addingReportingOverflow(produced)
        guard !pOver, !oOver, nextProduced <= chunk.ulen else {
            throw Failure.ulenMismatch(chunk.i)
        }
        try emit(.data(offset: offset, bytes: bytes))
    }

    private func completeChunk(
        produced: Int,
        xz: StreamingXZDecoder?,
        emit: (Event) throws -> Void
    ) throws {
        let chunk = chunks[currentIndex]
        var total = produced
        if let xz {
            do {
                try xz.finish { out in
                    try self.emitData(out, chunk: chunk, at: total, emit: emit)
                    total += out.count
                }
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.xzDecodeFailed(chunk.i)
            }
        }
        guard total == chunk.ulen else {
            throw Failure.ulenMismatch(chunk.i)
        }
        try emit(.chunkCompleted(chunk.i))
        phase = (currentIndex + 1 < chunks.count) ? .header([]) : .done
    }

    private func startNextChunk(header: [UInt8]) throws {
        let next = chunks[currentIndex + 1]
        var usize64: UInt64 = 0
        for byte in header[0..<8] {
            usize64 = (usize64 << 8) | UInt64(byte)
        }
        var csize64: UInt64 = 0
        for byte in header[8..<16] {
            csize64 = (csize64 << 8) | UInt64(byte)
        }
        guard let usize = Int(exactly: usize64),
              let csize = Int(exactly: csize64),
              usize == next.ulen,
              csize == next.clen else {
            throw Failure.headerMismatch(next.i)
        }
        currentIndex += 1
        phase = .data(consumed: 0, produced: 0, xz: nil)
    }
}

/// Sink receiving extracted regular files from `CPIOODCExtractor`.
public protocol CPIOEntrySink: AnyObject {
    func open(_ entry: AppleXIPSDKIndex.Entry) throws -> any CPIOEntryOutput
}

/// Streaming output handle for one file being extracted by `CPIOODCExtractor`.
public protocol CPIOEntryOutput: AnyObject {
    func write(_ bytes: UnsafeRawBufferPointer) throws
    func close() throws
    func discard()
}

/// Extracts indexed files out of a contiguous decompressed cpio `odc` byte stream.
/// Cleanly handles entries spanning pbzx chunk boundaries and hardlink groups sharing a `hdr`.
public final class CPIOODCExtractor {
    public enum Failure: Error, Equatable, Sendable {
        case indexMismatch(String)
        case truncated(String)
        case discontinuous
        case missedHeader(String)
    }

    private enum State {
        case seeking
        case header([UInt8])
        case data(remaining: Int, outputs: [any CPIOEntryOutput])
        case done
    }

    private let groups: [[AppleXIPSDKIndex.Entry]]
    private let expectedNames: [[UInt8]]
    private let sink: any CPIOEntrySink
    private var groupIndex = 0
    private var streamOffset: Int?
    private var state: State

    public init(
        index: AppleXIPSDKIndex,
        files: [AppleXIPSDKIndex.Entry],
        sink: any CPIOEntrySink
    ) {
        let sorted = files.sorted { ($0.hdr ?? 0, $0.path) < ($1.hdr ?? 0, $1.path) }
        var grouped: [[AppleXIPSDKIndex.Entry]] = []
        for entry in sorted {
            if let last = grouped.last?.first, last.hdr == entry.hdr {
                grouped[grouped.count - 1].append(entry)
            } else {
                grouped.append([entry])
            }
        }
        self.groups = grouped
        self.expectedNames = grouped.map { Array(index.archiveName(of: $0[0]).utf8) + [0] }
        self.sink = sink
        self.state = grouped.isEmpty ? .done : .seeking
    }

    public func consume(offset: Int, bytes: UnsafeRawBufferPointer) throws {
        if streamOffset == nil {
            streamOffset = offset
        }
        guard offset == streamOffset else {
            throw Failure.discontinuous
        }
        var rest = bytes[...]
        while !rest.isEmpty {
            let consumed = try step(rest)
            rest = rest.dropFirst(consumed)
            streamOffset = (streamOffset ?? offset) + consumed
        }
    }

    public func abort() {
        if case .data(_, let outputs) = state {
            for output in outputs { output.discard() }
        }
        state = .done
    }

    public func finish() throws {
        switch state {
        case .done:
            return
        case .data(_, let outputs):
            for output in outputs { output.discard() }
        case .seeking, .header:
            break
        }
        throw Failure.truncated(groups[groupIndex][0].path)
    }

    private func step(_ bytes: Slice<UnsafeRawBufferPointer>) throws -> Int {
        switch state {
        case .done:
            return bytes.count
        case .seeking:
            let hdr = groups[groupIndex][0].hdr ?? 0
            let current = streamOffset ?? 0
            guard current <= hdr else {
                throw Failure.missedHeader(groups[groupIndex][0].path)
            }
            let skip = min(hdr - current, bytes.count)
            if current + skip == hdr {
                state = .header([])
            }
            return skip
        case .header(var buffer):
            let nameCount = expectedNames[groupIndex].count
            let targetCount = buffer.count < ODCHeader.length ? ODCHeader.length : (ODCHeader.length + nameCount)
            let take = min(targetCount - buffer.count, bytes.count)
            buffer.append(contentsOf: bytes.prefix(take))
            state = .header(buffer)
            try verifyHeaderIfReady(buffer)
            return take
        case .data(let remaining, let outputs):
            let take = min(remaining, bytes.count)
            let piece = UnsafeRawBufferPointer(rebasing: bytes.prefix(take))
            try guarded(outputs) {
                for output in outputs {
                    try output.write(piece)
                }
            }
            state = .data(remaining: remaining - take, outputs: outputs)
            if remaining == take {
                try closeGroup(outputs)
            }
            return take
        }
    }

    private func verifyHeaderIfReady(_ buffer: [UInt8]) throws {
        let primary = groups[groupIndex][0]
        guard buffer.count >= ODCHeader.length else { return }
        guard let header = ODCHeader.parse(buffer),
              header.isRegularFile,
              header.nameSize == expectedNames[groupIndex].count,
              header.fileSize == primary.size else {
            throw Failure.indexMismatch(primary.path)
        }
        guard buffer.count == ODCHeader.length + header.nameSize else { return }
        guard buffer.dropFirst(ODCHeader.length).elementsEqual(expectedNames[groupIndex]) else {
            throw Failure.indexMismatch(primary.path)
        }
        let outputs = try openAll(groups[groupIndex])
        state = .data(remaining: header.fileSize, outputs: outputs)
        if header.fileSize == 0 {
            try closeGroup(outputs)
        }
    }

    private func openAll(_ entries: [AppleXIPSDKIndex.Entry]) throws -> [any CPIOEntryOutput] {
        var outputs: [any CPIOEntryOutput] = []
        outputs.reserveCapacity(entries.count)
        try guarded(outputs) {
            for entry in entries {
                outputs.append(try sink.open(entry))
            }
        }
        return outputs
    }

    private func closeGroup(_ outputs: [any CPIOEntryOutput]) throws {
        try guarded(outputs) {
            for output in outputs {
                try output.close()
            }
        }
        groupIndex += 1
        state = groupIndex < groups.count ? .seeking : .done
    }

    private func guarded(_ outputs: [any CPIOEntryOutput], _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            for output in outputs { output.discard() }
            throw error
        }
    }
}
