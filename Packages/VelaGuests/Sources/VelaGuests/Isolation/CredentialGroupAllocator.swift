import Foundation
import VelaCore

public struct CredentialGroupAssignment: Sendable, Codable, Hashable {
    /// Strictly in `1...capacity` — legacy slot 0 is permanently excluded.
    public let groupID: Int
    public let containerID: UUID
    public let isHiddenContainer: Bool
    public let isDetachedPendingClearance: Bool
    public let assignedAt: Date

    public init(
        groupID: Int,
        containerID: UUID,
        isHiddenContainer: Bool = false,
        isDetachedPendingClearance: Bool = false,
        assignedAt: Date = Date()
    ) {
        self.groupID = groupID
        self.containerID = containerID
        self.isHiddenContainer = isHiddenContainer
        self.isDetachedPendingClearance = isDetachedPendingClearance
        self.assignedAt = assignedAt
    }
}

public struct CredentialCapacitySnapshot: Sendable, Codable, Hashable {
    public let capacity: Int
    public let occupiedCount: Int
    public let remainingCount: Int
    public let hiddenOccupiedCount: Int
    public let detachedPendingClearanceCount: Int

    public init(
        capacity: Int,
        occupiedCount: Int,
        remainingCount: Int,
        hiddenOccupiedCount: Int,
        detachedPendingClearanceCount: Int
    ) {
        self.capacity = capacity
        self.occupiedCount = occupiedCount
        self.remainingCount = remainingCount
        self.hiddenOccupiedCount = hiddenOccupiedCount
        self.detachedPendingClearanceCount = detachedPendingClearanceCount
    }
}

public enum CredentialAllocationResult: Sendable, Codable, Hashable {
    case allocated(groupID: Int, containerID: UUID)
    case alreadyAssigned(groupID: Int, containerID: UUID)
    case exhausted(
        explanation: String,
        storageStillAvailable: Bool,
        snapshot: CredentialCapacitySnapshot
    )
}

public enum CredentialRestoreValidation: Sendable, Codable, Hashable {
    case accepted(groupID: Int)
    case duplicateConflict(requestedGroupID: Int, existingOwnerContainerID: UUID, reason: String)
    case invalidGroupID(requestedGroupID: Int, validMinimum: Int, validMaximum: Int)
}

public protocol CredentialClearanceVerifier: Sendable {
    /// Returns `true` ONLY after verifying that prior Keychain secrets in `groupID`
    /// have been erased and cannot be read by a subsequent guest.
    func verifyGroupCleared(groupID: Int) async -> Bool
}

public struct KeychainVaultClearanceVerifier: CredentialClearanceVerifier {
    private let vault: KeychainVault
    private let serviceName: String
    private let sentinelAccount: String
    private let appIdentifierPrefix: String?
    private let baseBundleIdentifier: String?

    public init(
        vault: KeychainVault,
        serviceName: String = "app.vela.guest.sentinel",
        sentinelAccount: String = "credential-state",
        appIdentifierPrefix: String? = nil,
        baseBundleIdentifier: String? = nil
    ) {
        self.vault = vault
        self.serviceName = serviceName
        self.sentinelAccount = sentinelAccount
        self.appIdentifierPrefix = appIdentifierPrefix
        self.baseBundleIdentifier = baseBundleIdentifier
    }

    public func verifyGroupCleared(groupID: Int) async -> Bool {
        guard (1...127).contains(groupID) else { return false }
        let scope: KeychainScope = .guestCredentialSlot(groupID)
        let accessGroup = resolvedAccessGroup(for: scope)
        let key = KeychainItemKey(
            service: serviceName,
            account: sentinelAccount,
            accessGroup: accessGroup,
            scope: scope
        )
        do {
            let stillPresent = try await vault.containsSecret(for: key)
            return !stillPresent
        } catch {
            // Fail closed: if verification cannot confirm clearance, never reuse the group.
            return false
        }
    }

    private func resolvedAccessGroup(for scope: KeychainScope) -> String? {
        let effectivePrefix = (appIdentifierPrefix ?? vault.appIdentifierPrefix)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = (baseBundleIdentifier ?? vault.baseBundleIdentifier)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let effectivePrefix, !effectivePrefix.isEmpty,
              let effectiveBase, !effectiveBase.isEmpty else {
            return nil
        }
        return scope.accessGroupIdentifier(teamPrefix: effectivePrefix, baseIdentifier: effectiveBase)
    }
}

