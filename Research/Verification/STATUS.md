# Vela Verification Status · Initial Implementation Baseline

Recorded 18 December 2026. This folder holds per-feature verification records required by `AGENTS.md` and `Research/FEATURES.md`.

## Codebase Baseline (Zero-Disk Verified)

- **170 pure Swift 6.0 files** (39,468 LOC; max production file 349 lines; 4.8 MB total on disk; zero local build caches).
- **6 Swift Packages** (`VelaCore`, `VelaSigning`, `VelaStore`, `VelaGuests`, `VelaAssistant`, `VelaDesignSystem`) + **21 Swift Testing suites** + universal iOS/iPadOS 27.0+ App + least-privilege `VelaLiveProcess` extension.
- **Localization**: 3 `.xcstrings` catalogs totaling **675 EN + Arabic RTL entries** with 6-form Arabic plural rules, translator comments, and LTR-isolated technical identifiers.
- **Static & Security Gates**: `Scripts/check-vela.sh` (all 15 gates PASS) and `Scripts/check-translations.py` (PASS), hardened via 3 parallel Principal Audit reviews (Packages Swift 6/SDK 27, App UI/Intents/Extension, XcodeGen/CI/i18n/Security/Spec Compliance).

## Honest Status Rule

- **CI Archive / Unit Tests** verify Swift 6 compilation, Xcode 27 iOS/iPadOS linking, Swift Testing suites, entitlements sealing, and localization parity only.
- **Physical Device Verification (iPhone & iPad)** remains **Pending** for all hardware-dependent routes until executed on authorized iPhone and iPad running iOS/iPadOS 27+.
- **Blocked / Unproven Claims**:
  - Direct third-party Apple Account App Store IPA retrieval remains **Blocked** pending verified authorized interface; Store uses honest `Open in App Store` / `Open in TestFlight` handoffs while supporting direct verified AltSource HTTPS downloads and local file imports.
  - Host-to-guest process isolation inside the same app process remains **Pending** physical-device verification; `GuestLaunchCoordinator` defaults to `trustedOwnedFixtureOnly` and refuses to load untrusted binaries into credential-bearing processes.
  - Background refresh and self-renewal continuity remain **Pending** physical-device verification on both iPhone and iPad; self-renewal is explicitly scheduled last and separately journaled.

## Feature Register Summary (V01–V20)

| ID | Area | Package & App Implementation | Unit / Static Status | iPhone Hardware | iPad Hardware |
| --- | --- | --- | --- | --- | --- |
| V01 | First use & two-tab navigation | `VelaCore`, `VelaRootView`, `LibraryScreen`, `StoreScreen` | Implemented · Static Pending CI | Pending | Pending |
| V02 | Library & updates | `LibraryStore`, `LibraryScreen`, `LibraryAppRow` | Implemented · Static Pending CI | Pending | Pending |
| V03 | Import & review | `ArchiveSafetyValidator`, `ImportReviewSheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V04 | Store discovery & regions | `StorefrontCatalog`, `StoreScreen` | Implemented · Unit Tests Ready | Pending | Pending |
| V05 | Sources & release channels | `SourceCatalogEngine`, `StoreSourceSheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V06 | Multi-account & acquisition | `StoreAccountManager`, `AcquisitionRouteResolver` | Implemented · Direct Apple IPA Blocked | Pending | Pending |
| V07 | Queue & staging | `TransferQueueEngine`, `ActivitySheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V08 | Identity recognition | `MachOEntitlementReader`, `ProvisioningProfileReader`, `PKCS12IdentityStore` | Implemented · Unit Tests Ready | Pending | Pending |
| V09 | Signing options & export | `IPASignaturePipeline`, `ReviewOptionsSheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V10 | Device installation | `SigningDecisionEngine`, `ImportReviewSheet` | Implemented · Hardware Route Pending | Pending | Pending |
| V11 | Capacity & reservations | `CapacityPlanner`, `FullCapacitySheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V12 | Swap & recovery | `ManagedSwapPlanner`, `FullCapacitySheet` | Implemented · Unit Tests Ready | Pending | Pending |
| V13 | Renewal & reminders | `RefreshScheduler`, `RefreshScheduleView`, `VelaAppIntents` | Implemented · Unit Tests Ready | Pending | Pending |
| V14 | Guest launch & JIT diagnostics | `TargetEntitlementAuditor`, `GuestLaunchCoordinator`, `SigningIdentitiesView` | Implemented · Unit Tests Ready | Pending | Pending |
| V15 | Containers & versions | `GuestContainerStore`, `CredentialGroupAllocator`, `GuestVersionManager` | Implemented · Unit Tests Ready | Pending | Pending |
| V16 | Backup & cleanup | `EncryptedBackupEngine`, `BackupRestoreView`, `StorageManagementView` | Implemented · Unit Tests Ready | Pending | Pending |
| V17 | Contextual assistance | `VelaAssistant`, `ContextualHelpView`, `MarkdownTranscriptView` | Implemented · Unit Tests Ready | Pending | Pending |
| V18 | Accessibility & appearance | `VelaDesignSystem`, `AccountAndSettingsSheet` | Implemented · Static & Unit Ready | Pending | Pending |
| V19 | Links, privacy & diagnostics | `VelaURLRouter`, `SupportReportBuilder`, `HiddenAppPrivacyGuard` | Implemented · Unit Tests Ready | Pending | Pending |
| V20 | Universal packaging & CI | `project.yml`, `Scripts/*`, `.github/workflows/*` | Configured · Ready for GitHub Actions `xcode-27` | Pending | Pending |
