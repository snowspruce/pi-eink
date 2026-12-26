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

echo "UI snapshots: $OUT"
ls -1 "$OUT"/light.png "$OUT"/dark.png "$OUT"/dark_busy.png "$OUT"/markdown_light.png "$OUT"/markdown_dark.png
