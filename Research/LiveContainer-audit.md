# LiveContainer guest workflows · V02, V05, V09, V14–V19

Reviewed 18 December 2026. References are relative to projects/LiveContainer/LiveContainerSwiftUI in the supplied customization. This is a targeted source review. Each Vela choice below is proposed. Every device test remains pending. [Signing and entitlement findings](JITLess.md) cover the separate host, extension, identity and library checks.

## A guest row that remembers what will open

    Atlas    2.1 (88)                         Run
    Work ▾   ·   In Vela           2.2 available

Tap Run for Work. Tap Work to choose another data set for this launch. Give Make Default a separate control and mark the default with a check and spoken label. While running, replace Run with Return to Work. If a data location disappears, offer Reconnect Folder and Choose Another. Never silently substitute Personal.

| Local observation | Vela decision and test |
| --- | --- |
| Models/LCAppModel.swift:251–284 creates a UUID-backed first container. An explicit unknown folder can leave the prior selection in place while the requested name is still used for routing. | Give the first container a readable name. Resolve by immutable identifier before launch. Rename a container, then test both its valid shortcut and a deleted shortcut. The deleted one must open no guest. |
| Models/LCAppModel.swift:279–359 and 664–675 try to focus an existing window, route to another host or prompt when multitasking conflicts. Signing follows routing. | Reuse the existing window for the same container. Use a single writer lease across scenes. Double-tap Run, then send a link while opening. Verify one launch and one delivery after authorization. When busy, show which session would close and keep Cancel available. |
| Models/LCAppModel.swift:359–428 branches into JIT, multitasking and other launch paths. | Show the failing stage, selected container and version. Keep a last successful launch record. After a repeat failure offer Start with New Data, Restore Previous Version or View Diagnostics. Preserve the original data and avoid automatic relaunch loops. |
| Views/AppList/AppSettings/LCAppSettingsView.swift:1263–1296 changes the default on removal and clears both selections when none remain. | Preview the replacement default before detaching. If the active selection differs from the default, changing the default must preserve that selection. Test removing the last container and cancelling creation. |

## Version history with exact promises

Models/LCAppVersionEngine.swift:490–522 orders equivalent offers by preferred source, metadata richness, name and identifier. This is presentation ranking. It does not authenticate publishers. Views/AppList/LCAppVersionsView.swift:244–269 picks the first newer group as a potential downgrade ignore target. That selection itself has no source predicate. Models/LCAppVersionEngine.swift:63–72 matches versions at or below the ignored threshold. The reference behavior can therefore suppress more than one release.

Vela should show version, build, source domain and verified digest status on each offer. Keep the original trusted source selected. A different digest at the same version and build requires a comparison. Never allow richer metadata to change publisher trust. Label two distinct actions **Skip this build** and **Pause through 2.2 (90)**. Scope both to the trusted app, source and channel. Commit a downgrade preference only after successful installation. Offer Resume Updates directly beside the paused status.

Test 2.1 (88), 2.2 (89), 2.2 (90), 2.3 beta and a conflicting mirror. Skipping 89 still offers 90. Pausing through 90 still shows the next eligible stable build. A failed downgrade leaves previous data and preferences intact. An older executable may not understand newer data, so retain a matching checkpoint.

## Data ownership and recovery

| Local observation | Vela decision and test |
| --- | --- |
| Views/AppList/AppSettings/LCAppSettingsView.swift:735–839 creates named containers and imports external directories with scoped access, bookmarks and a nonlocal warning. | Show On This Device or an external provider next to the name. Offer Import a Copy separately from Link Folder. Revoke access and verify that launch, backup and cleanup identify the unavailable data without creating an empty substitute. |
| Views/AppList/AppSettings/LCContainerView.swift:931–1006 distinguishes removing a container, unbinding, clearing credentials and clearing data while retaining LCContainerInfo.plist. The data-clear path also handles WebKit and temporary storage separately. | Use Detach, Reset App Data, Clear Saved Sign-ins and Delete Container as separate actions with explicit impact summaries. Default external folders to Detach. Block mutations while in use. Verify what survives each action with synthetic documents, sessions and preferences. |
| Models/LCContainer.swift:528–558 excludes legacy zero, counts hidden and visible containers, then can reuse a least-used group or pick a random ID when exhausted. Utilities/Shared.swift:169 sets the count to 128. | Unique allocation has a finite budget. Do not guarantee 127 secure guests or silently reuse a group. Simulate exhausted capacity, simultaneous allocation and a restored duplicate. Refuse unsafe allocation and never erase a whole shared group. The UI should explain that storage remains available even when protected sign-in capacity is exhausted. |
| Views/AppList/LCAppListView.swift:663–692 runs enabled cache cleanup once at startup, including hidden apps. Views/AppList/AppSettings/LCAppSettingsView.swift:1161–1189 clears generated icons, cache and temporary files and skips inaccessible scoped folders. | Offer a preview of recoverable cache space. Keep auto-clean opt-in. Skip live sessions. Report “2 cleaned, 1 unavailable” instead of claiming full success. Test cancellation and verify documents, login state and version checkpoints survive. |
| Views/Settings/DataManagement/LCDataManagementView.swift:412–453 checks visible and hidden shared apps before moving unreferenced folders into private storage. | Add Recover Unlinked Data under Storage with size, last changed date and a candidate app when supported by evidence. Stage moves safely. If a destination exists or a provider is offline, preserve both copies and avoid automatic deletion. |
| Utilities/LCLaunchCatalogSync.swift:35–100 includes hidden apps unless strict hiding applies. Views/AppList/LCAppListView.swift:1086–1141 checks hidden lookup and authenticates locked routes. | Test hidden apps across search, shortcuts, recents, notifications, diagnostics and AI context. Hide titles and icons until authorized. Cancel authentication and verify that no launch or pending URL is delivered. |

## Keep the common path short

Place version history under the version label, data actions under the selected data set, and recovery beside the failed action. Use plain-language explanations in both English and Arabic. Keep troubleshooting details copyable with secrets removed. Support a compact iPhone without swipe-only actions. Never surface spoofing, patching, tweak loading or developer automation as guest preferences. The local customization includes development tools that remain outside Vela.
