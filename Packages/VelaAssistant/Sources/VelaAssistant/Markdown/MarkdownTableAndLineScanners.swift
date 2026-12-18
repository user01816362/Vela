import Foundation

enum MarkdownLineScanners: Sendable {
    static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func splitTableCells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let chars = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var i = 0
        var activeCodeTicks = 0

        while i < chars.count {
            let ch = chars[i]
            if activeCodeTicks == 0, ch == "\\", i + 1 < chars.count, chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if ch == "`" {
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" {
                    run += 1
                }
                if activeCodeTicks == 0 {
                    activeCodeTicks = run
                } else if run == activeCodeTicks {
                    activeCodeTicks = 0
                }
                for _ in 0..<run { current.append("`") }
                i += run
                continue
            }
            if activeCodeTicks == 0, ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current.removeAll(keepingCapacity: true)
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))

        if trimmed.hasPrefix("|"), !cells.isEmpty {
            cells.removeFirst()
        }
        if hasUnescapedTrailingPipe(trimmed), !cells.isEmpty {
            cells.removeLast()
        }
        return cells
    }

    static func parseTableHeader(headerLine: String, delimiterLine: String) -> [String]? {
        guard headerLine.contains("|") || delimiterLine.contains("|") else {
            return nil
        }
        let headerCells = splitTableCells(headerLine)
        let delimiterCells = splitTableCells(delimiterLine)
        guard !headerCells.isEmpty, headerCells.count == delimiterCells.count else {
            return nil
        }
        for cell in delimiterCells {
            let t = cell.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            var core = Substring(t)
            if core.hasPrefix(":") { core = core.dropFirst() }
            if core.hasSuffix(":") { core = core.dropLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if headerCells.count == 1, !delimiterLine.contains("|") {
                return nil
            }
        }
        return headerCells
    }

    static func normalizeTableRow(_ cells: [String], columnCount: Int) -> [String] {
        guard columnCount > 0 else { return cells }
        if cells.count == columnCount { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        var normalized = Array(cells.prefix(columnCount - 1))
        normalized.append(cells[(columnCount - 1)...].joined(separator: " | "))
        return normalized
    }

    static func parseFenceOpen(_ line: String) -> (marker: Character, count: Int, language: String?)? {
        let (spaces, rest) = leadingSpaces(line)
        guard spaces <= 3, let first = rest.first, (first == "`" || first == "~") else {
            return nil
        }
        var count = 0
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx] == first {
            count += 1
            idx = rest.index(after: idx)
        }
        guard count >= 3 else { return nil }
        let info = rest[idx...].trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let language = info.isEmpty ? nil : info.split(separator: " ").first.map(String.init)
        return (first, count, language)
    }

    static func isFenceClose(_ line: String, marker: Character, minCount: Int) -> Bool {
        let (spaces, rest) = leadingSpaces(line)
        guard spaces <= 3, rest.first == marker else { return false }
        var count = 0
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx] == marker {
            count += 1
            idx = rest.index(after: idx)
        }
        guard count >= minCount else { return false }
        return rest[idx...].trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func parseHeading(_ line: String) -> MarkdownBlockKind? {
        let (spaces, rest) = leadingSpaces(line)
        guard spaces <= 3, rest.first == "#" else { return nil }
        var level = 0
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx] == "#", level < 7 {
            level += 1
            idx = rest.index(after: idx)
        }
        guard (1...6).contains(level) else { return nil }
        if idx < rest.endIndex, rest[idx] != " " && rest[idx] != "\t" {
            return nil
        }
        var text = rest[idx...].trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("#") {
            var trimmedEnd = Substring(text)
            while trimmedEnd.last == "#" {
                trimmedEnd = trimmedEnd.dropLast()
            }
            if trimmedEnd.isEmpty || trimmedEnd.last == " " || trimmedEnd.last == "\t" {
                text = trimmedEnd.trimmingCharacters(in: .whitespaces)
            }
        }
        return .heading(level: level, inlines: MarkdownInlineParser.parse(text))
    }

    static func isThematicBreak(_ line: String) -> Bool {
        let (spaces, rest) = leadingSpaces(line)
        guard spaces <= 3, let marker = rest.first, (marker == "-" || marker == "*" || marker == "_") else {
            return false
        }
        var count = 0
        for ch in rest {
            if ch == marker { count += 1 }
            else if ch == " " || ch == "\t" { continue }
            else { return false }
        }
        return count >= 3
    }

    static func isBlockquoteLine(_ line: String) -> Bool {
        let (spaces, rest) = leadingSpaces(line)
        return spaces <= 3 && rest.first == ">"
    }

    static func stripBlockquotePrefix(_ line: String) -> String {
        let (_, rest) = leadingSpaces(line)
        var after = rest.dropFirst()
        if after.first == " " { after = after.dropFirst() }
        return String(after)
    }

    static func parseBulletItem(_ line: String) -> (depth: Int, content: String)? {
        let (spaces, rest) = leadingSpaces(line)
        guard let marker = rest.first, (marker == "-" || marker == "*" || marker == "+") else {
            return nil
        }
        let afterMarker = rest.dropFirst()
        guard let firstAfter = afterMarker.first, (firstAfter == " " || firstAfter == "\t") else {
            return nil
        }
        let depth = min(MarkdownBlockParser.maxListNestingDepth, (spaces / 2) + 1)
        let content = afterMarker.dropFirst().trimmingCharacters(in: .whitespaces)
        return (depth, content)
    }

    static func parseOrderedItem(_ line: String) -> (number: Int, depth: Int, content: String)? {
        let (spaces, rest) = leadingSpaces(line)
        var idx = rest.startIndex
        var digits = ""
        while idx < rest.endIndex, rest[idx].isASCII, rest[idx].isNumber, digits.count < 9 {
            digits.append(rest[idx])
            idx = rest.index(after: idx)
        }
        guard !digits.isEmpty,
              let number = Int(digits),
              idx < rest.endIndex,
              (rest[idx] == "." || rest[idx] == ")") else {
            return nil
        }
        let afterDelim = rest.index(after: idx)
        guard afterDelim < rest.endIndex,
              (rest[afterDelim] == " " || rest[afterDelim] == "\t") else {
            return nil
        }
        let depth = min(MarkdownBlockParser.maxListNestingDepth, (spaces / 2) + 1)
        let content = rest[rest.index(after: afterDelim)...].trimmingCharacters(in: .whitespaces)
        return (number, depth, content)
    }

    static func startsNonTableBlock(_ line: String) -> Bool {
        parseFenceOpen(line) != nil
            || parseHeading(line) != nil
            || isThematicBreak(line)
            || isBlockquoteLine(line)
            || parseBulletItem(line) != nil
            || parseOrderedItem(line) != nil
    }

    static func startsStructuralBlock(lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if startsNonTableBlock(line) { return true }
        if index + 1 < lines.count,
           parseTableHeader(headerLine: line, delimiterLine: lines[index + 1]) != nil {
            return true
        }
        return false
    }

    private static func leadingSpaces(_ line: String) -> (spaces: Int, rest: Substring) {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
            idx = line.index(after: idx)
        }
        return (spaces, line[idx...])
    }

    private static func hasUnescapedTrailingPipe(_ trimmed: String) -> Bool {
        guard trimmed.hasSuffix("|") else { return false }
        let chars = Array(trimmed)
        var backslashes = 0
        var idx = chars.count - 2
        while idx >= 0, chars[idx] == "\\" {
            backslashes += 1
            idx -= 1
        }
        return backslashes % 2 == 0
    }
}
