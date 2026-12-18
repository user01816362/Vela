# Zeus 3.7.2 build 31 · Decisions at the point of use

Reviewed 18 December 2026. [Inventory lines 1–21](Inventory.txt) identify the source archive, tool and localization corpus. **S** denotes line numbers in [Zeus.swift.txt](Zeus.swift.txt) and **K** denotes lines in [UI-keys.txt](UI-keys.txt). Read these alongside [the wider comparison](Zeus-and-peers.md). Fields prove the presence of data structures. Strings describe possible behavior, including alternatives that may never appear together. Availability, visuals, animation timing and actual success remain unobserved. Every Vela decision and test below is proposed.

## One app page that stays useful during work

**V01, V02, V18.** S694–708 has optional stop and options controls, scaled size, icon palette, appearance and motion fields. S752–779 separates retry, retrying the queue, removing from the queue, deactivation and refresh. K1234 distinguishes app-page color from the global accent.

Keep the app icon, title and action in a stable position as the state changes. Use icon color on the header and progress accent only when contrast permits. Keep the surrounding toolbar neutral. Preserve the previous screen's selected app, scroll position and search text. When a job completes, announce its result once and retain accessibility focus on the action. Never let a tap that started on Stop land on a newly substituted Open button.

| Vela condition | What the user sees | Action and test |
| --- | --- | --- |
| Downloading with unknown total | Downloaded bytes and an indeterminate indicator | Cancel stops the transfer. No invented percentage. |
| Two other jobs ahead | “Waiting behind 2 apps” | View Queue selects this row. Cancel one earlier job and verify the count changes in both places. |
| Waiting for a slot | Name the app or reservation occupying it | Review Slots distinguishes cancelling a queued reservation from removing an installed app. |
| Transfer sent, device confirmation pending | “Checking installation” | Check Status reconciles device state before any retry. Keep a second tap from creating another job. |
| App installed, data restore failed | “Installed · Data restore incomplete” | Retry Restore uses the verified snapshot. It does not install again or overwrite newer user changes. |
| Guest import acknowledged | “Added to Vela” | Run opens the chosen container. Show launch success only after separate evidence. |

Basis for the proposed states is S4245–4252, S4264–4274 and S4880–4888. The latter separates sent and confirmed times for zContainer. It does not establish integrated guest execution.

## Source and version decisions

**V03–V07, V19.** S4701–4721 distinguishes feed privacy claims, build and marketing versions, optional digest, OS bounds and Apple TV releases. S4831–4844 includes trust, folders and tracks. S4873–4878 associates a listing with a source. K215 attributes permissions to the feed. K615–617, K676, K1104–1111, K1113 and K1309–1311 distinguish several empty or failed results.

- **Same title, different origin.** Keep publisher, source domain, channel and version visible at selection. Show a two-column origin comparison when a local file shadows an installed bundle. K1167 describes replacement on a later refresh. In Vela, stage the candidate separately. A subsequent background refresh must not promote it without explicit approval. Test a file and two feeds with the same bundle ID.
- **Same version, different build.** Show “2.4 (81) → 2.4 (83)” and the selected track. Mark a newer release requiring another OS separately from the latest compatible one. Test stable build 83, beta 90, an incompatible newer build and an Apple TV-only result. No silent track changes. A missing build number is unknown.
- **Trust before installation.** Distinguish source-declared privacy text, inspected package declarations and observed user grants. Describe a digest match as agreement with the feed, without claiming the publisher was independently verified. Block mismatched bytes. Test a changed digest, absent digest, changed publisher domain and a source whose secure connection fails. Do not offer an insecure retry.
- **Empty states.** A failed feed shows the last successful timestamp and Retry on its own row. A healthy feed with no compatible version offers View Requirements. Following with no posts offers Manage Following. A query with no matches offers Clear Filters. Preserve regional and account choices during retry. Source failure must not erase saved versions.

## Signing and scarce capacity

