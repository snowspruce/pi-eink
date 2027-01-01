#!/usr/bin/env python3
"""Offline validator for the Step 2 control-plane data (CONTROL_PLANE_STEP2_SPEC §3/§9).

Reads files only and starts nothing. Golden mode (CI) checks structure, either on
the checked-in sample under `viewer/testdata/control_cards/` or on a live
`~/.pi/eink`; `--slo` judges the 30-day window from a live directory and refuses
to pass on a cold start (no complete day yet).

    g_control_cards.py --portfolio <ledger.json> [--state <goals-state.json>]
    g_control_cards.py --daily <goals-daily dir> [--slo]
    g_control_cards.py --cards <autoloop-history.jsonl> [--portfolio <ledger.json>]
    g_control_cards.py --supervisor <dir> [--slo] [--days 30] [--min-ratio 0.9]

`--portfolio` reports `declared=<lines with a valid goal>/<lines>`, `full=<pilot
lines equal to pilot-goals.json>/2`, `violations=<lines whose goals failed
validation>` and `conflicts=<autoloop rules claimed by more than one line>`; only
the last two (and a pilot mismatch) fail the run. `--state` additionally requires
every stored value to belong to a declared goal under its current fingerprint.
`--daily` checks the daily goal snapshots and reports judgeability per pilot line
(script and manual apart); with `--slo` the last 7 consecutive days of each pilot
line's script goals must be >= 90% judgeable, and no script goal cannot pass.
`--cards` takes the last line per card of the daily card history: every rule-bearing
card must map to exactly one line, contested rules stay unattributed, and the
decided-only latency p50 is reported.
"""

import argparse
import datetime
import json
import math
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
PILOT_LINES = ("ai-caiwu", "ai-crm")
PILOT_GOLDEN = ROOT / "viewer" / "testdata" / "control_cards" / "pilot-goals.json"
STATE_KEYS = ("fingerprint", "current", "detail", "checkedAt", "lastAttemptAt", "lastSuccessAt", "error")
CHECKS = []


def check(name, condition, detail=""):
    CHECKS.append((name, bool(condition), detail))
    print("[%s] %s%s" % ("PASS" if condition else "FAIL", name,
                         (" — " + str(detail)) if detail and not condition else ""), flush=True)
    return bool(condition)


def read_json(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def validate_portfolio(portfolio_path):
    """Judge the goal declarations of the ledger at `portfolio_path` → declared goals
    per line id (what `validate_state` needs)."""
    import control_cards  # noqa: PLC0415 - imported lazily; reads nothing on import

    declared, ledger_error = control_cards.ledger_declarations(portfolio_path)
    check("portfolio: ledger is readable and has lines", not ledger_error and bool(declared),
          ledger_error or portfolio_path)
    declared = declared if isinstance(declared, dict) else {}
    line_ids = list(declared)
    broken = {line_id: declared[line_id]["goalsError"]
              for line_id in line_ids if declared[line_id]["goalsError"]}
    check("portfolio: every declared goal passes the §4.1 constraints (fail-closed per line)",
          not broken, broken)
    owners = {}
    for line_id in line_ids:
        for rule in declared[line_id]["autoloopRules"]:
            owners.setdefault(rule, []).append(line_id)
    conflicts = {rule: sorted(set(lines)) for rule, lines in owners.items() if len(set(lines)) > 1}
    check("portfolio: no autoloop rule is claimed by more than one line", not conflicts, conflicts)
    # A pilot line present in the ledger must equal the owner-approved list (compare
    # both sides after the same parser, not raw JSON); an absent one only lowers `full`.
    golden = read_json(PILOT_GOLDEN)
    golden = golden.get("lines", {}) if isinstance(golden, dict) else {}
    mismatched = {}
    for line_id in PILOT_LINES:
        if line_id not in declared:
            continue
        expected = []
        for raw in golden.get(line_id) or []:
            parsed, _err = control_cards.parse_goal(raw)
            expected.append(parsed)
        if declared[line_id]["goals"] != expected:
            mismatched[line_id] = "differs from pilot-goals.json"
    check("portfolio: pilot lines present in the ledger equal the owner-approved pilot-goals.json",
          not mismatched, mismatched)
    with_goals = [line_id for line_id in line_ids if declared[line_id]["goals"]]
    print("portfolio: declared=%d/%d full=%d/%d violations=%d conflicts=%d"
          % (len(with_goals), len(line_ids),
             sum(1 for line_id in PILOT_LINES
                 if declared.get(line_id, {}).get("goals") and line_id not in mismatched),
             len(PILOT_LINES), len(broken), len(conflicts)))
    return declared


def validate_state(state_path, declared):
    """Judge stored goal values against the declarations `validate_portfolio` returned."""
    import control_cards  # noqa: PLC0415 - imported lazily; reads nothing on import

    state = read_json(state_path)
    check("state: goals-state.json is JSON with schemaVersion 1 and a goals object",
          isinstance(state, dict) and state.get("schemaVersion") == control_cards.STATE_VERSION
          and isinstance(state.get("goals"), dict), state_path)
    goals = state.get("goals") if isinstance(state, dict) and isinstance(state.get("goals"), dict) else {}
    problems = {}
    for key, entry in goals.items():
        line_id, _sep, goal_id = key.partition("/")
        goal = next((g for g in (declared.get(line_id) or {}).get("goals", []) if g["id"] == goal_id),
                    None)
        if goal is None:
            problems[key] = "no such declared goal"
            continue
        if not isinstance(entry, dict) or set(entry) != set(STATE_KEYS):
            problems[key] = "entry keys differ from %s" % (STATE_KEYS,)
            continue
        if entry["fingerprint"] != control_cards.fingerprint(goal):
            problems[key] = "fingerprint differs from the declaration"
        elif entry["current"] is not None and not control_cards.is_number(entry["current"]):
            problems[key] = "current is not a finite number"
        elif not (entry["detail"] is None or (isinstance(entry["detail"], str)
                                              and len(entry["detail"]) <= control_cards.MAX_DETAIL_CHARS)):
            problems[key] = "detail is not a string of at most %d chars" % control_cards.MAX_DETAIL_CHARS
        elif not isinstance(entry["error"], str) or not (
                all(isinstance(entry[k], int) and entry[k] >= 0 for k in STATE_KEYS[3:6])
                and entry["lastAttemptAt"] >= entry["lastSuccessAt"]):
            problems[key] = "error/timestamps are malformed"
    check("state: every stored value belongs to a declared goal under its current fingerprint",
          not problems, problems)
    print("state: entries=%d violations=%d" % (len(goals), len(problems)))
    return problems


def _is_number(value) -> bool:
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value))


