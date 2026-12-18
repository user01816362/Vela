# What Zeus 3.7.2 tells us about Vela

**Verdict** — Zeus looks like a distinct SwiftUI implementation with familiar sideloading conventions. There is insufficient evidence to call it a SideStore fork. The most valuable idea is how a single app detail page can follow a user from discovery through installation, renewal and recovery.

## Evidence and limits

I extracted the main arm64 executable of the supplied build 31 into temporary storage and ran both ipsw class-dump and swift-dump with demangling. [Inventory](Inventory.txt) records the IPA hash, tool version, package metadata and comparisons. [Swift dump](Zeus.swift.txt) contains 1,036 Zeus declaration matches including nested entries. [Objective-C dump](Zeus.objc.txt) reports 104 class-list entries. These overlap. [Types](Types.txt) groups by outer name, [States](States.txt) indexes top-level enum cases and [UI keys](UI-keys.txt) combines 1,522 unique keys from nine localization tables. Reproduce locally with [inventory.py](inventory.py) from this directory. Keep the research files out of application builds and releases.

This is static evidence. Compiled metadata exposes fields and choices, not complete method bodies, exact layout, release flags, service availability or a successful device session. Both coming-soon and operational zContainer text exist. No runtime screenshots were supplied. Do not treat a localization key as proof of a shipped feature.

## Follow the actual workflow

Use [Zeus evidence by line](Zeus-audit.md) for UI details, [SideStore and AltStore](SideStore-audit.md) for slot and data transitions, [LiveContainer](LiveContainer-audit.md) for guest lifecycle and [the remaining peers](Peer-workflows.md) for regression scenarios. For modern SideStore, trace OperationStepDefinition.swift before interpreting the standalone legacy operation. A managed swap can involve a helper install and removal of the outgoing app. The term “deactivate” hides that cost.

## Is it a SideStore fork?

- SideStore/README.md explicitly identifies AltStore as its parent. SideStore retains AltStore directories and uses operations such as RefreshAppOperation, MarkAppInactiveOperation and PerformBackupRestoreOperation. Zeus exposes AppLibrary, SigningLine, InstallCoordinator, DeviceJobQueue and AppServices. The dump shows no named SideStore, SideSign or AltStore Swift module among the indexed declarations.
- The executable contains SideStore server names and AltStore source references. Those are evidence of ecosystem compatibility. Zeus also has its own source types, device sessions, installer and queue. The SigningError enum includes zsign, which alone cannot establish the signing implementation.
- A simple name comparison across local Swift files found nine matches with SideStore, including CertificateStore, AppIconView and two refresh intents. SideInstaller shared 15 and ipadn shared 12. For comparison SideStore and AltStore shared 189 names, FlekDeck and LiveContainer shared 134. See Inventory.txt for exact matches.
- This is a heuristic. It compares compiled outer names to source declarations, misses some syntax, ignores Objective-C and C lineage, and can count generic or vendored names. Renaming, static linking and stripping can hide ancestry. Establishing a fork would require stronger provenance such as author attribution, shared commit history or distinctive matching implementation. No percentage of code reuse can be inferred.

## UI reconstruction and feature decisions

The center column describes evidence in this IPA. The right column is the proposed Vela experience. The order of enum cases alone does not prove on-screen position.

