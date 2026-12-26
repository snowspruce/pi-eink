#!/usr/bin/env python3
"""Concept test: pi work P drawn on the isometric dot lattice.

Same folded-paper geometry as brand/tools/build_brand.py (slab + bowl + crease + 1u inner fold),
but every stroke is a row of dots on the 0.25u isometric lattice (R/L axes at 30° / 150°,
V = R + L vertical). Every node of the mark lands on a lattice point; 65 dots in total.

Run: python3 brand/concepts/dot-matrix/build_dot_matrix.py
Requires rsvg-convert for PNG preview.
"""
import math
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
INK = '#1C1C1E'
PAPER = '#FFFFFF'
BLUE = '#0066CC'
SURFACE = '#F2F2F7'

SQ3 = math.sqrt(3)
R = (SQ3 / 2, 0.5)      # 30° down-right
L = (-SQ3 / 2, 0.5)     # 30° down-left
T = (SQ3 / 2, 0.0)      # apex top

STEP = 0.25             # dot pitch in module u
DOT_D = 0.16            # dot diameter in module u
INK_H = 204.0           # ink height in the 256 master

# nodes in (a, b) lattice units: p = T + a*R + b*L
N = {
    'T': (0, 0), 'LT': (0, 1), 'LB': (3, 4), 'SB': (4, 4),
    'S1': (1, 1), 'S2': (2, 2), 'S3': (3, 3),
    'RT': (2, 0), 'RB': (3, 1), 'Q': (2, 1),
}
SEGS = [
    ('LT', 'T'), ('T', 'SB'), ('SB', 'LB'), ('LB', 'LT'),   # slab
    ('T', 'RT'), ('RT', 'RB'), ('RB', 'S3'),                 # bowl
    ('S1', 'RB'),                                            # crease 2u
    ('S2', 'Q'),                                             # inner fold 1u
]


def lattice_points():
    pts = set()
    for a_name, b_name in SEGS:
        a0, b0 = N[a_name]
        a1, b1 = N[b_name]
        va, vb = a1 - a0, b1 - b0
        sx = va * R[0] + vb * L[0]
        sy = va * R[1] + vb * L[1]
        n = round(math.hypot(sx, sy) / STEP)
        for k in range(n + 1):
            t = k / n
            pts.add((round((a0 + va * t) / STEP), round((b0 + vb * t) / STEP)))
    return pts


def uv(a, b):
    a *= STEP
    b *= STEP
    return (T[0] + a * R[0] + b * L[0], T[1] + a * R[1] + b * L[1])


def dot_centers():
    return [uv(a, b) for a, b in sorted(lattice_points())]


def layout(size, target_h):
    """Return (scale S, ox, oy, centers) mapping u coords into a size×size canvas, ink centered."""
    r = DOT_D / 2.0
    cs = dot_centers()
    minx = min(x for x, y in cs) - r
    maxx = max(x for x, y in cs) + r
    miny = min(y for x, y in cs) - r
    maxy = max(y for x, y in cs) + r
    w_u = maxx - minx
    h_u = maxy - miny
    S = target_h / h_u
    mx = (size - w_u * S) / 2.0
    my = (size - target_h) / 2.0
    placed = [(mx + (x - minx) * S, my + (y - miny) * S) for x, y in cs]
    return S, placed, (w_u * S, h_u * S, len(cs))


def circles(placed, S, color):
    r = DOT_D / 2.0 * S
    return ''.join(f'<circle cx="{x:.2f}" cy="{y:.2f}" r="{r:.2f}"/>' for x, y in placed)


def symbol_svg(color=INK, bg=None, size=256, target_h=INK_H, title='pi work dot-matrix symbol (concept)'):
    S, placed, _ = layout(size, target_h)
    bgr = f'<rect width="{size}" height="{size}" fill="{bg}"/>' if bg else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}">'
            f'<title>{title}</title>{bgr}<g fill="{color}">{circles(placed, S, color)}</g></svg>\n')


def appicon_svg(size=1024):
    S, placed, _ = layout(size, 0.70 * size)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}">'
            f'<title>pi work dot-matrix app icon (concept)</title>'
            f'<rect width="{size}" height="{size}" fill="{BLUE}"/>'
            f'<g fill="{PAPER}">{circles(placed, S, PAPER)}</g></svg>\n')


