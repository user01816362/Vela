import Foundation
import VelaCore

public struct VersionScopeKey: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let sourceID: String
    public let releaseChannel: String

    public init(bundleIdentifier: String, sourceID: String, releaseChannel: String) {
        self.bundleIdentifier = bundleIdentifier
        self.sourceID = sourceID
        self.releaseChannel = releaseChannel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct VersionBuildIdentifier: Sendable, Codable, Hashable {
    public let marketingVersion: String
    public let buildNumber: String?

    public init(marketingVersion: String, buildNumber: String? = nil) {
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber?.isEmpty == true ? nil : buildNumber
    }

    public var canonicalKey: String {
        if let buildNumber, !buildNumber.isEmpty {
            return "\(marketingVersion) (\(buildNumber))"
        }
        return "\(marketingVersion) (unknown)"
    }
}

public enum VersionSuppressionRule: Sendable, Codable, Hashable {
    case skipBuild(VersionBuildIdentifier)
    case pauseThrough(VersionBuildIdentifier)
}

public enum OfferEligibility: Sendable, Codable, Hashable {
    case eligible
    case skippedBuild(VersionBuildIdentifier)
    case pausedThrough(VersionBuildIdentifier)
}

public struct PendingDowngradePreference: Sendable, Codable, Hashable {
    public let scope: VersionScopeKey
    public let rule: VersionSuppressionRule
    public let targetInstalledVersion: VersionBuildIdentifier

    public init(
        scope: VersionScopeKey,
        rule: VersionSuppressionRule,
        targetInstalledVersion: VersionBuildIdentifier
    ) {
        self.scope = scope
        self.rule = rule
        self.targetInstalledVersion = targetInstalledVersion
    }
}

private struct PersistedVersionDecisionState: Sendable, Codable, Hashable {
    var skippedBuildsByScope: [String: [VersionBuildIdentifier]]
    var pausedThroughByScope: [String: VersionBuildIdentifier]
}

/// Manages per-scope version preferences strictly partitioned by `(bundleIdentifier, sourceID, releaseChannel)`:
/// - `skipBuild`: skips ONLY that exact build (skipping build 89 still offers build 90).
/// - `pauseThrough`: pauses offers up to and including that version/build on that channel (pausing through 2.2 (90) still surfaces 2.3 stable).
/// - Downgrade preferences commit ONLY after verified installation.
public actor VersionDecisionStore {
    private let fileStore: AtomicFileStore?
    private let persistencePath: String
    private var skippedBuilds: [VersionScopeKey: Set<VersionBuildIdentifier>] = [:]
    private var pausedThrough: [VersionScopeKey: VersionBuildIdentifier] = [:]
    private var pendingDowngrades: [VersionScopeKey: PendingDowngradePreference] = [:]

    public init(
        fileStore: AtomicFileStore? = nil,
        persistencePath: String = "Store/version-decisions.json"
    ) {
        self.fileStore = fileStore
        self.persistencePath = persistencePath
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        guard let result = try? await fileStore.load(PersistedVersionDecisionState.self, from: persistencePath),
              let state = result.value else {
            return
        }
        skippedBuilds = [:]
        for (rawKey, builds) in state.skippedBuildsByScope {
            if let scope = decodeScopeKey(rawKey) {
                skippedBuilds[scope] = Set(builds)
            }
        }
        pausedThrough = [:]
        for (rawKey, threshold) in state.pausedThroughByScope {
            if let scope = decodeScopeKey(rawKey) {
                pausedThrough[scope] = threshold
            }
        }
    }

    /// Skips ONLY the exact specified build on `(bundleID, sourceID, channel)`.
    public func skipBuild(
        bundleID: String,
        sourceID: String,
        channel: String,
        buildKey: VersionBuildIdentifier
    ) async {
        let scope = VersionScopeKey(bundleIdentifier: bundleID, sourceID: sourceID, releaseChannel: channel)
        var current = skippedBuilds[scope] ?? []
        current.insert(buildKey)
        skippedBuilds[scope] = current
        await persist()
    }

    /// Pauses offers up to and including `versionKey` strictly on `(bundleID, sourceID, channel)`.
    public func pauseThrough(
        bundleID: String,
        sourceID: String,
        channel: String,
        versionKey: VersionBuildIdentifier
    ) async {
        let scope = VersionScopeKey(bundleIdentifier: bundleID, sourceID: sourceID, releaseChannel: channel)
        pausedThrough[scope] = versionKey
        await persist()
    }

    /// Clears skipped and paused rules for `(bundleID, sourceID, channel)` so updates resume immediately.
    public func resumeUpdates(bundleID: String, sourceID: String, channel: String) async {
        let scope = VersionScopeKey(bundleIdentifier: bundleID, sourceID: sourceID, releaseChannel: channel)
        skippedBuilds.removeValue(forKey: scope)
        pausedThrough.removeValue(forKey: scope)
        pendingDowngrades.removeValue(forKey: scope)
        await persist()
    }

    /// Stages a downgrade suppression preference without mutating active preferences until install verifies.
    public func stageDowngradePreference(_ pending: PendingDowngradePreference) {
        pendingDowngrades[pending.scope] = pending
    }

    /// Commits a staged downgrade preference ONLY when `installationVerified == true`.
    /// On failure, previous preferences remain completely untouched.
    @discardableResult
    public func commitDowngradePreference(
        for scope: VersionScopeKey,
        installationVerified: Bool
    ) async -> Bool {
        guard let pending = pendingDowngrades.removeValue(forKey: scope) else {
            return false
        }
        guard installationVerified else {
            return false
        }
        switch pending.rule {
        case .skipBuild(let build):
            await skipBuild(
                bundleID: scope.bundleIdentifier,
                sourceID: scope.sourceID,
                channel: scope.releaseChannel,
                buildKey: build
            )
        case .pauseThrough(let version):
            await pauseThrough(
                bundleID: scope.bundleIdentifier,
                sourceID: scope.sourceID,
                channel: scope.releaseChannel,
                versionKey: version
            )
        }
        return true
    }

    public func evaluateEligibility(
        bundleID: String,
        sourceID: String,
        channel: String,
        offer: VersionBuildIdentifier
    ) -> OfferEligibility {
        let scope = VersionScopeKey(bundleIdentifier: bundleID, sourceID: sourceID, releaseChannel: channel)

        if let skipped = skippedBuilds[scope], skipped.contains(offer) {
            return .skippedBuild(offer)
        }

        if let paused = pausedThrough[scope], isAtOrBelow(offer, threshold: paused) {
            return .pausedThrough(paused)
        }

        return .eligible
    }

    public func activeRules(for scope: VersionScopeKey) -> [VersionSuppressionRule] {
        var rules: [VersionSuppressionRule] = []
        if let paused = pausedThrough[scope] {
            rules.append(.pauseThrough(paused))
        }
        if let skipped = skippedBuilds[scope] {
            for item in skipped.sorted(by: { $0.canonicalKey < $1.canonicalKey }) {
                rules.append(.skipBuild(item))
            }
        }
        return rules
    }

    private func isAtOrBelow(_ candidate: VersionBuildIdentifier, threshold: VersionBuildIdentifier) -> Bool {
        let versionCompare = SourceTrustEvaluator.compareSemanticVersion(
            candidate.marketingVersion,
            threshold.marketingVersion
        )
        if versionCompare == .orderedAscending {
            return true
        }
        if versionCompare == .orderedDescending {
            return false
        }
        switch (candidate.buildNumber, threshold.buildNumber) {
        case (let cb?, let tb?):
            return SourceTrustEvaluator.compareSemanticVersion(cb, tb) != .orderedDescending
        case (nil, nil):
            return true
        case (nil, _?):
            return true
        case (_?, nil):
            // Unknown threshold build does not silently swallow a specifically numbered build.
            return false
        }
    }

    private func encodeScopeKey(_ scope: VersionScopeKey) -> String {
        "\(scope.bundleIdentifier)\u{1F}\(scope.sourceID)\u{1F}\(scope.releaseChannel)"
    }

    private func decodeScopeKey(_ raw: String) -> VersionScopeKey? {
        let parts = raw.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        return VersionScopeKey(bundleIdentifier: parts[0], sourceID: parts[1], releaseChannel: parts[2])
    }

    private func persist() async {
        guard let fileStore else { return }
        var skippedMap: [String: [VersionBuildIdentifier]] = [:]
        for (scope, builds) in skippedBuilds {
            skippedMap[encodeScopeKey(scope)] = Array(builds)
        }
        var pausedMap: [String: VersionBuildIdentifier] = [:]
        for (scope, threshold) in pausedThrough {
            pausedMap[encodeScopeKey(scope)] = threshold
        }
        let state = PersistedVersionDecisionState(
            skippedBuildsByScope: skippedMap,
            pausedThroughByScope: pausedMap
        )
        try? await fileStore.save(state, to: persistencePath)
    }
}