def _judgeable(view, method_type):
    """G2 for one method: a finite `current`, `fresh`, and the last fetch succeeded."""
    if view.get("method", {}).get("type") != method_type:
        return None
    return bool(_is_number(view.get("current")) and view.get("freshness") == "fresh"
                and not view.get("error") and view.get("trackStatus") in ("met", "unmet"))


def _consecutive_seven(dates) -> bool:
    if len(dates) != 7:
        return False
    try:
        first = datetime.date.fromisoformat(dates[0])
    except ValueError:
        return False
    return [(first + datetime.timedelta(days=i)).isoformat() for i in range(7)] == list(dates)


def validate_daily(daily_dir, slo):
    """Goal snapshots `goals-daily/<date>.json` (G2). Golden mode judges structure and
    reports judgeability per pilot line; `--slo` also needs the last 7 consecutive days
    of each pilot line's script goals at >= 90% (a line without script goals cannot pass)."""
    import control_cards  # noqa: PLC0415 - imported lazily; reads nothing on import

    directory = Path(daily_dir)
    present = directory.is_dir()
    files = sorted(p for p in directory.glob("*.json") if len(p.stem) == 10) if present else []
    check("daily: goals-daily holds at least one <date>.json snapshot", bool(files), str(daily_dir))
    stray = sorted(p.name for p in directory.iterdir()
                   if not (p.suffix == ".json" and len(p.stem) == 10)) if present else []
    check("daily: only YYYY-MM-DD.json files live in the directory", not stray, stray[:5])
    per_line = {}
    bad = []
    for path in files:
        doc = read_json(path)
        views = doc.get("lines") if isinstance(doc, dict) else None
        sound = (isinstance(doc, dict) and doc.get("schemaVersion") == control_cards.DAILY_VERSION
                 and doc.get("date") == path.stem and isinstance(views, dict)
                 and all(isinstance(items, list) for items in views.values())
                 and all(isinstance(v, dict) and tuple(v) == control_cards.VIEW_KEYS
                         for items in views.values() for v in items))
        if not sound:
            bad.append(path.name)
            continue
        for line_id, items in views.items():
            per_line.setdefault(line_id, []).append((path.stem, items))
    check("daily: every snapshot is schemaVersion 1, dated like its file, with full goal views",
          not bad, bad[:5])
    for line_id in PILOT_LINES:
        days = sorted(per_line.get(line_id, []))
        counts = {"script": [0, 0], "manual": [0, 0]}
        for _date, items in days:
            for view in items:
                for method_type in counts:
                    verdict = _judgeable(view, method_type)
                    if verdict is not None:
                        counts[method_type][1] += 1
                        counts[method_type][0] += int(verdict)
        print("daily: %s days=%d script=%d/%d manual=%d/%d" % (
            line_id, len(days), counts["script"][0], counts["script"][1],
            counts["manual"][0], counts["manual"][1]))
        if not slo:
            continue
        recent = days[-7:]
        shortfalls = []
        for date, items in recent:
            script = [v for v in items if v.get("method", {}).get("type") == "script"]
            good = sum(1 for v in script if _judgeable(v, "script"))
            if not script or good / len(script) < 0.9:
                shortfalls.append((date, "%d/%d" % (good, len(script))))
        check("daily SLO: %s has 7 consecutive days with >=90%% judgeable script goals" % line_id,
              _consecutive_seven([date for date, _items in recent]) and not shortfalls,
              shortfalls[:3] or {"days": len(recent)})
    return 0


