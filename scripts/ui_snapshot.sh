#!/usr/bin/env bash
# Visual feedback loop for coding agents: launch the real app on a booted iPhone
# Simulator against the deterministic fixture and capture light / dark / dark-busy PNGs.
# Usage:
#   scripts/ui_snapshot.sh            # build + install + capture
#   scripts/ui_snapshot.sh --no-build # reuse /tmp/pi-ui-shots-dd build
# Output dir: /tmp/pi-ui-shots/<stamp>/ (open PNGs with the agent read tool).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NO_BUILD=0
[ "${1:-}" = "--no-build" ] && NO_BUILD=1
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${PI_UI_SHOT_DIR:-/tmp/pi-ui-shots/$STAMP}"
DERIVED="${PI_UI_SHOT_DERIVED:-/tmp/pi-ui-shots-dd}"
mkdir -p "$OUT"

# Pixel assertions read the palette from the single source of truth (G8 keeps
# Color+DS.swift and DESIGN.md in sync); a stale hex is rejected explicitly.
COLOR_DS="$ROOT/client/Apps/Shared/DesignSystem/Tokens/Color+DS.swift"
LIGHT_BG_HEX="$(python3 -c 'import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"static let background = PiColorPair\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)", t); print(m.group(1))' "$COLOR_DS")"
DARK_BG_HEX="$(python3 -c 'import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"static let background = PiColorPair\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)", t); print(m.group(2))' "$COLOR_DS")"
OLD_DARK_BG_HEX="1C1C1E 2C2C2E 242426"

SIM_ID="${PI_SIM_ID:-$(xcrun simctl list devices booted 2>/dev/null | grep -E 'iPhone.*\(Booted\)' | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1 || true)}"
if [ -z "$SIM_ID" ]; then
  xcrun simctl boot 'iPhone 17 Pro' >/dev/null 2>&1 || true
  xcrun simctl bootstatus 'iPhone 17 Pro' -b >/dev/null 2>&1 || true
  SIM_ID="$(xcrun simctl list devices booted 2>/dev/null | grep -E 'iPhone.*\(Booted\)' | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1 || true)"
fi
if [ -z "$SIM_ID" ]; then
  echo "FAIL: no booted iPhone Simulator (set PI_SIM_ID)" >&2
  exit 1
fi

if [ "$NO_BUILD" -eq 0 ]; then
  (cd client && xcodegen generate >"$OUT/xcodegen.log" 2>&1)
  xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-iOS \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build \
    >"$OUT/build.log" 2>&1 || { tail -30 "$OUT/build.log" >&2; exit 1; }
fi
APP="$DERIVED/Build/Products/Debug-iphonesimulator/PiApp.app"
if [ ! -d "$APP" ]; then
  echo "FAIL: app not built at $APP (drop --no-build or set PI_UI_SHOT_DERIVED)" >&2
  exit 1
fi
if lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "FAIL: ports 8137/8138 are in use (stale fixture)" >&2
  exit 1
fi

FIXTURE_PID=""
cleanup() {
  if [ -n "$FIXTURE_PID" ]; then
    kill "$FIXTURE_PID" 2>/dev/null || true
    wait "$FIXTURE_PID" 2>/dev/null || true
  fi
  xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true
  xcrun simctl ui "$SIM_ID" appearance light >/dev/null 2>&1 || true
}
trap cleanup EXIT

python3 scripts/native_fixture.py --state-file "$OUT/fixture-state.json" >"$OUT/fixture.log" 2>&1 &
FIXTURE_PID=$!
for _ in $(seq 1 80); do
  [ -f "$OUT/fixture-state.json" ] && curl --noproxy "*" -fsS -m 1 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1 && break
  sleep 0.25
done
if ! curl --noproxy "*" -fsS -m 2 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1; then
  echo "FAIL: fixture did not start (see $OUT/fixture.log)" >&2
  tail -20 "$OUT/fixture.log" >&2
  exit 1
fi

TOKEN="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$OUT/fixture-state.json")"
SID="01a20000-0000-7000-8000-000000000001"
xcrun simctl install "$SIM_ID" "$APP"
xcrun simctl ui "$SIM_ID" appearance light >/dev/null 2>&1 || true
xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true

launch() {
  SIMCTL_CHILD_PI_E2E_BASE_URL="http://127.0.0.1:8137" \
  SIMCTL_CHILD_PI_E2E_TOKEN="$TOKEN" \
  SIMCTL_CHILD_PI_E2E_DEEPLINK="piapp://session/$SID" \
  xcrun simctl launch "$SIM_ID" com.wangke.pi.app >/dev/null
}

