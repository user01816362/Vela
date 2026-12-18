import Foundation
import Testing
import VelaCore
@testable import VelaStore

private final class MockStoreHTTPTransport: StoreHTTPDataTransport, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

private final class RecordedRequestsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        storage.append(request)
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@Suite("AppStoreCatalogClient, Screenshots & SourceUpdateChecker")
struct AppStoreCatalogAndUpdateCheckerTests {
    @Test("Region-scoped iTunes search & lookup parse metadata, deduplicate trackID, and resolve App Store handoff")
    func regionScopedSearchAndLookup() async throws {
        let recorder = RecordedRequestsBox()
        let searchPayload = """
        {
          "resultCount": 2,
          "results": [
            {
              "kind": "software",
              "trackId": 9001,
              "bundleId": "com.example.reader",
              "trackName": "Example Reader",
              "artistName": "Example Labs",
              "version": "3.4.1",
              "releaseNotes": "Faster indexing",
              "description": "Offline reader app.",
              "primaryGenreName": "Productivity",
              "averageUserRating": 4.8,
              "userRatingCount": 312,
              "formattedPrice": "Free",
              "artworkUrl512": "https://is1-ssl.mzstatic.com/image/512.png",
              "screenshotUrls": ["https://is1-ssl.mzstatic.com/screen/1.png"],
              "ipadScreenshotUrls": ["https://is1-ssl.mzstatic.com/screen/ipad1.png"],
              "trackViewUrl": "https://apps.apple.com/jp/app/example-reader/id9001",
              "minimumOsVersion": "17.0",
              "fileSizeBytes": "52428800"
            },
            {
              "kind": "ipad-software",
              "trackId": 9001,
              "bundleId": "com.example.reader",
              "trackName": "Example Reader",
              "artistName": "Example Labs",
              "version": "3.4.1",
              "trackViewUrl": "https://apps.apple.com/jp/app/example-reader/id9001"
            }
          ]
        }
        """

        let transport = MockStoreHTTPTransport { request in
            recorder.append(request)
            let url = request.url ?? URL(string: "https://itunes.apple.com/search")!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(searchPayload.utf8), response)
        }

        let client = AppStoreCatalogClient(transport: transport)
        let results = try await client.search(query: "Reader", regionCode: "jp", limit: 10)

        #expect(results.count == 1)
        let item = try #require(results.first)
        #expect(item.trackID == 9001)
        #expect(item.bundleIdentifier == "com.example.reader")
        #expect(item.regionCode == "JP")
        #expect(item.fileSizeBytes == 52_428_800)
        #expect(item.artworkURLString == "https://is1-ssl.mzstatic.com/image/512.png")
        #expect(item.screenshotURLs == ["https://is1-ssl.mzstatic.com/screen/1.png"])
        #expect(item.ipadScreenshotURLs == ["https://is1-ssl.mzstatic.com/screen/ipad1.png"])

        let route = item.resolveAcquisitionRoute()
        #expect(route.isDirectDownload == false)
        #expect(route.isHandoff == true)
        if case .handoffToAppStore(let appStoreURL, let actionLabel, _, _) = route {
            #expect(appStoreURL.absoluteString == "https://apps.apple.com/jp/app/example-reader/id9001")
            #expect(actionLabel == "Open in App Store")
        } else {
            Issue.record("Expected honest Open in App Store handoff route.")
        }

        let searchURL = try #require(recorder.requests.first?.url)
        let searchQuery = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(searchQuery.first(where: { $0.name == "country" })?.value == "jp")
        #expect(searchQuery.first(where: { $0.name == "term" })?.value == "Reader")
        #expect(searchQuery.first(where: { $0.name == "entity" })?.value == "software,iPadSoftware")
        #expect(searchQuery.first(where: { $0.name == "limit" })?.value == "10")

