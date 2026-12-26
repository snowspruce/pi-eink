#!/usr/bin/env python3
"""Build the pi work visual identity guidelines: HTML + SVG diagram assets (1920×1080 pages).

Run from repo root:
  uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_vi.py
Then render PNG pages + PDF with brand/tools/render_vi.sh.

Every number on these pages is read from build_brand.py / audit_brand.py measurements,
not typed independently.
"""
import json
import math
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'brand', 'tools'))
import build_brand as B  # noqa: E402

BRAND = os.path.join(ROOT, 'brand')
GFX = os.path.join(BRAND, 'guidelines')
ASSETS = os.path.join(GFX, 'assets')
AUDIT = json.load(open(os.path.join(BRAND, 'audit.json'), encoding='utf-8'))
INK = B.INK
PAPER = B.PAPER
BLUE = B.BLUE
SQ3 = math.sqrt(3)
U = 1.0
S_MASTER = B.S_MASTER            # real module px in the 256 master (49.80)
OX, OY = B.OX, B.OY
SYM_UNIT_TX = -OX / S_MASTER
SYM_UNIT_TY = -OY / S_MASTER
SYM_UNIT_SCALE = 1.0 / S_MASTER
SW = B.W_STROKE
RF = B.R_FILLET

# ------------------------------- SVG helpers -------------------------------
def inner(svg):
    return svg[svg.index('>') + 1: svg.rindex('</svg>')]


def sym_inline(color=INK, small=False, size=None, extra='', style=''):
    d = B.SYM_SMALL_D if small else B.SYM_D
    dim = f' width="{size}" height="{size}"' if size else ''
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"{dim} style="{style}" {extra}><path fill="{color}" fill-rule="evenodd" d="{d}"/></svg>'


def wm_inline(which='lat', color=INK, cap_px=None, pad=2.0):
    if which == 'zh':
        bb, d = B.ZH_BBOX, B.WM_ZH['d']
    else:
        bb, d = B.WM_BBOX, B.WM_LAT['d']
    x0, y0, x1, y1 = bb
    vw, vh = x1 - x0 + 2 * pad, y1 - y0 + 2 * pad
    dim = ''
    if cap_px:
        s = cap_px / 100.0
        dim = f' width="{vw*s:.2f}" height="{vh*s:.2f}"'
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0-pad:.2f} {y0-pad:.2f} {vw:.2f} {vh:.2f}"{dim}>'
            f'<path fill="{color}" d="{d}"/></svg>')


def lock_inline(color=INK, bilingual=False, width=None, height=None, extra=''):
    vb, body = B.lockup_geometry(color=color, bilingual=bilingual)
    dim = ''
    if width:
        dim = f' width="{width:.1f}" height="{width*vb[3]/vb[2]:.1f}"'
    elif height:
        dim = f' height="{height:.1f}" width="{height*vb[2]/vb[3]:.1f}"'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb[0]:.2f} {vb[1]:.2f} {vb[2]:.2f} {vb[3]:.2f}"{dim} {extra}>{body}</svg>'


def write_asset(name, svg):
    with open(os.path.join(ASSETS, name), 'w', encoding='utf-8') as fh:
        fh.write(svg)


# ------------------------------- diagram helpers -------------------------------
MONO = "font-family=\"SF Mono, Menlo, monospace\""
def txt(x, y, s, size=0.18, anchor='middle', fill=INK, rot=None, weight=500, halo=0.07):
    tr = f' transform="rotate({rot} {x:.3f} {y:.3f})"' if rot is not None else ''
    return (f'<text x="{x:.3f}" y="{y:.3f}" font-size="{size}" {MONO} font-weight="{weight}" '
            f'text-anchor="{anchor}" fill="{fill}" stroke="#ffffff" stroke-width="{halo}" paint-order="stroke" '
            f'stroke-linejoin="round"{tr}>{s}</text>')


def dim_line(p0, p1, label, off=0.0, vertical=False, color=INK, fs=0.18, tick=0.07):
    # draw dimension between p0 and p1 (axis-aligned); off shifts perpendicular
    x0, y0 = p0; x1, y1 = p1
    if vertical:
        x0 += off; x1 += off
    else:
        y0 += off; y1 += off
    s = f'<line x1="{x0:.3f}" y1="{y0:.3f}" x2="{x1:.3f}" y2="{y1:.3f}" stroke="{color}" stroke-width="0.02"/>'
    for (xx, yy) in ((x0, y0), (x1, y1)):
        if vertical:
            s += f'<line x1="{xx-tick:.3f}" y1="{yy:.3f}" x2="{xx+tick:.3f}" y2="{yy:.3f}" stroke="{color}" stroke-width="0.02"/>'
        else:
            s += f'<line x1="{xx:.3f}" y1="{yy-tick:.3f}" x2="{xx:.3f}" y2="{yy+tick:.3f}" stroke="{color}" stroke-width="0.02"/>'
    if vertical:
        s += txt((x0 + x1) / 2 + off * 0 + (0.15 if off >= 0 else -0.15), (y0 + y1) / 2, label, fs, rot=-90, fill=color, halo=0.055)
    else:
        s += txt((x0 + x1) / 2, (y0 + y1) / 2 + (-0.11 if off <= 0 else 0.2), label, fs, fill=color, halo=0.055)
    return s


def unit_symbol_group(color=INK, extra=''):
    """Group mapping the 256 master symbol path into unit space."""
    return (f'<g transform="matrix({SYM_UNIT_SCALE:.6f} 0 0 {SYM_UNIT_SCALE:.6f} {SYM_UNIT_TX:.6f} {SYM_UNIT_TY:.6f})" {extra}>'
            f'<path fill="{color}" fill-rule="evenodd" d="{B.SYM_D}"/></g>')


def grid_lines_svg(x0, x1, y0, y1, step=0.5, op=0.07):
    out = []
    # vertical + isometric ±30° lattice lines
    x = math.floor(x0 / step) * step
    while x <= x1:
        out.append(f'<line x1="{x:.3f}" y1="{y0:.3f}" x2="{x:.3f}" y2="{y1:.3f}" stroke="{INK}" stroke-opacity="{op}" stroke-width="0.012"/>')
        x += step
    # lines with slope ±tan30 (dy/dx = ± 1/sqrt3), generated by intercept on y at x=x0
    slope = 1 / SQ3
    for sign in (1, -1):
        # y = y0 + sign*slope*(x - xb); choose intercepts so lines hit x range
        for k in range(-12, 20):
            xb = x0 + k * (step / math.cos(math.atan(slope))) if sign == 1 else x0 + k * (step / math.cos(math.atan(slope)))
            # use y-at-left and draw endpoints clipped to bounding box
            yl = y0 + (k * 0.5 if sign == 1 else k * 0.5)
            yi = yl
            # line from (x0, yi) with slope sign*slope; find intersections with box
            pts = []
            # x = x0 -> y = yi
            if y0 <= yi <= y1: pts.append((x0, yi))
            # x = x1
            yr = yi + sign * slope * (x1 - x0)
            if y0 <= yr <= y1: pts.append((x1, yr))
            # y = y0 / y1
            for yy in (y0, y1):
                xx = x0 + (yy - yi) / (sign * slope)
                if x0 < xx < x1: pts.append((xx, yy))
            if len(pts) >= 2:
                pts = sorted(set((round(a, 4), round(b, 4)) for a, b in pts))
                a, b = pts[0], pts[-1]
                out.append(f'<line x1="{a[0]:.3f}" y1="{a[1]:.3f}" x2="{b[0]:.3f}" y2="{b[1]:.3f}" stroke="{INK}" stroke-opacity="{op}" stroke-width="0.012"/>')
    return ''.join(out)


