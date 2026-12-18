import Foundation

/// Incremental streaming accumulator that retains exact source text, assembles complete UTF-8
/// code points across arbitrary byte boundaries, caches finalized blocks, and guarantees that
/// splitting input at any byte boundary yields the exact same final `[MarkdownBlock]` as one-shot parsing.
public struct IncrementalMarkdownState: Codable, Hashable, Sendable {
    public private(set) var source: String
    public private(set) var blocks: [MarkdownBlock]
    public private(set) var committedBlockCount: Int
    public private(set) var isFinished: Bool

    private var pendingUTF8: [UInt8]
    private var tailSource: String

    public init() {
        self.source = ""
        self.blocks = []
        self.committedBlockCount = 0
        self.isFinished = false
        self.pendingUTF8 = []
        self.tailSource = ""
    }

    /// Appends a UTF-8 byte chunk that may split multi-byte characters (such as Arabic or emoji)
    /// or CRLF sequences at any byte boundary.
    public mutating func append(utf8Bytes data: Data) {
        guard !data.isEmpty else { return }
        isFinished = false
        let bytes = Array(data)
        pendingUTF8.append(contentsOf: bytes)

        let completeByteCount = Self.completeUTF8PrefixLength(in: pendingUTF8)
        guard completeByteCount > 0 else { return }

        let decoded = String(decoding: pendingUTF8[0..<completeByteCount], as: UTF8.self)
        pendingUTF8.removeFirst(completeByteCount)
        appendDecodedText(decoded)
    }

    /// Appends a complete Unicode string delta and updates only the changing tail.
    public mutating func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        isFinished = false
        if !pendingUTF8.isEmpty {
            append(utf8Bytes: Data(delta.utf8))
            return
        }
        appendDecodedText(delta)
    }

    /// Finalizes the stream, flushing any trailing incomplete UTF-8 bytes safely.
    public mutating func finish() {
        if !pendingUTF8.isEmpty {
            let decoded = String(decoding: pendingUTF8, as: UTF8.self)
            pendingUTF8.removeAll()
            appendDecodedText(decoded)
        }
        isFinished = true
        reparseTail()
    }

    private mutating func appendDecodedText(_ text: String) {
        source.append(text)
        tailSource.append(text)
        commitStablePrefixIfAvailable()
        reparseTail()
    }

    private mutating func commitStablePrefixIfAvailable() {
        guard let splitIndex = Self.findSafeCommitSplitIndex(in: tailSource) else {
            return
        }
        let stablePrefix = String(tailSource[..<splitIndex])
        let remainder = String(tailSource[splitIndex...])
        let newlyCommittedKinds = StreamingMarkdownParser.parseKinds(from: stablePrefix)

        // Drop only the live tail slice in place so committed blocks are never copied.
        if blocks.count > committedBlockCount {
            blocks.removeSubrange(committedBlockCount..<blocks.count)
        }
        let baseIndex = committedBlockCount
        blocks.reserveCapacity(baseIndex + newlyCommittedKinds.count)
        for (offset, kind) in newlyCommittedKinds.enumerated() {
            let index = baseIndex + offset
            blocks.append(MarkdownBlock(
                id: "block-\(index)",
                revision: MarkdownBlock.contentRevision(for: kind),
                kind: kind
            ))
        }
        committedBlockCount = blocks.count
        tailSource = remainder
    }

    private mutating func reparseTail() {
        let tailKinds = StreamingMarkdownParser.parseKinds(from: tailSource)
        let baseIndex = committedBlockCount
        let newTotal = baseIndex + tailKinds.count

        // Update only the mutable tail slice in place without copying `blocks[0..<committedBlockCount]`.
        let existingTailCount = blocks.count - baseIndex
        let sharedCount = min(existingTailCount, tailKinds.count)
        for offset in 0..<sharedCount {
            let index = baseIndex + offset
            let kind = tailKinds[offset]
            let revision = MarkdownBlock.contentRevision(for: kind)
            if blocks[index].revision != revision || blocks[index].kind != kind {
                blocks[index] = MarkdownBlock(id: "block-\(index)", revision: revision, kind: kind)
            }
        }
        if existingTailCount > tailKinds.count {
            blocks.removeSubrange(newTotal..<blocks.count)
        } else if tailKinds.count > existingTailCount {
            blocks.reserveCapacity(newTotal)
            for offset in existingTailCount..<tailKinds.count {
                let index = baseIndex + offset
                let kind = tailKinds[offset]
                blocks.append(MarkdownBlock(
                    id: "block-\(index)",
                    revision: MarkdownBlock.contentRevision(for: kind),
                    kind: kind
                ))
            }
        }
    }

    /// Finds the byte count of the longest prefix that does not end mid-UTF-8 scalar.
    private static func completeUTF8PrefixLength(in bytes: [UInt8]) -> Int {
        guard !bytes.isEmpty else { return 0 }
        let count = bytes.count
        let maxLookback = min(3, count)

        for back in 1...maxLookback {
            let idx = count - back
            let lead = bytes[idx]
            if (lead & 0xC0) == 0x80 {
                continue
            }
            let expectedLength: Int
            if (lead & 0x80) == 0x00 {
                expectedLength = 1
            } else if (lead & 0xE0) == 0xC0 {
                expectedLength = 2
            } else if (lead & 0xF0) == 0xE0 {
                expectedLength = 3
            } else if (lead & 0xF8) == 0xF0 {
                expectedLength = 4
            } else {
                return count
            }

            if back < expectedLength {
                let allContinuations = ((idx + 1)..<count).allSatisfy { (bytes[$0] & 0xC0) == 0x80 }
                if allContinuations {
                    return idx
                }
            }
            return count
        }

        return count
    }

    /// Finds a boundary immediately after a terminated blank line (`\n`, `\r\n`, or confirmed standalone `\r`)
    /// outside any open code fence by scanning Unicode scalars directly (avoiding Swift's CRLF grapheme-cluster
    /// pitfall while preserving strict byte-boundary invariance for trailing `\r`).
    private static func findSafeCommitSplitIndex(in text: String) -> String.Index? {
        guard !text.isEmpty else { return nil }
        let scalars = text.unicodeScalars
        var openFenceChar: Character?
        var openFenceLength = 0
        var lastSafeIndex: String.Index?
        var lineStart = scalars.startIndex
        var cursor = scalars.startIndex

        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            let nextAfterCursor = scalars.index(after: cursor)

            let lineEnd: String.UnicodeScalarView.Index
            let nextLineStart: String.UnicodeScalarView.Index

            if scalar == "\n" {
                lineEnd = cursor
                nextLineStart = nextAfterCursor
            } else if scalar == "\r" {
                // Defer a trailing `\r` at the end of the current buffer because the next chunk
                // may start with `\n` to complete a single CRLF line ending.
                if nextAfterCursor == scalars.endIndex {
                    break
                }
                lineEnd = cursor
                if scalars[nextAfterCursor] == "\n" {
                    nextLineStart = scalars.index(after: nextAfterCursor)
                } else {
                    nextLineStart = nextAfterCursor
                }
            } else {
                cursor = nextAfterCursor
                continue
            }

            let line = String(scalars[lineStart..<lineEnd])
            if let fence = openFenceChar {
                if MarkdownLineGrammar.isClosingFence(line, char: fence, minLength: openFenceLength) {
                    openFenceChar = nil
                    openFenceLength = 0
                }
            } else if let opened = MarkdownLineGrammar.parseOpeningFence(line) {
                openFenceChar = opened.char
                openFenceLength = opened.length
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                lastSafeIndex = nextLineStart
            }

            lineStart = nextLineStart
            cursor = nextLineStart
        }

        return lastSafeIndex
    }
}

