import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

enum SigningStatusBannerContent: Equatable {
    case localized(LocalizedStringResource)
    case verbatim(String)
}

struct PendingP12Replacement: Sendable, Equatable {
    let p12Data: Data
    let passphrase: String
    let incoming: SigningIdentityRecord
    let existingTeamID: String?
    let impact: CredentialReplacementImpact

    static func extractPreviewIdentity(p12Data: Data, passphrase: String) throws -> SigningIdentityRecord {
        let material = try SystemPKCS12Importer().extract(p12Data: p12Data, passphrase: passphrase)
        guard material.hasPrivateKey else {
            throw VelaError.credentialMissing(
                stage: "p12_import",
                summary: "Vela recognizes this certificate, but the matching private signing key is missing.",
                action: "Import a PKCS#12 file that includes its private key.",
                code: "P12_MISSING_PRIVATE_KEY"
            )
        }
        let info = material.certificateInfo
        return SigningIdentityRecord(
            fingerprintSHA256: info.sha256Fingerprint,
            commonName: info.commonName ?? "Signing Certificate",
            teamID: info.organizationalUnit,
            organization: info.organization,
            notBefore: info.notBefore,
            notAfter: info.notAfter,
            hasPrivateKey: true,
            trustStatus: info.isExpired() ? .expired : .valid,
            lastTrustCheckedAt: nil,
            keychainAccount: "preview-\(info.sha256Fingerprint)"
        )
    }
}

struct ImportCredentialsSectionView: View {
    let palette: VelaPalette
    let onImportP12: @MainActor () -> Void
    let onImportProfile: @MainActor () -> Void

