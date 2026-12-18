import SwiftUI
import VelaDesignSystem
import VelaGuests
import VelaStore

struct MissingFolderNotice: Equatable {
    let containerID: UUID
    let containerName: String
    let providerLabel: String
}

struct GuestMissingFolderCard: View {
    let notice: MissingFolderNotice
    let hasAlternateContainer: Bool
    let onReconnectFolder: @MainActor () -> Void
    let onChooseAnother: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                VelaStatusTag("Data folder unavailable", tone: .critical)

                Text("Reconnect \(notice.containerName) in \(notice.providerLabel) or choose another data container. Vela will not silently switch to Personal.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                let alternateTitle: LocalizedStringResource = hasAlternateContainer
                    ? "Choose Another"
                    : "Create New Data Set"

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Button("Reconnect Folder", action: onReconnectFolder).buttonStyle(.borderedProminent)
                        Button(alternateTitle, action: onChooseAnother).buttonStyle(.bordered)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Reconnect Folder", action: onReconnectFolder).buttonStyle(.borderedProminent)
                        Button(alternateTitle, action: onChooseAnother).buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

struct GuestCrashRecoveryCard: View {
    let crashState: GuestCrashState
    let previousVersion: GuestInstalledVersion?
    let onStartNewData: @MainActor () -> Void
    let onRestorePreviousVersion: @MainActor (GuestInstalledVersion) -> Void
    let onViewDiagnostics: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                VelaStatusTag("Safe Recovery Active", tone: .attention)

                let stageToken = "\u{2066}\(crashState.lastFailedStage ?? "startup")\u{2069}"
                Text("Repeated launches failed at \(stageToken). Automatic relaunch is paused to protect your data.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    Button("Start with New Data", action: onStartNewData).buttonStyle(.bordered)

                    if let previousVersion {
                        let isolatedVersion = "\u{2066}\(previousVersion.displayVersion)\u{2069}"
                        Button("Restore \(isolatedVersion)") { onRestorePreviousVersion(previousVersion) }
                            .buttonStyle(.bordered)
                    }

                    Button("View Diagnostics", action: onViewDiagnostics).buttonStyle(.bordered)
                }
            }
        }
    }
}

