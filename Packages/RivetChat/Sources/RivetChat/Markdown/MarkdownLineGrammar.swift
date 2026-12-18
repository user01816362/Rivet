import Foundation

/// Low-level GFM subset line recognizers and pipe-aware table splitting helpers.
enum MarkdownLineGrammar {
    struct FenceOpening: Sendable {
        let char: Character
        let length: Int
        let language: String?
    }

    static func normalizeLineEndings(_ source: String) -> String {
        guard source.utf8.contains(0x0D) else { return source }
        var out = ""
        out.reserveCapacity(source.count)
        let scalars = Array(source.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "\r" {
                out.append("\n")
                if i + 1 < scalars.count && scalars[i + 1] == "\n" {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                out.unicodeScalars.append(scalars[i])
                i += 1
            }
        }
        return out
    }

    static func parseOpeningFence(_ line: String) -> FenceOpening? {
        let chars = Array(line)
        var idx = 0
        while idx < chars.count && idx < 3 && chars[idx] == " " {
            idx += 1
        }
        guard idx < chars.count, chars[idx] == "`" || chars[idx] == "~" else { return nil }
        let fenceChar = chars[idx]
        var count = 0
        while idx < chars.count && chars[idx] == fenceChar {
            count += 1
            idx += 1
        }
        guard count >= 3 else { return nil }
        let info = String(chars[idx...]).trimmingCharacters(in: .whitespaces)
        if fenceChar == "`" && info.contains("`") {
            return nil
        }
        let firstToken = info.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return FenceOpening(
            char: fenceChar,
            length: count,
            language: firstToken?.isEmpty == false ? firstToken : nil
        )
    }

    static func isClosingFence(_ line: String, char: Character, minLength: Int) -> Bool {
        let chars = Array(line)
        var idx = 0
        while idx < chars.count && idx < 3 && chars[idx] == " " {
            idx += 1
        }
        var count = 0
        while idx < chars.count && chars[idx] == char {
            count += 1
            idx += 1
        }
        guard count >= minLength else { return false }
        while idx < chars.count {
            if chars[idx] != " " && chars[idx] != "\t" {
                return false
            }
            idx += 1
        }
        return true
    }

    static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        let chars = Array(line)
        var idx = 0
        while idx < chars.count && idx < 3 && chars[idx] == " " {
            idx += 1
        }
        var level = 0
        while idx < chars.count && chars[idx] == "#" {
            level += 1
            idx += 1
        }
        guard (1...6).contains(level) else { return nil }
        // Require at least one space/tab (or end of line) so `#hashtag` stays a paragraph
        if idx < chars.count && chars[idx] != " " && chars[idx] != "\t" {
            return nil
        }
        var text = String(chars[idx...]).trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("#") {
            var end = text.endIndex
            while end > text.startIndex && text[text.index(before: end)] == "#" {
                end = text.index(before: end)
            }
            if end == text.startIndex {
                text = ""
            } else if text[text.index(before: end)] == " " || text[text.index(before: end)] == "\t" {
                text = String(text[..<end]).trimmingCharacters(in: .whitespaces)
            }
        }
        return (level, text)
    }

    static func isHorizontalRule(_ line: String) -> Bool {
        let chars = Array(line)
        var idx = 0
        while idx < chars.count && idx < 3 && chars[idx] == " " {
            idx += 1
        }
        guard idx < chars.count else { return false }
        let marker = chars[idx]
        guard marker == "-" || marker == "*" || marker == "_" else { return false }
        var count = 0
        while idx < chars.count {
            if chars[idx] == marker {
                count += 1
            } else if chars[idx] != " " && chars[idx] != "\t" {
                return false
            }
            idx += 1
        }
        return count >= 3
    }

    static func parseQuoteLine(_ line: String) -> String? {
        let chars = Array(line)
        var idx = 0
        while idx < chars.count && idx < 3 && chars[idx] == " " {
            idx += 1
        }
        guard idx < chars.count && chars[idx] == ">" else { return nil }
        idx += 1
        if idx < chars.count && chars[idx] == " " {
            idx += 1
        }
        return String(chars[idx...])
    }

    private static func leadingIndentSpaces(_ chars: [Character]) -> (spaces: Int, index: Int) {
        var spaces = 0
        var idx = 0
        while idx < chars.count {
            if chars[idx] == " " {
                spaces += 1
                idx += 1
            } else if chars[idx] == "\t" {
                spaces += 2
                idx += 1
            } else {
                break
            }
        }
        return (spaces, idx)
    }

