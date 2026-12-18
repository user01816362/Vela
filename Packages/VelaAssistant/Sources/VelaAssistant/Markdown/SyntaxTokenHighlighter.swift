import CryptoKit
import Foundation

public enum SyntaxTheme: String, Sendable, Codable, Hashable, CaseIterable {
    case light
    case dark
    case lightHighContrast
    case darkHighContrast
}

public enum SyntaxTokenKind: String, Sendable, Codable, Hashable, CaseIterable {
    case plain
    case keyword
    case typeName
    case string
    case number
    case comment
    case attribute
    case punctuation
    case key
}

public struct SyntaxToken: Sendable, Codable, Hashable {
    public let kind: SyntaxTokenKind
    public let text: String

    public init(kind: SyntaxTokenKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct SyntaxHighlightKey: Sendable, Codable, Hashable {
    public let language: String
    public let theme: SyntaxTheme
    public let textHash: String
    public let revision: Int

    public init(language: String, theme: SyntaxTheme, textHash: String, revision: Int) {
        self.language = language
        self.theme = theme
        self.textHash = textHash
        self.revision = revision
    }
}

public struct SyntaxHighlightResult: Sendable, Codable, Hashable {
    public let key: SyntaxHighlightKey
    public let tokens: [SyntaxToken]
    public let usedPlainTextFallback: Bool

    public init(
        key: SyntaxHighlightKey,
        tokens: [SyntaxToken],
        usedPlainTextFallback: Bool
    ) {
        self.key = key
        self.tokens = tokens
        self.usedPlainTextFallback = usedPlainTextFallback
    }
}

/// Cancellable off-main syntax highlighter keyed by language + theme + text hash + revision.
/// Falls back cleanly to plain text for unsupported languages, empty syntax, or oversized blocks.
public actor SyntaxTokenHighlighter {
    public static let maxHighlightCharacters = 24_000
    public static let supportedLanguages: Set<String> = ["swift", "json", "xml", "plist", "diff"]

    private var cache: [SyntaxHighlightKey: SyntaxHighlightResult] = [:]
    private var inFlightTasksByBlockID: [String: Task<SyntaxHighlightResult, Never>] = [:]
    public private(set) var cancelledTaskCount: Int = 0

    public init() {}

    public func highlight(
        blockID: String,
        language: String?,
        code: String,
        theme: SyntaxTheme,
        revision: Int
    ) async -> SyntaxHighlightResult {
        let normalizedLang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let textHash = Self.sha256Hex(code)
        let key = SyntaxHighlightKey(
            language: normalizedLang,
            theme: theme,
            textHash: textHash,
            revision: revision
        )

        if let cached = cache[key] {
            return cached
        }

        if let existingTask = inFlightTasksByBlockID[blockID] {
            existingTask.cancel()
            cancelledTaskCount += 1
        }

        let task = Task.detached(priority: .utility) { () -> SyntaxHighlightResult in
            if Task.isCancelled {
                return SyntaxHighlightResult(
                    key: key,
                    tokens: [SyntaxToken(kind: .plain, text: code)],
                    usedPlainTextFallback: true
                )
            }
            return Self.tokenizeSync(code: code, key: key)
        }

        inFlightTasksByBlockID[blockID] = task
        let result = await task.value
        if !task.isCancelled {
            cache[key] = result
        }
        if inFlightTasksByBlockID[blockID] == task {
            inFlightTasksByBlockID.removeValue(forKey: blockID)
        }
        return result
    }

    public func cancelHighlight(for blockID: String) {
        if let existing = inFlightTasksByBlockID.removeValue(forKey: blockID) {
            existing.cancel()
            cancelledTaskCount += 1
        }
    }

    public func cachedResult(for key: SyntaxHighlightKey) -> SyntaxHighlightResult? {
        cache[key]
    }

    public func clearCache() {
        cache.removeAll()
    }

    public static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func tokenizeSync(code: String, key: SyntaxHighlightKey) -> SyntaxHighlightResult {
        guard !code.isEmpty,
              code.count <= maxHighlightCharacters,
              supportedLanguages.contains(key.language) else {
            return SyntaxHighlightResult(
                key: key,
                tokens: code.isEmpty ? [] : [SyntaxToken(kind: .plain, text: code)],
                usedPlainTextFallback: true
            )
        }

        let tokens: [SyntaxToken]
        switch key.language {
        case "swift":
            tokens = tokenizeSwift(code)
        case "json":
            tokens = tokenizeJSON(code)
        case "xml", "plist":
            tokens = tokenizeXML(code)
        case "diff":
            tokens = tokenizeDiff(code)
        default:
            return SyntaxHighlightResult(
                key: key,
                tokens: [SyntaxToken(kind: .plain, text: code)],
                usedPlainTextFallback: true
            )
        }
        return SyntaxHighlightResult(key: key, tokens: tokens, usedPlainTextFallback: false)
    }

    private static let swiftKeywords: Set<String> = [
        "actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "do", "else", "enum", "extension", "false", "for", "func",
        "guard", "if", "import", "in", "init", "internal", "is", "let", "nil", "nonisolated",
        "private", "protocol", "public", "repeat", "return", "self", "Self", "sending",
        "static", "struct", "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while",
    ]

    private static func tokenizeSwift(_ code: String) -> [SyntaxToken] {
        let chars = Array(code)
        var tokens: [SyntaxToken] = []
        var i = 0
        while i < chars.count {
            if Task.isCancelled { return [SyntaxToken(kind: .plain, text: code)] }
            let ch = chars[i]
            // Line comment
            if ch == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                let start = i
                while i < chars.count, chars[i] != "\n" { i += 1 }
                appendToken(.comment, String(chars[start..<i]), to: &tokens)
                continue
            }
            // String literal
            if ch == "\"" {
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count { i += 2; continue }
                    if chars[i] == "\"" { i += 1; break }
                    i += 1
                }
                appendToken(.string, String(chars[start..<i]), to: &tokens)
                continue
            }
            // Attribute (@MainActor, @Sendable, etc.)
            if ch == "@", i + 1 < chars.count, chars[i + 1].isLetter {
                let start = i
                i += 1
                while i < chars.count, (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                appendToken(.attribute, String(chars[start..<i]), to: &tokens)
                continue
            }
            // Number
            if ch.isASCII && ch.isNumber {
                let start = i
                while i < chars.count, (chars[i].isNumber || chars[i] == "." || chars[i] == "_") { i += 1 }
                appendToken(.number, String(chars[start..<i]), to: &tokens)
                continue
            }
            // Identifier / keyword / type
            if ch.isLetter || ch == "_" {
                let start = i
                while i < chars.count, (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                let word = String(chars[start..<i])
                let kind: SyntaxTokenKind
                if swiftKeywords.contains(word) {
                    kind = .keyword
                } else if let first = word.first, first.isUppercase {
                    kind = .typeName
                } else {
                    kind = .plain
                }
                appendToken(kind, word, to: &tokens)
                continue
            }
            appendToken(.plain, String(ch), to: &tokens)
            i += 1
        }
        return tokens
    }

    private static func tokenizeJSON(_ code: String) -> [SyntaxToken] {
        let chars = Array(code)
        var tokens: [SyntaxToken] = []
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count { i += 2; continue }
                    if chars[i] == "\"" { i += 1; break }
                    i += 1
                }
                let literal = String(chars[start..<i])
                var lookahead = i
                while lookahead < chars.count, chars[lookahead].isWhitespace { lookahead += 1 }
                let isKey = lookahead < chars.count && chars[lookahead] == ":"
                appendToken(isKey ? .key : .string, literal, to: &tokens)
                continue
            }
            if ch.isASCII && (ch.isNumber || (ch == "-" && i + 1 < chars.count && chars[i + 1].isNumber)) {
                let start = i
                i += 1
                while i < chars.count, (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E") {
                    i += 1
                }
                appendToken(.number, String(chars[start..<i]), to: &tokens)
                continue
            }
            if ch.isLetter {
                let start = i
                while i < chars.count, chars[i].isLetter { i += 1 }
                let word = String(chars[start..<i])
                let kind: SyntaxTokenKind = (word == "true" || word == "false" || word == "null") ? .keyword : .plain
                appendToken(kind, word, to: &tokens)
                continue
            }
            appendToken(.plain, String(ch), to: &tokens)
            i += 1
        }
        return tokens
    }

    private static func tokenizeXML(_ code: String) -> [SyntaxToken] {
        let chars = Array(code)
        var tokens: [SyntaxToken] = []
        var i = 0
        while i < chars.count {
            if chars[i] == "<" {
                let start = i
                while i < chars.count, chars[i] != ">" { i += 1 }
                if i < chars.count { i += 1 }
                let tag = String(chars[start..<i])
                let kind: SyntaxTokenKind = tag.hasPrefix("<!--") ? .comment : .keyword
                appendToken(kind, tag, to: &tokens)
                continue
            }
            appendToken(.plain, String(chars[i]), to: &tokens)
            i += 1
        }
        return tokens
    }

    private static func tokenizeDiff(_ code: String) -> [SyntaxToken] {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var tokens: [SyntaxToken] = []
        for (idx, line) in lines.enumerated() {
            let suffix = idx + 1 < lines.count ? "\n" : ""
            let kind: SyntaxTokenKind
            if line.hasPrefix("@@") { kind = .attribute }
            else if line.hasPrefix("+") { kind = .string }
            else if line.hasPrefix("-") { kind = .keyword }
            else { kind = .plain }
            appendToken(kind, line + suffix, to: &tokens)
        }
        return tokens
    }

    private static func appendToken(_ kind: SyntaxTokenKind, _ text: String, to tokens: inout [SyntaxToken]) {
        guard !text.isEmpty else { return }
        if let last = tokens.last, last.kind == kind {
            tokens[tokens.count - 1] = SyntaxToken(kind: kind, text: last.text + text)
        } else {
            tokens.append(SyntaxToken(kind: kind, text: text))
        }
    }
}
