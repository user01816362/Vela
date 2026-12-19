import Foundation
import SwiftUI

/// Authentic Apple Settings `30x30pt` continuous squircle icon badge with a
/// subtle top-to-bottom gradient fill and crisp centered white SF Symbol.
public struct VelaSettingsIconBadge: View {
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 30

    private let systemImage: String
    private let color: Color

    public init(systemImage: String, color: Color) {
        self.systemImage = systemImage
        self.color = color
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: badgeSize * 0.25, style: .continuous)

        ZStack {
            shape.fill(color.gradient)
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: badgeSize, height: badgeSize)
        .accessibilityHidden(true)
    }
}

/// Edge-to-edge ambient artwork color wash fading smoothly into the grouped
/// canvas below, calibrated for Light, Dark, and OLED Black modes with iOS 27
/// `.backgroundExtensionEffect()`.
public struct VelaHeroBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let accentColor: Color?
    private let height: CGFloat

    public init(accentColor: Color? = nil, height: CGFloat = 240) {
        self.accentColor = accentColor
        self.height = height
    }

    public init(artworkColor: VelaRGBColor?, height: CGFloat = 240) {
        self.accentColor = artworkColor?.swiftUIColor
        self.height = height
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let wash = accentColor ?? palette.brandAccent
        let topOpacity: Double = palette.isOLEDBlack ? 0.26 : (palette.isDark ? 0.30 : 0.16)
        let radialOpacity: Double = palette.isOLEDBlack ? 0.18 : (palette.isDark ? 0.22 : 0.12)

        ZStack {
            LinearGradient(
                stops: [
                    .init(color: wash.opacity(topOpacity), location: 0.0),
                    .init(color: wash.opacity(topOpacity * 0.42), location: 0.52),
                    .init(color: palette.groupedBackground, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if !reduceTransparency {
                RadialGradient(
                    colors: [wash.opacity(radialOpacity), .clear],
                    center: UnitPoint(x: 0.5, y: 0.16),
                    startRadius: 12,
                    endRadius: height * 0.95
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .backgroundExtensionEffect()
        .accessibilityHidden(true)
    }
}

/// Apple App Store–style horizontal scrollable info strip bounded by crisp
/// `0.5pt` hairline dividers.
public struct VelaMetricRibbon<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var verticalPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var horizontalPadding: CGFloat = 16

    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let dividerColor = palette.borderColor(for: colorSchemeContrast)
        let dividerHeight = palette.borderLineWidth(for: colorSchemeContrast)

        VStack(spacing: 0) {
            Rectangle().fill(dividerColor).frame(height: dividerHeight)
            ScrollView(.horizontal) {
                HStack(alignment: .center, spacing: 0) { content }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
            }
            .scrollIndicators(.hidden)
            Rectangle().fill(dividerColor).frame(height: dividerHeight)
        }
    }
}

/// Single metric column inside `VelaMetricRibbon`, rendering an eyebrow label,
/// monospaced primary value (or symbol), footnote, and optional `28pt` vertical
/// divider as one combined accessibility element.
public struct VelaMetricColumn: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var horizontalPadding: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var dividerHeight: CGFloat = 28

    private let eyebrow: Text
    private let value: Text
    private let footnote: Text?
    private let systemImage: String?
    private let showsDivider: Bool

    public init(
        eyebrow: LocalizedStringResource,
        value: LocalizedStringResource,
        footnote: LocalizedStringResource? = nil,
        systemImage: String? = nil,
        showsDivider: Bool = true
    ) {
        self.eyebrow = Text(eyebrow)
        self.value = Text(value)
        self.footnote = footnote.map { Text($0) }
        self.systemImage = systemImage
        self.showsDivider = showsDivider
    }

    public init(
        eyebrow: LocalizedStringResource,
        verbatimValue: String,
        footnote: LocalizedStringResource? = nil,
        systemImage: String? = nil,
        showsDivider: Bool = true
    ) {
        self.eyebrow = Text(eyebrow)
        self.value = Text(verbatim: verbatimValue)
        self.footnote = footnote.map { Text($0) }
        self.systemImage = systemImage
        self.showsDivider = showsDivider
    }

    public init(
        verbatimEyebrow: String,
        verbatimValue: String,
        verbatimFootnote: String? = nil,
        systemImage: String? = nil,
        showsDivider: Bool = true
    ) {
        self.eyebrow = Text(verbatim: verbatimEyebrow)
        self.value = Text(verbatim: verbatimValue)
        self.footnote = verbatimFootnote.map { Text(verbatim: $0) }
        self.systemImage = systemImage
        self.showsDivider = showsDivider
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .center, spacing: 3) {
                eyebrow
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryForeground)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryForeground)
                            .accessibilityHidden(true)
                    }
                    value
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryForeground)
                        .lineLimit(1)
                }

                if let footnote {
                    footnote
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryForeground)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .accessibilityElement(children: .combine)

            if showsDivider {
                Rectangle()
                    .fill(palette.borderColor(for: colorSchemeContrast))
                    .frame(width: palette.borderLineWidth(for: colorSchemeContrast), height: dividerHeight)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Alias for `VelaMetricColumn` used inside `VelaMetricRibbon`.
public typealias VelaMetricRibbonItem = VelaMetricColumn

/// Interactive iOS 27 Liquid Glass capsule filter chip (`GlassEffectContainer`
/// compatible) with opaque Reduce Transparency fallback and crisp selection state.
public struct VelaGlassChipButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .subheadline) private var horizontalPadding: CGFloat = 14

    private let title: Text
    private let systemImage: String?
    private let isSelected: Bool
    private let tint: Color?
    private let action: @MainActor () -> Void

    public init(
        _ title: LocalizedStringResource,
        systemImage: String? = nil,
        isSelected: Bool,
        tint: Color? = nil,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = Text(title)
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.tint = tint
        self.action = action
    }

    public init(
        verbatim title: String,
        systemImage: String? = nil,
        isSelected: Bool,
        tint: Color? = nil,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.tint = tint
        self.action = action
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let activeTint = tint ?? palette.brandAccent
        let shape = Capsule(style: .continuous)
        let activeGlass: Glass = isSelected ? .regular.tint(activeTint).interactive() : .regular.interactive()
        let showsStroke = reduceTransparency || colorSchemeContrast == .increased

        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                title
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.white : palette.primaryForeground)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: 34)
            .background {
                if reduceTransparency {
                    shape.fill(isSelected ? activeTint : palette.opaqueChromeSurface)
                }
            }
            .overlay {
                shape.strokeBorder(
                    showsStroke ? (isSelected ? activeTint : palette.borderColor(for: colorSchemeContrast)) : .clear,
                    lineWidth: showsStroke ? palette.borderLineWidth(for: colorSchemeContrast) : 0.0
                )
            }
            .glassEffect(reduceTransparency ? .identity : activeGlass, in: shape)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            if let systemImage {
                Label { title } icon: { Image(systemName: systemImage) }
            } else {
                title
            }
        }
    }
}
