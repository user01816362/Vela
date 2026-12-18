import Foundation

/// Linear-time inline Markdown parser supporting emphasis, strong, inline code,
/// safe external links, and strictly inert raw HTML.
/// Never auto-fetches remote images and never turns model-generated `vela://`
/// or `javascript:` links into actionable controls.
public enum MarkdownInlineParser: Sendable {
    private static let escapableASCII: Set<Character> = [
        "\\", "*", "_", "[", "]", "(", ")", "`", "|", "<", ">", "#", "-", "~", "!", "+", ".",
    ]

    public static func parse(_ input: String) -> [MarkdownInline] {
        guard !input.isEmpty else { return [] }
        let chars = Array(input)
        var result: [MarkdownInline] = []
        var plainBuffer = ""
        var index = 0

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            if case .text(let existing) = result.last {
                result[result.count - 1] = .text(existing + plainBuffer)
            } else {
                result.append(.text(plainBuffer))
            }
            plainBuffer.removeAll(keepingCapacity: true)
        }

        while index < chars.count {
            let ch = chars[index]

            // 1. Backslash escape
            if ch == "\\", index + 1 < chars.count, escapableASCII.contains(chars[index + 1]) {
                plainBuffer.append(chars[index + 1])
                index += 2
                continue
            }

            // 2. Inline code span (`...` or ``...``)
            if ch == "`" {
                if let (code, nextIdx) = parseInlineCode(chars: chars, start: index) {
                    flushPlain()
                    result.append(.inlineCode(code))
                    index = nextIdx
                    continue
                }
            }

            // 3. Raw HTML tags/comments rendered strictly as inert text
            if ch == "<", let (rawHTML, nextIdx) = parseRawHTML(chars: chars, start: index) {
                flushPlain()
                result.append(.inertHTML(rawHTML))
                index = nextIdx
                continue
            }

            // 4. Markdown image syntax ![alt](url) — NEVER auto-fetches remote images
            if ch == "!", index + 1 < chars.count, chars[index + 1] == "[" {
                if let (inline, nextIdx) = parseLinkOrImage(chars: chars, start: index + 1, isImage: true) {
                    flushPlain()
                    result.append(inline)
                    index = nextIdx
                    continue
                }
            }

            // 5. Markdown link [label](destination)
            if ch == "[" {
                if let (inline, nextIdx) = parseLinkOrImage(chars: chars, start: index, isImage: false) {
                    flushPlain()
                    result.append(inline)
                    index = nextIdx
                    continue
                }
            }

            // 6. Strong (**...** or __...__)
            if (ch == "*" || ch == "_"), index + 1 < chars.count, chars[index + 1] == ch {
                if let (strongText, nextIdx) = parseDelimited(
                    chars: chars,
                    start: index,
                    delimiter: ch,
                    count: 2
                ) {
                    flushPlain()
                    result.append(.strong(strongText))
                    index = nextIdx
                    continue
                }
            }

            // 7. Emphasis (*...* or _..._)
            if ch == "*" || ch == "_" {
                if let (emText, nextIdx) = parseDelimited(
                    chars: chars,
                    start: index,
                    delimiter: ch,
                    count: 1
                ) {
                    flushPlain()
                    result.append(.emphasis(emText))
                    index = nextIdx
                    continue
                }
            }

            plainBuffer.append(ch)
            index += 1
        }

