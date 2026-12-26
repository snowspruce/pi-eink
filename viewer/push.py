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
MAX_PAYLOAD = 4096
CURL_TIMEOUT = 15
BAD_TOKEN_REASONS = ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic", "ExpiredToken")
CATEGORY_APPROVAL = "PI_APPROVAL"
CATEGORY_ASK = "PI_ASK"

_STATE_LOCK = threading.Lock()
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


def _clip(value, limit: int) -> str:
    text = str(value or "").replace("\r", " ").replace("\n", " ").strip()
    return text if len(text) <= limit else text[:limit - 1] + "…"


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


def bg_payload(session_id: str, task_id: str, name: str = "",
               status: str = "completed", error: str = "") -> dict:
    failed = str(status or "").lower() in ("failed", "error")
    label = _clip(name, 60) or "background task"
    body = _clip(error, 160) if failed and error else ("%s completed" % label)
    return _fits({
        "aps": {
            "alert": {"title": "后台任务失败" if failed else "后台任务完成", "body": body},
            "sound": "default",
            "thread-id": "pi-session-%s" % (session_id or "unknown"),
        },
        "kind": "bg",
        "sessionId": session_id or "",
        "taskId": task_id or "",
        "status": str(status or "completed"),
        "action": {"type": "bg", "id": task_id or ""},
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


def _load_dedupe(srv) -> dict:
    try:
        data = json.loads(_dedupe_path(srv).read_text())
    except Exception:
        return {"sent": {}, "rate": {}}
    if not isinstance(data, dict):
        return {"sent": {}, "rate": {}}
    sent = data.get("sent") if isinstance(data.get("sent"), dict) else {}
    rate = data.get("rate") if isinstance(data.get("rate"), dict) else {}
    return {"sent": sent, "rate": rate}


def _save_dedupe(srv, state: dict) -> None:
    stamp = time.time()
    sent = {k: v for k, v in state.get("sent", {}).items()
            if isinstance(v, (int, float)) and stamp - v < DEDUPE_TTL}
    rate = {}
    for key, stamps in (state.get("rate") or {}).items():
        fresh = [t for t in stamps if isinstance(t, (int, float)) and stamp - t < RATE_WINDOW]
        if fresh:
            rate[key] = fresh
    payload = json.dumps({"sent": sent, "rate": rate}, ensure_ascii=False, indent=2)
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


def notify(srv, kind: str, session_id: str, pending_id: str, payload: dict, *,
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
    raw_bg = state.get("bg") if isinstance(state, dict) else None
    if isinstance(raw_bg, list):
        for task in raw_bg:
            if not isinstance(task, dict):
                continue
            status = srv.as_text(task.get("status") or "").strip().lower()
            if status not in ("completed", "failed", "error"):
                continue
            end = task.get("endTime")
            if not end:
                continue
            task_id = srv.as_text(task.get("id") or "")
            if not task_id:
                continue
            pending_id = "%s:%s" % (task_id, end)
            out.append(("bg", pending_id, bg_payload(
                sid, task_id, name=srv.as_text(task.get("name") or ""),
                status=status, error=srv.as_text(task.get("error") or ""))))
    return out


def poll_once(srv, environ=None) -> dict:
    """One watcher pass over live sessions; returns a small summary (tests use it)."""
    cfg = load_config(environ)
    if not enabled(cfg):
        return {"disabled": cfg["disabled"], "events": 0, "sent": 0}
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
            result = notify(srv, kind, sid, pending_id, payload, environ=environ)
            sent += int(result.get("sent") or 0)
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
