# pi work — Logo & Identity Audit (measured)

Generated from real measurements on the shipped assets: `brand/audit.json` is written by
`brand/tools/audit_brand.py` (exit 0, no failed checks). Re-run:

```sh
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy \
  python brand/tools/audit_brand.py > brand/audit.json
```

## Measured facts

| Check | Result |
|---|---|
| Isometric edges | slab 3u / 1u / 4u / 1u · bowl 2u / 1u / 2u · crease 2u · inner fold 1u S2→Q |
| Angles | 30° / 90° / 150° only (inner fold at 150° / −30°) |
| Work triangle | lower counter = equilateral triangle side 2u (3 × 2.000u) |
| Inner fold | S2→Q = 1.000u, Q = midpoint of S1–RB (1u from each end); forms 1u equilateral sub-loop S1–Q–S2 |
| Stroke & folds | stroke **0.13u** · rounded fold radius **0.11u** · crease endpoint trimmed **0.07u** at RB (no protruding line head) |
| Symbol master | 256×256; ink **135.85 × 204.00 px** (0.666 : 1); module **u = 49.80 px**; actual ink height 4.097u; margins L/R 60.1 px (master), T/B 26 px → **0.52u ≥ 0.5u** clear space |
| SVG hygiene | 16 masters: 0 `<text>`, 0 raster, 0 filter, 0 live strokes; 1 paint colour per master (icon tiles 2); `<title>` + viewBox present |
| Pixel test (1×) | full symbol clean **from 56 px** (28 px CSS @2×); small cut (no inner fold, 0.30u) clean **from 24 px** (12 px CSS @2×); app icon clean from **60 px** (30 px CSS @2×); all single island |
| Lockup | symbol ink 204 px · wordmark cap **84.65 px = 1.70u** · **symbol : cap = 2.41 : 1** · gap **0.91u = 45.32 px** · canvas padding 26 px = 0.52u · viewBox 628.17 × 256 |
| Lockup minimum | horizontal **48.4 px** high (≈119 px wide; cap = 16 px) · bilingual **57.0 px** high (≈140 px wide; 派活 ink = 12 px) |
| Contrast | Ink/Paper **17.01 : 1** (AAA) · Ink/#F2F2F7 15.25 : 1 · Paper/#2C2C2E 13.94 : 1 · Accent/Paper 5.57 : 1 (AA) · Accent/Ink 3.06 : 1 (UI only, not logo) |
| AppIcon sets | **blue tile `#0066CC` + white mark** (5.57:1 AA): iOS single 1024 universal (`AppIcon-1024.png`) + macOS 10 slots (`icon_16x16` … `icon_512x512@2x`) installed |
| svg_audit (heuristic) | symbol 100 · small 100 · icon 98 · mac 91 · wordmark 91 · wordmark-zh 90 · lockup 90 |

## Findings and actions

### Fixed in this audit pass
0. **App icon background → Blue** (user request): primary AppIcon changed from ink tile to **Blue `#0066CC` + white mark**
   (white-on-blue 5.57:1 AA); iOS 1024 and macOS 10 slots regenerated; ink / paper tile masters kept as alternate brand assets
   (`pi-work-icon-ink.svg`, `-paper.svg`).
1. **Line-head fix (user request)**: the crease S1→RB previously ended at RB with a round cap that poked past the
   rounded bowl corner. The endpoint is trimmed 0.07u along −R (`RB_END = RB − 0.07R`) so the cap sits flush inside
   the corner; verified at 800 px zoom — no protruding head at any of the 6 junctions.
1. **Chosen folded-paper design applied**: stroke 0.24u → **0.13u**, sharp corners → **r = 0.11u rounded folds**,
   added **1u inner fold S2→Q** (Q = midpoint of crease S1–RB) → 1u equilateral sub-loop + lower fold face, matching
   the reference fold structure. All masters, AppIcon sets, preview and 16-page VI regenerated.
2. **Geometry recalculated from actual ink bbox**: rounded corners shorten the raw ink height to 4.097u; the master
   is centered from measured bounds: ink 135.85 × 204, module u = 49.80 px @256, margins 60.1 / 26 px (padding 26 px = 0.52u).
3. **Lockup math corrected**: real module u from master (not `mark_h/4`); cap = 1.70u = 84.65 px, gap = 0.91u = 45.32 px,
   canvas padding 26 px = 0.52u ≥ 0.5u, viewBox 628.17 × 256, symbol:cap = 2.41:1.
4. **Small cut reworked**: omits the 1u inner fold and uses 0.30u stroke so the 1u sub-loop does not clog; 1× clean from 24 px.
5. **Minimum sizes re-derived for the thin line**: full symbol 1× clean from 56 px (28 px CSS @2×); small cut 1× clean
   from 24 px (16 px CSS @2×); lockup minimum from cap ≥ 16 px = 48.4 px high (119 px wide); bilingual from 派活 ink
   ≥ 12 px = 57.0 px high (140 px wide).

### Accepted after verification
- **Wordmark svg_audit warnings**: Geist SemiBold / Noto Sans SC 600 outlines contain intentional glyph corners;
  inspected at 3000 px, no smoothing needed.
- **macOS icon white-knockout warning**: deliberate white mark on the Ink rounded tile.
- **symbol : cap = 2.41 : 1**: taller than the common 1.3–2× range because the isometric P is tall; cap 1.70u
  verified optically centered.

### Open / boundaries
- **Trademark clearance**: geometric P takes direction from the user-provided reference screenshot (isometric P);
  the thin rounded paper ribbon + 1u inner fold + 2u/1u equilateral loops are the own details, but no formal
  trademark search or reverse-image check was performed. Do this before App Store submission.
- **CMYK / Pantone**: only RGB/HEX + measured contrasts are defined; proof with the printer's ICC profile before print.
- **AppIcon variants**: ink tile is wired into AppIcon; paper and blue tile masters exist only as brand assets.
- **Small-size trade-off**: the thin 0.13u line is deliberately light; below 28 px CSS (2×) switch to the small cut
  (which removes the inner fold and adds weight to 0.30u).