struct GuestContainerRow: View {
    let container: GuestContainer
    let isActive: Bool
    let externalFolderAccessible: Bool?
    let recommendedRemoval: GuestDataAction
    let onSelectActive: @MainActor () -> Void
    let onMakeDefault: @MainActor () -> Void
    let onRequestRename: @MainActor () -> Void
    let onReconnectFolder: (@MainActor () -> Void)?
    let onRequestAction: @MainActor (GuestDataAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onSelectActive) {
                    HStack(spacing: 8) {
                        Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isActive ? .primary : .secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(container.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if container.isDefault {
                                    VelaStatusTag("Default", systemImage: "checkmark", tone: .neutral)
                                }
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) { locationStatusContent }
                                VStack(alignment: .leading, spacing: 4) { locationStatusContent }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Menu("Container Actions", systemImage: "ellipsis.circle") {
                    Button("Rename Container", systemImage: "pencil", action: onRequestRename)
                    if externalFolderAccessible == false, let onReconnectFolder {
                        Button("Reconnect Folder", systemImage: "link", action: onReconnectFolder)
                    }
                    if !container.isDefault {
                        Button("Make Default", systemImage: "star", action: onMakeDefault)
                    }
                    Button("Reset App Data", systemImage: "arrow.counterclockwise") { onRequestAction(.resetAppData) }
                    Button("Clear Saved Sign-ins", systemImage: "key.slash") { onRequestAction(.clearSavedSignIns) }
                    Divider()
                    if recommendedRemoval == .detach {
                        Button("Detach Folder", systemImage: "link.badge.minus", role: .destructive) { onRequestAction(.detach) }
                        Button("Delete Container", systemImage: "trash", role: .destructive) { onRequestAction(.deleteContainer) }
                    } else {
                        Button("Detach", systemImage: "link.badge.minus") { onRequestAction(.detach) }
                        Button("Delete Container", systemImage: "trash", role: .destructive) { onRequestAction(.deleteContainer) }
                    }
                }
                .disabled(container.isLockedByActiveSession)
            }

            if container.isLockedByActiveSession {
                Text("In use by an active session")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var locationStatusContent: some View {
        Text(container.storageLocation.locationDisplayLabel)
            .font(.caption)
            .foregroundStyle(.secondary)

        if let externalFolderAccessible {
            if externalFolderAccessible {
                VelaStatusTag("Folder Accessible", systemImage: "checkmark.circle", tone: .positive)
            } else {
                VelaStatusTag("Folder Unavailable", systemImage: "exclamationmark.triangle", tone: .critical)
            }
        }
    }
}

struct GuestCredentialCapacityFooter: View {
    let snapshot: CredentialCapacitySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveDetailRow("Protected Sign-In Groups") {
                if snapshot.remainingCount == 0 {
                    VelaStatusTag("Groups Full", systemImage: "exclamationmark.triangle", tone: .attention)
                } else {
                    Text(
                        "\(snapshot.occupiedCount) of \(snapshot.capacity) active · \(snapshot.remainingCount) remaining",
                        comment: "Active and remaining isolated Keychain credential groups. First value is occupied count, second is total capacity, third is remaining slots."
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            if snapshot.remainingCount == 0 {
                Text(
                    "\(snapshot.occupiedCount) of \(snapshot.capacity) active · \(snapshot.remainingCount) remaining",
                    comment: "Active and remaining isolated Keychain credential groups. First value is occupied count, second is total capacity, third is remaining slots."
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if snapshot.detachedPendingClearanceCount > 0 {
                Text(
                    "\(snapshot.detachedPendingClearanceCount) detached group(s) pending sign-in clearance.",
                    comment: "Note reporting detached credential groups still reserved until Keychain clearance is verified."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct GuestVersionHistoryCard: View {
    let versions: [GuestInstalledVersion]
    let activeRules: [VersionSuppressionRule]
    let onActivateVersion: @MainActor (GuestInstalledVersion) -> Void
    let onSkipBuild: @MainActor (GuestInstalledVersion) -> Void
    let onPauseThrough: @MainActor (GuestInstalledVersion) -> Void
    let onResumeUpdates: @MainActor () -> Void
    let onRequestDeleteVersion: @MainActor (GuestInstalledVersion) -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Versions & Updates").font(.headline)
                    Spacer()
                    if !activeRules.isEmpty {
                        Button("Resume Updates", action: onResumeUpdates).font(.footnote.weight(.semibold))
                    }
                }

                if !activeRules.isEmpty {
                    ForEach(activeRules, id: \.stableRuleKey) { rule in
                        switch rule {
                        case .skipBuild(let build):
                            let key = "\u{2066}\(build.canonicalKey)\u{2069}"
                            VelaStatusTag("Skipped build \(key)", tone: .neutral)
                        case .pauseThrough(let version):
                            let key = "\u{2066}\(version.canonicalKey)\u{2069}"
                            VelaStatusTag("Paused through \(key)", tone: .attention)
                        }
                    }
                }

                if versions.isEmpty {
                    Text("Installed guest versions will appear here so you can roll back safely with a data checkpoint.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(versions) { version in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                LTRIsolatedText(version.displayVersion, font: .subheadline, isSelectable: false)
                                    .fontWeight(version.isActiveVersion ? .semibold : .regular)
                                LTRIsolatedText(String(version.sha256Digest.prefix(16)), font: .caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu("Version Actions", systemImage: "ellipsis.circle") {
                                if !version.isActiveVersion {
                                    Button("Use This Version", systemImage: "arrow.uturn.backward") { onActivateVersion(version) }
                                }
                                Button("Skip this build", systemImage: "forward.end") { onSkipBuild(version) }
                                let isolatedVersion = "\u{2066}\(version.displayVersion)\u{2069}"
                                Button("Pause through \(isolatedVersion)", systemImage: "pause.circle") { onPauseThrough(version) }
                                Divider()
                                Button("Delete Version Binary", systemImage: "trash", role: .destructive) { onRequestDeleteVersion(version) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private extension VersionSuppressionRule {
    var stableRuleKey: String {
        switch self {
        case .skipBuild(let id): "skip::\(id.canonicalKey)"
        case .pauseThrough(let id): "pause::\(id.canonicalKey)"
        }
    }
}

enum GuestPendingConfirmation: Equatable {
    case containerAction(ImpactSummary)
    case deleteVersion(GuestInstalledVersion)

    var dialogTitle: LocalizedStringResource {
        switch self {
        case .deleteVersion: "Delete App Version?"
        case .containerAction: "Confirm Data Action"
        }
    }

    static func actionLabel(for action: GuestDataAction) -> LocalizedStringResource {
        switch action {
        case .detach: "Detach Folder"
        case .resetAppData: "Reset App Data"
        case .clearSavedSignIns: "Clear Saved Sign-ins"
        case .deleteContainer: "Delete Container"
        }
    }
}

enum GuestStatusFeedback: Equatable {
    case localized(LocalizedStringResource)
    case verbatim(String)
}

enum GuestFolderBookmarkHelper: Sendable {
    static func createBookmark(for url: URL) -> (folderName: String, bookmarkData: Data, bookmarkHash: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folderName = url.lastPathComponent.isEmpty ? "External Folder" : url.lastPathComponent
        let bookmarkData = (try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )) ?? Data(url.standardizedFileURL.path.utf8)
        let bookmarkHash = VelaDigestHelper.sha256Hex(bookmarkData)
        return (folderName, bookmarkData, bookmarkHash)
    }
}
