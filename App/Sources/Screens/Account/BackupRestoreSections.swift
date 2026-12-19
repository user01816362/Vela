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

struct BackupFeedbackSection: View {
    let feedback: BackupFeedbackBanner

    var body: some View {
        Section {
            Group {
                switch feedback.message {
                case .localized(let resource): VelaStatusBanner(resource, tone: feedback.tone)
                case .verbatim(let text): VelaStatusBanner(verbatim: text, tone: feedback.tone)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }
}

struct BackupCreateSection: View {
    @Binding var exportPassword: String
    @Binding var confirmPassword: String
    let isWorking: Bool
    let onCreateBackup: @MainActor () -> Void

    var body: some View {
        Section {
            SecureField("Backup password (min 8 characters)", text: $exportPassword)
            SecureField("Confirm backup password", text: $confirmPassword)
            Button(action: onCreateBackup) {
                Label("Create & Export Encrypted Backup", systemImage: "lock.doc.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(isWorking || exportPassword.count < 8 || exportPassword != confirmPassword)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        } header: {
            Text("Create Encrypted Backup", comment: "Section header to create a password-protected local backup.")
        } footer: {
            Text("Protected with AES-GCM encryption and PBKDF2-SHA256 key derivation. Keep your password safe; Vela cannot recover forgotten backup passwords.", comment: "Footer describing encryption guarantees for Vela backups.")
        }
    }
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
    let embeddedPackageCount: Int
    let guestDataAppCount: Int
    let palette: VelaPalette
    let isWorking: Bool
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
            AdaptiveDetailRow("Embedded Packages", verbatimValue: "\(embeddedPackageCount)")
            AdaptiveDetailRow("Guest App Data Sets", verbatimValue: "\(guestDataAppCount)")
            AdaptiveDetailRow("Credentials Excluded") {
                VelaStatusTag(preview.excludesCredentials ? "Yes" : "Included", tone: .positive)
            }
            AdaptiveDetailRow("Device Pairing Skipped") {
                VelaStatusTag(preview.skipsDeviceBoundPairing ? "Skipped" : "Same Device", tone: .neutral)
            }

            ForEach(preview.items) { item in
                BackupRecoverabilityRow(item: item, palette: palette)
            }

            GlassEffectContainer(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actionButtons }
                    VStack(alignment: .leading, spacing: 8) { actionButtons }
                }
            }
        } header: {
            Text("Staged Restore Preview", comment: "Section header showing decrypted backup contents before committing restore.")
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Discard Preview", action: onDiscard)
            .buttonStyle(.glass).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(isWorking)
        Button("Restore Backup", action: onCommitRestore)
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(isWorking)
    }
}

/// Recovery section displayed when restore reaches `.restoreIncomplete`, allowing targeted
/// per-app or full retry without touching already-restored items.
struct BackupIncompleteRestoreSection: View {
    let outcome: BackupHydrationOutcome
    let failedApps: [BackupAppEntry]
    let palette: VelaPalette
    let isWorking: Bool
    let onRetryAll: @MainActor () -> Void
    let onRetryApp: @MainActor (UUID) -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        Section {
            VelaStatusBanner(
                "Restore Incomplete",
                message: "Restored \(outcome.restoredAppCount) app(s) and \(outcome.restoredContainerCount) container(s). \(outcome.failedAppIDs.count) item(s) still need retry.",
                systemImage: "exclamationmark.triangle",
                tone: .attention
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(failedApps) { app in
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        failedAppLabels(for: app)
                        Spacer(minLength: 8)
                        retryAppButton(for: app)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        failedAppLabels(for: app)
                        retryAppButton(for: app)
                    }
                }
                .padding(.vertical, 2)
            }

            GlassEffectContainer(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { recoveryActions }
                    VStack(alignment: .leading, spacing: 8) { recoveryActions }
                }
            }
        } header: {
            Text("Restore Incomplete", comment: "Section header when backup restore finished partially and needs retry.")
        }
    }

    private func failedAppLabels(for app: BackupAppEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: app.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryForeground)
            if let note = outcome.diagnosticNotes.first(where: { $0.hasPrefix("\(app.displayName):") }) {
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func retryAppButton(for app: BackupAppEntry) -> some View {
        Button("Retry Restore") { onRetryApp(app.appID) }
            .buttonStyle(.glass).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(isWorking)
    }

    @ViewBuilder
    private var recoveryActions: some View {
        Button("Retry Restore", action: onRetryAll)
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(isWorking)
        Button("Dismiss", action: onDismiss)
            .buttonStyle(.glass).buttonBorderShape(.capsule).frame(minHeight: 44).disabled(isWorking)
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
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(snapshots) { snapshot in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snapshot.createdAt, format: .dateTime.year().month().day().hour().minute())
                                .font(.subheadline.weight(.medium)).foregroundStyle(palette.primaryForeground)
                            Text("\(snapshot.apps.count) apps", comment: "App count inside a saved backup snapshot.")
                                .font(.caption).foregroundStyle(palette.secondaryForeground)
                        }
                        Spacer()
                        Menu {
                            Button("Delete", systemImage: "trash", role: .destructive) { onDeleteSnapshot(snapshot.snapshotID) }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(palette.secondaryForeground)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text("Snapshot Actions", comment: "VoiceOver label for the trailing actions menu on a saved local backup snapshot."))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) { onDeleteSnapshot(snapshot.snapshotID) }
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
