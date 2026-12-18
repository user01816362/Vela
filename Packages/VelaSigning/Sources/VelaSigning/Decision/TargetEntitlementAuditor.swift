import Foundation
import VelaCore

/// Audits installed host and `VelaLiveProcess` targets independently across all four capability layers.
/// Strictly ignores imported signing identities so importing a P12 can never rewrite installed verdicts.
public enum TargetEntitlementAuditor: Sendable {
    public static func auditHostAndExtension(
        hostSnapshot: TargetLayerSnapshot?,
        extensionSnapshot: TargetLayerSnapshot?,
        evidence: inout [EvidenceItem]
    ) -> (host: TargetEntitlementAudit?, extensionAudit: TargetEntitlementAudit?) {
        let hostGroups = effectiveEntitlements(for: hostSnapshot)?.appGroups ?? []
        let extGroups = (extensionSnapshot?.isInstalled == true)
            ? (effectiveEntitlements(for: extensionSnapshot)?.appGroups ?? [])
            : []
        let sharedIntersection = EntitlementSemantics.sharedAppGroups(host: hostGroups, extensionGroups: extGroups)

        let hostAudit = hostSnapshot.map {
            buildAudit(for: $0, sharedAppGroups: sharedIntersection, evidence: &evidence)
        }
        let extAudit = extensionSnapshot.map {
            buildAudit(for: $0, sharedAppGroups: sharedIntersection, evidence: &evidence)
        }
        return (hostAudit, extAudit)
    }