| Surface | Zeus evidence | Vela decision |
| --- | --- | --- |
| Navigation | RootTab has Home, Library, Sources, News and Search. RootTabView carries update and news counts. | Library and Store stay permanent. Keep search visible, Sources one tap away and updates visible from Library. No separate news badge. |
| Home | HomeLineup has featured, recent and category shelves. HomeUpdatesShelf, HomeEmptyView and HomeColumns suggest adaptive layouts. | Show relevant updates first. Discover can contain recent releases and categories with a See All route. Hide empty shelves. |
| Library | LibraryTab has installed, notInstalled and updates. Active sections, inactive state, count footers, signed copies and a dedicated Zeus row appear. | Include a selectable Updates filter and make inactive apps findable. Show Vela itself when it consumes capacity or needs refresh. |
| Sources | SourceFolder, SourceFailureCard, SourceReleaseChannel, SourceShareButton and SourceAppPermissions accompany detail and screenshot models. | Add folder organization, share, refresh per source, stale timestamps, release channels and permission changes. Keep healthy sources usable during one failure. |
| News | NewsSubscriptions, filters, following sheets, article blocks, galleries and month sections. | Put opt-in release notes and followed-source updates in Store. Defer a full editorial feed. |
| Search | SearchLandingView and SearchResultsView coexist with SettingsSearchTarget for pages, links and sign-in. | Search apps in Store, offer an explicit scope switch and search Settings separately. Preserve navigation on return. |
| App details | AppPageSubject covers source and library. AppPageContent includes OS bounds, size, wait state and retry. ScreenshotViewer, VersionHistoryView, PermissionsSection, NativeDepictionSections and WebDepiction appear. | Use one canonical detail with source, screenshots, requirements, versions, release notes, permissions and current job. Prefer native content. Never give remote descriptions privileged actions. |
| Visual language | AppPageZoomSource, BannerPatternCanvas, IconPaletteStore, AppActionBar, ProgressRing and ScaledMetric indicate icon color, motion and adaptable controls. | Give artwork a small tinted header. Keep one clear action plus More, with inline progress and Cancel. Respect Reduce Motion. Offer optional true black, accent and alternate icons after accessibility tests. |
| Setup | OnboardingStep includes signing, account, backup, certificate, install, auto-refresh and done. SigningMethod has appleAccount and ownCertificate. | Ask what the person wants to do first. Offer Restore on first launch. Request account or certificate only at review. Setup can resume after leaving Settings. |
| Credentials | OwnCertificateKind has development, adHoc and enterprise. Certificate details, export, revocation and team selection appear. Anisette states include on-device, server and fallback. | Show team, purpose, key match and last verified state. Disclose external dependencies. Never silently send account data to another provider. Require authentication and protected output for any permitted key export. |
| Options | SigningOptions includes display name, bundle ID, version, icon, dylibs and extension removal. AppIDReuseSheet and nested-bundle rows appear. | Put supported identity and icon edits behind Advanced. Explain ID reuse and extension tradeoffs. Preserve original version provenance. Exclude dylib injection. |
| Install | InstallRoute includes device and localServer. InstallStep lists download, sign, send, install and restore. Job waits include queue, Wi-Fi, VPN, address and slot. | Name the dependency and next action. Show only applicable steps. A signed file or sent package is an intermediate result for a device install. |
| Slots | LastSlotOffer, FreeSlotQueuedRow and AppIDReuseSheet align with text about queued reservations and distinct ID budgets. | Reserve capacity atomically. Explain which job holds a slot and allow cancellation. Warn before the last slot. Never automatically swap an app. |
| Containers | ZContainerHandoff, SharedGroupPayload and request kinds cover app, certificate and pairing. Text describes matching teams, shared storage and an external zContainer install. | Treat this as evidence for a companion workflow. Vela targets integrated execution with explicit data, permissions, notifications and extension limitations. Never infer safe guest isolation. |
| Pairing and JIT | DevicePairingKind lists remote and lockdown. LoopbackMethod names Clash Mi, WireGuard and LocalDevVPN. JITStatus includes preparing through stopping. | Distinguish installation readiness from guest readiness. Keep JIT optional. Show prerequisites before asking users to start, and distinguish external dependencies from standalone paths. |
| Refresh | AutoRefreshPace includes every time, daily and every three days. ReminderOffset spans 48 hours to 30 minutes. The IPA declares four intents including refresh and reminder actions. No .appex is packaged here. | Offer opt-in reminders, manual refresh, Shortcuts where tested, skipped reasons and per-app outcomes. Widget intent metadata alone cannot prove a widget ships. |
| Backup | BackupChoices covers App IDs, certificates, pairing, sources, library and app files. Local and Dropbox destinations, retention, password and restore choices appear. | Start with encrypted local backups, restore preview and integrity checks. Separate catalog, IPA and user data. Keep device-bound pairing local. Defer cloud sync and exclude credentials by default. |
| Links and privacy | ZeusLink includes sources, files, setup, refresh and pairing. Privacy, usage sharing, storage and reset have settings entries. | Preview inbound requests and require normal confirmation. Show storage per app. Separate removing a record, deleting stored data and uninstalling. Keep diagnostics opt-in and redacted. |

