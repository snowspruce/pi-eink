# pi-eink project rules

Global `~/.pi/agent/AGENTS.md` still applies. This file adds native-client UI rules.

## Native client (iOS / macOS) UI work — read before editing `client/Apps/Shared`

- **Read `DESIGN.md` first.** It is the design contract: semantic colors, typography, spacing/radii, surfaces/borders, motion, Do/Don't, and the component index.
- **Use the frozen DesignSystem only**: `client/Apps/Shared/DesignSystem/`
  - `Tokens/`: `Color+DS.swift`, `Typography.swift`, `Spacing.swift`, `Motion.swift`
  - `Styles/`: `ViewStyles.swift` (`dsSurface`, `dsField`), `ButtonStyles.swift` (`DSTextActionButtonStyle`)
  - `Components/`: `Card.swift` (`DSCard`), `ChatRoleHeader.swift` (`DSChatRoleHeader`), `Buttons.swift` (`DSActionButton`), `Badges.swift`, `StateViews.swift`
- **禁止新建样式**: do not add raw hex colors, `UIColor`/system surface colors, new font sizes, new corner radii, new borders/strokes/shadows, or new generic button/card/bubble/empty/loading/error components in feature files. Compose existing DS tokens/components only. Never use system `.buttonStyle(.bordered/.borderedProminent)` or rely on inherited `.foregroundStyle` for filled button labels; pass explicit `onTint` (`piOnAccent`/`piOnSuccess`/`piOnWarning`/`piOnDanger`).
- If a genuinely new token or component is required: update `DESIGN.md`, add it to `DesignSystem/` (single implementation), migrate the call site, and run the gates. Feature-specific layout in feature files is allowed only when it composes DS tokens/components.
- Style rules currently enforced by convention + G8 (`scripts/gates/g8_design_system.py`, if present): no decorative strokes except Markdown tables/blockquote/rules/required hairlines; dark background must be `Color.piBackground` (`#1C1C1E`, never pure black); bottom area stays lightweight (compact actions/status + unified pill composer; Stop and Send share one button).
- Keep 44pt touch targets, Dynamic Type (`piFont`/`PiFontMetrics`), Reduce Motion, and zh/en localization (`Localization.swift`).
- Verify UI changes with:
  - `scripts/ui_snapshot.sh` → inspect `/tmp/pi-ui-shots/<stamp>/{light,dark,dark_busy,markdown_light,markdown_dark}.png` with the `read` tool;
  - `scripts/native_gate.sh` and `scripts/native_device_gate.sh`; update tests when identifiers/behavior change.
- Markdown rendering style is documented in `docs/MARKDOWN_STYLE.md`; do not fork a second renderer.
- Installed SwiftUI/Apple reference skills (`~/.agents/skills/swiftui-pro`, `ios-dev`, `swiftui`, `hig`, `xcuitest`, …) target iOS 26/27 + Swift 6; this app targets iOS 17+/macOS 14+/Swift 5 mode — check deployment targets and use `#available` before adopting newer APIs; do not overwrite the project's web-parity palette/design with skill defaults.
