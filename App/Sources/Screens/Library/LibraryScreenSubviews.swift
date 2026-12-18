import SwiftUI
import VelaCore
import VelaDesignSystem

struct LibraryFirstLaunchEmptyState: View {
    let onImportIPA: @MainActor () -> Void
    let onBrowseStore: @MainActor () -> Void
    let onRestoreBackup: @MainActor () -> Void

    var body: some View {
        VelaEmptyStateView(
            "Bring in your first app",
            systemImage: "square.stack.3d.up",
            description: "Import an IPA from Files or browse Store sources. Vela checks compatibility before asking for credentials."
        ) {
            VStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Button("Import IPA", systemImage: "square.and.arrow.down", action: onImportIPA)
                            .buttonStyle(.borderedProminent)
                        Button("Browse Store", systemImage: "bag", action: onBrowseStore)
                            .buttonStyle(.bordered)
                    }

                    VStack(spacing: 10) {
                        Button("Import IPA", systemImage: "square.and.arrow.down", action: onImportIPA)
                            .buttonStyle(.borderedProminent)
                        Button("Browse Store", systemImage: "bag", action: onBrowseStore)
                            .buttonStyle(.bordered)
                    }
                }

                Button("Restore Backup", action: onRestoreBackup)
                    .buttonStyle(.borderless)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }
}

struct LibraryTopBannerSection: View {
    let banner: LibraryIssueBanner?
    let removedTaskMessage: String?
    let lastError: VelaError?
    let onOpenBannerTarget: @MainActor (VelaRouteTarget) -> Void
    let onDismissRemovedTask: @MainActor () -> Void
    let onDismissError: @MainActor () -> Void

    var body: some View {
        if let banner {
            Section {
                VelaStatusBanner(
                    banner.title,
                    message: banner.detail.map { "\($0)" },
                    tone: banner.kind == .expiringSoon ? .attention : .critical,
                    actionTitle: banner.actionTitle
                ) {
                    onOpenBannerTarget(banner.routeTarget)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else if let removedTaskMessage {
            Section {
                VelaStatusBanner(
                    verbatim: removedTaskMessage,
                    tone: .neutral,
                    actionTitle: "Dismiss",
                    action: onDismissRemovedTask
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else if let lastError {
            Section {
                VelaStatusBanner(
                    verbatim: lastError.userSummary,
                    message: lastError.correctiveAction,
                    tone: .critical,
                    actionTitle: "Dismiss",
                    action: onDismissError
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }
}

struct LibrarySlotNoticeRow: View {
    let occupiedCount: Int
    let maxSlots: Int
    let statusLine: String
    let onManageSlots: @MainActor () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                summaryLabels
                Spacer(minLength: 8)
                Button("Manage Slots", action: onManageSlots)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 8) {
                summaryLabels
                Button("Manage Slots", action: onManageSlots)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On device: \(occupiedCount) of \(maxSlots) used. \(statusLine)")
    }

    private var summaryLabels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("On Device")
                .font(.subheadline.weight(.semibold))
            Text(statusLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LibraryFilterStrip: View {
    let availableFilters: [LibraryFilterScope]
    @Binding var selectedFilter: LibraryFilterScope

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(availableFilters) { scope in
                    let isSelected = scope == selectedFilter
                    Button {
                        selectedFilter = scope
                    } label: {
                        Text(scope.localizedTitle)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .primary : .secondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

struct LibraryActivityToolbarLabel: View {
    let activeCount: Int

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.trianglehead.2.clockwise")
            Text(activeCount, format: .number)
                .font(.caption.monospacedDigit().weight(.semibold))
        }
    }
}

private extension LibraryFilterScope {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .onDevice: "On Device"
        case .inVela: "In Vela"
        case .files: "Files"
        case .updates: "Updates"
        }
    }
}
