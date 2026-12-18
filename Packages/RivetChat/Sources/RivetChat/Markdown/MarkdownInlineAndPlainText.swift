import Foundation

/// Internal and public inline-safety, plain-text, and LTR technical token utilities for `StreamingMarkdownParser`.
enum MarkdownInlineProcessor {
    /// Rewrites Markdown image syntax `![alt](url)` outside inline backtick code spans into an inert
    /// text/link reference so remote images are never auto-fetched and external hosts are visible.
    /// Raw HTML is never interpreted and remains verbatim plain text.
    static func neutralizeRemoteImages(in text: String) -> String {
        guard text.contains("![") else { return text }
        let chars = Array(text)
        var result = ""
        result.reserveCapacity(text.count)
        var i = 0

        while i < chars.count {
            if chars[i] == "`" {
                let tickCount = countRun(of: "`", in: chars, at: i)
                if let closing = findClosingBackticks(in: chars, from: i + tickCount, count: tickCount) {
                    result.append(contentsOf: chars[i..<(closing + tickCount)])
                    i = closing + tickCount
                    continue
                }
            }

            if chars[i] == "!", i + 1 < chars.count, chars[i + 1] == "[" {
                if let parsed = parseBracketLink(in: chars, openBracketIndex: i + 1) {
                    let alt = parsed.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    let urlString = parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                    let host = extractExternalHost(from: urlString)
                    if let host {
                        let label = alt.isEmpty ? "Image (\(host))" : "Image: \(alt) (\(host))"
                        result.append("[\(label)](\(urlString))")
                    } else if !urlString.isEmpty {
                        let label = alt.isEmpty ? "Image (\(urlString))" : "Image: \(alt) (\(urlString))"
                        result.append("[\(label)]")
                    } else {
                        result.append(alt.isEmpty ? "[Image]" : "[Image: \(alt)]")
                    }
                    i = parsed.nextIndex
                    continue
                }
            }

            result.append(chars[i])
            i += 1
        }
        return result
    }