    public static func evaluateGuestRuntime(
        context: SigningAssessmentContext,
        hostAudit: TargetEntitlementAudit?,
        extensionAudit: TargetEntitlementAudit?,
        evidence: inout [EvidenceItem],
        blockers: inout [SigningBlocker]
    ) {
        if let host = hostAudit {
            if host.getTaskAllow != true || host.provisioningKind == .appStore || host.provisioningKind == .adHoc {
                blockers.append(SigningBlocker(
                    targetName: host.targetName,
                    failedCheck: "host_get_task_allow",
                    plainLanguageReason: "This installation lacks a permission required to run guests. Importing a key won't change the installed app.",
                    correctiveAction: "Review installation and reinstall Vela with a development profile.",
                    routeTarget: .contextualHelp(anchorAppID: nil, anchorJobID: nil)
                ))
            }
            if host.appIDPrefixMatchesTeamID == false {
                blockers.append(SigningBlocker(
                    targetName: host.targetName,
                    failedCheck: "app_id_prefix_team_mismatch",
                    plainLanguageReason: "The host App ID prefix does not match its Team ID.",
                    correctiveAction: "Verify the provisioning profile App ID prefix and bundle identifier separately."
                ))
            }
            if host.appGroupPathAccessible == false {
                blockers.append(SigningBlocker(
                    targetName: host.targetName,
                    failedCheck: "app_group_inaccessible",
                    plainLanguageReason: "The selected App Group storage container could not be accessed on this device.",
                    correctiveAction: "Compare groups and confirm the authorized App Group is available."
                ))
            }
        }

        if let ext = extensionAudit {
            if !ext.extensionPresent {
                blockers.append(SigningBlocker(
                    targetName: ext.targetName,
                    failedCheck: "extension_missing",
                    plainLanguageReason: "\(ext.targetName) is not installed with Vela.",
                    correctiveAction: "Reinstall the complete Vela package without stripping extensions."
                ))
            } else {
                if ext.getTaskAllow != true {
                    blockers.append(SigningBlocker(
                        targetName: ext.targetName,
                        failedCheck: "extension_get_task_allow",
                        plainLanguageReason: "\(ext.targetName) is missing the development entitlement required to run guests. Importing a key won't change the installed app.",
                        correctiveAction: "Reinstall Vela with a development profile for both host and extension."
                    ))
                }
                if ext.hasHostOnlyKeychainGroup {
                    blockers.append(SigningBlocker(
                        targetName: ext.targetName,
                        failedCheck: "extension_overprivileged_keychain",
                        plainLanguageReason: "\(ext.targetName) was granted Vela's host-only Keychain group, violating the privilege boundary.",
                        correctiveAction: "Remove the host-only Keychain group from VelaLiveProcess and re-sign each target independently."
                    ))
                }
                if let host = hostAudit, ext.sharedAppGroupsIntersection.isEmpty,
                   (!host.appGroups.isEmpty || !ext.appGroups.isEmpty) {
                    blockers.append(SigningBlocker(
                        targetName: ext.targetName,
                        failedCheck: "disjoint_app_groups",
                        plainLanguageReason: "Vela and its extension can't share the selected data container.",
                        correctiveAction: "Compare groups and ensure host and extension share at least one authorized App Group."
                    ))
                }
                if context.enforceLiveContainer128GroupModel && ext.keychainGroups.count < 128 {
                    blockers.append(SigningBlocker(
                        targetName: ext.targetName,
                        failedCheck: "livecontainer_shared_keychain_count",
                        plainLanguageReason: "LiveContainer compatibility requires 128 shared Keychain groups on \(ext.targetName) (found \(ext.keychainGroups.count)).",
                        correctiveAction: "Authorize the shared Keychain group range 0–127 on the extension."
                    ))
                }
                if let requiredShared = context.extensionSnapshot?.requiredSharedKeychainGroups, !requiredShared.isEmpty {
                    let missing = requiredShared.filter { !ext.keychainGroups.contains($0) }
                    if !missing.isEmpty {
                        blockers.append(SigningBlocker(
                            targetName: ext.targetName,
                            failedCheck: "missing_shared_keychain_groups",
                            plainLanguageReason: "\(ext.targetName) is missing \(missing.count) required shared Keychain group(s).",
                            correctiveAction: "Update the extension's authorized Keychain groups and reinstall."
                        ))
                    }
                }
            }
        }

        if context.jitRequirement == .required {
            evidence.append(EvidenceItem(
                layer: .deviceObserved,
                targetName: context.appName,
                key: "jit_requirement",
                status: .blocked,
                confidence: .verified,
                detail: "\(context.appName) requires runtime JIT code generation, which JIT-less signing does not provide."
            ))
            blockers.append(SigningBlocker(
                targetName: context.appName,
                failedCheck: "jit_required",
                plainLanguageReason: "\(context.appName) requires JIT execution, which is separate from JIT-less code signing.",
                correctiveAction: "Check guest documentation for a JIT-less mode or install separately on a supported setup."
            ))
        }

        if let testPassed = context.testLibraryPassed {
            evidence.append(EvidenceItem(
                layer: .deviceObserved,
                targetName: "Signing Test Library",
                key: "test_library_validation",
                status: testPassed ? .verified : .failed,
                confidence: .verified,
                detail: testPassed
                    ? "Signing test library passed (does not prove this specific guest launches)."
                    : "Signing test library validation failed."
            ))
        }
        if let launchVerified = context.guestLaunchVerified {
            evidence.append(EvidenceItem(
                layer: .deviceObserved,
                targetName: context.appName,
                key: "guest_launch",
                status: launchVerified ? .verified : .failed,
                confidence: .verified,
                detail: launchVerified
                    ? "Launch verified for \(context.appName)."
                    : "The signing test passed separately while \(context.appName) stopped during launch. The cause is still unknown."
            ))
        }
    }

