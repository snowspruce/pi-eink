"""agent-autoloop decision cards: read-only hub polling + decision forwarding.

The local hub (`127.0.0.1:3350`) authenticates with an **owner key** that can also
pause rules and cancel runs, so the viewer is a trusted-owner component here: only
`answer`/`resolve` are exposed, the hub URL must be loopback HTTP or HTTPS, and the
key is re-read per request from the configured path and never logged or returned.

Every open card is mirrored into an in-memory snapshot for `GET /api/v1/autoloop`;
new open cards are pushed through `push.notify` (`kind=autoloop`, `PI_AUTOLOOP`).
Push state is persisted in `~/.pi/eink/autoloop-notified.json` so cards created
while the viewer was down (or the hub was unreachable) are caught up on recovery
instead of being swallowed by a fresh baseline.
"""

import copy
import datetime
import json
import os
import re
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

import push

DEFAULTS = {
    "enabled": False,
    "url": "http://127.0.0.1:3350",
    "owner_key_path": "~/.agent-autoloop/config.json",
    "poll_secs": 20,
}
POLL_MIN = 5
POLL_MAX = 600
HUB_TIMEOUT = 5.0
RECONCILE_TIMEOUT = 3.0
BODY_MAX = 16_384
CURSOR_MAX = 200
CATCHUP_MAX_AGE = 24 * 3600
RECENT_LIMIT = 10
TEXT_MAX = 500
REASON_MAX = 1000
PUSH_KINDS = ("ask", "notice")
ERROR_CODES = ("disabled", "invalid_url", "owner_key_missing", "hub_auth_failed",
               "hub_unreachable", "hub_bad_response")
CARD_KEYS = ("id", "version", "kind", "state", "title", "text", "options", "recommend",
             "rule", "lane", "tags", "createdAt", "decidedAt", "closedAt", "choice",
             "answer", "by")
RECENT_KEYS = ("id", "kind", "state", "title", "rule", "by", "choice",
               "decidedAt", "closedAt")

_CARD_ID_RE = re.compile(r"^[1-9][0-9]{0,18}$")
_LOCK = threading.RLock()
_SNAPSHOTS = {}   # key(srv) -> {"gen": int, "snapshot": dict | None}
_CURSORS = {}     # key(srv) -> {"seen": [int], "pending": [int], "lastOkAt": str | None, ...}
_WATCHERS = {}    # key(srv) -> threading.Thread


# ---------------------------------------------------------------- paths/config


def config_path(srv) -> Path:
    path = getattr(srv, "AUTOLOOP_CONFIG", None)
    return Path(path) if path else Path.home() / ".pi/eink/autoloop.json"


def state_path(srv) -> Path:
    path = getattr(srv, "AUTOLOOP_STATE", None)
    return Path(path) if path else Path.home() / ".pi/eink/autoloop-notified.json"


def _key(srv) -> str:
    """Stable per-instance cache key: the config path.

    `srv` can be the server module, a test proxy that rebuilds on every request, or a
    plain namespace; the configured path is the one identity they all agree on."""
    return str(config_path(srv))


def _read_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None


def allowed_url(url) -> bool:
    """Owner key security boundary: loopback HTTP or HTTPS only (no plaintext remote)."""
    try:
        parts = urlsplit(str(url or ""))
    except Exception:
        return False
    host = (parts.hostname or "").lower()
    if parts.scheme == "https":
        return bool(host)
    if parts.scheme == "http":
        return host in ("127.0.0.1", "localhost", "::1")
    return False


def load_config(srv) -> dict:
    """Read `autoloop.json` once per call; invalid URL downgrades to disabled."""
    raw = _read_json(config_path(srv))
    cfg = dict(DEFAULTS)
    if isinstance(raw, dict):
        for key in DEFAULTS:
            if key in raw:
                cfg[key] = raw[key]
    cfg["enabled"] = cfg.get("enabled") is True
    cfg["url"] = str(cfg.get("url") or DEFAULTS["url"]).strip()
    cfg["owner_key_path"] = str(cfg.get("owner_key_path") or DEFAULTS["owner_key_path"])
    try:
        cfg["poll_secs"] = int(cfg.get("poll_secs") or DEFAULTS["poll_secs"])
    except (TypeError, ValueError):
        cfg["poll_secs"] = DEFAULTS["poll_secs"]
    cfg["poll_secs"] = max(POLL_MIN, min(POLL_MAX, cfg["poll_secs"]))
    cfg["error"] = None
    if cfg["enabled"] and not allowed_url(cfg["url"]):
        cfg["enabled"] = False
        cfg["error"] = "invalid_url"
    if not cfg["enabled"] and not cfg["error"]:
        cfg["error"] = "disabled"
    return cfg


