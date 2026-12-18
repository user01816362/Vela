import Foundation
import Observation
import VelaCore

/// Canonical detail subject shared seamlessly by Library and Store (V01).
public enum AppDetailSubject: Sendable, Hashable, Identifiable {
    case library(appID: UUID)
    case store(sourceID: String, bundleIdentifier: String)

    public var id: String {
        switch self {
        case .library(let appID):
            return "library:\(appID.uuidString)"
        case .store(let sourceID, let bundleIdentifier):
            return "store:\(sourceID):\(bundleIdentifier)"
        }
    }
}

/// Single top-level sheet presenter to prevent nested modal sheets (V01/V18).
public enum VelaSheetDestination: Sendable, Hashable, Identifiable {
    case importReview(stagingID: UUID)
    case fullCapacity(forJobID: UUID?)
    case activity(selectedJobID: UUID?)
    case accountAndSettings(initialSection: SettingsSectionKind?)
    case contextualHelp(anchorAppID: UUID?, anchorJobID: UUID?)
    case storeSources
    case storeAccountPicker
    case reviewOptions(appID: UUID)
    case supportReport(jobID: UUID?)
    case deepLinkPreview(DeepLinkRequest)

    public var id: String {
        switch self {
        case .importReview(let stagingID):
            return "importReview:\(stagingID.uuidString)"
        case .fullCapacity(let jobID):
            return "fullCapacity:\(jobID?.uuidString ?? "none")"
        case .activity(let jobID):
            return "activity:\(jobID?.uuidString ?? "all")"
        case .accountAndSettings(let section):
            return "settings:\(section?.rawValue ?? "root")"
        case .contextualHelp(let appID, let jobID):
            return "help:\(appID?.uuidString ?? "none"):\(jobID?.uuidString ?? "none")"
        case .storeSources:
            return "storeSources"
        case .storeAccountPicker:
            return "storeAccountPicker"
        case .reviewOptions(let appID):
            return "reviewOptions:\(appID.uuidString)"
        case .supportReport(let jobID):
            return "supportReport:\(jobID?.uuidString ?? "general")"
        case .deepLinkPreview(let request):
            return "deepLink:\(request.rawURL.absoluteString)"
        }
    }
}

public enum SettingsSectionKind: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case signingIdentities
    case appleAccounts
    case refreshSchedule
    case backups
    case storage
    case appearance
    case privacyAndDiagnostics

    public var id: String { rawValue }
}

/// Stable ID-based router (never matches localized strings or icon names — P1).
@MainActor
@Observable
public final class VelaRouter {
    public var selectedDestination: RootDestination = .library
    public var libraryPath: [AppDetailSubject] = []
    public var storePath: [AppDetailSubject] = []
    public var selectedSplitSubject: AppDetailSubject?
    public var activeSheet: VelaSheetDestination?
    public var isHelpInspectorPresented: Bool = false
    public var helpAnchorAppID: UUID?
    public var helpAnchorJobID: UUID?
    public var removedTaskBannerMessage: String?

    public init() {}

    public func open(_ target: VelaRouteTarget, preferInspector: Bool = false) {
        removedTaskBannerMessage = nil
        switch target {
        case .libraryApp(let appID):
            let subject = AppDetailSubject.library(appID: appID)
            selectedDestination = .library
            selectedSplitSubject = subject
            if libraryPath.last != subject {
                libraryPath.append(subject)
            }
            activeSheet = nil

        case .storeListing(let sourceID, let bundleIdentifier):
            let subject = AppDetailSubject.store(sourceID: sourceID, bundleIdentifier: bundleIdentifier)
            selectedDestination = .store
            selectedSplitSubject = subject
            if storePath.last != subject {
                storePath.append(subject)
            }
            activeSheet = nil

        case .job(let jobID, _):
            activeSheet = .activity(selectedJobID: jobID)

        case .importReview(let stagingID):
            activeSheet = .importReview(stagingID: stagingID)

        case .signingIdentity:
            activeSheet = .accountAndSettings(initialSection: .signingIdentities)

        case .fullCapacity(let jobID):
            activeSheet = .fullCapacity(forJobID: jobID)

        case .contextualHelp(let appID, let jobID):
            presentHelp(anchorAppID: appID, anchorJobID: jobID, preferInspector: preferInspector)

        case .settings(let sectionRaw):
            let section = sectionRaw.flatMap(SettingsSectionKind.init(rawValue:))
            activeSheet = .accountAndSettings(initialSection: section)
        }
    }

    public func presentHelp(anchorAppID: UUID?, anchorJobID: UUID?, preferInspector: Bool) {
        helpAnchorAppID = anchorAppID
        helpAnchorJobID = anchorJobID
        if preferInspector {
            activeSheet = nil
            isHelpInspectorPresented = true
        } else {
            activeSheet = .contextualHelp(anchorAppID: anchorAppID, anchorJobID: anchorJobID)
        }
    }

    public func presentNotification(
        _ payload: JobNotificationPayload,
        existingJobs: [JobRecord],
        activeAccountID: String?,
        preferInspector: Bool = false
    ) {
        let resolution = payload.resolveRoute(
            existingJobs: existingJobs,
            activeAccountID: activeAccountID
        )
        switch resolution {
        case .openTarget(let target):
            open(target, preferInspector: preferInspector)
        case .taskRemoved(let fallback, let message):
            selectedDestination = fallback
            removedTaskBannerMessage = message
        case .accountScopeMismatch:
            activeSheet = .storeAccountPicker
        }
    }

    public func handleIncomingURL(_ url: URL) {
        guard let request = try? VelaURLRouter.parse(url) else {
            return
        }
        if request.requiresUserConfirmation {
            activeSheet = .deepLinkPreview(request)
        } else {
            open(request.target)
        }
    }
}
