import Foundation

/// Output redirection mode for workspace-bounded shell execution.
enum OutputRedirectionMode: Hashable, Sendable {
    case overwrite
    case append
}

/// Final-stage redirection target (`> path` or `>> path`).
struct OutputRedirection: Hashable, Sendable {
    let mode: OutputRedirectionMode
    let targetPath: String
}

/// Single command invocation within a shell pipeline.
struct CommandStage: Hashable, Sendable {
    let command: String
    let arguments: [String]
}

/// Parsed command line consisting of one or more pipeline stages and optional output redirection.
struct ParsedCommandLine: Hashable, Sendable {
    let stages: [CommandStage]
    let redirection: OutputRedirection?
}

/// Deterministic lexer and parser supporting quotes, backslash escapes, pipes (`|`),
/// and output redirection (`>`, `>>`) without spawning a host shell process.
enum WorkspaceShellParser {
    private enum Token: Equatable {
        case word(String)
        case pipe
        case redirectOverwrite
        case redirectAppend
    }

    static func parse(_ rawInput: String) throws -> ParsedCommandLine {
        let tokens = try tokenize(rawInput)
        guard !tokens.isEmpty else {
            return ParsedCommandLine(stages: [], redirection: nil)
        }

        var stages: [CommandStage] = []
        var currentWords: [String] = []
        var redirection: OutputRedirection?

        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case .word(let value):
                if redirection != nil {
                    throw RivetEnvironmentError.shellSyntaxError(
                        message: "Unexpected argument '\(value)' after output redirection."
                    )
                }
                currentWords.append(value)

            case .pipe:
                if redirection != nil {
                    throw RivetEnvironmentError.shellSyntaxError(
                        message: "Output redirection is only permitted on the final pipeline stage."
                    )
                }
                guard let command = currentWords.first else {
                    throw RivetEnvironmentError.shellSyntaxError(
                        message: "Empty command stage before '|'."
                    )
                }
                stages.append(CommandStage(command: command, arguments: Array(currentWords.dropFirst())))
                currentWords.removeAll(keepingCapacity: true)

            case .redirectOverwrite, .redirectAppend:
                if redirection != nil {
                    throw RivetEnvironmentError.shellSyntaxError(
                        message: "Multiple output redirections are not supported."
                    )
                }
                let nextIndex = index + 1
                guard nextIndex < tokens.count, case .word(let target) = tokens[nextIndex] else {
                    throw RivetEnvironmentError.shellSyntaxError(
                        message: "Missing output file path after redirection operator."
                    )
                }
                let mode: OutputRedirectionMode = (token == .redirectAppend) ? .append : .overwrite
                redirection = OutputRedirection(mode: mode, targetPath: target)
                index = nextIndex
            }
            index += 1
        }

        guard let finalCommand = currentWords.first else {
            throw RivetEnvironmentError.shellSyntaxError(
                message: "Trailing '|' with no following command."
            )
        }
        stages.append(CommandStage(command: finalCommand, arguments: Array(currentWords.dropFirst())))
        return ParsedCommandLine(stages: stages, redirection: redirection)
    }

    // MARK: - Private Tokenizer

    private static func tokenize(_ input: String) throws -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var hasCurrentToken = false

        var inSingleQuotes = false
        var inDoubleQuotes = false

        let chars = Array(input)
        var i = 0

        func flushWordIfNeeded() {
            if hasCurrentToken {
                tokens.append(.word(current))
                current.removeAll(keepingCapacity: true)
                hasCurrentToken = false
            }
        }

        while i < chars.count {
            let ch = chars[i]

            if inSingleQuotes {
                if ch == "'" {
                    inSingleQuotes = false
                } else {
                    current.append(ch)
                }
                i += 1
                continue
            }

            if inDoubleQuotes {
                if ch == "\"" {
                    inDoubleQuotes = false
                    i += 1
                    continue
                }
                if ch == "\\", i + 1 < chars.count {
                    let next = chars[i + 1]
                    switch next {
                    case "\"", "\\":
                        current.append(next)
                    case "n":
                        current.append("\n")
                    case "t":
                        current.append("\t")
                    default:
                        current.append("\\")
                        current.append(next)
                    }
                    i += 2
                    continue
                }
                current.append(ch)
                i += 1
                continue
            }

            // Outside quotes
            if ch.isWhitespace {
                flushWordIfNeeded()
                i += 1
                continue
            }

            if ch == "'" {
                inSingleQuotes = true
                hasCurrentToken = true
                i += 1
                continue
            }

            if ch == "\"" {
                inDoubleQuotes = true
                hasCurrentToken = true
                i += 1
                continue
            }

            if ch == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                // Preserve standalone backslash only if escaping whitespace or shell metacharacters.
                if next.isWhitespace || next == "|" || next == ">" || next == "\"" || next == "'" || next == "\\" {
                    current.append(next)
                    hasCurrentToken = true
                    i += 2
                    continue
                }
                current.append(ch)
                hasCurrentToken = true
                i += 1
                continue
            }

            if ch == "|" {
                flushWordIfNeeded()
                tokens.append(.pipe)
                i += 1
                continue
            }

            if ch == ">" {
                flushWordIfNeeded()
                if i + 1 < chars.count, chars[i + 1] == ">" {
                    tokens.append(.redirectAppend)
                    i += 2
                } else {
                    tokens.append(.redirectOverwrite)
                    i += 1
                }
                continue
            }

            current.append(ch)
            hasCurrentToken = true
            i += 1
        }

        if inSingleQuotes || inDoubleQuotes {
            throw RivetEnvironmentError.shellSyntaxError(message: "Unterminated quote in command line.")
        }

        flushWordIfNeeded()
        return tokens
    }
}
