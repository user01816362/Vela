import SwiftUI
import VelaCore
import VelaDesignSystem

enum LibraryRowActionID: String, Sendable, Hashable {
    case open
    case run
    case refresh
    case review
    case restore
    case retryRestore
    case checkStatus
    case cancel
}

struct LibraryAppRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var rowSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var detailSpacing: CGFloat = 4

    let appID: UUID
    let displayName: String
    let copyKind: AppCopyKind
    let versionDisplay: String
    let effectiveExpiryDate: Date?
    let iconImage: Image?
    let iconAccentHex: String?
    let activeContainerName: String?
    let hasUpdateAvailable: Bool
    let activeJobStage: JobStage?
    let activeJobProgress: VelaProgressState?
    let isHostApp: Bool
    let isHiddenApp: Bool
    let onOpenDetail: @MainActor () -> Void
    let onPrimaryAction: @MainActor (LibraryRowActionID) -> Void
    let onAskHelp: @MainActor () -> Void
    let onToggleHidden: @MainActor () -> Void
    let onRequestRemove: @MainActor () -> Void

    var body: some View {
        let descriptor = resolvedAction()

        VStack(alignment: .leading, spacing: detailSpacing) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: rowSpacing) {
                    identityButton
                    primaryActionControl(for: descriptor)
                }
            } else {
                HStack(alignment: .center, spacing: rowSpacing) {
                    identityButton
                    Spacer(minLength: 8)
                    primaryActionControl(for: descriptor)
                }
            }

            if let activeJobStage, !activeJobStage.isTerminal, let activeJobProgress {
                VelaProgressBadge(
                    state: activeJobProgress,
                    label: stageLabel(activeJobStage)
                )
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isHostApp {
                Button("Remove", systemImage: "trash", role: .destructive) {
                    onRequestRemove()
                }
                Button(
                    isHiddenApp ? "Unhide" : "Hide",
                    systemImage: isHiddenApp ? "eye" : "eye.slash"
                ) {
                    onToggleHidden()
                }
            }
            Button("Explain", systemImage: "questionmark.circle") {
                onAskHelp()
            }
            Button("Details", systemImage: "info.circle") {
                onOpenDetail()
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if descriptor.actionID == .refresh || descriptor.actionID == .run {
                Button(descriptor.title) {
                    onPrimaryAction(descriptor.actionID)
                }
            }
        }
    }

    private var identityButton: some View {
        Button(action: onOpenDetail) {
            HStack(alignment: .center, spacing: rowSpacing) {
                VelaAppIconBadge(
                    appName: displayName,
                    image: iconImage,
                    artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)),
                    size: .row
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    LibraryAppSubtitle(
                        copyKind: copyKind,
                        versionDisplay: versionDisplay,
                        effectiveExpiryDate: effectiveExpiryDate,
                        activeContainerName: activeContainerName,
                        hasUpdateAvailable: hasUpdateAvailable,
                        activeJobStage: activeJobStage
                    )
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func primaryActionControl(for descriptor: RowActionDescriptor) -> some View {
        GestureLockedActionButton(
            actionID: descriptor.actionID,
            title: descriptor.title,
            accessibilityLabel: descriptor.accessibilityLabel,
            role: descriptor.role,
            prominence: descriptor.prominence
        ) {
            onPrimaryAction(descriptor.actionID)
        }
    }

    private func resolvedAction() -> RowActionDescriptor {
        if let stage = activeJobStage, !stage.isTerminal {
            if stage == .checkingInstallation {
                return RowActionDescriptor(
                    actionID: .checkStatus,
                    title: "Check Status",
                    accessibilityLabel: "Check installation status for \(displayName)",
                    prominence: .standard,
                    role: nil
                )
            }
            return RowActionDescriptor(
                actionID: .cancel,
                title: "Cancel",
                accessibilityLabel: "Cancel active task for \(displayName)",
                prominence: .standard,
                role: .cancel
            )
        }

        if activeJobStage == .restoreIncomplete {
            return RowActionDescriptor(
                actionID: .retryRestore,
                title: "Retry Restore",
                accessibilityLabel: "Retry data restore for \(displayName)",
                prominence: .standard,
                role: nil
            )
        }

        switch copyKind {
        case .installedOnDevice:
            if isExpiringSoon {
                return RowActionDescriptor(
                    actionID: .refresh,
                    title: "Refresh",
                    accessibilityLabel: "Refresh \(displayName), expires soon",
                    prominence: .standard,
                    role: nil
                )
            }
            return RowActionDescriptor(
                actionID: .open,
                title: "Open",
                accessibilityLabel: "Open \(displayName)",
                prominence: .standard,
                role: nil
            )

        case .guestInVela:
            let accessibility: LocalizedStringResource = if let container = activeContainerName, !container.isEmpty {
                "Run \(displayName) with \(container) data"
            } else {
                "Run \(displayName) with Personal data"
            }
            return RowActionDescriptor(
                actionID: .run,
                title: "Run",
                accessibilityLabel: accessibility,
                prominence: .standard,
                role: nil
            )

        case .savedFile, .signedOutput:
            return RowActionDescriptor(
                actionID: .review,
                title: "Review",
                accessibilityLabel: "Review \(displayName)",
                prominence: .standard,
                role: nil
            )

        case .inactiveBackup:
            return RowActionDescriptor(
                actionID: .restore,
                title: "Restore",
                accessibilityLabel: "Restore \(displayName)",
                prominence: .standard,
                role: nil
            )
        }
    }

    private var isExpiringSoon: Bool {
        guard let effectiveExpiryDate else { return false }
        return effectiveExpiryDate.timeIntervalSinceNow <= 48 * 3600
    }

    private func stageLabel(_ stage: JobStage) -> LocalizedStringResource {
        switch stage {
        case .queued: "Waiting in queue"
        case .downloading: "Downloading"
        case .verifying: "Verifying package"
        case .preparing: "Preparing"
        case .signing: "Signing"
        case .sendingToDevice: "Sending to device"
        case .checkingInstallation: "Checking installation"
        case .backingUp: "Backing up"
        case .restoringData: "Restoring data"
        case .completed: "Completed"
        case .restoreIncomplete: "Installed · Restore incomplete"
        case .failed: "Needs attention"
        case .cancelled: "Cancelled"
        }
    }
}

private struct RowActionDescriptor {
    let actionID: LibraryRowActionID
    let title: LocalizedStringResource
    let accessibilityLabel: LocalizedStringResource
    let prominence: VelaActionProminence
    let role: ButtonRole?
}

private struct LibraryAppSubtitle: View {
    let copyKind: AppCopyKind
    let versionDisplay: String
    let effectiveExpiryDate: Date?
    let activeContainerName: String?
    let hasUpdateAvailable: Bool
    let activeJobStage: JobStage?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if activeJobStage == .restoreIncomplete {
                Text("Installed · Restore incomplete")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                kindLine
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if hasUpdateAvailable {
                Text("Update available · \(versionDisplay)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var kindLine: some View {
        switch copyKind {
        case .savedFile:
            Text("Saved file · Ready to sign")

        case .signedOutput:
            Text("Signed output · \(versionDisplay)")

        case .installedOnDevice:
            if let effectiveExpiryDate {
                Text("On Device · \(effectiveExpiryDate, format: .relative(presentation: .named))")
            } else {
                Text("On Device · \(versionDisplay)")
            }

        case .inactiveBackup:
            Text("Inactive backup · \(versionDisplay)")

        case .guestInVela:
            if let activeContainerName, !activeContainerName.isEmpty {
                Text("In Vela · \(activeContainerName)")
            } else {
                Text("In Vela · Personal")
            }
        }
    }
}
