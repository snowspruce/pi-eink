#!/usr/bin/env python3
"""Build the pi work brand assets (symbol, wordmarks, lockups, app icons) from geometry.

Run from the repo root:
  uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_brand.py

Requires `rsvg-convert` (librsvg) for PNG exports (iOS/macOS AppIcon sets + brand/icons).
All coordinates are derived from one isometric module u:
  vertical v = (0, 1), down-right r = (√3/2, 1/2), down-left l = (-√3/2, 1/2).
The P is a thin folded-paper ribbon: equal-length unit edges (1u/2u/3u/4u), rounded folds r=0.11u,
stroke 0.13u, plus one 1u inner fold stroke S2→Q (Q = midpoint of S1–RB) matching the reference fold.
The lower counter contains a 2u equilateral work triangle and a 1u equilateral sub-loop. Ink #1C1C1E.
"""
import math
import os
import re
import subprocess
import sys
import uharfbuzz as hb
import pathops
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BRAND = os.path.join(ROOT, 'brand')
FONTS = os.path.join(BRAND, 'fonts')
INK = '#1C1C1E'
PAPER = '#FFFFFF'
BLUE = '#0066CC'
SQ3 = math.sqrt(3)
V = (0.0, 1.0)
R = (SQ3 / 2, 0.5)
L = (-SQ3 / 2, 0.5)


def add(a, b, k=1.0):
    return (a[0] + b[0] * k, a[1] + b[1] * k)


# Isometric lattice (unit u). Slab: left edge 3u, right edge (stem) 4u, top/bottom 1u.
T = (SQ3 / 2, 0.0)     # apex top (stem right edge top)
LT = (0.0, 0.5)        # slab left top
LB = (0.0, 3.5)        # slab left bottom
SB = (SQ3 / 2, 4.0)    # stem bottom (right edge bottom)
S1 = add(T, V, 1.0)    # stem node: inner crease start (y=1)
S2 = add(T, V, 2.0)    # stem node: inner fold start (y=2)
S3 = add(T, V, 3.0)    # stem node: lower bowl edge meets stem (y=3)
RT = add(T, R, 2.0)    # bowl right top
RB = add(RT, V, 1.0)   # bowl right bottom
Q = ((S1[0] + RB[0]) / 2.0, (S1[1] + RB[1]) / 2.0)  # midpoint of crease S1–RB

W_STROKE = 0.13       # stroke width in module u
R_FILLET = 0.11       # rounded fold corner radius in u
TRIM_RB = 0.07        # crease endpoint trimmed before RB so its round cap cannot poke out
INK_H = 204.0         # ink height in the 256 master
RB_END = add(RB, R, -TRIM_RB)


def _fmt(v):
    s = f'{v:.2f}'.rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s


def _path_to_d(p):
    out = []
    for verb, pts in p.segments:
        if verb == 'moveTo':
            out.append(f'M{_fmt(pts[0][0])} {_fmt(pts[0][1])}')
        elif verb == 'lineTo':
            out.append(f'L{_fmt(pts[0][0])} {_fmt(pts[0][1])}')
        elif verb == 'qCurveTo':
            k = len(pts)
            if k == 1:
                out.append(f'L{_fmt(pts[0][0])} {_fmt(pts[0][1])}')
            elif k == 2:
                out.append(f'Q{_fmt(pts[0][0])} {_fmt(pts[0][1])} {_fmt(pts[1][0])} {_fmt(pts[1][1])}')
            else:
                off, end = list(pts[:-1]), pts[-1]
                for i in range(len(off) - 1):
                    c, nxt = off[i], off[i + 1]
                    mid = ((c[0] + nxt[0]) / 2.0, (c[1] + nxt[1]) / 2.0)
                    out.append(f'Q{_fmt(c[0])} {_fmt(c[1])} {_fmt(mid[0])} {_fmt(mid[1])}')
                c = off[-1]
                out.append(f'Q{_fmt(c[0])} {_fmt(c[1])} {_fmt(end[0])} {_fmt(end[1])}')
        elif verb == 'curveTo':
            out.append('C' + ' '.join(f'{_fmt(x)} {_fmt(y)}' for x, y in pts))
        elif verb == 'closePath':
            out.append('Z')
    return ''.join(out)


