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
- **Agent node** — the filled circle (r = 0.30u) at the centroid of the equilateral triangle: the Agent sits
  at the centre of the loop and controls/dispatches it. This is the one ownable detail added to the reference.
- **Stroke** — 0.24u, round caps and joins; the master is a filled outline (no live strokes).
- **Small cut** — `pi-work-symbol-small.svg` drops the node and uses 0.26u stroke for 16–24 px.

## Tokens

| Token | Value | Use |
|---|---|---|
| Ink | `#1C1C1E` | symbol, wordmark, dark app surfaces (same as app `PiPalette` dark background / primary text) |
| Paper | `#FFFFFF` | background, reversed mark |
| Accent | `#0066CC` | UI accent only (`PiPalette.accent` light) — not part of the logo; alternate blue app icon available |

## Clear space & minimum sizes

- **Clear space** = `0.5u` on all sides (≈ 12.5 % of mark height; the 256 master already includes 26 px padding).
- **Symbol (with node)**: min **24 px** high.
- **Small cut (no node)**: min **16 px** high.
- **Wordmark**: min cap height **16 px** (full lockup min height **24 px**).
- **App icon**: 1024 px master; content height 70 % of the tile.

## Files

| File | Use |
|---|---|
| `pi-work-symbol.svg` / `-white.svg` | primary symbol (256 × 256, node, filled outline) |
| `pi-work-symbol-small.svg` / `-white.svg` | simplified small-size cut (≤ 24 px, no node) |
| `pi-work-wordmark.svg` / `-white.svg` | Latin wordmark **pi work** (Geist SemiBold outlined, tracking −12/1000 em) |
| `pi-work-wordmark-zh.svg` / `-white.svg` | Chinese wordmark **派活** (Noto Sans SC 600 outlined, tracking +30/1000 em) |
| `pi-work-lockup.svg` / `-white.svg` | horizontal lockup: symbol + `pi work` |
| `pi-work-lockup-bilingual.svg` / `-white.svg` | lockup with `pi work` + `派活` (primary bilingual lockup) |
| `pi-work-icon.svg`, `-paper.svg`, `-blue.svg` | 1024 app-icon masters: ink / paper / blue tile (ink is used for AppIcon) |
| `pi-work-icon-mac.svg` | macOS rounded tile master (transparent corners) |
| `icons/pi-work-icon*-1024.png` | raster masters of the icon variants |
| `preview.svg` / `preview.png` | one-page brand sheet |
| `fonts/` | Geist SemiBold + Noto Sans SC 600 subset (both OFL; used to rebuild wordmarks) |
| `tools/build_brand.py` | regenerates every SVG/PNG and both AppIcon sets |

App icons are installed in `client/Apps/iOS/Assets.xcassets/AppIcon.appiconset` and
`client/Apps/macOS/Assets.xcassets/AppIcon.appiconset`.

## Usage

- **Do**: use the horizontal or bilingual lockup as the main identity; symbol alone for app icon, favicon,
  avatar, and small placements; on dark use the `-white` files; keep clear space ≥ 0.5u.
- **Don't**: stretch/rotate/skew; change stroke weight or dot size; move the node out of the triangle; add
  outlines, shadows, gradients or slogan text; use the node version below 24 px (use the small cut).
- Reference screenshot borrow: the isometric P structure; own detail: the equilateral work triangle + Agent node.

## Rebuild

```sh
uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_brand.py
```

Needs `rsvg-convert` (librsvg) for PNG exports. The script also rewrites both Xcode `AppIcon.appiconset`
catalogs (`Contents.json` + PNGs). App display name is set in `client/project.yml` (`CFBundleDisplayName: pi work`,
zh-Hans `派活`).
