import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// User-selectable appearance override applied across every Vela scene, sheet,
/// popover, inspector, code surface, and failure state.
public enum VelaAppearanceMode: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    /// The SwiftUI `ColorScheme` override, or `nil` when following the system setting.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system:
            nil
        case .light:
            .light
        case .dark:
            .dark
        }
    }

    /// Localized title resolved from the design system's string catalog.
    public var displayName: LocalizedStringResource {
        switch self {
        case .system:
            LocalizedStringResource(
                "System",
                bundle: .atURL(Bundle.module.bundleURL),
                comment: "Appearance mode option matching the device system appearance."
            )
        case .light:
            LocalizedStringResource(
                "Light",
                bundle: .atURL(Bundle.module.bundleURL),
                comment: "Appearance mode option forcing light appearance."
            )
        case .dark:
            LocalizedStringResource(
                "Dark",
                bundle: .atURL(Bundle.module.bundleURL),
                comment: "Appearance mode option forcing dark appearance."
            )
        }
    }

    /// SF Symbol name paired with the appearance choice.
    public var symbolName: String {
        switch self {
        case .system:
            "circle.lefthalf.filled"
        case .light:
            "sun.max"
        case .dark:
            "moon"
        }
    }
}

/// Semantic tone for status tags, banners, and diagnostics.
///
/// Tone never conveys meaning through color alone; every Vela status component
/// pairs a tone with an explicit SF Symbol and written status copy.
public enum VelaStatusTone: String, Sendable, Codable, Hashable, CaseIterable {
    case neutral
    case positive
    case attention
    case critical

    /// Default SF Symbol paired with this tone when a caller does not specify one.
    public var defaultSymbolName: String {
        switch self {
        case .neutral:
            "info.circle"
        case .positive:
            "checkmark.circle.fill"
        case .attention:
            "exclamationmark.triangle.fill"
        case .critical:
            "xmark.octagon.fill"
        }
    }
}

/// Neutral Apple Liquid Glass color tokens for Vela.
///
/// Keeps scrolling surfaces calm and legible with zero blanket blue wash,
/// explicit Reduce Transparency opaque surfaces, and Increased Contrast borders.
public struct VelaPalette: Sendable, Equatable {
    public let canvasBackground: Color
    public let groupedBackground: Color
    public let groupedSurface: Color
    public let elevatedSurface: Color
    public let opaqueChromeSurface: Color
    public let hairlineSeparator: Color
    public let highContrastBorder: Color
    public let primaryForeground: Color
    public let secondaryForeground: Color
    public let tertiaryForeground: Color
    public let subtleFill: Color
    public let controlFill: Color
    public let codeSurface: Color
    public let userBubbleSurface: Color
    public let neutralAccent: Color
    public let positiveForeground: Color
    public let attentionForeground: Color
    public let criticalForeground: Color
    public let positiveSurfaceTint: Color
    public let attentionSurfaceTint: Color
    public let criticalSurfaceTint: Color

    public init(
        canvasBackground: Color,
        groupedBackground: Color,
        groupedSurface: Color,
        elevatedSurface: Color,
        opaqueChromeSurface: Color,
        hairlineSeparator: Color,
        highContrastBorder: Color,
        primaryForeground: Color,
        secondaryForeground: Color,
        tertiaryForeground: Color,
        subtleFill: Color,
        controlFill: Color,
        codeSurface: Color,
        userBubbleSurface: Color,
        neutralAccent: Color,
        positiveForeground: Color,
        attentionForeground: Color,
        criticalForeground: Color,
        positiveSurfaceTint: Color,
        attentionSurfaceTint: Color,
        criticalSurfaceTint: Color
    ) {
        self.canvasBackground = canvasBackground
        self.groupedBackground = groupedBackground
        self.groupedSurface = groupedSurface
        self.elevatedSurface = elevatedSurface
        self.opaqueChromeSurface = opaqueChromeSurface
        self.hairlineSeparator = hairlineSeparator
        self.highContrastBorder = highContrastBorder
        self.primaryForeground = primaryForeground
        self.secondaryForeground = secondaryForeground
        self.tertiaryForeground = tertiaryForeground
        self.subtleFill = subtleFill
        self.controlFill = controlFill
        self.codeSurface = codeSurface
        self.userBubbleSurface = userBubbleSurface
        self.neutralAccent = neutralAccent
        self.positiveForeground = positiveForeground
        self.attentionForeground = attentionForeground
        self.criticalForeground = criticalForeground
        self.positiveSurfaceTint = positiveSurfaceTint
        self.attentionSurfaceTint = attentionSurfaceTint
        self.criticalSurfaceTint = criticalSurfaceTint
    }

