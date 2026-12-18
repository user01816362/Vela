import Foundation
import UserNotifications
import VelaCore
import VelaSigning

/// Refresh candidate item scheduled for expiry reminder notifications.
public typealias RefreshableAppItem = RefreshCandidate

/// Normalized notification permission state used to keep UI and scheduling honest.
public enum ReminderAuthorizationState: String, Sendable, Equatable, Hashable, Codable {
    case notDetermined
    case authorized
    case denied
    case provisional

    public var allowsScheduling: Bool {
        self == .authorized || self == .provisional
    }
}

/// Outcome of syncing grouped expiry reminder notifications with the OS notification center.
public struct ExpiryReminderSyncResult: Sendable, Equatable, Hashable {
    public let authorizationState: ReminderAuthorizationState
    public let scheduledCount: Int
    public let nextFireDate: Date?

    public init(
        authorizationState: ReminderAuthorizationState,
        scheduledCount: Int,
        nextFireDate: Date?
    ) {
        self.authorizationState = authorizationState
        self.scheduledCount = max(0, scheduledCount)
        self.nextFireDate = nextFireDate
    }
}

/// Value-typed notification request payload bridged cleanly across actor boundaries.
public struct ScheduledExpiryReminderRequest: Sendable, Equatable, Hashable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let route: String
    public let appIDs: [String]

    public init(
        identifier: String,
        title: String,
        body: String,
        fireDate: Date,
        route: String,
        appIDs: [String]
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.route = route
        self.appIDs = appIDs
    }
}

/// Testable abstraction over `UNUserNotificationCenter`.
public protocol UserNotificationCenterProtocol: Sendable {
    func authorizationState() async -> ReminderAuthorizationState
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func pendingRequestIdentifiers() async -> [String]
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async
    func add(_ request: ScheduledExpiryReminderRequest) async throws
}

/// Live `UNUserNotificationCenter` adapter scheduling calendar-triggered local alerts.
public struct SystemUserNotificationCenter: UserNotificationCenterProtocol {
    public init() {}

    public func authorizationState() async -> ReminderAuthorizationState {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return .notDetermined
        case .authorized, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .provisional:
            return .provisional
        @unknown default:
            return .notDetermined
        }
    }

    public func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: options)
    }

    public func pendingRequestIdentifiers() async -> [String] {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return requests.map(\.identifier)
    }

    public func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func add(_ request: ScheduledExpiryReminderRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = .default
        content.userInfo = [
            "route": request.route,
            "appIDs": request.appIDs,
        ]

        let calendar = Calendar.autoupdatingCurrent
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: request.fireDate
        )
        components.calendar = calendar
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let unRequest = UNNotificationRequest(
            identifier: request.identifier,
            content: content,
            trigger: trigger
        )
        try await UNUserNotificationCenter.current().add(unRequest)
    }
}

