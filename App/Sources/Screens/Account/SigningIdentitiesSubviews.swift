import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

enum SigningStatusBannerContent: Equatable {
    case localized(LocalizedStringResource)
    case verbatim(String)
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
            }

            if identity.trustStatus == .inconclusiveOffline {
                Text(
                    "Certificate status couldn't be checked. Your saved identity is unchanged.",
                    comment: "Message distinguishing offline/inconclusive OCSP check from confirmed revocation."
                )
                .font(.caption)
                .foregroundStyle(palette.attentionForeground)
            }

            if let expiry = identity.notAfter {
                AdaptiveDetailRow("Certificate Expiry") {
                    Text(expiry, format: .dateTime.year().month().day())
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    actionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    actionButtons
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Retry Trust Check", action: onRecheckTrust)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)

        Button("Remove", role: .destructive, action: onRequestRemove)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
    }
}

struct InspectedProfileSectionView: View {
    let profile: ProvisioningProfileInfo
    let palette: VelaPalette

    var body: some View {
        Section {
            AdaptiveDetailRow("Profile Name", verbatimValue: profile.name)
            AdaptiveDetailRow("Profile Type", technicalValue: profile.kind.rawValue)
            if let team = profile.primaryTeamID {
                AdaptiveDetailRow("Team ID", technicalValue: team)
            }
            if let prefix = profile.primaryAppIDPrefix {
                AdaptiveDetailRow("App ID Prefix", technicalValue: prefix)
            }
            AdaptiveDetailRow("Profile Expiry") {
                Text(profile.expirationDate, format: .dateTime.year().month().day())
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            }
        } header: {
            Text("Inspected Provisioning Profile", comment: "Section header for recently inspected .mobileprovision file.")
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
