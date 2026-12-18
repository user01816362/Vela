import Foundation
import VelaCore

public enum PrivacySurface: String, Sendable, Codable, Hashable, CaseIterable {
    case search
    case shortcuts
    case spotlight
    case recents
    case notifications
    case diagnostics
    case aiContext

    /// System-external or exportable surfaces NEVER expose hidden apps even when
    /// an interactive in-app hidden session is unlocked.
    public var alwaysExcludesHiddenApps: Bool {
        switch self {
        case .shortcuts, .spotlight, .notifications, .diagnostics, .aiContext:
            return true
        case .search, .recents:
            return false
        }
    }
}

public struct SanitizedAppPresentation: Sendable, Codable, Hashable {
    public let appID: UUID
    public let isRedacted: Bool
    public let title: String?
    public let iconRelativePath: String?

    public init(
        appID: UUID,
        isRedacted: Bool,
        title: String?,
        iconRelativePath: String?
    ) {
        self.appID = appID
        self.isRedacted = isRedacted
        self.title = title
        self.iconRelativePath = iconRelativePath
    }
}

public struct PendingAuthenticatedRoute: Sendable, Codable, Hashable {
    public let id: UUID
    public let appID: UUID
    public let containerID: UUID?
    public let pendingURL: URL?
    public let requestedAt: Date

    public init(
        id: UUID = UUID(),
        appID: UUID,
        containerID: UUID? = nil,
        pendingURL: URL? = nil,
        requestedAt: Date = Date()
    ) {
        self.id = id
        self.appID = appID
        self.containerID = containerID
        self.pendingURL = pendingURL
        self.requestedAt = requestedAt
    }
}

public enum HiddenAppAuthDecision: Sendable, Codable, Hashable {
    case authorized(route: PendingAuthenticatedRoute)
    case cancelledDroppedPendingRoute(droppedAppID: UUID, droppedURL: URL?)
    case noPendingRoute
}

/// Central privacy filter guaranteeing `isHidden == true` apps (their titles, icons,
/// containers, and pending URLs) are strictly excluded from search, shortcuts, Spotlight,
/// recents, notifications, diagnostics, and AI context until authenticated — and dropping
/// any pending launch/URL cleanly when authentication is cancelled (`LiveContainer-audit.md`).
public actor HiddenAppPrivacyGuard {
    public private(set) var isAuthenticated: Bool = false
    public private(set) var pendingRoute: PendingAuthenticatedRoute?

    public init(isAuthenticated: Bool = false) {
        self.isAuthenticated = isAuthenticated
    }

    public func isHiddenContentVisible(on surface: PrivacySurface) -> Bool {
        if surface.alwaysExcludesHiddenApps {
            return false
        }
        return isAuthenticated
    }

    /// Filters app records for a given surface, excluding hidden apps whenever unauthorized
    /// or on system-external surfaces (Spotlight, Shortcuts, Notifications, Diagnostics, AI).
    public func filterApps(_ apps: [AppRecord], for surface: PrivacySurface) -> [AppRecord] {
        guard !isHiddenContentVisible(on: surface) else {
            return apps
        }
        return apps.filter { !$0.isHidden }
    }

    /// Filters guest data containers belonging to hidden apps on unauthorized or external surfaces.
    public func filterContainers(
        _ containers: [GuestContainer],
        hiddenAppIDs: Set<UUID> = [],
        for surface: PrivacySurface
    ) -> [GuestContainer] {
        guard !isHiddenContentVisible(on: surface) else {
            return containers
        }
        return containers.filter { !$0.isHiddenApp && !hiddenAppIDs.contains($0.appID) }
    }

    /// Filters deep-link requests targeting hidden apps.
    public func filterDeepLinks(
        _ requests: [DeepLinkRequest],
        hiddenAppIDs: Set<UUID>,
        hiddenBundleIDs: Set<String> = [],
        for surface: PrivacySurface
    ) -> [DeepLinkRequest] {
        guard !isHiddenContentVisible(on: surface) else {
            return requests
        }
        return requests.filter { request in
            switch request.target {
            case .libraryApp(let appID):
                return !hiddenAppIDs.contains(appID)
            case .storeListing(_, let bundleID):
                return !hiddenBundleIDs.contains(bundleID)
            case .contextualHelp(let anchorAppID, _):
                if let anchorAppID, hiddenAppIDs.contains(anchorAppID) {
                    return false
                }
                return true
            case .job, .importReview, .signingIdentity, .fullCapacity, .settings:
                return true
            }
        }
    }

    /// Hides title and icon metadata for hidden apps until authorized.
    public func presentationMetadata(
        for app: AppRecord,
        on surface: PrivacySurface = .search
    ) -> SanitizedAppPresentation {
        if app.isHidden && !isHiddenContentVisible(on: surface) {
            return SanitizedAppPresentation(
                appID: app.id,
                isRedacted: true,
                title: nil,
                iconRelativePath: nil
            )
        }
        return SanitizedAppPresentation(
            appID: app.id,
            isRedacted: false,
            title: app.displayName,
            iconRelativePath: app.iconRelativePath
        )
    }

    /// Scrubs hidden app titles, bundle identifiers, and icon paths from diagnostics,
    /// notifications, and AI context strings.
    public func scrubHiddenReferences(
        in text: String,
        hiddenApps: [AppRecord],
        for surface: PrivacySurface = .diagnostics
    ) -> String {
        guard !isHiddenContentVisible(on: surface) else { return text }
        var scrubbed = text
        for app in hiddenApps where app.isHidden {
            let tokens = [app.displayName, app.bundleIdentifier, app.iconRelativePath]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .sorted { $0.count > $1.count }
            for token in tokens {
                scrubbed = scrubbed.replacingOccurrences(of: token, with: "[HIDDEN_APP]")
            }
        }
        return scrubbed
    }

    /// Stages a locked hidden-app launch or inbound URL awaiting biometric/passcode authentication.
    @discardableResult
    public func stageLockedRoute(
        appID: UUID,
        containerID: UUID? = nil,
        pendingURL: URL? = nil,
        now: Date = Date()
    ) -> PendingAuthenticatedRoute {
        let route = PendingAuthenticatedRoute(
            appID: appID,
            containerID: containerID,
            pendingURL: pendingURL,
            requestedAt: now
        )
        pendingRoute = route
        return route
    }

    /// Completes an authentication prompt.
    /// If cancelled or failed (`succeeded == false`), drops any pending launch/URL cleanly
    /// so no launch or inbound URL is ever delivered.
    public func completeAuthentication(succeeded: Bool) -> HiddenAppAuthDecision {
        guard let staged = pendingRoute else {
            isAuthenticated = succeeded
            return .noPendingRoute
        }
        pendingRoute = nil
        if succeeded {
            isAuthenticated = true
            return .authorized(route: staged)
        } else {
            isAuthenticated = false
            return .cancelledDroppedPendingRoute(
                droppedAppID: staged.appID,
                droppedURL: staged.pendingURL
            )
        }
    }

    public func lock() {
        isAuthenticated = false
        pendingRoute = nil
    }
}
