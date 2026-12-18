import Foundation

/// Incrementally decodes arbitrary UTF-8 byte chunks without splitting multi-byte
/// Arabic characters, emoji, or ZWJ sequences across network frames, and normalizes
/// CRLF line endings identically across chunk boundaries.
public struct UTF8StreamDecoder: Sendable {
    private var pendingBytes: [UInt8] = []
    private var pendingCarriageReturn: Bool = false

    public init() {}

    public mutating func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        pendingBytes.append(contentsOf: data)
        let completePrefixLength = completeUTF8PrefixLength(in: pendingBytes)
        guard completePrefixLength > 0 else { return "" }

        let slice = Array(pendingBytes[0..<completePrefixLength])
        pendingBytes.removeFirst(completePrefixLength)
        let decoded = String(decoding: slice, as: UTF8.self)
        return normalizeLineEndings(decoded, isFinal: false)
    }

    public mutating func finish() -> String {
        var output = ""
        if !pendingBytes.isEmpty {
            let decoded = String(decoding: pendingBytes, as: UTF8.self)
            pendingBytes.removeAll(keepingCapacity: false)
            output += normalizeLineEndings(decoded, isFinal: true)
        } else if pendingCarriageReturn {
            pendingCarriageReturn = false
            output += "\n"
        }
        return output
    }

    public mutating func reset() {
        pendingBytes.removeAll(keepingCapacity: false)
        pendingCarriageReturn = false
    }

    private func completeUTF8PrefixLength(in bytes: [UInt8]) -> Int {
        guard !bytes.isEmpty else { return 0 }
        let count = bytes.count
        // Inspect up to the last 3 bytes to see if an incomplete valid multi-byte sequence trails.
        let searchStart = max(0, count - 3)
        for leadIdx in stride(from: count - 1, through: searchStart, by: -1) {
            let lead = bytes[leadIdx]
            if lead < 0x80 {
                // ASCII byte terminates any prior sequence.
                return count
            }
            if (lead & 0xC0) == 0x80 {
                // Continuation byte — keep scanning left for its leading byte.
                continue
            }
            let expectedLength: Int
            if lead >= 0xC2 && lead <= 0xDF {
                expectedLength = 2
            } else if lead >= 0xE0 && lead <= 0xEF {
                expectedLength = 3
            } else if lead >= 0xF0 && lead <= 0xF4 {
                expectedLength = 4
            } else {
                // Invalid leading byte; flush it so UTF-8 decoder emits U+FFFD cleanly.
                return count
            }

            let available = count - leadIdx
            if available < expectedLength {
                let trailingContinuationsValid = ((leadIdx + 1)..<count).allSatisfy {
                    (bytes[$0] & 0xC0) == 0x80
                }
                if trailingContinuationsValid {
                    return leadIdx
                }
            }
            return count
        }
        return count
    }

    private mutating func normalizeLineEndings(_ chunk: String, isFinal: Bool) -> String {
        var result = ""
        result.reserveCapacity(chunk.count + 1)
        var iterator = chunk.unicodeScalars.makeIterator()

        if pendingCarriageReturn {
            pendingCarriageReturn = false
            if let first = iterator.next() {
                if first == "\n" {
                    result.append("\n")
                } else if first == "\r" {
                    result.append("\n")
                    pendingCarriageReturn = true
                } else {
                    result.append("\n")
                    result.unicodeScalars.append(first)
                }
            } else if isFinal {
                result.append("\n")
                return result
            } else {
                pendingCarriageReturn = true
                return ""
            }
        }

        while let scalar = iterator.next() {
            if scalar == "\r" {
                if pendingCarriageReturn {
                    result.append("\n")
                }
                pendingCarriageReturn = true
            } else if pendingCarriageReturn {
                pendingCarriageReturn = false
                if scalar == "\n" {
                    result.append("\n")
                } else {
                    result.append("\n")
                    result.unicodeScalars.append(scalar)
                }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }

        if isFinal && pendingCarriageReturn {
            pendingCarriageReturn = false
            result.append("\n")
        }
        return result
    }
}

/// Incremental streaming Markdown parser guaranteeing byte-boundary streaming identity
/// and O(tail) prefix caching of completed blocks.
public struct StreamingMarkdownEngine: Sendable {
    public private(set) var rawSource: String = ""
    public private(set) var blocks: [MarkdownBlock] = []
    public private(set) var cachedPrefixBlockCount: Int = 0
    public private(set) var totalTailLinesParsed: Int = 0

    private var utf8Decoder = UTF8StreamDecoder()
    private var normalizedSource: String = ""
    private var committedBlocks: [MarkdownBlock] = []
    private var committedLineCount: Int = 0

    public init() {}

    public mutating func append(utf8Bytes data: Data) {
        let chunk = utf8Decoder.decode(data)
        guard !chunk.isEmpty else { return }
        rawSource += chunk
        normalizedSource += chunk
        reparseTail()
    }

    public mutating func append(_ textChunk: String) {
        append(utf8Bytes: Data(textChunk.utf8))
    }

