import Foundation
import Testing
import VelaCore
@testable import VelaStore

private actor MockSourceFeedFetcher: SourceFeedFetcher {
    private var responses: [URL: Result<Data, Error>]
    private var fetchCounts: [URL: Int] = [:]

    init(responses: [URL: Result<Data, Error>]) {
        self.responses = responses
    }

    func setResponse(_ result: Result<Data, Error>, for url: URL) {
        responses[url] = result
    }

    func fetchCount(for url: URL) -> Int {
        fetchCounts[url] ?? 0
    }

    func fetchFeedData(from url: URL) async throws -> Data {
        fetchCounts[url, default: 0] += 1
        guard let result = responses[url] else {
            throw VelaError.networkBlocked(stage: "mock_fetch", summary: "Missing mock response", code: "MOCK_404")
        }
        return try result.get()
    }
}

@Suite("P5 & P8 · AltStore Sources, Trust Evaluation, Compatibility Split, and Version Preferences")
struct SourcesAndTrustTests {
    private static func makeFeedJSON(name: String, bundleID: String, version: String, sha256: String? = nil) -> Data {
        let shaField = sha256.map { ",\"sha256\": \"\($0)\"" } ?? ""
        let json = """
        {
          "name": "\(name)",
          "subtitle": "Trusted feed",
          "apps": [
            {
              "name": "Reader",
              "bundleIdentifier": "\(bundleID)",
              "developerName": "Studio One",
              "versions": [
                {
                  "version": "\(version)",
                  "buildVersion": "90",
                  "date": "2026-12-10T10:00:00Z",
                  "downloadURL": "https://cdn.example.org/reader.ipa",
                  "size": 86000000,
                  "minOSVersion": "27.0"\(shaField)
                }
              ],
              "permissions": [
                { "type": "entitlement", "name": "Camera", "usageDescription": "Scan QR codes" }
              ]
            }
          ],
          "news": [
            { "identifier": "n1", "title": "Release 2.2", "caption": "Bug fixes" }
          ]
        }
        """
        return Data(json.utf8)
    }

    @Test("P8: Partial source batch reports '3 updated · 2 need attention', retains known-good catalog, and retries failed only")
    func partialBatchRefreshAndRetryFailedOnly() async throws {
        let urls = try (1...5).map { idx in
            try #require(URL(string: "https://source\(idx).example.org/feed.json"))
        }

        let initialTime = Date(timeIntervalSince1970: 1_765_000_000)
        let failTime = Date(timeIntervalSince1970: 1_765_003_600)
        let retryTime = Date(timeIntervalSince1970: 1_765_007_200)

        let fetcher = MockSourceFeedFetcher(responses: [
            urls[0]: .success(Self.makeFeedJSON(name: "Source 1", bundleID: "com.example.a1", version: "1.0")),
            urls[1]: .success(Self.makeFeedJSON(name: "Source 2", bundleID: "com.example.a2", version: "1.0")),
            urls[2]: .success(Self.makeFeedJSON(name: "Source 3", bundleID: "com.example.a3", version: "1.0")),
            urls[3]: .success(Self.makeFeedJSON(name: "Source 4", bundleID: "com.example.a4", version: "1.0")),
            urls[4]: .success(Self.makeFeedJSON(name: "Source 5", bundleID: "com.example.a5", version: "1.0")),
        ])

        let engine = SourceCatalogEngine(fetcher: fetcher)
        for (idx, url) in urls.enumerated() {
            _ = try await engine.registerSource(id: "src-\(idx + 1)", feedURL: url, displayName: "Source \(idx + 1)")
        }

        // First populate known-good feeds.
        let initialBatch = await engine.refreshBatch(now: initialTime)
        #expect(initialBatch.updatedCount == 5)
        #expect(initialBatch.failedCount == 0)

        // Break source 4 with invalid JSON and source 5 with network failure.
        await fetcher.setResponse(.success(Data("{ invalid json".utf8)), for: urls[3])
        await fetcher.setResponse(
            .failure(VelaError.networkBlocked(stage: "fetch", summary: "Offline", code: "OFFLINE")),
            for: urls[4]
        )

        let partial = await engine.refreshBatch(now: failTime)
        #expect(partial.updatedCount == 3)
        #expect(partial.failedCount == 2)
        #expect(partial.summaryText == "3 updated · 2 need attention")
        #expect(Set(partial.retryableSourceIDs) == Set(["src-4", "src-5"]))

        // Known-good catalog for src-4 is preserved while lastAttemptedAt advances past lastSuccessfulRefreshAt.
        let preservedSrc4 = await engine.feed(id: "src-4")
        #expect(preservedSrc4?.apps.first?.bundleIdentifier == "com.example.a4")
        #expect(preservedSrc4?.lastSuccessfulRefreshAt == initialTime)
        #expect(preservedSrc4?.lastAttemptedAt == failTime)

        // Fix sources 4 & 5 and retry ONLY failed sources.
        await fetcher.setResponse(.success(Self.makeFeedJSON(name: "Source 4", bundleID: "com.example.a4", version: "1.1")), for: urls[3])
        await fetcher.setResponse(.success(Self.makeFeedJSON(name: "Source 5", bundleID: "com.example.a5", version: "1.1")), for: urls[4])

        let retried = await engine.retryFailed(from: partial, now: retryTime)
        #expect(retried.updatedCount == 2)
        #expect(retried.failedCount == 0)

        // Sources 1..3 were fetched twice (initial + batch), NOT a third time during retryFailed!
        #expect(await fetcher.fetchCount(for: urls[0]) == 2)
        #expect(await fetcher.fetchCount(for: urls[1]) == 2)
        #expect(await fetcher.fetchCount(for: urls[2]) == 2)
        // Sources 4..5 were fetched 3 times (initial + failed batch + retryFailed).
        #expect(await fetcher.fetchCount(for: urls[3]) == 3)
        #expect(await fetcher.fetchCount(for: urls[4]) == 3)
    }

