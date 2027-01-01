"""Project control cards: goal declarations, their state and the derived status.

Declarations live in the work ledger (`~/.pi/eink/portfolio.json`, line fields
`goals` + `autoloopRules`); values live in `~/.pi/eink/goals-state.json`. Status
is derived here and only here — the App never re-derives (CONTROL_PLANE_STEP2_SPEC
§4). WP1a ships `manual` values; `script` goals stay `unknown` until WP1b's
evaluator is switched on in `~/.pi/eink/goals.json`.
"""
import datetime
import hashlib
import json
import math
import os
import re
import threading
import time
from pathlib import Path

import work_ledger

GOAL_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")
LINE_ID_RE = GOAL_ID_RE
MAX_GOALS_PER_LINE = 12
MAX_LABEL_CHARS = 60
MAX_UNIT_CHARS = 8
MAX_VERIFY_CHARS = 200
MAX_DETAIL_CHARS = 120
MAX_RULES_PER_LINE = 20
MAX_RULE_CHARS = 80
NUMBER_LIMIT = 1e15
DIRECTIONS = ("up", "down", "range")
METHOD_TYPES = ("manual", "script")
RISK_LEVELS = ("low", "medium", "high")
CADENCE_MIN, CADENCE_MAX, CADENCE_DEFAULT = 1, 720, 24
TRACK_STATUSES = ("met", "unmet", "unknown")
FRESHNESS = ("fresh", "stale", "error", "none")
ATTENTION_REASONS = ("goal_unmet", "goal_stale", "goal_error")
STATE_VERSION = 1
BODY_MAX = 16_384
# Daily goal snapshot (spec §3 G2): one file per local day shortly after 00:10, kept
# 90 days, so judgeability can be judged over consecutive days instead of "now".
DAILY_VERSION = 1
DAILY_AT_MINUTE = 10
DAILY_KEEP_DAYS = 90
DAILY_SECS = 60
GOAL_KEYS = ("id", "label", "target", "targetMax", "unit", "direction", "method",
             "verify", "risk", "cadenceHours")
VIEW_KEYS = GOAL_KEYS + ("current", "detail", "checkedAt", "error", "trackStatus",
                         "freshness")
_LOCK = threading.RLock()


class ControlCardError(Exception):
    def __init__(self, code, status=400):
        super().__init__(code)
        self.code = code
        self.status = status


def state_path(srv) -> Path:
    path = getattr(srv, "GOALS_STATE", None)
    # Only a real path counts: test doubles expose arbitrary attributes.
    return Path(path) if isinstance(path, (str, Path)) else Path.home() / ".pi/eink/goals-state.json"


def config_path(srv) -> Path:
    path = getattr(srv, "GOALS_CONFIG", None)
    # Only a real path counts: test doubles expose arbitrary attributes.
    return Path(path) if isinstance(path, (str, Path)) else Path.home() / ".pi/eink/goals.json"


def is_number(value) -> bool:
    """Finite JSON number (bool, NaN, Inf and |x| > 1e15 are not values here)."""
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value) and abs(value) <= NUMBER_LIMIT)


def _text(value, limit):
    if value is None:
        return ""
    if not isinstance(value, str):
        return None
    cleaned = value.strip()
    return cleaned if len(cleaned) <= limit else None


# ------------------------------------------------------------------ declarations

def parse_goal(raw):
    """One declared goal → (normalised goal, None) or (None, error code)."""
    if not isinstance(raw, dict):
        return None, "goal_not_object"
    gid = raw.get("id")
    if not isinstance(gid, str) or not GOAL_ID_RE.match(gid):
        return None, "invalid_id"
    label = _text(raw.get("label"), MAX_LABEL_CHARS)
    if not label:
        return None, "invalid_label"
    target = raw.get("target")
    if not is_number(target):
        return None, "invalid_target"
    direction = raw.get("direction")
    if direction not in DIRECTIONS:
        return None, "invalid_direction"
    target_max = raw.get("targetMax")
    if direction == "range":
        if not is_number(target_max) or target > target_max:
            return None, "invalid_target_max"
    elif target_max is not None:
        return None, "invalid_target_max"
    unit = _text(raw.get("unit"), MAX_UNIT_CHARS)
    if unit is None:
        return None, "invalid_unit"
    method = raw.get("method")
    if not isinstance(method, dict) or method.get("type") not in METHOD_TYPES:
        return None, "invalid_method"
    if method["type"] == "manual":
        if method.get("script") is not None:
            return None, "manual_with_script"
        norm_method = {"type": "manual"}
    else:
        script = method.get("script")
        if not isinstance(script, str) or not GOAL_ID_RE.match(script):
            return None, "invalid_script"
        norm_method = {"type": "script", "script": script}
    verify = raw.get("verify")
    if verify is not None and (not isinstance(verify, str) or len(verify) > MAX_VERIFY_CHARS):
        return None, "invalid_verify"
    risk = raw.get("risk")
    if risk not in RISK_LEVELS:
        return None, "invalid_risk"
    cadence = raw.get("cadenceHours", CADENCE_DEFAULT)
    if isinstance(cadence, bool) or not isinstance(cadence, int) \
            or not CADENCE_MIN <= cadence <= CADENCE_MAX:
        return None, "invalid_cadence"
    goal = {
        "id": gid,
        "label": label,
        "target": target,
        "targetMax": target_max,
        "unit": unit,
        "direction": direction,
        "method": norm_method,
        "verify": verify if isinstance(verify, str) else None,
        "risk": risk,
        "cadenceHours": cadence,
    }
    return goal, None