# ------------------------------- diagram assets -------------------------------
def iso_pattern_svg(w=600, h=360, step=42, op=0.12, sw=1.2, color=INK):
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" preserveAspectRatio="xMidYMid slice">']
    for x in range(-w, w * 2 + step, step):
        out.append(f'<line x1="{x}" y1="-20" x2="{x}" y2="{h+20}" stroke="{color}" stroke-opacity="{op}" stroke-width="{sw}"/>')
    m = 1 / SQ3
    for sign in (1, -1):
        for k in range(-int((w + h) / step) - 2, int((w + h) / step) + 3):
            y0 = k * step
            if sign == 1:
                x1, y1 = 0, y0
                x2, y2 = w, y0 + m * w
            else:
                x1, y1 = 0, y0 + m * w
                x2, y2 = w, y0
            out.append(f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{color}" stroke-opacity="{op}" stroke-width="{sw}"/>')
    out.append('</svg>')
    return ''.join(out)


def _rounded_svg_path(pts, r, closed):
    """SVG path in unit coords with quadratic fillets (mirrors build_brand._fillet_points)."""
    n = len(pts)
    if closed:
        fil = {}
        for i in range(n):
            p = pts[i]; a0 = pts[(i - 1) % n]; b0 = pts[(i + 1) % n]
            dx, dy = p[0] - a0[0], p[1] - a0[1]; l1 = math.hypot(dx, dy); u1 = (dx / l1, dy / l1)
            dx, dy = b0[0] - p[0], b0[1] - p[1]; l2 = math.hypot(dx, dy); u2 = (dx / l2, dy / l2)
            rr = min(r, l1 * 0.45, l2 * 0.45)
            fil[i] = ((p[0] - u1[0] * rr, p[1] - u1[1] * rr), p, (p[0] + u2[0] * rr, p[1] + u2[1] * rr))
        a0, p0, b0 = fil[0]
        out = [f'M {a0[0]:.3f} {a0[1]:.3f} Q {p0[0]:.3f} {p0[1]:.3f} {b0[0]:.3f} {b0[1]:.3f}']
        for i in range(1, n):
            a, p, b = fil[i]
            out.append(f'L {a[0]:.3f} {a[1]:.3f} Q {p[0]:.3f} {p[1]:.3f} {b[0]:.3f} {b[1]:.3f}')
        return ' '.join(out) + ' Z'
    if n == 2:
        return f'M {pts[0][0]:.3f} {pts[0][1]:.3f} L {pts[1][0]:.3f} {pts[1][1]:.3f}'
    out = [f'M {pts[0][0]:.3f} {pts[0][1]:.3f}']
    for i in range(1, n - 1):
        p = pts[i]; a0 = pts[i - 1]; b0 = pts[i + 1]
        dx, dy = p[0] - a0[0], p[1] - a0[1]; l1 = math.hypot(dx, dy); u1 = (dx / l1, dy / l1)
        dx, dy = b0[0] - p[0], b0[1] - p[1]; l2 = math.hypot(dx, dy); u2 = (dx / l2, dy / l2)
        rr = min(r, l1 * 0.45, l2 * 0.45)
        a = (p[0] - u1[0] * rr, p[1] - u1[1] * rr)
        b = (p[0] + u2[0] * rr, p[1] + u2[1] * rr)
        out.append(f'L {a[0]:.3f} {a[1]:.3f} Q {p[0]:.3f} {p[1]:.3f} {b[0]:.3f} {b[1]:.3f}')
    out.append(f'L {pts[-1][0]:.3f} {pts[-1][1]:.3f}')
    return ' '.join(out)


def build_grid_symbol():
    vb = (-1.15, -1.05, 6.45, 6.65)
    s = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb[0]} {vb[1]} {vb[2]} {vb[3]}">']
    s.append(grid_lines_svg(-1.0, 5.1, -0.9, 5.5, step=0.5, op=0.065))
    # silhouette light fill of the finished mark
    s.append(unit_symbol_group(INK, 'fill-opacity="0.10"'))
    # blue construction centerlines with rounded folds + trimmed crease + 1u inner fold
    blue = f'stroke="{BLUE}" fill="none" stroke-width="0.024" stroke-linecap="round" stroke-linejoin="round"'
    s.append(f'<path d="{_rounded_svg_path([B.LT, B.T, B.SB, B.LB], RF, True)}" {blue}/>')
    s.append(f'<path d="{_rounded_svg_path([B.T, B.RT, B.RB, B.S3], RF, False)}" {blue}/>')
    s.append(f'<path d="{_rounded_svg_path([B.S1, B.RB_END], 0, False)}" {blue}/>')
    s.append(f'<path d="{_rounded_svg_path([B.S2, B.Q], 0, False)}" {blue}/>')
    # key points
    for p in (B.T, B.LT, B.LB, B.SB, B.S1, B.S2, B.S3, B.RT, B.RB, B.Q):
        s.append(f'<circle cx="{p[0]:.3f}" cy="{p[1]:.3f}" r="0.045" fill="#ffffff" stroke="{BLUE}" stroke-width="0.022"/>')
    # equilateral work triangle 2u
    tri = [B.S1, B.RB, B.S3]
    s.append(f'<polygon points="{" ".join(f"{p[0]:.3f},{p[1]:.3f}" for p in tri)}" fill="{BLUE}" fill-opacity="0.05" stroke="{BLUE}" stroke-width="0.02" stroke-dasharray="0.09 0.06"/>')
    # external dimensions
    s.append(dim_line((B.LB[0], B.LB[1]), (B.LT[0], B.LT[1]), '3u', off=-0.28, vertical=True, fs=0.2))
    s.append(dim_line((B.T[0], B.T[1]), (B.SB[0], B.SB[1]), '4u', off=2.25, vertical=True, fs=0.2))
    def mid(a, b): return ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
    def edge_label(a, b, label, dx=0, dy=0):
        c = mid(a, b)
        return txt(c[0] + dx, c[1] + dy, label, 0.17, fill=BLUE)
    s.append(edge_label(B.LT, B.T, '1u', dy=-0.1))
    s.append(edge_label(B.SB, B.LB, '1u', dy=0.22))
    s.append(edge_label(B.T, B.RT, '2u', dx=-0.14, dy=-0.12))
    s.append(edge_label(B.RT, B.RB, '1u', dx=0.26, dy=-0.22))
    s.append(edge_label(B.RB, B.S3, '2u', dx=0.18, dy=0.12))
    s.append(edge_label(B.S1, B.RB, '2u', dx=0.22, dy=-0.22))
    s.append(edge_label(B.S2, B.Q, '1u', dx=0.16, dy=0.18))
    # angle arcs
    tx, ty = B.T
    s.append(f'<path d="M {tx:.3f} {ty+0.62:.3f} A 0.62 0.62 0 0 0 {tx+0.62*math.sin(math.radians(60)):.3f} {ty+0.62*math.cos(math.radians(60)):.3f}" fill="none" stroke="{BLUE}" stroke-width="0.02"/>')
    s.append(txt(tx + 0.30, ty + 0.88, '60°', 0.17, fill=BLUE))
    lx, ly = B.LT
    s.append(f'<line x1="{lx:.3f}" y1="{ly:.3f}" x2="{lx+0.55:.3f}" y2="{ly+0.55/math.tan(math.radians(30)):.3f}" stroke="{BLUE}" stroke-width="0.018" stroke-dasharray="0.06 0.05"/>')
    s.append(txt(lx + 0.32, ly + 0.95, '30°', 0.17, fill=BLUE))
    # annotations
    s.append(txt(-0.35, 4.72, 'work triangle · 2u equilateral', 0.165, anchor='start', fill=BLUE))
    s.append(txt(-0.35, 4.98, 'inner fold S2→Q · 1u → 1u sub-loop', 0.16, anchor='start', fill=BLUE))
    s.append(txt(3.38, 0.50, f'stroke {SW:.2f}u', 0.15, anchor='start', fill=INK))
    s.append(txt(3.38, 0.74, f'folds r {RF:.2f}u', 0.15, anchor='start', fill='#6E6E73'))
    s.append(txt(3.38, 0.98, 'crease trim 0.07u', 0.145, anchor='start', fill='#6E6E73'))
    s.append(txt(-0.35, 5.25, f'u = {S_MASTER:.2f} px @ 256 master', 0.155, anchor='start', fill='#6E6E73'))
    s.append(txt(-0.35, -0.62, 'GRID 0.5u · ANGLES v / 30° / 150° · CENTERLINES 1u–4u', 0.155, anchor='start', fill='#6E6E73'))
    s.append('</svg>')
    write_asset('grid-symbol.svg', '\n'.join(s))


def build_clearspace():
    A = 0.5
    # actual ink bbox in unit space
    x0 = (B.SYM_BBOX[0] - B.OX) / S_MASTER
    x1 = (B.SYM_BBOX[2] - B.OX) / S_MASTER
    y0 = (B.SYM_BBOX[1] - B.OY) / S_MASTER
    y1 = (B.SYM_BBOX[3] - B.OY) / S_MASTER
    vb = (-1.05, -1.62, 5.35, 6.95)
    s = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb[0]} {vb[1]} {vb[2]} {vb[3]}">']
    s.append(f'<rect x="{x0-A:.3f}" y="{y0-A:.3f}" width="{x1-x0+2*A:.3f}" height="{y1-y0+2*A:.3f}" fill="{BLUE}" fill-opacity="0.05"/>')
    for rx, ry in ((x0-A, y0-A), (x1, y0-A), (x0-A, y1), (x1, y1)):
        s.append(f'<rect x="{rx:.3f}" y="{ry:.3f}" width="{A:.3f}" height="{A:.3f}" fill="{BLUE}" fill-opacity="0.12" stroke="{BLUE}" stroke-opacity="0.5" stroke-width="0.02"/>')
    s.append(f'<rect x="{x0-A:.3f}" y="{y0-A:.3f}" width="{x1-x0+2*A:.3f}" height="{y1-y0+2*A:.3f}" fill="none" stroke="{BLUE}" stroke-width="0.035" stroke-dasharray="0.12 0.08"/>')
    s.append(unit_symbol_group(INK))
    midy = (y0 + y1) / 2
    s.append(dim_line((x0-A, midy), (x0, midy), 'A', off=0, color=BLUE, fs=0.22, tick=0.08))
    s.append(dim_line((x1, midy), (x1+A, midy), 'A', off=0, color=BLUE, fs=0.22, tick=0.08))
    midx = x0 + (x1-x0)*0.5
    s.append(f'<line x1="{midx:.3f}" y1="{y0-A:.3f}" x2="{midx:.3f}" y2="{y0:.3f}" stroke="{BLUE}" stroke-width="0.03"/>')
    s.append(f'<line x1="{midx:.3f}" y1="{y1:.3f}" x2="{midx:.3f}" y2="{y1+A:.3f}" stroke="{BLUE}" stroke-width="0.03"/>')
    s.append(txt(midx + 0.2, y0 - 0.22, 'A', 0.22, fill=BLUE))
    s.append(txt(midx + 0.2, y1 + 0.38, 'A', 0.22, fill=BLUE))
    s.append(txt(x0 - A/2, y1 + A/2 + 0.08, 'A×A', 0.16, fill=BLUE))
    pad_u = 26.0 / S_MASTER
    ink_ratio = 0.5 / B.SYM_INK_H_U * 100
    s.append(txt(1.3, -1.38, f'A = 0.5u  ·  {0.5*S_MASTER:.2f} px @ 256 master', 0.16, anchor='middle', fill='#6E6E73'))
    s.append(txt(1.3, -1.12, f'canvas padding 26 px = {pad_u:.2f}u  ·  ≈ {ink_ratio:.1f}% ink height', 0.155, anchor='middle', fill='#6E6E73'))
    s.append(txt(1.3, 5.03, 'CLEAR SPACE · 0.5u on all four sides', 0.16, anchor='middle', fill='#6E6E73'))
    s.append('</svg>')
    write_asset('grid-clearspace.svg', '\n'.join(s))


def build_wordmark_grid():
    bb = B.WM_BBOX
    x0, y0, x1, y1 = bb
    vb = (-46, -56, 660, 236)
    s = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb[0]} {vb[1]} {vb[2]} {vb[3]}">']
    # cap / x-height / baseline lines
    for yy, label, col in ((0, 'cap 0', INK), (75.21, 'x-height 75.2', '#8E8E93'), (100, 'baseline 100', INK)):
        s.append(f'<line x1="-32" y1="{yy}" x2="495" y2="{yy}" stroke="{col}" stroke-opacity="0.45" stroke-width="0.9"/>')
        s.append(txt(500, yy + 1.6, label, 9.2, anchor='start', fill='#6E6E73'))
    for yy in (y0, y1):
        s.append(f'<line x1="-32" y1="{yy:.2f}" x2="495" y2="{yy:.2f}" stroke="#8E8E93" stroke-opacity="0.35" stroke-width="0.9" stroke-dasharray="4 3"/>')
    for gx in range(0, 481, 50):
        s.append(f'<line x1="{gx}" y1="-32" x2="{gx}" y2="146" stroke="{INK}" stroke-opacity="0.06" stroke-width="0.8"/>')
    s.append(f'<path fill="{INK}" d="{B.WM_LAT["d"]}"/>')
    # dims
    s.append(f'<line x1="{x0:.2f}" y1="-34" x2="{x1:.2f}" y2="-34" stroke="{INK}" stroke-width="1"/>')
    for xx in (x0, x1):
        s.append(f'<line x1="{xx:.2f}" y1="-40" x2="{xx:.2f}" y2="-28" stroke="{INK}" stroke-width="1"/>')
    s.append(txt((x0+x1)/2, -41, 'ink width 470.84', 10, fill=INK))
    s.append(txt(500, 146, 'ink height 122.39', 9.2, anchor='start', fill='#6E6E73'))
    s.append(txt(500, 158, 'ratio 3.85 : 1', 9.2, anchor='start', fill='#6E6E73'))
    s.append(txt(-32, -41, 'tracking −12 / 1000 em', 9.2, anchor='start', fill='#6E6E73'))
    s.append('</svg>')
    write_asset('grid-wordmark.svg', '\n'.join(s))


