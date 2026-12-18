# Vela — Spec Completeness, Competitor Benchmark & Upgrade Plan

> **Baseline:** Commit `fd73307` on `main` (green `xcode-27` CI Run `#50233718099`, published `nightly` release).
> **Audited Against:** `START-HERE.md`, `Research/{Interface.md,FEATURES.md,JITLess.md,Chat.md,Zeus-and-peers.md,Peer-workflows.md}`, and peer apps (`Zeus`, `Feather`, `SideStore`, `AltStore`, `LiveContainer`, `FlekDeck`, `SideInstaller`, `ipadn`).
> **Scope Guardrail:** Strictly preserves Vela's calm **2-tab design (`Library` + `Store`)**, pure Swift 6.0, iOS/iPadOS 27.0+, Apple String Catalogs (`en` + `ar` RTL), zero local Mac builds, and zero Rivet/CLI/RE/DRM features.

---

## 1. Executive Verdict

Vela already leads every peer on **architecture, security hygiene, accessibility/RTL craft, 4-layer live entitlement diagnostics, and honest UX**. However, end-to-end execution completeness across V01–V20 is currently **~45%**, because several core workflows stop at staged `.queued` states or unwired package engines:

| Dimension | Vela Today | Best Peer Benchmark | Verdict |
| --- | :---: | --- | --- |
| **2-Tab Navigation & iPad Split/Inspector** | **9.0/10** | Zeus (5 tabs), Feather (4 tabs) | **Vela wins** |
| **Accessibility, Dynamic Type, Arabic RTL & Honesty** | **9.5/10** | Peers (3–6/10) | **Vela leads cleanly** |
| **Pre-Extract Security, Archive Gate & `.hostOnly` Keychain** | **9.0/10** | Feather, SideStore | **Vela wins** |
| **4-Layer Live Entitlement Audit & Redacted Support Report** | **9.0/10** | SideInstaller | **Vela wins** |
| **On-Device IPA Signing, Profile Persistence & Export (M1)** | **2.0/10** | Feather, Zeus | **Gap — Pillar 1** |
| **Live Downloads, URL Import & Pause/Resume Queue (M3)** | **2.0/10** | Feather, FlekDeck | **Gap — Pillar 2** |
| **App Store Search, Region Browsing, Icons & Screenshots (M3)** | **2.5/10** | ipadn, Feather, Zeus | **Gap — Pillar 2** |
| **Source Updates, Folders, News & Domain Guard (M3)** | **4.0/10** | Feather, Zeus | **Gap — Pillar 2** |
| **Expiry Reminders & Backup Restore Hydration (M5)** | **4.5/10** | SideStore, Zeus | **Gap — Pillar 3** |
| **Contextual Help: Cloud SSE, Voice Dictation & Live Context (M5)** | **6.0/10** | LiveContainer | **Gap — Pillar 3** |

---

## 2. Current V01–V20 & Milestone Readiness

| Milestone | Today | Target After Upgrade | Key Remaining Hardware-Only Boundary |
| --- | :---: | :---: | --- |
| **M1 · Signing** | 40% | **95%** | Signing with user-supplied `.p12` + `.mobileprovision` works E2E & verifies with `/usr/bin/codesign` in CI; Portal auto-minting remains separate. |
| **M2 · Device** | 15% | **55%** | Live host slot tracking, `reconcileAfterRestart`, and real `UNUserNotificationCenter` reminders become real; direct Home Screen `installd`/RSD install remains hardware/protocol-gated. |
| **M3 · Store** | 30% | **90%** | Region-scoped iTunes Search/Lookup, real streaming `URLSessionDownloadDelegate`, HTTPS URL import, IPA/remote icons, screenshots, interactive versions, folders, news, and update checks become real; FairPlay DRM downloads stay honestly routed to App Store/TestFlight. |
| **M4 · Guests** | 20% | **55%** | Real container disk delete/reset, real bookmark resolution, Rename UI, `CredentialGroupAllocator`, persisted crash tracker, and backup/restore hydration become real; foreign guest launch stays fail-closed (`.trustedOwnedFixtureOnly`) until hardware isolation is verified. |
| **M5 · Assistance & Polish** | 62% | **95%** | Live `readinessReport`/`guest`/`store` diagnostic wiring, real Cloud SSE (OpenAI/Anthropic/Gemini), Keychain API keys, `SFSpeechRecognizer` voice dictation, `VelaGlassBar` composer, `HiddenAppPrivacyGuard` + `LocalAuthentication` lock, OLED Black, and PR CI workflow. |

