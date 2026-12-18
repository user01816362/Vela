import Foundation

public enum ExtractedIconResult: Sendable, Equatable {
    case extracted(pngData: Data, sourceEntryPath: String, pixelWidth: Int?, pixelHeight: Int?)
    case assetCatalogOnly(primaryIconName: String?)
    case notFound
}

/// Extracts and normalizes the highest-resolution primary app icon from an `.ipa` archive.
public struct IPAIconExtractor: Sendable {
    public static let maxIconEntryBytes: Int64 = 8 * 1024 * 1024
    public static let maxInfoPlistBytes: Int64 = 4 * 1024 * 1024
    public static let defaultMaxEntryCount: Int = 20_000

    private struct PlistIconHints {
        let primaryIconName: String?
        let stems: [String]
    }

    private struct RankedCandidate {
        let entry: ArchiveEntryMetadata
        let sourcePriority: Int
        let scaleFactor: Int
        let parsedDimension: Int
    }

    public init() {}

    public func extractPrimaryIcon(from ipaURL: URL) throws -> ExtractedIconResult {
        let data = try Data(contentsOf: ipaURL, options: [.mappedIfSafe])
        return try extractPrimaryIcon(from: SafeDataReader(data: data))
    }

    public func extractPrimaryIcon(from archiveData: Data) throws -> ExtractedIconResult {
        try extractPrimaryIcon(from: SafeDataReader(data: archiveData))
    }

    public func extractPrimaryIcon(from reader: SafeDataReader) throws -> ExtractedIconResult {
        let entries = try ZIPArchiveReader.parseCentralDirectory(
            in: reader,
            maxEntryCount: Self.defaultMaxEntryCount
        )
        return try extractPrimaryIcon(from: reader, entries: entries)
    }

    public func extractPrimaryIcon(
        from reader: SafeDataReader,
        entries: [ArchiveEntryMetadata]
    ) throws -> ExtractedIconResult {
        guard let appBundleDir = locateAppBundleDirectory(in: entries) else {
            return .notFound
        }

        let hints = readIconHints(appBundleDir: appBundleDir, entries: entries, reader: reader)
        let candidates = rankCandidates(appBundleDir: appBundleDir, entries: entries, stems: hints.stems)

        for candidate in candidates {
            guard let rawData = try? ZIPArchiveReader.extractEntryData(
                candidate.entry,
                from: reader,
                maxEntryBytes: Self.maxIconEntryBytes
            ) else {
                continue
            }
            guard let normalized = try? CgBIPNGNormalizer.normalize(rawData) else {
                continue
            }
            let dims = CgBIPNGNormalizer.readPNGDimensions(normalized)
            return .extracted(
                pngData: normalized,
                sourceEntryPath: candidate.entry.path,
                pixelWidth: dims?.width,
                pixelHeight: dims?.height
            )
        }

        let assetsCarPath = "\(appBundleDir)/Assets.car"
        let hasAssetCatalog = entries.contains {
            !$0.isDirectory && !$0.isSymlink && $0.path == assetsCarPath
        }
        if hasAssetCatalog {
            return .assetCatalogOnly(primaryIconName: hints.primaryIconName)
        }
        return .notFound
    }

    private func locateAppBundleDirectory(in entries: [ArchiveEntryMetadata]) -> String? {
        var bundles: Set<String> = []
        for entry in entries {
            let parts = entry.path.split(separator: "/")
            if parts.count >= 2, parts[0] == "Payload", parts[1].hasSuffix(".app") {
                bundles.insert("Payload/\(parts[1])")
            }
        }
        let sorted = bundles.sorted()
        guard !sorted.isEmpty else { return nil }
        if sorted.count == 1 { return sorted[0] }
        let entryPaths = Set(entries.map(\.path))
        return sorted.first { entryPaths.contains("\($0)/Info.plist") } ?? sorted[0]
    }

    private func readIconHints(
        appBundleDir: String,
        entries: [ArchiveEntryMetadata],
        reader: SafeDataReader
    ) -> PlistIconHints {
        let plistPath = "\(appBundleDir)/Info.plist"
        guard let infoEntry = entries.first(where: {
            $0.path == plistPath
                && !$0.isDirectory
                && !$0.isSymlink
                && $0.uncompressedSize <= UInt64(Self.maxInfoPlistBytes)
        }),
              let plistData = try? ZIPArchiveReader.extractEntryData(
                  infoEntry,
                  from: reader,
                  maxEntryBytes: Self.maxInfoPlistBytes
              ),
              let plistObj = try? PropertyListSerialization.propertyList(
                  from: plistData,
                  options: [],
                  format: nil
              ),
              let dict = plistObj as? [String: Any] else {
            return PlistIconHints(primaryIconName: nil, stems: [])
        }

        var stems: [String] = []
        var seenLower: Set<String> = []
        var explicitIconName: String?

        func appendStem(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let normalized = trimmed.lowercased().hasSuffix(".png")
                ? String(trimmed.dropLast(4))
                : trimmed
            guard !normalized.isEmpty else { return }
            let key = normalized.lowercased()
            if seenLower.insert(key).inserted {
                stems.append(normalized)
            }
        }

        for iconsKey in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let iconsDict = dict[iconsKey] as? [String: Any],
               let primary = iconsDict["CFBundlePrimaryIcon"] as? [String: Any] {
                if let files = primary["CFBundleIconFiles"] as? [String] {
                    files.forEach(appendStem)
                }
                if let iconName = primary["CFBundleIconName"] as? String {
                    let trimmed = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, explicitIconName == nil {
                        explicitIconName = trimmed
                    }
                    appendStem(iconName)
                }
            }
        }

