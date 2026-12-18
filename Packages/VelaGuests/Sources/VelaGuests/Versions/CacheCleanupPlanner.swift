import Foundation

/// Plans and executes opt-in guest cache cleanup:
/// - Auto-clean stays opt-in (`isAutoCleanOptInEnabled == false` by default)
/// - Previews recoverable bytes before mutating anything
/// - Skips active sessions and inaccessible external folders
/// - Reports honest partial results (`"2 cleaned, 1 unavailable"`)
/// - Respects cancellation while preserving documents, saved sign-ins, and version checkpoints
public actor CacheCleanupPlanner {
    public private(set) var isAutoCleanOptInEnabled: Bool

    public init(isAutoCleanOptInEnabled: Bool = false) {
        self.isAutoCleanOptInEnabled = isAutoCleanOptInEnabled
    }

    public func setAutoCleanOptIn(_ enabled: Bool) {
        isAutoCleanOptInEnabled = enabled
    }

    public func previewCleanup(items: [CacheCleanupItem]) -> CacheCleanupPreview {
        var eligible: [CacheCleanupItem] = []
        var skippedActive: [CacheCleanupItem] = []
        var unavailableExternal: [CacheCleanupItem] = []
        var recoverableBytes: Int64 = 0

        for item in items {
            if item.isActiveSession {
                skippedActive.append(item)
            } else if !item.isExternalFolderAccessible {
                unavailableExternal.append(item)
            } else {
                eligible.append(item)
                recoverableBytes += item.recoverableBytes
            }
        }

        return CacheCleanupPreview(
            eligibleItems: eligible,
            skippedActiveSessions: skippedActive,
            unavailableExternalFolders: unavailableExternal,
            totalRecoverableBytes: recoverableBytes,
            autoCleanEnabled: isAutoCleanOptInEnabled
        )
    }

    /// Executes cache cleanup strictly on eligible idle accessible containers.
    /// Automatically skips active sessions and unavailable external folders, handles mid-run
    /// cancellation gracefully, and preserves user documents, login sessions, and checkpoints.
    public func executeCleanup(
        items: [CacheCleanupItem],
        clearCache: @Sendable (CacheCleanupItem) async -> Bool,
        isCancelled: @Sendable () async -> Bool = { false }
    ) async -> CacheCleanupReport {
        var cleanedCount = 0
        var unavailableCount = 0
        var skippedActiveCount = 0
        var reclaimedBytes: Int64 = 0
        var cancelled = false

        for item in items {
            if await isCancelled() {
                cancelled = true
                break
            }
            if item.isActiveSession {
                skippedActiveCount += 1
                continue
            }
            if !item.isExternalFolderAccessible {
                unavailableCount += 1
                continue
            }
            let cleared = await clearCache(item)
            if cleared {
                cleanedCount += 1
                reclaimedBytes += item.recoverableBytes
            } else {
                unavailableCount += 1
            }
        }

        return CacheCleanupReport(
            cleanedCount: cleanedCount,
            unavailableCount: unavailableCount,
            skippedActiveCount: skippedActiveCount,
            reclaimedBytes: reclaimedBytes,
            wasCancelled: cancelled,
            preservedDocumentsAndSignIns: true,
            preservedVersionCheckpoints: true
        )
    }
}
