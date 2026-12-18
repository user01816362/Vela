import Foundation
import VelaCore

/// Represents a newer compatible release discovered in a subscribed AltSource feed
/// for a non-hidden app in the user's Library.
public struct SourceUpdateCandidate: Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID { appID }

    public let appID: UUID
    public let bundleIdentifier: String
    public let appName: String
    public let installedVersion: String
    public let installedBuild: String?
    public let availableVersion: String
    public let availableBuild: String?
    public let releaseChannel: String
    public let sourceID: String
    public let sourceName: String
    public let sourceDomain: String
    public let downloadURLString: String
    public let expectedSHA256: String?
    public let sizeBytes: Int64?
    public let releaseNotes: String?
    public let requiresDomainReview: Bool
    public let originChangeSummary: DomainChangeComparison?

    public init(
        appID: UUID,
        bundleIdentifier: String,
        appName: String = "",
        installedVersion: String,
        installedBuild: String? = nil,
        availableVersion: String,
        availableBuild: String? = nil,
        releaseChannel: String = "stable",
        sourceID: String,
        sourceName: String,
        sourceDomain: String = "",
        downloadURLString: String,
        expectedSHA256: String? = nil,
        sizeBytes: Int64? = nil,
        releaseNotes: String? = nil,
        requiresDomainReview: Bool = false,
        originChangeSummary: DomainChangeComparison? = nil
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.installedVersion = installedVersion
        self.installedBuild = installedBuild
        self.availableVersion = availableVersion
        self.availableBuild = availableBuild
        self.releaseChannel = releaseChannel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.sourceDomain = sourceDomain.lowercased()
        self.downloadURLString = downloadURLString
        self.expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.sizeBytes = sizeBytes
        self.releaseNotes = releaseNotes
        self.requiresDomainReview = requiresDomainReview
        self.originChangeSummary = originChangeSummary
    }

    public var downloadURL: URL? {
        guard let url = URL(string: downloadURLString),
              let validated = try? EndpointValidator.validateExternalHTTPS(url) else { return nil }
        return validated.url
    }
}

/// Aggregated result of comparing tracked apps against loaded AltSource feeds,
/// honoring per-scope version decisions and publisher/domain trust boundaries.
public struct SourceUpdateCheckSummary: Sendable, Equatable, Hashable {
    public let availableUpdates: [SourceUpdateCandidate]
    public let suppressedByDecisionAppIDs: Set<UUID>
    public let domainReviewRequired: [SourceUpdateCandidate]

    public init(
        availableUpdates: [SourceUpdateCandidate],
        suppressedByDecisionAppIDs: Set<UUID>,
        domainReviewRequired: [SourceUpdateCandidate]
    ) {
        self.availableUpdates = availableUpdates
        self.suppressedByDecisionAppIDs = suppressedByDecisionAppIDs
        self.domainReviewRequired = domainReviewRequired
    }

    /// Exact set of non-hidden `AppRecord.id` values with an eligible update for Library & Store `Updates`.
    public var updateAvailableAppIDs: Set<UUID> { Set(availableUpdates.map(\.appID)) }
    public var sameOriginUpdates: [SourceUpdateCandidate] { availableUpdates.filter { !$0.requiresDomainReview } }
}

/// Compares non-hidden `AppRecord` entries against loaded `AltSourceFeed` catalogs using
/// semantic/numeric version comparison, `SourceTrustEvaluator` origin/shadowing checks,
/// and `VersionDecisionStore` `skipBuild` / `pauseThrough` suppression rules.
public struct SourceUpdateChecker: Sendable {
    public init() {}

    public func checkForUpdates(
        installedApps: [AppRecord],
        feeds: [AltSourceFeed],
        decisionStore: VersionDecisionStore? = nil,
        deviceOSVersion: String = "27.0"
    ) async -> SourceUpdateCheckSummary {
        var offersByBundleID: [String: [(feed: AltSourceFeed, listing: SourceAppListing)]] = [:]
        for feed in feeds {
            for listing in feed.apps {
                offersByBundleID[listing.bundleIdentifier, default: []].append((feed, listing))
            }
        }

        var availableUpdates: [SourceUpdateCandidate] = []
        var suppressedAppIDs: Set<UUID> = []

        for app in installedApps where !app.isHidden {
            guard let matchingOffers = offersByBundleID[app.bundleIdentifier], !matchingOffers.isEmpty else {
                continue
            }
            switch await evaluateApp(app, offers: matchingOffers, decisionStore: decisionStore, deviceOSVersion: deviceOSVersion) {
            case .update(let candidate): availableUpdates.append(candidate)
            case .suppressed: suppressedAppIDs.insert(app.id)
            case .upToDate: break
            }
        }

        let sortedUpdates = availableUpdates.sorted { lhs, rhs in
            if lhs.bundleIdentifier != rhs.bundleIdentifier {
                return lhs.bundleIdentifier < rhs.bundleIdentifier
            }
            return lhs.appID.uuidString < rhs.appID.uuidString
        }
        return SourceUpdateCheckSummary(
            availableUpdates: sortedUpdates,
            suppressedByDecisionAppIDs: suppressedAppIDs,
            domainReviewRequired: sortedUpdates.filter(\.requiresDomainReview)
        )
    }

