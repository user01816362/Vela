# Vela Architecture · Pure Swift 6 · iOS & iPadOS 27.0+

Vela is a single universal iPhone and iPad signing and app-management application engineered from scratch in pure Swift 6 for iOS and iPadOS 27.0+.

## Core Product Boundaries

1. **Strictly two permanent destinations**: `Library` (initial screen) and `Store`. Settings lives under the Account avatar; Activity appears only when work exists; Help opens contextually beside blockers or on App Detail.
2. **Three explicit outcomes**:
   - **Install on Device** — Home Screen app with atomic slot reservation and App ID accounting.
   - **Run in Vela** — Guest execution with named data containers, version history, and strict credential-group isolation.
   - **Sign & Export** — Transactional signing, nested-target verification, and export without altering originals.
3. **Strict scope exclusion**: No terminal, CLI, compiler, SDK manager, Git client, reverse-engineering dumper, FairPlay DRM decryption, binary patcher, dylib injector, device spoofer, debugger, or general coding agent.
4. **One universal artifact**: `Vela.ipa` (2 App IDs: `Vela` + `VelaLiveProcess`), targeting iPhone and iPad identically with zero iPad-only or Playgrounds dependencies.
5. **Cloud-first CI**: Zero local Xcode builds or simulator downloads on Mac. All compilation, Swift Testing execution, and IPA packaging run on GitHub Actions (`xcode-27`).
6. **Honest status labeling**: Signed, Installed, Downloaded, Exported, Refreshed, Restored, and Launch Verified are distinct events. Unproven hardware behaviors remain explicitly `Pending` or `Blocked` in `Research/Verification/`.

## Module Dependency Graph

```
VelaApp (iOS/iPadOS 27.0+)
 ├── VelaDesignSystem  (SwiftUI 27 Liquid Glass, neutral palette, RTL/AX primitives)
 ├── VelaAssistant     ──► VelaCore, VelaSigning, VelaStore, VelaGuests
 ├── VelaGuests        ──► VelaCore
 ├── VelaStore         ──► VelaCore
 ├── VelaSigning       ──► VelaCore
 └── VelaCore          (Foundation, Security, CryptoKit, Compression, Network, MetricKit, OSLog)

VelaLiveProcess (.appex)
 └── VelaCore          (Least-privilege: shared Keychain groups ONLY, never host-only group)
```

## Non-Negotiable Engineering Rules

- **Swift 6.0 strict concurrency** (`SWIFT_STRICT_CONCURRENCY = complete`) across every package and app target.
- **iOS 27.0+ minimum** — zero `#available(iOS ...)` legacy branches; verified against shipped SDK 27 `.swiftinterface` (`toolbarMinimizationBehavior`, `glassEffect`, `GlassEffectContainer`, `swipeActionsContainer`, `confirmationDialog(_:item:...)`, `LongRunningIntent`, `IndexedEntityQuery`, `MetricManager`, `SystemLanguageModel`).
- **SwiftUI `@State` macro safety**: every `@State` property is `private`, single declaration per line (never comma-separated), never assigned in `init` when given an inline default.
- **`@Observable` dataflow hygiene**: `@MainActor @Observable final class` stores with `Equatable` stored properties, cached derived values, narrow row inputs, and KeyPath bindings (`@Bindable`).
- **Resizability (iPhone, iPhone Duo foldable, iPad Stage Manager)**: zero `UIScreen.main`, zero `UIDevice.current.userInterfaceIdiom` for layout, zero `UIInterfaceOrientation` layout checks, full 4-orientation iPad support, `UILaunchScreen` configured, no `UIRequiresFullScreen`.
- **Accessibility & i18n**: Dynamic Type (`xSmall`–`AX5`) with zero fixed font sizes or `.minimumScaleFactor` hacks, `@ScaledMetric`, `ViewThatFits`, 44pt targets, VoiceOver labels + once-per-transition announcements, Reduce Motion, Reduce Transparency opaque fallbacks, English + Arabic RTL `.xcstrings` with `#bundle` in packages and LTR-isolated technical tokens.
- **File modularity**: Every Swift source file stays clean and focused (target <= 350 lines). `Research/` is permanently excluded from app targets and `.ipa` artifacts.
