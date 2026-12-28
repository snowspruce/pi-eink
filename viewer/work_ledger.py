"""Editable work ledger backed by `~/.pi/eink/portfolio.json`.

The file keeps the operator's declared business lines; only `next`, `blocker` and
`reviewedAt` are editable through the API. Parsing tolerates legacy fields and unknown
keys so writes never destroy operator notes.
"""
import json
import math
import os
import threading
import time
from pathlib import Path

MAX_LINES = 20
MAX_DIRS = 20
MAX_METRICS = 6
MAX_TEXT_CHARS = 200
DEFAULT_STALE_DAYS = 7
_LOCK = threading.RLock()


class LedgerError(Exception):
    def __init__(self, code, status=400):
        super().__init__(code)
        self.code = code
        self.status = status


def _text(value):
    if value is None:
        return ""
    if isinstance(value, str):
        return value.strip()
    return str(value).strip()


def _line_id(raw):
    name = _text(raw.get("name"))
    return _text(raw.get("id")) or name


def parse_lines(document):
    if not isinstance(document, dict):
        return []
    raw_lines = document.get("lines")
    if not isinstance(raw_lines, list):
        return []
    out, seen = [], set()
    for raw in raw_lines:
        if not isinstance(raw, dict) or len(out) >= MAX_LINES:
            continue
        name = _text(raw.get("name"))
        if not name:
            continue
        ident = _line_id(raw)
        if ident in seen:
            continue
        seen.add(ident)
        dirs = []
        raw_dirs = raw.get("dirs")
        if isinstance(raw_dirs, list):
            for entry in raw_dirs[:MAX_DIRS]:
                value = _text(entry)
                if value and value not in dirs:
                    dirs.append(value)
        metrics = []
        raw_metrics = raw.get("metrics")
        if isinstance(raw_metrics, list):
            for metric in raw_metrics[:MAX_METRICS]:
                if not isinstance(metric, dict):
                    continue
                label = _text(metric.get("label"))
                if not label:
                    continue
                metrics.append({"label": label, "value": _text(metric.get("value"))})
        reviewed = raw.get("reviewedAt")
        if isinstance(reviewed, bool) or not isinstance(reviewed, (int, float)):
            reviewed_at = 0
        else:
            try:
                reviewed_at = int(reviewed) if math.isfinite(reviewed) and reviewed > 0 else 0
            except (OverflowError, ValueError):
                reviewed_at = 0
        out.append({
            "id": ident,
            "name": name,
            "summary": _text(raw.get("summary")),
            "stage": _text(raw.get("stage")),
            "next": _text(raw.get("next")),
            "blocker": _text(raw.get("blocker")),
            "reviewedAt": reviewed_at,
            "metrics": metrics,
            "dirs": dirs,
        })
    return out


def load_ledger(path):
    """Return (lines, raw_document, error). Missing file → empty/no error."""
    path = Path(path)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return [], None, None
    except Exception:
        return [], None, "ledger_unreadable"
    if not isinstance(data, dict) or not isinstance(data.get("lines"), list):
        return [], None, "ledger_unreadable"
    try:
        lines = parse_lines(data)
    except Exception:
        return [], None, "ledger_unreadable"
    return lines, data, None


def _atomic_write_json(path, document):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name("%s.%d.%d.tmp" % (path.name, os.getpid(), time.time_ns()))
    payload = json.dumps(document, ensure_ascii=False, indent=2) + "\n"
    try:
        fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        try:
            dir_fd = os.open(str(path.parent), os.O_RDONLY)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError:
            pass
    except Exception:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


def validate_field(value, *, field="next"):
    if value is None:
        return ""
    if not isinstance(value, str):
        raise LedgerError("invalid_line", 400)
    cleaned = " ".join(value.split())
    if len(cleaned) > MAX_TEXT_CHARS:
        raise LedgerError("invalid_line", 400)
    return cleaned


def update_line(path, line_id, next_value, blocker_value, now_ms):
    with _LOCK:
        lines, doc, err = load_ledger(path)
        if err or doc is None:
            if err:
                raise LedgerError("ledger_unreadable", 500)
            raise LedgerError("line_not_found", 404)
        next_clean = validate_field(next_value, field="next")
        blocker_clean = validate_field(blocker_value, field="blocker")
        target = None
        seen, visible = set(), 0
        for raw in doc.get("lines") or []:
            if not isinstance(raw, dict) or visible >= MAX_LINES:
                continue
            if not _text(raw.get("name")):
                continue
            ident = _line_id(raw)
            if ident in seen:
                continue
            seen.add(ident)
            visible += 1
            if ident == line_id:
                target = raw
                break
        if target is None:
            raise LedgerError("line_not_found", 404)
        target["next"] = next_clean
        target["blocker"] = blocker_clean
        target["reviewedAt"] = int(now_ms)
        _atomic_write_json(path, doc)
        parsed = parse_lines(doc)
        updated = next((line for line in parsed if line["id"] == line_id), None)
        if updated is None:
            raise LedgerError("line_not_found", 404)
        return updated


def _normal_path(path):
    raw = str(path or "").strip()
    if not raw:
        return ""
    try:
        return os.path.realpath(os.path.abspath(os.path.expanduser(raw)))
    except Exception:
        return raw


def derive_line(line, projects, sessions, *, now_ms, stale_days=DEFAULT_STALE_DAYS):
    project_paths = {_normal_path(p.get("path")) for p in projects or []
                     if isinstance(p, dict) and p.get("path")}
    matched = []
    for session in sessions or []:
        if not isinstance(session, dict):
            continue
        cwd = _normal_path(session.get("cwd") or session.get("project") or "")
        if cwd and cwd in project_paths:
            matched.append(session)
    live = [s for s in matched if s.get("live")]
    busy = [s for s in live if s.get("busy")]
    waiting = [s for s in live if s.get("waiting")]
    last_activity = max((str(s.get("updatedAt") or "") for s in matched), default="")
    reasons = []
    if _text(line.get("blocker")):
        reasons.append("blocker")
    if waiting:
        reasons.append("waiting")
    if not _text(line.get("next")):
        reasons.append("no_next")
    reviewed = line.get("reviewedAt") or 0
    stale_after_ms = max(1, int(stale_days)) * 24 * 60 * 60 * 1000
    if not isinstance(reviewed, (int, float)) or isinstance(reviewed, bool) \
            or reviewed <= 0 or now_ms - reviewed > stale_after_ms:
        reasons.append("stale_review")
    if waiting:
        status = "waiting"
    elif busy:
        status = "busy"
    elif live:
        status = "live"
    elif project_paths:
        status = "idle"
    else:
        status = "no_sessions"
    return {
        "liveCount": len(live),
        "busyCount": len(busy),
        "waitingCount": len(waiting),
        "lastActivityAt": last_activity,
        "status": status,
        "attentionReasons": reasons,
    }
