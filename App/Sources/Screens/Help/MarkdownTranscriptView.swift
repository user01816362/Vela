import SwiftUI
import VelaAssistant
import VelaDesignSystem
#if canImport(UIKit)
import UIKit
#endif

private struct ExternalLinkConfirmation: Equatable, Sendable {
    let url: URL
    let host: String
    let label: String
}

/// Renders pre-parsed cached `[MarkdownBlock]` arrays from `StreamingMarkdownEngine`.
/// Never parses Markdown inside `body`, preserves inert HTML as literal text, isolates
/// technical tokens LTR, and confirms external link hostnames before leaving Vela.
public struct MarkdownTranscriptView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.openURL) private var openURL

    @State private var pendingExternalLink: ExternalLinkConfirmation? = nil
    @State private var copyFeedbackCount: Int = 0
    @State private var lastCopiedKind: LocalizedStringResource? = nil

    public let blocks: [MarkdownBlock]
    public let rawMarkdown: String
    public let showCopyControls: Bool
    private let highlighter: SyntaxTokenHighlighter

    public init(
        blocks: [MarkdownBlock],
        rawMarkdown: String = "",
        showCopyControls: Bool = false,
        highlighter: SyntaxTokenHighlighter = SyntaxTokenHighlighter()
    ) {
        self.blocks = blocks
        self.rawMarkdown = rawMarkdown
        self.showCopyControls = showCopyControls
        self.highlighter = highlighter
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                blockView(block, palette: palette)
            }

            if showCopyControls && !blocks.isEmpty {
                copyControlsRow(palette: palette)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .velaSuccessFeedback(trigger: copyFeedbackCount)
        .alert(
            "Open External Link?",
            item: $pendingExternalLink
        ) { link in
            Button("Open \(link.host)") {
                openURL(link.url)
            }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(
                "This link opens \(link.host) outside Vela. Links inside help text never modify Vela settings or run app actions.",
                comment: "Confirmation alert before opening an external link inside help Markdown."
            )
        }
    }

    private func blockView(_ block: MarkdownBlock, palette: VelaPalette) -> AnyView {
        switch block.kind {
        case .heading(let level, let inlines):
            return AnyView(
                inlineRichText(inlines, palette: palette)
                    .font(headingFont(for: level))
                    .foregroundStyle(palette.primaryForeground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            )

        case .paragraph(let inlines):
            return AnyView(paragraphWithSafeLinks(inlines, palette: palette))

        case .bulletList(let items):
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        listItemRow(marker: "•", item: item, palette: palette)
                    }
                }
            )

        case .orderedList(let startNumber, let items):
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                        let number = item.number ?? (startNumber + offset)
                        listItemRow(marker: "\(number).", item: item, palette: palette)
                    }
                }
            )

        case .blockquote(let children):
            return AnyView(
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.hairlineSeparator)
                        .frame(width: 3)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(children) { child in
                            blockView(child, palette: palette)
                        }
                    }
                    .foregroundStyle(palette.secondaryForeground)
                }
                .padding(.vertical, 2)
            )

        case .thematicBreak:
            return AnyView(Divider().padding(.vertical, 4))

        case .codeFence(let language, let code, let isClosed):
            return AnyView(
                MarkdownCodeFenceBlockView(
                    blockID: block.id,
                    revision: block.revision,
                    language: language,
                    code: code,
                    isClosed: isClosed,
                    highlighter: highlighter
                )
            )

        case .table(let headers, let rows):
            return AnyView(
                MarkdownTableBlockView(headers: headers, rows: rows)
            )
        }
    }

    private func listItemRow(
        marker: String,
        item: MarkdownListItem,
        palette: VelaPalette
    ) -> some View {
        let clampedDepth = min(max(item.nestingDepth, 1), 4)
        let leadingIndent = CGFloat(clampedDepth - 1) * 14

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(palette.secondaryForeground)
                    .accessibilityHidden(true)

                paragraphWithSafeLinks(item.inlines, palette: palette)
            }
            .padding(.leading, leadingIndent)

            if !item.children.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.children) { child in
                        blockView(child, palette: palette)
                    }
                }
                .padding(.leading, leadingIndent + 14)
            }
        }
    }

    private func paragraphWithSafeLinks(
        _ inlines: [MarkdownInline],
        palette: VelaPalette
    ) -> some View {
        let externalLinks: [(label: String, destination: String, host: String)] = inlines.compactMap { inline in
            guard case .link(let label, let destination, let host) = inline,
                  let validHost = inline.externalHostForConfirmation ?? host,
                  !validHost.isEmpty else {
                return nil
            }
            return (label, destination, validHost)
        }

        return VStack(alignment: .leading, spacing: 6) {
            inlineRichText(inlines, palette: palette)
                .font(.body)
                .foregroundStyle(palette.primaryForeground)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !externalLinks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(externalLinks.enumerated()), id: \.offset) { _, link in
                        if let url = URL(string: link.destination),
                           url.scheme?.lowercased() == "https" {
                            Button {
                                pendingExternalLink = ExternalLinkConfirmation(
                                    url: url,
                                    host: link.host,
                                    label: link.label
                                )
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption)
                                        .accessibilityHidden(true)
                                    Text(verbatim: link.label.isEmpty ? link.host : link.label)
                                        .font(.footnote.weight(.medium))
                                    LTRIsolatedText("(\(link.host))", font: .caption, isSelectable: false)
                                        .foregroundStyle(palette.secondaryForeground)
                                }
                                .frame(minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func inlineRichText(_ inlines: [MarkdownInline], palette: VelaPalette) -> Text {
        var attributed = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let value):
                attributed.append(AttributedString(value))
            case .emphasis(let value):
                var seg = AttributedString(value)
                seg.inlinePresentationIntent = .emphasized
                attributed.append(seg)
            case .strong(let value):
                var seg = AttributedString(value)
                seg.inlinePresentationIntent = .stronglyEmphasized
                attributed.append(seg)
            case .inlineCode(let value):
                // Directional isolate marks keep technical tokens left-to-right in Arabic sentences.
                var seg = AttributedString("\u{2066}\(value)\u{2069}")
                seg.inlinePresentationIntent = .code
                seg[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = palette.subtleFill
                attributed.append(seg)
            case .link(let label, _, let host):
                let display = if let host, !host.isEmpty, !label.contains(host) {
                    "\(label) (\u{2066}\(host)\u{2069})"
                } else {
                    label
                }
                var seg = AttributedString(display)
                seg[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
                attributed.append(seg)
            case .inertHTML(let rawHTML):
                // Raw HTML is strictly rendered as inert literal text.
                var seg = AttributedString("\u{2066}\(rawHTML)\u{2069}")
                seg.inlinePresentationIntent = .code
                seg[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = palette.secondaryForeground
                attributed.append(seg)
            }
        }
        return Text(attributed)
    }

    private func copyControlsRow(palette: VelaPalette) -> some View {
        let plainText = PlainTextExtractor.extract(from: blocks)
        let markdownText = rawMarkdown.isEmpty ? plainText : rawMarkdown

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                copyMarkdownButton(markdownText: markdownText)
                copyPlainTextButton(plainText: plainText)
                if let lastCopiedKind {
                    Text(lastCopiedKind)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                copyMarkdownButton(markdownText: markdownText)
                copyPlainTextButton(plainText: plainText)
            }
        }
        .padding(.top, 4)
    }

    private func copyMarkdownButton(markdownText: String) -> some View {
        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = markdownText
            #endif
            lastCopiedKind = LocalizedStringResource("Copied Markdown", comment: "Status confirmation after copying raw Markdown.")
            copyFeedbackCount += 1
        } label: {
            Label("Copy Markdown", systemImage: "doc.plaintext")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func copyPlainTextButton(plainText: String) -> some View {
        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = plainText
            #endif
            lastCopiedKind = LocalizedStringResource("Copied Plain Text", comment: "Status confirmation after copying plain text.")
            copyFeedbackCount += 1
        } label: {
            Label("Copy Plain Text", systemImage: "doc.on.doc")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: .title2.weight(.bold)
        case 2: .title3.weight(.semibold)
        case 3: .headline
        default: .subheadline.weight(.semibold)
        }
    }
}