/// Manages the finite pool of shared Keychain credential groups (`1...capacity`, default 127,
/// excluding legacy slot 0). Counts BOTH visible and hidden containers without exposing hidden
/// app names, handles simultaneous allocation races atomically, refuses silently reusing any
/// occupied group on exhaustion, retains detached groups until clearance is verified, and
/// rejects duplicate group IDs during backup restore (`LiveContainer-audit.md`, `JITLess.md`).
public actor CredentialGroupAllocator {
    public static let defaultCapacity = 127

    public nonisolated let capacity: Int
    private let clearanceVerifier: any CredentialClearanceVerifier
    private var assignmentsByGroup: [Int: CredentialGroupAssignment] = [:]
    private var groupByContainer: [UUID: Int] = [:]

    public init(
        capacity: Int = defaultCapacity,
        clearanceVerifier: any CredentialClearanceVerifier
    ) {
        self.capacity = max(1, min(Self.defaultCapacity, capacity))
        self.clearanceVerifier = clearanceVerifier
    }

    /// Atomically allocates a unique credential group ID in `1...capacity` for `containerID`.
    /// Because there are zero suspension points inside this actor method, racing two concurrent
    /// requests for the last free group yields strictly one `.allocated` winner and one `.exhausted`.
    public func allocateGroup(
        for containerID: UUID,
        isHiddenContainer: Bool = false,
        now: Date = Date()
    ) -> CredentialAllocationResult {
        if let existingGroup = groupByContainer[containerID] {
            return .alreadyAssigned(groupID: existingGroup, containerID: containerID)
        }

        for candidateGroup in 1...capacity where assignmentsByGroup[candidateGroup] == nil {
            let assignment = CredentialGroupAssignment(
                groupID: candidateGroup,
                containerID: containerID,
                isHiddenContainer: isHiddenContainer,
                isDetachedPendingClearance: false,
                assignedAt: now
            )
            assignmentsByGroup[candidateGroup] = assignment
            groupByContainer[containerID] = candidateGroup
            return .allocated(groupID: candidateGroup, containerID: containerID)
        }

        let snapshot = capacitySnapshot()
        return .exhausted(
            explanation: unauthenticatedCapacityWarning(from: snapshot),
            storageStillAvailable: true,
            snapshot: snapshot
        )
    }

    /// Detaching a container NEVER releases its credential group immediately.
    /// The group remains occupied until credential clearance is explicitly verified.
    @discardableResult
    public func markDetached(containerID: UUID) -> CredentialGroupAssignment? {
        guard let groupID = groupByContainer[containerID],
              let current = assignmentsByGroup[groupID] else {
            return nil
        }
        let updated = CredentialGroupAssignment(
            groupID: current.groupID,
            containerID: current.containerID,
            isHiddenContainer: current.isHiddenContainer,
            isDetachedPendingClearance: true,
            assignedAt: current.assignedAt
        )
        assignmentsByGroup[groupID] = updated
        return updated
    }

    /// Releases a container's credential group ONLY after `clearanceVerifier` positively confirms
    /// prior secrets are no longer readable. Never erases an entire shared group or releases unverified slots.
    public func releaseGroupAfterVerifiedClearance(for containerID: UUID) async -> Bool {
        guard let groupID = groupByContainer[containerID] else {
            return false
        }
        let cleared = await clearanceVerifier.verifyGroupCleared(groupID: groupID)
        guard cleared else {
            return false
        }
        // Re-verify ownership after suspension point to stay race-safe.
        guard groupByContainer[containerID] == groupID,
              assignmentsByGroup[groupID]?.containerID == containerID else {
            return false
        }
        groupByContainer.removeValue(forKey: containerID)
        assignmentsByGroup.removeValue(forKey: groupID)
        return true
    }

    /// Validates and records a restored container's credential group assignment,
    /// rejecting legacy slot 0, out-of-range IDs, and duplicate group collisions.
    public func registerRestoredAssignment(
        groupID: Int,
        for containerID: UUID,
        isHiddenContainer: Bool = false,
        now: Date = Date()
    ) -> CredentialRestoreValidation {
        guard (1...capacity).contains(groupID) else {
            return .invalidGroupID(requestedGroupID: groupID, validMinimum: 1, validMaximum: capacity)
        }

        if let existing = assignmentsByGroup[groupID], existing.containerID != containerID {
            return .duplicateConflict(
                requestedGroupID: groupID,
                existingOwnerContainerID: existing.containerID,
                reason: "Credential group \(groupID) is already assigned to another container and cannot be shared."
            )
        }

        if let priorGroup = groupByContainer[containerID], priorGroup != groupID {
            return .duplicateConflict(
                requestedGroupID: groupID,
                existingOwnerContainerID: containerID,
                reason: "Container already holds credential group \(priorGroup)."
            )
        }

        let assignment = CredentialGroupAssignment(
            groupID: groupID,
            containerID: containerID,
            isHiddenContainer: isHiddenContainer,
            isDetachedPendingClearance: false,
            assignedAt: now
        )
        assignmentsByGroup[groupID] = assignment
        groupByContainer[containerID] = groupID
        return .accepted(groupID: groupID)
    }

    public func assignedGroup(for containerID: UUID) -> Int? {
        groupByContainer[containerID]
    }

    public func assignment(forGroupID groupID: Int) -> CredentialGroupAssignment? {
        assignmentsByGroup[groupID]
    }

    public func capacitySnapshot() -> CredentialCapacitySnapshot {
        let values = Array(assignmentsByGroup.values)
        let occupied = values.count
        let hiddenCount = values.filter(\.isHiddenContainer).count
        let detachedCount = values.filter(\.isDetachedPendingClearance).count
        return CredentialCapacitySnapshot(
            capacity: capacity,
            occupiedCount: occupied,
            remainingCount: max(0, capacity - occupied),
            hiddenOccupiedCount: hiddenCount,
            detachedPendingClearanceCount: detachedCount
        )
    }

    /// Produces a safe capacity warning containing counts only — NEVER exposing hidden app names.
    public func unauthenticatedCapacityWarning() -> String {
        unauthenticatedCapacityWarning(from: capacitySnapshot())
    }

    private func unauthenticatedCapacityWarning(from snapshot: CredentialCapacitySnapshot) -> String {
        "All \(snapshot.capacity) protected sign-in groups are currently occupied (\(snapshot.occupiedCount) of \(snapshot.capacity) in use). App data storage remains available, but a new isolated sign-in group cannot be assigned until an existing container's saved sign-ins are verified cleared."
    }
}
