import Foundation
import OSLog
#if os(iOS)
import MetricKit
import os
#endif

public enum ThermalStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical

    public init(processThermalState: ProcessInfo.ThermalState) {
        switch processThermalState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }
}

public struct SystemHealthThresholds: Sendable, Codable, Hashable {
    public let minimumDiskHeadroomBytes: Int64
    public let crashLoopWindowSeconds: TimeInterval
    public let crashLoopAbortThreshold: Int

    public init(
        minimumDiskHeadroomBytes: Int64 = 150 * 1024 * 1024,
        crashLoopWindowSeconds: TimeInterval = 120,
        crashLoopAbortThreshold: Int = 3
    ) {
        self.minimumDiskHeadroomBytes = max(0, minimumDiskHeadroomBytes)
        self.crashLoopWindowSeconds = max(10, crashLoopWindowSeconds)
        self.crashLoopAbortThreshold = max(2, crashLoopAbortThreshold)
    }
}

public struct MetricDiagnosticSummary: Sendable, Codable, Hashable {
    public let category: String
    public let osBuild: String
    public let appVersion: String
    public let occurredAt: Date

    public init(
        category: String,
        osBuild: String,
        appVersion: String,
        occurredAt: Date
    ) {
        self.category = category
        self.osBuild = osBuild
        self.appVersion = appVersion
        self.occurredAt = occurredAt
    }
}

public struct SystemHealthSnapshot: Sendable, Codable, Hashable {
    public let availableDiskBytes: Int64?
    public let thermalStatus: ThermalStatus
    public let isLowPowerModeEnabled: Bool
    public let availableMemoryBytes: UInt64?
    public let recentAbortCount: Int
    public let isCrashLoopDetected: Bool
    public let capturedAt: Date

    public init(
        availableDiskBytes: Int64?,
        thermalStatus: ThermalStatus,
        isLowPowerModeEnabled: Bool,
        availableMemoryBytes: UInt64?,
        recentAbortCount: Int,
        isCrashLoopDetected: Bool,
        capturedAt: Date
    ) {
        self.availableDiskBytes = availableDiskBytes
        self.thermalStatus = thermalStatus
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.availableMemoryBytes = availableMemoryBytes
        self.recentAbortCount = recentAbortCount
        self.isCrashLoopDetected = isCrashLoopDetected
        self.capturedAt = capturedAt
    }
}

private struct CrashSentinelRecord: Sendable, Codable, Hashable {
    var activeSessionStartedAt: Date?
    var uncleanAbortTimestamps: [Date]
}

