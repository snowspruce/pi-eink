"""APNs push provider (W2 B, server side only).

Stdlib only: the ES256 provider token is signed by the `openssl` CLI and the
HTTP/2 request is sent by `curl --http2` (system curl carries nghttp2).  No
third-party Python package, no secret in argv or logs.

Credentials come from the environment so nothing sensitive lives in the repo:

  EINK_APNS_KEY_PATH  APNs .p8 key file (default ~/.appstoreconnect/private_keys/AuthKey_GQ34W52455.p8)
  EINK_APNS_KEY_ID    Key ID (required, e.g. GQ34W52455)
  EINK_APNS_TEAM_ID   Team ID (required, e.g. MT6W7TB9G7)
  EINK_APNS_ENV       sandbox | production (default sandbox)
  EINK_APNS_HOST      optional host/scheme override for tests (e.g. http://127.0.0.1:8139)
  EINK_APNS_TOPIC     optional apns-topic override (default com.wangke.pi.app)
  EINK_APNS_POLL_INTERVAL  optional watcher interval in seconds (default 2.0)

Missing KEY_ID / TEAM_ID / key file disables the whole feature: the watcher is
not started and one line is logged; everything else in the viewer keeps working.

When a notification is NOT sent (any of these, in order):
  * provider disabled (missing credentials)
  * no device has pushEnabled + a stored pushToken
  * the session has no live bridge, or the bridge does not answer /state
  * approval: pending.json is stale / its pid is not alive / owned by another port
  * ask: the toolCallId is not an open questionnaire on that bridge's state
  * the same (device, kind:session:pendingId) was already pushed (< 24h dedupe)
  * the device hit the per-minute send cap (RATE_MAX / RATE_WINDOW)
"""

import base64
import hashlib
import json
import os
import shutil
import threading
import time
from pathlib import Path

TOPIC_DEFAULT = "com.wangke.pi.app"
DEFAULT_KEY_PATH = "~/.appstoreconnect/private_keys/AuthKey_GQ34W52455.p8"
DEFAULT_HOST_SANDBOX = "api.sandbox.push.apple.com"
DEFAULT_HOST_PRODUCTION = "api.push.apple.com"
TOKEN_REFRESH = 2700       # Apple rejects provider tokens older than 60 min
POLL_INTERVAL = 2.0
DEDUPE_TTL = 24 * 3600
RATE_WINDOW = 60.0
RATE_MAX = 20
# Smart notifications:
#   immediate  = approval / ask (blocking; background tasks never push - their status
#                is already shown inline in the app's background-task cards/notes)
#   delayed    = intercom message, digested after
#                PUSH_DELAY_SECONDS (env PI_PUSH_DELAY_SECONDS)
#   remind     = approval/ask still unhandled after PUSH_REMIND_SECONDS
#                (env PI_PUSH_REMIND_SECONDS) -> one extra push, never auto-answers
PUSH_DELAY_SECONDS = 45.0
PUSH_REMIND_SECONDS = 60.0
_DELAYED_TTL = 3600.0
_STATE_INTERCOM_MAX = 500
MAX_PAYLOAD = 4096
CURL_TIMEOUT = 15
BAD_TOKEN_REASONS = ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic", "ExpiredToken")
CATEGORY_APPROVAL = "PI_APPROVAL"
CATEGORY_ASK = "PI_ASK"
CATEGORY_AUTOLOOP = "PI_AUTOLOOP"

_STATE_LOCK = threading.Lock()
# Serializes whole `notify` calls: the pending watcher and the autoloop watcher
# both load→check→mark→save the shared dedupe state; interleaving them would
# let one overwrite the other's marks and push the same event twice.
_NOTIFY_LOCK = threading.Lock()
_JWT_CACHE: dict = {}
_WATCHERS: dict = {}


# ------------------------------------------------------------------- config


def _float(value, default: float) -> float:
    try:
        out = float(str(value).strip())
    except Exception:
        return default
    return out if out > 0 else default


def load_config(environ=None) -> dict:
    """Resolved provider config plus a `disabled` reason ("" when usable)."""
    env = os.environ if environ is None else environ
    key_path = str(env.get("EINK_APNS_KEY_PATH") or DEFAULT_KEY_PATH).strip()
    key_id = str(env.get("EINK_APNS_KEY_ID") or "").strip()
    team_id = str(env.get("EINK_APNS_TEAM_ID") or "").strip()
    host = str(env.get("EINK_APNS_HOST") or "").strip()
    name = str(env.get("EINK_APNS_ENV") or "sandbox").strip().lower()
    if name not in ("sandbox", "production"):
        name = "sandbox"
    topic = str(env.get("EINK_APNS_TOPIC") or TOPIC_DEFAULT).strip() or TOPIC_DEFAULT
    resolved_key = os.path.expanduser(key_path)
    cfg = {
        "keyPath": resolved_key,
        "keyId": key_id,
        "teamId": team_id,
        "env": name,
        "host": host or (DEFAULT_HOST_PRODUCTION if name == "production" else DEFAULT_HOST_SANDBOX),
        "topic": topic,
        "poll": _float(env.get("EINK_APNS_POLL_INTERVAL"), POLL_INTERVAL),
        "disabled": "",
    }
    if not key_id:
        cfg["disabled"] = "missing EINK_APNS_KEY_ID"
    elif not team_id:
        cfg["disabled"] = "missing EINK_APNS_TEAM_ID"
    elif not os.path.isfile(resolved_key):
        cfg["disabled"] = "missing key file"
    return cfg


