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
import json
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
    DS / "Components/Icon.swift",
    DS / "Components/SheetScaffold.swift",
    DS / "Components/Rows.swift",
    DS / "Components/Banner.swift",
    DS / "Components/MediaPlaceholder.swift",
    DS / "Components/ToastView.swift",
    DS / "Components/InputField.swift",
    DS / "Tokens/Elevation.swift",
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


TOKEN_TO_PALETTE = {
    "piBackground": "background",
    "piSurface": "surface",
    "piElevated": "elevated",
    "piCodeBackground": "codeBackground",
    "piInlineCodeBackground": "inlineCodeBackground",
    "piSeparator": "separator",
    "piTableSeparator": "tableSeparator",
    "piTextPrimary": "primaryText",
    "piTextSecondary": "secondaryText",
    "piAccent": "accent",
    "piOnAccent": "onAccent",
    "piSuccess": "success",
    "piOnSuccess": "onSuccess",
    "piWarning": "warning",
    "piOnWarning": "onWarning",
    "piDanger": "danger",
    "piOnDanger": "onDanger",
    "piInfo": "info",
}

LEGACY_PATTERNS = {
    "padding": re.compile(r"\.padding\([0-9]|\.padding\(\.[a-z]+, [0-9]"),
    "spacing": re.compile(r"spacing:\s*[0-9]"),
    "semantic_font": re.compile(
        r"\.font\(\.(?:headline|subheadline|title|body|caption|footnote|callout|largeTitle|title2|title3)"),
}


def parse_palette(text):
    """name -> (light_hex, dark_hex) from Color+DS.swift PiPalette."""
    out = {}
    for name, light, dark in re.findall(
            r"static let (\w+) = PiColorPair\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)", text):
        out[name] = (int(light, 16), int(dark, 16))
    return out


def parse_design_tokens(design_text):
    """palette_name -> (light_hex, dark_hex) parsed from the DESIGN.md token table."""
    out = {}
    for line in design_text.splitlines():
        if not line.startswith("|") or "Color.pi" not in line:
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            continue
        names = re.findall(r"pi[A-Z]\w*", cells[0])
        lights = [int(h, 16) for h in re.findall(r"#([0-9A-Fa-f]{6})", cells[1])]
        darks = [int(h, 16) for h in re.findall(r"#([0-9A-Fa-f]{6})", cells[2])]
        if len(names) != len(lights) or len(names) != len(darks):
            continue
        for name, light, dark in zip(names, lights, darks):
            key = TOKEN_TO_PALETTE.get(name)
            if key:
                out[key] = (light, dark)
    return out


def luminance(hex_value):
    def channel(v):
        c = v / 255
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    r = (hex_value >> 16) & 0xFF
    g = (hex_value >> 8) & 0xFF
    b = hex_value & 0xFF
    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)


