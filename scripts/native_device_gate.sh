#!/usr/bin/env bash
# G5a: automated physical-iPhone UI gate against the deterministic fixture over LAN.
# Requires a connected, trusted, Developer-Mode iPhone and same-LAN Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

STAMP="$(date +%Y%m%d-%H%M%S)"
LOGDIR="${PI_DEVICE_GATE_LOGDIR:-/tmp/pi-native-device-logs/$STAMP}"
mkdir -p "$LOGDIR"

DEVICE_ID="${PI_DEVICE_ID:-}"
if [ -z "$DEVICE_ID" ]; then
  DEVICE_ID="$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && $0 !~ /simulated/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F-]{25,}$/) {print $i; exit}}')"
fi
if [ -z "$DEVICE_ID" ]; then
  echo "FAIL: no connected physical device (set PI_DEVICE_ID)" >&2
  exit 1
fi
LAN_HOST="${PI_E2E_LAN_HOST:-$(scutil --get LocalHostName).local}"
STATE="/tmp/pi-native-device-state.json"
FIXTURE_PID=""
cleanup() {
  if [ -n "$FIXTURE_PID" ]; then
    kill "$FIXTURE_PID" 2>/dev/null || true
    wait "$FIXTURE_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "device=$DEVICE_ID lan_host=$LAN_HOST"
# A locked/unreachable phone makes xcodebuild fail much later with an opaque
# "runner exited with code 74 before establishing connection". Wait briefly for the
# reader to wake/unlock it, then fail fast with an actionable message instead.
UNLOCK_TIMEOUT="${PI_DEVICE_UNLOCK_TIMEOUT:-60}"
WAIT_END=$((SECONDS + UNLOCK_TIMEOUT))
WAITED=0
while true; do
  LOCK_OUT="$(xcrun devicectl device info lockState --device "$DEVICE_ID" 2>&1 || true)"
  if printf '%s' "$LOCK_OUT" | grep -Eiq 'unlocked|locked[^[:alnum:]]*[:=][[:space:]]*(false|no|0)|locked[^[:alnum:]]+false'; then
    break
  fi
  if [ "$SECONDS" -ge "$WAIT_END" ]; then
    echo "FAIL: iPhone $DEVICE_ID is locked or unreachable; unlock it, keep the screen on, and retry (lockState: $(printf '%s' "$LOCK_OUT" | tail -1))" >&2
    exit 1
  fi
  if [ "$WAITED" -eq 0 ]; then
    echo "waiting up to ${UNLOCK_TIMEOUT}s for iPhone unlock (${DEVICE_ID})..." >&2
    WAITED=1
  fi
  sleep 2
done
if lsof -nP -iTCP:8137 -iTCP:8138 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "FAIL: ports 8137/8138 are in use (stale fixture); stop it first" >&2
  exit 1
fi
rm -f "$STATE"
python3 scripts/native_fixture.py --bind 0.0.0.0 --public-host "$LAN_HOST" \
  --device-baseline --state-file "$STATE" >"$LOGDIR/fixture.log" 2>&1 &
FIXTURE_PID=$!
for _ in $(seq 1 80); do
  [ -f "$STATE" ] && curl --noproxy "*" -fsS -m 1 "http://$LAN_HOST:8137/api/v1/health" >/dev/null 2>&1 && break
  sleep 0.25
done
if ! curl --noproxy "*" -fsS -m 2 "http://$LAN_HOST:8137/api/v1/health" >/dev/null 2>&1; then
  echo "FAIL: LAN fixture did not start (see $LOGDIR/fixture.log)" >&2
  tail -20 "$LOGDIR/fixture.log" >&2
  exit 1
fi
echo "LAN fixture ready"

if xcodebuild test -project client/PiApp.xcodeproj -scheme PiApp-iOS \
  -destination "platform=iOS,id=$DEVICE_ID" -destination-timeout 30 \
  -derivedDataPath /tmp/pi-device-ui -only-testing:PiAppUITests \
  -allowProvisioningUpdates "PI_E2E_LAN_HOST=$LAN_HOST" \
  >"$LOGDIR/device_ui.log" 2>&1; then
  grep -E "Test Case '.*' (passed|failed)|TEST (SUCCEEDED|FAILED)" "$LOGDIR/device_ui.log" | tail -5
  echo "G5a OK: physical iPhone UI flow passed (logs: $LOGDIR)"
else
  echo "FAIL G5a (see $LOGDIR/device_ui.log)" >&2
  grep -E "error:|Test Case|TEST (SUCCEEDED|FAILED)" "$LOGDIR/device_ui.log" | tail -20 >&2
  exit 1
fi