def parse_line_goals(line_id, raw_line):
    """→ (goals, goals_error). Any invalid goal blanks the whole line (fail-closed)."""
    if not isinstance(line_id, str) or not LINE_ID_RE.match(line_id):
        return [], "invalid_line_id"
    raw_goals = raw_line.get("goals") if isinstance(raw_line, dict) else None
    if raw_goals is None:
        return [], None
    if not isinstance(raw_goals, list):
        return [], "goals_not_list"
    if len(raw_goals) > MAX_GOALS_PER_LINE:
        return [], "too_many_goals"
    goals, seen = [], set()
    for raw in raw_goals:
        goal, err = parse_goal(raw)
        if err:
            return [], err
        if goal["id"] in seen:
            return [], "duplicate_goal_id"
        seen.add(goal["id"])
        goals.append(goal)
    return goals, None


def parse_autoloop_rules(raw_line) -> list:
    """Rule names a line claims; anything malformed reads as "no mapping"."""
    raw = raw_line.get("autoloopRules") if isinstance(raw_line, dict) else None
    if not isinstance(raw, list) or len(raw) > MAX_RULES_PER_LINE:
        return []
    out = []
    for entry in raw:
        if not isinstance(entry, str):
            return []
        cleaned = entry.strip()
        if not cleaned or len(cleaned) > MAX_RULE_CHARS:
            return []
        # One line naming a rule twice still claims it once (never a conflict).
        if cleaned not in out:
            out.append(cleaned)
    return out


def declarations(document, lines):
    """Goal declarations per parsed ledger line → {line_id: {goals, goalsError, autoloopRules}}.

    Only lines `work_ledger.parse_lines` kept are considered, so a hidden/duplicate
    line can never contribute goals. Unknown declaration keys are ignored."""
    by_id = {}
    if isinstance(document, dict) and isinstance(document.get("lines"), list):
        for raw in document["lines"]:
            if isinstance(raw, dict):
                ident = work_ledger._line_id(raw)
                by_id.setdefault(ident, raw)
    out = {}
    for line in lines or []:
        raw = by_id.get(line.get("id"))
        if raw is None:
            continue
        goals, goals_error = parse_line_goals(line.get("id"), raw)
        out[line["id"]] = {
            "goals": goals,
            "goalsError": goals_error,
            "autoloopRules": parse_autoloop_rules(raw),
        }
    return out


def ledger_declarations(path):
    """Declarations of the ledger at `path` → ({line_id: …}, error)."""
    lines, document, err = work_ledger.load_ledger(path)
    if err or document is None:
        return {}, err
    return declarations(document, lines), None


def fingerprint(goal) -> str:
    """Changes whenever the meaning of a stored value changes."""
    basis = [goal["method"], goal["unit"], goal["target"], goal["targetMax"],
             goal["direction"]]
    return hashlib.sha256(json.dumps(basis, sort_keys=True).encode("utf-8")).hexdigest()


# ----------------------------------------------------------------------- state

def load_state(srv):
    """→ (goals dict, error). A corrupt or foreign-version file is renamed aside as
    evidence (never silently overwritten) and the in-memory state starts empty. A file
    that merely cannot be read is left in place and reported as `state_unavailable`."""
    path = state_path(srv)
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}, None
    except OSError:
        # Permissions or I/O trouble is not corruption: moving a possibly intact file
        # aside would cost every stored value.
        return {}, "state_unavailable"
    try:
        data = json.loads(raw)
    except ValueError:
        data = None
    if isinstance(data, dict) and data.get("schemaVersion") == STATE_VERSION \
            and isinstance(data.get("goals"), dict):
        return data["goals"], None
    stamp = time.strftime("%Y%m%dT%H%M%S", time.localtime())
    corrupt = path.with_name("%s.corrupt-%s" % (path.name, stamp))
    try:
        os.replace(str(path), str(corrupt))
    except Exception:
        return {}, "state_unavailable"
    return {}, "state_corrupt"