    @Test("P5: Digest labels, domain-change review, background shadowing guard, and cross-origin credential stripping")
    func trustEvaluationAndRedirectSafety() throws {
        // Distinguish "Hash calculated" vs "Matches trusted feed digest" vs mismatch
        let calculatedOnly = SourceTrustEvaluator.evaluateDigest(calculatedSHA256: "abc123", feedDeclaredSHA256: nil)
        #expect(calculatedOnly.statusLabel == "Hash calculated")
        #expect(calculatedOnly.allowsInstallation)

        let matched = SourceTrustEvaluator.evaluateDigest(calculatedSHA256: "abc123", feedDeclaredSHA256: "ABC123")
        #expect(matched.statusLabel == "Matches trusted feed digest")
        #expect(matched.allowsInstallation)

        let mismatch = SourceTrustEvaluator.evaluateDigest(calculatedSHA256: "abc123", feedDeclaredSHA256: "deadbeef")
        #expect(!mismatch.allowsInstallation)

        // Domain change review with permission deltas
        let existing = SourceAppListing(
            sourceID: "official",
            sourceDomain: "official.example.org",
            bundleIdentifier: "com.example.reader",
            name: "Reader",
            developerName: "Original Publisher",
            versions: [SourceVersionEntry(version: "2.2", buildVersion: "89", sha256: "1111")],
            permissions: [SourceAppPermission(type: "privacy", name: "Photos", usageDescription: "Import covers")]
        )
        let mirror = SourceAppListing(
            sourceID: "mirror",
            sourceDomain: "mirror.otherdomain.net",
            bundleIdentifier: "com.example.reader",
            name: "Reader",
            developerName: "Mirror Repackager",
            versions: [SourceVersionEntry(version: "2.2", buildVersion: "90", sha256: "2222")],
            permissions: [
                SourceAppPermission(type: "privacy", name: "Photos", usageDescription: "Import covers"),
                SourceAppPermission(type: "privacy", name: "Contacts", usageDescription: "Share items"),
            ]
        )

        let comparison = try #require(
            SourceTrustEvaluator.compareOrigin(
                existing: existing,
                candidate: mirror,
                candidateVersion: mirror.versions[0],
                calculatedSHA256: "2222"
            )
        )
        #expect(comparison.oldDomain == "official.example.org")
        #expect(comparison.newDomain == "mirror.otherdomain.net")
        #expect(comparison.requiresExplicitUserReview)
        #expect(comparison.permissionDeltas.contains { $0.permissionName == "Contacts" && $0.changeKind == .added })

        // Shadowing local import during background refresh must NEVER auto-promote
        let localOrigin = AppOriginProvenance(kind: .filesImport, sourceDomain: nil, publisherName: "Local Import")
        let decision = SourceTrustEvaluator.evaluateCandidatePromotion(
            installedOrigin: localOrigin,
            candidateListing: mirror,
            candidateVersion: mirror.versions[0],
            calculatedSHA256: "2222",
            isBackgroundRefresh: true
        )
        guard case .requiresOriginComparison(let bgComparison) = decision else {
            Issue.record("Background refresh must never auto-promote a feed shadowing a local file.")
            return
        }
        #expect(bgComparison.requiresExplicitUserReview)

        // Cross-origin redirect strips credentials and blocks unapproved host
        let startURL = try #require(URL(string: "https://official.example.org/reader.ipa"))
        let redirectedCrossOrigin = try #require(URL(string: "https://cdn-other.example.net/reader.ipa"))
        let stripped = SourceTrustEvaluator.validateDownloadRedirect(from: startURL, to: redirectedCrossOrigin)
        #expect(stripped.allowed)
        #expect(stripped.originChanged)
        #expect(stripped.stripCredentials)