    var body: some View {
        Section {
            Button(action: onImportP12) {
                HStack(spacing: 12) {
                    VelaSettingsIconBadge(systemImage: "key.fill", color: .blue)
                    Text("Import Signing Identity (.p12)")
                        .foregroundStyle(palette.primaryForeground)
                    Spacer(minLength: 8)
                }
            }
            .frame(minHeight: 44)

            Button(action: onImportProfile) {
                HStack(spacing: 12) {
                    VelaSettingsIconBadge(systemImage: "doc.badge.gearshape.fill", color: .indigo)
                    Text("Import Provisioning Profile (.mobileprovision)")
                        .foregroundStyle(palette.primaryForeground)
                    Spacer(minLength: 8)
                }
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
}

struct SavedProfilesSectionView: View {
    let profiles: [StoredProvisioningProfile]
    let identities: [SigningIdentityRecord]
    let palette: VelaPalette
    let onRequestRemove: @MainActor (StoredProvisioningProfile) -> Void

    var body: some View {
        Section {
            if profiles.isEmpty {
                Text(
                    "No provisioning profiles imported yet. Import a .mobileprovision file matching your app bundle identifier and signing identity to enable signing.",
                    comment: "Empty description when no provisioning profiles are persisted."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(profiles) { profile in
                    let matchesKey = identities.contains { identity in
                        profile.info.authorizesCertificate(fingerprintSHA256: identity.fingerprintSHA256)
                    }
                    SavedProfileRowCard(
                        profile: profile,
                        matchesSavedIdentity: matchesKey,
                        palette: palette,
                        onRequestRemove: { onRequestRemove(profile) }
                    )
                }
            }
        } header: {
            Text("Saved Provisioning Profiles", comment: "Section header listing persisted .mobileprovision profiles.")
        }
    }
}

struct SigningIdentityRowCard: View {
    let identity: SigningIdentityRecord
    let palette: VelaPalette
    let onRecheckTrust: @MainActor () -> Void
    let onRequestRemove: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: identity.commonName)
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                    if let teamID = identity.teamID {
                        AdaptiveDetailRow("Team ID", technicalValue: teamID)
                    }
                    LTRIsolatedText(String(identity.fingerprintSHA256.prefix(20)), font: .caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
                Spacer(minLength: 8)
                VelaStatusTag(
                    SigningTrustDisplay.label(identity.trustStatus),
                    tone: SigningTrustDisplay.tone(identity.trustStatus)
                )
                Menu {
                    Button("Retry Trust Check", systemImage: "arrow.clockwise", action: onRecheckTrust)
                    Button("Remove", systemImage: "trash", role: .destructive, action: onRequestRemove)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(palette.secondaryForeground)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Identity Actions", comment: "VoiceOver label for the trailing actions menu on a saved signing identity row."))
            }

            if identity.trustStatus == .inconclusiveOffline {
                Text("Certificate status couldn't be checked. Your saved identity is unchanged.", comment: "Message distinguishing offline/inconclusive OCSP check from confirmed revocation.")
                    .font(.caption).foregroundStyle(palette.attentionForeground)
            }
            if let expiry = identity.notAfter {
                AdaptiveDetailRow("Certificate Expiry") {
                    Text(expiry, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(palette.secondaryForeground)
                }
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash", role: .destructive, action: onRequestRemove)
        }
    }
}

struct SavedProfileRowCard: View {
    let profile: StoredProvisioningProfile
    let matchesSavedIdentity: Bool
    let palette: VelaPalette
    let onRequestRemove: @MainActor () -> Void

    var body: some View {
        let info = profile.info
        let isExpired = info.isExpired()
        let appIDPattern = info.entitlements.applicationIdentifier ?? info.appIDName

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: info.name).font(.headline).foregroundStyle(palette.primaryForeground)
                    LTRIsolatedText(appIDPattern, font: .caption).foregroundStyle(palette.secondaryForeground)
                }
                Spacer(minLength: 8)
                VelaStatusTag(badgeLabel(isExpired: isExpired), tone: badgeTone(isExpired: isExpired))
                Menu {
                    Button("Remove", systemImage: "trash", role: .destructive, action: onRequestRemove)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(palette.secondaryForeground)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Profile Actions", comment: "VoiceOver label for the trailing actions menu on a saved provisioning profile row."))
            }

            AdaptiveDetailRow("App ID Pattern", technicalValue: appIDPattern)
            if let team = info.primaryTeamID { AdaptiveDetailRow("Team ID", technicalValue: team) }
            AdaptiveDetailRow("Profile Type", technicalValue: info.kind.rawValue)
            AdaptiveDetailRow("Profile Expiry") {
                Text(info.expirationDate, format: .dateTime.year().month().day())
                    .font(.caption).foregroundStyle(isExpired ? palette.criticalForeground : palette.secondaryForeground)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash", role: .destructive, action: onRequestRemove)
        }
    }

    private func badgeLabel(isExpired: Bool) -> LocalizedStringResource {
        if isExpired { return "Expired" }
        return matchesSavedIdentity ? "Matches Key" : "No Matching Key"
    }

    private func badgeTone(isExpired: Bool) -> VelaStatusTone {
        if isExpired { return .critical }
        return matchesSavedIdentity ? .positive : .attention
    }
}

struct CredentialReplacementWarningCard: View {
    let pending: PendingP12Replacement
    let palette: VelaPalette
    let onConfirmImport: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    var body: some View {
        Section {
            VelaStatusBanner(
                "Signing Team Change Review",
                message: nil,
                systemImage: "exclamationmark.triangle.fill",
                tone: .attention
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: pending.impact.warningSummary)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                if let existingTeamID = pending.existingTeamID {
                    AdaptiveDetailRow("Existing Team", technicalValue: existingTeamID)
                }
                if let incomingTeamID = pending.incoming.teamID {
                    AdaptiveDetailRow("New Team", technicalValue: incomingTeamID)
                }
                AdaptiveDetailRow("Affected Apps", verbatimValue: pending.impact.affectedApps.count.formatted())

                GlassEffectContainer(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actionButtons }
                        VStack(alignment: .leading, spacing: 8) { actionButtons }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Import New Identity Anyway", action: onConfirmImport)
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .frame(minHeight: 44)

        Button("Cancel", role: .cancel, action: onCancel)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .frame(minHeight: 44)
    }
}

struct ReviewProfilePreviewSection: View {
    let profile: StoredProvisioningProfile?
    let onOpenSigningIdentities: @MainActor () -> Void

    var body: some View {
        Section("Entitlement & Profile Preview") {
            if let profile {
                let info = profile.info
                let pattern = info.entitlements.applicationIdentifier ?? info.appIDName
                AdaptiveDetailRow("Profile Name", verbatimValue: info.name)
                AdaptiveDetailRow("App ID Pattern", technicalValue: pattern)
                if let team = info.primaryTeamID { AdaptiveDetailRow("Team ID", technicalValue: team) }
                AdaptiveDetailRow("Profile Expiry") {
                    Text(info.expirationDate, format: .dateTime.year().month().day())
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                AdaptiveDetailRow("Authorized Entitlements", verbatimValue: info.entitlements.values.count.formatted())
                if !info.entitlements.appGroups.isEmpty {
                    AdaptiveDetailRow("App Groups", verbatimValue: info.entitlements.appGroups.count.formatted())
                }
                if !info.entitlements.keychainAccessGroups.isEmpty {
                    AdaptiveDetailRow("Keychain Groups", verbatimValue: info.entitlements.keychainAccessGroups.count.formatted())
                }
            } else {
                VelaStatusBanner(
                    "No Matching Profile Saved",
                    message: "No non-expired provisioning profile matches this bundle identifier yet. Import a .mobileprovision file in Signing Identities before signing.",
                    systemImage: "doc.badge.gearshape",
                    tone: .attention,
                    actionTitle: "Open Signing Identities",
                    action: onOpenSigningIdentities
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
    }
}

enum SigningTrustDisplay {
    static func label(_ status: CertificateTrustStatus) -> LocalizedStringResource {
        switch status {
        case .valid: "Valid"
        case .revoked: "Revoked"
        case .expired: "Expired"
        case .inconclusiveOffline: "Unverified (Offline)"
        case .untrustedChain: "Untrusted Chain"
        }
    }

    static func tone(_ status: CertificateTrustStatus) -> VelaStatusTone {
        switch status {
        case .valid: .positive
        case .inconclusiveOffline: .attention
        case .revoked, .expired, .untrustedChain: .critical
        }
    }
}
