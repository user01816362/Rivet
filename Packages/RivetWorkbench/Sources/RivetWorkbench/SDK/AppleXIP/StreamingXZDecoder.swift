import Compression
import Foundation

/// Pure-Swift streaming decoder backed by Apple's `Compression` framework.
/// Decodes `.xz` containers (`COMPRESSION_LZMA`) and raw DEFLATE streams (`COMPRESSION_ZLIB`)
/// in bounded memory chunks.
public final class StreamingXZDecoder {
    public enum Algorithm: Sendable {
        /// `.xz` container format (`COMPRESSION_LZMA`).
        case xz
        /// Raw RFC 1951 DEFLATE stream (`COMPRESSION_ZLIB`).
        case rawDeflate

        var compressionAlgorithm: compression_algorithm {
            switch self {
            case .xz: return COMPRESSION_LZMA
            case .rawDeflate: return COMPRESSION_ZLIB
            }
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case corrupt
        case truncated
        case trailingData
    }

    public static let defaultOutputCapacity = 64 * 1024

    private let outputCapacity: Int
    private let allowTrailingBytes: Bool
    private var stream: compression_stream
    private let output: UnsafeMutablePointer<UInt8>
    private var ended = false

    public init(
        algorithm: Algorithm = .xz,
        outputCapacity: Int = defaultOutputCapacity,
        allowTrailingBytes: Bool = false
    ) throws {
        guard outputCapacity > 0 else { throw Failure.corrupt }
        self.outputCapacity = outputCapacity
        self.allowTrailingBytes = allowTrailingBytes
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: outputCapacity)
        var initialStream = compression_stream(
            dst_ptr: buffer,
            dst_size: 0,
            src_ptr: UnsafePointer(buffer),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(
            &initialStream,
            COMPRESSION_STREAM_DECODE,
            algorithm.compressionAlgorithm
        ) == COMPRESSION_STATUS_OK else {
            buffer.deallocate()
            throw Failure.corrupt
        }
        self.output = buffer
        self.stream = initialStream
    }

    deinit {
        compression_stream_destroy(&stream)
        output.deallocate()
    }

    /// Feeds raw bytes into the decoder, emitting decompressed slices of at most `outputCapacity` bytes.
    public func feed(
        _ bytes: UnsafeRawBufferPointer,
        emit: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        if ended {
            if allowTrailingBytes { return }
            throw Failure.trailingData
        }
        stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
        stream.src_size = bytes.count
        try run(finalize: false, emit: emit)
        if ended && stream.src_size > 0 && !allowTrailingBytes {
            throw Failure.trailingData
        }
    }

    /// Convenience `Data` overload.
    public func feed(_ data: Data, emit: (Data) throws -> Void) throws {
        try data.withUnsafeBytes { raw in
            try feed(raw) { out in
                try emit(Data(out))
            }
        }
    }

    /// Flushes remaining buffered output and verifies the stream reached clean end-of-stream.
    public func finish(emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !ended else { return }
        stream.src_size = 0
        try run(finalize: true, emit: emit)
        guard ended else { throw Failure.truncated }
    }

    /// Convenience `Data` overload for `finish`.
    public func finish(emit: (Data) throws -> Void) throws {
        try finish { (out: UnsafeRawBufferPointer) in
            try emit(Data(out))
        }
    }

    /// One-shot helper for decoding an entire buffer.
    public static func decodeAll(
        _ data: Data,
        algorithm: Algorithm = .xz,
        allowTrailingBytes: Bool = false
    ) throws -> Data {
        let decoder = try StreamingXZDecoder(algorithm: algorithm, allowTrailingBytes: allowTrailingBytes)
        var result = Data()
        try decoder.feed(data) { chunk in
            result.append(chunk)
        }
        try decoder.finish { chunk in
            result.append(chunk)
        }
        return result
    }

    /// One-shot encoder helper using Apple `Compression` (`COMPRESSION_LZMA` for `.xz`, `COMPRESSION_ZLIB` for raw deflate).
    public static func encodeAll(_ data: Data, algorithm: Algorithm = .xz) throws -> Data {
        let capacity = defaultOutputCapacity
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }

        var encStream = compression_stream(
            dst_ptr: buffer,
            dst_size: 0,
            src_ptr: UnsafePointer(buffer),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(
            &encStream,
            COMPRESSION_STREAM_ENCODE,
            algorithm.compressionAlgorithm
        ) == COMPRESSION_STATUS_OK else {
            throw Failure.corrupt
        }
        defer { compression_stream_destroy(&encStream) }

        var outputData = Data()
        try data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(buffer)
            encStream.src_ptr = ptr
            encStream.src_size = raw.count

            while true {
                encStream.dst_ptr = buffer
                encStream.dst_size = capacity
                let status = compression_stream_process(&encStream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = capacity - encStream.dst_size
                if produced > 0 {
                    outputData.append(buffer, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return
                case COMPRESSION_STATUS_OK:
                    continue
                default:
                    throw Failure.corrupt
                }
            }
        }
        return outputData
    }

    // MARK: - Private

    private func run(finalize: Bool, emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        let flags = finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        while true {
            stream.dst_ptr = output
            stream.dst_size = outputCapacity
            let inputBefore = stream.src_size
            let status = compression_stream_process(&stream, flags)
            let produced = outputCapacity - stream.dst_size
            let progressed = produced > 0 || stream.src_size < inputBefore
            if produced > 0 {
                try emit(UnsafeRawBufferPointer(start: output, count: produced))
            }
            switch status {
            case COMPRESSION_STATUS_END:
                ended = true
                return
            case COMPRESSION_STATUS_OK:
                if stream.dst_size == 0 { continue }
                if !finalize && stream.src_size == 0 { return }
                guard progressed else {
                    throw finalize ? Failure.truncated : Failure.corrupt
                }
                continue
            default:
                throw finalize ? Failure.truncated : Failure.corrupt
            }
        }
    }
}
