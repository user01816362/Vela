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
                VelaStatusTag("Offline Diagnosis", systemImage: "checkmark.shield", tone: .positive)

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
                    GlassEffectContainer(spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { proposedActionButtons }
                            VStack(alignment: .leading, spacing: 8) { proposedActionButtons }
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
                    .frame(minHeight: 36)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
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
        let common: [HelpStarterPromptItem] = [
            HelpStarterPromptItem(
                id: "check-profile",
                resource: LocalizedStringResource("Check my signing profile & entitlements", comment: "Starter prompt chip asking to inspect signing profile and entitlements."),
                systemImage: "checkmark.seal"
            ),
            HelpStarterPromptItem(
                id: "capacity-refresh",
                resource: LocalizedStringResource("Explain capacity & refresh schedule", comment: "Starter prompt chip asking about device slots, App IDs, and refresh schedule."),
                systemImage: "arrow.clockwise.circle"
            )
        ]
        if hasAppContext {
            let appPrompt = HelpStarterPromptItem(
                id: "why-not-signed",
                resource: LocalizedStringResource("Why can't this app be signed?", comment: "Starter prompt chip asking why the attached app cannot be signed."),
                systemImage: "signature"
            )
            return [appPrompt] + common
        }
        let guestPrompt = HelpStarterPromptItem(
            id: "guest-isolation",
            resource: LocalizedStringResource("How do guest containers isolate data?", comment: "Starter prompt chip asking how Vela guest containers isolate app data and sign-ins."),
            systemImage: "lock.rectangle.stack"
        )
        return common + [guestPrompt]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suggested Questions", comment: "Heading above starter prompt chips in an empty Help conversation.")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryForeground)

            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(prompts) { prompt in
                            VelaGlassChipButton(
                                prompt.resource,
                                systemImage: prompt.systemImage,
                                isSelected: false,
                                tint: palette.brandAccent
                            ) {
                                var localized = prompt.resource
                                localized.locale = locale
                                onSelectPrompt(String(localized: localized))
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }
}

struct HelpTranscriptMessageRow: View {
    let message: HelpRenderedMessage
    let palette: VelaPalette
    let highlighter: SyntaxTokenHighlighter

    var body: some View {
        if message.role == .user {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(verbatim: message.rawMarkdown)
                    .font(.body)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        palette.brandAccent,
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                    )
                    .textSelection(.enabled)
            }
            .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in
                width * 0.82
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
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
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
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

    private var canSend: Bool {
        !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
                VelaGlassBar(horizontalPadding: 12, verticalPadding: 6) {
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
                }
            }

            VelaGlassBar(
                shape: RoundedRectangle(cornerRadius: 26, style: .continuous),
                interactive: true,
                horizontalPadding: 8,
                verticalPadding: 6
            ) {
                HStack(alignment: .bottom, spacing: 6) {
                    Button(action: onToggleDictation) {
                        Image(systemName: dictation.isListening ? "mic.fill" : "mic")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(dictation.isListening ? Color.white : palette.primaryForeground)
                            .symbolEffect(.pulse, isActive: dictation.isListening && !reduceMotion)
                            .frame(width: 36, height: 36)
                            .background(
                                dictation.isListening ? palette.criticalForeground : palette.subtleFill,
                                in: Circle()
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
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
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)

                    if isStreaming {
                        Button(role: .destructive, action: onStop) {
                            Image(systemName: "stop.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 36, height: 36)
                                .background(palette.criticalForeground, in: Circle())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Stop", comment: "Stop generating reply in Help composer."))
                    } else {
                        Button {
                            if dictation.isListening { dictation.stop() }
                            onSend()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(canSend ? Color.white : palette.tertiaryForeground)
                                .frame(width: 36, height: 36)
                                .background(
                                    canSend ? palette.brandAccent : palette.controlFill,
                                    in: Circle()
                                )
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Send", comment: "Send button for Help composer."))
                        .disabled(!canSend)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}
