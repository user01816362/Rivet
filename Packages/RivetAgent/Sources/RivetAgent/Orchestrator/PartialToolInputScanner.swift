import Foundation
import RivetCore

/// Incremental live preview extracted from a streaming, partially-received JSON tool call
/// targeting a workspace file write or binary/source patch tool.
public struct ToolInputLivePreview: Codable, Hashable, Sendable {
    public let callID: String
    public let toolName: String
    public let filePath: String?
    public let lineCount: Int
    public let byteCount: Int
    public let tailLines: [String]

    public init(
        callID: String,
        toolName: String,
        filePath: String? = nil,
        lineCount: Int,
        byteCount: Int,
        tailLines: [String]
    ) {
        self.callID = callID
        self.toolName = toolName
        self.filePath = filePath
        self.lineCount = max(0, lineCount)
        self.byteCount = max(0, byteCount)
        self.tailLines = tailLines
    }
}

/// Incrementally scans partial or truncated JSON tool-call arguments mid-stream for file and
/// patch tools, extracting target path, line/byte progress, and bounded redacted tail lines
/// without requiring well-formed or closed JSON.
public enum PartialToolInputScanner {
    /// Canonical tool names eligible for live streaming write/patch preview.
    public static let previewableToolNames: Set<String> = [
        "workbench.write_file",
        "workbench.edit_file",
        "workbench.apply_patch",
        "workbench.patch_binary",
        "workbench.arm64_patch_preset",
        "workbench.apply_source_edit",
        "workbench.patch_source_text",
        "workbench.patch_apply_scratch",
        "project.notes"
    ]

    private static let pathKeys: [String] = [
        "relativePath",
        "filePath",
        "file_path",
        "path",
        "sourcePath",
        "targetPath"
    ]

    private static let contentKeys: [String] = [
        "newContent",
        "content",
        "newText",
        "patch",
        "replacementHex",
        "replacement_hex",
        "expected_hex",
        "expectedHex",
        "preset"
    ]

    private static let maxTailLineCharacters = 240

    /// Returns `true` if `toolName` (canonical dotted or MCP `__`-encoded) supports live preview.
    public static func isPreviewableTool(_ toolName: String) -> Bool {
        let canonical = MCPToolNameCodec.decode(toolName.trimmingCharacters(in: .whitespacesAndNewlines))
        return previewableToolNames.contains(canonical)
    }

    /// Scans a partial/truncated JSON object string for a previewable file/patch tool.
    /// Returns `nil` for non-previewable tools or when neither a path nor content has arrived yet.
    public static func scan(
        callID: String,
        toolName: String,
        partialArgumentsJSON: String,
        maxTailLines: Int = 6
    ) -> ToolInputLivePreview? {
        let canonical = MCPToolNameCodec.decode(toolName.trimmingCharacters(in: .whitespacesAndNewlines))
        guard previewableToolNames.contains(canonical) else {
            return nil
        }

        let fields = extractPartialStringFields(from: partialArgumentsJSON)
        let resolvedPath = firstValue(forKeys: pathKeys, in: fields)
            ?? (canonical == "project.notes" ? "Notes/agent-notes.md" : nil)
        let contentValue = firstValue(forKeys: contentKeys, in: fields)

        guard resolvedPath != nil || contentValue != nil else {
            return nil
        }

        let content = contentValue ?? ""
        let byteCount = content.utf8.count
        let clampedMaxTail = max(1, min(20, maxTailLines))

        if content.isEmpty {
            return ToolInputLivePreview(
                callID: callID,
                toolName: canonical,
                filePath: resolvedPath,
                lineCount: 0,
                byteCount: 0,
                tailLines: []
            )
        }

        let normalizedNewlines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false)
        let lineCount = allLines.count
        let rawTail = allLines.suffix(clampedMaxTail)
        let tailLines: [String] = rawTail.map { slice in
            let redacted = SecretRedactor.redact(String(slice)).redacted
            if redacted.count > maxTailLineCharacters {
                return String(redacted.prefix(maxTailLineCharacters)) + "…"
            }
            return redacted
        }

