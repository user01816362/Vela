import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

struct BackupFeedbackBanner: Equatable {
    enum Message: Equatable {
        case localized(LocalizedStringResource)
        case verbatim(String)
    }

    let message: Message
    let tone: VelaStatusTone
}

enum BackupArchiveLoader: Sendable {
    static func existingArchiveDigests(
        for apps: [AppRecord],
        fileStore: AtomicFileStore
    ) async -> Set<String> {
        var digests: Set<String> = []
        for app in apps {
            guard let digest = app.version.sha256Digest, !digest.isEmpty else { continue }
            let path = resolvedArchivePath(for: app, digest: digest)
            if await fileStore.exists(at: path) {
                digests.insert(digest)
            }
        }
        return digests
    }

    static func loadVerifiedPackages(
        for apps: [AppRecord],
        fileStore: AtomicFileStore
    ) async -> [String: Data] {
        var loaded: [String: Data] = [:]
        for app in apps {
            guard let digest = app.version.sha256Digest, !digest.isEmpty, loaded[digest] == nil else {
                continue
            }
            let path = resolvedArchivePath(for: app, digest: digest)
            guard let bytes = try? await fileStore.loadRawData(from: path) else { continue }
            if VelaDigestHelper.sha256Hex(bytes) == digest.lowercased() {
                loaded[digest] = bytes
            }
        }
        return loaded
    }

    private static func resolvedArchivePath(for app: AppRecord, digest: String) -> String {
        if let relative = app.archiveRelativePath, relative.contains("/") {
            return relative
        }
        return "Library/Archives/\(digest).ipa"
    }
}

struct VelaBackupArchiveTransferable: Transferable, Sendable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType("app.vela.backup") ?? .data) { item in
            item.data
        }
    }
}

/// Renders per-app recoverability (`Package included`, `Requires source download`,
/// `Original file needed`, `App data unavailable`) cleanly in backup & restore previews.
struct BackupRecoverabilityRow: View {
    let item: BackupAppPreviewItem
    let palette: VelaPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: item.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryForeground)
                Spacer()
                VelaStatusTag(recoverabilityLabel(item.recoverability), tone: recoverabilityTone(item.recoverability))
            }
            if let warning = item.warning {
                Text(verbatim: warning)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func recoverabilityLabel(_ kind: BackupAppRecoverability) -> LocalizedStringResource {
        switch kind {
        case .packageIncluded: "Package included"
        case .requiresSourceDownload: "Requires source download"
        case .originalFileNeeded: "Original file needed"
        case .appDataUnavailable: "App data unavailable"
        }
    }

    private func recoverabilityTone(_ kind: BackupAppRecoverability) -> VelaStatusTone {
        switch kind {
        case .packageIncluded: .positive
        case .requiresSourceDownload: .neutral
        case .originalFileNeeded, .appDataUnavailable: .attention
        }
    }
}

/// Staged restore preview section inspecting a decrypted `.velabackup` before committing changes.
struct BackupStagedRestoreSection: View {
    let preview: BackupRestorePreview
    let palette: VelaPalette
    let onDiscard: @MainActor () -> Void
    let onCommitRestore: @MainActor () -> Void

    var body: some View {
        Section {
            AdaptiveDetailRow("Backup Created") {
                Text(preview.createdAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
            }
            AdaptiveDetailRow("Format Version", technicalValue: "v\(preview.formatVersion)")
            AdaptiveDetailRow("Credentials Excluded") {
                VelaStatusTag(preview.excludesCredentials ? "Yes" : "Included", tone: .positive)
            }
            AdaptiveDetailRow("Device Pairing Skipped") {
                VelaStatusTag(preview.skipsDeviceBoundPairing ? "Skipped" : "Same Device", tone: .neutral)
            }

            ForEach(preview.items) { item in
                BackupRecoverabilityRow(item: item, palette: palette)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    actionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    actionButtons
                }
            }
        } header: {
            Text("Staged Restore Preview", comment: "Section header showing decrypted backup contents before committing restore.")
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Discard Preview", action: onDiscard)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)

        Button("Restore Metadata", action: onCommitRestore)
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
    }
}

struct BackupSavedSnapshotsSection: View {
    let snapshots: [BackupManifest]
    let palette: VelaPalette
    let onDeleteSnapshot: @MainActor (UUID) -> Void

    var body: some View {
        Section {
            if snapshots.isEmpty {
                Text("No local snapshots saved yet.", comment: "Empty state when no local snapshots exist.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(snapshots) { snapshot in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snapshot.createdAt, format: .dateTime.year().month().day().hour().minute())
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryForeground)
                            Text("\(snapshot.apps.count) apps", comment: "App count inside a saved backup snapshot.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryForeground)
                        }
                        Spacer()
                        Button("Delete", role: .destructive) {
                            onDeleteSnapshot(snapshot.snapshotID)
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                    }
                }
            }
        } header: {
            Text("Local Snapshots", comment: "Section header listing deduplicated local backup snapshots.")
        }
    }
}

struct BackupRecoverabilityPreviewSection: View {
    let items: [BackupAppPreviewItem]
    let palette: VelaPalette

    var body: some View {
        Section {
            if items.isEmpty {
                Text("No apps in Library to back up yet.", comment: "Empty state in backup recoverability preview.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(items) { item in
                    BackupRecoverabilityRow(item: item, palette: palette)
                }
            }
        } header: {
            Text("Recoverability Preview", comment: "Section header previewing per-app recoverability before backing up.")
        }
    }
}