def save_state(srv, goals: dict) -> None:
    with _LOCK:
        work_ledger._atomic_write_json(state_path(srv),
                                       {"schemaVersion": STATE_VERSION, "goals": goals})


def _ms(value):
    if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
        return None
    return value


def track_status(goal, current) -> str:
    """Static threshold only; says nothing about being on schedule."""
    if current is None:
        return "unknown"
    if goal["direction"] == "up":
        return "met" if current >= goal["target"] else "unmet"
    if goal["direction"] == "down":
        return "met" if current <= goal["target"] else "unmet"
    return "met" if goal["target"] <= current <= goal["targetMax"] else "unmet"


def goal_view(goal, entry, now_ms: int) -> dict:
    """Declaration + stored value → the 16-key `GoalView` (`VIEW_KEYS`."""
    current = detail = checked = error = None
    track, fresh = "unknown", "none"
    if isinstance(entry, dict) and entry.get("fingerprint") == fingerprint(goal):
        if is_number(entry.get("current")):
            current = entry["current"]
            track = track_status(goal, current)
        checked = _ms(entry.get("lastSuccessAt"))
        if isinstance(entry.get("detail"), str) and entry["detail"]:
            detail = entry["detail"]
        if isinstance(entry.get("error"), str) and entry["error"]:
            error = entry["error"]
        last_ok = _ms(entry.get("lastSuccessAt"))
        if error and current is None:
            # The latest attempt failed and there is no older value to show.
            fresh = "error"
        elif last_ok is not None:
            window = goal["cadenceHours"] * 60 * 60 * 1000
            fresh = "fresh" if now_ms - last_ok <= window else "stale"
    view = {key: goal[key] for key in GOAL_KEYS}
    view.update({"current": current, "detail": detail, "checkedAt": checked,
                 "error": error, "trackStatus": track, "freshness": fresh})
    return view


def views(srv, declared: dict, now_ms=None):
    """`GoalView` lists per line for the lines in `declared` → (views, state_error)."""
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    goals_state, state_error = load_state(srv)
    out = {}
    for line_id, decl in declared.items():
        out[line_id] = [goal_view(goal, goals_state.get("%s/%s" % (line_id, goal["id"])), now)
                        for goal in decl["goals"]]
    return out, state_error


def goal_reasons(views_for_line) -> list:
    """Attention reasons a line earns from its goals, in goal order, each once."""
    reasons = []
    for view in views_for_line or []:
        if view["trackStatus"] == "unmet" and view["freshness"] == "fresh":
            reason = "goal_unmet"
        elif view["freshness"] == "stale":
            reason = "goal_stale"
        elif view["freshness"] == "error":
            reason = "goal_error"
        else:
            continue
        if reason not in reasons:
            reasons.append(reason)
    return reasons


def set_manual_current(srv, line_id, goal_id, current, detail, now_ms=None) -> dict:
    """Record an operator-supplied value for a `manual` goal → its `GoalView`.

    Raises ControlCardError with the spec §4.4 error table."""
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    path = getattr(srv, "PORTFOLIO_FILE", None)
    if not path:
        raise ControlCardError("ledger_unreadable", 500)
    with _LOCK:
        lines, document, err = work_ledger.load_ledger(path)
        if err or document is None:
            raise ControlCardError("ledger_unreadable" if err else "line_not_found",
                                   500 if err else 404)
        raw_line = None
        for line in lines:
            if line.get("id") == line_id:
                raw_line = next((raw for raw in document.get("lines") or []
                                 if isinstance(raw, dict)
                                 and work_ledger._line_id(raw) == line_id), None)
                break
        if raw_line is None:
            raise ControlCardError("line_not_found", 404)
        goals, _goals_error = parse_line_goals(line_id, raw_line)
        goal = next((item for item in goals if item["id"] == goal_id), None)
        if goal is None:
            raise ControlCardError("goal_not_found", 404)
        if goal["method"]["type"] != "manual":
            raise ControlCardError("goal_not_manual", 409)
        if not is_number(current):
            raise ControlCardError("invalid_request", 400)
        if detail is None:
            detail = ""
        if not isinstance(detail, str) or len(detail.strip()) > MAX_DETAIL_CHARS:
            raise ControlCardError("invalid_request", 400)
        goals_state, state_error = load_state(srv)
        if state_error == "state_unavailable":
            raise ControlCardError("state_unavailable", 503)
        entry = {
            "fingerprint": fingerprint(goal),
            "current": current,
            "detail": detail.strip(),
            "checkedAt": now,
            "lastAttemptAt": now,
            "lastSuccessAt": now,
            "error": "",
        }
        goals_state["%s/%s" % (line_id, goal_id)] = entry
        save_state(srv, goals_state)
        return goal_view(goal, entry, now)


