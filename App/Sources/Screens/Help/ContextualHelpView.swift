import SwiftUI
import VelaAssistant
import VelaCore
import VelaDesignSystem

private struct CloudSettingsSheetTarget: Identifiable, Equatable {
    let id = UUID()
    let providerID: String?
}

/// Offline-first contextual Help surface working identically as an iPhone resizable sheet
/// or iPad trailing inspector. Leads with live deterministic guidance + real UI actions and
/// expands optionally into a streaming conversation with voice dictation and opt-in cloud SSE.
public struct ContextualHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var driver = ContextualHelpDriver()
    @State private var dictation = VoiceDictationController()
    @State private var approvedCloudConsent: CloudTransmissionConsent? = nil
    @State private var providerNotice: HelpBannerNotice? = nil
    @State private var highlighter = SyntaxTokenHighlighter()
    @State private var isFollowingBottom: Bool = true
    @State private var cloudSettingsTarget: CloudSettingsSheetTarget? = nil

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
                            HelpContextChipHeader(coordinator: coordinator, palette: palette) {
                                coordinator.help.isContextChipAttached = false
                                Task { await driver.refreshDeterministicGuidance(coordinator: coordinator) }
                            }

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
                                    Task { await driver.refreshDeterministicGuidance(coordinator: coordinator) }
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
                                        Task { await driver.refreshDeterministicGuidance(coordinator: coordinator) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }

                            if let providerNotice {
                                providerNoticeBanner(providerNotice)
                            }

                            HelpConversationSectionView(
                                coordinator: coordinator,
                                driver: driver,
                                isStreaming: isStreamingActive,
                                isFollowingBottom: isFollowingBottom,
                                palette: palette,
                                highlighter: highlighter,
                                proxy: proxy,
                                onSelectStarterPrompt: { prompt in
                                    coordinator.help.isConversationExpanded = true
                                    triggerSend(questionOverride: prompt, approvedConsent: approvedCloudConsent)
                                },
                                onApproveCloudConsent: approveCloudConsent,
                                onDeclineCloudConsent: declineCloudConsent,
                                onRetryInterrupted: {
                                    triggerSend(
                                        questionOverride: driver.lastSubmittedQuestion,
                                        appendUserMessage: false,
                                        approvedConsent: approvedCloudConsent
                                    )
                                },
                                onUseOfflineAfterInterrupt: {
                                    approvedCloudConsent = nil
                                    Task {
                                        await driver.emitOfflineFallbackReply(
                                            coordinator: coordinator,
                                            question: driver.lastSubmittedQuestion
                                        )
                                    }
                                },
                                onJumpToLatest: { isFollowingBottom = true }
                            )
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
                    HelpComposerBarView(
                        draftText: $help.draftText,
                        isStreaming: isStreamingActive,
                        dictation: dictation,
                        palette: palette,
                        onToggleDictation: {
                            dictation.toggleListening(locale: locale, existingDraft: coordinator.help.draftText) { updated in
                                coordinator.help.draftText = updated
                            }
                        },
                        onStop: { driver.stopStreaming(coordinator: coordinator) },
                        onSend: { triggerSend(approvedConsent: approvedCloudConsent) }
                    )
                }
            }
            .navigationTitle(navigationHeaderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: helpAnchorTaskKey) {
                await driver.syncProviders(coordinator: coordinator)
                await syncAnchorAndRefreshGuidance()
            }
            .onChange(of: coordinator.help.draftText) { _, newValue in
                driver.persistDraft(newValue, coordinator: coordinator)
            }
            .onDisappear {
                dictation.cancel()
            }
            .sheet(item: $cloudSettingsTarget) { target in
                CloudProviderSettingsSheet(
                    keyStore: driver.cloudAPIKeyStore,
                    initialProviderID: target.providerID
                ) {
                    await handleCloudSettingsUpdated()
                }
                .velaAppearance(coordinator.appearanceMode)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { closeHelpSurface() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HelpProviderPrivacyMenu(
                        providers: coordinator.help.availableProviders,
                        selectedProvider: coordinator.help.selectedProvider,
                        configuredCloudProviderIDs: driver.configuredCloudProviderIDs,
                        selectedEffort: coordinator.help.selectedEffort,
                        redactedTranscriptMarkdown: driver.buildRedactedTranscriptExport(coordinator: coordinator),
                        onSelectProvider: { selectProvider($0) },
                        onSelectEffort: { level in
                            coordinator.help.selectedEffort = level
                            Task { await coordinator.providerRouter.setReasoningEffort(level) }
                        },
                        onOpenCloudSettings: {
                            cloudSettingsTarget = CloudSettingsSheetTarget(providerID: nil)
                        },
                        onStartFresh: {
                            dictation.cancel()
                            approvedCloudConsent = nil
                            providerNotice = nil
                            driver.startFreshThread(coordinator: coordinator)
                        }
                    )
                }
            }
        }
    }

    private var isStreamingActive: Bool {
        if case .streaming = coordinator.help.streamState { return true }
        return false
    }

    private var navigationHeaderTitle: LocalizedStringResource {
        if let appName = coordinator.help.anchorAppName, !appName.isEmpty {
            return "Ask about \(appName)"
        }
        return "Vela Help"
    }

    @ViewBuilder
    private func providerNoticeBanner(_ notice: HelpBannerNotice) -> some View {
        switch notice {
        case .localized(let resource):
            VelaStatusBanner(resource, systemImage: "info.circle", tone: .neutral)
        case .verbatim(let text):
            VelaStatusBanner(verbatim: text, systemImage: "info.circle", tone: .neutral)
        }
    }

    private func approveCloudConsent(_ consent: CloudTransmissionConsent) {
        let pendingQuestion = coordinator.help.pendingQuestionForConsent
        approvedCloudConsent = consent
        coordinator.help.pendingCloudPreview = nil
        coordinator.help.pendingQuestionForConsent = nil
        triggerSend(
            questionOverride: pendingQuestion,
            appendUserMessage: pendingQuestion == nil,
            approvedConsent: consent
        )
    }

    private func declineCloudConsent() {
        coordinator.help.pendingCloudPreview = nil
        coordinator.help.pendingQuestionForConsent = nil
        selectProvider(AssistantProviderDescriptor.offlineDeterministicPreset())
        providerNotice = .localized(
            LocalizedStringResource(
                "Kept conversation offline. No data left this device.",
                comment: "Reassurance notice after declining cloud transmission."
            )
        )
    }

    private func closeHelpSurface() {
        dictation.cancel()
        driver.stopStreaming(coordinator: coordinator)
        if isInspectorMode {
            coordinator.router.isHelpInspectorPresented = false
        } else {
            dismiss()
        }
    }

    private var helpAnchorTaskKey: String {
        "\(coordinator.router.helpAnchorAppID?.uuidString ?? "none")|\(coordinator.router.helpAnchorJobID?.uuidString ?? "none")"
    }

    private func syncAnchorAndRefreshGuidance() async {
        let appID = coordinator.router.helpAnchorAppID
        let jobID = coordinator.router.helpAnchorJobID
        let app = appID.flatMap { coordinator.library.record(id: $0) }
        let job = jobID.flatMap { coordinator.activity.job(id: $0) }
        coordinator.help.anchorAppID = appID
        coordinator.help.anchorJobID = jobID
        coordinator.help.anchorAppName = app?.displayName ?? job?.appName
        coordinator.help.isContextChipAttached = (app != nil || job != nil)
        await driver.restoreThreadAndDraft(coordinator: coordinator)
        await driver.refreshDeterministicGuidance(coordinator: coordinator)
    }

    private func selectProvider(_ provider: AssistantProviderDescriptor) {
        coordinator.help.selectedProviderID = provider.id
        approvedCloudConsent = nil
        coordinator.help.pendingCloudPreview = nil
        coordinator.help.pendingQuestionForConsent = nil
        let effortResolution = provider.resolveEffort(coordinator.help.selectedEffort)
        coordinator.help.selectedEffort = effortResolution.effective.level

        if provider.executionLocation.isCloud && !driver.configuredCloudProviderIDs.contains(provider.id) {
            promptForMissingAPIKey(provider)
        } else {
            providerNotice = .verbatim(effortResolution.notice ?? provider.executionLocation.displayLabel)
        }

        let threadID = coordinator.help.threadID
        let journal = driver.buildEvidenceJournal(coordinator: coordinator)
        Task {
            let policy = await coordinator.redactionPolicy(using: driver.cloudAPIKeyStore)
            _ = try? await coordinator.providerRouter.switchProvider(
                to: provider.id,
                threadID: threadID,
                journal: journal,
                explicitApprovalAfterPartialOutput: true,
                policy: policy
            )
        }
    }

    private func handleCloudSettingsUpdated() async {
        await driver.syncProviders(coordinator: coordinator)
        let selected = coordinator.help.selectedProvider
        if selected.executionLocation.isCloud,
           driver.configuredCloudProviderIDs.contains(selected.id),
           let pendingQuestion = coordinator.help.pendingQuestionForConsent,
           !pendingQuestion.isEmpty {
            providerNotice = nil
            triggerSend(questionOverride: pendingQuestion, appendUserMessage: false, approvedConsent: nil)
        }
    }

    private func promptForMissingAPIKey(_ provider: AssistantProviderDescriptor) {
        providerNotice = .localized(
            LocalizedStringResource(
                "Save an API key for \(provider.displayName) to stream from the cloud, or stay with Offline Diagnostics.",
                comment: "Notice shown when selecting a cloud AI provider that does not yet have a saved API key."
            )
        )
        cloudSettingsTarget = CloudSettingsSheetTarget(providerID: provider.id)
    }

    private func triggerSend(
        questionOverride: String? = nil,
        appendUserMessage: Bool = true,
        approvedConsent: CloudTransmissionConsent?
    ) {
        driver.sendFollowUp(
            coordinator: coordinator,
            locale: locale,
            questionOverride: questionOverride,
            appendUserMessage: appendUserMessage,
            approvedConsent: approvedConsent,
            onProviderNotice: { providerNotice = $0 },
            onMissingAPIKey: promptForMissingAPIKey
        )
    }
}
