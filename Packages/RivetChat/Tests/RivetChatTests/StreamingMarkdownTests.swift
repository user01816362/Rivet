import Foundation
import Testing
@testable import RivetChat

@Suite("Streaming Markdown Parser & Syntax Highlighter")
struct StreamingMarkdownTests {
    @Test("Reads headings, paragraphs, nested bullets, and numbered lists in order")
    func readsHeadingsParagraphsAndListsInOrder() {
        let blocks = StreamingMarkdownParser.parse("""
        ## Missing features

        The app has **one** screen
        and no settings.

        - Dark mode
          - with a toggle
        1. First
        2. Second
        7. Preserved number
        """)
        #expect(blocks.map(\.kind) == [
            .heading(level: 2, text: "Missing features"),
            .paragraph("The app has **one** screen\nand no settings."),
            .bullet(text: "Dark mode", indent: 0),
            .bullet(text: "with a toggle", indent: 1),
            .numbered(number: 1, text: "First", indent: 0),
            .numbered(number: 2, text: "Second", indent: 0),
            .numbered(number: 7, text: "Preserved number", indent: 0)
        ])
    }

    @Test("List indentation is capped at maxListIndent == 5")
    func listIndentIsCappedSoDeepNestingStaysOnScreen() {
        let deep = String(repeating: " ", count: 40) + "- far in"
        let blocks = StreamingMarkdownParser.parse(deep)
        #expect(StreamingMarkdownParser.maxListIndent == 5)
        #expect(blocks.map(\.kind) == [.bullet(text: "far in", indent: 5)])
    }

    @Test("Keeps fenced code verbatim even when it looks like Markdown")
    func keepsFencedCodeVerbatimEvenWhenItLooksLikeMarkdown() {
        let source = "Try:\n```swift\n# not a heading\n- not a bullet\n![not](https://example.com/a.png)\n```\nDone"
        let blocks = StreamingMarkdownParser.parse(source)
        #expect(blocks.map(\.kind) == [
            .paragraph("Try:"),
            .code(
                language: "swift",
                code: "# not a heading\n- not a bullet\n![not](https://example.com/a.png)",
                isClosed: true
            ),
            .paragraph("Done")
        ])
    }

    @Test("An unterminated fence remains visible while streaming")
    func unterminatedFenceStillShowsCode() {
        let blocks = StreamingMarkdownParser.parse("```swift\nlet x = 1")
        #expect(blocks.map(\.kind) == [.code(language: "swift", code: "let x = 1", isClosed: false)])
    }

    @Test("Reads quotes, horizontal rules, hashtags without space, and empty input")
    func quotesRulesHashesAndWhitespace() {
        #expect(StreamingMarkdownParser.parse("> note\n> more\n\n---").map(\.kind) == [
            .quote("note\nmore"),
            .rule
        ])
        #expect(StreamingMarkdownParser.parse("#hashtag").map(\.kind) == [.paragraph("#hashtag")])
        #expect(StreamingMarkdownParser.parse(" \n\n\t \n").isEmpty)
    }

    @Test("Tables preserve escaped pipes and pipes inside inline backtick code spans")
    func tablePreservesEscapedAndInlineCodePipes() {
        let markdown = """
        | Expression | Meaning |
        | --- | :--- |
        | `a | b` | bitwise OR \\| mask |
        | ``x | y`` | fallback \\| check |
        """
        let blocks = StreamingMarkdownParser.parse(markdown)
        #expect(blocks.map(\.kind) == [
            .table(
                headers: ["Expression", "Meaning"],
                rows: [
                    ["`a | b`", "bitwise OR | mask"],
                    ["``x | y``", "fallback | check"]
                ]
            )
        ])
    }

    @Test("Malformed table without delimiter row falls back to paragraph")
    func malformedTableFallsBackToParagraph() {
        let blocks = StreamingMarkdownParser.parse("| ColA | ColB |\n| not a delimiter |")
        #expect(blocks.map(\.kind) == [.paragraph("| ColA | ColB |\n| not a delimiter |")])
    }

    @Test("Raw HTML stays inert plain text and remote images become inert non-fetched references")
    func inertRawHTMLAndNonFetchedRemoteImages() {
        let source = """
        <script>alert("xss")</script>

        See ![Build Chart](https://cdn.example.com/chart.png) and `![KeepCode](https://cdn.example.com/raw.png)`.
        """
        let blocks = StreamingMarkdownParser.parse(source)
        #expect(blocks.count == 2)
        #expect(blocks[0].kind == .paragraph("<script>alert(\"xss\")</script>"))

        guard case .paragraph(let secondParagraph) = blocks[1].kind else {
            Issue.record("Expected second block to be a paragraph")
            return
        }
        #expect(!secondParagraph.contains("![Build Chart]"))
        #expect(secondParagraph.contains("[Image: Build Chart (cdn.example.com)](https://cdn.example.com/chart.png)"))
        #expect(secondParagraph.contains("`![KeepCode](https://cdn.example.com/raw.png)`"))

        // Direct inline span check ensures raw image syntax yields inert reference and links stay untrusted.
        let spans = StreamingMarkdownParser.parseInlineSpans(
            from: "![Chart](https://cdn.example.com/a.png) and [Open](https://docs.example.com/guide)"
        )
        #expect(spans.contains(.inertImageReference(
            alt: "Chart",
            urlString: "https://cdn.example.com/a.png",
            host: "cdn.example.com"
        )))
        #expect(spans.contains(.link(
            label: "Open",
            destination: "https://docs.example.com/guide",
            host: "docs.example.com",
            isTrustedLocalRecord: false
        )))
    }

    @Test("Plain text output is cleanly distinct from raw Markdown")
    func plainTextDistinctFromRawMarkdown() {
        let markdown = """
        ## Atlas Size Report

        The binary grew by **1.4 MB** in `libAtlasMath.dylib`. See [Docs](https://developer.apple.com/docs).

        - First item
        """
        let plain = StreamingMarkdownParser.plainText(from: markdown)
        #expect(plain != markdown)
        #expect(!plain.contains("## "))
        #expect(!plain.contains("**"))
        #expect(!plain.contains("`"))
        #expect(plain.contains("Atlas Size Report"))
        #expect(plain.contains("1.4 MB"))
        #expect(plain.contains("libAtlasMath.dylib"))
        #expect(plain.contains("developer.apple.com"))
        #expect(plain.contains("• First item"))
    }

    @Test("Detects technical LTR tokens inside Arabic text")
    func detectsTechnicalLTRTokens() {
        #expect(StreamingMarkdownParser.detectsTechnicalLTRToken("العنوان 0x100004000 في المقطع"))
        #expect(StreamingMarkdownParser.detectsTechnicalLTRToken("المسار Sources/RivetChat/Parser.swift"))
        #expect(StreamingMarkdownParser.detectsTechnicalLTRToken("استخدم --release مع -arch arm64"))
        #expect(StreamingMarkdownParser.detectsTechnicalLTRToken("رمز LC_LOAD_DYLIB أو $s5Rivet"))
        #expect(!StreamingMarkdownParser.detectsTechnicalLTRToken("مرحبا بالعالم هذا نص عربي عادي"))
        #expect(!StreamingMarkdownParser.detectsTechnicalLTRToken("Plain English prose without flags"))
    }

    @Test("Byte-boundary streaming fuzz matches one-shot parsing identically at every split")
    func byteBoundaryStreamingFuzzInvariant() {
        let fixtures: [String] = [
            "## عنوان 🚀\n\nمرحبا **بالعالم** 👨‍👩‍👧‍👦\n\n| A | B |\n| --- | --- |\n| `a | b` | x \\| y |\n\n```swift\n# raw\nlet v = 1\n```\n",
            "Line 1\r\nLine 2\r\n\r\n> quote 1\r\n> quote 2\r\n\r\n---\r\n\r\n3. Third\r\n",
            "<div class=\"raw\">inert</div>\n\n![Logo](https://assets.example.org/logo.png)\n\n```\nunclosed code"
        ]

        for fixture in fixtures {
            let expected = StreamingMarkdownParser.parse(fixture)
            let allBytes = Array(fixture.utf8)

            // 1. Single-byte streaming across every UTF-8 byte boundary (splits Arabic, emoji, CRLF)
            var singleByteState = IncrementalMarkdownState()
            for byte in allBytes {
                singleByteState.append(utf8Bytes: Data([byte]))
            }
            singleByteState.finish()
            #expect(singleByteState.source == fixture)
            #expect(!singleByteState.source.contains("\u{FFFD}"))
            #expect(singleByteState.blocks == expected)

            // 2. Every two-way byte split point k in 1..<allBytes.count
            for splitAt in 1..<allBytes.count {
                var twoPartState = IncrementalMarkdownState()
                twoPartState.append(utf8Bytes: Data(allBytes[0..<splitAt]))
                twoPartState.append(utf8Bytes: Data(allBytes[splitAt..<allBytes.count]))
                twoPartState.finish()
                #expect(twoPartState.source == fixture)
                #expect(twoPartState.blocks == expected)
            }
        }
    }

    @Test("Provisional table header keeps stable block identity while updating revision")
    func provisionalTableHeaderPreservesStableBlockID() {
        var state = IncrementalMarkdownState()
        state.append("## Summary\n\n| Metric | Value |")
        #expect(state.blocks.count == 2)
        let provisionalID = state.blocks[1].id
        let provisionalRevision = state.blocks[1].revision
        #expect(state.blocks[1].kind == .paragraph("| Metric | Value |"))

        state.append("\n| --- | --- |\n| Delta | +42 KB |")
        state.finish()
        #expect(state.blocks.count == 2)
        #expect(state.blocks[1].id == provisionalID)
        #expect(state.blocks[1].revision != provisionalRevision)
        #expect(state.blocks[1].kind == .table(headers: ["Metric", "Value"], rows: [["Delta", "+42 KB"]]))
    }

    @Test("SyntaxHighlightCache highlights supported languages, handles theme switch, and falls back over 64 KiB")
    func syntaxHighlighterCoverageAndFallbacks() async throws {
        let cache = SyntaxHighlightCache()
        let swiftCode = "@MainActor struct Foo { let x = 0x10 // note\n }"
        let light = try await cache.highlight(blockID: "b1", code: swiftCode, language: "swift", appearance: .light)
        let dark = try await cache.highlight(blockID: "b1", code: swiftCode, language: "swift", appearance: .dark)

        #expect(!light.usedPlainTextFallback)
        #expect(light.spans.map(\.text).joined() == swiftCode)
        #expect(light.spans.contains(where: { $0.kind == .attribute && $0.text == "@MainActor" }))
        #expect(light.spans.contains(where: { $0.kind == .keyword && $0.text == "struct" }))
        #expect(light.spans.contains(where: { $0.kind == .number && $0.text == "0x10" }))
        #expect(light.spans.contains(where: { $0.kind == .comment }))
        #expect(light.key != dark.key)
        #expect(await cache.cachedCount == 2)

        let diffCode = "@@ -1,2 +1,2 @@\n-old\n+new\n"
        let diffRes = try await cache.highlight(code: diffCode, language: "diff", appearance: .dark)
        #expect(diffRes.spans.map(\.text).joined() == diffCode)
        #expect(diffRes.spans.contains(where: { $0.kind == .diffAdded }))
        #expect(diffRes.spans.contains(where: { $0.kind == .diffRemoved }))
        #expect(diffRes.spans.contains(where: { $0.kind == .diffHeader }))

        let asmCode = "0x100004000: mov x0, #0x1 ; return"
        let asmRes = try await cache.highlight(code: asmCode, language: "arm64", appearance: .dark)
        #expect(asmRes.spans.map(\.text).joined() == asmCode)
        #expect(asmRes.spans.contains(where: { $0.kind == .keyword && $0.text == "mov" }))
        #expect(asmRes.spans.contains(where: { $0.kind == .typeName && $0.text == "x0" }))

        // Unsupported language => immediate plain-text fallback
        let unknown = try await cache.highlight(code: "plain text", language: "brainfuck", appearance: .light)
        #expect(unknown.usedPlainTextFallback)
        #expect(unknown.spans == [SyntaxTokenSpan(text: "plain text", kind: .plain)])

        // > 64 KiB => immediate plain-text fallback
        let huge = String(repeating: "let a = 1\n", count: 7_000)
        #expect(huge.utf8.count > SyntaxHighlightCache.maxHighlightByteCount)
        let hugeRes = try await cache.highlight(code: huge, language: "swift", appearance: .dark)
        #expect(hugeRes.usedPlainTextFallback)
        #expect(hugeRes.spans == [SyntaxTokenSpan(text: huge, kind: .plain)])
    }
}