def contrast_ratio(a, b):
    la, lb = luminance(a), luminance(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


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

    icon_def = (DS / "Components/Icon.swift").read_text(encoding="utf-8")
    check("DSIcon catalog defined", "enum DSIcon" in icon_def and "struct DSIconView" in icon_def)
    check("DSSheetScaffold defined", "struct DSSheetScaffold" in (DS / "Components/SheetScaffold.swift").read_text(encoding="utf-8"))
    for consumer in ("SettingsView.swift", "QueueSheet.swift", "ModelPickerSheet.swift", "CardsView.swift"):
        check("DSSheetScaffold used by %s" % consumer,
              "DSSheetScaffold" in (SHARED / consumer).read_text(encoding="utf-8"))
    check("DSBanner used by SessionView.swift", "DSBanner" in (SHARED / "SessionView.swift").read_text(encoding="utf-8"))
    check("DSListRow used by ModelPickerSheet.swift", "DSListRow" in (SHARED / "ModelPickerSheet.swift").read_text(encoding="utf-8"))
    check("DSSectionHeader used by QueueSheet.swift", "DSSectionHeader" in (SHARED / "QueueSheet.swift").read_text(encoding="utf-8"))
    check("DSFormRow used by SettingsView.swift", "DSFormRow" in (SHARED / "SettingsView.swift").read_text(encoding="utf-8"))
    rows_def = (DS / "Components/Rows.swift").read_text(encoding="utf-8")
    settings_src = (SHARED / "SettingsView.swift").read_text(encoding="utf-8")
    check("DSMenuRow defined", "struct DSMenuRow" in rows_def)
    check("DSMenuRow used by SettingsView.swift", "DSMenuRow(" in settings_src)
    check("DSListRow used by SettingsView.swift", "DSListRow(" in settings_src)
    # DesignSystem components must scale through piFont(appScale), not system semantic
    # text styles, or the in-app text-size setting would skip them.
    ds_system_font_bad = []
    for path in DS.rglob("*.swift"):
        if re.search(r"\.font\(\.(?:caption2?|subheadline|headline|body|footnote|callout|title[0-9]?)\b",
                     path.read_text(encoding="utf-8")):
            ds_system_font_bad.append(rel(path))
    check("DS components use piFont (not system semantic fonts)", not ds_system_font_bad, str(ds_system_font_bad))
    check("DSMediaPlaceholder used by MessageRowView.swift", "DSMediaPlaceholder" in (SHARED / "MessageRowView.swift").read_text(encoding="utf-8"))
    check("DSToastView used by Toast.swift", "DSToastView" in (SHARED / "Toast.swift").read_text(encoding="utf-8"))
    check("DSInputField used by CardsView/QueueSheet",
          "DSInputField" in (SHARED / "CardsView.swift").read_text(encoding="utf-8")
          and "DSInputField" in (SHARED / "QueueSheet.swift").read_text(encoding="utf-8"))
    badge_def = (DS / "Components/Badges.swift").read_text(encoding="utf-8")
    check("CountBadge defined", "struct CountBadge" in badge_def)
    check("CountBadge used by SessionView.swift",
          "CountBadge(" in (SHARED / "SessionView.swift").read_text(encoding="utf-8"))
    dots_def = (DS / "Components/RunningDots.swift").read_text(encoding="utf-8")
    check("DSRunningDots defined", "struct DSRunningDots" in dots_def)
    check("DSRunningDots used by ChatRoleHeader.swift",
          "DSRunningDots(" in (DS / "Components/ChatRoleHeader.swift").read_text(encoding="utf-8"))
    styles_src = (DS / "Styles/ViewStyles.swift").read_text(encoding="utf-8")
    session_src = (SHARED / "SessionView.swift").read_text(encoding="utf-8")
    transcript_src = (SHARED / "TranscriptView.swift").read_text(encoding="utf-8")
    color_src = (DS / "Tokens/Color+DS.swift").read_text(encoding="utf-8")
    check("DSFade tokens and DSVerticalFade defined",
          "enum DSFade" in styles_src and "struct DSVerticalFade" in styles_src)
    check("DS fade mask modifier defined",
          "func dsVerticalFadeMask" in styles_src)
    check("DS chrome fades used by SessionView.swift",
          "DSVerticalFade(" in session_src
          and "orientation: .topOpaque" in session_src
          and "orientation: .bottomOpaque" in session_src)
    check("DSVerticalFade orientations defined in DesignSystem",
          "struct DSVerticalFade" in styles_src
          and "case topOpaque" in styles_src
          and "case bottomOpaque" in styles_src)
    check("DS rail fade mask used by TranscriptView.swift",
          "dsVerticalFadeMask" in transcript_src)
    gradient_bad = []
    for path in files:
        r = rel(path)
        if r.startswith("DesignSystem/"):
            continue
        if "LinearGradient" in path.read_text(encoding="utf-8"):
            gradient_bad.append(r)
    check("no ad-hoc gradients outside DesignSystem", not gradient_bad, str(sorted(set(gradient_bad))))
    check("translucent rail marker tokens defined and used",
          "static var piRailMarker:" in color_src
          and "static var piRailMarkerActive:" in color_src
          and "Color.piRailMarker" in transcript_src
          and "Color.piRailMarkerActive" in transcript_src)
    derived_names = ("piBackgroundTransparent", "piRailMarker", "piRailMarkerActive")
    check("derived color tokens defined and documented",
          all(("static var %s:" % n) in color_src for n in derived_names)
          and all(("`Color.%s`" % n) in design for n in derived_names))
    bg_transparent_bad = [
        rel(path) for path in files
        if not rel(path).startswith("DesignSystem/")
        and "piBackgroundTransparent" in path.read_text(encoding="utf-8")
    ]
    check("piBackgroundTransparent used only inside DesignSystem",
          not bg_transparent_bad, str(sorted(set(bg_transparent_bad))))
    # DesignSystem must not depend on feature-layer types (dependency points feature -> DS).
    ds_feature_bad = []
    feature_type_re = re.compile(r"\b(?:AppSettings|AgentRunningDots|TranscriptView|SessionView|SettingsView|HomeView)\b")
    for path in DS.rglob("*.swift"):
        if feature_type_re.search(path.read_text(encoding="utf-8")):
            ds_feature_bad.append(rel(path))
    check("DesignSystem has no feature-layer type dependencies", not ds_feature_bad, str(ds_feature_bad))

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
    raw_white_bad = []
    for path in files:
        r = rel(path)
        if r in ("DesignSystem/Tokens/Elevation.swift", "FullscreenImageView.swift"):
            continue
        text = path.read_text(encoding="utf-8")
        if re.search(r"\.foregroundStyle\(\.white\b|Color\.(?:white|black)\b", text):
            raw_white_bad.append(r)
    check("no raw white/black feature colors", not raw_white_bad, str(sorted(set(raw_white_bad))))

    raw_icon_bad = []
    raw_corner_bad = []
    raw_font_bad = []
    for path in files:
        r = rel(path)
        text = path.read_text(encoding="utf-8")
        if r != "DesignSystem/Components/Icon.swift":
            if re.search(r"Image\(systemName:", text):
                raw_icon_bad.append(r)
            if re.search(r"systemImage:\s*\"", text) or re.search(r"Label\([^\n]*systemImage:", text):
                raw_icon_bad.append(r)
        if re.search(r"cornerRadius:\s*[0-9]", text):
            raw_corner_bad.append(r)
        if r not in ("MarkdownText.swift", "PiApp.swift", "SessionView.swift") \
                and re.search(r"\.font\(\.system\(size:", text):
            raw_font_bad.append(r)
    check("icons only via DSIconView/DSLabel (no raw Image systemName)", not raw_icon_bad, str(sorted(set(raw_icon_bad))))
    check("no raw numeric cornerRadius (use DSRadius)", not raw_corner_bad, str(sorted(set(raw_corner_bad))))
    check("no raw fixed system font sizes in features (piFont only)", not raw_font_bad, str(sorted(set(raw_font_bad))))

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

    # --- Palette single source of truth: DESIGN.md <-> Color+DS.swift PiPalette ---
    color_swift = (DS / "Tokens/Color+DS.swift").read_text(encoding="utf-8")
    palette = parse_palette(color_swift)
    doc_tokens = parse_design_tokens(design)
    missing_doc = sorted(set(TOKEN_TO_PALETTE.values()) - set(doc_tokens))
    check("DESIGN.md documents every palette token", not missing_doc, str(missing_doc))
    mismatches = []
    for name in sorted(TOKEN_TO_PALETTE.values()):
        actual = palette.get(name)
        documented = doc_tokens.get(name)
        if actual != documented:
            mismatches.append("%s doc=%s code=%s" % (
                name,
                "/".join("%06X" % v for v in documented) if documented else "missing",
                "/".join("%06X" % v for v in actual) if actual else "missing",
            ))
    check("DESIGN.md token table matches Color+DS.swift PiPalette", not mismatches, "; ".join(mismatches))

    contrast_body = color_swift.split("enum PiContrast", 1)[1] if "enum PiContrast" in color_swift else ""
    check("PiContrast derives from PiPalette (no literal hex)",
          bool(contrast_body) and not re.search(r"0x[0-9A-Fa-f]{6}", contrast_body))
    agents_bg = "%06X" % palette.get("background", (0, 0))[1]
    check("AGENTS.md dark background hex matches PiPalette (#%s)" % agents_bg,
          agents_bg.lower() in agents.lower())

    # Documentation sync: spacing/radius tokens and Markdown style notes must not drift.
    spacing_src = (DS / "Tokens/Spacing.swift").read_text(encoding="utf-8")
    spacing_bad = []
    for enum_name in ("DSSpacing", "DSRadius"):
        m = re.search(r"enum %s \{(.*?)\n\}" % enum_name, spacing_src, re.S)
        body = m.group(1) if m else ""
        for name, value in re.findall(r"static let (\w+): CGFloat = ([0-9.]+)", body):
            if not re.search(r"\b%s\s+%s\b" % (re.escape(name), re.escape(value)), design):
                spacing_bad.append("%s.%s=%s" % (enum_name, name, value))
    check("DESIGN.md documents DSSpacing/DSRadius values", not spacing_bad, str(spacing_bad))
    check("DESIGN.md documents DSIconSize and DSButtonSize", "DSIconSize" in design and "DSButtonSize" in design)
    check("DESIGN.md code block typography matches renderer", "| Code (block / inline) | 14 / 13.5 |" in design)
    md_doc = ROOT / "docs" / "MARKDOWN_STYLE.md"
    check("docs/MARKDOWN_STYLE.md exists", md_doc.exists())
    if md_doc.exists():
        md_text = md_doc.read_text(encoding="utf-8")
        stale_hex = [h for h in ("#1c1c1e", "#2c2c2e", "#242426", "#f7f7fa") if h in md_text.lower()]
        check("docs/MARKDOWN_STYLE.md uses current palette", not stale_hex and "#161616" in md_text.lower(), str(stale_hex))
        check("docs/MARKDOWN_STYLE.md documents MarkdownTableLayout", "MarkdownTableLayout" in md_text)

    # WCAG AA (>= 4.5:1) recomputed from the real palette hex for both modes.
    for name in ("primaryText", "secondaryText", "accent", "success", "warning", "danger", "info"):
        if name not in palette:
            check("contrast %s defined" % name, False, "missing from PiPalette")
            continue
        worst = float("inf")
        worst_at = ""
        for mode, idx in (("light", 0), ("dark", 1)):
            fg = palette[name][idx]
            for surface_name in ("background", "surface", "elevated"):
                r = contrast_ratio(fg, palette[surface_name][idx])
                if r < worst:
                    worst, worst_at = r, "%s/%s" % (mode, surface_name)
        check("contrast %s >= 4.5:1 on page/surface/inset" % name, worst >= 4.5,
              "%.2f at %s" % (worst, worst_at))
    for bg_name, fg_name in (("accent", "onAccent"), ("success", "onSuccess"),
                             ("warning", "onWarning"), ("danger", "onDanger")):
        if bg_name not in palette or fg_name not in palette:
            check("button contrast %s/%s defined" % (bg_name, fg_name), False, "missing from PiPalette")
            continue
        worst = min(
            contrast_ratio(palette[fg_name][idx], palette[bg_name][idx]) for idx in (0, 1)
        )
        check("button contrast %s/%s >= 4.5:1" % (bg_name, fg_name), worst >= 4.5, "%.2f" % worst)

    # --- Legacy ratchet: raw numeric style counts may only decrease ---
    baseline_path = ROOT / "scripts/gates/design_legacy_baseline.json"
    check("legacy style baseline exists", baseline_path.exists())
    if baseline_path.exists():
        baseline = json.loads(baseline_path.read_text(encoding="utf-8")).get("files", {})
        regressions = []
        for path in files:
            r = rel(path)
            if r.startswith("DesignSystem/"):
                continue
            text = path.read_text(encoding="utf-8")
            allowed = baseline.get(r, {})
            for key, pattern in LEGACY_PATTERNS.items():
                count = len(pattern.findall(text))
                limit = int(allowed.get(key, 0))
                if count > limit:
                    regressions.append("%s:%s %d>%d" % (r, key, count, limit))
        check("legacy raw spacing/semantic-font counts do not increase", not regressions, str(regressions))

    if FAILURES:
        print("G8 FAILED: %d checks failed" % len(FAILURES))
        return 1
    print("G8 OK: design system guard passed (%d checks)" % len(CHECKS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
