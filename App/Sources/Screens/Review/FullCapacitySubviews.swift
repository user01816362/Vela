import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct CapacitySummaryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let summary: CapacitySummarySnapshot
    let onOpenReservationJob: @MainActor (UUID) -> Void
    let onCancelReservation: @MainActor (UUID) -> Void

    private enum SlotSegmentKind {
        case velaHost
        case occupied
        case reserved
        case available
    }

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let slots = resolvedSlotSegments()
        let usedCount = min(summary.maxSlots, summary.activeInstalledCount + summary.reservedCount)

        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Device Capacity").font(.headline).foregroundStyle(palette.primaryForeground)
                    Spacer(minLength: 8)
                    VelaStatusTag(
                        LocalizedStringResource("\(summary.remainingKnownSlots) free", comment: "Compact badge next to the device slot meter showing remaining free device slots."),
                        systemImage: summary.remainingKnownSlots > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        tone: summary.remainingKnownSlots > 0 ? .positive : .attention
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach(Array(slots.enumerated()), id: \.offset) { _, kind in
                            Capsule(style: .continuous)
                                .fill(segmentColor(for: kind, palette: palette))
                                .frame(height: 10)
                                .overlay {
                                    if kind == .available && colorSchemeContrast == .increased {
                                        Capsule(style: .continuous).strokeBorder(palette.highContrastBorder, lineWidth: 1)
                                    }
                                }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("\(usedCount) of \(summary.maxSlots) slots used", comment: "Summary headline above the visual device slot meter — first value is occupied plus reserved slots, second is maximum slots."))

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(usedCount) of \(summary.maxSlots) slots used", comment: "Summary headline above the visual device slot meter — first value is occupied plus reserved slots, second is maximum slots.")
                            .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(palette.primaryForeground)
                        Spacer(minLength: 6)
                        Text(verbatim: summary.capacityStatusLine)
                            .font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                    }

                    slotLegendRow(palette: palette)
                }

                if summary.hostCounted {
                    Text("Vela itself counts toward the active device slot limit.")
                        .font(.caption).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                }

                if !summary.activeReservations.isEmpty {
                    Divider()
                    Text("Queued Slot Reservations").font(.subheadline.weight(.semibold))
                    ForEach(summary.activeReservations) { reservation in
                        HStack(alignment: .center, spacing: 8) {
                            Button { onOpenReservationJob(reservation.jobID) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Reserved by \(reservation.appName)").font(.subheadline.weight(.medium)).foregroundStyle(palette.primaryForeground)
                                    Text("Tap to view job in queue").font(.caption).foregroundStyle(palette.secondaryForeground)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button("Release", role: .destructive) { onCancelReservation(reservation.jobID) }
                                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small).frame(minHeight: 44)
                        }
                    }
                }

                Divider()

                AdaptiveDetailRow("App ID Registrations") {
                    Text("\(summary.appIDQuota.usedCount) of \(summary.appIDQuota.maxCount) used · \(summary.appIDQuota.availableCount) available", comment: "Used, maximum, and remaining App ID registrations.")
                        .font(.footnote.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                }
                Text("Removing an app frees a device slot, but does not create new App IDs.")
                    .font(.caption).foregroundStyle(palette.secondaryForeground)

                if let nextRelease = summary.appIDQuota.nextExpectedReleaseDate {
                    AdaptiveDetailRow("Next Expected App ID Release") {
                        Text(nextRelease, format: .dateTime.month().day().hour().minute()).font(.footnote.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                    }
                }

                AdaptiveDetailRow("Last Checked") {
                    Text(summary.lastCheckedAt, format: .dateTime.hour().minute()).font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                }
            }
        }
    }

    private func resolvedSlotSegments() -> [SlotSegmentKind] {
        let total = max(1, summary.maxSlots)
        var result: [SlotSegmentKind] = []
        let hostSlots = summary.hostCounted ? min(1, summary.activeInstalledCount) : 0
        let otherOccupied = max(0, summary.activeInstalledCount - hostSlots)
        for _ in 0..<hostSlots where result.count < total { result.append(.velaHost) }
        for _ in 0..<otherOccupied where result.count < total { result.append(.occupied) }
        for _ in 0..<summary.reservedCount where result.count < total { result.append(.reserved) }
        while result.count < total { result.append(.available) }
        return result
    }

    private func segmentColor(for kind: SlotSegmentKind, palette: VelaPalette) -> Color {
        switch kind {
        case .velaHost: palette.brandAccent
        case .occupied: Color.indigo
        case .reserved: palette.attentionForeground
        case .available: palette.controlFill
        }
    }

    private func slotLegendRow(palette: VelaPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { legendItems(palette: palette) }
            VStack(alignment: .leading, spacing: 4) { legendItems(palette: palette) }
        }
    }

    @ViewBuilder
    private func legendItems(palette: VelaPalette) -> some View {
        if summary.hostCounted { legendDot(color: palette.brandAccent, label: LocalizedStringResource("Vela Host", comment: "Slot meter legend label identifying the active device slot occupied by Vela itself."), palette: palette) }
        legendDot(color: Color.indigo, label: LocalizedStringResource("Occupied", comment: "Slot meter legend label identifying active device slots occupied by installed apps."), palette: palette)
        if summary.reservedCount > 0 { legendDot(color: palette.attentionForeground, label: LocalizedStringResource("Reserved", comment: "Slot meter legend label identifying device slots reserved by queued jobs."), palette: palette) }
        legendDot(color: palette.controlFill, label: LocalizedStringResource("Available", comment: "Slot meter legend label identifying free remaining device slots."), palette: palette)
    }

    private func legendDot(color: Color, label: LocalizedStringResource, palette: VelaPalette) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(palette.secondaryForeground)
        }
    }
}