def _fillet_points(points, r, closed):
    """Yield (kind, pts) ops for a polyline with quadratic fillets at interior / all vertices."""
    n = len(points)
    ops = []
    if closed:
        fil = {}
        for i in range(n):
            p = points[i]; a0 = points[(i - 1) % n]; b0 = points[(i + 1) % n]
            dx, dy = p[0] - a0[0], p[1] - a0[1]; l1 = math.hypot(dx, dy); u1 = (dx / l1, dy / l1)
            dx, dy = b0[0] - p[0], b0[1] - p[1]; l2 = math.hypot(dx, dy); u2 = (dx / l2, dy / l2)
            rr = min(r, l1 * 0.45, l2 * 0.45)
            fil[i] = ((p[0] - u1[0] * rr, p[1] - u1[1] * rr), p, (p[0] + u2[0] * rr, p[1] + u2[1] * rr))
        a0, p0, b0 = fil[0]
        ops.append(('M', [a0]))
        ops.append(('Q', [p0, b0]))
        for i in range(1, n):
            a, p, b = fil[i]
            ops.append(('L', [a]))
            ops.append(('Q', [p, b]))
        ops.append(('Z', []))
        return ops
    if n == 2:
        return [('M', [points[0]]), ('L', [points[1]])]
    ops.append(('M', [points[0]]))
    for i in range(1, n - 1):
        p = points[i]; a0 = points[i - 1]; b0 = points[i + 1]
        dx, dy = p[0] - a0[0], p[1] - a0[1]; l1 = math.hypot(dx, dy); u1 = (dx / l1, dy / l1)
        dx, dy = b0[0] - p[0], b0[1] - p[1]; l2 = math.hypot(dx, dy); u2 = (dx / l2, dy / l2)
        rr = min(r, l1 * 0.45, l2 * 0.45)
        a = (p[0] - u1[0] * rr, p[1] - u1[1] * rr)
        b = (p[0] + u2[0] * rr, p[1] + u2[1] * rr)
        ops.append(('L', [a]))
        ops.append(('Q', [p, b]))
    ops.append(('L', [points[-1]]))
    return ops


def _make_path(ops, m):
    p = pathops.Path()
    for kind, pts in ops:
        P = [m(q) for q in pts]
        if kind == 'M':
            p.moveTo(P[0][0], P[0][1])
        elif kind == 'L':
            p.lineTo(P[0][0], P[0][1])
        elif kind == 'Q':
            p.quadTo(P[0][0], P[0][1], P[1][0], P[1][1])
        elif kind == 'Z':
            p.close()
    return p


def _symbol_raw(w, r, small=False):
    """Stroke union in unit coordinates; returns (pathops.Path, raw_bbox_in_u)."""
    r_use = r if not small else 0.10
    strokes = []
    slab = [LT, T, SB, LB]
    strokes.append(_make_path(_fillet_points(slab, r_use, True), lambda p: p))
    bowl = [T, RT, RB, S3]
    strokes.append(_make_path(_fillet_points(bowl, r_use, False), lambda p: p))
    crease_end = add(RB, R, -TRIM_RB)
    strokes.append(_make_path(_fillet_points([S1, crease_end], r_use, False), lambda p: p))
    if not small:
        strokes.append(_make_path(_fillet_points([S2, Q], r_use, False), lambda p: p))
    acc = None
    for st in strokes:
        st.stroke(w, pathops.LineCap.ROUND_CAP, pathops.LineJoin.ROUND_JOIN, 4)
        st.convertConicsToQuads(0.008)
        st = pathops.simplify(st, fix_winding=True, clockwise=False)
        acc = st if acc is None else pathops.op(acc, st, pathops.PathOp.UNION)
    acc = pathops.simplify(acc, fix_winding=True, clockwise=False)
    return acc, tuple(acc.bounds)


