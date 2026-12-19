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
    case oledBlack

    public var id: String { rawValue }

    /// The SwiftUI `ColorScheme` override, or `nil` when following the system setting.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .oledBlack: .dark
        }
    }

    /// Alias matching SwiftUI's `preferredColorScheme(_:)` modifier.
    public var preferredColorScheme: ColorScheme? { colorScheme }

    /// Whether this mode requests true-black OLED dark surfaces.
    public var isOLEDBlack: Bool { self == .oledBlack }

    /// Localized title resolved from the design system's string catalog.
    public var displayName: LocalizedStringResource {
        let bundle = LocalizedStringResource.BundleDescription.atURL(Bundle.module.bundleURL)
        switch self {
        case .system:
            return LocalizedStringResource("System", bundle: bundle, comment: "Appearance mode option matching the device system appearance.")
        case .light:
            return LocalizedStringResource("Light", bundle: bundle, comment: "Appearance mode option forcing light appearance.")
        case .dark:
            return LocalizedStringResource("Dark", bundle: bundle, comment: "Appearance mode option forcing dark appearance.")
        case .oledBlack:
            return LocalizedStringResource("OLED Black", bundle: bundle, comment: "Appearance mode option forcing true-black OLED dark appearance.")
        }
    }

    /// SF Symbol name paired with the appearance choice.
    public var symbolName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        case .oledBlack: "moon.stars.fill"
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
        case .neutral: "info.circle"
        case .positive: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }
}

/// Apple Liquid Glass color tokens for Vela with signature Vela Sapphire accent,
/// true-black OLED dark calibration, explicit Reduce Transparency opaque surfaces,
/// and Increased Contrast boundaries.
public struct VelaPalette: Sendable, Equatable {
    /// Signature Vela Sapphire accent sRGB tokens (WCAG AA/AAA verified).
    public static let brandAccentLightRGB = VelaRGBColor(red: 0.000, green: 0.439, blue: 0.953)
    public static let brandAccentLightIncreasedRGB = VelaRGBColor(red: 0.000, green: 0.314, blue: 0.722)
    public static let brandAccentDarkRGB = VelaRGBColor(red: 0.251, green: 0.588, blue: 1.000)
    public static let brandAccentDarkIncreasedRGB = VelaRGBColor(red: 0.412, green: 0.694, blue: 1.000)

    /// Reference sRGB values for true-black OLED surfaces and labels (WCAG AA/AAA verified).
    public static let oledCanvasRGB = VelaRGBColor(red: 0.0, green: 0.0, blue: 0.0)
    public static let oledPrimarySurfaceRGB = VelaRGBColor(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 20.0 / 255.0)
    public static let oledSecondarySurfaceRGB = VelaRGBColor(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 32.0 / 255.0)
    public static let oledPrimaryForegroundRGB = VelaRGBColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let oledSecondaryForegroundRGB = VelaRGBColor(red: 0.72, green: 0.72, blue: 0.72)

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
    public let isOLEDBlack: Bool
    public let isDark: Bool