struct NonDestructiveAlternativesCard: View {
    let incomingName: String
    let onRunInVela: @MainActor () -> Void
    let onSignAndExport: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Keep All Installed Apps").font(.headline)
                if incomingName.isEmpty {
                    Text("Run in Vela or Sign & Export lets you use this app without removing another installed app.").font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Run in Vela or Sign & Export lets you use \(incomingName) without removing another installed app.").font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                GlassEffectContainer(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { alternativeButtons }
                        VStack(alignment: .leading, spacing: 8) { alternativeButtons }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var alternativeButtons: some View {
        Button("Run in Vela", action: onRunInVela).buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.regular).frame(minHeight: 44)
        Button("Sign & Export", action: onSignAndExport).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.regular).frame(minHeight: 44)
    }
}

struct SwapCandidatesCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let hostAppName: String
    let candidates: [SwapCandidateAssessment]
    let selectedOutgoingID: UUID?
    let locale: Locale
    let onSelectCandidate: @MainActor (SwapCandidateAssessment) -> Void

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Managed Swap Candidates").font(.headline)

                HStack(alignment: .center, spacing: 12) {
                    VelaSettingsIconBadge(systemImage: "lock.shield.fill", color: palette.brandAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: hostAppName).font(.subheadline.weight(.semibold))
                        Text("Vela cannot remove itself to free a device slot.").font(.caption).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    VelaStatusTag("Protected", systemImage: "lock.fill", tone: .neutral)
                }

                if candidates.isEmpty {
                    Text("No other installed apps are tracked on this device.").font(.footnote).foregroundStyle(palette.secondaryForeground)
                } else {
                    ForEach(candidates) { candidate in
                        let isSelected = selectedOutgoingID == candidate.appID
                        Divider()
                        Button { onSelectCandidate(candidate) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(candidate.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(palette.primaryForeground)
                                    LTRIsolatedText(candidate.versionDisplay, font: .caption, isSelectable: false).foregroundStyle(palette.secondaryForeground)
                                    Spacer()
                                    VelaStatusTag(candidate.isEligible ? "Swap Available" : "Swap Unavailable", tone: candidate.isEligible ? .positive : .neutral)
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.brandAccent).accessibilityHidden(true)
                                    }
                                }
                                if let space = candidate.estimatedSpaceBytes {
                                    Text("Estimated backup space: \(space.formatted(ByteCountFormatStyle(style: .file, locale: locale)))").font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                                }
                                if let backupDate = candidate.lastVerifiedBackupDate {
                                    Text("Last verified backup: \(backupDate, format: .dateTime.month().day())").font(.caption).foregroundStyle(palette.secondaryForeground)
                                }
                                if let reason = candidate.ineligibilityReason {
                                    Text(reason).font(.caption).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }
}

struct ManagedSwapPreviewCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let plan: ManagedSwapPlan
    let statusMessage: LocalizedStringResource?
    let onConfirmSwap: @MainActor () -> Void
    let onCancelPlan: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Swap Preview").font(.headline)
                Text(plan.orderedPreviewSummary).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)

                if let disabledReason = plan.disabledReason {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(palette.attentionForeground).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: disabledReason).font(.subheadline.weight(.semibold)).foregroundStyle(palette.primaryForeground).fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: plan.nonDestructiveAlternative).font(.footnote).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(palette.attentionSurfaceTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ForEach(plan.steps, id: \.order) { step in
                        HStack(alignment: .top, spacing: 10) {
                            Text(step.order, format: .number).font(.caption.monospacedDigit().weight(.semibold))
                                .padding(6).background(palette.subtleFill, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title).font(.subheadline.weight(.medium))
                                Text(step.detail).font(.caption).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let helper = plan.requiresHelperDisclosure { VelaStatusTag(verbatim: helper, tone: .attention) }
                    ForEach(plan.excludedDataDisclosures, id: \.self) { exclusion in
                        Text("Excluded data: \(exclusion)").font(.caption).foregroundStyle(palette.secondaryForeground)
                    }
                }

                if let statusMessage { Text(statusMessage).font(.footnote).foregroundStyle(palette.secondaryForeground) }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button("Cancel", role: .cancel, action: onCancelPlan).buttonStyle(.glass).buttonBorderShape(.capsule).frame(minHeight: 44)
                        Button("Begin Managed Swap", action: onConfirmSwap).buttonStyle(.glassProminent).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(!plan.canSafelySwap)
                    }
                }
            }
        }
    }
}
