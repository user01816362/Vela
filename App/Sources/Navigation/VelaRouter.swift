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
    case httpsImport
    case cloudProviders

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
        case .httpsImport:
            return "httpsImport"
        case .cloudProviders:
            return "cloudProviders"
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
    private static let onboardingCompletedKey = "vela.onboarding.completed"

    public var selectedDestination: RootDestination = .library
    public var libraryPath: [AppDetailSubject] = []
    public var storePath: [AppDetailSubject] = []
    public var selectedSplitSubject: AppDetailSubject?
    public var activeSheet: VelaSheetDestination?
    public var isHelpInspectorPresented: Bool = false
    public var isOnboardingPresented: Bool = !UserDefaults.standard.bool(forKey: "vela.onboarding.completed")
    public var helpAnchorAppID: UUID?
    public var helpAnchorJobID: UUID?
    public var removedTaskBannerMessage: String?
    private var previousSheetStack: [VelaSheetDestination] = []
    private var isReplacingSheetProgrammatically: Bool = false

    public init() {}

    public func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
        isOnboardingPresented = false
    }

    public func replayOnboarding() {
        previousSheetStack.removeAll()
        activeSheet = nil
        isHelpInspectorPresented = false
        isOnboardingPresented = true
    }

    public func presentSheet(_ destination: VelaSheetDestination, preservingCurrent: Bool = false) {
        if preservingCurrent, let current = activeSheet, current.id != destination.id {
            if previousSheetStack.last?.id != current.id {
                previousSheetStack.append(current)
            }
            isReplacingSheetProgrammatically = true
        } else if !preservingCurrent {
            previousSheetStack.removeAll()
        }
        activeSheet = destination
        isReplacingSheetProgrammatically = false
    }

    public func handleSheetDismissed() {
        guard !isReplacingSheetProgrammatically else { return }
        guard activeSheet == nil, let restored = previousSheetStack.popLast() else { return }
        activeSheet = restored
    }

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
            previousSheetStack.removeAll()
            activeSheet = nil

        case .storeListing(let sourceID, let bundleIdentifier):
            let subject = AppDetailSubject.store(sourceID: sourceID, bundleIdentifier: bundleIdentifier)
            selectedDestination = .store
            selectedSplitSubject = subject
            if storePath.last != subject {
                storePath.append(subject)
            }
            previousSheetStack.removeAll()
            activeSheet = nil

        case .job(let jobID, _):
            presentSheet(.activity(selectedJobID: jobID), preservingCurrent: false)

        case .importReview(let stagingID):
            presentSheet(.importReview(stagingID: stagingID), preservingCurrent: false)

        case .signingIdentity:
            presentSheet(.accountAndSettings(initialSection: .signingIdentities), preservingCurrent: activeSheet != nil)

        case .fullCapacity(let jobID):
            presentSheet(.fullCapacity(forJobID: jobID), preservingCurrent: activeSheet != nil)

        case .contextualHelp(let appID, let jobID):
            presentHelp(anchorAppID: appID, anchorJobID: jobID, preferInspector: preferInspector)

        case .settings(let sectionRaw):
            let section = sectionRaw.flatMap(SettingsSectionKind.init(rawValue:))
            presentSheet(.accountAndSettings(initialSection: section), preservingCurrent: activeSheet != nil)
        }
    }

    public func presentHelp(anchorAppID: UUID?, anchorJobID: UUID?, preferInspector: Bool) {
        helpAnchorAppID = anchorAppID
        helpAnchorJobID = anchorJobID
        if preferInspector {
            previousSheetStack.removeAll()
            activeSheet = nil
            isHelpInspectorPresented = true
        } else {
            presentSheet(
                .contextualHelp(anchorAppID: anchorAppID, anchorJobID: anchorJobID),
                preservingCurrent: activeSheet != nil
            )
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
            removedTaskBannerMessage = "Vela could not open this link because its format or destination is unsupported."
            return
        }
        if request.requiresUserConfirmation {
            presentSheet(.deepLinkPreview(request), preservingCurrent: false)
        } else {
            open(request.target)
        }
    }
}