/// Streaming-safe GFM subset Markdown parser with byte-boundary invariance,
/// inert raw HTML/remote images, distinct plain-text rendering, and LTR token detection.
public enum StreamingMarkdownParser {
    /// Caps visual list indentation so deep nesting stays readable on compact screens.
    public static let maxListIndent: Int = 5

    /// One-shot parse returning stable `MarkdownBlock` values.
    public static func parse(_ source: String) -> [MarkdownBlock] {
        let kinds = parseKinds(from: source)
        return kinds.enumerated().map { index, kind in
            MarkdownBlock(
                id: "block-\(index)",
                revision: MarkdownBlock.contentRevision(for: kind),
                kind: kind
            )
        }
    }

    /// Parses inline spans for a block's text safely (inert HTML, no auto-fetched remote images).
    public static func parseInlineSpans(from text: String) -> [MarkdownInlineSpan] {
        MarkdownInlineProcessor.parseInlineSpans(from: text)
    }

    /// Produces human-readable plain text distinct from raw Markdown ("Copy Plain Text" vs "Copy Markdown").
    public static func plainText(from source: String) -> String {
        let blocks = parse(source)
        var rendered: [String] = []
        rendered.reserveCapacity(blocks.count)

        for block in blocks {
            switch block.kind {
            case .heading(_, let text):
                rendered.append(MarkdownInlineProcessor.stripInlineFormatting(text))
            case .paragraph(let text):
                rendered.append(MarkdownInlineProcessor.stripInlineFormatting(text))
            case .bullet(let text, let indent):
                let pad = String(repeating: "  ", count: indent)
                rendered.append("\(pad)• \(MarkdownInlineProcessor.stripInlineFormatting(text))")
            case .numbered(let number, let text, let indent):
                let pad = String(repeating: "  ", count: indent)
                rendered.append("\(pad)\(number). \(MarkdownInlineProcessor.stripInlineFormatting(text))")
            case .quote(let text):
                rendered.append(MarkdownInlineProcessor.stripInlineFormatting(text))
            case .rule:
                rendered.append("────────")
            case .code(_, let code, _):
                rendered.append(code)
            case .table(let headers, let rows):
                var tableLines: [String] = []
                tableLines.append(headers.map { MarkdownInlineProcessor.stripInlineFormatting($0) }.joined(separator: " | "))
                for row in rows {
                    tableLines.append(row.map { MarkdownInlineProcessor.stripInlineFormatting($0) }.joined(separator: " | "))
                }
                rendered.append(tableLines.joined(separator: "\n"))
            }
        }
        return rendered.joined(separator: "\n\n")
    }