**V08–V12.** S518–530 carries available, maximum, optional next release time and reuse availability. S1722–1736 separates active and queued holders. K62–65, K123–124, K174–175, K429, K1075–1076 and K1335 describe reservations, extensions and busy holders.

Show a preview with two independent lines, for example “Device slots · 2 installed + 1 reserved” and “App IDs · 2 needed, 1 available”. Expanding the second line shows the main target and each extension, previous mapping, new registration cost and affected capability. Show an expected release date only if available. Never choose an unrelated ID just because it is free.

Test one compatible existing main ID and two extensions requiring new IDs. Removing an optional widget must show exactly which functionality disappears and recompute the registration count. It cannot free a device slot. If all holders are busy, explain the first blocker and offer View Queue. On queue cancellation, release the reservation once, then recompute both counters before proceeding. K861–862 describes queue removal with no device change. Only promise that when no device mutation has begun.

**V08, V13.** K203–204 describes consequences of replacing a signing certificate. K979 and K988 distinguish signing out from a profile or certificate problem. Before any credential replacement, list every affected app, including Vela, and what can still be recovered. Show certificate expiry and profile expiry separately. Test an active certificate with an expired profile. Never recommend certificate revocation for that condition.

## Refresh, app continuity and reminders

**V10, V13, V17.** S1979–1991 models whether a refresh plan includes Zeus. K35 describes skipping a foreign installation. K994–999 describes refreshing the host last. K1337 and K1340–1345 describe an own-certificate installation-server limitation, uncertain host identity and interruption. These are Zeus-specific warnings. Vela must verify its own route.

- Preview the batch with app icons, affected names and separate sections for eligible, skipped and Vela itself. Keep self-refresh conditional on an independently verified method. If Vela hosts a service that would stop during replacement, prove continuity on both devices before enabling it.
- Persist expected identity, prior build, prior expiry and job stage before giving control to the OS. On return compare observed installation and effective expiry. If inconclusive, show “Refresh unconfirmed” with the last known date. A host interruption must never convert successful child renewals to failures.
- K281, K949–952 and S7275–7282 distinguish earliest expiry reminders from automation attempts. Offer an optional lead time, show the next affected app, and group simultaneous reminders. Separate “Last attempted” from “Last renewed”. Test two apps expiring together, one skipped app, notifications disabled and an automation firing during a manual run.
- Ask the assistant “Why is Reader still expiring?” Require a response grounded in Reader's own result, with a link to the failed stage. Batch success totals alone cannot answer that question.

## Backups, deletion and data custody

**V12, V16, V19.** S4137–4144 contains snapshot file names, size and fingerprint. K431–432 describes per-device history and unchanged backups. K611–612 describes deleting only files no other backup uses. K884, K1080, K1134 and K1281 describe restore boundaries. These hints do not prove a particular deduplication or encryption algorithm.

1. Preview recoverability per app before backup. Distinguish “Package included”, “Requires source download”, “Original file needed” and “App data unavailable”. A Files-only import without an archived IPA needs a visible warning before completion.
2. Show the last successful backup separately from the last unchanged check. If contents match, keep the previous snapshot. Prune only after validating the new one. Test two snapshots sharing a package, delete one, then restore the other offline.
3. Restore into staging. Skip device-bound pairing on another device. Never overwrite credentials for a different team. Reject a newer unsupported format before any mutation. Preserve the original encrypted snapshot after an incorrect password.
4. K601–606 distinguishes forgetting a managed record from uninstalling an app and losing deactivated data. In Vela, name the device app, stored IPA and saved data separately. A confirmation must state whether the slot remains occupied. Deleting the final recoverable data copy requires an explicit decision.

## Device comparison script

Run on authorized iPhone and iPad installations with the same fixture where possible. Record build, route, starting state, taps, blocking prompts, VoiceOver focus, preserved selections, elapsed time and final evidence. Mark a feature unavailable if it cannot be reached. For each comparison include a failed retry or interruption. A screenshot can establish visible arrangement, while recovery claims need before-and-after evidence. No live Zeus or Vela comparison has been performed.