launch
sleep 4
xcrun simctl io "$SIM_ID" screenshot "$OUT/light.png" >/dev/null 2>&1
python3 scripts/gates/check_ui_pixels.py "$OUT/light.png" "$LIGHT_BG_HEX"
xcrun simctl ui "$SIM_ID" appearance dark >/dev/null 2>&1
sleep 2
xcrun simctl io "$SIM_ID" screenshot "$OUT/dark.png" >/dev/null 2>&1
python3 scripts/gates/check_ui_pixels.py "$OUT/dark.png" "$DARK_BG_HEX" $OLD_DARK_BG_HEX
curl --noproxy "*" -fsS -m 2 -X POST -H 'Content-Type: application/json' \
  --data '{"idle":false}' http://127.0.0.1:8138/__control/set >/dev/null 2>&1 || true
sleep 3
xcrun simctl io "$SIM_ID" screenshot "$OUT/dark_busy.png" >/dev/null 2>&1
curl --noproxy "*" -fsS -m 2 -X POST -H 'Content-Type: application/json' \
  --data '{"idle":true}' http://127.0.0.1:8138/__control/set >/dev/null 2>&1 || true

# Markdown review: heading / inline formatting / list / table / quote.
export SIMCTL_CHILD_PI_E2E_NOTES_JSON='[{"id":"note-md-review","role":"note","customType":"other-note","text":"## 标题样式\n\n这是一段用于审查排版的正文，包含 **粗体**、*斜体*、`inline code` 链接。\n\n- 列表项一：保持克制\n- 列表项二：留白充足\n\n| 模块 | 内容 | 状态 |\n| --- | --- | --- |\n| 数据库 | schema-guardian native-qa-gate | 用户目录只读检查 |\n| 延迟 | 12ms | 正常 |\n| 吞吐 | 1.2k/s | 稳定 |\n\n> 引用：保持轻量、克制，不堆叠装饰。"}]'
xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true
xcrun simctl ui "$SIM_ID" appearance light >/dev/null 2>&1 || true
launch
sleep 4
xcrun simctl io "$SIM_ID" screenshot "$OUT/markdown_light.png" >/dev/null 2>&1
xcrun simctl ui "$SIM_ID" appearance dark >/dev/null 2>&1
sleep 2
xcrun simctl io "$SIM_ID" screenshot "$OUT/markdown_dark.png" >/dev/null 2>&1
unset SIMCTL_CHILD_PI_E2E_NOTES_JSON

# Autoloop workbench section: cards → idle (recent decisions) → readonly → hub failure.
# The fixture hub starts empty, so every state is seeded through the control plane and
# given one 5s hub poll plus one 2s workbench poll to land. The launch deep link brings
# the last Home section into view.
READONLY_TOKEN="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["readonlyDeviceToken"])' "$OUT/fixture-state.json")"
python3 - "$OUT" <<'PY'
import json, sys, time
from pathlib import Path

out = Path(sys.argv[1])
now = time.time()


def iso(hours_ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - hours_ago * 3600))


def card(cid, title, text="", options=(), recommend=None, rule=""):
    return {"id": cid, "version": 1, "kind": "ask", "state": "open", "title": title,
            "text": text, "options": list(options), "recommend": recommend, "rule": rule,
            "lane": "", "tags": [], "createdAt": iso(0.1), "decidedAt": None,
            "closedAt": None, "choice": None, "answer": None, "by": None}


spending = {"today": {"rounds": 7, "tokens": 1200, "cached": 0, "cost": 0.4213,
                      "missingTokens": 0, "missingCost": 0}}
# Step 2: `result` is the outcome line of a recent row; the sixth entry stays behind
# the "更多" expand row (five shown by default). Rule `e2e` is the fixture ledger's
# demo-line rule (Step 2 WP3): those rows carry the business-line name and link.
recent = [
    dict(card(70, "自动关闭：库存同步失败已重试 3 次", rule="stock.sync"),
         state="closed", by="系统", closedAt=iso(0.2),
         result="重试 3 次仍失败，已转人工处理并在群内通知"),
    dict(card(69, "周五促销改价：全场 8 折", options=["同意", "拒绝"], recommend=0,
              rule="e2e"), state="decided", by="本人", choice=0, decidedAt=iso(1.5),
         result="已按「同意」改价，19:00 生效"),
    dict(card(68, "补一句说明：客户回访话术", rule="cs.script"),
         state="decided", by="本人", decidedAt=iso(3), result="话术已发到客户回访群"),
    dict(card(67, "自动关闭：发票识别置信度低，已转人工", rule="invoice.ocr"),
         state="closed", by="系统", closedAt=iso(5)),
    dict(card(66, "夜间批量发布：是否继续", options=["继续", "停止"], recommend=0,
              rule="release.night"), state="decided", by="本人", choice=0, decidedAt=iso(20),
         result="已继续：0.1.12 (118) 发布成功，appcast 已更新"),
    dict(card(65, "第六条：收在「更多」后面", rule="e2e.overflow"),
         state="closed", by="系统", closedAt=iso(30)),
]
states = {
    "cards": {"cards": [
        card(71, "发票识别失败，是否跳过这张凭证继续记账？",
             "供应商 **上海暖熹文具** 的发票金额识别置信度低。\n\n- 已重试 2 次\n- 影响：12 月第 14 号凭证",
             ["跳过这张，继续", "停下来等我处理"], recommend=0, rule="invoice.unknown-vendor"),
        card(72, "补一句备注", "这项需要你写一句说明。", rule="e2e"),
    ], "recent": recent[:1],
        "totals": {"running": 1, "queued": 2, "doneToday": 7, "attention": 2},
        "spending": spending},
    "idle": {"cards": [], "recent": recent,
             "totals": {"running": 0, "queued": 0, "doneToday": 7, "attention": 0},
             "spending": spending},
    "fail": {"fail": "auth"},
    "clear": {"fail": None},
}
for name, body in states.items():
    (out / f"autoloop-{name}.json").write_text(json.dumps(body, ensure_ascii=False))