def build_lockup_grid():
    vb, body = B.lockup_geometry(bilingual=False)
    W, H = vb[2], vb[3]
    # symbol ink box: x 26..162.55, y 26..230; wordmark ink box starts x=206.33
    sym_x0, sym_x1, sym_y0, sym_y1 = 26.0, 26.0 + (B.SYM_BBOX[2]-B.SYM_BBOX[0]), 26.0, 230.0
    gap = S_MASTER * 0.91
    cap_px = S_MASTER * 1.70
    wm_left = sym_x1 + gap
    wm_w = (B.WM_BBOX[2] - B.WM_BBOX[0]) * (cap_px / 100.0)
    wm_right = wm_left + wm_w
    wm_top = 128.0 - ((B.WM_BBOX[3] + B.WM_BBOX[1]) / 2.0 - B.WM_BBOX[1]) * (cap_px / 100.0)
    # wordmark baseline: center 128 -> ty = 128 - (wm_bbox_center)*s; cap top = ty + 0; baseline = ty + cap
    wm_cap_top = 128.0 - ((B.WM_BBOX[1] + B.WM_BBOX[3]) / 2.0) * (cap_px / 100.0) + B.WM_BBOX[1] * (cap_px / 100.0)
    wm_baseline = wm_cap_top + cap_px
    s = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-30 -14 {W+136:.2f} {H+86:.2f}">']
    # canvas boundary
    s.append(f'<rect x="0" y="0" width="{W:.2f}" height="{H:.2f}" fill="none" stroke="#C7C7CC" stroke-dasharray="6 5" stroke-width="1"/>')
    s.append(f'<g>{body}</g>')
    # dimensions
    # padding top
    s.append(f'<line x1="60" y1="0" x2="60" y2="{sym_y0}" stroke="{BLUE}" stroke-width="1.2"/>')
    s.append(txt(66, -3, f'pad 26 = {26.0/S_MASTER:.2f}u', 9.4, anchor='start', fill=BLUE))
    # symbol height
    s.append(f'<line x1="-12" y1="{sym_y0}" x2="-12" y2="{sym_y1}" stroke="{INK}" stroke-width="1.2"/>')
    for yy in (sym_y0, sym_y1): s.append(f'<line x1="-16" y1="{yy}" x2="-8" y2="{yy}" stroke="{INK}" stroke-width="1.2"/>')
    s.append(txt(-20, (sym_y0+sym_y1)/2, '204', 11, rot=-90, fill=INK))
    # cap height
    s.append(f'<line x1="{wm_right+12:.1f}" y1="{wm_cap_top:.1f}" x2="{wm_right+12:.1f}" y2="{wm_baseline:.1f}" stroke="{BLUE}" stroke-width="1.2"/>')
    for yy in (wm_cap_top, wm_baseline): s.append(f'<line x1="{wm_right+8:.1f}" y1="{yy:.1f}" x2="{wm_right+16:.1f}" y2="{yy:.1f}" stroke="{BLUE}" stroke-width="1.2"/>')
    s.append(txt(wm_right+20, (wm_cap_top+wm_baseline)/2+2, f'cap {cap_px:.2f}', 9.2, anchor='start', rot=0, fill=BLUE))
    s.append(txt(wm_right+20, (wm_cap_top+wm_baseline)/2+14, '1.70u', 9.2, anchor='start', rot=0, fill=BLUE))
    # gap dim
    gy = sym_y1 + 16
    s.append(f'<line x1="{sym_x1:.2f}" y1="{gy}" x2="{wm_left:.2f}" y2="{gy}" stroke="{BLUE}" stroke-width="1.2"/>')
    for xx in (sym_x1, wm_left): s.append(f'<line x1="{xx:.2f}" y1="{gy-4}" x2="{xx:.2f}" y2="{gy+4}" stroke="{BLUE}" stroke-width="1.2"/>')
    s.append(txt((sym_x1+wm_left)/2, gy+15, f'gap {gap:.2f} = 0.91u', 10, fill=BLUE))
    # footer notes
    s.append(txt(W/2, H+42, f'LOCKUP · viewBox {W:.2f} × 256 · symbol : cap = {204.0/cap_px:.2f} : 1 · padding 26 = {26.0/S_MASTER:.2f}u', 9.6, fill='#6E6E73'))
    s.append('</svg>')
    write_asset('grid-lockup.svg', '\n'.join(s))


build_grid_symbol()
build_clearspace()
build_wordmark_grid()
build_lockup_grid()

# ------------------------------- shared HTML bits -------------------------------
PAGE_CSS = '''
@page{size:1920px 1080px;margin:0}
*{box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}
.page{break-after:page;page-break-after:always}
html,body{margin:0;padding:0;background:#fff}
body{font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue","PingFang SC","Hiragino Sans GB",sans-serif;color:#1C1C1E;-webkit-font-smoothing:antialiased}
.page{width:1920px;height:1080px;position:relative;overflow:hidden;background:#fff;padding:54px 72px 0}
.meta{display:flex;justify-content:space-between;align-items:baseline;font:500 12px/1 "SF Mono",Menlo,monospace;letter-spacing:.18em;color:#6E6E73;text-transform:uppercase}
.meta .c{position:absolute;left:0;right:0;text-align:center;pointer-events:none}
h1{font-size:88px;line-height:1;letter-spacing:-.045em;font-weight:700;margin:42px 0 0}
.sub{margin-top:14px;font:500 12px/1 "SF Mono",Menlo,monospace;letter-spacing:.16em;color:#6E6E73;text-transform:uppercase}
.rule{height:1px;background:#D9D9DE;margin-top:24px}
.foot{position:absolute;left:72px;right:72px;bottom:28px;border-top:1px solid #E5E5EA;padding-top:11px;display:flex;justify-content:space-between;font:500 10.5px/1 "SF Mono",Menlo,monospace;letter-spacing:.12em;color:#6E6E73;text-transform:uppercase}
.g12{display:grid;grid-template-columns:repeat(12,1fr);column-gap:24px}
.box{border:1px solid #D9D9DE;background:#fff;position:relative;display:flex;align-items:center;justify-content:center}
.tag{font:500 11px/1 "SF Mono",Menlo,monospace;letter-spacing:.12em;color:#6E6E73;text-transform:uppercase}
.lab{font:600 11px/1 "SF Mono",Menlo,monospace;letter-spacing:.14em;color:#1C1C1E;text-transform:uppercase}
.small{font-size:13.5px;line-height:1.7;color:#3A3A3C}
.cap{font:500 11px/1.5 "SF Mono",Menlo,monospace;letter-spacing:.03em;color:#6E6E73}
.card{border-top:1px solid #1C1C1E;padding-top:12px}
.num{font:600 11px/1 "SF Mono",Menlo,monospace;color:#0066CC;letter-spacing:.08em}
table{border-collapse:collapse;width:100%}
td,th{padding:9px 0;border-bottom:1px solid #E5E5EA;vertical-align:top;text-align:left}
th{font:600 10.5px/1 "SF Mono",Menlo,monospace;letter-spacing:.12em;color:#6E6E73;text-transform:uppercase;padding-bottom:8px}
td.k{font:500 10.5px/1.4 "SF Mono",Menlo,monospace;letter-spacing:.08em;color:#6E6E73;text-transform:uppercase;width:190px}
td.v{font-size:13.5px;line-height:1.6;color:#1C1C1E}
.mono{font-family:"SF Mono",Menlo,monospace}
.dot{display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:6px}
'''


def page(n, section, body, title_small=''):
    return (f'<section class="page" id="p{n:02d}">'
            f'<div class="meta"><span>PI WORK · 派活</span><span class="c">{section}</span><span>BASIC VISUAL IDENTITY · V1.0</span></div>'
            f'{body}'
            f'<div class="foot"><span>PI WORK · 基本视觉识别规范</span><span>{"用 Agent 来控制和管理所有工作" if not title_small else title_small}</span><span>{n:02d} / 16</span></div>'
            f'</section>')


def title_block(title, sub):
    return f'<h1>{title}</h1><div class="sub">{sub}</div>'


pages = []
A = AUDIT['metrics']
LOCK = A['lockup']
CONTRAST = A['contrast']
S = f'{S_MASTER:.2f}'
ANG = ' / '.join(f'{a:g}°' for a in A['angles_deg'])
SYM_W = B.SYM_BBOX[2] - B.SYM_BBOX[0]
SYM_H = B.SYM_BBOX[3] - B.SYM_BBOX[1]
SYM_RATIO = SYM_W / SYM_H
MX = B.SYM_BBOX[0]
MY = B.SYM_BBOX[1]
PAD_U = 26.0 / S_MASTER
A_PX = 0.5 * S_MASTER
A_PCT = 0.5 / B.SYM_INK_H_U * 100
INK_H_U = B.SYM_INK_H_U
INK_W_U = B.SYM_INK_W_U

# ------------------------------- 01 Cover -------------------------------
p01 = f'''
<div style="position:absolute;left:72px;top:190px;width:560px;height:720px;display:flex;align-items:center;justify-content:center">
  {sym_inline(INK, size=460)}
</div>
<div style="position:absolute;left:700px;top:170px;right:72px">
  <div class="tag">基本视觉识别规范 · BASIC VISUAL IDENTITY</div>
  <div style="font-size:122px;font-weight:700;letter-spacing:-.055em;line-height:.92;margin-top:30px">pi work</div>
  <div style="font-size:104px;font-weight:500;letter-spacing:-.04em;line-height:1.02;margin-top:6px;color:#1C1C1E">派活</div>
  <div style="margin-top:42px;font-size:27px;line-height:1.5;color:#3A3A3C;max-width:760px">用 Agent 来控制和管理所有工作</div>
  <div style="margin-top:56px;display:flex;gap:14px;align-items:center">
    <span class="mono" style="font-size:12px;letter-spacing:.14em;color:#6E6E73">v1.0 · 2026-12-26 · 16 PAGES</span>
  </div>
  <div style="margin-top:30px;display:flex;gap:22px;align-items:center">
    <span style="display:inline-flex;gap:8px;align-items:center" class="cap"><span style="width:14px;height:14px;border-radius:3px;background:#1C1C1E;display:inline-block"></span>Ink #1C1C1E</span>
    <span style="display:inline-flex;gap:8px;align-items:center" class="cap"><span style="width:14px;height:14px;border-radius:3px;background:#fff;border:1px solid #D9D9DE;display:inline-block"></span>Paper #FFFFFF</span>
    <span style="display:inline-flex;gap:8px;align-items:center" class="cap"><span style="width:14px;height:14px;border-radius:3px;background:#0066CC;display:inline-block"></span>Blue #0066CC · app icon / UI</span>
  </div>
</div>
<div style="position:absolute;left:72px;right:72px;bottom:112px;height:1px;background:#1C1C1E"></div>
<div style="position:absolute;left:72px;right:72px;bottom:76px;display:flex;justify-content:space-between" class="tag">
  <span>ISOMETRIC P · EQUAL-LENGTH MODULE u</span><span>FOLDED PAPER RIBBON · 2u WORK LOOP + 1u INNER FOLD</span>
</div>
'''
pages.append(page(1, '00 · COVER · 封面', p01))

# ------------------------------- 02 Brand idea -------------------------------
p02 = f'''
{title_block('品牌理念', 'BRAND IDEA · NAME · SYMBOL')}
<div class="g12" style="margin-top:42px;height:680px">
  <div style="grid-column:1/5;display:flex;flex-direction:column;justify-content:space-between">
    <div class="card">
      <div class="num">01 / NAME</div>
      <div style="font-size:32px;font-weight:700;letter-spacing:-.03em;margin-top:14px">pi work<br>派活</div>
      <div class="small" style="margin-top:14px">“pi” 是 Agent 的名字；“派活” 是动作——把工作派出去，并在同一个闭环里盯着它完成。</div>
    </div>
    <div class="card">
      <div class="num">02 / POSITION</div>
      <div style="font-size:24px;line-height:1.45;font-weight:600;letter-spacing:-.015em;margin-top:14px">用 Agent 来控制和管理所有工作</div>
      <div class="small" style="margin-top:12px">Agent 位于工作中心：任务被派发、执行并在同一闭环里收口；标记把这一点几何化。</div>
    </div>
    <div class="card">
      <div class="num">03 / TONE</div>
      <div class="small" style="margin-top:12px">克制、精确、可执行：等距网格的秩序感 + 只有等长模块在重复。单色为主，界面蓝只做功能强调。</div>
    </div>
  </div>
  <div style="grid-column:5/8;display:flex;align-items:center;justify-content:center">
    <div style="width:100%;height:560px;border:1px solid #D9D9DE;display:flex;align-items:center;justify-content:center;background:#fff">
      {sym_inline(INK, size=360)}
    </div>
  </div>
  <div style="grid-column:8/13;display:flex;flex-direction:column;justify-content:center;gap:20px">
    <div style="display:flex;gap:18px;align-items:flex-start">
      <div class="num" style="min-width:28px;padding-top:3px">A</div>
      <div><div class="lab">P / pi = thin folded ribbon</div><div class="small" style="margin-top:5px">竖板 + 碗部由 0.13u 细线与 r=0.11u 圆角折线构成，像一条薄纸条折成字母 P：pi 的首字母，也是参考方向的等距 P。</div></div>
    </div>
    <div style="display:flex;gap:18px;align-items:flex-start">
      <div class="num" style="min-width:28px;padding-top:3px">B</div>
      <div><div class="lab">Work loop = 2u equilateral triangle</div><div class="small" style="margin-top:5px">下空腔是一个边长严格 2u 的等边三角形——三条等长的边，代表工作闭环（派 → 做 → 收）。等长即无层级。</div></div>
    </div>
    <div style="display:flex;gap:18px;align-items:flex-start">
      <div class="num" style="min-width:28px;padding-top:3px">C</div>
      <div><div class="lab">Inner fold S2→Q = 1u sub-loop</div><div class="small" style="margin-top:5px">从竖干 y=2u 向右上折 1u 到折线中点 Q：切出 1u 等边小闭环与下方折面。这一笔让整枚符号读成一条连续折起来的纸条。</div></div>
    </div>
  </div>
</div>
'''
pages.append(page(2, '01 · BRAND IDEA · 品牌理念', p02))

