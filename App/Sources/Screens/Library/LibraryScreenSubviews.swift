import SwiftUI
import VelaCore
import VelaDesignSystem

struct LibraryFirstLaunchEmptyState: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .title) private var heroBadgeSize: CGFloat = 72

    let onImportIPA: @MainActor () -> Void
    let onBrowseStore: @MainActor () -> Void
    let onRestoreBackup: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )
        let badgeDimension = min(heroBadgeSize, 96)
        let badgeShape = RoundedRectangle(cornerRadius: badgeDimension * 0.25, style: .continuous)

        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 14) {
                    ZStack {
                        if !reduceTransparency {
                            RadialGradient(
                                colors: [palette.brandAccent.opacity(palette.isDark ? 0.30 : 0.18), .clear],
                                center: .center,
                                startRadius: 8,
                                endRadius: badgeDimension * 1.45
                            )
                            .frame(width: badgeDimension * 2.4, height: badgeDimension * 2.1)
                            .accessibilityHidden(true)
                        }

                        ZStack {
                            badgeShape.fill(palette.brandAccent.gradient)
                            badgeShape.strokeBorder(Color.white.opacity(palette.isDark ? 0.26 : 0.38), lineWidth: 0.5)
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.title.weight(.semibold))
                                .foregroundStyle(Color.white)
                        }
                        .frame(width: badgeDimension, height: badgeDimension)
                        .shadow(color: palette.brandAccent.opacity(palette.isDark ? 0.34 : 0.24), radius: 16, x: 0, y: 8)
                        .accessibilityHidden(true)
                    }

                    VStack(spacing: 6) {
                        Text("Bring in your first app")
                            .font(.title2.bold())
                            .foregroundStyle(palette.primaryForeground)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Import an IPA from Files or browse trusted Store sources.", comment: "Concise onboarding subtitle on the empty Library screen.")
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryForeground)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 20)

                Button(action: onImportIPA) {
                    Label("Import IPA", systemImage: "square.and.arrow.down")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(palette.brandAccent)

                VelaGroupedCard(padding: 0) {
                    VStack(spacing: 0) {
                        EmptyStateQuickStartRow(
                            title: "Explore Store Sources",
                            subtitle: "Browse AltStore feeds and catalogs",
                            systemImage: "bag.fill",
                            badgeColor: palette.brandAccent,
                            palette: palette,
                            action: onBrowseStore
                        )
                        Divider().padding(.leading, 58)
                        EmptyStateQuickStartRow(
                            title: "Restore Encrypted Backup",
                            subtitle: "Recover apps and signing settings",
                            systemImage: "lock.doc.fill",
                            badgeColor: Color.indigo,
                            palette: palette,
                            action: onRestoreBackup
                        )
                    }
                }
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .background(palette.groupedBackground.ignoresSafeArea())
        .velaScrollEdgeFade()
    }
}

private struct EmptyStateQuickStartRow: View {
    let title: LocalizedStringResource
    let subtitle: LocalizedStringResource
    let systemImage: String
    let badgeColor: Color
    let palette: VelaPalette
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VelaSettingsIconBadge(systemImage: systemImage, color: badgeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.tertiaryForeground)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LibraryAccountAvatarButton: View {
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 32

    let palette: VelaPalette

    var body: some View {
        let size = min(avatarSize, 38)
        ZStack {
            Circle().fill(palette.brandAccent.gradient)
            Image(systemName: "person.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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
                ) { onOpenBannerTarget(banner.routeTarget) }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else if let removedTaskMessage {
            Section {
                VelaStatusBanner(verbatim: removedTaskMessage, tone: .neutral, actionTitle: "Dismiss", action: onDismissRemovedTask)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else if let lastError {
            Section {
                VelaStatusBanner(verbatim: lastError.userSummary, message: lastError.correctiveAction, tone: .critical, actionTitle: "Dismiss", action: onDismissError)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }
}

struct LibrarySlotNoticeRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let occupiedCount: Int
    let maxSlots: Int
    let statusLine: String
    let onManageSlots: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )
        let safeMax = max(maxSlots, 1)
        let isFull = occupiedCount >= safeMax
        let pillCount = min(safeMax, 6)
        let filledCount = min(occupiedCount, pillCount)
        let activeColor = isFull ? palette.foregroundColor(for: .attention) : palette.brandAccent

        Button(action: onManageSlots) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Device Slots", comment: "Compact summary title for active device app slots in Library.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryForeground)
                        Text(verbatim: "\(occupiedCount)/\(safeMax)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isFull ? activeColor : palette.secondaryForeground)
                    }

                    HStack(spacing: 5) {
                        ForEach(0..<pillCount, id: \.self) { index in
                            Capsule(style: .continuous)
                                .fill(index < filledCount ? activeColor : palette.subtleFill)
                                .frame(height: 6)
                        }
                    }
                    .accessibilityHidden(true)

                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.tertiaryForeground)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On device: \(occupiedCount) of \(safeMax) used. \(statusLine)")
        .accessibilityHint(Text("Manage Slots"))
    }
}

struct LibraryFilterStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var filterNS

    let availableFilters: [LibraryFilterScope]
    @Binding var selectedFilter: LibraryFilterScope

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(availableFilters) { scope in
                        VelaGlassChipButton(
                            scope.localizedTitle,
                            systemImage: scope.systemImageName,
                            isSelected: scope == selectedFilter
                        ) {
                            if reduceMotion {
                                selectedFilter = scope
                            } else {
                                withAnimation(.snappy(duration: 0.24)) { selectedFilter = scope }
                            }
                        }
                        .glassEffectID(scope.id, in: filterNS)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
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

    var systemImageName: String? {
        switch self {
        case .all: nil
        case .onDevice: "iphone"
        case .inVela: "sparkles"
        case .files: "doc"
        case .updates: "arrow.down.circle"
        }
    }
}
