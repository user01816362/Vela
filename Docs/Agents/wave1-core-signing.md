# Wave 1A Specification · `VelaCore` & `VelaSigning`

You are a Principal Swift 6 Systems Engineer building two foundational Swift Packages inside `/Users/user/Desktop/Project/dev/Vela/Packages/`:
- `Packages/VelaCore`
- `Packages/VelaSigning`

## Hard Constraints (Zero Violations)
1. **ZERO local builds**: Do NOT run `swift build`, `swift test`, or `xcodebuild` on this Mac (no Mac disk space; GitHub Actions `xcode-27` builds and runs tests). Verify syntax and SDK types statically by reading/checking carefully.
2. **Read-only siblings**: Never modify anything outside `/Users/user/Desktop/Project/dev/Vela/Packages/VelaCore` and `/Users/user/Desktop/Project/dev/Vela/Packages/VelaSigning`. Do NOT copy from `Kova`.
3. **Pure Swift 6.0**, `platforms: [.iOS(.v27)]` (note: in `Package.swift` use `swift-tools-version: 6.0` and `platforms: [.iOS("27.0")]` — wait: verify valid `SupportedPlatform` spelling! Use `.iOS(.v26)` or check SwiftPM `PackageDescription` in `/Library/Developer/CommandLineTools` so `Package.swift` parses cleanly on Swift 6.4 / Xcode 27!). Let's check exact `SupportedPlatform` in `PackageDescription` before finalizing `Package.swift`.
4. **No `#available` legacy branches**, no `try!`, no force unwraps (`!`) on untrusted input, no `UIScreen.main`, no secrets in UserDefaults/logs/telemetry.
5. **File size discipline**: Keep every `.swift` file <= 350 lines, organized cleanly in logical subfolders (`Models/`, `Security/`, `Storage/`, `Diagnostics/`, `Decision/`, `Identity/`, `Capacity/`, `Pipeline/`, `Backup/`).
6. **Swift Testing (`import Testing`)**: Write thorough `@Suite` / `@Test` unit tests for every acceptance scenario from `START-HERE.md`, `Research/JITLess.md`, `Research/SideStore-audit.md`, `Research/Zeus-audit.md`, and `Research/Peer-workflows.md`.

## Package 1: `Packages/VelaCore`
Zero external dependencies (Foundation, Security, CryptoKit, Compression, Network, MetricKit, OSLog).

### Required Public Types & Contracts (Locked for Wave 1B, 1C, and Wave 2)
1. **`Models/AppRecord.swift`**:
   - `public enum AppCopyKind: String, Sendable, Codable, Hashable, CaseIterable`: `.savedFile`, `.signedOutput`, `.installedOnDevice`, `.inactiveBackup`, `.guestInVela`
   - `public enum IntendedOutcome: String, Sendable, Codable, Hashable, CaseIterable`: `.installOnDevice`, `.runInVela`, `.signAndExport`
   - `public enum VerificationConfidence: String, Sendable, Codable, Hashable`: `.verified`, `.estimated`, `.unknown`, `.unavailable`
   - `public enum FeatureEvidenceStatus: String, Sendable, Codable, Hashable`: `.pending`, `.verified`, `.blocked`, `.failed`, `.deferred`
   - `public struct AppVersionDescriptor: Sendable, Codable, Hashable` (`marketingVersion: String`, `buildNumber: String?`, `minimumOSVersion: String?`, `sizeBytes: Int64?`, `sha256Digest: String?`, `releaseChannel: String`, `releaseDate: Date?`, `releaseNotes: String?`, `isBeta: Bool`)
   - `public struct AppOriginProvenance: Sendable, Codable, Hashable` (`kind: OriginKind` [`.filesImport`, `.httpsLink`, `.altSource`, `.appStoreCatalog`, `.testFlightCatalog`, `.restoredBackup`], `sourceID: String?`, `sourceDomain: String?`, `publisherName: String?`, `accountID: String?`, `acquiredAt: Date`, `digestMatchesFeed: Bool?`)
   - `public struct AppRecord: Identifiable, Sendable, Codable, Hashable`:
     - `public let id: UUID`
     - `public var bundleIdentifier: String`
     - `public var displayName: String`
     - `public var copyKind: AppCopyKind`
     - `public var version: AppVersionDescriptor`
     - `public var origin: AppOriginProvenance`
     - `public var isHostApp: Bool` (true for Vela itself when counted in slots!)
     - `public var isHidden: Bool`
     - `public var signingTeamID: String?`
     - `public var signingCertificateFingerprint: String?`
     - `public var effectiveExpiryDate: Date?`
     - `public var lastVerifiedDate: Date?`
     - `public var archiveRelativePath: String?`
     - `public var iconRelativePath: String?`
     - `public var iconAccentHex: String?`
     - `public var embeddedExtensionBundleIDs: [String]`
     - `public var isFairPlayEncrypted: Bool`
     - `public var activeGuestContainerID: UUID?`
     - `public var backupSnapshotID: UUID?`
     - `public var notes: String?`
