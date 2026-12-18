# Vela interaction design · 18 December 2026

These are prototype decisions for V01–V20. Source observations are separate from release tests. No visual ranking is possible from the Zeus dump alone.

## What earns permanent space

| Reference under projects/ | Observed pattern | Vela decision |
| --- | --- | --- |
| LiveContainer/LiveContainerSwiftUI/Views/LCTabView.swift:52–68 and AppList/LCAppListView.swift:597 | Apps, Settings and conditional Sources and Tweaks. Search belongs to the app list. | Library opens first. Search filters that list. Store keeps its own search. Do not move the navigation targets when a capability changes. |
| SideStore/AltStore/My Apps/MyAppsViewController.swift:116–128,424–427,516–537,591–607 | Pull refresh, app-specific accessible verbs and progress reset when rows are reused. | Pull updates displayed metadata. Signing renewal has a labeled Refresh action. VoiceOver says “Refresh Reader, expires tomorrow”. Scroll a running row away and verify progress cannot move to another app. |
| feather/Feather/Views/TabView/TabEnum.swift:11–41 | Certificates can be a full destination. | The account menu contains Signing Identities. A warning on an affected app deep-links directly to the correct identity. Return restores the review draft. |
| Zeus RootTab and AppPageSubject | Five declared destinations and a detail model serving Library and sources. | Keep the shared detail. Put discovery, sources and followed updates in Store. Use the app icon as the visual anchor. See [Zeus audit](Zeus-audit.md). |
| FlekDeck install tray, ipadn version queries, SideInstaller reports and Kova status routing | Progress stages, incomplete query results, diagnostic context and fragile text-based navigation. | One Activity list with direct links by job ID. Keep the last successful data visible during a retry. See [peer scenarios](Peer-workflows.md). |

## Prototype these screens in order

**1. Library, returning user.** Navigation title, Import and account. Show one consequential issue above the first app. Suppress healthy counters until relevant. An active queue exposes Activity through a toolbar item. Keep the row order stable while scrolling. Expiry changes update the text without pulling an item from under a finger.

    Library                                      +   Account
    Reader expires tomorrow                       Refresh
    Search Library
    All     On Device     In Vela     Files
    Sketch       In Vela · Personal                   Run
    Atlas        On Device · 6 days                  Open
    Reader       On Device · Tomorrow              Review

The example uses illustrative data. If Reader has a blocker, change the banner to Review too. Derive all actions from the same record. On the first visit omit filters and counters. Offer Import IPA, Browse Store and a quiet Restore Backup link.

**2. Store.** Keep region and the active purchasing account visible beside search. At large text sizes move them onto separate rows. Selecting an account must never silently change the signing identity. Each result has the app, publisher, source and one verb. Show “View in App Store” when only a handoff is available. Preserve query, scope, selection and scroll on return. When reviewing a source change, show old and new domains together.

**3. App detail.** Keep icon, name, version, source and primary action in a stable header. Order the content by immediate decision, current job, changes since installed version, then supporting information. Put identity edits and optional extensions behind Review Options. Show the consequence beside each toggle. A guest version picker shows the selected container and whether the data can be restored before a downgrade.

**4. Full capacity.** Show “2 installed · 1 reserved by Sketch” and the separate identifier cost. Tapping Sketch selects the job. Show the exact outgoing app and whether removal and a helper are required. Keep a visible Cancel. Do not use a draggable swipe as the only way to deactivate an app. If preservation cannot be proven, do not offer a managed swap.

**5. Activity and failure.** Show waiting reason, stage and relevant action. A request sent to the device changes to Checking Installation. Use Check Status while its outcome is unknown. A failed restore gets Retry Restore. Keep the technical error collapsed and offer Explain. Opening help must preserve the original state even if the queue changes underneath it.

**6. Help.** Start with a short deterministic explanation beside the failed action. Expand into a conversation only on request. On iPhone present one resizable sheet with a clear Close button. Opening a comparison replaces the sheet's content and provides Back. On iPad use a trailing inspector that can collapse as width shrinks. Keep the draft and transcript anchored to the same app and job. See [chat and API contract](Chat.md).

## Appearance contract

Follow Apple's [Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode), [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility), [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass) and [progress guidance](https://developer.apple.com/design/human-interface-guidelines/progress-indicators). The choices below are Vela defaults.

| Element | Light | Dark | When contrast or size changes |
| --- | --- | --- | --- |
| Navigation | Native toolbar and tab materials | System dark materials | Reduce Transparency uses a stable opaque fallback. Avoid extra glass around individual rows. |
| Content | System background and grouped surfaces | System dark background with elevated groups | Use separators or spacing to establish groups. Avoid shadows as the only boundary. |
| Accent | Restrained app-art tint near the icon | Independently resolve a readable tint | Fall back to semantic foreground when art is low contrast. No blanket blue wash or meaning conveyed by hue alone. |
| Status | Text plus symbol and a single action | Same hierarchy with adaptive semantic colors | For dark red icons or monochrome appearance, the written state still explains the problem. |
| Chat | Primary text on the reading surface, quiet user bubble | Separate elevated bubble and code surface | Test selected text, links, syntax colors, disabled controls and placeholders independently. |

Default to System and offer Light and Dark. Apply the choice throughout every scene, sheet, menu, popover, chat, code block, report preview and empty or failure state. Recompute palette and syntax tokens on a live appearance change. Preserve keyboard, selected text, draft, scroll anchor and running task. No screenshot assets with baked-in light backgrounds. Keep true black an optional later experiment.

Use Dynamic Type, text styles and generous hit areas with a 44-point design target. At accessibility sizes stack title, status and control. Do not truncate the only explanation of a destructive action. In Arabic mirror navigation and reading order. Keep identifiers, URLs and code directionally isolated. Announce state transitions once. Replace zoom and continuous motion with a short fade or an immediate transition under Reduce Motion. Use a success haptic only after a verified user-initiated result.

## Evidence required

Capture the six screens in English and Arabic under both appearances, then test largest accessibility size, Increased Contrast, Reduce Transparency, Reduce Motion and VoiceOver on compact iPhone and narrow and wide iPad. Exercise hardware keyboard, software keyboard and interrupted sheet dismissal. Compare task completion, number of blocking prompts, lost drafts, incorrect actions and recovery steps. Record results per device in FEATURES.md. All screenshots and measurements remain pending.