def _make_symbol_centered(w=W_STROKE, r=R_FILLET, small=False, target_h=INK_H):
    """Build master symbol in 256×256 centered; returns (path, S, OX, OY, bbox)."""
    raw, rb = _symbol_raw(w, r, small)
    h_u = rb[3] - rb[1]
    w_u = rb[2] - rb[0]
    S = target_h / h_u
    margin_y = (256.0 - target_h) / 2.0
    margin_x = (256.0 - w_u * S) / 2.0
    OX = margin_x - rb[0] * S
    OY = margin_y - rb[1] * S
    def m(pt):
        return (OX + pt[0] * S, OY + pt[1] * S)
    r_use = r if not small else 0.10
    strokes = []
    slab = [LT, T, SB, LB]
    strokes.append(_make_path(_fillet_points(slab, r_use, True), m))
    bowl = [T, RT, RB, S3]
    strokes.append(_make_path(_fillet_points(bowl, r_use, False), m))
    crease_end = add(RB, R, -TRIM_RB)
    strokes.append(_make_path(_fillet_points([S1, crease_end], r_use, False), m))
    if not small:
        strokes.append(_make_path(_fillet_points([S2, Q], r_use, False), m))
    acc = None
    for st in strokes:
        st.stroke(w * S, pathops.LineCap.ROUND_CAP, pathops.LineJoin.ROUND_JOIN, 4)
        st.convertConicsToQuads(0.008)
        st = pathops.simplify(st, fix_winding=True, clockwise=False)
        acc = st if acc is None else pathops.op(acc, st, pathops.PathOp.UNION)
    acc = pathops.simplify(acc, fix_winding=True, clockwise=False)
    bbox = (margin_x, margin_y, 256.0 - margin_x, 256.0 - margin_y)
    return acc, S, OX, OY, bbox, h_u, w_u


def make_symbol(w=W_STROKE, r=R_FILLET, small=False):
    return _make_symbol_centered(w, r, small)[0]


_SYM_MAIN = _make_symbol_centered(W_STROKE, R_FILLET, False)
SYM_D = _path_to_d(_SYM_MAIN[0])
S_MASTER = _SYM_MAIN[1]
OX = _SYM_MAIN[2]
OY = _SYM_MAIN[3]
SYM_BBOX = _SYM_MAIN[4]
SYM_INK_H_U = _SYM_MAIN[5]
SYM_INK_W_U = _SYM_MAIN[6]
_SYM_SMALL = _make_symbol_centered(0.30, R_FILLET, True)
SYM_SMALL_D = _path_to_d(_SYM_SMALL[0])
SYM_D_THICK = _path_to_d(_make_symbol_centered(0.30, R_FILLET, False)[0])


def outline_text(text, font_path, tracking=0.0):
    """HarfBuzz-shaped, outlined text. Cap height = 100, baseline y = 100, x starts 0."""
    blob = hb.Blob.from_file_path(font_path)
    face = hb.Face(blob)
    font = hb.Font(face)
    upm = face.upem
    tt = TTFont(font_path, lazy=True)
    cap = tt['OS/2'].sCapHeight or 0.7 * upm
    gid_h = font.get_nominal_glyph(ord('H'))
    if gid_h:
        ext = font.get_glyph_extents(gid_h)
        if ext and ext.y_bearing:
            cap = ext.y_bearing
    s = 100.0 / cap
    buf = hb.Buffer()
    buf.add_str(text)
    buf.guess_segment_properties()
    hb.shape(font, buf)
    glyph_set = tt.getGlyphSet()
    order = tt.getGlyphOrder()
    pen_x = 0.0
    parts = []
    bbox = None
    for info, pos in zip(buf.glyph_infos, buf.glyph_positions):
        gname = order[info.codepoint]
        gx = pen_x + pos.x_offset * s
        gy = 100.0 - pos.y_offset * s
        svgpen = SVGPathPen(glyph_set)
        glyph_set[gname].draw(TransformPen(svgpen, (s, 0, 0, -s, gx, gy)))
        d = svgpen.getCommands()
        if d.strip():
            parts.append(d)
        bp = BoundsPen(glyph_set)
        glyph_set[gname].draw(TransformPen(bp, (s, 0, 0, -s, gx, gy)))
        if bp.bounds:
            b0 = bp.bounds
            bbox = b0 if bbox is None else (min(bbox[0], b0[0]), min(bbox[1], b0[1]), max(bbox[2], b0[2]), max(bbox[3], b0[3]))
        pen_x += pos.x_advance * s + tracking / 1000.0 * upm * s
    d = ''.join(parts)
    d = re.sub(r'-?\d+\.\d+', lambda m: _fmt_num(float(m.group(0))), d)
    return {'d': d, 'bbox': bbox, 'advance': pen_x}