/// Thread-safe system health monitor covering volume space, thermal & Low Power state,
/// available memory (on iOS), persisted crash-loop sentinel (no unsafe Unix signal handlers),
/// and iOS 27 `MetricKit.MetricManager` async diagnostic collection.
public actor SystemHealthGuard {
    private static let sentinelRelativePath = "Diagnostics/crash-sentinel.json"

    private let store: AtomicFileStore?
    private let thresholds: SystemHealthThresholds
    private let diskCapacityProvider: @Sendable (URL) -> Int64?
    private var sentinel: CrashSentinelRecord
    private var collectedDiagnostics: [MetricDiagnosticSummary] = []
    private var metricCollectorTask: Task<Void, Never>?

    public init(
        store: AtomicFileStore? = nil,
        thresholds: SystemHealthThresholds = SystemHealthThresholds(),
        diskCapacityProvider: (@Sendable (URL) -> Int64?)? = nil
    ) {
        self.store = store
        self.thresholds = thresholds
        self.diskCapacityProvider = diskCapacityProvider ?? Self.defaultVolumeCapacity(for:)
        self.sentinel = CrashSentinelRecord(activeSessionStartedAt: nil, uncleanAbortTimestamps: [])
    }

    deinit {
        metricCollectorTask?.cancel()
    }

    public func loadPersistedSentinel() async {
        guard let store else { return }
        if let result = try? await store.load(CrashSentinelRecord.self, from: Self.sentinelRelativePath),
           let loaded = result.value {
            sentinel = loaded
        }
    }

    /// Marks the start of an execution session. If the previous session did not record a clean exit,
    /// its timestamp is folded into the crash-loop window safely without signal handlers.
    public func recordSessionStart(at now: Date = Date()) async -> Bool {
        if let priorUncleanStart = sentinel.activeSessionStartedAt {
            sentinel.uncleanAbortTimestamps.append(priorUncleanStart)
        }
        sentinel.activeSessionStartedAt = now
        pruneOldAborts(referenceDate: now)
        await persistSentinel()
        return isCrashLoopDetected(at: now)
    }

    public func recordCleanExit(at now: Date = Date()) async {
        sentinel.activeSessionStartedAt = nil
        pruneOldAborts(referenceDate: now)
        await persistSentinel()
    }

    public func recordUnexpectedTermination(at timestamp: Date = Date()) async -> Bool {
        sentinel.activeSessionStartedAt = nil
        sentinel.uncleanAbortTimestamps.append(timestamp)
        pruneOldAborts(referenceDate: timestamp)
        await persistSentinel()
        return isCrashLoopDetected(at: timestamp)
    }

    public func resetCrashLoopSentinel() async {
        sentinel = CrashSentinelRecord(activeSessionStartedAt: nil, uncleanAbortTimestamps: [])
        await persistSentinel()
    }

    public func isCrashLoopDetected(at now: Date = Date()) -> Bool {
        let cutoff = now.addingTimeInterval(-thresholds.crashLoopWindowSeconds)
        let recentCount = sentinel.uncleanAbortTimestamps.filter { $0 >= cutoff }.count
        return recentCount >= thresholds.crashLoopAbortThreshold
    }

    public func captureSnapshot(for directory: URL, at now: Date = Date()) -> SystemHealthSnapshot {
        let processInfo = ProcessInfo.processInfo
        let thermal = ThermalStatus(processThermalState: processInfo.thermalState)
        let lowPower = processInfo.isLowPowerModeEnabled
        let diskBytes = diskCapacityProvider(directory)

        let memoryBytes: UInt64?
        #if os(iOS)
        let rawMem = os_proc_available_memory()
        memoryBytes = rawMem > 0 ? UInt64(rawMem) : nil
        #else
        memoryBytes = nil
        #endif

        let cutoff = now.addingTimeInterval(-thresholds.crashLoopWindowSeconds)
        let recentCount = sentinel.uncleanAbortTimestamps.filter { $0 >= cutoff }.count

        return SystemHealthSnapshot(
            availableDiskBytes: diskBytes,
            thermalStatus: thermal,
            isLowPowerModeEnabled: lowPower,
            availableMemoryBytes: memoryBytes,
            recentAbortCount: recentCount,
            isCrashLoopDetected: recentCount >= thresholds.crashLoopAbortThreshold,
            capturedAt: now
        )
    }

    public func checkDiskCapacity(requiredBytes: Int64, at directory: URL) throws {
        guard let available = diskCapacityProvider(directory) else {
            return
        }
        let (needed, overflow) = max(0, requiredBytes).addingReportingOverflow(thresholds.minimumDiskHeadroomBytes)
        let totalRequired = overflow ? Int64.max : needed
        if available < totalRequired {
            throw VelaError.insufficientStorage(
                stage: "system_health_guard",
                requiredBytes: totalRequired,
                availableBytes: available
            )
        }
    }

    public func startCollectingMetricDiagnostics() {
        #if os(iOS)
        guard metricCollectorTask == nil else { return }
        metricCollectorTask = Task { [weak self] in
            let manager = MetricManager()
            for await report in manager.diagnosticReports {
                let category: String
                switch report.result {
                case .crash: category = "crash"
                case .hang: category = "hang"
                case .cpuException: category = "cpu_exception"
                case .diskWriteException: category = "disk_write_exception"
                case .appLaunch: category = "app_launch"
                case .memoryException: category = "memory_exception"
                @unknown default: category = "diagnostic"
                }
                let summary = MetricDiagnosticSummary(
                    category: category,
                    osBuild: report.environment.osVersion.buildNumber,
                    appVersion: report.environment.applicationVersion,
                    occurredAt: report.timeRange.end
                )
                await self?.appendDiagnostic(summary)
            }
        }
        #endif
    }

    public func stopCollectingMetricDiagnostics() {
        metricCollectorTask?.cancel()
        metricCollectorTask = nil
    }

    public func recentMetricDiagnostics() -> [MetricDiagnosticSummary] {
        collectedDiagnostics
    }

    private func appendDiagnostic(_ summary: MetricDiagnosticSummary) {
        collectedDiagnostics.append(summary)
        if collectedDiagnostics.count > 50 {
            collectedDiagnostics.removeFirst(collectedDiagnostics.count - 50)
        }
    }

    private func pruneOldAborts(referenceDate: Date) {
        let cutoff = referenceDate.addingTimeInterval(-thresholds.crashLoopWindowSeconds)
        sentinel.uncleanAbortTimestamps.removeAll { $0 < cutoff }
    }

    private func persistSentinel() async {
        guard let store else { return }
        try? await store.save(sentinel, to: Self.sentinelRelativePath)
    }

    private static func defaultVolumeCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
