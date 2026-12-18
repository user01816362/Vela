import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

/// Expiry-ranked renewal schedule keeping Vela self-refresh strictly LAST as a separately
/// journaled step, supporting Retry Failed Only without repeating verified successes,
/// and grouped expiry reminder preferences.
public struct RefreshScheduleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let remindersEnabledKey = "vela.reminders.enabled"
    private static let reminderLeadHoursKey = "vela.reminders.leadHours"

    @State private var remindersEnabled: Bool = UserDefaults.standard.bool(forKey: "vela.reminders.enabled")
    @State private var reminderLeadHours: Int = RefreshScheduleView.savedLeadHours()
    @State private var statusMessage: LocalizedStringResource? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var candidates: [RefreshCandidate] {
        coordinator.library.records
            .filter { $0.copyKind == .installedOnDevice && !$0.isHidden }
            .map { record in
                RefreshCandidate(
                    appRecord: record,
                    certificateExpiry: record.isHostApp ? coordinator.hostEntitlementAudit?.certificateExpiry : nil,
                    profileExpiry: record.effectiveExpiryDate,
                    isManagedByVela: true,
                    runningState: .notRunning,
                    hasVerifiedSelfRefreshRoute: false
                )
            }
    }

    private var batchPlan: RefreshBatchPlan {
        coordinator.refreshScheduler.buildPlan(candidates: candidates)
    }

    private var retryableFailures: [RefreshItemResult] {
        guard let lastBatch = coordinator.lastRefreshBatchResult else { return [] }
        return coordinator.refreshScheduler.retryFailedOnly(from: lastBatch)
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let plan = batchPlan

        List {
            if let statusMessage {
                Section {
                    VelaStatusBanner(statusMessage, systemImage: "arrow.clockwise.circle", tone: .neutral)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                }
            }

            if let lastBatch = coordinator.lastRefreshBatchResult {
                lastBatchSection(lastBatch, palette: palette)
            }

            actionsSection(plan: plan)
            eligibleQueueSection(plan: plan, palette: palette)

            if let hostEntry = plan.hostSelfRefreshEntry {
                hostSelfRefreshSection(hostEntry, palette: palette)
            }

            if !plan.skippedApps.isEmpty {
                skippedAppsSection(plan.skippedApps, palette: palette)
            }

            groupedRemindersSection(palette: palette)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Refresh Schedule")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func actionsSection(plan: RefreshBatchPlan) -> some View {
        Section {
            Button {
                runBatchRefresh(entries: plan.orderedExecutionQueue)
            } label: {
                Label("Refresh All", systemImage: "arrow.clockwise")
            }
            .frame(minHeight: 44)
            .disabled(plan.orderedExecutionQueue.isEmpty)

            if !retryableFailures.isEmpty {
                Button {
                    retryFailedOnly()
                } label: {
                    Label("Retry Failed Only", systemImage: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                }
                .frame(minHeight: 44)
            }
        } footer: {
            Text(
                "Apps are ordered by earliest effective expiry. Vela self-refresh is always queued last as a separately journaled step.",
                comment: "Footer explaining expiry ordering and final Vela self-refresh placement."
            )
        }
    }

    private func eligibleQueueSection(plan: RefreshBatchPlan, palette: VelaPalette) -> some View {
        Section {
            if plan.eligibleApps.isEmpty {
                Text(
                    "No managed device apps currently require renewal.",
                    comment: "Empty placeholder when no installed apps are eligible for refresh."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(plan.eligibleApps) { entry in
                    refreshEntryRow(entry, palette: palette)
                }
            }
        } header: {
            Text("Expiry-Ranked Queue", comment: "Section header listing eligible apps ranked by soonest expiry.")
        }
    }

    private func hostSelfRefreshSection(_ entry: RefreshPlanEntry, palette: VelaPalette) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                refreshEntryRow(entry, palette: palette)

                VelaStatusBanner(
                    verbatim: entry.selfRefreshNotice ?? RefreshScheduler.hostSelfRefreshNotice,
                    systemImage: "exclamationmark.triangle",
                    tone: .attention
                )
            }
            .padding(.vertical, 4)
        } header: {
            Text("Final Step · Vela Self-Refresh", comment: "Section header isolating Vela self-refresh as the final step.")
        }
    }

    private func skippedAppsSection(_ skipped: [RefreshPlanEntry], palette: VelaPalette) -> some View {
        Section {
            ForEach(skipped) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: entry.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryForeground)
                        Spacer()
                        VelaStatusTag(stateLabel(entry.initialState), tone: stateTone(entry.initialState))
                    }
                    if let reason = entry.skipReason {
                        Text(verbatim: reason)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryForeground)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Skipped or Unconfirmed", comment: "Section header for running, foreign, or unconfirmed refresh items.")
        }
    }

    private func lastBatchSection(_ batch: RefreshBatchResult, palette: VelaPalette) -> some View {
        Section {
            AdaptiveDetailRow("Summary", verbatimValue: batch.summaryLine)
            AdaptiveDetailRow("Last Attempt") {
                Text(batch.lastAttemptedAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
            }
            if let verifiedAt = batch.lastVerifiedRenewalAt {
                AdaptiveDetailRow("Last Verified Renewal") {
                    Text(verifiedAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(palette.positiveForeground)
                }
            }
            ForEach(batch.results) { item in
                HStack {
                    Text(verbatim: item.displayName)
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryForeground)
                    Spacer()
                    VelaStatusTag(stateLabel(item.state), tone: stateTone(item.state))
                }
            }
        } header: {
            Text("Recent History", comment: "Section header showing recent refresh batch outcomes.")
        }
    }

    private func groupedRemindersSection(palette: VelaPalette) -> some View {
        let nextGroup = coordinator.refreshScheduler.nextExpiryReminderGroup(
            candidates: candidates,
            leadTimeSeconds: TimeInterval(reminderLeadHours * 3600)
        )

        return Section {
            Toggle("Expiry Reminders", isOn: $remindersEnabled)
                .onChange(of: remindersEnabled) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: Self.remindersEnabledKey)
                }
            if remindersEnabled {
                Picker("Remind Before Expiry", selection: $reminderLeadHours) {
                    ForEach([12, 24, 48], id: \.self) { hours in
                        Text("\(hours) hours", comment: "Lead time option before app expiry.").tag(hours)
                    }
                }
                .onChange(of: reminderLeadHours) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: Self.reminderLeadHoursKey)
                }
                if let nextGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Next grouped reminder: \(nextGroup.affectedAppNames.formatted())")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryForeground)
                        Text(nextGroup.triggerDate, format: .dateTime.month().day().hour().minute())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.tertiaryForeground)
                    }
                }
            }
        } header: {
            Text("Grouped Reminders", comment: "Section header for expiry reminder notification preferences.")
        } footer: {
            Text("Apps expiring within the same hour are grouped into a single reminder. Background refresh is never guaranteed without OS execution.")
        }
    }

    private func refreshEntryRow(_ entry: RefreshPlanEntry, palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: entry.displayName)
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)
                Spacer()
                if let expiry = entry.effectiveExpiryDate {
                    Text(expiry, format: .dateTime.month().day().hour().minute())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryForeground)
                }
            }
            LTRIsolatedText(entry.bundleIdentifier, font: .caption, isSelectable: false)
                .foregroundStyle(palette.tertiaryForeground)
        }
        .padding(.vertical, 2)
    }

    private func runBatchRefresh(entries: [RefreshPlanEntry]) {
        let now = Date()
        let results = entries.map { entry in
            RefreshItemResult(
                appID: entry.appID, bundleIdentifier: entry.bundleIdentifier, displayName: entry.displayName,
                isHostApp: entry.isHostApp, state: .queued, priorExpiryDate: entry.effectiveExpiryDate,
                observedExpiryDate: nil, attemptedAt: now
            )
        }
        coordinator.lastRefreshBatchResult = coordinator.refreshScheduler.buildBatchResult(
            results: results, attemptedAt: now,
            persistedReceiptBeforeHostClose: entries.contains(where: \.isHostApp)
        )
        statusMessage = LocalizedStringResource(
            "Queued \(entries.count) app(s) for renewal verification. Outcomes update once confirmed on device.",
            comment: "Honest status banner after queueing a refresh batch."
        )
    }

    private func retryFailedOnly() {
        guard let previous = coordinator.lastRefreshBatchResult else { return }
        let retryItems = coordinator.refreshScheduler.retryFailedOnly(from: previous)
        let retryIDs = Set(retryItems.map(\.appID))
        let now = Date()
        let updatedResults = previous.results.map { existing in
            guard retryIDs.contains(existing.appID) else { return existing }
            return RefreshItemResult(
                appID: existing.appID, bundleIdentifier: existing.bundleIdentifier, displayName: existing.displayName,
                isHostApp: existing.isHostApp, state: .queued, priorExpiryDate: existing.priorExpiryDate,
                observedExpiryDate: existing.observedExpiryDate, attemptedAt: now
            )
        }
        coordinator.lastRefreshBatchResult = coordinator.refreshScheduler.buildBatchResult(
            batchID: previous.batchID, results: updatedResults, attemptedAt: now,
            persistedReceiptBeforeHostClose: previous.persistedReceiptBeforeHostClose
        )
        statusMessage = LocalizedStringResource(
            "Retrying \(retryItems.count) unfinished item(s) while preserving verified renewals.",
            comment: "Status banner confirming Retry Failed Only preserves already-renewed apps."
        )
    }

    private static func savedLeadHours() -> Int {
        let saved = UserDefaults.standard.integer(forKey: reminderLeadHoursKey)
        return [12, 24, 48].contains(saved) ? saved : 24
    }

    private func stateLabel(_ state: RefreshItemState) -> LocalizedStringResource {
        switch state {
        case .skippedRunning: "Open"
        case .skippedForeign: "External"
        case .queued: "Queued"
        case .sent: "Sent"
        case .verified: "Renewed"
        case .unconfirmed: "Unconfirmed"
        case .failed: "Needs Attention"
        }
    }

    private func stateTone(_ state: RefreshItemState) -> VelaStatusTone {
        switch state {
        case .verified: .positive
        case .queued, .sent, .skippedRunning, .skippedForeign: .neutral
        case .unconfirmed: .attention
        case .failed: .critical
        }
    }
}