def enabled(cfg: dict) -> bool:
    return not cfg.get("disabled")


# --------------------------------------------------------------------- JWT


def _b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _der_len(raw: bytes, idx: int):
    first = raw[idx]
    if first < 0x80:
        return first, idx + 1
    width = first & 0x7F
    if width == 0 or width > 2:
        raise ValueError("unsupported DER length")
    return int.from_bytes(raw[idx + 1:idx + 1 + width], "big"), idx + 1 + width


def der_to_raw(der: bytes) -> bytes:
    """Turn an ECDSA DER signature into the 64-byte R||S JWT wants."""
    if len(der) < 8 or der[0] != 0x30:
        raise ValueError("not a DER sequence")
    _seq_len, idx = _der_len(der, 1)
    parts = []
    for _ in range(2):
        if idx >= len(der) or der[idx] != 0x02:
            raise ValueError("not a DER integer")
        size, idx = _der_len(der, idx + 1)
        chunk = der[idx:idx + size]
        idx += size
        chunk = chunk.lstrip(b"\x00")
        if len(chunk) > 32:
            raise ValueError("integer too large for P-256")
        parts.append(chunk.rjust(32, b"\x00"))
    return parts[0] + parts[1]


def _exe(name: str) -> str:
    """Absolute path of a CLI we shell out to (never a bare name in argv)."""
    return shutil.which(name) or name


def sign_es256(data: bytes, key_path: str) -> bytes:
    """DER ECDSA signature via the openssl CLI (no third-party crypto)."""
    import subprocess

    proc = subprocess.run(  # noqa: S603 - fixed argv, key path from our config
        [_exe("openssl"), "dgst", "-sha256", "-sign", key_path],
        input=data, stdout=-1, stderr=-1, timeout=10, check=False)
    if proc.returncode != 0 or not proc.stdout:
        raise RuntimeError("openssl sign failed (rc=%s)" % proc.returncode)
    return proc.stdout


def provider_token(cfg: dict, now: float = 0) -> str:
    """Signed ES256 provider JWT, cached ~45 min (Apple: refresh 20-60 min)."""
    stamp = int(now or time.time())
    try:
        mtime = os.path.getmtime(cfg["keyPath"])
    except OSError as exc:
        raise RuntimeError("key file unreadable") from exc
    cache_key = (cfg["keyId"], cfg["teamId"], cfg["keyPath"], mtime)
    with _STATE_LOCK:
        cached = _JWT_CACHE.get(cache_key)
        if cached and stamp - cached[0] < TOKEN_REFRESH:
            return cached[1]
    header = _b64url(json.dumps({"alg": "ES256", "kid": cfg["keyId"]},
                                separators=(",", ":")).encode("utf-8"))
    claims = _b64url(json.dumps({"iss": cfg["teamId"], "iat": stamp},
                                separators=(",", ":")).encode("utf-8"))
    signing_input = (header + "." + claims).encode("ascii")
    raw = der_to_raw(sign_es256(signing_input, cfg["keyPath"]))
    token = header + "." + claims + "." + _b64url(raw)
    with _STATE_LOCK:
        if len(_JWT_CACHE) > 8:
            _JWT_CACHE.clear()
        _JWT_CACHE[cache_key] = (stamp, token)
    return token


# ----------------------------------------------------------------- payloads


def clip_text(value, limit: int) -> str:
    """Truncate to at most `limit` characters; a cut is marked with an ellipsis."""
    text = str(value or "")
    if limit <= 0:
        return ""
    return text if len(text) <= limit else text[:limit - 1] + "…"


def _clip(value, limit: int) -> str:
    # Push alerts are single-line; the shared helper itself keeps newlines.
    text = str(value or "").replace("\r", " ").replace("\n", " ").strip()
    return clip_text(text, limit)


def _fits(payload: dict) -> dict:
    """Trim the alert body until the JSON payload fits inside APNs' 4 KB cap."""
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    if len(raw) <= MAX_PAYLOAD:
        return payload
    alert = payload.get("aps", {}).get("alert")
    if isinstance(alert, dict):
        alert["body"] = _clip(alert.get("body"), 120)
    return payload