    public mutating func finish() {
        let trailing = utf8Decoder.finish()
        if !trailing.isEmpty {
            rawSource += trailing
            normalizedSource += trailing
        }
        reparseTail()
    }

    public mutating func reset() {
        rawSource = ""
        normalizedSource = ""
        blocks = []
        committedBlocks = []
        committedLineCount = 0
        cachedPrefixBlockCount = 0
        totalTailLinesParsed = 0
        utf8Decoder.reset()
    }

    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        var engine = StreamingMarkdownEngine()
        engine.append(markdown)
        engine.finish()
        return engine.blocks
    }

    public static func parse(utf8Data: Data) -> [MarkdownBlock] {
        var engine = StreamingMarkdownEngine()
        engine.append(utf8Bytes: utf8Data)
        engine.finish()
        return engine.blocks
    }

    private mutating func reparseTail() {
        guard !normalizedSource.isEmpty else {
            blocks = []
            return
        }
        let allLines = normalizedSource
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let clampedStart = min(committedLineCount, allLines.count)
        let tailLines = Array(allLines[clampedStart...])
        totalTailLinesParsed += tailLines.count

        let parsedUnits = MarkdownBlockParser.parseUnits(
            lines: tailLines,
            idPrefix: "block",
            baseBlockIndex: committedBlocks.count
        )
        var lastCommittableIndex: Int?
        for (idx, unit) in parsedUnits.enumerated() {
            if unit.isOpenFence { break }
            // A block prefix through `idx` is mathematically immutable once a terminated
            // blank line follows it outside an open code fence (`endLine + 1 < tailLines.count`
            // proves the blank line already ended with '\n').
            let followedByTerminatedBlankLine = unit.endLine < tailLines.count
                && tailLines[unit.endLine].trimmingCharacters(in: .whitespaces).isEmpty
                && (unit.endLine + 1) < tailLines.count
            if followedByTerminatedBlankLine {
                lastCommittableIndex = idx
            }
        }

        let newlyCommittedCount = lastCommittableIndex.map { $0 + 1 } ?? 0
        if let commitThrough = lastCommittableIndex {
            for idx in 0...commitThrough {
                let unit = parsedUnits[idx]
                let globalIndex = committedBlocks.count
                committedBlocks.append(MarkdownBlock(
                    id: "block-\(globalIndex)",
                    revision: MarkdownBlock.computeDeterministicRevision(for: unit.kind),
                    kind: unit.kind
                ))
            }
            committedLineCount += parsedUnits[commitThrough].endLine + 1
            cachedPrefixBlockCount = committedBlocks.count
        }

        var combined = committedBlocks
        combined.reserveCapacity(committedBlocks.count + (parsedUnits.count - newlyCommittedCount))
        for offset in newlyCommittedCount..<parsedUnits.count {
            let unit = parsedUnits[offset]
            let globalIndex = combined.count
            combined.append(MarkdownBlock(
                id: "block-\(globalIndex)",
                revision: MarkdownBlock.computeDeterministicRevision(for: unit.kind),
                kind: unit.kind
            ))
        }
        blocks = combined
    }
}

/// Produces clean plain text distinct from raw Markdown source for "Copy Plain Text".
public enum PlainTextExtractor: Sendable {
    public static func extract(fromMarkdown markdown: String) -> String {
        extract(from: StreamingMarkdownEngine.parse(markdown))
    }

    public static func extract(from blocks: [MarkdownBlock]) -> String {
        blocks.map(extractBlock).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func extractBlock(_ block: MarkdownBlock) -> String {
        switch block.kind {
        case .heading(_, let inlines):
            return extractInlines(inlines)
        case .paragraph(let inlines):
            return extractInlines(inlines)
        case .bulletList(let items):
            return items.map { item in
                let indent = String(repeating: "  ", count: max(0, item.nestingDepth - 1))
                return "\(indent)• \(extractInlines(item.inlines))"
            }.joined(separator: "\n")
        case .orderedList(let startNumber, let items):
            return items.enumerated().map { offset, item in
                let indent = String(repeating: "  ", count: max(0, item.nestingDepth - 1))
                let num = item.number ?? (startNumber + offset)
                return "\(indent)\(num). \(extractInlines(item.inlines))"
            }.joined(separator: "\n")
        case .blockquote(let children):
            return extract(from: children)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> \($0)" }
                .joined(separator: "\n")
        case .thematicBreak:
            return "---"
        case .codeFence(_, let code, _):
            return code
        case .table(let headers, let rows):
            var lines: [String] = [headers.joined(separator: "\t")]
            for row in rows {
                lines.append(row.joined(separator: "\t"))
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func extractInlines(_ inlines: [MarkdownInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let s), .emphasis(let s), .strong(let s), .inlineCode(let s), .inertHTML(let s):
                return s
            case .link(let label, let destination, let host):
                if let host, !label.contains(host) {
                    return "\(label) (\(host))"
                }
                return label.isEmpty ? destination : label
            }
        }.joined()
    }
}
