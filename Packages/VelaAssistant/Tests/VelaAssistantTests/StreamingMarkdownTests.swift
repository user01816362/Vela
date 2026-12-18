import Foundation
import Testing
@testable import VelaAssistant

@Suite("Streaming Markdown · Byte-Boundary Identity, GFM Subset, Security & Highlighting")
struct StreamingMarkdownTests {
    @Test("Splitting short fixtures at EVERY single byte boundary matches one-shot blocks, plain text, and verbatim code")
    func byteBoundaryStreamingIdentity() {
        let fixtures: [String] = [
            """
            # Diagnostic Summary

            Reader needs **1 slot** and *0* extra `App IDs`.

            3. Third step
            4. Fourth step

            > Quoted note with `com.example.reader`

            ---

            | Target | Check | Notes |
            | --- | --- | --- |
            | Reader \\| Main | `a | b` | OK |
            | Widget | Missing | Needs ID |

            ```swift
            // # Not a heading, **not bold**, | not | a | table |
            let status = "ok"
            ```
            """,
            """
            مرحبا بالتطبيق **Reader** الإصدار `2.1.0` 👨‍👩‍👧‍👦 🚀 🇸🇦

            - Level 1
              - Level 2
                - Level 3
                  - Level 4
                    - Level 5 capped
                      - Level 6 capped

            Visit [Apple Docs](https://developer.apple.com/documentation/swiftui/text?q=1&x=(a)) now.
            """,
            """
            Unclosed code fence stays verbatim:

            ```json
            {"key": "value", "arabic": "نص"}
            """,
            "Line1\r\n\r\nLine2\r\rLine3\r\n",
        ]

        for fixture in fixtures {
            let bytes = Data(fixture.utf8)
            let oneShotBlocks = StreamingMarkdownEngine.parse(utf8Data: bytes)
            let oneShotPlain = PlainTextExtractor.extract(from: oneShotBlocks)

            // 1. Feed 1 byte at a time across the entire fixture.
            var singleByteEngine = StreamingMarkdownEngine()
            for idx in 0..<bytes.count {
                singleByteEngine.append(utf8Bytes: bytes.subdata(in: idx..<(idx + 1)))
            }
            singleByteEngine.finish()

            #expect(singleByteEngine.blocks == oneShotBlocks)
            #expect(PlainTextExtractor.extract(from: singleByteEngine.blocks) == oneShotPlain)

            // 2. Test EVERY 2-chunk byte split boundary 0...bytes.count.
            for splitAt in 0...bytes.count {
                var splitEngine = StreamingMarkdownEngine()
                if splitAt > 0 {
                    splitEngine.append(utf8Bytes: bytes.subdata(in: 0..<splitAt))
                }
                if splitAt < bytes.count {
                    splitEngine.append(utf8Bytes: bytes.subdata(in: splitAt..<bytes.count))
                }
                splitEngine.finish()
                #expect(splitEngine.blocks == oneShotBlocks)
            }
        }
    }

    @Test("Ordered lists preserve start numbers and bullet lists cap nesting depth strictly at 4")
    func listNumberingAndDepthCap() {
        let md = """
        7. Seventh item
        8. Eighth item

        - Depth 1
          - Depth 2
            - Depth 3
              - Depth 4
                - Depth 5 should cap at 4
                    - Depth 7 should cap at 4
        """
        let blocks = StreamingMarkdownEngine.parse(md)
        #expect(blocks.count == 2)

        guard case .orderedList(let start, let orderedItems) = blocks[0].kind else {
            Issue.record("Expected ordered list")
            return
        }
        #expect(start == 7)
        #expect(orderedItems.map(\.number) == [7, 8])

        guard case .bulletList(let bulletItems) = blocks[1].kind else {
            Issue.record("Expected bullet list")
            return
        }
        #expect(bulletItems.map(\.nestingDepth) == [1, 2, 3, 4, 4, 4])
    }

    @Test("Tables handle escaped pipes, pipes inside inline code, malformed row counts, and stable ID promotion")
    func tablesAndProvisionalHeaderPromotion() {
        var engine = StreamingMarkdownEngine()
        engine.append("Intro\n\n| Name | Expr | Status |\n")
        #expect(engine.blocks.count == 2)
        let provisionalID = engine.blocks[1].id
        if case .paragraph = engine.blocks[1].kind {
            // Expected provisional paragraph before delimiter row arrives.
        } else {
            Issue.record("Expected provisional paragraph before delimiter row")
        }

        engine.append("| --- | --- | --- |\n")
        engine.append("| A \\| B | `x | y` | Done |\n")
        engine.append("| ShortRow |\n")
        engine.append("| Extra | Col | One | Two |\n")
        engine.finish()

        #expect(engine.blocks.count == 2)
        #expect(engine.blocks[1].id == provisionalID)
        guard case .table(let headers, let rows) = engine.blocks[1].kind else {
            Issue.record("Expected table after delimiter row")
            return
        }
        #expect(headers == ["Name", "Expr", "Status"])
        #expect(rows.count == 3)
        #expect(rows[0] == ["A | B", "`x | y`", "Done"])
        #expect(rows[1] == ["ShortRow", "", ""])
        #expect(rows[2] == ["Extra", "Col", "One | Two"])
    }

