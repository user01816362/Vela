# Working on Vela

Read [the product brief](START-HERE.md), [feature register](Research/FEATURES.md), [Zeus and peers](Research/Zeus-and-peers.md) and [runtime analysis](Research/JITLess.md). Vela is a standalone iPhone and iPad signing app. Keep Rivet's terminal, OS management, development and reverse engineering outside Vela. Treat sibling projects and imported research as read-only references. Exclude the Research directory from the app target and release artifacts.

## Research every feature as you implement it

1. Locate the feature ID and the exact user outcome. Before choosing an implementation, search current Apple documentation, SDK availability annotations, release notes, relevant WWDC sessions, technotes, distribution terms and entitlement eligibility. Check both iOS and iPadOS and the actual deployment target. Follow relevant linked documents and errata. For libraries, check the pinned version's official documentation and license.
2. Inspect the relevant local reference paths in the research notes. Trace UI → operation → persistence → actual outcome including cancellation and errors. Compare with the upstream project's documentation, tagged source, issues and release notes. Identify changes in our fork. Record commit or file hash and date. Do not execute imported apps. Inspect Apple open source when it helps explain behavior. Distinguish an implementation detail from an API an iOS app is authorized to use.
3. Record what each source establishes and what it leaves open. Prefer current primary sources over old reports. If evidence conflicts, keep both citations, define a test that separates the explanations and leave the conclusion open. A missing search result establishes only that the route was not found. Keep independent work moving.
4. Add a feature-specific record under Research/Verification using the template in FEATURES.md. Update the feature row with a relative evidence link. Include negative tests, dependency inventory and a recovery path. Recheck evidence when the OS, toolchain, signing route, relevant dependency or policy changes. Never put personal identifiers, pairing files, credentials or raw private logs in research.
5. Use GitHub Actions for compilation, archives and simulator tests. No local Xcode builds. Run hardware checks on authorized devices when available. Record pending if devices are unavailable. Never infer two-device support from a build, mock, source review or competitor demo.
6. Compare the same scenario in Vela and the reference using measured outcomes. Keep labels honest. Installed, signed, downloaded, exported, refreshed, restored and launched are different events. Avoid public claims of superiority until comparison data exists.

## Regressions and product polish

Review [Interface](Research/Interface.md) and [Chat](Research/Chat.md) before visual or assistant changes. Test partial replies, account switches and large Arabic text in both appearances. Record exact deployment capabilities before exposing effort or tools.

For each change, use the [workflow index](Research/FEATURES.md#workflow-index) to select relevant regression scenarios. Compare local fingerprints before reusing a line reference. Record actual source behavior, plausible failure, reproduction result and proposed fix separately. Preserve exact user-facing wording, next action, rollback and accessibility focus in the acceptance record. Include an interruption test at the last reversible step. A suspected peer defect must never become a claim about that project without reproduction. Keep the research and product UI separate.
