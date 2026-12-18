import Foundation
import VelaCore

/// Evaluates feed trust, digest agreement, publisher/domain changes, cross-origin redirects,
/// and iOS release compatibility (P5, Zeus V03–V07, LiveContainer version rules).
public enum SourceTrustEvaluator: Sendable {
    public static func evaluateDigest(
        calculatedSHA256: String,
        feedDeclaredSHA256: String?
    ) -> DigestVerificationStatus {
        let normalizedCalculated = calculatedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let rawFeed = feedDeclaredSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawFeed.isEmpty else {
            return .hashCalculatedNoFeedDigest(calculatedSHA256: normalizedCalculated)
        }
        if normalizedCalculated == rawFeed {
            return .matchesTrustedFeedDigest(calculatedSHA256: normalizedCalculated, feedDigest: rawFeed)
        }
        return .mismatch(calculatedSHA256: normalizedCalculated, expectedFeedDigest: rawFeed)
    }

    /// Detects publisher/domain changes or same-version digest conflicts between two offers
    /// for the same bundle ID. Richer metadata or matching display names NEVER alter publisher trust.
    public static func compareOrigin(
        existing: SourceAppListing,
        candidate: SourceAppListing,
        candidateVersion: SourceVersionEntry,
        calculatedSHA256: String
    ) -> DomainChangeComparison? {
        guard existing.bundleIdentifier == candidate.bundleIdentifier else {
            return nil
        }

        let digestStatus = evaluateDigest(
            calculatedSHA256: calculatedSHA256,
            feedDeclaredSHA256: candidateVersion.sha256
        )
        let domainChanged = existing.sourceDomain.lowercased() != candidate.sourceDomain.lowercased()
        let publisherChanged = existing.developerName.caseInsensitiveCompare(candidate.developerName) != .orderedSame

        let existingMatchingVersion = existing.versions.first { entry in
            entry.version == candidateVersion.version && entry.buildVersion == candidateVersion.buildVersion
        }
        let sameBuildDigestConflict: Bool
        if let existingDigest = existingMatchingVersion?.sha256?.lowercased(), !existingDigest.isEmpty {
            sameBuildDigestConflict = existingDigest != calculatedSHA256.lowercased()
        } else {
            sameBuildDigestConflict = false
        }

        guard domainChanged || publisherChanged || sameBuildDigestConflict else {
            return nil
        }

        let deltas = computePermissionDeltas(previous: existing.permissions, next: candidate.permissions)
        let reason: String
        if domainChanged {
            reason = "Source domain changed from \(existing.sourceDomain) to \(candidate.sourceDomain)."
        } else if publisherChanged {
            reason = "Publisher changed from \(existing.developerName) to \(candidate.developerName)."
        } else {
            reason = "A different digest was provided for the same version \(candidateVersion.displayVersionWithBuild)."
        }

        return DomainChangeComparison(
            bundleIdentifier: candidate.bundleIdentifier,
            oldDomain: existing.sourceDomain,
            newDomain: candidate.sourceDomain,
            oldPublisherName: existing.developerName,
            newPublisherName: candidate.developerName,
            version: candidateVersion.displayVersionWithBuild,
            permissionDeltas: deltas,
            digestStatus: digestStatus,
            requiresExplicitUserReview: true,
            reason: reason
        )
    }

    /// Evaluates whether a candidate update may proceed automatically or requires explicit review.
    /// Shadowing local file imports or domain changes are NEVER auto-promoted during background refresh.
    public static func evaluateCandidatePromotion(
        installedOrigin: AppOriginProvenance,
        installedPermissions: [SourceAppPermission] = [],
        candidateListing: SourceAppListing,
        candidateVersion: SourceVersionEntry,
        calculatedSHA256: String,
        isBackgroundRefresh: Bool
    ) -> SourceCandidatePromotionDecision {
        let digestStatus = evaluateDigest(
            calculatedSHA256: calculatedSHA256,
            feedDeclaredSHA256: candidateVersion.sha256
        )
        if case .mismatch(let calculated, let expected) = digestStatus {
            return .blockedDigestMismatch(calculated: calculated, expected: expected)
        }

        let oldDomain = installedOrigin.sourceDomain?.lowercased() ?? "local-file"
        let newDomain = candidateListing.sourceDomain.lowercased()
        let oldPublisher = installedOrigin.publisherName ?? "Local Import"
        let shadowsLocalImport = installedOrigin.kind == .filesImport
        let domainChanged = oldDomain != newDomain

        if shadowsLocalImport || domainChanged {
            let deltas = computePermissionDeltas(previous: installedPermissions, next: candidateListing.permissions)
            let reason = shadowsLocalImport
                ? "A feed release shadows a locally imported package and requires explicit approval before replacing it."
                : "Source domain changed from \(oldDomain) to \(newDomain)."
            return .requiresOriginComparison(
                DomainChangeComparison(
                    bundleIdentifier: candidateListing.bundleIdentifier,
                    oldDomain: oldDomain,
                    newDomain: newDomain,
                    oldPublisherName: oldPublisher,
                    newPublisherName: candidateListing.developerName,
                    version: candidateVersion.displayVersionWithBuild,
                    permissionDeltas: deltas,
                    digestStatus: digestStatus,
                    requiresExplicitUserReview: true,
                    reason: isBackgroundRefresh ? "\(reason) Background refresh staged it for review." : reason
                )
            )
        }

        return .approvedSameOrigin
    }

