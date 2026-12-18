import Foundation
import SwiftUI

/// Platform-independent sRGB color value used for WCAG luminance and contrast math.
public struct VelaRGBColor: Sendable, Equatable, Hashable, Codable {
    public let red: Double
    public let green: Double
    public let blue: Double

    /// Creates an sRGB color with channels clamped to `0...1`.
    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0.0), 1.0)
        self.green = min(max(green, 0.0), 1.0)
        self.blue = min(max(blue, 0.0), 1.0)
    }

    /// Parses `#RGB`, `RGB`, `#RRGGBB`, `RRGGBB`, `#RRGGBBAA`, or `RRGGBBAA`.
    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed

        switch stripped.count {
        case 3:
            let chars = Array(stripped)
            guard
                let r = UInt8(String([chars[0], chars[0]]), radix: 16),
                let g = UInt8(String([chars[1], chars[1]]), radix: 16),
                let b = UInt8(String([chars[2], chars[2]]), radix: 16)
            else {
                return nil
            }
            self.init(
                red: Double(r) / 255.0,
                green: Double(g) / 255.0,
                blue: Double(b) / 255.0
            )

        case 6, 8:
            let prefixSix = String(stripped.prefix(6))
            guard let rgbValue = UInt32(prefixSix, radix: 16) else {
                return nil
            }
            if stripped.count == 8 {
                let alphaPart = String(stripped.suffix(2))
                guard UInt8(alphaPart, radix: 16) != nil else {
                    return nil
                }
            }
            self.init(
                red: Double((rgbValue >> 16) & 0xFF) / 255.0,
                green: Double((rgbValue >> 8) & 0xFF) / 255.0,
                blue: Double(rgbValue & 0xFF) / 255.0
            )

        default:
            return nil
        }
    }

    /// SwiftUI representation in the sRGB color space.
    public var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }

    /// Uppercase `#RRGGBB` string representation.
    public var hexString: String {
        "#\(Self.hexByte(red))\(Self.hexByte(green))\(Self.hexByte(blue))"
    }

    private static func hexByte(_ channel: Double) -> String {
        let byte = Int((min(max(channel, 0.0), 1.0) * 255.0).rounded())
        let hex = String(byte, radix: 16, uppercase: true)
        return hex.count == 1 ? "0" + hex : hex
    }

    /// Simple sRGB chroma (`max - min`) used to identify near-achromatic grays.
    public var chroma: Double {
        max(red, max(green, blue)) - min(red, min(green, blue))
    }

    /// WCAG 2.1 relative luminance in `0...1`.
    public var relativeLuminance: Double {
        0.2126 * Self.linearize(red)
            + 0.7152 * Self.linearize(green)
            + 0.0722 * Self.linearize(blue)
    }

    /// WCAG 2.1 contrast ratio against another sRGB color in `1...21`.
    public func contrastRatio(against other: VelaRGBColor) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func linearize(_ channel: Double) -> Double {
        if channel <= 0.04045 {
            return channel / 12.92
        }
        return pow((channel + 0.055) / 1.055, 2.4)
    }
}

/// Output of `ArtworkTintResolver`, preserving both the SwiftUI color and
/// verifiable WCAG contrast diagnostics.
public struct ResolvedArtworkTint: Sendable, Equatable {
    public let color: Color
    public let resolvedRGB: VelaRGBColor?
    public let contrastRatio: Double
    public let usedFallback: Bool
    public let wasAdjusted: Bool

    public init(
        color: Color,
        resolvedRGB: VelaRGBColor?,
        contrastRatio: Double,
        usedFallback: Bool,
        wasAdjusted: Bool
    ) {
        self.color = color
        self.resolvedRGB = resolvedRGB
        self.contrastRatio = contrastRatio
        self.usedFallback = usedFallback
        self.wasAdjusted = wasAdjusted
    }
}

/// Computes WCAG 2.1 relative luminance contrast ratios for app-artwork colors
/// against Vela's Light and Dark surfaces, falling back automatically to the
/// semantic neutral foreground whenever icon contrast is insufficient.
public struct ArtworkTintResolver: Sendable, Equatable {
    /// Reference light card surface (`#FFFFFF`).
    public static let standardLightSurface = VelaRGBColor(red: 1.0, green: 1.0, blue: 1.0)

    /// Reference dark elevated grouped surface (`#1C1C1E`).
    /// Checking against `#1C1C1E` ensures legibility on both `#000000` and elevated dark cards.
    public static let standardDarkSurface = VelaRGBColor(
        red: 28.0 / 255.0,
        green: 28.0 / 255.0,
        blue: 30.0 / 255.0
    )

    /// Reference foreground used to report fallback contrast ratio in Light appearance.
    public static let lightFallbackForeground = VelaRGBColor(red: 0.0, green: 0.0, blue: 0.0)

    /// Reference foreground used to report fallback contrast ratio in Dark appearance.
    public static let darkFallbackForeground = VelaRGBColor(red: 1.0, green: 1.0, blue: 1.0)

    /// WCAG 2.1 AA minimum contrast ratio for normal text and icon labels.
    public static let standardMinimumContrast: Double = 4.5

    /// WCAG 2.1 AAA minimum contrast ratio used under Increased Contrast.
    public static let increasedMinimumContrast: Double = 7.0

    /// WCAG 2.1 AA minimum contrast ratio for graphical accents such as icon rings.
    public static let graphicalMinimumContrast: Double = 3.0

    public init() {}

    /// Pure WCAG 2.1 relative luminance calculation.
    public static func relativeLuminance(of color: VelaRGBColor) -> Double {
        color.relativeLuminance
    }