PY
autoloop_seed() {
  curl --noproxy "*" -fsS -m 2 -X POST -H 'Content-Type: application/json' \
    --data @"$OUT/autoloop-$1.json" http://127.0.0.1:8138/__control/autoloop >/dev/null
}
launch_workbench() {
  SIMCTL_CHILD_PI_E2E_BASE_URL="http://127.0.0.1:8137" \
  SIMCTL_CHILD_PI_E2E_TOKEN="$1" \
  SIMCTL_CHILD_PI_E2E_DEEPLINK="piapp://autoloop" \
  xcrun simctl launch "$SIM_ID" com.wangke.pi.app >/dev/null
}
shot() { # <name> <expected background hex> [rejected hexes...]
  local name="$1"
  xcrun simctl io "$SIM_ID" screenshot "$OUT/$name.png" >/dev/null 2>&1
  shift
  python3 scripts/gates/check_ui_pixels.py "$OUT/$name.png" "$@"
}
set_appearance() { xcrun simctl ui "$SIM_ID" appearance "$1" >/dev/null 2>&1 || true; }

# The viewer polls the hub every 5s, so a seed needs one poll to land *before* the
# app launches: the launch deep link scrolls at once, and while the section is still
# short the list cannot scroll far enough to show it.
autoloop_state() { # <seed-name> <token> <shot-name>
  xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true
  autoloop_seed "$1"
  sleep 6
  launch_workbench "$2"
  sleep 5
  set_appearance light
  sleep 2
  shot "${3}_light" "$LIGHT_BG_HEX"
  set_appearance dark
  sleep 2
  shot "${3}_dark" "$DARK_BG_HEX" $OLD_DARK_BG_HEX
}
autoloop_state cards "$TOKEN" autoloop_cards
autoloop_state idle "$TOKEN" autoloop_idle
autoloop_state cards "$READONLY_TOKEN" autoloop_readonly
autoloop_seed fail
sleep 8
shot autoloop_banner_dark "$DARK_BG_HEX" $OLD_DARK_BG_HEX
autoloop_seed clear

# Step 2 WP1a: the business-line detail with its goals block. `PI_E2E_START_ROUTE=ledgerLine`
# opens the demo line directly; the goals belong to the fixture ledger, so nothing to seed.
xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true
SIMCTL_CHILD_PI_E2E_BASE_URL="http://127.0.0.1:8137" \
SIMCTL_CHILD_PI_E2E_TOKEN="$TOKEN" \
SIMCTL_CHILD_PI_E2E_START_ROUTE="ledgerLine" \
  xcrun simctl launch "$SIM_ID" com.wangke.pi.app >/dev/null
sleep 6
set_appearance light
sleep 2
shot ledger_line_light "$LIGHT_BG_HEX"
set_appearance dark
sleep 2
shot ledger_line_dark "$DARK_BG_HEX" $OLD_DARK_BG_HEX

echo "UI snapshots: $OUT"
ls -1 "$OUT"/light.png "$OUT"/dark.png "$OUT"/dark_busy.png "$OUT"/markdown_light.png "$OUT"/markdown_dark.png \
  "$OUT"/autoloop_cards_light.png "$OUT"/autoloop_cards_dark.png "$OUT"/autoloop_idle_light.png \
  "$OUT"/autoloop_idle_dark.png "$OUT"/autoloop_readonly_light.png "$OUT"/autoloop_readonly_dark.png \
  "$OUT"/autoloop_banner_dark.png "$OUT"/ledger_line_light.png "$OUT"/ledger_line_dark.png
