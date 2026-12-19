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
    @ScaledMetric(relativeTo: .footnote) private var detailSpacing: CGFloat = 6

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
                VelaProgressBadge(state: activeJobProgress, label: stageLabel(activeJobStage))
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isHostApp {
                Button("Remove", systemImage: "trash", role: .destructive) { onRequestRemove() }
                Button(isHiddenApp ? "Unhide" : "Hide", systemImage: isHiddenApp ? "eye" : "eye.slash") {
                    onToggleHidden()
                }
            }
            Button("Explain", systemImage: "questionmark.circle") { onAskHelp() }
            Button("Details", systemImage: "info.circle") { onOpenDetail() }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if descriptor.actionID == .refresh || descriptor.actionID == .run {
                Button(descriptor.title) { onPrimaryAction(descriptor.actionID) }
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

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(displayName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        if isHiddenApp {
                            Image(systemName: "eye.slash")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }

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
            prominence: .standard
        ) {
            onPrimaryAction(descriptor.actionID)
        }
    }

    private func resolvedAction() -> RowActionDescriptor {
        if let stage = activeJobStage, !stage.isTerminal {
            if stage == .checkingInstallation {
                return RowActionDescriptor(.checkStatus, "Check Status", "Check installation status for \(displayName)")
            }
            return RowActionDescriptor(.cancel, "Cancel", "Cancel active task for \(displayName)", role: .cancel)
        }
        if activeJobStage == .restoreIncomplete {
            return RowActionDescriptor(.retryRestore, "Retry Restore", "Retry data restore for \(displayName)")
        }

        switch copyKind {
        case .installedOnDevice:
            if isExpiringSoon {
                return RowActionDescriptor(.refresh, "Refresh", "Refresh \(displayName), expires soon")
            }
            return RowActionDescriptor(.open, "Open", "Open \(displayName)")
        case .guestInVela:
            let label: LocalizedStringResource = if let container = activeContainerName, !container.isEmpty {
                "Run \(displayName) with \(container) data"
            } else {
                "Run \(displayName) with Personal data"
            }
            return RowActionDescriptor(.run, "Run", label)
        case .savedFile, .signedOutput:
            return RowActionDescriptor(.review, "Review", "Review \(displayName)")
        case .inactiveBackup:
            return RowActionDescriptor(.restore, "Restore", "Restore \(displayName)")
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
    let role: ButtonRole?

    init(
        _ actionID: LibraryRowActionID,
        _ title: LocalizedStringResource,
        _ accessibilityLabel: LocalizedStringResource,
        role: ButtonRole? = nil
    ) {
        self.actionID = actionID
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.role = role
    }
}

private struct LibraryAppSubtitle: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let copyKind: AppCopyKind
    let versionDisplay: String
    let effectiveExpiryDate: Date?
    let activeContainerName: String?
    let hasUpdateAvailable: Bool
    let activeJobStage: JobStage?

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let statusTint = resolvedStatusColor(palette: palette)

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: statusSymbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .accessibilityHidden(true)

                statusText
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(statusTint)
            }

            if hasUpdateAvailable {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Update available · \(versionDisplay)")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(palette.brandAccent)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var statusSymbolName: String {
        if activeJobStage == .restoreIncomplete { return "exclamationmark.triangle.fill" }
        switch copyKind {
        case .installedOnDevice:
            if let expiry = effectiveExpiryDate {
                if expiry.timeIntervalSinceNow <= 0 { return "exclamationmark.circle.fill" }
                if expiry.timeIntervalSinceNow <= 48 * 3600 { return "clock.badge.exclamationmark" }
            }
            return "iphone"
        case .guestInVela: return "sparkles"
        case .savedFile: return "doc"
        case .signedOutput: return "checkmark.seal"
        case .inactiveBackup: return "archivebox"
        }
    }

    private func resolvedStatusColor(palette: VelaPalette) -> Color {
        if activeJobStage == .restoreIncomplete { return palette.foregroundColor(for: .attention) }
        if copyKind == .installedOnDevice, let expiry = effectiveExpiryDate {
            if expiry.timeIntervalSinceNow <= 0 { return palette.foregroundColor(for: .critical) }
            if expiry.timeIntervalSinceNow <= 48 * 3600 { return palette.foregroundColor(for: .attention) }
        }
        return palette.secondaryForeground
    }

    @ViewBuilder
    private var statusText: some View {
        if activeJobStage == .restoreIncomplete {
            Text("Installed · Restore incomplete")
        } else {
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
}
