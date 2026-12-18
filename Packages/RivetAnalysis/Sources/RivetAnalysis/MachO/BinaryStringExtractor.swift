import Foundation
import RivetCore

/// Extracts `__cstring` (and optional string section) literals with exact
/// `(fileOffset, virtualAddress, sectionName)` coordinates and classifies them
/// into `urls`, `schemes`, `paths`, `identifiers`, and `general`.
public enum BinaryStringExtractor {
    private static let defaultMaxSectionBytes = 4 * 1024 * 1024
    private static let defaultMaxStrings = 8_192
    private static let chunkSize = 256 * 1024

    static func extract(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        segments: [MachOSegmentInfo],
        isEncrypted: Bool,
        maxSectionBytes: Int = defaultMaxSectionBytes,
        maxStrings: Int = defaultMaxStrings
    ) -> [ExtractedBinaryString] {
        guard !isEncrypted, maxSectionBytes > 0, maxStrings > 0 else { return [] }

        let targetSections = segments
            .flatMap(\.sections)
            .filter { $0.sectionName == "__cstring" && $0.size > 0 && $0.fileOffset < sliceSize }

        var results: [ExtractedBinaryString] = []
        results.reserveCapacity(min(maxStrings, 1_024))

        for section in targetSections {
            guard results.count < maxStrings else { break }
            let availableInSlice = sliceSize - section.fileOffset
            let bytesToScan = min(min(section.size, availableInSlice), UInt64(maxSectionBytes))
            scanSection(
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                section: section,
                bytesToScan: bytesToScan,
                maxStrings: maxStrings,
                into: &results
            )
        }
        return results
    }

    /// Classifies an extracted string into `urls`, `schemes`, `paths`, `identifiers`, or `general`.
    public static func categorize(_ text: String) -> BinaryStringCategory {
        let lower = text.lowercased()

        if lower.hasPrefix("http://")
            || lower.hasPrefix("https://")
            || lower.hasPrefix("ws://")
            || lower.hasPrefix("wss://")
            || lower.hasPrefix("ftp://")
            || lower.hasPrefix("mailto:") {
            return .urls
        }

        if let schemeRange = text.range(of: "://"), schemeRange.lowerBound > text.startIndex {
            let prefix = text[..<schemeRange.lowerBound]
            if isValidSchemePrefix(prefix) {
                return .schemes
            }
        }

        if text.hasPrefix("/")
            || text.hasPrefix("@rpath/")
            || text.hasPrefix("@executable_path/")
            || text.hasPrefix("@loader_path/")
            || text.hasPrefix("~/")
            || text.contains(".framework/")
            || text.contains(".dylib")
            || text.hasSuffix(".plist")
            || text.contains(".app/") {
            return .paths
        }

        if isReverseDNSOrUUIDIdentifier(text) {
            return .identifiers
        }

        return .general
    }

    /// Groups extracted strings by `BinaryStringCategory`.
    public static func groupByCategory(
        _ strings: [ExtractedBinaryString]
    ) -> [BinaryStringCategory: [ExtractedBinaryString]] {
        var grouped: [BinaryStringCategory: [ExtractedBinaryString]] = [:]
        for item in strings {
            grouped[item.category, default: []].append(item)
        }
        return grouped
    }

    // MARK: - Chunked Scanner

    private static func scanSection(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        section: MachOSectionInfo,
        bytesToScan: UInt64,
        maxStrings: Int,
        into results: inout [ExtractedBinaryString]
    ) {
        var scanned: UInt64 = 0
        var carryBytes: [UInt8] = []
        var carryStartInSection: UInt64 = 0
        var droppingLongString = false

        while scanned < bytesToScan && results.count < maxStrings {
            let step = Int(min(bytesToScan - scanned, UInt64(chunkSize)))
            guard let chunk = try? source.readSlice(
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativeOffset: section.fileOffset + scanned,
                count: step
            ) else {
                break
            }

            let baseInSection = scanned
            for idx in 0..<chunk.count {
                guard let byte = chunk.rivetReadUInt8(at: idx) else { break }
                let posInSection = baseInSection + UInt64(idx)

                if byte == 0 {
                    if !droppingLongString && carryBytes.count >= 2 {
                        appendIfPrintable(
                            bytes: carryBytes,
                            startInSection: carryStartInSection,
                            sliceOffset: sliceOffset,
                            section: section,
                            into: &results
                        )
                        if results.count >= maxStrings { return }
                    }
                    carryBytes.removeAll(keepingCapacity: true)
                    droppingLongString = false
                    continue
                }

                if droppingLongString {
                    continue
                }
                if carryBytes.isEmpty {
                    carryStartInSection = posInSection
                }
                if carryBytes.count < 512 {
                    carryBytes.append(byte)
                } else {
                    carryBytes.removeAll(keepingCapacity: true)
                    droppingLongString = true
                }
            }
            scanned += UInt64(chunk.count)
        }
    }

    private static func appendIfPrintable(
        bytes: [UInt8],
        startInSection: UInt64,
        sliceOffset: UInt64,
        section: MachOSectionInfo,
        into results: inout [ExtractedBinaryString]
    ) {
        let candidate = String(decoding: bytes, as: UTF8.self)
        guard candidate.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return
        }
        let (relOff, relOv) = section.fileOffset.addingReportingOverflow(startInSection)
        let (absOff, absOv) = sliceOffset.addingReportingOverflow(relOff)
        let (vmAddr, vmOv) = section.vmAddress.addingReportingOverflow(startInSection)
        guard !relOv, !absOv, !vmOv else { return }

        results.append(
            ExtractedBinaryString(
                value: candidate,
                category: categorize(candidate),
                sectionName: section.qualifiedName,
                fileOffset: absOff,
                virtualAddress: vmAddr
            )
        )
    }

    private static func isValidSchemePrefix(_ prefix: Substring) -> Bool {
        guard let first = prefix.unicodeScalars.first,
              (first.value >= 0x41 && first.value <= 0x5A) || (first.value >= 0x61 && first.value <= 0x7A) else {
            return false
        }
        return prefix.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2B || v == 0x2D || v == 0x2E
        }
    }

    private static func isReverseDNSOrUUIDIdentifier(_ text: String) -> Bool {
        if text.count == 36 {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 5,
               parts[0].count == 8, parts[1].count == 4, parts[2].count == 4,
               parts[3].count == 4, parts[4].count == 12,
               parts.allSatisfy({ $0.allSatisfy(\.isHexDigit) }) {
                return true
            }
        }
        guard !text.contains(" "), !text.contains("/"), text.count >= 6, text.count <= 160 else {
            return false
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let first = parts.first else { return false }
        let knownTLDs: Set<String> = ["com", "org", "io", "net", "dev", "app", "apple", "edu", "gov", "me", "co"]
        guard knownTLDs.contains(first.lowercased()) else { return false }
        return parts.allSatisfy { segment in
            !segment.isEmpty && segment.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (v >= 0x30 && v <= 0x39)
                    || (v >= 0x41 && v <= 0x5A)
                    || (v >= 0x61 && v <= 0x7A)
                    || v == 0x2D || v == 0x5F
            }
        }
    }
}