        return ToolInputLivePreview(
            callID: callID,
            toolName: canonical,
            filePath: resolvedPath,
            lineCount: lineCount,
            byteCount: byteCount,
            tailLines: tailLines
        )
    }

    // MARK: - Lenient Partial Top-Level JSON String Field Extractor

    /// Extracts top-level string fields from an incomplete/truncated JSON object string.
    /// Safely decodes JSON string escapes (`\n`, `\t`, `\"`, `\\`, `\uXXXX`) even when the
    /// trailing string value is still streaming and has no closing quote yet.
    static func extractPartialStringFields(from partialJSON: String) -> [String: String] {
        var result: [String: String] = [:]
        let scalars = Array(partialJSON.unicodeScalars)
        let count = scalars.count
        var index = 0

        func skipWhitespace() {
            while index < count {
                let s = scalars[index]
                if s == " " || s == "\t" || s == "\n" || s == "\r" {
                    index += 1
                } else {
                    break
                }
            }
        }

        skipWhitespace()
        guard index < count, scalars[index] == "{" else {
            return result
        }
        index += 1

        while index < count {
            skipWhitespace()
            if index >= count || scalars[index] == "}" { break }
            if scalars[index] == "," {
                index += 1
                continue
            }
            guard scalars[index] == "\"" else {
                index += 1
                continue
            }

            let (key, keyClosed) = parseJSONString(scalars: scalars, index: &index)
            guard keyClosed else { break }

            skipWhitespace()
            guard index < count, scalars[index] == ":" else { break }
            index += 1
            skipWhitespace()
            guard index < count else { break }

            if scalars[index] == "\"" {
                let (value, _) = parseJSONString(scalars: scalars, index: &index)
                result[key] = value
            } else {
                skipNonStringValue(scalars: scalars, index: &index)
            }
        }

        return result
    }

    private static func firstValue(forKeys keys: [String], in fields: [String: String]) -> String? {
        for key in keys {
            if let value = fields[key] {
                return value
            }
        }
        return nil
    }

    private static func parseJSONString(
        scalars: [UnicodeScalar],
        index: inout Int
    ) -> (value: String, closed: Bool) {
        let count = scalars.count
        guard index < count, scalars[index] == "\"" else {
            return ("", false)
        }
        index += 1

        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(256, max(0, count - index)))

        while index < count {
            let current = scalars[index]
            if current == "\"" {
                index += 1
                return (String(out), true)
            }
            if current == "\\" {
                index += 1
                guard index < count else {
                    // Truncated escape right at end of stream; stop cleanly.
                    return (String(out), false)
                }
                let esc = scalars[index]
                index += 1
                switch esc {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "b": out.append(UnicodeScalar(0x08))
                case "f": out.append(UnicodeScalar(0x0C))
                case "u":
                    guard index + 4 <= count else {
                        return (String(out), false)
                    }
                    let hexChars = String(String.UnicodeScalarView(scalars[index..<(index + 4)]))
                    index += 4
                    if let codePoint = UInt32(hexChars, radix: 16),
                       let decoded = UnicodeScalar(codePoint) {
                        out.append(decoded)
                    }
                default:
                    out.append(esc)
                }
            } else {
                out.append(current)
                index += 1
            }
        }
        return (String(out), false)
    }

    private static func skipNonStringValue(scalars: [UnicodeScalar], index: inout Int) {
        let count = scalars.count
        var depth = 0
        var inString = false

        while index < count {
            let c = scalars[index]
            if inString {
                if c == "\\" {
                    index += 2
                    continue
                }
                if c == "\"" {
                    inString = false
                }
                index += 1
                continue
            }

            switch c {
            case "\"":
                inString = true
                index += 1
            case "{", "[":
                depth += 1
                index += 1
            case "}", "]":
                if depth == 0 {
                    return
                }
                depth -= 1
                index += 1
                if depth == 0 {
                    return
                }
            case ",":
                if depth == 0 {
                    return
                }
                index += 1
            default:
                index += 1
            }
        }
    }
}