    /// Enforces approved-host redirect checks and prevents cross-origin credential forwarding (P5).
    public static func validateDownloadRedirect(
        from originalURL: URL,
        to destinationURL: URL,
        approvedHosts: Set<String>? = nil
    ) -> RedirectDecision {
        EndpointValidator.evaluateRedirect(
            from: originalURL,
            to: destinationURL,
            approvedHosts: approvedHosts
        )
    }

    /// Separates non-iOS (e.g. Apple TV) releases and incompatible OS builds from compatible ones
    /// without silently switching release channels.
    public static func partitionReleases(
        _ versions: [SourceVersionEntry],
        deviceOSVersion: String,
        preferredChannel: String? = nil
    ) -> ReleaseCompatibilitySplit {
        var compatible: [SourceVersionEntry] = []
        var incompatibleOS: [SourceVersionEntry] = []
        var nonIOS: [SourceVersionEntry] = []

        for entry in versions {
            if let preferredChannel,
               entry.channel.caseInsensitiveCompare(preferredChannel) != .orderedSame {
                continue
            }

            guard entry.platform.isIOSFamily else {
                nonIOS.append(entry)
                continue
            }

            let meetsMinOS: Bool
            if let minOS = entry.minOSVersion, !minOS.isEmpty {
                meetsMinOS = compareSemanticVersion(deviceOSVersion, minOS) != .orderedAscending
            } else {
                meetsMinOS = true
            }

            let meetsMaxOS: Bool
            if let maxOS = entry.maxOSVersion, !maxOS.isEmpty {
                meetsMaxOS = compareSemanticVersion(deviceOSVersion, maxOS) != .orderedDescending
            } else {
                meetsMaxOS = true
            }

            if meetsMinOS && meetsMaxOS {
                compatible.append(entry)
            } else {
                incompatibleOS.append(entry)
            }
        }

        let sortedCompatible = compatible.sorted(by: isNewerRelease)
        let sortedIncompatible = incompatibleOS.sorted(by: isNewerRelease)
        let sortedNonIOS = nonIOS.sorted(by: isNewerRelease)

        return ReleaseCompatibilitySplit(
            latestCompatible: sortedCompatible.first,
            compatibleReleases: sortedCompatible,
            incompatibleOSReleases: sortedIncompatible,
            nonIOSReleases: sortedNonIOS
        )
    }

    public static func computePermissionDeltas(
        previous: [SourceAppPermission],
        next: [SourceAppPermission]
    ) -> [PermissionDelta] {
        let prevMap = Dictionary(
            previous.map { ("\($0.type):\($0.name)", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let nextMap = Dictionary(
            next.map { ("\($0.type):\($0.name)", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let allKeys = Set(prevMap.keys).union(nextMap.keys).sorted()

        var deltas: [PermissionDelta] = []
        for key in allKeys {
            switch (prevMap[key], nextMap[key]) {
            case (nil, let added?):
                deltas.append(PermissionDelta(permissionName: added.name, changeKind: .added, newDescription: added.usageDescription))
            case (let removed?, nil):
                deltas.append(PermissionDelta(permissionName: removed.name, changeKind: .removed, previousDescription: removed.usageDescription))
            case (let old?, let new?) where old.usageDescription != new.usageDescription:
                deltas.append(PermissionDelta(permissionName: new.name, changeKind: .descriptionChanged, previousDescription: old.usageDescription, newDescription: new.usageDescription))
            default:
                break
            }
        }
        return deltas
    }

    public static func compareSemanticVersion(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let trimmedLeft = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRight = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let leftParts = numericVersionParts(trimmedLeft)
        let rightParts = numericVersionParts(trimmedRight)
        let count = max(leftParts.count, rightParts.count)
        for idx in 0..<count {
            let l = idx < leftParts.count ? leftParts[idx] : 0
            let r = idx < rightParts.count ? rightParts[idx] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        if isPurelyNumericVersion(trimmedLeft) && isPurelyNumericVersion(trimmedRight) {
            return .orderedSame
        }
        return trimmedLeft.localizedStandardCompare(trimmedRight)
    }

    private static func isPurelyNumericVersion(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        let segments = raw.split(separator: ".", omittingEmptySubsequences: false)
        return !segments.isEmpty && segments.allSatisfy { segment in
            !segment.isEmpty && segment.allSatisfy(\.isASCII) && segment.allSatisfy(\.isNumber)
        }
    }

    private static func isNewerRelease(_ lhs: SourceVersionEntry, _ rhs: SourceVersionEntry) -> Bool {
        let versionOrder = compareSemanticVersion(lhs.version, rhs.version)
        if versionOrder != .orderedSame {
            return versionOrder == .orderedDescending
        }
        switch (lhs.buildVersion, rhs.buildVersion) {
        case (let lb?, let rb?):
            return compareSemanticVersion(lb, rb) == .orderedDescending
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return (lhs.parsedDate ?? .distantPast) > (rhs.parsedDate ?? .distantPast)
        }
    }

    private static func numericVersionParts(_ raw: String) -> [Int] {
        raw.split(separator: ".").map { segment in
            let digits = segment.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
    }
}
