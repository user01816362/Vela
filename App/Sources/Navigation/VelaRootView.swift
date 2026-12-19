import SwiftUI
import VelaCore
import VelaDesignSystem

struct VelaRootView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let coordinator: VelaAppCoordinator

    private var onboardingPresentationBinding: Binding<Bool> {
        Binding(
            get: {
                coordinator.router.isOnboardingPresented && !coordinator.biometricLock.isLocked
            },
            set: { isPresented in
                if !isPresented {
                    coordinator.router.completeOnboarding()
                }
            }
        )
    }

    var body: some View {
        @Bindable var router = coordinator.router

        ZStack {
            Group {
                if horizontalSizeClass == .compact {
                    CompactRootTabLayout(coordinator: coordinator)
                } else {
                    RegularSplitRootLayout(coordinator: coordinator)
                }
            }
            .sheet(item: $router.activeSheet, onDismiss: {
                coordinator.router.handleSheetDismissed()
            }) { destination in
                VelaSheetContent(coordinator: coordinator, destination: destination)
                    .velaAppearance(coordinator.appearanceMode)
            }
            .fullScreenCover(isPresented: onboardingPresentationBinding) {
                OnboardingView(coordinator: coordinator)
                    .velaAppearance(coordinator.appearanceMode)
            }
            .modifier(VelaSizeClassHelpBridge(
                horizontalSizeClass: horizontalSizeClass,
                router: coordinator.router
            ))

            if coordinator.biometricLock.isLocked {
                AppLockOverlayView(controller: coordinator.biometricLock)
                    .velaAppearance(coordinator.appearanceMode)
                    .zIndex(100)
            }
        }
    }
}

private struct CompactRootTabLayout: View {
    let coordinator: VelaAppCoordinator

    var body: some View {
        @Bindable var router = coordinator.router

        TabView(selection: $router.selectedDestination) {
            Tab("Library", systemImage: "square.stack.3d.up", value: RootDestination.library) {
                NavigationStack(path: $router.libraryPath) {
                    LibraryScreen(coordinator: coordinator)
                        .navigationDestination(for: AppDetailSubject.self) { subject in
                            AppDetailScreen(coordinator: coordinator, subject: subject)
                        }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }

            Tab("Store", systemImage: "bag", value: RootDestination.store) {
                NavigationStack(path: $router.storePath) {
                    StoreScreen(coordinator: coordinator)
                        .navigationDestination(for: AppDetailSubject.self) { subject in
                            AppDetailScreen(coordinator: coordinator, subject: subject)
                        }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: coordinator.activity.activeWorkCount > 0) {
            FloatingActivityPillView(coordinator: coordinator)
        }
    }
}

private struct RegularSplitRootLayout: View {
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    let coordinator: VelaAppCoordinator

    var body: some View {
        @Bindable var router = coordinator.router

        NavigationSplitView(columnVisibility: $columnVisibility) {
            VelaSidebarList(
                router: router,
                activeWorkCount: coordinator.activity.activeWorkCount,
                updateCount: coordinator.library.updateAvailableAppIDs.count
            )
        } content: {
            SplitDestinationContent(coordinator: coordinator)
        } detail: {
            SplitDetailPane(
                coordinator: coordinator,
                selectedSubject: router.selectedSplitSubject
            )
        }
        .inspector(isPresented: $router.isHelpInspectorPresented) {
            ContextualHelpView(coordinator: coordinator, isInspectorMode: true)
                .velaAppearance(coordinator.appearanceMode)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 440)
        }
    }
}

private struct VelaSidebarList: View {
    let router: VelaRouter
    let activeWorkCount: Int
    let updateCount: Int

    var body: some View {
        @Bindable var bindableRouter = router

        List(selection: $bindableRouter.splitDestinationSelection) {
            Label("Library", systemImage: "square.stack.3d.up")
                .tag(RootDestination.library)
                .badge(activeWorkCount)

            Label("Store", systemImage: "bag")
                .tag(RootDestination.store)
                .badge(updateCount)
        }
        .navigationTitle("Vela")
        .listStyle(.sidebar)
    }
}

private struct SplitDestinationContent: View {
    let coordinator: VelaAppCoordinator

    var body: some View {
        Group {
            switch coordinator.router.selectedDestination {
            case .library:
                LibraryScreen(coordinator: coordinator, usesSplitSelection: true)
            case .store:
                StoreScreen(coordinator: coordinator)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if coordinator.activity.activeWorkCount > 0 {
                FloatingActivityPillView(coordinator: coordinator, isStandaloneGlass: true)
            }
        }
    }
}

private struct SplitDetailPane: View {
    let coordinator: VelaAppCoordinator
    let selectedSubject: AppDetailSubject?

    var body: some View {
        NavigationStack {
            if let selectedSubject {
                AppDetailScreen(coordinator: coordinator, subject: selectedSubject)
            } else {
                VelaEmptyStateView(
                    "Select an app",
                    systemImage: "square.stack.3d.up",
                    description: "Choose an app from Library or Store to review its status, versions, and data."
                )
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

private struct VelaSheetContent: View {
    let coordinator: VelaAppCoordinator
    let destination: VelaSheetDestination

    var body: some View {
        switch destination {
        case .importReview(let stagingID):
            ImportReviewSheet(coordinator: coordinator, stagingID: stagingID)

        case .fullCapacity(let jobID):
            FullCapacitySheet(coordinator: coordinator, blockedJobID: jobID)

        case .activity(let jobID):
            ActivitySheet(coordinator: coordinator, initialJobID: jobID)

        case .accountAndSettings(let section):
            AccountAndSettingsSheet(coordinator: coordinator, initialSection: section)

        case .contextualHelp:
            ContextualHelpView(coordinator: coordinator, isInspectorMode: false)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .storeSources:
            StoreSourceSheet(coordinator: coordinator)

        case .storeAccountPicker:
            StoreAccountPickerSheet(coordinator: coordinator)

        case .reviewOptions(let appID):
            ReviewOptionsSheet(coordinator: coordinator, appID: appID)

        case .supportReport:
            SupportReportSheet(coordinator: coordinator)

        case .deepLinkPreview(let request):
            DeepLinkPreviewSheet(coordinator: coordinator, request: request)

        case .httpsImport:
            HTTPSImportSheet(coordinator: coordinator)

        case .cloudProviders:
            CloudProviderSettingsSheet(
                keyStore: coordinator.makeCloudAPIKeyStore(),
                onConfigurationChanged: {
                    _ = await coordinator.syncAssistantProviders(using: coordinator.makeCloudAPIKeyStore())
                }
            )
        }
    }
}

private struct VelaSizeClassHelpBridge: ViewModifier {
    let horizontalSizeClass: UserInterfaceSizeClass?
    let router: VelaRouter

    func body(content: Content) -> some View {
        content
            .onChange(of: horizontalSizeClass) { _, newClass in
                guard newClass == .compact, router.isHelpInspectorPresented else { return }
                router.isHelpInspectorPresented = false
                if router.activeSheet == nil {
                    router.activeSheet = .contextualHelp(
                        anchorAppID: router.helpAnchorAppID,
                        anchorJobID: router.helpAnchorJobID
                    )
                }
            }
    }
}

private extension VelaRouter {
    var splitDestinationSelection: RootDestination? {
        get { selectedDestination }
        set {
            if let newValue {
                selectedDestination = newValue
            }
        }
    }
}
