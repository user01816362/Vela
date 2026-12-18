import Foundation
import SwiftUI

/// Renders technical tokens (bundle identifiers, SHA-256 digests, URLs, version
/// pairs, entitlements, and code snippets) left-to-right in a scalable monospace
/// font so they remain readable inside Arabic RTL layouts.
public struct LTRIsolatedText: View {
    private let value: String
    private let font: Font
    private let isSelectable: Bool
    private let lineLimit: Int?

    public init(
        _ value: String,
        font: Font = .footnote,
        isSelectable: Bool = true,
        lineLimit: Int? = nil
    ) {
        self.value = value
        self.font = font
        self.isSelectable = isSelectable
        self.lineLimit = lineLimit
    }

    public var body: some View {
        let base = Text(verbatim: value)
            .font(font.monospaced())
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: lineLimit == nil)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(Text(verbatim: value))

        if isSelectable {
            base.textSelection(.enabled)
        } else {
            base.textSelection(.disabled)
        }
    }
}

/// Key-value detail row that renders horizontally when space permits and stacks
/// vertically at narrow widths or Accessibility Dynamic Type sizes so critical
/// copy never truncates.
public struct AdaptiveDetailRow<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var horizontalSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var verticalSpacing: CGFloat = 4

    private let title: Text
    private let subtitle: Text?
    private let trailing: Trailing

    public init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
        self.trailing = trailing()
    }

    public init(
        verbatim title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = Text(verbatim: title)
        self.subtitle = subtitle.map { Text(verbatim: $0) }
        self.trailing = trailing()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stackedLayout(palette: palette)
            } else {
                ViewThatFits(in: .horizontal) {
                    inlineLayout(palette: palette)
                    stackedLayout(palette: palette)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inlineLayout(palette: VelaPalette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: horizontalSpacing) {
            labelColumn(palette: palette)
            Spacer(minLength: horizontalSpacing)
            trailing
                .multilineTextAlignment(.trailing)
        }
    }

    private func stackedLayout(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: verticalSpacing) {
            labelColumn(palette: palette)
            trailing
                .multilineTextAlignment(.leading)
        }
    }

    private func labelColumn(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title
                .font(.subheadline)
                .foregroundStyle(palette.primaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle {
                subtitle
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
    }
}

public extension AdaptiveDetailRow where Trailing == Text {
    init(
        _ title: LocalizedStringResource,
        value: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil
    ) {
        self.init(title, subtitle: subtitle) {
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    init(
        _ title: LocalizedStringResource,
        verbatimValue: String,
        subtitle: LocalizedStringResource? = nil
    ) {
        self.init(title, subtitle: subtitle) {
            Text(verbatim: verbatimValue)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    init(
        verbatim title: String,
        verbatimValue: String,
        subtitle: String? = nil
    ) {
        self.init(verbatim: title, subtitle: subtitle) {
            Text(verbatim: verbatimValue)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

public extension AdaptiveDetailRow where Trailing == LTRIsolatedText {
    init(
        _ title: LocalizedStringResource,
        technicalValue: String,
        subtitle: LocalizedStringResource? = nil
    ) {
        self.init(title, subtitle: subtitle) {
            LTRIsolatedText(technicalValue)
        }
    }
}

/// Base point presets for `VelaAppIconBadge`, scaled proportionally with Dynamic Type.
public enum VelaAppIconSize: Sendable, Equatable, Hashable {
    case compact
    case row
    case header
    case custom(CGFloat)

    public var basePoints: CGFloat {
        switch self {
        case .compact:
            32
        case .row:
            44
        case .header:
            64
        case .custom(let points):
            max(points, 20)
        }
    }
}

/// Displays an app's real icon image or a clean neutral monogram placeholder
/// framed by a contrast-checked artwork tint ring.
public struct VelaAppIconBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .body) private var iconDimension: CGFloat

    private let appName: String
    private let image: Image?
    private let artworkColor: VelaRGBColor?
    private let size: VelaAppIconSize
    private let accessibilityLabel: LocalizedStringResource?

    public init(
        appName: String,
        image: Image? = nil,
        artworkColor: VelaRGBColor? = nil,
        size: VelaAppIconSize = .row,
        accessibilityLabel: LocalizedStringResource? = nil
    ) {
        self.appName = appName
        self.image = image
        self.artworkColor = artworkColor
        self.size = size
        self.accessibilityLabel = accessibilityLabel
        self._iconDimension = ScaledMetric(wrappedValue: size.basePoints, relativeTo: .body)
    }

    public init(
        appName: String,
        image: Image? = nil,
        artworkHex: String,
        size: VelaAppIconSize = .row,
        accessibilityLabel: LocalizedStringResource? = nil
    ) {
        self.init(
            appName: appName,
            image: image,
            artworkColor: VelaRGBColor(hex: artworkHex),
            size: size,
            accessibilityLabel: accessibilityLabel
        )
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let resolvedTint = ArtworkTintResolver().resolve(
            artworkColor: artworkColor,
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            minimumContrastRatio: colorSchemeContrast == .increased
                ? ArtworkTintResolver.standardMinimumContrast
                : ArtworkTintResolver.graphicalMinimumContrast
        )
        let shape = RoundedRectangle(cornerRadius: iconDimension * 0.225, style: .continuous)
        let ringColor = resolvedTint.usedFallback
            ? palette.borderColor(for: colorSchemeContrast)
            : resolvedTint.color
        let ringWidth: CGFloat = resolvedTint.usedFallback
            ? palette.borderLineWidth(for: colorSchemeContrast)
            : (colorSchemeContrast == .increased ? 1.5 : 1.0)

        ZStack {
            if let image {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                palette.subtleFill
                Text(verbatim: monogramText)
                    .font(monogramFont)
                    .foregroundStyle(
                        resolvedTint.usedFallback ? palette.primaryForeground : resolvedTint.color
                    )
            }
        }
        .frame(width: iconDimension, height: iconDimension)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(ringColor, lineWidth: ringWidth)
        }
        .accessibilityHidden(accessibilityLabel == nil)
        .accessibilityLabel(accessibilityLabel.map { Text($0) } ?? Text(verbatim: appName))
    }

    private var monogramText: String {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased(with: locale)
    }

    private var monogramFont: Font {
        switch size {
        case .compact:
            .subheadline.weight(.semibold)
        case .row:
            .headline.weight(.semibold)
        case .header:
            .title2.weight(.semibold)
        case .custom(let points):
            points >= 56 ? .title2.weight(.semibold) : .headline.weight(.semibold)
        }
    }
}
