# Vela · A signing app for iPhone and iPad

Use this document as the project prompt. You are the lead iOS engineer and product designer. Build a new standalone native app named **Vela**. Start in /Users/user/Desktop/Project/dev/Vela. Keep Kova, chat.txt and projects/ read-only. Do not fork Kova, import its packages, reuse its identifiers or inherit its navigation. This brief supersedes earlier requests in the chat.

## One method on iPhone and iPad

Ship one universal app for iPhone on iOS 27+ and iPad on iPadOS 27+. Each device must work independently. An iPhone user must never need an iPad, Swift Playgrounds or a tablet-only setup step. Apply the same rule in reverse. PlayLoader is research material only.

Use the same services, setup steps, prerequisites and recovery paths for first installation, Apple Account access and downloads, IPA import, signing and export, device installation, renewal, slot management, guest launch, backup, restore and AI help. Adapt layout to available space. Keep every core action reachable on a compact iPhone, including actions visible in an iPad sidebar or second window.

For each milestone, run the same scenario on physical iPhone and iPad with comparable OS builds, account type and test app. Record the method, dependencies, outcome and evidence for each device. Test first installation separately from subsequent use. A one-device success leaves the shared requirement open. If platform restrictions block a method, document the exact limitation and investigate a shared alternative. Do not advertise parity until both pass.

## Required product research

Follow [AGENTS.md](AGENTS.md) and maintain the [feature register](Research/FEATURES.md). Start with first installation, Apple Account acquisition, self-refresh and guest isolation. Record evidence for each outcome independently. Research unresolved constraints while continuing work on features that do not depend on them.

Read [Zeus and the other local projects](Research/Zeus-and-peers.md) before sketching screens. Its Vela decisions and tests extend this brief. Use the linked local dumps for evidence only. Preserve the two main destinations and the separate development-project boundary.

Prototype a single app page shared by Store and Library. Test it before, during and after a job. In particular, simulate two simultaneous installs competing for the last slot, a queued cancellation, a free slot with zero App IDs, a stale source, a failed restore and an ignored version. Reserve capacity atomically, reconcile reservations after restart and explain every blocked action. Distinguish Vela’s own queued reservations from an OS-reported limit. Include source folders, opt-in release updates, searchable settings and restore preview without adding tabs.

## Details that define Vela

