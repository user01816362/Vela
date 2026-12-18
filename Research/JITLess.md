# Why a signed LiveContainer can still show red

Reviewed 17 December 2026 against the local projects/LiveContainer snapshot, upstream source, Apple documentation and PlayLoader. This is a source review. The user's installed signatures, profiles and device logs were unavailable. The user reports success with SideStore and red entitlement rows with another signing setup. That observation does not isolate the changed variable.

## Diagnose the two targets first

Open Settings → JIT-Less Mode Diagnose → LiveContainer Entitlements, then LiveProcess Entitlements. Compare the individual rows on both installs if available. The two navigation links themselves have no failure condition in the local view. Record only the row labels and yes/no values, app version, OS build and signer version. Never request a P12, password, pairing record or full entitlement dump in a support chat.

| Red row | Exactly what the local code checks | What to do |
| --- | --- | --- |
| get-task-allow | Missing or false is red. The main app also warns at startup. | Verify development provisioning for each target. LiveContainer explicitly excludes distribution profiles. A paid team can issue development identities too. Importing a P12 after installation cannot rewrite installed entitlements. |
| application-groups | Requires readable Team ID and at least one group. | Inspect authorized App Groups on each signed target, compare actual shared group identifiers and check group access. Two green lists may have no group in common. |
| keychain-access-groups | Both targets require the shared base group and suffixes 1 through 127. This fork also requires a host-only group on LiveContainer and rejects that group on LiveProcess. | Compare actual memberships against the templates. A missing group or an overprivileged extension fails. Do not give both executables the same list. Preserve the host boundary. |
| Bundle ID | Host compares its bundle identifier with the application identifier after dropping 11 characters. | Check the profile-authorized prefix and final bundle ID. Report a mismatch separately. Do not assume the App ID prefix always equals Team ID. |
| LiveProcess is not installed | The expected extension executable is absent. | Check the installed variant and whether the signing tool removed extensions. This concerns extension availability. |
| App Group Accessible | The separate overview checks for a resolvable group path. | Verify the selected group's actual availability. A group string alone is insufficient. |

Local evidence under projects/LiveContainer

