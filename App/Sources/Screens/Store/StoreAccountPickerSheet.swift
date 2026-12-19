import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Multi-Apple-Account switcher maintaining isolated sessions, sign-out cache eviction,
/// Finish First authorization guards, and strict separation from developer signing teams.
public struct StoreAccountPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var statusNotice: LocalizedStringResource? = nil
    @State private var pendingSignOutAccount: StoreAccount? = nil

    public let coordinator: VelaAppCoordinator
    private let embedsNavigationStack: Bool

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
        self.embedsNavigationStack = true
    }

    init(coordinator: VelaAppCoordinator, embedsNavigationStack: Bool) {
        self.coordinator = coordinator
        self.embedsNavigationStack = embedsNavigationStack
    }

    public var body: some View {
        if embedsNavigationStack {
            NavigationStack {
                accountListContent
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") {
                                dismiss()
                            }
                        }
                    }
            }
        } else {
            accountListContent
        }
    }

    private var accountListContent: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        return List {
            if let block = coordinator.store.accountSwitchBlock {
                Section {
                    VelaStatusBanner(
                        "Finish current authorization first",
                        message: "\(block.reason)",
                        systemImage: "hand.raised.fill",
                        tone: .attention,
                        actionTitle: "Finish First"
                    ) {
                        coordinator.store.accountSwitchBlock = nil
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            if let statusNotice {
                Section {
                    VelaStatusBanner(
                        statusNotice,
                        systemImage: "checkmark.circle",
                        tone: .neutral
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            accountsSection(palette: palette)
            authenticationBoundarySection(palette: palette)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
        .background(palette.groupedBackground.ignoresSafeArea())
        .velaScrollEdgeFade()
        .navigationTitle("Store Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Sign out of Store account?",
            item: $pendingSignOutAccount,
            titleVisibility: .visible
        ) { account in
            Button("Sign Out", role: .destructive) {
                Task { await signOut(account) }
            }
        } message: { account in
            Text(
                "Signing out of \(account.maskedEmail) clears cached results for this account. Your developer signing team and other accounts remain unchanged.",
                comment: "Confirmation message explaining cache eviction when signing out of a Store account."
            )
        }
        .task {
            await refreshAccountList()
        }
    }

    private func accountsSection(palette: VelaPalette) -> some View {
        Section {
            if coordinator.store.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        "No Apple Accounts Connected",
                        comment: "Title shown when no Store accounts are configured."
                    )
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)

                    Text(
                        "Vela only asks for account authentication when an action requires an official Apple session. Browsing sources and importing IPAs work without signing in.",
                        comment: "Explanation that Store sign-in is optional and never gated behind an account wall."
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(coordinator.store.accounts) { account in
                    accountRow(account, palette: palette)
                }
            }
        } header: {
            Text("Purchasing Accounts", comment: "Section header listing connected Store Apple Accounts.")
        } footer: {
            Text(
                "Switching a Store purchasing account never changes your developer signing team, browsing storefront region, or in-flight downloads.",
                comment: "Footer explaining Store account isolation from developer signing teams and browsing region."
            )
        }
    }

    private func accountRow(_ account: StoreAccount, palette: VelaPalette) -> some View {
        let isActive = account.id == coordinator.store.activePurchasingAccountID

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    LTRIsolatedText(account.maskedEmail, font: .headline)
                        .foregroundStyle(palette.primaryForeground)

                    HStack(spacing: 8) {
                        LTRIsolatedText(account.accountCountryCode, font: .caption, isSelectable: false)
                            .foregroundStyle(palette.secondaryForeground)

                        if isActive {
                            VelaStatusTag("Active", systemImage: "checkmark.circle.fill", tone: .positive)
                        }
                    }
                }
                Spacer(minLength: 8)
                VelaStatusTag(sessionTitle(for: account.sessionState), tone: sessionTone(for: account.sessionState))
            }

            if let lastAuth = account.lastAuthenticatedAt {
                HStack(spacing: 6) {
                    Text("Last verified", comment: "Label before the last authentication date of a Store account.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                    Text(lastAuth, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    accountActionButtons(account: account, isActive: isActive)
                }
                VStack(alignment: .leading, spacing: 8) {
                    accountActionButtons(account: account, isActive: isActive)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func accountActionButtons(account: StoreAccount, isActive: Bool) -> some View {
        if !isActive && account.sessionState != .signedOut {
            Button("Use for Store") {
                Task { await switchAccount(to: account.id) }
            }
            .buttonStyle(.glassProminent)
            .frame(minHeight: 44)
        }

        if account.sessionState == .needs2FA {
            Button("Complete 2FA") {
                statusNotice = LocalizedStringResource(
                    "Complete two-factor verification through Apple's official authentication prompt before switching accounts.",
                    comment: "Notice instructing user to complete official Apple 2FA verification."
                )
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
        } else if account.sessionState == .needsReauth || account.sessionState == .signedOut {
            Button("Reauthenticate") {
                statusNotice = LocalizedStringResource(
                    "Reauthentication uses Apple's official session flow and never asks for your Apple password in an imitation dialog.",
                    comment: "Security notice explaining official reauthentication without fake password sheets."
                )
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
        }

        if account.sessionState != .signedOut {
            Button("Sign Out", role: .destructive) {
                pendingSignOutAccount = account
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
        }
    }

    private func authenticationBoundarySection(palette: VelaPalette) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "Official Authentication Only",
                    comment: "Security guarantee heading in Store Account Picker."
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryForeground)

                Text(
                    "Vela never asks for your Apple Account password in a custom or imitation system sheet. In-flight downloads remain bound to the originating account even if you switch accounts.",
                    comment: "Security guarantee copy explaining no fake password dialogs and download account isolation."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Session Security", comment: "Section header for Store account security guarantees.")
        }
    }

    private func switchAccount(to accountID: String) async {
        statusNotice = nil
        let outcome = await coordinator.storeAccounts.switchPurchasingAccount(to: accountID)
        switch outcome {
        case .switched(let account):
            coordinator.store.accountSwitchBlock = nil
            coordinator.store.activePurchasingAccountID = account.id
            await coordinator.providerRouter.setActiveAccount(account.id)
            await refreshAccountList()
        case .blocked(let block):
            coordinator.store.accountSwitchBlock = block
        case .accountNotFound:
            statusNotice = LocalizedStringResource(
                "Selected account is no longer available.",
                comment: "Notice when an account cannot be found."
            )
        }
    }

    private func signOut(_ account: StoreAccount) async {
        let evicted = await coordinator.storeAccounts.signOut(accountID: account.id)
        coordinator.store.accountSwitchBlock = nil
        await refreshAccountList()
        await coordinator.providerRouter.setActiveAccount(coordinator.store.activePurchasingAccountID)
        statusNotice = LocalizedStringResource(
            "Signed out and cleared \(evicted) cached entries for this account.",
            comment: "Status notice after signing out of a Store account and evicting its private cache."
        )
    }

    private func refreshAccountList() async {
        coordinator.store.accounts = await coordinator.storeAccounts.allAccounts()
        let activeID = await coordinator.storeAccounts.activePurchasingAccount()?.id
        coordinator.store.activePurchasingAccountID = activeID
        await coordinator.providerRouter.setActiveAccount(activeID)
    }

    private func sessionTitle(for state: SessionState) -> LocalizedStringResource {
        switch state {
        case .signedIn: "Signed In"
        case .needs2FA: "2FA Pending"
        case .needsReauth: "Needs Sign-In"
        case .signedOut: "Signed Out"
        }
    }

    private func sessionTone(for state: SessionState) -> VelaStatusTone {
        switch state {
        case .signedIn: .positive
        case .needs2FA, .needsReauth: .attention
        case .signedOut: .neutral
        }
    }
}
