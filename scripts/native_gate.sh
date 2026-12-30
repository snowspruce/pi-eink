#!/usr/bin/env bash
# Machine-provable gates for the native client MVP (G0-G3, G6-G8).
# G4 (public reverse-tunnel edge) was retired on 2026-12-30 when the SSH
# reverse tunnel was removed in favor of E2EE pairing; scripts/gates/g4_tunnel.py
# remains an optional self-hosted edge check via PI_GATE_TUNNEL_HOST.
# G5 (manual device/IME/accessibility/store) is intentionally not claimed here.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOGDIR="${PI_GATE_LOGDIR:-/tmp/pi-native-gate-logs/$STAMP}"
mkdir -p "$LOGDIR"
STATE="/tmp/pi-native-gate-state.json"
FIXTURE_PID=""
cleanup() {
  if [ -n "$FIXTURE_PID" ]; then
    # The fixture spawns the viewer as a child; killing only the parent can leave the
    # viewer holding :8137 and poisoning the next run's readiness probe.
    pkill -P "$FIXTURE_PID" 2>/dev/null || true
    kill "$FIXTURE_PID" 2>/dev/null || true
    wait "$FIXTURE_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

step() { printf '\n=== %s ===\n' "$1"; }
run_logged() {
  local name="$1"; shift
  if "$@" >"$LOGDIR/$name.log" 2>&1; then
    echo "PASS $name"
  else
    echo "FAIL $name (see $LOGDIR/$name.log)" >&2
    tail -40 "$LOGDIR/$name.log" >&2
    exit 1
  fi
}

step "G0: existing regression + static checks + Swift package + iOS/macOS builds"
(cd viewer && python3 -m unittest discover -p "test_*.py" >"$LOGDIR/g0_viewer_tests.log" 2>&1) || {
  echo "FAIL g0_viewer_tests" >&2; tail -40 "$LOGDIR/g0_viewer_tests.log" >&2; exit 1; }
tail -3 "$LOGDIR/g0_viewer_tests.log" | head -2
run_logged g0_ruff ruff check viewer/
for plist in client/Apps/iOS/Info.plist client/Apps/macOS/Info.plist; do
  scheme="$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$plist" 2>/dev/null || true)"
  [ "$scheme" = "piapp" ] || { echo "FAIL: $plist missing piapp URL scheme" >&2; exit 1; }
done
ios_bg="$(plutil -extract UIBackgroundModes.0 raw client/Apps/iOS/Info.plist 2>/dev/null || true)"
[ "$ios_bg" = "fetch" ] || { echo "FAIL: iOS Info.plist missing UIBackgroundModes fetch" >&2; exit 1; }
bg_id="$(plutil -extract BGTaskSchedulerPermittedIdentifiers.0 raw client/Apps/iOS/Info.plist 2>/dev/null || true)"
[ "$bg_id" = "com.wangke.pi.app.refresh" ] || { echo "FAIL: iOS Info.plist missing BGTask identifier" >&2; exit 1; }
echo "PASS g0_plist_capabilities"
# App Store privacy readiness: privacy manifest + localized purpose strings.
PRIV=client/Apps/Shared/PrivacyInfo.xcprivacy
plutil -lint "$PRIV" >/dev/null || { echo "FAIL: PrivacyInfo.xcprivacy invalid plist" >&2; exit 1; }
[ "$(plutil -extract NSPrivacyTracking raw "$PRIV" 2>/dev/null || true)" = "false" ] \
  || { echo "FAIL: PrivacyInfo.xcprivacy must declare NSPrivacyTracking=false" >&2; exit 1; }
[ "$(plutil -extract NSPrivacyAccessedAPITypes.0.NSPrivacyAccessedAPIType raw "$PRIV" 2>/dev/null || true)" \
  = "NSPrivacyAccessedAPICategoryUserDefaults" ] \
  || { echo "FAIL: PrivacyInfo.xcprivacy missing UserDefaults required-reason entry" >&2; exit 1; }
for loc in en zh-Hans; do
  strings="client/Apps/Shared/$loc.lproj/InfoPlist.strings"
  plutil -lint "$strings" >/dev/null || { echo "FAIL: $strings invalid" >&2; exit 1; }
  for key in CFBundleDisplayName NSCameraUsageDescription NSPhotoLibraryUsageDescription NSLocalNetworkUsageDescription; do
    [ -n "$(plutil -extract "$key" raw "$strings" 2>/dev/null || true)" ] \
      || { echo "FAIL: $strings missing $key" >&2; exit 1; }
  done
done
[ -n "$(plutil -extract NSLocalNetworkUsageDescription raw client/Apps/iOS/Info.plist 2>/dev/null || true)" ] \
  || { echo "FAIL: iOS Info.plist missing NSLocalNetworkUsageDescription" >&2; exit 1; }
echo "PASS g0_privacy_manifest"
run_logged g0_pikit_swift_test bash -c 'cd client/PiKit && swift test'
(cd client && xcodegen generate >"$LOGDIR/g0_xcodegen.log" 2>&1) || {
  echo "FAIL g0_xcodegen" >&2; tail -20 "$LOGDIR/g0_xcodegen.log" >&2; exit 1; }
run_logged g0_build_ios xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
  -derivedDataPath /tmp/pi-native-gate-dd-ios CODE_SIGNING_ALLOWED=NO build