def read_owner_key(cfg) -> str:
    """Only the `owner` field is used; worker/source/channel keys stay unread."""
    path = Path(os.path.expanduser(str(cfg.get("owner_key_path") or "")))
    data = _read_json(path)
    if not isinstance(data, dict):
        return ""
    return str(data.get("owner") or "")


# ------------------------------------------------------------------- snapshots


def _initial_snapshot() -> dict:
    return {"enabled": True, "ok": None, "error": None, "cards": [], "recent": [],
            "status": None, "fetched_at": 0}


def _disabled_snapshot(cfg) -> dict:
    return {"enabled": False, "ok": False, "error": cfg.get("error") or "disabled",
            "cards": [], "recent": [], "status": None, "fetched_at": 0}


def _error_snapshot(error: str) -> dict:
    return {"enabled": True, "ok": False, "error": error, "cards": [], "recent": [],
            "status": None, "fetched_at": 0}


def reset(srv) -> None:
    """Test/rollback helper: forget the cached snapshot, cursor and watcher for `srv`."""
    key = _key(srv)
    with _LOCK:
        _SNAPSHOTS.pop(key, None)
        _CURSORS.pop(key, None)
        _WATCHERS.pop(key, None)


def snapshot(srv):
    with _LOCK:
        entry = _SNAPSHOTS.get(_key(srv))
        if not entry or not entry.get("snapshot"):
            return None
        return copy.deepcopy(entry["snapshot"])


def _next_gen(srv) -> int:
    with _LOCK:
        entry = _SNAPSHOTS.setdefault(_key(srv), {"gen": 0, "snapshot": None})
        entry["gen"] += 1
        return entry["gen"]


def _commit(srv, gen: int, snap: dict) -> bool:
    """Only a commit from the newest in-flight fetch wins (single-flight)."""
    with _LOCK:
        entry = _SNAPSHOTS.setdefault(_key(srv), {"gen": 0, "snapshot": None})
        if gen < entry["gen"]:
            return False
        entry["gen"] = gen
        entry["snapshot"] = snap
        return True


# --------------------------------------------------------------- field mapping


def _text(value) -> str:
    return "" if value is None else str(value)


def _opt_text(value):
    if value is None:
        return None
    return value if isinstance(value, str) else str(value)


def _opt_int(value):
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and value.is_integer():
        return int(value)
    try:
        return int(str(value).strip())
    except Exception:
        return None


def _int_val(value, default: int = 0) -> int:
    got = _opt_int(value)
    return default if got is None else got


def _str_list(value) -> list:
    if not isinstance(value, list):
        return []
    return [str(item) for item in value if isinstance(item, (str, int, float))
            and not isinstance(item, bool)]


def _card_view(raw):
    if not isinstance(raw, dict):
        return None
    card_id = _opt_int(raw.get("id"))
    if card_id is None or card_id <= 0:
        return None
    return {
        "id": card_id,
        "version": _int_val(raw.get("version")),
        "kind": _text(raw.get("kind")),
        "state": _text(raw.get("state")),
        "title": _text(raw.get("title")),
        "text": _text(raw.get("text")),
        "options": _str_list(raw.get("options")),
        "recommend": _opt_int(raw.get("recommend")),
        "rule": _text(raw.get("rule")),
        "lane": _text(raw.get("lane")),
        "tags": _str_list(raw.get("tags")),
        "createdAt": _text(raw.get("createdAt")),
        "decidedAt": _opt_text(raw.get("decidedAt")),
        "closedAt": _opt_text(raw.get("closedAt")),
        "choice": _opt_int(raw.get("choice")),
        "answer": _opt_text(raw.get("answer")),
        "by": _opt_text(raw.get("by")),
    }


def _recent_view(raw):
    if not isinstance(raw, dict):
        return None
    card_id = _opt_int(raw.get("id"))
    if card_id is None or card_id <= 0:
        return None
    return {
        "id": card_id,
        "kind": _text(raw.get("kind")),
        "state": _text(raw.get("state")),
        "title": _text(raw.get("title")),
        "rule": _text(raw.get("rule")),
        "by": _opt_text(raw.get("by")),
        "choice": _opt_int(raw.get("choice")),
        "decidedAt": _opt_text(raw.get("decidedAt")),
        "closedAt": _opt_text(raw.get("closedAt")),
    }


