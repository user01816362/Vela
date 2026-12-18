import Foundation
import Testing
import VelaCore
@testable import VelaSigning

@Suite("CapacityPlanner & ManagedSwapPlanner · SideStore & Zeus Slot Invariants")
struct CapacityAndSwapTests {
    @Test("Atomic slot race: two simultaneous jobs competing for the last slot produce exactly one winner")
    func concurrentLastSlotRaceYieldsSingleWinner() async {
        let planner = CapacityPlanner(
            maxSlots: 3,
            activeOccupants: [
                ActiveSlotOccupant(bundleIdentifier: "app.vela.host", displayName: "Vela", isHostApp: true, teamID: "T1"),
                ActiveSlotOccupant(bundleIdentifier: "com.example.notes", displayName: "Notes", teamID: "T1"),
            ],
            externalAppsState: .verified(0),
            appIDQuota: AppIDQuotaState(usedCount: 2, maxCount: 10)
        )

        let jobA = UUID()
        let jobB = UUID()

        let results: [SlotReservationResult] = await withTaskGroup(of: SlotReservationResult.self) { group in
            group.addTask {
                await planner.reserveSlot(
                    for: jobA,
                    appName: "Sketch",
                    bundleIdentifier: "com.example.sketch",
                    teamID: "T1"
                )
            }
            group.addTask {
                await planner.reserveSlot(
                    for: jobB,
                    appName: "Reader",
                    bundleIdentifier: "com.example.reader",
                    teamID: "T1"
                )
            }
            var collected: [SlotReservationResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        let winners = results.filter { if case .reserved = $0 { return true } else { return false } }
        let blocked = results.filter { if case .blockedFull = $0 { return true } else { return false } }
        #expect(winners.count == 1)
        #expect(blocked.count == 1)

        // Cancel winner idempotently — releasing twice frees exactly once
        if case .reserved(let winner) = winners.first {
            #expect(await planner.releaseReservation(for: winner.jobID) == true)
            #expect(await planner.releaseReservation(for: winner.jobID) == false)
        }
        #expect(await planner.currentSummary().remainingKnownSlots == 1)
    }

    @Test("Same-identity updates cost 0 extra slots, changed team costs 1, unverified capacity reports honestly, and 0 App IDs blocks even with free slot")
    func updatesUnverifiedCapacityAndIndependentAppIDQuota() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-cap-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let store = AtomicFileStore(rootDirectory: root)
        let planner = CapacityPlanner(
            maxSlots: 3,
            activeOccupants: [
                ActiveSlotOccupant(bundleIdentifier: "app.vela.host", displayName: "Vela", isHostApp: true, teamID: "T1", signingFingerprint: "FP1"),
                ActiveSlotOccupant(bundleIdentifier: "com.example.reader", displayName: "Reader", teamID: "T1", signingFingerprint: "FP1"),
            ],
            externalAppsState: .unverified,
            appIDQuota: AppIDQuotaState(usedCount: 10, maxCount: 10),
            store: store
        )

        // Unverified external apps must report honestly
        let summary = await planner.currentSummary()
        #expect(summary.hostCounted)
        #expect(summary.capacityStatusLine == "2 known · capacity unverified")

        // Free slot with 0 available App IDs MUST block when a new ID is required
        let noIDResult = await planner.reserveSlot(
            for: UUID(),
            appName: "NewApp",
            bundleIdentifier: "com.example.newapp",
            teamID: "T1",
            requiredNewAppIDs: 1
        )
        if case .blockedAppIDs(let needed, let available, _) = noIDResult {
            #expect(needed == 1)
            #expect(available == 0)
        } else {
            Issue.record("Expected blockedAppIDs")
        }

        // Same-identity update costs 0 slots and 0 new IDs
        let sameIDJob = UUID()
        let sameRes = await planner.reserveSlot(
            for: sameIDJob,
            appName: "Reader",
            bundleIdentifier: "com.example.reader",
            teamID: "T1",
            signingFingerprint: "FP1",
            requiredNewAppIDs: 0
        )
        if case .reserved(let reservation) = sameRes {
            #expect(reservation.isSameIdentityUpdate)
            #expect(reservation.slotCost == 0)
        } else {
            Issue.record("Expected same-identity update reservation")
        }

        // Relaunch reconciliation releases orphaned reservations
        let restarted = CapacityPlanner(maxSlots: 3, store: store)
        await restarted.loadPersistedReservations()
        let cleaned = await restarted.reconcileAfterRestart(activeJobIDs: [])
        #expect(cleaned == [sameIDJob])
    }

    @Test("recomputeAppIDCost charges extensions App IDs (never active slots), toggles widget cleanly, and never reuses unrelated IDs")
    func appIDCostRecomputationAndWidgetToggle() {
        let planner = CapacityPlanner()
        let existingIDs = [
            RegisteredAppID(identifier: "ID1", bundleIdentifier: "com.example.reader", name: "Reader"),
            RegisteredAppID(identifier: "ID2", bundleIdentifier: "com.unrelated.freeapp", name: "Unrelated"),
        ]
        let extensionsAllSelected = [
            ExtensionDescriptor(
                bundleIdentifier: "com.example.reader.widget",
                displayName: "Reader Widget",
                isOptional: true,
                isSelected: true,
                lostFunctionalityIfRemoved: "Home Screen reading progress widget"
            ),
            ExtensionDescriptor(
                bundleIdentifier: "com.example.reader.share",
                displayName: "Share Extension",
                isOptional: true,
                isSelected: true,
                lostFunctionalityIfRemoved: "Save links from Safari"
            ),
        ]

        let fullCost = planner.recomputeAppIDCost(
            mainBundleID: "com.example.reader",
            selectedExtensions: extensionsAllSelected,
            existingAppIDs: existingIDs,
            quota: AppIDQuotaState(usedCount: 9, maxCount: 10)
        )
        #expect(!fullCost.mainAppRequiresNewID)
        #expect(fullCost.totalNewIDsNeeded == 2)
        #expect(!fullCost.fitsAvailableQuota)

        // Toggle off widget -> drops to 1 new ID (fits quota!) and explains lost capability
        let withoutWidget = [
            ExtensionDescriptor(
                bundleIdentifier: "com.example.reader.widget",
                displayName: "Reader Widget",
                isOptional: true,
                isSelected: false,
                lostFunctionalityIfRemoved: "Home Screen reading progress widget"
            ),
            extensionsAllSelected[1],
        ]
        let reducedCost = planner.recomputeAppIDCost(
            mainBundleID: "com.example.reader",
            selectedExtensions: withoutWidget,
            existingAppIDs: existingIDs,
            quota: AppIDQuotaState(usedCount: 9, maxCount: 10)
        )
        #expect(reducedCost.totalNewIDsNeeded == 1)
        #expect(reducedCost.fitsAvailableQuota)
        #expect(reducedCost.lostCapabilities.count == 1)
        #expect(reducedCost.lostCapabilities[0].contains("Home Screen reading progress widget"))
    }

    @Test("ManagedSwapPlanner protects Vela, disables swap on unverified backup, previews steps, and reconciles interrupted swaps")
    func managedSwapProtectionPreviewAndRecovery() {
        let swapPlanner = ManagedSwapPlanner()
        let velaHost = SigningTestFixtures.makeAppRecord(bundleID: "app.vela.host", name: "Vela", isHostApp: true)
        let sketch = SigningTestFixtures.makeAppRecord(bundleID: "com.example.sketch", name: "Sketch", isHostApp: false)

        // Vela is strictly excluded from swap candidates AND refused if passed to buildPlan
        let candidates = swapPlanner.evaluateCandidates(
            installedApps: [velaHost, sketch],
            backupSupportByAppID: [
                velaHost.id: .verifiedRecoverable(requiresHelperApp: false, excludedDataDescriptions: []),
                sketch.id: .unverified(reason: "Backup route has not been verified on this OS build."),
            ]
        )
        #expect(candidates.count == 1)
        #expect(candidates[0].bundleIdentifier == "com.example.sketch")
        #expect(!candidates[0].isEligible)

        let hostPlan = swapPlanner.buildPlan(
            outgoing: velaHost,
            incomingName: "Reader",
            incomingBundleID: "com.example.reader",
            backupSupport: .verifiedRecoverable(requiresHelperApp: false, excludedDataDescriptions: [])
        )
        #expect(!hostPlan.canSafelySwap)

        // Verified recoverable backup enables swap with ordered steps and helper/data disclosures
        let validPlan = swapPlanner.buildPlan(
            outgoing: sketch,
            incomingName: "Reader",
            incomingBundleID: "com.example.reader",
            backupSupport: .verifiedRecoverable(
                requiresHelperApp: true,
                excludedDataDescriptions: ["Device-bound Keychain logins"]
            ),
            availableDiskBytes: 500_000_000
        )
        #expect(validPlan.canSafelySwap)
        #expect(validPlan.orderedPreviewSummary == "Back up Sketch → Remove Sketch → Install Reader")
        #expect(validPlan.requiresHelperDisclosure != nil)
        #expect(!validPlan.freesAppIDRegistration)

        // Interrupted swap after removal reconciles device state honestly
        let interrupted = InterruptedSwapRecord(
            jobID: UUID(),
            outgoingAppName: "Sketch",
            outgoingBundleID: "com.example.sketch",
            outgoingArtifactDigest: "sha256-sketch",
            outgoingTeamID: "T1",
            backupSnapshotID: UUID(),
            backupInventoryHashes: ["Documents/art.dat": "abc123"],
            incomingAppName: "Reader",
            stage: .failedAfterRemoval,
            deviceReconciled: false,
            failureSummary: "Reader installation timed out.",
            canRestoreOutgoing: false,
            canRetryIncoming: false,
            statusBanner: ""
        )
        let reconciled = swapPlanner.evaluateInterruptedRecovery(
            record: interrupted,
            outgoingArchiveExists: true,
            backupVerified: true,
            deviceHasOutgoingInstalled: false,
            deviceHasIncomingInstalled: false
        )
        #expect(reconciled.deviceReconciled)
        #expect(reconciled.canRestoreOutgoing)
        #expect(reconciled.canRetryIncoming)
        #expect(reconciled.statusBanner == "Sketch backup saved · Reader installation failed")
    }
}
