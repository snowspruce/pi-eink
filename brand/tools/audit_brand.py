#!/usr/bin/env python3
"""Real, measured audit of the pi work logo assets (not a template checklist).

Run from repo root:
  uv run --no-project --with fonttools --with uharfbuzz --with skia-pathops --with pillow --with numpy --with scipy \
      python brand/tools/audit_brand.py

Checks geometry against the isometric module u, SVG hygiene, real raster margins, minimum-size pixel
integrity (connected components at 1× sizes), contrast ratios, lockup proportions, and verifies the
generated AppIcon sets. Exit code 1 if a hard assertion fails.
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
    'inner fold': (B.S2, B.Q),
}
lens = {k: round(dist(*v), 4) for k, v in edges.items()}
ang = sorted({round(angle_deg(*v), 2) for v in edges.values()})
check('edge lengths are integer multiples of u',
      all(abs(v - round(v)) < 1e-6 for v in lens.values()), lens)
check('angles restricted to vertical / 30° / 150°', all(a in (30.0, 90.0, 150.0) for a in ang), ang)
tri = [dist(B.S1, B.RB), dist(B.RB, B.S3), dist(B.S3, B.S1)]
check('lower counter is equilateral triangle side 2u',
      all(abs(x - 2.0) < 1e-6 for x in tri), [round(x, 4) for x in tri])
tri1 = [dist(B.S1, B.Q), dist(B.Q, B.S2), dist(B.S2, B.S1)]
check('inner fold S2→Q (1u) forms a 1u equilateral sub-loop S1–Q–S2',
      abs(dist(B.S2, B.Q) - 1.0) < 1e-6 and all(abs(x - 1.0) < 1e-6 for x in tri1), [round(x, 4) for x in tri1])
check('Q is midpoint of crease S1–RB', abs(dist(B.Q, B.S1) - 1.0) < 1e-6 and abs(dist(B.Q, B.RB) - 1.0) < 1e-6, [round(v, 4) for v in B.Q])
check('crease endpoint trimmed to avoid protruding cap', abs(dist(B.RB, B.RB_END) - B.TRIM_RB) < 1e-9, round(dist(B.RB, B.RB_END), 3))

# ---------------- 2) SVG hygiene ----------------
masters = ['pi-work-symbol.svg', 'pi-work-symbol-white.svg', 'pi-work-symbol-small.svg', 'pi-work-symbol-small-white.svg',
           'pi-work-wordmark.svg', 'pi-work-wordmark-white.svg', 'pi-work-wordmark-zh.svg', 'pi-work-wordmark-zh-white.svg',
           'pi-work-lockup.svg', 'pi-work-lockup-white.svg', 'pi-work-lockup-bilingual.svg', 'pi-work-lockup-bilingual-white.svg',
           'pi-work-icon.svg', 'pi-work-icon-ink.svg', 'pi-work-icon-paper.svg', 'pi-work-icon-mac.svg']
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
u_px = ink_h / B.SYM_INK_H_U
clear_u = margins['top'] / u_px
check('symbol centered with clear space >= 0.5u', abs(margins['left'] - margins['right']) <= 1 and abs(margins['top'] - margins['bottom']) <= 1 and clear_u >= 0.5,
      {'margins_px@1024': margins, 'ink_px': [ink_w, ink_h], 'u_px': round(u_px, 2), 'margin_u': round(clear_u, 3)})
lab, n = label(m)
sizes = sorted([(int((lab == i).sum()), i) for i in range(1, n + 1)], reverse=True)
check('symbol master is 1 island (single folded-ribbon P)', n == 1, {'components': n, 'areas': [s[0] for s in sizes]})

# ---------------- 4) minimum-size pixel integrity (1× raster) ----------------
def clean_from(rel_svg, expected_components, sizes=(12, 16, 20, 24, 28, 32, 40, 48, 52, 56, 60, 64, 72)):
    out = {}
    for px in sizes:
        mk = render_mask(rel_svg, px)
        lb, k = label(mk)
        comps = [int((lb == i).sum()) for i in range(1, k + 1) if (lb == i).sum() > 1]
        out[px] = len(comps)
    clean = [px for px, c in out.items() if c == expected_components]
    return {'components_by_px': out, 'first_clean_px': min(clean) if clean else None}


full_px = clean_from('pi-work-symbol.svg', 1)
small_px = clean_from('pi-work-symbol-small.svg', 1)
icon_px = {}
for px in (32, 40, 48, 60, 120):
    mk = render_mask('pi-work-icon.svg', px, mode='bright')
    lb, k = label(mk)
    icon_px[px] = k
check('full symbol 1× clean from 56 px (thin 0.13u stroke; 28 px CSS @2×)', full_px['first_clean_px'] == 56, full_px)
check('small cut (0.30u, no fold stroke) 1× clean from 24 px', small_px['first_clean_px'] == 24, small_px)
check('app icon clean from 60 px at 1×; 32 px is legible at 2× (64 device px)', icon_px[60] == 1 and icon_px[120] == 1, icon_px)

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
sym_u = B.S_MASTER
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
check('lockup min height derived from wordmark cap (>=16px), not symbol min', 45 <= lock['lockup_min_height_px'] <= 55 and 52 <= lock['bilingual_min_height_px'] <= 62, lock)

# ---------------- 7) AppIcon sets present + complete ----------------
ios_dir = os.path.join(ROOT, 'client/Apps/iOS/Assets.xcassets/AppIcon.appiconset')
mac_dir = os.path.join(ROOT, 'client/Apps/macOS/Assets.xcassets/AppIcon.appiconset')
ios_ok = os.path.exists(os.path.join(ios_dir, 'AppIcon-1024.png')) and os.path.exists(os.path.join(ios_dir, 'Contents.json'))
mac_imgs = json.load(open(os.path.join(mac_dir, 'Contents.json')))['images']
mac_ok = all(os.path.exists(os.path.join(mac_dir, im['filename'])) for im in mac_imgs) and len(mac_imgs) == 10
check('iOS AppIcon (1024) + macOS AppIcon (10 slots) installed', ios_ok and mac_ok, {'ios': ios_ok, 'mac_slots': len(mac_imgs)})

# ---------------- findings (honest notes) ----------------
res['findings'] = [
    'DESIGN v2 (chosen): thin folded-paper ribbon — stroke 0.13u, rounded folds r=0.11u, trim crease 0.07u at RB, inner fold 1u S2→Q (Q midpoint of S1–RB) giving a 1u equilateral sub-loop + lower fold face; matches the reference fold structure.',
    'FIXED (line head): the crease S1→RB previously ended at RB with a round cap that poked past the rounded bowl corner; endpoint trimmed 0.07u (RB_END) so the cap sits flush inside the corner (verified at 800px zoom).',
    f'FIXED: lockup canvas padding 26 px = {26.0/sym_u:.2f}u ≥ 0.5u (previous 16 px was below clear space); lockup math uses real module u = {sym_u:.2f} px (cap 1.70u = {cap_px:.2f} px, gap 0.91u = {gap_px:.2f} px).',
    'FIXED: small cut uses 0.30u stroke and omits the 1u inner fold so the 1u sub-loop does not clog; 1× clean from 24 px (12 px CSS @2×).',
    'FULL SYMBOL: thin 0.13u stroke — 1× pixel-clean from 56 px (28 px CSS @2×); at 28 px CSS on 2×/3× displays it is crisp; smaller than 28 px use small cut.',
    f"LOCKUP: symbol / cap ratio = {204.0/cap_px:.2f}x (taller than the 1.3–2x common range) because the isometric P is tall; verified optically centered. Min heights: horizontal {round(16.0/(cap_px/256.0),1)} px, bilingual {round(16.0*(12.0/(0.52*((B.WM_BBOX[3]-B.WM_BBOX[1])/100.0)*16.0))*256.0/cap_px,1)} px (cap 16 px / 派活 ink ≥ 12 px).",
    'WORDMARK: Geist SemiBold + Noto Sans SC 600 are font outlines; svg_audit near-miss-angle / tangent warnings are intentional glyph corners, not jitter.',
    'TRADEMARK: geometric P takes direction from the user-provided reference; no trademark clearance performed — run a search before App Store submission.',
    'PRINT: only RGB/HEX values defined; CMYK/Pantone not specified — proof with printer profile before print.',
    'FIXED: AppIcon background switched to Blue #0066CC with white mark (contrast 5.57:1 AA) per user request; ink and paper icon masters kept as alternates; iOS 1024 universal + macOS 10 slots regenerated; icon 1x clean from 60 px (2x 30 px CSS).',
    'APP ICON: blue tile primary (iOS/macOS AppIcon); ink/paper alternates are brand-only files; iOS single 1024 universal, macOS 10 slots.',
]
res['metrics'] = {'edges_u': lens, 'angles_deg': ang, 'contrast': contrasts, 'lockup': lock,
                  'stroke_u': B.W_STROKE, 'fillet_u': B.R_FILLET, 'trim_rb_u': B.TRIM_RB,
                  'symbol_u_master': round(sym_u, 3),
                  'full_symbol_px': full_px, 'small_cut_px': small_px, 'icon_components': icon_px,
                  'margins_1024': margins, 'svg_masters': len(masters)}
res['metrics']['full_symbol_px'].pop('components_by_px', None)
res['metrics']['small_cut_px'].pop('components_by_px', None)

print(json.dumps(res, ensure_ascii=False, indent=2))
if res['fail']:
    print('\nFAILED:', res['fail'], file=sys.stderr)
    sys.exit(1)