def _rule_owners(portfolio_path):
    import control_cards  # noqa: PLC0415 - imported lazily; reads nothing on import
    import work_ledger  # noqa: PLC0415

    if not portfolio_path:
        return {}
    lines, document, error = work_ledger.load_ledger(portfolio_path)
    if error or document is None:
        return {}
    owners = {}
    for line_id, decl in control_cards.declarations(document, lines).items():
        for rule in decl["autoloopRules"]:
            owners.setdefault(rule, []).append(line_id)
    return owners


def _epoch_minutes(value):
    if not isinstance(value, str) or not value.strip():
        return None
    raw = value.strip()
    if raw.endswith("Z"):
        raw = raw[:-1] + "+00:00"
    try:
        parsed = datetime.datetime.fromisoformat(raw)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=datetime.timezone.utc)
    return parsed.timestamp() / 60.0


def validate_cards(path, portfolio_path):
    """`autoloop-history.jsonl` (G5/G7): the last line per card wins; every rule-bearing
    card maps to exactly one line, contested rules stay unattributed, latency is reported."""
    try:
        raw_lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError:
        check("cards: history file is readable", False, str(path))
        return 1
    rows, malformed = [], 0
    for line in raw_lines:
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            row = None
        if isinstance(row, dict):
            rows.append(row)
        else:
            malformed += 1
    check("cards: every history line is a JSON object", not malformed, {"malformed": malformed})
    # Fail-closed on a cold start: markers without cards (or an empty file) measure
    # nothing, so they must not read as "mapped == ruleBearing".
    check("cards: history holds at least one card row",
          any(isinstance(row.get("card"), dict) for row in rows), {"rows": len(rows)})
    owners = _rule_owners(portfolio_path)
    conflicts = {rule: lines for rule, lines in owners.items() if len(lines) > 1}
    latest, days = {}, set()
    for row in rows:
        if row.get("date"):
            days.add(row["date"])
        card = row.get("card")
        if isinstance(card, dict) and "id" in card:
            latest[card["id"]] = card
    # With a ledger the declaration is the truth (recorded `lineId` must agree); without
    # one the recorded attribution is all there is.
    def expected_line(card):
        if not card.get("rule"):
            return ""
        claimed = owners.get(card["rule"], [])
        return claimed[0] if len(claimed) == 1 else (card.get("lineId") or "" if not owners else "")

    rule_bearing = [c for c in latest.values() if c.get("rule")]
    mapped = [c for c in rule_bearing if expected_line(c)]
    wrong = sorted("%s:%s" % (c.get("id"), c.get("rule")) for c in latest.values()
                   if c.get("rule") in conflicts and c.get("lineId"))
    stale = sorted("%s:%s" % (c.get("id"), c.get("rule")) for c in latest.values()
                   if owners and c.get("rule") in owners
                   and (c.get("lineId") or "") != expected_line(c))
    latencies = sorted(minutes for minutes in (
        _epoch_minutes(c["decidedAt"]) - _epoch_minutes(c["createdAt"])
        for c in latest.values() if c.get("decidedAt") and c.get("createdAt"))
        if minutes is not None and minutes >= 0)
    p50 = latencies[len(latencies) // 2] if latencies else None
    print("cards: mapped=%d ruleBearing=%d unclassified=%d conflicts=%d days=%d "
          "latency.decided=%s (n=%d)" % (
              len(mapped), len(rule_bearing), len(latest) - len(rule_bearing),
              len(conflicts), len(days),
              ("%.2f min" % p50) if p50 is not None else "n/a", len(latencies)))
    check("cards: every rule-bearing card maps to exactly one business line",
          len(mapped) == len(rule_bearing),
          ["%s:%s" % (c.get("id"), c.get("rule")) for c in rule_bearing if not c.get("lineId")][:5])
    check("cards: no rule is claimed by more than one line", not conflicts, conflicts)
    check("cards: contested rules stay unattributed and attributed cards match the ledger",
          not wrong and not stale, {"attributed despite conflict": wrong[:5],
                                   "line differs from ledger": stale[:5]})
    return 0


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
    if args.state and not args.portfolio:
        parser.error("--state requires --portfolio")
    if not (args.portfolio or args.supervisor or args.daily or args.cards):
        parser.error("--portfolio <path> or --supervisor <dir> or --daily <dir> "
                     "or --cards <path> is required")
    if args.portfolio:
        declared = validate_portfolio(Path(args.portfolio))
        if args.state:
            validate_state(Path(args.state), declared)
    if args.daily:
        validate_daily(Path(args.daily), args.slo)
    if args.cards and validate_cards(Path(args.cards),
                                     Path(args.portfolio) if args.portfolio else None) != 0:
        return 1
    if args.supervisor and validate_supervisor(
            Path(args.supervisor), args.slo, args.days, args.min_ratio) != 0:
        return 1
    failed = [name for name, ok, _d in CHECKS if not ok]
    if failed:
        print("g_control_cards FAILED: %s" % ", ".join(failed), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