def _build_snapshot(payload: dict, fetched_at) -> dict:
    raw_cards = payload.get("cards") if isinstance(payload.get("cards"), list) else []
    cards = [c for c in (_card_view(item) for item in raw_cards) if c is not None]
    raw_recent = payload.get("recentCards") if isinstance(payload.get("recentCards"), list) else []
    recent = [c for c in (_recent_view(item) for item in raw_recent[:RECENT_LIMIT])
              if c is not None]

    totals = payload.get("totals") if isinstance(payload.get("totals"), dict) else {}
    spending = payload.get("spending") if isinstance(payload.get("spending"), dict) else {}
    today = spending.get("today") if isinstance(spending.get("today"), dict) else {}
    missing = _int_val(today.get("missingCost"))
    cost = today.get("cost")
    cost_today = None
    if missing == 0 and isinstance(cost, (int, float)) and not isinstance(cost, bool):
        cost_today = float(cost)
    open_cards = _opt_int(totals.get("attention"))
    if open_cards is None:
        open_cards = len(cards)
    status = {
        "running": _int_val(totals.get("running")),
        "queued": _int_val(totals.get("queued")),
        "doneToday": _int_val(totals.get("doneToday")),
        "openCards": open_cards,
        "costToday": cost_today,
        "costMissing": missing,
        "updatedAt": int(fetched_at),
    }
    return {"enabled": True, "ok": True, "error": None, "cards": cards,
            "recent": recent, "status": status, "fetched_at": int(fetched_at)}


def overview(srv, caps: str = "full") -> dict:
    """Response body for `GET /api/v1/autoloop`; readonly devices see status only."""
    snap = snapshot(srv)
    if snap is None:
        cfg = load_config(srv)
        snap = _initial_snapshot() if cfg["enabled"] else _disabled_snapshot(cfg)
    out = {"enabled": bool(snap["enabled"]), "ok": snap["ok"], "error": snap["error"],
           "cards": [], "recent": [], "status": snap["status"]}
    if snap["enabled"] and caps == "full":
        out["cards"] = snap["cards"]
        out["recent"] = snap["recent"]
    return out


# -------------------------------------------------------------------- hub HTTP


class HubError(Exception):
    """Pre-flight / transport failure (never an HTTP status from the hub)."""

    def __init__(self, error: str):
        super().__init__(error)
        self.error = error


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: it would forward the Authorization header elsewhere."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())


def _loads(raw):
    try:
        return json.loads(raw.decode("utf-8"))
    except Exception:
        return None


def _call(cfg, method: str, path: str, body=None, timeout=None):
    """One hub call → (status, parsed JSON | None).

    Raises HubError('owner_key_missing') before sending or HubError('hub_unreachable')
    on transport errors/timeouts; HTTP 4xx/5xx come back as (status, payload).
    """
    key = read_owner_key(cfg)
    if not key:
        raise HubError("owner_key_missing")
    headers = {"Authorization": "Bearer " + key, "Accept": "application/json"}
    data = None
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(cfg["url"].rstrip("/") + path, data=data,
                                 headers=headers, method=method)
    wait = HUB_TIMEOUT if timeout is None else timeout
    try:
        with _OPENER.open(req, timeout=wait) as resp:
            return resp.status, _loads(resp.read())
    except urllib.error.HTTPError as exc:
        try:
            raw = exc.read()
        except Exception:
            raw = b""
        try:
            exc.close()
        except Exception:
            pass
        return exc.code, _loads(raw)
    except Exception as exc:
        raise HubError("hub_unreachable") from exc


# ----------------------------------------------------------------------- cursor


def _iso(stamp: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(stamp))


def _parse_iso(value):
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
    return parsed.timestamp()


def _write_atomic(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp.%d" % os.getpid())
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, separators=(",", ":"))
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, path)


def _id_list(value) -> list:
    ids = []
    for item in value or []:
        got = _opt_int(item)
        if got is not None and got > 0:
            ids.append(got)
    return ids


def _load_cursor_file(srv):
    data = _read_json(state_path(srv))
    if not isinstance(data, dict):
        return None
    marker = data.get("lastOkAt")
    return {"seen": _id_list(data.get("seen"))[-CURSOR_MAX:],
            "pending": _id_list(data.get("pending"))[-CURSOR_MAX:],
            "lastOkAt": marker if isinstance(marker, str) and marker else None,
            "bootstrapped": True}


def _cursor(srv) -> dict:
    with _LOCK:
        cur = _CURSORS.get(_key(srv))
        if cur is None:
            loaded = _load_cursor_file(srv)
            cur = loaded if loaded is not None else {
                "seen": [], "pending": [], "lastOkAt": None, "bootstrapped": False}
            _CURSORS[_key(srv)] = cur
        return cur