def _fmt_num(v):
    s = f'{v:.2f}'.rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s


WM_LAT = outline_text('pi work', os.path.join(FONTS, 'Geist-SemiBold.ttf'), tracking=-12)
WM_ZH = outline_text('派活', os.path.join(FONTS, 'NotoSansSC-600-subset.ttf'), tracking=30)
# hand-rounded bboxes (avoid tiny float drift across builds)
WM_BBOX = tuple(round(v, 2) for v in WM_LAT['bbox'])
ZH_BBOX = tuple(round(v, 2) for v in WM_ZH['bbox'])


def svg_doc(viewbox, body, title=None):
    vx, vy, vw, vh = viewbox
    t = f'<title>{title}</title>' if title else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{_fmt(vx)} {_fmt(vy)} {_fmt(vw)} {_fmt(vh)}">'
            f'{t}{body}</svg>\n')


def symbol_svg(color=INK, small=False):
    d = SYM_SMALL_D if small else SYM_D
    title = 'pi work symbol (small cut)' if small else 'pi work symbol'
    return svg_doc((0, 0, 256, 256), f'<path fill="{color}" fill-rule="evenodd" d="{d}"/>', title)


def wordmark_svg(which, color=INK):
    if which == 'zh':
        bb, d, title = ZH_BBOX, WM_ZH['d'], '派活 wordmark'
    else:
        bb, d, title = WM_BBOX, WM_LAT['d'], 'pi work wordmark'
    x0, y0, x1, y1 = bb
    pad = 2.0
    return svg_doc((x0 - pad, y0 - pad, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad),
                   f'<path fill="{color}" d="{d}"/>', title)


def lockup_geometry(color=INK, bilingual=False, mark_h=204.0, cap_ratio=1.70, gap_ratio=0.91, pad=26.0):
    """Return (viewBox, body) for a horizontal/bilingual lockup. u = module of the 204-high symbol (= 204 / 4.24)."""
    u = mark_h / (4.0 + W_STROKE)
    cap_px = u * cap_ratio
    s = cap_px / 100.0
    wbb = WM_BBOX
    wm_w = (wbb[2] - wbb[0]) * s
    wm_h = (wbb[3] - wbb[1]) * s
    sf = mark_h / 204.0
    sym_w = (SYM_BBOX[2] - SYM_BBOX[0]) * sf
    elem = [f'<g transform="translate({_fmt(pad - SYM_BBOX[0] * sf)} {_fmt(pad - SYM_BBOX[1] * sf)}) scale({sf:.4f})">'
            f'<path fill="{color}" fill-rule="evenodd" d="{SYM_D}"/></g>']
    left_text = pad + sym_w + u * gap_ratio
    if not bilingual:
        total_h = mark_h + 2 * pad
        cy = total_h / 2.0
        ty = cy - (wbb[1] + wbb[3]) / 2.0 * s
        tx = left_text - wbb[0] * s
        elem.append(f'<g transform="translate({_fmt(tx)} {_fmt(ty)}) scale({s:.4f})"><path fill="{color}" d="{WM_LAT["d"]}"/></g>')
        total_w = left_text + wm_w + pad
        return (0, 0, total_w, total_h), ''.join(elem)
    # bilingual: 派活 second line, ink height 0.52 × Latin ink height, left aligned
    zbb = ZH_BBOX
    zh_s = (0.52 * wm_h) / (zbb[3] - zbb[1])
    zh_h = wm_h * 0.52
    zh_w = (zbb[2] - zbb[0]) * zh_s
    gap_lines = 10.0
    block_h = wm_h + gap_lines + zh_h
    total_h = max(mark_h, block_h) + 2 * pad
    cy = total_h / 2.0
    # symbol transform: recompute because mark will be vertically centered (total_h may differ)
    sym_top = cy - mark_h / 2.0
    elem[0] = (f'<g transform="translate({_fmt(pad - SYM_BBOX[0] * sf)} {_fmt(sym_top - SYM_BBOX[1] * sf)}) scale({sf:.4f})">'
               f'<path fill="{color}" fill-rule="evenodd" d="{SYM_D}"/></g>')
    text_top = cy - block_h / 2.0
    tx = left_text - wbb[0] * s
    ty = text_top - wbb[1] * s
    zx = left_text - zbb[0] * zh_s
    zy = text_top + wm_h + gap_lines - zbb[1] * zh_s
    elem.append(f'<g transform="translate({_fmt(tx)} {_fmt(ty)}) scale({s:.4f})"><path fill="{color}" d="{WM_LAT["d"]}"/></g>')
    elem.append(f'<g transform="translate({_fmt(zx)} {_fmt(zy)}) scale({zh_s:.4f})"><path fill="{color}" d="{WM_ZH["d"]}"/></g>')
    total_w = left_text + max(wm_w, zh_w) + pad
    return (0, 0, total_w, total_h), ''.join(elem)