def approval_payload(session_id: str, pending_id: str, command: str = "",
                     reason: str = "", title: str = "") -> dict:
    body = _clip(command, 160) or _clip(reason, 160) or "Waiting for approval"
    return _fits({
        "aps": {
            "alert": {"title": "需要审批", "subtitle": _clip(title, 60), "body": body},
            "sound": "default",
            "category": CATEGORY_APPROVAL,
            "thread-id": "pi-session-%s" % (session_id or "unknown"),
        },
        "kind": "approval",
        "sessionId": session_id or "",
        "sessionTitle": _clip(title, 80),
        "pendingId": pending_id or "",
        "action": {
            "type": "approval",
            "id": pending_id or "",
            "approve": "approve",
            "deny": "deny",
        },
    })


def ask_payload(session_id: str, tool_call_id: str, questions, title: str = "") -> dict:
    first = ""
    count = 0
    if isinstance(questions, list):
        count = len(questions)
        for question in questions:
            if isinstance(question, dict):
                first = _clip(question.get("question") or question.get("header"), 160)
                if first:
                    break
    return _fits({
        "aps": {
            "alert": {"title": "代理在等你选择", "subtitle": _clip(title, 60),
                      "body": first or "Open questionnaire"},
            "sound": "default",
            "category": CATEGORY_ASK,
            "thread-id": "pi-session-%s" % (session_id or "unknown"),
        },
        "kind": "ask",
        "sessionId": session_id or "",
        "sessionTitle": _clip(title, 80),
        "pendingId": tool_call_id or "",
        "questionCount": count,
        "action": {"type": "ask", "id": tool_call_id or ""},
    })


def autoloop_payload(card: dict) -> dict:
    """agent-autoloop decision card notification (`kind=autoloop`, `PI_AUTOLOOP`).

    Tapping opens the app on the workbench autoloop section (`piapp://autoloop`);
    the card itself is shown and answered there, never through the notification.
    `cardId`/`action.id` are strings to match the client PushAction parser.
    """
    card_id = str(card.get("id") or "")
    body = _clip(card.get("title") or card.get("text") or "", 160)
    return _fits({
        "aps": {
            "alert": {"title": "等你拍板", "subtitle": _clip(card.get("rule") or "", 60),
                      "body": body or "Open app to decide"},
            "sound": "default",
            "category": CATEGORY_AUTOLOOP,
            "thread-id": "pi-autoloop",
        },
        "kind": "autoloop",
        "cardId": card_id,
        "rule": _clip(card.get("rule") or "", 80),
        "action": {"type": "autoloop", "id": card_id},
    })


def silent_payload(session_id: str = "") -> dict:
    """Reserved: content-available sync wake-up (background push, priority 5)."""
    return {
        "aps": {"content-available": 1},
        "kind": "sync",
        "sessionId": session_id or "",
    }


# ------------------------------------------------------------------ sending


def _state_dir(srv=None) -> Path:
    token_file = getattr(srv, "TOKEN_FILE", None) if srv is not None else None
    if token_file:
        return Path(token_file).parent
    return Path.home() / ".pi" / "eink"


def log_event(srv, event: str, fields: dict) -> None:
    """Structured one-line JSON log; callers must never pass a token."""
    record = {"ts": int(time.time() * 1000), "event": event}
    record.update(fields)
    line = json.dumps(record, ensure_ascii=False, separators=(",", ":"))
    try:
        path = _state_dir(srv) / "push.log"
        path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except Exception:
        pass


def _fingerprint(token: str) -> str:
    return hashlib.sha256(str(token or "").encode("utf-8")).hexdigest()[:8]


def _apns_url(cfg: dict, device_token: str) -> str:
    base = cfg["host"]
    if "://" not in base:
        base = "https://" + base
    return base.rstrip("/") + "/3/device/" + device_token


def _curl_config(cfg: dict, device_token: str, jwt: str, headers: list) -> str:
    lines = ['url = "%s"' % _apns_url(cfg, device_token)]
    for key, value in headers:
        lines.append('header = "%s: %s"' % (key, value.replace('"', "")))
    lines.append('header = "authorization: bearer %s"' % jwt)
    lines.append('header = "content-type: application/json"')
    return "\n".join(lines) + "\n"


def _send_http(cfg: dict, device_token: str, body_json: str, headers: list) -> dict:
    """One APNs request through `curl --http2`. Never logs the device token."""
    import subprocess

    jwt = provider_token(cfg)
    config = _curl_config(cfg, device_token, jwt, headers)
    args = [_exe("curl"), "--http2", "--silent", "--show-error", "--max-time", "10",
            "--config", "-", "-w", "\n%{http_version} %{http_code}",
            "--data-binary", body_json]
    proc = subprocess.run(  # noqa: S603 - fixed argv, url/token fed through stdin config
        args, input=config, stdout=-1, stderr=-1, timeout=CURL_TIMEOUT,
        text=True, check=False)
    out = proc.stdout or ""
    lines = out.rstrip("\n").split("\n")
    trailer = lines[-1] if lines else ""
    body = "\n".join(lines[:-1]) if len(lines) > 1 else ""
    version, _sp, code = trailer.partition(" ")
    try:
        status = int(code.strip() or 0)
    except Exception:
        status = 0
    reason = ""
    if body:
        try:
            parsed = json.loads(body)
            if isinstance(parsed, dict):
                reason = str(parsed.get("reason") or "")
        except Exception:
            reason = body.strip()[:120]
    if proc.returncode != 0 and status == 0:
        reason = (proc.stderr or "").strip()[:160] or ("curl rc=%s" % proc.returncode)
    return {"status": status, "http": version or "", "reason": reason,
            "rc": proc.returncode}


