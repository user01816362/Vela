import AppIntents

/// Published Siri & Shortcuts provider matching `App/Resources/AppShortcuts.xcstrings`.
/// Every phrase includes `\(.applicationName)` and provides `shortTitle` + `systemImageName`.
public struct VelaAppShortcuts: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor {
        .grayBlue
    }

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAppsIntent(),
            phrases: [
                "Refresh my apps in \(.applicationName)",
                "Renew expiring apps with \(.applicationName)",
            ],
            shortTitle: "Refresh Apps",
            systemImageName: "arrow.clockwise.circle"
        )

        AppShortcut(
            intent: CheckExpiryIntent(),
            phrases: [
                "Check app expiration in \(.applicationName)",
            ],
            shortTitle: "Check Expiration",
            systemImageName: "clock.badge.checkmark"
        )
    }
}