/// Schedules grouped local expiry reminders while excluding hidden apps and never
/// claiming reminders are active when notification permission is denied.
public actor ExpiryReminderNotificationService {
    public static let requestIdentifierPrefix = "vela.expiry.group."
    public static let refreshScheduleRouteValue = "settings/refreshSchedule"
    public static let remindersEnabledDefaultsKey = "vela.reminders.enabled"
    public static let reminderLeadHoursDefaultsKey = "vela.reminders.leadHours"
    public static let supportedLeadHours: [Int] = [12, 24, 48]

    private static let maxScheduledGroups = 16
    private static let minimumFutureLeadSeconds: TimeInterval = 15

    private let center: any UserNotificationCenterProtocol

    public init(center: any UserNotificationCenterProtocol = SystemUserNotificationCenter()) {
        self.center = center
    }

    public nonisolated static func savedLeadHours(defaults: UserDefaults = .standard) -> Int {
        let saved = defaults.integer(forKey: reminderLeadHoursDefaultsKey)
        return supportedLeadHours.contains(saved) ? saved : 24
    }

    public func authorizationState() async -> ReminderAuthorizationState {
        await center.authorizationState()
    }

    public func requestAuthorization() async -> ReminderAuthorizationState {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await center.authorizationState()
    }

    public func syncExpiryReminders(
        enabled: Bool,
        leadHours: Int,
        items: [RefreshableAppItem],
        scheduler: RefreshScheduler,
        now: Date = Date()
    ) async -> ExpiryReminderSyncResult {
        let pendingIdentifiers = await center.pendingRequestIdentifiers()
        let staleIdentifiers = pendingIdentifiers.filter { $0.hasPrefix(Self.requestIdentifierPrefix) }
        if !staleIdentifiers.isEmpty {
            await center.removePendingNotificationRequests(withIdentifiers: staleIdentifiers)
        }

        let authState = await center.authorizationState()
        guard enabled else {
            return ExpiryReminderSyncResult(
                authorizationState: authState,
                scheduledCount: 0,
                nextFireDate: nil
            )
        }

        guard authState.allowsScheduling else {
            return ExpiryReminderSyncResult(
                authorizationState: authState,
                scheduledCount: 0,
                nextFireDate: nil
            )
        }

        let leadSeconds = TimeInterval(max(1, leadHours) * 3600)
        var remaining = items.filter { item in
            guard !item.appRecord.isHidden, item.isManagedByVela,
                  let expiry = item.effectiveExpiryDate else {
                return false
            }
            return expiry > now
        }

        var groups: [ExpiryReminderGroup] = []
        while !remaining.isEmpty && groups.count < Self.maxScheduledGroups {
            guard let group = scheduler.nextExpiryReminderGroup(
                candidates: remaining,
                leadTimeSeconds: leadSeconds,
                groupingToleranceSeconds: 3600,
                now: now
            ), !group.affectedAppIDs.isEmpty else {
                break
            }
            groups.append(group)
            let consumed = Set(group.affectedAppIDs)
            remaining.removeAll { consumed.contains($0.appRecord.id) }
        }

        var scheduledCount = 0
        var nextFireDate: Date?

        for (index, group) in groups.enumerated() {
            let fireDate = max(group.triggerDate, now.addingTimeInterval(Self.minimumFutureLeadSeconds))
            let epochStamp = Int(group.earliestExpiryDate.timeIntervalSince1970)
            let identifier = "\(Self.requestIdentifierPrefix)\(epochStamp).\(index)"
            let request = ScheduledExpiryReminderRequest(
                identifier: identifier,
                title: Self.notificationTitle(),
                body: Self.notificationBody(for: group),
                fireDate: fireDate,
                route: Self.refreshScheduleRouteValue,
                appIDs: group.affectedAppIDs.map(\.uuidString)
            )
            do {
                try await center.add(request)
                scheduledCount += 1
                if let currentEarliest = nextFireDate {
                    nextFireDate = min(currentEarliest, fireDate)
                } else {
                    nextFireDate = fireDate
                }
            } catch {
                continue
            }
        }

        return ExpiryReminderSyncResult(
            authorizationState: authState,
            scheduledCount: scheduledCount,
            nextFireDate: nextFireDate
        )
    }

    private static func notificationTitle() -> String {
        String(
            localized: "App Signing Expiring Soon",
            comment: "Local notification title when one or more managed apps are approaching expiry."
        )
    }

    private static func notificationBody(for group: ExpiryReminderGroup) -> String {
        let names = group.affectedAppNames
        if names.count == 1, let appName = names.first {
            return String(
                localized: "\(appName) expires soon. Open Vela to refresh signing.",
                comment: "Local notification body for a single expiring app. Value is the app display name."
            )
        }
        let appList = names.formatted()
        return String(
            localized: "\(names.count) apps expire soon: \(appList). Open Vela to refresh signing.",
            comment: "Local notification body for multiple apps expiring together. First value is app count, second is formatted list of app names."
        )
    }
}

private struct SendableUserInfoBox: @unchecked Sendable {
    let userInfo: [AnyHashable: Any]
}

/// Notification center delegate forwarding tapped reminder payloads onto `@MainActor`
/// so `VelaApp` can route directly into `RefreshScheduleView` via `VelaRouter`.
public final class VelaNotificationRouterDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public let onNotificationTap: @MainActor @Sendable ([AnyHashable: Any]) -> Void

    public init(onNotificationTap: @escaping @MainActor @Sendable ([AnyHashable: Any]) -> Void) {
        self.onNotificationTap = onNotificationTap
        super.init()
    }

    public static func routeTarget(from userInfo: [AnyHashable: Any]) -> VelaRouteTarget? {
        guard let route = userInfo["route"] as? String else { return nil }
        if route == ExpiryReminderNotificationService.refreshScheduleRouteValue {
            return .settings(section: SettingsSectionKind.refreshSchedule.rawValue)
        }
        if route.hasPrefix("settings/") {
            let sectionRaw = String(route.dropFirst("settings/".count))
            return .settings(section: sectionRaw.isEmpty ? nil : sectionRaw)
        }
        return nil
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let box = SendableUserInfoBox(userInfo: response.notification.request.content.userInfo)
        let callback = onNotificationTap
        await MainActor.run {
            callback(box.userInfo)
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
