#!/usr/bin/env bash
# Render brand/guidelines/pi-work-vi.html -> pages/NN.png + pi-work-vi.pdf (1920×1080, 16 pages)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HTML="$ROOT/brand/guidelines/pi-work-vi.html"
OUT="$ROOT/brand/guidelines"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
[ -x "$CHROME" ] || CHROME="$(command -v google-chrome || command -v chromium || true)"
PAGES=$(grep -c '<section class="page"' "$HTML")
H=$((PAGES * 1080))
TMP=$(mktemp -d)
"$CHROME" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=1 \
  --window-size="1920,$H" --virtual-time-budget=9000 \
  --screenshot="$TMP/full.png" "file://$HTML" 2>/dev/null
mkdir -p "$OUT/pages"
# crop pages + build PDF via Chrome print-to-pdf
uv run --no-project --with pillow python - "$TMP/full.png" "$OUT/pages" "$PAGES" <<'PY'
import sys, os
from PIL import Image
src, outdir, pages = sys.argv[1], sys.argv[2], int(sys.argv[3])
im = Image.open(src)
assert im.size == (1920, pages * 1080), f"unexpected screenshot size {im.size}"
for i in range(pages):
    im.crop((0, i * 1080, 1920, (i + 1) * 1080)).save(os.path.join(outdir, f"{i+1:02d}.png"))
print(f"cropped {pages} pages from {src}")
PY
"$CHROME" --headless --disable-gpu --no-pdf-header-footer --print-to-pdf="$OUT/pi-work-vi.pdf" \
  "file://$HTML" 2>/dev/null || "$CHROME" --headless --disable-gpu --print-to-pdf="$OUT/pi-work-vi.pdf" "file://$HTML" 2>/dev/null
rm -rf "$TMP"
echo "rendered $PAGES pages + pi-work-vi.pdf"
