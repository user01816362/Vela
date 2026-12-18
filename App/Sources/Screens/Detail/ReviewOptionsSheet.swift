import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct ReviewOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var customDisplayName = ""
    @State private var customBundleID = ""
    @State private var customIconDigest: String?
    @State private var removedExtensionIDs: Set<String> = []
    @State private var hasLoadedDraft = false

    let coordinator: VelaAppCoordinator
    let appID: UUID
    let isEmbeddedInNavigationStack: Bool

    init(
        coordinator: VelaAppCoordinator,
        appID: UUID,
        isEmbeddedInNavigationStack: Bool = false
    ) {
        self.coordinator = coordinator
        self.appID = appID
        self.isEmbeddedInNavigationStack = isEmbeddedInNavigationStack
    }

    var body: some View {
        if isEmbeddedInNavigationStack {
            contentForm
        } else {
            NavigationStack {
                contentForm
            }
        }
    }

    private var contentForm: some View {
        let context = resolveTargetContext()
        let extensionDescriptors = buildExtensionDescriptors(from: context.extensionBundleIDs)
        let draftOptions = currentOptions(
            defaultName: context.defaultDisplayName,
            defaultBundleID: context.originalBundleID
        )
        let effectiveBundleID = draftOptions.customBundleIdentifier ?? context.originalBundleID
        let costEstimate = coordinator.capacityPlanner.recomputeAppIDCost(
            mainBundleID: effectiveBundleID,
            selectedExtensions: extensionDescriptors,
            existingAppIDs: [],
            quota: coordinator.activity.capacitySummary.appIDQuota
        )
        let warnings = draftOptions.consequenceWarnings(
            originalBundleID: context.originalBundleID,
            availableExtensions: extensionDescriptors
        )
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        return Form {
            Section {
                TextField(
                    "Display Name",
                    text: $customDisplayName,
                    prompt: context.defaultDisplayName.isEmpty
                        ? Text("App")
                        : Text(verbatim: context.defaultDisplayName)
                )
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Bundle Identifier", text: $customBundleID, prompt: Text(context.originalBundleID))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .environment(\.layoutDirection, .leftToRight)
                    LTRIsolatedText(context.originalBundleID, font: .caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("App Identity")
            } footer: {
                Text("Preserve defaults when updating an existing installation. Changing the bundle identifier creates a separate app identity and triggers a fresh slot and App ID check.")
            }

            Section("App Icon") {
                AdaptiveDetailRow(
                    "Icon Override",
                    value: customIconDigest == nil ? "Default Package Icon" : "Custom Icon Selected"
                )
                if let customIconDigest {
                    AdaptiveDetailRow("Icon Digest", technicalValue: String(customIconDigest.prefix(20)))
                    Button("Restore Default Icon", role: .destructive) {
                        self.customIconDigest = nil
                    }
                }
            }

            ReviewAppIDCostSection(
                appName: context.defaultDisplayName,
                estimate: costEstimate
            )

            if !extensionDescriptors.isEmpty {
                Section {
                    ForEach(extensionDescriptors, id: \.bundleIdentifier) { ext in
                        ExtensionToggleRow(
                            descriptor: ext,
                            removedIDs: $removedExtensionIDs
                        )
                    }
                } header: {
                    Text("Optional Extensions")
                } footer: {
                    Text("Removing an optional extension can lower App ID usage, but never frees an active device slot.")
                }
            }

            if !warnings.isEmpty {
                Section("What Will Change") {
                    ForEach(warnings, id: \.self) { warning in
                        Label {
                            Text(warning)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.attentionForeground)
                        }
                    }
                }
            }

            if draftOptions.hasModifications {
                Section {
                    Button("Reset to Package Defaults", role: .destructive) {
                        customDisplayName = ""
                        customBundleID = ""
                        customIconDigest = nil
                        removedExtensionIDs = []
                    }
                }
            }
        }
        .navigationTitle("Review Options")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isEmbeddedInNavigationStack {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    applyOptions(draftOptions)
                    dismiss()
                }
            }
        }
        .onAppear {
            guard !hasLoadedDraft else { return }
            hasLoadedDraft = true
            loadExistingDraft()
        }
    }

    private func resolveTargetContext() -> ReviewTargetContext {
        if let staged = coordinator.activity.stagedImports[appID] {
            return ReviewTargetContext(
                defaultDisplayName: staged.packageReport.displayName,
                originalBundleID: staged.packageReport.bundleIdentifier,
                extensionBundleIDs: staged.packageReport.embeddedExtensionBundleIDs
            )
        }
        if let record = coordinator.library.record(id: appID) {
            return ReviewTargetContext(
                defaultDisplayName: record.displayName,
                originalBundleID: record.bundleIdentifier,
                extensionBundleIDs: record.embeddedExtensionBundleIDs
            )
        }
        return ReviewTargetContext(
            defaultDisplayName: "",
            originalBundleID: "app.vela.unknown",
            extensionBundleIDs: []
        )
    }

    private func buildExtensionDescriptors(from bundleIDs: [String]) -> [ExtensionDescriptor] {
        bundleIDs.map { extID in
            let suffix = extID.split(separator: ".").last.map(String.init) ?? extID
            return ExtensionDescriptor(
                bundleIdentifier: extID,
                displayName: suffix,
                isOptional: true,
                isSelected: !removedExtensionIDs.contains(extID),
                lostFunctionalityIfRemoved: "Disables \(suffix) extension features."
            )
        }
    }

    private func currentOptions(
        defaultName: String,
        defaultBundleID: String
    ) -> IPACustomizationOptions {
        let trimmedName = customDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBundle = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return IPACustomizationOptions(
            customDisplayName: (!trimmedName.isEmpty && trimmedName != defaultName) ? trimmedName : nil,
            customBundleIdentifier: (!trimmedBundle.isEmpty && trimmedBundle != defaultBundleID) ? trimmedBundle : nil,
            customIconDigest: customIconDigest,
            removedExtensionBundleIDs: removedExtensionIDs
        )
    }

    private func loadExistingDraft() {
        if let staged = coordinator.activity.stagedImports[appID] {
            customDisplayName = staged.customization.customDisplayName ?? ""
            customBundleID = staged.customization.customBundleIdentifier ?? ""
            customIconDigest = staged.customization.customIconDigest
            removedExtensionIDs = staged.customization.removedExtensionBundleIDs
        }
    }

    private func applyOptions(_ options: IPACustomizationOptions) {
        if var staged = coordinator.activity.stagedImports[appID] {
            staged.customization = options
            coordinator.activity.stageImport(staged)
            return
        }
        if var record = coordinator.library.record(id: appID) {
            if let name = options.customDisplayName {
                record.displayName = name
            }
            if let bundleID = options.customBundleIdentifier {
                record.bundleIdentifier = bundleID
            }
            coordinator.library.upsert(record)
        }
    }
}

