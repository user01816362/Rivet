import Foundation

extension PermissionPolicyEngine {
    /// Inspects a shell command string for output redirection (`>` / `>>`) or destructive/mutating
    /// commands (`rm`, `mv`, `touch`, `mkdir`, `chmod`, `truncate`, `tee`, `cp` destination)
    /// targeting immutable `Originals/`.
    static func commandMutatesOriginals(_ command: String) -> Bool {
        let chars = Array(command)
        var idx = 0
        while idx < chars.count {
            if chars[idx] == ">" {
                idx += 1
                while idx < chars.count && (chars[idx] == ">" || chars[idx] == "|" || chars[idx] == "&") {
                    idx += 1
                }
                while idx < chars.count && chars[idx].isWhitespace {
                    idx += 1
                }
                let target = extractShellToken(from: chars, startingAt: &idx)
                if isOriginalsShellTarget(target) {
                    return true
                }
                continue
            }
            idx += 1
        }

        // Also check chained commands for destructive operations targeting Originals/.
        let segments = splitShellSegments(command)
        for segment in segments {
            let tokens = tokenizeShellSegment(segment)
            guard let cmd = tokens.first?.lowercased() else { continue }
            let operands = tokens.dropFirst().filter { !$0.hasPrefix("-") }
            switch cmd {
            case "rm", "rmdir", "mv", "touch", "mkdir", "chmod", "truncate", "tee":
                if operands.contains(where: isOriginalsShellTarget) {
                    return true
                }
            case "cp":
                if let dest = operands.last, operands.count >= 2, isOriginalsShellTarget(dest) {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    // MARK: - Private Shell Tokenization Helpers

    private static func isOriginalsShellTarget(_ rawToken: String) -> Bool {
        var cleaned = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if (cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"")) || (cleaned.hasPrefix("'") && cleaned.hasSuffix("'")) {
            if cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
        }
        while cleaned.hasPrefix("/") || cleaned.hasPrefix("./") {
            if cleaned.hasPrefix("./") {
                cleaned.removeFirst(2)
            } else {
                cleaned.removeFirst()
            }
        }
        let lowered = cleaned.lowercased()
        return lowered == "originals"
            || lowered.hasPrefix("originals/")
            || lowered.contains("/originals/")
            || lowered.hasSuffix("/originals")
    }

    private static func extractShellToken(from chars: [Character], startingAt idx: inout Int) -> String {
        guard idx < chars.count else { return "" }
        var out: [Character] = []
        var quote: Character?
        while idx < chars.count {
            let ch = chars[idx]
            if let q = quote {
                out.append(ch)
                idx += 1
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                out.append(ch)
                idx += 1
            } else if ch.isWhitespace || ch == ";" || ch == "|" || ch == "&" || ch == ">" || ch == "<" {
                break
            } else {
                out.append(ch)
                idx += 1
            }
        }
        return String(out)
    }

    private static func splitShellSegments(_ command: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var quote: Character?
        for ch in command {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
            } else if ch == ";" || ch == "|" || ch == "&" || ch == "\n" {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    segments.append(current)
                }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            segments.append(current)
        }
        return segments
    }

    private static func tokenizeShellSegment(_ segment: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for ch in segment {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch == ">" || ch == "<" {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                break
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