    static func parseBullet(_ line: String) -> (text: String, indent: Int)? {
        let chars = Array(line)
        let (spaces, idx) = leadingIndentSpaces(chars)
        guard idx + 1 < chars.count else { return nil }
        let marker = chars[idx]
        guard marker == "-" || marker == "*" || marker == "+" else { return nil }
        guard chars[idx + 1] == " " || chars[idx + 1] == "\t" else { return nil }
        let text = String(chars[(idx + 2)...]).trimmingCharacters(in: .whitespaces)
        return (text, spaces / 2)
    }

    static func parseNumbered(_ line: String) -> (number: Int, text: String, indent: Int)? {
        let chars = Array(line)
        let (spaces, startIdx) = leadingIndentSpaces(chars)
        var idx = startIdx
        var digits = ""
        while idx < chars.count && chars[idx].isASCII && chars[idx].isNumber && digits.count < 9 {
            digits.append(chars[idx])
            idx += 1
        }
        guard !digits.isEmpty, let number = Int(digits) else { return nil }
        guard idx + 1 < chars.count, (chars[idx] == "." || chars[idx] == ")") else { return nil }
        guard chars[idx + 1] == " " || chars[idx + 1] == "\t" else { return nil }
        let text = String(chars[(idx + 2)...]).trimmingCharacters(in: .whitespaces)
        return (number, text, spaces / 2)
    }

    // MARK: - GFM Table Helpers

    static func parseTableHeaderAndDelimiter(headerLine: String, delimiterLine: String) -> [String]? {
        guard hasUnescapedPipeOutsideCode(headerLine) || hasUnescapedPipeOutsideCode(delimiterLine) else {
            return nil
        }
        guard let headers = splitTableRow(headerLine), !headers.isEmpty,
              let delimiters = splitTableRow(delimiterLine), delimiters.count == headers.count else {
            return nil
        }
        if headers.count == 1 && !hasUnescapedPipeOutsideCode(headerLine) {
            return nil
        }
        for cell in delimiters {
            guard isValidDelimiterCell(cell) else { return nil }
        }
        return headers
    }

    private static func isValidDelimiterCell(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return false }
        var body = Substring(s)
        if body.hasPrefix(":") { body = body.dropFirst() }
        if body.hasSuffix(":") { body = body.dropLast() }
        return !body.isEmpty && body.allSatisfy { $0 == "-" }
    }

    static func hasUnescapedPipeOutsideCode(_ line: String) -> Bool {
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "`" {
                let run = MarkdownInlineProcessor.countRun(of: "`", in: chars, at: i)
                if let closing = MarkdownInlineProcessor.findClosingBackticks(in: chars, from: i + run, count: run) {
                    i = closing + run
                    continue
                }
            }
            if chars[i] == "|" {
                return true
            }
            i += 1
        }
        return false
    }

    /// Splits a table row on unescaped pipes outside inline backtick code spans,
    /// preserving escaped pipes (`\|` -> `|`) and pipes inside backticks (`` `a | b` ``).
    static func splitTableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let chars = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var i = 0
        var hadLeadingPipe = false

        if chars[0] == "|" {
            hadLeadingPipe = true
            i = 1
        }

        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                if chars[i + 1] == "|" {
                    current.append("|")
                    i += 2
                    continue
                } else if chars[i + 1] == "\\" {
                    current.append("\\\\")
                    i += 2
                    continue
                }
            }
            if chars[i] == "`" {
                let run = MarkdownInlineProcessor.countRun(of: "`", in: chars, at: i)
                if let closing = MarkdownInlineProcessor.findClosingBackticks(in: chars, from: i + run, count: run) {
                    current.append(contentsOf: chars[i..<(closing + run)])
                    i = closing + run
                    continue
                }
            }
            if chars[i] == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current.removeAll(keepingCapacity: true)
                i += 1
                continue
            }
            current.append(chars[i])
            i += 1
        }

        let trailingTrimmed = current.trimmingCharacters(in: .whitespaces)
        let endedWithUnescapedPipe = endsWithUnescapedPipe(chars)
        if !endedWithUnescapedPipe || !trailingTrimmed.isEmpty {
            cells.append(trailingTrimmed)
        } else if cells.isEmpty && !hadLeadingPipe {
            return nil
        }

        return cells.isEmpty ? nil : cells
    }

    private static func endsWithUnescapedPipe(_ chars: [Character]) -> Bool {
        guard let last = chars.last, last == "|" else { return false }
        var backslashes = 0
        var idx = chars.count - 2
        while idx >= 0 && chars[idx] == "\\" {
            backslashes += 1
            idx -= 1
        }
        return backslashes % 2 == 0
    }
}
