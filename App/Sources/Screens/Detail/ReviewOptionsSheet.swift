import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

struct ReviewOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var customDisplayName = ""
    @State private var customBundleID = ""
    @State private var customIconDigest: String?
    @State private var draftCustomIconPNGData: Data?
    @State private var draftIconAccentHex: String?
    @State private var fallbackOriginalIconImage: Image?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isIconFileImporterPresented = false
    @State private var iconSelectionError: LocalizedStringResource?
    @State private var matchedProfile: StoredProvisioningProfile?
    @State private var removedExtensionIDs: Set<String> = []
    @State private var hasLoadedDraft = false

    let coordinator: VelaAppCoordinator
    let appID: UUID
    let isEmbeddedInNavigationStack: Bool
    private let customIconBinding: Binding<Data?>?
    private let originalIconPNGData: Data?

    init(
        coordinator: VelaAppCoordinator, appID: UUID, isEmbeddedInNavigationStack: Bool = false,
        customIconPNGData: Binding<Data?>? = nil, originalIconPNGData: Data? = nil
    ) {
        self.coordinator = coordinator
        self.appID = appID
        self.isEmbeddedInNavigationStack = isEmbeddedInNavigationStack
        self.customIconBinding = customIconPNGData
        self.originalIconPNGData = originalIconPNGData
    }

    var body: some View {
        if isEmbeddedInNavigationStack { contentForm } else { NavigationStack { contentForm } }
    }

    private var contentForm: some View {
        let context = resolveTargetContext()
        let extensionDescriptors = buildExtensionDescriptors(from: context.extensionBundleIDs)
        let draftOptions = currentOptions(defaultName: context.defaultDisplayName, defaultBundleID: context.originalBundleID)
        let effectiveBundleID = draftOptions.customBundleIdentifier ?? context.originalBundleID
        let previewName = draftOptions.customDisplayName ?? context.defaultDisplayName
        let costEstimate = coordinator.capacityPlanner.recomputeAppIDCost(
            mainBundleID: effectiveBundleID, selectedExtensions: extensionDescriptors,
            existingAppIDs: coordinator.existingRegisteredAppIDs(), quota: coordinator.activity.capacitySummary.appIDQuota
        )
        let warnings = draftOptions.consequenceWarnings(originalBundleID: context.originalBundleID, availableExtensions: extensionDescriptors)
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let previewImage = AppIconCache.shared.image(fromPNGData: draftCustomIconPNGData ?? originalIconPNGData) ?? fallbackOriginalIconImage
        let previewHex = draftIconAccentHex ?? context.existingIconAccentHex
        let profileTaskKey = "\(effectiveBundleID)::\(coordinator.storedProvisioningProfiles.count)::\(coordinator.signingIdentities.first?.fingerprintSHA256 ?? "")"

        return Form {
            appIconSection(previewName: previewName, previewImage: previewImage, previewHex: previewHex, palette: palette)

            Section {
                TextField("Display Name", text: $customDisplayName, prompt: context.defaultDisplayName.isEmpty ? Text("App") : Text(verbatim: context.defaultDisplayName))
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Bundle Identifier", text: $customBundleID, prompt: Text(context.originalBundleID))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.body.monospaced()).environment(\.layoutDirection, .leftToRight)
                    LTRIsolatedText(context.originalBundleID, font: .caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("App Identity")
            } footer: {
                Text("Preserve defaults when updating an existing installation. Changing the bundle identifier creates a separate app identity and triggers a fresh slot and App ID check.")
            }

            profilePreviewSection(palette: palette)
            ReviewAppIDCostSection(appName: context.defaultDisplayName, estimate: costEstimate)

            if !extensionDescriptors.isEmpty {
                Section {
                    ForEach(extensionDescriptors, id: \.bundleIdentifier) { ExtensionToggleRow(descriptor: $0, removedIDs: $removedExtensionIDs) }
                } header: {
                    Text("Optional Extensions")
                } footer: {
                    Text("Removing an optional extension can lower App ID usage, but never frees an active device slot.")
                }
            }

            if !warnings.isEmpty {
                Section("What Will Change") {
                    ForEach(warnings, id: \.self) { warning in
                        Label { Text(warning).font(.footnote).fixedSize(horizontal: false, vertical: true) }
                        icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.attentionForeground) }
                    }
                }
            }

            if draftOptions.hasModifications || draftCustomIconPNGData != nil {
                Section {
                    Button("Reset to Package Defaults", role: .destructive) {
                        customDisplayName = ""; customBundleID = ""; resetCustomIcon(); removedExtensionIDs = []
                    }
                }
            }
        }
        .velaScrollEdgeFade()
        .navigationTitle("Review Options")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isEmbeddedInNavigationStack { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button("Apply") { applyOptions(draftOptions); dismiss() } }
        }
        .fileImporter(isPresented: $isIconFileImporterPresented, allowedContentTypes: [.png, .jpeg]) { result in Task { await loadIconFromFiles(result) } }
        .onChange(of: selectedPhotoItem) { _, newItem in guard let newItem else { return }; Task { await loadIconFromPhotos(newItem) } }
        .task(id: profileTaskKey) { matchedProfile = await coordinator.matchingProvisioningProfile(forBundleID: effectiveBundleID, identity: coordinator.signingIdentities.first) }
        .onAppear { guard !hasLoadedDraft else { return }; hasLoadedDraft = true; loadExistingDraft() }
    }

    private func appIconSection(previewName: String, previewImage: Image?, previewHex: String?, palette: VelaPalette) -> some View {
        let hasCustomIcon = draftCustomIconPNGData != nil || customIconDigest != nil
        let statusTitle: LocalizedStringResource = hasCustomIcon ? "Custom Icon Selected" : "Original Package Icon"

        return Section {
            VStack(spacing: 14) {
                VelaAppIconBadge(appName: previewName.isEmpty ? "App" : previewName, image: previewImage, artworkColor: previewHex.flatMap(VelaRGBColor.init(hex:)), size: .custom(80))
                VStack(spacing: 3) {
                    Text(statusTitle).font(.subheadline.weight(.semibold)).foregroundStyle(palette.primaryForeground)
                    if let customIconDigest { LTRIsolatedText(String(customIconDigest.prefix(20)), font: .caption).foregroundStyle(palette.secondaryForeground) }
                }
                GlassEffectContainer(spacing: 10) {
                    if dynamicTypeSize.isAccessibilitySize { VStack(spacing: 8) { iconPickerButtons } }
                    else { ViewThatFits(in: .horizontal) { HStack(spacing: 10) { iconPickerButtons }; VStack(spacing: 8) { iconPickerButtons } } }
                }
                if hasCustomIcon {
                    Button("Reset to Original Icon", role: .destructive) { resetCustomIcon() }.font(.footnote.weight(.medium)).frame(minHeight: 44)
                }
                if let iconSelectionError {
                    Text(iconSelectionError).font(.caption).foregroundStyle(palette.criticalForeground).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        }
    }

    @ViewBuilder
    private var iconPickerButtons: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) { Label("Choose from Photos", systemImage: "photo.on.rectangle").font(.subheadline.weight(.medium)) }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.regular).frame(minHeight: 44)
        Button { isIconFileImporterPresented = true } label: { Label("Choose Image from Files", systemImage: "folder").font(.subheadline.weight(.medium)) }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.regular).frame(minHeight: 44)
    }

    private func profilePreviewSection(palette: VelaPalette) -> some View {
        Section("Entitlement & Profile Preview") {
            if let profile = matchedProfile {
                let info = profile.info
                let pattern = info.entitlements.applicationIdentifier ?? info.appIDName
                AdaptiveDetailRow("Profile Name", verbatimValue: info.name)
                AdaptiveDetailRow("App ID Pattern", technicalValue: pattern)
                if let team = info.primaryTeamID { AdaptiveDetailRow("Team ID", technicalValue: team) }
                AdaptiveDetailRow("Profile Expiry") {
                    Text(info.expirationDate, format: .dateTime.year().month().day()).font(.subheadline).foregroundStyle(.secondary)
                }
                AdaptiveDetailRow("Authorized Entitlements", verbatimValue: info.entitlements.values.count.formatted())
                if !info.entitlements.appGroups.isEmpty { AdaptiveDetailRow("App Groups", verbatimValue: info.entitlements.appGroups.count.formatted()) }
                if !info.entitlements.keychainAccessGroups.isEmpty { AdaptiveDetailRow("Keychain Groups", verbatimValue: info.entitlements.keychainAccessGroups.count.formatted()) }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VelaSettingsIconBadge(systemImage: "doc.badge.gearshape", color: .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No Matching Profile Saved").font(.subheadline.weight(.semibold)).foregroundStyle(palette.primaryForeground)
                        Text("No non-expired provisioning profile matches this bundle identifier yet. Import a .mobileprovision file in Signing Identities before signing.")
                            .font(.footnote).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    coordinator.router.open(.signingIdentity(fingerprint: coordinator.signingIdentities.first?.fingerprintSHA256))
                } label: {
                    Label("Open Signing Identities", systemImage: "key.viewfinder").frame(minHeight: 36)
                }
            }
        }
    }

    private func loadIconFromPhotos(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        guard let rawData = try? await item.loadTransferable(type: Data.self) else { iconSelectionError = "Vela could not read the selected image as a PNG icon."; return }
        await ingestCustomIconRawData(rawData)
    }
    private func loadIconFromFiles(_ result: Result<URL, Error>) async {
        guard case .success(let url) = result else { return }
        let rawData = await Task.detached(priority: .userInitiated) { () -> Data? in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return try? Data(contentsOf: url)
        }.value
        guard let rawData else { iconSelectionError = "Vela could not read the selected image as a PNG icon."; return }
        await ingestCustomIconRawData(rawData)
    }
    private func ingestCustomIconRawData(_ rawData: Data) async {
        let processed = await Task.detached(priority: .userInitiated) { AppIconCache.processCustomIconImageData(rawData) }.value
        guard let result = processed else { iconSelectionError = "Vela could not read the selected image as a PNG icon."; return }
        draftCustomIconPNGData = result.pngData; customIconDigest = result.sha256; draftIconAccentHex = result.accentHex; iconSelectionError = nil
    }
    private func resetCustomIcon() { draftCustomIconPNGData = nil; customIconDigest = nil; draftIconAccentHex = nil; selectedPhotoItem = nil; iconSelectionError = nil }

    private func resolveTargetContext() -> ReviewTargetContext {
        if let staged = coordinator.activity.stagedImports[appID] {
            return ReviewTargetContext(defaultDisplayName: staged.packageReport.displayName, originalBundleID: staged.packageReport.bundleIdentifier, extensionBundleIDs: staged.packageReport.embeddedExtensionBundleIDs, existingIconAccentHex: nil)
        }
        if let record = coordinator.library.record(id: appID) {
            return ReviewTargetContext(defaultDisplayName: record.displayName, originalBundleID: record.bundleIdentifier, extensionBundleIDs: record.embeddedExtensionBundleIDs, existingIconAccentHex: record.iconAccentHex)
        }
        return ReviewTargetContext(defaultDisplayName: "", originalBundleID: "app.vela.unknown", extensionBundleIDs: [], existingIconAccentHex: nil)
    }

    private func buildExtensionDescriptors(from bundleIDs: [String]) -> [ExtensionDescriptor] {
        bundleIDs.map { extID in
            let suffix = extID.split(separator: ".").last.map(String.init) ?? extID
            return ExtensionDescriptor(bundleIdentifier: extID, displayName: suffix, isOptional: true, isSelected: !removedExtensionIDs.contains(extID), lostFunctionalityIfRemoved: "Disables \(suffix) extension features.")
        }
    }

    private func currentOptions(defaultName: String, defaultBundleID: String) -> IPACustomizationOptions {
        let trimmedName = customDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBundle = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return IPACustomizationOptions(
            customDisplayName: (!trimmedName.isEmpty && trimmedName != defaultName) ? trimmedName : nil,
            customBundleIdentifier: (!trimmedBundle.isEmpty && trimmedBundle != defaultBundleID) ? trimmedBundle : nil,
            customIconDigest: customIconDigest, removedExtensionBundleIDs: removedExtensionIDs
        )
    }

    private func loadExistingDraft() {
        if let staged = coordinator.activity.stagedImports[appID] {
            customDisplayName = staged.customization.customDisplayName ?? ""
            customBundleID = staged.customization.customBundleIdentifier ?? ""
            customIconDigest = staged.customization.customIconDigest
            removedExtensionIDs = staged.customization.removedExtensionBundleIDs
        } else if let record = coordinator.library.record(id: appID) {
            fallbackOriginalIconImage = AppIconCache.shared.image(forRelativePath: record.iconRelativePath, rootDirectory: coordinator.fileStore.rootDirectory)
        }
        if let existingPNG = customIconBinding?.wrappedValue ?? coordinator.stagedCustomIconPNGData(for: appID) {
            draftCustomIconPNGData = existingPNG
            draftIconAccentHex = ArtworkColorExtractor().extractDominantHex(from: existingPNG)
            if customIconDigest == nil { customIconDigest = VelaDigestHelper.sha256Hex(existingPNG) }
        }
    }

    private func applyOptions(_ options: IPACustomizationOptions) {
        customIconBinding?.wrappedValue = draftCustomIconPNGData
        coordinator.setStagedCustomIconPNGData(draftCustomIconPNGData, for: appID)
        if var staged = coordinator.activity.stagedImports[appID] {
            staged.customization = options
            coordinator.activity.stageImport(staged)
            Task { await coordinator.refreshStagedImportReadiness() }
            return
        }
        if var record = coordinator.library.record(id: appID) {
            if let name = options.customDisplayName { record.displayName = name }
            if let bundleID = options.customBundleIdentifier { record.bundleIdentifier = bundleID }
            if let customPNG = draftCustomIconPNGData, let digest = options.customIconDigest {
                let rootDir = coordinator.fileStore.rootDirectory
                let persisted = AppIconCache.persistCustomIconPNG(customPNG, digest: digest, rootDirectory: rootDir)
                record.iconRelativePath = persisted.relativePath; record.iconAccentHex = persisted.accentHex
                if let path = persisted.relativePath, let img = AppIconCache.shared.image(fromPNGData: customPNG) {
                    AppIconCache.shared.cacheImage(img, forRelativePath: path, rootDirectory: rootDir)
                }
            }
            coordinator.library.upsert(record)
        }
    }
}

private struct ReviewTargetContext {
    let defaultDisplayName: String
    let originalBundleID: String
    let extensionBundleIDs: [String]
    let existingIconAccentHex: String?
}

private struct ExtensionToggleRow: View {
    let descriptor: ExtensionDescriptor
    @Binding var removedIDs: Set<String>

    var body: some View {
        let isIncluded = !removedIDs.contains(descriptor.bundleIdentifier)
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $removedIDs[includesExtension: descriptor.bundleIdentifier]) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.displayName).font(.subheadline.weight(.medium))
                    LTRIsolatedText(descriptor.bundleIdentifier, font: .caption, isSelectable: false).foregroundStyle(.secondary)
                }
            }
            if !isIncluded {
                Text("Features provided by \(descriptor.displayName) (such as widgets or share extensions) will stop working.", comment: "Explanation shown when an optional embedded app extension is unchecked.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

private extension Set where Element == String {
    subscript(includesExtension bundleID: String) -> Bool {
        get { !contains(bundleID) }
        set { if newValue { remove(bundleID) } else { insert(bundleID) } }
    }
}

private extension Binding where Value == Set<String> {
    subscript(includesExtension bundleID: String) -> Binding<Bool> { self[dynamicMember: \.[includesExtension: bundleID]] }
}