        if let legacyFiles = dict["CFBundleIconFiles"] as? [String] {
            legacyFiles.forEach(appendStem)
        }
        if let legacyFile = dict["CFBundleIconFile"] as? String {
            appendStem(legacyFile)
        }

        return PlistIconHints(
            primaryIconName: explicitIconName ?? stems.first,
            stems: stems
        )
    }

    private func rankCandidates(
        appBundleDir: String,
        entries: [ArchiveEntryMetadata],
        stems: [String]
    ) -> [RankedCandidate] {
        let prefix = "\(appBundleDir)/"
        let maxBytes = UInt64(Self.maxIconEntryBytes)
        let fallbackStems = ["AppIcon", "Icon"]
        var ranked: [RankedCandidate] = []

        for entry in entries {
            guard !entry.isDirectory,
                  !entry.isSymlink,
                  entry.uncompressedSize > 0,
                  entry.uncompressedSize <= maxBytes,
                  entry.path.hasPrefix(prefix) else {
                continue
            }
            let relative = String(entry.path.dropFirst(prefix.count))
            guard relative.lowercased().hasSuffix(".png") else { continue }
            let baseName = String(relative.dropLast(4))
            let isInAppRoot = !relative.contains("/")

            let sourcePriority: Int
            if stems.contains(where: { stemMatches(baseName: baseName, stem: $0, isInAppRoot: isInAppRoot) }) {
                sourcePriority = 2
            } else if isInAppRoot && fallbackStems.contains(where: { stemMatches(baseName: baseName, stem: $0, isInAppRoot: true) }) {
                sourcePriority = 1
            } else {
                continue
            }

            ranked.append(RankedCandidate(
                entry: entry,
                sourcePriority: sourcePriority,
                scaleFactor: parseScaleFactor(baseName),
                parsedDimension: parsePointDimension(baseName)
            ))
        }

        return ranked.sorted { lhs, rhs in
            if lhs.sourcePriority != rhs.sourcePriority { return lhs.sourcePriority > rhs.sourcePriority }
            if lhs.scaleFactor != rhs.scaleFactor { return lhs.scaleFactor > rhs.scaleFactor }
            if lhs.entry.uncompressedSize != rhs.entry.uncompressedSize {
                return lhs.entry.uncompressedSize > rhs.entry.uncompressedSize
            }
            if lhs.parsedDimension != rhs.parsedDimension { return lhs.parsedDimension > rhs.parsedDimension }
            return lhs.entry.path < rhs.entry.path
        }
    }

    private func stemMatches(baseName: String, stem: String, isInAppRoot: Bool) -> Bool {
        if !isInAppRoot && !stem.contains("/") {
            return false
        }
        let lowerBase = baseName.lowercased()
        let lowerStem = stem.lowercased()
        if lowerBase == lowerStem { return true }
        guard lowerBase.hasPrefix(lowerStem) else { return false }
        let remainder = lowerBase.dropFirst(lowerStem.count)
        guard let nextChar = remainder.first else { return true }
        return nextChar == "@" || nextChar == "~" || nextChar == "-" || nextChar == "_"
            || (nextChar.isASCII && nextChar.isNumber)
    }

    private func parseScaleFactor(_ baseName: String) -> Int {
        let lower = baseName.lowercased()
        if lower.contains("@3x") { return 3 }
        if lower.contains("@2x") { return 2 }
        return 1
    }

    private func parsePointDimension(_ baseName: String) -> Int {
        let scalars = Array(baseName.unicodeScalars)
        var best = 0
        var idx = 0
        while idx < scalars.count {
            if scalars[idx].value >= 48 && scalars[idx].value <= 57 {
                let start = idx
                var value = 0
                while idx < scalars.count, scalars[idx].value >= 48 && scalars[idx].value <= 57 {
                    let digit = Int(scalars[idx].value - 48)
                    if value <= 10_000 { value = value * 10 + digit }
                    idx += 1
                }
                let isScaleToken = start > 0 && scalars[start - 1] == "@"
                if !isScaleToken {
                    if idx < scalars.count, (scalars[idx] == "x" || scalars[idx] == "X") {
                        best = max(best, value)
                    } else if value >= 20 && value <= 1024 {
                        best = max(best, value)
                    }
                }
            } else {
                idx += 1
            }
        }
        return best
    }
}
