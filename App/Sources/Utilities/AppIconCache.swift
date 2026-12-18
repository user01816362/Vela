import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

private final class CachedIconBox {
    let image: Image

    init(_ image: Image) {
        self.image = image
    }
}

/// Caches decoded SwiftUI app icon images from `Library/Icons/<sha256>.png` and provides
/// pure-Swift IPA icon extraction, PNG normalization, and dominant artwork color resolution.
@MainActor
public final class AppIconCache {
    public static let shared = AppIconCache()

    private nonisolated static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private let cache = NSCache<NSString, CachedIconBox>()

    public init(countLimit: Int = 128) {
        cache.countLimit = max(16, countLimit)
    }

    public func image(forRelativePath relativePath: String?, rootDirectory: URL) -> Image? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        let key = cacheKey(forRelativePath: relativePath, rootDirectory: rootDirectory)
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        guard let safePath = try? SafePath.resolve(
            relativePath: relativePath,
            inside: rootDirectory,
            allowNonexistentLeaf: false
        ),
              let data = try? Data(contentsOf: safePath.resolvedURL, options: [.mappedIfSafe]),
              let decoded = Self.decodeSwiftUIImage(from: data) else {
            return nil
        }
        cache.setObject(CachedIconBox(decoded), forKey: key)
        return decoded
    }

    public func image(fromPNGData data: Data?) -> Image? {
        Self.decodeSwiftUIImage(from: data)
    }

    public func cacheImage(_ image: Image, forRelativePath relativePath: String, rootDirectory: URL) {
        let key = cacheKey(forRelativePath: relativePath, rootDirectory: rootDirectory)
        cache.setObject(CachedIconBox(image), forKey: key)
    }

    public func invalidate(relativePath: String, rootDirectory: URL) {
        let key = cacheKey(forRelativePath: relativePath, rootDirectory: rootDirectory)
        cache.removeObject(forKey: key)
    }

    public func clearAll() {
        cache.removeAllObjects()
    }

    /// Extracts the primary icon from `ipaURL`, computes its WCAG-ready dominant hex accent,
    /// and writes the normalized PNG atomically into `Library/Icons/<sha256>.png`.
    public nonisolated func extractAndPersistIcon(
        from ipaURL: URL,
        sha256: String,
        rootDirectory: URL
    ) -> (relativePath: String?, accentHex: String?) {
        Self.extractAndPersistIcon(from: ipaURL, sha256: sha256, rootDirectory: rootDirectory)
    }

    public nonisolated static func extractAndPersistIcon(
        from ipaURL: URL,
        sha256: String,
        rootDirectory: URL
    ) -> (relativePath: String?, accentHex: String?) {
        let preview = extractIconPreview(from: ipaURL)
        guard let pngData = preview.pngData else {
            return (nil, nil)
        }
        return writeIconPNG(
            pngData,
            digestStem: sha256,
            accentHex: preview.accentHex,
            rootDirectory: rootDirectory
        )
    }

    /// Normalizes and persists user-selected custom icon image bytes to `Library/Icons/<digest>.png`.
    public nonisolated func persistCustomIconPNG(
        _ imageData: Data,
        digest: String,
        rootDirectory: URL
    ) -> (relativePath: String?, accentHex: String?) {
        Self.persistCustomIconPNG(imageData, digest: digest, rootDirectory: rootDirectory)
    }

    public nonisolated static func persistCustomIconPNG(
        _ imageData: Data,
        digest: String,
        rootDirectory: URL
    ) -> (relativePath: String?, accentHex: String?) {
        let pngData: Data
        if imageData.starts(with: pngSignature) {
            pngData = imageData
        } else if let normalized = normalizeToPNGData(imageData) {
            pngData = normalized
        } else {
            return (nil, nil)
        }
        let accentHex = ArtworkColorExtractor().extractDominantHex(from: pngData)
        return writeIconPNG(
            pngData,
            digestStem: digest,
            accentHex: accentHex,
            rootDirectory: rootDirectory
        )
    }

    /// Extracts an in-memory PNG icon and dominant accent hex from an IPA archive without writing to disk.
    public nonisolated static func extractIconPreview(from ipaURL: URL) -> (pngData: Data?, accentHex: String?) {
        let accessed = ipaURL.startAccessingSecurityScopedResource()
        defer { if accessed { ipaURL.stopAccessingSecurityScopedResource() } }

        guard let extracted = try? IPAIconExtractor().extractPrimaryIcon(from: ipaURL),
              case .extracted(let pngData, _, _, _) = extracted else {
            return (nil, nil)
        }
        let accentHex = ArtworkColorExtractor().extractDominantHex(from: pngData)
        return (pngData, accentHex)
    }

    /// Decodes arbitrary image bytes (PNG, JPEG, HEIC) with orientation applied, crops centered
    /// to a square icon, and encodes standard PNG bytes compatible with `IPABundleCustomizer`.
    public nonisolated static func normalizeToPNGData(
        _ rawImageData: Data,
        maxPixelDimension: Int = 512
    ) -> Data? {
        guard !rawImageData.isEmpty,
              let source = CGImageSourceCreateWithData(rawImageData as CFData, nil) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelDimension),
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let squared: CGImage
        if oriented.width == oriented.height {
            squared = oriented
        } else {
            let side = min(oriented.width, oriented.height)
            let cropRect = CGRect(
                x: (oriented.width - side) / 2,
                y: (oriented.height - side) / 2,
                width: side,
                height: side
            )
            squared = oriented.cropping(to: cropRect) ?? oriented
        }

        guard let mutableData = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                  mutableData,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, squared, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        let encoded = mutableData as Data
        return encoded.starts(with: pngSignature) ? encoded : nil
    }

    /// Decodes user-selected image bytes into normalized PNG data, its SHA-256 digest, and WCAG accent hex.
    public nonisolated static func processCustomIconImageData(
        _ rawImageData: Data
    ) -> (pngData: Data, sha256: String, accentHex: String?)? {
        guard let png = normalizeToPNGData(rawImageData) else { return nil }
        let digest = VelaDigestHelper.sha256Hex(png)
        let accentHex = ArtworkColorExtractor().extractDominantHex(from: png)
        return (png, digest, accentHex)
    }

    private func cacheKey(forRelativePath relativePath: String, rootDirectory: URL) -> NSString {
        "\(rootDirectory.standardizedFileURL.path)::\(relativePath)" as NSString
    }

    private nonisolated static func writeIconPNG(
        _ pngData: Data,
        digestStem: String,
        accentHex: String?,
        rootDirectory: URL
    ) -> (relativePath: String?, accentHex: String?) {
        let safeStem = SafePath.sanitizeDisplayFilename(digestStem, fallback: "icon")
        let relativePath = "Library/Icons/\(safeStem).png"
        guard let safePath = try? SafePath.resolve(relativePath: relativePath, inside: rootDirectory) else {
            return (nil, accentHex)
        }
        let fm = FileManager.default
        let targetURL = safePath.resolvedURL
        let parentURL = targetURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentURL, withIntermediateDirectories: true)
            #if os(iOS)
            try pngData.write(to: targetURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try pngData.write(to: targetURL, options: [.atomic])
            #endif
            return (safePath.relativePath, accentHex)
        } catch {
            return (nil, accentHex)
        }
    }

    private static func decodeSwiftUIImage(from data: Data?) -> Image? {
        guard let data, !data.isEmpty else { return nil }
        #if canImport(UIKit)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
        return NSImage(data: data).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }
}
