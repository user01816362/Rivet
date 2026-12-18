import Foundation

/// C-family (`swift`, `c`, `objc`) cancellable lexer helpers shared with `SyntaxTokenizer`.
enum SyntaxCLikeTokenizer {
    private static let swiftKeywords: Set<String> = [
        "actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "do", "else", "enum", "extension", "fallthrough", "false",
        "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
        "internal", "is", "isolated", "let", "mutating", "nil", "nonisolated", "open",
        "override", "private", "protocol", "public", "repeat", "rethrows", "return",
        "self", "Self", "sending", "some", "static", "struct", "subscript", "super",
        "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while"
    ]

    private static let cKeywords: Set<String> = [
        "auto", "bool", "break", "case", "char", "const", "continue", "default", "do",
        "double", "else", "enum", "extern", "false", "float", "for", "goto", "if",
        "inline", "int", "long", "nil", "NULL", "register", "restrict", "return",
        "short", "signed", "sizeof", "static", "struct", "switch", "true", "typedef",
        "union", "unsigned", "void", "volatile", "while", "BOOL", "YES", "NO", "id",
        "instancetype", "self", "super", "Class", "SEL", "IMP"
    ]

    static func tokenizeSwift(_ code: String) throws -> [SyntaxTokenSpan] {
        try tokenizeCLike(code, keywords: swiftKeywords, supportsAtAttributes: true, supportsObjCAtKeywords: false)
    }

    static func tokenizeObjectiveC(_ code: String) throws -> [SyntaxTokenSpan] {
        try tokenizeCLike(code, keywords: cKeywords, supportsAtAttributes: false, supportsObjCAtKeywords: true)
    }

    static func tokenizeC(_ code: String) throws -> [SyntaxTokenSpan] {
        try tokenizeCLike(code, keywords: cKeywords, supportsAtAttributes: false, supportsObjCAtKeywords: false)
    }

    static func isIdentStart(_ ch: Character) -> Bool {
        ch == "_" || (ch.isASCII && ch.isLetter)
    }

    static func isIdentContinue(_ ch: Character) -> Bool {
        ch == "_" || (ch.isASCII && (ch.isLetter || ch.isNumber))
    }

    static func appendMerged(_ spans: inout [SyntaxTokenSpan], text: String, kind: SyntaxTokenKind) {
        guard !text.isEmpty else { return }
        if let last = spans.last, last.kind == kind {
            spans[spans.count - 1] = SyntaxTokenSpan(text: last.text + text, kind: kind)
        } else {
            spans.append(SyntaxTokenSpan(text: text, kind: kind))
        }
    }

    private static func tokenizeCLike(
        _ code: String,
        keywords: Set<String>,
        supportsAtAttributes: Bool,
        supportsObjCAtKeywords: Bool
    ) throws -> [SyntaxTokenSpan] {
        let chars = Array(code)
        var spans: [SyntaxTokenSpan] = []
        var i = 0
        var steps = 0

        while i < chars.count {
            steps += 1
            if steps % 256 == 0 { try Task.checkCancellation() }
            let ch = chars[i]

            if ch == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                appendMerged(&spans, text: String(chars[start..<i]), kind: .comment)
                continue
            }

            if ch == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                let start = i
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                i = min(chars.count, i + 2)
                appendMerged(&spans, text: String(chars[start..<i]), kind: .comment)
                continue
            }

            if ch == "#" {
                let start = i
                i += 1
                while i < chars.count && isIdentContinue(chars[i]) { i += 1 }
                appendMerged(&spans, text: String(chars[start..<i]), kind: .directive)
                continue
            }

            if ch == "@" {
                if supportsObjCAtKeywords, i + 1 < chars.count, chars[i + 1] == "\"" {
                    let start = i
                    i += 2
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
                    appendMerged(&spans, text: String(chars[start..<i]), kind: .string)
                    continue
                }
                if supportsAtAttributes || supportsObjCAtKeywords {
                    let start = i
                    i += 1
                    while i < chars.count && isIdentContinue(chars[i]) { i += 1 }
                    let token = String(chars[start..<i])
                    appendMerged(&spans, text: token, kind: supportsObjCAtKeywords ? .keyword : .attribute)
                    continue
                }
            }

            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 2
                    } else if chars[i] == quote {
                        i += 1
                        break
                    } else if chars[i] == "\n" {
                        break
                    } else {
                        i += 1
                    }
                }
                appendMerged(&spans, text: String(chars[start..<i]), kind: .string)
                continue
            }

            if ch.isASCII && ch.isNumber {
                let start = i
                if ch == "0", i + 1 < chars.count, (chars[i + 1] == "x" || chars[i + 1] == "X") {
                    i += 2
                    while i < chars.count && (chars[i].isHexDigit || chars[i] == "_") { i += 1 }
                } else {
                    while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "_") { i += 1 }
                }
                appendMerged(&spans, text: String(chars[start..<i]), kind: .number)
                continue
            }

            if isIdentStart(ch) {
                let start = i
                while i < chars.count && isIdentContinue(chars[i]) { i += 1 }
                let word = String(chars[start..<i])
                let kind: SyntaxTokenKind
                if keywords.contains(word) {
                    kind = .keyword
                } else if let first = word.first, first.isASCII && first.isUppercase, word.count > 1 {
                    kind = .typeName
                } else {
                    kind = .plain
                }
                appendMerged(&spans, text: word, kind: kind)
                continue
            }

            appendMerged(&spans, text: String(ch), kind: .plain)
            i += 1
        }
        return spans
    }
}
