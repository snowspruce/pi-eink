# Fonts used in the wordmark (outlined in the SVG assets — not shipped for runtime use)

- `Geist-SemiBold.ttf` — Geist Sans SemiBold, © Vercel, SIL Open Font License 1.1 (`Geist-LICENSE.txt`).
  Used for the Latin wordmark **pi work** (tracking −12/1000 em).
- `NotoSansSC-600-subset.ttf` — Noto Sans SC SemiBold, © Google, SIL Open Font License 1.1
  (https://openfontlicense.org). A 2-glyph subset (`派活`, U+6D3E U+6D3B) fetched from Google Fonts CSS
  (`text=派活`) and converted from woff2 to ttf. Used for the Chinese wordmark **派活** (tracking +30/1000 em).

Both are outlined to vector paths in `*.svg`; the font files are kept only so `tools/build_brand.py` can rebuild the wordmarks.
