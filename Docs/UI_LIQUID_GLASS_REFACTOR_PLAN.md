# Vela — Official iOS 27 Liquid Glass UI & Onboarding Refactor Plan

> **Evidence-Based Redesign:** Grounded in direct source-code inspection of peer projects (`feather`, `FlekDeck`, `LiveContainer`, `SideStore`, `AltStore`, `SideInstaller`, `ipadn`, `Zeus` audits), official Apple iOS 26/27 Liquid Glass HIG, verified shipped SDK 27 `.swiftinterface` APIs, and a full line-by-line visual audit of all 79 Vela UI & DesignSystem files.

---

## 1. Root Causes Diagnosed & Eliminated

1. **Dead Gray `AccentColor` (`#333838` / `#E0E3E3`) + Black/White Button Slabs** → Replaced with Vela's signature high-contrast **Sapphire/Cobalt brand accent** (`#0066FF` Light / `#3B8BFF` Dark, WCAG AA verified across Light, Dark, and OLED True Black).
2. **`VelaGroupedCard` Wireframe Border Disease & Double-Boxed Nesting** → Removed mandatory gray borders in standard contrast (clean tonal surface hierarchy on proper `groupedBackground`; strong border only for Increased Contrast); eliminated every card-inside-card and banner-inside-card nesting.
3. **Zero True iOS 27 Liquid Glass Chrome** → Adopted verified SDK 27 APIs strictly on the floating Navigation & Control layer: `.tabBarMinimizeBehavior(.onScrollDown)`, `.tabViewBottomAccessory(isEnabled:)` (replacing colliding `.safeAreaInset` pill), `GlassEffectContainer`, `.glassEffect(.regular.interactive(), in: .capsule)`, `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)`, `.scrollEdgeEffectStyle(.soft, for: .all)`, `.backgroundExtensionEffect()`, `ConcentricRectangle`, `ToolbarSpacer(.fixed)`, `.sharedBackgroundVisibility(.hidden)`.
4. **Dead First-Launch Wireframe Empty State** → Built a clean, resumable, 3-step skippable **iOS 27 Liquid Glass Onboarding** (Hero Welcome → Live 4-Mode Appearance Picker including OLED Black → Quick Start Launchpad) inspired by Apple Tips/Journal and `SideInstaller`'s `SetupPageLayout` choreography.
5. **Store's 4 Stacked Chrome Bars & Monotonous Card Wall** → Moved compact Region Flag & Store Account avatar into the navigation toolbar; unified scope + folder filters into one `GlassEffectContainer` pill bar; introduced editorial News hero carousel + crisp icon-first grouped rows.
6. **Tiny 44pt/64pt Icons with Cheap Outer Rings** → Upgraded to authentic Apple squircle proportions (`cornerRadius = size * 0.2237`, `.row = 56pt`, `.card = 64pt`, `.header = 100pt`), `0.5pt` anti-bleed specular hairline, and rich deterministic gradient fallbacks.
7. **App Detail Debug-Inspector Wall** → Transformed into an Apple App Store–caliber editorial detail page: `.backgroundExtensionEffect()` ambient artwork wash, `100pt` hero icon, prominent `.glassProminent` CTA + glass Share button, 4-column horizontal info ribbon (`Version | Size | Min OS | Team`), edge-to-edge `viewAligned` screenshot gallery, clean What's New, and collapsible Technical Verification details.
8. **Pill Soup, Lecture Banners & 4-Button Clutter Rows** → Slimmed `VelaStatusTag`, moved static architecture disclaimers to native `Section` footers, moved secondary row actions into `ellipsis` menus & swipe actions, fixed the nested sheet bug in `ContextualHelpView`, and plumbed `mode: appearanceMode` everywhere so OLED True Black is 100% consistent.
9. **Monochrome Settings & Bloated Inline Appearance Picker** → Added Apple Settings–style vibrant rounded-square `VelaSettingsIconBadge`s and promoted Appearance to a clean pushed visual swatch picker.

---

## 2. Parallel Execution Waves

- **Wave UI-1A (`AccentColor` + `VelaDesignSystem`)**: Brand sapphire accent, borderless-by-default tonal `VelaGroupedCard`, soft-tinted `VelaStatusBanner`, App Store–grade `GestureLockedActionButton`, `56pt`/`100pt` squircle `VelaAppIconBadge`, slim `VelaStatusTag`, `VelaHeroBackdrop`, `VelaSettingsIconBadge`, full OLED Black plumbing, and updated `VelaDesignSystemTests`.
- **Wave UI-1B (Onboarding + Root Liquid Glass Chrome)**: 3-step skippable `OnboardingView` + `OnboardingStepViews`, native `.tabBarMinimizeBehavior(.onScrollDown)` + `.tabViewBottomAccessory` in `VelaRootView`, adaptive `.expanded`/`.inline` `FloatingActivityPillView`.
- **Wave UI-2A (Library & App Detail Editorial Overhaul)**: `GlassEffectContainer` filter bar, Device Slots & Expiry summary card, grouped Library sections, App Store–grade App Detail hero + `.backgroundExtensionEffect()` + horizontal metrics ribbon + edge-to-edge screenshots + collapsible technical details.
- **Wave UI-2B (Store Editorial Overhaul)**: Toolbar region/account pills, single `GlassEffectContainer` scope/folder bar, full-bleed News hero carousel, icon-first rows, clean source/account/region sub-sheets.
- **Wave UI-2C (Import Review, Capacity & Activity Overhaul)**: Concentric app summary, 3 visual selectable destination cards, sticky Liquid Glass CTA dock, decluttered Activity rows with `ellipsis` menus.
- **Wave UI-2D (Contextual Help & Apple Settings Overhaul)**: Fixed nested sheet routing, floating Liquid Glass composer over transparent scroll fade, vibrant `VelaSettingsIconBadge` Settings rows, visual Appearance swatch destination, and full OLED Black plumbing.
- **Wave UI-3 (Orchestrator i18n, Static Checks & Green `xcode-27` Release)**: Merge all new EN+AR keys into `Localizable.xcstrings`, verify `check-vela.sh` (15/15 PASS) & `check-translations.py` (0 collisions), push to GitHub, and `gh run watch` `xcode-27` until 100% GREEN.
