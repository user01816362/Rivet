import Foundation
import RivetCore

/// Pure-Swift, depth-capped ASN.1 DER decoder for Apple CoreEntitlements (`0xFADE_7172`,
/// application tag `0x70` / context tag `0xB0` / SEQUENCE / SET) producing `[String: String]`
/// entitlements and XML plist renderings.
public enum DEREntitlementsDecoder {
    private static let maxDepth = 16
    private static let maxNodes = 4_096

    private indirect enum DERValue {
        case boolean(Bool)
        case integer(String)
        case string(String)
        case data(Data)
        case null
        case container(tag: UInt8, items: [DERValue])
    }

    /// Decodes an Apple DER entitlements payload (without the 8-byte `0xFADE7172` blob header)
    /// into flattened `[String: String]` entitlements.
    public static func decode(_ data: Data) -> [String: String] {
        let normalized = Data(data)
        guard !normalized.isEmpty else { return [:] }

        var offset = 0
        var nodeCount = 0
        guard let root = parseNode(in: normalized, offset: &offset, depth: 0, nodeCount: &nodeCount) else {
            return [:]
        }
        return extractEntitlementsDictionary(from: root)
    }

    /// Renders a flat entitlements dictionary as deterministic, XML-escaped Apple plist XML.
    public static func renderXMLPlist(from entitlements: [String: String]) -> String {
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
            "<plist version=\"1.0\">",
            "<dict>"
        ]
        for key in entitlements.keys.sorted() {
            let value = entitlements[key] ?? ""
            lines.append("    <key>\(xmlEscape(key))</key>")
            if value == "true" {
                lines.append("    <true/>")
            } else if value == "false" {
                lines.append("    <false/>")
            } else {
                lines.append("    <string>\(xmlEscape(value))</string>")
            }
        }
        lines.append("</dict>")
        lines.append("</plist>")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - ASN.1 DER Parser

    private static func parseNode(
        in data: Data,
        offset: inout Int,
        depth: Int,
        nodeCount: inout Int
    ) -> DERValue? {
        guard depth <= maxDepth, nodeCount < maxNodes, offset < data.count else {
            return nil
        }
        guard let tag = data.rivetReadUInt8(at: offset) else { return nil }
        offset += 1
        nodeCount += 1

        guard let length = readLength(in: data, offset: &offset) else {
            return nil
        }
        let (endOffset, ov) = offset.addingReportingOverflow(length)
        guard !ov, endOffset <= data.count else {
            return nil
        }
        let contentOffset = offset
        offset = endOffset

        let isConstructed = (tag & 0x20) != 0
        if isConstructed || tag == 0x70 || tag == 0xB0 {
            var childCursor = contentOffset
            var children: [DERValue] = []
            while childCursor < endOffset && nodeCount < maxNodes {
                let prevCursor = childCursor
                guard let child = parseNode(
                    in: data,
                    offset: &childCursor,
                    depth: depth + 1,
                    nodeCount: &nodeCount
                ) else {
                    break
                }
                children.append(child)
                if childCursor <= prevCursor { break }
            }
            return .container(tag: tag, items: children)
        }

        guard let slice = data.rivetSlice(offset: contentOffset, count: length) else {
            return nil
        }

        switch tag {
        case 0x01: // BOOLEAN
            let flag = (slice.rivetReadUInt8(at: 0) ?? 0) != 0
            return .boolean(flag)
        case 0x02: // INTEGER
            return .integer(decodeDERInteger(slice))
        case 0x05: // NULL
            return .null
        case 0x0C, 0x13, 0x16, 0x1A: // UTF8String, PrintableString, IA5String, VisibleString
            return .string(String(decoding: slice, as: UTF8.self))
        case 0x04: // OCTET STRING
            return .data(slice)
        default:
            if isPrintableUTF8(slice) {
                return .string(String(decoding: slice, as: UTF8.self))
            }
            return .data(slice)
        }
    }

    private static func readLength(in data: Data, offset: inout Int) -> Int? {
        guard let first = data.rivetReadUInt8(at: offset) else { return nil }
        offset += 1
        if (first & 0x80) == 0 {
            return Int(first)
        }
        let byteCount = Int(first & 0x7F)
        // Reject indefinite length (0) and lengths > 4 bytes (> 4 GiB)
        guard byteCount >= 1, byteCount <= 4 else { return nil }
        let (endOff, ov) = offset.addingReportingOverflow(byteCount)
        guard !ov, endOff <= data.count else { return nil }

        var length: UInt64 = 0
        for _ in 0..<byteCount {
            guard let b = data.rivetReadUInt8(at: offset) else { return nil }
            offset += 1
            length = (length << 8) | UInt64(b)
        }
        guard length <= UInt64(Int.max) else { return nil }
        return Int(length)
    }

    // MARK: - CoreEntitlements Dictionary Extraction

    private static func extractEntitlementsDictionary(from root: DERValue) -> [String: String] {
        switch root {
        case .container(let tag, let items):
            // Apple CoreEntitlements root: tag 0x70 = [INTEGER(version), SET/SEQUENCE/0xB0(entries)]
            if tag == 0x70 {
                var merged: [String: String] = [:]
                for item in items {
                    if case .container = item {
                        for (k, v) in extractKeyValuePairs(from: item) {
                            merged[k] = v
                        }
                    }
                }
                return merged
            }
            return extractKeyValuePairs(from: root)
        default:
            return [:]
        }
    }

    private static func extractKeyValuePairs(from node: DERValue) -> [String: String] {
        guard case .container(_, let items) = node else { return [:] }
        var result: [String: String] = [:]

        for item in items {
            if case .container(let innerTag, let pair) = item {
                if pair.count == 2, case .string(let key) = pair[0], !key.isEmpty {
                    result[key] = stringify(pair[1])
                } else if innerTag == 0xB0 || innerTag == 0x31 || innerTag == 0x30 || (innerTag & 0xC0) == 0x80 {
                    for (k, v) in extractKeyValuePairs(from: item) {
                        result[k] = v
                    }
                }
            }
        }
        return result
    }

    private static func stringify(_ value: DERValue) -> String {
        switch value {
        case .boolean(let flag):
            return flag ? "true" : "false"
        case .integer(let text):
            return text
        case .string(let text):
            return text
        case .null:
            return "null"
        case .data(let raw):
            return "Data(\(raw.count) bytes)"
        case .container(_, let items):
            let nested = extractKeyValuePairs(from: value)
            if !nested.isEmpty {
                let pairs = nested.keys.sorted().map { "\($0)=\(nested[$0] ?? "")" }
                return "{\(pairs.joined(separator: "; "))}"
            }
            return items.map(stringify).joined(separator: ", ")
        }
    }

    private static func decodeDERInteger(_ slice: Data) -> String {
        guard !slice.isEmpty else { return "0" }
        if slice.count <= 8 {
            let isNegative = ((slice.rivetReadUInt8(at: 0) ?? 0) & 0x80) != 0
            var acc: Int64 = isNegative ? -1 : 0
            for idx in 0..<slice.count {
                let byte = slice.rivetReadUInt8(at: idx) ?? 0
                acc = (acc << 8) | Int64(byte)
            }
            return String(acc)
        }
        return "0x" + slice.map { String(format: "%02x", $0) }.joined()
    }

    private static func isPrintableUTF8(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    private static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
