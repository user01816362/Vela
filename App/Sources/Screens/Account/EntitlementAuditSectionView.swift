import SwiftUI
import VelaDesignSystem
import VelaSigning

/// Renders separate 4-layer Host (`Vela`) and Extension (`VelaLiveProcess`) entitlement
/// diagnostics per `Research/JITLess.md`, including separate rows for `get-task-allow`,
/// `application-groups` intersection, host-only `keychain-access-groups` boundary,
/// Bundle ID / App ID prefix comparison, and separate Certificate vs Profile expiry.
struct EntitlementAuditSectionView: View {
    let title: LocalizedStringResource
    let isExtensionTarget: Bool
    let audit: TargetEntitlementAudit?
    let palette: VelaPalette

    var body: some View {
        Section {
            if let audit {
                if isExtensionTarget && !audit.extensionPresent {
                    VelaStatusBanner(
                        "VelaLiveProcess Not Installed",
                        message: "The extension executable is absent from this installation. Reinstall the complete Vela package without stripping extensions. Signing and export remain available independently.",
                        systemImage: "exclamationmark.triangle.fill",
                        tone: .critical
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                } else {
                    getTaskAllowRow(audit)
                    appGroupsRow(audit)
                    keychainBoundaryRow(audit)
                    bundleAndPrefixRow(audit)
                    expiryRows(audit)
                }
            } else {
                Text(
                    "Installed entitlement evidence is unavailable for this target.",
                    comment: "Placeholder when installed executable entitlements have not been audited yet."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
            }
        } header: {
            Text(title)
        }
    }

    private func getTaskAllowRow(_ audit: TargetEntitlementAudit) -> some View {
        let passed = audit.getTaskAllow == true
        let status: LocalizedStringResource = if let val = audit.getTaskAllow {
            val ? "Enabled (Development)" : "Missing / False"
        } else {
            "Unknown"
        }
        let tone: VelaStatusTone = passed ? .positive : (audit.getTaskAllow == nil ? .neutral : .critical)
        let profileKind = "\u{2066}\(audit.provisioningKind.rawValue)\u{2069}"

        return TechnicalEntitlementRow(
            entitlementKey: "get-task-allow",
            subtitle: "Profile: \(profileKind)",
            palette: palette
        ) {
            VelaStatusTag(status, tone: tone)
        }
    }

    private func appGroupsRow(_ audit: TargetEntitlementAudit) -> some View {
        let hasShared = !audit.sharedAppGroupsIntersection.isEmpty
        let hasAny = !audit.appGroups.isEmpty
        let tone: VelaStatusTone
        let label: LocalizedStringResource
        if hasShared && audit.appGroupPathAccessible != false {
            tone = .positive
            label = "\(audit.sharedAppGroupsIntersection.count) shared"
        } else if hasAny && !hasShared {
            tone = .critical
            label = "Disjoint groups"
        } else if audit.appGroupPathAccessible == false {
            tone = .critical
            label = "Group inaccessible"
        } else {
            tone = .neutral
            label = "None observed"
        }

        return TechnicalEntitlementRow(
            entitlementKey: "application-groups",
            subtitle: "Authorized: \(audit.appGroups.count) · Shared intersection: \(audit.sharedAppGroupsIntersection.count)",
            palette: palette
        ) {
            VelaStatusTag(label, tone: tone)
        }
    }

    private func keychainBoundaryRow(_ audit: TargetEntitlementAudit) -> some View {
        let isValid: Bool
        let label: LocalizedStringResource
        if isExtensionTarget {
            // Extension MUST NEVER hold host-only Keychain group!
            isValid = !audit.hasHostOnlyKeychainGroup
            label = audit.hasHostOnlyKeychainGroup ? "Host-only leak" : "Least privilege"
        } else {
            isValid = audit.hasHostOnlyKeychainGroup
            label = audit.hasHostOnlyKeychainGroup ? "Host-only isolated" : "Host-only missing"
        }

        return TechnicalEntitlementRow(
            entitlementKey: "keychain-access-groups",
            subtitle: "\(audit.keychainGroups.count) authorized group(s)",
            palette: palette
        ) {
            VelaStatusTag(label, tone: isValid ? .positive : .critical)
        }
    }

    private func bundleAndPrefixRow(_ audit: TargetEntitlementAudit) -> some View {
        let prefixStatus: LocalizedStringResource = if let matches = audit.appIDPrefixMatchesTeamID {
            matches ? "Matches Team ID" : "Differs from Team ID"
        } else {
            "Unverified"
        }
        let prefixTone: VelaStatusTone = audit.appIDPrefixMatchesTeamID == true
            ? .positive
            : (audit.appIDPrefixMatchesTeamID == false ? .attention : .neutral)

        return VStack(alignment: .leading, spacing: 6) {
            if let bundleID = audit.bundleIdentifier {
                AdaptiveDetailRow("Bundle ID", technicalValue: bundleID)
            }
            AdaptiveDetailRow("App ID Prefix") {
                VStack(alignment: .trailing, spacing: 4) {
                    if let prefix = audit.appIDPrefix, !prefix.isEmpty {
                        LTRIsolatedText(prefix, font: .caption, isSelectable: true)
                            .foregroundStyle(palette.secondaryForeground)
                    }
                    VelaStatusTag(prefixStatus, tone: prefixTone)
                }
            }
        }
    }

    @ViewBuilder
    private func expiryRows(_ audit: TargetEntitlementAudit) -> some View {
        AdaptiveDetailRow("Certificate Expiry") {
            if let certExpiry = audit.certificateExpiry {
                Text(certExpiry, format: .dateTime.year().month().day())
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                Text("Unknown", comment: "Placeholder when certificate expiry date is unavailable.")
                    .font(.footnote)
                    .foregroundStyle(palette.tertiaryForeground)
            }
        }

        AdaptiveDetailRow("Profile Expiry") {
            if let profileExpiry = audit.profileExpiry {
                Text(profileExpiry, format: .dateTime.year().month().day())
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                Text("Unknown", comment: "Placeholder when provisioning profile expiry date is unavailable.")
                    .font(.footnote)
                    .foregroundStyle(palette.tertiaryForeground)
            }
        }
    }
}

private struct TechnicalEntitlementRow<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let entitlementKey: String
    let subtitle: LocalizedStringResource
    let palette: VelaPalette
    let trailing: Trailing

    init(
        entitlementKey: String,
        subtitle: LocalizedStringResource,
        palette: VelaPalette,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.entitlementKey = entitlementKey
        self.subtitle = subtitle
        self.palette = palette
        self.trailing = trailing()
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedContent
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    labelColumn
                    Spacer(minLength: 12)
                    trailing
                }
                stackedContent
            }
        }
    }

    private var stackedContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            labelColumn
            trailing
        }
    }

    private var labelColumn: some View {
        VStack(alignment: .leading, spacing: 2) {
            LTRIsolatedText(entitlementKey, font: .subheadline, isSelectable: false)
                .foregroundStyle(palette.primaryForeground)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
