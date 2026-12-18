import Foundation
import Testing
import VelaCore
@testable import VelaGuests

private actor MockClearanceVerifier: CredentialClearanceVerifier {
    private var clearedGroups: Set<Int>

    init(clearedGroups: Set<Int> = []) {
        self.clearedGroups = clearedGroups
    }

    func setCleared(_ cleared: Bool, for groupID: Int) {
        if cleared {
            clearedGroups.insert(groupID)
        } else {
            clearedGroups.remove(groupID)
        }
    }

    func verifyGroupCleared(groupID: Int) async -> Bool {
        clearedGroups.contains(groupID)
    }
}

@Suite("LiveContainer & JITLess · Named Containers, Immutable UUID Routing, and Finite Credential Pool")
struct ContainerAndCredentialIsolationTests {
    @Test("Default container uses human name 'Personal', immutable UUID routing survives rename, revoked external folder never falls back to Personal")
    func humanDefaultNamingImmutableRoutingAndRevokedExternalFolder() async throws {
        let appID = UUID()
        let checker = DefaultExternalFolderAccessibilityChecker(accessibleBookmarkHashes: ["bm-work-valid"])
        let store = GuestContainerStore(accessibilityChecker: checker)

        let personal = await store.ensureDefaultContainer(for: appID)
        #expect(personal.name == "Personal")
        #expect(personal.name != personal.id.uuidString)
        #expect(personal.isDefault)

        let work = try await store.createContainer(
            for: appID,
            name: "Work",
            storageLocation: .externalLinkedFolder(bookmarkHash: "bm-work-valid", displayProvider: "iCloud Drive")
        )
        let renamedWork = try await store.renameContainer(id: work.id, to: "Studio Work")
        #expect(renamedWork.id == work.id)

        // Valid shortcut resolves by immutable UUID even after rename
        let resolvedValid = await store.resolveForLaunch(containerID: work.id)
        guard case .ready(let found) = resolvedValid else {
            Issue.record("Expected renamed container to resolve by immutable UUID.")
            return
        }
        #expect(found.name == "Studio Work")

        // Revoke external folder bookmark: must offer Reconnect / Choose Another and NEVER substitute Personal
        await store.setAccessibilityChecker(DefaultExternalFolderAccessibilityChecker(accessibleBookmarkHashes: []))
        let revokedResult = await store.resolveForLaunch(containerID: work.id)
        guard case .missingLocation(let missingID, let missingName, let provider, let canReconnect, let canChooseAnother) = revokedResult else {
            Issue.record("Revoked external folder must return missingLocation without silent fallback.")
            return
        }
        #expect(missingID == work.id)
        #expect(missingName == "Studio Work")
        #expect(provider == "iCloud Drive")
        #expect(canReconnect)
        #expect(canChooseAnother)

        // Deleted / unknown shortcut UUID opens NO guest
        let deletedShortcut = await store.resolveForLaunch(containerID: UUID())
        guard case .deletedOrUnknown = deletedShortcut else {
            Issue.record("Deleted shortcut UUID must resolve as deletedOrUnknown.")
            return
        }
    }

    @Test("Changing default preserves active selection; previewing detach shows replacement; active session blocks all data mutations")
    func dataActionsDefaultSelectionPreservationAndSessionLock() async throws {
        let appID = UUID()
        let store = GuestContainerStore()

        let personal = await store.ensureDefaultContainer(for: appID)
        let work = try await store.createContainer(
            for: appID,
            name: "Work",
            storageLocation: .externalLinkedFolder(bookmarkHash: "bm-1", displayProvider: "Files")
        )

        // Select Work as active for this launch, then change default to Personal -> Work stays active selection
        _ = try await store.setActiveSelection(containerID: work.id, for: appID)
        _ = try await store.setDefaultContainer(id: personal.id)
        #expect(await store.activeSelection(for: appID)?.id == work.id)
        #expect(await store.defaultContainer(for: appID)?.id == personal.id)

        // External folder defaults to Detach; local container defaults to Delete Container
        #expect(await store.recommendedRemovalAction(for: work.id) == .detach)
        #expect(await store.recommendedRemovalAction(for: personal.id) == .deleteContainer)

        // Preview detaching default previews Work as replacement default
        let detachPreview = try await store.previewAction(.detach, on: personal.id)
        #expect(detachPreview.replacementDefaultContainerID == work.id)
        #expect(detachPreview.replacementDefaultContainerName == "Work")
        #expect(!detachPreview.releasesCredentialGroupImmediately)

        // Lock active session -> all four data actions are blocked
        await store.setSessionLock(true, for: work.id)
        for action in GuestDataAction.allCases {
            let preview = try await store.previewAction(action, on: work.id)
            #expect(preview.blockedByActiveSession)
            await #expect(throws: VelaError.self) {
                _ = try await store.executeAction(action, on: work.id)
            }
        }

