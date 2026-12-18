import Foundation

public enum RootDestination: String, Sendable, Codable, Hashable, CaseIterable {
    case library
    case store
}

public enum VelaRouteTarget: Sendable, Codable, Hashable {
    case libraryApp(appID: UUID)
    case storeListing(sourceID: String, bundleIdentifier: String)
    case job(jobID: UUID, accountScope: String?)
    case importReview(stagingID: UUID)
    case signingIdentity(fingerprint: String?)
    case fullCapacity(forJobID: UUID?)
    case contextualHelp(anchorAppID: UUID?, anchorJobID: UUID?)
    case settings(section: String?)
}

public struct DeepLinkRequest: Sendable, Codable, Hashable {
    public let rawURL: URL
    public let target: VelaRouteTarget
    public let requiresUserConfirmation: Bool
    public let sourceDescription: String

    public init(
        rawURL: URL,
        target: VelaRouteTarget,
        requiresUserConfirmation: Bool,
        sourceDescription: String
    ) {
        self.rawURL = rawURL
        self.target = target
        self.requiresUserConfirmation = requiresUserConfirmation
        self.sourceDescription = sourceDescription
    }
}

public enum NotificationRouteResolution: Sendable, Codable, Hashable {
    case openTarget(VelaRouteTarget)
    case taskRemoved(fallbackDestination: RootDestination, message: String)
    case accountScopeMismatch(requiredAccountScope: String, activeAccountScope: String?)
}

/// Typed notification routing payload (P1): resolves strictly by stable IDs and account scope,
/// never via localized strings, icon names, or mode switching.
public struct JobNotificationPayload: Sendable, Codable, Hashable {
    public let jobID: UUID
    public let accountScope: String?
    public let appRecordID: UUID?
    public let intendedTarget: VelaRouteTarget
    public let presentationTitle: String
    public let symbolName: String

    public init(
        jobID: UUID,
        accountScope: String? = nil,
        appRecordID: UUID? = nil,
        intendedTarget: VelaRouteTarget,
        presentationTitle: String,
        symbolName: String
    ) {
        self.jobID = jobID
        self.accountScope = accountScope
        self.appRecordID = appRecordID
        self.intendedTarget = intendedTarget
        self.presentationTitle = presentationTitle
        self.symbolName = symbolName
    }

    public func resolveRoute(
        existingJobs: [JobRecord],
        activeAccountID: String?
    ) -> NotificationRouteResolution {
        if let requiredScope = accountScope, requiredScope != activeAccountID {
            return .accountScopeMismatch(
                requiredAccountScope: requiredScope,
                activeAccountScope: activeAccountID
            )
        }

        guard let matchedJob = existingJobs.first(where: { $0.id == jobID }) else {
            return .taskRemoved(
                fallbackDestination: .library,
                message: "This task was removed."
            )
        }

        if let jobAccount = matchedJob.accountID, jobAccount != activeAccountID {
            return .accountScopeMismatch(
                requiredAccountScope: jobAccount,
                activeAccountScope: activeAccountID
            )
        }

        return .openTarget(intendedTarget)
    }
}

public enum VelaURLRouter: Sendable {
    public static let allowedFileExtensions: Set<String> = [
        "ipa",
        "p12",
        "mobileprovision",
        "velabackup",
    ]

    /// Pure parser for `vela://` deep links and supported local import files.
    /// Rejects unexpected schemes, unknown hosts, malformed IDs, and path escapes.
    /// Never mutates state.
    public static func parse(
        _ url: URL,
        stagingIDProvider: () -> UUID = UUID.init
    ) throws -> DeepLinkRequest {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            throw VelaError.networkBlocked(
                stage: "url_routing",
                summary: "This link is missing a valid scheme.",
                code: "URL_MISSING_SCHEME"
            )
        }

        if scheme == "file" {
            return try parseFileURL(url, stagingIDProvider: stagingIDProvider)
        }

        guard scheme == "vela" else {
            throw VelaError.networkBlocked(
                stage: "url_routing",
                summary: "Unsupported link scheme '\(scheme)'.",
                code: "URL_UNSUPPORTED_SCHEME"
            )
        }