    /// Pure WCAG 2.1 contrast ratio between two sRGB colors.
    public static func contrastRatio(_ first: VelaRGBColor, _ second: VelaRGBColor) -> Double {
        first.contrastRatio(against: second)
    }

    /// Reference surface color for the given appearance scheme.
    public static func referenceSurface(for colorScheme: ColorScheme) -> VelaRGBColor {
        colorScheme == .dark ? standardDarkSurface : standardLightSurface
    }

    /// Target contrast ratio for the given contrast accessibility setting.
    public static func minimumContrast(
        for contrast: ColorSchemeContrast,
        override: Double? = nil
    ) -> Double {
        if let override {
            return max(override, 1.0)
        }
        return contrast == .increased ? increasedMinimumContrast : standardMinimumContrast
    }

    /// Resolves an optional artwork sRGB color strictly against WCAG contrast bounds.
    ///
    /// When `artworkColor` is `nil` or fails the required contrast ratio against
    /// the surface for `colorScheme`, returns `Color.primary` (`usedFallback == true`).
    public func resolve(
        artworkColor: VelaRGBColor?,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        minimumContrastRatio: Double? = nil
    ) -> ResolvedArtworkTint {
        let surface = Self.referenceSurface(for: colorScheme)
        let threshold = Self.minimumContrast(for: contrast, override: minimumContrastRatio)

        guard let artworkColor else {
            return fallbackTint(for: colorScheme, against: surface)
        }

        let ratio = artworkColor.contrastRatio(against: surface)
        if ratio >= threshold {
            return ResolvedArtworkTint(
                color: artworkColor.swiftUIColor,
                resolvedRGB: artworkColor,
                contrastRatio: ratio,
                usedFallback: false,
                wasAdjusted: false
            )
        }

        return fallbackTint(for: colorScheme, against: surface)
    }

    /// Convenience overload parsing a hex string (`#RRGGBB`, `#RGB`, `#RRGGBBAA`).
    public func resolve(
        hex: String?,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        minimumContrastRatio: Double? = nil
    ) -> ResolvedArtworkTint {
        let parsed = hex.flatMap(VelaRGBColor.init(hex:))
        return resolve(
            artworkColor: parsed,
            colorScheme: colorScheme,
            contrast: contrast,
            minimumContrastRatio: minimumContrastRatio
        )
    }

    /// Resolves an artwork tint while allowing a restrained luminance shift toward
    /// light or dark when the source artwork has clear hue saturation (`chroma >= 0.18`).
    ///
    /// Low-chroma / near-gray art and colors that still cannot meet the contrast
    /// threshold fall back cleanly to `Color.primary`.
    public func resolveAdapted(
        artworkColor: VelaRGBColor?,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        minimumContrastRatio: Double? = nil
    ) -> ResolvedArtworkTint {
        let surface = Self.referenceSurface(for: colorScheme)
        let threshold = Self.minimumContrast(for: contrast, override: minimumContrastRatio)

        guard let artworkColor else {
            return fallbackTint(for: colorScheme, against: surface)
        }

        let directRatio = artworkColor.contrastRatio(against: surface)
        if directRatio >= threshold {
            return ResolvedArtworkTint(
                color: artworkColor.swiftUIColor,
                resolvedRGB: artworkColor,
                contrastRatio: directRatio,
                usedFallback: false,
                wasAdjusted: false
            )
        }

        // Do not invent tinted grays from achromatic icons; fall back to neutral foreground.
        guard artworkColor.chroma >= 0.18 else {
            return fallbackTint(for: colorScheme, against: surface)
        }

        let anchor = colorScheme == .dark
            ? Self.darkFallbackForeground
            : Self.lightFallbackForeground

        // Binary-search the minimal mix toward the scheme foreground that meets WCAG contrast
        // while keeping the tint visibly distinct from pure white/black.
        var low = 0.0
        var high = 0.72
        var bestCandidate: VelaRGBColor?
        var bestRatio = directRatio

        for _ in 0..<14 {
            let mid = (low + high) / 2.0
            let mixed = Self.blend(artworkColor, toward: anchor, amount: mid)
            let ratio = mixed.contrastRatio(against: surface)
            if ratio >= threshold {
                bestCandidate = mixed
                bestRatio = ratio
                high = mid
            } else {
                low = mid
            }
        }

        guard let candidate = bestCandidate, candidate.chroma >= 0.12 else {
            return fallbackTint(for: colorScheme, against: surface)
        }

        return ResolvedArtworkTint(
            color: candidate.swiftUIColor,
            resolvedRGB: candidate,
            contrastRatio: bestRatio,
            usedFallback: false,
            wasAdjusted: true
        )
    }

    private func fallbackTint(
        for colorScheme: ColorScheme,
        against surface: VelaRGBColor
    ) -> ResolvedArtworkTint {
        let reference = colorScheme == .dark
            ? Self.darkFallbackForeground
            : Self.lightFallbackForeground
        return ResolvedArtworkTint(
            color: Color.primary,
            resolvedRGB: nil,
            contrastRatio: reference.contrastRatio(against: surface),
            usedFallback: true,
            wasAdjusted: false
        )
    }

    private static func blend(
        _ base: VelaRGBColor,
        toward target: VelaRGBColor,
        amount: Double
    ) -> VelaRGBColor {
        let t = min(max(amount, 0.0), 1.0)
        return VelaRGBColor(
            red: base.red + (target.red - base.red) * t,
            green: base.green + (target.green - base.green) * t,
            blue: base.blue + (target.blue - base.blue) * t
        )
    }
}