        flushPlain()
        return result
    }

    private static func parseInlineCode(chars: [Character], start: Int) -> (String, Int)? {
        var tickCount = 0
        while start + tickCount < chars.count, chars[start + tickCount] == "`" {
            tickCount += 1
        }
        var cursor = start + tickCount
        while cursor < chars.count {
            if chars[cursor] == "`" {
                var closeCount = 0
                while cursor + closeCount < chars.count, chars[cursor + closeCount] == "`" {
                    closeCount += 1
                }
                if closeCount == tickCount {
                    var content = String(chars[(start + tickCount)..<cursor])
                    if content.count >= 2,
                       content.hasPrefix(" "),
                       content.hasSuffix(" "),
                       content.contains(where: { $0 != " " }) {
                        content = String(content.dropFirst().dropLast())
                    }
                    return (content, cursor + closeCount)
                }
                cursor += closeCount
            } else {
                cursor += 1
            }
        }
        return nil
    }

    private static func parseRawHTML(chars: [Character], start: Int) -> (String, Int)? {
        guard start + 2 < chars.count else { return nil }
        // HTML comment <!-- ... -->
        if start + 3 < chars.count,
           chars[start + 1] == "!",
           chars[start + 2] == "-",
           chars[start + 3] == "-" {
            var cursor = start + 4
            while cursor + 2 < chars.count {
                if chars[cursor] == "-", chars[cursor + 1] == "-", chars[cursor + 2] == ">" {
                    return (String(chars[start...(cursor + 2)]), cursor + 3)
                }
                cursor += 1
            }
            return (String(chars[start...]), chars.count)
        }

        let afterOpen = chars[start + 1]
        let isClosingTag = afterOpen == "/"
        let nameStart = isClosingTag ? start + 2 : start + 1
        guard nameStart < chars.count, chars[nameStart].isLetter else {
            return nil
        }

        var cursor = nameStart
        while cursor < chars.count, chars[cursor] != ">" {
            if chars[cursor] == "<" { return nil }
            cursor += 1
        }
        guard cursor < chars.count, chars[cursor] == ">" else { return nil }
        let raw = String(chars[start...cursor])
        return (raw, cursor + 1)
    }

    private static func parseLinkOrImage(
        chars: [Character],
        start: Int,
        isImage: Bool
    ) -> (MarkdownInline, Int)? {
        var cursor = start + 1
        var bracketDepth = 1
        while cursor < chars.count, bracketDepth > 0 {
            if chars[cursor] == "\\", cursor + 1 < chars.count {
                cursor += 2
                continue
            }
            if chars[cursor] == "[" { bracketDepth += 1 }
            else if chars[cursor] == "]" { bracketDepth -= 1 }
            cursor += 1
        }
        guard bracketDepth == 0 else { return nil }
        let labelEnd = cursor - 1
        guard cursor < chars.count, chars[cursor] == "(" else { return nil }

        let destStart = cursor + 1
        cursor = destStart
        var parenDepth = 1
        while cursor < chars.count, parenDepth > 0 {
            if chars[cursor] == "\\", cursor + 1 < chars.count {
                cursor += 2
                continue
            }
            if chars[cursor] == "(" { parenDepth += 1 }
            else if chars[cursor] == ")" { parenDepth -= 1 }
            cursor += 1
        }
        guard parenDepth == 0 else { return nil }
        let destEnd = cursor - 1

        let label = String(chars[(start + 1)..<labelEnd]).trimmingCharacters(in: .whitespaces)
        var destination = String(chars[destStart..<destEnd]).trimmingCharacters(in: .whitespaces)
        if destination.hasPrefix("<"), destination.hasSuffix(">"), destination.count >= 2 {
            destination = String(destination.dropFirst().dropLast())
        }
        guard !destination.isEmpty else { return nil }

        let lower = destination.lowercased()
        let allowedExternal = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        if allowedExternal {
            let host = URLComponents(string: destination)?.host?.lowercased()
            let displayLabel: String
            if isImage {
                displayLabel = label.isEmpty ? "Image" : "Image: \(label)"
            } else {
                displayLabel = label.isEmpty ? destination : label
            }
            return (.link(label: displayLabel, destination: destination, host: host), cursor)
        }

        // Reject javascript:, data:, file:, vbscript:, and model-generated vela:// links
        // as non-executable inert text so no privileged app action can ever be synthesized.
        let safeFallback = label.isEmpty ? destination : "\(label) (\(destination))"
        return (.text(safeFallback), cursor)
    }

    private static func parseDelimited(
        chars: [Character],
        start: Int,
        delimiter: Character,
        count: Int
    ) -> (String, Int)? {
        if delimiter == "_", start > 0, isWordChar(chars[start - 1]) {
            return nil
        }
        let contentStart = start + count
        guard contentStart < chars.count, !chars[contentStart].isWhitespace else {
            return nil
        }

        var cursor = contentStart
        while cursor + count - 1 < chars.count {
            if chars[cursor] == "\\", cursor + 1 < chars.count {
                cursor += 2
                continue
            }
            if chars[cursor] == "`" {
                if let (_, nextIdx) = parseInlineCode(chars: chars, start: cursor) {
                    cursor = nextIdx
                    continue
                }
            }
            var matched = true
            for offset in 0..<count where chars[cursor + offset] != delimiter {
                matched = false
                break
            }
            if matched {
                let beforeClose = chars[cursor - 1]
                let afterCloseIdx = cursor + count
                let wordBoundaryOK = delimiter != "_"
                    || afterCloseIdx >= chars.count
                    || !isWordChar(chars[afterCloseIdx])
                if !beforeClose.isWhitespace && wordBoundaryOK && cursor > contentStart {
                    return (String(chars[contentStart..<cursor]), afterCloseIdx)
                }
            }
            cursor += 1
        }
        return nil
    }

    private static func isWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }
}
