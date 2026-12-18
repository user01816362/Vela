import Foundation

struct ParsedBlockUnit: Sendable {
    let kind: MarkdownBlockKind
    let startLine: Int
    let endLine: Int
    let isOpenFence: Bool
}

/// Pure-Swift GFM subset block parser.
/// Handles headings, paragraphs, emphasis/strong/code/links/inert HTML, ordered lists
/// preserving start numbers, bullet lists capped at depth 4, blockquotes, thematic breaks,
/// verbatim code fences (open or closed), and tables with escaped pipes and inline-code pipes.
public enum MarkdownBlockParser: Sendable {
    public static let maxListNestingDepth = 4

    static func parseUnits(
        lines: [String],
        idPrefix: String = "block",
        baseBlockIndex: Int = 0
    ) -> [ParsedBlockUnit] {
        var units: [ParsedBlockUnit] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            if MarkdownLineScanners.isBlank(line) {
                index += 1
                continue
            }

            // 1. Fenced code block (``` or ~~~)
            if let fence = MarkdownLineScanners.parseFenceOpen(line) {
                let startLine = index
                index += 1
                var codeLines: [String] = []
                var closed = false
                while index < lines.count {
                    if MarkdownLineScanners.isFenceClose(lines[index], marker: fence.marker, minCount: fence.count) {
                        closed = true
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                units.append(ParsedBlockUnit(
                    kind: .codeFence(language: fence.language, code: codeLines.joined(separator: "\n"), isClosed: closed),
                    startLine: startLine,
                    endLine: index,
                    isOpenFence: !closed
                ))
                continue
            }

            // 2. ATX Heading (# ... ######)
            if let heading = MarkdownLineScanners.parseHeading(line) {
                units.append(ParsedBlockUnit(
                    kind: heading,
                    startLine: index,
                    endLine: index + 1,
                    isOpenFence: false
                ))
                index += 1
                continue
            }

            // 3. Thematic break (---, ***, ___)
            if MarkdownLineScanners.isThematicBreak(line) {
                units.append(ParsedBlockUnit(
                    kind: .thematicBreak,
                    startLine: index,
                    endLine: index + 1,
                    isOpenFence: false
                ))
                index += 1
                continue
            }

            // 4. Blockquote (> ...)
            if MarkdownLineScanners.isBlockquoteLine(line) {
                let startLine = index
                var quotedLines: [String] = []
                while index < lines.count, MarkdownLineScanners.isBlockquoteLine(lines[index]) {
                    quotedLines.append(MarkdownLineScanners.stripBlockquotePrefix(lines[index]))
                    index += 1
                }
                let currentBlockID = "\(idPrefix)-\(baseBlockIndex + units.count)"
                let nestedUnits = parseUnits(lines: quotedLines, idPrefix: "\(currentBlockID)-bq", baseBlockIndex: 0)
                let childBlocks = nestedUnits.enumerated().map { offset, unit in
                    MarkdownBlock(
                        id: "\(currentBlockID)-bq-\(offset)",
                        revision: MarkdownBlock.computeDeterministicRevision(for: unit.kind),
                        kind: unit.kind
                    )
                }
                units.append(ParsedBlockUnit(
                    kind: .blockquote(blocks: childBlocks),
                    startLine: startLine,
                    endLine: index,
                    isOpenFence: false
                ))
                continue
            }

            // 5. GFM Table (header row + delimiter row + 0..N body rows)
            if index + 1 < lines.count,
               let headers = MarkdownLineScanners.parseTableHeader(headerLine: line, delimiterLine: lines[index + 1]) {
                let startLine = index
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowLine = lines[index]
                    if MarkdownLineScanners.isBlank(rowLine) || MarkdownLineScanners.startsNonTableBlock(rowLine) {
                        break
                    }
                    let rawCells = MarkdownLineScanners.splitTableCells(rowLine)
                    rows.append(MarkdownLineScanners.normalizeTableRow(rawCells, columnCount: headers.count))
                    index += 1
                }
                units.append(ParsedBlockUnit(
                    kind: .table(headers: headers, rows: rows),
                    startLine: startLine,
                    endLine: index,
                    isOpenFence: false
                ))
                continue
            }

            // 6. Bullet list (-, *, +) with visual nesting depth capped at 4
            if MarkdownLineScanners.parseBulletItem(line) != nil {
                let startLine = index
                var items: [MarkdownListItem] = []
                while index < lines.count, let bullet = MarkdownLineScanners.parseBulletItem(lines[index]) {
                    items.append(MarkdownListItem(
                        number: nil,
                        nestingDepth: bullet.depth,
                        inlines: MarkdownInlineParser.parse(bullet.content)
                    ))
                    index += 1
                }
                units.append(ParsedBlockUnit(
                    kind: .bulletList(items: items),
                    startLine: startLine,
                    endLine: index,
                    isOpenFence: false
                ))
                continue
            }

            // 7. Ordered list preserving original start number
            if let firstOrdered = MarkdownLineScanners.parseOrderedItem(line) {
                let startLine = index
                let startNumber = firstOrdered.number
                var items: [MarkdownListItem] = []
                var offset = 0
                while index < lines.count, let ordered = MarkdownLineScanners.parseOrderedItem(lines[index]) {
                    items.append(MarkdownListItem(
                        number: startNumber + offset,
                        nestingDepth: ordered.depth,
                        inlines: MarkdownInlineParser.parse(ordered.content)
                    ))
                    offset += 1
                    index += 1
                }
                units.append(ParsedBlockUnit(
                    kind: .orderedList(startNumber: startNumber, items: items),
                    startLine: startLine,
                    endLine: index,
                    isOpenFence: false
                ))
                continue
            }

            // 8. Paragraph (accumulates until blank line or structural block start)
            let startLine = index
            var paragraphLines: [String] = [line]
            index += 1
            while index < lines.count {
                let next = lines[index]
                if MarkdownLineScanners.isBlank(next)
                    || MarkdownLineScanners.startsStructuralBlock(lines: lines, at: index) {
                    break
                }
                paragraphLines.append(next)
                index += 1
            }
            let combined = paragraphLines.joined(separator: "\n")
            units.append(ParsedBlockUnit(
                kind: .paragraph(inlines: MarkdownInlineParser.parse(combined)),
                startLine: startLine,
                endLine: index,
                isOpenFence: false
            ))
        }

        return units
    }
}