    @Test("Raw HTML renders as inert text, remote images never auto-fetch, and model links never create privileged actions")
    func securityHTMLImagesAndLinks() {
        let md = """
        <script>alert('xss')</script> and <img src="https://evil.example/track.png">

        ![Screenshot](https://cdn.example.com/pic.png)

        [Delete App](vela://app/00000000-0000-0000-0000-000000000001) and [Run JS](javascript:alert(1)) and [Docs](https://docs.example.org/guide)
        """
        let blocks = StreamingMarkdownEngine.parse(md)
        #expect(blocks.count == 3)

        // Paragraph 1: raw HTML is strictly `.inertHTML`
        guard case .paragraph(let p1) = blocks[0].kind else {
            Issue.record("Expected paragraph 1")
            return
        }
        #expect(p1.contains(.inertHTML("<script>")))
        #expect(p1.contains(.inertHTML("<img src=\"https://evil.example/track.png\">")))

        // Paragraph 2: Markdown image never auto-fetches remote media
        guard case .paragraph(let p2) = blocks[1].kind else {
            Issue.record("Expected paragraph 2")
            return
        }
        #expect(p2.allSatisfy { !$0.requiresRemoteAutoFetch })
        #expect(p2.contains(.link(label: "Image: Screenshot", destination: "https://cdn.example.com/pic.png", host: "cdn.example.com")))

        // Paragraph 3: model-generated vela:// and javascript: links are inert text; https link shows host
        guard case .paragraph(let p3) = blocks[2].kind else {
            Issue.record("Expected paragraph 3")
            return
        }
        #expect(p3.allSatisfy { !$0.isTrustedLocalAction })
        let links = p3.compactMap { inline -> (String, String?)? in
            if case .link(_, let dest, let host) = inline { return (dest, host) }
            return nil
        }
        #expect(links.count == 1)
        #expect(links[0].0 == "https://docs.example.org/guide")
        #expect(links[0].1 == "docs.example.org")
    }

    @Test("Unclosed fenced code stays verbatim and non-executable, and Copy Markdown differs from Copy Plain Text")
    func unclosedCodeFenceAndPlainTextCopyDistinction() throws {
        let md = """
        ## Steps

        Check **signing** and `profile`.

        ```swift
        // **not bold**
        let x = 1
        """
        let blocks = StreamingMarkdownEngine.parse(md)
        let lastBlock = try #require(blocks.last)
        guard case .codeFence(let lang, let code, let isClosed) = lastBlock.kind else {
            Issue.record("Expected codeFence")
            return
        }
        #expect(lang == "swift")
        #expect(!isClosed)
        #expect(code == "// **not bold**\nlet x = 1")
        #expect(!lastBlock.kind.isExecutableAction)

        let plain = PlainTextExtractor.extract(from: blocks)
        #expect(plain != md)
        #expect(!plain.contains("## "))
        #expect(!plain.contains("**signing**"))
        #expect(plain.contains("Check signing and profile."))
        #expect(plain.contains("// **not bold**"))
    }

    @Test("Long streaming document caches completed prefix blocks and only re-parses the tail")
    func longDocumentCachesPrefixBlocks() {
        var engine = StreamingMarkdownEngine()
        for i in 0..<250 {
            engine.append("Paragraph \(i) with **bold** text.\n\n")
        }
        let cachedBeforeTail = engine.cachedPrefixBlockCount
        let parsedBeforeTail = engine.totalTailLinesParsed
        #expect(cachedBeforeTail >= 249)

        // Append 20 incremental deltas to the live tail; only a few tail lines should parse per delta.
        for step in 0..<20 {
            engine.append("token\(step) ")
        }
        engine.finish()

        let tailLinesPerAppend = engine.totalTailLinesParsed - parsedBeforeTail
        #expect(engine.blocks.count == 251)
        #expect(tailLinesPerAppend < 80)
    }

    @Test("SyntaxTokenHighlighter runs off-main, supports theme changes, and falls back safely to plain text")
    func syntaxHighlighterThemeChangeAndFallback() async {
        let highlighter = SyntaxTokenHighlighter()
        let code = "let count = 42 // comment\nlet title = \"Reader\""

        let lightResult = await highlighter.highlight(
            blockID: "code-1",
            language: "swift",
            code: code,
            theme: .light,
            revision: 1
        )
        #expect(!lightResult.usedPlainTextFallback)
        #expect(lightResult.key.theme == .light)
        #expect(lightResult.tokens.contains { $0.kind == .keyword && $0.text == "let" })
        #expect(lightResult.tokens.contains { $0.kind == .comment })
        #expect(lightResult.tokens.contains { $0.kind == .string })

        // Mid-reply theme change produces distinct dark cache key cleanly.
        let darkResult = await highlighter.highlight(
            blockID: "code-1",
            language: "swift",
            code: code,
            theme: .dark,
            revision: 1
        )
        #expect(darkResult.key.theme == .dark)
        #expect(darkResult.key != lightResult.key)
        #expect(await highlighter.cachedResult(for: lightResult.key) != nil)
        #expect(await highlighter.cachedResult(for: darkResult.key) != nil)

        // Unsupported language or oversized block falls back to plain text safely.
        let unknownLang = await highlighter.highlight(
            blockID: "code-2",
            language: "brainfuck",
            code: "+++",
            theme: .light,
            revision: 1
        )
        #expect(unknownLang.usedPlainTextFallback)
        #expect(unknownLang.tokens == [SyntaxToken(kind: .plain, text: "+++")])

        let hugeCode = String(repeating: "a", count: SyntaxTokenHighlighter.maxHighlightCharacters + 100)
        let hugeResult = await highlighter.highlight(
            blockID: "code-3",
            language: "swift",
            code: hugeCode,
            theme: .dark,
            revision: 2
        )
        #expect(hugeResult.usedPlainTextFallback)
    }
}
