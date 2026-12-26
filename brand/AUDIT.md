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
| Isometric edges | slab 3u / 1u / 4u / 1u · bowl 2u / 1u / 2u · crease 2u |
| Angles | 30° / 90° / 150° only (no near-miss angles) |
| Lower counter | equilateral triangle, 3 sides = 2.000u |
| Interior detail | none — the equilateral triangle counter stays empty; symbol is one continuous island |
| Symbol master | 256×256; ink **136.55 × 204 px** (0.669 : 1); module **u = 48.11 px**; margins L/R 59.7 px, T/B 26 px → **0.54u ≥ 0.5u** clear space |
| SVG hygiene | 16 masters: 0 `<text>`, 0 raster, 0 filter, 0 live strokes; 1 paint colour per master (icon tiles 2); `<title>` + viewBox present |
| Pixel test (1×) | full symbol clean **from 32 px** (1 island); small cut clean **from 24 px** (1 island); app icon 1 island at 32/40/48/60/120 px |
| 24 px full symbol | stroke 1.36 px — usable on 2× screens, at the limit; below 24 px use small cut (0.30u) |
| Lockup | symbol ink 204 px · wordmark cap **81.79 px = 1.70u** · **symbol : cap = 2.49 : 1** · gap **0.91u = 43.78 px** · canvas padding 26 px = 0.54u · viewBox 617.44 × 256 |
| Lockup minimum | horizontal **50.1 px** high (≈121 px wide; cap = 16 px) · bilingual **59.0 px** high (≈142 px wide; 派活 ink = 12 px) |
| Contrast | Ink/Paper **17.01 : 1** (AAA) · Ink/#F2F2F7 15.25 : 1 · Paper/#2C2C2E 13.94 : 1 · Accent/Paper 5.57 : 1 (AA) · Accent/Ink 3.06 : 1 (UI only, not logo) |
| AppIcon sets | iOS single 1024 universal (`AppIcon-1024.png`) + macOS 10 slots (`icon_16x16` … `icon_512x512@2x`) installed and compiled with `actool` |
| svg_audit (heuristic) | symbol 100 · small 100 · icon 98 · mac 91 · wordmark 91 · wordmark-zh 90 · lockup 89 |

## Findings and actions

### Fixed in this audit pass
0. **Centre dot removed** (user request): the centroid node was removed from the symbol; symbol, lockups, AppIcon sets, preview, README and the 16-page VI were regenerated. The equilateral work triangle (2u sides) remains; pixel tests re-run (single island: full clean from 32 px at 1×, small cut from 24 px, app icon from 32 px).
1. **Lockup canvas padding**: was 16 px (0.33u), below the 0.5u clear-space rule → raised to 26 px (0.54u); all lockups and previews regenerated.
2. **Lockup module arithmetic**: geometry used `u = mark_h / 4` (51 px) instead of the real module `u = ink_h / 4.24` (48.11 px) → corrected; cap = 1.70u (81.79 px), gap = 0.91u (43.78 px).
3. **Small cut stroke**: 0.26u fragmented at 1× 24 px in the connected-component test → raised to 0.30u (clean from 24 px).
4. **Lockup minimum size**: README claimed 24 px high for every form (wordmark cap would be only 7.7 px) → derived from cap ≥ 16 px: horizontal 50.1 px high, bilingual 59.0 px high (派活 ink ≥ 12 px).
5. **README clear-space / u notes**: corrected to 0.5u = 11.8% ink height and master padding 26 px = 0.54u.

### Accepted after verification
- **Wordmark svg_audit warnings** (near-miss angles, tangent jumps 161.8° / 116.4°): these are intentional glyph corners in Geist SemiBold / Noto Sans SC 600, not autotrace jitter; inspected at 3000 px, no smoothing needed.
- **macOS icon white-knockout warning**: deliberate white mark on the Ink rounded tile; not a fake hole.
- **symbol : cap = 2.49 : 1**: taller than the common 1.3–2× range because the isometric P is naturally tall (4.24u high × 2.84u wide); cap 1.70u was chosen and checked optically.

### Open / boundaries
- **Trademark clearance**: geometric P takes direction from the user-provided reference screenshot (isometric P); the strict equal-module system + equilateral work triangle are the own details, but no formal trademark search or reverse-image check was performed. Do this before App Store submission.
- **CMYK / Pantone**: only RGB/HEX + measured contrasts are defined; proof with the printer's ICC profile before print. Single-colour print uses Ink as K.
- **AppIcon variants**: ink tile is wired into AppIcon; paper and blue tile masters exist only as brand assets.
- **Bilingual lockup at small sizes**: uses cap 16 px / 派活 12 px minimum; below 59 px height use the symbol or horizontal lockup.
