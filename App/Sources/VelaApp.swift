import AppIntents
import BackgroundTasks
import SwiftUI
import UserNotifications
import VelaCore
import VelaDesignSystem

@main
struct VelaApp: App {
    @State private var coordinator = VelaAppCoordinator()
    @State private var notificationDelegate: VelaNotificationRouterDelegate?

    init() {
        AppDependencyManager.shared.add(dependency: VelaIntentStore.shared)
        VelaBackgroundTaskRegistrar.registerAll()
    }

    var body: some Scene {
        WindowGroup {
            VelaRootView(coordinator: coordinator)
                .velaAppearance(coordinator.appearanceMode)
                .onOpenURL { url in
                    guard !coordinator.biometricLock.isLocked else { return }
                    coordinator.router.handleIncomingURL(url)
                }
                .task {
                    installNotificationDelegateIfNeeded()
                    await coordinator.bootstrap()
                }
                .modifier(VelaSceneLifecycleModifier(coordinator: coordinator))
        }
    }

    private func installNotificationDelegateIfNeeded() {
        guard notificationDelegate == nil else { return }
        let delegate = VelaNotificationRouterDelegate { userInfo in
            guard !coordinator.biometricLock.isLocked else { return }
            if let target = VelaNotificationRouterDelegate.routeTarget(from: userInfo) {
                coordinator.router.open(target)
            }
        }
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }
}

@MainActor
private enum VelaBackgroundTaskRegistrar {
    nonisolated static let refreshTaskIdentifier = "app.vela.ios.refresh"
    nonisolated static let cleanupTaskIdentifier = "app.vela.ios.cleanup"

    private static var hasRegistered = false

    static func registerAll() {
        guard !hasRegistered else { return }
        hasRegistered = true
        registerHandler(identifier: refreshTaskIdentifier)
        registerHandler(identifier: cleanupTaskIdentifier)
    }

    nonisolated private static func registerHandler(identifier: String) {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            let handle = BackgroundTaskBox(task: task)
            handle.runOpportunisticCheck(identifier: identifier)
        }
    }

    static func scheduleOpportunisticTasksIfPermitted() {
        let permitted = Bundle.main.object(
            forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers"
        ) as? [String] ?? []

        if permitted.contains(refreshTaskIdentifier) {
            let refreshRequest = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
            refreshRequest.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
            try? BGTaskScheduler.shared.submit(refreshRequest)
        }

        if permitted.contains(cleanupTaskIdentifier) {
            let cleanupRequest = BGProcessingTaskRequest(identifier: cleanupTaskIdentifier)
            cleanupRequest.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
            cleanupRequest.requiresNetworkConnectivity = false
            cleanupRequest.requiresExternalPower = false
            try? BGTaskScheduler.shared.submit(cleanupRequest)
        }
    }
}

private struct BackgroundTaskBox: @unchecked Sendable {
    let task: BGTask

    func runOpportunisticCheck(identifier: String) {
        let worker = Task(priority: .utility) {
            let supportDirectory = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            let dataRoot = supportDirectory.appendingPathComponent("Vela", isDirectory: true)
            let store = AtomicFileStore(rootDirectory: dataRoot)

            if identifier == VelaBackgroundTaskRegistrar.cleanupTaskIdentifier {
                _ = await store.removeDisposableFile(
                    at: "Staging/transient",
                    preservedPreviousGoodFile: true
                )
            }

            let guardMonitor = SystemHealthGuard(store: store)
            await guardMonitor.loadPersistedSentinel()
            _ = await guardMonitor.captureSnapshot(for: dataRoot)
            task.setTaskCompleted(success: !Task.isCancelled)
        }

        task.expirationHandler = {
            worker.cancel()
        }
    }
}

private struct VelaSceneLifecycleModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    let coordinator: VelaAppCoordinator

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .background else { return }
                coordinator.biometricLock.lockIfEnabled()
                VelaBackgroundTaskRegistrar.scheduleOpportunisticTasksIfPermitted()
                Task {
                    _ = await coordinator.syncExpiryReminderNotifications(
                        service: coordinator.notificationService
                    )
                    await coordinator.healthGuard.recordCleanExit()
                }
            }
    }
}