def preview_svg():
    W, H = 1600, 1000
    p = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}">',
         f'<rect width="{W}" height="{H}" fill="{SURFACE}"/>']
    # header
    p.append(f'<text x="48" y="68" font-family="Helvetica Neue, Helvetica, Arial" font-size="30" font-weight="700" fill="{INK}">DOT-MATRIX P</text>')
    p.append(f'<text x="48" y="98" font-family="Helvetica Neue, Helvetica, Arial" font-size="16" fill="#6B6B70">pi work · 派活 — folded-paper P on a 0.25u isometric dot lattice · 65 dots · Ø 0.16u</text>')
    # big card
    p.append(f'<rect x="48" y="124" width="760" height="800" rx="24" fill="{PAPER}"/>')
    S, placed, _ = layout(760, 580)
    p.append(f'<g fill="{INK}" transform="translate(48 124)">{circles(placed, S, INK)}</g>')
    p.append(f'<text x="80" y="888" font-family="Helvetica Neue, Helvetica, Arial" font-size="15" fill="#6B6B70">Symbol · Ink #1C1C1E on Paper #FFFFFF · 135.2 × 204 px @ 256 master</text>')
    # app icon card
    p.append(f'<rect x="832" y="124" width="352" height="340" rx="24" fill="{BLUE}"/>')
    Si, pl_i, _ = layout(1024, 0.70 * 1024)
    # render at 236 px box centered in card
    box = 236.0
    sc = box / 1024.0
    p.append(f'<g fill="{PAPER}" transform="translate({832 + (352 - box) / 2:.1f} {124 + 22:.1f}) scale({sc:.4f})">'
             f'{circles(pl_i, Si, PAPER)}</g>')
    p.append(f'<text x="860" y="440" font-family="Helvetica Neue, Helvetica, Arial" font-size="14" fill="#FFFFFF" opacity="0.9">AppIcon · Blue #0066CC / Paper</text>')
    # reversed card
    p.append(f'<rect x="1200" y="124" width="352" height="340" rx="24" fill="{INK}"/>')
    p.append(f'<g fill="{PAPER}" transform="translate({1200 + (352 - box) / 2:.1f} {124 + 22:.1f}) scale({sc:.4f})">'
             f'{circles(pl_i, Si, PAPER)}</g>')
    p.append(f'<text x="1228" y="440" font-family="Helvetica Neue, Helvetica, Arial" font-size="14" fill="#FFFFFF" opacity="0.9">Reversed · Paper on Ink #1C1C1E</text>')
    # size ladder card
    p.append(f'<rect x="832" y="484" width="720" height="440" rx="24" fill="{PAPER}"/>')
    p.append(f'<text x="864" y="528" font-family="Helvetica Neue, Helvetica, Arial" font-size="15" font-weight="600" fill="{INK}">SIZE LADDER</text>')
    sizes = [128, 96, 64, 48, 32, 24, 16]
    x = 878
    base = 800
    for sz in sizes:
        Sx, plx, _ = layout(256, INK_H)
        sc = sz / INK_H
        wbox = 256 * sc
        hbox = 256 * sc
        # align ink bottoms roughly at base: ink starts at y=26*sc, ends (230)*sc
        ty = base - 230 * sc
        tx = x - 26 * sc
        p.append(f'<g fill="{INK}" transform="translate({tx:.2f} {ty:.2f}) scale({sc:.5f})">{circles(plx, Sx, INK)}</g>')
        p.append(f'<text x="{x + (sz * 0.666) / 2:.1f}" y="846" text-anchor="middle" font-family="Helvetica Neue, Helvetica, Arial" font-size="13" fill="#6B6B70">{sz}</text>')
        x += sz * 0.67 + 44
    p.append(f'<text x="864" y="888" font-family="Helvetica Neue, Helvetica, Arial" font-size="14" fill="#6B6B70">Holds as a dot matrix from ~48 px up; 24–32 px softens but stays readable.</text>')
    p.append(f'<text x="864" y="908" font-family="Helvetica Neue, Helvetica, Arial" font-size="14" fill="#6B6B70">Below 24 px use the solid small cut.</text>')
    p.append('</svg>')
    return '\n'.join(p) + '\n'


def main():
    write = lambda name, text: open(os.path.join(HERE, name), 'w', encoding='utf-8').write(text)
    write('pi-work-dot-symbol.svg', symbol_svg())
    write('pi-work-dot-appicon.svg', appicon_svg())
    write('preview.svg', preview_svg())
    subprocess.run(['rsvg-convert', '-w', '1600', os.path.join(HERE, 'preview.svg'), '-o', os.path.join(HERE, 'preview.png')], check=True)
    print('dots:', len(dot_centers()), '| files written to', HERE)


if __name__ == '__main__':
    main()
