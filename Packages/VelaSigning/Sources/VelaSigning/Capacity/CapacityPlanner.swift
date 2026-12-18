import Foundation
import VelaCore

/// Atomic device slot reservation and independent App ID quota planner.
/// Counts Vela host explicitly in free-team slots, never charges active slots for extensions,
/// and distinguishes verified external installs from unverified capacity.
public actor CapacityPlanner {
    private static let reservationsPath = "Capacity/slot-reservations.json"

    private let store: AtomicFileStore?
    private var maxSlots: Int
    private var activeOccupants: [ActiveSlotOccupant]
    private var externalAppsState: ExternalAppsState
    private var appIDQuota: AppIDQuotaState
    private var reservationsByJobID: [UUID: SlotReservation] = [:]
    private var lastCheckedAt: Date

    public init(
        maxSlots: Int = 3,
        activeOccupants: [ActiveSlotOccupant] = [],
        externalAppsState: ExternalAppsState = .verified(0),
        appIDQuota: AppIDQuotaState = AppIDQuotaState(usedCount: 0, maxCount: 10),
        store: AtomicFileStore? = nil,
        lastCheckedAt: Date = Date()
    ) {
        self.maxSlots = max(1, maxSlots)
        self.activeOccupants = activeOccupants
        self.externalAppsState = externalAppsState
        self.appIDQuota = appIDQuota
        self.store = store
        self.lastCheckedAt = lastCheckedAt
    }

    public func loadPersistedReservations() async {
        guard let store else { return }
        if let loaded = try? await store.load([SlotReservation].self, from: Self.reservationsPath),
           let items = loaded.value {
            reservationsByJobID = Dictionary(
                items.map { ($0.jobID, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
    }

    public func updateObservedState(
        activeOccupants: [ActiveSlotOccupant],
        externalAppsState: ExternalAppsState,
        appIDQuota: AppIDQuotaState,
        maxSlots: Int? = nil,
        checkedAt: Date = Date()
    ) {
        self.activeOccupants = activeOccupants
        self.externalAppsState = externalAppsState
        self.appIDQuota = appIDQuota
        if let maxSlots {
            self.maxSlots = max(1, maxSlots)
        }
        self.lastCheckedAt = checkedAt
    }

    /// Atomically reserves a device slot for a job. Racing two simultaneous jobs for the last slot
    /// yields exactly one winner. Same-identity updates cost 0 additional slots; changed identity triggers
    /// a fresh slot requirement. Extensions NEVER consume active app slots (only App IDs).
    public func reserveSlot(
        for jobID: UUID,
        appName: String,
        bundleIdentifier: String,
        teamID: String = "",
        signingFingerprint: String? = nil,
        isSameIdentityUpdate: Bool? = nil,
        requiredNewAppIDs: Int = 0,
        now: Date = Date()
    ) async -> SlotReservationResult {
        if let existing = reservationsByJobID[jobID] {
            return .reserved(existing)
        }

        let sameIdentity: Bool
        if let explicit = isSameIdentityUpdate {
            sameIdentity = explicit
        } else {
            sameIdentity = activeOccupants.contains { occupant in
                occupant.bundleIdentifier == bundleIdentifier
                    && occupant.teamID == teamID
                    && (signingFingerprint == nil || occupant.signingFingerprint == signingFingerprint)
            }
        }

        // Independent App ID quota check: freeing a slot never promises a new App ID registration.
        if requiredNewAppIDs > appIDQuota.availableCount {
            return .blockedAppIDs(
                needed: requiredNewAppIDs,
                available: appIDQuota.availableCount,
                nextReleaseDate: appIDQuota.nextExpectedReleaseDate
            )
        }

        let slotCost = sameIdentity ? 0 : 1
        let activeCount = totalKnownActiveCount()
        let reservedSlotCost = reservationsByJobID.values.reduce(0) { $0 + $1.slotCost }

        if activeCount + reservedSlotCost + slotCost > maxSlots {
            let sortedReservations = reservationsByJobID.values.sorted { $0.createdAt < $1.createdAt }
            let holders = activeOccupants.map(\.displayName) + sortedReservations.map(\.appName)
            return .blockedFull(
                activeCount: activeCount,
                reservedCount: reservedSlotCost,
                maxSlots: maxSlots,
                holders: holders,
                firstBlockerJobID: sortedReservations.first?.jobID
            )
        }

        let reservation = SlotReservation(
            jobID: jobID,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            teamID: teamID,
            isSameIdentityUpdate: sameIdentity,
            slotCost: slotCost,
            createdAt: now
        )
        reservationsByJobID[jobID] = reservation
        await persistReservations()
        return .reserved(reservation)
    }

    /// Idempotently releases a reservation. Calling twice releases it exactly once.
    @discardableResult
    public func releaseReservation(for jobID: UUID) async -> Bool {
        guard reservationsByJobID.removeValue(forKey: jobID) != nil else {
            return false
        }
        await persistReservations()
        return true
    }

    /// Reconciles persisted reservations after relaunch, freeing any orphaned reservations.
    public func reconcileAfterRestart(activeJobIDs: Set<UUID>) async -> [UUID] {
        let staleIDs = reservationsByJobID.keys.filter { !activeJobIDs.contains($0) }
        for staleID in staleIDs {
            reservationsByJobID.removeValue(forKey: staleID)
        }
        if !staleIDs.isEmpty {
            await persistReservations()
        }
        return staleIDs.sorted { $0.uuidString < $1.uuidString }
    }

    public func currentSummary() -> CapacitySummarySnapshot {
        let activeCount = totalKnownActiveCount()
        let sortedReservations = reservationsByJobID.values.sorted { $0.createdAt < $1.createdAt }
        let reservedCost = sortedReservations.reduce(0) { $0 + $1.slotCost }
        let remaining = max(0, maxSlots - activeCount - reservedCost)
        let hostCounted = activeOccupants.contains(where: \.isHostApp)

        let statusLine: String
        switch externalAppsState {
        case .unverified:
            statusLine = "\(activeCount) known · capacity unverified"
        case .verified:
            if let firstReserved = sortedReservations.first(where: { $0.slotCost > 0 }) {
                statusLine = "\(activeCount) active · \(reservedCost) reserved by \(firstReserved.appName)"
            } else {
                statusLine = "\(activeCount) of \(maxSlots) active"
            }
        }

        return CapacitySummarySnapshot(
            activeInstalledCount: activeCount,
            hostCounted: hostCounted,
            reservedCount: reservedCost,
            maxSlots: maxSlots,
            remainingKnownSlots: remaining,
            externalAppsState: externalAppsState,
            appIDQuota: appIDQuota,
            activeReservations: sortedReservations,
            lastCheckedAt: lastCheckedAt,
            capacityStatusLine: statusLine
        )
    }

    /// Computes exact App ID registration cost for main app + selected extensions.
    /// Reuses ONLY exact matching existing App IDs (never an unrelated free ID).
    /// Toggling an optional extension updates ID cost and lists lost capabilities without altering slot cost.
    public nonisolated func recomputeAppIDCost(
        mainBundleID: String,
        selectedExtensions: [ExtensionDescriptor],
        existingAppIDs: [RegisteredAppID],
        quota: AppIDQuotaState? = nil
    ) -> AppIDCostEstimate {
        let effectiveQuota = quota ?? AppIDQuotaState(usedCount: 0, maxCount: 10)
        let mainExisting = existingAppIDs.first { !$0.isWildcard && $0.bundleIdentifier == mainBundleID }
        let mainNeedsNew = (mainExisting == nil)

        var newIDs = mainNeedsNew ? 1 : 0
        var extItems: [ExtensionCostItem] = []
        var lostCapabilities: [String] = []

        for ext in selectedExtensions {
            let matchingExisting = existingAppIDs.first {
                !$0.isWildcard && $0.bundleIdentifier == ext.bundleIdentifier
            }
            let requiresNew = ext.isSelected && (matchingExisting == nil)
            if requiresNew {
                newIDs += 1
            }
            if !ext.isSelected {
                lostCapabilities.append("\(ext.displayName): \(ext.lostFunctionalityIfRemoved)")
            }
            extItems.append(ExtensionCostItem(
                bundleIdentifier: ext.bundleIdentifier,
                displayName: ext.displayName,
                isOptional: ext.isOptional,
                isIncluded: ext.isSelected,
                requiresNewAppID: requiresNew,
                existingMapping: matchingExisting?.identifier,
                lostCapabilityIfRemoved: ext.lostFunctionalityIfRemoved
            ))
        }

        return AppIDCostEstimate(
            totalNewIDsNeeded: newIDs,
            mainAppRequiresNewID: mainNeedsNew,
            mainAppExistingMapping: mainExisting?.identifier,
            extensionItems: extItems,
            lostCapabilities: lostCapabilities,
            fitsAvailableQuota: newIDs <= effectiveQuota.availableCount,
            availableQuota: effectiveQuota.availableCount,
            nextReleaseDate: effectiveQuota.nextExpectedReleaseDate
        )
    }

    private func totalKnownActiveCount() -> Int {
        let externalCount: Int
        switch externalAppsState {
        case .verified(let count):
            externalCount = max(0, count)
        case .unverified:
            externalCount = 0
        }
        return activeOccupants.count + externalCount
    }

    private func persistReservations() async {
        guard let store else { return }
        try? await store.save(Array(reservationsByJobID.values), to: Self.reservationsPath)
    }
}