def _save_cursor(srv, cur: dict) -> None:
    try:
        _write_atomic(state_path(srv), {
            "seen": cur["seen"][-CURSOR_MAX:],
            "pending": cur.get("pending", [])[-CURSOR_MAX:],
            "lastOkAt": cur.get("lastOkAt"),
        })
    except Exception:
        pass


def _remember(cur: dict, card_id: int) -> None:
    if card_id not in cur["seen"]:
        cur["seen"].append(card_id)
    if len(cur["seen"]) > CURSOR_MAX:
        del cur["seen"][:len(cur["seen"]) - CURSOR_MAX]


def _maybe_push(srv, cards: list, now: float) -> None:
    """Push newly arrived open cards; persist the cursor after every successful poll.

    * First ever poll (no state file): baseline only — no push storm on first enable.
    * Later polls: a fresh card is pushed only when it was created after the last
      successful poll (`createdAt > lastOkAt`) and is at most 24h old. Cards that
      existed before the last success (restart/hub-down gap) are absorbed silently.
    * A card is marked seen only when `push.notify` reports it was delivered (or a
      dead token was dropped); otherwise it stays in `pending` and is retried on
      subsequent polls even though `lastOkAt` moved past its creation time.
    """
    cur = _cursor(srv)
    seen = set(cur["seen"])
    pending = set(cur.get("pending") or [])
    fresh = [card for card in cards if card["id"] not in seen]
    if not cur["bootstrapped"]:
        for card in fresh:
            _remember(cur, card["id"])
        cur["bootstrapped"] = True
        cur["lastOkAt"] = _iso(now)
        _save_cursor(srv, cur)
        return
    last_ok = _parse_iso(cur.get("lastOkAt"))
    still_pending: list = []
    for card in fresh:
        card_id = card["id"]
        if card_id not in pending:
            created = _parse_iso(card.get("createdAt"))
            baseline = last_ok is None or created is None or created <= last_ok
            stale = created is not None and now - created > CATCHUP_MAX_AGE
            if baseline or stale or card.get("kind") not in PUSH_KINDS:
                _remember(cur, card_id)
                continue
        result = push.notify(srv, "autoloop", "autoloop", "al-%d" % card_id,
                             push.autoloop_payload(card))
        if isinstance(result, dict) and ((result.get("sent") or 0) > 0
                                         or (result.get("dropped") or 0) > 0):
            _remember(cur, card_id)
        else:
            still_pending.append(card_id)
    delivered = set(cur["seen"])
    open_ids = {card["id"] for card in cards}
    merged: list = []
    for card_id in list(pending) + still_pending:
        if card_id not in delivered and card_id in open_ids and card_id not in merged:
            merged.append(card_id)
    cur["pending"] = merged[-CURSOR_MAX:]
    cur["lastOkAt"] = _iso(now)
    _save_cursor(srv, cur)


# ----------------------------------------------------------------------- polling


def poll_once(srv, cfg=None, push_cards: bool = True):
    """Fetch one hub state snapshot, commit it and (for the poll loop) push new cards."""
    cfg = cfg or load_config(srv)
    gen = _next_gen(srv)
    if not cfg.get("enabled"):
        _commit(srv, gen, _disabled_snapshot(cfg))
        return None
    try:
        status, payload = _call(cfg, "GET", "/v1/state")
    except HubError as exc:
        _commit(srv, gen, _error_snapshot(exc.error))
        return None
    if status == 401:
        _commit(srv, gen, _error_snapshot("hub_auth_failed"))
        return None
    if status != 200 or not isinstance(payload, dict):
        _commit(srv, gen, _error_snapshot("hub_bad_response"))
        return None
    now = time.time()
    snap = _build_snapshot(payload, now)
    if not _commit(srv, gen, snap):
        return None
    if push_cards:
        _maybe_push(srv, snap["cards"], now)
    return snap


def refresh_now(srv) -> None:
    """Synchronous snapshot refresh after a decision; never pushes."""
    try:
        poll_once(srv, push_cards=False)
    except Exception:
        pass


def _log(srv, event: str, fields: dict = None) -> None:
    try:
        push.log_event(srv, event, fields or {})
    except Exception:
        pass


def _loop(srv, cfg) -> None:
    while True:
        try:
            poll_once(srv, cfg)
        except Exception:
            pass
        time.sleep(cfg["poll_secs"])


