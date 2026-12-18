import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct CapacitySummaryCard: View {
    let summary: CapacitySummarySnapshot
    let onOpenReservationJob: @MainActor (UUID) -> Void
    let onCancelReservation: @MainActor (UUID) -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Device Capacity")
                    .font(.headline)

                AdaptiveDetailRow("Active Slots", verbatimValue: summary.capacityStatusLine)

                if summary.hostCounted {
                    Text("Vela itself counts toward the active device slot limit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !summary.activeReservations.isEmpty {
                    Divider()
                    Text("Queued Slot Reservations")
                        .font(.subheadline.weight(.semibold))
                    ForEach(summary.activeReservations) { reservation in
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                onOpenReservationJob(reservation.jobID)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Reserved by \(reservation.appName)")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("Tap to view job in queue")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button("Release", role: .destructive) {
                                onCancelReservation(reservation.jobID)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                AdaptiveDetailRow("App ID Registrations") {
                    Text(
                        "\(summary.appIDQuota.usedCount) of \(summary.appIDQuota.maxCount) used · \(summary.appIDQuota.availableCount) available",
                        comment: "Used, maximum, and remaining App ID registrations."
                    )
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Text("Removing an app frees a device slot, but does not create new App IDs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let nextRelease = summary.appIDQuota.nextExpectedReleaseDate {
                    AdaptiveDetailRow("Next Expected App ID Release") {
                        Text(nextRelease, format: .dateTime.month().day().hour().minute())
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                AdaptiveDetailRow("Last Checked") {
                    Text(summary.lastCheckedAt, format: .dateTime.hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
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
                Text("Keep All Installed Apps")
                    .font(.headline)
                if incomingName.isEmpty {
                    Text("Run in Vela or Sign & Export lets you use this app without removing another installed app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Run in Vela or Sign & Export lets you use \(incomingName) without removing another installed app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Button("Run in Vela", action: onRunInVela).buttonStyle(.borderedProminent)
                        Button("Sign & Export", action: onSignAndExport).buttonStyle(.bordered)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Run in Vela", action: onRunInVela).buttonStyle(.borderedProminent)
                        Button("Sign & Export", action: onSignAndExport).buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

struct SwapCandidatesCard: View {
    let hostAppName: String
    let candidates: [SwapCandidateAssessment]
    let selectedOutgoingID: UUID?
    let locale: Locale
    let onSelectCandidate: @MainActor (SwapCandidateAssessment) -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Managed Swap Candidates")
                    .font(.headline)

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: hostAppName)
                            .font(.subheadline)
                        Text("Vela cannot remove itself to free a device slot.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text("Protected")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if candidates.isEmpty {
                    Text("No other installed apps are tracked on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(candidates) { candidate in
                        Divider()
                        Button {
                            onSelectCandidate(candidate)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(candidate.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    LTRIsolatedText(candidate.versionDisplay, font: .caption, isSelectable: false)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    VelaStatusTag(
                                        candidate.isEligible ? "Swap Available" : "Swap Unavailable",
                                        tone: candidate.isEligible ? .positive : .neutral
                                    )
                                }

                                if let space = candidate.estimatedSpaceBytes {
                                    Text("Estimated backup space: \(space.formatted(ByteCountFormatStyle(style: .file, locale: locale)))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                if let backupDate = candidate.lastVerifiedBackupDate {
                                    Text("Last verified backup: \(backupDate, format: .dateTime.month().day())")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                if let reason = candidate.ineligibilityReason {
                                    Text(reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedOutgoingID == candidate.appID ? .isSelected : [])
                    }
                }
            }
        }
    }
}

struct ManagedSwapPreviewCard: View {
    let plan: ManagedSwapPlan
    let statusMessage: LocalizedStringResource?
    let onConfirmSwap: @MainActor () -> Void
    let onCancelPlan: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Swap Preview")
                    .font(.headline)

                Text(plan.orderedPreviewSummary)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if let disabledReason = plan.disabledReason {
                    VelaStatusBanner(
                        verbatim: disabledReason,
                        message: plan.nonDestructiveAlternative,
                        tone: .attention
                    )
                } else {
                    ForEach(plan.steps, id: \.order) { step in
                        HStack(alignment: .top, spacing: 10) {
                            Text(step.order, format: .number)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .padding(6)
                                .background(Color.secondary.opacity(0.15), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.subheadline.weight(.medium))
                                Text(step.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let helper = plan.requiresHelperDisclosure {
                        VelaStatusTag(verbatim: helper, tone: .attention)
                    }

                    if !plan.excludedDataDisclosures.isEmpty {
                        ForEach(plan.excludedDataDisclosures, id: \.self) { exclusion in
                            Text("Excluded data: \(exclusion)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("Cancel", role: .cancel, action: onCancelPlan)
                        .buttonStyle(.bordered)
                    Button("Begin Managed Swap", action: onConfirmSwap)
                        .buttonStyle(.borderedProminent)
                        .disabled(!plan.canSafelySwap)
                }
            }
        }
    }
}
