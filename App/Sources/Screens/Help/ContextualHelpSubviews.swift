import SwiftUI
import VelaAssistant
import VelaCore
import VelaDesignSystem

enum HelpBannerNotice: Equatable, Sendable {
    case localized(LocalizedStringResource)
    case verbatim(String)
}

/// Renders the offline deterministic diagnosis card with redacted evidence bullets
/// and real UI navigation buttons (never mutates app state directly from help text).
struct DeterministicGuidanceCardView: View {
    let answer: DeterministicHelpAnswer
    let palette: VelaPalette
    let onNavigate: @MainActor (VelaRouteTarget) -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VelaStatusTag("Offline Diagnosis", systemImage: "checkmark.shield", tone: .positive)
                    Spacer()
                    VelaStatusTag(
                        verbatim: answer.confidence.rawValue,
                        tone: answer.confidence == .verified ? .positive : .neutral
                    )
                }

                Text(verbatim: answer.headline)
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(verbatim: answer.explanation)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                if !answer.evidenceBullets.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Evidence", comment: "Heading above redacted diagnostic evidence bullets in Help.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryForeground)
                        ForEach(Array(answer.evidenceBullets.enumerated()), id: \.offset) { _, bullet in
                            Text(verbatim: "• \(bullet)")
                                .font(.footnote)
                                .foregroundStyle(palette.primaryForeground)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !answer.proposedActions.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            proposedActionButtons
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            proposedActionButtons
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var proposedActionButtons: some View {
        ForEach(answer.proposedActions) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                onNavigate(action.target)
            } label: {
                Text(verbatim: action.title)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

struct HelpTranscriptMessageRow: View {
    let message: HelpRenderedMessage
    let palette: VelaPalette
    let highlighter: SyntaxTokenHighlighter

    var body: some View {
        let isUser: Bool = {
            switch message.role {
            case .user: return true
            default: return false
            }
        }()

        if isUser {
            HStack {
                Spacer(minLength: 32)
                Text(verbatim: message.rawMarkdown)
                    .font(.body)
                    .foregroundStyle(palette.primaryForeground)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        palette.userBubbleSurface,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .textSelection(.enabled)
            }
        } else {
            VelaGroupedCard(cornerRadius: 14, padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    MarkdownTranscriptView(
                        blocks: message.blocks,
                        rawMarkdown: message.rawMarkdown,
                        showCopyControls: !message.isStreaming,
                        highlighter: highlighter
                    )

                    if message.wasInterrupted {
                        VelaStatusTag("Interrupted", systemImage: "exclamationmark.triangle", tone: .attention)
                    }
                }
            }
        }
    }
}

struct HelpComposerBarView: View {
    @Binding var draftText: String
    let isStreaming: Bool
    let palette: VelaPalette
    let onStop: @MainActor () -> Void
    let onSend: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    "Ask about this status or route…",
                    text: $draftText,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.groupedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if isStreaming {
                    Button(role: .destructive, action: onStop) {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text("Send", comment: "Send button for Help composer."))
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.opaqueChromeSurface)
        }
    }
}
