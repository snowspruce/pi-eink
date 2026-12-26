#!/usr/bin/env python3
"""Pixel-level check for rendered UI snapshots (design-system guard).

Guards against the "palette constant changed but rendered UI didn't" failure mode:
G8 verifies the source tokens, this verifies the real Simulator screenshot.

Usage:
  python3 scripts/gates/check_ui_pixels.py <png> <expected_hex> [forbidden_hex ...]

Exits non-zero when the grid-sampled screenshot has too few expected-background
pixels or contains a meaningful amount of a forbidden (stale) background color.
No Pillow dependency: `sips` converts the PNG to BMP, then stdlib parses pixels.
"""
import collections
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


def sample_colors(png_path, step=8):
    with tempfile.TemporaryDirectory() as tmp:
        bmp = Path(tmp) / "shot.bmp"
        subprocess.run(
            ["sips", "-s", "format", "bmp", str(png_path), "--out", str(bmp)],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        data = bmp.read_bytes()
    offset = struct.unpack_from("<I", data, 10)[0]
    width, height = struct.unpack_from("<ii", data, 18)
    bpp = struct.unpack_from("<H", data, 28)[0]
    if bpp not in (24, 32):
        raise SystemExit("unsupported BMP bit depth: %d" % bpp)
    step_bytes = bpp // 8
    row = ((width * bpp + 31) // 32) * 4
    top_down = height < 0
    height = abs(height)
    counts = collections.Counter()
    for y in range(0, height, step):
        row_index = y if top_down else (height - 1 - y)
        base = offset + row_index * row
        for x in range(0, width, step):
            b, g, r = data[base + x * step_bytes: base + x * step_bytes + 3]
            counts[(r << 16) | (g << 8) | b] += 1
    return counts


def parse_hex(value):
    return int(value.lstrip("#"), 16)


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    png = Path(argv[1])
    expected = parse_hex(argv[2])
    forbidden = [parse_hex(v) for v in argv[3:]]
    if not png.exists():
        print("FAIL pixel check: missing %s" % png)
        return 1
    counts = sample_colors(png)
    total = sum(counts.values())
    exp_n = counts[expected]
    print("sampled %d px from %s" % (total, png.name))
    for color, n in counts.most_common(6):
        print("  #%06X %d (%.1f%%)" % (color, n, 100.0 * n / total))
    ok = exp_n >= max(1, int(total * 0.005))
    if not ok:
        print("FAIL expected background #%06X not found enough (found %d / %d)" % (
            expected, exp_n, total))
    # Forbidden (stale) colors are judged relative to the expected background: the
    # fixture's attached image legitimately contains a small dark rectangle, while a
    # real palette regression makes the stale hex dominate and the expected hex vanish.
    for color in forbidden:
        n = counts[color]
        if n > max(20, int(exp_n * 0.15)):
            print("FAIL stale background #%06X still rendered (%d px vs expected %d)" % (
                color, n, exp_n))
            ok = False
    if ok:
        print("PIXEL OK: #%06X rendered" % expected)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
