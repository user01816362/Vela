# Vela Verification Status · Post-Audit Full 4-Pillar Execution Upgrade

Recorded 18 December 2026. This folder holds per-feature verification records required by `AGENTS.md` and `Research/FEATURES.md`.

## Codebase Baseline (Zero-Disk Verified)

- **221 pure Swift 6.0 files** (191 production files, 30 Swift Testing suites; 56,594 LOC; max production file 347 lines; zero local build caches).
- **6 Swift Packages** (`VelaCore`, `VelaSigning`, `VelaStore`, `VelaGuests`, `VelaAssistant`, `VelaDesignSystem`) + universal iOS/iPadOS 27.0+ App + least-privilege `VelaLiveProcess` extension.
- **Localization**: 3 `.xcstrings` String Catalogs totaling **865 EN + Arabic RTL entries** with 6-form Arabic plural rules, translator comments, zero symbol collisions, and LTR-isolated technical identifiers.
- **Static & Security Gates**: `Scripts/check-vela.sh` (all 15 gates PASS) and `Scripts/check-translations.py` (PASS). Automated PR CI (`.github/workflows/pr.yml`) and Nightly Release CI (`.github/workflows/nightly.yml`) both target `xcode-27`.

## Real Execution Capabilities Delivered Across Pillars 1–4

