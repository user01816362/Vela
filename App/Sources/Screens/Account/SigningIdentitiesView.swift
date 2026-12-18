import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

/// Manages signing identities (`.p12`), provisioning profiles (`.mobileprovision`),
/// OCSP/offline trust checks, and 4-layer Host vs `VelaLiveProcess` entitlement diagnostics.
public struct SigningIdentitiesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum ActiveCredentialImporter {
        case p12
        case mobileprovision
    }

    @State private var activeImporter: ActiveCredentialImporter? = nil
    @State private var pendingP12Data: Data? = nil
    @State private var p12Passphrase: String = ""
    @State private var isPassphrasePromptPresented: Bool = false
    @State private var importedProfile: ProvisioningProfileInfo? = nil
    @State private var statusBanner: SigningStatusBannerContent? = nil
    @State private var statusBannerTone: VelaStatusTone = .neutral
    @State private var pendingDeleteIdentity: SigningIdentityRecord? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var p12ContentTypes: [UTType] {
        [UTType("com.rsa.pkcs-12"), UTType(filenameExtension: "p12"), .data].compactMap { $0 }
    }

    private var profileContentTypes: [UTType] {
        [UTType("com.apple.mobileprovision"), UTType(filenameExtension: "mobileprovision"), .data].compactMap { $0 }
    }

    private var isFileImporterPresented: Binding<Bool> {
        Binding(
            get: { activeImporter != nil },
            set: { if !$0 { activeImporter = nil } }
        )
    }

    private var activeContentTypes: [UTType] {
        activeImporter == .mobileprovision ? profileContentTypes : p12ContentTypes
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        List {
            Section {
                VelaStatusBanner(
                    "Installed Entitlements Are Separate",
                    message: "Importing a .p12 signing key enables signing new packages, but never changes entitlements on the already-installed Vela host or VelaLiveProcess extension.",
                    systemImage: "info.circle",
                    tone: .neutral
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if let statusBanner {
                Section {
                    Group {
                        switch statusBanner {
                        case .localized(let resource):
                            VelaStatusBanner(resource, tone: statusBannerTone)
                        case .verbatim(let text):
                            VelaStatusBanner(verbatim: text, tone: statusBannerTone)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            importCredentialsSection(palette: palette)
            savedIdentitiesSection(palette: palette)

            if let profile = importedProfile {
                InspectedProfileSectionView(profile: profile, palette: palette)
            }

            EntitlementAuditSectionView(
                title: "Vela Host Entitlements",
                isExtensionTarget: false,
                audit: coordinator.hostEntitlementAudit,
                palette: palette
            )

            EntitlementAuditSectionView(
                title: "VelaLiveProcess Extension Entitlements",
                isExtensionTarget: true,
                audit: coordinator.extensionEntitlementAudit,
                palette: palette
            )
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Signing Identities")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: isFileImporterPresented, allowedContentTypes: activeContentTypes) { result in
            let kind = activeImporter
            activeImporter = nil
            switch kind {
            case .p12:
                Task { await loadP12File(from: result) }
            case .mobileprovision:
                Task { await loadProfileFile(from: result) }
            case .none:
                break
            }
        }
        .task {
            await consumePendingImportedFileIfNeeded()
        }
        .alert("Certificate Password", isPresented: $isPassphrasePromptPresented) {
            SecureField("Password (leave blank if empty)", text: $p12Passphrase)
            Button("Import") {
                Task { await commitPendingP12Import() }
            }
            Button("Cancel", role: .cancel) {
                pendingP12Data = nil
                p12Passphrase = ""
            }
        } message: {
            Text(
                "Enter the password protecting this .p12 signing identity. Leave blank if the certificate has an empty password.",
                comment: "Prompt asking for the PKCS#12 passphrase during import."
            )
        }
        .confirmationDialog(
            "Remove signing identity?",
            item: $pendingDeleteIdentity,
            titleVisibility: .visible
        ) { identity in
            Button("Remove \(identity.commonName)", role: .destructive) {
                Task { await removeIdentity(identity) }
            }
        } message: { identity in
            Text(
                "Removing \(identity.commonName) deletes its private key from Vela's host-only Keychain vault. Already-installed apps are not uninstalled.",
                comment: "Confirmation message when removing a saved signing identity."
            )
        }
    }

    private func importCredentialsSection(palette: VelaPalette) -> some View {
        Section {
            Button {
                activeImporter = .p12
            } label: {
                Label("Import Signing Identity (.p12)", systemImage: "key.fill")
            }
            .frame(minHeight: 44)

            Button {
                activeImporter = .mobileprovision
            } label: {
                Label("Inspect Provisioning Profile (.mobileprovision)", systemImage: "doc.badge.gearshape")
            }
            .frame(minHeight: 44)
        } header: {
            Text("Import Credentials", comment: "Section header for importing .p12 and .mobileprovision files.")
        } footer: {
            Text(
                "Private keys are stored exclusively in Vela's host-only Keychain vault and are never accessible to VelaLiveProcess or exported in backups.",
                comment: "Keychain isolation footer under Signing Identities import controls."
            )
        }
    }

    private func savedIdentitiesSection(palette: VelaPalette) -> some View {
        Section {
            if coordinator.signingIdentities.isEmpty {
                Text(
                    "No signing identities imported yet. Vela recognizes certificates from installed profiles, but signing requires importing the matching private key.",
                    comment: "Empty description when no signing identities are stored."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(coordinator.signingIdentities) { identity in
                    SigningIdentityRowCard(
                        identity: identity,
                        palette: palette,
                        onRecheckTrust: { Task { await recheckTrust(for: identity) } },
                        onRequestRemove: { pendingDeleteIdentity = identity }
                    )
                }
            }
        } header: {
            Text("Saved Identities", comment: "Section header listing imported PKCS#12 signing identities.")
        }
    }

    private func consumePendingImportedFileIfNeeded() async {
        guard let url = coordinator.pendingImportedFileURL else { return }
        let ext = url.pathExtension.lowercased()
        guard ext == "p12" || ext == "mobileprovision" else { return }
        coordinator.pendingImportedFileURL = nil
        if ext == "p12" {
            await loadP12File(from: .success(url))
        } else {
            await loadProfileFile(from: .success(url))
        }
    }

    private func loadP12File(from result: Result<URL, Error>) async {
        guard case .success(let url) = result else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            pendingP12Data = data
            p12Passphrase = ""
            isPassphrasePromptPresented = true
        } catch {
            statusBanner = .verbatim(error.localizedDescription)
            statusBannerTone = .critical
        }
    }

    private func commitPendingP12Import() async {
        guard let data = pendingP12Data else { return }
        let password = p12Passphrase
        pendingP12Data = nil
        p12Passphrase = ""
        do {
            let record = try await coordinator.identityStore.importIdentity(
                p12Data: data,
                passphrase: password,
                expectedHostTeamID: coordinator.hostEntitlementAudit?.teamID
            )
            coordinator.signingIdentities = await coordinator.identityStore.listIdentities()
            statusBanner = .localized(
                LocalizedStringResource("Imported signing identity \(record.commonName).", comment: "Success banner after importing a PKCS#12 identity.")
            )
            statusBannerTone = .positive
        } catch let error as VelaError {
            statusBanner = .verbatim("\(error.userSummary) \(error.correctiveAction)")
            statusBannerTone = .critical
        } catch {
            statusBanner = .verbatim(error.localizedDescription)
            statusBannerTone = .critical
        }
    }

    private func loadProfileFile(from result: Result<URL, Error>) async {
        guard case .success(let url) = result else { return }
        do {
            let parsed = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                return try ProvisioningProfileReader.parse(profileData: data)
            }.value
            importedProfile = parsed
            statusBanner = .localized(
                LocalizedStringResource("Provisioning profile parsed. Installed app entitlements remain unchanged.", comment: "Banner after parsing a .mobileprovision file.")
            )
            statusBannerTone = .positive
        } catch let error as VelaError {
            statusBanner = .verbatim(error.userSummary)
            statusBannerTone = .critical
        } catch {
            statusBanner = .verbatim(error.localizedDescription)
            statusBannerTone = .critical
        }
    }

    private func recheckTrust(for identity: SigningIdentityRecord) async {
        do {
            let updated = try await coordinator.identityStore.recheckTrust(for: identity.fingerprintSHA256)
            coordinator.signingIdentities = await coordinator.identityStore.listIdentities()
            statusBannerTone = SigningTrustDisplay.tone(updated.trustStatus)
            statusBanner = updated.trustStatus == .inconclusiveOffline
                ? .localized(LocalizedStringResource("Certificate status couldn't be checked. Your saved identity is unchanged.", comment: "Offline trust check banner."))
                : .localized(LocalizedStringResource("Trust status updated for \(updated.commonName).", comment: "Updated trust status banner."))
        } catch let error as VelaError {
            statusBanner = .verbatim(error.userSummary)
            statusBannerTone = .critical
        } catch {
            statusBanner = .verbatim(error.localizedDescription)
            statusBannerTone = .critical
        }
    }

    private func removeIdentity(_ identity: SigningIdentityRecord) async {
        try? await coordinator.identityStore.removeIdentity(fingerprintSHA256: identity.fingerprintSHA256)
        coordinator.signingIdentities = await coordinator.identityStore.listIdentities()
    }
}
