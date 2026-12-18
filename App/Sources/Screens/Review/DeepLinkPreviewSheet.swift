import SwiftUI
import VelaCore
import VelaDesignSystem

struct DeepLinkPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var isConfirming = false

    let coordinator: VelaAppCoordinator
    let request: DeepLinkRequest

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VelaStatusBanner(
                        "Confirm External Request",
                        message: "Vela has not changed any app, credential, or data container yet. Review the source and destination before continuing.",
                        systemImage: "link.badge.plus",
                        tone: .attention
                    )

                    DeepLinkDetailsCard(
                        sourceDescription: request.sourceDescription,
                        destinationSummary: destinationLabel(for: request.target),
                        rawLocation: displayLocation(for: request.rawURL)
                    )

                    DeepLinkActionsCard(
                        confirmTitle: confirmButtonTitle,
                        isConfirming: isConfirming,
                        onConfirm: { confirmRequest() },
                        onCancel: {
                            coordinator.router.activeSheet = nil
                            dismiss()
                        }
                    )
                }
                .padding()
            }
            .navigationTitle("External Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        coordinator.router.activeSheet = nil
                        dismiss()
                    }
                }
            }
        }
    }

    private var confirmButtonTitle: LocalizedStringResource {
        if request.rawURL.isFileURL {
            return "Inspect File"
        }
        return "Continue"
    }

    private func confirmRequest() {
        guard !isConfirming else { return }
        isConfirming = true

        if request.rawURL.isFileURL {
            let fileURL = request.rawURL
            switch fileURL.pathExtension.lowercased() {
            case "ipa":
                Task {
                    await coordinator.importLocalIPA(from: fileURL)
                    isConfirming = false
                }
                return
            case "velabackup":
                coordinator.pendingImportedFileURL = fileURL
                coordinator.router.activeSheet = .accountAndSettings(initialSection: .backups)
                isConfirming = false
                return
            case "p12", "mobileprovision":
                coordinator.pendingImportedFileURL = fileURL
                coordinator.router.activeSheet = .accountAndSettings(initialSection: .signingIdentities)
                isConfirming = false
                return
            default:
                break
            }
        }

        coordinator.router.open(request.target)
        isConfirming = false
    }

    private func displayLocation(for url: URL) -> String {
        if url.isFileURL {
            return url.lastPathComponent
        }
        return url.absoluteString
    }

    private func destinationLabel(for target: VelaRouteTarget) -> LocalizedStringResource {
        if request.rawURL.isFileURL, request.rawURL.pathExtension.lowercased() == "velabackup" {
            return "Backups & Restore"
        }
        return switch target {
        case .libraryApp:
            "Library App Detail"
        case .storeListing:
            "Store Listing"
        case .job:
            "Activity Job"
        case .importReview:
            "Import & Review Package"
        case .signingIdentity:
            "Signing Identities"
        case .fullCapacity:
            "Manage Device Slots"
        case .contextualHelp:
            "Contextual Help"
        case .settings:
            "Account & Settings"
        }
    }
}

private struct DeepLinkDetailsCard: View {
    let sourceDescription: String
    let destinationSummary: LocalizedStringResource
    let rawLocation: String

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Request Summary")
                    .font(.headline)

                AdaptiveDetailRow("Request Type", verbatimValue: sourceDescription)
                AdaptiveDetailRow("Destination", value: destinationSummary)
                AdaptiveDetailRow("Source Link", technicalValue: rawLocation)
            }
        }
    }
}

private struct DeepLinkActionsCard: View {
    let confirmTitle: LocalizedStringResource
    let isConfirming: Bool
    let onConfirm: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Vela validates archive safety, signatures, and identity before making any changes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Button("Cancel", role: .cancel, action: onCancel)
                            .buttonStyle(.bordered)
                        Button(confirmTitle, action: onConfirm)
                            .buttonStyle(.borderedProminent)
                            .disabled(isConfirming)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button(confirmTitle, action: onConfirm)
                            .buttonStyle(.borderedProminent)
                            .disabled(isConfirming)
                        Button("Cancel", role: .cancel, action: onCancel)
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}