2. **`Models/JobRecord.swift`**:
   - `public enum JobStage: String, Sendable, Codable, Hashable`: `.queued`, `.downloading`, `.verifying`, `.preparing`, `.signing`, `.sendingToDevice`, `.checkingInstallation`, `.backingUp`, `.restoringData`, `.completed`, `.restoreIncomplete`, `.failed`, `.cancelled`
   - `public enum JobWaitReason: Sendable, Codable, Hashable`: `.queuePosition(Int)`, `.waitingForSlot(holderName: String, holderJobID: UUID?)`, `.waitingForAppIDs(needed: Int, available: Int)`, `.waitingForNetwork`, `.waitingForKey`, `.waitingForReconciliation`, `.none`
   - `public struct JobProgressSnapshot: Sendable, Codable, Hashable` (`bytesCompleted: Int64`, `totalBytes: Int64?` — `nil` means unknown total so UI shows indeterminate, never invented %, `fraction: Double?`)
   - `public struct JobRecord: Identifiable, Sendable, Codable, Hashable` (`id: UUID`, `appID: UUID?`, `bundleIdentifier: String`, `appName: String`, `outcome: IntendedOutcome`, `stage: JobStage`, `waitReason: JobWaitReason`, `accountID: String?`, `teamID: String?`, `artifactDigest: String?`, `progress: JobProgressSnapshot`, `isCancellable: Bool` — false once `.checkingInstallation` begins!, `startedAt: Date`, `updatedAt: Date`, `errorSummary: String?`, `errorCategory: VelaErrorCategory?`, `canRetryRestoreOnly: Bool`, `reservesDeviceSlot: Bool`)
3. **`Models/NavigationTarget.swift`** (Fixes P1 — never route via localized strings or icon names!):
   - `public enum RootDestination: String, Sendable, Codable, Hashable, CaseIterable`: `.library`, `.store`
   - `public enum VelaRouteTarget: Sendable, Codable, Hashable`:
     - `.libraryApp(appID: UUID)`
     - `.storeListing(sourceID: String, bundleIdentifier: String)`
     - `.job(jobID: UUID, accountScope: String?)`
     - `.importReview(stagingID: UUID)`
     - `.signingIdentity(fingerprint: String?)`
     - `.fullCapacity(forJobID: UUID?)`
     - `.contextualHelp(anchorAppID: UUID?, anchorJobID: UUID?)`
     - `.settings(section: String?)`
   - `public struct DeepLinkRequest: Sendable, Codable, Hashable` (`rawURL: URL`, `target: VelaRouteTarget`, `requiresUserConfirmation: Bool`, `sourceDescription: String`)
   - `public enum VelaURLRouter` (pure parser for `vela://` URLs and `.ipa`/`.p12`/`.mobileprovision`/`.velabackup` file URLs; rejects unexpected schemes/hosts, never mutates state without confirmation)
4. **`Models/VelaError.swift`**:
   - `public enum VelaErrorCategory: String, Sendable, Codable, Hashable`: `.archiveUnsafe`, `.insufficientStorage`, `.networkBlocked`, `.credentialMissing`, `.credentialInvalid`, `.entitlementMismatch`, `.capacityExhausted`, `.backupRequired`, `.restoreIncomplete`, `.guestIsolationBlocked`, `.fairPlayEncrypted`, `.cancelled`, `.unknown`
   - `public struct VelaError: Error, Sendable, Codable, Hashable` (`category: VelaErrorCategory`, `stage: String`, `userSummary: String`, `correctiveAction: String`, `technicalCode: String`, `isRetryable: Bool`)
5. **`Security/KeychainVault.swift`**:
   - Actor or thread-safe `Sendable` wrapper around Security framework (`SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate`, `SecItemDelete`) with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, explicit access group support (distinguishing host-only vs shared), fail-closed error propagation (NEVER falls back to UserDefaults!), and an in-memory `KeychainStorageProtocol` adapter for deterministic unit testing.
6. **`Security/SafePath.swift`** & **`Security/EndpointValidator.swift`**:
   - `SafePath`: canonical path containment checking every ancestor symlink (`resolvingSymlinksInPath`), rejecting `..`, absolute escapes, NUL bytes, and overly long paths.
   - `EndpointValidator`: HTTPS-only enforcement (blocks HTTP/file/gopher/ftp), blocks SSRF loopback/private RFC1918/link-local/CGNAT IPs on external feeds, detects cross-origin redirects so credentials are NEVER forwarded to a changed origin (P5).
