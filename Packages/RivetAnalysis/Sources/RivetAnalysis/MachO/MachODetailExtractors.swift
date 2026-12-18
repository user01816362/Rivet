import CoreFoundation
import Foundation
import RivetCore

/// Bounded extractors for Mach-O symbol tables, Objective-C/Swift metadata, `__cstring`s,
/// and `LC_CODE_SIGNATURE` SuperBlobs/entitlements.
enum MachODetailExtractors {
    private static let maxSymbolsToParse = 100_000
    private static let maxStringTableBytes = 8 * 1024 * 1024
    private static let maxCStringSectionBytes = 256 * 1024
    private static let maxCStrings = 2_048
    private static let maxMetadataNames = 2_048
    private static let maxCodeSignatureBytes = 4 * 1024 * 1024

    // MARK: - LC_SYMTAB Extraction

    static func extractSymbols(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        symoff: UInt64,
        nsyms: UInt32,
        stroff: UInt64,
        strsize: UInt64,
        orderedSections: [MachOSectionInfo],
        bigEndian: Bool,
        relativePath: String,
        warnings: inout [AnalysisWarning]
    ) -> [MachOSymbolRecord] {
        guard nsyms > 0, strsize > 0 else { return [] }

        let countToRead = min(Int(nsyms), maxSymbolsToParse)
        if Int(nsyms) > maxSymbolsToParse {
            warnings.append(
                AnalysisWarning(
                    code: "macho.symtab-truncated",
                    relativePath: relativePath,
                    message: "Symbol table declares \(nsyms) entries; bounded inspection parsed first \(maxSymbolsToParse)."
                )
            )
        }

        let nlistBytes = UInt64(countToRead) * 16
        let (symEnd, symOv) = symoff.addingReportingOverflow(nlistBytes)
        let boundedStrSize = min(strsize, UInt64(maxStringTableBytes))
        let (strEnd, strOv) = stroff.addingReportingOverflow(boundedStrSize)

        guard !symOv, !strOv, symEnd <= sliceSize, strEnd <= sliceSize else {
            warnings.append(
                AnalysisWarning(
                    code: "macho.symtab-out-of-bounds",
                    relativePath: relativePath,
                    message: "LC_SYMTAB table offsets fall outside slice bounds; skipping symbols."
                )
            )
            return []
        }

        guard let nlistData = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: symoff,
            count: Int(nlistBytes)
        ),
        let strData = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: stroff,
            count: Int(boundedStrSize)
        ) else {
            return []
        }

        var results: [MachOSymbolRecord] = []
        results.reserveCapacity(countToRead)

        for idx in 0..<countToRead {
            let entryPos = idx * 16
            guard let strx = nlistData.rivetReadUInt32(at: entryPos, bigEndian: bigEndian),
                  let nType = nlistData.rivetReadUInt8(at: entryPos + 4),
                  let nSect = nlistData.rivetReadUInt8(at: entryPos + 5),
                  let nValue = nlistData.rivetReadUInt64(at: entryPos + 8, bigEndian: bigEndian) else {
                break
            }

            let rawName = (Int(strx) < strData.count)
                ? (strData.rivetReadCString(at: Int(strx), maxLength: 512) ?? "")
                : ""
            if rawName.isEmpty { continue }

            let isDebugStab = (nType & 0xE0) != 0
            let isExternal = (nType & 0x01) != 0
            let typeField = nType & 0x0E
            let isDefined = !isDebugStab && (typeField == 0x0E || typeField == 0x02)
            let sectionName: String? = (nSect >= 1 && Int(nSect) <= orderedSections.count)
                ? orderedSections[Int(nSect) - 1].qualifiedName
                : nil

            results.append(
                MachOSymbolRecord(
                    rawName: rawName,
                    readableName: MachOFormatHelpers.demangleReadableName(rawName),
                    sectionIndex: nSect,
                    sectionName: sectionName,
                    address: nValue,
                    isDefined: isDefined,
                    isExternal: isExternal,
                    isDebugStab: isDebugStab
                )
            )
        }
        return results
    }

    // MARK: - ObjC / Swift / CString Metadata Summary

    static func extractMetadataSummary(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        segments: [MachOSegmentInfo],
        symbols: [MachOSymbolRecord],
        isEncrypted: Bool
    ) -> MachOMetadataSummary {
        let allSections = segments.flatMap(\.sections)
        var objcClassListCount = 0
        var objcProtocolListCount = 0
        var swiftTypeCount = 0
        var objcClassNames: [String] = []
        var objcProtocolNames: [String] = []
        var cstrings: [String] = []

        for section in allSections {
            switch section.sectionName {
            case "__objc_classlist":
                objcClassListCount += Int(min(section.size / 8, UInt64(Int.max)))
            case "__objc_protolist":
                objcProtocolListCount += Int(min(section.size / 8, UInt64(Int.max)))
            case "__swift5_types":
                swiftTypeCount += Int(min(section.size / 4, UInt64(Int.max)))
            case "__objc_classname" where !isEncrypted:
                objcClassNames.append(contentsOf: readNullTerminatedStrings(
                    source: source,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    section: section,
                    maxBytes: maxCStringSectionBytes,
                    maxCount: maxMetadataNames
                ))
            case "__cstring" where !isEncrypted:
                cstrings.append(contentsOf: readNullTerminatedStrings(
                    source: source,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    section: section,
                    maxBytes: maxCStringSectionBytes,
                    maxCount: maxCStrings
                ))
            default:
                break
            }
        }

        if objcClassNames.isEmpty {
            for symbol in symbols where symbol.rawName.hasPrefix("_OBJC_CLASS_$_") {
                objcClassNames.append(String(symbol.rawName.dropFirst("_OBJC_CLASS_$_".count)))
                if objcClassNames.count >= maxMetadataNames { break }
            }
        }
        for symbol in symbols where symbol.rawName.hasPrefix("_OBJC_PROTOCOL_$_") {
            objcProtocolNames.append(String(symbol.rawName.dropFirst("_OBJC_PROTOCOL_$_".count)))
            if objcProtocolNames.count >= maxMetadataNames { break }
        }

        let uniqueClasses = Array(Set(objcClassNames)).sorted()
        let uniqueProtocols = Array(Set(objcProtocolNames)).sorted()

        return MachOMetadataSummary(
            objcClassCount: max(objcClassListCount, uniqueClasses.count),
            objcClassNames: uniqueClasses,
            objcProtocolCount: max(objcProtocolListCount, uniqueProtocols.count),
            objcProtocolNames: uniqueProtocols,
            swiftTypeDescriptorCount: swiftTypeCount,
            cstringCount: cstrings.count,
            cstrings: cstrings
        )
    }

    private static func readNullTerminatedStrings(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        section: MachOSectionInfo,
        maxBytes: Int,
        maxCount: Int
    ) -> [String] {
        guard section.size > 0, section.fileOffset > 0 else { return [] }
        let bytesToRead = Int(min(section.size, UInt64(maxBytes)))
        guard let raw = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: section.fileOffset,
            count: bytesToRead
        ) else {
            return []
        }

        var strings: [String] = []
        var pos = 0
        while pos < raw.count, strings.count < maxCount {
            if raw.rivetReadUInt8(at: pos) == 0 {
                pos += 1
                continue
            }
            let start = pos
            while pos < raw.count, raw.rivetReadUInt8(at: pos) != 0 {
                pos += 1
            }
            let length = pos - start
            if length >= 2, length <= 512, let slice = raw.rivetSlice(offset: start, count: length) {
                let candidate = String(decoding: slice, as: UTF8.self)
                if candidate.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) {
                    strings.append(candidate)
                }
            }
            pos += 1
        }
        return strings
    }

    // MARK: - LC_CODE_SIGNATURE SuperBlob & Entitlements

    static func extractCodeSignature(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        dataOffset: UInt64,
        dataSize: UInt64,
        relativePath: String,
        warnings: inout [AnalysisWarning]
    ) -> MachOCodeSignatureInfo? {
        guard dataSize >= 12 else { return nil }
        let boundedSize = min(dataSize, UInt64(maxCodeSignatureBytes))
        let (sigEnd, ov) = dataOffset.addingReportingOverflow(boundedSize)
        guard !ov, sigEnd <= sliceSize else {
            warnings.append(
                AnalysisWarning(
                    code: "macho.codesig-out-of-bounds",
                    relativePath: relativePath,
                    message: "LC_CODE_SIGNATURE region falls outside slice bounds."
                )
            )
            return nil
        }

        guard let sigData = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: dataOffset,
            count: Int(boundedSize)
        ) else {
            return nil
        }

        guard sigData.rivetReadUInt32(at: 0, bigEndian: true) == 0xFADE_0CC0,
              let blobCount = sigData.rivetReadUInt32(at: 8, bigEndian: true) else {
            return MachOCodeSignatureInfo(
                dataOffset: dataOffset,
                dataSize: dataSize,
                isSigned: false,
                isAdHoc: false,
                hasEntitlementsXML: false,
                hasEntitlementsDER: false,
                entitlements: [:],
                codeDirectoryIdentifier: nil
            )
        }

        let safeCount = Int(min(blobCount, 64))
        var isSigned = false
        var isAdHoc = false
        var hasEntitlementsXML = false
        var hasEntitlementsDER = false
        var entitlements: [String: String] = [:]
        var codeDirIdentifier: String?

        for idx in 0..<safeCount {
            let indexPos = 12 + idx * 8
            guard let blobOffset = sigData.rivetReadUInt32(at: indexPos + 4, bigEndian: true) else { break }
            let bOff = Int(blobOffset)
            guard bOff >= 0,
                  bOff + 8 <= sigData.count,
                  let blobMagic = sigData.rivetReadUInt32(at: bOff, bigEndian: true),
                  let blobLength = sigData.rivetReadUInt32(at: bOff + 4, bigEndian: true),
                  blobLength >= 8 else {
                continue
            }
            let (blobEnd, endOv) = bOff.addingReportingOverflow(Int(blobLength))
            guard !endOv, blobEnd <= sigData.count else { continue }

            switch blobMagic {
            case 0xFADE_0C02:
                isSigned = true
                if blobLength >= 24 {
                    let csFlags = sigData.rivetReadUInt32(at: bOff + 12, bigEndian: true) ?? 0
                    if (csFlags & 0x0002) != 0 { isAdHoc = true }
                    let identOff = Int(sigData.rivetReadUInt32(at: bOff + 20, bigEndian: true) ?? 0)
                    if identOff > 0, identOff < Int(blobLength) {
                        codeDirIdentifier = sigData.rivetReadCString(
                            at: bOff + identOff,
                            maxLength: Int(blobLength) - identOff
                        )
                    }
                }
            case 0xFADE_7171:
                hasEntitlementsXML = true
                let xmlLen = Int(blobLength) - 8
                if let xmlData = sigData.rivetSlice(offset: bOff + 8, count: xmlLen) {
                    entitlements = flattenPlistToStrings(xmlData)
                }
            case 0xFADE_7172:
                hasEntitlementsDER = true
            default:
                break
            }
        }

        return MachOCodeSignatureInfo(
            dataOffset: dataOffset,
            dataSize: dataSize,
            isSigned: isSigned,
            isAdHoc: isAdHoc,
            hasEntitlementsXML: hasEntitlementsXML,
            hasEntitlementsDER: hasEntitlementsDER,
            entitlements: entitlements,
            codeDirectoryIdentifier: codeDirIdentifier
        )
    }

    static func flattenPlistToStrings(_ data: Data) -> [String: String] {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return [:]
        }
        var output: [String: String] = [:]
        for (key, value) in dict {
            output[key] = stringifyPlistValue(value)
        }
        return output
    }

    static func stringifyPlistValue(_ value: Any) -> String {
        switch value {
        case let str as String:
            return str
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        case let arr as [Any]:
            return arr.map { stringifyPlistValue($0) }.joined(separator: ", ")
        case let dict as [String: Any]:
            let pairs = dict.keys.sorted().map { "\($0)=\(stringifyPlistValue(dict[$0] ?? ""))" }
            return "{\(pairs.joined(separator: "; "))}"
        case let data as Data:
            return "Data(\(data.count) bytes)"
        case let date as Date:
            return ISO8601DateFormatter().string(from: date)
        default:
            return String(describing: value)
        }
    }
}