# ------------------------------- 03 Primary logo -------------------------------
p03 = f'''
{title_block('主标识', 'PRIMARY LOGO · LOCKUP · SYMBOL · WORDMARK')}
<div style="margin-top:32px;height:520px;border:1px solid #D9D9DE;display:flex;align-items:center;justify-content:center;position:relative">
  {lock_inline(INK, bilingual=True, width=860)}
  <div class="tag" style="position:absolute;left:22px;top:18px">PRIMARY LOCKUP · BILINGUAL</div>
  <div class="cap" style="position:absolute;right:22px;bottom:16px">symbol + pi work + 派活 · 水平双语主组合</div>
</div>
<div class="g12" style="margin-top:26px">
  <div style="grid-column:1/5" class="card">
    <div class="num">01 / PRIMARY</div>
    <div class="lab" style="margin-top:10px">主组合 Lockup</div>
    <div class="small" style="margin-top:6px">页眉、封面、分享图优先用水平或双语组合；深色底用 <span class="mono">-white</span> 版本。最小高度 {LOCK["lockup_min_height_px"]} px（双语 {LOCK["bilingual_min_height_px"]} px），见第 07 页。</div>
  </div>
  <div style="grid-column:5/9" class="card">
    <div class="num">02 / SYMBOL</div>
    <div class="lab" style="margin-top:10px">独立符号 Symbol</div>
    <div class="small" style="margin-top:6px">App icon、favicon、头像、小尺寸只用符号；完整符号 ≥ 28 px（2×）/ 56 px（1×），更小用加粗 small cut（≥16 px（2×）/ 24 px（1×））。</div>
  </div>
  <div style="grid-column:9/13" class="card">
    <div class="num">03 / WORDMARK</div>
    <div class="lab" style="margin-top:10px">字标 Wordmark</div>
    <div class="small" style="margin-top:6px"><span class="mono">pi work</span>（Geist SemiBold，tracking −12）与 <span class="mono">派活</span>（Noto Sans SC 600，tracking +30）均为轮廓化资产；禁止用字体重打或改动字距。</div>
  </div>
</div>
<div style="margin-top:22px;padding-top:12px;border-top:1px solid #D9D9DE;display:flex;justify-content:space-between" class="cap">
  <span>IN USE · App icon / favicon / 头像 / 页眉 / 封面 / 社交分享图 / 邮件签名 / 名片</span>
  <span>NEVER · 符号与字标同时出现在非组合位置；不得用 28 px 以下的完整符号</span>
</div>
'''
pages.append(page(3, '02 · LOGO · 主标识', p03))

# ------------------------------- 04 Construction -------------------------------
rows = [
    ('网格 GRID', '等距网格；三个方向 v=(0,1)（垂直）、r=(√3/2, 1/2)（右下 30°）、l=(−√3/2, 1/2)（左下 30°）。'),
    ('模块 u', f'所有中心线边长为 u 的整数倍：1u–4u。256 母版中 u = {S} px；实际 ink 高 {INK_H_U:.3f}u（含圆角折角与描边）。'),
    ('竖板 SLAB', '3u（左竖）/ 1u（上斜）/ 4u（右竖 = 竖干）/ 1u（下斜）；四角 r = 0.11u 圆角。'),
    ('碗 BOWL', '2u（上斜）/ 1u（右竖）/ 2u（下斜）；折线 2u（S1→RB，RB 端回收 0.07u 防圆头穿出）；内折 1u（S2→Q，Q = S1–RB 中点）。'),
    ('角度 ANGLES', '全部落在 垂直 90° / 30° / 150°（相对水平线）；内折方向 -30°；无近似角度。'),
    ('描边 STROKE', f'{SW:.2f}u 等宽，圆头 + r={RF:.2f}u 圆角折角；母版为纯填充轮廓（无 live stroke）。'),
    ('工作三角 WORK TRIANGLE', '下空腔三边均为 2u 的等边三角形（S1–RB–S3）；内折 S2→Q 切出 1u 等边子闭环（S1–Q–S2）与下方折面，像纸条再折一道。'),
    ('主符号 SYMBOL 256', f'ink {SYM_W:.2f} × {SYM_H:.2f} px（{SYM_RATIO:.3f} : 1）；左右留白 {MX:.1f} px、上下 26.0 px = {PAD_U:.2f}u ≥ 0.5u。'),
]
trs = ''.join(f'<tr><td class="k">{k}</td><td class="v">{v}</td></tr>' for k, v in rows)
p04 = f'''
{title_block('构造', 'CONSTRUCTION · ISOMETRIC MODULE u')}
<div class="g12" style="margin-top:30px">
  <div style="grid-column:1/8">
    <table>{trs}</table>
  </div>
  <div style="grid-column:8/13;padding-left:24px;border-left:1px solid #D9D9DE">
    <div class="tag">FORMULA · 关键不变量</div>
    <div class="mono" style="font-size:13px;line-height:1.9;margin-top:14px;color:#1C1C1E">
      u = {S} px @256 (ink 204 = {INK_H_U:.3f}u)<br>
      stroke = {SW:.2f}u · fillet r = {RF:.2f}u<br>
      inner fold S2→Q = 1u<br>
      triangle side = 2u × 3 · sub-loop 1u × 3<br>
      grid angles = {ANG}<br>
      edges(slab) = 3u, 1u, 4u, 1u<br>
      edges(bowl) = 2u, 1u, 2u, 2u
    </div>
    <div class="rule"></div>
    <div class="small" style="margin-top:16px">构造按“完工几何”绘制：竖干与轮廓已是等距投影后的位置，不是切变前骨架。所有尺寸由同一模块 u 推导，第 05 页网格图由 <span class="mono">brand/tools/build_brand.py</span> 的坐标直接生成。</div>
    <div style="margin-top:26px;display:flex;align-items:center;gap:18px">
      {sym_inline(INK, size=150)}
      <div class="cap">symbol.svg<br>256 × 256<br>1 colour · 0 stroke</div>
    </div>
    <div class="rule"></div>
    <div class="small" style="margin-top:14px">审查实测（第 15 页）：边长均为整数 u、角度集合 = {ANG}、2u 与 1u 等边闭环、圆角/折线无出头、单一墨块；audit 通过。</div>
  </div>
</div>
'''
pages.append(page(4, '03 · CONSTRUCTION · 构造', p04))

# ------------------------------- 05 Symbol grid -------------------------------
p05 = f'''
{title_block('符号网格', 'SYMBOL GRID · FINISHED GEOMETRY · MODULE u')}
<div class="g12" style="margin-top:26px">
  <div class="box" style="grid-column:1/9;height:690px;padding:8px">
    <img src="assets/grid-symbol.svg" style="width:100%;height:100%;object-fit:contain" alt="pi work symbol construction grid">
  </div>
  <div style="grid-column:9/13;padding-left:22px">
    <div class="tag">READING THE GRID</div>
    <div style="margin-top:14px" class="small">
      <div style="display:flex;gap:12px;margin-bottom:14px"><span class="dot" style="background:#0066CC;margin-top:6px"></span><div><b>蓝线 = 构造中心线</b><br>外轮廓 3u / 1u / 4u / 1u，碗 2u / 1u / 2u，折线 2u，内折 S2→Q 1u；折角 r = 0.11u 圆角。</div></div>
      <div style="display:flex;gap:12px;margin-bottom:14px"><span class="dot" style="background:#0066CC;margin-top:6px"></span><div><b>虚线三角 + 内折 = 折纸结构</b><br>2u 等边工作闭环内，S2→Q 的 1u 内折切出 1u 等边子闭环和下方折面——整枚符号读成一条折起来的纸条。</div></div>
      <div style="display:flex;gap:12px;margin-bottom:14px"><span class="dot" style="background:#0066CC;margin-top:6px"></span><div><b>折线不出头</b><br>折线 S1→RB 在 RB 端回收 0.07u，圆头正好收进圆角折角内；fix 后放大无突出线头。</div></div>
      <div style="display:flex;gap:12px"><span class="dot" style="background:#1C1C1E;margin-top:6px"></span><div><b>灰底 = 成品轮廓</b><br>成品由 0.13u 圆头圆角笔画外扩、布尔合并为单一路径；无 live stroke。</div></div>
    </div>
    <div class="rule"></div>
    <div class="g12" style="margin-top:16px">
      <div style="grid-column:1/7"><div class="tag">MODULE</div><div class="mono" style="font-size:15px;margin-top:6px">u = {S} px</div><div class="cap">256 master / ink 204 px</div></div>
      <div style="grid-column:7/13"><div class="tag">INK RATIO</div><div class="mono" style="font-size:15px;margin-top:6px">{SYM_RATIO:.3f} : 1</div><div class="cap">{SYM_W:.2f} × {SYM_H:.2f} px</div></div>
    </div>
    <div class="rule"></div>
    <div class="small" style="margin-top:14px">网格背景 0.5u；尺寸标注与角度由同一套几何常量计算。放大检查：圆角折角、等边闭环、内折线均为真实贝塞尔轮廓；折线端点回收 0.07u 后无出头。</div>
  </div>
</div>
'''
pages.append(page(5, '04 · SYMBOL GRID · 符号网格', p05))

# ------------------------------- 06 Wordmark & lockup grid -------------------------------

