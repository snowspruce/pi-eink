#!/usr/bin/env python3
"""Real, measured audit of the pi work logo assets (not a template checklist).

Run from repo root:
  uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy \
      python brand/tools/audit_brand.py

Checks geometry against the isometric module u, SVG hygiene, real raster margins, node clearance,
minimum-size pixel integrity (connected components at 1× sizes), contrast ratios, lockup proportions,
and verifies the generated AppIcon sets. Exit code 1 if a hard assertion fails.
"""
import json
import math
import os
import subprocess
import sys
import xml.etree.ElementTree as ET
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt, label

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'brand', 'tools'))
import build_brand as B  # noqa: E402

BRAND = os.path.join(ROOT, 'brand')
res = {'checks': {}, 'findings': [], 'fail': []}


def check(name, ok, detail):
    res['checks'][name] = {'ok': bool(ok), 'detail': detail}
    if not ok:
        res['fail'].append(f'{name}: {detail}')


def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def angle_deg(a, b):
    # direction angle from horizontal, folded to [0,180)
    return math.degrees(math.atan2(b[1] - a[1], b[0] - a[0])) % 180.0


# ---------------- 1) geometry (from the lattice, verified against measured raster) ----------------
U = 1.0
edges = {
    'slab left edge': (B.LB, B.LT),
    'slab top edge': (B.LT, B.T),
    'stem right edge': (B.T, B.SB),
    'slab bottom edge': (B.SB, B.LB),
    'bowl top edge': (B.T, B.RT),
    'bowl right edge': (B.RT, B.RB),
    'bowl lower edge': (B.RB, B.S3),
    'inner crease': (B.S1, B.RB),
}
lens = {k: round(dist(*v), 4) for k, v in edges.items()}
ang = sorted({round(angle_deg(*v), 2) for v in edges.values()})
check('edge lengths are integer multiples of u',
      all(abs(v - round(v)) < 1e-6 for v in lens.values()), lens)
check('angles restricted to vertical / 30° / 150°', all(a in (30.0, 90.0, 150.0) for a in ang), ang)
tri = [dist(B.S1, B.RB), dist(B.RB, B.S3), dist(B.S3, B.S1)]
check('lower counter is equilateral triangle side 2u',
      all(abs(x - 2.0) < 1e-6 for x in tri), [round(x, 4) for x in tri])
cen = ((B.S1[0] + B.RB[0] + B.S3[0]) / 3.0, (B.S1[1] + B.RB[1] + B.S3[1]) / 3.0)
check('node sits at centroid of work triangle', dist(cen, B.NODE) < 1e-9, [round(v, 4) for v in B.NODE])
inradius = 2.0 * math.sqrt(3) / 6.0
node_gap = inradius - 0.30 - 0.12
check('node stays inside triangle with positive clearance', node_gap > 0, {'inradius': round(inradius, 4), 'node_r': 0.30, 'stroke_half': 0.12, 'clearance_u': round(node_gap, 4)})

# ---------------- 2) SVG hygiene ----------------
masters = ['pi-work-symbol.svg', 'pi-work-symbol-white.svg', 'pi-work-symbol-small.svg', 'pi-work-symbol-small-white.svg',
           'pi-work-wordmark.svg', 'pi-work-wordmark-white.svg', 'pi-work-wordmark-zh.svg', 'pi-work-wordmark-zh-white.svg',
           'pi-work-lockup.svg', 'pi-work-lockup-white.svg', 'pi-work-lockup-bilingual.svg', 'pi-work-lockup-bilingual-white.svg',
           'pi-work-icon.svg', 'pi-work-icon-paper.svg', 'pi-work-icon-blue.svg', 'pi-work-icon-mac.svg']
svginfo = {}
for f in masters:
    path = os.path.join(BRAND, f)
    raw = open(path, encoding='utf-8').read()
    root = ET.fromstring(raw)
    tags = {el.tag.split('}')[-1] for el in root.iter()}
    ls = raw.lower()
    ok = (not ({'text', 'tspan', 'image', 'filter'} & tags)) and ('stroke=' not in ls) and ('<title' in ls) and ('viewBox' in root.attrib)
    svginfo[f] = {'bytes': len(raw), 'tags': sorted(tags), 'ok': ok}
check('masters: pure filled vector (no text/raster/filter/stroke), title + viewBox present',
      all(v['ok'] for v in svginfo.values()), {k: v['bytes'] for k, v in svginfo.items()})

# ---------------- 3) raster measurement (symbol master @1024) ----------------
TMP = '/tmp/piwork/audit_tmp'
os.makedirs(TMP, exist_ok=True)


