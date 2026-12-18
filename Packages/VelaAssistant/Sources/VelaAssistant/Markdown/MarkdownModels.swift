import Foundation

public enum MarkdownInline: Sendable, Codable, Hashable {
    case text(String)
    case emphasis(String)
    case strong(String)
    case inlineCode(String)
    case link(label: String, destination: String, host: String?)
    case inertHTML(String)

    /// Model-generated Markdown links NEVER authorize local app navigation or tool actions.
    public var isTrustedLocalAction: Bool {
        false
    }

    /// Markdown rendering NEVER auto-fetches remote images or embedded media.
    public var requiresRemoteAutoFetch: Bool {
        false
    }

    public var externalHostForConfirmation: String? {
        guard case .link(_, let destination, let host) = self,
              let host, !host.isEmpty else {
            return nil
        }
        let lower = destination.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else {
            return nil
        }
        return host
    }
}

public struct MarkdownListItem: Sendable, Codable, Hashable {
    public let number: Int?
    public let nestingDepth: Int
    public let inlines: [MarkdownInline]
    public let children: [MarkdownBlock]

    public init(
        number: Int? = nil,
        nestingDepth: Int = 1,
        inlines: [MarkdownInline],
        children: [MarkdownBlock] = []
    ) {
        self.number = number
        self.nestingDepth = min(max(1, nestingDepth), MarkdownBlockParser.maxListNestingDepth)
        self.inlines = inlines
        self.children = children
    }
}

public enum MarkdownBlockKind: Sendable, Codable, Hashable {
    case heading(level: Int, inlines: [MarkdownInline])
    case paragraph(inlines: [MarkdownInline])
    case bulletList(items: [MarkdownListItem])
    case orderedList(startNumber: Int, items: [MarkdownListItem])
    case blockquote(blocks: [MarkdownBlock])
    case thematicBreak
    case codeFence(language: String?, code: String, isClosed: Bool)
    case table(headers: [String], rows: [[String]])

    /// Fenced code blocks are strictly display-only and NEVER executable as actions.
    public var isExecutableAction: Bool {
        false
    }
}

public struct MarkdownBlock: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let revision: Int
    public let kind: MarkdownBlockKind

    public init(id: String, revision: Int, kind: MarkdownBlockKind) {
        self.id = id
        self.revision = revision
        self.kind = kind
    }

    /// Computes a deterministic positive content revision using 64-bit FNV-1a so that
    /// identical blocks yield identical revisions across one-shot and byte-streamed parses,
    /// while any content mutation updates `revision` immediately.
    public static func computeDeterministicRevision(for kind: MarkdownBlockKind) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        func feed(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x100000001b3
            }
            hash ^= 0x1F
            hash &*= 0x100000001b3
        }
        func feedInlines(_ inlines: [MarkdownInline]) {
            feed("I:\(inlines.count)")
            for inline in inlines {
                switch inline {
                case .text(let s): feed("t:\(s)")
                case .emphasis(let s): feed("e:\(s)")
                case .strong(let s): feed("s:\(s)")
                case .inlineCode(let s): feed("c:\(s)")
                case .link(let label, let dest, let host): feed("l:\(label)|\(dest)|\(host ?? "")")
                case .inertHTML(let h): feed("h:\(h)")
                }
            }
        }
        func feedKind(_ blockKind: MarkdownBlockKind) {
            switch blockKind {
            case .heading(let level, let inlines):
                feed("H:\(level)")
                feedInlines(inlines)
            case .paragraph(let inlines):
                feed("P")
                feedInlines(inlines)
            case .bulletList(let items):
                feed("UL:\(items.count)")
                for item in items {
                    feed("d:\(item.nestingDepth)")
                    feedInlines(item.inlines)
                    for child in item.children { feedKind(child.kind) }
                }
            case .orderedList(let start, let items):
                feed("OL:\(start):\(items.count)")
                for item in items {
                    feed("n:\(item.number ?? -1):\(item.nestingDepth)")
                    feedInlines(item.inlines)
                    for child in item.children { feedKind(child.kind) }
                }
            case .blockquote(let blocks):
                feed("BQ:\(blocks.count)")
                for child in blocks { feedKind(child.kind) }
            case .thematicBreak:
                feed("HR")
            case .codeFence(let lang, let code, let closed):
                feed("CF:\(lang ?? "")|\(closed)|\(code)")
            case .table(let headers, let rows):
                feed("TB:\(headers.joined(separator: "\u{1E}"))")
                for row in rows {
                    feed("R:\(row.joined(separator: "\u{1E}"))")
                }
            }
        }
        feedKind(kind)
        let positive = Int(hash & 0x7FFF_FFFF)
        return max(1, positive)
    }
}
