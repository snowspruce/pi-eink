# DESIGN.md — Native Client (iOS / macOS) Design System Contract

> Scope: `client/Apps/Shared` SwiftUI UI (PiApp iOS 17+ / macOS 14+, Swift 5 mode).
> This file is the source of truth for visual style. `AGENTS.md` points coding agents here.
> Web mobile (`viewer/server.py` `PHONE_CSS` / `PHONE_DARK_CSS`) remains the visual parity reference.

## Non-goals

- Do not introduce a third-party UI/design framework without explicit approval.
- Do not change the Web viewer / e-ink CSS from native UI work.
- Do not adopt iOS 26/27-only APIs (Liquid Glass, newer SwiftUI APIs) without an `#available` gate or an explicit deployment-target decision. The installed `swiftui-pro` / `apple-skills` reference newer OS versions; treat them as reference, not mandates.

## Design principles

1. **Lightweight**: the app is a thin remote for pi; avoid heavy toolbars, chrome, borders, shadows and extra rows.
2. **Web mobile parity**: same semantic roles, compact chat transcript, dot-matrix running marks, markdown rendering. Dark mode is neutral charcoal (`#161616` / `#242424` / `#1E1E1E`), never pure black; the legacy Web phone CSS still uses blue-tinted `#1c1c1e` — native is the neutral-charcoal reference.
3. **Conversation rows (Web mobile pattern)**: each user/assistant message is a left-aligned role pill (`DSChatRoleHeader`: avatar icon + name `你/You` or `助手/Assistant`; user accent fill with contrast-audited `piOnAccent`, agent elevated pill; running agent shows tinted pill with the 4×3 dot matrix inside the pill) followed by content on the next line — no right-aligned user bubble. Content blocks use Markdown rendering; thinking/tool details stay hidden.
4. **Calm surfaces**: no decorative strokes/borders. Color and surface contrast carry hierarchy; tables, blockquote bars, markdown rules and required hairlines are the only exceptions.
5. **Accessible by default**: 44pt minimum touch targets, WCAG AA secondary text (>= 4.5:1), Dynamic Type clamped by `PiFontMetrics`, Reduce Motion honored.

## Tokens (`client/Apps/Shared/DesignSystem/Tokens/`)

### Colors — `Color+DS.swift`

Only semantic tokens are allowed. Raw hex values and `PiColorPair` live exclusively in `Color+DS.swift`.

| Token | Light | Dark | Usage |
|---|---|---|---|
| `Color.piBackground` | `#FFFFFF` | `#161616` | Screen / list row / bottom panel background (neutral charcoal) |
| `Color.piSurface` | `#F2F2F7` | `#242424` | Outer content cards (notes/ask/approval/workflow), input pill, fields |
| `Color.piElevated` | `#ECECF0` | `#1E1E1E` | Single inset level: code/command blocks, input fields, option rows, table header, inline code |
| `Color.piCodeBackground` | `#ECECF0` | `#1E1E1E` | Alias of `piElevated` |
| `Color.piInlineCodeBackground` | `#ECECF0` | `#1E1E1E` | Alias of `piElevated` |
| `Color.piSeparator` | `#D1D1D6` | `#3A3A3A` | Quiet hairlines: blockquote/compaction rules, remaining dividers |
| `Color.piTableSeparator` | `#8E8E93` | `#7A7A7A` | Stronger horizontal rules for Markdown tables (0.75pt bottom rule on every data row, none under the header; ~2.8–4.1:1) |
| `Color.piTextPrimary` | `#1C1C1E` | `#ECECEC` | Primary text |
| `Color.piTextSecondary` | `#636366` | `#9C9C9C` | Secondary/status text (>=4.5:1 on page, surface and inset) |
| `Color.piAccent` | `#0066CC` | `#4DA3FF` | Links, primary actions (root `.tint`) |
| `Color.piOnAccent` | `#FFFFFF` | `#0B1F33` | Foreground on accent fill (white on dark blue; dark on light blue in dark mode) |
| `Color.piOnSuccess` | `#FFFFFF` | `#063016` | Foreground on success fill |
| `Color.piOnWarning` | `#FFFFFF` | `#332000` | Foreground on warning fill |
| `Color.piOnDanger` | `#FFFFFF` | `#3A0B08` | Foreground on danger fill |
| `Color.piSuccess` / `piWarning` / `piDanger` / `piInfo` | `#15722F` / `#9A4A00` / `#B3261E` / `#0B57D0` | `#4CD964` / `#FFB340` / `#FF6961` / `#64B5F6` | Status/actions |

