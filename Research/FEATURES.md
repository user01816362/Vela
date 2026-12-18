# Vela feature register and proof plan

Reviewed 18 December 2026. The workspace contains design and research files, with no Vela Swift implementation. **Every row is pending on both iPhone and iPad.** The evidence column describes a dependency or reference, never a passing Vela test. Keep this register current when the design changes.

Use [agent instructions](../AGENTS.md) for each row. [Zeus and peers](Zeus-and-peers.md) maps features to local symbols and other projects. [Runtime research](JITLess.md) covers Apple source, PlayLoader, LiveContainer, APFS-independent runtime checks and certificate diagnostics.

## Workflow index

For V01–V20 review [six screen prototypes and appearance requirements](Interface.md). For V17–V19 apply [the chat and model test matrix](Chat.md). All provider and visual results are pending.

| Read when implementing | Detailed review | Hard case |
| --- | --- | --- |
| V01–V07, V09–V13, V16, V18 | [Zeus controls and task states](Zeus-audit.md) | Progress completes while the user presses Stop |
| V07, V10–V13, V16 | [SideStore and AltStore](SideStore-audit.md) | Helper installed but restoration interrupted |
| V02, V05, V09, V14–V19 | [LiveContainer](LiveContainer-audit.md) | Stale links, hidden containers and exhausted credential groups |
| V01–V10, V12–V13, V16–V19 | [Other projects and Kova](Peer-workflows.md) | Filename collisions, obsolete search results and interrupted cleanup |
| V08–V10, V14–V15, V20 | [Signing and runtime](JITLess.md) | Correct signing identity and incompatible installed entitlements |

Use [source fingerprints](Source-snapshot.txt) to check local revisions. The feature register records the outcome. The workflow reviews supply the failure cases. A newer finding supersedes a prior summary when a traced implementation branch contradicts it.

## Decisions that determine feasibility