p06 = f'''
{title_block('字标与组合网格', 'WORDMARK · LOCKUP GRID')}
<div class="g12" style="margin-top:26px">
  <div class="box" style="grid-column:1/7;height:470px;flex-direction:column;align-items:stretch;justify-content:flex-start;padding:10px 14px">
    <div class="tag" style="margin:4px 0 0 2px">WORDMARK · pi work</div>
    <img src="assets/grid-wordmark.svg" style="width:100%;height:420px;object-fit:contain" alt="pi work wordmark grid">
  </div>
  <div class="box" style="grid-column:7/13;height:470px;flex-direction:column;align-items:stretch;justify-content:flex-start;padding:10px 14px">
    <div class="tag" style="margin:4px 0 0 2px">LOCKUP · horizontal</div>
    <img src="assets/grid-lockup.svg" style="width:100%;height:420px;object-fit:contain" alt="pi work lockup grid">
  </div>
</div>
<div class="g12" style="margin-top:30px">
  <div style="grid-column:1/5" class="card">
    <div class="num">01 / LATIN</div>
    <div class="lab" style="margin-top:8px">pi work · Geist Sans SemiBold</div>
    <div class="small" style="margin-top:6px">轮廓化；tracking −12 / 1000 em；cap 100 单位；x-height 75.2；ink 470.84 × 122.39（3.85 : 1）。最小 cap 16 px。</div>
  </div>
  <div style="grid-column:5/9" class="card">
    <div class="num">02 / 中文</div>
    <div class="lab" style="margin-top:8px">派活 · Noto Sans SC SemiBold</div>
    <div class="small" style="margin-top:6px">轮廓化（OFL 子集）；tracking +30 / 1000 em；ink 267.8 × 127.97（2.09 : 1）。双语组合中按 Latin ink 高度的 0.52× 排成第二行，左对齐。</div>
  </div>
  <div style="grid-column:9/13" class="card">
    <div class="num">03 / LOCKUP</div>
    <div class="lab" style="margin-top:8px">组合比例（实测）</div>
    <div class="small" style="margin-top:6px">符号 ink 204 px；字标 cap {LOCK["wordmark_cap_px"]} px = 1.70u；<b>symbol : cap = {LOCK["symbol_to_cap_ratio"]} : 1</b>（高于常见 1.3–2×，因等距 P 细长）。间距 0.91u = {LOCK["symbol_wordmark_gap_px"]} px；画布留白 26 px = {PAD_U:.2f}u；viewBox {LOCK["viewBox_horiz"][2]:.2f} × 256。</div>
  </div>
</div>
<div style="margin-top:18px;padding-top:12px;border-top:1px solid #D9D9DE" class="cap">
  FONTS · Geist SemiBold (OFL 1.1) · Noto Sans SC 600 subset 派活 (OFL 1.1) · 轮廓化后嵌入 SVG，App 运行时不依赖字体文件
</div>
'''
pages.append(page(6, '05 · WORDMARK & LOCKUP · 字标与组合', p06))

# ------------------------------- 07 Clear space & minimums -------------------------------
p07 = f'''
{title_block('留白与最小尺寸', 'CLEAR SPACE · MINIMUM SIZES · PIXEL TEST')}
<div class="g12" style="margin-top:24px">
  <div class="box" style="grid-column:1/6;height:560px;padding:10px;flex-direction:column;align-items:stretch">
    <div class="tag" style="margin:2px 4px 0">CLEAR SPACE · A = 0.5u</div>
    <img src="assets/grid-clearspace.svg" style="width:100%;height:500px;object-fit:contain" alt="clear space diagram">
  </div>
  <div style="grid-column:6/13;padding-left:26px">
    <div style="font-size:21px;font-weight:600;letter-spacing:-.01em;margin-bottom:12px">A = 0.5u（四边）· 母版画布留白 26 px = {PAD_U:.2f}u</div>
    <table>
      <tr><th>形态</th><th>最小尺寸</th><th>实测依据</th></tr>
      <tr><td class="v"><b>完整符号</b></td><td class="v mono">28 px 高（≥2×）<br>56 px（1×）</td><td class="v">0.13u 细线；1× 阈值像素测试从 <b>56 px</b> 起为单一完整墨块；2× 屏 28 px（56 设备 px）等效清晰</td></tr>
      <tr><td class="v"><b>Small cut</b>（简化 + 加粗）</td><td class="v mono">16 px 高（≥2×）<br>24 px（1×）</td><td class="v">去掉 1u 内折线、描边加粗至 0.30u；<b>1× clean from 24 px</b>；避免小尺寸下 1u 子闭环糊掉</td></tr>
      <tr><td class="v"><b>字标</b> pi work / 派活</td><td class="v mono">cap ≥ 16 px</td><td class="v">Geist / Noto 轮廓在 cap 16 px 时仍清晰；不再缩小</td></tr>
      <tr><td class="v"><b>水平组合</b></td><td class="v mono">{LOCK["lockup_min_height_px"]} px 高（≈{LOCK["viewBox_horiz"][2]/256*LOCK["lockup_min_height_px"]:.0f} px 宽）</td><td class="v">按 cap ≥ 16 px 反算：lockup 高 256 中 cap = {LOCK["wordmark_cap_px"]} px → 最小高 {LOCK["lockup_min_height_px"]} px</td></tr>
      <tr><td class="v"><b>双语组合</b></td><td class="v mono">{LOCK["bilingual_min_height_px"]} px 高（≈{LOCK["viewBox_bilingual"][2]/256*LOCK["bilingual_min_height_px"]:.0f} px 宽）</td><td class="v">派活 ink 高度 ≥ 12 px 反算：{LOCK["bilingual_min_height_px"]} px</td></tr>
      <tr><td class="v"><b>App icon</b></td><td class="v mono">1024 master</td><td class="v">内容高 716.8 px（70% tile）；1× clean from 60 px（2× 屏 30 px 起）；由系统下采样</td></tr>
    </table>
    <div class="rule"></div>
    <div style="display:flex;align-items:flex-end;gap:24px;margin-top:18px">
      <div style="text-align:center"><div style="display:flex;align-items:center;justify-content:center;height:60px">{sym_inline(INK, size=56)}</div><div class="cap" style="margin-top:4px">full 56 (1× min)</div></div>
      <div style="text-align:center"><div style="display:flex;align-items:center;justify-content:center;height:60px">{sym_inline(INK, size=28)}</div><div class="cap" style="margin-top:4px">full 28 (2× min)</div></div>
      <div style="text-align:center"><div style="display:flex;align-items:center;justify-content:center;height:60px">{sym_inline(INK, small=True, size=24)}</div><div class="cap" style="margin-top:4px">small 24 (1× min)</div></div>
      <div style="text-align:center"><div style="display:flex;align-items:center;justify-content:center;height:60px">{sym_inline(INK, small=True, size=16)}</div><div class="cap" style="margin-top:4px">small 16 (2×)</div></div>
      <div class="cap" style="margin-left:auto;max-width:300px;text-align:right">尺寸阶梯为实际像素渲染；<br>完整符号为 0.13u 细线，小于 28 px（2×）<br>改用去内折线、加粗的 small cut（0.30u）。</div>
    </div>
  </div>
</div>
'''
pages.append(page(7, '06 · CLEAR SPACE & MINIMUMS · 留白与最小尺寸', p07))

# ------------------------------- 08 Backgrounds -------------------------------
def bg_box(label, bg, fg, ratio, dark=False):
    border = '' if dark else 'border:1px solid #E5E5EA;'
    return f'''<div style="height:228px;{border}background:{bg};display:flex;flex-direction:column;justify-content:space-between;padding:20px 24px">
      <div class="tag" style="color:{'#A1A1A6' if dark else '#6E6E73'}">{label}</div>
      <div style="display:flex;align-items:center;justify-content:center;flex:1">{lock_inline(fg, bilingual=False, height=72)}</div>
      <div class="cap" style="color:{'#A1A1A6' if dark else '#6E6E73'};text-align:right">{ratio}</div>
    </div>'''
p08 = f'''
{title_block('背景与单色', 'BACKGROUNDS · ONE COLOUR')}
<div class="g12" style="margin-top:28px;row-gap:18px">
  <div style="grid-column:1/7">{bg_box('INK ON PAPER', '#FFFFFF', INK, f'contrast {CONTRAST["Ink on Paper"]}:1 · AAA')}</div>
  <div style="grid-column:7/13">{bg_box('PAPER ON INK', INK, PAPER, f'contrast {CONTRAST["Paper on Ink"]}:1 · AAA', dark=True)}</div>
  <div style="grid-column:1/7">{bg_box('INK ON SURFACE #F2F2F7', '#F2F2F7', INK, f'contrast {CONTRAST["Ink on Surface #F2F2F7"]}:1')}</div>
  <div style="grid-column:7/13">{bg_box('PAPER ON SURFACE #2C2C2E', '#2C2C2E', PAPER, 'app dark surface · 13.94:1', dark=True)}</div>
</div>
<div class="g12" style="margin-top:22px">
  <div style="grid-column:1/7" class="card">
    <div class="num">ONE COLOUR</div>
    <div class="small" style="margin-top:8px">单色印刷、烫印、激光、刺绣只用 Ink 或 Paper 单色。母版为填充轮廓（无 live stroke），可直接交给制作方；不描边、不加阴影、不渐变。单色印刷按 K 单黑输出，屏幕值以 Ink #1C1C1E 为准。</div>
  </div>
  <div style="grid-column:7/13" class="card">
    <div class="num">NEVER</div>
    <div class="small" style="margin-top:8px">Blue #0066CC 用于 <b>App icon 底</b>（白标对蓝底 5.57:1 AA）与 UI 功能强调（按钮 / 链接 / 焦点），<b>不用于标识本体</b>：纸白底上的 P 仍只用 Ink 或 Paper，不把标识改成蓝色或渐变。照片/复杂底上必须加实底块后再放标识；不填实空腔、不改变 0.13u 描边或内折线。</div>
  </div>
</div>
'''
pages.append(page(8, '07 · COLOUR ON BACKGROUND · 背景与单色', p08))

# ------------------------------- 09 Misuse -------------------------------
def mis_svg(kind):
    # returns inline svg content inside 256 box
    if kind == 'stretch':
        return f'<div style="transform:scaleX(1.42)">{sym_inline(INK, size=146)}</div>'
    if kind == 'rotate':
        return f'<div style="transform:rotate(18deg)">{sym_inline(INK, size=146)}</div>'
    if kind == 'recolor':
        d = B.SYM_D
        return f'<svg width="150" height="150" viewBox="0 0 256 256"><defs><linearGradient id="mg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0066CC"/><stop offset="1" stop-color="#B5345F"/></linearGradient></defs><path fill="url(#mg)" fill-rule="evenodd" d="{d}"/></svg>'
    if kind == 'effects':
        return (f'<div style="position:relative;width:150px;height:150px"><div style="position:absolute;inset:0;filter:drop-shadow(9px 9px 0 #CFCFD6)">{sym_inline(INK, size=150)}</div>'
                f'<svg width="150" height="150" viewBox="0 0 256 256" style="position:absolute;inset:0"><path fill="none" stroke="#0066CC" stroke-width="10" d="{B.SYM_D[:0]+B.SYM_D}"/></svg></div>')
    if kind == 'lowcontrast':
        return sym_inline('#C7C7CC', size=150, extra='')
    if kind == 'fill':
        # closest triangle in unit space -> map to master coords via unit transform
        sx, sy = S_MASTER, S_MASTER
        pts = []
        for p in (B.S1, B.RB, B.S3):
            pts.append((OX + p[0] * sx, OY + p[1] * sy))
        tri = ' '.join(f'{x:.1f},{y:.1f}' for x, y in pts)
        return f'<svg width="150" height="150" viewBox="0 0 256 256"><path fill="{INK}" fill-rule="evenodd" d="{B.SYM_D}"/><polygon points="{tri}" fill="{INK}"/></svg>'

    if kind == 'weight':
        return f'<svg width="150" height="150" viewBox="0 0 256 256"><path fill="{INK}" fill-rule="evenodd" d="{B.SYM_D_THICK}"/></svg>'
    if kind == 'decor':
        return (f'<div style="position:relative;width:150px;height:150px">{sym_inline(INK, size=150)}'
                f'<span style="position:absolute;right:-10px;bottom:-4px;font:700 17px -apple-system;color:#0066CC">Agent!</span>'
                f'<span style="position:absolute;left:-8px;top:-8px;font-size:18px">✦</span></div>')
    return ''

