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
                        HStack(spacing: 10) { proposedActionButtons }
                        VStack(alignment: .leading, spacing: 8) { proposedActionButtons }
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

private struct HelpStarterPromptItem: Identifiable {
    let id: String
    let resource: LocalizedStringResource
    let systemImage: String
}

/// Contextual starter prompt chips shown in an empty or fresh Help thread.
struct HelpStarterPromptsView: View {
    @Environment(\.locale) private var locale

    let hasAppContext: Bool
    let palette: VelaPalette
    let onSelectPrompt: @MainActor (String) -> Void

    private var prompts: [HelpStarterPromptItem] {
        if hasAppContext {
            return [
                HelpStarterPromptItem(
                    id: "why-not-signed",
                    resource: LocalizedStringResource(
                        "Why can't this app be signed?",
                        comment: "Starter prompt chip asking why the attached app cannot be signed."
                    ),
                    systemImage: "signature"
                ),
                HelpStarterPromptItem(
                    id: "check-profile",
                    resource: LocalizedStringResource(
                        "Check my signing profile & entitlements",
                        comment: "Starter prompt chip asking to inspect signing profile and entitlements."
                    ),
                    systemImage: "checkmark.seal"
                ),
                HelpStarterPromptItem(
                    id: "capacity-refresh",
                    resource: LocalizedStringResource(
                        "Explain capacity & refresh schedule",
                        comment: "Starter prompt chip asking about device slots, App IDs, and refresh schedule."
                    ),
                    systemImage: "arrow.clockwise.circle"
                ),
            ]
        }
        return [
            HelpStarterPromptItem(
                id: "check-profile",
                resource: LocalizedStringResource(
                    "Check my signing profile & entitlements",
                    comment: "Starter prompt chip asking to inspect signing profile and entitlements."
                ),
                systemImage: "checkmark.seal"
            ),
            HelpStarterPromptItem(
                id: "capacity-refresh",
                resource: LocalizedStringResource(
                    "Explain capacity & refresh schedule",
                    comment: "Starter prompt chip asking about device slots, App IDs, and refresh schedule."
                ),
                systemImage: "arrow.clockwise.circle"
            ),
            HelpStarterPromptItem(
                id: "guest-isolation",
                resource: LocalizedStringResource(
                    "How do guest containers isolate data?",
                    comment: "Starter prompt chip asking how Vela guest containers isolate app data and sign-ins."
                ),
                systemImage: "lock.rectangle.stack"
            ),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suggested Questions", comment: "Heading above starter prompt chips in an empty Help conversation.")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryForeground)

            ForEach(prompts) { prompt in
                Button {
                    var localized = prompt.resource
                    localized.locale = locale
                    onSelectPrompt(String(localized: localized))
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: prompt.systemImage)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryForeground)
                            .accessibilityHidden(true)
                        Text(prompt.resource)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryForeground)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(palette.groupedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.hairlineSeparator, lineWidth: 0.5)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct HelpTranscriptMessageRow: View {
    let message: HelpRenderedMessage
    let palette: VelaPalette
    let highlighter: SyntaxTokenHighlighter

    var body: some View {
        let isUser = message.role == .user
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

/// Floating `VelaGlassBar` composer with 44pt Voice Dictation button and Stop/Send action.
struct HelpComposerBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var draftText: String
    let isStreaming: Bool
    let dictation: VoiceDictationController
    let palette: VelaPalette
    let onToggleDictation: @MainActor () -> Void
    let onStop: @MainActor () -> Void
    let onSend: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = dictation.errorMessage {
                VelaStatusBanner(
                    error,
                    systemImage: "mic.slash",
                    tone: .attention,
                    actionTitle: "Dismiss"
                ) {
                    dictation.clearError()
                }
            } else if let note = dictation.statusNote, dictation.isListening {
                HStack(spacing: 8) {
                    Image(systemName: dictation.isOnDeviceActive ? "waveform.circle.fill" : "waveform")
                        .font(.caption)
                        .foregroundStyle(palette.criticalForeground)
                        .accessibilityHidden(true)
                    Text(note)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Stop") {
                        dictation.stop()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 6)
            }

            VelaGlassBar(
                shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
                interactive: true,
                horizontalPadding: 10,
                verticalPadding: 8
            ) {
                HStack(alignment: .bottom, spacing: 8) {
                    Button(action: onToggleDictation) {
                        Image(systemName: dictation.isListening ? "mic.fill" : "mic")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(dictation.isListening ? palette.criticalForeground : palette.primaryForeground)
                            .symbolEffect(.pulse, isActive: dictation.isListening && !reduceMotion)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(
                                dictation.isListening ? palette.criticalSurfaceTint : Color.clear,
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isStreaming || dictation.isRequestingPermissions)
                    .accessibilityLabel(
                        dictation.isListening
                            ? Text("Stop Voice Dictation", comment: "VoiceOver label to stop active microphone dictation in Help.")
                            : Text("Voice Dictation", comment: "VoiceOver label to start microphone dictation in Help.")
                    )
                    .accessibilityHint(
                        Text(
                            "Dictate a question into the message field so you can edit it before sending.",
                            comment: "VoiceOver hint for the Help voice dictation button."
                        )
                    )

                    TextField(
                        "Ask about this status or route…",
                        text: $draftText,
                        axis: .vertical
                    )
                    .lineLimit(1...5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)

                    if isStreaming {
                        Button(role: .destructive, action: onStop) {
                            Image(systemName: "stop.circle.fill")
                                .font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(Text("Stop", comment: "Stop generating reply in Help composer."))
                    } else {
                        Button {
                            if dictation.isListening { dictation.stop() }
                            onSend()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(Text("Send", comment: "Send button for Help composer."))
                        .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(palette.groupedBackground)
    }
}