    /// Returns `true` when the available version/build is strictly newer than the installed version/build.
    public static func isNewerVersion(
        availableVersion: String,
        availableBuild: String?,
        thanInstalledVersion installedVersion: String,
        installedBuild: String?
    ) -> Bool {
        let marketingOrder = SourceTrustEvaluator.compareSemanticVersion(availableVersion, installedVersion)
        if marketingOrder != .orderedSame {
            return marketingOrder == .orderedDescending
        }
        guard let avail = availableBuild?.trimmingCharacters(in: .whitespacesAndNewlines), !avail.isEmpty,
              let inst = installedBuild?.trimmingCharacters(in: .whitespacesAndNewlines), !inst.isEmpty else {
            return false
        }
        return SourceTrustEvaluator.compareSemanticVersion(avail, inst) == .orderedDescending
    }

    private enum AppEvaluationResult {
        case update(SourceUpdateCandidate)
        case suppressed
        case upToDate
    }

    private struct ResolvedOffer {
        let feed: AltSourceFeed
        let listing: SourceAppListing
        let version: SourceVersionEntry
        let validatedDownloadURL: URL
        let isSameOrigin: Bool
    }

    private func evaluateApp(
        _ app: AppRecord,
        offers: [(feed: AltSourceFeed, listing: SourceAppListing)],
        decisionStore: VersionDecisionStore?,
        deviceOSVersion: String
    ) async -> AppEvaluationResult {
        let preferredChannel = app.version.releaseChannel.trimmingCharacters(in: .whitespacesAndNewlines)
        let channelFilter = preferredChannel.isEmpty ? nil : preferredChannel

        var sameOriginOffers: [ResolvedOffer] = []
        var crossOriginOffers: [ResolvedOffer] = []

        for pair in offers {
            let split = SourceTrustEvaluator.partitionReleases(
                pair.listing.versions,
                deviceOSVersion: deviceOSVersion,
                preferredChannel: channelFilter
            )
            guard let newest = newestValidNewerRelease(in: split.compatibleReleases, installed: app.version) else {
                continue
            }
            let sameOrigin = isSameOrigin(appOrigin: app.origin, feed: pair.feed, listing: pair.listing)
            let resolved = ResolvedOffer(
                feed: pair.feed,
                listing: pair.listing,
                version: newest.entry,
                validatedDownloadURL: newest.url,
                isSameOrigin: sameOrigin
            )
            if sameOrigin { sameOriginOffers.append(resolved) } else { crossOriginOffers.append(resolved) }
        }

        // Prefer same-origin updates; never bypass a same-origin skip/pause by switching to another mirror.
        let orderedPool = (sameOriginOffers.isEmpty ? crossOriginOffers : sameOriginOffers).sorted(by: isPreferredOffer)
        guard !orderedPool.isEmpty else { return .upToDate }

        var sawSuppressed = false
        for offer in orderedPool {
            if let decisionStore {
                let versionID = VersionBuildIdentifier(
                    marketingVersion: offer.version.version,
                    buildNumber: offer.version.buildVersion
                )
                let eligibility = await decisionStore.evaluateEligibility(
                    bundleID: app.bundleIdentifier,
                    sourceID: offer.feed.id,
                    channel: offer.version.channel,
                    offer: versionID
                )
                if eligibility != .eligible {
                    sawSuppressed = true
                    if offer.isSameOrigin { return .suppressed }
                    continue
                }
            }
            return .update(buildCandidate(for: app, offer: offer))
        }
        return sawSuppressed ? .suppressed : .upToDate
    }

    private func newestValidNewerRelease(
        in compatibleReleases: [SourceVersionEntry],
        installed: AppVersionDescriptor
    ) -> (entry: SourceVersionEntry, url: URL)? {
        for entry in compatibleReleases {
            guard Self.isNewerVersion(
                availableVersion: entry.version,
                availableBuild: entry.buildVersion,
                thanInstalledVersion: installed.marketingVersion,
                installedBuild: installed.buildNumber
            ),
            let downloadURL = entry.downloadURL,
            let validated = try? EndpointValidator.validateExternalHTTPS(downloadURL) else {
                continue
            }
            return (entry, validated.url)
        }
        return nil
    }

