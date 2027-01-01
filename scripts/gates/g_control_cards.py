#!/usr/bin/env python3
"""Offline validator for the Step 2 control-plane data (CONTROL_PLANE_STEP2_SPEC §3/§9).

Reads files only and starts nothing. Golden mode (CI) checks structure, either on
the checked-in sample under `viewer/testdata/control_cards/` or on a live
`~/.pi/eink`; `--slo` judges the 30-day window from a live directory and refuses
to pass on a cold start (no complete day yet).

    g_control_cards.py --supervisor <dir> [--slo] [--days 30] [--min-ratio 0.9]

`--portfolio` / `--state` / `--daily` / `--cards` (project goals, card snapshots)
arrive with Step 2 batch 2/3; asking for one now exits 2 without judging anything.
"""

import argparse
import datetime
import json
import re
import stat
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "viewer"))

# `<local date>T<time>.<receivedAtMs>.<promptId8>.json`; the suffix is the first
# 8 alphanumerics of the prompt id, which in production is `p<ms>-<pid>`.
ARCHIVE_NAME = re.compile(r"^(\d{4}-\d{2}-\d{2})T(\d{6})\.(\d{1,13})\.([0-9A-Za-z]{1,8})\.json$")
HISTORY_KEEP = 30
CHECKS = []


def check(name, condition, detail=""):
    CHECKS.append((name, bool(condition), detail))
    print("[%s] %s%s" % ("PASS" if condition else "FAIL", name,
                         (" — " + str(detail)) if detail and not condition else ""))
    return bool(condition)


def read_json(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def validate_supervisor(root, slo, days_limit, min_ratio):
    history = root / "history"
    check("supervisor: history directory present under %s" % root, history.is_dir(), root)
    files = sorted(history.glob("*.json")) if history.is_dir() else []
    named = [(p, ARCHIVE_NAME.match(p.name)) for p in files]
    check("supervisor: archive names carry local date, time, received ms, prompt id",
          all(m for _p, m in named), [p.name for p, m in named if not m])
    bodies = [(p, m, read_json(p)) for p, m in named]
    check("supervisor: archives are JSON reports (schemaVersion 1, generatedAt ms)",
          all(isinstance(b, dict) and b.get("schemaVersion") == 1
              and isinstance(b.get("generatedAt"), int) and b["generatedAt"] > 0
              for _p, _m, b in bodies),
          [_p.name for _p, _m, b in bodies
           if not (isinstance(b, dict) and b.get("schemaVersion") == 1)])
    if not slo:
        # Golden mode: the full report contract. Live SLO runs skip it because a
        # later trigger overwrites snapshot.json and older commit refs may be gone.
        import supervisor  # noqa: PLC0415 - imported lazily; reads nothing on import
        snapshot = read_json(root / "snapshot.json")
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        invalid = [(p.name, err) for p, _m, b in bodies if isinstance(b, dict)
                   for ok, err in [supervisor.validate_report(b, snapshot)] if not ok]
        check("supervisor: archives pass the report contract", not invalid, invalid[:3])
    check("supervisor: at most %d archives retained" % HISTORY_KEEP,
          len(files) <= HISTORY_KEEP, len(files))
    received = [int(m.group(3)) for _p, m in named if m]
    check("supervisor: name order is receive order (pruning keeps the newest)",
          received == sorted(received), received[:6])
    wrong_day = [p.name for p, m in named if m and time.strftime(
        "%Y-%m-%d", time.localtime(int(m.group(3)) / 1000.0)) != m.group(1)]
    check("supervisor: archive date is the local date of its receive time",
          not wrong_day, wrong_day)
    if not slo:
        print("g_control_cards OK: %d/%d checks passed (files=%d)"
              % (sum(1 for _n, ok, _d in CHECKS if ok), len(CHECKS), len(files)))
        return 0

    modes = sorted({oct(stat.S_IMODE(p.stat().st_mode)) for p in files})
    check("supervisor: archives are 0600", bool(files) and modes == ["0o600"], modes)
    per_day = {}
    for _p, m, _b in bodies:
        if m:
            per_day[m.group(1)] = per_day.get(m.group(1), 0) + 1
    today = datetime.date.today()
    first = min(per_day) if per_day else None
    eligible = []
    if first:
        start = datetime.date.fromisoformat(first)
        # Complete local days only: today's slot may not have run yet. Each day
        # counts at most once however many archives it holds; several archives on
        # one day (a manual run next to the scheduled one) are reported, not failed.
        end = min(today - datetime.timedelta(days=1),
                  start + datetime.timedelta(days=days_limit - 1))
        if end >= start:
            eligible = [start + datetime.timedelta(days=i)
                        for i in range((end - start).days + 1)]
    missing = [d.isoformat() for d in eligible if d.isoformat() not in per_day]
    success = len(eligible) - len(missing)
    ratio = (success / len(eligible)) if eligible else 0.0
    print("supervisor SLO: successDays=%d eligibleDays=%d ratio=%.2f missing=%s maxPerDay=%d"
          % (success, len(eligible), ratio, missing, max(per_day.values(), default=0)))
    check("supervisor SLO: at least one complete day since the first archive (no cold-start pass)",
          bool(eligible), {"firstArchive": first, "today": today.isoformat()})
    check("supervisor SLO: success ratio >= %.2f over %d days" % (min_ratio, days_limit),
          bool(eligible) and ratio >= min_ratio, missing)
    passed = sum(1 for _n, ok, _d in CHECKS if ok)
    print("g_control_cards OK: %d/%d checks passed" % (passed, len(CHECKS)))
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--portfolio")
    parser.add_argument("--state")
    parser.add_argument("--daily")
    parser.add_argument("--cards")
    parser.add_argument("--supervisor")
    parser.add_argument("--slo", action="store_true")
    parser.add_argument("--days", type=int, default=30)
    parser.add_argument("--min-ratio", type=float, default=0.9)
    args = parser.parse_args()
    if any((args.portfolio, args.state, args.daily, args.cards)):
        print("g_control_cards: --portfolio/--state/--daily/--cards arrive with "
              "Step 2 batch 2/3 (nothing judged)", file=sys.stderr)
        return 2
    if not args.supervisor:
        parser.error("--supervisor <dir> is required")
    if validate_supervisor(Path(args.supervisor), args.slo, args.days, args.min_ratio) != 0:
        return 1
    failed = [name for name, ok, _d in CHECKS if not ok]
    if failed:
        print("g_control_cards FAILED: %s" % ", ".join(failed), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
