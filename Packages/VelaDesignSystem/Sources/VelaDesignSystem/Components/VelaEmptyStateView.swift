import Foundation
import SwiftUI

/// Neutral empty and recovery state built on native `ContentUnavailableView`.
///
/// Supports first-launch empty states ("Bring in your first app"), filtered-out
/// searches, incompatible source results, and failed feeds with a quiet last-known
/// timestamp footnote and dedicated retry actions.
public struct VelaEmptyStateView<Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var descriptionSpacing: CGFloat = 8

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
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        ContentUnavailableView {
            Label {
                title
                    .foregroundStyle(palette.primaryForeground)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(palette.secondaryForeground)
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