def publish(srv, cfg: dict, device_id: str, device_token: str, payload: dict, *,
            push_type: str = "alert", priority: int = 10, expiration: int = 0,
            collapse_id: str = "") -> dict:
    """Best-effort send to one device. Never raises."""
    if not enabled(cfg) or not device_token:
        return {"ok": False, "skipped": cfg.get("disabled") or "no_token"}
    body_json = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    if len(body_json.encode("utf-8")) > MAX_PAYLOAD:
        return {"ok": False, "skipped": "payload_too_large"}
    headers = [
        ("apns-topic", cfg["topic"]),
        ("apns-push-type", push_type),
        ("apns-priority", str(int(priority))),
        ("apns-expiration", str(int(expiration))),
    ]
    if collapse_id:
        headers.append(("apns-collapse-id", _clip(collapse_id, 64)))
    fp = _fingerprint(device_token)
    try:
        result = _send_http(cfg, device_token, body_json, headers)
    except Exception as exc:
        log_event(srv, "apns_error", {"device": device_id, "tokenFp": fp,
                                      "kind": payload.get("kind"), "error": type(exc).__name__})
        return {"ok": False, "error": type(exc).__name__}
    status = int(result.get("status") or 0)
    reason = str(result.get("reason") or "")
    ok = status == 200
    slow = ok and result.get("http") != "2"
    fields = {
        "device": device_id, "tokenFp": fp, "kind": payload.get("kind"),
        "session": payload.get("sessionId", ""), "pending": payload.get("pendingId", ""),
        "status": status, "http": result.get("http", ""), "reason": reason,
    }
    if ok and not slow:
        log_event(srv, "apns_sent", fields)
    elif ok and slow:
        # 200 over HTTP/1.1 means we did not actually get an HTTP/2 connection:
        # APNs would refuse real traffic there, so surface it loudly.
        log_event(srv, "apns_http1_ok", fields)
    else:
        log_event(srv, "apns_failed", fields)
    if status == 410 or reason in BAD_TOKEN_REASONS:
        _drop_token(srv, device_id, status, reason, fp)
    return {"ok": ok, "status": status, "http": result.get("http", ""), "reason": reason}


def _drop_token(srv, device_id: str, status: int, reason: str, fp: str) -> None:
    try:
        import api  # lazy: viewer/api.py imports this module

        if api.clear_device_push_token(srv, device_id):
            log_event(srv, "apns_token_cleared", {"device": device_id, "tokenFp": fp,
                                                  "status": status, "reason": reason})
    except Exception:
        pass


# --------------------------------------------------------- dedupe / ratelimit


def _dedupe_path(srv) -> Path:
    return _state_dir(srv) / "push-sent.json"


_STATE_FIELDS = ("sent", "rate", "delayed", "seen", "reminded", "intercom_seen",
                 "intercom_ready")


def _load_dedupe(srv) -> dict:
    try:
        data = json.loads(_dedupe_path(srv).read_text())
    except Exception:
        data = {}
    if not isinstance(data, dict):
        data = {}
    return {name: data[name] if isinstance(data.get(name), dict) else {}
            for name in _STATE_FIELDS}