    /// Detects technical LTR tokens (hex offsets, paths, CLI flags, symbols) inside text.
    public static func detectsTechnicalLTRToken(_ text: String) -> Bool {
        MarkdownInlineProcessor.detectsTechnicalLTRToken(text)
    }

    // MARK: - Block grammar

    static func parseKinds(from source: String) -> [MarkdownBlockKind] {
        let normalized = MarkdownLineGrammar.normalizeLineEndings(source)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var blocks: [MarkdownBlockKind] = []
        var paragraphLines: [String] = []
        var i = 0

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: "\n")
            blocks.append(.paragraph(MarkdownInlineProcessor.neutralizeRemoteImages(in: joined)))
            paragraphLines.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if let fence = MarkdownLineGrammar.parseOpeningFence(line) {
                flushParagraph()
                var codeLines: [String] = []
                var closed = false
                i += 1
                while i < lines.count {
                    if MarkdownLineGrammar.isClosingFence(lines[i], char: fence.char, minLength: fence.length) {
                        closed = true
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.code(
                    language: fence.language,
                    code: codeLines.joined(separator: "\n"),
                    isClosed: closed
                ))
                continue
            }

            if let heading = MarkdownLineGrammar.parseHeading(line) {
                flushParagraph()
                blocks.append(.heading(
                    level: heading.level,
                    text: MarkdownInlineProcessor.neutralizeRemoteImages(in: heading.text)
                ))
                i += 1
                continue
            }

            if MarkdownLineGrammar.isHorizontalRule(line) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            if let firstQuote = MarkdownLineGrammar.parseQuoteLine(line) {
                flushParagraph()
                var quoteLines = [firstQuote]
                i += 1
                while i < lines.count, let nextQuote = MarkdownLineGrammar.parseQuoteLine(lines[i]) {
                    quoteLines.append(nextQuote)
                    i += 1
                }
                let joined = quoteLines.joined(separator: "\n")
                blocks.append(.quote(MarkdownInlineProcessor.neutralizeRemoteImages(in: joined)))
                continue
            }

            if i + 1 < lines.count,
               let headers = MarkdownLineGrammar.parseTableHeaderAndDelimiter(
                   headerLine: line,
                   delimiterLine: lines[i + 1]
               ) {
                flushParagraph()
                let cleanHeaders = headers.map { MarkdownInlineProcessor.neutralizeRemoteImages(in: $0) }
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let rowLine = lines[i]
                    if rowLine.trimmingCharacters(in: .whitespaces).isEmpty
                        || MarkdownLineGrammar.parseOpeningFence(rowLine) != nil
                        || MarkdownLineGrammar.parseHeading(rowLine) != nil
                        || MarkdownLineGrammar.isHorizontalRule(rowLine)
                        || MarkdownLineGrammar.parseQuoteLine(rowLine) != nil
                        || MarkdownLineGrammar.parseBullet(rowLine) != nil
                        || MarkdownLineGrammar.parseNumbered(rowLine) != nil {
                        break
                    }
                    guard MarkdownLineGrammar.hasUnescapedPipeOutsideCode(rowLine),
                          let rawCells = MarkdownLineGrammar.splitTableRow(rowLine) else {
                        break
                    }
                    var normalizedRow = rawCells.map { MarkdownInlineProcessor.neutralizeRemoteImages(in: $0) }
                    if normalizedRow.count < cleanHeaders.count {
                        normalizedRow.append(
                            contentsOf: Array(repeating: "", count: cleanHeaders.count - normalizedRow.count)
                        )
                    } else if normalizedRow.count > cleanHeaders.count {
                        normalizedRow = Array(normalizedRow.prefix(cleanHeaders.count))
                    }
                    rows.append(normalizedRow)
                    i += 1
                }
                blocks.append(.table(headers: cleanHeaders, rows: rows))
                continue
            }

            if let bullet = MarkdownLineGrammar.parseBullet(line) {
                flushParagraph()
                blocks.append(.bullet(
                    text: MarkdownInlineProcessor.neutralizeRemoteImages(in: bullet.text),
                    indent: min(bullet.indent, maxListIndent)
                ))
                i += 1
                continue
            }

            if let numbered = MarkdownLineGrammar.parseNumbered(line) {
                flushParagraph()
                blocks.append(.numbered(
                    number: numbered.number,
                    text: MarkdownInlineProcessor.neutralizeRemoteImages(in: numbered.text),
                    indent: min(numbered.indent, maxListIndent)
                ))
                i += 1
                continue
            }

            paragraphLines.append(line)
            i += 1
        }

        flushParagraph()
        return blocks
    }
}