    /// Parses inline spans while keeping raw HTML verbatim and marking all parsed links untrusted.
    static func parseInlineSpans(from text: String) -> [MarkdownInlineSpan] {
        guard !text.isEmpty else { return [] }
        let chars = Array(text)
        var spans: [MarkdownInlineSpan] = []
        var buffer = ""
        var i = 0

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            if case .text(let previous) = spans.last {
                spans[spans.count - 1] = .text(previous + buffer)
            } else {
                spans.append(.text(buffer))
            }
            buffer.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            if chars[i] == "`" {
                let tickCount = countRun(of: "`", in: chars, at: i)
                if let closing = findClosingBackticks(in: chars, from: i + tickCount, count: tickCount) {
                    flushBuffer()
                    let codeText = String(chars[(i + tickCount)..<closing])
                    spans.append(.inlineCode(codeText))
                    i = closing + tickCount
                    continue
                }
            }

            if chars[i] == "!", i + 1 < chars.count, chars[i + 1] == "[",
               let parsed = parseBracketLink(in: chars, openBracketIndex: i + 1) {
                flushBuffer()
                let urlString = parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                spans.append(.inertImageReference(
                    alt: parsed.label,
                    urlString: urlString,
                    host: extractExternalHost(from: urlString)
                ))
                i = parsed.nextIndex
                continue
            }

            if chars[i] == "[", let parsed = parseBracketLink(in: chars, openBracketIndex: i) {
                flushBuffer()
                let urlString = parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                spans.append(.link(
                    label: parsed.label,
                    destination: urlString,
                    host: extractExternalHost(from: urlString),
                    isTrustedLocalRecord: false
                ))
                i = parsed.nextIndex
                continue
            }

            if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "*",
               let closing = findClosingDelimiter("**", in: chars, from: i + 2) {
                flushBuffer()
                spans.append(.strong(String(chars[(i + 2)..<closing])))
                i = closing + 2
                continue
            }

            if chars[i] == "*",
               let closing = findClosingSingleAsterisk(in: chars, from: i + 1) {
                flushBuffer()
                spans.append(.emphasis(String(chars[(i + 1)..<closing])))
                i = closing + 1
                continue
            }

            buffer.append(chars[i])
            i += 1
        }
        flushBuffer()
        return spans
    }

    /// Converts inline Markdown text into clean human-readable plain text distinct from raw Markdown.
    static func stripInlineFormatting(_ text: String) -> String {
        let spans = parseInlineSpans(from: text)
        var out = ""
        for span in spans {
            switch span {
            case .text(let s):
                out.append(s)
            case .emphasis(let s):
                out.append(s)
            case .strong(let s):
                out.append(s)
            case .inlineCode(let s):
                out.append(s)
            case .link(let label, let destination, let host, _):
                if let host, !label.contains(host) {
                    out.append("\(label) (\(host))")
                } else if !label.isEmpty {
                    out.append(label)
                } else {
                    out.append(destination)
                }
            case .inertImageReference(let alt, let urlString, let host):
                if let host {
                    out.append(alt.isEmpty ? "Image (\(host))" : "Image: \(alt) (\(host))")
                } else {
                    out.append(alt.isEmpty ? "Image (\(urlString))" : "Image: \(alt)")
                }
            }
        }
        return out
    }

    /// Extracts an external HTTP/HTTPS host name if present.
    static func extractExternalHost(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        return host
    }

    /// Detects technical LTR tokens (hex offsets, paths, CLI flags, mangled/code symbols)
    /// that require LTR directional isolation inside Arabic RTL text.
    static func detectsTechnicalLTRToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.contains("-[") || trimmed.contains("+[") || trimmed.contains("::") {
            return true
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        for rawToken in tokens {
            let token = String(rawToken).trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<>,;\"'`"))
            guard !token.isEmpty else { continue }
            if isTechnicalToken(token) {
                return true
            }
        }
        return false
    }

    private static func isTechnicalToken(_ token: String) -> Bool {
        // Hex offset or literal: 0x... / 0X...
        if token.count >= 3, (token.hasPrefix("0x") || token.hasPrefix("0X")) {
            let digits = token.dropFirst(2)
            if digits.allSatisfy(\.isHexDigit) {
                return true
            }
        }

        // CLI flag: -arch, --release, -O2
        if token.hasPrefix("--"), token.count >= 3 {
            let rest = token.dropFirst(2)
            if let first = rest.first, first.isASCII, first.isLetter {
                return true
            }
        } else if token.hasPrefix("-"), token.count >= 2 {
            let rest = token.dropFirst(1)
            if let first = rest.first, first.isASCII, first.isLetter {
                return true
            }
        }

        // File path: /usr/lib, ./script, ../parent, ~/path, or segment/segment
        if token.hasPrefix("/") || token.hasPrefix("./") || token.hasPrefix("../") || token.hasPrefix("~/") {
            return token.count >= 2
        }
        if token.contains("/") {
            let parts = token.split(separator: "/")
            if parts.count >= 2,
               parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII } }) {
                return true
            }
        }

        // Swift/ObjC/Mach-O/C symbols & reverse-DNS keys
        if token.hasPrefix("$s") || token.hasPrefix("_OBJC_") || token.hasPrefix("LC_") || token.hasPrefix("_$") {
            return true
        }
        if token.contains("_"), token.allSatisfy({ $0.isASCII }) {
            let parts = token.split(separator: "_")
            if parts.count >= 2 {
                return true
            }
        }
        if token.contains("::") && token.allSatisfy({ $0.isASCII }) {
            return true
        }
        if token.contains("."), token.allSatisfy({ $0.isASCII }) {
            let dotParts = token.split(separator: ".")
            if dotParts.count >= 3, dotParts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }) {
                return true
            }
        }
        // Long hex digest (>= 16 hex chars)
        if token.count >= 16, token.allSatisfy(\.isHexDigit) {
            return true
        }

        return false
    }

    // MARK: - Low-level character helpers

    static func countRun(of target: Character, in chars: [Character], at start: Int) -> Int {
        var i = start
        while i < chars.count && chars[i] == target {
            i += 1
        }
        return i - start
    }

    static func findClosingBackticks(in chars: [Character], from start: Int, count: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                let run = countRun(of: "`", in: chars, at: i)
                if run == count {
                    return i
                }
                i += run
            } else {
                i += 1
            }
        }
        return nil
    }

    private struct ParsedBracketLink {
        let label: String
        let destination: String
        let nextIndex: Int
    }

    private static func parseBracketLink(in chars: [Character], openBracketIndex: Int) -> ParsedBracketLink? {
        guard openBracketIndex < chars.count, chars[openBracketIndex] == "[" else { return nil }
        var i = openBracketIndex + 1
        var bracketDepth = 1
        var labelChars: [Character] = []

        while i < chars.count && bracketDepth > 0 {
            if chars[i] == "\\", i + 1 < chars.count {
                labelChars.append(chars[i + 1])
                i += 2
                continue
            }
            if chars[i] == "[" {
                bracketDepth += 1
                labelChars.append(chars[i])
            } else if chars[i] == "]" {
                bracketDepth -= 1
                if bracketDepth > 0 {
                    labelChars.append(chars[i])
                }
            } else {
                labelChars.append(chars[i])
            }
            i += 1
        }

        guard bracketDepth == 0, i < chars.count, chars[i] == "(" else { return nil }
        i += 1
        var parenDepth = 1
        var destChars: [Character] = []

        while i < chars.count && parenDepth > 0 {
            if chars[i] == "\\", i + 1 < chars.count {
                destChars.append(chars[i + 1])
                i += 2
                continue
            }
            if chars[i] == "(" {
                parenDepth += 1
                destChars.append(chars[i])
            } else if chars[i] == ")" {
                parenDepth -= 1
                if parenDepth > 0 {
                    destChars.append(chars[i])
                }
            } else {
                destChars.append(chars[i])
            }
            i += 1
        }

        guard parenDepth == 0 else { return nil }
        return ParsedBracketLink(
            label: String(labelChars),
            destination: String(destChars),
            nextIndex: i
        )
    }

    private static func findClosingDelimiter(_ delimiter: String, in chars: [Character], from start: Int) -> Int? {
        let delimChars = Array(delimiter)
        guard !delimChars.isEmpty, start < chars.count else { return nil }
        var i = start
        while i + delimChars.count <= chars.count {
            if chars[i] == "`" {
                let run = countRun(of: "`", in: chars, at: i)
                if let closing = findClosingBackticks(in: chars, from: i + run, count: run) {
                    i = closing + run
                    continue
                }
            }
            if Array(chars[i..<(i + delimChars.count)]) == delimChars && i > start {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func findClosingSingleAsterisk(in chars: [Character], from start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                let run = countRun(of: "`", in: chars, at: i)
                if let closing = findClosingBackticks(in: chars, from: i + run, count: run) {
                    i = closing + run
                    continue
                }
            }
            if chars[i] == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    i += 2
                    continue
                }
                if i > start && !chars[i - 1].isWhitespace {
                    return i
                }
            }
            i += 1
        }
        return nil
    }
}
