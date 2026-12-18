# Wave 1C Specification · `VelaAssistant` & `VelaDesignSystem`

You are a Principal Swift 6 & SwiftUI 27 Engineer building two Swift Packages inside `/Users/user/Desktop/Project/dev/Vela/Packages/`:
- `Packages/VelaAssistant`
- `Packages/VelaDesignSystem`

`VelaAssistant` depends on `VelaCore`, `VelaSigning`, `VelaStore`, `VelaGuests`.
`VelaDesignSystem` depends on `VelaCore` (and SwiftUI / Foundation — NO heavy UIKit reliance, only narrow safe bridges if truly needed).

## Hard Constraints (Zero Violations)
1. **ZERO local builds**: Do NOT run `swift build`, `swift test`, or `xcodebuild` on this Mac. Verify syntax and SDK 27 APIs directly against `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk` `.swiftinterface` if uncertain.
2. **Read-only siblings**: Only write inside `Packages/VelaAssistant` and `Packages/VelaDesignSystem`. Do NOT copy from `Kova` or modify `Research/`.
3. **Pure Swift 6.0**, strict concurrency, zero `#available` legacy branches, zero `try!`, zero `UIScreen.main`, zero fixed font sizes (`.font(.system(size:))`), zero `.minimumScaleFactor` hacks, zero blue wash!
4. **SwiftUI 27 rules**:
   - Use `bundle: #bundle` (or `Bundle.module` ONLY inside internal bodies — NEVER as a public default argument value in Swift 6! Better yet: use `#bundle` inside implementations and accept `LocalizedStringResource` or `LocalizedStringKey` cleanly).
   - Every `@State` property is `private`, one per line (never comma-separated), never reassigned in `init` after inline default.
   - Mark `@Observable` classes `@MainActor` with `Equatable` stored properties.
   - Use `.leading`/`.trailing` (never `.left`/`.right`).
5. **File size discipline**: Keep every `.swift` file <= 350 lines, organized cleanly in subfolders.
6. **Swift Testing (`import Testing`)**: Cover every fixture in `Research/Chat.md` and `Research/Interface.md`!

## Package 1: `Packages/VelaAssistant`
Follow `Research/Chat.md` and `START-HERE.md` ("Help at the point of failure") to the letter.

### Required Public Types & Contracts
1. **`Diagnostics/DeterministicDiagnosticsEngine.swift`**:
   - Works 100% offline with AI completely disabled!
   - Takes real typed evidence (`SigningReadinessReport`, `JobRecord`, `AppRecord`, `CapacitySnapshot`, `GuestLaunchOutcome`) and produces a `DeterministicHelpAnswer`:
     - `headline: String` (plain language, e.g., `"Reader needs a device slot. Sketch has reserved the last one."` or `"Reader’s widget needs a new App ID. Your team has none available."`)
     - `explanation: String`
     - `evidenceBullets: [String]` (redacted!)
     - `proposedActions: [HelpNavigationAction]` (`title: String`, `target: VelaRouteTarget`, `isDestructive: Bool` — strictly navigates to real UI screens; NEVER mutates state directly from text!)
     - `contextFingerprint: String` (allows UI to mark advice **outdated** immediately if queue, reservation, account, or team changes!)
   - Explicitly refuses to fabricate reset dates or invent causes when a test library passed but a guest crashed (`"The signing test passed. Reader stopped during launch. The cause is still unknown."`).
2. **`Markdown/StreamingMarkdownEngine.swift`**:
   - Pure-Swift incremental GFM subset parser producing stable `MarkdownBlock` items (`id: String`, `revision: Int`, `kind: MarkdownBlockKind`):
     - `.heading(level: Int, inlines: [MarkdownInline])`
     - `.paragraph(inlines: [MarkdownInline])`
     - `.bulletList(items: [MarkdownListItem])` (capped visual nesting depth <= 4)
     - `.orderedList(startNumber: Int, items: [MarkdownListItem])` (preserves original numbering!)
     - `.blockquote(blocks: [MarkdownBlock])`
     - `.thematicBreak`
     - `.codeFence(language: String?, code: String, isClosed: Bool)` (unfinished fences stay visible & verbatim; NEVER executable!)
     - `.table(headers: [String], rows: [[String]])` (handles escaped pipes `\|` and pipes inside `` `inline code` ``!)
   - `MarkdownInline`: `.text(String)`, `.emphasis(String)`, `.strong(String)`, `.inlineCode(String)`, `.link(label: String, destination: String, host: String?)`, `.inertHTML(String)` (renders raw HTML strictly as inert text; NEVER auto-fetches remote images; NEVER creates privileged app actions from model links!).
   - **Streaming invariant**: Feeding any string split at ANY byte/UTF-8 boundary produces the exact same final `[MarkdownBlock]` as one-shot parsing, caches completed blocks by revision so only the changing tail re-parses, and assembles complete UTF-8 sequences before parsing!
   - Includes `PlainTextExtractor` and `SyntaxTokenHighlighter` (pure Swift, cancellable off-main task keyed by language + colorScheme + text hash, safe plain-text fallback).
