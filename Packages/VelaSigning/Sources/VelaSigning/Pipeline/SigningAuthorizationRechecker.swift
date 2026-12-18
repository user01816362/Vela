import Foundation
import VelaCore

/// Verifies P6 authorization drift after waits and validates credentials/profiles before signing.
public enum SigningAuthorizationRechecker: Sendable {
    public static func recheck(
        approvedPlan: SigningPlanSnapshot,
        currentArtifactDigest: String,
        currentIdentity: SigningIdentityRecord,
        currentProfilesByTarget: [String: ProvisioningProfileInfo],
        appName: String,
        now: Date = Date()
    ) throws {
        guard approvedPlan.artifactDigest == currentArtifactDigest else {
            throw VelaError.credentialInvalid(
                stage: "authorization_recheck",
                summary: "The package bytes for \(appName) changed since review.",
                action: "Review Again",
                code: "PLAN_ARTIFACT_DRIFT"
            )
        }
        guard approvedPlan.teamID == currentIdentity.teamID else {
            throw VelaError.credentialInvalid(
                stage: "authorization_recheck",
                summary: "Your signing team changed while \(appName) was waiting.",
                action: "Review Again",
                code: "PLAN_TEAM_DRIFT"
            )
        }
        guard approvedPlan.signerFingerprint == currentIdentity.fingerprintSHA256 else {
            throw VelaError.credentialInvalid(
                stage: "authorization_recheck",
                summary: "Your signing identity changed while \(appName) was waiting.",
                action: "Review Again",
                code: "PLAN_IDENTITY_DRIFT"
            )
        }
        guard currentIdentity.hasPrivateKey,
              !currentIdentity.isExpired(at: now),
              currentIdentity.trustStatus == .valid else {
            throw VelaError.credentialInvalid(
                stage: "authorization_recheck",
                summary: "The signing identity is no longer valid for \(appName).",
                action: "Review Again",
                code: "PLAN_IDENTITY_INVALID"
            )
        }

        for targetID in approvedPlan.targetBundleIDs {
            guard let expectedDigest = approvedPlan.profileDigestsByTarget[targetID],
                  let profile = currentProfilesByTarget[targetID],
                  profile.profileDigestSHA256 == expectedDigest else {
                throw VelaError.credentialInvalid(
                    stage: "authorization_recheck",
                    summary: "A provisioning profile changed while \(appName) was waiting.",
                    action: "Review Again",
                    code: "PLAN_PROFILE_DRIFT"
                )
            }
            if profile.isExpired(at: now) {
                throw VelaError.credentialInvalid(
                    stage: "authorization_recheck",
                    summary: "A provisioning profile expired while \(appName) was waiting.",
                    action: "Renew the provisioning profile and review again.",
                    code: "PLAN_PROFILE_EXPIRED"
                )
            }
        }
    }

    public static func validateCredentials(
        identity: SigningIdentityRecord,
        profiles: [String: ProvisioningProfileInfo],
        targets: [SigningTargetDescriptor],
        now: Date
    ) throws {
        guard identity.hasPrivateKey, !identity.isExpired(at: now), identity.trustStatus == .valid else {
            throw VelaError.credentialInvalid(
                stage: "signing_validate",
                summary: "Signing identity is missing a private key, expired, or untrusted.",
                code: "SIGNING_IDENTITY_UNUSABLE"
            )
        }
        for target in targets {
            guard let profile = profiles[target.mappedBundleID] ?? profiles[target.originalBundleID] else {
                throw VelaError.credentialMissing(
                    stage: "signing_validate",
                    summary: "Missing provisioning profile for '\(target.mappedBundleID)'.",
                    code: "SIGNING_MISSING_PROFILE"
                )
            }
            if profile.isExpired(at: now) {
                throw VelaError.credentialInvalid(
                    stage: "signing_validate",
                    summary: "Provisioning profile for '\(target.mappedBundleID)' has expired.",
                    code: "SIGNING_PROFILE_EXPIRED"
                )
            }
        }
    }
}
