import SwiftUI
import VelaAssistant
import VelaDesignSystem
#if canImport(UIKit)
import UIKit
#endif

/// Renders a fenced code block verbatim during streaming, highlights completed blocks
/// off the main thread via `SyntaxTokenHighlighter`, cancels stale tasks automatically,
/// and provides Copy Code, Wrap/Scroll, and Expand controls. Never executes code.
struct MarkdownCodeFenceBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isWrapped: Bool = false
    @State private var isExpanded: Bool = false
    @State private var didCopy: Bool = false
    @State private var copyFeedbackCount: Int = 0
    @State private var highlightedTokens: [SyntaxToken]? = nil

    let blockID: String
    let revision: Int
    let language: String?
    let code: String
    let isClosed: Bool
    let highlighter: SyntaxTokenHighlighter

    private var activeTheme: SyntaxTheme {
        switch (colorScheme, colorSchemeContrast) {
        case (.dark, .increased): .darkHighContrast
        case (.dark, _): .dark
        case (_, .increased): .lightHighContrast
        default: .light
        }
    }

    private var highlightTaskKey: String {
        "\(blockID)|\(language ?? "")|\(activeTheme.rawValue)|\(revision)|\(isClosed)"
    }

    private var isCollapsible: Bool {
        code.split(separator: "\n", omittingEmptySubsequences: false).count > 14
    }

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            codeHeader(palette: palette)
            Divider()
            codeBody(palette: palette)
        }
        .background(palette.codeSurface, in: shape)
        .overlay {
            shape.strokeBorder(
                palette.borderColor(for: colorSchemeContrast),
                lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
            )
        }
        .velaSuccessFeedback(trigger: copyFeedbackCount)
        .task(id: highlightTaskKey) {
            guard isClosed else {
                highlightedTokens = nil
                return
            }
            let result = await highlighter.highlight(
                blockID: blockID,
                language: language,
                code: code,
                theme: activeTheme,
                revision: revision
            )
            if !Task.isCancelled {
                highlightedTokens = result.usedPlainTextFallback ? nil : result.tokens
            }
        }
        .onDisappear {
            Task {
                await highlighter.cancelHighlight(for: blockID)
            }
        }
    }

    private func codeHeader(palette: VelaPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                languageBadge(palette: palette)
                Spacer(minLength: 8)
                codeControls
            }
            VStack(alignment: .leading, spacing: 6) {
                languageBadge(palette: palette)
                HStack(spacing: 8) {
                    codeControls
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func languageBadge(palette: VelaPalette) -> some View {
        HStack(spacing: 6) {
            LTRIsolatedText(
                (language?.isEmpty == false ? language : nil) ?? "code",
                font: .caption,
                isSelectable: false
            )
            .foregroundStyle(palette.secondaryForeground)

            if !isClosed {
                Text("Streaming…", comment: "Indicator on an unfinished streaming code block.")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryForeground)
            }
        }
    }

    @ViewBuilder
    private var codeControls: some View {
        Button {
            isWrapped.toggle()
        } label: {
            Text(isWrapped ? "Scroll" : "Wrap")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        if isCollapsible {
            Button {
                isExpanded.toggle()
            } label: {
                Text(isExpanded ? "Collapse" : "Expand")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = code
            #endif
            didCopy = true
            copyFeedbackCount += 1
        } label: {
            Label(didCopy ? "Copied" : "Copy Code", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func codeBody(palette: VelaPalette) -> some View {
        let rendered = renderedCodeText(palette: palette)
            .font(.footnote.monospaced())
            .textSelection(.enabled)
            .lineLimit(isCollapsible && !isExpanded ? 14 : nil)
            .padding(12)
            .environment(\.layoutDirection, .leftToRight)

        if isWrapped {
            rendered
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                rendered
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func renderedCodeText(palette: VelaPalette) -> Text {
        guard let tokens = highlightedTokens, !tokens.isEmpty else {
            return Text(verbatim: code).foregroundStyle(palette.primaryForeground)
        }
        var attributed = AttributedString()
        for token in tokens {
            var segment = AttributedString(token.text)
            segment[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = colorForToken(
                token.kind,
                palette: palette
            )
            attributed.append(segment)
        }
        return Text(attributed)
    }

    private func colorForToken(_ kind: SyntaxTokenKind, palette: VelaPalette) -> Color {
        let isDark = colorScheme == .dark
        switch kind {
        case .plain, .punctuation:
            return palette.primaryForeground
        case .keyword:
            return isDark
                ? Color(.sRGB, red: 0.96, green: 0.56, blue: 0.72, opacity: 1)
                : Color(.sRGB, red: 0.62, green: 0.14, blue: 0.42, opacity: 1)
        case .typeName:
            return isDark
                ? Color(.sRGB, red: 0.56, green: 0.84, blue: 0.94, opacity: 1)
                : Color(.sRGB, red: 0.08, green: 0.40, blue: 0.54, opacity: 1)
        case .string:
            return isDark
                ? Color(.sRGB, red: 0.98, green: 0.58, blue: 0.46, opacity: 1)
                : Color(.sRGB, red: 0.72, green: 0.22, blue: 0.12, opacity: 1)
        case .number:
            return isDark
                ? Color(.sRGB, red: 0.84, green: 0.78, blue: 0.48, opacity: 1)
                : Color(.sRGB, red: 0.48, green: 0.36, blue: 0.04, opacity: 1)
        case .comment:
            return palette.secondaryForeground
        case .attribute, .key:
            return isDark
                ? Color(.sRGB, red: 0.68, green: 0.86, blue: 0.58, opacity: 1)
                : Color(.sRGB, red: 0.18, green: 0.46, blue: 0.18, opacity: 1)
        }
    }
}
