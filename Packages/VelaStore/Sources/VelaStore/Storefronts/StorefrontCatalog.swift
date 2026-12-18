import Foundation

/// Comprehensive Apple App Store storefront directory supporting ranked search
/// across ISO-2 codes, English names, localized/Arabic names, and currencies.
public struct StorefrontCatalog: Sendable, Codable, Hashable {
    public let regions: [StorefrontRegion]

    public static let appleAppStore = StorefrontCatalog(regions: StorefrontRegionData.allRegions)

    public init(regions: [StorefrontRegion]) {
        self.regions = regions
    }

    public func region(forCode code: String) -> StorefrontRegion? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return nil }
        return regions.first { $0.code == normalized }
    }

    /// Ranked search across ISO-2 code, English name, localized/Arabic name, aliases, and currency.
    public func search(_ query: String) -> [StorefrontRegion] {
        let normalizedQuery = normalizeForSearch(query)
        guard !normalizedQuery.isEmpty else {
            return regions.sorted { lhs, rhs in
                if lhs.englishName != rhs.englishName {
                    return lhs.englishName.localizedCaseInsensitiveCompare(rhs.englishName) == .orderedAscending
                }
                return lhs.code < rhs.code
            }
        }

        var scored: [(region: StorefrontRegion, score: Int)] = []
        scored.reserveCapacity(regions.count)

        for region in regions {
            let score = matchScore(for: region, normalizedQuery: normalizedQuery)
            if score > 0 {
                scored.append((region, score))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                if lhs.region.englishName != rhs.region.englishName {
                    return lhs.region.englishName.localizedCaseInsensitiveCompare(rhs.region.englishName) == .orderedAscending
                }
                return lhs.region.code < rhs.region.code
            }
            .map(\.region)
    }

    public static func flagEmoji(forCountryCode code: String) -> String {
        let upper = code.uppercased()
        guard upper.unicodeScalars.count == 2 else { return "🌐" }
        var scalars = String.UnicodeScalarView()
        for scalar in upper.unicodeScalars {
            guard scalar.value >= 65 && scalar.value <= 90,
                  let indicator = UnicodeScalar(127_397 + scalar.value) else {
                return "🌐"
            }
            scalars.append(indicator)
        }
        return String(scalars)
    }

    private func matchScore(for region: StorefrontRegion, normalizedQuery: String) -> Int {
        let code = normalizeForSearch(region.code)
        if code == normalizedQuery {
            return 100
        }

        let candidates = [region.englishName, region.localizedName] + region.searchAliases
        let normalizedCandidates = candidates.map(normalizeForSearch)

        if normalizedCandidates.contains(normalizedQuery) {
            return 95
        }
        if code.hasPrefix(normalizedQuery) {
            return 85
        }
        if normalizedCandidates.contains(where: { $0.hasPrefix(normalizedQuery) }) {
            return 80
        }
        if normalizedCandidates.contains(where: { hasWordPrefix($0, prefix: normalizedQuery) }) {
            return 70
        }

        let currency = normalizeForSearch(region.currencyCode)
        if currency == normalizedQuery {
            return 60
        }
        if normalizedCandidates.contains(where: { $0.contains(normalizedQuery) }) {
            return 50
        }
        if currency.hasPrefix(normalizedQuery) {
            return 40
        }

        return 0
    }

    private func hasWordPrefix(_ text: String, prefix: String) -> Bool {
        text.split { !$0.isLetter && !$0.isNumber }.contains { word in
            word.hasPrefix(prefix)
        }
    }

    private func normalizeForSearch(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
