import Foundation

/// Pure Swift 6 cancellable lexer for `swift`, `c`, `objc`, `json`, `bash`/`sh`, `diff`, and `hex`/`asm`.
/// Preserves exact character fidelity (`spans.map(\.text).joined() == code`) for every input.
enum SyntaxTokenizer {
    static func canonicalLanguage(for raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "swift":
            return "swift"
        case "c", "h":
            return "c"
        case "objc", "objective-c", "objectivec", "m", "mm":
            return "objc"
        case "json":
            return "json"
        case "bash", "sh", "zsh", "shell":
            return "bash"
        case "diff", "patch":
            return "diff"
        case "hex", "asm", "arm64", "aarch64", "s":
            return "asm"
        default:
            return nil
        }
    }

    static func tokenize(code: String, canonicalLanguage: String) throws -> [SyntaxTokenSpan] {
        switch canonicalLanguage {
        case "diff":
            return try tokenizeDiff(code)
        case "json":
            return try tokenizeJSON(code)
        case "bash":
            return try tokenizeBash(code)
        case "asm":
            return try tokenizeHexOrAsm(code)
        case "swift":
            return try SyntaxCLikeTokenizer.tokenizeSwift(code)
        case "objc":
            return try SyntaxCLikeTokenizer.tokenizeObjectiveC(code)
        case "c":
            return try SyntaxCLikeTokenizer.tokenizeC(code)
        default:
            return [SyntaxTokenSpan(text: code, kind: .plain)]
        }
    }

    private static let bashKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until",
        "case", "esac", "function", "export", "local", "return", "set", "unset", "cd",
        "echo", "printf", "exit", "exec", "source", "readonly"
    ]

    private static let asmOpcodes: Set<String> = [
        "mov", "movz", "movk", "movn", "ldr", "ldp", "str", "stp", "add", "sub", "mul",
        "udiv", "sdiv", "and", "orr", "eor", "lsl", "lsr", "asr", "cmp", "cmn", "tst",
        "b", "bl", "blr", "br", "ret", "cbz", "cbnz", "tbz", "tbnz", "adr", "adrp",
        "nop", "svc", "pacibsp", "autibsp", "b.eq", "b.ne", "b.lt", "b.gt", "b.le", "b.ge"
    ]

    private static func tokenizeDiff(_ code: String) throws -> [SyntaxTokenSpan] {
        var spans: [SyntaxTokenSpan] = []
        let lines = splitPreservingNewlines(code)
        for (idx, line) in lines.enumerated() {
            if idx % 32 == 0 { try Task.checkCancellation() }
            let kind: SyntaxTokenKind
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                kind = .diffHeader
            } else if line.hasPrefix("+") {
                kind = .diffAdded
            } else if line.hasPrefix("-") {
                kind = .diffRemoved
            } else {
                kind = .plain
            }
            SyntaxCLikeTokenizer.appendMerged(&spans, text: line, kind: kind)
        }
        return spans
    }

    private static func tokenizeJSON(_ code: String) throws -> [SyntaxTokenSpan] {
        let chars = Array(code)
        var spans: [SyntaxTokenSpan] = []
        var i = 0
        var steps = 0

        while i < chars.count {
            steps += 1
            if steps % 256 == 0 { try Task.checkCancellation() }
            let ch = chars[i]

            if ch == "\"" {
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 2
                    } else if chars[i] == "\"" {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                var look = i
                while look < chars.count && (chars[look] == " " || chars[look] == "\t") {
                    look += 1
                }
                let isKey = look < chars.count && chars[look] == ":"
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: isKey ? .attribute : .string)
                continue
            }

            if ch == "-" || (ch.isASCII && ch.isNumber) {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E" || chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .number)
                continue
            }

            if ch.isASCII && ch.isLetter {
                let start = i
                while i < chars.count && chars[i].isASCII && chars[i].isLetter {
                    i += 1
                }
                let word = String(chars[start..<i])
                let kind: SyntaxTokenKind = (word == "true" || word == "false" || word == "null") ? .keyword : .plain
                SyntaxCLikeTokenizer.appendMerged(&spans, text: word, kind: kind)
                continue
            }

            SyntaxCLikeTokenizer.appendMerged(&spans, text: String(ch), kind: .plain)
            i += 1
        }
        return spans
    }

    private static func tokenizeBash(_ code: String) throws -> [SyntaxTokenSpan] {
        let chars = Array(code)
        var spans: [SyntaxTokenSpan] = []
        var i = 0
        var steps = 0

        while i < chars.count {
            steps += 1
            if steps % 256 == 0 { try Task.checkCancellation() }
            let ch = chars[i]

            if ch == "#" {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                let text = String(chars[start..<i])
                let kind: SyntaxTokenKind = text.hasPrefix("#!") ? .directive : .comment
                SyntaxCLikeTokenizer.appendMerged(&spans, text: text, kind: kind)
                continue
            }

            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = i
                i += 1
                while i < chars.count {
                    if quote == "\"" && chars[i] == "\\", i + 1 < chars.count {
                        i += 2
                    } else if chars[i] == quote {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .string)
                continue
            }

            if ch == "$" {
                let start = i
                i += 1
                if i < chars.count && chars[i] == "{" {
                    while i < chars.count && chars[i] != "}" { i += 1 }
                    if i < chars.count { i += 1 }
                } else {
                    while i < chars.count && SyntaxCLikeTokenizer.isIdentContinue(chars[i]) { i += 1 }
                }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .attribute)
                continue
            }

            if SyntaxCLikeTokenizer.isIdentStart(ch) {
                let start = i
                while i < chars.count && SyntaxCLikeTokenizer.isIdentContinue(chars[i]) { i += 1 }
                let word = String(chars[start..<i])
                SyntaxCLikeTokenizer.appendMerged(&spans, text: word, kind: bashKeywords.contains(word) ? .keyword : .plain)
                continue
            }

            SyntaxCLikeTokenizer.appendMerged(&spans, text: String(ch), kind: .plain)
            i += 1
        }
        return spans
    }

    private static func tokenizeHexOrAsm(_ code: String) throws -> [SyntaxTokenSpan] {
        let chars = Array(code)
        var spans: [SyntaxTokenSpan] = []
        var i = 0
        var steps = 0

        while i < chars.count {
            steps += 1
            if steps % 256 == 0 { try Task.checkCancellation() }
            let ch = chars[i]

            if ch == ";" || (ch == "/" && i + 1 < chars.count && chars[i + 1] == "/") {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .comment)
                continue
            }

            if ch == "0", i + 1 < chars.count, (chars[i + 1] == "x" || chars[i + 1] == "X") {
                let start = i
                i += 2
                while i < chars.count && chars[i].isHexDigit { i += 1 }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .number)
                continue
            }

            if ch == "#" {
                let start = i
                i += 1
                if i < chars.count && (chars[i] == "-" || chars[i] == "+") { i += 1 }
                while i < chars.count && (chars[i].isHexDigit || chars[i] == "x" || chars[i] == "X") { i += 1 }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .number)
                continue
            }

            if SyntaxCLikeTokenizer.isIdentStart(ch) || ch == "." {
                let start = i
                i += 1
                while i < chars.count && (SyntaxCLikeTokenizer.isIdentContinue(chars[i]) || chars[i] == ".") { i += 1 }
                let word = String(chars[start..<i])
                let lower = word.lowercased()
                let kind: SyntaxTokenKind
                if word.hasPrefix(".") {
                    kind = .directive
                } else if asmOpcodes.contains(lower) {
                    kind = .keyword
                } else if isARM64Register(lower) {
                    kind = .typeName
                } else if word.count >= 2 && word.allSatisfy(\.isHexDigit) {
                    kind = .number
                } else {
                    kind = .plain
                }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: word, kind: kind)
                continue
            }

            if ch.isASCII && ch.isNumber {
                let start = i
                while i < chars.count && chars[i].isHexDigit { i += 1 }
                SyntaxCLikeTokenizer.appendMerged(&spans, text: String(chars[start..<i]), kind: .number)
                continue
            }

            SyntaxCLikeTokenizer.appendMerged(&spans, text: String(ch), kind: .plain)
            i += 1
        }
        return spans
    }

    private static func isARM64Register(_ lower: String) -> Bool {
        if lower == "sp" || lower == "lr" || lower == "fp" || lower == "xzr" || lower == "wzr" {
            return true
        }
        guard lower.count >= 2, let prefix = lower.first,
              (prefix == "x" || prefix == "w" || prefix == "v" || prefix == "q" || prefix == "d" || prefix == "s") else {
            return false
        }
        if let num = Int(lower.dropFirst()), (0...30).contains(num) {
            return true
        }
        return false
    }

    private static func splitPreservingNewlines(_ text: String) -> [String] {
        var result: [String] = []
        var start = text.startIndex
        var idx = start
        while idx < text.endIndex {
            let next = text.index(after: idx)
            if text[idx] == "\n" {
                result.append(String(text[start..<next]))
                start = next
            }
            idx = next
        }
        if start < text.endIndex {
            result.append(String(text[start..<text.endIndex]))
        }
        return result
    }
}
