"""Read-only supervisor: deterministic snapshot collector, report validation and
scheduled trigger for a dedicated supervisor pi session (cwd: heiyunshan).

The supervisor never edits project code or the ledger; it only receives a bounded
snapshot and writes a schema-checked report through an incoming file that this module
validates before publishing to `~/.pi/eink/supervisor/brief.json`.
"""
import json
import math
import os
import re
import sqlite3
import subprocess
import threading
import time
import urllib.parse
from pathlib import Path

import control_cards
import work_ledger

PROMPT_VERSION = "supervisor_prompt_v7"
DEFAULTS = {
    "enabled": False,
    "sessionId": "",
    "projectCwd": str(Path.home() / "Documents" / "Program" / "heiyunshan"),
    "intervalSeconds": 86400,
    "quietStart": 23,
    "quietEnd": 8,
    "maxReportBytes": 200000,
    "model": "",
}
MAX_PROJECTS = 20
MAX_SUGGESTIONS_PER_PROJECT = 2
MAX_TEXT_FIELD = 800
MAX_SUMMARY = 300
MAX_PROGRESS = 120
MAX_RATIONALE = 80
MAX_QUOTE = 60
MAX_OPEN_LOOPS = 6
MAX_OPEN_LOOP_CHARS = 160
MAX_ZCODE_SESSIONS = 5
MAX_ZCODE_MEMORIES = 8
MAX_ZCODE_TEXT = 300
ALLOWED_EVIDENCE_KINDS = ("ledger", "session", "commit", "file", "test", "git", "memory")
HISTORY_KEEP = 30
_STATE_LOCK = threading.RLock()
_TRIGGER_LOCK = threading.RLock()
PENDING_REPORT_TIMEOUT_MS = 10 * 60 * 1000
REPORT_TOP_KEYS = {"schemaVersion", "generatedAt", "windowStart", "windowEnd",
                   "summary", "overallGoal", "projects", "openLoops"}
PROJECT_KEYS = {"lineId", "name", "status", "progress", "changes", "risks", "suggestions"}
CHANGE_KEYS = {"kind", "ref", "summary"}
SUGGESTION_KEYS = {"id", "title", "rationale", "nextAction", "evidence"}
EVIDENCE_KEYS = {"kind", "ref", "quote"}


def _dir(srv):
    return Path(getattr(srv, "SUPERVISOR_DIR", Path.home() / ".pi/eink/supervisor"))


def _config_path(srv):
    return Path(getattr(srv, "SUPERVISOR_CONFIG", Path.home() / ".pi/eink/supervisor.json"))


def incoming_path(srv, prompt_id):
    return _dir(srv) / ("incoming-%s.json" % prompt_id)


def brief_path(srv):
    return _dir(srv) / "brief.json"


def history_dir(srv):
    return _dir(srv) / "history"


def history_count(srv):
    """Retained brief archives (0 when there is no history directory)."""
    try:
        return len([p for p in history_dir(srv).iterdir()
                    if p.is_file() and p.suffix == ".json"])
    except OSError:
        return 0


def _log_event(srv, event: str, fields: dict) -> None:
    """`push.log` event. Callers without a token-file state dir (unit-test stubs) skip
    it so nothing is written into the real ~/.pi/eink."""
    if getattr(srv, "TOKEN_FILE", None) is None:
        return
    import push
    push.log_event(srv, event, fields)


def _prune_history(history: Path, keep: Path) -> None:
    """Keep the newest HISTORY_KEEP archives by filename; the one just written stays."""
    files = sorted(p for p in history.glob("*.json") if p.is_file())
    for stale in files[:-HISTORY_KEEP] if len(files) > HISTORY_KEEP else []:
        if stale != keep:
            stale.unlink(missing_ok=True)