        let lookedUp = try await client.lookup(bundleIdentifier: "com.example.reader", regionCode: "sa")
        #expect(lookedUp?.regionCode == "SA")
        let lookupURL = try #require(recorder.requests.last?.url)
        #expect(lookupURL.path == "/lookup")
        let lookupQuery = URLComponents(url: lookupURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(lookupQuery.first(where: { $0.name == "bundleId" })?.value == "com.example.reader")
        #expect(lookupQuery.first(where: { $0.name == "country" })?.value == "sa")
    }

    @Test("AppStoreCatalogClient strips non-HTTPS and SSRF URLs safely")
    func stripsNonHTTPSCatalogURLs() async throws {
        let payload = """
        {
          "resultCount": 2,
          "results": [
            {
              "kind": "software",
              "trackId": 101,
              "bundleId": "com.example.safe",
              "trackName": "Safe App",
              "artistName": "Dev",
              "version": "1.2",
              "artworkUrl512": "http://insecure.example.com/512.png",
              "artworkUrl100": "https://is1-ssl.mzstatic.com/100.png",
              "screenshotUrls": [
                "http://insecure.example.com/1.png",
                "https://127.0.0.1/ssrf.png",
                "https://is1-ssl.mzstatic.com/shot1.png",
                "https://is1-ssl.mzstatic.com/shot1.png"
              ],
              "ipadScreenshotUrls": [
                "https://localhost/ipad.png",
                "https://is1-ssl.mzstatic.com/ipad1.png"
              ],
              "trackViewUrl": "https://apps.apple.com/us/app/safe/id101"
            },
            {
              "kind": "software",
              "trackId": 102,
              "bundleId": "com.example.badurl",
              "trackName": "Insecure Link App",
              "artistName": "Dev",
              "version": "1.0",
              "artworkUrl512": "http://192.168.1.5/icon.png",
              "trackViewUrl": "http://apps.apple.com/us/app/bad/id102"
            }
          ]
        }
        """

        let transport = MockStoreHTTPTransport { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(payload.utf8), response)
        }
        let client = AppStoreCatalogClient(transport: transport)
        let items = try await client.search(query: "Safe", regionCode: "US")

        #expect(items.count == 2)
        #expect(items[0].artworkURLString == "https://is1-ssl.mzstatic.com/100.png")
        #expect(items[0].screenshotURLs == ["https://is1-ssl.mzstatic.com/shot1.png"])
        #expect(items[0].ipadScreenshotURLs == ["https://is1-ssl.mzstatic.com/ipad1.png"])