Read the [workflow index](Research/FEATURES.md#workflow-index) alongside the feature register. These are implementation requirements, pending verification. Keep them inside the current Library, Store, app detail and Activity surfaces.

- **Keep the person's place.** Return to the same search, filter, app and scroll position. A progress notification opens that exact job by stable ID even after changing languages. Preserve VoiceOver focus. A finger pressed on Cancel must never trigger Open when a job completes mid-gesture.
- **Explain what will change.** Show “2 active · 1 reserved by Sketch” and “Reader needs 2 App IDs” separately. Tapping Sketch reveals its place in line. Removing an optional widget recomputes the cost and explains what stops working before confirmation.
- **Respect the chosen version.** Distinguish Skip This Build from Pause Through This Version. Scope both to source and release channel. Leave settings unchanged after a failed downgrade. Show Resume Updates next to the affected app.
- **Respect the chosen data.** Show the current container under Run. A stale link asks for a new selection rather than opening another data set. If an isolated credential group cannot be allocated, stop and explain why. Never silently reuse a group.
- **Make recovery specific.** “Installed · Restore incomplete” offers Retry Restore. It must never reinstall the app as the default retry. If a swap requires a helper or uninstall, identify each step and data exclusions before commitment. If those dependencies violate the promised route, keep the swap unavailable.
- **Keep the result visible.** Show each verified renewal, skipped app and unresolved failure separately. Order eligible apps by expiry, then handle any self-renewal that could terminate Vela as a final, separately journaled step. Verify its outcome after relaunch. Offer Retry Failed without repeating successes.

## The product promise

I want to bring in an app, understand whether it will work on this device, and take the shortest safe path to using it. When I come back tomorrow, tell me what needs attention and let me fix it in place. I should never need to understand provisioning just to get started. When I do need the details, show the actual evidence.

Vela owns three outcomes. **Install on Device** gives a compatible app its own Home Screen presence. **Run in Vela** launches a compatible guest with a selected data container. **Sign & Export** creates a verified signed file for use elsewhere. Never conflate them. The default depends on the goal, actual capabilities and cost to the user. Never silently switch outcomes.

Keep the CLI, terminal, compilation, Git, reverse engineering, dumping, decryption, binary patching, injection, device spoofing, debugger, network inspector and general coding agent in a separate future project. Do not reserve tabs, settings, dependencies or dormant tools for them. Only inspect package metadata needed for signing and compatibility.

## Why start over

The old brief rewarded the number of features. It produced hard-to-find search and region controls, competing tools, too much blue, and two build names people had to decipher. Measure success by tasks completed, interruptions avoided, and data preserved. Every new feature must fit an existing user journey. If it needs another permanent destination, reconsider its scope.

Study the local evidence under /Users/user/Desktop/Project/dev before designing. Record what you verified with file paths and symbols. Treat previous agent reports as leads. Never execute the reference IPA.

| Evidence | Product decision |
| --- | --- |
| chat.txt lines 91–116, 376–379, 521, 1045–1151, 1323–1325, 1744–1752 | Preserve multiple accounts, on-device independence, native design, hosted builds and visible Store controls. The latest request removes the development suite. |
| Research/Zeus-and-peers.md and Research/States.txt | Zeus 3.7.2 type names suggest icon palettes, banners, slot prompts and refresh prompts. Use app identity and one coherent decision screen. Class names alone cannot establish how Zeus behaves. |
| projects/SideStore/SideStore/Core/Operations, especially RefreshAppOperation, BackgroundRefreshAppsOperation and OperationStepDefinition (legacy deactivation is separate) | Trace what can actually refresh, what must be backed up, what can fail halfway and what can be recovered. Compare AltStore and feather for signing and profile selection. |
| projects/LiveContainer/LiveContainerSwiftUI/Views/AppList, LCAppVersionsView, LCDownloadView, LCAltStoreSourcesView, Utilities/LCUtilsExtensions.swift, LiveProcess and MultitaskSupport | Use this customized local copy as the functional reference. Follow import through launch, termination, relaunch and recovery. Some JIT branches hand off to another service or app. Those do not satisfy standalone operation. |
| projects/LiveContainer/LiveContainerSwiftUI/Utilities/Agent and Views/Studio | Study LCAgentSessionManager, LCAgentLiveContainerTools, LCAgentKeychain, LCAgentCheckpointStore, streaming and chat UI. Retain contextual assistance and recovery. Exclude unrestricted file, automation and development tools. |
| projects/ipadn, appwright and FlekDeck | Check account switching, real download progress, sources and guest options against current code. Separate discovery from acquisition and launch rights. |

Check licenses and provenance before reusing any implementation. Design original visuals, copy and flows. Produce a small coverage table for each relevant LiveContainer feature with its Vela location, prerequisites, test and status. Explicitly defer features outside this brief.

## What it should feel like

Prototype the six screens in [Interface](Research/Interface.md). Apply the appearance contract to every screen, including error states and overlays. Preserve the same interaction when switching between light and dark, Arabic and English, compact and expanded layouts.

Use **Library** and **Store** as the only permanent destinations. Open to Library. Keep Import in its toolbar and the account avatar reachable from either destination. Use an activity button with a count only when work exists. Settings lives under the avatar. Help opens from the current task. Give iPad a native split view with persistent selection. Avoid nested sheets.

### Library

First launch shows “Bring in your first app” with Import IPA and Browse Store. No account wall, tutorial carousel, permission sequence or sample apps. Ask for a credential only when the selected action needs it. A returning user sees their apps immediately.

Example with real state substituted at runtime

    Library                                 +    Account
    1 app expires tomorrow                       Refresh
    On device  3 of 3 used                 Manage slots
    Search apps
    All       On Device       In Vela       Files

    Notes Lab       On Device · Expires tomorrow  Refresh
    Sketch          In Vela · Personal                Run
    Reader          IPA · Ready to sign            Review

Use one relevant action per row. Omit irrelevant sections. Keep filters conditional on library contents. Tapping a row opens the version, origin, current mode, data, signing status and history. Put infrequent actions in the detail menu. Make every swipe action available through accessible controls. Clearly distinguish a saved file, signed output, installed app and guest even when they share an identifier.

### Store

Keep search visible on entry. Put the storefront region and active purchasing account at the top. Provide local sections for Discover, Owned and Sources, with Updates when relevant. Search within the selected scope. Preserve query, scroll and selection when navigating back. Changing the browsing region must never silently change the account country or signing team.

Show real app art, publisher, version, size, minimum OS, origin and a clear action. Show version history only from a source that supplies it. No decorative carousel without useful content. Support adding, reviewing, refreshing and removing compatible AltStore-style sources. Show the source domain and meaningful changes before trusting an update. Never merge unrelated publishers on name alone.

Support multiple Apple Accounts with separate sessions, 2FA, reauthentication, sign-out and per-account cached results. Separate Store account from developer team. Switching one must leave the other unchanged. Bind queued downloads to the originating account. Never ask for an Apple password in an imitation system sheet.

**Apple Account downloads are a core research milestone.** Prove discovery, ownership, authorized retrieval and the usability of the result separately. Verify the actual interface and distribution terms. Sign in with Apple alone does not grant purchase or IPA access. Where authorized, implement download, pause, resume, retry, integrity checks and local destination selection. If retrieval is unavailable, label the action Open in App Store or Open in TestFlight. Record the download requirement as blocked. Never report a handoff as a download or imply an encrypted purchase can be re-signed or run. Do not remove DRM.

### Import and review

Files, share input where supported, HTTPS links and source downloads all enter the same pipeline. Validate size, available space, redirects, archive paths, symlinks, expansion limits, bundle structure, platform, architecture, minimum OS, encryption and nested code before changing anything. Preserve the original. Let users cancel and clean up incomplete work.

Show one review screen. Lead with app identity and the recommended action, then a short reason and any consequences. Reveal alternatives inline. Put bundle ID, display name, icon, extension choices, profile mapping and entitlement differences under Advanced. Preserve defaults when possible. Explain lost features or inaccessible data before changing identity or removing an extension. Never silently discard a capability.

Example for a full device with a verified guest route

    Install Reader
    All three device slots are in use, including Vela.
    Run in Vela keeps your other apps installed.
    Reader will open inside Vela with separate app data.

    [Run in Vela]     Manage device slots     Sign & Export

If guest compatibility is unknown, offer a compatibility check. If the user explicitly chose a device install, keep that intent and lead with Manage Slots. Use the same review surface for progress, success and recovery. A network retry must not re-register identifiers or duplicate the job.

## The signing decisions that make Vela useful

Build one testable decision engine shared by the UI, refresh queue and assistant. For each outcome return readiness, evidence, confidence, blockers, cost, next action and last check. Distinguish verified, estimated, unknown and unavailable. Recheck volatile facts at execution. Never guess a paid team from a display name.

1. **Identify Vela itself.** Read permitted host signing and provisioning metadata when present. Show team, profile, expiration, relevant capabilities, certificate fingerprint and evidence source. Handle absent or ambiguous metadata. Invalidate stale results after re-signing or updating Vela.
2. **Find usable credentials.** Match a locally accessible signing identity to the allowed certificate and verify key possession. An embedded profile or public certificate cannot supply the private key. If the matching key is already available, avoid repeat setup. Otherwise explain “Vela recognizes this certificate but needs its signing key.” Offer supported account provisioning or import of a matching password-protected P12 and profile. Never extract keys from other apps.
3. **Check each target.** Validate certificate and profile dates, team, device eligibility where required, bundle IDs, extensions, app groups, keychain groups and allowed entitlements. Distinguish unknown revocation status from valid. Show which target blocks the operation and how to fix it. Do not revoke another certificate automatically.
4. **Plan capacity.** Track device installations, team App ID registrations and credential/profile expiry independently. For the SideStore-style three-app scenario, Vela plus two other counted apps means zero remaining. Show the host explicitly. Extensions can consume additional IDs. Never charge a separate installed-app slot for each extension. Derive actual constraints from the supported route and available evidence. If other installs are invisible, show “2 known · capacity unverified.” Never promise three extra installs.
5. **Sign transactionally.** Stage a copy, preserve identity mappings across updates, sign nested targets in dependency order, verify the final package, then install through a proven route or export. Separate “Signed” from “Installed” and “Launch confirmed.” Keep the prior good version until success. Explain any step that cannot be rolled back.
6. **Keep apps working.** Rank refresh by earliest effective expiry, including Vela itself. Provide Refresh All, per-app retry and a short history. Attempt background refresh only where supported. Show last successful refresh and a manual fallback. Request reminders in context. Never guarantee scheduling or self-refresh without evidence.

### When all slots are occupied

Offer compatible guest launch, a managed swap, or export. For a swap show exactly which app would leave, what data can be preserved, restore requirements and whether registration capacity will actually change. Protect Vela from self-removal. Never automatically remove the least used app. Require a verified recoverable backup before offering a data-preserving swap. If backup or restore is unsupported, disable the managed swap and explain why. A failed replacement must leave a clear recovery path. Test an interrupted swap and a successful restore with real user-created fixture data.

## Run in Vela

Read [LiveContainer, PlayLoader and iOS signing evidence](Research/JITLess.md) and apply its four acceptance tests and [iOS 27 verification matrix](Research/JITLess.md#verification-before-claiming-ios-27-support). Show separate results for the installed host, LiveProcess-equivalent extension, signing identity, test signature, guest compatibility and JIT. A red entitlement row must name the target and failed check. Never tell someone to buy a JIT certificate. Re-importing a key cannot fix an installed entitlement. Keep development-only guest requirements separate from distribution signing and export. Verify authorized App Groups and Keychain membership per target, including groups the extension must never receive. Apply the shared iPhone and iPad requirements to every signing and launch route.

Make the common path one tap after setup. Let each guest have multiple named data containers, a remembered default, version selection and independent backup, restore, duplicate, rename and delete controls. Distinguish deleting an app version from deleting its data. Keep an update reversible and protect data from incompatible downgrades. Detect crash loops and offer safe recovery without relaunching the failing guest.

### Signing and runtime decisions for iOS 27

Follow [the technical recommendations and rationale](Research/JITLess.md#what-vela-should-adopt-and-why). Use Xcode 27 checks to inspect requested capabilities during development. Compare profile authorization, each final signed executable and device behavior separately. Keep the evidence visible in Details. A development tool cannot establish what a later signing service installed.

Reuse signed output only after verifying its integrity, unchanged signing inputs and current authorization. Recheck runtime compatibility after an OS or host update. Never treat a passing test library as proof that a specific guest launches. Use one assessment across the UI and assistant, with a reason and corrective action for each failed operation. Keep unsupported macOS-only entitlements out of both mobile targets.

Prefer a verified JIT-less path for compatible apps. Evaluate host signing compatibility, runtime support and JIT availability independently. A paid certificate alone proves none of them. Show why a guest cannot run. Support additional windows, multitasking and JIT only after proof on the target OS and device. Prevent concurrent writers to the same container. Never require a companion app for the default flow.

**Resolve the trust boundary before real accounts and guests coexist.** A data folder is not a security boundary. Code running with host privileges may reach host files and Keychain items. Prove isolation of signing keys, Store sessions, AI credentials and other guests with a controlled test guest and synthetic secrets. Do not load untrusted code into a credential-bearing process. If safe isolation cannot be demonstrated, keep guest execution restricted to trusted test builds and document the product limitation. Never market a guest as a separate iOS sandbox.

## Help at the point of failure

Apply [the chat contract](Research/Chat.md) for Markdown, streaming, effort, provider compatibility and context compaction. Vela exposes contextual help only. Keep Rivet tools out of this target.

Offer “Explain” beside a blocker and “Ask about this app” on detail. Start with deterministic guidance that works offline. Add optional conversational assistance in a compact sheet with the selected app visible, a clear context summary, streaming, Stop and a link back to the proposed fix. No permanent chat tab.

For “Why can’t I refresh Reader?” use the same evidence as Review. An ideal answer is “Reader’s widget needs a new App ID. Your team has none available. You can wait for an ID to expire or review what changes without the widget.” Offer Review Options. Never fabricate a reset date.

Allow only typed, scoped actions such as explain status, compare routes, inspect a redacted job and prepare a refresh plan. Require normal UI authorization before a change. Revalidate after account changes. Treat imported metadata as untrusted input. Keep credentials, pairing records, full identifiers, app files and raw logs out of model context. Prefer on-device processing where available. Require opt-in and a preview before external processing. The app must remain fully usable with AI disabled.

## Native design and engineering

- Target iOS and iPadOS 27 minimum with the latest compatible Xcode 27 or newer and Swift toolchain. Verify SDK, runner image and release status before implementation. Use native SwiftUI, Observation, structured concurrency and strict concurrency checking. Keep UIKit or lower-level bridges narrow and justified. No Rust rewrite or legacy OS branches. Check runtime capabilities even on the latest OS.
- Use system navigation, lists, typography, SF Symbols and Liquid Glass for navigation and controls. Keep scrolling content legible on stable surfaces. Use neutral backgrounds and restrained icon-derived accents. Avoid a blue wash, glass on every card, oversized headers, tiny labels and stacks of badges. Give Vela an original, simple app icon that remains recognizable in dark and tinted appearances.
- Default to System with Light and Dark overrides. Use semantic colors and text plus symbols for status. Test contrast, VoiceOver order, accessibility text sizes, Reduce Motion, Reduce Transparency, compact phones, landscape, iPad resizing and keyboard navigation. Ship English and Arabic through String Catalogs with plural rules, mirrored navigation and readable left-to-right identifiers in Arabic.
- Keep views thin. Separate Library, Store, Signing, Guest Runtime and Assistance behind small interfaces. Share the app record, evidence model, job queue and secure credential references. Keep secrets out of databases, preferences, telemetry, logs and CI. Partition storage by account, app, version and container using stable IDs. Stream large files, bound concurrency, persist job stages and recover after termination. Never cache a private key in an IPA.
- Aim for one recognizable product and one default installable artifact. Verify entitlements for every embedded target. A runtime toggle cannot cure incompatible signing entitlements. Start with the smallest proven target set. Add an optional variant only after documenting a demonstrated conflict and a plain-language selection rule. Avoid presenting a build matrix to ordinary users.
- Define standalone per operation. List first-install requirements, recurring dependencies, network use, pairing, special entitlements and any external service. Validate development, personal team and paid profiles separately. A hosted build is independent of runtime operation. Never equate signing with permission to install arbitrary software on stock iOS.

## Evidence to check before coding

Use current Apple documentation and record access date, OS build, toolchain, device, account type and evidence for each capability. Distinguish documented support, local reference behavior, device-tested results and open questions.

- [iOS and iPadOS 27 release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes) and [Xcode support](https://developer.apple.com/support/xcode/) for SDK and deployment choices.
- [Apple developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account/) for Personal Team limits. Apple describes up to ten App IDs with seven-day expiry. Verify the separate active-app limit on device.
- [TN3125 — Inside Code Signing, Provisioning Profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) and [TN2415 — Entitlements Troubleshooting](https://developer.apple.com/library/archive/technotes/tn2415/_index.html) for identity, profile and capability checks.
- [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/), [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass) and [Background Tasks](https://developer.apple.com/documentation/backgroundtasks) for UI and refresh behavior.
- [Apple Platform Security](https://support.apple.com/guide/security/welcome/web) and [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) for the security model and distribution constraints. Document intended distribution separately from technical feasibility.

## Delivery sequence

**First assignment — prove the design before expanding it.** Produce a concise capability matrix and an interactive native prototype covering empty Library, populated Library, Store search and account switch, import review, full slots, missing key, guest detail and refresh recovery. Use clearly marked fixture data only in previews and tests. Walk the same flows in Arabic and English, light and dark. Remove redundant screens before adding services.

In parallel with design work, investigate the four highest-risk claims in isolation. Can a stock target device install and refresh including Vela itself? Can a matching key be used safely? Can an authorized account obtain a usable download? Can a guest run without exposing host secrets? For each, record the smallest reproducible proof, what failed and what the user will see. Keep independent work moving if one proof fails.

| Milestone | Exit test |
| --- | --- |
| 1 · Signing | Import an owned fixture from Files, identify its requirements, match a real identity, sign, verify and export. Wrong password, missing key, expired profile, malicious archive and low storage leave the original intact. |
| 2 · Device | Install and refresh a test app on hardware. Demonstrate Vela counted in a full three-slot scenario, ID exhaustion with a free slot, missed background refresh and failed swap recovery. |
| 3 · Store | Search and change region without visiting Settings. Switch between two accounts during an interrupted download without crossing sessions. Demonstrate authorized retrieval or document the exact unresolved gap. |
| 4 · Guests | Demonstrate JIT-less launch, two independent datasets, version rollback, crash recovery and isolation tests. Record unsupported combinations. |
| 5 · Assistance and polish | Resolve the same failure with AI on and off. Confirm no secrets leave the device. Test localization, accessibility, app updates and recovery from interrupted jobs. |

Use **GitHub Actions only** for builds, archives and automated simulator tests. No local Xcode builds or simulator downloads on this Mac. Use pull-request checks, a main-branch build and a nightly release only for a new passing commit. Make tags idempotent, avoid duplicate builds and include checksums, toolchain versions and concise release notes. Keep signing material out of artifacts. Do not publish or push without authorization. A green archive proves compilation only. Mark unrun hardware tests pending.

At each milestone show the working path, the failure path, evidence and unresolved limits. Walk through import to review in one screen after file selection, a one-tap repeat guest launch, a one-tap refresh for an eligible app and a storefront change directly in Store. Compare against observed Zeus behavior only where evidence exists. Never claim superiority from a feature count.

**Stop scope growth.** A smaller verified release is acceptable. A button that simulates success, a hidden dependency, or an unsupported promise is a release blocker. Keep unproven capabilities in the evidence table until they work.