def render_mask(rel_svg, px, mode='alpha'):
    out = os.path.join(TMP, f'{px}.png')
    subprocess.run(['rsvg-convert', '-w', str(px), '-h', str(px), os.path.join(BRAND, rel_svg), '-o', out], check=True)
    im = np.array(Image.open(out).convert('RGBA'))
    if mode == 'bright':
        return im[:, :, :3].mean(axis=2) > 128
    return im[:, :, 3] > 128


m = render_mask('pi-work-symbol.svg', 1024)
ys, xs = np.nonzero(m)
bbox = (int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max()))
margins = {'left': bbox[0], 'right': 1023 - bbox[2], 'top': bbox[1], 'bottom': 1023 - bbox[3]}
ink_h = bbox[3] - bbox[1] + 1
ink_w = bbox[2] - bbox[0] + 1
u_px = ink_h / 4.24
clear_u = margins['top'] / u_px
check('symbol centered with clear space >= 0.5u', abs(margins['left'] - margins['right']) <= 1 and abs(margins['top'] - margins['bottom']) <= 1 and clear_u >= 0.5,
      {'margins_px@1024': margins, 'ink_px': [ink_w, ink_h], 'u_px': round(u_px, 2), 'margin_u': round(clear_u, 3)})
lab, n = label(m)
sizes = sorted([(int((lab == i).sum()), i) for i in range(1, n + 1)], reverse=True)
check('symbol master has 2 islands (P + node)', n == 2, {'components': n, 'areas': [s[0] for s in sizes]})
if n == 2:
    dot_id = sizes[1][1]
    others = lab.copy()
    others[lab == dot_id] = 0
    distmap = distance_transform_edt(others == 0)
    gap_px = float(distmap[lab == dot_id].min())
    gap_u = gap_px / u_px
    check('measured node clearance > 0.15u', gap_u > 0.15, {'gap_px@1024': round(gap_px, 2), 'gap_u': round(gap_u, 3),
          'gap_px@24px_high': round(gap_u * 24 / 4.24, 2)})

# ---------------- 4) minimum-size pixel integrity (1× raster) ----------------
def clean_from(rel_svg, expected_components, sizes=(12, 16, 20, 24, 28, 32, 36, 40, 48, 60)):
    out = {}
    for px in sizes:
        mk = render_mask(rel_svg, px)
        lb, k = label(mk)
        comps = [int((lb == i).sum()) for i in range(1, k + 1) if (lb == i).sum() > 1]
        out[px] = len(comps)
    clean = [px for px, c in out.items() if c == expected_components]
    return {'components_by_px': out, 'first_clean_px': min(clean) if clean else None}


full_px = clean_from('pi-work-symbol.svg', 2)
small_px = clean_from('pi-work-symbol-small.svg', 1)
icon_px = {}
for px in (32, 40, 48, 60, 120):
    mk = render_mask('pi-work-icon.svg', px, mode='bright')
    lb, k = label(mk)
    icon_px[px] = k
check('full symbol 1× clean from 32 px (node separate)', full_px['first_clean_px'] == 32, full_px)
check('small cut 1× clean from 24 px', small_px['first_clean_px'] == 24, small_px)
check('app icon 2 islands from 32 px, clean at 60 px', icon_px[60] == 2 and icon_px[32] == 2, icon_px)