        #expect(items[1].artworkURLString == nil)
        #expect(items[1].storeURLString.isEmpty)
        #expect(items[1].storeURL == nil)
        if case .blocked = items[1].resolveAcquisitionRoute() {
            // Expected blocked decision when store URL fails HTTPS validation.
        } else {
            Issue.record("Expected blocked route when trackViewUrl was non-HTTPS.")
        }
    }

    @Test("AltSourceFeedParser parses v1 screenshotURLs and v2 screenshots shapes while stripping invalid URLs")
    func altSourceScreenshotsParsingAndBackwardCompatDecoding() throws {
        let feedJSON = """
        {
          "name": "Community Source",
          "apps": [
            {
              "name": "Legacy App",
              "bundleIdentifier": "com.example.legacy",
              "version": "1.0",
              "downloadURL": "https://cdn.example.com/legacy.ipa",
              "screenshotURLs": [
                "https://cdn.example.com/v1-1.png",
                "http://cdn.example.com/insecure.png",
                "https://127.0.0.1/private.png",
                "https://cdn.example.com/v1-1.png"
              ]
            },
            {
              "name": "Modern Objects App",
              "bundleIdentifier": "com.example.v2objects",
              "version": "2.0",
              "downloadURL": "https://cdn.example.com/v2.ipa",
              "screenshots": [
                { "imageURL": "https://cdn.example.com/obj1.png", "width": 1170, "height": 2532 },
                { "imageURL": "http://insecure.example.com/obj2.png" },
                "https://cdn.example.com/str2.png"
              ]
            },
            {
              "name": "Grouped Device App",
              "bundleIdentifier": "com.example.v2grouped",
              "version": "3.0",
              "downloadURL": "https://cdn.example.com/v3.ipa",
              "screenshots": {
                "ipad": [
                  { "imageURL": "https://cdn.example.com/ipad-1.png" }
                ],
                "iphone": [
                  "https://cdn.example.com/iphone-1.png",
                  "https://cdn.example.com/ipad-1.png"
                ]
              }
            },
            {
              "name": "Malformed Screenshots App",
              "bundleIdentifier": "com.example.malformed",
              "version": "1.1",
              "downloadURL": "https://cdn.example.com/malformed.ipa",
              "screenshots": 42
            }
          ]
        }
        """

        let feed = try AltSourceFeedParser.parse(
            Data(feedJSON.utf8),
            sourceID: "community",
            feedURL: URL(string: "https://cdn.example.com/apps.json")!,
            domain: "cdn.example.com"
        )

        #expect(feed.apps.count == 4)
        #expect(feed.apps[0].screenshotURLs == ["https://cdn.example.com/v1-1.png"])
        #expect(feed.apps[1].screenshotURLs == [
            "https://cdn.example.com/obj1.png",
            "https://cdn.example.com/str2.png",
        ])
        #expect(feed.apps[2].screenshotURLs == [
            "https://cdn.example.com/iphone-1.png",
            "https://cdn.example.com/ipad-1.png",
        ])
        #expect(feed.apps[3].screenshotURLs.isEmpty)

        // Verify older cached SourceAppListing JSON without `screenshotURLs` decodes safely to `[]`.
        let legacyCachedJSON = """
        {
          "sourceID": "s1",
          "sourceDomain": "cdn.example.com",
          "bundleIdentifier": "com.example.cached",
          "name": "Cached App",
          "developerName": "Dev",
          "versions": [],
          "permissions": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(SourceAppListing.self, from: Data(legacyCachedJSON.utf8))
        #expect(decodedLegacy.screenshotURLs.isEmpty)
    }

    @Test("SourceUpdateChecker enforces version/build comparison, skipBuild, pauseThrough, and hidden-app exclusion")
    func updateCheckerHonorsVersionsDecisionsAndHiddenApps() async {
        let decisions = VersionDecisionStore()
        let checker = SourceUpdateChecker()

        let appSameOrigin = makeInstalledApp(
            bundleID: "com.example.notes",
            version: "2.0",
            build: "40",
            sourceID: "trusted-src",
            sourceDomain: "trusted.example.com",
            publisherName: "Trusted Dev"
        )
        let appHidden = makeInstalledApp(
            bundleID: "com.example.secret",
            version: "1.0",
            build: "1",
            sourceID: "trusted-src",
            sourceDomain: "trusted.example.com",
            publisherName: "Trusted Dev",
            isHidden: true
        )

        let feedV21Build45 = AltSourceFeed(
            id: "trusted-src",
            feedURL: URL(string: "https://trusted.example.com/apps.json")!,
            domain: "trusted.example.com",
            name: "Trusted Source",
            apps: [
                SourceAppListing(
                    sourceID: "trusted-src",
                    sourceDomain: "trusted.example.com",
                    bundleIdentifier: "com.example.notes",
                    name: "Notes",
                    developerName: "Trusted Dev",
                    versions: [
                        SourceVersionEntry(
                            version: "2.1",
                            buildVersion: "45",
                            localizedDescription: "New notes sync",
                            downloadURL: URL(string: "https://trusted.example.com/notes-2.1-45.ipa")!,
                            sha256: "abc123",
                            channel: "stable",
                            platform: .iOS
                        ),
                    ]
                ),
                SourceAppListing(
                    sourceID: "trusted-src",
                    sourceDomain: "trusted.example.com",
                    bundleIdentifier: "com.example.secret",
                    name: "Secret",
                    developerName: "Trusted Dev",
                    versions: [
                        SourceVersionEntry(
                            version: "2.0",
                            buildVersion: "10",
                            downloadURL: URL(string: "https://trusted.example.com/secret-2.0.ipa")!,
                            channel: "stable",
                            platform: .iOS
                        ),
                    ]
                ),
            ]
        )

        let initial = await checker.checkForUpdates(
            installedApps: [appSameOrigin, appHidden],
            feeds: [feedV21Build45],
            decisionStore: decisions
        )
        #expect(initial.updateAvailableAppIDs == [appSameOrigin.id])
        #expect(initial.availableUpdates.count == 1)
        #expect(initial.availableUpdates[0].requiresDomainReview == false)
        #expect(initial.availableUpdates[0].originChangeSummary == nil)
        #expect(initial.domainReviewRequired.isEmpty)

        // skipBuild suppresses ONLY build 45; build 46 surfaces immediately.
        await decisions.skipBuild(
            bundleID: "com.example.notes",
            sourceID: "trusted-src",
            channel: "stable",
            buildKey: VersionBuildIdentifier(marketingVersion: "2.1", buildNumber: "45")
        )
        let afterSkip = await checker.checkForUpdates(
            installedApps: [appSameOrigin],
            feeds: [feedV21Build45],
            decisionStore: decisions
        )
        #expect(afterSkip.availableUpdates.isEmpty)
        #expect(afterSkip.suppressedByDecisionAppIDs == [appSameOrigin.id])

        let feedV21Build46 = makeSingleAppFeed(
            sourceID: "trusted-src",
            domain: "trusted.example.com",
            bundleID: "com.example.notes",
            developerName: "Trusted Dev",
            version: "2.1",
            build: "46"
        )
        let afterNewBuild = await checker.checkForUpdates(
            installedApps: [appSameOrigin],
            feeds: [feedV21Build46],
            decisionStore: decisions
        )
        #expect(afterNewBuild.updateAvailableAppIDs == [appSameOrigin.id])
        #expect(afterNewBuild.availableUpdates.first?.availableBuild == "46")

        // pauseThrough 2.2 (90) suppresses 2.2 (90) while allowing 2.3 (91).
        await decisions.pauseThrough(
            bundleID: "com.example.notes",
            sourceID: "trusted-src",
            channel: "stable",
            versionKey: VersionBuildIdentifier(marketingVersion: "2.2", buildNumber: "90")
        )
        let feedV22 = makeSingleAppFeed(
            sourceID: "trusted-src",
            domain: "trusted.example.com",
            bundleID: "com.example.notes",
            developerName: "Trusted Dev",
            version: "2.2",
            build: "90"
        )
        let pausedSummary = await checker.checkForUpdates(
            installedApps: [appSameOrigin],
            feeds: [feedV22],
            decisionStore: decisions
        )
        #expect(pausedSummary.availableUpdates.isEmpty)
        #expect(pausedSummary.suppressedByDecisionAppIDs == [appSameOrigin.id])

        let feedV23 = makeSingleAppFeed(
            sourceID: "trusted-src",
            domain: "trusted.example.com",
            bundleID: "com.example.notes",
            developerName: "Trusted Dev",
            version: "2.3",
            build: "91"
        )
        let resumedSummary = await checker.checkForUpdates(
            installedApps: [appSameOrigin],
            feeds: [feedV23],
            decisionStore: decisions
        )
        #expect(resumedSummary.updateAvailableAppIDs == [appSameOrigin.id])
        #expect(resumedSummary.availableUpdates.first?.availableVersion == "2.3")
    }

    @Test("SourceUpdateChecker flags domain changes and local-import shadowing for explicit review")
    func updateCheckerDetectsDomainChangesAndLocalShadowing() async {
        let checker = SourceUpdateChecker()
        let appFromTrusted = makeInstalledApp(
            bundleID: "com.example.browser",
            version: "1.0",
            build: "10",
            sourceID: "origin-a",
            sourceDomain: "origin-a.example.com",
            publisherName: "Origin A Dev"
        )
        let locallyImported = AppRecord(
            bundleIdentifier: "com.example.localtool",
            displayName: "Local Tool",
            copyKind: .installedOnDevice,
            version: AppVersionDescriptor(marketingVersion: "1.0", buildNumber: "1"),
            origin: AppOriginProvenance(kind: .filesImport, publisherName: "Local Import")
        )

        let mirrorFeed = AltSourceFeed(
            id: "mirror-b",
            feedURL: URL(string: "https://mirror-b.example.org/apps.json")!,
            domain: "mirror-b.example.org",
            name: "Mirror B",
            apps: [
                SourceAppListing(
                    sourceID: "mirror-b",
                    sourceDomain: "mirror-b.example.org",
                    bundleIdentifier: "com.example.browser",
                    name: "Browser",
                    developerName: "Mirror Maintainer",
                    versions: [
                        SourceVersionEntry(
                            version: "1.5",
                            buildVersion: "20",
                            downloadURL: URL(string: "https://mirror-b.example.org/browser-1.5.ipa")!,
                            channel: "stable",
                            platform: .iOS
                        ),
                    ]
                ),
                SourceAppListing(
                    sourceID: "mirror-b",
                    sourceDomain: "mirror-b.example.org",
                    bundleIdentifier: "com.example.localtool",
                    name: "Local Tool",
                    developerName: "Third Party",
                    versions: [
                        SourceVersionEntry(
                            version: "1.2",
                            buildVersion: "5",
                            downloadURL: URL(string: "https://mirror-b.example.org/localtool-1.2.ipa")!,
                            channel: "stable",
                            platform: .iOS
                        ),
                    ]
                ),
            ]
        )

        let summary = await checker.checkForUpdates(
            installedApps: [appFromTrusted, locallyImported],
            feeds: [mirrorFeed]
        )

        #expect(summary.availableUpdates.count == 2)
        #expect(summary.domainReviewRequired.count == 2)
        #expect(summary.sameOriginUpdates.isEmpty)

        let domainChanged = summary.availableUpdates.first { $0.appID == appFromTrusted.id }
        #expect(domainChanged?.requiresDomainReview == true)
        #expect(domainChanged?.originChangeSummary?.oldDomain == "origin-a.example.com")
        #expect(domainChanged?.originChangeSummary?.newDomain == "mirror-b.example.org")

        let shadowedLocal = summary.availableUpdates.first { $0.appID == locallyImported.id }
        #expect(shadowedLocal?.requiresDomainReview == true)
        #expect(shadowedLocal?.originChangeSummary?.oldDomain == "local-file")
        #expect(shadowedLocal?.originChangeSummary?.requiresExplicitUserReview == true)
    }

    private func makeInstalledApp(
        bundleID: String,
        version: String,
        build: String?,
        sourceID: String,
        sourceDomain: String,
        publisherName: String,
        isHidden: Bool = false
    ) -> AppRecord {
        AppRecord(
            bundleIdentifier: bundleID,
            displayName: bundleID,
            copyKind: .installedOnDevice,
            version: AppVersionDescriptor(marketingVersion: version, buildNumber: build, releaseChannel: "stable"),
            origin: AppOriginProvenance(
                kind: .altSource,
                sourceID: sourceID,
                sourceDomain: sourceDomain,
                publisherName: publisherName
            ),
            isHidden: isHidden
        )
    }

    private func makeSingleAppFeed(
        sourceID: String,
        domain: String,
        bundleID: String,
        developerName: String,
        version: String,
        build: String
    ) -> AltSourceFeed {
        AltSourceFeed(
            id: sourceID,
            feedURL: URL(string: "https://\(domain)/apps.json")!,
            domain: domain,
            name: "Feed \(sourceID)",
            apps: [
                SourceAppListing(
                    sourceID: sourceID,
                    sourceDomain: domain,
                    bundleIdentifier: bundleID,
                    name: "App",
                    developerName: developerName,
                    versions: [
                        SourceVersionEntry(
                            version: version,
                            buildVersion: build,
                            downloadURL: URL(string: "https://\(domain)/app-\(version)-\(build).ipa")!,
                            channel: "stable",
                            platform: .iOS
                        ),
                    ]
                ),
            ]
        )
    }
}