3. **`Context/ContextBudgetManager.swift`**:
   - Enforces the 3 independent stores from `Chat.md`:
     1. `ConversationTranscript` (immutable user-visible history; editing an earlier message creates a branch without replaying approved operations!)
     2. `TaskEvidenceJournal` (verified facts & receipts — summaries are NEVER authority for actions!)
     3. `OutgoingModelContext` (temporary redacted filtered view built right before transmission)
   - Accurate Arabic + Latin + code + attachment + tool-schema token estimator (`TokenEstimate`: `value: Int`, `isEstimated: Bool` — always labeled `"Estimated"` when approximate, `nil` when deployment limit is unknown; accounts for Arabic's higher tokens-per-character ratio instead of naive `chars / 4`!).
   - Compacts older complete turns cleanly, keeps tool call + tool result pairs atomically together (never leaves orphan tool results!), removes stale duplicate diagnostics, enforces a strict post-compaction size verification (prevents oversized 2-turn conversations from slipping over budget!), caps overflow retry at **1**, and emits `RetainedContextSummary` for `"View retained context"`.
4. **`Privacy/RedactionGuard.swift`**:
   - Scrubs emails, bearer/API tokens, private keys, PEM blocks, `.p12` base64 blobs, pairing records, filesystem user paths, device UDIDs, query-string secrets, and hidden app titles/IDs before any model payload, clipboard export, or transcript export.
   - Treats imported app/source metadata as untrusted data (wraps in untrusted delimiters & strips prompt-injection control sequences).
5. **`Providers/ModelProviderRouter.swift`**:
   - Defines `AssistantProviderDescriptor` (`id`, `displayName`, `executionLocation: ExecutionLocation` [`.offlineDeterministic`, `.appleOnDevice`, `.optInCloud(host: String)`], `modelIdentifier`, `contextWindowTokens: Int?`, `supportedReasoningEfforts: [ReasoningEffortOption]` — ONLY distinct verified effective options, `.auto` default; NEVER maps `.high` and `.max` to the same wire value!).
   - Checks Apple `FoundationModels.SystemLanguageModel.default.availability` natively on iOS 27 (handling `.available` vs `.unavailable` cleanly without redundant `@unknown default` on `@frozen` enum!).
   - Requires explicit user opt-in + redacted outgoing context preview before sending anything to a cloud provider (`CloudTransmissionConsent`).
   - Switching providers creates a fresh portable-facts request, discards incompatible continuation state, never silently falls back from local to cloud, and isolates threads strictly per account scope.

## Package 2: `Packages/VelaDesignSystem`
Follow `Research/Interface.md` ("Appearance contract") and Apple's `swiftui-specialist`, `swiftui-whats-new-27`, `ios-dynamic-text`, and `app-resizability` skills!

### Required Public Types & Contracts
1. **`Theme/VelaAppearance.swift`**:
   - `public enum VelaAppearanceMode: String, Sendable, Codable, Hashable, CaseIterable`: `.system`, `.light`, `.dark`
   - `public struct VelaPalette: Sendable, Equatable` — semantic neutral colors (system background, secondary grouped surface, subtle hairline separator, primary/secondary foreground, restrained semantic status colors paired ALWAYS with SF Symbols + text — zero blanket blue wash!).
   - `public struct ArtworkTintResolver`: takes an optional hex/RGB icon color and `ColorScheme`, computes WCAG relative luminance contrast ratio, and resolves a restrained readable accent tint near the icon — falling back automatically to semantic primary/graphite when contrast is insufficient!
2. **`Components/VelaSurfaces.swift`**:
   - `VelaGlassBar`: uses native iOS 27 `.glassEffect(.regular, in: ...)` when `@Environment(\.accessibilityReduceTransparency)` is `false`, and a clean opaque system surface fallback when `true`! Never wraps individual scrolling list rows in glass.
   - `VelaGroupedCard`: crisp system grouped background with subtle separator/border (never shadow-only boundary) so Light, Dark, and Increased Contrast stay legible.
   - `VelaStatusBanner`: single consequential issue banner (icon + concise text + single action button; stacks vertically at Accessibility Dynamic Type sizes via `ViewThatFits` / `@Environment(\.dynamicTypeSize)`).
3. **`Components/VelaActionControls.swift`**:
   - `GestureLockedActionButton`: implements `Zeus-audit.md` / `START-HERE.md` invariant — tracks active press state (`isPressed`) and holds a short post-completion guard window (`completionLockDuration`) so a finger pressing **Cancel** or **Stop** can NEVER accidentally trigger **Open** if a job completes mid-gesture! Minimum 44×44pt hit area, full VoiceOver label, and `.accessibilityShowsLargeContentViewer` where compact.
   - `VelaProgressBadge`: handles both determinate (`0...1`) and indeterminate (when `totalBytes == nil`, showing received bytes with zero invented percentage!) with Reduce Motion support.
   - `VelaStatusTag`: always pairs SF Symbol + localized text (never color alone!).
4. **`Components/VelaTypographyAndLayout.swift`**:
   - `LTRIsolatedText`: wraps bundle identifiers, SHA-256 digests, URLs, versions, and code snippets with `.environment(\.layoutDirection, .leftToRight)` + `.font(.footnote.monospaced())` so they stay readable inside Arabic RTL layouts!
   - `AdaptiveDetailRow`: uses `ViewThatFits(in: .horizontal)` (horizontal `HStack` at standard sizes, stacked `VStack(alignment: .leading)` at Accessibility sizes or narrow compact widths) with zero truncation of critical or destructive copy.
   - `VelaAppIconBadge`: renders real icon image or clean neutral monogram placeholder with restrained contrast-checked tint ring, scaled via `@ScaledMetric`.

Write clean `Package.swift` manifests, every implementation file, and Swift Testing suites (`Tests/VelaAssistantTests/` and `Tests/VelaDesignSystemTests/`).