def lockup_svg(color=INK, bilingual=False):
    vb, body = lockup_geometry(color=color, bilingual=bilingual)
    return svg_doc(vb, body, 'pi work lockup' if not bilingual else 'pi work / 派活 lockup')


def icon_svg(style='blue'):
    """1024×1024 app icon master. style: blue (primary AppIcon) | ink | paper | mac (transparent rounded blue tile)."""
    canvas = 1024.0
    if style == 'mac':
        pad = 100.0
        tile = canvas - 2 * pad
        rx = 185.0
        bg, fg = BLUE, PAPER
        body_bg = f'<rect x="{pad}" y="{pad}" width="{tile}" height="{tile}" rx="{rx}" fill="{bg}"/>'
        area = tile
    else:
        bg, fg = {'blue': (BLUE, PAPER), 'ink': (INK, PAPER), 'paper': (PAPER, INK)}[style]
        body_bg = f'<rect width="{canvas}" height="{canvas}" fill="{bg}"/>'
        area = canvas
    ink_h = 0.70 * area
    sf = ink_h / 204.0
    ink_w = (SYM_BBOX[2] - SYM_BBOX[0]) * sf
    tx = (canvas - ink_w) / 2.0 - SYM_BBOX[0] * sf
    ty = (canvas - ink_h) / 2.0 - SYM_BBOX[1] * sf
    body = body_bg + (f'<g transform="translate({_fmt(tx)} {_fmt(ty)}) scale({sf:.4f})">'
                      f'<path fill="{fg}" fill-rule="evenodd" d="{SYM_D}"/></g>')
    return svg_doc((0, 0, canvas, canvas), body, f'pi work app icon ({style})')


def write(path, content):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as fh:
        fh.write(content)


def rsvg(svg_path, png_path, size):
    os.makedirs(os.path.dirname(png_path), exist_ok=True)
    subprocess.run(['rsvg-convert', '-w', str(size), '-h', str(size), svg_path, '-o', png_path], check=True)


