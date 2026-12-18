# SideStore and AltStore · What a slot swap actually costs

Local source review, 18 December 2026. Paths start in projects/SideStore unless prefixed with ../AltStore. Findings describe branches in these copies. No device tests or upstream parity claims. Use with [V07–V13 and V16](FEATURES.md). All proposed controls and tests are pending on both device families.

## V11 · Will this fit?

- AltStore/Core/Model/InstalledApp.swift:24–36,247–249 defines three as the ordinary free limit and has conditional extension accounting. AltStore/Core/Extensions/UserDefaults+AltStore.swift:505–508 defaults extension slot counting and legacy deactivation to systems earlier than iOS 13.5. SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift:310–321 conditionally enables the free limit. Keep historical branches out of the iOS 27 assumptions.
- AltStore/Managing Apps/AppManager.swift:146–161 excludes the same re-signed identifier, filters known free-team apps, totals their slot cost, then removes the store itself from replacement candidates. The host can count without being replaceable. SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift:354–385 uses persisted active records and explicitly excludes pending changes. This is local accounting. It cannot prove the device has no untracked apps.
- AltStore/My Apps/MyAppsViewController.swift:1288–1348 prompts during activation. ../AltStore/AltStore/Managing Apps/AppManager.swift:250–307 can prompt again after a deactivation. Make all affected apps visible together before the first destructive step.

**Vela interaction.** Show “2 active · 1 reserved by Sketch” with a tappable job name. Under it show “Reader needs 2 new App IDs” with rows for Reader and its widget when both need registration. Changing the widget choice recomputes the ID cost and explains lost functionality. A same-identity update should say “Replaces Reader 1.3” with zero additional active slots where confirmed. A changed identity triggers a fresh assessment. When an external install is plausible, show “2 known · checking capacity” and expose the last check time. Never use the count of Library rows as a system total.

**Test.** Queue two new apps simultaneously when only one place remains. Exactly one reservation succeeds. Cancel, relaunch and verify it is released exactly once. Repeat with an update to an existing app, a changed team, an untracked install and a free slot with zero IDs. Releasing a slot cannot promise a new registration.

## V10, V12 and V16 · Preserve the user's work

**Important source distinction.** The standalone DeactivateAppOperation is the legacy path. The selector at SideStore/Core/Operations/OperationStepDefinition.swift:267–273 chooses between pipelines. Lines 136–159 define the modern path as staging and installing a backup helper, backing up, uninstalling and marking inactive. Lines 98–134 define activation as installing a helper, restoring data, reinstalling the original and cleaning up. ../AltStore/AltStore/Managing Apps/AppManager.swift:138–145 also treats inactive apps differently when removal is required. These helper stages are real dependencies to investigate for Vela's single-app goal.

SideBackup/BackupEngine.swift:257–273,303–317 uses copy operations for Documents and Library, requesting hidden-file skipping on those backup calls. ../AltStore/AltBackup/BackupController.swift:123–150,215–221,283–284 copies and restores folders and has an Inbox error exception. These paths do not establish complete preservation of every application's state. Verify hidden files, shared groups, database sidecars, login continuity and device-bound data separately.

**Vela interaction.** A candidate row shows app, version, last verified backup, estimated space and a reason when unavailable. Tapping it previews “Back up Sketch → Remove Sketch → Install Reader”. Disclose any helper installation and unavailable data before starting. Offer Cancel and a non-destructive alternative. Protect Vela itself. If the route cannot safely back up this app, disable the managed swap and explain why. A backup of Vela's catalog alone does not qualify.

**Recovery contract.** Record the artifact digest, identity, backup inventory and job stage before removal. Keep the prior package and backup until restored data is verified. If Reader fails after Sketch was removed, show “Sketch backup saved · Reader installation failed” with Restore Sketch and Retry Reader only when each action is feasible. Reconcile device state first. Never claim an automatic rollback that did not run.

**Test.** Seed a fixture with a visible document, hidden preferences file, database with uncommitted sidecar changes and synthetic shared state. Interrupt after each transition including helper installation and immediately before cleanup. Check original identity, logical records and file hashes after restore. Include insufficient space, stale backup, an unreadable file and a missing original package. An incomplete backup must stop removal. A setup requiring an external helper remains unresolved for standalone parity.

## V07 and V13 · Refresh without losing the queue

- AltStore/My Apps/MyAppsViewController.swift:849–895 changes the activity indicator and accessibility label, reconfigures rows and handles an empty selection. AltStore/Core/Model/InstalledApp.swift:390–462 sorts eligible apps by earliest expiry and appends the store last because replacing it can close the process. Its background selection uses a six-hour cutoff. That cutoff is reference policy, not a scheduling promise.
- SideStore/Core/Operations/StandaloneOperations/BackgroundRefreshAppsOperation.swift:61–102 filters apps detected as running. Unknown activity and a confirmed running app need distinct states.
- SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift:33–52 can return a record after adding pending batch work. Lines 74–86 use the first dictionary profile for the main record and keyed lookups for extensions. Vela should match every target explicitly and verify effective expiry after the actual device operation. The source alone does not establish a user-visible bug.

**Vela interaction.** Refresh All changes in place to “Refreshing 2 of 4”. The user can leave the screen. Show “2 renewed · 1 open · 1 needs attention” with a disclosure for each result. Retry only the failed item. Preserve successes. Announce milestones through VoiceOver without reading each progress tick. Show Vela's own renewal as the final step with “Vela may close. Reopen to check renewal.” Persist outstanding receipts before that step. On return compare previous and observed expiry before changing the badge. Distinguish skipped, queued, sent, verified and failed.

**Test.** Shuffle the host and extension profile order, omit one profile, interrupt a queued batch, then refresh with one running fixture and one offline failure. A queued receipt must never produce a green renewal. Verify the earliest relevant expiry is visible and the next launch resumes only unfinished work. Test the empty case with all apps freshly renewed versus no managed apps.

## Snapshot anchors

SHA-256 of selected local files for subsequent comparisons

- AltStore/Core/Model/InstalledApp.swift — b28f5df8bed18f4dfa130eeddb7c4304a0ea53a982cdf79dbd3ca54b5ce79218
- SideStore/Core/Operations/OperationStepDefinition.swift — 3465435df1449714541612e84a544350258320da02bdd5ec210a03f0dc3ce128
- SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift — c02d4a4bd2a98f4300b1f9facf798668954ddde8f98aade5c564bc54dd207f53
- ../AltStore/AltStore/Managing Apps/AppManager.swift — b648c46c38faa6d9d7c9699c5ec355d66f05dc6cd02b661b65c0fb50583fb681
