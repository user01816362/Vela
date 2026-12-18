# What to borrow, what to change and how to tell

Local review of 18 December 2026. Paths start at projects/ unless marked Kova. Each item identifies an observed branch or test, the risk to investigate and a Vela acceptance scenario. No peer app was launched. Existing tests are evidence of intended behavior. They do not show a test passed or a bug occurred on a device.

For the full register use [FEATURES](FEATURES.md). Pair this review with the dedicated LiveContainer, SideStore and Zeus audits. References outside signing supply narrow lessons only. Keep the engineering studio separate.

## P1 · A notification should take me back to the exact job

**Observed.** Kova/App/Sources/Navigation/AdaptiveRootView.swift:280–308 routes taps using icon names and English substrings in localized titles. A miss falls through to the assistant. An inspection match can change the experience mode. Lines 156–164 cover five destinations.

**Risk.** A translated message and a refreshed icon can change the destination even though the operation stayed the same. A tap on a completed download may send the user to an entire catalog instead of the item.

**Vela V01/V19.** Store the job ID, account scope, app record and intended destination independently of presentation. On tap, restore the correct review page. If the job was removed, show “This task was removed” with View Library. Never change modes on behalf of the user. Test English and Arabic with an unfamiliar symbol, two Reader versions and an account switch. No record from another account may appear.

## P2 · Two files named Reader.ipa

**Observed.** feather/Feather/Backend/Observable/DownloadManager.swift:201–220 places files in one FeatherDownloads directory by suggested name, removes an existing destination and then processes the result. Lines 178–198 use a completion callback. A move failure reaches a print statement in the inspected branch. Lines 123–140 permit creating a fresh request when resume data is absent.