def _archive_brief(srv, report, received_ms: int, prompt_id) -> int:
    """Archive a published brief (CONTROL_PLANE_STEP2_SPEC §7). Never raises and never
    blocks the publish: a failure is only a `push.log` event. → retained count."""
    try:
        history = history_dir(srv)
        history.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y-%m-%dT%H%M%S", time.localtime(received_ms / 1000.0))
        # ASCII only, as `g_control_cards.py` names the suffix `p<ms>` in production.
        safe_id = "".join(ch for ch in str(prompt_id or "")
                          if ch.isascii() and ch.isalnum())[:8]
        path = history / ("%s.%d.%s.json" % (stamp, int(received_ms), safe_id))
        data = json.dumps(report, ensure_ascii=False, indent=2).encode("utf-8")
        # O_EXCL: an equal generatedAt may publish again but never overwrites an archive.
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        dir_fd = os.open(str(history), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
        _prune_history(history, keep=path)
    except Exception as exc:
        _log_event(srv, "supervisor_archive_error", {"error": type(exc).__name__})
    return history_count(srv)


def snapshot_path(srv):
    return _dir(srv) / "snapshot.json"


def state_path(srv):
    return _dir(srv) / "state.json"


def write_json_path(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    work_ledger._atomic_write_json(path, data)


def write_json(srv, name, data):
    write_json_path(_dir(srv) / name, data)


def _read_json(path):
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except Exception:
        return None


def load_config(srv):
    raw = _read_json(_config_path(srv)) or {}
    cfg = dict(DEFAULTS)
    cfg.update({k: v for k, v in raw.items() if k in DEFAULTS})
    cfg["enabled"] = cfg.get("enabled") is True
    for key in ("intervalSeconds", "quietStart", "quietEnd", "maxReportBytes"):
        try:
            cfg[key] = int(cfg[key])
        except Exception:
            cfg[key] = DEFAULTS[key]
    cfg["sessionId"] = str(cfg.get("sessionId") or "").strip()
    cfg["projectCwd"] = str(cfg.get("projectCwd") or DEFAULTS["projectCwd"])
    cfg["model"] = str(cfg.get("model") or "").strip()
    return cfg


def _load_state(srv):
    state = _read_json(state_path(srv)) or {}
    return state if isinstance(state, dict) else {}


def _save_state(srv, state):
    write_json_path(state_path(srv), state)


def _state_snapshot(srv):
    with _STATE_LOCK:
        return _load_state(srv)


def brief_payload(srv):
    with _STATE_LOCK:
        brief = _read_json(brief_path(srv))
        state = _load_state(srv)
    if brief is not None:
        generated = brief.get("generatedAt")
        # Use the server receive time when available so a model-supplied timestamp
        # cannot pin the brief unread forever (or mark future briefs read).
        marker = state.get("lastSuccessAt") or state.get("lastBriefAt") or generated
        last_read = state.get("lastReadAt") or 0
        read = isinstance(marker, (int, float)) and last_read >= marker
        return {
            "state": "ready",
            "generatedAt": generated,
            "read": bool(read),
            "report": brief,
            "error": state.get("lastError") or None,
            "historyCount": history_count(srv),
        }
    err = str(state.get("lastError") or "")
    cfg = load_config(srv)
    if not cfg.get("enabled") or not cfg.get("sessionId"):
        status = "disabled"
    elif err.startswith("report_invalid"):
        status = "invalid"
    elif err and err != "disabled":
        status = "unavailable"
    else:
        status = "never"
    return {"state": status, "generatedAt": None, "read": True,
            "report": None, "error": err or None, "historyCount": history_count(srv)}


def is_unread(srv):
    payload = brief_payload(srv)
    return payload.get("state") == "ready" and not payload.get("read")


def mark_read(srv, now_ms=None):
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    with _STATE_LOCK:
        state = _load_state(srv)
        # Marking read must clear the current brief even if the clock moved backwards.
        effective = max(now, int(state.get("lastSuccessAt") or 0))
        state["lastReadAt"] = effective
        _save_state(srv, state)
        return effective


def _refs_by_line(snapshot):
    refs = {}
    if not isinstance(snapshot, dict):
        return refs
    for line in snapshot.get("watchlist") or []:
        if isinstance(line, dict) and line.get("lineId"):
            refs.setdefault(str(line["lineId"]), {k: set() for k in ALLOWED_EVIDENCE_KINDS})
            refs[str(line["lineId"])]["ledger"].add(str(line["lineId"]))
    for project in snapshot.get("projects") or []:
        if not isinstance(project, dict):
            continue
        line_id = str(project.get("lineId") or "")
        if not line_id:
            continue
        bucket = refs.setdefault(line_id, {k: set() for k in ALLOWED_EVIDENCE_KINDS})
        bucket["ledger"].add(line_id)
        git = project.get("git") if isinstance(project.get("git"), dict) else {}
        last = git.get("lastCommit") if isinstance(git.get("lastCommit"), dict) else {}
        if last.get("sha"):
            bucket["commit"].add(str(last["sha"]))
        if git.get("branch"):
            bucket["git"].add(str(git["branch"]))
        sessions = project.get("sessions") if isinstance(project.get("sessions"), dict) else {}
        for item in sessions.get("recent") or []:
            if isinstance(item, dict) and item.get("id"):
                bucket["session"].add(str(item["id"]))
        zcode = project.get("zcode") if isinstance(project.get("zcode"), dict) else {}
        zsessions = zcode.get("sessions") if isinstance(zcode.get("sessions"), dict) else {}
        for item in (zsessions.get("recent") or []) + (zsessions.get("windowSessions") or []):
            if isinstance(item, dict) and item.get("id"):
                bucket["session"].add(str(item["id"]))
        for item in zcode.get("memories") or []:
            if isinstance(item, dict) and item.get("name"):
                bucket["memory"].add(str(item["name"]))
        for item in project.get("files") or []:
            if isinstance(item, str) and item:
                bucket["file"].add(item)
        for item in project.get("tests") or []:
            if isinstance(item, str) and item:
                bucket["test"].add(item)
            elif isinstance(item, dict) and item.get("path"):
                bucket["test"].add(str(item["path"]))
    return refs


def allowed_refs(snapshot):
    """Union of all allowlisted refs (kept for diagnostics/tests)."""
    out = {kind: set() for kind in ALLOWED_EVIDENCE_KINDS}
    for bucket in _refs_by_line(snapshot).values():
        for kind in ALLOWED_EVIDENCE_KINDS:
            out[kind].update(bucket.get(kind) or set())
    return out


def _valid_text(value, limit=MAX_TEXT_FIELD, required=True):
    if not isinstance(value, str) or len(value) > limit:
        return False
    return bool(value.strip()) if required else True


def _valid_int(value):
    return type(value) is int and math.isfinite(value)


def _finite_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def _exact_keys(obj, keys):
    return isinstance(obj, dict) and set(obj.keys()) == set(keys)


def validate_report(report, snapshot):
    """Return (ok, error) for a structured supervisor report (strict schema)."""
    snap = snapshot if isinstance(snapshot, dict) else {}
    if not isinstance(report, dict):
        return False, "report must be object"
    if not set(report.keys()) <= REPORT_TOP_KEYS:
        return False, "unexpected report field"
    for key in ("schemaVersion", "generatedAt", "summary", "projects"):
        if key not in report:
            return False, "%s required" % key
    if type(report.get("schemaVersion")) is not int or report.get("schemaVersion") != 1:
        return False, "schemaVersion must be 1"
    generated = report.get("generatedAt")
    if not _valid_int(generated) or generated <= 0:
        return False, "generatedAt must be positive integer ms"
    snap_generated = snap.get("generatedAt")
    if _valid_int(snap_generated) and snap_generated > 0 \
            and abs(generated - snap_generated) > 24 * 60 * 60 * 1000:
        return False, "generatedAt outside snapshot window"
    for key in ("windowStart", "windowEnd"):
        if key in report:
            value = report.get(key)
            if not _finite_number(value) or value < 0:
                return False, "%s must be non-negative number" % key
    if not _valid_text(report.get("summary"), MAX_SUMMARY):
        return False, "summary too long or missing (max %d chars)" % MAX_SUMMARY
    if "overallGoal" in report and not _valid_text(report.get("overallGoal"), 600):
        return False, "overallGoal invalid"
    open_loops = report.get("openLoops", [])
    if not isinstance(open_loops, list) or len(open_loops) > MAX_OPEN_LOOPS:
        return False, "openLoops must be a list of at most %d items" % MAX_OPEN_LOOPS
    for item in open_loops:
        if not _valid_text(item, MAX_OPEN_LOOP_CHARS):
            return False, "openLoops entries must be 1-%d char strings" % MAX_OPEN_LOOP_CHARS
    projects = report.get("projects")
    if not isinstance(projects, list) or len(projects) > MAX_PROJECTS:
        return False, "projects list required"
    refs_by_line = _refs_by_line(snap)
    seen_lines, seen_suggestion_ids = set(), set()
    for project in projects:
        if not isinstance(project, dict):
            return False, "project must be object"
        if not _exact_keys(project, PROJECT_KEYS):
            return False, "project fields invalid"
        line_id = project.get("lineId")
        if not _valid_text(line_id, 200) or line_id not in refs_by_line:
            return False, "unknown project lineId"
        if line_id in seen_lines:
            return False, "duplicate project lineId"
        seen_lines.add(line_id)
        if not _valid_text(project.get("name"), 200):
            return False, "project name required"
        if not _valid_text(project.get("status"), 50):
            return False, "project status required"
        if not isinstance(project.get("progress"), str) or len(project.get("progress")) > MAX_PROGRESS:
            return False, "project progress invalid (max %d chars)" % MAX_PROGRESS
        refs = refs_by_line[line_id]
        changes = project.get("changes")
        if not isinstance(changes, list) or len(changes) > 20:
            return False, "changes list required"
        for change in changes:
            if not _exact_keys(change, CHANGE_KEYS):
                return False, "change fields invalid"
            kind, ref = change.get("kind"), change.get("ref")
            if kind not in ALLOWED_EVIDENCE_KINDS:
                return False, "change kind invalid"
            if not _valid_text(ref, 500) or ref not in refs.get(kind, set()):
                return False, "unknown change ref"
            if not _valid_text(change.get("summary"), MAX_TEXT_FIELD):
                return False, "change summary required"
        risks = project.get("risks")
        if not isinstance(risks, list) or len(risks) > 20:
            return False, "risks list required"
        for risk in risks:
            if not _valid_text(risk, MAX_TEXT_FIELD):
                return False, "risk must be non-empty string"
        suggestions = project.get("suggestions")
        if not isinstance(suggestions, list) or len(suggestions) > MAX_SUGGESTIONS_PER_PROJECT:
            return False, "suggestions list required"
        for suggestion in suggestions:
            if not _exact_keys(suggestion, SUGGESTION_KEYS):
                return False, "suggestion fields invalid"
            for key in ("id", "title", "nextAction"):
                if not _valid_text(suggestion.get(key), MAX_TEXT_FIELD):
                    return False, "suggestion %s required" % key
            if not _valid_text(suggestion.get("rationale"), MAX_RATIONALE):
                return False, "suggestion rationale required (max %d chars)" % MAX_RATIONALE
            key = (line_id, suggestion.get("id"))
            if key in seen_suggestion_ids:
                return False, "duplicate suggestion id"
            seen_suggestion_ids.add(key)
            evidence = suggestion.get("evidence")
            if not isinstance(evidence, list) or not evidence or len(evidence) > 2:
                return False, "suggestion evidence required (1-2 items)"
            for item in evidence:
                if not _exact_keys(item, EVIDENCE_KEYS):
                    return False, "evidence fields invalid"
                kind, ref = item.get("kind"), item.get("ref")
                if kind not in ALLOWED_EVIDENCE_KINDS:
                    return False, "evidence kind invalid: %s" % kind
                if not _valid_text(ref, 500) or ref not in refs.get(kind, set()):
                    return False, "unknown evidence ref: %s:%s" % (kind, ref)
                if not _valid_text(item.get("quote"), MAX_QUOTE):
                    return False, "evidence quote required (max %d chars)" % MAX_QUOTE
    return True, None


def _git_summary(path):
    """Read-only bounded git summary; launchd-safe absolute binary + timeout."""
    git = "/usr/bin/git" if os.path.exists("/usr/bin/git") else "git"
    empty = {"available": False, "branch": "", "dirty": False, "ahead": 0, "behind": 0,
             "lastCommit": {"sha": "", "subject": "", "at": ""}}

    def run(args):
        try:
            res = subprocess.run(  # noqa: S603 - fixed git binary + literal args, read-only
                [git, "-C", str(path)] + args, capture_output=True, text=True, timeout=2.0)
            return res.stdout.strip() if res.returncode == 0 else ""
        except Exception:
            return ""

    status = run(["status", "--porcelain=v2", "--branch"])
    if not status:
        return empty
    branch = ""
    ahead = behind = 0
    dirty = False
    for line in status.splitlines():
        if line.startswith("# branch.head "):
            branch = line.split(" ", 2)[2].strip()
        elif line.startswith("# branch.ab "):
            for token in line.split()[2:]:
                if token.startswith("+"):
                    try:
                        ahead = int(token[1:])
                    except ValueError:
                        pass
                elif token.startswith("-"):
                    try:
                        behind = int(token[1:])
                    except ValueError:
                        pass
        elif line and not line.startswith("#"):
            dirty = True
    commit_raw = run(["log", "-1", "--format=%H%x00%s%x00%cI"])
    sha = subject = at = ""
    if commit_raw:
        parts = commit_raw.split("\x00")
        if len(parts) >= 3:
            sha, subject, at = parts[0], parts[1], parts[2]
    return {"available": True, "branch": branch, "dirty": dirty,
            "ahead": ahead, "behind": behind,
            "lastCommit": {"sha": sha, "subject": subject, "at": at}}


def _project_files(path):
    out = []
    root = Path(str(path))
    for name in ("README.md", "AGENTS.md", "DESIGN.md", "CHANGELOG.md"):
        try:
            if (root / name).is_file():
                out.append(name)
        except OSError:
            pass
    docs = root / "docs"
    try:
        if docs.is_dir():
            for child in sorted(docs.iterdir())[:20]:
                if child.is_file() and child.suffix.lower() in (".md", ".txt"):
                    out.append("docs/" + child.name)
    except OSError:
        pass
    return out[:30]


def _normal_path(value):
    raw = str(value or "").strip()
    if not raw:
        return ""
    try:
        return os.path.realpath(os.path.abspath(os.path.expanduser(raw)))
    except Exception:
        return raw


def _zcode_dir(srv):
    override = getattr(srv, "ZCODE_DIR", None)
    if override:
        return Path(override)
    env = os.environ.get("EINK_ZCODE_DIR")
    return Path(env) if env else Path.home() / ".zcode" / "cli"


def _zcode_iso(ms):
    try:
        value = int(ms)
    except Exception:
        return ""
    if value <= 0:
        return ""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(value / 1000.0))


def _zcode_clean(value, limit=MAX_ZCODE_TEXT):
    return " ".join(str(value or "").split())[:limit]


def _parse_memory_md(raw):
    """Parse a zcode memory markdown file: YAML-ish frontmatter + body."""
    meta = {}
    body = raw
    if raw.startswith("---"):
        parts = raw.split("---", 2)
        if len(parts) == 3:
            for line in parts[1].splitlines():
                if ":" not in line:
                    continue
                key, _sep, value = line.partition(":")
                key = key.strip().lower()
                if key in ("name", "description", "type", "updated"):
                    meta[key] = value.strip().strip('"').strip("'")
            body = parts[2]
    body = re.sub(r"\[(?:Current Memory|Memory History)\]", " ", body)
    return meta, body


def _zcode_memories(srv, path):
    """Read-only bounded zcode project memories (markdown files under memories/projects)."""
    base = Path(str(path)).name
    if not base:
        return [], False
    root = _zcode_dir(srv) / "memories" / "projects"
    try:
        dirs = [d for d in root.iterdir()
                if d.is_dir() and re.fullmatch(re.escape(base) + r"-[0-9a-f]{8,32}", d.name)]
    except OSError:
        return [], False
    if not dirs:
        return [], False
    try:
        dirs.sort(key=lambda d: d.stat().st_mtime, reverse=True)
    except OSError:
        pass
    out = []
    for project_dir in dirs[:1]:
        mem_dir = project_dir / "memory"
        if not mem_dir.is_dir():
            continue
        files = []
        try:
            for item in mem_dir.iterdir():
                if item.is_file() and item.suffix.lower() == ".md" and item.name != "MEMORY.md":
                    files.append(item)
        except OSError:
            continue
        if not files:
            continue
        try:
            files.sort(key=lambda f: f.stat().st_mtime, reverse=True)
        except OSError:
            pass
        for item in files[:MAX_ZCODE_MEMORIES]:
            try:
                raw = item.read_text(encoding="utf-8", errors="ignore")[:4000]
            except OSError:
                continue
            meta, body = _parse_memory_md(raw)
            out.append({
                "name": _zcode_clean(meta.get("name") or item.stem, 120),
                "description": _zcode_clean(meta.get("description"), 240),
                "type": _zcode_clean(meta.get("type"), 40),
                "updated": _zcode_clean(meta.get("updated"), 40),
                "excerpt": _zcode_clean(body, MAX_ZCODE_TEXT),
            })
    return out, True


def _zcode_sessions(srv, path, now_ms):
    """Read-only bounded zcode session rows + last assistant text for a project directory."""
    empty = {"total": 0, "childCount": 0, "windowCount": 0, "lastActivityAt": "",
             "recent": [], "windowSessions": []}
    db_path = _zcode_dir(srv) / "db" / "db.sqlite"
    try:
        if not db_path.is_file():
            return empty, False
    except OSError:
        return empty, False
    variants = []
    for value in (str(path), _normal_path(path)):
        if value and value not in variants:
            variants.append(value)
    if not variants:
        return empty, False
    paths = [variants[0], variants[-1]]
    conn = None
    try:
        conn = sqlite3.connect("%s?mode=ro" % db_path.resolve().as_uri(), uri=True, timeout=1.0)
        conn.execute("PRAGMA query_only = ON")
        window_start = int(now_ms) - 24 * 60 * 60 * 1000
        # Subagent/workflow children and side chats are internal noise; only main
        # sessions represent real project progress and keep the snapshot small.
        row = conn.execute(
            "SELECT COUNT(*),"
            " SUM(CASE WHEN task_type NOT IN ('subagent_child','workflow_child','selection_side_chat')"
            " THEN 1 ELSE 0 END),"
            " SUM(CASE WHEN task_type NOT IN ('subagent_child','workflow_child','selection_side_chat')"
            " AND time_updated >= ? THEN 1 ELSE 0 END),"
            " MAX(CASE WHEN task_type NOT IN ('subagent_child','workflow_child','selection_side_chat')"
            " THEN time_updated ELSE 0 END)"
            " FROM session WHERE time_deleted IS NULL"
            " AND (directory IN (?, ?) OR owner_project_path IN (?, ?))",
            [window_start] + paths + paths,
        ).fetchone()
        raw_total = int(row[0] or 0) if row else 0
        total = int(row[1] or 0) if row else 0
        window_count = int(row[2] or 0) if row else 0
        max_updated = int(row[3] or 0) if row else 0
        recent = []
        rows = conn.execute(
            "SELECT id, title, time_updated, last_outcome FROM session"
            " WHERE time_deleted IS NULL"
            " AND task_type NOT IN ('subagent_child','workflow_child','selection_side_chat')"
            " AND (directory IN (?, ?) OR owner_project_path IN (?, ?))"
            " ORDER BY time_updated DESC LIMIT ?",
            paths + paths + [MAX_ZCODE_SESSIONS],
        ).fetchall()
        for sid, title, updated, outcome in rows:
            progress = ""
            try:
                part = conn.execute(
                    "SELECT json_extract(p.data, '$.text') FROM part p"
                    " JOIN message m ON m.id = p.message_id"
                    " WHERE p.session_id = ? AND json_extract(m.data, '$.role') = 'assistant'"
                    " AND json_extract(p.data, '$.type') = 'text'"
                    " AND length(trim(coalesce(json_extract(p.data, '$.text'), ''))) > 0"
                    " ORDER BY m.sequence DESC, p.sequence DESC LIMIT 1",
                    (sid,),
                ).fetchone()
                if part and part[0]:
                    progress = _zcode_clean(part[0], MAX_ZCODE_TEXT)
            except Exception:
                progress = ""
            recent.append({
                "id": str(sid or ""),
                "title": str(title or "")[:160],
                "updatedAt": _zcode_iso(updated),
                "outcome": str(outcome or "")[:40],
                "progress": progress,
            })
        window_sessions = []
        try:
            wrows = conn.execute(
                "SELECT id, title, time_updated, last_outcome FROM session"
                " WHERE time_deleted IS NULL"
                " AND task_type NOT IN ('subagent_child','workflow_child','selection_side_chat')"
                " AND (directory IN (?, ?) OR owner_project_path IN (?, ?))"
                " AND time_updated >= ? ORDER BY time_updated DESC LIMIT 12",
                paths + paths + [window_start],
            ).fetchall()
            for sid, title, updated, outcome in wrows:
                window_sessions.append({
                    "id": str(sid or ""),
                    "title": str(title or "")[:160],
                    "updatedAt": _zcode_iso(updated),
                    "outcome": str(outcome or "")[:40],
                })
        except Exception:
            window_sessions = []
        return {"total": total, "childCount": max(0, raw_total - total),
                "windowCount": window_count,
                "lastActivityAt": _zcode_iso(max_updated),
                "recent": recent, "windowSessions": window_sessions}, True
    except Exception:
        return empty, False
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def collect_snapshot(srv, now_ms=None, git_summary=None):
    """Collect the bounded read-only snapshot used by the supervisor prompt."""
    import api
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    portfolio = api._portfolio(srv) or {}
    live_payload = api._sessions(srv, "", "full", include_dead=False, with_state=True) or {}
    live_rows = live_payload.get("sessions") if isinstance(live_payload, dict) else []
    wb = api._workbench(srv, "full") or {}
    all_sessions, seen = [], set()
    for source in (live_rows, wb.get("attention") or [], [wb.get("focus")] if wb.get("focus") else [],
                   wb.get("recent") or []):
        for row in source:
            if not isinstance(row, dict):
                continue
            sid = str(row.get("id") or "")
            if not sid or sid in seen:
                continue
            seen.add(sid)
            all_sessions.append(row)
    watchlist, projects = [], []
    for line in portfolio.get("lines") or []:
        if not isinstance(line, dict) or len(projects) >= MAX_PROJECTS:
            continue
        line_id = str(line.get("id") or "")
        watchlist.append({"lineId": line_id, "name": str(line.get("name") or ""),
                          "dirs": list(line.get("dirs") or [])})
        for project in line.get("projects") or []:
            if not isinstance(project, dict) or len(projects) >= MAX_PROJECTS:
                continue
            path = str(project.get("path") or "")
            norm = _normal_path(path)
            matched = [s for s in all_sessions
                       if norm and _normal_path(s.get("cwd") or s.get("project")) == norm]
            matched.sort(key=lambda s: str(s.get("updatedAt") or ""), reverse=True)
            live = [s for s in matched if s.get("live")]
            summary = git_summary(path) if git_summary else _git_summary(path)
            recent = []
            for session in matched[:5]:
                item = {"id": str(session.get("id") or ""),
                        "title": str(session.get("title") or ""),
                        "updatedAt": str(session.get("updatedAt") or "")}
                todos = session.get("todos")
                if isinstance(todos, list):
                    item["todos"] = todos[:12]
                recent.append(item)
            zcode_sessions, zcode_db = _zcode_sessions(srv, path, now)
            zcode_memories, zcode_mem = _zcode_memories(srv, path)
            projects.append({
                "path": path,
                "name": str(project.get("name") or Path(path).name),
                "lineId": line_id,
                "git": summary,
                "zcode": {
                    "available": bool(zcode_db or zcode_mem),
                    "dbAvailable": zcode_db,
                    "memoriesAvailable": zcode_mem,
                    "sessions": zcode_sessions,
                    "memories": zcode_memories,
                },
                "sessions": {
                    "live": len(live),
                    "busy": sum(1 for s in live if s.get("busy")),
                    "waiting": sum(1 for s in live if s.get("waiting")),
                    "lastActivityAt": str(live[0].get("updatedAt") or "") if live else
                    (recent[0]["updatedAt"] if recent else ""),
                    "recent": recent,
                },
                "ledger": {
                    "next": str(line.get("next") or ""),
                    "blocker": str(line.get("blocker") or ""),
                    "reviewedAt": line.get("reviewedAt") or 0,
                },
                "files": _project_files(path),
            })
    prev_brief = _read_json(brief_path(srv))
    previous = None
    if isinstance(prev_brief, dict):
        prev_projects = []
        for item in prev_brief.get("projects") or []:
            if not isinstance(item, dict):
                continue
            prev_projects.append({
                "lineId": str(item.get("lineId") or "")[:200],
                "status": str(item.get("status") or "")[:50],
                "progress": str(item.get("progress") or "")[:MAX_PROGRESS],
                "changeRefs": [str(c.get("ref") or "")[:200]
                               for c in (item.get("changes") or [])
                               if isinstance(c, dict)][:8],
                "riskCount": len(item.get("risks") or []),
                "suggestionTitles": [str(x.get("title") or "")[:80]
                                     for x in (item.get("suggestions") or [])
                                     if isinstance(x, dict)][:4],
            })
        previous = {"generatedAt": prev_brief.get("generatedAt"),
                    "summary": str(prev_brief.get("summary") or "")[:600],
                    "projects": prev_projects,
                    "openLoops": [str(x)[:160] for x in (prev_brief.get("openLoops") or [])][:6]}
    return {
        "generatedAt": now,
        "windowStart": now - 24 * 60 * 60 * 1000,
        "watchlist": watchlist,
        "projects": projects,
        "previousBrief": previous,
    }


def build_prompt(snapshot_path, incoming_path, previous_brief_path, prompt_id):
    return (
        "You are the read-only project supervisor for this workspace. "
        "Prompt version: %s. Trigger id: %s.\n"
        "Read the ledger/project snapshot at: %s\n"
        "Read the previous valid brief (if any) at: %s\n"
        "Analyze real project progress, blockers and next steps. Evidence must only use "
        "lineIds/session ids/commit shas/files/branches present in the snapshot. Do not "
        "invent facts or modify files other than the report below. Do not run tools that "
        "write project code, send messages, fork sessions, or edit portfolio.json.\n"
        "Allowed evidence/change kind values are ONLY: ledger (ref = that project's "
        "lineId), session (ref = a session id from that project's sessions.recent OR "
        "zcode.sessions.recent OR zcode.sessions.windowSessions), commit (ref = that "
        "project's git.lastCommit.sha), "
        "file (ref = an entry in that project's files), git (ref = that project's "
        "git.branch), test (only if that project has tests), memory (ref = a memory "
        "name from that project's zcode.memories). Never use kind 'branch' (use 'git'), "
        "never use field names such as 'ledger.next' as a ref, and never cite a ref that "
        "is not literally present in the snapshot for that same project. Verify each "
        "kind/ref pair against the snapshot before writing.\n"
        "Each project also carries a read-only `zcode` section from the zcode agent "
        "harness (same workspace, both pi and zcode sessions count as project work): "
        "zcode.sessions.recent[] has zcode session id/title/updatedAt/progress (last "
        "assistant text excerpt); zcode.sessions.windowSessions[] lists main sessions "
        "from the last 24h (child/side-chat sessions are already excluded); "
        "zcode.memories[] has project memory name/description/excerpt; use them "
        "together with pi sessions/ledger/git to judge real progress.\n"
        "Readability rules (strict, write for a busy human reader): use plain Chinese "
        "sentences (project names may stay English). Do NOT put session ids, commit "
        "shas, file paths, branch names, tool names or raw ledger/log text in "
        "overallGoal, summary, progress, risks, suggestion title/rationale/nextAction "
        "or openLoops; keep technical references ONLY in evidence/change kind+ref+quote. "
        "summary should be 2-4 short lines separated by newlines, each starting with "
        "'- ', each line one plain-language change/decision and its human impact; avoid "
        "①②③ enumerations and long chains of clauses. overallGoal is ONE short sentence "
        "(<=80 Chinese chars / <=160 English chars) naming the shared mainline; do NOT "
        "enumerate every project or use lists in overallGoal. "
        "Brevity rules (hard caps, validated): write ONE line per project unless it "
        "actually changed. Compare against previousBrief: if a project's status/ledger "
        "blocker/next are unchanged AND it has no new commit, no new session and no new "
        "failure in this window, set status='unchanged', progress to one short line "
        "(<=40 chars, e.g. 'no change'), and leave changes/risks/suggestions empty. "
        "For changed projects: progress <=120 chars, rationale <=80 chars, evidence quote "
        "<=60 chars (pick a short substring of the snapshot text, not a paragraph), at "
        "most 2 suggestions per project with at most 2 evidence items each, and "
        "openLoops at most 6 entries of <=160 chars. summary <=300 chars: start with the "
        "<=3 must-see items (new blocker / new failure / shipped), then one clause for "
        "everything unchanged; do not restate background already in previousBrief. "
        "Write exactly one JSON object matching schemaVersion=1 with fields: generatedAt "
        "(integer ms near snapshot.generatedAt), windowStart, windowEnd, overallGoal, summary, "
        "projects[{lineId,name,status,progress,changes[{kind,ref,summary}],risks,"
        "suggestions[{id,title,rationale,nextAction,evidence[{kind,ref,quote}]}]}], "
        "openLoops (array of strings). "
        "summary MUST be <=300 chars, lead with what changed and which projects need "
        "attention next (do not narrate raw window sessions, do not repeat unchanged background). "
        "projects MUST include every project from snapshot.projects (up to 20). "
        "status MUST be one of: unchanged, live, active, busy, waiting, blocked, idle, done, completed, failed, paused. "
        "Every suggestion needs at least one evidence item "
        "with a non-empty quote. Maximum 20 projects and 2 suggestions per project. "
        "Write it to: %s\n"
        "If some data is unavailable, mention the limitation in risks instead of guessing."
    ) % (PROMPT_VERSION, prompt_id, snapshot_path, previous_brief_path, incoming_path)


def _default_send(srv, port, prompt):
    import api
    data = urllib.parse.urlencode({"text": prompt}).encode("utf-8")
    status, raw, _headers = api._bridge_request(srv, port, "POST", "/act/say",
                                                 data=data, lang="en", timeout=15.0)
    payload = api._parse_bridge_body(raw)
    ok = status < 400 and isinstance(payload, dict) and payload.get("ok") is True
    return {"ok": ok, "status": status}


def _in_quiet(hour, start, end):
    if start == end:
        return False
    if start < end:
        return start <= hour < end
    return hour >= start or hour < end


def _record_error(srv, reason, detail=""):
    with _STATE_LOCK:
        state = _load_state(srv)
        state["lastError"] = reason
        state["lastErrorDetail"] = str(detail or "")[:500]
        _save_state(srv, state)


def _unavailable(srv, reason="supervisor_unavailable", detail=""):
    _record_error(srv, reason, detail)
    return {"triggered": False, "reason": reason}


def _session_state(srv, port, state_for=None):
    if state_for is not None:
        return state_for(port)
    try:
        return srv.agent_state(port, timeout=0.25)
    except TypeError:
        return srv.agent_state(port)
    except Exception:
        return None


def _validate_session_identity(srv, sid, cfg, port_for):
    """Production guard: supervisor session must be a main bridge in projectCwd."""
    if port_for is not None:
        return None
    live_getter = getattr(srv, "live_bridges", None)
    if not callable(live_getter):
        return None
    try:
        live = live_getter() or {}
    except Exception:
        live = {}
    info = live.get(sid) if isinstance(live, dict) else None
    if not isinstance(info, dict):
        return "session not in live bridges"
    main_check = getattr(srv, "live_bridge_is_main", None)
    if callable(main_check):
        try:
            if not main_check(info):
                return "session is not a main session"
        except Exception:
            return "session main check failed"
    want = _normal_path(cfg.get("projectCwd"))
    got = _normal_path(info.get("cwd"))
    if want and got != want:
        return "session cwd mismatch"
    return None


def trigger_once(srv, now_ms=None, local_hour=None, send=None, port_for=None,
                 state_for=None, snapshot_builder=None, force=False):
    with _TRIGGER_LOCK:
        return _trigger_once_locked(
            srv, now_ms=now_ms, local_hour=local_hour, send=send, port_for=port_for,
            state_for=state_for, snapshot_builder=snapshot_builder, force=force)


def _trigger_once_locked(srv, now_ms=None, local_hour=None, send=None, port_for=None,
                         state_for=None, snapshot_builder=None, force=False):
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    cfg = load_config(srv)
    if not cfg["enabled"] or cfg["intervalSeconds"] <= 0:
        return {"triggered": False, "reason": "disabled"}
    hour = local_hour if local_hour is not None else time.localtime(now / 1000.0).tm_hour
    if not force and _in_quiet(hour, cfg["quietStart"], cfg["quietEnd"]):
        return {"triggered": False, "reason": "quiet"}
    try:
        control_cards.refresh_due(srv, now_ms=now)
    except Exception:
        pass
    sid = str(cfg.get("sessionId") or "")
    if not sid:
        return _unavailable(srv, "supervisor_unavailable", "sessionId missing")
    port = port_for(sid) if port_for else srv.bridge_port_for(sid)
    if not port:
        return _unavailable(srv, "supervisor_unavailable", "bridge offline")
    mismatch = _validate_session_identity(srv, sid, cfg, port_for)
    if mismatch:
        return _unavailable(srv, "supervisor_unavailable", mismatch)
    state = _session_state(srv, port, state_for)
    if not isinstance(state, dict):
        return _unavailable(srv, "supervisor_unavailable", "state unavailable")
    if state.get("idle") is False:
        return {"triggered": False, "reason": "busy"}
    with _STATE_LOCK:
        prev = _load_state(srv)
        if not force and prev.get("manualQueuedAt"):
            return {"triggered": False, "reason": "busy"}
        last_trigger = prev.get("lastTriggerAt") or 0
        if not force and isinstance(last_trigger, (int, float)) and last_trigger > 0 \
                and now - last_trigger < cfg["intervalSeconds"] * 1000:
            return {"triggered": False, "reason": "interval"}
    snapshot = snapshot_builder(srv) if snapshot_builder else collect_snapshot(srv, now_ms=now)
    write_json_path(snapshot_path(srv), snapshot)
    prompt_id = "p%d-%d" % (now, os.getpid())
    incoming = incoming_path(srv, prompt_id)
    prompt = build_prompt(str(snapshot_path(srv)), str(incoming),
                          str(brief_path(srv)), prompt_id)
    model = str(cfg.get("model") or "").strip()
    if model:
        model_prompt = "/model " + model
        switched = send(sid, model_prompt) if send is not None else _default_send(srv, port, model_prompt)
        if isinstance(switched, dict) and switched.get("ok") is False:
            return _unavailable(srv, "supervisor_unavailable", "model switch failed: %s" % model)
    if send is not None:
        result = send(sid, prompt)
    else:
        result = _default_send(srv, port, prompt)
    if isinstance(result, dict) and result.get("ok") is False:
        return _unavailable(srv, "bridge_error", str(result.get("status") or ""))
    with _STATE_LOCK:
        state_doc = _load_state(srv)
        state_doc.update({
            "lastTriggerAt": now,
            "lastPromptId": prompt_id,
            "lastIncomingPath": str(incoming),
            "pendingSince": now,
            "lastError": "",
            "lastErrorDetail": "",
        })
        _save_state(srv, state_doc)
    return {"triggered": True, "promptId": prompt_id, "sessionId": sid}


def request_manual_run(srv, now_ms=None, port_for=None, state_for=None, send=None,
                       snapshot_builder=None, spawn=True):
    """Quick preflight + queue a manual run; returns immediately for HTTP 202.

    Disabled is checked synchronously (409). Offline/busy return 503/409 without
    collecting snapshots or spawning git subprocesses on the request thread.
    """
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    cfg = load_config(srv)
    if not cfg["enabled"] or cfg["intervalSeconds"] <= 0:
        return {"accepted": False, "reason": "disabled"}
    sid = str(cfg.get("sessionId") or "")
    if not sid:
        return {"accepted": False, "reason": "supervisor_unavailable"}
    port = port_for(sid) if port_for else srv.bridge_port_for(sid)
    if not port:
        return {"accepted": False, "reason": "supervisor_unavailable"}
    mismatch = _validate_session_identity(srv, sid, cfg, port_for)
    if mismatch:
        return {"accepted": False, "reason": "supervisor_unavailable"}
    state = _session_state(srv, port, state_for)
    if not isinstance(state, dict):
        return {"accepted": False, "reason": "supervisor_unavailable"}
    if state.get("idle") is False:
        return {"accepted": False, "reason": "busy"}
    with _STATE_LOCK:
        doc = _load_state(srv)
        if doc.get("manualQueuedAt") or doc.get("lastPromptId"):
            return {"accepted": False, "reason": "busy"}
        doc["manualQueuedAt"] = now
        _save_state(srv, doc)

    def work():
        try:
            out = trigger_once(
                srv, now_ms=now, send=send, port_for=port_for, state_for=state_for,
                snapshot_builder=snapshot_builder, force=True)
            if not out.get("triggered"):
                reason = str(out.get("reason") or "")
                if reason and reason not in ("busy", "disabled", "interval", "quiet"):
                    _record_error(srv, reason, "manual run")
        except Exception as exc:
            _record_error(srv, "watcher_error", str(exc))
        finally:
            with _STATE_LOCK:
                doc2 = _load_state(srv)
                doc2.pop("manualQueuedAt", None)
                _save_state(srv, doc2)

    if spawn:
        threading.Thread(target=work, name="eink-supervisor-manual", daemon=True).start()
    else:
        work()
    return {"accepted": True}


def _clear_pending_fields(state):
    state["lastPromptId"] = ""
    state["pendingSince"] = 0
    state["lastIncomingPath"] = ""


def _fail_incoming(srv, code):
    with _STATE_LOCK:
        state = _load_state(srv)
        state["lastError"] = code
        _clear_pending_fields(state)
        _save_state(srv, state)


def process_incoming(srv, prompt_id, now_ms=None):
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    incoming = incoming_path(srv, prompt_id)
    cfg = load_config(srv)
    try:
        if incoming.stat().st_size > max(1024, int(cfg.get("maxReportBytes") or DEFAULTS["maxReportBytes"])):
            raise ValueError("report too large")
        report = json.loads(incoming.read_text(encoding="utf-8"))
    except Exception:
        _fail_incoming(srv, "report_invalid:unreadable")
        try:
            incoming.unlink()
        except OSError:
            pass
        return False
    snapshot = _read_json(snapshot_path(srv)) or {}
    ok, err = validate_report(report, snapshot)
    if not ok:
        _fail_incoming(srv, "report_invalid:%s" % (err or "invalid"))
        try:
            incoming.unlink()
        except OSError:
            pass
        return False
    if isinstance(report.get("generatedAt"), int) and report["generatedAt"] > now + 60 * 1000:
        _fail_incoming(srv, "report_invalid:future generatedAt")
        try:
            incoming.unlink()
        except OSError:
            pass
        return False
    with _STATE_LOCK:
        state = _load_state(srv)
        prev_brief = _read_json(brief_path(srv))
        prev_generated = prev_brief.get("generatedAt") if isinstance(prev_brief, dict) else None
        if _valid_int(prev_generated) and report.get("generatedAt", 0) < prev_generated:
            state["lastError"] = "report_invalid:stale generatedAt"
            _clear_pending_fields(state)
            _save_state(srv, state)
            try:
                incoming.unlink()
            except OSError:
                pass
            return False
        write_json_path(brief_path(srv), report)
        state["lastReportGeneratedAt"] = report.get("generatedAt")
        state["lastBriefAt"] = report.get("generatedAt")
        state["lastSuccessAt"] = now
        state["lastError"] = ""
        state["lastErrorDetail"] = ""
        _clear_pending_fields(state)
        _save_state(srv, state)
    _archive_brief(srv, report, now, prompt_id)
    try:
        incoming.unlink()
    except OSError:
        pass
    return True


def poll_once(srv, now_ms=None):
    """One watcher pass: process pending incoming report, else maybe trigger."""
    now = int(now_ms if now_ms is not None else time.time() * 1000)
    state = _state_snapshot(srv)
    if state.get("manualQueuedAt"):
        return {"polled": "manual"}
    prompt_id = str(state.get("lastPromptId") or "")
    if prompt_id:
        if incoming_path(srv, prompt_id).exists():
            if process_incoming(srv, prompt_id, now_ms=now):
                return {"polled": "report", "ok": True}
            return {"polled": "report", "ok": False}
        pending_since = state.get("pendingSince") or state.get("lastTriggerAt") or 0
        if isinstance(pending_since, (int, float)) and now - pending_since < PENDING_REPORT_TIMEOUT_MS:
            return {"polled": "pending"}
        with _STATE_LOCK:
            latest = _load_state(srv)
            latest["lastError"] = "report_timeout"
            _clear_pending_fields(latest)
            _save_state(srv, latest)
        return {"polled": "timeout"}
    return trigger_once(srv, now_ms=now)


def start_watcher(server_module, interval_seconds=30.0):
    def loop():
        while True:
            time.sleep(interval_seconds)
            try:
                poll_once(server_module)
            except Exception as exc:
                try:
                    _record_error(server_module, "watcher_error", str(exc))
                except Exception:
                    pass
    try:
        cfg = load_config(server_module)
        print("supervisor: watcher started (enabled=%s, interval=%ds)" % (
            "true" if cfg.get("enabled") else "false", int(cfg.get("intervalSeconds") or 0)),
            flush=True)
    except Exception:
        pass
    thread = threading.Thread(target=loop, name="eink-supervisor", daemon=True)
    thread.start()
    return thread