    private static func buildAudit(
        for snapshot: TargetLayerSnapshot,
        sharedAppGroups: [String],
        evidence: inout [EvidenceItem]
    ) -> TargetEntitlementAudit {
        let signedEnts = snapshot.signedExecutable?.entitlements
        let profileEnts = snapshot.authorizedProfile?.entitlements
        let effectiveEnts = signedEnts ?? profileEnts

        let appID = effectiveEnts?.applicationIdentifier
        let splitID = appID.flatMap(EntitlementSemantics.splitApplicationIdentifier)
        let teamID = snapshot.signedExecutable?.codeDirectoryTeamID
            ?? effectiveEnts?.teamIdentifier
            ?? snapshot.authorizedProfile?.primaryTeamID
        let prefix = splitID?.prefix ?? snapshot.authorizedProfile?.primaryAppIDPrefix
        let prefixMatchesTeam: Bool? = (prefix != nil && teamID != nil) ? (prefix == teamID) : nil

        let keychainGroups = effectiveEnts?.keychainAccessGroups ?? []
        let hasHostOnlyGroup: Bool
        if let hostOnlyID = snapshot.hostOnlyKeychainGroupIdentifier {
            hasHostOnlyGroup = keychainGroups.contains {
                EntitlementSemantics.matchesWildcardPattern(pattern: $0, candidate: hostOnlyID) || $0 == hostOnlyID
            }
        } else {
            hasHostOnlyGroup = keychainGroups.contains {
                $0.hasSuffix(".host") || $0.localizedCaseInsensitiveContains("host-only")
            }
        }

        if let requested = snapshot.requestedEntitlements, let profile = snapshot.authorizedProfile {
            for mismatch in EntitlementSemantics.validateAuthorization(
                requested: requested,
                authorizedBy: profile.entitlements
            ) {
                evidence.append(EvidenceItem(
                    layer: .authorizedProfile,
                    targetName: snapshot.targetName,
                    key: mismatch.key,
                    status: .failed,
                    confidence: .verified,
                    detail: mismatch.reason
                ))
            }
        }

        if let signed = snapshot.signedExecutable {
            evidence.append(EvidenceItem(
                layer: .signedExecutable,
                targetName: snapshot.targetName,
                key: "get-task-allow",
                status: signed.entitlements.getTaskAllow == true ? .verified : .failed,
                confidence: .verified,
                detail: signed.entitlements.getTaskAllow == true
                    ? "Development debugging entitlement present."
                    : "get-task-allow is absent or false in signed executable."
            ))
        } else {
            evidence.append(EvidenceItem(
                layer: .signedExecutable,
                targetName: snapshot.targetName,
                key: "signature",
                status: snapshot.isInstalled ? .pending : .failed,
                confidence: snapshot.isInstalled ? .unknown : .verified,
                detail: snapshot.isInstalled
                    ? "Signed executable metadata is unavailable."
                    : "\(snapshot.targetName) is not installed."
            ))
        }

        if let accessible = snapshot.observedAppGroupAccessible {
            evidence.append(EvidenceItem(
                layer: .deviceObserved,
                targetName: snapshot.targetName,
                key: "app_group_accessible",
                status: accessible ? .verified : .failed,
                confidence: .verified,
                detail: accessible ? "Shared App Group container resolved on device." : "App Group path could not be accessed."
            ))
        }

        return TargetEntitlementAudit(
            targetName: snapshot.targetName,
            getTaskAllow: effectiveEnts?.getTaskAllow,
            appGroups: effectiveEnts?.appGroups ?? [],
            sharedAppGroupsIntersection: sharedAppGroups,
            keychainGroups: keychainGroups,
            hasHostOnlyKeychainGroup: hasHostOnlyGroup,
            extensionPresent: snapshot.isInstalled,
            appIDPrefixMatchesTeamID: prefixMatchesTeam,
            provisioningKind: snapshot.authorizedProfile?.kind ?? .unknown,
            appGroupPathAccessible: snapshot.observedAppGroupAccessible,
            appIDPrefix: prefix,
            teamID: teamID,
            bundleIdentifier: splitID?.bundleIdentifier ?? snapshot.expectedBundleID,
            certificateExpiry: snapshot.signedExecutable?.leafCertificateExpiry,
            profileExpiry: snapshot.authorizedProfile?.expirationDate
        )
    }

    private static func effectiveEntitlements(for snapshot: TargetLayerSnapshot?) -> EntitlementSet? {
        snapshot?.signedExecutable?.entitlements ?? snapshot?.authorizedProfile?.entitlements
    }
}
