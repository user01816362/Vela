import SwiftUI
import VelaAssistant
import VelaDesignSystem

/// Model, effort, execution-location, and privacy controls menu plus Cloud Transmission
/// Consent preview and "View retained context" disclosure for `ContextualHelpView`.
struct HelpProviderPrivacyMenu: View {
    let providers: [AssistantProviderDescriptor]
    let selectedProvider: AssistantProviderDescriptor
    let configuredCloudProviderIDs: Set<String>
    let selectedEffort: ReasoningEffortLevel
    let redactedTranscriptMarkdown: String
    let onSelectProvider: @MainActor (AssistantProviderDescriptor) -> Void
    let onSelectEffort: @MainActor (ReasoningEffortLevel) -> Void
    let onOpenCloudSettings: @MainActor () -> Void
    let onStartFresh: @MainActor () -> Void

    var body: some View {
        Menu {
            Section("Execution Location") {
                ForEach(providers) { provider in
                    Button {
                        onSelectProvider(provider)
                    } label: {
                        providerMenuLabel(for: provider)
                    }
                }
            }

            Section("Cloud Setup") {
                Button {
                    onOpenCloudSettings()
                } label: {
                    Label("Cloud Providers & API Keys…", systemImage: "key.icloud")
                }
            }

            if selectedProvider.supportedReasoningEfforts.count > 1 {
                Section("Reasoning Effort") {
                    ForEach(selectedProvider.supportedReasoningEfforts, id: \.level) { option in
                        Button {
                            onSelectEffort(option.level)
                        } label: {
                            if option.level == selectedEffort {
                                Label(option.displayName, systemImage: "checkmark")
                            } else {
                                Text(verbatim: option.displayName)
                            }
                        }
                    }
                }
            }

            Section("Conversation") {
                if !redactedTranscriptMarkdown.isEmpty {
                    ShareLink(
                        item: redactedTranscriptMarkdown,
                        subject: Text("Vela Help Transcript", comment: "Share sheet subject for exported redacted help transcript.")
                    ) {
                        Label("Export Redacted Transcript", systemImage: "square.and.arrow.up")
                    }
                }

                Button(role: .destructive) {
                    onStartFresh()
                } label: {
                    Label("Start Fresh Thread", systemImage: "trash")
                }
            }
        } label: {
            Label("Model & Privacy", systemImage: "slider.horizontal.3")
                .font(.footnote.weight(.medium))
        }
        .accessibilityHint(
            Text(
                "Choose offline diagnostics, on-device model, or opt-in provider, adjust effort, or clear this thread without affecting apps.",
                comment: "VoiceOver hint for the Help model and privacy options menu."
            )
        )
    }

    @ViewBuilder
    private func providerMenuLabel(for provider: AssistantProviderDescriptor) -> some View {
        let needsKey = provider.executionLocation.isCloud && !configuredCloudProviderIDs.contains(provider.id)
        if provider.id == selectedProvider.id {
            Label {
                providerTitleText(for: provider, needsKey: needsKey)
            } icon: {
                Image(systemName: "checkmark")
            }
        } else if needsKey {
            Label {
                providerTitleText(for: provider, needsKey: true)
            } icon: {
                Image(systemName: "key")
            }
        } else {
            providerTitleText(for: provider, needsKey: false)
        }
    }

    private func providerTitleText(
        for provider: AssistantProviderDescriptor,
        needsKey: Bool
    ) -> Text {
        if needsKey {
            return Text(
                "\(provider.displayName) · API Key Needed",
                comment: "Provider picker row indicating an opt-in cloud provider requires a saved API key."
            )
        }
        return Text(verbatim: "\(provider.displayName) · \(provider.executionLocation.displayLabel)")
    }
}

/// Explicit opt-in consent card showing the exact redacted outgoing payload,
/// destination host, and retention summary before any cloud request leaves the device.
struct HelpCloudConsentCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let preview: RedactedOutgoingPreview
    let onApprove: @MainActor (CloudTransmissionConsent) -> Void
    let onDecline: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        VelaGroupedCard(borderTint: palette.attentionForeground) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VelaStatusTag("Cloud Transmission Preview", systemImage: "icloud.and.arrow.up", tone: .attention)
                    Spacer()
                    LTRIsolatedText(preview.destinationHost, font: .caption)
                        .foregroundStyle(palette.secondaryForeground)
                }

                Text(verbatim: preview.retentionPolicySummary)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                if !preview.redactionCategories.isEmpty {
                    Text(
                        "Redacted categories: \(preview.redactionCategories.map(\.rawValue).formatted())",
                        comment: "Lists categories scrubbed from an outgoing cloud help payload."
                    )
                    .font(.caption)
                    .foregroundStyle(palette.positiveForeground)
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    LTRIsolatedText(preview.previewText, font: .caption, isSelectable: true)
                        .foregroundStyle(palette.primaryForeground)
                        .padding(10)
                }
                .background(palette.codeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                GlassEffectContainer(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            consentButtons
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            consentButtons
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var consentButtons: some View {
        Button("Stay Offline") {
            onDecline()
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)

        Button("Approve & Send") {
            let consent = CloudTransmissionConsent(
                providerID: preview.providerID,
                approvedHost: preview.destinationHost,
                accountScopeID: preview.accountScopeID,
                approvedPreviewHash: preview.previewSHA256,
                includesAttachments: preview.attachmentCount > 0
            )
            onApprove(consent)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)
    }
}

/// Disclosure presenting what facts, constraints, and omitted turns were retained
/// in the outgoing model context ("View retained context").
struct RetainedContextDisclosureView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isExpanded: Bool = false

    let summary: RetainedContextSummary

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        VelaGroupedCard(cornerRadius: 12, padding: 12) {
            DisclosureGroup("View retained context", isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: summary.readableOverview)
                        .font(.footnote)
                        .foregroundStyle(palette.primaryForeground)
                        .fixedSize(horizontal: false, vertical: true)

                    if !summary.retainedFacts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Retained Facts", comment: "Subheading inside View retained context.")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryForeground)
                            ForEach(Array(summary.retainedFacts.enumerated()), id: \.offset) { _, fact in
                                Text(verbatim: "• \(fact)")
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryForeground)
                            }
                        }
                    }

                    if !summary.omittedMessageRanges.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Omitted Earlier Turns", comment: "Subheading for compacted turns kept in full local transcript.")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryForeground)
                            ForEach(summary.omittedMessageRanges, id: \.retrievalLinkID) { range in
                                Text(
                                    "Messages \(range.startIndex + 1)–\(range.endIndex + 1): \(range.reason)",
                                    comment: "Describes a range of older turns compacted from model context."
                                )
                                .font(.caption)
                                .foregroundStyle(palette.secondaryForeground)
                            }
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(palette.primaryForeground)
        }
    }
}
