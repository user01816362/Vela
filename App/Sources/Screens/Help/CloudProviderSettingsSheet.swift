import SwiftUI
import VelaAssistant
import VelaCore
import VelaDesignSystem

private struct CloudKeyNotice: Equatable, Sendable {
    let title: LocalizedStringResource
    let tone: VelaStatusTone
}

/// Grouped Settings sheet for configuring optional opt-in cloud AI provider API keys
/// inside Vela's host-only Keychain vault (OpenAI, Anthropic Claude, Google Gemini).
public struct CloudProviderSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var configuredProviderIDs: Set<String> = []
    @State private var expandedProviderID: String? = nil
    @State private var apiKeyDraft: String = ""
    @State private var pendingRemovalProvider: AssistantProviderDescriptor? = nil
    @State private var notice: CloudKeyNotice? = nil
    @State private var isWorking: Bool = false
    @State private var saveFeedbackCount: Int = 0

    public let keyStore: CloudAPIKeyStore
    public let initialProviderID: String?
    public let onConfigurationChanged: @MainActor () async -> Void

    public init(
        keyStore: CloudAPIKeyStore,
        initialProviderID: String? = nil,
        onConfigurationChanged: @escaping @MainActor () async -> Void = {}
    ) {
        self.keyStore = keyStore
        self.initialProviderID = initialProviderID
        self.onConfigurationChanged = onConfigurationChanged
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            List {
                if let notice {
                    Section {
                        VelaStatusBanner(
                            notice.title,
                            tone: notice.tone
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    ForEach(AssistantProviderDescriptor.verifiedCloudPresets) { provider in
                        providerRow(provider, palette: palette)
                    }
                } header: {
                    Text(
                        "Opt-In Cloud Providers",
                        comment: "Settings section header listing supported opt-in cloud AI providers."
                    )
                } footer: {
                    Text(
                        "API keys stay in Vela's host-only Keychain. They are never shared with VelaLiveProcess, never exported in backups or support reports, and always redacted from outgoing prompts.",
                        comment: "Security footer explaining host-only Keychain isolation for cloud AI API keys."
                    )
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
            .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
            .velaScrollEdgeFade()
            .navigationTitle("Cloud Providers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .velaSuccessFeedback(trigger: saveFeedbackCount)
            .confirmationDialog(
                "Remove API Key?",
                item: $pendingRemovalProvider,
                titleVisibility: .visible
            ) { provider in
                Button("Remove Key", role: .destructive) {
                    Task { await removeKey(for: provider) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { provider in
                Text(
                    "Removes the saved API key for \(provider.displayName) from Vela's host-only Keychain.",
                    comment: "Confirmation dialog message before deleting a cloud AI provider API key."
                )
            }
            .task {
                await reloadConfiguredProviders()
                if expandedProviderID == nil, let initialProviderID { expandedProviderID = initialProviderID }
            }
        }
    }

    private func providerRow(
        _ provider: AssistantProviderDescriptor,
        palette: VelaPalette
    ) -> some View {
        let hasSavedKey = configuredProviderIDs.contains(provider.id)
        let isExpanded = expandedProviderID == provider.id

        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: provider.displayName)
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                    Spacer(minLength: 8)
                    keyStatusTag(isConfigured: hasSavedKey)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: provider.displayName)
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                    keyStatusTag(isConfigured: hasSavedKey)
                }
            }

            if let endpoint = provider.endpointURL?.absoluteString {
                AdaptiveDetailRow("Endpoint", technicalValue: endpoint)
            }

            AdaptiveDetailRow("Model", technicalValue: provider.modelIdentifier)

            Text(verbatim: provider.retentionPolicySummary)
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            if isExpanded {
                keyEditorSection(for: provider, hasSavedKey: hasSavedKey, palette: palette)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        configureButton(for: provider, hasSavedKey: hasSavedKey)
                        if hasSavedKey {
                            removeTriggerButton(for: provider)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        configureButton(for: provider, hasSavedKey: hasSavedKey)
                        if hasSavedKey {
                            removeTriggerButton(for: provider)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func keyStatusTag(isConfigured: Bool) -> some View {
        let title: LocalizedStringResource = isConfigured
            ? LocalizedStringResource("Key Saved", comment: "Status badge when a cloud AI provider API key is stored in host-only Keychain.")
            : LocalizedStringResource("Not Configured", comment: "Status badge when a cloud AI provider has no API key saved yet.")
        return VelaStatusTag(
            title,
            systemImage: isConfigured ? "checkmark.shield.fill" : "key",
            tone: isConfigured ? .positive : .neutral
        )
    }

    private func configureButton(
        for provider: AssistantProviderDescriptor,
        hasSavedKey: Bool
    ) -> some View {
        let buttonTitle: LocalizedStringResource = hasSavedKey
            ? LocalizedStringResource("Replace Key", comment: "Button opening editor to replace an existing cloud AI API key.")
            : LocalizedStringResource("Add API Key", comment: "Button opening editor to save a new cloud AI API key.")
        return Button {
            apiKeyDraft = ""
            notice = nil
            expandedProviderID = provider.id
        } label: {
            Text(buttonTitle)
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    private func removeTriggerButton(for provider: AssistantProviderDescriptor) -> some View {
        Button(role: .destructive) {
            pendingRemovalProvider = provider
        } label: {
            Text("Remove Key")
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(isWorking)
    }

    private func keyEditorSection(
        for provider: AssistantProviderDescriptor,
        hasSavedKey: Bool,
        palette: VelaPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SecureField("Paste API key", text: $apiKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    palette.elevatedSurface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityLabel(
                    Text(
                        "API key for \(provider.displayName)",
                        comment: "Accessibility label for secure API key input field."
                    )
                )

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    editorActionButtons(for: provider, hasSavedKey: hasSavedKey)
                }
                VStack(alignment: .leading, spacing: 8) {
                    editorActionButtons(for: provider, hasSavedKey: hasSavedKey)
                }
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func editorActionButtons(
        for provider: AssistantProviderDescriptor,
        hasSavedKey: Bool
    ) -> some View {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        Button {
            Task { await saveKey(for: provider) }
        } label: {
            Text("Save to Keychain")
                .frame(minHeight: 36)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(trimmed.isEmpty || isWorking)

        Button("Cancel") {
            apiKeyDraft = ""
            expandedProviderID = nil
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)
        .disabled(isWorking)

        if hasSavedKey {
            removeTriggerButton(for: provider)
        }
    }

    private func reloadConfiguredProviders() async {
        let indexed = (try? await keyStore.configuredProviderIDs()) ?? []
        var verified: Set<String> = []
        for preset in AssistantProviderDescriptor.verifiedCloudPresets {
            if indexed.contains(preset.id),
               let key = try? await keyStore.loadAPIKey(forProviderID: preset.id),
               !key.isEmpty {
                verified.insert(preset.id)
            }
        }
        configuredProviderIDs = verified
    }

    private func saveKey(for provider: AssistantProviderDescriptor) async {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isWorking = true
        defer { isWorking = false }

        do {
            try await keyStore.saveAPIKey(trimmed, forProviderID: provider.id)
            apiKeyDraft = ""
            expandedProviderID = nil
            await reloadConfiguredProviders()
            await onConfigurationChanged()
            saveFeedbackCount += 1
            notice = CloudKeyNotice(
                title: LocalizedStringResource(
                    "Saved API key for \(provider.displayName) in Vela's host-only Keychain.",
                    comment: "Confirmation banner after saving a cloud provider API key to host-only Keychain."
                ),
                tone: .positive
            )
        } catch {
            notice = CloudKeyNotice(
                title: LocalizedStringResource(
                    "Unable to save API key for \(provider.displayName) in Keychain.",
                    comment: "Error banner when saving a cloud provider API key to Keychain fails."
                ),
                tone: .critical
            )
        }
    }

    private func removeKey(for provider: AssistantProviderDescriptor) async {
        isWorking = true
        defer { isWorking = false }

        do {
            try await keyStore.removeAPIKey(forProviderID: provider.id)
            if expandedProviderID == provider.id {
                apiKeyDraft = ""
                expandedProviderID = nil
            }
            await reloadConfiguredProviders()
            await onConfigurationChanged()
            notice = CloudKeyNotice(
                title: LocalizedStringResource(
                    "Removed API key for \(provider.displayName) from Keychain.",
                    comment: "Confirmation banner after removing a cloud provider API key from host-only Keychain."
                ),
                tone: .neutral
            )
        } catch {
            notice = CloudKeyNotice(
                title: LocalizedStringResource(
                    "Unable to remove API key for \(provider.displayName) from Keychain.",
                    comment: "Error banner when removing a cloud provider API key from Keychain fails."
                ),
                tone: .critical
            )
        }
    }
}
