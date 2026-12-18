import Foundation
import VelaCore

/// Single testable signing and compatibility decision engine shared by Review UI,
/// Library, Refresh Queue, and Contextual Help.
public struct SigningDecisionEngine: Sendable {
    public init() {}

    public func assess(
        outcome: IntendedOutcome,
        context: SigningAssessmentContext
    ) -> SigningReadinessReport {
        var evidence: [EvidenceItem] = []
        var blockers: [SigningBlocker] = []

        // 1. Audit installed host & VelaLiveProcess strictly from installed/profile/device evidence.
        // Invariant: Importing a P12 identity NEVER alters installed entitlement verdicts!
        let (hostAudit, extensionAudit) = TargetEntitlementAuditor.auditHostAndExtension(
            hostSnapshot: context.hostSnapshot,
            extensionSnapshot: context.extensionSnapshot,
            evidence: &evidence
        )

        // 2. FairPlay encryption blocks every re-signing or guest-execution outcome honestly.
        if context.isFairPlayEncrypted {
            evidence.append(EvidenceItem(
                layer: .signedExecutable,
                targetName: context.appName,
                key: "fairplay.encryption",
                status: .blocked,
                confidence: .verified,
                detail: "Main executable reports active FairPlay encryption (cryptid != 0)."
            ))
            blockers.append(SigningBlocker(
                targetName: context.appName,
                failedCheck: "fairplay_encryption",
                plainLanguageReason: "\(context.appName) is protected by FairPlay encryption and cannot be re-signed or run inside Vela.",
                correctiveAction: "Install it from the App Store or TestFlight, or use an unencrypted build you own.",
                routeTarget: nil,
                isHardBlocker: true
            ))
        }

        // 3. Evaluate credentials, trust, certificate expiry vs profile expiry separately.
        evaluateIdentityAndProfile(
            outcome: outcome,
            context: context,
            evidence: &evidence,
            blockers: &blockers
        )

        // 4. Outcome-specific checks.
        let effectiveSlotCost: Int
        let effectiveAppIDCost: Int
        switch outcome {
        case .signAndExport:
            // Invariant: Missing VelaLiveProcess or missing get-task-allow NEVER blocks Sign & Export!
            effectiveSlotCost = 0
            effectiveAppIDCost = 0

        case .installOnDevice:
            effectiveSlotCost = context.slotCost
            effectiveAppIDCost = context.appIDCost
            evaluateInstallCapacity(context: context, evidence: &evidence, blockers: &blockers)

        case .runInVela:
            effectiveSlotCost = 0
            effectiveAppIDCost = 0
            TargetEntitlementAuditor.evaluateGuestRuntime(
                context: context,
                hostAudit: hostAudit,
                extensionAudit: extensionAudit,
                evidence: &evidence,
                blockers: &blockers
            )
        }

        let readiness = determineReadiness(
            outcome: outcome,
            context: context,
            blockers: blockers,
            hostAudit: hostAudit,
            extensionAudit: extensionAudit
        )
        let confidence = determineConfidence(outcome: outcome, context: context, evidence: evidence)

        return SigningReadinessReport(
            outcome: outcome,
            readiness: readiness,
            confidence: confidence,
            evidence: evidence,
            blockers: blockers,
            slotCost: effectiveSlotCost,
            appIDCost: effectiveAppIDCost,
            extensionCosts: outcome == .installOnDevice ? context.extensionCosts : [],
            hostAudit: hostAudit,
            extensionAudit: extensionAudit,
            certificateExpiry: context.importedIdentity?.notAfter ?? hostAudit?.certificateExpiry,
            profileExpiry: context.targetProfile?.expirationDate ?? hostAudit?.profileExpiry,
            lastCheckedAt: context.referenceDate
        )
    }

