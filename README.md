# Vela

**Vela** is a standalone, universal iPhone and iPad signing and app-management application built from scratch in **pure Swift 6.0** targeting **iOS and iPadOS 27.0+**.

## Product Focus

- **Two permanent destinations only**: **Library** (default) and **Store**. Settings lives under the Account avatar, Activity appears only when work exists, and Contextual Help opens at the point of failure (sheet on compact widths, collapsible trailing inspector on regular widths).
- **Three explicit outcomes**: **Install on Device**, **Run in Vela**, and **Sign & Export** — never conflated and never silently switched.
- **One universal installable artifact**: `Vela.ipa` (2 App IDs: `Vela` + least-privilege `VelaLiveProcess`), with identical methods across iPhone and iPad.
- **Strictly scoped**: No CLI, terminal, compiler, Git, reverse-engineering dumper, FairPlay DRM decryption, binary patching, dylib injection, device spoofing, or coding agent.
- **Apple's latest standards**: Pure iOS 27 SwiftUI Liquid Glass (neutral palette, System / Light / Dark, zero blue wash), Dynamic Type (`xSmall`–`AX5`), iPhone Duo & iPad Stage Manager resizability, iOS 27 `LongRunningIntent` & `IndexedEntityQuery`, `MetricKit.MetricManager`, `FoundationModels`, and full **English + Arabic RTL** String Catalogs (`.xcstrings`) with 6-form Arabic plural rules and LTR-isolated technical identifiers.

## Organized Codebase Layout

```text
Vela/
├── App/
│   ├── Entitlements/           # Host (.host + shared) vs VelaLiveProcess (shared ONLY)
│   ├── Resources/              # Info.plist, PrivacyInfo.xcprivacy, Assets, EN+AR .xcstrings
│   └── Sources/
│       ├── Navigation/         # Two-tab / split-view VelaRootView & stable-ID VelaRouter
│       ├── State/              # Split @MainActor @Observable stores + VelaAppCoordinator
│       ├── Screens/
│       │   ├── Library/        # LibraryScreen & GestureLockedActionButton rows
│       │   ├── Store/          # Visible search, Region + Account top bar, Sources & Accounts
│       │   ├── Detail/         # Canonical AppDetail, ReviewOptions, GuestContainerSection
│       │   ├── Review/         # Single ImportReview, FullCapacity & DeepLinkPreview
│       │   ├── Activity/       # ActivitySheet & redacted allowlist SupportReportSheet
│       │   ├── Help/           # Offline-first ContextualHelp & cached MarkdownTranscriptView
│       │   └── Account/        # Searchable Settings, SigningIdentities, Refresh, Backups, Storage
│       └── Intents/            # iOS 27 IndexedEntityQuery, LongRunningIntent & AppShortcuts
├── Extensions/
│   └── VelaLiveProcess/        # Isolated guest process extension (zero .host Keychain access)
├── Packages/
│   ├── VelaCore/               # Models, KeychainVault, SafePath, EndpointValidator, ZIP/Mach-O, Health
│   ├── VelaSigning/            # 4-layer SigningDecisionEngine, PKCS#12, Capacity, Swap, Refresh, Backups
│   ├── VelaStore/              # Multi-Account, 177 Storefronts, AltSource Trust, Staged TransferQueue
│   ├── VelaGuests/             # Named Containers, Finite Credential Groups, Leases, Crash Guard, Privacy
│   ├── VelaAssistant/          # Deterministic Diagnostics, Streaming GFM Markdown, Context Budget, Redaction
│   └── VelaDesignSystem/       # Neutral Liquid Glass, WCAG Artwork Tint, Gesture Lock, RTL/AX Primitives
├── Docs/                       # Architecture & engineering contracts
├── Scripts/                    # Zero-disk static, i18n, test, packaging, signability & AltSource scripts
├── .github/workflows/          # Cloud-only GitHub Actions (xcode-27): checks, nightly, release
└── Research/                   # Specifications, peer audits & Verification/STATUS.md (excluded from builds)
```

## Cloud-Only GitHub Actions Builds

Vela is designed for **GitHub Actions only (`xcode-27`)** — zero local Xcode builds or simulator downloads are required on your Mac:

1. **Pull Requests (`.github/workflows/checks.yml`)**: Runs static/resizability/EN+AR localization gates, all Swift Testing suites, and an unsigned iOS 27 archive + `Vela.ipa` signability/entitlement isolation check.
2. **Nightly Releases (`.github/workflows/nightly.yml`)**: Commit-delta gated against the `nightly` tag, publishing `Vela.ipa`, `SHA256SUMS.txt`, and `apps-nightly.json` with toolchain provenance.
3. **Stable Releases (`.github/workflows/release.yml`)**: Validates `vMAJOR.MINOR.PATCH` tags and publishes `Vela.ipa`, `SHA256SUMS.txt`, and `apps.json`.

> **Verification Honesty**: A passing CI archive proves compilation, Swift Testing suites, and entitlement sealing only. Physical-device outcomes across iPhone and iPad are tracked separately in [Research/Verification/STATUS.md](Research/Verification/STATUS.md).