- LiveContainerSwiftUI/Views/Settings/LCJITLessDiagnoseView.swift lines 10–159, 231–243 and 349–390 define those checks. LiveContainerSwiftUI/Views/LCTabView.swift lines 201 and 400–413 check the running host. The warning infers certificate type from a Boolean. A missing value alone does not identify the certificate or explain why a signer omitted it.
- LiveContainerSwiftUI/Utilities/Shared.swift line 169 sets the shared count to 128. Parsing entitlements.xml and LiveProcess/LiveProcess.entitlements gives **129 host entries and 128 extension entries** respectively, with get-task-allow requested by both. These are requested values, not a measurement of the installed app.
- [Upstream diagnostic view](https://github.com/LiveContainer/LiveContainer/blob/5c4900e1f20d802c043646f55c93c66dcd131db0/LiveContainerSwiftUI/Views/Settings/LCJITLessDiagnoseView.swift#L129-L156) checks the shared set without this fork's extra host-only condition. [LiveContainer's diagnostic guide](https://livecontainer.github.io/docs/faq/jit-less-mode-setup) describes development provisioning and the 128 shared groups. This count is a LiveContainer design choice, not a universal Apple requirement.

## Why SideStore helps

There are two events. Installing signs the host and extension with their entitlements. Importing a signing identity later enables compatible guest signing. The latter cannot repair the former. SideStore can participate in both. If only the imported identity changed on the same installed binary, the static entitlement rows should stay the same. If the app was reinstalled or refreshed, its signatures may have changed. Record which event occurred.

The local LCSettingsView.swift lines 624–730 offers manual P12 import and Store paths. Manual import reads a PKCS#12 identity and compares certificate organizational unit to the host team. One generic error covers unreadable identity and team mismatch. This comparison alone does not require an identical leaf fingerprint. Use the known host identity when available and verify usability separately. A public certificate or embedded profile cannot supply the matching private key. See [Apple Security identity source](https://github.com/apple-oss-distributions/Security/blob/main/OSX/sec/Security/SecIdentity.c) and [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).

JIT-less signs already compiled code for compatible guests. JIT concerns generating executable code at runtime. get-task-allow concerns debugging. Treat these as separate capabilities. [Apple's code signing guide](https://support.apple.com/guide/security/app-code-signing-process-sec7c917bf14/web) describes team-based library validation. [Runtime security](https://support.apple.com/guide/security/security-of-runtime-process-sec15bfe098e/web) describes restrictions on executable memory. Neither grants arbitrary guest execution.

LCUtils.m lines 209–241 signs a temporary bundled test library and checks its signature. LCMachOUtils.m lines 963–1004 checks signature registration and library validation, returning a Boolean. This test does not launch a guest. LCAppInfo.m lines 366–440 evaluate the actual guest separately. CodeSigner.m lines 270 onward request positive revocation evidence. An inconclusive trust check must remain distinct from confirmed revocation.

Apple's [XNU file checks](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_descrip.c#L4290-L4316) delegate library validation to system policy. [Kernel signing source](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_cs.c) exposes team identity and validation state. Public source does not reveal every shipping policy or establish the exact kernel on this iPhone. The [iOS 27 release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes) reviewed here do not establish a new general public guest loader or automatic JIT grant. No device compatibility claim follows from SDK version alone.

## PlayLoader assessment

[PlayLoader's README](https://github.com/PlayLoader/PlayLoader/blob/087f170b637f9569a8ee67c1e906649476746eed/README.md) describes bootstrapping SideStore through Swift Playgrounds on iPadOS 27 with WireGuard. It identifies iPhone bootstrap as unsupported. This solves a different problem from hosting a guest.

The actual [package](https://github.com/PlayLoader/PlayLoader/blob/087f170b637f9569a8ee67c1e906649476746eed/Package.swift) includes StosSign, ZIPFoundation, PlayProxy and swift-rsd. [Provisioner.swift](https://github.com/PlayLoader/PlayLoader/blob/087f170b637f9569a8ee67c1e906649476746eed/Sources/Install/Provisioner.swift#L205-L242) inspects extensions and collects groups before signing. Its [signing stage](https://github.com/PlayLoader/PlayLoader/blob/087f170b637f9569a8ee67c1e906649476746eed/Sources/Install/Provisioner.swift#L290-L310) writes the same profile data into extension bundles and calls NativeCodeSigner. A Swift implementation does not guarantee documented iOS APIs or correct authorization for every target. Verify each target independently. No evidence here establishes a LiveProcess repair, improved JIT-less compatibility or a standalone iPhone route.

## Applicability to Vela

The Playgrounds bootstrap fails Vela’s shared-device requirement. Evaluate reusable Swift components independently on iOS and iPadOS. Require an independent first install on each device using the same method. Repeat the following tests on both physical device families and record separate results. All device results remain pending until measured.

## When all credential groups are occupied

In the [local allocator review](LiveContainer-audit.md), LCContainer.swift:528–558 includes hidden apps when counting use and can select a previously assigned group after exhaustion. A complete entitlement list cannot establish unique allocation. This branch alone does not prove access to another guest’s secrets.

For Vela, simulate a small pool with two available groups. Assign one to a hidden container and one to an active container. A third request must wait or fail explicitly. Race two requests for the last free group and confirm a single winner. Do not release a group when a folder is merely detached. Require proof that prior secrets cannot be read before reuse, including after restore. Never expose hidden app names in an unauthenticated capacity warning. If isolation cannot be established, retain the trusted-fixture restriction.

## Vela acceptance tests

1. Show a comparison of host, extension and guest readiness. Separate requested, authorized, signed and runtime-observed capabilities. Label unavailable evidence unknown. Explain the single affected feature and corrective action. Use [Apple entitlement troubleshooting](https://developer.apple.com/library/archive/technotes/tn2415/) and [prefix guidance](https://developer.apple.com/library/archive/technotes/tn2311/).
2. Test development versus distribution, missing debug entitlement, disjoint groups, one missing shared group, host secret access granted to the extension, absent extension, and an App ID prefix distinct from Team ID. Use Vela's own least-privilege group design. Only enforce LiveContainer-specific counts when checking that exact compatibility model.
3. Repeat on the same OS and same owned fixture with a SideStore install and an independently development-signed install. Record changes in host and extension signatures separately from identity import. Include wrong password, missing private key, wrong team, offline trust, expired profile and confirmed revocation. Never change the installed-entitlement result solely because an identity was imported.
4. Report credential usability, signed test result, guest launch and JIT requirement separately. Keep signing and export available when only guest execution is unsupported. Never copy the fallback in LCSharedUtils.m lines 398–415 that can store signing secrets in shared defaults. Fail closed if secure storage fails. A host-only group does not isolate code running inside the host process.

## What changed in the 27 toolchain

[Apple’s Xcode 27 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) describe inspection of project entitlements through development tools and a security settings audit. Use these in development to review target configuration. They cannot attest to what a later signing service actually installed. Compare the final signed host and extension with their authorized profiles after any re-signing.

Apple lists [Allow JIT](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.allow-jit) and [Disable Library Validation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation) for macOS. Exclude both from the iPhone and iPad design. No general public on-device signer for arbitrary IPAs or relaxed guest library policy was identified in the iOS 27 and Xcode 27 release notes reviewed. Treat underlying runtime behavior on each OS build as unverified until tested.

## What Vela should adopt and why

**Decision for iOS and iPadOS 27** — Build one signing and compatibility assessment for both devices. Use Xcode 27 to catch configuration mistakes early. Base the final decision about an operation on evidence from the actual signed targets and device. Keep unverified operations clearly marked as pending.

The review covered the public [iOS and iPadOS 27 release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes), Xcode 27 notes, entitlement availability, Apple security guidance and the source paths above. Release notes describe selected changes. Silence cannot establish that every kernel check stayed identical across OS builds. No evidence in this review establishes that a newer public API was overlooked by LiveContainer's authors.

| Question | Evidence and conclusion | Recommendation and reason |
| --- | --- | --- |
| Can Xcode 27 catch a signing mistake earlier? | Apple's development tools can inspect project settings, entitlements and Info.plist values. The new security audit suggests hardening settings. | Review the app and extension separately. A source configuration can be correct while the final re-signed app is missing a group. Save a redacted comparison from the final build in CI. |
| Does iOS 27 offer a complete on-device IPA signer? | No general public end-to-end route was identified. A cryptographic signing operation does not by itself provision, package, authorize and install an app. | Prove each stage separately with an owned app. Until installation is verified, report only the stages that completed. |
| Can Vela recover the key used to install it? | [SecIdentity](https://developer.apple.com/documentation/security/secidentity) pairs a certificate with its private key. A profile can identify acceptable certificates without granting access to the signer's key. | Detect the installed team and available identity separately. Reuse an accessible, authorized key when verified. Otherwise explain which credential is missing. Never ask for a new certificate solely because the key is inaccessible. |
| Will a paid account fix a red row? | Account membership, certificate type, provisioning and signed entitlements answer different questions. The local diagnostic reads signed values. | Compare the actual failed row before recommending a change. A paid account can also sign a build that lacks the capabilities this runtime expects. |
| Can a development build run every guest? | Matching team evidence is only one part of library validation. The guest can still require unavailable capabilities, another architecture or runtime code generation. | Check the selected guest independently. Show a successful test library check as a limited result. Reserve “Launch verified” for an observed launch of that guest version. |
| Does JIT-less mode make JIT available? | JIT-less execution relies on compatible precompiled code. Software that generates native instructions while running has a separate requirement. | Distinguish “JIT required”, “JIT optional” and “Unknown”. Only mark JIT required from reliable guest documentation or a verified diagnostic. A crash alone is insufficient. |
| Can a Swift implementation remove platform restrictions? | PlayLoader demonstrates an installer workflow with specific prerequisites. Its implementation language provides no additional OS authorization. | Evaluate Swift components for maintainability, testability and supported API use. Reject any core route that requires an iPad-only bootstrap or an unverified external dependency. |

### How the compatibility assessment should work

For each operation, retain the target, evidence source, time checked, result, reason and next available action. Keep identifiers local and redact exported reports. Use the same assessment for Review, Activity, background refresh and AI explanations so those surfaces cannot disagree.

1. **Read the request.** Identify whether the person wants to export a file, install a separate app, refresh an existing installation or launch a guest. Each path has different prerequisites. A missing guest extension must never disable an otherwise valid export.
2. **Compare four layers.** The project requests capabilities. The provisioning profile authorizes a set of capabilities. The final signature contains claims for that executable. The running device determines what actually works. Match values using the entitlement's semantics, including permitted wildcard expansion. Avoid a raw text comparison. If runtime evidence is unavailable, show that gap explicitly.
3. **Check identity and trust.** Verify that the intended key is usable and the selected profile permits the identity and target. Record expiry and trust separately. Retry an inconclusive online check without labeling the identity revoked. Require explicit confirmation before changing teams or replacing an existing credential because those changes can affect access to app data.
4. **Check the runtime boundary.** Compare host and extension privileges. Verify shared storage using synthetic data and confirm that the extension cannot read host-only secrets. If guest code shares the host's privileges, the extension test alone cannot establish guest isolation. Keep real account credentials out of that test environment.
5. **Validate the actual outcome.** Record package verification, installation, test-library validation, guest launch and guest data recovery as distinct events. Preserve the previous working version and original package until the requested operation succeeds. Report which stage failed and where retry will resume.

### Avoid unnecessary signing work

Reuse verified output only when its integrity, relevant inputs and current authorization still match. This reduces repeated work on large apps without trusting stale results.

- Key an artifact record by the complete input content, nested code, signing options, bundle mappings, signer fingerprint, profiles and signing implementation version. Verify the output digest before reuse. A matching app name or version is insufficient.
- Recheck current trust, expiry and device eligibility before use. Discard stale readiness after a host refresh, OS update, changed signing team, entitlement change or credential replacement. Re-evaluate compatibility before deciding whether a new signature is necessary.
- Keep artifact validity separate from runtime compatibility. An OS update may require a new launch test even when the signed file has identical bytes. Never present cached success from another device as a local launch result.
- Measure cold and repeated processing time, peak memory, temporary disk usage and signatures performed. Ship the optimization only if changing a nested framework, profile or signing option invalidates the affected result in tests.

### What the user should see

Show one concise reason in the current workflow. Put target-by-target evidence under Details. Always pair color with text. These examples assume the stated condition has been verified.

| Observed condition | Message | Primary action |
| --- | --- | --- |
| Host is missing the development entitlement required by this runtime | “This installation lacks a permission required to run guests. Importing a key won’t change the installed app.” | Review installation |
| Host and extension have no common authorized group | “Vela and its extension can’t share the selected data container.” | Compare groups |
| Team recognized but no usable key found | “We recognized your signing team. This device needs access to its signing key to sign Reader.” | Choose identity |
| Trust service unreachable | “Certificate status couldn’t be checked. Your saved identity is unchanged.” | Retry check |
| Test library passes but Reader fails | “The signing test passed. Reader stopped during launch. The cause is still unknown.” | View launch details |

Never suggest buying a JIT certificate, blindly reinstalling, revoking a working credential or granting every target the same privileges. Each suggestion must address the observed failure.

### Verification before claiming iOS 27 support

Run the four acceptance tests above on an iPhone and an iPad. Start with an owned fixture that has no JIT dependency. Keep the fixture, OS build and team constant when comparing signers on one device. Change one variable per run. Record the original and final signed target summaries so a signing-tool change can be distinguished from an account change.

| Test | Expected evidence | iPhone | iPad |
| --- | --- | --- | --- |
| First install and refresh through the same supported route | Host and extension claims before and after refresh, plus actual device outcome | Pending | Pending |
| Import a different identity without reinstalling | Identity readiness may change. Installed entitlement evidence stays unchanged. | Pending | Pending |
| Valid host and misconfigured extension fixture | Affected feature identified. Unrelated signing and export assessed independently. | Pending | Pending |
| Test library passes and guest fails | Separate results with no invented diagnosis | Pending | Pending |
| Unchanged repeat versus modified nested code | Verified reuse on unchanged input, invalidation on modification | Pending | Pending |
| OS update or team change | Old runtime evidence becomes stale and is checked again | Pending | Pending |
| Guest and extension isolation | Synthetic host secrets remain inaccessible to both in the supported configuration | Pending | Pending |

For every result record the device family, exact OS build, Xcode and SDK versions, distribution route, signer version, fixture digest, observed result and redacted evidence. Keep GitHub Actions checks for builds and automated tests. A simulator or CI archive alone cannot settle physical-device signing and launch behavior.

Revisit this decision when Apple publishes a relevant API, entitlement or release note. Require a first-party availability statement covering both iOS and iPadOS, confirmation that Vela qualifies for any restricted capability, and a working physical-device test before replacing the current route.
