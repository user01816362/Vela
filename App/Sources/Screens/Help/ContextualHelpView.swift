import SwiftUI
import VelaAssistant
import VelaCore
import VelaDesignSystem

/// Offline-first contextual Help surface working identically as an iPhone resizable sheet
/// or iPad trailing inspector. Leads with deterministic guidance + real UI actions and
/// expands optionally into a streaming conversation with strict privacy & cloud consent.
public struct ContextualHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var approvedCloudConsent: CloudTransmissionConsent? = nil
    @State private var providerNotice: HelpBannerNotice? = nil
    @State private var highlighter = SyntaxTokenHighlighter()
    @State private var isFollowingBottom: Bool = true

    public let coordinator: VelaAppCoordinator
    public let isInspectorMode: Bool

    public init(coordinator: VelaAppCoordinator, isInspectorMode: Bool) {
        self.coordinator = coordinator
        self.isInspectorMode = isInspectorMode
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            contextChipHeader(palette: palette)

                            if coordinator.help.isAnswerOutdated,
                               let answer = coordinator.help.deterministicAnswer,
                               let notice = answer.stalenessNotice(comparedTo: coordinator.help.currentContextFingerprint) {
                                VelaStatusBanner(
                                    "Guidance may be outdated",
                                    message: "\(notice)",
                                    systemImage: "arrow.triangle.2.circlepath",
                                    tone: .attention,
                                    actionTitle: "Refresh Guidance"
                                ) {
                                    ContextualHelpDriver.refreshDeterministicGuidance(coordinator: coordinator)
                                }
                            }

                            if let answer = coordinator.help.deterministicAnswer {
                                DeterministicGuidanceCardView(answer: answer, palette: palette) { target in
                                    coordinator.router.open(target)
                                }
                            } else {
                                VelaEmptyStateView(
                                    "Offline Diagnostics Ready",
                                    systemImage: "questionmark.circle",
                                    description: "Open Explain beside any blocker or inspect current signing, slot, and queue evidence offline."
                                ) {
                                    Button("Inspect Current State") {
                                        ContextualHelpDriver.refreshDeterministicGuidance(coordinator: coordinator)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }

                            if let providerNotice {
                                switch providerNotice {
                                case .localized(let resource):
                                    VelaStatusBanner(
                                        resource,
                                        systemImage: "info.circle",
                                        tone: .neutral
                                    )
                                case .verbatim(let text):
                                    VelaStatusBanner(
                                        verbatim: text,
                                        systemImage: "info.circle",
                                        tone: .neutral
                                    )
                                }
                            }

                            expandableConversationSection(palette: palette, proxy: proxy)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(palette.groupedBackground)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        let distanceFromBottom = geometry.contentSize.height
                            - (geometry.contentOffset.y + geometry.containerSize.height)
                        return distanceFromBottom <= 48
                    } action: { _, isNearBottom in
                        isFollowingBottom = isNearBottom
                    }
                    .onChange(of: coordinator.help.messages.count) { _, _ in
                        if isFollowingBottom, let lastID = coordinator.help.messages.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }

                if coordinator.help.isConversationExpanded {
                    @Bindable var help = coordinator.help
                    let isStreaming: Bool = {
                        if case .streaming = help.streamState { return true }
                        return false
                    }()
                    HelpComposerBarView(
                        draftText: $help.draftText,
                        isStreaming: isStreaming,
                        palette: palette,
                        onStop: { coordinator.help.stopStreaming() },
                        onSend: { triggerSend(approvedConsent: approvedCloudConsent) }
                    )
                }
            }
            .navigationTitle(navigationHeaderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: helpAnchorTaskKey) {
                syncAnchorAndRefreshGuidance()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        closeHelpSurface()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HelpProviderPrivacyMenu(
                        providers: coordinator.help.availableProviders,
                        selectedProvider: coordinator.help.selectedProvider,
                        selectedEffort: coordinator.help.selectedEffort,
                        redactedTranscriptMarkdown: ContextualHelpDriver.buildRedactedTranscriptExport(coordinator: coordinator),
                        onSelectProvider: { provider in
                            selectProvider(provider)
                        },
                        onSelectEffort: { level in
                            coordinator.help.selectedEffort = level
                            Task { await coordinator.providerRouter.setReasoningEffort(level) }
                        },
                        onStartFresh: {
                            approvedCloudConsent = nil
                            providerNotice = nil
                            coordinator.help.startFreshThread()
                        }
                    )
                }
            }
        }
    }

    private var navigationHeaderTitle: LocalizedStringResource {
        if let appName = coordinator.help.anchorAppName, !appName.isEmpty {
            return "Ask about \(appName)"
        }
        return "Vela Help"
    }

    private func contextChipHeader(palette: VelaPalette) -> some View {
        HStack(spacing: 8) {
            if coordinator.help.isContextChipAttached, let appName = coordinator.help.anchorAppName {
                HStack(spacing: 6) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(verbatim: appName)
                        .font(.caption.weight(.medium))
                    Button {
                        coordinator.help.isContextChipAttached = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                    }
                    .accessibilityLabel(
                        Text(
                            "Remove \(appName) context",
                            comment: "VoiceOver label for removing the attached app context chip in Help."
                        )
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

    @ViewBuilder
    private func expandableConversationSection(
        palette: VelaPalette,
        proxy: ScrollViewProxy
    ) -> some View {
        if !coordinator.help.isConversationExpanded {
            Button {
                coordinator.help.isConversationExpanded = true
            } label: {
                Label("Ask a follow-up question", systemImage: "bubble.left.and.text.bubble.right")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let retained = coordinator.help.retainedContextSummary {
                    RetainedContextDisclosureView(summary: retained)
                }

                if let pendingPreview = coordinator.help.pendingCloudPreview {
                    HelpCloudConsentCard(
                        preview: pendingPreview,
                        onApprove: { consent in
                            let pendingQuestion = coordinator.help.pendingQuestionForConsent
                            approvedCloudConsent = consent
                            coordinator.help.pendingCloudPreview = nil
                            coordinator.help.pendingQuestionForConsent = nil
                            if let pendingQuestion, !pendingQuestion.isEmpty {
                                ContextualHelpDriver.sendFollowUp(
                                    coordinator: coordinator,
                                    locale: locale,
                                    questionOverride: pendingQuestion,
                                    appendUserMessage: false,
                                    approvedConsent: consent,
                                    onProviderNotice: { notice in
                                        providerNotice = notice
                                    }
                                )
                            } else {
                                triggerSend(approvedConsent: consent)
                            }
                        },
                        onDecline: {
                            coordinator.help.pendingCloudPreview = nil
                            coordinator.help.pendingQuestionForConsent = nil
                            let offline = AssistantProviderDescriptor.offlineDeterministicPreset()
                            selectProvider(offline)
                            providerNotice = .localized(
                                LocalizedStringResource(
                                    "Kept conversation offline. No data left this device.",
                                    comment: "Reassurance notice after declining cloud transmission."
                                )
                            )
                        }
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

                if !isFollowingBottom, let lastID = coordinator.help.messages.last?.id {
                    Button {
                        isFollowingBottom = true
                        proxy.scrollTo(lastID, anchor: .bottom)
                    } label: {
                        Label("New Reply", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func closeHelpSurface() {
        coordinator.help.stopStreaming()
        if isInspectorMode {
            coordinator.router.isHelpInspectorPresented = false
        } else {
            dismiss()
        }
    }

    private var helpAnchorTaskKey: String {
        "\(coordinator.router.helpAnchorAppID?.uuidString ?? "none")|\(coordinator.router.helpAnchorJobID?.uuidString ?? "none")"
    }

    private func syncAnchorAndRefreshGuidance() {
        let appID = coordinator.router.helpAnchorAppID
        let jobID = coordinator.router.helpAnchorJobID
        let app = appID.flatMap { coordinator.library.record(id: $0) }
        let job = jobID.flatMap { coordinator.activity.job(id: $0) }
        coordinator.help.anchorAppID = appID
        coordinator.help.anchorJobID = jobID
        coordinator.help.anchorAppName = app?.displayName ?? job?.appName
        coordinator.help.isContextChipAttached = (app != nil || job != nil)
        ContextualHelpDriver.refreshDeterministicGuidance(coordinator: coordinator)
    }

    private func selectProvider(_ provider: AssistantProviderDescriptor) {
        coordinator.help.selectedProviderID = provider.id
        approvedCloudConsent = nil
        coordinator.help.pendingCloudPreview = nil
        coordinator.help.pendingQuestionForConsent = nil
        let effortResolution = provider.resolveEffort(coordinator.help.selectedEffort)
        coordinator.help.selectedEffort = effortResolution.effective.level
        providerNotice = .verbatim(effortResolution.notice ?? provider.executionLocation.displayLabel)
        let threadID = coordinator.help.threadID
        let journal = ContextualHelpDriver.buildEvidenceJournal(coordinator: coordinator)
        let policy = RedactionPolicy.fromApps(coordinator.library.records)
        Task {
            _ = try? await coordinator.providerRouter.switchProvider(
                to: provider.id,
                threadID: threadID,
                journal: journal,
                explicitApprovalAfterPartialOutput: true,
                policy: policy
            )
        }
    }

    private func triggerSend(approvedConsent: CloudTransmissionConsent?) {
        ContextualHelpDriver.sendFollowUp(
            coordinator: coordinator,
            locale: locale,
            approvedConsent: approvedConsent,
            onProviderNotice: { notice in
                providerNotice = notice
            }
        )
    }
}