Derived tokens (must stay in `Color+DS.swift`; not raw hex pairs):

| Derived token | Definition | Usage |
|---|---|---|
| `Color.piBackgroundTransparent` | `PiPalette.background.color.opacity(0)` | Same-hue alpha-0 endpoint for `DSVerticalFade` / `dsVerticalFadeMask`; never used directly in feature files |
| `Color.piRailMarker` | `PiPalette.secondaryText.color.opacity(0.45)` | Inactive translucent user-input minimap tick |
| `Color.piRailMarkerActive` | `PiPalette.accent.color.opacity(0.9)` | Active/previewed translucent user-input minimap tick |

Rules:
- Never use `Color.black`, `.systemBackground`, `.systemGroupedBackground` or literal RGB for app surfaces.
- Never use pure black or blue-tinted dark gray for the dark background; dark background = `Color.piBackground` (`#161616`, neutral charcoal).
- `PiPalette` is the single source of truth: `PiContrast` derives its backgrounds from it, G8 asserts the table above matches `Color+DS.swift` and recomputes WCAG ratios, and G3 `a11y.bg.*` / G8 visual loop sample the actual rendered screenshot.

### Typography — `Typography.swift`

| Role | Base size | Notes |
|---|---|---|
| Body | 15 app / 17 Markdown | `piFont(15, scale:)`; Markdown body 17 with line-spacing `0.42×body`, block gap `0.85×body`, list gap `0.45×body`, tracking 0.25 |
| Page title (root) | 22 bold | Home / Pair only: `piFont(22, weight: .bold, scale:)`; compact pushed pages and sheets use 17 semibold headers |
| Compact header | 17 semibold | Pushed page headers (ProjectSessions / Session / FileBrowser) and `DSSheetScaffold` titles; 44pt bar, flat back/actions |
| List row title | 15 medium | `DSListRow` / `DSFormRow` (48pt min height); session list titles use 17 semibold, project list titles 16 semibold; `DSListRow` supports monospaced model IDs at 14pt (`titleDesign: .monospaced`) and model picker deduplicates repeated provider subtitles |
| Section header | 11 semibold | `DSSectionHeader`; secondary color with `0.4` tracking, case preserved for zh/en |
| Heading 1/2/3 (Markdown) | 26 / 22 / 19 | Bold, tighter line spacing, tracking 0.3 |
| Role header | 12.5 semibold | Compact role pill (`DSChatRoleHeader`, 9×5 padding): avatar icon + name (user accent fill/onAccent; agent elevated pill; running agent includes the 4×3 dot matrix inside the pill), content follows on next line |
| Labels / buttons | 11–13 | `piFont(...)`; secondary color |
| Code (block / inline) | 14 / 13.5 | Monospaced, max 20pt |
| Status micro | 10–11 | Secondary color; `CountBadge` 10 bold, badges/captions 11 |

Rules:
- Always use `piFont(:weight:design:scale:)` or `PiFontMetrics`; no fixed `.font(.system(size:...))` in feature views except specialized Markdown/card internals already owned by DesignSystem/Markdown.
- `PiFontMetrics` clamps: min 11pt, body max 34pt, code max 20pt, scale `0.85...1.8`; system Dynamic Type is folded into `\.appScale` by `RootView`.
- Localization: add zh/en strings in `Localization.swift`; no visible hardcoded text.
- **Console instrumentation**: operational metadata is monospaced/tabular — project/session paths, session ports, model IDs, version/server rev, execution step indices (`01`–`05`), counts and timers use `design: .monospaced` and/or `.monospacedDigit()` in secondary text. Home and Pair share the 22pt bold page title; project-session headers show the path as an 11pt monospaced subtitle; session rows no longer render the raw session id line (id stays in identifiers/accessibility).

### Spacing, radii, hit targets — `Spacing.swift`

- `DSSpacing`: `xxs 2`, `xs 4`, `sm 6`, `md 8`, `cardInset 10`, `lg 12`, `gutter 16`, `xl 18`, `xxl 24`.
- Message rhythm: transcript row gap `32` (airy editorial spacing; role header/content gap 8); transcript horizontal margin 16, bottom panel horizontal margin 16.
- `DSRadius`: `hairline 1.5`, `sm 8` (inline/compact buttons, role pills), `field 10` (inputs, regular buttons), `code 10`, `cardCompact 12`, `card 14`, `sheet 16`, `pill 24`. `DSButtonSize` visual heights 28 inline / 32 compact / 40 regular, transparent hit padding keeps 44pt.
- `DSIconSize`: `micro 9` (clamped to 11 by `PiFontMetrics.minSize`), `tiny 11`, `small 13`, `regular 15`, `control 17`, `large 18`, `title 24`, `hero 32`; all scale through `piFont`.
- `DSHitTarget.minimum = 44` for every tappable control.
- Reading column: `PiLayout.regularMaxContentWidth 820`, `compactLandscapeMaxContentWidth 640`; editor max height `120` regular / `72` compact.
- Bottom bar: one compact row (icons/text actions) + unified pill composer (`+`, editor, send/stop).