7. **`Storage/ArchiveSafetyValidator.swift`** & **`Storage/AtomicFileStore.swift`**:
   - `ArchiveSafetyValidator`: parses ZIP Central Directory & Local File Headers directly in pure Swift with bounds checks (Data.startIndex safe!), enforces max uncompressed size, max entry count, max compression ratio (zip-bomb defense), rejects `..` / absolute paths / symlinks escaping root, locates `Payload/*.app/Info.plist`, checks nested `PlugIns/*.appex`, inspects thin/fat Mach-O header (rejects `0xCAFEBABE` Java class files, handles FAT64 safely), detects `LC_ENCRYPTION_INFO` / `LC_ENCRYPTION_INFO_64` `cryptid != 0` (flags `isFairPlayEncrypted = true` cleanly without ever decrypting), computes SHA-256 digest via streaming CryptoKit `SHA256`, and validates available volume space before extraction.
   - `AtomicFileStore`: JSON codable persistence writing to temp sibling and calling `FileManager.replaceItemAt`, quarantining corrupt files instead of wiping, treating already-deleted disposable files as cleaned (fixes P8 Swipterm `try!` trap!).
8. **`Diagnostics/SystemHealthGuard.swift`** & **`Diagnostics/SupportReportBuilder.swift`**:
   - `SystemHealthGuard`: `@Sendable` health checker querying `URLResourceKey.volumeAvailableCapacityForImportantUsageKey`, `ProcessInfo.processInfo.thermalState`, `ProcessInfo.processInfo.isLowPowerModeEnabled`, `os_proc_available_memory()`, crash-loop sentinel (records rapid aborts cleanly without unsafe Unix signal handlers), and iOS 27 `MetricKit.MetricManager` async diagnostic collector.
   - `SupportReportBuilder` (P7): Allowlist-only structured troubleshooting report containing stage, route, OS build, app version, relative timestamp, error category, and 3-state Developer Mode (`.enabled`, `.disabled`, `.unknown` — never tells user to enable Developer Mode when unknown!). Scrubs emails, paths, tokens, pairing records, team IDs, and query strings.

## Package 2: `Packages/VelaSigning`
Depends ONLY on `VelaCore` (plus Apple Foundation, Security, CryptoKit).

### Required Public Types & Contracts
1. **`Decision/SigningDecisionEngine.swift`**:
   - Single testable decision engine shared by Review UI, Library, Refresh Queue, and Contextual Help.
   - Four-layer comparison model (`CapabilityLayer`: `.requested`, `.authorizedProfile`, `.signedExecutable`, `.deviceObserved`) with semantic entitlement matching (including wildcard expansion, never raw text match) and separate App ID prefix vs Team ID check (`JITLess.md`).
   - `public struct TargetEntitlementAudit: Sendable, Codable, Hashable` (host vs `VelaLiveProcess` checked independently: `getTaskAllow`, `appGroups`, `sharedAppGroupsIntersection`, `keychainGroups`, `hasHostOnlyKeychainGroup`, `extensionPresent`, `appIDPrefixMatchesTeamID`, `provisioningKind` [`.development`, `.adHoc`, `.appStore`, `.enterprise`, `.unknown`]).
   - `public struct SigningReadinessReport: Sendable, Codable, Hashable`:
     - `outcome: IntendedOutcome`
     - `readiness: ReadinessState` (`.ready`, `.actionRequired`, `.blocked`, `.unknown`)
     - `confidence: VerificationConfidence`
     - `evidence: [EvidenceItem]`
     - `blockers: [SigningBlocker]` (each with `targetName`, `failedCheck`, `plainLanguageReason`, `correctiveAction`, `routeTarget: VelaRouteTarget?`)
     - `slotCost: Int`, `appIDCost: Int`, `extensionCosts: [ExtensionCostItem]`
     - `lastCheckedAt: Date`
   - Explicit invariant tests:
     - Importing a P12 identity NEVER alters the installed-entitlement verdict of the host or extension!
     - Missing `VelaLiveProcess` or missing `get-task-allow` NEVER blocks `.signAndExport`!
     - Host-only Keychain group present on `VelaLiveProcess` is flagged as an overprivileged extension blocker!
     - Never recommends buying a "JIT certificate" or revoking a working cert when only a profile expired.