    private func isSameOrigin(appOrigin: AppOriginProvenance, feed: AltSourceFeed, listing: SourceAppListing) -> Bool {
        guard appOrigin.kind != .filesImport else { return false }
        if let installedSourceID = appOrigin.sourceID, !installedSourceID.isEmpty, installedSourceID == feed.id {
            return (appOrigin.sourceDomain?.lowercased() ?? feed.domain.lowercased()) == listing.sourceDomain.lowercased()
        }
        if let installedDomain = appOrigin.sourceDomain?.lowercased(), !installedDomain.isEmpty {
            return installedDomain == listing.sourceDomain.lowercased()
        }
        return false
    }

    private func isPreferredOffer(_ lhs: ResolvedOffer, _ rhs: ResolvedOffer) -> Bool {
        if lhs.isSameOrigin != rhs.isSameOrigin { return lhs.isSameOrigin }
        let cmp = SourceTrustEvaluator.compareSemanticVersion(lhs.version.version, rhs.version.version)
        if cmp != .orderedSame { return cmp == .orderedDescending }
        if let lb = lhs.version.buildVersion, let rb = rhs.version.buildVersion {
            let buildCmp = SourceTrustEvaluator.compareSemanticVersion(lb, rb)
            if buildCmp != .orderedSame { return buildCmp == .orderedDescending }
        }
        return lhs.feed.id < rhs.feed.id
    }

    private func buildCandidate(for app: AppRecord, offer: ResolvedOffer) -> SourceUpdateCandidate {
        let preDownloadVersion = SourceVersionEntry(
            version: offer.version.version,
            buildVersion: offer.version.buildVersion,
            dateString: offer.version.dateString,
            parsedDate: offer.version.parsedDate,
            localizedDescription: offer.version.localizedDescription,
            downloadURL: offer.validatedDownloadURL,
            size: offer.version.size,
            minOSVersion: offer.version.minOSVersion,
            maxOSVersion: offer.version.maxOSVersion,
            sha256: nil,
            channel: offer.version.channel,
            platform: offer.version.platform
        )
        let promotion = SourceTrustEvaluator.evaluateCandidatePromotion(
            installedOrigin: app.origin,
            installedPermissions: [],
            candidateListing: offer.listing,
            candidateVersion: preDownloadVersion,
            calculatedSHA256: "",
            isBackgroundRefresh: false
        )

        var requiresReview = false
        var originComparison: DomainChangeComparison?

        switch promotion {
        case .approvedSameOrigin:
            if let oldPublisher = app.origin.publisherName, !oldPublisher.isEmpty,
               oldPublisher.caseInsensitiveCompare(offer.listing.developerName) != .orderedSame {
                requiresReview = true
                originComparison = DomainChangeComparison(
                    bundleIdentifier: app.bundleIdentifier,
                    oldDomain: app.origin.sourceDomain ?? offer.listing.sourceDomain,
                    newDomain: offer.listing.sourceDomain,
                    oldPublisherName: oldPublisher,
                    newPublisherName: offer.listing.developerName,
                    version: offer.version.displayVersionWithBuild,
                    permissionDeltas: [],
                    digestStatus: .hashCalculatedNoFeedDigest(calculatedSHA256: ""),
                    requiresExplicitUserReview: true,
                    reason: "Publisher changed from \(oldPublisher) to \(offer.listing.developerName)."
                )
            }
        case .requiresOriginComparison(let comparison):
            requiresReview = true
            originComparison = comparison
        case .blockedDigestMismatch, .blockedInsecureRedirect:
            requiresReview = true
        }

        return SourceUpdateCandidate(
            appID: app.id,
            bundleIdentifier: app.bundleIdentifier,
            appName: app.displayName,
            installedVersion: app.version.marketingVersion,
            installedBuild: app.version.buildNumber,
            availableVersion: offer.version.version,
            availableBuild: offer.version.buildVersion,
            releaseChannel: offer.version.channel,
            sourceID: offer.feed.id,
            sourceName: offer.feed.name,
            sourceDomain: offer.listing.sourceDomain,
            downloadURLString: offer.validatedDownloadURL.absoluteString,
            expectedSHA256: offer.version.sha256,
            sizeBytes: offer.version.size,
            releaseNotes: offer.version.localizedDescription,
            requiresDomainReview: requiresReview,
            originChangeSummary: originComparison
        )
    }
}
