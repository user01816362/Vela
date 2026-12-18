import Foundation
import Observation
import VelaCore
import VelaSigning
import VelaStore

public struct StagedImportContext: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let fileURL: URL
    public let packageReport: IPAPackageReport
    public let readinessByOutcome: [IntendedOutcome: SigningReadinessReport]
    public let recommendedOutcome: IntendedOutcome
    public var selectedOutcome: IntendedOutcome
    public var customization: IPACustomizationOptions

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        packageReport: IPAPackageReport,
        readinessByOutcome: [IntendedOutcome: SigningReadinessReport],
        recommendedOutcome: IntendedOutcome,
        customization: IPACustomizationOptions = IPACustomizationOptions()
    ) {
        self.id = id
        self.fileURL = fileURL
        self.packageReport = packageReport
        self.readinessByOutcome = readinessByOutcome
        self.recommendedOutcome = recommendedOutcome
        self.selectedOutcome = recommendedOutcome
        self.customization = customization
    }
}

/// Focused `@Observable` store for active jobs, history, slot reservations, and staged imports (V03/V07/V11).
@MainActor
@Observable
public final class ActivityQueueState {
    public var jobs: [JobRecord] = [] {
        didSet { recomputeCounters() }
    }
    public var transfers: [TransferRecord] = []
    public var capacitySummary: CapacitySummarySnapshot = CapacitySummarySnapshot(
        activeInstalledCount: 1,
        hostCounted: true,
        reservedCount: 0,
        maxSlots: 3,
        remainingKnownSlots: 2,
        externalAppsState: .unverified,
        appIDQuota: AppIDQuotaState(usedCount: 0, maxCount: 10),
        activeReservations: [],
        lastCheckedAt: Date(),
        capacityStatusLine: "1 known · capacity unverified"
    )
    public var stagedImports: [UUID: StagedImportContext] = [:]
    public var swapCandidates: [SwapCandidateAssessment] = []
    public var activeSwapPlan: ManagedSwapPlan?
    public var lastError: VelaError?

    public private(set) var activeJobs: [JobRecord] = []
    public private(set) var completedOrHistoricalJobs: [JobRecord] = []
    public private(set) var activeWorkCount: Int = 0

    public init() {}

    public func job(id: UUID) -> JobRecord? {
        jobs.first { $0.id == id }
    }

    public func activeJob(forAppID appID: UUID) -> JobRecord? {
        activeJobs.first { $0.appID == appID }
    }

    public func upsertJob(_ job: JobRecord) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }

    public func stageImport(_ context: StagedImportContext) {
        stagedImports[context.id] = context
    }

    public func removeStagedImport(id: UUID) {
        stagedImports.removeValue(forKey: id)
    }

    private func recomputeCounters() {
        activeJobs = jobs.filter { !$0.stage.isTerminal }
        completedOrHistoricalJobs = jobs.filter { $0.stage.isTerminal }
        activeWorkCount = activeJobs.count
    }
}
