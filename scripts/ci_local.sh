#!/usr/bin/env bash
# Local CI: the checks that used to run in .github/workflows/native.yml.
#
# GitHub-hosted runners kept failing for reasons outside this repo (macOS runner
# capacity "not acquired by Runner of type hosted", slow-VM timer flakes), so CI
# now runs locally before pushing. Same three jobs, same commands, same pins
# where it matters (node 22, ruff check viewer/, xcodegen before builds).
#
# Usage:
#   scripts/ci_local.sh              # run all checks
#   scripts/ci_local.sh --fast       # skip the iOS/macOS xcodebuild steps
#   scripts/ci_local.sh --gates      # also run scripts/native_gate.sh (G0-G8)
#
# Logs: /tmp/pi-ci-local/<stamp>/<check>.log, summary at the end; exit code != 0
# when any check fails.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FAST=0
GATES=0
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
    --gates) GATES=1 ;;
    *) echo "unknown argument: $arg (usage: ci_local.sh [--fast] [--gates])" >&2; exit 2 ;;
  esac
done

STAMP="$(date +%Y%m%d-%H%M%S)"
LOGDIR="${PI_CI_LOCAL_LOG_DIR:-/tmp/pi-ci-local}/$STAMP"
mkdir -p "$LOGDIR"

FAILED=()
run() {
  local name="$1"; shift
  printf '=== %s ... ' "$name"
  local start=$SECONDS
  if "$@" >"$LOGDIR/$name.log" 2>&1; then
    printf 'PASS (%ss)\n' "$((SECONDS - start))"
  else
    printf 'FAIL (%ss)\n' "$((SECONDS - start))"
    tail -25 "$LOGDIR/$name.log" | sed 's/^/    /'
    FAILED+=("$name")
  fi
}

# --- job: viewer (unit + contract, ruff, design guard G8) --------------------
# E2EE（viewer/e2ee.py）依赖 cryptography；缺失时装到 ~/.pi/eink/pydeps（viewer 自己会把它加入 sys.path）
if ! python3 -c 'import cryptography' >/dev/null 2>&1 \
  && ! PYTHONPATH="${HOME}/.pi/eink/pydeps${PYTHONPATH:+:$PYTHONPATH}" python3 -c 'import cryptography' >/dev/null 2>&1; then
  echo "=== installing cryptography into ~/.pi/eink/pydeps ..."
  python3 -m pip install --quiet --disable-pip-version-check --target "${HOME}/.pi/eink/pydeps" cryptography \
    >"$LOGDIR/pydeps-install.log" 2>&1 \
    || echo "warning: cryptography install failed (E2EE viewer tests will fail; see $LOGDIR/pydeps-install.log)" >&2
fi
run viewer_tests bash -c 'cd viewer && python3 -m unittest discover -p "test_*.py"'
run ruff_check bash -c 'ruff check viewer/'
run g8_design_system python3 scripts/gates/g8_design_system.py
# Step 2 control-plane data (golden sample: goal declarations, stored values, daily
# snapshots, card history, brief archive)
run g_control_cards python3 scripts/gates/g_control_cards.py \
  --portfolio viewer/testdata/control_cards/portfolio.json \
  --state viewer/testdata/control_cards/state.json \
  --daily viewer/testdata/control_cards/goals-daily \
  --cards viewer/testdata/control_cards/autoloop-history.jsonl \
  --supervisor viewer/testdata/control_cards/supervisor-history

# --- job: bridge extension ------------------------------------------------
run bridge_tests npm test

# --- job: darwin (PiKit tests + unsigned iOS/macOS builds) ----------------
if [ "$FAST" -eq 1 ]; then
  echo "=== darwin job skipped (--fast)"
else
  run pikit_swift_test bash -c 'cd client/PiKit && swift test'
  run xcodegen bash -c 'cd client && xcodegen generate'
  run build_ios xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-iOS \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath /tmp/pi-ci-dd-ios \
    CODE_SIGNING_ALLOWED=NO build
  run build_macos xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-macOS \
    -destination 'platform=macOS' \
    -derivedDataPath /tmp/pi-ci-dd-mac \
    CODE_SIGNING_ALLOWED=NO build
fi

if [ "$GATES" -eq 1 ]; then
  # The full machine gate (G0-G8). Takes several minutes (G3 XCUITest + tunnel);
  # fails fast when another gate/fixture already holds ports 8137/8138.
  run native_gate scripts/native_gate.sh
fi

echo "logs: $LOGDIR"
if [ "${#FAILED[@]}" -gt 0 ]; then
  echo "CI LOCAL FAILED: ${FAILED[*]}"
  exit 1
fi
echo "CI LOCAL OK"
