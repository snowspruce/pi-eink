#!/usr/bin/env bash
# Screen-level visual regression gallery: Home search-empty/error, Pair, Model picker,
# Queue sheet and Settings sheet in dark + light. Reuses /tmp/pi-ui-shots-dd build.
# Usage: scripts/ui_screen_gallery.sh [--no-build]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NO_BUILD=0
[ "${1:-}" = "--no-build" ] && NO_BUILD=1
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${PI_UI_GALLERY_DIR:-/tmp/pi-ui-gallery/$STAMP}"
DERIVED="${PI_UI_SHOT_DERIVED:-/tmp/pi-ui-shots-dd}"
mkdir -p "$OUT"

SIM_ID="${PI_SIM_ID:-$(xcrun simctl list devices booted 2>/dev/null | grep -E 'iPhone.*\(Booted\)' | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1 || true)}"
if [ -z "$SIM_ID" ]; then
  xcrun simctl boot 'iPhone 17 Pro' >/dev/null 2>&1 || true
  xcrun simctl bootstatus 'iPhone 17 Pro' -b >/dev/null 2>&1 || true
  SIM_ID="$(xcrun simctl list devices booted 2>/dev/null | grep -E 'iPhone.*\(Booted\)' | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1 || true)"
fi
[ -n "$SIM_ID" ] || { echo "FAIL: no booted iPhone Simulator" >&2; exit 1; }

if [ "$NO_BUILD" -eq 0 ]; then
  (cd client && xcodegen generate >"$OUT/xcodegen.log" 2>&1)
  xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-iOS \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build \
    >"$OUT/build.log" 2>&1 || { tail -30 "$OUT/build.log" >&2; exit 1; }
fi
APP="$DERIVED/Build/Products/Debug-iphonesimulator/PiApp.app"
[ -d "$APP" ] || { echo "FAIL: app not built at $APP" >&2; exit 1; }
if lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "FAIL: ports 8137/8138 are in use" >&2; exit 1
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

python3 scripts/native_fixture.py --device-baseline --state-file "$OUT/fixture-state.json" >"$OUT/fixture.log" 2>&1 &
FIXTURE_PID=$!
for _ in $(seq 1 80); do
  [ -f "$OUT/fixture-state.json" ] && curl --noproxy "*" -fsS -m 1 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1 && break
  sleep 0.25
done
if ! curl --noproxy "*" -fsS -m 2 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1; then
  echo "FAIL: fixture did not start" >&2; tail -20 "$OUT/fixture.log" >&2; exit 1
fi
TOKEN="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$OUT/fixture-state.json")"
SID="01a20000-0000-7000-8000-000000000001"
xcrun simctl install "$SIM_ID" "$APP"

shoot() {
  local name="$1"; shift
  xcrun simctl terminate "$SIM_ID" com.wangke.pi.app >/dev/null 2>&1 || true
  xcrun simctl ui "$SIM_ID" appearance light >/dev/null 2>&1 || true
  env "$@" \
    SIMCTL_CHILD_PI_E2E_BASE_URL="${BASE_URL:-http://127.0.0.1:8137}" \
    SIMCTL_CHILD_PI_E2E_TOKEN="${TOKEN_VAL:-$TOKEN}" \
    xcrun simctl launch "$SIM_ID" com.wangke.pi.app >/dev/null
  sleep 4
  xcrun simctl io "$SIM_ID" screenshot "$OUT/${name}_light.png" >/dev/null 2>&1
  xcrun simctl ui "$SIM_ID" appearance dark >/dev/null 2>&1
  sleep 2
  xcrun simctl io "$SIM_ID" screenshot "$OUT/${name}_dark.png" >/dev/null 2>&1
}

shoot home
shoot model_picker SIMCTL_CHILD_PI_E2E_DEEPLINK="piapp://session/$SID" SIMCTL_CHILD_PI_E2E_OPEN_SHEET=model
shoot queue SIMCTL_CHILD_PI_E2E_DEEPLINK="piapp://session/$SID" SIMCTL_CHILD_PI_E2E_OPEN_SHEET=queue
shoot settings SIMCTL_CHILD_PI_E2E_DEEPLINK="piapp://session/$SID" SIMCTL_CHILD_PI_E2E_OPEN_SHEET=settings
shoot pair SIMCTL_CHILD_PI_E2E_FORCE_PAIR=1
shoot home_search_empty SIMCTL_CHILD_PI_E2E_HOME_QUERY=zzzz-no-such-project
TOKEN_VAL=dummy BASE_URL=http://127.0.0.1:9 shoot home_error

echo "Screen gallery: $OUT"
ls -1 "$OUT"/*_light.png "$OUT"/*_dark.png
