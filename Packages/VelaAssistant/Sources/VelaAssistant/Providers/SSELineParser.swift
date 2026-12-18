import Foundation

/// A single decoded Server-Sent Event produced by `SSELineParser`.
public struct SSEEvent: Sendable, Equatable, Hashable {
    public let event: String?
    public let data: String
    public let id: String?

    public init(event: String? = nil, data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Incremental WHATWG-compliant Server-Sent Events parser built on `UTF8StreamDecoder`.
/// Handles arbitrary byte-boundary splits across multi-byte UTF-8 sequences (Arabic, emoji, ZWJ)
/// and split `\r\n`, `\n`, or `\r` line endings without corrupting characters or fields.
public struct SSELineParser: Sendable {
    private var utf8Decoder = UTF8StreamDecoder()
    private var lineBuffer: String = ""
    private var currentEventType: String?
    private var dataLines: [String] = []
    private var lastEventID: String?
    private var hasSeenStreamStart: Bool = false

    public init() {}

    /// Appends raw response bytes and returns any complete SSE events dispatched by blank lines.
    public mutating func append(_ chunk: Data) -> [SSEEvent] {
        guard !chunk.isEmpty else { return [] }
        let decoded = utf8Decoder.decode(chunk)
        guard !decoded.isEmpty else { return [] }
        var events: [SSEEvent] = []
        consumeDecodedText(decoded, into: &events)
        return events
    }

    /// Flushes any pending UTF-8 / bare-CR decoder state at EOF and returns any completed events.
    public mutating func finish() -> [SSEEvent] {
        let trailing = utf8Decoder.finish()
        var events: [SSEEvent] = []
        if !trailing.isEmpty {
            consumeDecodedText(trailing, into: &events)
        }
        return events
    }

    /// Resets parser state for reuse on a new stream.
    public mutating func reset() {
        utf8Decoder.reset()
        lineBuffer = ""
        currentEventType = nil
        dataLines.removeAll(keepingCapacity: false)
        lastEventID = nil
        hasSeenStreamStart = false
    }

    private mutating func consumeDecodedText(_ text: String, into events: inout [SSEEvent]) {
        var scalars = text.unicodeScalars[...]
        if !hasSeenStreamStart {
            hasSeenStreamStart = true
            if scalars.first == "\u{FEFF}" {
                scalars = scalars.dropFirst()
            }
        }
        guard !scalars.isEmpty else { return }

        let parts = scalars.split(separator: "\n", omittingEmptySubsequences: false)
        if parts.count == 1 {
            lineBuffer += String(String.UnicodeScalarView(parts[0]))
            return
        }

        let firstLine = lineBuffer + String(String.UnicodeScalarView(parts[0]))
        lineBuffer = ""
        processLine(firstLine, into: &events)

        if parts.count > 2 {
            for index in 1..<(parts.count - 1) {
                processLine(String(String.UnicodeScalarView(parts[index])), into: &events)
            }
        }

        lineBuffer = String(String.UnicodeScalarView(parts[parts.count - 1]))
    }

    private mutating func processLine(_ line: String, into events: inout [SSEEvent]) {
        if line.isEmpty {
            if let event = dispatchEvent() {
                events.append(event)
            }
            return
        }

        let scalars = line.unicodeScalars
        // Comment lines begin with ':' and are ignored per WHATWG SSE rules.
        if scalars.first == ":" {
            return
        }

        let field: String
        let value: String
        if let colonIndex = scalars.firstIndex(of: ":") {
            field = String(String.UnicodeScalarView(scalars[..<colonIndex]))
            var valueScalars = scalars[scalars.index(after: colonIndex)...]
            // Strip at most one leading ASCII space (U+0020) after ':'.
            if valueScalars.first == " " {
                valueScalars = valueScalars.dropFirst()
            }
            value = String(String.UnicodeScalarView(valueScalars))
        } else {
            field = line
            value = ""
        }

        switch field {
        case "event":
            currentEventType = value.isEmpty ? nil : value
        case "data":
            dataLines.append(value)
        case "id":
            if !value.unicodeScalars.contains("\u{0000}") {
                lastEventID = value.isEmpty ? nil : value
            }
        default:
            break
        }
    }

    private mutating func dispatchEvent() -> SSEEvent? {
        defer {
            currentEventType = nil
            dataLines.removeAll(keepingCapacity: true)
        }
        guard !dataLines.isEmpty else {
            return nil
        }
        return SSEEvent(
            event: currentEventType,
            data: dataLines.joined(separator: "\n"),
            id: lastEventID
        )
    }
}