def build_assets():
    # 1) master SVGs
    write(os.path.join(BRAND, 'pi-work-symbol.svg'), symbol_svg(INK))
    write(os.path.join(BRAND, 'pi-work-symbol-white.svg'), symbol_svg(PAPER))
    write(os.path.join(BRAND, 'pi-work-symbol-small.svg'), symbol_svg(INK, small=True))
    write(os.path.join(BRAND, 'pi-work-symbol-small-white.svg'), symbol_svg(PAPER, small=True))
    for name, which in (('wordmark', 'lat'), ('wordmark-zh', 'zh')):
        write(os.path.join(BRAND, f'pi-work-{name}.svg'), wordmark_svg(which, INK))
        write(os.path.join(BRAND, f'pi-work-{name}-white.svg'), wordmark_svg(which, PAPER))
    write(os.path.join(BRAND, 'pi-work-lockup.svg'), lockup_svg(INK))
    write(os.path.join(BRAND, 'pi-work-lockup-white.svg'), lockup_svg(PAPER))
    write(os.path.join(BRAND, 'pi-work-lockup-bilingual.svg'), lockup_svg(INK, bilingual=True))
    write(os.path.join(BRAND, 'pi-work-lockup-bilingual-white.svg'), lockup_svg(PAPER, bilingual=True))
    write(os.path.join(BRAND, 'pi-work-icon.svg'), icon_svg('blue'))
    write(os.path.join(BRAND, 'pi-work-icon-ink.svg'), icon_svg('ink'))
    write(os.path.join(BRAND, 'pi-work-icon-paper.svg'), icon_svg('paper'))
    write(os.path.join(BRAND, 'pi-work-icon-mac.svg'), icon_svg('mac'))
    for obsolete in ('pi-work-icon-blue.svg',):
        pth = os.path.join(BRAND, obsolete)
        if os.path.exists(pth):
            os.remove(pth)

    # 2) brand/icons raster masters
    for pair, size in ((('pi-work-icon.svg', 'pi-work-icon-1024.png'), 1024),
                       (('pi-work-icon-ink.svg', 'pi-work-icon-ink-1024.png'), 1024),
                       (('pi-work-icon-paper.svg', 'pi-work-icon-paper-1024.png'), 1024),
                       (('pi-work-icon-mac.svg', 'pi-work-icon-mac-1024.png'), 1024)):
        rsvg(os.path.join(BRAND, pair[0]), os.path.join(BRAND, 'icons', pair[1]), size)
    old_blue = os.path.join(BRAND, 'icons', 'pi-work-icon-blue-1024.png')
    if os.path.exists(old_blue):
        os.remove(old_blue)

    # 3) iOS AppIcon (single 1024 universal)
    ios_dir = os.path.join(ROOT, 'client', 'Apps', 'iOS', 'Assets.xcassets', 'AppIcon.appiconset')
    os.makedirs(ios_dir, exist_ok=True)
    rsvg(os.path.join(BRAND, 'pi-work-icon.svg'), os.path.join(ios_dir, 'AppIcon-1024.png'), 1024)
    write(os.path.join(ios_dir, 'Contents.json'), '''{
  "images" : [
    {
      "filename" : "AppIcon-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
''')

    # 4) macOS AppIcon (rounded transparent tile, all slots)
    mac_dir = os.path.join(ROOT, 'client', 'Apps', 'macOS', 'Assets.xcassets', 'AppIcon.appiconset')
    os.makedirs(mac_dir, exist_ok=True)
    slots = [('16x16', '1x', 16), ('16x16', '2x', 32), ('32x32', '1x', 32), ('32x32', '2x', 64),
             ('128x128', '1x', 128), ('128x128', '2x', 256), ('256x256', '1x', 256), ('256x256', '2x', 512),
             ('512x512', '1x', 512), ('512x512', '2x', 1024)]
    images = []
    for size, scale, px in slots:
        fname = f'icon_{size}{"" if scale == "1x" else "@2x"}.png'
        rsvg(os.path.join(BRAND, 'pi-work-icon-mac.svg'), os.path.join(mac_dir, fname), px)
        images.append({'filename': fname, 'idiom': 'mac', 'scale': scale, 'size': size})
    import json
    write(os.path.join(mac_dir, 'Contents.json'), json.dumps({'images': images, 'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')


def build_preview():
    """Simple one-page brand sheet (preview.svg + preview.png) built from the same vectors."""
    W, H = 1600, 1000
    parts = [f'<rect width="{W}" height="{H}" fill="#FFFFFF"/>']
    # header
    parts.append('<text x="72" y="72" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="15" letter-spacing="3" fill="#1C1C1E">PI WORK  ·  VISUAL IDENTITY</text>')
    parts.append('<text x="1528" y="72" text-anchor="end" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="15" letter-spacing="2" fill="#767676">2026-12-26  ·  v1.0</text>')
    parts.append(f'<line x1="72" y1="96" x2="1528" y2="96" stroke="#1C1C1E" stroke-width="1"/>')
    # big symbol
    parts.append(f'<g transform="translate(72 165) scale(1.48)"><path fill="{INK}" fill-rule="evenodd" d="{SYM_D}"/></g>')
    # horizontal lockup
    vb, body = lockup_geometry(INK, bilingual=False)
    lock_scale = 660.0 / vb[2]
    parts.append(f'<g transform="translate(540 130) scale({lock_scale:.4f})">{body}</g>')
    # bilingual lockup
    vb2, body2 = lockup_geometry(INK, bilingual=True)
    lock2_scale = 600.0 / vb2[2]
    parts.append(f'<g transform="translate(540 435) scale({lock2_scale:.4f})">{body2}</g>')
    # app icon (ink tile with iOS-like rounding preview)
    ix, iy, isz = 1290, 140, 240
    parts.append(f'<clipPath id="r"><rect x="{ix}" y="{iy}" width="{isz}" height="{isz}" rx="{isz*0.2237:.1f}"/></clipPath>')
    parts.append(f'<g clip-path="url(#r)"><rect x="{ix}" y="{iy}" width="{isz}" height="{isz}" fill="{BLUE}"/>')
    sfic = (0.70 * isz) / 204.0
    tx = ix + (isz - (SYM_BBOX[2] - SYM_BBOX[0]) * sfic) / 2.0 - SYM_BBOX[0] * sfic
    ty = iy + (isz - 204 * sfic) / 2.0 - SYM_BBOX[1] * sfic
    parts.append(f'<g transform="translate({tx:.2f} {ty:.2f}) scale({sfic:.4f})"><path fill="{PAPER}" fill-rule="evenodd" d="{SYM_D}"/></g></g>')
    # small icon ladder
    for k, sz in enumerate((60, 40, 32, 16)):
        xx = 1290 + k * 82
        yy = 420
        sc = (0.70 * sz) / 204.0
        txx = xx + (sz - (SYM_BBOX[2] - SYM_BBOX[0]) * sc) / 2.0 - SYM_BBOX[0] * sc
        tyy = yy + (sz - 204 * sc) / 2.0 - SYM_BBOX[1] * sc
        parts.append(f'<rect x="{xx}" y="{yy}" width="{sz}" height="{sz}" rx="{sz*0.2237:.1f}" fill="{BLUE}"/>')
        parts.append(f'<g transform="translate({txx:.2f} {tyy:.2f}) scale({sc:.4f})"><path fill="{PAPER}" fill-rule="evenodd" d="{SYM_D}"/></g>')
    # construction note + palette
    parts.append('<line x1="72" y1="760" x2="1528" y2="760" stroke="#D1D1D6" stroke-width="1"/>')
    notes = [
        ('CONSTRUCTION', 'u module · equal-length isometric strokes (v / 30° / 150°) · P edges 1u–4u · stroke 0.13u · folds r 0.11u'),
        ('WORK TRIANGLE', 'lower counter = equilateral triangle 2u · inner fold 1u S2→Q · Ink #1C1C1E · Paper #FFFFFF · Blue #0066CC (app icon / UI)'),
    ]
    y = 806
    for k, v in notes:
        parts.append(f'<text x="72" y="{y}" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="12" letter-spacing="2" fill="#767676">{k}</text>')
        parts.append(f'<text x="240" y="{y}" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="15" fill="#1C1C1E">{v}</text>')
        y += 36
    for k, (col, label) in enumerate(((INK, 'INK  #1C1C1E'), (PAPER, 'PAPER  #FFFFFF'), (BLUE, 'BLUE  #0066CC · APP ICON / UI'))):
        x = 72 + k * 200
        parts.append(f'<rect x="{x}" y="890" width="40" height="40" rx="6" fill="{col}" stroke="#D1D1D6"/>')
        parts.append(f'<text x="{x+52}" y="915" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="13" fill="#1C1C1E">{label}</text>')
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}">{"".join(parts)}</svg>\n'
    write(os.path.join(BRAND, 'preview.svg'), svg)
    subprocess.run(['rsvg-convert', '-w', str(W), '-h', str(H), os.path.join(BRAND, 'preview.svg'), '-o', os.path.join(BRAND, 'preview.png')], check=True)


if __name__ == '__main__':
    build_assets()
    build_preview()
    print('brand assets, app icons and preview written')