- **First install and renewal.** Document exactly how Vela reaches a clean device and how it later renews itself. [SideStore's FAQ](https://docs.sidestore.io/docs/faq) describes a VPN-dependent workflow. Reproducing a companion requirement would leave Vela's standalone goal open. Test away from the development machine. Record account, team type, network, pairing, developer mode, provisioning and any companion dependency for each operation.
- **Distribution.** Evaluate development use, ad hoc distribution and eligible marketplace distribution separately. [MarketplaceKit](https://developer.apple.com/documentation/marketplacekit) is scoped to marketplace distribution. Verify eligibility, territory, agreements, OS and specific app authorization. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) section 2.5.2 restricts downloaded executable functionality. Assess applicable rules before selecting a release route. A passing archive establishes no distribution permission.
- **Apple Account downloads.** [StoreKit app transactions](https://developer.apple.com/documentation/storekit/apptransaction/apptransactionid) concern the user's transaction for an app. The reviewed sources did not establish access to a person's entire third-party purchase library or downloadable arbitrary signed IPAs. Keep catalog search, ownership, acquisition, file accessibility and permitted use separate. A link to the App Store or TestFlight is a handoff. Leave direct retrieval unresolved until proven.
- **Guest safety.** A successful launch does not establish isolation. Test with synthetic secrets only. Keep guest execution away from user credentials unless the trust boundary is demonstrated. A dedicated folder or APFS clone alone cannot provide it.

## Coverage and acceptance criteria

| ID and outcome | Evidence to inspect | Test and required result |
| --- | --- | --- |
| V01 First use and navigation | Zeus RootTab, LibraryTab and AppPageSubject | Import without account setup. Library and Store open one canonical app detail. Back preserves selection, query and scroll. |
| V02 Library and updates | Zeus LibraryActiveSection and local LCAppVersionsView.swift | Show saved, signed, installed, inactive and guest copies distinctly. Ignore one release without hiding later releases. Include Vela itself when relevant. |
| V03 Import and review | feather DownloadManager, FlekInstallTray, [URLSession downloads](https://developer.apple.com/documentation/foundation/urlsessiondownloadtask) | Files, links, share input where supported and source downloads converge on Review. Reject traversal, unsafe redirects, malformed archives, incompatible slices and expansion beyond available space. Preserve originals. |
| V04 Store discovery | Zeus HomeLineup and SearchView, ipadn version tests | Search inside Store, change browsing region without changing account country or team, inspect screenshots, publisher, versions, compatibility and release notes. Label missing data. |
| V05 Sources and news | [AltStore update format](https://faq.altstore.io/developers/updating-apps), LCAltStoreSourcesView, Zeus SourceFolder | Add, share, organize, follow and remove sources. Check channel, versions, digest and changed permissions. A stale or malformed feed cannot block healthy feeds or silently replace another publisher. |
| V06 Accounts and acquisition | StoreKit scope above, ipadn AppleAuthenticationTests and DownloadConcurrencyTests | Verify two accounts, reauthentication, 2FA, sign-out and account-specific cache eviction. Switching accounts during transfer cannot relabel ownership. Prove retrieval separately with an authorized fixture. |
| V07 Queue and storage | ipadn DownloadRemovalTransactionTests, Zeus DeviceJobWait | Pause, resume or restart explicitly, cancel, retry and recover after process termination. Handle low disk, interrupted removal and path collisions. Do not duplicate transfers or lose files. |
| V08 Identity recognition | [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles), Nyxian BootSigning.swift | Distinguish recognized host, usable private key, matching profile, trust and expiry. Test missing key, incorrect password, wrong team, offline status, revocation and changed identity. |
| V09 Signing options and export | [Entitlement troubleshooting](https://developer.apple.com/library/archive/technotes/tn2415/), feather SigningHandler | Preview bundle ID, name, icon, extensions and entitlement differences. Preserve original. Verify every nested target and exported file. Recheck after a changed input. Explain lost app data access before identity changes. |
| V10 Device installation | SideInstaller ProblemReport, SideStore InstallAppOperation and distribution evidence above | Test clean installation and update without a helper device. Separate signing, transfer, OS acceptance and actual launch. Recover from interrupted transfer and failed update. |
| V11 Capacity | [Apple Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account), [SideStore FAQ](https://docs.sidestore.io/docs/faq), Zeus FreeSlotQueuedRow | For the documented SideStore free-account scenario, count the installer within three active apps. Track registrations separately, including extension needs. Race two jobs for one slot, cancel one and reconcile after restart. Report unknown external usage honestly. |
| V12 Swap and recovery | AltBackup BackupController, SideBackup BackupEngine and OperationStepDefinition modern backup/install/uninstall path | Protect Vela. Verify backup before removal, interrupt replacement and restore fixture data byte-for-byte. Disable managed swaps when recovery cannot be guaranteed. |
| V13 Renewal and reminders | SideStore BackgroundRefreshAppsOperation, [Apple background guidance](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app) | Manual, batch, self-refresh and optional Shortcuts each require independent evidence. Test offline, missed execution, denied notifications and partial failure. Confirm changed expiry before success. |
| V14 Guest launch and JIT | [LiveContainer diagnostics](https://livecontainer.github.io/docs/faq/jit-less-mode-setup), local fork and [test matrix](JITLess.md) | Verify JIT-less launch on a compatible fixture. Distinguish host configuration, extension readiness, key access, library check, guest crash and actual JIT need. No automatic implication from a paid certificate. |
| V15 Containers and windows | [LiveContainer FAQ](https://livecontainer.github.io/docs/faq), LiveProcess, MultitaskSupport and FlekDeck | Create, duplicate, rename, back up and restore named data sets. Test version rollback, crash recovery, concurrent writers and guest isolation. Record limitations for notifications, extensions and multitasking. |
| V16 Backup and cleanup | Zeus BackupChoices, [Apple storage guidance](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup) | Verify encrypted local backup, wrong password, corruption, partial restore and retention. Distinguish removing a record, deleting files and uninstalling. Preserve unique data. Exclude pairing secrets and credentials by default. |
| V17 Contextual assistance | Local LCAgentSessionManager and [SystemLanguageModel availability](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) | Resolve a failure without AI. Repeat with an available model. Test unsupported devices and languages, stop streaming, account switch, malicious source text, cloud consent and redaction. Never let generated text authorize actions. |
| V18 Accessibility and appearance | [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/), [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass) | Test system, light and dark modes, contrast, VoiceOver, large text, reduced motion and transparency, Arabic RTL, English, compact widths, keyboard and iPad resizing. Test searchable Settings and return to the originating task. |
| V19 Links, privacy and diagnostics | Zeus LinkInbox and PrivacySecuritySettingsView, SideInstaller ProblemReport | Preview external requests, reject unexpected origins and stale confirmations. Test sign-out, redacted diagnostics, app lock where enabled and reset scope. Verify no secrets in links, backups, AI context or logs. |
| V20 Universal packaging and delivery | [Xcode support](https://developer.apple.com/support/xcode/), [iOS 27 notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes) | Verify one artifact on both families with the same method. Inspect final target signatures and profile compatibility. Test CI concurrency, duplicate tags, archive contents, checksums and previous-version upgrade. |
 
## Local evidence worth rechecking

In projects/SideStore, SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift lines 310–321 conditionally sets a free-team capacity limit. AltStore/Core/Model/InstalledApp.swift defines the corresponding property. This is product logic. Do not hard-code it as a universal iOS guarantee. Apple's Personal Team documentation describes ten App ID registrations with seven-day expiry. That is separate from active slots.

In projects/ipadn, iPadn-iOS/iPadnTests/DownloadConcurrencyTests.swift includes tests for session-local progress identifiers, interrupted removal, rollback after persistence failure and undo collisions. Adapt those failure scenarios to Vela's own queue. The reference tests were inspected, not executed here.

## Evidence record template

Create one record per ID and split it when routes have different outcomes. Use explicit statuses of Pending, Verified, Blocked, Failed or Deferred. Never roll up a partial result into a full feature pass.

- **Claim and scope** — User outcome, route, excluded cases and exact product requirement.
- **Sources** — Primary URL, access date, applicable version, peer source path and revision, what each establishes, unresolved contradictions.
- **Dependencies** — Account tier, region, device, first-install and recurring external dependencies, data leaving device and required entitlements.
- **Reproduction** — Owned fixture digest, clean starting state, actions, expected result, negative case and recovery.
- **Results** — Separate iPhone and iPad entries with OS build, Vela commit, signer, actual result and redacted evidence link. Record CI separately.
- **Decision** — Status, limitation shown to the user, next test, retest trigger and any resulting change to the brief.

## How to substantiate improvement

Use identical fixtures and starting conditions for Vela and a running reference. Measure completion rate, taps, blocking dialogs, time to useful feedback, recovery after interruption and preserved data. Compare Store region change, first import, repeat guest launch, renewal, last-slot decisions and failed signing. Record unsupported tasks separately. Do not derive UX scores from Zeus metadata.

Keep experimental JIT, additional windows, cloud backup, decorative appearance options and editorial news clearly distinguished from tested core flows. Keep Rivet's OS downloads, CLI and development tools outside this app.
