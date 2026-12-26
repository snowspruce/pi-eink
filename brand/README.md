# pi work · 派活 — Brand Assets

App identity for **pi work**（中文名 **派活**）— *用 Agent 来控制和管理所有工作*.
Built from the pi-eink project's reference geometry: a thin isometric folded-paper **P** drawn with equal-length line strokes (0.13u thin lines, rounded folds, one 1u inner fold).

![pi work brand preview](preview.png)

## The mark

- **P / pi** — a thin folded-paper ribbon from the reference: slab + bowl built from equal unit strokes on an
  isometric grid, drawn as **0.13u** thin lines with **r = 0.11u** rounded fold corners.
- **Grid** — module `u`; directions vertical `v=(0,1)`, down-right `r=(√3/2, 1/2)`, down-left `l=(-√3/2, 1/2)`.
  Every centerline edge is an integer multiple of `u`: slab `3u / 1u / 4u / 1u`, bowl `2u / 1u / 2u`, crease `2u`,
  inner fold `1u`. Angles are only vertical / 30° / 150°.
- **Work loop** — the lower counter is an **equilateral triangle of side 2u** (three equal sides = the closed
  loop of work: 派 → 做 → 收). Inside it, the **1u inner fold S2→Q** (`Q` = midpoint of crease `S1–RB`) cuts a
  **1u equilateral sub-loop** and the lower fold face — the extra stroke that makes the whole mark read as one
  continuous folded strip of paper.
- **Line-head fix** — the crease `S1→RB` is trimmed 0.07u at its RB end (`RB_END`) so its round cap sits flush
  inside the rounded corner instead of poking out as an extra line head.
- **No dot** — the equilateral counter stays empty; the agent is expressed by the loop itself.
- **Small cut** — `pi-work-symbol-small.svg` omits the 1u inner fold and raises the stroke to 0.30u so the
  1u sub-loop does not clog at 16–24 px.

## Tokens

| Token | Value | Use |
|---|---|---|
| Ink | `#1C1C1E` | symbol, wordmark, dark app surfaces (same as app `PiPalette` dark background / primary text) |
| Paper | `#FFFFFF` | background, reversed mark |
| Blue | `#0066CC` | App icon tile background (white mark, 5.57:1 AA) + UI accent (`PiPalette.accent` light); mark on paper stays Ink/Paper |

## Clear space & minimum sizes

- **Clear space** = `0.5u` on all sides (≈ 12.2 % of ink height; the 256 master already includes 26 px padding = 0.52u).
- **Symbol**: min **28 px** high on ≥ 2× screens / **56 px** at 1× (0.13u thin line; 1× pixel-clean from 56 px — see `AUDIT.md`).
- **Small cut** (no inner fold, 0.30u stroke): min **16 px** high on ≥ 2× screens / **24 px** at 1×.
- **Wordmark**: min cap height **16 px**.
- **Lockup**: min **48.4 px** high (≈119 px wide) so the wordmark cap stays ≥ 16 px; **bilingual lockup** min **57.0 px**
  high (≈140 px wide, so 派活 ink height stays ≥ 12 px). Below that, use the symbol alone.
- **App icon**: 1024 px master; **blue tile `#0066CC` + white mark** (white-on-blue 5.57:1 AA); content height 70 % of
  the tile (716.8 px); 1× clean from 60 px / 2× from 30 px CSS; iOS/macOS AppIcon sets installed in `client/Apps/`.

## Files

| File | Use |
|---|---|
| `pi-work-symbol.svg` / `-white.svg` | primary symbol (256 × 256, thin folded ribbon + 1u inner fold, filled path) |
| `pi-work-symbol-small.svg` / `-white.svg` | small-size cut (no inner fold, 0.30u stroke) |
| `pi-work-wordmark.svg` / `-white.svg` | Latin wordmark **pi work** (Geist SemiBold outlined, tracking −12/1000 em) |
| `pi-work-wordmark-zh.svg` / `-white.svg` | Chinese wordmark **派活** (Noto Sans SC 600 outlined, tracking +30/1000 em) |
| `pi-work-lockup.svg` / `-white.svg` | horizontal lockup: symbol + `pi work` |
| `pi-work-lockup-bilingual.svg` / `-white.svg` | lockup with `pi work` + `派活` (primary bilingual lockup) |
| `pi-work-icon.svg` | 1024 app-icon master: **blue tile + white mark (primary AppIcon)** |
| `pi-work-icon-ink.svg`, `-paper.svg` | alternate icon masters: ink tile / paper tile (brand assets only) |
| `pi-work-icon-mac.svg` | macOS rounded blue tile master (transparent corners) |
| `icons/pi-work-icon*-1024.png` | raster masters (`pi-work-icon-1024.png` = blue primary; `-ink`, `-paper`, `-mac`) |
| `preview.svg` / `preview.png` | one-page brand sheet |
| `guidelines/pi-work-vi.pdf` / `.html` | 16-page visual identity manual (1920×1080 pages; `guidelines/pages/01..16.png`, diagram assets in `guidelines/assets/`) |
| `AUDIT.md` / `audit.json` | real, measured audit (geometry, pixel tests, contrast, findings/actions) |
| `fonts/` | Geist SemiBold + Noto Sans SC 600 subset (both OFL; used to rebuild wordmarks) |
| `tools/build_brand.py` | regenerates every SVG/PNG and both AppIcon sets |
| `tools/audit_brand.py` | runs the measured audit → `audit.json` |
| `tools/build_vi.py` · `render_vi.sh` | rebuild the VI HTML/diagrams → page PNGs + PDF |

App icons are installed in `client/Apps/iOS/Assets.xcassets/AppIcon.appiconset` and
`client/Apps/macOS/Assets.xcassets/AppIcon.appiconset`.

## Usage

- **Do**: use the horizontal or bilingual lockup as the main identity; symbol alone for app icon, favicon,
  avatar, and small placements; on dark use the `-white` files; keep clear space ≥ 0.5u.
- **Don't**: stretch/rotate/skew; change the 0.13u stroke, r=0.11u folds or module proportions; fill or alter
  the 2u triangle / 1u inner fold; add dots, outlines, shadows, gradients or slogan text; use the full symbol
  below 28 px (use the small cut).
- Reference screenshot borrow: the isometric P folded-paper structure + the 1u inner fold; own detail: the thin
  0.13u rounded paper ribbon + the 2u work triangle / 1u sub-loop. No dot is added back.

## Rebuild

```sh
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_brand.py
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy \
  python brand/tools/audit_brand.py > brand/audit.json
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_vi.py
bash brand/tools/render_vi.sh        # pages PNG + pi-work-vi.pdf (1920×1080, 16 pages)
```

Needs `rsvg-convert` (librsvg) for PNG exports and Chromium/Chrome for `render_vi.sh`. The build script also rewrites both Xcode `AppIcon.appiconset` catalogs (`Contents.json` + PNGs). App display name is set in `client/project.yml` (`CFBundleDisplayName: pi work`, zh-Hans `派活`). See `AUDIT.md` for the measured audit and the real fixes applied to the logo rules.