**Risk.** Same-name jobs can compete for one path while a previous consumer still needs it. This is a possible interleaving, not a confirmed incident. A fresh request may redownload the whole file. [Apple's download task reference](https://developer.apple.com/documentation/foundation/urlsessiondownloadtask) makes resumption conditional on server support.

**Vela V03/V07.** Use a unique private staging directory per transfer. Preserve server names solely as display suggestions. Commit by verified digest and retain account and source provenance even for identical bytes. Test two servers returning different bytes under the same name while the first importer is paused. Cancel the second. The first must still verify, open and export. If resumption fails, show “Restart download · 86 MB” for a known 86 MB file, or “Restart · size unknown”. Recheck the user's mobile-data choice.

**Related controls.** feather/Feather/Utilities/Handlers/SigningHandler.swift:40–151 separates copying, modification, moving and database entry. A modified-only file needs its own state. After a database failure, recovery must reconcile staged and committed files before retry. Never present “Edited” as “Signed”.

## P3 · A pending row tells me what I can do

**Observed.** FlekDeck/LiveContainerSwiftUI/FlekDeck/Install/FlekInstallTray.swift:60–66,96–102,129–151 distinguishes queued, downloading, preparing, installing, completed and failed. The dismiss callback uses a cancellation accessibility label. Cancelled items are expected to leave immediately.

**Vela V07/V10.** Hide collapses Activity and leaves work running. Cancel stops a cancellable phase. After a device accepts a request, show “Checking installation” if cancellation can no longer be guaranteed. A failed row offers Retry and Details. Completed items persist in History without floating over the next screen. For unknown totals show bytes received and an indeterminate indicator. For measurable progress announce meaningful stage changes with VoiceOver. Follow [Apple progress guidance](https://developer.apple.com/design/human-interface-guidelines/progress-indicators). Test cancel just before and after handoff, late completion after cancellation and opening another app's detail while both progress.

## P4 · Storefront changes and account switches

**Observed.** IPA-Decrypt/apps/macos/App/AccountSwitcher.swift:3–36 separates Store and beta profiles, offers Manage and disables selection during certain operations. This is a macOS UI reference. ipadn/iPadn-iOS/iPadnTests/VersionDateQueryTests.swift:10–131 covers day boundaries, out-of-order dates, unknown dates, a late cancelled query and incomplete results. DownloadConcurrencyTests.swift:14–170 covers session-local identifiers, undo and save failures.

**Vela V04–V07.** Keep region and masked account next to Search. Let users browse a different region while a download continues under its original account. Show “Downloading with a•••@example.com” only in an authorized private view. When a switch would interrupt authorization, explain why and offer Finish First. A browse change never migrates a purchase session. Clear private results on sign-out.

**Test.** Search A, switch to B, then deliver A's response last. B's list and scroll position must remain intact. A regional catalog can list an app without proving it is owned. Label incomplete history “Showing 8 versions · Retry missing dates” instead of “No older versions”. Test a local midnight boundary, two identical task IDs in different sessions and Undo after a new file occupies the original name. [StoreKit app transactions](https://developer.apple.com/documentation/storekit/apptransaction/apptransactionid) alone do not establish cross-publisher library access.

## P5 · Keep trust and provenance visible

**Observed.** ipadecrypt/internal/testflight/download_test.go:51,87 contains rejection tests for absent metadata and untrusted package URLs. siboot/minis/src/download.rs:397–446 hashes received chunks and returns a digest. siboot/README.md marks the project discontinued. These references contribute data-integrity lessons. Neither establishes an authorized Vela acquisition path.

**Vela V03/V05/V06.** Distinguish “Hash calculated” from “Matches trusted publisher digest”. A digest supplied by the same unverified feed cannot independently authenticate a publisher. Inspect every redirect against the approved source policy. Preserve the previous known-good catalog when an update is invalid. On a publisher or domain change, offer Review Changes with old and new domain, version, permission changes and digest status. Do not follow a changed origin with the old session's credentials. Test a valid first URL followed by a disallowed redirect and confirm the second destination receives no authenticated request.

## P6 · Expiring identities and honest recovery

**Observed.** Nyxian/Nyxian/UI/BootSigning.swift:33–53 validates certificate, password, profile, bundle and date, then compares the validated context on recheck. appwright/host/EditRunKit/Sources/EditRunKit/SDK/Install/SDKInstaller.swift:4,78–91,184 separates a retained pause journal, cancellation and commit. The latter concerns SDK installation. Its transaction design transfers to downloads without bringing SDK installation into Vela.

**Vela V08–V10.** Recheck current profile, selected team and identity after a long wait. Compare against the approved plan. If changed, say “Your signing team changed while Reader was waiting” and show Review Again. Bind authorization to a reviewed artifact digest, target set and identity. Preserve downloaded bytes when still authorized. Only repeat an irreversible operation after checking whether it already succeeded. [Apple TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) provides the profile model. Test identity replacement between review and commit, interruption after device acceptance, and an expired profile while offline.

## P7 · A useful support report without leaking a session

**Observed.** SideInstaller/ios-app/ProblemReport.swift:41–74,124–144,169–174 records a failed phase, connection context and three-state Developer Mode. LogRedactor.swift:21–44 masks identifiers. An unknown device state is a useful answer.

**Vela V17/V19.** A failed row opens What happened, What you can do and Technical details. Default to a structured allowlist. Show report preview before copying or sharing. Include stage, route, OS build, app version, relative timestamp and error category. Exclude raw account data, device identifiers, paths, tokens, pairing content and query strings. [OSLog privacy](https://developer.apple.com/documentation/os/oslogprivacy) covers system logging. A custom report, AI context and clipboard each need separate review. Seed fake secrets in nested errors and verify all four destinations independently. Never tell someone to turn on Developer Mode when its state is unknown.

## P8 · Export cancelled, one source broken

**Observed.** Swipterm/Swipterm/Settings/ContainerView.swift:139–147 uses forced URL unwrapping and throwing deletion with try! on export failure and cancellation. A nil URL or thrown file error would trap if reached. No device crash was reproduced. ipsw/cmd/ipsw/cmd/swift_dump_test.go:12–44 tests fail-fast selected work and aggregate failures across a batch. This is a desktop test pattern.

**Vela V05/V12/V13/V16.** Cancel an export after its temporary file has already disappeared. Treat a missing disposable file as cleaned, record other cleanup errors and retain the previous good backup. Show Save Again if verified data remains. In a batch of five independent sources with two failures, keep the three successes, show “3 updated · 2 need attention” and retry only those two. Stop dependent work on a failed integrity check. [Apple FileManager](https://developer.apple.com/documentation/foundation/filemanager) documents replacement and file operations. Test missing files, a full volume and an unavailable Files provider.

## Release comparison

For each scenario capture the starting state, exact trigger, screen reached, user actions, elapsed time, preserved data and final state. Use synthetic accounts and owned fixtures. Compare to a peer only when the same task is available and observed. A source-level risk stays a hypothesis until a controlled reproduction. Publish regression evidence separately from design recommendations.
