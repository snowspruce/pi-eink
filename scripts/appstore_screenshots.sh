#!/usr/bin/env bash
# Capture App Store screenshots from the deterministic fixture on 6.9" iPhone and
# 13" iPad simulators (zh-Hans + en-US, light appearance).
#
# Output: build/appstore/screenshots/<iphone69|ipad13>/<zh|en>/0X-<screen>.png
# Requires: simulator runtime with iPhone 17 Pro Max + iPad Pro 13-inch (M5)
# (override PI_APPSTORE_IPHONE / PI_APPSTORE_IPAD with other installed device names),
# fixture ports 8137/8138 free.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DERIVED="${PI_APPSTORE_DD:-/tmp/pi-appstore-dd}"
OUT="${PI_APPSTORE_OUT:-$ROOT/build/appstore/screenshots}"
IPHONE="${PI_APPSTORE_IPHONE:-iPhone 17 Pro Max}"
IPAD="${PI_APPSTORE_IPAD:-iPad Pro 13-inch (M5)}"
TOKEN="$(printf 'a%.0s' $(seq 1 32))"
SID="01a20000-0000-7000-8000-000000000001"
mkdir -p "$OUT"

if lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "FAIL: ports 8137/8138 already in use (stop the other fixture first)" >&2
  exit 1
fi

BUILD_LOG="$OUT/build.log"
BUILD_ARGS=(-project client/PiApp.xcodeproj -scheme PiApp-iOS
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED"
  CODE_SIGNING_ALLOWED=NO build)
if ! xcodebuild "${BUILD_ARGS[@]}" >"$BUILD_LOG" 2>&1; then
  tail -20 "$BUILD_LOG" >&2
  exit 1
fi
APP="$DERIVED/Build/Products/Debug-iphonesimulator/PiApp.app"
[ -d "$APP" ] || { echo "FAIL: app not built at $APP" >&2; exit 1; }

STATE="$(mktemp -t pi-appstore-fixture)"
FIXTURE_PID=""
cleanup() {
  if [ -n "$FIXTURE_PID" ]; then
    pkill -P "$FIXTURE_PID" 2>/dev/null || true
    kill "$FIXTURE_PID" 2>/dev/null || true
  fi
  rm -f "$STATE"
}
trap cleanup EXIT
python3 scripts/native_fixture.py --state-file "$STATE" >"$OUT/fixture.log" 2>&1 &
FIXTURE_PID=$!
for _ in $(seq 1 80); do
  [ -f "$STATE" ] && curl --noproxy "*" -fsS -m 1 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1 && break
  sleep 0.25
done
if ! curl --noproxy "*" -fsS -m 2 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1; then
  echo "FAIL fixture" >&2
  cat "$OUT/fixture.log" >&2
  exit 1
fi

device_id() {
  xcrun simctl list devices available | grep -F "$1 (" | head -1 \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}'
}

shoot_device() {
  local name="$1" key="$2" sim
  sim="$(device_id "$name")"
  if [ -z "$sim" ]; then
    echo "SKIP $name (simulator not installed)"
    return
  fi
  echo "== $name ($sim)"
  xcrun simctl boot "$sim" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$sim" -b >/dev/null 2>&1 || true
  xcrun simctl ui "$sim" appearance light >/dev/null 2>&1 || true
  xcrun simctl install "$sim" "$APP"
  local lang apple_lang locale dir shot
  for lang in zh en; do
    if [ "$lang" = "zh" ]; then apple_lang="zh-Hans"; locale="zh_CN"; else apple_lang="en"; locale="en_US"; fi
    dir="$OUT/$key/$lang"
    mkdir -p "$dir"
    if [ "$lang" = "zh" ]; then
      rows='[{"type":"message","id":"shot-u1","timestamp":1700000001000,"message":{"role":"user","content":[{"type":"text","text":"帮我检查这次归档构建为什么失败"}]}},{"type":"message","id":"shot-a1","timestamp":1700000002000,"message":{"role":"assistant","content":[{"type":"text","text":"已定位：**归档步骤缺少签名配置**。我补好了 `ExportOptions.plist`，并重新跑了构建。\n\n- 归档：通过\n- 导出 IPA：通过"}]}}]'
      cmd='ls -la /tmp/e2e'; reason='检查构建产物'
    else
      rows='[{"type":"message","id":"shot-u1","timestamp":1700000001000,"message":{"role":"user","content":[{"type":"text","text":"Why did the archive build fail?"}]}},{"type":"message","id":"shot-a1","timestamp":1700000002000,"message":{"role":"assistant","content":[{"type":"text","text":"Found it: **the archive step was missing signing settings**. I fixed `ExportOptions.plist` and re-ran the build.\n\n- Archive: passed\n- IPA export: passed"}]}}]'
      cmd='ls -la /tmp/e2e'; reason='Review build artifacts'
    fi
    curl --noproxy "*" -fsS -m 3 -X POST -H 'Content-Type: application/json' \
      --data "{\"replaceRows\":${rows},\"approval\":{\"command\":\"${cmd}\",\"reason\":\"${reason}\"},\"idle\":true,\"phase\":\"idle\",\"context\":{\"tokens\":42000,\"window\":200000,\"percent\":21}}" \
      http://127.0.0.1:8138/__control/set >/dev/null
    for shot in 01-home 02-session 03-settings 04-execution; do
      xcrun simctl terminate "$sim" com.wangke.pi.app >/dev/null 2>&1 || true
      if [ "$shot" = "04-execution" ]; then
        curl --noproxy "*" -fsS -m 3 -X POST -H 'Content-Type: application/json' \
          --data '{"replaceRows":null}' http://127.0.0.1:8138/__control/set >/dev/null
      fi
      local extra=()
      if [ "$shot" != "01-home" ]; then
        extra+=("SIMCTL_CHILD_PI_E2E_DEEPLINK=piapp://session/$SID")
      fi
      if [ "$shot" = "03-settings" ]; then
        extra+=("SIMCTL_CHILD_PI_E2E_OPEN_SHEET=settings")
      elif [ "$shot" = "04-execution" ]; then
        extra+=("SIMCTL_CHILD_PI_E2E_OPEN_SHEET=execution")
      fi
      env SIMCTL_CHILD_PI_E2E_BASE_URL="http://127.0.0.1:8137" \
          SIMCTL_CHILD_PI_E2E_TOKEN="$TOKEN" \
          SIMCTL_CHILD_PI_E2E_SETTINGS_HOOK=1 \
          ${extra[@]+"${extra[@]}"} \
        xcrun simctl launch "$sim" com.wangke.pi.app \
          -AppleLanguages "($apple_lang)" -AppleLocale "$locale" >/dev/null || {
            echo "FAIL: simctl launch failed for $key/$lang/$shot" >&2; exit 1; }
      sleep 4
      xcrun simctl io "$sim" screenshot "$dir/$shot.png" >/dev/null 2>&1
      sips -g pixelWidth -g pixelHeight "$dir/$shot.png" 2>/dev/null \
        | awk -v f="$key/$lang/$shot" '/pixelWidth/{w=$2}/pixelHeight/{h=$2}END{printf "  %-32s %sx%s\n", f, w, h}'
    done
  done
  xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
}

shoot_device "$IPHONE" iphone69
shoot_device "$IPAD" ipad13
echo "App Store screenshots: $OUT"