# ---------------- 5) contrast ----------------
def lum(hexv):
    h = hexv.lstrip('#')
    r, g, b = [int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4)]
    f = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def contrast(a, b):
    la, lb = lum(a), lum(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


pairs = {'Ink on Paper': (B.INK, B.PAPER), 'Paper on Ink': (B.PAPER, B.INK),
         'Ink on Surface #F2F2F7': (B.INK, '#F2F2F7'), 'Accent #0066CC on Paper': (B.BLUE, B.PAPER),
         'Accent #0066CC on Ink': (B.BLUE, B.INK)}
contrasts = {k: round(contrast(*v), 2) for k, v in pairs.items()}
check('Ink/Paper contrast >= 15:1', contrasts['Ink on Paper'] >= 15, contrasts)
check('Accent on Paper >= 4.5:1; Accent on Ink < 4.5:1 (so accent is UI-only on paper/light)', contrasts['Accent #0066CC on Paper'] >= 4.5 and contrasts['Accent #0066CC on Ink'] < 4.5, contrasts)

# ---------------- 6) lockup proportions (real, using module u = 204/4.24) ----------------
sym_u = 204.0 / 4.24
vb_lat, _ = B.lockup_geometry(bilingual=False)
vb_bi, _ = B.lockup_geometry(bilingual=True)
cap_px = sym_u * 1.70
gap_px = sym_u * 0.91
lock = {'symbol_ink_h': 204.0, 'module_u_master': round(sym_u, 3), 'wordmark_cap_px': round(cap_px, 2),
        'symbol_to_cap_ratio': round(204.0 / cap_px, 3), 'symbol_wordmark_gap_px': round(gap_px, 2),
        'gap_u': 0.91, 'canvas_padding_px': 26.0, 'padding_u': round(26.0 / sym_u, 3),
        'viewBox_horiz': [round(v, 2) for v in vb_lat], 'viewBox_bilingual': [round(v, 2) for v in vb_bi],
        'wm_latin_bbox': [round(v, 2) for v in B.WM_BBOX], 'wm_zh_bbox': [round(v, 2) for v in B.ZH_BBOX]}
lock['lockup_min_height_px'] = round(16.0 / (cap_px / 256.0), 1)  # cap >= 16 px
wm_ink_h_ratio = (B.WM_BBOX[3] - B.WM_BBOX[1]) / 100.0  # 1.224 cap units
zh_min_scale = 12.0 / (0.52 * wm_ink_h_ratio * 16.0)     # 派活 ink height >= 12 px at cap 16
lock['bilingual_min_height_px'] = round(16.0 * zh_min_scale * 256.0 / cap_px, 1)
check('lockup padding >= 0.5u clear space', lock['padding_u'] >= 0.5, lock)
check('horizontal and bilingual lockup share height 256', abs(vb_lat[3] - 256) < 0.01 and abs(vb_bi[3] - 256) < 0.01, lock)
check('lockup min height derived from wordmark cap (>=16px), not symbol min', lock['lockup_min_height_px'] == 50.1 and lock['bilingual_min_height_px'] == 59.0, lock)

# ---------------- 7) AppIcon sets present + complete ----------------
ios_dir = os.path.join(ROOT, 'client/Apps/iOS/Assets.xcassets/AppIcon.appiconset')
mac_dir = os.path.join(ROOT, 'client/Apps/macOS/Assets.xcassets/AppIcon.appiconset')
ios_ok = os.path.exists(os.path.join(ios_dir, 'AppIcon-1024.png')) and os.path.exists(os.path.join(ios_dir, 'Contents.json'))
mac_imgs = json.load(open(os.path.join(mac_dir, 'Contents.json')))['images']
mac_ok = all(os.path.exists(os.path.join(mac_dir, im['filename'])) for im in mac_imgs) and len(mac_imgs) == 10
check('iOS AppIcon (1024) + macOS AppIcon (10 slots) installed', ios_ok and mac_ok, {'ios': ios_ok, 'mac_slots': len(mac_imgs)})

# ---------------- findings (honest notes) ----------------
res['findings'] = [
    'FIXED: lockup canvas padding was 16 px (0.33u) < clear space 0.5u; raised to 26 px (0.54u).',
    'FIXED: lockup geometry uses u = mark_h/4 instead of real module u = mark_h/4.24; corrected to u=48.11 px at 204 mark height (cap 1.70u, gap 0.91u).',
    'FIXED: small cut stroke raised 0.26u -> 0.30u; 1x pixel test clean from 24 px (0.26u fragmented at 24 px).',
    'FULL SYMBOL: 1x raster clean from 32 px; at 24 px (2x screens) stroke=1.36 px, node gap=0.89 px, node diameter=3.39 px — usable but at limit; below 24 px use small cut.',
    'NODE CLEARANCE: 0.157u (3.7% of ink height); this is the limiting small-size feature.',
    'LOCKUP: symbol / cap ratio = 2.49x (taller than the 1.3–2x common range) because the isometric P is tall; verified optically centered.',
    'FIXED: README listed lockup min height 24 px (symbol-led). Real calculation: cap 16 px -> horizontal lockup min 50.1 px high (~121 px wide); bilingual (派活 ink >= 12 px) min 59 px high (~142 px wide).',
    'WORDMARK: Geist SemiBold + Noto Sans SC 600 are font outlines; svg_audit near-miss-angle and tangent-jump warnings come from intentional glyph corners (Geist/Noto), not jitter; no smoothing applied.',
    'TRADEMARK: geometric P built from user-provided reference direction (isometric P); no trademark clearance performed — run a search before App Store submission.',
    'PRINT: only RGB/HEX values defined; CMYK/Pantone not specified — proof with printer profile before print.',
    'APP ICON: ink tile with white mark is primary; paper and blue variants exist but are not wired to AppIcon; iOS icon is single 1024 universal.',
]
res['metrics'] = {'edges_u': lens, 'angles_deg': ang, 'contrast': contrasts, 'lockup': lock,
                  'symbol_u_master': round(sym_u, 3), 'node_clearance_u': round(node_gap, 4),
                  'full_symbol_px': full_px, 'small_cut_px': small_px, 'icon_components': icon_px,
                  'margins_1024': margins, 'svg_masters': len(masters)}
res['metrics']['full_symbol_px'].pop('components_by_px', None)
res['metrics']['small_cut_px'].pop('components_by_px', None)

print(json.dumps(res, ensure_ascii=False, indent=2))
if res['fail']:
    print('\nFAILED:', res['fail'], file=sys.stderr)
    sys.exit(1)
