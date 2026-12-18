import CryptoKit
import Foundation
import Testing
import VelaCore
@testable import VelaStore

@Suite("P2, P3, P4, P8 · Transfer Queue Isolation, Lifecycle, Resume Policy, and Acquisition Routes")
struct TransfersAndAcquisitionTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vela-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("P2: Two simultaneous Reader.ipa downloads from different servers stay isolated; cancelling second leaves first intact to verify, open, and export")
    func simultaneousSameFilenameDownloadsNeverCollide() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = TransferQueueEngine(rootDirectory: root)
        let bytesFromServer1 = Data("FIRST-SERVER-READER-IPA-PAYLOAD-v1".utf8)
        let bytesFromServer2 = Data("SECOND-SERVER-DIFFERENT-READER-BYTES-v2".utf8)
        let sha1 = SHA256.hash(data: bytesFromServer1).map { String(format: "%02x", $0) }.joined()

        let url1 = try #require(URL(string: "https://server1.example.org/files/Reader.ipa"))
        let url2 = try #require(URL(string: "https://server2.example.net/dl/Reader.ipa"))

        let t1 = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .signAndExport,
            sourceURL: url1,
            suggestedFilename: "Reader.ipa",
            expectedTotalBytes: Int64(bytesFromServer1.count),
            expectedSHA256: sha1,
            accountID: "acct-alpha",
            sourceID: "src-one"
        )
        let t2 = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .signAndExport,
            sourceURL: url2,
            suggestedFilename: "Reader.ipa",
            expectedTotalBytes: Int64(bytesFromServer2.count),
            accountID: "acct-beta",
            sourceID: "src-two"
        )

        #expect(t1.stagingDirectoryRelativePath != t2.stagingDirectoryRelativePath)
        _ = try await engine.writeStagedBytes(bytesFromServer1, for: t1.id)
        _ = try await engine.writeStagedBytes(bytesFromServer2, for: t2.id)

        // Cancel second transfer while first is still staged.
        let cancelOutcome = try await engine.cancelTransfer(t2.id)
        guard case .cancelled(let cancelledID, _) = cancelOutcome else {
            Issue.record("Expected second transfer to cancel cleanly.")
            return
        }
        #expect(cancelledID == t2.id)

        // First transfer still verifies, commits, opens, and exports with exact original bytes!
        let committed = try #require(try await engine.commitStagedTransfer(t1.id))
        #expect(committed.sha256Digest == sha1)
        #expect(committed.digestStatus.statusLabel == "Matches trusted feed digest")
        #expect(committed.provenance.accountID == "acct-alpha")
        #expect(committed.provenance.sourceDomain == "server1.example.org")

        let readBack = try await engine.readCommittedArtifactData(id: committed.id)
        #expect(readBack == bytesFromServer1)

        let exportURL = root.appendingPathComponent("Exports/Reader-exported.ipa")
        let exported = try await engine.exportCommittedArtifact(id: committed.id, to: exportURL)
        #expect(try Data(contentsOf: exported) == bytesFromServer1)

        // Identical bytes downloaded under another account/source preserve distinct provenance.
        let t3 = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .signAndExport,
            sourceURL: url2,
            suggestedFilename: "Reader.ipa",
            expectedSHA256: sha1,
            accountID: "acct-gamma",
            sourceID: "src-mirror"
        )
        _ = try await engine.writeStagedBytes(bytesFromServer1, for: t3.id)
        let committed3 = try #require(try await engine.commitStagedTransfer(t3.id))
        #expect(committed3.sha256Digest == committed.sha256Digest)
        #expect(committed3.id != committed.id)
        #expect(committed3.provenance.accountID == "acct-gamma")
        #expect(committed3.provenance.sourceID == "src-mirror")
    }

    @Test("P2: Explicit Resume vs 'Restart download · 86 MB' and 'Restart · size unknown' with cellular recheck")
    func resumeVsRestartLabelsAndCellularPolicy() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = TransferQueueEngine(rootDirectory: root)
        let url = try #require(URL(string: "https://cdn.example.org/Reader.ipa"))

        let knownSize = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .installOnDevice,
            sourceURL: url,
            suggestedFilename: "Reader.ipa",
            expectedTotalBytes: 86_000_000
        )
        _ = try await engine.pauseTransfer(knownSize.id, serverResumeDataAvailable: true, resumableByteOffset: 24_000_000)
        let resumeAction = try #require(await engine.resolveResumeAction(for: knownSize.id, mobileDataPolicy: .allowCellular, networkPath: .cellular))
        #expect(resumeAction.buttonTitle == "Resume")

        // Without server resume data -> explicit Restart download · 86 MB + cellular recheck
        _ = try await engine.pauseTransfer(knownSize.id, serverResumeDataAvailable: false, resumableByteOffset: 0)
        let restartKnown = try #require(await engine.resolveResumeAction(for: knownSize.id, mobileDataPolicy: .askOverCellular, networkPath: .cellular))
        #expect(restartKnown.buttonTitle == "Restart download · 86 MB")
        guard case .restart(let bytes, let needsRecheck) = restartKnown else {
            Issue.record("Expected restart action when resume data is absent.")
            return
        }
        #expect(bytes == 86_000_000)
        #expect(needsRecheck)

        // Unknown size without resume data -> Restart · size unknown
        let unknownSize = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .installOnDevice,
            sourceURL: url,
            suggestedFilename: "Reader.ipa",
            expectedTotalBytes: nil
        )
        _ = try await engine.pauseTransfer(unknownSize.id, serverResumeDataAvailable: false, resumableByteOffset: 0)
        let restartUnknown = try #require(await engine.resolveResumeAction(for: unknownSize.id, mobileDataPolicy: .allowCellular, networkPath: .wifi))
        #expect(restartUnknown.buttonTitle == "Restart · size unknown")

        // Wi-Fi-only policy blocks restart over cellular
        let wifiBlocked = try #require(await engine.resolveResumeAction(for: unknownSize.id, mobileDataPolicy: .wifiOnly, networkPath: .cellular))
        guard case .blockedByMobileDataPolicy = wifiBlocked else {
            Issue.record("Expected Wi-Fi-only policy to block cellular download.")
            return
        }
    }

    @Test("P3 & P8: Hide leaves job running, checkingInstallation disables cancel, late completion ignored, missing temp file cleans cleanly")
    func hideVsCancelCheckingInstallationAndDisposableCleanup() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = TransferQueueEngine(rootDirectory: root)
        let url = try #require(URL(string: "https://cdn.example.org/App.ipa"))

        let job1 = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.app1",
            appName: "App One",
            outcome: .installOnDevice,
            sourceURL: url,
            suggestedFilename: "AppOne.ipa"
        )
        _ = try await engine.writeStagedBytes(Data("payload".utf8), for: job1.id)

        // Hide leaves job running in downloading state.
        let hidden = try #require(try await engine.hideActivityRow(for: job1.id))
        #expect(hidden.isHiddenFromActivityTray)
        #expect(hidden.job.stage == .downloading)
        #expect(await engine.visibleActivityTransfers().isEmpty)

        // Once checkingInstallation starts, isCancellable becomes false and cancel is refused.
        let checking = try #require(try await engine.transitionStage(for: job1.id, to: .checkingInstallation))
        #expect(!checking.job.isCancellable)
        let refusedCancel = try await engine.cancelTransfer(job1.id)
        guard case .notCancellable(_, let stage, _) = refusedCancel else {
            Issue.record("Expected cancellation to be refused during checkingInstallation.")
            return
        }
        #expect(stage == .checkingInstallation)

        // Late completion after cancellation is cleanly ignored.
        let job2 = try await engine.enqueueTransfer(
            bundleIdentifier: "com.example.app2",
            appName: "App Two",
            outcome: .signAndExport,
            sourceURL: url,
            suggestedFilename: "AppTwo.ipa"
        )
        _ = try await engine.writeStagedBytes(Data("late".utf8), for: job2.id)
        _ = try await engine.cancelTransfer(job2.id)
        let lateCommit = try await engine.commitStagedTransfer(job2.id)
        #expect(lateCommit == nil)
        #expect(await engine.transfer(id: job2.id)?.job.stage == .cancelled)

        // P8: Missing disposable temp file is treated cleanly as alreadyMissing.
        let disappearedURL = root.appendingPathComponent("Exports/already-gone.tmp")
        let cleanup = await engine.cleanupDisposableFile(at: disappearedURL, preservedPreviousGoodBackup: true)
        #expect(cleanup.outcome == .alreadyMissing)
        #expect(cleanup.preservedPreviousGoodFile)
    }

    @Test("AcquisitionRouteResolver separates direct HTTPS downloads from App Store / TestFlight handoffs and P4 incomplete version dates")
    func acquisitionRoutesAndIncompleteVersionHistory() throws {
        let altURL = try #require(URL(string: "https://alt.example.org/Reader-2.4.ipa"))
        let directDecision = AcquisitionRouteResolver.resolve(
            AcquisitionCandidate(
                bundleIdentifier: "com.example.reader",
                displayName: "Reader",
                version: AppVersionDescriptor(marketingVersion: "2.4", buildNumber: "83"),
                sourceKind: .altSourceHTTPS(downloadURL: altURL, expectedSHA256: "abc", sourceDomain: "alt.example.org")
            )
        )
        #expect(directDecision.isDirectDownload)
        #expect(!directDecision.isHandoff)

        let appStoreURL = try #require(URL(string: "https://apps.apple.com/app/id123456789"))
        let storeDecision = AcquisitionRouteResolver.resolve(
            AcquisitionCandidate(
                bundleIdentifier: "com.example.paid",
                displayName: "Paid App",
                version: AppVersionDescriptor(marketingVersion: "5.0"),
                sourceKind: .appleAppStoreCatalog(appStoreURL: appStoreURL, isFairPlayEncrypted: true, ownershipVerified: false)
            )
        )
        #expect(!storeDecision.isDirectDownload)
        #expect(storeDecision.isHandoff)
        guard case .handoffToAppStore(_, let label, let evidence, _) = storeDecision else {
            Issue.record("Expected honest handoffToAppStore for FairPlay App Store binary.")
            return
        }
        #expect(label == "Open in App Store")
        #expect(evidence == .blocked)

        // P4: Incomplete version history + local midnight boundary bucketing
        let tz = try #require(TimeZone(secondsFromGMT: 3 * 3600)) // UTC+3 (Riyadh)
        let beforeMidnightUTC = Date(timeIntervalSince1970: 1_765_400_340) // 20:59:00 UTC -> 23:59:00 UTC+3
        let afterMidnightUTC = beforeMidnightUTC.addingTimeInterval(120)     // 21:01:00 UTC -> 00:01:00 next day UTC+3

        var entries: [VersionHistoryEntry] = [
            VersionHistoryEntry(marketingVersion: "2.8", buildNumber: "80", releaseDate: afterMidnightUTC),
            VersionHistoryEntry(marketingVersion: "2.7", buildNumber: "70", releaseDate: beforeMidnightUTC),
        ]
        for idx in 1...6 {
            entries.append(VersionHistoryEntry(marketingVersion: "2.\(idx)", buildNumber: "\(idx)0", releaseDate: nil))
        }

        let history = AcquisitionRouteResolver.buildVersionHistory(from: entries, timeZone: tz)
        #expect(history.isIncomplete)
        #expect(history.missingDateCount == 6)
        #expect(history.statusSummary == "Showing 8 versions · Retry missing dates")

        let buckets = history.groupedByLocalDay(timeZone: tz)
        #expect(buckets.count == 3) // two distinct local calendar days across midnight + "unknown"
        #expect(buckets.last?.dayKey == "unknown")
        #expect(buckets.last?.entries.count == 6)
    }

    @Test("P4 & P5: Journal restores after relaunch, cross-session stale task callbacks are ignored, and digest mismatch blocks commit")
    func journalRecoverySessionGuardAndDigestMismatchBlock() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionOneID = UUID()
        let sessionTwoID = UUID()
        let url = try #require(URL(string: "https://cdn.example.org/Reader.ipa"))

        let engine1 = TransferQueueEngine(rootDirectory: root, sessionID: sessionOneID)
        let t1 = try await engine1.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .signAndExport,
            sourceURL: url,
            suggestedFilename: "Reader.ipa",
            expectedSHA256: "0000000000000000000000000000000000000000000000000000000000000000"
        )
        _ = try await engine1.writeStagedBytes(Data("tampered-bytes".utf8), for: t1.id, sessionID: sessionOneID)

        // Digest mismatch blocks commit and transitions job to failed
        await #expect(throws: VelaError.self) {
            _ = try await engine1.commitStagedTransfer(t1.id, sessionID: sessionOneID)
        }
        #expect(await engine1.transfer(id: t1.id)?.job.stage == .failed)

        // Relaunch with a new sessionID: journal restores persisted records, and stale sessionOne callbacks are ignored
        let engine2 = TransferQueueEngine(rootDirectory: root, sessionID: sessionTwoID)
        let restored = try #require(try await engine2.restoreJournal())
        #expect(restored.transfers.contains { $0.id == t1.id })

        let t2 = try await engine2.enqueueTransfer(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .signAndExport,
            sourceURL: url,
            suggestedFilename: "Reader.ipa"
        )
        #expect(t2.sessionTaskID == t1.sessionTaskID) // same local task ID in a new session
        let staleWrite = try await engine2.writeStagedBytes(Data("stale".utf8), for: t2.id, sessionID: sessionOneID)
        #expect(staleWrite == nil)
    }
}