    /// Resolves semantic palette tokens for the active appearance, contrast,
    /// and transparency environment settings.
    public static func resolved(
        for colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        reduceTransparency: Bool = false
    ) -> VelaPalette {
        let isDark = colorScheme == .dark
        let isIncreased = contrast == .increased
        let tintOpacity = isIncreased ? (isDark ? 0.24 : 0.18) : (isDark ? 0.16 : 0.11)

        #if canImport(UIKit)
        let canvas = Color(uiColor: .systemBackground)
        let grouped = Color(uiColor: .systemGroupedBackground)
        let groupedCard = Color(uiColor: .secondarySystemGroupedBackground)
        let elevated = Color(uiColor: .tertiarySystemGroupedBackground)
        let opaqueChrome = reduceTransparency
            ? Color(uiColor: isDark ? .secondarySystemBackground : .systemBackground)
            : Color(uiColor: .secondarySystemBackground)
        let hairline = Color(uiColor: isIncreased ? .opaqueSeparator : .separator)
        let strongBorder = Color(uiColor: .opaqueSeparator)
        let primary = Color(uiColor: .label)
        let secondary = Color(uiColor: .secondaryLabel)
        let tertiary = Color(uiColor: .tertiaryLabel)
        let subtle = Color(uiColor: .tertiarySystemFill)
        let control = Color(uiColor: .secondarySystemFill)
        let code = Color(uiColor: isDark ? .tertiarySystemGroupedBackground : .secondarySystemBackground)
        let bubble = Color(uiColor: isDark ? .secondarySystemGroupedBackground : .tertiarySystemFill)
        #else
        let canvas = isDark
            ? Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1)
            : Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1)
        let grouped = isDark
            ? Color(.sRGB, red: 0.07, green: 0.07, blue: 0.078, opacity: 1)
            : Color(.sRGB, red: 0.949, green: 0.949, blue: 0.969, opacity: 1)
        let groupedCard = isDark
            ? Color(.sRGB, red: 0.11, green: 0.11, blue: 0.118, opacity: 1)
            : Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1)
        let elevated = isDark
            ? Color(.sRGB, red: 0.173, green: 0.173, blue: 0.18, opacity: 1)
            : Color(.sRGB, red: 0.969, green: 0.969, blue: 0.98, opacity: 1)
        let opaqueChrome = reduceTransparency ? groupedCard : elevated
        let hairline = isDark
            ? Color(.sRGB, white: 1.0, opacity: isIncreased ? 0.34 : 0.16)
            : Color(.sRGB, white: 0.0, opacity: isIncreased ? 0.28 : 0.12)
        let strongBorder = isDark
            ? Color(.sRGB, white: 1.0, opacity: 0.36)
            : Color(.sRGB, white: 0.0, opacity: 0.30)
        let primary = Color.primary
        let secondary = Color.secondary
        let tertiary = isDark
            ? Color(.sRGB, white: 1.0, opacity: 0.45)
            : Color(.sRGB, white: 0.0, opacity: 0.42)
        let subtle = isDark
            ? Color(.sRGB, white: 1.0, opacity: 0.10)
            : Color(.sRGB, white: 0.0, opacity: 0.06)
        let control = isDark
            ? Color(.sRGB, white: 1.0, opacity: 0.14)
            : Color(.sRGB, white: 0.0, opacity: 0.09)
        let code = elevated
        let bubble = groupedCard
        #endif

        // Restrained, high-legibility semantic status hues calibrated per scheme.
        let positive = isDark
            ? Color(.sRGB, red: 0.24, green: 0.84, blue: 0.45, opacity: 1)
            : Color(.sRGB, red: 0.11, green: 0.50, blue: 0.24, opacity: 1)
        let attention = isDark
            ? Color(.sRGB, red: 0.98, green: 0.69, blue: 0.22, opacity: 1)
            : Color(.sRGB, red: 0.64, green: 0.38, blue: 0.0, opacity: 1)
        let critical = isDark
            ? Color(.sRGB, red: 1.0, green: 0.41, blue: 0.38, opacity: 1)
            : Color(.sRGB, red: 0.76, green: 0.14, blue: 0.12, opacity: 1)

        return VelaPalette(
            canvasBackground: canvas,
            groupedBackground: grouped,
            groupedSurface: groupedCard,
            elevatedSurface: elevated,
            opaqueChromeSurface: opaqueChrome,
            hairlineSeparator: hairline,
            highContrastBorder: strongBorder,
            primaryForeground: primary,
            secondaryForeground: secondary,
            tertiaryForeground: tertiary,
            subtleFill: subtle,
            controlFill: control,
            codeSurface: code,
            userBubbleSurface: bubble,
            neutralAccent: primary,
            positiveForeground: positive,
            attentionForeground: attention,
            criticalForeground: critical,
            positiveSurfaceTint: positive.opacity(tintOpacity),
            attentionSurfaceTint: attention.opacity(tintOpacity),
            criticalSurfaceTint: critical.opacity(tintOpacity)
        )
    }

    /// Adaptive semantic foreground color for a status tone.
    public func foregroundColor(for tone: VelaStatusTone) -> Color {
        switch tone {
        case .neutral:
            secondaryForeground
        case .positive:
            positiveForeground
        case .attention:
            attentionForeground
        case .critical:
            criticalForeground
        }
    }

    /// Restrained tinted surface fill behind a status badge or banner icon.
    public func surfaceTint(for tone: VelaStatusTone) -> Color {
        switch tone {
        case .neutral:
            subtleFill
        case .positive:
            positiveSurfaceTint
        case .attention:
            attentionSurfaceTint
        case .critical:
            criticalSurfaceTint
        }
    }

    /// Border color matching current contrast requirements.
    public func borderColor(for contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? highContrastBorder : hairlineSeparator
    }

    /// Border stroke width tuned for standard vs. Increased Contrast.
    public func borderLineWidth(for contrast: ColorSchemeContrast) -> CGFloat {
        contrast == .increased ? 1.0 : 0.5
    }
}

extension EnvironmentValues {
    /// Active Vela appearance override (`.system` by default).
    @Entry public var velaAppearanceMode: VelaAppearanceMode = .system

    /// Optional contrast-checked app-artwork tint scoped to an app header or badge.
    @Entry public var velaArtworkTint: Color? = nil
}