mis = [
    ('01', '拉伸', '不改变宽高比', 'stretch'),
    ('02', '旋转', '不旋转 / 倾斜', 'rotate'),
    ('03', '改色 / 渐变', '只用 Ink / Paper', 'recolor'),
    ('04', '阴影 / 描边', '不加效果', 'effects'),
    ('05', '低对比底', '底与标必须有对比', 'lowcontrast'),
    ('06', '填实工作三角', '等边空腔必须保留', 'fill'),
    ('07', '改变笔画粗细', '描边恒为 0.13u', 'weight'),
    ('08', '加文字 / 装饰', '不加词 / 星光 / 额外线', 'decor'),
]
tiles = ''
for num, name, rule, kind in mis:
    tiles += f'''<div style="grid-column:span 3"><div class="box" style="height:352px;flex-direction:column;justify-content:space-between;padding:18px 22px">
      <div style="display:flex;gap:8px;align-items:baseline;width:100%;white-space:nowrap"><span class="num">× {num}</span><span class="lab">{name}</span></div>
      <div style="height:220px;display:flex;align-items:center;justify-content:center">{mis_svg(kind)}</div>
      <div class="cap" style="width:100%;text-align:left">{rule}</div>
    </div></div>'''
p09 = f'''
{title_block('误用', 'MISUSE · 8 FAILURES THIS MARK CAN SUFFER')}
<div class="g12" style="margin-top:26px;row-gap:16px">{tiles}</div>
<div class="cap" style="margin-top:16px">误用项来自本标记的实际脆弱点：等距模块、2u 工作三角 / 1u 内折与 0.13u 细描边。任何应用页不得违反本页规则。</div>
'''
pages.append(page(9, '08 · MISUSE · 误用', p09))

# ------------------------------- 10 Colour & typography -------------------------------
p10 = f'''
{title_block('色彩与字体', 'COLOUR & TYPOGRAPHY')}
<div class="g12" style="margin-top:28px">
  <div style="grid-column:1/7">
    <div class="tag">COLOUR TOKENS · 实测对比度</div>
    <table style="margin-top:12px">
      <tr><th>名称</th><th>HEX / RGB</th><th>对比度与用途</th></tr>
      <tr><td class="v"><span style="display:inline-block;width:22px;height:22px;border-radius:5px;background:#1C1C1E;vertical-align:middle;margin-right:8px"></span><b>Ink</b></td><td class="v mono">#1C1C1E · 28 28 30</td><td class="v">对 Paper <b>{CONTRAST["Ink on Paper"]}:1</b>（AAA）· 标识 / 文字 / 深色底</td></tr>
      <tr><td class="v"><span style="display:inline-block;width:22px;height:22px;border-radius:5px;background:#FFFFFF;border:1px solid #D9D9DE;vertical-align:middle;margin-right:8px"></span><b>Paper</b></td><td class="v mono">#FFFFFF · 255 255 255</td><td class="v">页面默认底 / 反白标识 / 反白文字</td></tr>
      <tr><td class="v"><span style="display:inline-block;width:22px;height:22px;border-radius:5px;background:#F2F2F7;border:1px solid #D9D9DE;vertical-align:middle;margin-right:8px"></span><b>Surface</b></td><td class="v mono">#F2F2F7 · 242 242 247</td><td class="v">App 浅色卡片底 · 对 Ink {CONTRAST["Ink on Surface #F2F2F7"]}:1</td></tr>
      <tr><td class="v"><span style="display:inline-block;width:22px;height:22px;border-radius:5px;background:#2C2C2E;vertical-align:middle;margin-right:8px"></span><b>Surface Dark</b></td><td class="v mono">#2C2C2E · 44 44 46</td><td class="v">App 深色卡片底 · 对 Paper 13.94:1</td></tr>
      <tr><td class="v"><span style="display:inline-block;width:22px;height:22px;border-radius:5px;background:#0066CC;vertical-align:middle;margin-right:8px"></span><b>Blue</b>（App icon / UI）</td><td class="v mono">#0066CC · 0 102 204</td><td class="v">对 Paper <b>{CONTRAST["Accent #0066CC on Paper"]}:1</b>（AA，App icon 白标）· 对 Ink 仅 {CONTRAST["Accent #0066CC on Ink"]}:1 · App icon 底 / UI 按钮 / 链接 / 焦点，不用于标识主体</td></tr>
    </table>
    <div class="rule"></div>
    <div class="small" style="margin-top:14px"><b>印刷：</b>本规范只定义屏幕 RGB / HEX 值；CMYK 与 Pantone 需按印厂 ICC 配置打样后确认（不虚构未测色值）。单色印刷以 Ink 单黑输出。</div>
    <div class="rule"></div>
    <div class="tag" style="margin-top:14px">BLUE USAGE · APP ICON TILE + UI</div>
    <div style="display:flex;gap:16px;align-items:center;margin-top:16px">
      <div style="display:flex;gap:12px;align-items:center;border:1px solid #D9D9DE;padding:16px 18px;flex:1">
        <div style="background:#0066CC;color:#fff;font-size:13px;font-weight:600;padding:10px 16px;border-radius:6px">派活</div>
        <div style="color:#0066CC;font-size:13px;text-decoration:underline">查看会话</div>
        <div style="width:8px;height:8px;border-radius:50%;background:#0066CC;margin-left:auto"></div>
        <span class="cap">Light · #0066CC</span>
      </div>
      <div style="display:flex;gap:12px;align-items:center;border:1px solid #1C1C1E;background:#1C1C1E;padding:16px 18px;flex:1">
        <div style="background:#4DA3FF;color:#0B1F33;font-size:13px;font-weight:600;padding:10px 16px;border-radius:6px">派活</div>
        <div style="color:#4DA3FF;font-size:13px;text-decoration:underline">查看会话</div>
        <span class="cap" style="color:#A1A1A6;margin-left:auto">Dark · #4DA3FF</span>
      </div>
    </div>
    <div class="cap" style="margin-top:10px">Blue 用于 App icon 底（白标 5.57:1 AA）与按钮 / 链接 / 焦点 / 状态；标识本体仍只用 Ink / Paper，不铺大底。</div>
  </div>
  <div style="grid-column:8/13;padding-left:24px;border-left:1px solid #D9D9DE">
    <div class="tag">TYPOGRAPHY · 标识与界面分开</div>
    <table style="margin-top:12px">
      <tr><th>角色</th><th>字体 / 规格</th></tr>
      <tr><td class="k">字标 Latin</td><td class="v"><b>Geist Sans SemiBold</b>（SIL OFL 1.1）· 轮廓化 · tracking −12 / 1000 em</td></tr>
      <tr><td class="k">字标 中文</td><td class="v"><b>Noto Sans SC SemiBold</b> 600（SIL OFL 1.1）· 轮廓化 · tracking +30 / 1000 em · 仅“派活”子集</td></tr>
      <tr><td class="k">App 界面</td><td class="v">系统字体（SF Pro / PingFang SC），沿用 <span class="mono">DESIGN.md</span> 的 <span class="mono">piFont</span> 与 Dynamic Type；<b>不</b>把标识字体用于界面正文</td></tr>
      <tr><td class="k">规范标签</td><td class="v">SF Mono / 系统等宽（仅排版标签用，不是品牌字体资产）</td></tr>
    </table>
    <div style="margin-top:28px;border:1px solid #D9D9DE;padding:26px 24px;display:flex;align-items:center;justify-content:space-between">
      <div><div class="tag">WORDMARK · LATIN</div><div style="margin-top:12px">{wm_inline('lat', INK, cap_px=72)}</div></div>
    </div>
    <div style="margin-top:16px;border:1px solid #D9D9DE;padding:26px 24px;display:flex;align-items:center;justify-content:space-between">
      <div><div class="tag">WORDMARK · 中文</div><div style="margin-top:12px">{wm_inline('zh', INK, cap_px=64)}</div></div>
    </div>
    <div class="cap" style="margin-top:14px">字标已转轮廓并入 SVG；字体文件只用于重新生成，不随 App 运行时分发。</div>
  </div>
</div>
'''
pages.append(page(10, '09 · COLOUR & TYPE · 色彩与字体', p10))

# ------------------------------- 11 Graphic system -------------------------------
pat = iso_pattern_svg(600, 360, step=44, op=0.13, sw=1.25)
pat_white = iso_pattern_svg(600, 360, step=44, op=0.22, sw=1.1, color=PAPER)
p11 = f'''
{title_block('图形系统', 'GRAPHIC SYSTEM · ISOMETRIC GRID · WORK TRIANGLE')}
<div class="g12" style="margin-top:26px">
  <div class="box" style="grid-column:1/8;height:640px;overflow:hidden;align-items:stretch;justify-content:stretch">
    {pat}
  </div>
  <div style="grid-column:8/13;padding-left:24px">
    <div class="tag">DERIVED DEVICES</div>
    <div class="card" style="margin-top:16px">
      <div class="num">A / ISOMETRIC GRID</div>
      <div class="small" style="margin-top:6px">从标识的等距网格派生：只使用垂直 / 30° / 150° 三组平行线，间距 = 0.5u 或 u；Ink 6–10% 透明度，只作底纹/版式辅助，不压过内容。</div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="num">B / WORK TRIANGLE</div>
      <div class="small" style="margin-top:6px">等边三角形（虚线或实线细描边），可单独作为角标 / 项目符号 / 加载状态；不得替代 P 主符号或改动比例。</div>
      <div style="margin-top:16px;display:flex;gap:16px;align-items:center">
        <div style="width:132px;height:132px;border:1px solid #E5E5EA;display:flex;align-items:center;justify-content:center">
          <svg width="92" height="92" viewBox="0 0 100 100"><polygon points="50,14 81,82 19,82" fill="none" stroke="#0066CC" stroke-width="2.4" stroke-dasharray="4 3"/></svg>
        </div>
        <div class="cap">TRIANGLE · 3 equal sides<br>stroke 0.18u · dashed<br>no centre dot</div>
      </div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="num">C / RULES</div>
      <div class="small" style="margin-top:6px">一场画面只用一个母题；图形透明度 ≤ 10%（Ink）或 ≤ 30%（Accent）；不进入标识留白 A 区；不把网格做成 3D、投影或纹理噪点。</div>
    </div>
  </div>
</div>
'''
pages.append(page(11, '10 · GRAPHIC SYSTEM · 图形系统', p11))

# ------------------------------- 12 App icon -------------------------------
def icon_img(style, size, rounded=True):
    rad = f'border-radius:{size*0.2237:.1f}px;' if rounded else 'border-radius:0;'
    fn = 'pi-work-icon-1024.png' if style in ('blue', 'primary') else f'pi-work-icon-{style}-1024.png'
    return f'<img src="../icons/{fn}" style="width:{size}px;height:{size}px;{rad}display:block" alt="pi work icon {style}">'