        let blockedByPolicy = SourceTrustEvaluator.validateDownloadRedirect(
            from: startURL,
            to: redirectedCrossOrigin,
            approvedHosts: ["official.example.org"]
        )
        #expect(!blockedByPolicy.allowed)
        #expect(blockedByPolicy.stripCredentials)
    }

    @Test("Compatibility split separates non-iOS (Apple TV) and incompatible OS builds without silent track switching")
    func releaseCompatibilityPartitioning() {
        let releases = [
            SourceVersionEntry(version: "2.4", buildVersion: "83", minOSVersion: "27.0", channel: "stable", platform: .iOS),
            SourceVersionEntry(version: "2.5", buildVersion: "90", minOSVersion: "27.0", channel: "beta", platform: .iOS),
            SourceVersionEntry(version: "3.0", buildVersion: "110", minOSVersion: "28.0", channel: "stable", platform: .iOS),
            SourceVersionEntry(version: "2.9", buildVersion: "105", minOSVersion: "27.0", channel: "stable", platform: .tvOS),
        ]

        let stableSplit = SourceTrustEvaluator.partitionReleases(releases, deviceOSVersion: "27.0", preferredChannel: "stable")
        #expect(stableSplit.latestCompatible?.version == "2.4")
        #expect(stableSplit.latestCompatible?.buildVersion == "83")
        #expect(stableSplit.incompatibleOSReleases.map(\.version) == ["3.0"])
        #expect(stableSplit.nonIOSReleases.map(\.version) == ["2.9"])
        // Beta track is never silently mixed into stable results.
        #expect(!stableSplit.compatibleReleases.contains { $0.channel == "beta" })
    }

    @Test("VersionDecisionStore separates Skip this build vs Pause through version scoped by (bundleID, sourceID, channel)")
    func skipBuildVsPauseThroughAndDowngradeCommit() async {
        let store = VersionDecisionStore()
        let bundle = "com.example.atlas"

        // Skip build 89 still offers build 90
        await store.skipBuild(
            bundleID: bundle,
            sourceID: "official",
            channel: "stable",
            buildKey: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "89")
        )
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "stable",
                offer: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "89")
            ) == .skippedBuild(VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "89"))
        )
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "stable",
                offer: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
            ) == .eligible
        )

        // Pause through 2.2 (90) suppresses 2.2 (90), surfaces 2.3 (91) stable, and never leaks to beta or another source
        await store.pauseThrough(
            bundleID: bundle,
            sourceID: "official",
            channel: "stable",
            versionKey: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
        )
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "stable",
                offer: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
            ) == .pausedThrough(VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90"))
        )
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "stable",
                offer: VersionBuildIdentifier(marketingVersion: "2.3", buildNumber: "91")
            ) == .eligible
        )
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "beta",
                offer: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
            ) == .eligible
        )

        // Failed downgrade must NOT commit staged preference
        let scope = VersionScopeKey(bundleIdentifier: bundle, sourceID: "official", releaseChannel: "beta")
        await store.stageDowngradePreference(
            PendingDowngradePreference(
                scope: scope,
                rule: .pauseThrough(VersionBuildIdentifier(marketingVersion: "2.3", buildNumber: "95")),
                targetInstalledVersion: VersionBuildIdentifier(marketingVersion: "2.1", buildNumber: "88")
            )
        )
        let failedCommit = await store.commitDowngradePreference(for: scope, installationVerified: false)
        #expect(!failedCommit)
        #expect(await store.activeRules(for: scope).isEmpty)

        // Resume clears stable suppressions
        await store.resumeUpdates(bundleID: bundle, sourceID: "official", channel: "stable")
        #expect(
            await store.evaluateEligibility(
                bundleID: bundle,
                sourceID: "official",
                channel: "stable",
                offer: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
            ) == .eligible
        )
    }

    @Test("SourceTrustEvaluator tolerates duplicate feed permissions and treats 27.0 == 27.0.0")
    func duplicatePermissionsAndNumericSemverEquality() {
        let prev = [
            SourceAppPermission(type: "privacy", name: "Camera", usageDescription: "Old"),
            SourceAppPermission(type: "privacy", name: "Camera", usageDescription: "Updated"),
        ]
        let next = [
            SourceAppPermission(type: "privacy", name: "Camera", usageDescription: "First"),
            SourceAppPermission(type: "privacy", name: "Camera", usageDescription: "Latest"),
            SourceAppPermission(type: "privacy", name: "Photos", usageDescription: "Import"),
        ]
        let deltas = SourceTrustEvaluator.computePermissionDeltas(previous: prev, next: next)
        #expect(deltas.contains { $0.permissionName == "Camera" && $0.changeKind == .descriptionChanged && $0.newDescription == "Latest" })
        #expect(deltas.contains { $0.permissionName == "Photos" && $0.changeKind == .added })

        #expect(SourceTrustEvaluator.compareSemanticVersion("27.0", "27.0.0") == .orderedSame)
        #expect(SourceTrustEvaluator.compareSemanticVersion("27.0.0", "27.0") == .orderedSame)
        let releases = [SourceVersionEntry(version: "1.0", buildVersion: "1", minOSVersion: "27.0.0", channel: "stable", platform: .iOS)]
        let split = SourceTrustEvaluator.partitionReleases(releases, deviceOSVersion: "27.0", preferredChannel: "stable")
        #expect(split.latestCompatible?.version == "1.0")
        #expect(split.incompatibleOSReleases.isEmpty)
    }
}
