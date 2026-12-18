import Foundation

/// Low-level little-endian binary encoding helpers for Mach-O fixture generation.
enum MachOBinaryEncoder {
    static let lcSegment64: UInt32 = 0x0000_0019

    static func appendSegment64(
        name: String,
        vmAddr: UInt64,
        vmSize: UInt64,
        fileOff: UInt64,
        fileSize: UInt64,
        maxProt: UInt32,
        initProt: UInt32,
        sectionCount: UInt32,
        to data: inout Data
    ) {
        let cmdSize = UInt32(72 + Int(sectionCount) * 80)
        appendUInt32LE(lcSegment64, to: &data)
        appendUInt32LE(cmdSize, to: &data)
        appendFixed16(name, to: &data)
        appendUInt64LE(vmAddr, to: &data)
        appendUInt64LE(vmSize, to: &data)
        appendUInt64LE(fileOff, to: &data)
        appendUInt64LE(fileSize, to: &data)
        appendUInt32LE(maxProt, to: &data)
        appendUInt32LE(initProt, to: &data)
        appendUInt32LE(sectionCount, to: &data)
        appendUInt32LE(0, to: &data) // flags
    }

    static func appendSection64(
        sectName: String,
        segName: String,
        addr: UInt64,
        size: UInt64,
        offset: UInt32,
        alignPower: UInt32,
        flags: UInt32,
        to data: inout Data
    ) {
        appendFixed16(sectName, to: &data)
        appendFixed16(segName, to: &data)
        appendUInt64LE(addr, to: &data)
        appendUInt64LE(size, to: &data)
        appendUInt32LE(offset, to: &data)
        appendUInt32LE(alignPower, to: &data)
        appendUInt32LE(0, to: &data) // reloff
        appendUInt32LE(0, to: &data) // nreloc
        appendUInt32LE(flags, to: &data)
        appendUInt32LE(0, to: &data) // reserved1
        appendUInt32LE(0, to: &data) // reserved2
        appendUInt32LE(0, to: &data) // reserved3
    }

    static func appendFixed16(_ string: String, to data: inout Data) {
        let utf8 = Array(string.utf8.prefix(16))
        data.append(contentsOf: utf8)
        if utf8.count < 16 {
            data.append(Data(count: 16 - utf8.count))
        }
    }

    static func padToOffset(_ data: inout Data, targetOffset: Int) {
        if data.count < targetOffset {
            data.append(Data(count: targetOffset - data.count))
        }
    }

    static func padToAlignment(_ data: inout Data, alignment: Int) {
        let aligned = align(data.count, to: alignment)
        if aligned > data.count {
            data.append(Data(count: aligned - data.count))
        }
    }

    static func align(_ value: Int, to alignment: Int) -> Int {
        guard alignment > 1 else { return value }
        let remainder = value % alignment
        return remainder == 0 ? value : value + (alignment - remainder)
    }

    static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 0, through: 56, by: 8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
    }

    /// Generates deterministic high-entropy bytes using a seeded xorshift64 generator.
    static func deterministicBytes(count: Int, seed: UInt64) -> Data {
        guard count > 0 else { return Data() }
        var state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        var output = [UInt8]()
        output.reserveCapacity(count)
        while output.count < count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            var word = state
            for _ in 0..<8 where output.count < count {
                output.append(UInt8(word & 0xFF))
                word >>= 8
            }
        }
        return Data(output)
    }
}