- **Pillar 1 (M1 Real Signing & Export)**: Streaming ZIP64 extractor/writer (`VelaCore`), Mach-O `__LINKEDIT`/`__TEXT` mutation inspection, persisted `.mobileprovision` CMS storage (`ProvisioningProfileStore`), live `.p12` credential loading (`PKCS12IdentityStore`), pure-Swift Apple Code Signature pipeline (`ASN1DERWriter`, `CoreEntitlementsDEREncoder` `0x70`/`0xB0`, `EntitlementRebaser`, `CodeResourcesBuilder`, `CodeDirectoryBuilder` v`0x20400`, `CMSSignatureBuilder` PKCS#7, `MachOCodeSignatureWriter`, `IPABundleCustomizer`, `PureSwiftCodeSigner` + macOS `/usr/bin/codesign --verify --deep --strict` CI test), `.fileExporter` signed IPA export, and `PhotosPicker` + Files custom icon picker.
- **Pillar 2 (M3 Real Store, Downloads, Icons & Updates)**: Region-scoped live iTunes Search/Lookup (`AppStoreCatalogClient` honoring all 177 regions with honest `Open in App Store` handoff), streaming `URLSessionDownloadDelegate` (`LiveTransferDownloader` with P5 redirect SSRF/header-strip guard, unknown-total indeterminate progress, real Pause/Resume/`resumeData`, streaming SHA-256 verification, auto-handoff to Import Review), Library `+` menu (`Files` + `HTTPS URL`), `CgBIPNGNormalizer`/`IPAIconExtractor`/`ArtworkColorExtractor`/`AppIconCache` real icons everywhere, AltSource `screenshotURLs` gallery + fullscreen zoom viewer, expandable interactive version history, `SourceUpdateChecker`, Source Folders assignment/filter, `AltSourceFeed.news`, real domain-change review, and `FloatingActivityPillView`.
- **Pillar 3 (M5 Real Cloud AI, Voice Dictation, Reminders & Backup Hydration)**: `SSELineParser`, `.hostOnly` `CloudAPIKeyStore` + redaction, `CloudSSEStreamingClient` (OpenAI Responses, Anthropic Messages, Google Gemini via `x-goog-api-key` header) + `CloudProviderSettingsSheet`, live diagnostic context wiring (`readinessReport`/`guest`/`store`), native on-device `SFSpeechRecognizer` voice dictation, `VelaGlassBar` composer, real `UNUserNotificationCenter` grouped expiry reminders + tap routing, persisted `EncryptedBackupEngine` snapshots, full `BackupRestoreHydrator` restoring verified embedded `.ipa` files + `GuestContainer` directories, and Storage unlinked disk scan + per-app **Delete Files**.
- **Pillar 4 (Live State, Guest Disk, Privacy & UX)**: Live host-counted `CapacityPlanner` + restart reconciliation, real `GuestContainerStore` disk delete/reset + real bookmark resolution + Rename UI + persisted `GuestCrashTracker` + `CredentialGroupAllocator` counts, `HiddenAppPrivacyGuard` Hide/Unhide + `LocalAuthentication` Face ID/Touch ID/Passcode App Lock, WCAG-verified **OLED True Black** appearance, Settings routing fix, sheet return-stack preservation, and `.github/workflows/pr.yml`.

## Honest Platform Boundaries (Never Faked)

- **Direct Home Screen Installation & Self-Refresh (`installOnDevice`)**: Requires privileged `installd`/RSD device pairing outside public iOS 27 APIs; `Sign & Export` produces a verified cryptographically signed `.ipa`, while Home Screen install and self-renewal remain honestly gated and **Pending** physical-device verification.
- **FairPlay DRM App Store / TestFlight IPAs**: Live region-scoped catalog search routes strictly to **Open in App Store** / **Open in TestFlight**; encrypted binaries (`cryptid != 0`) remain hard-blocked with zero DRM removal.
- **Host-to-Guest Kernel Sandbox Isolation (`runInVela`)**: `GuestLaunchCoordinator` remains fail-closed (`.trustedOwnedFixtureOnly`) until hardware isolation is verified on authorized iPhone & iPad running iOS/iPadOS 27+.

## Feature Register Summary (V01–V20)

| ID | Area | Implementation Status | CI / Unit Status | iPhone Hardware | iPad Hardware |
| --- | --- | --- | --- | --- | --- |
| V01 | First use & two-tab navigation | Real E2E + Notification tap routing + Sheet stack | Verified in CI | Pending | Pending |
| V02 | Library & updates | Real icons + Live `SourceUpdateChecker` + Hide/Unhide | Verified in CI | Pending | Pending |
| V03 | Import & review | Real ZIP64/Mach-O/Icon extraction + HTTPS URL import | Verified in CI | Pending | Pending |
| V04 | Store discovery & regions | Real 177-region iTunes Search + Screenshots + Versions | Verified in CI | Pending | Pending |
| V05 | Sources & release channels | Real HTTPS redirect guard + Folders + News + Origin guard | Verified in CI | Pending | Pending |
| V06 | Multi-account & acquisition | Honest App Store/TestFlight handoffs (DRM Blocked) | Verified in CI | Pending | Pending |
| V07 | Queue & staging | Real `LiveTransferDownloader` + Pause/Resume + Pill | Verified in CI | Pending | Pending |
| V08 | Identity recognition | Real P12 Keychain + Persisted `.mobileprovision` + 4-layer audit | Verified in CI | Pending | Pending |
| V09 | Signing options & export | Real `PureSwiftCodeSigner` + `.fileExporter` + Icon Picker | `codesign --verify` in CI | Pending | Pending |
| V10 | Device installation | Honest stage taxonomy (Hardware route gated) | Verified in CI | Pending | Pending |
| V11 | Capacity & reservations | Real host-counted `CapacityPlanner` + restart reconcile | Verified in CI | Pending | Pending |
| V12 | Swap & recovery | Real backup-aware candidates + host protection | Verified in CI | Pending | Pending |
| V13 | Renewal & reminders | Real `UNUserNotificationCenter` grouped reminders + Shortcuts | Verified in CI | Pending | Pending |
| V14 | Guest launch & JIT diagnostics | Live 4-layer audit + fail-closed `.trustedOwnedFixtureOnly` | Verified in CI | Pending | Pending |
| V15 | Containers & versions | Real disk reset/delete + real bookmarks + Rename + Crash persistence | Verified in CI | Pending | Pending |
| V16 | Backup & cleanup | Persisted snapshots + full IPA/Container hydration + Delete Files | Verified in CI | Pending | Pending |
| V17 | Contextual assistance | Live diagnostics + Cloud SSE (OpenAI/Anthropic/Gemini) + Voice Dictation | Verified in CI | Pending | Pending |
| V18 | Accessibility & appearance | System/Light/Dark/**OLED Black** + 865 EN/AR entries + RTL | Verified in CI | Pending | Pending |
| V19 | Links, privacy & diagnostics | `AppBiometricLockController` + `HiddenAppPrivacyGuard` + Redacted Reports | Verified in CI | Pending | Pending |
| V20 | Universal packaging & CI | `project.yml`, `pr.yml`, `nightly.yml`, inside-out sealing | Automated on `xcode-27` | Pending | Pending |