run_logged g0_build_macos xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-macOS \
  -destination 'platform=macOS' -derivedDataPath /tmp/pi-native-gate-dd-mac \
  CODE_SIGNING_ALLOWED=NO build
IOS_APP=/tmp/pi-native-gate-dd-ios/Build/Products/Debug-iphonesimulator/PiApp.app
MAC_APP=/tmp/pi-native-gate-dd-mac/Build/Products/Debug/PiApp.app/Contents/Resources
[ -f "$IOS_APP/PrivacyInfo.xcprivacy" ] || { echo "FAIL: iOS bundle missing PrivacyInfo.xcprivacy" >&2; exit 1; }
[ -f "$MAC_APP/PrivacyInfo.xcprivacy" ] || { echo "FAIL: macOS bundle missing PrivacyInfo.xcprivacy" >&2; exit 1; }
for loc in en zh-Hans; do
  [ -f "$IOS_APP/$loc.lproj/InfoPlist.strings" ] || { echo "FAIL: iOS bundle missing $loc.lproj/InfoPlist.strings" >&2; exit 1; }
  [ -f "$MAC_APP/$loc.lproj/InfoPlist.strings" ] || { echo "FAIL: macOS bundle missing $loc.lproj/InfoPlist.strings" >&2; exit 1; }
done
echo "PASS g0_privacy_bundles"

step "start deterministic fixture (real viewer :8137 + fake bridge/control :8138)"
# A foreign fixture on the ports would satisfy the readiness probe below and quietly
# hijack this run; two concurrent gates also kill each other's fixture mid-G3
# (seen 2026-12-26: 4 XCUITest cases failed with Connection refused :8138).
if lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "FAIL ports 8137/8138 already in use — another gate or fixture is running" >&2
  lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >&2
  exit 2
fi
rm -f "$STATE"
python3 scripts/native_fixture.py --state-file "$STATE" >"$LOGDIR/fixture.log" 2>&1 &
FIXTURE_PID=$!
for _ in $(seq 1 80); do
  [ -f "$STATE" ] && curl --noproxy "*" -fsS -m 1 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1 && break
  sleep 0.25
done
if ! curl --noproxy "*" -fsS -m 2 http://127.0.0.1:8137/api/v1/health >/dev/null 2>&1; then
  echo "FAIL fixture start (see $LOGDIR/fixture.log)" >&2
  tail -40 "$LOGDIR/fixture.log" >&2
  exit 1
fi
echo "fixture ready"

step "G8: design system guard (DESIGN.md / frozen DesignSystem components / no ad-hoc styles)"
run_logged g8_design_system python3 scripts/gates/g8_design_system.py
grep -E "G8 OK" "$LOGDIR/g8_design_system.log"

step "G1: API black-box contract against real viewer + fake bridge"
run_logged g1_api_e2e python3 scripts/gates/g1_api_e2e.py --state-file "$STATE"
grep -E "G1 OK" "$LOGDIR/g1_api_e2e.log"

step "G2: PiKit cross-process integration (real HTTP/SSE, no URLProtocol)"
python3 - <<'PY' > "$LOGDIR/g2_env.sh"
import json
s=json.load(open("/tmp/pi-native-gate-state.json"))
for k,v in {"BASE_URL":s["baseURL"],"TOKEN":s["token"],"SESSION":s["sessionId"],"CONTROL_URL":s["bridgeURL"],"PROJECT_ROOT":s.get("projectRoot",""),"EXTRA_ROOT":s.get("extraRoot",""),"SESSION2":s.get("sessionId2",""),"TEMP_SESSION":s.get("tempSessionId","")}.items():
    print("export PIKIT_E2E_%s='%s'" % (k, v))
PY
# shellcheck disable=SC1091
source "$LOGDIR/g2_env.sh"
run_logged g2_pikit_integration bash -c 'cd client/PiKit && swift test'
grep -E "Executed [0-9]+ tests" "$LOGDIR/g2_pikit_integration.log" | tail -1

step "G3: iOS Simulator XCUITest end-to-end"
GATE_SIM="${PI_GATE_SIM:-iPhone 17 Pro}"
xcrun simctl boot "$GATE_SIM" >/dev/null 2>&1 || true
# reset fixture state before UI run
curl -fsS -m 3 -X POST http://127.0.0.1:8138/__control/reset >/dev/null
run_logged g3_ui xcodebuild test -project client/PiApp.xcodeproj -scheme PiApp-iOS \
  -destination "platform=iOS Simulator,name=$GATE_SIM,OS=26.5" \
  -derivedDataPath /tmp/pi-native-gate-dd-ui \
  -only-testing:PiAppUITests CODE_SIGNING_ALLOWED=NO
grep -E "Test Suite '.*' (passed|failed)|Executed [0-9]+ tests" "$LOGDIR/g3_ui.log" | tail -4

step "G6: real pi process + real eink-bridge extension end-to-end"
run_logged g6_real_bridge python3 scripts/gates/g6_real_bridge.py
grep -E "G6 OK" "$LOGDIR/g6_real_bridge.log"

step "G7: macOS desktop shell (logic harness + live menu/split-view/focus probe)"
run_logged g7_macos_desktop python3 scripts/gates/g7_macos_desktop.py
grep -E "G7 OK" "$LOGDIR/g7_macos_desktop.log"

step "ALL GATES GREEN"
echo "logs: $LOGDIR"