    /// Signature Vela Sapphire brand accent alias for `neutralAccent`.
    public var brandAccent: Color { neutralAccent }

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
        criticalSurfaceTint: Color,
        isOLEDBlack: Bool = false,
        isDark: Bool = false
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
        self.isOLEDBlack = isOLEDBlack
        self.isDark = isDark
    }

    /// Convenience factory resolving tokens for a color scheme and explicit `VelaAppearanceMode`.
    public static func resolved(
        for colorScheme: ColorScheme,
        mode: VelaAppearanceMode,
        contrast: ColorSchemeContrast = .standard,
        reduceTransparency: Bool = false
    ) -> VelaPalette {
        resolved(
            for: mode.colorScheme ?? colorScheme,
            contrast: contrast,
            reduceTransparency: reduceTransparency,
            oledBlack: mode == .oledBlack
        )
    }

    /// Convenience alias matching `palette(for:mode:)`.
    public static func palette(for colorScheme: ColorScheme, mode: VelaAppearanceMode) -> VelaPalette {
        resolved(for: colorScheme, mode: mode)
    }

    /// Convenience alias matching `palette(for:oledBlack:)`.
    public static func palette(for colorScheme: ColorScheme, oledBlack: Bool = false) -> VelaPalette {
        resolved(for: colorScheme, oledBlack: oledBlack)
    }

    /// Resolves semantic palette tokens for the active appearance, contrast,
    /// transparency, and optional true-black OLED setting.
    public static func resolved(
        for colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        reduceTransparency: Bool = false,
        oledBlack: Bool = false
    ) -> VelaPalette {
        let isDark = colorScheme == .dark
        let isOLED = oledBlack && isDark
        let isIncreased = contrast == .increased
        let tintOpacity = isIncreased ? (isDark ? 0.24 : 0.18) : (isDark ? 0.16 : 0.11)

        let canvas: Color, grouped: Color, groupedCard: Color, elevated: Color, opaqueChrome: Color
        let hairline: Color, strongBorder: Color, primary: Color, secondary: Color, tertiary: Color
        let subtle: Color, control: Color, code: Color, bubble: Color

        if isOLED {
            canvas = oledCanvasRGB.swiftUIColor
            grouped = oledCanvasRGB.swiftUIColor
            groupedCard = oledPrimarySurfaceRGB.swiftUIColor
            elevated = oledSecondarySurfaceRGB.swiftUIColor
            opaqueChrome = reduceTransparency ? groupedCard : elevated
            hairline = Color(.sRGB, white: 1.0, opacity: isIncreased ? 0.28 : 0.10)
            strongBorder = Color(.sRGB, white: 1.0, opacity: 0.36)
            primary = oledPrimaryForegroundRGB.swiftUIColor
            secondary = oledSecondaryForegroundRGB.swiftUIColor
            tertiary = Color(.sRGB, white: 1.0, opacity: 0.48)
            subtle = Color(.sRGB, white: 1.0, opacity: 0.08)
            control = oledSecondarySurfaceRGB.swiftUIColor
            code = elevated
            bubble = groupedCard
        } else {
            #if canImport(UIKit)
            canvas = Color(uiColor: .systemBackground)
            grouped = Color(uiColor: .systemGroupedBackground)
            groupedCard = Color(uiColor: .secondarySystemGroupedBackground)
            elevated = Color(uiColor: .tertiarySystemGroupedBackground)
            opaqueChrome = reduceTransparency
                ? Color(uiColor: isDark ? .secondarySystemBackground : .systemBackground)
                : Color(uiColor: .secondarySystemBackground)
            hairline = Color(uiColor: isIncreased ? .opaqueSeparator : .separator)
            strongBorder = Color(uiColor: .opaqueSeparator)
            primary = Color(uiColor: .label)
            secondary = Color(uiColor: .secondaryLabel)
            tertiary = Color(uiColor: .tertiaryLabel)
            subtle = Color(uiColor: .tertiarySystemFill)
            control = Color(uiColor: .secondarySystemFill)
            code = Color(uiColor: isDark ? .tertiarySystemGroupedBackground : .secondarySystemBackground)
            bubble = Color(uiColor: isDark ? .secondarySystemGroupedBackground : .tertiarySystemFill)
            #else
            canvas = isDark ? Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1) : Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1)
            grouped = isDark ? Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1) : Color(.sRGB, red: 0.949, green: 0.949, blue: 0.969, opacity: 1)
            groupedCard = isDark ? Color(.sRGB, red: 0.11, green: 0.11, blue: 0.118, opacity: 1) : Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1)
            elevated = isDark ? Color(.sRGB, red: 0.173, green: 0.173, blue: 0.18, opacity: 1) : Color(.sRGB, red: 0.969, green: 0.969, blue: 0.98, opacity: 1)
            opaqueChrome = reduceTransparency ? groupedCard : elevated
            hairline = isDark ? Color(.sRGB, white: 1.0, opacity: isIncreased ? 0.34 : 0.14) : Color(.sRGB, white: 0.0, opacity: isIncreased ? 0.28 : 0.12)
            strongBorder = isDark ? Color(.sRGB, white: 1.0, opacity: 0.36) : Color(.sRGB, white: 0.0, opacity: 0.30)
            primary = Color.primary
            secondary = Color.secondary
            tertiary = isDark ? Color(.sRGB, white: 1.0, opacity: 0.45) : Color(.sRGB, white: 0.0, opacity: 0.42)
            subtle = isDark ? Color(.sRGB, white: 1.0, opacity: 0.10) : Color(.sRGB, white: 0.0, opacity: 0.06)
            control = isDark ? Color(.sRGB, white: 1.0, opacity: 0.14) : Color(.sRGB, white: 0.0, opacity: 0.09)
            code = elevated
            bubble = groupedCard
            #endif
        }

        let accent: Color = if isDark {
            (isIncreased ? brandAccentDarkIncreasedRGB : brandAccentDarkRGB).swiftUIColor
        } else {
            (isIncreased ? brandAccentLightIncreasedRGB : brandAccentLightRGB).swiftUIColor
        }

        // Restrained, high-legibility semantic status hues calibrated per scheme.
        let positive = isDark ? Color(.sRGB, red: 0.24, green: 0.84, blue: 0.45, opacity: 1) : Color(.sRGB, red: 0.11, green: 0.50, blue: 0.24, opacity: 1)
        let attention = isDark ? Color(.sRGB, red: 0.98, green: 0.69, blue: 0.22, opacity: 1) : Color(.sRGB, red: 0.64, green: 0.38, blue: 0.0, opacity: 1)
        let critical = isDark ? Color(.sRGB, red: 1.0, green: 0.41, blue: 0.38, opacity: 1) : Color(.sRGB, red: 0.76, green: 0.14, blue: 0.12, opacity: 1)

        return VelaPalette(
            canvasBackground: canvas, groupedBackground: grouped, groupedSurface: groupedCard,
            elevatedSurface: elevated, opaqueChromeSurface: opaqueChrome, hairlineSeparator: hairline,
            highContrastBorder: strongBorder, primaryForeground: primary, secondaryForeground: secondary,
            tertiaryForeground: tertiary, subtleFill: subtle, controlFill: control,
            codeSurface: code, userBubbleSurface: bubble, neutralAccent: accent,
            positiveForeground: positive, attentionForeground: attention, criticalForeground: critical,
            positiveSurfaceTint: positive.opacity(tintOpacity), attentionSurfaceTint: attention.opacity(tintOpacity),
            criticalSurfaceTint: critical.opacity(tintOpacity), isOLEDBlack: isOLED, isDark: isDark
        )
    }

    /// Adaptive semantic foreground color for a status tone.
    public func foregroundColor(for tone: VelaStatusTone) -> Color {
        switch tone {
        case .neutral: secondaryForeground
        case .positive: positiveForeground
        case .attention: attentionForeground
        case .critical: criticalForeground
        }
    }

    /// Restrained tinted surface fill behind a status badge or banner icon.
    public func surfaceTint(for tone: VelaStatusTone) -> Color {
        switch tone {
        case .neutral: subtleFill
        case .positive: positiveSurfaceTint
        case .attention: attentionSurfaceTint
        case .critical: criticalSurfaceTint
        }
    }

    /// Card edge stroke: borderless in Light standard contrast, subtle specular
    /// hairline in Dark/OLED, and explicit high-contrast border in Increased Contrast.
    public func cardBorderColor(for contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased {
            return highContrastBorder
        }
        return isDark ? Color(.sRGB, white: 1.0, opacity: 0.08) : .clear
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