## Surfaces, borders, materials, motion

- **Surfaces (3 roles max)**: `piBackground` (page) → `piSurface` (all outer content cards, notes, composer/input pill) → `piElevated` (the single inset level inside a card: code/command blocks, input fields, option rows, table header, inline code; `piCodeBackground`/`piInlineCodeBackground` are aliases). Never stack opacity-derived surfaces (`piBackground.opacity(...)`) or use a fourth shade inside a card. Session uses inline navigation title on iOS for more conversation space. No decorative gradients; only functional edge fades via `DSFade`/`DSVerticalFade` + `dsVerticalFadeMask` using `Color.piBackground` ↔ `Color.piBackgroundTransparent` (never raw clear/black/white): the session header and bottom panel use opaque `piBackground` backing that extends through the top/bottom safe areas, with 16pt `DSVerticalFade` strips (`DSFade.chromeHeight - chromeOverlap`) fading the transcript edge just below the header and just above the bottom panel; controls stay above the fade, status-bar/header content is never transparent, and the rail uses a vertical fade mask; no decorative shadows (only floating jump-to-bottom control).
- **Text (2 neutral levels + semantic)**: `piTextPrimary` for all body/titles/tree rows/system messages; `piTextSecondary` for metadata/hints/status/descriptions/prefixes; `piAccent` for links/selection/interactive; `piSuccess`/`piWarning`/`piDanger`/`piInfo` only for semantic status icons/values. No system `.primary/.secondary/.tertiary`, no text opacity levels (`0.85/0.86/0.9`), and no system `.red/.green/.orange` in feature views — hierarchy comes from weight, size and spacing. Exception: decorative user-input rail ticks use the dedicated translucent tokens `piRailMarker` (secondary text @ 45%) and `piRailMarkerActive` (accent @ 90%); no other text/surface opacity is allowed.
- **Separators**: two semantic hairlines, no opacity variants: quiet `piSeparator` for blockquote bar, Markdown rule and compaction line; stronger `piTableSeparator` for Markdown table row bottom rules (0.75pt on every data row including the last, no rule under the header) so horizontal rows stay legible on page/card/inset surfaces.
- **Borders**: forbidden for cards, inputs, buttons, code blocks, images and Markdown tables. Tables use **horizontal row separators only** (no vertical lines, no outer border). Remaining allowed lines: blockquote leading bar, Markdown thematic rule, required layout dividers (queue footer divider, sheet header hairline in `DSSheetScaffold`, system menu separators), and the transient macOS drop-target highlight. Use `.dsSurface` / `.dsField` / `DSCard` instead of ad-hoc strokes.
- **Background tasks**: running tasks always show; terminal tasks (completed/failed/killed) stay only 5 minutes (`BackgroundTasksPresentation.terminalRetentionMs`) then disappear even without new snapshots (30s tick), so a failed task cannot stick to the bottom forever.
- **Buttons**: no `.buttonStyle(.bordered)` / `.borderedProminent` in feature views; filled buttons always pass an explicit `onTint` from `piOnAccent/piOnSuccess/piOnWarning/piOnDanger` (contrast >= 4.5:1 enforced by `a11y.button.*` probes and G8). Visual heights are compact (28 inline / 32 compact / 40 regular) while transparent hit padding keeps a 44pt target. Card actions are auto-width compact/trailing, not giant full-width blocks.
- **Bottom bar**: always one compact row — quiet neutral text actions (no tinted pills/backgrounds, no top divider) + single-line status (truncates/min-scales instead of wrapping to a second row). Composer pill is the only visual focus; input uses `TextField(axis: .vertical)` with native placeholder alignment. Unsent composer text is saved per session (`ComposerDraftStore`, `pi.composerDraft.<sid>` in UserDefaults, debounced 300 ms, cleared on successful send) and restored on appear so an app refresh/relaunch never drops a draft.
- **Back gesture**: custom compact headers hide the system navigation bar, so push destinations (Session / ProjectSessions) must apply `.edgeSwipeBack()` (leading 24pt edge drag → dismiss); never ship a custom-header pushed page without it.
- **Native control restraint**: avoid system toolbar glass capsules / large navigation titles / translucent status-bar slabs in sheets and pages. The document/file-browser entry in session detail and project session list uses the document icon (`DSIconView(.docText)`, not `.folder`), sits at the far right of the compact header/toolbar, and on iOS opens `FileBrowserView` as a pushed page with a 44pt back header (`files.back`, hidden system nav bar, edge-swipe back), not a sheet. Sheets use `DSSheetScaffold` (custom 17pt header, 44pt `DSQuietButtonStyle` actions with a 15pt-semibold accent done button, and a 0.5pt `piSeparator` hairline under the header so scrolled content does not merge into the title); iOS Home uses a 44pt custom top bar with a 22pt bold page title + flat actions (search collapsed toggle row); ProjectSessions / Session / FileBrowser use compact custom top bars (44pt flat back/actions + inline 17pt semibold title + opaque `piBackground`). Dense Settings-like pages use `ScrollView` + `DSSectionHeader`/`DSFormRow`/`DSMenuRow` rows instead of `Form`/`Picker` rows with large system spacing. System `Menu` items use `DSMenuLabel` to preserve accessibility identifiers.
- **Settings / dense forms**: build every section as `DSSectionHeader` above a grouped `piSurface` panel (continuous `DSRadius.card`, 12pt horizontal / 4pt vertical inner padding, sections separated by 24pt) containing rows (`DSFormRow` 48pt min height, read-only values in 13pt secondary or monospaced; `DSMenuRow` for pickers; `DSListRow`-based full-row actions so icons/titles left-align with form labels and keep 44pt targets; destructive rows use `titleColor: .piDanger`). Fields inside a panel use the inset `piElevated` surface; the group panel carries hierarchy instead of borders or card-in-card nesting. Do not hand-build capsule status badges (use `StatusBadge`), full-width quiet-button rows (indent mismatch), or per-section custom menu/button styles. Account actions (change server, sign out) live in the Account section; no orphan trailing action without a section header.
- **Live sessions**: a project's live session appears once in its session list, never a separate "live now" row above the list. Every live status uses the same capsule `LiveBadge` after the session title (`HStack(alignment: .center)`): a 6pt leading dot **before** the label, vertically centered inside the capsule (no trailing dot, no baseline hacks). Status priority: `live && waiting != ""` → warning capsule `session.waiting.<kind>` ("待审批/Approval", "待回答/Question", "等待电脑/Waiting"; approval > ask > ui); else `live && busy` → accent capsule `project.session.running` "执行中/Running"; else `live && !busy` → success capsule `project.session.live` "进行中/Live"; not live → no status. Project rows use the same `LiveBadge` capsule (`piSuccess`) for consistency.
- **Runtime semantics & context cards**: status strip shows bridge `runPhase` (`compacting`/`retrying`/`settling`) as 11pt text (`session.runPhase.<phase>`), context percent turns `piWarning` at ≥85% (`runtime.context`). Compaction / branch-summary rows render as a collapsed disclosure row (icon + title + optional `tokensBefore` meta + chevron; 44pt) that expands into a `piSurface` card with `MarkdownTextView` summary; legacy rows without metadata keep the slim divider. Branching sessions (`branching.count > 1`) show a `DSBanner` info strip (`session.branchBanner`) above the transcript; the transcript/inputs only contain the active branch.
- **Composer delivery mode**: while busy with text/image the composer shows one quiet 44pt mode toggle (`composer.deliveryMode`): `Queue`（排队，默认可编辑 follow-up 队列）↔ `Steer`（插话，`deliverAs=steer` 经 pi 在当前回合结束后送达）; send icon/label follow the mode. Never add a second input row or permanent selector.
- **Suggestion groups**: slash suggestions may carry `group` (`builtin|extension|prompt|skill|model`); render one 11pt semibold secondary header label per group (`composer.suggestion.group.<group>`) instead of a flat mixed list.
- **Session resources & trust**: bridge `/state` publishes `trusted` + `resources` (tools/commands/skills/prompts counts); session settings shows `项目信任 / 已加载资源` rows (`settings.session.trust`, `settings.session.resources`); untrusted live sessions show a warning `DSBanner` (`session.untrusted`). All from viewer snapshot `session.trusted/resources`; no client-side trust guessing.
- **Component typography**: DesignSystem components must scale through `piFont(..., scale: appScale)` — never system semantic text styles (`.caption/.subheadline/.headline`), otherwise the in-app text-size setting skips them (G8 enforces).
- **Line-separated lists with charcoal rows**: `List`/`Form` in dark mode can paint row backgrounds `systemBackground` (#000) under `scrollContentBackground(.hidden)`. Every row must set `.listRowBackground(Color.piBackground)` + `.listRowSeparatorTint(Color.piSeparator)`; cards remain `piSurface`. Never use default List row backgrounds or `ScrollView` cards for project/session lists.
- **Long-list sheets**: use a pinned `DSInputField` search bar (debounced server-side filtering), a small loaded/total count, virtualized `List` rows, and auto-load-on-scroll plus an explicit retry/load-more row. Never render a non-interactive "more" text row; older bridges without paging metadata show a quiet legacy notice and search still works.
- **Session rename**: session detail toolbar has a `pencil` button (`session.rename`, hidden for readonly caps) that opens `SessionRenameSheet` (`DSSheetScaffold` + `DSInputField` + quiet Cancel/Save, identifiers `session.rename.*`); saving calls `POST /sessions/<id>/title` through `SessionViewModel.renameSession` and shows a success/error toast; an empty field clears the custom title back to the default.
- **Human input timestamp**: every user message shows its send time (`HH:mm` today, `MM-dd HH:mm` earlier this year, `yyyy-MM-dd HH:mm` previous years; 11pt `piFont` monospaced digits, `piTextSecondary`) as the last line under its blocks (`user.time.<messageId>`), from `Message.timestamp` via `AppFormatting.messageTime` / `TimeFormatting.messageTimestamp`.
- **User input minimap**: the transcript's trailing edge has a floating 44pt-wide touch rail with one short rounded horizontal tick per human input (12×3pt translucent `piRailMarker`; active 18×4pt translucent `piRailMarkerActive`), covering the **whole session** via `/sessions/{sid}/inputs` outline (not just the loaded message page). Tick spacing is clamped to 12–28pt center-to-center (min/max gap); the rail viewport is max 52% of the transcript height and ≤420pt (min 44pt). When even the minimum spacing cannot fit, the marker strip becomes a clipped sliding window with a 24pt top/bottom fade mask (`dsVerticalFadeMask`) so ticks fade in/out at the edges: drag/touch near the top/bottom edge auto-slides the strip so all inputs remain reachable while keeping minimum gap; the visible active tick stays under the finger and VoiceOver adjustable steps keep the target visible. Touch/drag previews the selected input (`piSurface` + `DSShadow.floating`, role label, ≤10 lines, truncation footer when the outline snippet is truncated, image-only fallback); release scrolls to the loaded row, or lazily loads a bounded message window around an unloaded input (`anchor=<id>` page) and then scrolls, preserving min/max spacing and bounded memory; jump-to-bottom exits the detached window back to the live tail. SessionView overlays 24pt `DSVerticalFade` strips at measured root-coordinate boundaries (header/banner bottom and bottom panel top) above transcript content: top opaque `piBackground` → transparent below the status/nav header + banners, bottom transparent → opaque `piBackground` above the actions/status/model + composer panel; non-interactive and above scroll content, so content fades out/in under both bars instead of clipping abruptly. The rail exposes `transcript.inputRail` label/value/hint and adjustable actions; no raw colors/fonts/radii.
- **User input minimap**: the transcript's trailing edge has a floating 44pt-wide touch rail with one short rounded horizontal tick per human input (12×3pt translucent `piRailMarker`; active 18×4pt translucent `piRailMarkerActive`), covering the **whole session** via `/sessions/{sid}/inputs` outline (not just the loaded message page). Tick spacing is clamped to 12–28pt center-to-center (min/max gap); the rail viewport is max 52% of the transcript height and ≤420pt (min 44pt). When even the minimum spacing cannot fit, the marker strip becomes a clipped sliding window with a 24pt top/bottom fade mask (`dsVerticalFadeMask`) so ticks fade in/out at the edges: drag/touch near the top/bottom edge auto-slides the strip so all inputs remain reachable while keeping minimum gap; the visible active tick stays under the finger and VoiceOver adjustable steps keep the target visible. Touch/drag previews the selected input (`piSurface` + `DSShadow.floating`, role label, ≤10 lines, truncation footer when the outline snippet is truncated, image-only fallback); release scrolls to the loaded row, or lazily loads a bounded message window around an unloaded input (`anchor=<id>` page) and then scrolls, preserving min/max spacing and bounded memory; jump-to-bottom exits the detached window back to the live tail. The session header/bottom panel are opaque `piBackground` (extending through safe areas); a 16pt `DSVerticalFade` below the header (opaque at the header edge → transparent) and above the bottom panel (transparent → opaque at the panel edge) softens the transcript edge without letting scrolled content show through status bar, header, or panel. The rail exposes `transcript.inputRail` label/value/hint and adjustable actions; no raw colors/fonts/radii.
- **Live agent activity**: while the current turn is busy, render `RunningActivityLine` as a compact `piSurface` strip under the assistant content/header: phase icon + phase label (`正在执行工具/正在思考/正在回复/正在准备`), pulse dots, wall-clock elapsed, and a one-line detail. Tool activity shows the tool name chip (monospaced/accent) + argument summary with a combined accessibility label (`bash ls`); thinking/responding shows the snippet. Reduce Motion freezes pulse dots; idle removes the strip (`activity.line`). The 4×3 LED dot matrix stays in the assistant role pill.
- **Version & updates**: Settings “版本与更新” section shows App version, server rev, bridge protocol and `minAppVersion` warning (`DSBanner`); stale bridge sessions show a warning count + `settings.version.reloadIdle` action to reload all idle sessions (busy skipped with explanation). It is a server/bridge compatibility view, not an in-app store updater.
- **Project files**: the session header's trailing button is the project file browser (`session.files`, `.docText` icon — session settings live on Home only; E2E drives them through the DEBUG-only `PI_E2E_SETTINGS_HOOK=1` button); the project sessions header carries the same entry (`project.files`, macOS `mac.project.files`). iOS opens `FileBrowserView` as a pushed NavigationStack page (compact 44pt back header `files.back`, hidden system nav bar, `.edgeSwipeBack(onBack:)`); the session header keeps the files entry rightmost (after queue/share/settings), project sessions keep it after refresh, and macOS keeps native sheet presentation. The plain `List` uses `DSListRow` rows (`files.entry.<path>`, dirs with `.folder`/accent + chevron, files with `.file` + `ByteCountFormatter` size), separators aligned to row content (`listRowSeparatorLeading`), the path bar shows the current relative path (no duplicate up button); header back/edge swipe pop one directory when inside a subdirectory and dismiss the browser at root. Files open `FileContentView` (`file.done`): text renders through `CodeBlockView` (highlighted/copyable/horizontal scroll), `.md` through `MarkdownTextView`, images through `GET /file?raw=1`, binary files show `EmptyStateView` `file.binary`; truncation shows `file.truncated`. `SettingsView`'s project-roots `TextEditor` is height-capped (64–88pt, scrollable) so long absolute paths do not consume half the sheet. No new tokens or third-party renderers.

- **Session maintenance**: Session settings (opened from `session.settings`) include an optional `SessionMaintenance` section with a `DSListRow` “Reload extensions & config” action (`settings.session.reload`); disabled while the session is busy/offline/read-only, closes the sheet and sends `actions/reload` through `SessionViewModel.reloadSession()` (bridge `/reload`, never chat text). Model picker legacy-bridge notice offers the same reload action inline. The model picker sheet (`ModelPickerSheet`) also carries a pinned `DSMenuRow` for pi's thinking strength above the search field (`thinking.menu`, `session.thinking.title`, values `thinking.level.*` = off/minimal/low/medium/high/xhigh/max, current from `SessionInfo.thinking`); disabled when the session is offline or read-only; selecting sends `/thinking <level>` through `SessionViewModel.setThinking` (bridge clamps to the model and reports the applied value).
- **Waiting on desktop UI**: blocking `ctx.ui` dialogs are observe-only (`session.waitingForUser`): show a top `DSBanner` (warning tint, `questionmark.bubble.fill`, 44pt row, `session.waiting`) reading “等待电脑端完成交互（Select）：<title>”; never render response controls/buttons. Known plugin notes map to localized titles/icons (`workflow`, `intercom_message`, `scheduled_prompt`, `proposed-plan`, `web-search-content-ready`, subagent steering/attention) while unknown customTypes keep the generic fallback.
- **Notification restraint**: structured background-task/subagent notes always render as quiet inline rows (status glyph + name + short meta; failure shows one red error line, no outer card, no command/output-path dump). Full task details/logs stay in the runtime background card while it is retained; runtime cards show active tasks immediately and keep terminal rows for 5 minutes (`BackgroundTasksPresentation.terminalRetentionMs` / `SubagentsPresentation.terminalRetentionMs`). Do not add a second bell/title header or big surface card above structured note rows.
- **Motion**: default `piWithAnimation(reduceMotion)` 0.15s easeInOut; Reduce Motion must freeze/replace motion (dot matrix static frame). Running marks: agent `.spin` 4×3 LED matrix 1.6s scan + 3.2s glow; workflow/subagent/bg marks 3×3 1.2s; session-list `执行中` badge (`LiveBadge(animated: true)`, `session.running.<id>`) uses `DSSquareDotMatrix` — a 3×3 **square** LED dot matrix scanning 1.2s — and falls back to `DSBreathingDot` (6pt dot, opacity 0.3↔1.0 over 1.2s) when the text scale exceeds 1.3× so the capsule cannot fit the matrix; both freeze under Reduce Motion; server/SSE digest state buckets elapsed to 5s, while local visible elapsed tickers (`activity.elapsed`, bottom status) tick 1s without triggering network updates. No new animations without Reduce Motion path.

## Components & Styles (frozen, single implementation)

| Item | File | Status / use |
|---|---|---|
| `DSCard` | `DesignSystem/Components/Card.swift` | Frozen generic card (InfoCard, new cards) |
| `DSChatRoleHeader` | `DesignSystem/Components/ChatRoleHeader.swift` | Frozen chat header: avatar + role name (user/agent) + running dots; content follows below |
| `DSActionButton` | `DesignSystem/Components/Buttons.swift` | Frozen bottom-bar text action button (`action.*` ids) |
| `DSIcon`, `DSIconView`, `DSLabel` | `DesignSystem/Components/Icon.swift` | Frozen SF Symbol catalog + icon/label renderer; only approved icon path |
| `DSRunningDots` | `DesignSystem/Components/RunningDots.swift` | Frozen 4×3 LED running mark; accessibility label injected by caller so DS does not depend on feature/localization types |
| `DSSquareDotMatrix` / `DSBreathingDot` | `DesignSystem/Components/RunningDots.swift` | Frozen running-badge indicators: 3×3 square dot matrix 1.2s scan, 6pt breathing dot fallback (scale > 1.3×); decorative (`accessibilityHidden`), Reduce Motion freezes |
| `DSSheetScaffold` | `DesignSystem/Components/SheetScaffold.swift` | Frozen sheet chrome (custom header/title/cancel/done/trailing/background; 0.5pt header hairline) |
| `DSListRow`, `DSFormRow`, `DSMenuRow`, `DSSectionHeader` | `DesignSystem/Components/Rows.swift` | Frozen list/form/menu row and section header primitives (15pt medium title; `DSFormRow` 48pt min height; `DSListRow` supports `titleColor` for destructive rows, `titleSize`/`titleDesign` for monospaced model IDs; `DSSectionHeader` 11pt semibold + 0.4 tracking; `DSMenuRow` = label + accent value + chevron picker row) |
| `DSBanner` | `DesignSystem/Components/Banner.swift` | Frozen connection/readonly/error banner |
| `DSInputField` | `DesignSystem/Components/InputField.swift` | Frozen single-line input (placeholder/clear/readonly/error) |
| `DSMediaPlaceholder` | `DesignSystem/Components/MediaPlaceholder.swift` | Frozen image loading/failed placeholder tile |
| `DSToastView` | `DesignSystem/Components/ToastView.swift` | Frozen floating toast visual |
| `DSShadow`, `DSOverlay` | `DesignSystem/Tokens/Elevation.swift` | Floating/modal shadow specs + scrim token |
| `StatusBadge`, `LiveBadge`, `CountBadge` | `DesignSystem/Components/Badges.swift` | Frozen badges; `LiveBadge(text:color:)` is the unified leading-dot capsule used for project/session live statuses (success/accent/warning, center-aligned); numeric overlays use `CountBadge` (single digit circular, 2 digits / `99+` capsule, `piOnWarning` on `piWarning` contrast pair, anchored to icon frame not 44pt hit frame) |
| `LoadingStateView`, `ErrorStateView`, `EmptyStateView` | `DesignSystem/Components/StateViews.swift` | Frozen empty/loading/error states (`state.*` ids; icons are `DSIcon`) |
| `dsSurface(_:cornerRadius:)` | `DesignSystem/Styles/ViewStyles.swift` | Frozen background + continuous clip modifier |
| `dsField(...)` | `DesignSystem/Styles/ViewStyles.swift` | Frozen input field surface (no border; supports `background:` for inset fields) |
| `DSFade`, `DSVerticalFade`, `dsVerticalFadeMask` | `DesignSystem/Styles/ViewStyles.swift` | Frozen functional edge fades: `DSFade.chromeHeight=40` (+ `chromeOverlap=24`; SessionView uses the 16pt `chromeHeight - chromeOverlap` transition below the opaque header and above the opaque bottom panel via `DSVerticalFade(.topOpaque/.bottomOpaque)`) and `DSFade.railMaskLength=24` clipped rail top/bottom fade mask; gradient endpoints are `piBackground` ↔ `piBackgroundTransparent` only; no layout height and never intercept touches |
| `DSTextActionButtonStyle` | `DesignSystem/Styles/ButtonStyles.swift` | Frozen borderless neutral text action style (bottom bar) |
| `DSFilledButtonStyle` | `DesignSystem/Styles/ButtonStyles.swift` | Frozen filled semantic button: explicit `tint` + `onTint` (mandatory contrast pair), sizes inline/compact/regular, optional full width |
| `DSSecondaryButtonStyle` | `DesignSystem/Styles/ButtonStyles.swift` | Frozen neutral elevated button for sheets/forms, optional foreground tint |
| `DSQuietButtonStyle` | `DesignSystem/Styles/ButtonStyles.swift` | Frozen borderless inline text/icon action for dense card rows |
| Markdown (`MarkdownTextView`, `CodeBlockView`) | `MarkdownText.swift` | Specialized frozen renderer; style in `docs/MARKDOWN_STYLE.md` |
| Feature views (`ComposerView`, `SessionBottomBar`, `CardsView`, `MessageRowView`, `TranscriptView`, etc.) | `Apps/Shared/*.swift` | Compose DS tokens/components; **no new generic visual primitives here** |

Existing feature views still contain some legacy numeric/ad-hoc spacing from before this contract; when touching a file, migrate its generic UI to DS tokens/components. New UI must only compose the frozen items above.

## Do / Don't

**Do**
- Use `Color.pi*`, `piFont`, `DSSpacing`, `DSRadius`, `DSHitTarget`, `DSCard`, `DSChatRoleHeader`, `DSActionButton`, `dsSurface`, `dsField`.
- Keep bottom area minimal (compact status/actions row + pill composer); merge controls instead of adding rows.
- Verify light and dark screenshots after UI changes (`scripts/ui_snapshot.sh`).
- Update `DESIGN.md` + DS component + tests in the same change when a new pattern is truly needed.

**Don't**
- Don't add raw hex colors, `UIColor` system surfaces, new font sizes, new corner radii, or new button/card/bubble/state views. Icons must use `DSIconView`/`DSLabel` (never raw `Image(systemName:)` or `Label(systemImage:)`); new sheets use `DSSheetScaffold`; banners use `DSBanner`; list rows use `DSListRow`/`DSFormRow`/`DSSectionHeader`; inputs use `DSInputField` or `dsField`; shadows/scrims use `DSShadow`/`DSOverlay`.
- Don't add borders/strokes/shadows/gradients (allowed exceptions above).
- Don't use pure black dark backgrounds; don't exceed one compact bottom action row.
- Don't add controls that do nothing or are purely decorative (fake controls).
- Don't hardcode zh/en UI text; add Localization keys.

## Visual verification loop

No dedicated screenshot MCP server is configured. The equivalent agent loop is:
1. `scripts/ui_snapshot.sh` — starts the deterministic fixture, builds/installs `PiApp` on the booted iPhone Simulator, captures light / dark / dark-busy screenshots into `/tmp/pi-ui-shots/<stamp>/`, and pixel-asserts the rendered page background (`scripts/gates/check_ui_pixels.py`: expected palette hex present, stale `#1C1C1E` rejected).
2. Open the PNGs with the agent `read` tool to inspect layout/colors; iterate.
3. Run `scripts/native_gate.sh` (includes G3 simulator XCUITest + G0–G7) and `scripts/native_device_gate.sh` (G5a real iPhone) before commit.

## Skill guidance installed (2026-12-25)

- `~/.agents/skills/swiftui-pro/` (twostraws/SwiftUI-Agent-Skill): SwiftUI review checklist (deprecated API, accessibility, performance, navigation, design, resizability). Targets iOS 27 / Swift 6.4 — apply suggestions only within our iOS 17/macOS 14/Swift 5 target.
- `~/.agents/skills/` selective apple-skills (Prisma-Labs-Dev/apple-skills): `ios-dev`, `swiftui`, `hig`, `xcuitest`, `backgroundtasks`, `photosui`, `usernotifications`, `widgetkit`, `corehaptics`, `swift-testing`, `swift-concurrency`, `guide-macos-spm-packaging`, `guide-swiftui-performance-audit`. Targets iOS 26+/Swift 6; use as API reference, not as an override of this project's web-parity design or deployment target.
