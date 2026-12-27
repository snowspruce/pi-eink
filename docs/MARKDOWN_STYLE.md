# Native Markdown rendering style notes

Scope: iOS/macOS client `client/Apps/Shared/MarkdownText.swift` (chat transcript markdown).
Goal: native SwiftUI look and feel consistent with the mobile Web renderer, without adding a
third-party dependency to the app target. `DESIGN.md` is the source of truth for tokens; this
file documents how the specialized Markdown renderer applies them.

## Open-source references reviewed (2026-12-25)

| Project | What it offers | Takeaways |
|---|---|---|
| [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui) (maintenance mode, successor [Textual](https://github.com/gonzalezreal/textual)) | SwiftUI Markdown with theme system (`Theme`, `markdownTextStyle`, `markdownBlockStyle`), built-in `basic`/`gitHub` themes | Inline code `.em(0.85)` + background wash; paragraph `.relativeLineSpacing(.em(0.25))`; list item margins; blockquote leading bar + optional background; theme via environment |
| [gonzalezreal/textual](https://github.com/gonzalezreal/textual) | SwiftUI-native text engine (`InlineText` / `StructuredText`), native text selection, font-relative measurements, syntax highlighting, tables | Font-relative spacing (`.fontScaled()`), heading scale ladder `[2, 1.5, 1.25, 1, 0.875, 0.85]`, built-in default/GitHub styles, text selection as a first-class requirement |
| [LiYanan2004/MarkdownView](https://github.com/LiYanan2004/MarkdownView) | CommonMark via `swift-markdown`, SwiftUI native views, streaming reader, configurable table/quote/code styles | Native SwiftUI views per block; horizontal table/code handling; configurable list indent (18pt); continuous text selection (`MarkdownText`/RichText) |
| [meganz/iOS MEGAMarkdown](https://github.com/meganz/iOS/blob/7f6ff315d7d36dc4a32e195ba5fd15e260701814/Modules/UI/MEGAMarkdown/DECISIONS.md) | Notes on parser performance | Foundation `AttributedString(markdown:)` is fine for chat-sized fragments but slow on huge documents (10MB: 8.4s vs cmark-gfm 136ms); use a real CommonMark parser if full-document GFM/large inputs become a requirement |

## Implemented style (native, no dependency)

Palette comes from `PiPalette` (`DesignSystem/Tokens/Color+DS.swift`), not from this document:

- page `piBackground` (`#FFFFFF` / `#161616` neutral charcoal), outer cards `piSurface`
  (`#F2F2F7` / `#242424`), inset `piElevated` (`#ECECF0` / `#1E1E1E` — code block, inline code,
  table header), `piTextPrimary`, `piTextSecondary`, `piAccent`, `piSeparator`,
  `piTableSeparator`. No pure-black dark surfaces; no blue-tinted Apple grays.

Typography/metrics (all scale through `piFont`/`PiFontMetrics`, body 17pt, app scale clamped
0.85…1.8, body ≤ 34pt, code ≤ 20pt):

- **Paragraphs**: body `17` (`piFontMetrics.fontSize(base: 17, scale:)`), line-spacing
  `0.42 × body`, block gap `0.85 × body`, list item gap `0.45 × body`, tracking `0.25`.
- **Headings**: 26 / 22 / 19 bold, tighter line spacing, tracking `0.3`.
- **Inline**: bold/italic/strikethrough/links from `AttributedString`; inline code monospaced
  `13.5pt` with `piInlineCodeBackground`; bare `http(s)` URLs auto-linked; links use accent
  color and open the system browser.
- **Lists**: hanging indent (bullet 0.55 × body column, ordered 1.45 × body trailing number),
  secondary markers, scaled item spacing.
- **Tables**: custom `MarkdownTableLayout` (`Layout`): ≤4 columns fit the available width
  (weighted columns with a minimum readable width); ≥5 columns scroll horizontally with
  natural column widths. Cells are top-leading, row height is the tallest cell, header uses
  `piElevated` only behind cell content, no vertical lines and no outer border; no rule under
  the header (its fill separates it), every data row carries a 0.75pt bottom rule in
  `piTableSeparator` including the last row (all rules are bottom rules). Table font is 15pt.
- **Blockquotes**: `piSeparator` leading bar (no fills), secondary text, scaled line spacing
  and padding.
- **Code blocks**: language label (11pt monospaced) + 44pt copy button; code monospaced 14pt,
  line spacing `0.3 × code size`, horizontal scroll, `piCodeBackground` / `piElevated`,
  `DSRadius.code` (10pt) corner radius; syntax color palette contrast ≥ 7:1 in both schemes
  (asserted by G3 `code.contrast.*`).
- **Thematic breaks**: 1pt `piSeparator` with vertical padding.
- **Parser**: line-based block parser mirroring Web `md()` (fence, inline-fence normalisation,
  table, heading, rule, quote, lists, paragraphs), CRLF/ANSI normalisation, ragged table
  fallback to code block, malformed inline markdown partially parsed
  (`returnPartiallyParsedIfPossible`). Block parse and inline `AttributedString`/highlight
  results are cached by `(content, scale, colorScheme)` so scrolling/scale changes do not
  re-parse unchanged blocks.

## Why not adopt MarkdownUI/Textual now

The client transcript needs only the chat markdown subset, already runs through SwiftUI `Text`
selection and our syntax highlighter, and adding a package changes binary size and rendering
pipeline. Revisit `Textual`/`MarkdownView` if we need full GFM (task lists, nested lists,
images in markdown, math/LaTeX, block directives) or long-document/streaming performance.

## Verification

- `PiContrast.backgroundHex` + DEBUG `a11y.bg.*` probes: light `FFFFFF`, dark `161616`,
  surface light `F2F2F7`, surface dark `242424`, elevated `ECECF0` / `1E1E1E`; G3
  `testNativeE2EAdaptiveA11y` asserts them.
- G3 `testNativeE2ECardsMediaParity` asserts heading/bullet/table/quote render without raw
  `##`/`|` syntax; `testNativeE2EMarkdownCacheProbe` asserts block/inline/highlight cache
  behavior across scale changes (block cache hit, inline reparse, highlight cache hit).
- `scripts/ui_snapshot.sh` captures light/dark/markdown PNGs under `/tmp/pi-ui-shots/<stamp>/`
  and `scripts/gates/check_ui_pixels.py` asserts the rendered page background matches the
  palette (`PIXEL OK`); latest verified run: `/tmp/pi-ui-shots/20261226-230509`.
- Full gates: `scripts/native_gate.sh` → **ALL GATES GREEN**, latest log
  `/tmp/pi-native-gate-logs/20261226-234249` (G8 89 checks, G3 18 tests, G1 325/325,
  G2 116, G4 10/10, G6 29/29, G7 OK); physical device G5a log
  `/tmp/pi-native-device-logs/20261226-212636` (`G5a OK`, 16 tests / 7 skipped).