def start_watcher(srv):
    """Start the hub poller once per process; one log line either way."""
    cfg = load_config(srv)
    if not cfg["enabled"]:
        reason = cfg.get("error") or "disabled"
        gen = _next_gen(srv)
        _commit(srv, gen, _disabled_snapshot(cfg))
        _log(srv, "autoloop_disabled", {"reason": reason})
        try:
            print("autoloop: disabled (%s)" % reason, flush=True)
        except Exception:
            pass
        return None
    ident = _key(srv)
    with _LOCK:
        running = _WATCHERS.get(ident)
        if running is not None and running.is_alive():
            return running
    _log(srv, "autoloop_enabled", {"url": cfg["url"], "poll": cfg["poll_secs"]})
    try:
        print("autoloop: enabled url=%s poll=%ds" % (cfg["url"], cfg["poll_secs"]), flush=True)
    except Exception:
        pass
    gen = _next_gen(srv)
    _commit(srv, gen, _initial_snapshot())
    thread = threading.Thread(target=_loop, args=(srv, cfg),
                              name="autoloop-watcher", daemon=True)
    thread.start()
    with _LOCK:
        _WATCHERS[ident] = thread
    return thread


# ---------------------------------------------------------------------- decide


def _is_enabled(srv) -> bool:
    snap = snapshot(srv)
    if snap is not None:
        return bool(snap.get("enabled"))
    return bool(load_config(srv).get("enabled"))


def _validate_body(action: str, body):
    """Strict viewer-side validation before anything is forwarded to the hub."""
    if not isinstance(body, dict):
        return None
    if action == "answer":
        has_choice = body.get("choice") is not None
        text = body.get("text")
        has_text = text is not None
        if has_choice == has_text:
            return None
        if has_choice:
            choice = body.get("choice")
            if isinstance(choice, bool) or not isinstance(choice, int) or choice < 0:
                return None
            return {"choice": choice}
        if not isinstance(text, str):
            return None
        stripped = text.strip()
        if not stripped or len(text) > TEXT_MAX:
            return None
        return {"text": stripped}
    reason = body.get("reason")
    if not isinstance(reason, str):
        return None
    stripped = reason.strip()
    if not stripped or len(reason) > REASON_MAX:
        return None
    return {"reason": stripped}


def _reconcile(srv, cfg, card_id: str) -> bool:
    """After a POST transport failure, ask the hub whether the decision took effect.

    `GET /v1/state` only lists open cards: the target missing from that list means
    the decision was applied (or the card no longer exists), so the write succeeded.
    """
    try:
        status, payload = _call(cfg, "GET", "/v1/state", timeout=RECONCILE_TIMEOUT)
    except HubError:
        return False
    if status != 200 or not isinstance(payload, dict):
        return False
    cards = payload.get("cards")
    if not isinstance(cards, list):
        return False
    target = int(card_id)
    for item in cards:
        if isinstance(item, dict) and _opt_int(item.get("id")) == target \
                and item.get("state") == "open":
            return False
    return True


def decide(srv, card_id, action: str, body):
    """Validate and forward one answer/resolve → (http_status, response_body)."""
    if action not in ("answer", "resolve"):
        return 404, {"ok": False, "error": "not_found"}
    if not _CARD_ID_RE.match(str(card_id or "")):
        return 400, {"ok": False, "error": "invalid_request"}
    upstream = _validate_body(action, body)
    if upstream is None:
        return 400, {"ok": False, "error": "invalid_request"}
    if not _is_enabled(srv):
        return 404, {"ok": False, "error": "not_found"}
    cfg = load_config(srv)
    if not cfg["enabled"]:
        return 404, {"ok": False, "error": "not_found"}
    card_num = int(card_id)
    path = "/v1/cards/%s/%s" % (card_id, action)
    try:
        status, payload = _call(cfg, "POST", path, body=upstream)
    except HubError as exc:
        if exc.error == "hub_unreachable":
            if _reconcile(srv, cfg, card_id):
                _log(srv, "autoloop_reconciled", {"card": card_num, "action": action})
                refresh_now(srv)
                return 200, {"ok": True, "changed": True, "state": None}
            return 502, {"ok": False, "error": "hub_unreachable"}
        return 502, {"ok": False, "error": exc.error}
    if status == 200 and isinstance(payload, dict):
        if payload.get("changed") is True:
            state = payload.get("state")
            _log(srv, "autoloop_answered", {"card": card_num, "action": action})
            refresh_now(srv)
            return 200, {"ok": True, "changed": True,
                         "state": state if isinstance(state, str) else None}
        return 409, {"ok": False, "error": "already_answered"}
    if status == 404:
        return 404, {"ok": False, "error": "card_not_found"}
    if status == 400:
        return 400, {"ok": False, "error": "invalid_request"}
    if status == 401:
        _log(srv, "autoloop_auth_failed", {"card": card_num, "action": action})
        return 502, {"ok": False, "error": "hub_auth_failed"}
    return 502, {"ok": False, "error": "hub_bad_response"}