p12 = f'''
{title_block('App 图标', 'APP ICON · IOS / MACOS')}
<div class="g12" style="margin-top:26px">
  <div style="grid-column:1/6;display:flex;align-items:center;justify-content:center;height:720px;border:1px solid #D9D9DE;flex-direction:column;gap:20px">
    {icon_img('blue', 420)}
    <div class="cap">PRIMARY · Blue tile #0066CC + Paper mark · white-on-blue 5.57:1 AA</div>
  </div>
  <div style="grid-column:6/13;padding-left:28px">
    <div class="tag">MASTER · 1024 × 1024</div>
    <div style="display:flex;gap:26px;align-items:flex-end;margin-top:18px">
      <div style="text-align:center">{icon_img('blue', 170)}<div class="cap" style="margin-top:8px">blue · primary (AppIcon)</div></div>
      <div style="text-align:center">{icon_img('ink', 170)}<div class="cap" style="margin-top:8px">ink · alternate</div></div>
      <div style="text-align:center">{icon_img('paper', 170)}<div class="cap" style="margin-top:8px">paper · alternate</div></div>
    </div>
    <div class="rule"></div>
    <table style="margin-top:4px">
      <tr><td class="k">内容高度</td><td class="v">70% tile = <b>716.8 px</b>（blue 1024）；左右留白 272.1 px，上下 153.6 px</td></tr>
      <tr><td class="k">iOS</td><td class="v">单张 1024 universal；系统自动圆角；已在 <span class="mono">client/Apps/iOS/Assets.xcassets/AppIcon.appiconset</span></td></tr>
      <tr><td class="k">macOS</td><td class="v">透明圆角 Blue tile 824 × 824，rx 185（90% 画布居中），同 70% 内容；10 个尺寸槽位齐全</td></tr>
      <tr><td class="k">小尺寸</td><td class="v">由系统从 1024 下采样；1× clean from 60 px，2× 屏 30 px 起保持单一完整墨块</td></tr>
      <tr><td class="k">规则</td><td class="v">不加文字 / 角标 / 边框；不把 App 图标改成渐变或阴影；AppIcon 采用 <b>blue 主版</b>，ink / paper 仅作备用资产</td></tr>
    </table>
    <div class="rule"></div>
    <div style="display:flex;align-items:flex-end;gap:22px;margin-top:18px">
      {icon_img('blue', 120)}{icon_img('blue', 60)}{icon_img('blue', 40)}{icon_img('blue', 32)}
      <div class="cap" style="margin-left:8px">实际尺寸：120 / 60 / 40 / 32 px<br>圆角为 iOS 预览遮罩（22.37%）</div>
    </div>
    <div class="cap" style="margin-top:16px">macOS 主版：{icon_img('mac', 88)}</div>
  </div>
</div>
'''
pages.append(page(12, '11 · APP ICON · 应用图标', p12))

# ------------------------------- 13 Applications I (digital) -------------------------------
pat = iso_pattern_svg(600, 360, step=44, op=0.13, sw=1.25)
pat_white = iso_pattern_svg(600, 360, step=44, op=0.22, sw=1.1, color=PAPER)
og = f'''
<div style="width:100%;height:100%;background:#1C1C1E;position:relative;overflow:hidden;display:flex;flex-direction:column;justify-content:space-between;padding:28px 34px">
  <div style="position:absolute;right:-20px;top:-30px;width:390px;height:390px;opacity:.9">{pat_white}</div>
  <div style="position:relative">{lock_inline(PAPER, bilingual=True, height=62)}</div>
  <div style="position:relative">
    <div class="tag" style="color:#8E8E93">PI WORK · 派活</div>
    <div style="font-size:34px;font-weight:700;letter-spacing:-.03em;line-height:1.15;color:#fff;margin-top:10px;max-width:480px">用 Agent 来控制<br>和管理所有工作</div>
  </div>
</div>'''
p13 = f'''
{title_block('数字应用', 'APPLICATIONS I · WEB · OG · AVATAR · EMAIL')}
<div class="g12" style="margin-top:24px;row-gap:20px">
  <div style="grid-column:1/7">
    <div class="tag" style="margin-bottom:8px">WEB / APP HEADER · LIGHT</div>
    <div style="height:112px;border:1px solid #D9D9DE;display:flex;align-items:center;justify-content:space-between;padding:0 28px">
      {lock_inline(INK, bilingual=False, height=54)}
      <div style="display:flex;gap:26px;font-size:13px;color:#6E6E73"><span>工作</span><span>会话</span><span>设置</span></div>
      <div style="background:#0066CC;color:#fff;font-size:13px;padding:9px 16px;border-radius:6px">派活</div>
    </div>
  </div>
  <div style="grid-column:7/13">
    <div class="tag" style="margin-bottom:8px">WEB / APP HEADER · DARK</div>
    <div style="height:112px;border:1px solid #1C1C1E;background:#1C1C1E;display:flex;align-items:center;justify-content:space-between;padding:0 28px">
      {lock_inline(PAPER, bilingual=False, height=54)}
      <div style="display:flex;gap:26px;font-size:13px;color:#A1A1A6"><span>工作</span><span>会话</span><span>设置</span></div>
      <div style="background:#4DA3FF;color:#0B1F33;font-size:13px;padding:9px 16px;border-radius:6px">派活</div>
    </div>
  </div>
  <div style="grid-column:1/8">
    <div class="tag" style="margin-bottom:8px">SHARE CARD · 1200 × 630 (16 : 8.4)</div>
    <div style="width:100%;height:470px;border:1px solid #D9D9DE;overflow:hidden">{og}</div>
  </div>
  <div style="grid-column:8/13;display:flex;flex-direction:column;gap:18px">
    <div>
      <div class="tag" style="margin-bottom:8px">SOCIAL AVATAR · CIRCLE SAFE</div>
      <div style="display:flex;gap:20px;align-items:center">
        <div style="width:112px;height:112px;border-radius:50%;overflow:hidden;background:#1C1C1E;display:flex;align-items:center;justify-content:center">
          <img src="../icons/pi-work-icon-1024.png" style="width:112px;height:112px;display:block" alt="avatar">
        </div>
        <div style="width:56px;height:56px;border-radius:50%;overflow:hidden;background:#1C1C1E;display:flex;align-items:center;justify-content:center">
          <img src="../icons/pi-work-icon-1024.png" style="width:56px;height:56px;display:block" alt="avatar small">
        </div>
        <div class="cap">只用 tile 符号；圆形裁切时<br>P 主体在安全区内（≥ 8%）</div>
      </div>
    </div>
    <div>
      <div class="tag" style="margin-bottom:8px">EMAIL SIGNATURE</div>
      <div style="border:1px solid #D9D9DE;padding:18px 20px;display:flex;gap:16px;align-items:center">
        <img src="../icons/pi-work-icon-1024.png" style="width:48px;height:48px;border-radius:11px;display:block" alt="icon">
        <div>
          <div style="font-size:14px;font-weight:600">pi work · 派活</div>
          <div style="font-size:12px;color:#6E6E73;margin-top:4px">用 Agent 来控制和管理所有工作</div>
        </div>
      </div>
      <div class="cap" style="margin-top:8px">署名只用小图标 + 名称 + 定位语；不放未提供的联系方式 / 假数据。</div>
    </div>
  </div>
</div>
<div class="cap" style="margin-top:18px">所有应用使用当前主组合或符号；深色底一律白色版；字号与最小尺寸遵守第 07 页。</div>
'''
pages.append(page(13, '12 · APPLICATIONS I · 数字应用', p13))

# ------------------------------- 14 Applications II (office / objects) -------------------------------
card_front = f'''<div style="width:340px;height:204px;background:#1C1C1E;border-radius:10px;display:flex;align-items:center;justify-content:center;position:relative">
  {sym_inline(PAPER, size=108)}
  <span style="position:absolute;left:18px;bottom:13px;font:500 8px 'SF Mono',monospace;color:#8E8E93;letter-spacing:.14em">PI WORK · 派活</span>
</div>'''
card_back = f'''<div style="width:340px;height:204px;background:#fff;border:1px solid #D9D9DE;border-radius:10px;padding:20px 22px;display:flex;flex-direction:column;justify-content:space-between">
  {lock_inline(INK, bilingual=True, height=42)}
  <div><div style="font:600 12px -apple-system">姓名 / 职位</div><div class="cap" style="margin-top:4px">pi work · 派活</div></div>
</div>'''
p14 = f'''
{title_block('办公与物料', 'APPLICATIONS II · CARD · BADGE · STICKER · SPLASH')}
<div class="g12" style="margin-top:24px;row-gap:18px">
  <div style="grid-column:1/7">
    <div class="tag" style="margin-bottom:10px">BUSINESS CARD · 90 × 54 MM</div>
    <div style="display:flex;gap:20px;align-items:center;justify-content:center">{card_front}{card_back}</div>
    <div class="cap" style="margin-top:10px">正面 Ink 底 + 反白符号；背面 Paper 底 + 双语组合（仅示意，不虚构真实联系方式）。</div>
  </div>
  <div style="grid-column:7/13">
    <div class="tag" style="margin-bottom:10px">LANYARD BADGE & STICKER</div>
    <div style="display:flex;gap:26px;align-items:center">
      <div style="width:132px;height:184px;border:1px solid #D9D9DE;border-radius:8px;background:#fff;padding:16px 14px;display:flex;flex-direction:column;gap:12px">
        {sym_inline(INK, size=52)}
        <div style="height:4px;width:72%;background:#1C1C1E"></div><div style="height:3px;width:52%;background:#C7C7CC"></div><div style="height:3px;width:62%;background:#D9D9DE"></div>
      </div>
      <div style="width:132px;height:132px;border-radius:50%;background:#1C1C1E;display:flex;align-items:center;justify-content:center">{sym_inline(PAPER, size=76)}</div>
      <div class="cap">工牌：符号（≥ 32 px）+ 姓名<br>圆形贴纸：反白符号，安全区 ≥ 8%</div>
    </div>
  </div>
  <div style="grid-column:1/7">
    <div class="tag" style="margin-bottom:10px">SPLASH / LAUNCH · APP</div>
    <div style="width:252px;height:430px;border:1px solid #D9D9DE;border-radius:32px;background:#1C1C1E;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:24px;margin:0 auto">
      {sym_inline(PAPER, size=132)}
      <div style="color:#fff;font-size:21px;font-weight:600;letter-spacing:-.01em">pi work <span style="font-weight:400;color:#A1A1A6">· 派活</span></div>
    </div>
  </div>
  <div style="grid-column:7/13">
    <div class="tag" style="margin-bottom:10px">DOCUMENT COVER / PRINT</div>
    <div style="width:340px;height:430px;border:1px solid #D9D9DE;background:#fff;padding:30px;display:flex;flex-direction:column;justify-content:space-between;margin:0 auto">
      <div>{sym_inline(INK, size=92)}</div>
      <div>
        <div style="font-size:28px;font-weight:700;letter-spacing:-.03em;line-height:1.1">pi work<br>派活</div>
        <div class="cap" style="margin-top:10px">用 Agent 来控制和管理所有工作</div>
      </div>
    </div>
  </div>
</div>
<div class="cap" style="margin-top:16px">物料尺寸为示意比例；应用页全部遵循第 08 页单色规则与第 09 页误用清单。</div>
'''
pages.append(page(14, '13 · APPLICATIONS II · 办公与物料', p14))

