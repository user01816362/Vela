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

    public init(_ value: String, font: Font = .footnote, isSelectable: Bool = true, lineLimit: Int? = nil) {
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

        if isSelectable { base.textSelection(.enabled) } else { base.textSelection(.disabled) }
    }
}

/// Key-value detail row that renders horizontally when space permits and stacks
/// vertically at narrow widths or Accessibility Dynamic Type sizes.
public struct AdaptiveDetailRow<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var horizontalSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var verticalSpacing: CGFloat = 4

    private let title: Text
    private let subtitle: Text?
    private let trailing: Trailing

    public init(_ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
        self.trailing = trailing()
    }

    public init(verbatim title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = Text(verbatim: title)
        self.subtitle = subtitle.map { Text(verbatim: $0) }
        self.trailing = trailing()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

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
            trailing.multilineTextAlignment(.trailing)
        }
    }

    private func stackedLayout(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: verticalSpacing) {
            labelColumn(palette: palette)
            trailing.multilineTextAlignment(.leading)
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
    init(_ title: LocalizedStringResource, value: LocalizedStringResource, subtitle: LocalizedStringResource? = nil) {
        self.init(title, subtitle: subtitle) { Text(value).font(.subheadline).foregroundStyle(.secondary) }
    }

    init(_ title: LocalizedStringResource, verbatimValue: String, subtitle: LocalizedStringResource? = nil) {
        self.init(title, subtitle: subtitle) { Text(verbatim: verbatimValue).font(.subheadline).foregroundStyle(.secondary) }
    }

    init(verbatim title: String, verbatimValue: String, subtitle: String? = nil) {
        self.init(verbatim: title, subtitle: subtitle) { Text(verbatim: verbatimValue).font(.subheadline).foregroundStyle(.secondary) }
    }
}

public extension AdaptiveDetailRow where Trailing == LTRIsolatedText {
    init(_ title: LocalizedStringResource, technicalValue: String, subtitle: LocalizedStringResource? = nil) {
        self.init(title, subtitle: subtitle) { LTRIsolatedText(technicalValue) }
    }
}

/// Base point presets for `VelaAppIconBadge`, scaled proportionally with Dynamic Type.
public enum VelaAppIconSize: Sendable, Equatable, Hashable {
    case compact
    case row
    case card
    case header
    case custom(CGFloat)

    public var basePoints: CGFloat {
        switch self {
        case .compact: 36
        case .row: 56
        case .card: 64
        case .header: 100
        case .custom(let points): max(points, 20)
        }
    }
}

/// Displays an app's real icon image or a rich deterministic gradient monogram
/// inside an Apple-authentic continuous squircle (`0.2237` ratio) with a `0.5pt`
/// anti-bleed specular hairline and soft hero ambient shadow.
public struct VelaAppIconBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @ScaledMetric private var iconDimension: CGFloat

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
            appName: appName, image: image, artworkColor: VelaRGBColor(hex: artworkHex),
            size: size, accessibilityLabel: accessibilityLabel
        )
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let shape = RoundedRectangle(cornerRadius: iconDimension * 0.2237, style: .continuous)
        let borderColor: Color = colorSchemeContrast == .increased
            ? palette.highContrastBorder
            : (palette.isDark ? Color(.sRGB, white: 1.0, opacity: 0.14) : Color(.sRGB, white: 0.0, opacity: 0.08))
        let borderWidth: CGFloat = colorSchemeContrast == .increased ? 1.0 : 0.5
        let heroShadowColor: Color = showsHeroShadow
            ? Color(.sRGB, white: 0.0, opacity: palette.isDark ? 0.35 : 0.14)
            : .clear

        ZStack {
            if let image {
                image.resizable().scaledToFill()
            } else {
                monogramGradient
                Text(verbatim: monogramText)
                    .font(monogramFont)
                    .fontDesign(.rounded)
                    .foregroundStyle(Color.white)
                    .shadow(color: Color(.sRGB, white: 0.0, opacity: 0.18), radius: 2, x: 0, y: 1)
            }
        }
        .frame(width: iconDimension, height: iconDimension)
        .clipShape(shape)
        .overlay { shape.strokeBorder(borderColor, lineWidth: borderWidth) }
        .shadow(color: heroShadowColor, radius: 12, x: 0, y: 6)
        .accessibilityHidden(accessibilityLabel == nil)
        .accessibilityLabel(accessibilityLabel.map { Text($0) } ?? Text(verbatim: appName))
    }

    private var showsHeroShadow: Bool {
        switch size {
        case .header: true
        case .custom(let points): points >= 80
        case .compact, .row, .card: false
        }
    }

    private var monogramText: String {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased(with: locale)
    }

    private var monogramFont: Font {
        switch size {
        case .compact: .subheadline.weight(.bold)
        case .row: .title3.weight(.bold)
        case .card: .title2.weight(.bold)
        case .header: .largeTitle.weight(.bold)
        case .custom(let points):
            points >= 80 ? .largeTitle.weight(.bold) : (points >= 56 ? .title3.weight(.bold) : .subheadline.weight(.bold))
        }
    }

    private var monogramGradient: LinearGradient {
        let pair = Self.gradientPair(for: appName, artworkColor: artworkColor)
        return LinearGradient(colors: [pair.top, pair.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func gradientPair(for appName: String, artworkColor: VelaRGBColor?) -> (top: Color, bottom: Color) {
        if let rgb = artworkColor, rgb.chroma >= 0.14 {
            let top = VelaRGBColor(
                red: rgb.red + (1.0 - rgb.red) * 0.16,
                green: rgb.green + (1.0 - rgb.green) * 0.16,
                blue: rgb.blue + (1.0 - rgb.blue) * 0.16
            ).swiftUIColor
            let bottom = VelaRGBColor(red: rgb.red * 0.72, green: rgb.green * 0.72, blue: rgb.blue * 0.72).swiftUIColor
            return (top, bottom)
        }

        let presets: [(Color, Color)] = [
            (Color(.sRGB, red: 0.12, green: 0.53, blue: 1.00, opacity: 1), Color(.sRGB, red: 0.00, green: 0.32, blue: 0.80, opacity: 1)),
            (Color(.sRGB, red: 0.43, green: 0.42, blue: 1.00, opacity: 1), Color(.sRGB, red: 0.24, green: 0.21, blue: 0.78, opacity: 1)),
            (Color(.sRGB, red: 0.09, green: 0.72, blue: 0.72, opacity: 1), Color(.sRGB, red: 0.04, green: 0.48, blue: 0.54, opacity: 1)),
            (Color(.sRGB, red: 1.00, green: 0.48, blue: 0.35, opacity: 1), Color(.sRGB, red: 0.85, green: 0.24, blue: 0.31, opacity: 1)),
            (Color(.sRGB, red: 0.13, green: 0.77, blue: 0.49, opacity: 1), Color(.sRGB, red: 0.05, green: 0.54, blue: 0.35, opacity: 1)),
            (Color(.sRGB, red: 0.69, green: 0.36, blue: 1.00, opacity: 1), Color(.sRGB, red: 0.45, green: 0.16, blue: 0.78, opacity: 1))
        ]
        var hash: UInt64 = 14_695_981_039_346_656_037
        for scalar in appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 1_099_511_628_211
        }
        return presets[Int(hash % UInt64(presets.count))]
    }
}
