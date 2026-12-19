import Foundation
import SwiftUI

/// Welcoming empty and recovery state built on native `ContentUnavailableView`.
///
/// Renders the leading symbol inside a luminous soft brand-tinted badge while
/// supporting first-launch empty states, filtered-out searches, incompatible
/// source results, and failed feeds with a quiet footnote and retry actions.
public struct VelaEmptyStateView<Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var descriptionSpacing: CGFloat = 8
    @ScaledMetric(relativeTo: .title) private var badgeDimension: CGFloat = 64

    private let title: Text
    private let systemImage: String
    private let description: Text?
    private let footnote: Text?
    private let actions: Actions

    public init(
        _ title: LocalizedStringResource,
        systemImage: String,
        description: LocalizedStringResource? = nil,
        footnote: LocalizedStringResource? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = Text(title)
        self.systemImage = systemImage
        self.description = description.map { Text($0) }
        self.footnote = footnote.map { Text($0) }
        self.actions = actions()
    }

    public init(
        verbatim title: String,
        systemImage: String,
        description: String? = nil,
        footnote: String? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
        self.description = description.map { Text(verbatim: $0) }
        self.footnote = footnote.map { Text(verbatim: $0) }
        self.actions = actions()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let badgeShape = RoundedRectangle(cornerRadius: badgeDimension * 0.28, style: .continuous)

        ContentUnavailableView {
            VStack(spacing: 14) {
                ZStack {
                    badgeShape
                        .fill(palette.brandAccent.opacity(palette.isDark ? 0.18 : 0.14))
                    badgeShape
                        .strokeBorder(
                            palette.brandAccent.opacity(colorSchemeContrast == .increased ? 0.65 : 0.20),
                            lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
                        )
                    Image(systemName: systemImage)
                        .font(.title.weight(.semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(palette.brandAccent)
                }
                .frame(width: badgeDimension, height: badgeDimension)
                .accessibilityHidden(true)

                title
                    .foregroundStyle(palette.primaryForeground)
            }
        } description: {
            if description != nil || footnote != nil {
                VStack(spacing: descriptionSpacing) {
                    if let description {
                        description
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let footnote {
                        footnote
                            .font(.footnote)
                            .foregroundStyle(palette.tertiaryForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } actions: {
            actions
        }
    }
}

public extension VelaEmptyStateView where Actions == EmptyView {
    init(
        _ title: LocalizedStringResource,
        systemImage: String,
        description: LocalizedStringResource? = nil,
        footnote: LocalizedStringResource? = nil
    ) {
        self.init(
            title,
            systemImage: systemImage,
            description: description,
            footnote: footnote
        ) {
            EmptyView()
        }
    }

    init(
        verbatim title: String,
        systemImage: String,
        description: String? = nil,
        footnote: String? = nil
    ) {
        self.init(
            verbatim: title,
            systemImage: systemImage,
            description: description,
            footnote: footnote
        ) {
            EmptyView()
        }
    }
}
