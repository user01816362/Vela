import SwiftUI
import VelaAssistant
import VelaCore
import VelaDesignSystem

/// Header row displaying the removable app context chip and active execution location tag.
struct HelpContextChipHeader: View {
    let coordinator: VelaAppCoordinator
    let palette: VelaPalette
    let onRemoveContextChip: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if coordinator.help.isContextChipAttached, let appName = coordinator.help.anchorAppName {
                HStack(spacing: 6) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.caption)
                        .foregroundStyle(palette.brandAccent)
                        .accessibilityHidden(true)
                    Text(verbatim: appName)
                        .font(.caption.weight(.medium))
                    Button(action: onRemoveContextChip) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryForeground)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        Text("Remove \(appName) context", comment: "VoiceOver label for removing the attached app context chip in Help.")
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.subtleFill, in: Capsule(style: .continuous))
            }

            Spacer(minLength: 8)

            VelaStatusTag(
                verbatim: coordinator.help.selectedProvider.executionLocation.displayLabel,
                systemImage: coordinator.help.selectedProvider.executionLocation.isCloud ? "icloud" : "iphone",
                tone: .neutral
            )
        }
    }
}

/// Expandable Help conversation section rendering starter prompt chips, retained context,
/// cloud transmission consent preview, message rows, reasoning/token status, and stream recovery.
struct HelpConversationSectionView: View {
    let coordinator: VelaAppCoordinator
    let driver: ContextualHelpDriver
    let isStreaming: Bool
    let isFollowingBottom: Bool
    let palette: VelaPalette
    let highlighter: SyntaxTokenHighlighter
    let proxy: ScrollViewProxy
    let onSelectStarterPrompt: @MainActor (String) -> Void
    let onApproveCloudConsent: @MainActor (CloudTransmissionConsent) -> Void
    let onDeclineCloudConsent: @MainActor () -> Void
    let onRetryInterrupted: @MainActor () -> Void
    let onUseOfflineAfterInterrupt: @MainActor () -> Void
    let onJumpToLatest: @MainActor () -> Void

    var body: some View {
        let hasAppContext = coordinator.help.isContextChipAttached && coordinator.help.anchorAppName != nil

        if !coordinator.help.isConversationExpanded {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    coordinator.help.isConversationExpanded = true
                } label: {
                    Label("Ask a follow-up question", systemImage: "bubble.left.and.text.bubble.right")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .tint(palette.brandAccent)

                if coordinator.help.messages.isEmpty {
                    HelpStarterPromptsView(
                        hasAppContext: hasAppContext,
                        palette: palette,
                        onSelectPrompt: onSelectStarterPrompt
                    )
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let retained = coordinator.help.retainedContextSummary {
                    RetainedContextDisclosureView(summary: retained)
                }

                if coordinator.help.messages.isEmpty && !isStreaming {
                    HelpStarterPromptsView(
                        hasAppContext: hasAppContext,
                        palette: palette,
                        onSelectPrompt: onSelectStarterPrompt
                    )
                }

                if let pendingPreview = coordinator.help.pendingCloudPreview {
                    HelpCloudConsentCard(
                        preview: pendingPreview,
                        onApprove: onApproveCloudConsent,
                        onDecline: onDeclineCloudConsent
                    )
                }

                ForEach(coordinator.help.messages) { message in
                    HelpTranscriptMessageRow(
                        message: message,
                        palette: palette,
                        highlighter: highlighter
                    )
                    .id(message.id)
                }

                HelpStreamMetadataRow(
                    statusNote: driver.activeStatusNote,
                    tokenUsage: driver.lastTokenUsage,
                    isStreaming: isStreaming,
                    palette: palette
                )

                if case .interrupted(_, _, let canRetry, _, let reason) = coordinator.help.streamState {
                    HelpStreamRecoveryCard(
                        reason: reason,
                        canRetry: canRetry,
                        palette: palette,
                        onRetry: onRetryInterrupted,
                        onUseOffline: onUseOfflineAfterInterrupt
                    )
                }

                if !isFollowingBottom, let lastID = coordinator.help.messages.last?.id {
                    Button {
                        onJumpToLatest()
                        proxy.scrollTo(lastID, anchor: .bottom)
                    } label: {
                        Label("New Reply", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }
}

/// Recovery card displayed when a cloud or on-device stream drops or errors mid-response.
struct HelpStreamRecoveryCard: View {
    let reason: String
    let canRetry: Bool
    let palette: VelaPalette
    let onRetry: @MainActor () -> Void
    let onUseOffline: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard(borderTint: palette.attentionForeground) {
            VStack(alignment: .leading, spacing: 10) {
                VelaStatusTag("Connection Interrupted", systemImage: "exclamationmark.triangle", tone: .attention)

                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                GlassEffectContainer(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { recoveryButtons }
                        VStack(alignment: .leading, spacing: 8) { recoveryButtons }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var recoveryButtons: some View {
        if canRetry {
            Button("Retry", action: onRetry)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .frame(minHeight: 44)
        }
        Button("Use Offline Diagnostics", action: onUseOffline)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .frame(minHeight: 44)
    }
}

/// Subtle reasoning status indicator and final token count badge below the active thread.
struct HelpStreamMetadataRow: View {
    let statusNote: String?
    let tokenUsage: CloudTokenUsage?
    let isStreaming: Bool
    let palette: VelaPalette

    var body: some View {
        if let statusNote, !statusNote.isEmpty, isStreaming {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                if statusNote == "Reasoning…" {
                    Text("Reasoning…", comment: "Subtle indicator shown while a cloud model is reasoning.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                } else {
                    Text(verbatim: statusNote)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }
            .padding(.horizontal, 4)
        } else if !isStreaming, let usage = tokenUsage, usage.inputTokens != nil || usage.outputTokens != nil {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar")
                    .font(.caption2)
                    .accessibilityHidden(true)
                usageLabel(for: usage)
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(palette.tertiaryForeground)
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func usageLabel(for usage: CloudTokenUsage) -> some View {
        if let input = usage.inputTokens, let output = usage.outputTokens {
            Text(
                "Tokens: \(input) in · \(output) out",
                comment: "Compact token usage badge after a cloud reply. First value is input tokens, second is output tokens."
            )
        } else if let output = usage.outputTokens {
            Text(
                "Tokens: \(output) out",
                comment: "Compact token usage badge showing output tokens after a cloud reply."
            )
        } else if let input = usage.inputTokens {
            Text(
                "Tokens: \(input) in",
                comment: "Compact token usage badge showing input tokens after a cloud reply."
            )
        }
    }
}