# ------------------------------------------------------------------ WP1b hooks

def load_config(srv) -> dict:
    """`~/.pi/eink/goals.json`: both switches default off and are read per call."""
    config = {"scriptEvaluation": False, "watcher": False}
    try:
        data = json.loads(config_path(srv).read_text(encoding="utf-8"))
    except Exception:
        return config
    if isinstance(data, dict):
        config["scriptEvaluation"] = data.get("scriptEvaluation") is True
        config["watcher"] = data.get("watcher") is True
    return config


def refresh_due(srv, now_ms=None) -> dict:
    """Evaluate due `script` goals. WP1a: the evaluator is off, so nothing runs."""
    if not load_config(srv)["scriptEvaluation"]:
        return {"refreshed": 0, "reason": "script_evaluation_disabled"}
    return {"refreshed": 0, "reason": "script_evaluator_unavailable"}


def start_watcher(srv):
    """WP1b's 15-minute poller. WP1a ships no evaluator, so there is nothing to start;
    `watcher: true` in `goals.json` only takes effect once WP1b lands."""
    return None


# ------------------------------------------------------------------ daily snapshot

_DAILY_WATCHERS = {}
_DAILY_LOCK = threading.Lock()


def daily_dir(srv) -> Path:
    return state_path(srv).parent / "goals-daily"


def daily_snapshot_due(now) -> bool:
    local = time.localtime(now)
    return local.tm_hour * 60 + local.tm_min >= DAILY_AT_MINUTE


def daily_snapshot(srv, now=None) -> dict:
    """Once per local day, after 00:10: write `goals-daily/<date>.json` with every
    declared goal's view (the G2 data source) and prune files older than 90 days."""
    now = time.time() if now is None else now
    today = time.strftime("%Y-%m-%d", time.localtime(now))
    if not daily_snapshot_due(now):
        return {"written": False, "reason": "before_0010", "date": today}
    path = daily_dir(srv) / (today + ".json")
    with _LOCK:
        if path.exists():
            return {"written": False, "reason": "done", "date": today}
        # Owner-only like `supervisor/`: `_atomic_write_json` would create the
        # directory with the default mode.
        try:
            path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        except OSError:
            pass
        ledger = getattr(srv, "PORTFOLIO_FILE", None)
        if isinstance(ledger, (str, Path)):
            declared, ledger_error = ledger_declarations(ledger)
        else:
            declared, ledger_error = {}, "ledger_unreadable"
        views_by_line, state_error = views(srv, declared, now_ms=int(now * 1000))
        document = {"schemaVersion": DAILY_VERSION, "date": today, "capturedAt": int(now * 1000),
                    "ledgerError": ledger_error, "goalsStateError": state_error,
                    "lines": views_by_line}
        work_ledger._atomic_write_json(path, document)
        cutoff = (datetime.date.fromisoformat(today)
                  - datetime.timedelta(days=DAILY_KEEP_DAYS)).isoformat()
        for old in path.parent.glob("*.json"):
            if len(old.stem) == 10 and old.stem < cutoff:
                try:
                    old.unlink()
                except OSError:
                    pass
        return {"written": True, "date": today, "file": path.name,
                "goals": sum(len(items) for items in views_by_line.values())}


def start_daily_watcher(srv):
    """Background thread that writes the daily goal snapshot; one per state path."""
    ident = str(state_path(srv))
    with _DAILY_LOCK:
        running = _DAILY_WATCHERS.get(ident)
        if running is not None and running.is_alive():
            return running

    def loop():
        while True:
            try:
                daily_snapshot(srv)
            except Exception:
                pass
            time.sleep(DAILY_SECS)

    thread = threading.Thread(target=loop, name="eink-goals-daily", daemon=True)
    thread.start()
    with _DAILY_LOCK:
        _DAILY_WATCHERS[ident] = thread
    return thread