        // Unlock -> Reset App Data preserves container & sign-ins; Clear Saved Sign-ins preserves documents; Detach removes external record without deleting files
        await store.setSessionLock(false, for: work.id)
        let resetOutcome = try await store.executeAction(.resetAppData, on: work.id)
        #expect(resetOutcome.clearedDocuments)
        #expect(!resetOutcome.clearedSavedSignIns)
        #expect(await store.container(id: work.id) != nil)

        let clearSignInsOutcome = try await store.executeAction(.clearSavedSignIns, on: work.id)
        #expect(!clearSignInsOutcome.clearedDocuments)
        #expect(clearSignInsOutcome.clearedSavedSignIns)

        let detachOutcome = try await store.executeAction(.detach, on: work.id)
        #expect(detachOutcome.preservedExternalFolder)
        #expect(await store.container(id: work.id) == nil)
    }

    @Test("JITLess: Finite credential pool counts hidden + visible, refuses exhaustion without silent reuse, never exposes hidden names, and atomically handles races")
    func finiteCredentialPoolExhaustionAtomicRaceDetachAndRestore() async {
        let verifier = MockClearanceVerifier()
        let allocator = CredentialGroupAllocator(capacity: 2, clearanceVerifier: verifier)

        let hiddenContainerID = UUID()
        let activeContainerID = UUID()
        let thirdContainerID = UUID()

        // 1. Assign slot 1 to hidden container (never slot 0)
        let first = await allocator.allocateGroup(for: hiddenContainerID, isHiddenContainer: true)
        guard case .allocated(let firstGroup, _) = first else {
            Issue.record("Expected hidden container to receive group 1.")
            return
        }
        #expect(firstGroup == 1)

        // 2. Race two simultaneous allocations for the single remaining group (slot 2) -> strictly ONE winner!
        let racerA = activeContainerID
        let racerB = thirdContainerID
        let raceResults: [CredentialAllocationResult] = await withTaskGroup(of: CredentialAllocationResult.self) { group in
            group.addTask {
                await allocator.allocateGroup(for: racerA, isHiddenContainer: false)
            }
            group.addTask {
                await allocator.allocateGroup(for: racerB, isHiddenContainer: false)
            }
            var collected: [CredentialAllocationResult] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        let winners = raceResults.compactMap { result -> (Int, UUID)? in
            if case .allocated(let groupID, let containerID) = result { return (groupID, containerID) }
            return nil
        }
        let exhausted = raceResults.compactMap { result -> (String, Bool, CredentialCapacitySnapshot)? in
            if case .exhausted(let explanation, let storageAvailable, let snapshot) = result {
                return (explanation, storageAvailable, snapshot)
            }
            return nil
        }

        #expect(winners.count == 1)
        #expect(winners[0].0 == 2)
        #expect(exhausted.count == 1)
        #expect(exhausted[0].1 == true) // storage remains available even when sign-in pool is full
        #expect(exhausted[0].2.occupiedCount == 2)
        #expect(exhausted[0].2.hiddenOccupiedCount == 1)
        #expect(!exhausted[0].0.contains("Secret"))

        // 3. Detach does NOT prematurely release the group until clearance is positively verified
        let winningContainer = winners[0].1
        let losingContainer = (winningContainer == racerA) ? racerB : racerA
        _ = await allocator.markDetached(containerID: winningContainer)

        let stillExhaustedAfterDetach = await allocator.allocateGroup(for: losingContainer)
        guard case .exhausted = stillExhaustedAfterDetach else {
            Issue.record("Detaching a container must NOT prematurely release its credential group.")
            return
        }

        // Unverified clearance still blocks release
        let releasedWithoutVerification = await allocator.releaseGroupAfterVerifiedClearance(for: winningContainer)
        #expect(!releasedWithoutVerification)

        // Positive clearance verification permits safe reuse
        await verifier.setCleared(true, for: 2)
        let releasedAfterVerification = await allocator.releaseGroupAfterVerifiedClearance(for: winningContainer)
        #expect(releasedAfterVerification)

        let reallocated = await allocator.allocateGroup(for: losingContainer)
        guard case .allocated(let newGroup, _) = reallocated else {
            Issue.record("Expected group 2 to become available only after verified clearance.")
            return
        }
        #expect(newGroup == 2)

        // 4. Restored duplicate group ID and legacy slot 0 are explicitly rejected
        let slotZeroRestore = await allocator.registerRestoredAssignment(groupID: 0, for: UUID())
        guard case .invalidGroupID(0, 1, 2) = slotZeroRestore else {
            Issue.record("Legacy slot 0 must be rejected on restore.")
            return
        }

        let duplicateRestore = await allocator.registerRestoredAssignment(groupID: 1, for: UUID())
        guard case .duplicateConflict(1, let owner, _) = duplicateRestore else {
            Issue.record("Duplicate restored credential group ID must be rejected.")
            return
        }
        #expect(owner == hiddenContainerID)
    }

    @Test("KeychainVaultClearanceVerifier queries explicit shared slot access group, and GuestContainerStore persists and reconnects external folders")
    func clearanceVerifierExplicitGroupAndContainerPersistenceReconnect() async throws {
        let storage = InMemoryKeychainStorage()
        let vault = KeychainVault(
            storage: storage,
            processRole: .hostApp,
            appIdentifierPrefix: "TEAM123.",
            baseBundleIdentifier: "app.vela.ios"
        )
        let sentinelKey = KeychainItemKey(
            service: "app.vela.guest.sentinel",
            account: "credential-state",
            accessGroup: "TEAM123.app.vela.ios.shared.4",
            scope: .guestCredentialSlot(4)
        )
        try await vault.storeSecret(Data("occupied".utf8), for: sentinelKey)

        let verifier = KeychainVaultClearanceVerifier(vault: vault)
        #expect(await verifier.verifyGroupCleared(groupID: 4) == false)
        try await vault.deleteSecret(for: sentinelKey)
        #expect(await verifier.verifyGroupCleared(groupID: 4) == true)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-containers-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fileStore = AtomicFileStore(rootDirectory: root)
        let store = GuestContainerStore(
            accessibilityChecker: DefaultExternalFolderAccessibilityChecker(accessibleBookmarkHashes: ["bm-new"]),
            fileStore: fileStore
        )
        let appID = UUID()
        _ = await store.ensureDefaultContainer(for: appID)
        let work = try await store.createContainer(
            for: appID,
            name: "Work",
            storageLocation: .externalLinkedFolder(bookmarkHash: "bm-revoked", displayProvider: "iCloud Drive")
        )
        _ = try await store.setActiveSelection(containerID: work.id, for: appID)
        let reconnected = try await store.reconnectExternalFolder(
            containerID: work.id,
            storageLocation: .externalLinkedFolder(bookmarkHash: "bm-new", displayProvider: "iCloud Drive")
        )
        #expect(reconnected.storageLocation == .externalLinkedFolder(bookmarkHash: "bm-new", displayProvider: "iCloud Drive"))

        let reloaded = GuestContainerStore(
            accessibilityChecker: DefaultExternalFolderAccessibilityChecker(accessibleBookmarkHashes: ["bm-new"]),
            fileStore: fileStore
        )
        await reloaded.loadPersisted()
        #expect(await reloaded.activeSelection(for: appID)?.id == work.id)
        if case .ready(let found) = await reloaded.resolveForLaunch(containerID: work.id) {
            #expect(found.storageLocation == .externalLinkedFolder(bookmarkHash: "bm-new", displayProvider: "iCloud Drive"))
        } else {
            Issue.record("Expected reconnected external folder to resolve as ready after reload.")
        }
    }
}