**Important gap** — SigningMethod.appleAccount establishes a signing choice. SourceStore and StoreListing support a catalog. Neither demonstrates retrieval of an Apple purchase. Treat Vela’s multi-account owned-app downloads and integrated AI as independent requirements.

## A concrete interaction to prototype

    Reader                              More
    Source • version • compatibility
    [ screenshots ]    Permissions    Versions

    Install on Device
    2 installed + 1 queued = 3 of 3 slots
    Sketch is holding the last slot.
    [Review queue]   [Run in Vela if compatible]

After cancellation, recalculate before offering Install. Show the new identifier cost even if the slot is now free. When installation starts, replace the action area with the current stage. If the connection drops, keep Reader selected and show a retry after reconciling device state. A successful install changes the same action to Open. A guest launch instead shows the selected data container. Never mix those histories.

## Other local projects reviewed

These are targeted source and documentation checks. They do not establish runtime parity. Paths are relative to projects/.

| Reference | Evidence and lesson |
| --- | --- |
| AltStore | AltBackup/BackupController.swift separates backup and restore. Verify both before advertising a reversible swap. |
| SideStore | SideStore/Core/Operations and SideBackup/BackupEngine.swift distinguish deactivation, removal, restoration and copy failures. Keep separate user outcomes. |
| LiveContainer | LiveContainerSwiftUI/Views/AppList/LCAppVersionsView.swift models pending downgrades and ignored updates. Utilities/Agent/LCAgentLiveContainerTools.swift includes broad tools. Support per-version decisions and narrower AI permissions. |
| FlekDeck | LiveContainerSwiftUI/FlekDeck/Install/FlekInstallTray.swift separates tray rows and progress. Let people browse while a job runs. |
| SideInstaller | ios-app/ProblemReport.swift separates installation, connectivity and pairing detail. Provide one redacted troubleshooting report. |
| feather | Feather/Backend/Observable/DownloadManager.swift distinguishes archive creation, resume and cancel. Preserve these differences in Activity. |
| ipadn | iPadn-iOS/iPadnTests/DownloadRemovalTransactionTests.swift tests undo, rollback and filename collisions. Adopt those acceptance tests. |
| appwright | GuestInstallerPristineTests.swift uses tree hashes and exported executables. Verify guest preparation leaves imported originals intact. |
| Nyxian | Nyxian/UI/BootSigning.swift separates reading, validating and importing identity. Refresh evidence after a credential change. Exclude the IDE. |
| Swipterm | Swipterm/Settings/ContainerList.swift puts Create and Import in one menu and lists pending creations. Borrow that organization only. |
| IPA-Decrypt | apps/macos/App/AccountSwitcher.swift models a service account menu. Keep account selection next to the task. Exclude decryption. |
| ipadecrypt | internal/testflight/download_test.go distinguishes beta metadata. Preserve beta provenance and use authorized TestFlight handoff. |
| ipsw | cmd/ipsw/cmd/swift_dump.go and class_dump.go provide the inspection context. The installed Homebrew binary generated the dumps. No CLI in Vela. |
| siboot | README marks this project discontinued. minis/src/download.rs distinguishes local and URL inputs. Keep provenance visible and avoid runtime dependency. |

## What remains to verify visually

Capture Home, Library, a source, an app page, install options, a queued job, a full-slot decision and recovery on an authorized device. Record taps, modal count, default actions, scroll retention, text truncation and accessibility labels. Compare the same tasks in Vela. Until then, spacing, exact animations, tab order, feature availability and ease of use remain unverified.
