import CoreGraphics
import Foundation
import ImageIO

/// Extracts a representative dominant sRGB color from app icon artwork
/// for contrast-checked tinting via `ArtworkTintResolver`.
public struct ArtworkColorExtractor: Sendable {
    private static let sampleDimension = 32
    private static let interiorInset = 2
    private static let minimumAlpha: UInt8 = 128
    private static let minimumColorfulLuminance: Double = 0.06
    private static let maximumColorfulLuminance: Double = 0.94
    private static let minimumSaturation: Double = 0.12

    public init() {}

    /// Decodes encoded image bytes (PNG, JPEG, HEIC, etc.) via ImageIO and extracts the dominant color.
    public func extractDominantColor(from imageData: Data) -> VelaRGBColor? {
        guard !imageData.isEmpty,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return extractDominantColor(from: cgImage)
    }

    /// Returns the dominant color formatted as an uppercase `"#RRGGBB"` hex string
    /// compatible with `AppRecord.iconAccentHex` and `ArtworkTintResolver.resolve(hex:...)`.
    public func extractDominantHex(from imageData: Data) -> String? {
        extractDominantColor(from: imageData)?.hexString
    }

    /// Renders `cgImage` into a 32x32 8-bit sRGB canvas and computes a saturation-weighted
    /// average over interior pixels, falling back to an overall non-transparent average for monochrome art.
    public func extractDominantColor(from cgImage: CGImage) -> VelaRGBColor? {
        guard cgImage.width > 0, cgImage.height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        let dimension = Self.sampleDimension
        let bytesPerRow = dimension * 4
        var pixels = [UInt8](repeating: 0, count: dimension * bytesPerRow)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let rendered = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: dimension,
                      height: dimension,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.interpolationQuality = .medium
            let rect = CGRect(x: 0, y: 0, width: dimension, height: dimension)
            context.clear(rect)
            context.draw(cgImage, in: rect)
            return true
        }
        guard rendered else { return nil }

        let interiorRange = Self.interiorInset..<(dimension - Self.interiorInset)
        if let interiorColor = aggregateColor(in: pixels, dimension: dimension, xRange: interiorRange, yRange: interiorRange) {
            return interiorColor
        }
        let fullRange = 0..<dimension
        return aggregateColor(in: pixels, dimension: dimension, xRange: fullRange, yRange: fullRange)
    }

    private func aggregateColor(
        in pixels: [UInt8],
        dimension: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> VelaRGBColor? {
        var weightedR = 0.0
        var weightedG = 0.0
        var weightedB = 0.0
        var totalWeight = 0.0

        var allR = 0.0
        var allG = 0.0
        var allB = 0.0
        var allCount = 0

        for y in yRange {
            let rowOffset = y * dimension * 4
            for x in xRange {
                let offset = rowOffset + x * 4
                let aRaw = pixels[offset + 3]
                guard aRaw >= Self.minimumAlpha else { continue }

                let r: Double
                let g: Double
                let b: Double
                if aRaw == 255 {
                    r = Double(pixels[offset]) / 255.0
                    g = Double(pixels[offset + 1]) / 255.0
                    b = Double(pixels[offset + 2]) / 255.0
                } else {
                    let alpha = Double(aRaw) / 255.0
                    r = min(1.0, (Double(pixels[offset]) / 255.0) / alpha)
                    g = min(1.0, (Double(pixels[offset + 1]) / 255.0) / alpha)
                    b = min(1.0, (Double(pixels[offset + 2]) / 255.0) / alpha)
                }

                allR += r
                allG += g
                allB += b
                allCount += 1

                let color = VelaRGBColor(red: r, green: g, blue: b)
                let luminance = color.relativeLuminance
                let maxChannel = max(r, max(g, b))
                let minChannel = min(r, min(g, b))
                let saturation = maxChannel > 0.0 ? (maxChannel - minChannel) / maxChannel : 0.0

                if luminance >= Self.minimumColorfulLuminance,
                   luminance <= Self.maximumColorfulLuminance,
                   saturation >= Self.minimumSaturation {
                    let weight = saturation * saturation
                    weightedR += r * weight
                    weightedG += g * weight
                    weightedB += b * weight
                    totalWeight += weight
                }
            }
        }

        if totalWeight > 0.0 {
            return VelaRGBColor(
                red: weightedR / totalWeight,
                green: weightedG / totalWeight,
                blue: weightedB / totalWeight
            )
        }
        guard allCount > 0 else { return nil }
        let count = Double(allCount)
        return VelaRGBColor(red: allR / count, green: allG / count, blue: allB / count)
    }
}