2. **`Identity/PKCS12IdentityStore.swift`** & **`Identity/ProvisioningProfileReader.swift`** & **`Identity/MachOEntitlementReader.swift`**:
   - `MachOEntitlementReader`: pure-Swift bounds-checked parser reading embedded `LC_CODE_SIGNATURE` SuperBlob (`CSMAGIC_EMBEDDED_SIGNATURE`), `CSSLOT_ENTITLEMENTS` XML plist, `CSSLOT_CODEDIRECTORY` team ID & identifier, and `CSSLOT_SIGNATURESLOT` CMS leaf cert fingerprint.
   - `ProvisioningProfileReader`: extracts XML plist from `.mobileprovision` CMS envelope, parses TeamID, AppIDName, Entitlements, Creation/ExpirationDate, ProvisionedDevices, ProvisionsAllDevices, and determines `.development` vs `.adHoc` vs `.enterprise` vs `.appStore`.
   - `PKCS12IdentityStore`: real `SecPKCS12Import` supporting empty passphrase `""`, extracts leaf cert SHA-256 fingerprint, Team OU, expiry, verifies private key possession (distinct from public cert/profile!), performs non-blocking `SecTrustEvaluateAsyncWithError` check distinguishing `.valid`, `.revoked`, `.expired`, and `.inconclusiveOffline` (never labels offline trust failure as revoked!), and stores credentials exclusively in `KeychainVault`.
3. **`Capacity/CapacityPlanner.swift`**:
   - Actor managing atomic device slot reservations & App ID quota accounting.
   - Models the SideStore-style 3-slot free-team scenario cleanly (Vela host counts explicitly as 1 occupied slot and is NEVER a swap candidate!), while tracking external unknown installs honestly (`externalAppsState: .verified(Int)` vs `.unverified`, displaying e.g. `"2 known · capacity unverified"`).
   - Tracks `AppIDQuotaState` independently from active slots (extensions cost App IDs, NEVER active app slots!).
   - Atomic `reserveSlot(for jobID: UUID, appName: String, bundleIdentifier: String, isSameIdentityUpdate: Bool) -> SlotReservationResult` — racing two simultaneous jobs for the last slot yields exactly one winner!
   - `releaseReservation(for jobID: UUID)` is idempotent and reconciles after app restart.
   - `recomputeAppIDCost(mainBundleID: String, selectedExtensions: [ExtensionDescriptor], existingAppIDs: [RegisteredAppID])` — toggling an optional widget updates exact ID cost and lists lost functionality.
4. **`Capacity/ManagedSwapPlanner.swift`**:
   - Evaluates outgoing swap candidates, strictly excluding Vela itself (`isHostApp == true`).
   - Requires verified recoverable backup support before enabling swap (`canSafelySwap == false` if backup/restore is unverified or unavailable, with explicit explanation).
   - Produces explicit ordered step preview (`Back up X → Remove X → Install Y`), discloses any helper requirement and excluded data, and tracks interrupted swap recovery (`Backup saved · Replacement failed` → `Restore X` / `Retry Y` after reconciliation).
5. **`Pipeline/RefreshScheduler.swift`**:
   - Ranks eligible apps by earliest `effectiveExpiryDate` (splitting certificate expiry vs profile expiry!), always places Vela self-refresh LAST as a separately journaled step (`"Vela may close. Reopen to check renewal."`).
   - Distinguishes `.skippedRunning`, `.skippedForeign`, `.queued`, `.sent`, `.verified`, `.unconfirmed`, `.failed`.
   - Supports `retryFailedOnly(from batch: RefreshBatchResult)` preserving all verified successes.
6. **`Pipeline/IPASignaturePipeline.swift`**:
   - Transactional signing & export orchestrator: stages a copy (original untouched!), preserves identity mappings across updates, computes deterministic artifact reuse cache key (input digest + nested code digests + signing options + bundle mappings + signer fingerprint + profile digest + pipeline version), verifies output integrity + current trust/expiry before reusing, invalidates cache on any nested/profile/OS/team change, and applies `IPACustomizationOptions` (display name, bundle ID, icon, extension removals) with explicit consequence warnings (no dylib injection!).
7. **`Backup/EncryptedBackupEngine.swift`**:
   - Encrypted local backup envelope using `CryptoKit` `AES.GCM` + PBKDF2-SHA256 key derivation (`CommonCrypto`), format version header (rejects unsupported newer format before any mutation!), restore preview listing per-app recoverability (`.packageIncluded`, `.requiresSourceDownload`, `.originalFileNeeded`, `.appDataUnavailable`), excludes credentials & device-bound pairing by default, preserves original encrypted archive on wrong password, deduplicates shared packages safely so deleting one snapshot preserves another snapshot's restore.

Write clean `Package.swift` manifests, every implementation file, and comprehensive Swift Testing suites under `Tests/VelaCoreTests/` and `Tests/VelaSigningTests/`.
