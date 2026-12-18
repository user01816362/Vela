import Foundation

/// Pure-Swift state machine implementing the Zeus-audit mid-gesture completion lock.
///
/// Guarantees that a finger pressing **Cancel** or **Stop** can never accidentally
/// activate a newly substituted **Open** or **Run** action when a job transitions
/// mid-press or within the post-completion human reaction window.
public struct GestureLockPolicy<ActionID: Hashable & Sendable>: Sendable, Equatable {
    /// Default guard window held after an action identity changes (650 ms).
    public static var defaultCompletionLockDuration: TimeInterval { 0.65 }

    /// Maximum interval between touch-up (`endPress`) and SwiftUI `Button` action
    /// dispatch during which the action is correlated to that physical press.
    private static var releaseCorrelationWindow: TimeInterval { 0.25 }

    /// Guard window duration held after `actionID` changes.
    public let completionLockDuration: TimeInterval

    /// Whether a finger press is currently active on the control.
    public private(set) var isPressed: Bool = false

    /// The action identity present at the moment the active press began.
    public private(set) var activePressActionID: ActionID?

    /// Monotonic timestamp until which activation is suppressed after a state change.
    public private(set) var lockedUntil: TimeInterval?

    private var pressInvalidatedByTransition: Bool = false
    private var pressStartedWhileLocked: Bool = false
    private var lastReleasedActionID: ActionID?
    private var lastReleaseWasInvalidated: Bool = false
    private var lastReleaseStartedWhileLocked: Bool = false
    private var lastReleaseTimestamp: TimeInterval?

    public init(completionLockDuration: TimeInterval = 0.65) {
        self.completionLockDuration = max(completionLockDuration, 0.0)
    }

    /// Returns `true` while the post-transition guard window is active.
    public func isLocked(at now: TimeInterval) -> Bool {
        guard let lockedUntil else { return false }
        return now < lockedUntil
    }

    /// Remaining seconds in the post-transition guard window, or `0` when unlocked.
    public func remainingLockDuration(at now: TimeInterval) -> TimeInterval {
        guard let lockedUntil else { return 0.0 }
        return max(lockedUntil - now, 0.0)
    }

    /// Records touch-down for `actionID` at monotonic timestamp `now`.
    public mutating func beginPress(actionID: ActionID, at now: TimeInterval) {
        isPressed = true
        activePressActionID = actionID
        pressInvalidatedByTransition = false
        pressStartedWhileLocked = isLocked(at: now)
        lastReleaseTimestamp = nil
    }

    /// Records a transition from `oldActionID` to `newActionID`.
    ///
    /// Transitions where `oldActionID == newActionID` are ignored so metadata updates
    /// (such as changing an expiry subtitle) never disrupt an active tap.
    public mutating func actionDidChange(
        from oldActionID: ActionID,
        to newActionID: ActionID,
        at now: TimeInterval,
        overrideLockDuration: TimeInterval? = nil
    ) {
        guard oldActionID != newActionID else { return }

        let duration = max(overrideLockDuration ?? completionLockDuration, 0.0)
        if duration > 0 {
            let candidateDeadline = now + duration
            if let existing = lockedUntil {
                lockedUntil = max(existing, candidateDeadline)
            } else {
                lockedUntil = candidateDeadline
            }
        }

        if isPressed || (activePressActionID != nil && activePressActionID != newActionID) {
            pressInvalidatedByTransition = true
        }
    }

    /// Records touch-up at monotonic timestamp `now`, retaining release provenance
    /// so SwiftUI's subsequent `Button` action callback can validate the gesture.
    public mutating func endPress(at now: TimeInterval) {
        lastReleasedActionID = activePressActionID
        lastReleaseWasInvalidated = pressInvalidatedByTransition
        lastReleaseStartedWhileLocked = pressStartedWhileLocked
        lastReleaseTimestamp = now

        isPressed = false
        activePressActionID = nil
        pressInvalidatedByTransition = false
        pressStartedWhileLocked = false
    }

    /// Clears an active press when the system cancels the gesture (for example,
    /// finger dragged outside the control or scroll view took over).
    public mutating func cancelPress() {
        isPressed = false
        activePressActionID = nil
        pressInvalidatedByTransition = false
        pressStartedWhileLocked = false
        lastReleasedActionID = nil
        lastReleaseWasInvalidated = false
        lastReleaseStartedWhileLocked = false
        lastReleaseTimestamp = nil
    }

    /// Evaluates whether invoking `currentActionID` at monotonic timestamp `now`
    /// is safe to commit.
    ///
    /// Returns `false` if:
    /// - The post-transition guard window is still active.
    /// - The press began on a different action identity or was invalidated mid-press.
    /// - The press began during the guard window (even if held until after expiry).
    public mutating func shouldCommitAction(
        currentActionID: ActionID,
        at now: TimeInterval
    ) -> Bool {
        if isLocked(at: now) {
            consumePendingRelease()
            return false
        }

        if isPressed {
            if pressInvalidatedByTransition || pressStartedWhileLocked {
                return false
            }
            if let activePressActionID, activePressActionID != currentActionID {
                return false
            }
            return true
        }

        if let releaseTime = lastReleaseTimestamp,
           now >= releaseTime,
           (now - releaseTime) <= Self.releaseCorrelationWindow
        {
            let releasedID = lastReleasedActionID
            let wasInvalidated = lastReleaseWasInvalidated
            let startedLocked = lastReleaseStartedWhileLocked
            consumePendingRelease()

            if wasInvalidated || startedLocked {
                return false
            }
            if let releasedID, releasedID != currentActionID {
                return false
            }
            return true
        }

        consumePendingRelease()
        return true
    }

    /// Clears `lockedUntil` once monotonic time has passed the deadline.
    public mutating func clearExpiredLock(at now: TimeInterval) {
        if let lockedUntil, now >= lockedUntil {
            self.lockedUntil = nil
        }
    }

    private mutating func consumePendingRelease() {
        lastReleasedActionID = nil
        lastReleaseWasInvalidated = false
        lastReleaseStartedWhileLocked = false
        lastReleaseTimestamp = nil
    }
}