        return try parseVelaSchemeURL(url)
    }

    private static func parseFileURL(
        _ url: URL,
        stagingIDProvider: () -> UUID
    ) throws -> DeepLinkRequest {
        let rawPath = url.path
        if rawPath.isEmpty || rawPath.contains("\0") {
            throw VelaError.archiveUnsafe(
                stage: "url_routing",
                summary: "The selected file path is invalid.",
                code: "FILE_URL_INVALID"
            )
        }
        let components = rawPath.split(separator: "/")
        if components.contains("..") {
            throw VelaError.archiveUnsafe(
                stage: "url_routing",
                summary: "File paths containing parent traversal are rejected.",
                code: "FILE_URL_TRAVERSAL"
            )
        }

        let ext = url.pathExtension.lowercased()
        guard allowedFileExtensions.contains(ext) else {
            throw VelaError.archiveUnsafe(
                stage: "url_routing",
                summary: "Unsupported file type '.\(ext)'.",
                code: "FILE_URL_UNSUPPORTED_EXTENSION"
            )
        }

        switch ext {
        case "ipa", "velabackup":
            return DeepLinkRequest(
                rawURL: url,
                target: .importReview(stagingID: stagingIDProvider()),
                requiresUserConfirmation: true,
                sourceDescription: ext == "ipa" ? "IPA file import" : "Vela backup archive"
            )
        case "p12", "mobileprovision":
            return DeepLinkRequest(
                rawURL: url,
                target: .signingIdentity(fingerprint: nil),
                requiresUserConfirmation: true,
                sourceDescription: ext == "p12" ? "Signing identity file" : "Provisioning profile file"
            )
        default:
            throw VelaError.archiveUnsafe(
                stage: "url_routing",
                summary: "Unsupported file type.",
                code: "FILE_URL_UNSUPPORTED_EXTENSION"
            )
        }
    }

    private static func parseVelaSchemeURL(_ url: URL) throws -> DeepLinkRequest {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw VelaError.networkBlocked(
                stage: "url_routing",
                summary: "The Vela link is missing a route destination.",
                code: "URL_MISSING_HOST"
            )
        }

        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        let queryMap: [String: String] = (components.queryItems ?? []).reduce(into: [:]) { acc, item in
            if let value = item.value, !value.isEmpty {
                acc[item.name] = value
            }
        }

        switch host {
        case "app":
            guard pathSegments.count == 1, let appID = UUID(uuidString: pathSegments[0]) else {
                throw invalidRouteError("URL_INVALID_APP_ID")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .libraryApp(appID: appID),
                requiresUserConfirmation: false,
                sourceDescription: "Library app link"
            )

        case "store":
            guard pathSegments.count == 2,
                  !pathSegments[0].isEmpty,
                  !pathSegments[1].isEmpty else {
                throw invalidRouteError("URL_INVALID_STORE_LISTING")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .storeListing(sourceID: pathSegments[0], bundleIdentifier: pathSegments[1]),
                requiresUserConfirmation: false,
                sourceDescription: "Store listing link"
            )

        case "job":
            guard pathSegments.count == 1, let jobID = UUID(uuidString: pathSegments[0]) else {
                throw invalidRouteError("URL_INVALID_JOB_ID")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .job(jobID: jobID, accountScope: queryMap["account"]),
                requiresUserConfirmation: false,
                sourceDescription: "Activity job link"
            )

        case "import":
            guard pathSegments.count == 1, let stagingID = UUID(uuidString: pathSegments[0]) else {
                throw invalidRouteError("URL_INVALID_STAGING_ID")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .importReview(stagingID: stagingID),
                requiresUserConfirmation: true,
                sourceDescription: "Import review link"
            )

        case "identity":
            guard pathSegments.count <= 1 else {
                throw invalidRouteError("URL_INVALID_IDENTITY")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .signingIdentity(fingerprint: pathSegments.first),
                requiresUserConfirmation: true,
                sourceDescription: "Signing identity link"
            )

        case "capacity":
            guard pathSegments.count <= 1 else {
                throw invalidRouteError("URL_INVALID_CAPACITY")
            }
            let jobID = pathSegments.first.flatMap(UUID.init(uuidString:))
            if pathSegments.count == 1 && jobID == nil {
                throw invalidRouteError("URL_INVALID_CAPACITY_JOB_ID")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .fullCapacity(forJobID: jobID),
                requiresUserConfirmation: false,
                sourceDescription: "Device capacity link"
            )

        case "help":
            let appID = queryMap["app"].flatMap(UUID.init(uuidString:))
            let jobID = queryMap["job"].flatMap(UUID.init(uuidString:))
            if queryMap["app"] != nil && appID == nil {
                throw invalidRouteError("URL_INVALID_HELP_APP_ID")
            }
            if queryMap["job"] != nil && jobID == nil {
                throw invalidRouteError("URL_INVALID_HELP_JOB_ID")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .contextualHelp(anchorAppID: appID, anchorJobID: jobID),
                requiresUserConfirmation: false,
                sourceDescription: "Contextual help link"
            )

        case "settings":
            guard pathSegments.count <= 1 else {
                throw invalidRouteError("URL_INVALID_SETTINGS")
            }
            return DeepLinkRequest(
                rawURL: url,
                target: .settings(section: pathSegments.first),
                requiresUserConfirmation: false,
                sourceDescription: "Settings link"
            )

        default:
            throw VelaError.networkBlocked(
                stage: "url_routing",
                summary: "Unrecognized Vela route '\(host)'.",
                code: "URL_UNKNOWN_HOST"
            )
        }
    }

    private static func invalidRouteError(_ code: String) -> VelaError {
        VelaError.networkBlocked(
            stage: "url_routing",
            summary: "The Vela link parameters are malformed.",
            code: code
        )
    }
}
