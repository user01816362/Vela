import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import VelaDesignSystem

@Suite("ArtworkColorExtractor Dominant Accent & WCAG Integration")
struct ArtworkColorExtractorTests {
    private let extractor = ArtworkColorExtractor()
    private let tintResolver = ArtworkTintResolver()

    @Test("Extracts vibrant blue accent from bordered icon PNG and passes WCAG contrast in Light & Dark modes")
    func vibrantBlueIconWithWhiteBorder() throws {
        let pngData = try makePNG(width: 64, height: 64) { context in
            // White outer border (luminance 1.0, must be ignored in favor of interior vibrant blue).
            context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))

            // Vibrant blue interior (#1668E8).
            context.setFillColor(red: 22.0 / 255.0, green: 104.0 / 255.0, blue: 232.0 / 255.0, alpha: 1.0)
            context.fill(CGRect(x: 6, y: 6, width: 52, height: 52))
        }

        let dominant = try #require(extractor.extractDominantColor(from: pngData))
        let hex = try #require(extractor.extractDominantHex(from: pngData))

        #expect(dominant.blue > 0.75)
        #expect(dominant.blue > dominant.red + 0.45)
        #expect(dominant.blue > dominant.green + 0.25)
        #expect(hex.hasPrefix("#"))
        #expect(hex.count == 7)
        #expect(hex == hex.uppercased())
        #expect(VelaRGBColor(hex: hex) != nil)

        // Verify ArtworkTintResolver resolves an accessible accent in both Light and Dark schemes.
        let lightTint = tintResolver.resolveAdapted(artworkColor: dominant, colorScheme: .light)
        #expect(!lightTint.usedFallback)
        #expect(lightTint.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)

        let darkTint = tintResolver.resolveAdapted(artworkColor: dominant, colorScheme: .dark)
        #expect(!darkTint.usedFallback)
        #expect(darkTint.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)

        let hexLight = tintResolver.resolveAdapted(
            artworkColor: VelaRGBColor(hex: hex),
            colorScheme: .light
        )
        #expect(hexLight.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)
    }

    @Test("Monochrome artwork falls back to non-transparent average and neutral tint fallback")
    func monochromeFallback() throws {
        let pngData = try makePNG(width: 32, height: 32) { context in
            context.setFillColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }

        let dominant = try #require(extractor.extractDominantColor(from: pngData))
        #expect(dominant.chroma < 0.05)
        #expect(abs(dominant.red - 0.45) < 0.05)

        let adaptedDark = tintResolver.resolveAdapted(artworkColor: dominant, colorScheme: .dark)
        #expect(adaptedDark.usedFallback)
    }

    @Test("Fully transparent image and invalid payloads return nil cleanly")
    func transparentAndInvalidInputs() throws {
        let transparentPNG = try makePNG(width: 32, height: 32) { _ in }
        #expect(extractor.extractDominantColor(from: transparentPNG) == nil)
        #expect(extractor.extractDominantHex(from: transparentPNG) == nil)
        #expect(extractor.extractDominantColor(from: Data()) == nil)
        #expect(extractor.extractDominantColor(from: Data([0x01, 0x02, 0x03])) == nil)
    }

    private func makePNG(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) throws -> Data {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        let cgImage = try #require(context.makeImage())
        let mutableData = try #require(CFDataCreateMutable(kCFAllocatorDefault, 0))
        let destination = try #require(CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        let length = CFDataGetLength(mutableData)
        let ptr = try #require(CFDataGetBytePtr(mutableData))
        return Data(bytes: ptr, count: length)
    }
}

@Suite("VelaAppearanceMode OLED Black & Palette Contrast")
struct VelaOLEDAppearanceTests {
    @Test("OLED Black appearance mode maps to dark ColorScheme and round-trips via Codable")
    func oledBlackModeSemantics() throws {
        #expect(VelaAppearanceMode.allCases.contains(.oledBlack))
        #expect(VelaAppearanceMode.oledBlack.colorScheme == .dark)
        #expect(VelaAppearanceMode.oledBlack.preferredColorScheme == .dark)
        #expect(VelaAppearanceMode.oledBlack.isOLEDBlack)
        #expect(!VelaAppearanceMode.dark.isOLEDBlack)
        #expect(!VelaAppearanceMode.oledBlack.symbolName.isEmpty)

        let encoded = try JSONEncoder().encode(VelaAppearanceMode.oledBlack)
        let decoded = try JSONDecoder().decode(VelaAppearanceMode.self, from: encoded)
        #expect(decoded == .oledBlack)
    }

    @Test("OLED Black palette differentiates from standard dark mode and exceeds WCAG AA contrast")
    func oledPaletteResolutionAndWCAGContrast() {
        let standardDark = VelaPalette.resolved(for: .dark, oledBlack: false)
        let oledDark = VelaPalette.resolved(for: .dark, oledBlack: true)
        let viaMode = VelaPalette.resolved(for: .light, mode: .oledBlack)
        let viaAlias = VelaPalette.palette(for: .dark, oledBlack: true)

        #expect(oledDark != standardDark)
        #expect(oledDark == viaMode)
        #expect(oledDark == viaAlias)
        #expect(oledDark.isOLEDBlack)
        #expect(!standardDark.isOLEDBlack)

        let surfaces = [
            VelaPalette.oledCanvasRGB,
            VelaPalette.oledPrimarySurfaceRGB,
            VelaPalette.oledSecondarySurfaceRGB
        ]
        for surface in surfaces {
            let primaryRatio = VelaPalette.oledPrimaryForegroundRGB.contrastRatio(against: surface)
            let secondaryRatio = VelaPalette.oledSecondaryForegroundRGB.contrastRatio(against: surface)
            #expect(primaryRatio >= ArtworkTintResolver.increasedMinimumContrast)
            #expect(secondaryRatio >= ArtworkTintResolver.standardMinimumContrast)
        }

        // Secondary label against true-black canvas and primary OLED surface exceeds 9:1.
        #expect(
            VelaPalette.oledSecondaryForegroundRGB.contrastRatio(against: VelaPalette.oledCanvasRGB) > 9.0
        )
        #expect(
            VelaPalette.oledSecondaryForegroundRGB.contrastRatio(against: VelaPalette.oledPrimarySurfaceRGB) > 9.0
        )
    }
}