---

## 3. Four-Pillar Upgrade Plan (Strictly Inside Vela's 2-Tab Scope)

### Pillar 1 — Real Pure-Swift 6 IPA Signing, Persisted Profiles & Export (M1)
- **`VelaCore`**:
  - Add IEEE 802.3 `CRC32` + `Adler32` (`Storage/CRC32.swift`).
  - Expose `unixMode`/`crc32` on `ArchiveEntryMetadata` and add streaming ZIP64 extraction (`ZIPArchiveExtractor.swift`) and repacking (`ZIPArchiveWriter.swift`) using Apple `Compression` (`COMPRESSION_ZLIB`) with live `SafePath` + decoded size/ratio enforcement and POSIX mode/symlink preservation.
  - Extend `MachOSliceDescriptor` & `MachOHeaderInspector` with `__LINKEDIT`/`__TEXT`/load-command offsets for safe mutation.
- **`VelaSigning`**:
  - Persist raw `.mobileprovision` CMS DER bytes in a new `ProvisioningProfileStore` actor (fixing ephemeral `@State` loss in `SigningIdentitiesView`) and add `PKCS12IdentityStore.loadSigningCredential(for:)` returning live `SecKey` + cert chain.
  - Build pure-Swift Apple Code Signature pipeline: `ASN1DERWriter`, `CoreEntitlementsDEREncoder` (`0x70`/`0xB0`), `EntitlementRebaser`, `CodeResourcesBuilder` (v2 streaming SHA-1/SHA-256), `CodeDirectoryBuilder` (v`0x20400`, `CS_EXECSEG_MAIN_BINARY`), `CMSSignatureBuilder` (PKCS#7 SignedData w/ `CDHashes` + `CDHashes2` via `SecKeyCreateSignature`), `MachOCodeSignatureWriter` (thin + FAT32/FAT64, 2-pass convergence, `MachOEntitlementReader` self-verify), `IPABundleCustomizer`, and concrete `PureSwiftCodeSigner`.
  - Add `PureSwiftCodeSignerTests` including `#if os(macOS)` `/usr/bin/codesign --verify --deep --strict` verification in GitHub Actions CI.
- **`App`**:
  - Wire `IPASignaturePipeline` + `PureSwiftCodeSigner` into `ImportReviewSheet` (`Sign & Export` produces a real signed `.ipa` exported via `.fileExporter` / `ShareLink`), wire `ProvisioningProfileStore` in `SigningIdentitiesView`, and add a custom icon picker + entitlement/profile preview in `ReviewOptionsSheet`.

### Pillar 2 — Real Store Search, Live HTTPS Downloads, Icons, Screenshots & Updates (M3)
- **`VelaCore` & `VelaDesignSystem`**:
  - Add `CgBIPNGNormalizer`, `IPAIconExtractor`, and `ArtworkColorExtractor` (32×32 sRGB saturation-weighted average color feeding `ArtworkTintResolver`), plus `AppIconCache` in `App`.
  - Render real local/remote icons across `LibraryAppRow`, `StoreScreen`, `AppDetailScreen`, `ImportReviewSheet`, and `ActivityJobRow` (replacing monogram-only badges everywhere).
- **`VelaStore`**:
  - Add region-scoped `AppStoreCatalogClient` (`itunes.apple.com/search` & `/lookup` using `browsingRegionCode`, wired into `StoreAccountManager.beginSearch`/`applySearchResponse` race guard, routing honestly to `Open in App Store`).
  - Upgrade `TransferQueueEngine` & `TransferArtifactStorage` for O(1)-memory streaming (`moveDownloadedTempFile`, streaming SHA-256, `resume.dat`), and build `LiveTransferDownloader` (`URLSessionDownloadDelegate` with P5 redirect SSRF/header-strip guard, unknown-total indeterminate progress, real Pause/Resume/Restart, and auto-handoff to `ImportReviewSheet`).
  - Move feed fetching to `HTTPSValidatedFeedFetcher` with full redirect SSRF protection; decode `screenshotURLs` in `AltSourceFeedParser`; add `SourceUpdateChecker` (enforcing `SourceTrustEvaluator` domain-change review + `VersionDecisionStore` skip/pause rules to populate `library.updateAvailableAppIDs`).
- **`App`**:
  - Upgrade Library `+` to a Menu (`Import from Files (.ipa)` / `Download from HTTPS URL...` via `HTTPSImportSheet`), add Pull-to-Refresh update check, activate Library & Store `Updates` tabs, add horizontal screenshot gallery + interactive expandable version history in `AppDetailScreen`, display `AltSourceFeed.news` in Store `Discover`, add Source Folder assignment/filter UI, wire real domain-change Trust/Keep decisions, and add Pause/Resume/Restart/Clear History in `ActivitySheet` (+ compact floating progress pill).

### Pillar 3 — Real Cloud AI SSE Streaming, Voice Dictation, Reminders & Full Backup Hydration (M5)
- **`VelaAssistant` & `App` Help**:
  - Add `SSELineParser` (backed by `UTF8StreamDecoder` for Arabic/emoji/chunk-boundary safety), `CloudAPIKeyStore` (`.hostOnly` Keychain + injected into `RedactionPolicy.customSecrets`), `CloudWireProtocol` + verified OpenAI Responses / Anthropic Messages / Google Gemini (`x-goog-api-key` header) presets, and `CloudSSEStreamingClient` (strict redirect block, pre-send consent check, streaming deltas into `StreamingMarkdownEngine`, Stop/Retry/Stay Offline recovery).
  - Add `CloudProviderSettingsSheet`, wire real `readinessReport`/`guest`/`store` into `HelpDiagnosticInput`, fix `"diagnostics"`/`"accounts"` route key mismatches, add on-device `SFSpeechRecognizer` voice dictation with editable transcript, host the composer in `VelaGlassBar`, and persist help threads via `ModelProviderRouter`.
- **Expiry Reminders (`App`)**:
  - Build `ExpiryReminderNotificationService` (behind `UserNotificationCenterProtocol`), wire real `UNUserNotificationCenter` permission + grouped `UNCalendarNotificationTrigger` alerts from `RefreshScheduler.nextExpiryReminderGroup`, surface denied-permission "Open Settings" guidance, and attach `UNUserNotificationCenterDelegate` in `VelaApp` to route notification taps cleanly via `VelaRouter`.
- **Full Backup Hydration & Storage (`VelaSigning`, `VelaGuests`, `App`)**:
  - Persist `EncryptedBackupEngine` snapshots & deduplicated blobs via `AtomicFileStore`.
  - Add `BackupRestoreHydrator` to archive guest container data on export and fully hydrate verified embedded `.ipa` files + `GuestContainer` directories + extracted icons on `commitStagedRestore()` (handling `.restoreIncomplete` cleanly).
  - Implement real disk scan for `unlinkedDataCandidates` and add per-app **"Delete Files"** action in `StorageManagementView`.

### Pillar 4 — Live State Accuracy, Guest Disk Execution, Privacy & UX Polish
- **Live Capacity & Host Tracking**: Fix `VelaAppCoordinator.bootstrap()` so Vela counts itself as host, calls `CapacityPlanner.reconcileAfterRestart`, reflects unverified external device capacity honestly, and exposes backup support to `ManagedSwapPlanner`.
- **Real Guest Container Execution**: Execute actual container directory reset/delete in `GuestContainerStore.executeAction`, resolve real security-scoped bookmarks in `DefaultExternalFolderAccessibilityChecker`, persist `GuestCrashTracker` via `AtomicFileStore`, clean up deleted version binaries, wire `renameContainer` UI + `CredentialGroupAllocator`.
- **Privacy & Security (`V19`)**: Wire `HiddenAppPrivacyGuard` with Hide/Unhide app action, add optional `LocalAuthentication` (Face ID / Touch ID / passcode) app lock, show explicit banner on invalid deep links, and handle pending deep-link files even when Settings is already mounted.
- **UI/UX Bug Fixes & Polish**: Fix `AccountAndSettingsSheet.destinationView` `.appearance`/`.privacyAndDiagnostics` fallthrough; preserve parent sheet context when opening sub-flows instead of abruptly replacing `router.activeSheet`; add optional **OLED True Black** mode (WCAG-verified); add `.github/workflows/pr.yml` automated PR CI checks.

---

## 4. Non-Overlapping Parallel Execution Waves

1. **Wave 1 (3 Parallel Engineers)**:
   - `1A`: `VelaCore` streaming ZIP64 (`CRC32`, `ZIPArchiveExtractor`, `ZIPArchiveWriter`) + Mach-O `__LINKEDIT` mutation metadata + tests.
   - `1B`: `VelaCore` + `VelaDesignSystem` (`CgBIPNGNormalizer`, `IPAIconExtractor`, `ArtworkColorExtractor`, optional OLED palette) + tests.
   - `1C`: `VelaAssistant` (`SSELineParser`, `CloudAPIKeyStore`) + tests.
2. **Wave 2 (3 Parallel Engineers)**:
   - `2A`: `VelaSigning` (`ProvisioningProfileStore`, `loadSigningCredential`, `ASN1DERWriter`, `CoreEntitlementsDEREncoder`, `EntitlementRebaser`, `CodeResourcesBuilder`, `CodeDirectoryBuilder`, `CMSSignatureBuilder`, `MachOCodeSignatureWriter`, `IPABundleCustomizer`, `PureSwiftCodeSigner` + macOS `codesign --verify` test).
   - `2B`: `VelaStore` (`AppStoreCatalogClient`, `LiveTransferDownloader`, `HTTPSValidatedFeedFetcher`, `SourceUpdateChecker`, `screenshotURLs` parsing + tests).
   - `2C`: `VelaAssistant` (`CloudSSEStreamingClient` + verified presets), `VelaSigning` (persisted `EncryptedBackupEngine`), `VelaGuests` (real disk delete/reset, real bookmark checker, `restoreContainer`, persisted `GuestCrashTracker`) + tests.
3. **Wave 3 (4 Parallel Engineers)**:
   - `3A`: Signing, Profiles, Export, Custom Icon Picker & `AppIconCache` UI (`App`).
   - `3B`: Store Search, Live Downloads, HTTPS Import, Screenshots, Interactive Versions, Folders, News & Activity Pause/Resume/Pill UI (`App`).
   - `3C`: Cloud AI SSE, `CloudProviderSettingsSheet`, Live Diagnostics, Voice Dictation, `VelaGlassBar` Composer & Thread Persistence (`App`).
   - `3D`: `ExpiryReminderNotificationService`, `BackupRestoreHydrator`, Storage Unlinked Scan & Delete Files, `HiddenAppPrivacyGuard` + `LocalAuthentication`, and EN+AR `Localizable.xcstrings` updates (`App`).
4. **Wave 4 (Orchestrator Integration & Cloud Verification)**:
   - Wire `VelaAppCoordinator`, `VelaApp`, `LibraryScreen`, `AppDetailScreen`, `AccountAndSettingsSheet`, `project.yml`, `.github/workflows/pr.yml`, `Research/Verification/STATUS.md`.
   - Run zero-disk static & translation gates (`Scripts/check-vela.sh`, `Scripts/check-translations.py`), push to GitHub, and `gh run watch` `xcode-27` CI + Nightly Release until 100% green.

---

## 5. Honest Platform Boundaries (Never Faked)

- **Direct Home Screen Installation & Self-Refresh**: Requires privileged `installd`/RSD pairing unavailable to public iOS 27 APIs; `Sign & Export` outputs a real cryptographically signed `.ipa` while device install remains honestly gated.
- **FairPlay DRM App Store / TestFlight Binaries**: Live iTunes catalog search provides real discovery, screenshots, and metadata, routing strictly to **Open in App Store** / **Open in TestFlight**; encrypted IPAs remain hard-blocked.
- **Foreign Guest Kernel Isolation**: `GuestLaunchCoordinator` remains locked to `.trustedOwnedFixtureOnly` until physical iOS 27 hardware isolation is proven.
