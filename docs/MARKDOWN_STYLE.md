# Native Markdown rendering style notes

Scope: iOS/macOS client `client/Apps/Shared/MarkdownText.swift` (chat transcript markdown).
Goal: native SwiftUI look and feel consistent with the mobile Web renderer, without adding a
third-party dependency to the app target.

## Open-source references reviewed (2026-12-25)

| Project | What it offers | Takeaways |
|---|---|---|
| [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui) (maintenance mode, successor [Textual](https://github.com/gonzalezreal/textual)) | SwiftUI Markdown with theme system (`Theme`, `markdownTextStyle`, `markdownBlockStyle`), built-in `basic`/`gitHub` themes | Inline code `.em(0.85)` + background wash; paragraph `.relativeLineSpacing(.em(0.25))`; list item margins; blockquote leading bar + optional background; theme via environment |
| [gonzalezreal/textual](https://github.com/gonzalezreal/textual) | SwiftUI-native text engine (`InlineText` / `StructuredText`), native text selection, font-relative measurements, syntax highlighting, tables | Font-relative spacing (`.fontScaled()`), heading scale ladder `[2, 1.5, 1.25, 1, 0.875, 0.85]`, built-in default/GitHub styles, text selection is a first-class requirement |
| [LiYanan2004/MarkdownView](https://github.com/LiYanan2004/MarkdownView) | CommonMark via `swift-markdown`, SwiftUI native views, streaming reader, configurable table/quote/code styles | Native SwiftUI views per block; horizontal table/code handling; configurable list indent (18pt); continuous text selection (`MarkdownText`/RichText) |
| [meganz/iOS MEGAMarkdown](https://github.com/meganz/iOS/blob/7f6ff315d7d36dc4a32e195ba5fd15e260701814/Modules/UI/MEGAMarkdown/DECISIONS.md) | Notes on parser performance | Foundation `AttributedString(markdown:)` is fine for chat-sized fragments but slow on huge documents (10MB: 8.4s vs cmark-gfm 136ms); use a real CommonMark parser if full-document GFM/large inputs become a requirement |

## Implemented style (native, no dependency)

- **Palette** (matches `viewer/server.py` `PHONE_CSS` / `PHONE_DARK_CSS`):
  light body `#fff`, surface `#f7f7fa`, elevated/code `#f2f2f7`, inline code `#ececf0`,
  separator `#d1d1d6`, secondary `#6c6c70`, accent `#0066cc`;
  dark body **`#1c1c1e` (deep charcoal, never pure black)**, surface `#2c2c2e`,
  elevated/code `#242426`, inline code `#2c2c2e`, separator `#38383a`, secondary `#98989d`,
  primary `#ececf0`, accent `#4da3ff`.
- **Typography**: body 17pt with line-spacing = 0.25× body; block gap 0.67× body; heading
  ladder 26/22/19 (bold) with tighter line spacing; all measurements derive from the effective
  Dynamic Type body size.
- **Inline**: bold/italic/strikethrough/links from `AttributedString`; inline code monospaced
  0.9× body with `piInlineCodeBackground`; bare `http(s)` URLs auto-linked; links use accent
  color and open the system browser.
- **Lists**: hanging indent (bullet 0.55× body column, ordered 1.45× body trailing number),
  secondary markers, scaled item spacing.
- **Tables**: horizontal `ScrollView` + `Grid`, rounded outer border, header `piElevated`,
  body `piSurface` 55%, cell padding 0.67/0.53× body, horizontal cell max width 12× body.
- **Blockquotes**: 3pt rounded leading bar, secondary text, scaled line spacing and padding.
- **Code blocks**: header language label + 44pt icon-only copy button; monospaced 13pt,
  line spacing 0.22× code size, horizontal scroll, `piCodeBackground`, 10pt corner radius.
- **Thematic breaks**: 1pt separator with vertical padding.
- **Parser**: line-based block parser mirroring Web `md()` (fence, inline-fence normalisation,
  table, heading, rule, quote, lists, paragraphs), CRLF/ANSI normalisation, ragged table
  fallback to code block, malformed inline markdown partially parsed (`returnPartiallyParsedIfPossible`).

## Why not adopt MarkdownUI/Textual now

The client transcript needs only the chat markdown subset, already runs through SwiftUI `Text`
selection and our syntax highlighter, and adding a package changes binary size and rendering
pipeline. Revisit `Textual`/`MarkdownView` if we need full GFM (task lists, nested lists,
images in markdown, math/LaTeX, block directives) or long-document/streaming performance.

## Verification

- `PiContrast.backgroundHex` + DEBUG `a11y.bg.*` probes: light `FFFFFF`, dark `1C1C1E`,
  surface light `F2F2F7`, surface dark `2C2C2E`; G3 `testNativeE2EAdaptiveA11y` asserts them.
- G3 `testNativeE2ECardsMediaParity` asserts heading/bullet/table/quote render without raw
  `##`/`|` syntax.
- Simulator dark/light screenshots manually checked (`/tmp/theme_dark.png`, `/tmp/theme_light.png`):
  charcoal background, lighter code/input surfaces, readable status bar and action icons.
- Full gates: `scripts/native_gate.sh` log `20261225-123438` ALL GATES GREEN; G5a log
  `20261225-123900` `G5a OK`.

## Native table layout (2026-12-25)

- 表格使用 `MarkdownTableLayout`（SwiftUI `Layout`）按父容器实际可用宽度排布：≤4 列自动适配宽度，列宽按内容权重分配并保证最小可读宽度；≥5 列才进入横向 ScrollView，列宽按内容自然宽度收敛（最小/最大 clamp），避免整张表被固定 min/max 宽度撑出屏幕。
- 单元格顶部对齐（`.topLeading`），换行文本不会把短单元格挤到中间；表头浅色底仅覆盖单元格区域，无竖线、无外框、无单元格描边，仅保留行间水平分隔线（末行无底线）。
- 行高由该行最高单元格决定，分隔线与背景铺满整行高度；内联 code 与其他 Markdown 块共享字号/颜色 token。
