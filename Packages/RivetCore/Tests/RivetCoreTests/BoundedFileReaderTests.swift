import Foundation
import Testing
@testable import RivetCore

@Suite("BoundedFileReader & Safe Data Reading Tests")
struct BoundedFileReaderTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetCore-BoundedReader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Data safe reading works on slices with non-zero startIndex")
    func dataSliceSafeReading() throws {
        let prefix = Data([0xAA, 0xBB, 0xCC, 0xDD])
        let payload = Data([
            0x34, 0x12,                                     // UInt16 LE: 0x1234, BE: 0x3412
            0x78, 0x56, 0x34, 0x12,                         // UInt32 LE: 0x12345678
            0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, // UInt64 BE: 0x0102030405060708
            0x48, 0x69, 0x00, 0xFF                          // "Hi\0"
        ])
        let full = prefix + payload
        let slice = full[4..<full.count]
        #expect(slice.startIndex == 4)

        #expect(slice.rivetReadUInt16(at: 0, bigEndian: false) == 0x1234)
        #expect(slice.rivetReadUInt16(at: 0, bigEndian: true) == 0x3412)
        #expect(slice.rivetReadUInt32(at: 2, bigEndian: false) == 0x1234_5678)
        #expect(slice.rivetReadUInt64(at: 6, bigEndian: true) == 0x0102_0304_0506_0708)
        #expect(slice.rivetReadCString(at: 14) == "Hi")

        let sub = try #require(slice.rivetSlice(offset: 2, count: 4))
        #expect(sub.startIndex == 0)
        #expect(sub == Data([0x78, 0x56, 0x34, 0x12]))

        // Overflow and out-of-bounds return nil safely
        #expect(slice.rivetSlice(offset: Int.max, count: 1) == nil)
        #expect(slice.rivetSlice(offset: -1, count: 2) == nil)
        #expect(slice.rivetReadUInt64(at: slice.count - 4) == nil)
    }

    @Test("BoundedFileReader enforces regular files, exact offsets, limits, and overflow guards")
    func preadBoundsAndOverflowChecks() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Reject directory
        #expect(throws: RivetCoreError.notRegularFile(path: dir.path)) {
            _ = try BoundedFileReader(url: dir)
        }

        // Write sample binary
        var sample = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        sample.append(Data("ATLAS_VER=48.0.0\0EXTRA".utf8))
        let fileURL = dir.appendingPathComponent("sample.bin")
        try sample.write(to: fileURL)

        let reader = try BoundedFileReader(url: fileURL)
        #expect(reader.fileSize == UInt64(sample.count))
        #expect(try reader.readUInt16(offset: 0, bigEndian: true) == 0x0102)
        #expect(try reader.readUInt32(offset: 0, bigEndian: false) == 0x0403_0201)
        #expect(try reader.readUInt64(offset: 0, bigEndian: true) == 0x0102_0304_0506_0708)
        #expect(try reader.readCString(offset: 8) == "ATLAS_VER=48.0.0")

        // Clamped readUpTo near EOF
        let tail = try reader.readUpTo(offset: UInt64(sample.count - 5), maxCount: 100)
        #expect(String(decoding: tail, as: UTF8.self) == "EXTRA")
        #expect(try reader.readUpTo(offset: reader.fileSize + 10, maxCount: 16).isEmpty)

        // Single-read limit exceeded
        #expect(throws: RivetCoreError.readLimitExceeded(
            requested: BoundedFileReader.maxSingleReadBytes + 1,
            limit: BoundedFileReader.maxSingleReadBytes
        )) {
            _ = try reader.readData(offset: 0, count: BoundedFileReader.maxSingleReadBytes + 1)
        }

        // Arithmetic overflow check
        #expect(throws: RivetCoreError.self) {
            _ = try reader.readData(offset: UInt64.max - 2, count: 8)
        }

        // Out-of-bounds readData
        #expect(throws: RivetCoreError.self) {
            _ = try reader.readData(offset: reader.fileSize - 2, count: 4)
        }
    }

    @Test("readSliceData bounds reads inside an embedded slice")
    func sliceReadingBounds() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bytes = Data(0..<64)
        let fileURL = dir.appendingPathComponent("sliced.bin")
        try bytes.write(to: fileURL)

        let reader = try BoundedFileReader(url: fileURL)
        let valid = try reader.readSliceData(sliceOffset: 16, sliceSize: 20, relativeOffset: 4, count: 8)
        #expect(valid == Data(20..<28))

        // Exceeds sliceSize even though still inside file
        #expect(throws: RivetCoreError.self) {
            _ = try reader.readSliceData(sliceOffset: 16, sliceSize: 20, relativeOffset: 16, count: 8)
        }

        // Overflow on sliceOffset + sliceSize
        #expect(throws: RivetCoreError.self) {
            _ = try reader.readSliceData(sliceOffset: UInt64.max - 4, sliceSize: 16, relativeOffset: 0, count: 4)
        }
    }

    @Test("isMachOFile recognizes thin & fat Mach-O binaries while rejecting Java .class files")
    func machOMagicVsJavaClassDisambiguation() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Thin 64-bit ARM64 Mach-O
        let thinURL = dir.appendingPathComponent("Atlas")
        try MachOFixtureBuilder.buildTinyMachOBinary().write(to: thinURL)
        #expect(BoundedFileReader.isMachOFile(at: thinURL))

        // 2. Java .class file (0xCAFEBABE + minor=0 + major=61 [Java 17])
        var javaClass = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x3D])
        javaClass.append(Data(repeating: 0x00, count: 64))
        let javaURL = dir.appendingPathComponent("Hello.class")
        try javaClass.write(to: javaURL)
        #expect(!BoundedFileReader.isMachOFile(at: javaURL))

        // 3. Valid 32-bit FAT Mach-O (0xCAFEBABE + nfat_arch=1 + valid slice offset/size)
        var fatBinary = Data([
            0xCA, 0xFE, 0xBA, 0xBE, // FAT_MAGIC
            0x00, 0x00, 0x00, 0x01, // nfat_arch = 1
            0x01, 0x00, 0x00, 0x0C, // cputype = ARM64
            0x00, 0x00, 0x00, 0x00, // cpusubtype
            0x00, 0x00, 0x00, 0x20, // offset = 32
            0x00, 0x00, 0x00, 0x40, // size = 64
            0x00, 0x00, 0x00, 0x0C  // align = 12
        ])
        fatBinary.append(Data(repeating: 0x00, count: 68)) // Total 96 bytes (32 + 64)
        let fatURL = dir.appendingPathComponent("UniversalBin")
        try fatBinary.write(to: fatURL)
        #expect(BoundedFileReader.isMachOFile(at: fatURL))

        // 4. Plain text file is not Mach-O
        let textURL = dir.appendingPathComponent("README.txt")
        try Data("Not a Mach-O binary at all!".utf8).write(to: textURL)
        #expect(!BoundedFileReader.isMachOFile(at: textURL))
    }
}
