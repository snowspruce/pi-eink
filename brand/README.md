# pi work · 派活 — Brand Assets

App identity for **pi work**（中文名 **派活**）— *用 Agent 来控制和管理所有工作*.
Built from the pi-eink project's reference geometry: an isometric letter **P** drawn with equal-length line strokes.

![pi work brand preview](preview.png)

## The mark

- **P / pi** — the isometric folded-ribbon P from the reference: a vertical slab (left face) plus a bowl
  built entirely from equal unit strokes on an isometric grid.
- **Grid** — module `u`; directions vertical `v=(0,1)`, down-right `r=(√3/2, 1/2)`, down-left `l=(-√3/2, 1/2)`.
  Every P edge is an integer multiple of `u`: slab `3u / 1u / 4u / 1u`, bowl `2u / 1u / 2u`, crease `2u`.
  Angles are only vertical / 30° / 150°.
- **Work loop** — the lower counter is an **equilateral triangle of side 2u** (three equal sides = the closed
  loop of work: 派 → 做 → 收 / plan → run → check).
- **No extra detail** — the triangle counter stays empty: no dot, no node. The Agent is expressed by the whole
  equilateral loop it controls, not by a marker inside it.
- **Stroke** — 0.24u, round caps and joins; the master is a filled outline (no live strokes), one continuous island.
- **Small cut** — `pi-work-symbol-small.svg` keeps the same P and raises the stroke to 0.30u for 16–24 px.

## Tokens

| Token | Value | Use |
|---|---|---|
| Ink | `#1C1C1E` | symbol, wordmark, dark app surfaces (same as app `PiPalette` dark background / primary text) |
| Paper | `#FFFFFF` | background, reversed mark |
| Accent | `#0066CC` | UI accent only (`PiPalette.accent` light) — not part of the logo; alternate blue app icon available |

## Clear space & minimum sizes

- **Clear space** = `0.5u` on all sides (≈ 11.8 % of ink height; the 256 master already includes 26 px padding = 0.54u).
- **Symbol (single outline)**: min **24 px** high on ≥ 2× screens / **32 px** at 1× (stroke 1.36 px at 24 px; 1× raster breaks below 32 px — see `AUDIT.md`).
- **Small cut**: min **16 px** high on ≥ 2× screens / **24 px** at 1× (0.30u stroke).
- **Wordmark**: min cap height **16 px**.
- **Lockup**: min **50 px** high (≈121 px wide) so the wordmark cap stays ≥ 16 px; **bilingual lockup** min **59 px** high (≈142 px wide, so 派活 ink height stays ≥ 12 px). Below that, use the symbol alone.
- **App icon**: 1024 px master; content height 70 % of the tile (716.8 px); iOS/macOS AppIcon sets installed in `client/Apps/`.

## Files

| File | Use |
|---|---|
| `pi-work-symbol.svg` / `-white.svg` | primary symbol (256 × 256, single outline, filled path) |
| `pi-work-symbol-small.svg` / `-white.svg` | small-size cut (≤ 24 px, 0.30u stroke) |
| `pi-work-wordmark.svg` / `-white.svg` | Latin wordmark **pi work** (Geist SemiBold outlined, tracking −12/1000 em) |
| `pi-work-wordmark-zh.svg` / `-white.svg` | Chinese wordmark **派活** (Noto Sans SC 600 outlined, tracking +30/1000 em) |
| `pi-work-lockup.svg` / `-white.svg` | horizontal lockup: symbol + `pi work` |
| `pi-work-lockup-bilingual.svg` / `-white.svg` | lockup with `pi work` + `派活` (primary bilingual lockup) |
| `pi-work-icon.svg`, `-paper.svg`, `-blue.svg` | 1024 app-icon masters: ink / paper / blue tile (ink is used for AppIcon) |
| `pi-work-icon-mac.svg` | macOS rounded tile master (transparent corners) |
| `icons/pi-work-icon*-1024.png` | raster masters of the icon variants |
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
- **Don't**: stretch/rotate/skew; change stroke weight; fill or alter the equilateral triangle; add dots,
  outlines, shadows, gradients or slogan text; use the full symbol below 24 px (use the small cut).
- Reference screenshot borrow: the isometric P structure; own detail: the strict equal-module system + the
  equilateral work triangle inside. No marker/dot is added back.

## Rebuild

```sh
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_brand.py
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy \
  python brand/tools/audit_brand.py > brand/audit.json
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_vi.py
bash brand/tools/render_vi.sh        # pages PNG + pi-work-vi.pdf (1920×1080, 16 pages)
```

Needs `rsvg-convert` (librsvg) for PNG exports and Chromium/Chrome for `render_vi.sh`. The build script also rewrites both Xcode `AppIcon.appiconset` catalogs (`Contents.json` + PNGs). App display name is set in `client/project.yml` (`CFBundleDisplayName: pi work`, zh-Hans `派活`). See `AUDIT.md` for the measured audit and the real fixes applied to the logo rules.