def _save_dedupe(srv, state: dict) -> None:
    stamp = time.time()
    sent = {k: v for k, v in state.get("sent", {}).items()
            if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    rate = {}
    for key, stamps in (state.get("rate") or {}).items():
        fresh = [t for t in stamps if isinstance(t, (int, float)) and stamp - t < RATE_WINDOW]
        if fresh:
            rate[key] = fresh
    delayed = {k: v for k, v in (state.get("delayed") or {}).items()
               if isinstance(v, dict) and isinstance(v.get("due"), (int, float))
               and stamp - v["due"] < _DELAYED_TTL}
    seen = {k: v for k, v in (state.get("seen") or {}).items()
            if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    reminded = {k: v for k, v in (state.get("reminded") or {}).items()
                if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    intercom_seen = {k: v for k, v in (state.get("intercom_seen") or {}).items()
                     if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    if len(intercom_seen) > _STATE_INTERCOM_MAX:
        keep = sorted(intercom_seen.items(), key=lambda kv: kv[1], reverse=True)[:_STATE_INTERCOM_MAX]
        intercom_seen = dict(keep)
    intercom_ready = {k: v for k, v in (state.get("intercom_ready") or {}).items()
                      if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    payload = json.dumps({"sent": sent, "rate": rate, "delayed": delayed, "seen": seen,
                          "reminded": reminded, "intercom_seen": intercom_seen,
                          "intercom_ready": intercom_ready},
                         ensure_ascii=False, indent=2)
    path = _dedupe_path(srv)
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(path.name + ".%s.tmp" % os.getpid())
        fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        try:
            tmp.unlink()
        except Exception:
            pass


def _already_sent(state: dict, stamp: float, key: str) -> bool:
    got = state.get("sent", {}).get(key)
    return isinstance(got, (int, float)) and stamp - got < DEDUPE_TTL


def _rate_blocked(state: dict, stamp: float, device_id: str) -> bool:
    stamps = [t for t in state.get("rate", {}).get(device_id, [])
              if isinstance(t, (int, float)) and stamp - t < RATE_WINDOW]
    return len(stamps) >= RATE_MAX


def _mark_sent(state: dict, stamp: float, key: str, device_id: str) -> None:
    state.setdefault("sent", {})[key] = stamp
    stamps = [t for t in state.get("rate", {}).get(device_id, [])
              if isinstance(t, (int, float)) and stamp - t < RATE_WINDOW]
    stamps.append(stamp)
    state.setdefault("rate", {})[device_id] = stamps


def intercom_payload(session_id: str, message_id: str, sender: str = "", body: str = "",
                     title: str = "") -> dict:
    text = _clip(body, 160) or "New message"
    lead = ("%s: %s" % (_clip(sender, 40), text)) if sender else text
    return _fits({
        "aps": {
            "alert": {"title": "新消息", "subtitle": _clip(title, 60), "body": _clip(lead, 200)},
            "sound": "default",
            "thread-id": "pi-session-%s" % (session_id or "unknown"),
        },
        "kind": "intercom",
        "sessionId": session_id or "",
        "sessionTitle": _clip(title, 80),
        "pendingId": message_id or "",
        "action": {"type": "intercom", "id": message_id or ""},
    })


def _reminder_payload(payload: dict) -> dict:
    """Second push for an approval/ask that is still unhandled (never auto-answers)."""
    try:
        out = json.loads(json.dumps(payload or {}))
    except Exception:
        out = {}
    aps = out.setdefault("aps", {})
    alert = aps.get("alert") if isinstance(aps.get("alert"), dict) else {}
    title = str(alert.get("title") or "")
    alert["title"] = ("仍未处理 · " + title) if title else "仍未处理"
    aps["alert"] = alert
    aps.setdefault("sound", "default")
    out["reminder"] = True
    return _fits(out)


def _digest_payload(_kind: str, items: list) -> dict:
    """One aggregated push for several delayed events of the same kind."""
    first = items[0].get("payload") if isinstance(items[0].get("payload"), dict) else {}
    sid = str(items[0].get("sid") or first.get("sessionId") or "")
    title = str(first.get("sessionTitle") or "")
    bodies = []
    for entry in items:
        alert = ((entry.get("payload") or {}).get("aps") or {}).get("alert") or {}
        text = _clip(alert.get("body") or "", 80)
        if text and text not in bodies:
            bodies.append(text)
    count = len(items)
    head = ("%d 条新消息" % count) if count > 1 else "新消息"
    body = "；".join(bodies[:2]) + (" …+%d" % (len(bodies) - 2) if len(bodies) > 2 else "")
    payload = {
        "aps": {"alert": {"title": head, "subtitle": _clip(title, 60),
                          "body": _clip(body, 200)},
                "sound": "default",
                "thread-id": "pi-session-%s" % (sid or "unknown")},
        "kind": "intercom",
        "sessionId": sid,
        "sessionTitle": _clip(title, 80),
        "pendingId": str(items[0].get("pending_id") or ""),
        "count": count,
        "digest": True,
        "action": {"type": "intercom", "id": str(items[0].get("pending_id") or "")},
    }
    return _fits(payload)


def _intercom_items(srv, rows) -> list:
    """(message_id, sender, body) for intercom notes in the tail of a session."""
    out = []
    if not isinstance(rows, list):
        return out
    for row in rows[-200:]:
        if not isinstance(row, dict) or row.get("type") != "custom_message":
            continue
        if srv.as_text(row.get("customType") or "") != "intercom_message":
            continue
        mid = srv.as_text(row.get("id") or "")
        if not mid:
            continue
        details = row.get("details") if isinstance(row.get("details"), dict) else {}
        from_raw = details.get("from") if isinstance(details.get("from"), dict) else {}
        msg_raw = details.get("message") if isinstance(details.get("message"), dict) else {}
        sender = srv.as_text(from_raw.get("name") or from_raw.get("id") or "")
        body = srv.as_text(details.get("bodyText") or "")
        if not body:
            content = msg_raw.get("content") if isinstance(msg_raw.get("content"), dict) else {}
            body = srv.as_text(content.get("text") or row.get("content") or "")
        out.append((mid, sender, body))
    return out


def _session_rows(srv, sid: str) -> list:
    loader = getattr(srv, "load_rows", None)
    if not callable(loader):
        return []
    try:
        import api
        path = api._resolve_path(srv, sid)
        if path is None:
            return []
        rows = loader(path)
        if isinstance(rows, tuple):
            rows = rows[0]
        return rows if isinstance(rows, list) else []
    except Exception:
        return []


_INTERCOM_TAIL_ROWS = 200
_TAIL_ROWS_CHUNK = 64 * 1024
_TAIL_ROWS_MAX_BYTES = 32 * 1024 * 1024
_TAIL_ROWS_CACHE_MAX = 16
_TAIL_ROWS_CACHE: dict = {}


def _tail_rows(path: Path, limit: int = _INTERCOM_TAIL_ROWS) -> list:
    """Last `limit` parsed session rows, read backwards from EOF (cached by file stamp).

    The 2s push poller only needs the session tail (`_intercom_items` slices
    `rows[-200:]`). Calling `load_rows()` there parsed every live session in full;
    with more live sessions than the rows cache holds, the sequential walk thrashed
    its LRU and re-parsed a 129MB transcript every 2s (100% CPU + GBs of churn).
    """
    try:
        st = path.stat()
        key = (str(path), st.st_mtime_ns, st.st_size)
    except OSError:
        return []
    hit = _TAIL_ROWS_CACHE.get(key)
    if hit is not None:
        return hit
    rows = []
    try:
        with path.open("rb") as fh:
            pos = int(st.st_size)
            carry = b""
            read = 0
            while pos > 0 and len(rows) < limit and read < _TAIL_ROWS_MAX_BYTES:
                step = min(_TAIL_ROWS_CHUNK, pos)
                pos -= step
                read += step
                fh.seek(pos)
                buf = fh.read(step) + carry
                parts = buf.split(b"\n")
                if pos > 0:
                    carry = parts[0]
                    lines = parts[1:]
                else:
                    carry = b""
                    lines = parts
                parsed = []
                for raw in reversed(lines):
                    raw = raw.strip()
                    if not raw:
                        continue
                    try:
                        row = json.loads(raw)
                    except Exception:
                        continue
                    if isinstance(row, dict):
                        parsed.append(row)
                        if len(rows) + len(parsed) >= limit:
                            break
                rows = list(reversed(parsed)) + rows
            if pos == 0 and carry.strip() and len(rows) < limit:
                try:
                    row = json.loads(carry)
                    if isinstance(row, dict):
                        rows.insert(0, row)
                except Exception:
                    pass
    except OSError:
        return []
    rows = rows[-limit:]
    _TAIL_ROWS_CACHE[key] = rows
    if len(_TAIL_ROWS_CACHE) > _TAIL_ROWS_CACHE_MAX:
        _TAIL_ROWS_CACHE.pop(next(iter(_TAIL_ROWS_CACHE)), None)
    return rows


def _session_tail_rows(srv, sid: str) -> list:
    """Tail rows for the intercom poller; falls back to `_session_rows` when the
    session path is not a real file (fixtures/stubs)."""
    try:
        import api
        path = api._resolve_path(srv, sid)
        if path is not None:
            real = Path(path)
            if real.is_file():
                return _tail_rows(real)
    except Exception:
        pass
    return _session_rows(srv, sid)


def _update_state(srv, mutate):
    """Locked load -> mutate(state) -> save; mutate returns (changed, value)."""
    with _STATE_LOCK:
        state = _load_dedupe(srv)
        changed, result = mutate(state)
        if changed:
            _save_dedupe(srv, state)
        return result


def _mark_seen(srv, key: str, now: float) -> float:
    def mutate(state):
        seen = state.get("seen") or {}
        first = seen.get(key)
        if isinstance(first, (int, float)):
            return False, float(first)
        seen[key] = now
        state["seen"] = seen
        return True, now
    return _update_state(srv, mutate)


def _claim_reminder(srv, key: str, now: float) -> bool:
    def mutate(state):
        reminded = state.get("reminded") or {}
        if key in reminded:
            return False, False
        reminded[key] = now
        state["reminded"] = reminded
        return True, True
    return _update_state(srv, mutate)


def _enqueue_delayed(srv, key: str, kind: str, sid: str, pending_id: str,
                     payload: dict, due: float) -> None:
    def mutate(state):
        delayed = state.get("delayed") or {}
        if key in delayed:
            return False, None
        delayed[key] = {"kind": kind, "sid": sid, "pending_id": pending_id,
                        "payload": payload, "due": due}
        state["delayed"] = delayed
        return True, None
    _update_state(srv, mutate)


def _intercom_fresh(srv, sid: str, rows, now: float, title: str = "") -> list:
    """New intercom messages for this session as delayed-digest payloads.

    The first poll for a session records every existing message as seen without
    notifying, so enabling this feature never replays chat history.
    """
    items = _intercom_items(srv, rows)

    def mutate(state):
        seen = state.get("intercom_seen") or {}
        ready = state.get("intercom_ready") or {}
        was_ready = bool(ready.get(sid))
        changed = False
        fresh = []
        for mid, sender, body in items:
            if mid in seen:
                continue
            seen[mid] = now
            changed = True
            if was_ready:
                fresh.append(intercom_payload(sid, mid, sender, body, title=title))
        if not was_ready:
            ready[sid] = now
            changed = True
        if changed:
            state["intercom_seen"] = seen
            state["intercom_ready"] = ready
        return changed, fresh
    return _update_state(srv, mutate)


def _env_seconds(environ, name: str, default: float) -> float:
    env = environ if environ is not None else os.environ
    try:
        raw = env.get(name)
        if raw is None or raw == "":
            return float(default)
        return max(0.0, float(raw))
    except Exception:
        return float(default)


def _flush_delayed(srv, now: float, environ) -> int:
    with _STATE_LOCK:
        state = _load_dedupe(srv)
        due = {k: v for k, v in (state.get("delayed") or {}).items()
               if isinstance(v, dict) and isinstance(v.get("due"), (int, float))
               and v["due"] <= now}
    if not due:
        return 0
    groups = {}
    for entry in due.values():
        groups.setdefault(str(entry.get("kind") or ""), []).append(entry)
    sent = 0
    for kind, items in groups.items():
        # Background tasks never push; drop any legacy delayed bg entries silently.
        if kind == "bg":
            continue
        items.sort(key=lambda e: str(e.get("pending_id") or ""))
        payload = _digest_payload(kind, items)
        sid = str(items[0].get("sid") or "")
        joined = "|".join(str(i.get("pending_id") or "") for i in items)[:120]
        result = notify(srv, kind, sid, "digest:%s:%s" % (kind, joined), payload, environ=environ)
        sent += int(result.get("sent") or 0)

    def drop(state):
        delayed = state.get("delayed") or {}
        for key in due:
            delayed.pop(key, None)
        state["delayed"] = delayed
        return True, None
    _update_state(srv, drop)
    return sent


def notify(srv, kind: str, session_id: str, pending_id: str, payload: dict, *,
           push_type: str = "alert", priority: int = 10, expiration: int = 0,
           collapse_id: str = "", environ=None) -> dict:
    """Fan one event out to every push-enabled device; never raises.

    Serialized by `_NOTIFY_LOCK` so callers on different watcher threads cannot
    interleave load→check→mark→save on the shared dedupe state.
    """
    with _NOTIFY_LOCK:
        return _notify_locked(srv, kind, session_id, pending_id, payload,
                              push_type=push_type, priority=priority,
                              expiration=expiration, collapse_id=collapse_id,
                              environ=environ)


def _notify_locked(srv, kind: str, session_id: str, pending_id: str, payload: dict, *,
                   push_type: str = "alert", priority: int = 10, expiration: int = 0,
                   collapse_id: str = "", environ=None) -> dict:
    """Fan one event out to every push-enabled device; never raises."""
    try:
        cfg = load_config(environ)
        if not enabled(cfg):
            return {"sent": 0, "skipped": cfg["disabled"]}
        key_body = "%s:%s:%s" % (kind, session_id or "", pending_id or "")
        if not pending_id:
            return {"sent": 0, "skipped": "no_pending_id"}
        import api  # lazy: viewer/api.py imports this module

        devices = [d for d in api.push_devices(srv)
                   if api.device_push_token(srv, d)]
        if not devices:
            return {"sent": 0, "skipped": "no_devices"}
        sent_count = 0
        dropped = 0
        with _STATE_LOCK:
            state = _load_dedupe(srv)
        for device in devices:
            device_id = api.device_id_of(srv, device)
            token = api.device_push_token(srv, device)
            stamp = time.time()
            key = "%s|%s" % (device_id, key_body)
            with _STATE_LOCK:
                if _already_sent(state, stamp, key):
                    continue
                if _rate_blocked(state, stamp, device_id):
                    log_event(srv, "apns_rate_limited", {"device": device_id,
                                                         "key": key_body})
                    continue
            result = publish(srv, cfg, device_id, token, payload, push_type=push_type,
                             priority=priority, expiration=expiration, collapse_id=collapse_id)
            if result.get("ok"):
                sent_count += 1
            if result.get("ok") or result.get("status") == 410 or \
                    result.get("reason", "") in BAD_TOKEN_REASONS:
                with _STATE_LOCK:
                    _mark_sent(state, stamp, key, device_id)
                    _save_dedupe(srv, state)
            if result.get("status") == 410 or result.get("reason", "") in BAD_TOKEN_REASONS:
                dropped += 1
        return {"sent": sent_count, "dropped": dropped}
    except Exception as exc:
        try:
            log_event(srv, "apns_notify_error", {"kind": kind, "error": type(exc).__name__})
        except Exception:
            pass
        return {"sent": 0, "error": type(exc).__name__}


# ------------------------------------------------------------------- trigger


def _session_pushes(srv, sid: str, port: int, state: dict, title: str = "") -> list:
    """All push events currently pending on one live session."""
    out = []
    try:
        data = srv.pending_approval()
    except Exception:
        data = None
    if isinstance(data, dict) and srv.pending_owned_by(port, data):
        pending_id = srv.as_text(data.get("id") or "") or str(data.get("at") or "")
        if pending_id:
            out.append(("approval", pending_id, approval_payload(
                sid, pending_id, command=srv.as_text(data.get("command") or ""),
                reason=srv.as_text(data.get("reason") or ""), title=title)))
    try:
        boxes = srv.ask_boxes(state, sid, "full", "en")
    except Exception:
        boxes = []
    valid = {key.split(":", 1)[1] for key, _html in boxes if str(key).startswith("ask:")}
    raw = state.get("ask") if isinstance(state, dict) else None
    if isinstance(raw, list) and valid:
        for item in raw:
            if not isinstance(item, dict):
                continue
            ident = srv.as_text(item.get("toolCallId") or "")
            if not ident or ident not in valid:
                continue
            out.append(("ask", ident, ask_payload(
                sid, ident, item.get("questions"), title=title)))
    return out


def poll_once(srv, environ=None) -> dict:
    """One watcher pass over live sessions; returns a small summary (tests use it).

    Smart notification policy (never auto-approves / auto-answers):
      * approval / ask -> immediate push;
      * background tasks never push (their status is shown inline in the App);
      * intercom message -> delayed digest after
        `PI_PUSH_DELAY_SECONDS` (PUSH_DELAY_SECONDS);
      * approval / ask still unhandled after `PI_PUSH_REMIND_SECONDS`
        (PUSH_REMIND_SECONDS) -> one reminder push ("仍未处理 · ...").
    """
    cfg = load_config(environ)
    if not enabled(cfg):
        return {"disabled": cfg["disabled"], "events": 0, "sent": 0}
    now = time.time()
    delay = _env_seconds(environ, "PI_PUSH_DELAY_SECONDS", PUSH_DELAY_SECONDS)
    remind_after = _env_seconds(environ, "PI_PUSH_REMIND_SECONDS", PUSH_REMIND_SECONDS)
    events = 0
    sent = 0
    try:
        live = srv.live_bridges()
    except Exception:
        live = {}
    for sid, info in (live or {}).items():
        if not isinstance(info, dict):
            continue
        try:
            port = srv.bridge_port_for(sid)
        except Exception:
            port = 0
        if not port:
            continue
        try:
            state = srv.agent_state(port)
        except Exception:
            state = None
        if not isinstance(state, dict):
            continue
        title = _clip(info.get("cwd") or "", 60).rstrip("/").rsplit("/", 1)[-1]
        for kind, pending_id, payload in _session_pushes(srv, sid, port, state, title):
            events += 1
            key = "%s:%s:%s" % (kind, sid, pending_id)
            first = _mark_seen(srv, key, now)
            result = notify(srv, kind, sid, pending_id, payload, environ=environ)
            sent += int(result.get("sent") or 0)
            if now - first >= remind_after and _claim_reminder(srv, key, now):
                res = notify(srv, kind, sid, pending_id + ":remind",
                             _reminder_payload(payload), environ=environ)
                sent += int(res.get("sent") or 0)
        for payload in _intercom_fresh(srv, sid, _session_tail_rows(srv, sid), now, title=title):
            events += 1
            mid = str(payload.get("pendingId") or "")
            _enqueue_delayed(srv, "intercom:%s:%s" % (sid, mid), "intercom", sid, mid,
                             payload, now + delay)
    sent += _flush_delayed(srv, now, environ)
    return {"events": events, "sent": sent}


def _loop(srv, interval: float) -> None:
    while True:
        try:
            poll_once(srv)
        except Exception:
            pass
        time.sleep(interval)


def start_watcher(srv, environ=None):
    """Start the pending-approval/ask watcher once per process.

    Returns the thread, or None when push is disabled (one log line either way).
    """
    cfg = load_config(environ)
    if not enabled(cfg):
        log_event(srv, "push_disabled", {"reason": cfg["disabled"]})
        try:
            print("push: disabled (%s)" % cfg["disabled"], flush=True)
        except Exception:
            pass
        return None
    ident = id(srv)
    with _STATE_LOCK:
        if _WATCHERS.get(ident):
            return _WATCHERS[ident]
    log_event(srv, "push_enabled", {"env": cfg["env"], "topic": cfg["topic"],
                                    "host": cfg["host"], "poll": cfg["poll"]})
    try:
        print("push: enabled (env=%s topic=%s host=%s)"
              % (cfg["env"], cfg["topic"], cfg["host"]), flush=True)
    except Exception:
        pass
    thread = threading.Thread(target=_loop, args=(srv, cfg["poll"]),
                              name="push-watcher", daemon=True)
    thread.start()
    with _STATE_LOCK:
        _WATCHERS[ident] = thread
    return thread