private struct ReviewTargetContext {
    let defaultDisplayName: String
    let originalBundleID: String
    let extensionBundleIDs: [String]
}

private struct ReviewAppIDCostSection: View {
    let appName: String
    let estimate: AppIDCostEstimate

    var body: some View {
        Section("App ID Cost") {
            if appName.isEmpty {
                Text("This app needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(appName) needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VelaStatusTag(
                estimate.fitsAvailableQuota ? "Fits available App IDs" : "Exceeds available App IDs",
                tone: estimate.fitsAvailableQuota ? .positive : .attention
            )

            if let releaseDate = estimate.nextReleaseDate {
                AdaptiveDetailRow("Next Expected Release") {
                    Text(releaseDate, format: .dateTime.month().day().hour().minute())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ExtensionToggleRow: View {
    let descriptor: ExtensionDescriptor
    @Binding var removedIDs: Set<String>

    var body: some View {
        let isIncluded = !removedIDs.contains(descriptor.bundleIdentifier)

        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $removedIDs[includesExtension: descriptor.bundleIdentifier]) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.displayName)
                        .font(.subheadline.weight(.medium))
                    LTRIsolatedText(descriptor.bundleIdentifier, font: .caption, isSelectable: false)
                        .foregroundStyle(.secondary)
                }
            }

            if !isIncluded {
                Text(
                    "Features provided by \(descriptor.displayName) (such as widgets or share extensions) will stop working.",
                    comment: "Explanation shown when an optional embedded app extension is unchecked."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

private extension Set where Element == String {
    subscript(includesExtension bundleID: String) -> Bool {
        get { !contains(bundleID) }
        set {
            if newValue {
                remove(bundleID)
            } else {
                insert(bundleID)
            }
        }
    }
}

private extension Binding where Value == Set<String> {
    subscript(includesExtension bundleID: String) -> Binding<Bool> {
        self[dynamicMember: \.[includesExtension: bundleID]]
    }
}
