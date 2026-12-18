# Wave 1B Specification · `VelaStore` & `VelaGuests`

You are a Principal Swift 6 Engineer building two Swift Packages inside `/Users/user/Desktop/Project/dev/Vela/Packages/`:
- `Packages/VelaStore`
- `Packages/VelaGuests`

Both depend on `VelaCore` (which Wave 1A is building simultaneously — follow the exact `VelaCore` public contract in `Docs/Agents/wave1-core-signing.md` and inspect `Packages/VelaCore/Sources` as needed).

## Hard Constraints (Zero Violations)
1. **ZERO local builds**: Do NOT run `swift build`, `swift test`, or `xcodebuild` on this Mac. Verify syntax and types statically.
2. **Read-only siblings**: Only write inside `Packages/VelaStore` and `Packages/VelaGuests`. Do NOT copy from `Kova` or modify `Research/`.
3. **Pure Swift 6.0**, strict concurrency, zero `#available` legacy branches, zero `try!`, zero DRM decryption / FairPlay stripping, zero spoofing / patching / tweak injection.
4. **File size discipline**: Keep every `.swift` file <= 350 lines, organized cleanly in subfolders.
5. **Swift Testing (`import Testing`)**: Cover every regression test from `Research/Zeus-audit.md`, `Research/LiveContainer-audit.md`, `Research/Peer-workflows.md` (P2, P3, P4, P5, P8), and `Research/JITLess.md` (Credential Group exhaustion).

## Package 1: `Packages/VelaStore`
Depends on `VelaCore` (Foundation, CryptoKit).

### Required Public Types & Contracts
1. **`Accounts/StoreAccountManager.swift`**:
   - Actor managing multiple Apple Accounts (`StoreAccount`: `id: String`, `maskedEmail: String`, `accountCountryCode: String`, `sessionState: SessionState` [`.signedIn`, `.needs2FA`, `.needsReauth`, `.signedOut`], `lastAuthenticatedAt: Date?`, `isPurchasingDefault: Bool`).
   - Strictly decoupled from developer signing teams and browsing storefront region! Changing browsing region NEVER mutates `accountCountryCode` or signing team.
   - Evicts account-scoped cached results cleanly on sign-out; prevents switching accounts from crossing sessions or relabeling in-flight downloads.
   - Rejects switching when an interactive authorization step would be interrupted, returning a clear `AccountSwitchBlock(reason: ..., offerFinishFirst: true)`.
2. **`Storefronts/StorefrontCatalog.swift`**:
   - Comprehensive catalog of 175+ Apple App Store regions (`StorefrontRegion`: `code: String` ISO-2, `englishName: String`, `localizedName: String`, `flagEmoji: String`, `currencyCode: String`).
   - Ranked search across ISO-2 code, English name, Arabic/localized name; preserves region selection separately from active purchasing account.
3. **`Sources/SourceCatalogEngine.swift`**:
   - Parses AltStore-compatible JSON source feeds (`AltSourceFeed`, `SourceAppListing`, `SourceVersionEntry`, `SourceNewsEntry`, `SourceFolder`).
   - Validates HTTPS via `EndpointValidator`, retains previous known-good catalog if an update fails or returns invalid JSON, stamps `lastSuccessfulRefreshAt` separately from `lastAttemptedAt`, and aggregates partial batch results (`SourceBatchRefreshResult`: `updatedCount`, `failedSources: [(sourceID, VelaError)]` → `"3 updated · 2 need attention"`, retry failed only per P8!).
   - **Trust & origin comparison (`SourceTrustEvaluator`)**:
     - Detects publisher/domain change on an existing bundle ID and produces a `DomainChangeComparison(oldDomain, newDomain, version, permissionDeltas, digestStatus)` requiring explicit user review (never merges unrelated publishers on display name alone, never auto-promotes shadowing local files during background refresh!).
     - Distinguishes `"Hash calculated"` from `"Matches trusted feed digest"`.
     - Filters/labels incompatible OS bounds or non-iOS (e.g. Apple TV) releases separately from latest compatible build.
   - **Version Preference Store (`VersionDecisionStore`)**:
     - Distinct actions: **Skip this build** (`skipBuild(bundleID, sourceID, channel, buildKey)`) vs **Pause through version** (`pauseThrough(bundleID, sourceID, channel, versionKey)`).
     - Scoped strictly to `(bundleIdentifier, sourceID, releaseChannel)` — skipping build 89 still offers 90; pausing through 2.2 (90) still surfaces 2.3 stable!
     - Exposes `resumeUpdates(...)` and commits downgrade preferences only after verified installation.
4. **`Downloads/TransferQueueEngine.swift`**:
   - Actor fixing P2, P3, P4, P5, P8:
     - Assigns every transfer a unique private staging directory (`staging/<transferUUID>/`) so two simultaneous `Reader.ipa` downloads from different servers NEVER collide!
     - Preserves server filename solely as a sanitized display suggestion; commits by verified SHA-256 digest while preserving per-account and per-source provenance even for identical bytes.
     - Tracks session-local task identity + request generation token so a late/cancelled search or transfer response from Region/Account A NEVER overwrites Region/Account B.
     - Distinguishes explicit **Resume** (when server resume data exists) vs **Restart download · 86 MB** / **Restart · size unknown** (when resume data is absent, rechecking cellular/mobile-data policy).
     - Distinguishes **Hide** (leaves job running) vs **Cancel** (stops cancellable phases; once `.checkingInstallation` begins, marks `isCancellable = false` and ignores late completion collisions).
     - Persists queue journal atomically via `AtomicFileStore` for crash/relaunch recovery and handles missing disposable temp files cleanly without crashing.
