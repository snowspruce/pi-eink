#!/usr/bin/env python3
"""G8: design-system guard for the native SwiftUI client.

Enforces the DESIGN.md / DesignSystem contract that keeps coding agents on a single
frozen component set:
  - DESIGN.md + AGENTS.md + DesignSystem token/style/component files exist;
  - color/font/spacing/motion token definitions live only under DesignSystem/Tokens;
  - raw 6-digit hex literals live only in DesignSystem/Tokens/Color+DS.swift;
  - frozen components (DSCard/DSChatRoleHeader/DSActionButton/dsSurface/dsField) are used;
  - no ad-hoc border strokes outside Markdown tables/blockquote and the transient
    macOS drop-target highlight.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SHARED = ROOT / "client/Apps/Shared"
DS = SHARED / "DesignSystem"

REQUIRED = [
    ROOT / "DESIGN.md",
    ROOT / "AGENTS.md",
    DS / "Tokens/Color+DS.swift",
    DS / "Tokens/Typography.swift",
    DS / "Tokens/Spacing.swift",
    DS / "Tokens/Motion.swift",
    DS / "Styles/ViewStyles.swift",
    DS / "Styles/ButtonStyles.swift",
    DS / "Components/Card.swift",
    DS / "Components/ChatRoleHeader.swift",
    DS / "Components/Buttons.swift",
    DS / "Components/Badges.swift",
    DS / "Components/StateViews.swift",
]

FAILURES = []
CHECKS = []


def check(name, ok, detail=""):
    CHECKS.append(name)
    if ok:
        print("  ok   %s" % name)
    else:
        print("  FAIL %s %s" % (name, detail))
        FAILURES.append(name)


def swift_files():
    return sorted(SHARED.rglob("*.swift"))


def rel(path):
    return path.relative_to(SHARED).as_posix()


def main():
    print("== G8 design system guard ==")
    for path in REQUIRED:
        check("exists %s" % path.relative_to(ROOT), path.exists())
    if FAILURES:
        return 1

    design = (ROOT / "DESIGN.md").read_text(encoding="utf-8")
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    check("AGENTS.md points to DESIGN.md", "DESIGN.md" in agents)
    check("AGENTS.md points to DesignSystem", "DesignSystem" in agents)
    check("AGENTS.md forbids new styles", "禁止新建样式" in agents or "do not add" in agents.lower())
    for heading in ("Tokens", "Components", "Do / Don't", "visual verification loop"):
        check("DESIGN.md has %s" % heading, heading.lower() in design.lower())

    files = swift_files()
    token_rules = [
        (r"struct PiColorPair\b|enum PiPalette\b|enum PiContrast\b", "Tokens/Color+DS.swift"),
        (r"enum PiFontMetrics\b|func piFont\b", "Tokens/Typography.swift"),
        (r"enum PiLayout\b", "Tokens/Spacing.swift"),
        (r"func piWithAnimation\b", "Tokens/Motion.swift"),
    ]
    for pattern, expected in token_rules:
        bad = []
        for path in files:
            text = path.read_text(encoding="utf-8")
            if re.search(pattern, text) and rel(path) != "DesignSystem/" + expected:
                bad.append(rel(path))
        check("token definition only in DesignSystem/%s" % expected, not bad, str(bad))

    hex_re = re.compile(r"0x[0-9A-Fa-f]{6}\b")
    hex_bad = []
    for path in files:
        if rel(path) == "DesignSystem/Tokens/Color+DS.swift":
            continue
        if hex_re.search(path.read_text(encoding="utf-8")):
            hex_bad.append(rel(path))
    check("raw hex literals only in DesignSystem/Tokens/Color+DS.swift", not hex_bad, str(hex_bad))

    usage = {
        "Components/Card.swift": ("DSCard", "CardsView.swift"),
        "Components/ChatRoleHeader.swift": ("DSChatRoleHeader", "MessageRowView.swift"),
        "Components/Buttons.swift": ("DSActionButton", "SessionView.swift"),
        "Styles/ViewStyles.swift": ("dsSurface", "ComposerView.swift"),
    }
    for component_file, (symbol, consumer) in usage.items():
        component_text = (DS / component_file).read_text(encoding="utf-8")
        consumer_text = (SHARED / consumer).read_text(encoding="utf-8")
        check("%s defined" % symbol, re.search(r"\b%s\b" % re.escape(symbol), component_text) is not None)
        check("%s used by %s" % (symbol, consumer), symbol in consumer_text)

    field_user = (SHARED / "PairView.swift").read_text(encoding="utf-8")
    check("dsField used by PairView.swift", "dsField" in field_user)

    system_text_bad = []
    opacity_surface_bad = []
    for path in files:
        r = rel(path)
        if r == "DesignSystem/Tokens/Color+DS.swift":
            continue
        text = path.read_text(encoding="utf-8")
        if re.search(r"\.foregroundStyle\(\.(?:primary|secondary|tertiary)\b", text) \
                or re.search(r"foregroundStyle\([^\n]*Color\.(?:primary|secondary)\b", text) \
                or re.search(r"Color\.(?:red|green|orange|accentColor)\b", text):
            system_text_bad.append(r)
        if re.search(r"Color\.pi(?:Background|Surface|Elevated|CodeBackground|InlineCodeBackground)\.opacity\(", text):
            opacity_surface_bad.append(r)
    check("no ad-hoc system neutral/status text colors in features", not system_text_bad, str(system_text_bad))
    check("no opacity-derived surfaces", not opacity_surface_bad, str(opacity_surface_bad))

    allowed_strokes = {"MacHomeView.swift"}
    stroke_bad = []
    for path in files:
        r = rel(path)
        if r.startswith("DesignSystem/"):
            continue
        if r in allowed_strokes:
            continue
        if re.search(r"\.stroke\(", path.read_text(encoding="utf-8")):
            stroke_bad.append(r)
    check("no ad-hoc border strokes outside macOS drop highlight", not stroke_bad, str(stroke_bad))

    button_styles = (DS / "Styles/ButtonStyles.swift").read_text(encoding="utf-8")
    for style in ("DSFilledButtonStyle", "DSSecondaryButtonStyle", "DSQuietButtonStyle"):
        check("%s defined" % style, re.search(r"struct\s+%s\b" % style, button_styles) is not None)
    bottom_examples = [
        ("CardsView.swift", "DSFilledButtonStyle"),
        ("QueueSheet.swift", "DSFilledButtonStyle"),
        ("PairView.swift", "DSFilledButtonStyle"),
        ("CardsView.swift", "DSQuietButtonStyle"),
        ("SessionView.swift", "DSActionButton"),
    ]
    for consumer, symbol in bottom_examples:
        check("%s used by %s" % (symbol, consumer),
              symbol in (SHARED / consumer).read_text(encoding="utf-8"))
    system_buttons = []
    for path in files:
        r = rel(path)
        if r.startswith("DesignSystem/"):
            continue
        text = path.read_text(encoding="utf-8")
        if re.search(r"\.buttonStyle\(\.(?:bordered|borderedProminent)\b", text):
            system_buttons.append(r)
    check("no system bordered/borderedProminent buttons in feature views", not system_buttons, str(system_buttons))
    pi_app = (SHARED / "PiApp.swift").read_text(encoding="utf-8")
    check("RootView does not override button foreground globally",
          ".tint(Color.piAccent)\n        .foregroundStyle(Color.piTextPrimary)" not in pi_app)

    if FAILURES:
        print("G8 FAILED: %d checks failed" % len(FAILURES))
        return 1
    print("G8 OK: design system guard passed (%d checks)" % len(CHECKS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