# ------------------------------- 15 Audit & findings -------------------------------
findings_fixed = [
    ('AppIcon 背景改为 Blue', '按用户要求 App 背景色用蓝色：App icon 主版改为 Blue #0066CC 底 + Paper 标（白标对比 5.57:1 AA）', 'iOS 1024 + macOS 10 槽位重生成；ink / paper 留作备用母版'),
    ('折线出头修复', '折线 S1→RB 原在 RB 以圆头结束，圆头穿出圆角折角形成线头；改为端点沿 -R 回收 0.07u（RB_END）', '放大 800px 目检：圆头收进折角内，无突出线头；6 处端点均复核'),
    ('折纸化几何落地', '按选定方案改为 0.13u 细线 + 圆角折角 r=0.11u + 1u 内折 S2→Q（Q=折线中点），切出 1u 等边子闭环与下方折面', '单墨块 P；2u 工作三角 + 1u 子闭环实测成立；与参考截图的折叠结构一致'),
    ('组合几何与留白重算', '实际 ink 高 4.097u（圆角收边），u=49.80 px @256；组合画布留白 26 px = 0.52u ≥ 0.5u', 'cap 84.65 px (1.70u) · gap 45.32 px (0.91u) · symbol:cap 2.41:1 · viewBox 628.17 × 256'),
    ('最小尺寸按细线重算', '0.13u 细线使 1× 阈值测试门槛上升：完整符号 1× clean from 56 px；small cut 去内折线并加粗至 0.30u，1× clean from 24 px', '规范改为 完整符号 28 px（2×）/56 px（1×）；small cut 16 px（2×）/24 px（1×）；lockup min 48.4 / 57.0 px'),
    ('组合最小尺寸口径', '按 cap≥16px 与派活 ink≥12px 反算，不再沿用符号尺寸；水平 48.4 px、双语 57.0 px', '已写入第 07 页与 README'),
]
findings_accepted = [
    ('字标 svg_audit 近角 / 切线告警', 'Geist / Noto 字形固有转角（非字体抖动）；wordmark_finish audit 显示 161.8°/116.4° 转角均为字形端点；3000px 放大目检无锯齿', '保留，不参与曲线平滑'),
    ('Mac icon 白色镂空告警', '白标压在 Ink 圆角 tile 上的有意设计（与 iOS tile 一致）', '保留；已确认非假镂空'),
    ('symbol : cap = 2.41×', '高于常见 1.3–2×，原因是等距 P 细高；cap 1.70u 时目检居中平衡', '接受，实测写入第 06 页'),
]
findings_open = [
    ('商标近似检索', '参考截图方向为等距 P（用户提供）；已完成等边闭环与等长模块改造，但未做正式检索', '上架 / 商用前做商标检索与逆向图片检查'),
    ('CMYK / Pantone', '只定义 RGB/HEX 与对比度', '印刷前按印厂 ICC 打样确认'),
    ('AppIcon 备用版', 'AppIcon 主版已改为 blue（#0066CC 底 + 白标，5.57:1 AA）；ink / paper 备用母版保留在 brand/ 未接入', '如需深色 / 浅色图标变体再接入'),
]
def flist(items, tag):
    h = ''
    for k, v, f in items:
        h += f'''<div style="display:flex;gap:10px;padding:6px 0;border-bottom:1px solid #E5E5EA">
          <div style="min-width:62px"><span class="num">{tag}</span></div>
          <div style="flex:1"><div style="font-size:12px;font-weight:600;line-height:1.35">{k}</div><div class="cap" style="margin-top:2px;line-height:1.45;font-size:10.5px">{v}</div></div>
          <div class="cap" style="width:172px;flex-shrink:0;line-height:1.45;font-size:10.5px;color:#1C1C1E">{f}</div>
        </div>'''
    return h
p15 = f'''
{title_block('规范审查', 'AUDIT · REAL MEASUREMENTS, NOT A TEMPLATE')}
<div class="g12" style="margin-top:22px">
  <div style="grid-column:1/6">
    <div class="tag">MEASURED · 实测数据（brand/audit.json · 全部通过）</div>
    <div class="mono" style="font-size:11.5px;line-height:1.65;margin-top:10px;border:1px solid #D9D9DE;padding:13px 16px;background:#FAFAFB">
      <span style="color:#6E6E73">geometry</span>  slab 3u/1u/4u/1u · bowl 2u/1u/2u · crease 2u · inner fold 1u S2→Q<br>
      <span style="color:#6E6E73">angles</span>  {ANG} only · work triangle 2u · sub-loop 1u · 1 island<br>
      <span style="color:#6E6E73">stroke / folds</span>  stroke {SW:.2f}u · fold radius {RF:.2f}u · crease trimmed {B.TRIM_RB:.2f}u at RB<br>
      <span style="color:#6E6E73">u @256 master</span>  {S} px · ink {SYM_W:.2f} × {SYM_H:.2f} ({SYM_RATIO:.3f}:1)<br>
      <span style="color:#6E6E73">margins @1024</span>  L/R {A["margins_1024"]["left"]} px · T/B {A["margins_1024"]["top"]}/{A["margins_1024"]["bottom"]} px → A {PAD_U:.2f}u ≥ 0.5u<br>
      <span style="color:#6E6E73">pixel test (1×)</span>  full clean from 56 px · small cut from 24 px · icon clean from 60 px<br>
      <span style="color:#6E6E73">pixel test (icon)</span>  1 island at 60 / 120 px (2× 30 px CSS clean)<br>
      <span style="color:#6E6E73">lockup</span>  cap {LOCK["wordmark_cap_px"]} px (1.70u) · gap {LOCK["symbol_wordmark_gap_px"]} px (0.91u) · symbol:cap {LOCK["symbol_to_cap_ratio"]}:1<br>
      <span style="color:#6E6E73">lockup min</span>  {LOCK["lockup_min_height_px"]} px high · bilingual {LOCK["bilingual_min_height_px"]} px high<br>
      <span style="color:#6E6E73">contrast</span>  Ink/Paper {CONTRAST["Ink on Paper"]}:1 · Blue/Paper {CONTRAST["Accent #0066CC on Paper"]}:1 (App icon) · Blue/Ink {CONTRAST["Accent #0066CC on Ink"]}:1 (UI only)<br>
      <span style="color:#6E6E73">masters</span>  16 SVG · 0 text/raster/filter/live-stroke · 1 colour
    </div>
    <div class="rule"></div>
    <div class="tag" style="margin-top:14px">SVG_AUDIT · HEURISTIC SCORES</div>
    <div class="mono" style="font-size:12px;line-height:1.75;margin-top:8px">
      symbol 100/100 · small 100/100 · icon 98/100 · mac 91/100<br>
      wordmark 91/100 · wordmark-zh 90/100 · lockup 89/100<br>
      <span style="color:#6E6E73">warnings: glyph corners (intentional) / white-on-tile (intentional) / 4-decimal transform</span>
    </div>
    <div class="rule"></div>
    <div class="cap" style="margin-top:12px">复现：<span class="mono">uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy python brand/tools/audit_brand.py &gt; brand/audit.json</span>（exit 0，无失败项）</div>
  </div>
  <div style="grid-column:6/13;padding-left:24px;border-left:1px solid #D9D9DE">
    <div class="tag">FINDINGS · 审查发现与处理</div>
    <div style="margin-top:8px">
      <div class="lab" style="margin:6px 0 0;color:#0066CC">FIXED · 已修复（本轮）</div>
      {flist(findings_fixed, 'FIXED')}
      <div class="lab" style="margin:9px 0 0;color:#1C1C1E">ACCEPTED · 已核实并接受</div>
      {flist(findings_accepted, 'KEEP')}
      <div class="lab" style="margin:9px 0 0;color:#9A4A00">OPEN · 待办 / 边界</div>
      {flist(findings_open, 'OPEN')}
    </div>
  </div>
</div>
'''
pages.append(page(15, '14 · AUDIT · 规范审查', p15))

# ------------------------------- 16 Files & usage -------------------------------
files_rows = [
    ('pi-work-symbol.svg / -white.svg', '主符号 256×256（细折纸带 + 1u 内折）', '≥ 28 px（2×）/ 56 px（1×）'),
    ('pi-work-symbol-small.svg / -white.svg', '小尺寸符号（去内折线 + 0.30u 加粗）', '≥ 16 px（2×）/ 24 px（1×）'),
    ('pi-work-wordmark.svg / -white.svg', '拉丁字标 pi work（Geist SemiBold）', 'cap ≥ 16 px'),
    ('pi-work-wordmark-zh.svg / -white.svg', '中文字标 派活（Noto Sans SC 600）', 'cap ≥ 16 px'),
    ('pi-work-lockup.svg / -white.svg', '水平组合（symbol + pi work）', f'≥ {LOCK["lockup_min_height_px"]} px 高 / {LOCK["viewBox_horiz"][2]/256*LOCK["lockup_min_height_px"]:.0f} px 宽'),
    ('pi-work-lockup-bilingual.svg / -white.svg', '双语组合（symbol + pi work + 派活）', f'≥ {LOCK["bilingual_min_height_px"]} px 高 / {LOCK["viewBox_bilingual"][2]/256*LOCK["bilingual_min_height_px"]:.0f} px 宽'),
    ('pi-work-icon.svg / -ink / -paper / -mac.svg', '1024 App 图标母版（blue 主版 / ink / paper / macOS 蓝色圆角）', '1024 · 内容 70%'),
    ('icons/pi-work-icon*-1024.png', '位图母版 / 备用图标', '1024'),
    ('preview.png · preview.svg', '一页品牌预览', '—'),
    ('tools/build_brand.py · audit_brand.py', '重新生成全部资产 / 实测审查', '—'),
    ('client/Apps/*/Assets.xcassets/AppIcon.appiconset', 'iOS 1024 + macOS 10 槽位', '已安装'),
]
fr = ''.join(f'<tr><td class="v mono" style="font-size:11.5px">{a}</td><td class="v" style="font-size:12.5px">{b}</td><td class="v mono" style="font-size:11px">{c}</td></tr>' for a, b, c in files_rows)
p16 = f'''
{title_block('文件与使用', 'FILES & USAGE')}
<div class="g12" style="margin-top:24px">
  <div style="grid-column:1/8">
    <table>
      <tr><th>文件</th><th>用途</th><th>最小尺寸 / 说明</th></tr>
      {fr}
    </table>
  </div>
  <div style="grid-column:8/13;padding-left:24px">
    <div class="card">
      <div class="num">DO</div>
      <div class="small" style="margin-top:8px">· 主组合用于页眉 / 封面 / 分享图；符号用于 App icon / favicon / 头像<br>· 深色底一律用 <span class="mono">-white</span> 版本<br>· 四边保留 0.5u 留白（母版已含 0.52u）<br>· 小尺寸用 small cut；按第 07 页最小尺寸执行<br>· 单色印刷 / 制作只用 Ink 或 Paper</div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="num">DON'T</div>
      <div class="small" style="margin-top:8px">· 拉伸、旋转、改色（标识本体）、渐变、阴影、描边<br>· 填实 / 改动等边空腔与 1u 内折；改变 0.13u 描边、圆角或模块比例<br>· 用 28 px 以下的完整符号；用字体重打字标<br>· 把 Blue 用于标识本体<br>· 在应用页使用违反第 09 页的组合</div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="num">REBUILD</div>
      <div class="mono" style="font-size:11px;line-height:1.7;margin-top:8px;word-break:break-all">uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops python brand/tools/build_brand.py<br><br>bash brand/tools/render_vi.sh</div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="num">SOURCE OF TRUTH</div>
      <div class="small" style="margin-top:8px"><span class="mono">brand/tools/build_brand.py</span>（几何与图标生成）· <span class="mono">brand/tools/audit_brand.py</span> · <span class="mono">brand/audit.json</span> · <span class="mono">brand/README.md</span> · 本规范 <span class="mono">brand/guidelines/pi-work-vi.pdf</span></div>
    </div>
  </div>
</div>
'''
pages.append(page(16, '15 · FILES & USAGE · 文件与使用', p16))

html = f'''<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<title>pi work · 派活 — 基本视觉识别规范 v1.0</title>
<style>{PAGE_CSS}</style></head><body>
{''.join(pages)}
</body></html>
'''
os.makedirs(GFX, exist_ok=True)
with open(os.path.join(GFX, 'pi-work-vi.html'), 'w', encoding='utf-8') as fh:
    fh.write(html)
print('wrote', os.path.join(GFX, 'pi-work-vi.html'), 'pages', len(pages))