    private func evaluateIdentityAndProfile(
        outcome: IntendedOutcome,
        context: SigningAssessmentContext,
        evidence: inout [EvidenceItem],
        blockers: inout [SigningBlocker]
    ) {
        if let identity = context.importedIdentity {
            if !identity.hasPrivateKey {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "private_key_missing",
                    plainLanguageReason: "Vela recognizes this certificate, but this device needs access to its signing key to sign \(context.appName).",
                    correctiveAction: "Import a PKCS#12 identity that includes its private key.",
                    routeTarget: .signingIdentity(fingerprint: identity.fingerprintSHA256)
                ))
            } else if identity.isExpired(at: context.referenceDate) || identity.trustStatus == .expired {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "certificate_expired",
                    plainLanguageReason: "The selected signing certificate has expired.",
                    correctiveAction: "Import or renew a valid signing certificate.",
                    routeTarget: .signingIdentity(fingerprint: identity.fingerprintSHA256)
                ))
            } else if identity.trustStatus == .revoked {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "certificate_revoked",
                    plainLanguageReason: "Apple confirmed that this signing certificate has been revoked.",
                    correctiveAction: "Choose or import a different valid signing identity.",
                    routeTarget: .signingIdentity(fingerprint: identity.fingerprintSHA256)
                ))
            } else if identity.trustStatus == .inconclusiveOffline {
                // Invariant: Never label offline/inconclusive trust failure as revoked!
                evidence.append(EvidenceItem(
                    layer: .deviceObserved,
                    targetName: "Signing Identity",
                    key: "certificate_trust",
                    status: .pending,
                    confidence: .unknown,
                    detail: "Certificate status couldn't be checked while offline. Saved identity is unchanged."
                ))
                blockers.append(SigningBlocker(
                    targetName: "Signing Identity",
                    failedCheck: "trust_check_offline",
                    plainLanguageReason: "Certificate status couldn't be checked. Your saved identity is unchanged.",
                    correctiveAction: "Retry check when online.",
                    routeTarget: .signingIdentity(fingerprint: identity.fingerprintSHA256),
                    isHardBlocker: false
                ))
            }
        } else {
            let reason = context.knownHostTeamID != nil
                ? "We recognized your signing team. This device needs access to its signing key to sign \(context.appName)."
                : "No usable signing identity with a private key is configured."
            blockers.append(SigningBlocker(
                targetName: context.appName,
                failedCheck: "identity_missing",
                plainLanguageReason: reason,
                correctiveAction: "Choose identity",
                routeTarget: .signingIdentity(fingerprint: nil)
            ))
        }

        if let requested = context.targetRequestedEntitlements {
            for key in requested.values.keys where EntitlementSemantics.isUnsupportedMobileEntitlement(key) {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "unsupported_macos_entitlement",
                    plainLanguageReason: "The entitlement '\(key)' is macOS-only and excluded from iPhone and iPad signing.",
                    correctiveAction: "Remove macOS-only entitlements before signing for iOS/iPadOS."
                ))
            }
        }

        if let profile = context.targetProfile {
            if profile.isExpired(at: context.referenceDate) {
                // Invariant: Active certificate + expired profile -> renew profile ONLY, never revoke working cert!
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "profile_expired",
                    plainLanguageReason: "The provisioning profile for \(context.appName) has expired while your certificate remains separate.",
                    correctiveAction: "Renew or replace the provisioning profile without revoking a working certificate.",
                    routeTarget: .signingIdentity(fingerprint: context.importedIdentity?.fingerprintSHA256)
                ))
            }
            if let identity = context.importedIdentity,
               !profile.developerCertificateFingerprints.isEmpty,
               !profile.authorizesCertificate(fingerprintSHA256: identity.fingerprintSHA256) {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "profile_certificate_mismatch",
                    plainLanguageReason: "The selected provisioning profile does not include your signing certificate.",
                    correctiveAction: "Choose a provisioning profile issued for this signing identity.",
                    routeTarget: .signingIdentity(fingerprint: identity.fingerprintSHA256)
                ))
            }
            if outcome == .installOnDevice,
               let udid = context.deviceUDID,
               !profile.authorizesDevice(udid: udid) {
                blockers.append(SigningBlocker(
                    targetName: context.appName,
                    failedCheck: "device_not_provisioned",
                    plainLanguageReason: "This device is not listed in the selected provisioning profile.",
                    correctiveAction: "Update the provisioning profile to include this device."
                ))
            }
            if let requested = context.targetRequestedEntitlements {
                for mismatch in EntitlementSemantics.validateAuthorization(
                    requested: requested,
                    authorizedBy: profile.entitlements
                ) {
                    blockers.append(SigningBlocker(
                        targetName: context.appName,
                        failedCheck: "entitlement_\(mismatch.key)",
                        plainLanguageReason: mismatch.reason,
                        correctiveAction: "Use a provisioning profile that authorizes '\(mismatch.key)'."
                    ))
                }
            }
        }
    }

    private func evaluateInstallCapacity(
        context: SigningAssessmentContext,
        evidence: inout [EvidenceItem],
        blockers: inout [SigningBlocker]
    ) {
        if let remaining = context.remainingKnownSlots, context.slotCost > remaining {
            evidence.append(EvidenceItem(
                layer: .deviceObserved,
                targetName: context.appName,
                key: "device_slots",
                status: .blocked,
                confidence: .verified,
                detail: "Needs \(context.slotCost) device slot(s), \(remaining) available."
            ))
            blockers.append(SigningBlocker(
                targetName: context.appName,
                failedCheck: "device_slots_full",
                plainLanguageReason: "All active device slots are in use, including Vela.",
                correctiveAction: "Run in Vela, manage device slots, or sign and export instead.",
                routeTarget: .fullCapacity(forJobID: nil)
            ))
        }
        if let availableIDs = context.availableAppIDs, context.appIDCost > availableIDs {
            blockers.append(SigningBlocker(
                targetName: context.appName,
                failedCheck: "app_id_quota_exhausted",
                plainLanguageReason: "\(context.appName) needs \(context.appIDCost) new App ID(s), and \(availableIDs) are available.",
                correctiveAction: "Wait for an App ID to expire or review optional extensions under Advanced.",
                routeTarget: .fullCapacity(forJobID: nil)
            ))
        }
    }

    private func determineReadiness(
        outcome: IntendedOutcome,
        context: SigningAssessmentContext,
        blockers: [SigningBlocker],
        hostAudit: TargetEntitlementAudit?,
        extensionAudit: TargetEntitlementAudit?
    ) -> ReadinessState {
        if blockers.contains(where: \.isHardBlocker) {
            return .blocked
        }
        if !blockers.isEmpty {
            return .actionRequired
        }
        if outcome == .runInVela && (hostAudit == nil || extensionAudit == nil) {
            return .unknown
        }
        if context.importedIdentity == nil {
            return .actionRequired
        }
        return .ready
    }

    private func determineConfidence(
        outcome: IntendedOutcome,
        context: SigningAssessmentContext,
        evidence: [EvidenceItem]
    ) -> VerificationConfidence {
        if evidence.contains(where: { $0.confidence == .unknown }) {
            return .unknown
        }
        if outcome == .runInVela && context.guestLaunchVerified == nil {
            return .estimated
        }
        return .verified
    }
}