5. **`Acquisition/AcquisitionRouteResolver.swift`**:
   - Pure resolver separating catalog discovery, ownership status, authorized retrieval, and handoff.
   - If direct authorized IPA download is available (e.g., trusted AltSource HTTPS URL or authorized owned artifact), returns `.directAuthorizedDownload(url, expectedDigest, sourceDomain)`.
   - If Apple Account purchase/TestFlight retrieval is unavailable or FairPlay-encrypted, honestly returns `.handoffToAppStore(appStoreURL)` or `.handoffToTestFlight(betaURL)` with `FeatureEvidenceStatus.blocked` explanation — NEVER labels a handoff as a download and NEVER promises re-signing an encrypted App Store binary!
   - Handles incomplete version date histories honestly (`VersionHistoryResult`: `entries`, `isIncomplete`, `missingDateCount` → `"Showing 8 versions · Retry missing dates"` per P4).

## Package 2: `Packages/VelaGuests`
Depends on `VelaCore` (Foundation, CryptoKit).

### Required Public Types & Contracts
1. **`Containers/GuestContainerStore.swift`**:
   - Actor managing named data containers per guest app (`GuestContainer`: `id: UUID` immutable routing key, `appID: UUID`, `name: String` — human-readable default like `"Personal"` instead of raw UUID!, `storageLocation: ContainerStorageLocation` [`.onThisDevice(relativePath: String)`, `.externalLinkedFolder(bookmarkHash: String, displayProvider: String)`], `isDefault: Bool`, `credentialGroupID: Int?`, `createdAt: Date`, `lastUsedAt: Date`, `isLockedByActiveSession: Bool`).
   - Resolves container by immutable `UUID` before launch; if a linked external folder is revoked/missing, returns `.missingLocation(containerName, canReconnect: true, canChooseAnother: true)` — NEVER silently substitutes Personal!
   - Changing default container previews replacement default on detach and preserves an active non-default selection.
   - Separate, explicit data actions (`GuestDataAction`): `.detach`, `.resetAppData`, `.clearSavedSignIns`, `.deleteContainer` — each with an `ImpactSummary`, defaulting external linked folders to `.detach`, and blocking mutations while `isLockedByActiveSession == true`.
2. **`Isolation/CredentialGroupAllocator.swift`**:
   - Actor managing finite shared Keychain credential group allocation (`capacity: Int`, default 127 — excluding legacy slot 0!).
   - Counts both visible AND hidden containers (never exposing hidden app names in unauthenticated capacity warnings!).
   - Atomic `allocateGroup(for containerID: UUID)` — racing two simultaneous allocations for the last free group yields exactly one winner!
   - When exhausted: **FAILS EXPLICITLY** (`CredentialAllocationResult.exhausted(explanation:)` explaining that storage remains available even when protected sign-in capacity is full) — NEVER silently reuses an occupied group!
   - Detaching a container does NOT release its group until credential clearance is verified; prevents duplicate group IDs on restore.
3. **`Runtime/GuestLaunchCoordinator.swift`**:
   - Actor enforcing single-writer lease per container across scenes (`ContainerLease`), reusing existing window for the same container, deduplicating double-tap `Run` + inbound link races.
   - **Trust Boundary Enforcement (`GuestTrustPolicy`)**: enforces `START-HERE.md` rule — distinguishes `.trustedOwnedFixtureOnly` (default until host/guest process isolation is proven on hardware) vs `.verifiedIsolated`, refusing to load untrusted code into a credential-bearing process and never marketing a guest as an independent iOS sandbox.
   - **Crash-loop Guard (`GuestCrashTracker`)**: records last successful launch separately from failed stages; detects repeat crashes and offers `.startWithNewData`, `.restorePreviousVersion`, `.viewDiagnostics` with ZERO automatic relaunch loops!
   - Separates signing test library check from guest launch confirmation (`GuestLaunchOutcome`: `.launched`, `.reusedExistingWindow`, `.blockedByEntitlements`, `.blockedByTrustBoundary`, `.blockedByMissingData`, `.blockedByBusySession(activeContainerName:)`, `.crashedAtStage(String)`).
4. **`Versions/GuestVersionManager.swift`**:
   - Manages multiple installed versions per guest app, distinguishes deleting a version from deleting container data, creates a data checkpoint before downgrade so incompatible downgrades remain reversible, and tracks unlinked/orphaned storage folders (`UnlinkedDataCandidate`) for safe `Recover Unlinked Data` staging without auto-deletion.
   - Opt-in cache cleanup (`CacheCleanupPlanner`): previews recoverable bytes, skips active sessions and inaccessible external folders, and reports partial outcomes honestly (`"2 cleaned, 1 unavailable"`).
5. **`Privacy/HiddenAppPrivacyGuard.swift`**:
   - Central filter ensuring `isHidden == true` apps (and their titles, icons, containers, and URLs) are strictly excluded from search, shortcuts, Spotlight, recents, notifications, diagnostics, and AI context until authenticated; cancelling authentication drops any pending launch/URL cleanly.

Write clean `Package.swift` manifests, every implementation file, and comprehensive Swift Testing suites under `Tests/VelaStoreTests/` and `Tests/VelaGuestsTests/`.
