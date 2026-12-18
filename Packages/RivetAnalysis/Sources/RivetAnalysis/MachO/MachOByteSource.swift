import Foundation
import RivetCore

/// Internal byte source unifying zero-full-load `BoundedFileReader` and in-memory `Data`.
enum MachOByteSource: Sendable {
    case file(BoundedFileReader)
    case memory(Data)

    var totalSize: UInt64 {
        switch self {
        case .file(let reader):
            return reader.fileSize
        case .memory(let data):
            return UInt64(data.count)
        }
    }

    func read(offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else {
            throw RivetAnalysisError.truncatedMachO(context: "negative read length \(count)")
        }
        let (end, overflow) = offset.addingReportingOverflow(UInt64(count))
        guard !overflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "read(\(offset) + \(count))")
        }
        guard end <= totalSize else {
            throw RivetAnalysisError.truncatedMachO(context: "range [\(offset), \(end)) > \(totalSize)")
        }
        if count == 0 {
            return Data()
        }
        switch self {
        case .file(let reader):
            return try reader.readData(offset: offset, count: count)
        case .memory(let data):
            guard offset <= UInt64(Int.max),
                  let slice = data.rivetSlice(offset: Int(offset), count: count) else {
                throw RivetAnalysisError.truncatedMachO(context: "in-memory slice at \(offset)")
            }
            return slice
        }
    }

    func readSlice(
        sliceOffset: UInt64,
        sliceSize: UInt64,
        relativeOffset: UInt64,
        count: Int
    ) throws -> Data {
        let (relEnd, relOverflow) = relativeOffset.addingReportingOverflow(UInt64(max(0, count)))
        guard !relOverflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "slice read relative overflow")
        }
        guard relEnd <= sliceSize else {
            throw RivetAnalysisError.truncatedMachO(
                context: "slice range [\(relativeOffset), \(relEnd)) > \(sliceSize)"
            )
        }
        let (absOff, absOverflow) = sliceOffset.addingReportingOverflow(relativeOffset)
        guard !absOverflow else {
            throw RivetAnalysisError.arithmeticOverflow(context: "slice absolute offset overflow")
        }
        return try read(offset: absOff, count: count)
    }
}

/// CPU/fileType/platform formatters and lightweight Swift/ObjC symbol readable-label demangler.
enum MachOFormatHelpers {
    static func architectureName(cpuType: UInt32, cpuSubtype: UInt32) -> String {
        let maskedSubtype = cpuSubtype & 0x00FF_FFFF
        switch cpuType {
        case 0x0100_000C: // CPU_TYPE_ARM64
            return maskedSubtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: // CPU_TYPE_ARM64_32
            return "arm64_32"
        case 0x0100_0007: // CPU_TYPE_X86_64
            return maskedSubtype == 8 ? "x86_64h" : "x86_64"
        case 0x0000_000C: // CPU_TYPE_ARM
            return maskedSubtype == 11 ? "armv7s" : "armv7"
        case 0x0000_0007: // CPU_TYPE_I386
            return "i386"
        default:
            return "cpu-\(String(cpuType, radix: 16))"
        }
    }

    static func fileTypeName(_ code: UInt32) -> String {
        switch code {
        case 1: return "object"
        case 2: return "execute"
        case 3: return "fvmlib"
        case 4: return "core"
        case 5: return "preload"
        case 6: return "dylib"
        case 7: return "dylinker"
        case 8: return "bundle"
        case 9: return "dylibStub"
        case 10: return "dsym"
        case 11: return "kextBundle"
        case 12: return "fileset"
        default: return "unknown(\(code))"
        }
    }

    static func platformName(_ code: UInt32) -> String {
        switch code {
        case 1: return "macOS"
        case 2: return "iOS"
        case 3: return "tvOS"
        case 4: return "watchOS"
        case 5: return "bridgeOS"
        case 6: return "macCatalyst"
        case 7: return "iOSSimulator"
        case 8: return "tvOSSimulator"
        case 9: return "watchOSSimulator"
        case 10: return "driverKit"
        case 11: return "visionOS"
        case 12: return "visionOSSimulator"
        default: return "platform(\(code))"
        }
    }

    static func formatPackedVersion(_ packed: UInt32) -> String {
        let major = packed >> 16
        let minor = (packed >> 8) & 0xFF
        let patch = packed & 0xFF
        return patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
    }

    static func formatUUID(_ bytes: Data) -> String {
        let hexChars = Array("0123456789ABCDEF".utf8)
        let normalized = Data(bytes)
        guard normalized.count == 16 else { return "" }
        var out: [UInt8] = []
        out.reserveCapacity(36)
        for (idx, byte) in normalized.enumerated() {
            if idx == 4 || idx == 6 || idx == 8 || idx == 10 {
                out.append(0x2D)
            }
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func demangleReadableName(_ raw: String) -> String {
        if raw.hasPrefix("-[") || raw.hasPrefix("+[") {
            return raw
        }
        if raw.hasPrefix("_OBJC_CLASS_$_") {
            return "ObjC Class " + raw.dropFirst("_OBJC_CLASS_$_".count)
        }
        if raw.hasPrefix("_OBJC_METACLASS_$_") {
            return "ObjC Metaclass " + raw.dropFirst("_OBJC_METACLASS_$_".count)
        }
        if raw.hasPrefix("_OBJC_IVAR_$_") {
            return "ObjC Ivar " + raw.dropFirst("_OBJC_IVAR_$_".count)
        }
        if raw.hasPrefix("_$s") || raw.hasPrefix("$s") || raw.hasPrefix("_$S") || raw.hasPrefix("$S") {
            let trimmed = raw.hasPrefix("_") ? String(raw.dropFirst(3)) : String(raw.dropFirst(2))
            let parts = extractSwiftLengthPrefixedIdentifiers(trimmed)
            return parts.isEmpty ? raw : parts.joined(separator: ".")
        }
        if raw.hasPrefix("_"), raw.count > 1 {
            return String(raw.dropFirst())
        }
        return raw
    }

    private static func extractSwiftLengthPrefixedIdentifiers(_ body: String) -> [String] {
        let bytes = Array(body.utf8)
        var index = 0
        var identifiers: [String] = []
        identifiers.reserveCapacity(6)

        while index < bytes.count, identifiers.count < 8 {
            if bytes[index] >= 0x30, bytes[index] <= 0x39 {
                var length = 0
                let numStart = index
                while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                    let digit = Int(bytes[index] - 0x30)
                    let (scaled, ov1) = length.multipliedReportingOverflow(by: 10)
                    let (nextLen, ov2) = scaled.addingReportingOverflow(digit)
                    if ov1 || ov2 || nextLen > 256 {
                        length = 0
                        break
                    }
                    length = nextLen
                    index += 1
                }
                if length > 0, index + length <= bytes.count {
                    let ident = String(decoding: bytes[index..<(index + length)], as: UTF8.self)
                    if !ident.isEmpty { identifiers.append(ident) }
                    index += length
                    continue
                } else {
                    index = numStart + 1
                }
            } else {
                index += 1
            }
        }
        return identifiers
    }
}
