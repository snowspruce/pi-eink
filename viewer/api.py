"""Native client API v1.

Every handler receives the loaded `viewer/server.py` module object (`srv`) so this
file shares the server's paths, bridge registry, row cache and auth state instead of
importing a second copy of that module.  Authentication is Bearer-only and happens
here: the viewer's browser cookie / OTP gate never runs for `/api/`.

Contract: docs/NATIVE_API_V1.md.
"""

import base64
import datetime
import hashlib
import hmac
import json
import os
import secrets
import select
import socket
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import parse_qs, quote, unquote, urlencode, urlsplit

import autoloop
import control_cards
import e2ee
import supervisor
import work_ledger

API_PREFIX = "/api/v1"
VERSION = "1"
EXPECTED_BRIDGE_PROTOCOL = 2
MIN_APP_VERSION = "0.1.0"
_BRIDGE_REQUIRED_FEATURES = ("reload", "suggestPaging", "uiPrompt")
_IMAGE_MIMES = {"image/jpeg", "image/png", "image/webp", "image/gif"}
_MAX_IMAGE_B64 = 1_300_000
_MAX_IMAGES = 4
_ACTION_BODY_MAX = 131_072
_PAIR_BODY_MAX = 32_768
_SSE_POLL = 0.5
_SSE_HEARTBEAT = 15.0
_PAIR_WINDOW = 600
_PAIR_MAX_FAILS = 5
_PUSH_TOKEN_MIN = 32
_PUSH_TOKEN_MAX = 200
_PUSH_PLATFORMS = ("ios", "macos")
_PUSH_HEX = set("0123456789abcdefABCDEF")

_DEVICES_LOCK = threading.Lock()
_PAIR_LOCK = threading.Lock()
_PAIR_FAILS: dict = {}
_SEQ_LOCK = threading.Lock()
_SEQ_STATE: dict = {}


# ---------------------------------------------------------------- small helpers


def _send_bytes(handler, code: int, body: bytes, ctype: str, cache: str = "no-store", extra=()):
    handler.send_response(code)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Content-Length", str(len(body)))
    handler.send_header("X-Content-Type-Options", "nosniff")
    handler.send_header("Cache-Control", cache)
    for key, value in extra:
        handler.send_header(key, value)
    try:
        handler.end_headers()
        handler.wfile.write(body)
    except (BrokenPipeError, ConnectionResetError):
        handler.close_connection = True


def _send_json(handler, code: int, payload, extra=()) -> None:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    _send_bytes(handler, code, body, "application/json; charset=utf-8", extra=extra)


def _error(handler, code: int, msg: str, ok: bool = True) -> None:
    if ok:
        _send_json(handler, code, {"error": msg})
    else:
        _send_json(handler, code, {"ok": False, "msg": msg})


def _lang(handler, srv) -> str:
    raw = (handler.headers.get("X-Eink-Lang") or "").strip().lower()
    if not raw:
        raw = (handler.headers.get("Accept-Language") or "").strip().lower()
    if raw in ("zh", "en"):
        return raw
    if raw.startswith("en"):
        return "en"
    if raw.startswith("zh"):
        return "zh"
    return srv.DEFAULT_LANG


def _parts(path: str):
    if not path.startswith(API_PREFIX):
        return None
    rest = path[len(API_PREFIX):]
    if rest and not rest.startswith("/"):
        return None
    rest = rest.strip("/")
    if not rest:
        return []
    return [unquote(part) for part in rest.split("/") if part]


def _int(value, default: int = 0) -> int:
    if isinstance(value, bool):
        return default
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value)
    try:
        return int(str(value).strip())
    except Exception:
        return default


def _number(value, default=0):
    if isinstance(value, bool):
        return default
    if isinstance(value, (int, float)):
        return value
    try:
        text = str(value).strip()
        return int(text) if text.lstrip("-").isdigit() else float(text)
    except Exception:
        return default


def _timestamp(value) -> int:
    if isinstance(value, bool):
        return 0
    if isinstance(value, (int, float)):
        return int(value)
    text = str(value or "").strip()
    if not text:
        return 0
    try:
        return int(text)
    except Exception:
        pass
    try:
        return int(datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp() * 1000)
    except Exception:
        return 0


def _read_json_body(handler, cap: int):
    raw_len = (handler.headers.get("Content-Length") or "").strip()
    try:
        length = int(raw_len) if raw_len.isdigit() else 0
    except Exception:
        length = 0
    if length > cap:
        handler.close_connection = True
        return None, 413
    data = handler.rfile.read(length) if length > 0 else b""
    if not data.strip():
        return {}, None
    try:
        obj = json.loads(data.decode("utf-8"))
    except Exception:
        return None, 400
    if not isinstance(obj, dict):
        return None, 400
    return obj, None


def _valid_base64(raw: str) -> bool:
    if not raw or len(raw) % 4:
        return False
    if any(c not in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="
           for c in raw):
        return False
    try:
        decoded = base64.b64decode(raw, validate=True)
        return bool(decoded) and base64.b64encode(decoded).decode("ascii") == raw
    except Exception:
        return False


# ------------------------------------------------------------------- devices


def _devices_path(srv) -> Path:
    return Path(srv.TOKEN_FILE).parent / "devices.json"


def _load_devices(srv) -> list:
    try:
        data = json.loads(_devices_path(srv).read_text())
    except Exception:
        return []
    raw = data.get("devices") if isinstance(data, dict) else None
    if isinstance(raw, list):
        return [d for d in raw if isinstance(d, dict)]
    if isinstance(raw, dict):
        out = []
        for key, value in raw.items():
            if isinstance(value, dict):
                item = dict(value)
                item.setdefault("id", key)
                out.append(item)
        return out
    return []


def _device_id(srv, device: dict) -> str:
    return srv.as_text(device.get("id") or device.get("deviceId") or "")


def _device_view(srv, device: dict, ident: dict) -> dict:
    did = _device_id(srv, device)
    ident_id = srv.as_text(ident.get("id") or "")
    return {
        "id": did,
        "name": srv.as_text(device.get("name") or "device"),
        "caps": "full" if srv.as_text(device.get("caps")) == "full" else "readonly",
        "createdAt": _int(device.get("createdAt")),
        "current": bool(ident_id and ident_id != "master" and ident_id == did),
        "pushEnabled": bool(device.get("pushEnabled")) and bool(device_push_token(srv, device)),
    }


def _devices_view(srv, devices: list, ident: dict) -> list:
    out = [_device_view(srv, device, ident) for device in devices]
    out.sort(key=lambda item: (item["createdAt"], item["id"]))
    return out


def _write_devices(srv, devices: list) -> None:
    path = _devices_path(srv)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".%s.tmp" % secrets.token_hex(6))
    payload = json.dumps({"devices": devices}, ensure_ascii=False, indent=2)
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


# -------------------------------------------------------------- device push
# Helpers used by viewer/push.py (APNs provider) and the push registration
# endpoints below.  The push token itself never leaves devices.json (0600): the
# API only ever reports `pushEnabled`.


def device_id_of(srv, device: dict) -> str:
    return _device_id(srv, device)


def device_push_token(srv, device: dict) -> str:
    """Stored APNs token, or "" when the device has push disabled."""
    if not isinstance(device, dict) or device.get("pushEnabled") is False:
        return ""
    return srv.as_text(device.get("pushToken") or "")


def push_devices(srv) -> list:
    with _DEVICES_LOCK:
        return _load_devices(srv)


def _valid_push_token(raw) -> bool:
    if not isinstance(raw, str):
        return False
    if not (_PUSH_TOKEN_MIN <= len(raw) <= _PUSH_TOKEN_MAX):
        return False
    return all(ch in _PUSH_HEX for ch in raw)


def clear_device_push_token(srv, device_id: str) -> bool:
    """Drop a token APNs rejected (410/BadDeviceToken); keeps the device paired."""
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        hit = False
        for device in devices:
            if _device_id(srv, device) != device_id:
                continue
            device.pop("pushToken", None)
            device.pop("pushPlatform", None)
            device["pushEnabled"] = False
            hit = True
            break
        if not hit:
            return False
        try:
            _write_devices(srv, devices)
        except Exception:
            return False
    return True




def _push_enabled(srv) -> bool:
    """Whether this viewer has an APNs provider configured (self-hosted default: off)."""
    push_mod = getattr(srv, "push", None)
    if push_mod is None:
        return False
    try:
        return bool(push_mod.enabled(push_mod.load_config()))
    except Exception:
        return False


def _authenticate(handler, srv):
    raw = (handler.headers.get("Authorization") or "").strip()
    parts = raw.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return None
    given = parts[1].strip()
    if not given:
        return None
    master = srv.token()
    if master and hmac.compare_digest(given, master):
        return {"id": "master", "name": "master", "caps": "full"}
    for device in _load_devices(srv):
        stored = srv.as_text(device.get("token") or "")
        if stored and hmac.compare_digest(given, stored):
            return {
                "id": srv.as_text(device.get("id") or device.get("deviceId") or ""),
                "name": srv.as_text(device.get("name") or "device"),
                "caps": "full" if srv.as_text(device.get("caps")) == "full" else "readonly",
            }
    return None


# ---------------------------------------------------------- session / rows


def _real(path: str) -> str:
    if not path:
        return ""
    try:
        return os.path.realpath(os.path.expanduser(path))
    except Exception:
        return path


_SESSION_PATH_CACHE: dict = {}
_SESSION_PATH_CACHE_MAX = 1024
_SESSION_SUMMARY_CACHE: dict = {}


def _message_count_from_rows(srv, rows: list) -> int:
    """Cheap message count matching `len(_messages_for_path(...))` without converting
    blocks/JSON-dumping tool arguments. Used by `/sessions` and `/workbench` summaries
    where a busy/large session re-rendered on every poll used to dominate latency."""
    count = 0
    for row in rows:
        if not isinstance(row, dict):
            continue
        kind = row.get("type")
        if kind in ("compaction", "branch_summary"):
            count += 1
            continue
        if kind == "custom_message":
            custom_type = srv.as_text(row.get("customType") or "")
            if row.get("display") is False and custom_type not in (
                    "subagent-notify", "background-task-notification"):
                continue
            count += 1
            continue
        if kind == "custom":
            if srv.as_text(row.get("customType") or "") != "intercom_sent":
                continue
            data = row.get("data")
            if not isinstance(data, dict):
                continue
            to_name = _detail_text(srv, data.get("to"))
            msg = data.get("message") if isinstance(data.get("message"), dict) else {}
            body = _detail_text(srv, msg.get("text"))
            if to_name or body:
                count += 1
            continue
        if kind != "message":
            continue
        msg = row.get("message")
        if not isinstance(msg, dict):
            continue
        role = srv.as_text(msg.get("role") or "")
        if role in ("user", "assistant", "toolResult", "tool", "system"):
            count += 1
    return count


def _session_summary(srv, path, sid: str, meta: dict) -> tuple:
    """(title, messageCount) cached by (path, mtime_ns, size).

    `/sessions` listing used to parse every matching session file just to count
    messages and find the last user line; for a busy 40MB session that dominated the
    project page time. Cached while unchanged; appended files invalidate by mtime/size.
    """
    try:
        st = path.stat()
        key = (str(path), st.st_mtime_ns, st.st_size)
    except OSError:
        return srv.as_text(meta.get("first") or ""), 0
    cached = _SESSION_SUMMARY_CACHE.get(key)
    if cached is not None:
        return cached
    rows, _totals = srv.load_rows(path)
    active_rows, _branch = _branch_for_path(srv, path, rows)
    title = srv.session_title(path, meta)
    value = (title, _message_count_from_rows(srv, active_rows))
    if len(_SESSION_SUMMARY_CACHE) > 512:
        _SESSION_SUMMARY_CACHE.clear()
    _SESSION_SUMMARY_CACHE[key] = value
    return value


_SESSION_COMPLETION_CACHE: dict = {}


def _session_completion_ms(srv, path) -> int:
    """Timestamp (ms) of the last completed assistant turn, cached by file stamp.

    A turn completes on an assistant message whose stopReason is not toolUse/pending.
    Falls back to 0 when the session has no completed assistant turn yet (the caller
    then uses the file mtime and finally the bridge registration time).
    """
    if path is None:
        return 0
    try:
        st = path.stat()
    except OSError:
        return 0
    key = (str(path), st.st_mtime_ns, st.st_size)
    cached = _SESSION_COMPLETION_CACHE.get(key)
    if cached is not None:
        return cached
    loaded = srv.load_rows(path)
    rows = loaded[0] if isinstance(loaded, tuple) and loaded else loaded
    found = 0
    if isinstance(rows, list):
        for row in reversed(rows):
            if not isinstance(row, dict) or row.get("type") != "message":
                continue
            msg = row.get("message")
            if not isinstance(msg, dict) or msg.get("role") != "assistant":
                continue
            stop = srv.as_text(msg.get("stopReason") or "")
            if not stop or stop in ("toolUse", "pending"):
                continue
            raw = msg.get("timestamp") or row.get("timestamp")
            try:
                num = float(raw)
            except Exception:
                continue
            if num <= 0:
                continue
            if num < 1_000_000_000_000:
                num *= 1000
            found = int(num)
            break
    if len(_SESSION_COMPLETION_CACHE) > 512:
        _SESSION_COMPLETION_CACHE.clear()
    _SESSION_COMPLETION_CACHE[key] = found
    return found


def _session_updated_iso(srv, path, fallback: str = "") -> str:
    """Display/sort timestamp for a session: last completed turn, then file mtime,
    then bridge registration fallback (never the 60s heartbeat while a file exists)."""
    ms = _session_completion_ms(srv, path)
    if ms > 0:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ms / 1000.0))
    return _file_mtime_iso(path) or fallback


def _remember_session_path(srv, sid: str, path) -> None:
    if not sid or path is None:
        return
    candidate = Path(path)
    try:
        st = candidate.stat()
    except OSError:
        return
    key = (str(srv.SESSIONS), sid)
    if key not in _SESSION_PATH_CACHE and len(_SESSION_PATH_CACHE) >= _SESSION_PATH_CACHE_MAX:
        _SESSION_PATH_CACHE.pop(next(iter(_SESSION_PATH_CACHE)), None)
    _SESSION_PATH_CACHE[key] = (str(candidate), (st.st_mtime_ns, st.st_size))


def _cached_session_path(srv, sid: str):
    key = (str(srv.SESSIONS), sid)
    entry = _SESSION_PATH_CACHE.get(key)
    if not entry:
        return None
    raw, stamp = entry
    candidate = Path(raw)
    try:
        st = candidate.stat()
        if candidate.is_file() and (st.st_mtime_ns, st.st_size) == stamp:
            return candidate
    except OSError:
        pass
    _SESSION_PATH_CACHE.pop(key, None)
    return None


def _resolve_path(srv, sid: str):
    # Live sessions know their file from the bridge registry; prefer that over the
    # global session index walk (which can read thousands of headers).
    info = srv.live_bridges().get(sid)
    if isinstance(info, dict) and info.get("sessionFile"):
        candidate = Path(str(info["sessionFile"]))
        try:
            if candidate.is_file():
                _remember_session_path(srv, sid, candidate)
                return candidate
        except OSError:
            pass
    cached = _cached_session_path(srv, sid)
    if cached is not None:
        return cached
    path = srv.session_path_by_id(sid)
    if path is not None:
        _remember_session_path(srv, sid, path)
    return path


def _session_valid(srv, sid: str) -> bool:
    if not sid:
        return False
    if sid in srv.live_bridges():
        return True
    if _cached_session_path(srv, sid) is not None:
        return True
    return bool(srv.session_selected(sid))


def _block_arguments(srv, args) -> str:
    if isinstance(args, str):
        return args
    if args is None:
        return "{}"
    try:
        return json.dumps(args, ensure_ascii=False, separators=(",", ":"))
    except Exception:
        return srv.as_text(args)


def _convert_blocks(srv, sid: str, entry_id: str, content) -> list:
    if isinstance(content, str):
        return [{"type": "text", "text": content}] if content else []
    if not isinstance(content, list):
        return []
    out = []
    for index, block in enumerate(content):
        if isinstance(block, str):
            if block:
                out.append({"type": "text", "text": block})
            continue
        if not isinstance(block, dict):
            continue
        kind = block.get("type")
        if kind == "text" or (kind is None and "text" in block):
            out.append({"type": "text", "text": srv.as_text(block.get("text", ""))})
        elif kind == "thinking":
            value = block.get("thinking")
            if value is None:
                value = block.get("text", "")
            out.append({"type": "thinking", "text": srv.as_text(value)})
        elif kind == "toolCall":
            name = srv.as_text(block.get("name") or block.get("toolName") or "tool")
            args = block.get("arguments")
            if args is None:
                args = block.get("args")
            if args is None:
                args = block.get("input")
            out.append({"type": "tool_call", "name": name, "arguments": _block_arguments(srv, args)})
        elif kind == "image":
            mime = srv.as_text(block.get("mimeType") or block.get("mime_type") or "image/jpeg").lower()
            url = "%s/sessions/%s/images/%s/%d" % (
                API_PREFIX, quote(sid, safe=""), quote(entry_id, safe=""), index)
            out.append({"type": "image", "mime": mime, "url": url})
        else:
            text = block.get("text")
            if isinstance(text, str) and text:
                out.append({"type": "text", "text": text})
    return out


def _content_text(srv, content) -> str:
    if isinstance(content, str):
        return content.strip()
    if isinstance(content, list):
        parts = []
        for block in content:
            if isinstance(block, str):
                if block:
                    parts.append(block)
                continue
            if not isinstance(block, dict):
                continue
            kind = block.get("type")
            if kind == "text":
                text = srv.as_text(block.get("text", ""))
            elif kind == "thinking":
                text = srv.as_text(block.get("thinking") or block.get("text") or "")
            elif kind == "image":
                text = "[image]"
            else:
                text = srv.as_text(block.get("text") or "")
            if text:
                parts.append(text)
        return "\n".join(parts).strip()
    if content is None:
        return ""
    return srv.as_text(content).strip()


def _detail_int(srv, value):
    """Integer whitelist coercion for note details; None for bool/None/non-numeric."""
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value) if value.is_integer() else None
    text = srv.as_text(value).strip()
    if not text:
        return None
    try:
        int(text)
    except ValueError:
        return None
    return srv._num_int(text)


def _detail_text(srv, value) -> str:
    """Trimmed scalar text for note details; objects/lists/bools are dropped."""
    if isinstance(value, str):
        return value.strip()
    if value is None or isinstance(value, (bool, dict, list)):
        return ""
    return srv.as_text(value).strip()


def _note_details(srv, custom_type: str, raw):
    """Structured `details` whitelist for note custom messages.

    Mirrors the fields viewer/server.py renders in `custom_message_html` (background
    tasks) and `subagent_notify_html` (`details.runs`).  Unknown/extra keys from the
    extension state never pass through; empty/missing/invalid values are omitted
    (never negative durations or bool-as-int).  Returns None when nothing is usable.
    """
    if not isinstance(raw, dict):
        return None
    if custom_type == "background-task-notification":
        out = {}
        for key in ("status", "name", "id", "outputPath", "command", "error"):
            text = _detail_text(srv, raw.get(key))
            if text:
                out[key] = text
        exit_code = _detail_int(srv, raw.get("exitCode"))
        if exit_code is not None:
            out["exitCode"] = exit_code
        start = _detail_int(srv, raw.get("startTime"))
        end = _detail_int(srv, raw.get("endTime"))
        if start is not None and start > 0:
            out["startTime"] = start
        if end is not None and end > 0:
            out["endTime"] = end
        duration = _detail_int(srv, raw.get("durationMs"))
        # pi-background-tasks snapshots carry start/end but no durationMs; derive it
        # the same way custom_message_html does (st > 0 and en >= st).
        if duration is None and start is not None and end is not None and start > 0 and end >= start:
            duration = end - start
        if duration is not None and duration >= 0:
            out["durationMs"] = duration
        return out or None
    if custom_type == "subagent-notify":
        raw_runs = raw.get("runs")
        if not isinstance(raw_runs, list):
            return None
        runs = []
        for item in raw_runs:
            if not isinstance(item, dict):
                continue
            run = {
                "agent": _detail_text(srv, item.get("agent")) or "subagent",
                "status": _detail_text(srv, item.get("status")) or "completed",
            }
            duration = _detail_int(srv, item.get("durationMs"))
            if duration is not None and duration >= 0:
                run["durationMs"] = duration
            runs.append(run)
        return {"runs": runs} if runs else None
    if custom_type == "intercom_message":
        # pi-intercom custom_message details: keep only the fields the native note
        # card renders; never pass attachment bytes / session internals through.
        from_raw = raw.get("from") if isinstance(raw.get("from"), dict) else {}
        msg_raw = raw.get("message") if isinstance(raw.get("message"), dict) else {}
        out = {}
        from_name = _detail_text(srv, from_raw.get("name")) or _detail_text(srv, from_raw.get("id"))
        if from_name:
            out["fromName"] = from_name
        from_cwd = _detail_text(srv, from_raw.get("cwd"))
        if from_cwd:
            out["fromCwd"] = from_cwd
        msg_id = _detail_text(srv, msg_raw.get("id"))
        if msg_id:
            out["messageId"] = msg_id
        body = _detail_text(srv, raw.get("bodyText"))
        if not body:
            content = msg_raw.get("content")
            if isinstance(content, dict):
                body = _detail_text(srv, content.get("text"))
            elif isinstance(content, str):
                body = _detail_text(srv, content)
        if body:
            out["bodyText"] = body
        reply = _detail_text(srv, raw.get("replyCommand"))
        if reply:
            out["replyCommand"] = reply
        if isinstance(msg_raw.get("expectsReply"), bool):
            out["expectsReply"] = bool(msg_raw.get("expectsReply"))
        return out or None
    return None


_MESSAGES_CACHE: dict = {}
_MESSAGES_CACHE_MAX = 4
_MESSAGES_CACHE_LOCK = threading.Lock()
_INPUTS_CACHE: dict = {}
_INPUTS_CACHE_MAX = 8
_INPUTS_CACHE_LOCK = threading.Lock()
_INPUT_PREVIEW_LIMIT = 280
_PERF_SLOW_MS = 100.0


def clear_api_caches() -> None:
    """Test/fixture reset helper for the module-level API caches."""
    with _MESSAGES_CACHE_LOCK:
        _MESSAGES_CACHE.clear()
    with _INPUTS_CACHE_LOCK:
        _INPUTS_CACHE.clear()
    with _BRANCH_CACHE_LOCK:
        _BRANCH_CACHE.clear()
    with _SNAPSHOT_LOCK:
        _SNAPSHOT_CACHE.clear()
    with _SEQ_LOCK:
        _SEQ_STATE.clear()
    _SESSION_COMPLETION_CACHE.clear()
    with _WORKBENCH_RECENT_LOCK:
        _WORKBENCH_RECENT_CACHE["key"] = None
        _WORKBENCH_RECENT_CACHE["at"] = 0.0
        _WORKBENCH_RECENT_CACHE["rows"] = []
        _WORKBENCH_RECENT_CACHE["refreshing"] = False
    with _PORTFOLIO_LIVE_LOCK:
        _PORTFOLIO_LIVE_CACHE.update(key=None, at=0.0, rows=[])


def _input_outline_from_rows(srv, rows: list) -> list:
    """Compact user-input index for the whole session, without converting images
    or assistant/tool blocks. Used by clients' input minimap so they can outline
    every human input while lazily loading only the target message window."""
    out = []
    for index, row in enumerate(rows):
        if not isinstance(row, dict) or row.get("type") != "message":
            continue
        message = row.get("message")
        if not isinstance(message, dict):
            continue
        if srv.as_text(message.get("role") or "") != "user":
            continue
        content = message.get("content")
        parts = []
        has_image = False
        if isinstance(content, str):
            text = content.strip()
        elif isinstance(content, list):
            for block in content:
                if isinstance(block, str):
                    if block:
                        parts.append(block)
                    continue
                if not isinstance(block, dict):
                    continue
                kind = block.get("type")
                if kind == "image":
                    has_image = True
                elif kind in ("thinking", "toolCall", "tool_call"):
                    continue
                else:
                    # Matches _convert_blocks: text/legacy blocks and unknown blocks
                    # carrying a string `text` are visible as text.
                    value = block.get("text")
                    if isinstance(value, str) and value:
                        parts.append(value)
            text = "\n".join(parts).strip()
        else:
            # _convert_blocks only accepts str/list content; other shapes render no
            # blocks, so they must not produce an unreachable minimap tick.
            text = ""
        if not text and not has_image:
            continue
        entry_id = srv.as_text(row.get("id") or ("row-%d" % index))
        truncated = len(text) > _INPUT_PREVIEW_LIMIT
        item = {
            "id": entry_id,
            "preview": text[:_INPUT_PREVIEW_LIMIT],
            "hasImage": has_image,
            "truncated": truncated,
        }
        out.append(item)
    return out


_BRANCH_CACHE: dict = {}
_BRANCH_CACHE_LOCK = threading.Lock()
_BRANCH_CACHE_MAX = 16


def _branch_info_from_rows(srv, rows: list):
    """Active branch + metadata; canonical tree walk lives in viewer/server.py so the
    e-ink/Web page and `/api/v1` always agree on which rows belong to the session."""
    return srv.active_branch_rows(rows)


def _branch_for_path(srv, path, rows: list):
    if path is None:
        return rows, {"count": 1, "points": [], "summaries": 0}
    key_path = str(path)
    stamps = getattr(srv, "ROWS_STAMPS", None)
    stamp = stamps.get(key_path) if isinstance(stamps, dict) else None
    if stamp is None:
        try:
            st = path.stat()
            stamp = (st.st_mtime_ns, st.st_size)
        except OSError:
            return _branch_info_from_rows(srv, rows)
    key = (key_path, stamp)
    with _BRANCH_CACHE_LOCK:
        hit = _BRANCH_CACHE.get(key)
        if hit is not None:
            _BRANCH_CACHE.pop(key)
            _BRANCH_CACHE[key] = hit
            return hit
    active_rows, meta = _branch_info_from_rows(srv, rows)
    with _BRANCH_CACHE_LOCK:
        for old_key in [k for k in _BRANCH_CACHE if k[0] == key_path and k != key]:
            _BRANCH_CACHE.pop(old_key, None)
        if len(_BRANCH_CACHE) >= _BRANCH_CACHE_MAX and key not in _BRANCH_CACHE:
            _BRANCH_CACHE.pop(next(iter(_BRANCH_CACHE)), None)
        _BRANCH_CACHE[key] = (active_rows, meta)
    return active_rows, meta


def _inputs_for_path(srv, path, rows: list, sid: str) -> list:
    if path is None:
        return _input_outline_from_rows(srv, rows)
    key_path = str(path)
    stamps = getattr(srv, "ROWS_STAMPS", None)
    stamp = stamps.get(key_path) if isinstance(stamps, dict) else None
    if stamp is None:
        try:
            st = path.stat()
            stamp = (st.st_mtime_ns, st.st_size)
        except OSError:
            return _input_outline_from_rows(srv, rows)
    key = (key_path, stamp, sid)
    with _INPUTS_CACHE_LOCK:
        hit = _INPUTS_CACHE.get(key)
        if hit is not None:
            _INPUTS_CACHE.pop(key)
            _INPUTS_CACHE[key] = hit
            return hit
    active_rows, _branch = _branch_for_path(srv, path, rows)
    items = _input_outline_from_rows(srv, active_rows)
    with _INPUTS_CACHE_LOCK:
        for old_key in [k for k in _INPUTS_CACHE if k[0] == key_path and k != key]:
            _INPUTS_CACHE.pop(old_key, None)
        if len(_INPUTS_CACHE) >= _INPUTS_CACHE_MAX and key not in _INPUTS_CACHE:
            _INPUTS_CACHE.pop(next(iter(_INPUTS_CACHE)), None)
        _INPUTS_CACHE[key] = items
    return items


def _messages_for_path(srv, path, rows: list, sid: str) -> list:
    """Converted messages cached by (path, mtime_ns/size, sid).

    Use the stamp actually used by `srv.load_rows()` instead of re-stat'ing
    here: an append between parsing and this stat used to cache old rows under
    the new stamp, hiding the new message until the next append.
    """
    if path is None:
        return _messages_from_rows(srv, rows, sid)
    key_path = str(path)
    stamps = getattr(srv, "ROWS_STAMPS", None)
    stamp = stamps.get(key_path) if isinstance(stamps, dict) else None
    if stamp is None:
        try:
            st = path.stat()
            stamp = (st.st_mtime_ns, st.st_size)
        except OSError:
            return _messages_from_rows(srv, rows, sid)
    key = (key_path, stamp, sid)
    with _MESSAGES_CACHE_LOCK:
        hit = _MESSAGES_CACHE.get(key)
        if hit is not None:
            _MESSAGES_CACHE.pop(key)
            _MESSAGES_CACHE[key] = hit
            return hit
    active_rows, _branch = _branch_for_path(srv, path, rows)
    messages = _messages_from_rows(srv, active_rows, sid)
    with _MESSAGES_CACHE_LOCK:
        # Keep at most one stamp per file so a busy append-only session cannot
        # evict other sessions while only its own old versions are replaced.
        for old_key in [k for k in _MESSAGES_CACHE if k[0] == key_path and k != key]:
            _MESSAGES_CACHE.pop(old_key, None)
        if len(_MESSAGES_CACHE) >= _MESSAGES_CACHE_MAX and key not in _MESSAGES_CACHE:
            _MESSAGES_CACHE.pop(next(iter(_MESSAGES_CACHE)), None)
        _MESSAGES_CACHE[key] = messages
    return messages


_SUBAGENT_DETAIL_MAX_BLOCK = 4000
_SUBAGENT_DETAIL_MAX_TOOL_ARGS = 2000


def _subagent_child_path(srv, raw: str):
    """Resolve a subagent child session file under the sessions root only."""
    raw = srv.as_text(raw or "").strip()
    if not raw:
        return None
    try:
        target = Path(raw).resolve()
    except Exception:
        return None
    roots = []
    for candidate in (getattr(srv, "SESSIONS", None), Path.home() / ".pi/agent/sessions"):
        if not candidate:
            continue
        try:
            roots.append(Path(candidate).resolve())
        except Exception:
            pass
    for root in roots:
        try:
            if os.path.commonpath([str(target), str(root)]) != str(root):
                continue
            if target.is_file():
                return target
        except Exception:
            continue
    return None


def _subagent_clip_text(text: str, max_chars: int):
    if len(text) <= max_chars:
        return text, False
    return text[:max_chars].rstrip() + "\u2026", True


def _subagent_detail_messages(srv, rows: list, sid: str, limit: int):
    """Normalize child transcript rows into Message payloads for the detail sheet.

    Keeps user/assistant/tool rows with thinking + tool calls + tool result text;
    image blocks are dropped (the child image route is not exposed), and oversized
    blocks are clipped so polling stays small even for long-running subagents.
    """
    all_messages = _messages_from_rows(srv, rows, sid)
    filtered = [m for m in all_messages if m.get("role") in ("user", "assistant", "tool")]
    total = len(filtered)
    window = filtered[-limit:] if limit > 0 else filtered
    clipped = len(window) < total
    out = []
    for message in window:
        blocks = []
        for block in message.get("blocks") or []:
            if not isinstance(block, dict):
                continue
            kind = block.get("type")
            if kind in ("text", "thinking"):
                text, was_clipped = _subagent_clip_text(
                    srv.as_text(block.get("text") or ""), _SUBAGENT_DETAIL_MAX_BLOCK)
                if was_clipped:
                    clipped = True
                if text:
                    blocks.append({"type": kind, "text": text})
            elif kind == "tool_call":
                args, was_clipped = _subagent_clip_text(
                    srv.as_text(block.get("arguments") or ""), _SUBAGENT_DETAIL_MAX_TOOL_ARGS)
                if was_clipped:
                    clipped = True
                blocks.append({
                    "type": "tool_call",
                    "name": srv.as_text(block.get("name") or "tool"),
                    "arguments": args,
                })
        item = dict(message)
        item["blocks"] = blocks
        out.append(item)
    return out, total, clipped


def _subagent_detail_payload(srv, sid: str, run_id: str, limit: int):
    path = _resolve_path(srv, sid)
    if path is None:
        return None, 404, "session_not_found"
    info = srv.subagent_run_detail(path, run_id)
    if not isinstance(info, dict) or not isinstance(info.get("run"), dict):
        return None, 404, "subagent_not_found"
    run = info["run"]
    child = _subagent_child_path(srv, info.get("sessionFile") or "")
    messages, total, truncated, has_transcript = [], 0, False, False
    if child is not None:
        try:
            rows, _totals = srv.load_rows(child)
            active_rows, _branch = _branch_for_path(srv, child, rows)
            messages, total, truncated = _subagent_detail_messages(
                srv, active_rows, srv.as_text(run.get("id") or run_id), limit)
            has_transcript = True
        except Exception:
            messages, total, truncated, has_transcript = [], 0, False, False
    return {
        "run": run,
        "messages": messages,
        "totalMessages": total,
        "truncated": truncated,
        "hasTranscript": has_transcript,
    }, 200, ""


def _perf_log(srv, kind: str, **fields) -> None:
    try:
        log_path = getattr(srv, "API_PERF_LOG", None)
        if log_path is None:
            log_path = Path(str(getattr(srv, "DIAG_LOG", Path.home() / ".pi/eink/diag.log"))).parent / "api-perf.log"
        parts = " ".join("%s=%s" % (k, str(v).replace("\t", " ").replace("\n", " ")) for k, v in fields.items())
        line = "%s\t%s\t%s" % (time.strftime("%Y-%m-%d %H:%M:%S"), kind, parts)
        srv.append_bounded(Path(str(log_path)), line, limit=512 * 1024)
    except Exception:
        pass


def _intercom_replied_ids(srv, rows: list) -> set:
    """Ask message IDs answered by an intercom reply in this session.

    pi-intercom records an incoming ask as a custom_message/intercom_message note and
    records the recipient's reply as a separate custom/intercom_sent entry whose
    `data.message.replyTo` is the ask message id. The original note is immutable in
    JSONL, so derive the resolved state here for the native client badge.
    """
    replied = set()
    for row in rows:
        if not isinstance(row, dict) or row.get("type") != "custom":
            continue
        if srv.as_text(row.get("customType") or "") != "intercom_sent":
            continue
        data = row.get("data")
        if not isinstance(data, dict):
            continue
        message = data.get("message")
        if not isinstance(message, dict):
            continue
        reply_to = srv.as_text(message.get("replyTo") or "")
        if reply_to:
            replied.add(reply_to)
    return replied


def _ask_result_details(raw) -> dict | None:
    """Whitelisted questionnaire decision result from an ask_user_question toolResult."""
    if not isinstance(raw, dict):
        return None
    answers_raw = raw.get("answers")
    if not isinstance(answers_raw, list) and "cancelled" not in raw:
        return None
    answers = []
    for entry in answers_raw if isinstance(answers_raw, list) else []:
        if not isinstance(entry, dict):
            continue
        answer = {}
        qi = _int(entry.get("questionIndex"))
        if qi >= 0:
            answer["questionIndex"] = qi
        for key in ("question", "kind", "answer", "notes"):
            val = entry.get(key)
            if isinstance(val, str) and val.strip():
                answer[key] = val[:2000]
        selected = entry.get("selected")
        if isinstance(selected, list):
            clean = [x[:500] for x in selected if isinstance(x, str) and x.strip()][:20]
            if clean:
                answer["selected"] = clean
        if answer:
            answers.append(answer)
    details = {"cancelled": bool(raw.get("cancelled"))}
    if answers:
        details["answers"] = answers
    gn = raw.get("globalNote")
    if isinstance(gn, str) and gn.strip():
        details["globalNote"] = gn[:2000]
    unanswered = raw.get("unanswered")
    if isinstance(unanswered, list):
        clean = [_int(x) for x in unanswered if _int(x) >= 0]
        if clean:
            details["unanswered"] = clean
    err = raw.get("error")
    if isinstance(err, str) and err.strip():
        details["error"] = err[:500]
    if not answers and not details["cancelled"] and "error" not in details:
        return None
    return details


def _messages_from_rows(srv, rows: list, sid: str) -> list:
    out = []
    replied_intercom_ids = _intercom_replied_ids(srv, rows)
    # Start of the current turn (first user message after the previous turn ended), used
    # to report how long the assistant took to finish that turn.
    turn_start = None
    for index, row in enumerate(rows):
        if not isinstance(row, dict):
            continue
        kind = row.get("type")
        entry_id = srv.as_text(row.get("id") or ("row-%d" % index))
        timestamp = _timestamp(row.get("timestamp"))
        if kind in ("compaction", "branch_summary"):
            # Compaction / branch summaries end the current turn boundary: an elapsed
            # span measured from a pre-... user message would be nonsense. Both carry a
            # markdown summary; expose `compaction` metadata so the App can render a
            # proper card (tokens before / first kept entry / source branch) instead of
            # a one-line divider.
            turn_start = None
            text = _content_text(srv, row.get("summary") if row.get("summary") is not None
                                 else row.get("content"))
            blocks = [{"type": "text", "text": text}] if text else []
            info = {"kind": "compaction" if kind == "compaction" else "branchSummary"}
            if kind == "compaction":
                tokens_before = row.get("tokensBefore")
                if isinstance(tokens_before, int) and not isinstance(tokens_before, bool) and tokens_before >= 0:
                    info["tokensBefore"] = tokens_before
                kept = srv.as_text(row.get("firstKeptEntryId") or "")
                if kept:
                    info["firstKeptEntryId"] = kept
            else:
                from_id = srv.as_text(row.get("fromId") or "")
                if from_id:
                    info["fromId"] = from_id
            item = {
                "id": entry_id, "role": "compaction", "timestamp": timestamp,
                "blocks": blocks, "compaction": info,
            }
            if text:
                item["text"] = text
            out.append(item)
            continue
        if kind == "custom_message":
            custom_type = srv.as_text(row.get("customType") or "")
            visible = row.get("display") is not False
            if not visible and custom_type not in ("subagent-notify", "background-task-notification"):
                continue
            text = _content_text(srv, row.get("content"))
            if not text and custom_type == "background-task-notification":
                details = row.get("details") if isinstance(row.get("details"), dict) else {}
                bits = [
                    srv.as_text(details.get("status") or ""),
                    srv.as_text(details.get("name") or details.get("id") or ""),
                ]
                text = " ".join(bit for bit in bits if bit).strip()
            blocks = [{"type": "text", "text": text}] if text else []
            item = {
                "id": entry_id, "role": "note", "timestamp": timestamp,
                "customType": custom_type, "text": text, "blocks": blocks,
            }
            details = _note_details(srv, custom_type, row.get("details"))
            if details and custom_type == "intercom_message":
                message_id = details.get("messageId")
                if isinstance(message_id, str) and message_id in replied_intercom_ids:
                    details["replied"] = True
            if details:
                item["details"] = details
            out.append(item)
            continue
        if kind == "custom":
            # pi-intercom records outgoing sends as custom/intercom_sent entries (the
            # toolCall/toolResult rows are hidden in the App transcript). Surface them
            # as an outgoing Intercom card at the same point in the timeline.
            if srv.as_text(row.get("customType") or "") != "intercom_sent":
                continue
            data = row.get("data")
            if not isinstance(data, dict):
                continue
            to_name = _detail_text(srv, data.get("to"))
            msg_raw = data.get("message") if isinstance(data.get("message"), dict) else {}
            body_text = _detail_text(srv, msg_raw.get("text"))
            msg_id = _detail_text(srv, data.get("messageId"))
            if not to_name and not body_text:
                continue
            text = body_text or to_name
            item = {
                "id": entry_id, "role": "note", "timestamp": timestamp,
                "customType": "intercom_sent", "text": text,
                "blocks": [{"type": "text", "text": text}] if text else [],
            }
            details = {}
            if to_name:
                details["toName"] = to_name
            if body_text:
                details["bodyText"] = body_text
            if msg_id:
                details["messageId"] = msg_id
            if details:
                item["details"] = details
            out.append(item)
            continue
        if kind != "message":
            continue
        message = row.get("message")
        if not isinstance(message, dict):
            continue
        raw_role = srv.as_text(message.get("role") or "")
        role = {
            "user": "user", "assistant": "assistant",
            "toolResult": "tool", "tool": "tool", "system": "system",
        }.get(raw_role)
        if not role:
            continue
        blocks = _convert_blocks(srv, sid, entry_id, message.get("content"))
        item = {
            "id": entry_id, "role": role, "timestamp": timestamp, "blocks": blocks,
        }
        if role == "tool":
            tool_name = srv.as_text(message.get("toolName") or message.get("name") or "")
            raw_details = message.get("details") if isinstance(message.get("details"), dict) else None
            has_ask_shape = isinstance(raw_details, dict) and (
                "answers" in raw_details or "cancelled" in raw_details)
            ask_details = _ask_result_details(raw_details) if has_ask_shape else None
            if ask_details is not None:
                envelope = _content_text(srv, message.get("content"))
                out.append({
                    "id": entry_id, "role": "note", "timestamp": timestamp,
                    "customType": "ask_user_question_result",
                    "text": envelope,
                    "blocks": [{"type": "text", "text": envelope}] if envelope else [],
                    "details": ask_details,
                })
                continue
            item["name"] = tool_name
            item["isError"] = bool(message.get("isError"))
        if role == "user":
            if turn_start is None and timestamp:
                turn_start = timestamp
        elif role == "assistant":
            stop_reason = srv.as_text(message.get("stopReason") or "")
            if stop_reason:
                item["stopReason"] = stop_reason
            # A turn ends on the first non-toolUse assistant message; only a clean
            # `stop` reports elapsed time (error/aborted/length are not "finished").
            if stop_reason and stop_reason != "toolUse":
                if stop_reason == "stop" and turn_start and timestamp and timestamp >= turn_start:
                    item["elapsedMs"] = timestamp - turn_start
                turn_start = None
        out.append(item)
    return out


# ------------------------------------------------------- bridge / snapshot


def _bridge_request(srv, port: int, method: str, path: str, data=None, lang: str = "",
                    timeout: float = 10.0):
    url = "http://127.0.0.1:%d%s" % (port, path)
    req = urllib.request.Request(url, data=data, method=method)  # noqa: S310 - loopback bridge url, built here
    req.add_header("Cookie", "%s=%s" % (srv.COOKIE, srv.token()))
    req.add_header("User-Agent", "viewer")
    req.add_header("Accept", "application/json")
    req.add_header("X-Eink-Lang", lang or "zh")
    if data:
        req.add_header("Content-Type", "application/x-www-form-urlencoded")
    try:
        with srv._bridge_opener().open(req, timeout=timeout) as resp:
            return int(getattr(resp, "status", 200)), resp.read(), dict(resp.getheaders())
    except urllib.error.HTTPError as err:
        try:
            body = err.read()
        except Exception:
            body = b""
        try:
            err.close()
        except Exception:
            pass
        return int(err.code), body, dict(err.headers.items()) if err.headers else {}
    except Exception as err:
        return 502, None, {"error": str(err)}


def _parse_bridge_body(raw) -> dict:
    if raw is None:
        return {}
    try:
        data = json.loads(raw.decode("utf-8"))
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}


def _proxy_json(handler, srv, status: int, raw, lang: str, fallback_msg: str) -> None:
    if raw is None:
        _send_json(handler, 502, {"ok": False, "msg": srv.tr("bridge_not_running_short", lang)})
        return
    payload = _parse_bridge_body(raw)
    if payload:
        _send_json(handler, status, payload)
        return
    text = raw.decode("utf-8", "replace").strip()[:500] or fallback_msg
    _send_json(handler, status, {"ok": status < 400, "msg": text})


def _normalize_queue_item(srv, item: dict) -> dict:
    out = {
        "i": _int(item.get("i")),
        "text": srv.as_text(item.get("text") or ""),
        "at": _int(item.get("at")),
    }
    if item.get("image"):
        out["image"] = True
    return out


def _normalize_bg(srv, raw) -> list:
    if not isinstance(raw, list):
        return []
    out = []
    for task in raw:
        if not isinstance(task, dict):
            continue
        ident = srv.as_text(task.get("id") or "").strip()
        if not ident:
            continue
        out.append({
            "id": ident,
            "name": srv.as_text(task.get("name") or "").strip(),
            "status": srv.as_text(task.get("status") or ""),
            "startTime": _int(task.get("startTime")),
            "endTime": _int(task.get("endTime")),
            "error": srv.as_text(task.get("error") or "").strip(),
        })
    return out


def _ask_items(srv, state, sid: str, caps: str) -> list:
    if caps != "full" or not isinstance(state, dict):
        return []
    boxes = srv.ask_boxes(state, sid, caps, "en")
    valid = {key.split(":", 1)[1] for key, _html in boxes if key.startswith("ask:")}
    raw = state.get("ask")
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        ident = srv.as_text(item.get("toolCallId") or "")
        if not ident or ident not in valid:
            continue
        questions = []
        for question in item.get("questions") or []:
            if not isinstance(question, dict):
                continue
            options = []
            for option in question.get("options") or []:
                if not isinstance(option, dict):
                    continue
                options.append({
                    "label": srv.as_text(option.get("label") or ""),
                    "description": srv.as_text(option.get("description") or ""),
                })
            questions.append({
                "header": srv.as_text(question.get("header") or ""),
                "question": srv.as_text(question.get("question") or ""),
                "multiSelect": bool(question.get("multiSelect")),
                "options": options,
            })
        out.append({"toolCallId": ident, "questions": questions, "at": _int(item.get("at"))})
    return out


def _approval_card(srv, port: int, caps: str):
    if caps != "full" or not port:
        return None
    data = srv.pending_approval()
    if not data or not srv.pending_owned_by(port, data):
        return None
    return {
        "id": srv.as_text(data.get("id") or ""),
        "command": srv.as_text(data.get("command") or ""),
        "reason": srv.as_text(data.get("reason") or ""),
        "at": _int(data.get("at")),
        "timeoutMs": _int(data.get("timeoutMs") or 120000),
    }


def _todo_tasks(srv, rows: list) -> list:
    # Only surface the current active batch (pending/in_progress + tasks completed in
    # the current turn); cumulative completed tasks from earlier turns stay hidden.
    return srv.todo_display_tasks(rows)


def _session_meta_fields(srv, sid: str, path):
    meta = srv.session_meta(path) if path is not None else {}
    info = srv.live_bridges().get(sid)
    cwd = srv.as_text(meta.get("cwd") or (info.get("cwd") if isinstance(info, dict) else "") or "")
    title = ""
    if path is not None:
        title = srv.session_title(path, meta)
    if not title:
        title = srv.as_text(meta.get("first") or "")
    return cwd, cwd, title


_LIVE_PLACEHOLDERS = (
    "正在梳理上下文…",
    "正在规划下一步…",
    "正在分析问题…",
    "正在组织回答…",
    "正在检查细节…",
)
_LIVE_PLACEHOLDERS_EN = (
    "Working through the context…",
    "Planning the next step…",
    "Analyzing the problem…",
    "Organizing the answer…",
    "Checking the details…",
)


def _clip_live_text(srv, text: str, max_units: int = 36) -> str:
    """One-line clock for both shipped 0.1.7 (no lineLimit) and newer App builds:
    collapse whitespace/newlines, keep roughly one phone line of display width, and
    ellipsize the rest so the row never wraps or grows taller than the viewport."""
    raw = " ".join(srv.as_text(text or "").split())
    if not raw:
        return ""
    width = 0
    kept = []
    for ch in raw:
        unit = 2 if ord(ch) > 0x2E7F else 1
        if width + unit > max_units:
            break
        kept.append(ch)
        width += unit
    out = "".join(kept).rstrip()
    if len(out) < len(raw):
        return (out[:-1].rstrip() if out else "") + "…"
    return out


def _live_body(srv, text: str, max_chars: int = 1200) -> str:
    """Multi-line tail for the App's two-line rolling viewport. Keeps real newlines
    (TUI-like), bounds payload size by keeping the newest characters and dropping a
    partial leading line so the tail starts cleanly."""
    raw = srv.as_text(text or "").replace("\r\n", "\n").replace("\r", "\n").strip("\n")
    if not raw:
        return ""
    if len(raw) <= max_chars:
        return raw
    tail = raw[-max_chars:]
    cut = tail.find("\n")
    if cut >= 0 and cut + 1 < len(tail):
        tail = tail[cut + 1:]
    return tail.strip("\n")


def _live_placeholder(sid: str, seed_ms: int, lang: str = "zh") -> str:
    pool = _LIVE_PLACEHOLDERS_EN if lang == "en" else _LIVE_PLACEHOLDERS
    digest = hashlib.sha256(("%s:%s" % (sid, seed_ms)).encode("utf-8")).digest()
    return pool[digest[0] % len(pool)]


def _live_activity_text(activity: str, kind: str, live_text: str, placeholder: bool) -> str:
    """Keep the legacy card detail non-empty for thinking/starting phases while
    liveText carries the real one-line text above the card. Shipped 0.1.7 renders
    ``detailText == "等待模型响应…"`` whenever activity is empty, so a tiny ``▸ …``
    avoids that stuck waiting line there; newer App hides the detail row entirely
    for thinking/text. Tool detail (and text-phase hidden detail) stay untouched."""
    if not live_text:
        return activity
    if kind == "thinking":
        return "\u25b8 \u2026"
    if kind == "text":
        return ""
    return activity


def _live_activity_kind(kind: str, live_text: str, placeholder: bool,
                        live_text_kind: str) -> str:
    """Phase label for the App card. An active tool always wins; streaming ordinary
    text upgrades a stale persisted thinking phase to `text`; otherwise keep the
    persisted activity kind and fall back to thinking while only a placeholder
    exists (no text yet)."""
    if kind == "tool":
        return kind
    if live_text and not placeholder and live_text_kind == "text":
        return "text"
    if kind:
        return kind
    if not live_text:
        return ""
    if placeholder:
        return "thinking"
    return live_text_kind if live_text_kind in ("thinking", "text") else "thinking"


def _snapshot_content(srv, sid: str, limit: int, caps: str, prefetched=None, lang: str = "zh") -> dict:
    pf = prefetched if isinstance(prefetched, dict) else {}
    path = pf["path"] if "path" in pf else _resolve_path(srv, sid)
    if path is not None:
        rows, totals = srv.load_rows(path)
    else:
        rows, totals = [], srv.usage_totals([])
    info = pf["info"] if "info" in pf else srv.live_bridges().get(sid)
    live = isinstance(info, dict)
    port = pf["port"] if "port" in pf else srv.bridge_port_for(sid)
    state = pf["state"] if "state" in pf else (srv.agent_state(port) if port else None)
    if live and isinstance(state, dict):
        _maybe_upgrade_ui_answer(srv, sid, info, state)
    busy = bool(state) and state.get("idle") is False
    activity, activity_kind = srv.running_activity_info(rows) if busy else ("", "")
    waiting_for_user = None
    raw_ui_prompt = (state or {}).get("uiPrompt") if isinstance(state, dict) else None
    if isinstance(raw_ui_prompt, dict) and raw_ui_prompt.get("active") is not False:
        prompt_kind = srv.as_text(raw_ui_prompt.get("kind") or "custom").strip().lower()
        if prompt_kind not in ("select", "confirm", "input", "editor", "custom"):
            prompt_kind = "custom"
        prompt_title = srv.as_text(raw_ui_prompt.get("title") or "").strip()[:200]
        waiting_for_user = {
            "active": True,
            "kind": prompt_kind,
            "title": prompt_title,
        }
        prompt_at = _int(raw_ui_prompt.get("at"))
        if prompt_at > 0:
            waiting_for_user["at"] = prompt_at
    ui_dialog = None
    raw_dialog = (state or {}).get("uiDialog") if isinstance(state, dict) else None
    if caps == "full" and isinstance(raw_dialog, dict):
        dialog_kind = srv.as_text(raw_dialog.get("kind") or "").strip().lower()
        dialog_id = srv.as_text(raw_dialog.get("id") or "").strip()
        if dialog_kind in ("select", "confirm", "input") and dialog_id:
            dialog_options = []
            raw_options = raw_dialog.get("options")
            if isinstance(raw_options, list):
                for option in raw_options[:50]:
                    text = srv.as_text(option)[:200]
                    if text:
                        dialog_options.append(text)
            ui_dialog = {
                "id": dialog_id[:80],
                "kind": dialog_kind,
                "title": srv.as_text(raw_dialog.get("title") or "").strip()[:200],
                "message": srv.as_text(raw_dialog.get("message") or "")[:2000],
                "options": dialog_options,
                "placeholder": srv.as_text(raw_dialog.get("placeholder") or "")[:200],
                "at": _int(raw_dialog.get("at")),
                "timeoutMs": _int(raw_dialog.get("timeoutMs")),
            }
    usage = {
        "input": srv.as_int(totals.get("input")),
        "output": srv.as_int(totals.get("output")),
    }
    cwd, project, title = _session_meta_fields(srv, sid, path)
    model = srv.as_text((state or {}).get("model") or "")
    thinking = srv.as_text((state or {}).get("thinking") or "")
    raw_context = (state or {}).get("context")
    if isinstance(raw_context, dict):
        context = {
            "tokens": _int(raw_context.get("tokens")),
            "window": _int(raw_context.get("window")),
            "percent": _number(raw_context.get("percent")),
        }
    else:
        context = {"tokens": 0, "window": 0, "percent": 0}
    queue_items = []
    if port:
        got = pf["queue"] if "queue" in pf else srv.bridge_queue(port)
        if got is not None:
            queue_items = [_normalize_queue_item(srv, item)
                           for item in got[0] if isinstance(item, dict)]
    if state is not None and (state or {}).get("queued") is not None:
        queued = _int((state or {}).get("queued"))
    else:
        queued = len(queue_items)
    pending = bool((state or {}).get("pending")) if state else False
    active_rows, branching = _branch_for_path(srv, path, rows)
    all_messages = _messages_for_path(srv, path, rows, sid)
    messages = all_messages[-limit:] if limit > 0 else all_messages
    workflows = pf["workflows"] if "workflows" in pf else srv.active_workflows(sid)
    if not isinstance(workflows, list):
        workflows = []
    subagents = pf["subagents"] if "subagents" in pf else srv.subagent_runs(path)
    if not isinstance(subagents, list):
        subagents = []
    cards = {
        "ask": _ask_items(srv, state, sid, caps),
        "approval": _approval_card(srv, port, caps),
        "queue": queue_items,
        "todos": _todo_tasks(srv, active_rows),
        "bg": _normalize_bg(srv, (state or {}).get("bg")),
        "workflows": workflows,
        "subagents": subagents,
    }
    raw_phase = srv.as_text((state or {}).get("phase") or "").strip().lower() if isinstance(state, dict) else ""
    if raw_phase not in ("idle", "running", "settling", "compacting", "retrying"):
        raw_phase = "running" if busy else "idle"
    raw_run_started = _int((state or {}).get("runStartedAt")) if isinstance(state, dict) else 0
    busy_since_ms = raw_run_started if busy and raw_run_started > 0 else None
    raw_trusted = (state or {}).get("trusted") if isinstance(state, dict) else None
    trusted = raw_trusted if isinstance(raw_trusted, bool) else None
    live_text = srv.as_text((state or {}).get("liveText") or "").strip() if isinstance(state, dict) else ""
    live_text_kind = srv.as_text((state or {}).get("liveTextKind") or "").strip().lower() if isinstance(state, dict) else ""
    # Only ordinary assistant text is streamed into the card viewport; thinking is
    # never displayed as content.
    if live_text_kind == "thinking":
        live_text = ""
    live_body = _live_body(srv, live_text) if busy else ""
    live_tool_text = ""
    if busy and isinstance(state, dict):
        live_tool_text = _live_body(srv, state.get("toolText") or "")
    live_placeholder = False
    if busy and not live_text:
        seed_ms = busy_since_ms or 0
        if not seed_ms:
            for row in reversed(active_rows or []):
                if not isinstance(row, dict):
                    continue
                mm = row.get("message") if isinstance(row.get("message"), dict) else {}
                if mm.get("role") == "user":
                    seed_ms = _timestamp(row.get("timestamp"))
                    break
        live_text = _live_placeholder(sid, int(seed_ms or 0), lang)
        live_placeholder = True
        live_text_kind = ""
    live_text = _clip_live_text(srv, live_text)
    if busy:
        activity_kind = _live_activity_kind(activity_kind, live_text, live_placeholder, live_text_kind)
        activity = _live_activity_text(activity, activity_kind, live_text, live_placeholder)
    raw_resources = (state or {}).get("resources") if isinstance(state, dict) else None
    resources = None
    if isinstance(raw_resources, dict):
        clean = {}
        for key in ("tools", "toolsAvailable", "commands", "skills", "prompts"):
            value = raw_resources.get(key)
            if isinstance(value, int) and not isinstance(value, bool) and value >= 0:
                clean[key] = value
        if clean:
            resources = clean
    session = {
        "id": sid, "cwd": cwd, "project": project, "title": title,
        "live": live, "port": int(port) if port else None, "busy": busy,
        "activity": activity, "activityKind": activity_kind,
        "runPhase": raw_phase,
        "model": model, "thinking": thinking,
        "context": context, "queued": queued, "pending": pending,
        "waitingForUser": waiting_for_user,
        "uiDialog": ui_dialog,
        "busySinceMs": busy_since_ms,
        "trusted": trusted, "resources": resources,
        "branching": branching,
        "caps": caps, "usage": usage,
    }
    if busy and live_text:
        session["liveText"] = live_text
        if live_placeholder:
            session["liveTextPlaceholder"] = True
    if busy and live_body:
        session["liveBody"] = live_body
    if busy and live_tool_text:
        session["liveToolText"] = live_tool_text
    runtime = {
        "busy": busy, "activity": activity, "activityKind": activity_kind,
        "usage": dict(usage),
        "epoch": str(getattr(srv, "VIEWER_EPOCH", "")),
    }
    return {"session": session, "messages": messages, "runtime": runtime, "cards": cards}


def _digest(payload: dict) -> str:
    raw = json.dumps(payload, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _seq_key(sid: str, limit: int, caps: str) -> tuple:
    # Digest includes the message window (limit) and device caps (ask/approval
    # cards), so sequence numbers must be scoped the same way; otherwise clients
    # with limit=50 vs 100 or full vs readonly make each other churn seq.
    return (str(sid), int(limit), str(caps))


def _sync_seq(key: tuple, digest: str) -> int:
    with _SEQ_LOCK:
        state = _SEQ_STATE.get(key)
        if state is None:
            state = {"seq": 1, "digest": digest}
            _SEQ_STATE[key] = state
        elif state["digest"] != digest:
            state["seq"] += 1
            state["digest"] = digest
        return int(state["seq"])


def _raise_seq(key: tuple, floor: int) -> None:
    if floor <= 0:
        return
    with _SEQ_LOCK:
        state = _SEQ_STATE.get(key)
        if state is None:
            _SEQ_STATE[key] = {"seq": max(1, floor), "digest": None}
        elif int(state["seq"]) < floor:
            state["seq"] = floor


_SNAPSHOT_CACHE: dict = {}
_SNAPSHOT_CACHE_MAX = 64
_SNAPSHOT_LOCK = threading.Lock()


def _file_stamp(path):
    if path is None:
        return None
    try:
        st = path.stat()
        return (st.st_mtime_ns, st.st_size)
    except OSError:
        return None


def _snapshot_fingerprint(srv, sid, path, info, port, state, queue_raw, workflows, subagents):
    """Cheap change key for the per-session snapshot cache.

    Covers the session JSONL, pending approval file, live bridge state/queue,
    workflow state and subagent status output. If none changed, SSE polling can
    reuse the previous payload/digest without rebuilding all messages/cards.
    """
    parts = {
        "file": _file_stamp(path),
        "pending": _file_stamp(Path(str(getattr(srv, "PENDING_FILE", "")))) if getattr(srv, "PENDING_FILE", None) else None,
        "live": bool(isinstance(info, dict)),
        "pid": info.get("pid") if isinstance(info, dict) else None,
        "cwd": info.get("cwd") if isinstance(info, dict) else None,
        "sessionFile": info.get("sessionFile") if isinstance(info, dict) else None,
        "port": port,
        "state": state,
        "queue": queue_raw,
        "workflows": workflows,
        "subagents": subagents,
    }
    raw = json.dumps(parts, sort_keys=True, ensure_ascii=False, separators=(",", ":"), default=str)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _snapshot_payload(srv, sid: str, limit: int, caps: str, lang: str = "zh"):
    started = time.monotonic()
    path = _resolve_path(srv, sid)
    info = srv.live_bridges().get(sid)
    port = srv.bridge_port_for(sid)
    state = srv.agent_state(port) if port else None
    queue_raw = srv.bridge_queue(port) if port else None
    workflows = srv.active_workflows(sid)
    if not isinstance(workflows, list):
        workflows = []
    subagents = srv.subagent_runs(path)
    if not isinstance(subagents, list):
        subagents = []
    fp = _snapshot_fingerprint(
        srv, sid, path, info, port, state, queue_raw, workflows, subagents
    )
    key = (str(srv.SESSIONS), sid, int(limit), str(caps))
    pending_path = getattr(srv, "PENDING_FILE", None)
    # Approval validity depends on wall-clock expiry and which live bridge owns
    # the parked command (see pending_approval()/pending_owned_by()). A stamp-only
    # fingerprint misses expiry/ownership changes, so bypass the snapshot cache
    # whenever a pending file exists and let _snapshot_content revalidate/delete it.
    has_pending = bool(pending_path) and _file_stamp(Path(str(pending_path))) is not None
    cached = None
    if not has_pending:
        with _SNAPSHOT_LOCK:
            cached = _SNAPSHOT_CACHE.get(key)
            if cached is not None:
                _SNAPSHOT_CACHE.pop(key)
                _SNAPSHOT_CACHE[key] = cached
    cache_state = "hit"
    if cached is not None and cached[0] == fp:
        content = cached[1]
        digest = cached[2]
    else:
        cache_state = "miss"
        content = _snapshot_content(srv, sid, limit, caps, prefetched={
            "path": path, "info": info, "port": port, "state": state,
            "queue": queue_raw, "workflows": workflows, "subagents": subagents,
        }, lang=lang)
        digest = _digest(content)
        if not has_pending:
            with _SNAPSHOT_LOCK:
                if len(_SNAPSHOT_CACHE) >= _SNAPSHOT_CACHE_MAX and key not in _SNAPSHOT_CACHE:
                    _SNAPSHOT_CACHE.pop(next(iter(_SNAPSHOT_CACHE)), None)
                _SNAPSHOT_CACHE[key] = (fp, content, digest)
    seq_key = _seq_key(sid, limit, caps)
    seq = _sync_seq(seq_key, digest)
    # Never mutate the cached template: concurrent requests share it and each
    # needs its own seq/cursor pair (also keeps SSE id == payload.cursor).
    out = dict(content)
    runtime = dict(content.get("runtime") or {})
    runtime["seq"] = seq
    out["runtime"] = runtime
    out["cursor"] = str(seq)
    elapsed_ms = (time.monotonic() - started) * 1000.0
    if elapsed_ms >= _PERF_SLOW_MS:
        _perf_log(srv, "snapshot", sid=sid[:8], ms="%.1f" % elapsed_ms,
                  cache=cache_state, limit=limit, msgs=len(out.get("messages") or []))
    return out, digest, seq


# ----------------------------------------------------------------- endpoints


def _under_root(path: str, roots: list) -> bool:
    real = _real(path)
    for root in roots:
        rr = _real(str(root)).rstrip("/")
        if rr and (real == rr or real.startswith(rr + "/")):
            return True
    return False


def _is_temp_path(path: str, roots: list) -> bool:
    if _under_root(path, roots):
        return False
    real = _real(path)
    prefixes = {"/tmp", "/private/tmp", "/var/folders", "/private/var/folders"}  # noqa: S108
    try:
        prefixes.add(_real(tempfile.gettempdir()))
    except Exception:
        pass
    for prefix in prefixes:
        pp = prefix.rstrip("/")
        if pp and (real == pp or real.startswith(pp + "/")):
            return True
    return False


def _running_cwds(live_rows) -> set:
    """Real cwds whose live sessions are actually executing (busy or running bg task)."""
    out = set()
    for row in live_rows or []:
        if not isinstance(row, dict) or not row.get("live"):
            continue
        if row.get("waiting"):
            continue
        if row.get("busy") or _int(row.get("bgRunning")) > 0:
            cwd = _real(str(row.get("cwd") or ""))
            if cwd:
                out.add(cwd)
    return out


def _project_rows(srv, live_rows=None) -> tuple:
    """Every visible main-project row (live first) plus the effective project roots."""
    roots = srv.project_roots()
    live = srv.live_bridges()
    running_cwds = _running_cwds(live_rows)
    by_cwd = {}
    for sid_raw, info in live.items():
        if not isinstance(info, dict) or not srv.live_bridge_is_main(info):
            continue
        sid = srv.as_text(sid_raw)
        cwd = _real(srv.as_text(info.get("cwd") or ""))
        if not sid or not cwd:
            continue
        if not srv.is_main_workdir(cwd, roots):
            continue
        by_cwd.setdefault(cwd, []).append(
            (srv.as_text(info.get("updatedAt") or ""), sid, info))

    out = []
    for directory, has_live in srv.project_entries():
        path = os.path.abspath(os.path.expanduser(str(directory)))
        key = _real(path)
        if not srv.is_main_workdir(path, roots):
            continue
        sessions = sorted(by_cwd.get(key, []), key=lambda item: item[0], reverse=True)
        live_sids = [sid for _updated, sid, _info in sessions]
        live_sid = live_sids[0] if live_sids else ""
        if not live_sid:
            candidate = srv.live_session_in(path)
            info = live.get(candidate) if candidate else None
            if isinstance(info, dict) and srv.live_bridge_is_main(info):
                live_sid = candidate
                live_sids = [candidate]
        running = any(cwd == key or cwd.startswith(key.rstrip("/") + "/")
                      for cwd in running_cwds)
        out.append({
            "path": path,
            "name": Path(path).name or path,
            "shortPath": srv.short_path(path),
            "live": bool(live_sids or has_live or running),
            "running": running,
            "sessionId": live_sid,
            "sessionIds": live_sids,
        })
    return out, roots


def _projects(srv, q=None) -> dict:
    q = q or {}
    try:
        limit = srv.qint(q, "limit", 40, 1, 200)
        offset = srv.qint(q, "offset", 0, 0, 1_000_000)
    except Exception:
        limit, offset = 40, 0
    search = (q.get("q") or [""])[0].strip().lower()
    try:
        live_rows = _portfolio_live_sessions(srv, "full")
    except Exception:
        live_rows = []
    rows, roots = _project_rows(srv, live_rows=live_rows)
    out = []
    for item in rows:
        if search:
            hay = ("%s\n%s\n%s" % (item["name"], item["path"], item["shortPath"])).lower()
            if search not in hay:
                continue
        out.append(item)
    total = len(out)
    page = out[offset:offset + limit]
    hidden = max(0, total - offset - len(page))
    return {
        "projects": page,
        "total": total,
        "hidden": hidden,
        "hasMore": hidden > 0,
        "nextOffset": (offset + len(page)) if hidden > 0 else None,
        "roots": roots,
        # Temporary scratch sessions are intentionally hidden from native/client lists:
        # only main working directories and main sessions are shown.
        "tempSessions": [],
    }


_WORKBENCH_RECENT_LOCK = threading.Lock()
_WORKBENCH_RECENT_CACHE = {"key": None, "at": 0.0, "rows": [], "refreshing": False}
_WORKBENCH_RECENT_TTL = 30.0
_WORKBENCH_RECENT_LIMIT = 12


PORTFOLIO_MAX_LINES = 20
PORTFOLIO_MAX_DIRS = 20
_PORTFOLIO_LIVE_LOCK = threading.Lock()
_PORTFOLIO_LIVE_CACHE = {"key": None, "at": 0.0, "rows": []}
_PORTFOLIO_LIVE_TTL = 10.0


def _portfolio_live_sessions(srv, caps: str) -> list:
    """Live session rows for derived ledger state, cached briefly per (SESSIONS, roots, caps).

    `/portfolio` shares the 2s Home poll with `/workbench`; without this cache each poll
    would probe every live bridge `/state` a second time. State freshness stays within
    10s and tests/fixtures clear it via `clear_api_caches`.
    """
    try:
        roots = tuple(str(r) for r in (srv.project_roots() or []))
    except Exception:
        roots = ()
    key = (str(getattr(srv, "SESSIONS", "")), roots, caps)
    now = time.monotonic()
    with _PORTFOLIO_LIVE_LOCK:
        if _PORTFOLIO_LIVE_CACHE["key"] == key \
                and now - float(_PORTFOLIO_LIVE_CACHE["at"] or 0) < _PORTFOLIO_LIVE_TTL:
            return [dict(row) for row in _PORTFOLIO_LIVE_CACHE["rows"]]
        payload = _sessions(srv, "", caps, include_dead=False, with_state=True)
        rows = [dict(s) for s in (payload.get("sessions") or []) if isinstance(s, dict)]
        _PORTFOLIO_LIVE_CACHE.update(key=key, at=now, rows=rows)
        return [dict(row) for row in rows]


def _portfolio_lines(srv) -> list:
    """Declared work-ledger lines from PORTFOLIO_FILE (missing/malformed → [])."""
    path = getattr(srv, "PORTFOLIO_FILE", None)
    if not path:
        return []
    lines, _doc, _err = work_ledger.load_ledger(path)
    return lines


def _portfolio_declarations(srv) -> dict:
    """Goal declarations per ledger line (CONTROL_PLANE_STEP2_SPEC §4), keyed by line id."""
    path = getattr(srv, "PORTFOLIO_FILE", None)
    if not path:
        return {}
    declared, _err = control_cards.ledger_declarations(path)
    return declared


def _portfolio_dir_key(srv, entry: str, roots: list) -> str:
    """Resolve a declared dir (relative to a project root, or absolute) to a real path."""
    raw = os.path.expanduser(entry.strip())
    if not raw:
        return ""
    if os.path.isabs(raw):
        return _real(os.path.abspath(raw))
    for root in roots:
        candidate = os.path.join(os.path.expanduser(str(root)), raw)
        if os.path.isdir(candidate):
            return _real(os.path.abspath(candidate))
    if not roots:
        return ""
    return _real(os.path.abspath(os.path.join(os.path.expanduser(str(roots[0])), raw)))


def _portfolio(srv, caps: str = "full") -> dict:
    """Work ledger: declared lines + visible projects + derived live/busy/waiting state."""
    try:
        all_sessions = _portfolio_live_sessions(srv, caps)
    except Exception:
        all_sessions = []
    rows, roots = _project_rows(srv, live_rows=all_sessions)
    by_path = {_real(row["path"]): row for row in rows}
    used = set()
    now_ms = int(time.time() * 1000)
    stale_days = work_ledger.DEFAULT_STALE_DAYS
    lines = []
    attention_total = 0
    declared = _portfolio_declarations(srv)
    goal_views, goals_state_error = control_cards.views(srv, declared, now_ms=now_ms)
    for line in _portfolio_lines(srv):
        projects = []
        for entry in line.get("dirs") or []:
            key = _portfolio_dir_key(srv, entry, roots)
            row = by_path.get(key) if key else None
            if row is None or key in used:
                continue
            used.add(key)
            projects.append(row)
        derived = work_ledger.derive_line(
            line, projects, all_sessions, now_ms=now_ms, stale_days=stale_days
        )
        decl = declared.get(line["id"]) or {}
        views_for_line = goal_views.get(line["id"], [])
        for reason in control_cards.goal_reasons(views_for_line):
            if reason not in derived["attentionReasons"]:
                derived["attentionReasons"].append(reason)
        if derived["attentionReasons"]:
            attention_total += 1
        lines.append({
            "id": line["id"],
            "name": line["name"],
            "summary": line["summary"],
            "stage": line["stage"],
            "next": line["next"],
            "blocker": line["blocker"],
            "reviewedAt": line["reviewedAt"],
            "metrics": line["metrics"],
            "dirs": line["dirs"],
            "goals": views_for_line,
            "goalsError": decl.get("goalsError"),
            "autoloopRules": decl.get("autoloopRules") or [],
            "derived": derived,
            "projects": projects,
        })
    try:
        unread_brief = supervisor.is_unread(srv)
    except Exception:
        unread_brief = False
    return {
        "lines": lines,
        "goalsStateError": goals_state_error,
        "meta": {
            "generatedAt": now_ms,
            "staleAfterDays": stale_days,
            "counts": {
                "total": len(lines),
                "attention": attention_total,
                "unreadBrief": bool(unread_brief),
            },
        },
    }


def _build_workbench_recent_rows(srv, roots) -> list:
    candidates = []
    for path in srv.session_index().values():
        if not srv.session_is_main(path):
            continue
        meta = srv.session_meta(path)
        sid = srv.as_text(meta.get("id") or "")
        if not sid:
            continue
        cwd = srv.as_text(meta.get("cwd") or "")
        if not srv.is_main_workdir(cwd, list(roots)):
            continue
        try:
            mtime = path.stat().st_mtime
        except Exception:
            continue
        candidates.append((mtime, path, sid, meta, cwd))
    candidates.sort(key=lambda item: item[0], reverse=True)
    rows = []
    for _mtime, path, sid, meta, cwd in candidates[:_WORKBENCH_RECENT_LIMIT]:
        _remember_session_path(srv, sid, path)
        title, message_count = _session_summary(srv, path, sid, meta)
        rows.append({
            "id": sid,
            "project": cwd,
            "cwd": cwd,
            "title": title,
            "live": False,
            "port": None,
            "busy": False,
            "waiting": "",
            "bgRunning": 0,
            "updatedAt": _session_updated_iso(srv, path),
            "messageCount": message_count,
            "projectName": (Path(cwd).name if cwd else "") or cwd,
        })
    return rows


def _refresh_workbench_recent_async(srv, cache_key, roots) -> None:
    rows = None
    try:
        rows = _build_workbench_recent_rows(srv, roots)
    except Exception:
        rows = None
    with _WORKBENCH_RECENT_LOCK:
        _WORKBENCH_RECENT_CACHE["refreshing"] = False
        if rows is not None and _WORKBENCH_RECENT_CACHE["key"] == cache_key:
            _WORKBENCH_RECENT_CACHE["rows"] = rows
            _WORKBENCH_RECENT_CACHE["at"] = time.monotonic()


def _workbench_recent_rows(srv) -> list:
    """Recent main-session rows for the workbench (stale-while-revalidate).

    Home polls every 2s and dead/recent history changes slowly, while the candidate
    index walk + per-file summary reads can take seconds on a machine with thousands
    of transcripts. Serve the cached rows immediately; when stale (30s) refresh in a
    single-flight background thread instead of blocking the workbench request. The
    first fill for a cache key is synchronous (fast after index pruning), and
    `main()` prewarms the cache at startup.
    """
    roots = tuple(str(root) for root in srv.project_roots())
    cache_key = (str(getattr(srv, "SESSIONS", "")), roots)
    now = time.monotonic()
    with _WORKBENCH_RECENT_LOCK:
        if _WORKBENCH_RECENT_CACHE["key"] == cache_key:
            rows = [dict(row) for row in _WORKBENCH_RECENT_CACHE["rows"]]
            age = now - float(_WORKBENCH_RECENT_CACHE["at"] or 0.0)
            if age >= _WORKBENCH_RECENT_TTL and not _WORKBENCH_RECENT_CACHE.get("refreshing"):
                _WORKBENCH_RECENT_CACHE["refreshing"] = True
                threading.Thread(target=_refresh_workbench_recent_async,
                                 args=(srv, cache_key, roots),
                                 name="workbench-recent-refresh", daemon=True).start()
            return rows
    rows = _build_workbench_recent_rows(srv, roots)
    with _WORKBENCH_RECENT_LOCK:
        if _WORKBENCH_RECENT_CACHE["key"] == cache_key:
            # Another request filled while we built; keep the fresher result.
            rows = [dict(row) for row in _WORKBENCH_RECENT_CACHE["rows"]]
        else:
            _WORKBENCH_RECENT_CACHE["key"] = cache_key
            _WORKBENCH_RECENT_CACHE["at"] = time.monotonic()
            _WORKBENCH_RECENT_CACHE["rows"] = rows
    return [dict(row) for row in rows]


def _workbench_resolve_focus(srv, focus_id: str, roots: list, live_rows: list):
    """Resolve an explicit pinned focus id even when it is older than the cached 12
    recent rows. Returns a row dict or None if missing/outside roots/not a main session."""
    if any(s.get("id") == focus_id for s in live_rows):
        return next(s for s in live_rows if s.get("id") == focus_id)
    if focus_id in srv.live_bridges():
        return None
    path = _resolve_path(srv, focus_id)
    if path is None or not srv.session_is_main(path):
        return None
    meta = srv.session_meta(path)
    sid = srv.as_text(meta.get("id") or "")
    cwd = srv.as_text(meta.get("cwd") or "")
    if sid != focus_id or not srv.is_main_workdir(cwd, roots):
        return None
    _remember_session_path(srv, sid, path)
    title, message_count = _session_summary(srv, path, sid, meta)
    return {
        "id": sid,
        "project": cwd,
        "cwd": cwd,
        "title": title,
        "live": False,
        "port": None,
        "busy": False,
        "waiting": "",
        "bgRunning": 0,
        "updatedAt": _session_updated_iso(srv, path),
        "messageCount": message_count,
        "projectName": (Path(cwd).name if cwd else "") or cwd,
    }

def prewarm_workbench_caches(srv) -> None:
    """Warm the expensive workbench caches off the request path (server startup)."""
    try:
        _workbench_recent_rows(srv)
    except Exception:
        pass
    try:
        _sessions(srv, "", "full", include_dead=False, with_state=True)
    except Exception:
        pass


def _workbench(srv, caps: str = "full", focus: str = "") -> dict:
    """Home workbench summary: attention (approval/ask/ui), current focus, recent.

    Live sessions are read on every call (so waiting/busy state is fresh), while dead
    history comes from a short-lived recent cache. A pinned `focus` session id always
    wins (including a waiting/attention session) and is resolved against live+recent
    rows, or from its session file when older than the cache window (still constrained
    to configured roots). Auto focus prefers a busy live non-attention session, then
    the most recently active one; when every live session needs attention focus is
    None; only when there are no live sessions does it fall back to recent history.
    """
    def decorate(raw):
        item = dict(raw)
        cwd = srv.as_text(item.get("cwd") or item.get("project") or "")
        item["projectName"] = (Path(cwd).name if cwd else "") or cwd
        return item

    roots = srv.project_roots()
    live_payload = _sessions(srv, "", caps, include_dead=False, with_state=True)
    live_rows = []
    for raw in (live_payload.get("sessions") or []):
        if isinstance(raw, dict):
            item = decorate(raw)
            item["_stateOk"] = bool(raw.get("_stateOk", True))
            live_rows.append(item)
    live_ids = {s.get("id") for s in live_rows}
    dead_rows = [decorate(raw) for raw in _workbench_recent_rows(srv)
                 if isinstance(raw, dict) and raw.get("id") not in live_ids]
    sessions = live_rows + dead_rows

    priority = {"approval": 0, "ask": 1, "ui": 2}

    def stamp(item):
        raw = srv.as_text(item.get("updatedAt") or "")
        if not raw:
            return 0.0
        try:
            return datetime.datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp()
        except Exception:
            return 0.0

    attention = [
        s for s in sessions
        if s.get("live") and s.get("waiting") in priority
    ]
    attention.sort(key=stamp, reverse=True)
    attention.sort(key=lambda s: priority.get(s.get("waiting"), 99))
    attention_ids = {s.get("id") for s in attention}

    focus_value = None
    if focus:
        focus_value = next((s for s in sessions if s.get("id") == focus), None)
        if focus_value is None:
            focus_value = _workbench_resolve_focus(srv, focus, roots, live_rows)
    if focus_value is None:
        if live_rows:
            focus_pool = [
                s for s in live_rows
                if s.get("id") not in attention_ids and s.get("_stateOk", True)
            ]
            focus_value = max(
                focus_pool,
                key=lambda s: (1 if (s.get("busy") or _int(s.get("bgRunning"))) else 0,
                               stamp(s)),
            ) if focus_pool else None
        else:
            focus_pool = [s for s in dead_rows if s.get("id") not in attention_ids]
            focus_value = max(focus_pool, key=stamp) if focus_pool else None

    taken = set(attention_ids)
    if focus_value is not None:
        taken.add(focus_value.get("id"))
    recent = sorted(
        [s for s in sessions if s.get("id") not in taken],
        key=stamp,
        reverse=True,
    )[:5]

    def public(row):
        item = dict(row)
        item.pop("_stateOk", None)
        return item

    return {
        "attention": [public(s) for s in attention[:20]],
        "focus": public(focus_value) if focus_value is not None else None,
        "recent": [public(s) for s in recent],
    }

def _project_session_files(srv, cwd: str) -> list:
    """Session files directly under the project's pi session directory.

    pi stores sessions in `SESSIONS/--<cwd with / -> ->--/*.jsonl`. Listing that one
    directory avoids walking every session on the machine for a project page.
    """
    slug = cwd.strip("/").replace("/", "-")
    directory = srv.SESSIONS / ("--" + slug + "--")
    try:
        files = [p for p in directory.iterdir() if p.is_file() and p.suffix == ".jsonl"]
    except OSError:
        return None
    def stamp(p):
        try:
            return p.stat().st_mtime
        except OSError:
            return 0
    files.sort(key=stamp, reverse=True)
    return files


def _file_mtime_iso(path) -> str:
    """Last file-write timestamp in the same UTC ISO format as dead rows."""
    if path is None:
        return ""
    try:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(path.stat().st_mtime))
    except OSError:
        return ""


def _bg_running_count(state) -> int:
    """Number of background tasks the bridge reports as running for this session."""
    if not isinstance(state, dict):
        return 0
    raw = state.get("bg")
    if not isinstance(raw, list):
        return 0
    return sum(1 for task in raw
               if isinstance(task, dict)
               and str(task.get("status") or "").strip().lower() == "running")


def _waiting_kind(srv, port, state, caps, pending) -> str:
    """What the session is blocked on: "approval" | "ask" | "ui" | "".

    Only live sessions can wait. Read-only devices cannot see or answer approval/ask
    cards (snapshot hides them for caps != full), so those kinds are only reported to
    full-caps clients; the uiPrompt banner is visible to everyone.
    """
    if not port or not isinstance(state, dict):
        return ""
    if caps == "full":
        try:
            if isinstance(pending, dict) and srv.pending_owned_by(port, pending):
                return "approval"
        except Exception:
            pass
        raw_ask = state.get("ask")
        if isinstance(raw_ask, list):
            for item in raw_ask:
                if not isinstance(item, dict) or not item.get("toolCallId"):
                    continue
                questions = item.get("questions")
                if isinstance(questions, list) and any(isinstance(q, dict) for q in questions):
                    return "ask"
    if isinstance(state.get("uiDialog"), dict):
        # Answerable dialog intercepted by the bridge: the session is blocked on the
        # user just like a desktop TUI prompt, so home attention surfaces it too.
        return "ui"
    prompt = state.get("uiPrompt")
    if isinstance(prompt, dict) and prompt.get("active") is not False:
        return "ui"
    return ""


def _sessions(srv, project: str, caps: str = "full", include_dead: bool = True,
              with_state: bool = False) -> dict:
    live = srv.live_bridges()
    roots = srv.project_roots()
    try:
        pending = srv.pending_approval()
    except Exception:
        pending = None
    want = _real(project) if project else ""
    if want and (srv.is_temp_dir(want, roots) or srv.is_worktree_dir(want)):
        return {"sessions": []}
    out = []
    seen = set()
    live_items = []
    for sid_raw, info in live.items():
        if isinstance(info, dict) and srv.live_bridge_is_main(info):
            live_items.append((sid_raw, info))
    live_items.sort(key=lambda kv: srv.as_text(kv[1].get("updatedAt") or ""), reverse=True)
    for sid_raw, info in live_items:
        sid = srv.as_text(sid_raw)
        path = None
        bridge_file = info.get("sessionFile") if isinstance(info, dict) else None
        if bridge_file:
            candidate = Path(str(bridge_file))
            if candidate.is_file():
                path = candidate
                _remember_session_path(srv, sid, path)
        if path is None:
            path = _resolve_path(srv, sid)
        meta = srv.session_meta(path) if path is not None else {}
        cwd = srv.as_text(info.get("cwd") or meta.get("cwd") or "")
        if not srv.is_main_workdir(cwd, roots):
            continue
        if want and _real(cwd) != want:
            continue
        if path is not None and not srv.session_is_main(path):
            continue
        if path is not None:
            title, message_count = _session_summary(srv, path, sid, meta)
        else:
            title = srv.as_text(meta.get("first") or "")
            message_count = 0
        port = _int(info.get("port")) or None
        # Short timeout: the list is polled every 2s by the apps, and one dead bridge
        # must not stall the other sessions' rows for a full second each.
        state = srv.agent_state(port, timeout=0.25) if port else None
        if port and isinstance(state, dict):
            # Home/list polls also backfill the uiAnswer capability on idle old bridges
            # so a session upgraded while the app is open cannot get stuck later.
            _maybe_upgrade_ui_answer(srv, sid, info, state)
        waiting = _waiting_kind(srv, port, state, caps, pending)
        # `updatedAt` is the session's last completed turn, falling back to file
        # mtime (never the 60s bridge heartbeat, which would make focus/recent
        # ordering and "x ago" jump between idle sessions).
        activity = _session_updated_iso(srv, path, srv.as_text(info.get("updatedAt") or ""))
        row = {
            "id": sid,
            "project": cwd,
            "cwd": cwd,
            "title": title,
            "live": True,
            "port": port,
            "busy": bool(state) and state.get("idle") is False,
            "waiting": waiting,
            "bgRunning": _bg_running_count(state),
            "updatedAt": activity,
            "messageCount": message_count,
        }
        if with_state:
            row["_stateOk"] = state is not None or not port
        out.append(row)
        seen.add(sid)
    out.sort(key=lambda item: item.get("updatedAt") or "", reverse=True)
    if not include_dead:
        return {"sessions": out[:50]}
    dead = []
    candidates = None
    if want:
        candidates = _project_session_files(srv, want)
    if not candidates:
        # Missing/empty slug directory can also mean an old/renamed path or a copied
        # session file stored elsewhere; fall back to the global index rather than
        # silently hiding every session of the project.
        candidates = list(srv.session_index().values())
    for path in candidates:
        if not srv.session_is_main(path):
            continue
        meta = srv.session_meta(path)
        sid = srv.as_text(meta.get("id") or "")
        if not sid or sid in live or sid in seen:
            continue
        cwd = srv.as_text(meta.get("cwd") or "")
        if not srv.is_main_workdir(cwd, roots):
            continue
        if want and _real(cwd) != want:
            continue
        try:
            mtime = path.stat().st_mtime
        except Exception:
            continue
        _remember_session_path(srv, sid, path)
        dead.append((mtime, path, sid, meta, cwd))
    dead.sort(key=lambda item: item[0], reverse=True)
    for _mtime, path, sid, meta, cwd in dead:
        if len(out) >= 50:
            break
        title, message_count = _session_summary(srv, path, sid, meta)
        out.append({
            "id": sid,
            "project": cwd,
            "cwd": cwd,
            "title": title,
            "live": False,
            "port": None,
            "busy": False,
            "waiting": "",
            "bgRunning": 0,
            "updatedAt": _session_updated_iso(srv, path),
            "messageCount": message_count,
        })
    return {"sessions": out[:50]}


def _messages_page(srv, sid: str, limit: int, before: str,
                   anchor: str = "", after: str = "") -> dict:
    path = _resolve_path(srv, sid)
    if path is not None:
        rows, _totals = srv.load_rows(path)
    else:
        rows = []
    messages = _messages_for_path(srv, path, rows, sid)
    total = len(messages)

    def page_payload(start: int, end: int) -> dict:
        start = max(0, min(start, total))
        end = max(start, min(end, total))
        page = messages[start:end]
        return {
            "messages": page,
            "nextBefore": page[0]["id"] if page and start > 0 else None,
            "nextAfter": page[-1]["id"] if page and end < total else None,
            "total": total,
        }

    if anchor:
        found = next((i for i, m in enumerate(messages) if m["id"] == anchor), None)
        if found is None:
            return {"messages": [], "nextBefore": None, "nextAfter": None, "total": total}
        # Put the target near the top third and include following context without
        # loading the whole intervening history.
        lead = min(limit // 4, 40)
        start = max(0, found - lead)
        end = min(total, start + limit)
        if end - start < limit:
            start = max(0, end - limit)
        return page_payload(start, end)

    if after:
        found = next((i for i, m in enumerate(messages) if m["id"] == after), None)
        if found is None:
            return {"messages": [], "nextBefore": None, "nextAfter": None, "total": total}
        start = found + 1
        return page_payload(start, start + limit)

    end = total
    if before:
        for index, message in enumerate(messages):
            if message["id"] == before:
                end = index
                break
    start = max(0, end - limit)
    return page_payload(start, end)


def _inputs_payload(srv, sid: str) -> dict:
    path = _resolve_path(srv, sid)
    if path is not None:
        rows, _totals = srv.load_rows(path)
    else:
        rows = []
    items = _inputs_for_path(srv, path, rows, sid)
    return {"inputs": items, "total": len(items)}


def _history_items(srv, sid: str) -> list:
    items = []
    for value in srv.history_list(sid):
        text = srv.as_text(value)
        if text and text not in items:
            items.append(text)
    path = _resolve_path(srv, sid)
    if path is not None:
        for value in srv.past_user_messages(path):
            text = srv.as_text(value)
            if text and text not in items:
                items.append(text)
    return items


def _suggest_response(srv, sid: str, query: str, offset=None, limit=None) -> dict:
    port = srv.bridge_port_for(sid)
    if not port:
        return {"items": []}
    raw = srv.bridge_suggest_page(port, query, offset, limit)
    if raw is None:
        return {"items": []}
    items = []
    for item in raw.get("items") or []:
        if not isinstance(item, dict):
            continue
        insert = srv.as_text(item.get("insert") or "").strip()
        text = item.get("text")
        if not isinstance(text, str) or not text:
            # Slash argument suggestions carry the full command in `insert`
            # (e.g. `/model openai/gpt`); prefer it over the short display label so
            # tapping a model row inserts the real command, not a bare model id.
            if insert.startswith("/"):
                text = insert
            else:
                text = item.get("label")
                if not isinstance(text, str) or not text:
                    text = insert
        desc = srv.as_text(item.get("desc") or item.get("description") or "")
        current_raw = item.get("current")
        if isinstance(current_raw, bool):
            current = current_raw
        else:
            current = desc.startswith("当前 \u00b7 ") or desc.lower().startswith("current \u00b7 ")
        entry = {"text": srv.as_text(text), "desc": desc, "current": bool(current)}
        group = srv.as_text(item.get("group") or "").strip()
        if group:
            entry["group"] = group
        items.append(entry)
    out = {"items": items}
    has_more = raw.get("hasMore")
    if isinstance(has_more, bool):
        out["hasMore"] = has_more
    for key in ("total", "offset", "limit"):
        value = raw.get(key)
        if isinstance(value, int) and not isinstance(value, bool) and value >= 0:
            out[key] = value
    return out


def _peer_closed(handler) -> bool:
    conn = getattr(handler, "connection", None)
    if conn is None:
        return True
    try:
        readable, _w, _x = select.select([conn], [], [], 0)
        if not readable:
            return False
        return conn.recv(1, socket.MSG_PEEK) == b""
    except (OSError, ValueError):
        return True


def _stream_events(handler, srv, sid: str, limit: int, caps: str) -> None:
    last_event = (handler.headers.get("Last-Event-ID") or "").strip()
    if last_event.isdigit():
        _raise_seq(_seq_key(sid, limit, caps), int(last_event))
    lang = _lang(handler, srv)
    payload, digest, seq = _snapshot_payload(srv, sid, limit, caps, lang)
    handler.send_response(200)
    handler.send_header("Content-Type", "text/event-stream; charset=utf-8")
    handler.send_header("Cache-Control", "no-cache")
    handler.send_header("X-Accel-Buffering", "no")
    handler.send_header("X-Content-Type-Options", "nosniff")
    handler.send_header("Connection", "close")
    handler.end_headers()
    handler.close_connection = True
    last_digest = digest
    try:
        def emit(name: str, body: dict, ident: int) -> None:
            line = "event: %s\nid: %d\ndata: %s\n\n" % (
                name, ident, json.dumps(body, ensure_ascii=False, separators=(",", ":")))
            handler.wfile.write(line.encode("utf-8"))
            handler.wfile.flush()

        emit("snapshot", payload, seq)
        next_ping = time.monotonic() + _SSE_HEARTBEAT
        while True:
            if _peer_closed(handler):
                break
            time.sleep(_SSE_POLL)
            if _peer_closed(handler):
                break
            srv.begin_request()
            fresh, fresh_digest, fresh_seq = _snapshot_payload(srv, sid, limit, caps, lang)
            if fresh_digest != last_digest:
                last_digest = fresh_digest
                emit("update", fresh, fresh_seq)
            now = time.monotonic()
            if now >= next_ping:
                handler.wfile.write(b": ping\n\n")
                handler.wfile.flush()
                next_ping = now + _SSE_HEARTBEAT
    except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, OSError, ValueError):
        pass


def _legacy_bridge_supports_reload(srv, port: int) -> bool:
    """Old bridges have no feature list; only allow /reload when its own /suggest
    command table actually knows the /reload slash command."""
    if not port:
        return False
    try:
        items = srv.bridge_suggest(port, "/reload") or []
    except Exception:
        return False
    for item in items:
        if not isinstance(item, dict):
            continue
        raw = srv.as_text(item.get("text") or item.get("label") or item.get("insert") or "").strip()
        first = raw.split(" ", 1)[0].lower() if raw else ""
        if first == "/reload":
            return True
    return False


_UI_ANSWER_UPGRADE_LOCK = threading.Lock()
_UI_ANSWER_UPGRADE: dict = {}
_UI_ANSWER_UPGRADE_COOLDOWN = 30.0
_UI_ANSWER_UPGRADE_MAX_TRIES = 3
_BACKFILL_BRIDGE_FEATURES = ("uiAnswer", "uiAnswerLive", "forkAt", "multiImage")


def _maybe_upgrade_ui_answer(srv, sid: str, info, state) -> bool:
    """Background-upgrade an idle bridge that predates newer optional features.

    Opening a session should not require the operator to hit “reload idle sessions”:
    the first snapshot of an idle live session whose protocol-2 bridge lacks
    `uiAnswer`/`uiAnswerLive`/`multiImage` posts `/reload` once (30s cooldown, at most 3 tries per
    session) so the next poll picks up the new registry entry. Busy sessions are
    skipped — a blocked ctx.ui dialog cannot process `/reload` — as are bridges without
    the reload feature. Once the new bridge reports all backfilled features the record
    is cleared.
    """
    if not isinstance(info, dict) or not isinstance(state, dict):
        return False
    raw_features = state.get("features")
    features = ([str(f) for f in raw_features if isinstance(f, str)]
                if isinstance(raw_features, list) else [])
    if all(feature in features for feature in _BACKFILL_BRIDGE_FEATURES):
        with _UI_ANSWER_UPGRADE_LOCK:
            _UI_ANSWER_UPGRADE.pop(sid, None)
        return False
    if _int(state.get("protocol")) < EXPECTED_BRIDGE_PROTOCOL or "reload" not in features:
        return False
    if state.get("idle") is not True:
        return False
    port = _int(info.get("port")) or _int(state.get("port"))
    if not port:
        return False
    now = time.monotonic()
    with _UI_ANSWER_UPGRADE_LOCK:
        record = _UI_ANSWER_UPGRADE.get(sid) or {"at": 0.0, "tries": 0}
        if record["tries"] >= _UI_ANSWER_UPGRADE_MAX_TRIES:
            return False
        if now - record["at"] < _UI_ANSWER_UPGRADE_COOLDOWN:
            return False
        _UI_ANSWER_UPGRADE[sid] = {"at": now, "tries": record["tries"] + 1}
    data = urlencode([("text", "/reload")]).encode("utf-8")
    status, _raw, _headers = _bridge_request(
        srv, port, "POST", "/act/say", data=data, timeout=1.0)
    return status < 400


def _bridge_protocol_status(srv, sid: str, info: dict) -> dict:
    port = _int(info.get("port"))
    state = srv.agent_state(port) if port else None
    if not isinstance(state, dict):
        return {
            "port": port or None, "busy": False, "protocol": None,
            "features": [], "legacy": True, "canReload": False,
        }
    protocol = _int(state.get("protocol"))
    raw_features = state.get("features")
    features = [str(f) for f in raw_features if isinstance(f, str)] if isinstance(raw_features, list) else []
    legacy = protocol < EXPECTED_BRIDGE_PROTOCOL or any(
        feature not in features for feature in _BRIDGE_REQUIRED_FEATURES
    )
    busy = state.get("idle") is False
    if protocol >= EXPECTED_BRIDGE_PROTOCOL:
        reload_supported = "reload" in features
    elif not busy:
        # Never assume an unknown old bridge understands /reload; probe its command table.
        reload_supported = _legacy_bridge_supports_reload(srv, port)
    else:
        reload_supported = False
    return {
        "port": port or None,
        "busy": busy,
        "protocol": protocol if protocol > 0 else None,
        "features": features,
        "legacy": legacy,
        "canReload": (not busy) and reload_supported,
    }


def _version_entries(srv) -> list:
    """(public item, info, protocol status) for live main sessions; state is fetched
    once per session and reused by the bulk reload route."""
    roots = srv.project_roots()
    live = srv.live_bridges()
    entries = []
    for sid_raw, info in live.items():
        if not isinstance(info, dict) or not srv.live_bridge_is_main(info):
            continue
        sid = srv.as_text(sid_raw)
        path = _resolve_path(srv, sid)
        meta = srv.session_meta(path) if path is not None else {}
        cwd = srv.as_text(info.get("cwd") or meta.get("cwd") or "")
        if not srv.is_main_workdir(cwd, roots):
            continue
        if path is not None and not srv.session_is_main(path):
            continue
        status = _bridge_protocol_status(srv, sid, info)
        if not status.get("port"):
            continue
        title = srv.session_title(path, meta) if path is not None else srv.as_text(meta.get("first") or "")
        item = {
            "id": sid,
            "title": title,
            "cwd": cwd,
            "live": True,
            "busy": bool(status["busy"]),
            "protocol": status["protocol"],
            "features": status["features"],
            "legacy": bool(status["legacy"]),
            "canReload": bool(status["canReload"]),
        }
        entries.append((item, info, status))
    order = {sid: str((live.get(sid) or {}).get("updatedAt") or "") for sid in live}
    entries.sort(key=lambda entry: order.get(entry[0]["id"], ""), reverse=True)
    return entries


def _version_sessions(srv) -> list:
    return [entry[0] for entry in _version_entries(srv)]


def _version_overview(srv) -> dict:
    try:
        rev = srv.git_head()
    except Exception:
        rev = ""
    return {
        "apiVersion": VERSION,
        "viewerRev": srv.as_text(rev),
        "bridgeProtocol": EXPECTED_BRIDGE_PROTOCOL,
        "minAppVersion": MIN_APP_VERSION,
        "sessions": _version_sessions(srv),
    }


# ------------------------------------------------------------ file browser

_FILE_TEXT_MAX = 512 * 1024
_FILE_LIST_MAX = 1000
_FILE_SKIP = {".git"}
_FILE_IMAGE_MIMES = {
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".gif": "image/gif", ".webp": "image/webp",
}
_FILE_LANGUAGE = {
    ".py": "python", ".ts": "typescript", ".tsx": "typescript", ".js": "javascript",
    ".jsx": "javascript", ".mjs": "javascript", ".cjs": "javascript", ".json": "json",
    ".swift": "swift", ".md": "markdown", ".sh": "bash", ".bash": "bash", ".zsh": "bash",
    ".yml": "yaml", ".yaml": "yaml", ".toml": "toml", ".sql": "sql", ".css": "css",
    ".html": "html", ".htm": "html", ".xml": "html", ".rs": "rust", ".go": "go",
    ".c": "c", ".h": "c", ".cpp": "cpp", ".hpp": "cpp", ".java": "java",
    ".kt": "kotlin", ".rb": "ruby", ".php": "php", ".txt": "text",
}


def _file_root(srv, project: str):
    """Validated real path of a project root, or None."""
    raw = srv.as_text(project or "").strip()
    if not raw or "\x00" in raw:
        return None
    try:
        root = Path(_real(raw))
    except Exception:
        return None
    if not root.is_dir():
        return None
    roots = srv.project_roots()
    if not srv.is_main_workdir(str(root), roots):
        return None
    # Only directories under the configured project roots are browsable (never an
    # arbitrary absolute path from the query string).
    if not _under_root(str(root), roots):
        return None
    return root


def _file_target(root: Path, rel: str):
    """(real target path, relative path) inside root, or (None, error code).

    Containment is checked after realpath, so `../` and symlinks that escape the
    project root are refused.
    """
    raw = str(rel or "")
    if "\x00" in raw:
        return None, "invalid_path"
    rel = raw.lstrip("/")
    try:
        target = Path(_real(str(root / rel))) if rel else Path(_real(str(root)))
    except Exception:
        return None, "invalid_path"
    rs, ts = str(root).rstrip("/"), str(target).rstrip("/")
    if ts != rs and not ts.startswith(rs + "/"):
        return None, "outside_project"
    return target, ("" if ts == rs else ts[len(rs) + 1:])


def _files_listing(srv, q):
    """(payload, status, error) for GET /files?project=&path="""
    root = _file_root(srv, (q.get("project") or [""])[0])
    if root is None:
        return None, 404, "project_not_found"
    target, rel = _file_target(root, (q.get("path") or [""])[0])
    if target is None:
        return None, 400, rel
    if not target.exists():
        return None, 404, "not_found"
    if not target.is_dir():
        return None, 400, "not_a_directory"
    entries = []
    try:
        with os.scandir(target) as it:
            for entry in it:
                if entry.name in _FILE_SKIP:
                    continue
                try:
                    # Follow symlinks so a linked directory is browsable (the realpath
                    # containment check in _file_target still refuses escapes on open).
                    is_dir = entry.is_dir(follow_symlinks=True)
                    st = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                entries.append({
                    "name": entry.name,
                    "path": ((rel + "/") if rel else "") + entry.name,
                    "kind": "dir" if is_dir else "file",
                    "size": 0 if is_dir else int(st.st_size),
                    "mtime": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(st.st_mtime)),
                })
    except OSError:
        return None, 500, "read_failed"
    entries.sort(key=lambda e: (0 if e["kind"] == "dir" else 1, e["name"].lower()))
    truncated = len(entries) > _FILE_LIST_MAX
    if truncated:
        entries = entries[:_FILE_LIST_MAX]
    parent = "" if not rel else "/".join(rel.split("/")[:-1])
    return {"root": str(root), "path": rel, "parent": parent,
            "entries": entries, "truncated": truncated}, 200, None


def _file_reply(handler, srv, q) -> None:
    """GET /file?project=&path=[&raw=1] — text (truncated), image raw, or metadata."""
    root = _file_root(srv, (q.get("project") or [""])[0])
    if root is None:
        _error(handler, 404, "project_not_found")
        return
    target, rel = _file_target(root, (q.get("path") or [""])[0])
    if target is None:
        _error(handler, 400, rel)
        return
    if not target.exists():
        _error(handler, 404, "not_found")
        return
    if target.is_dir():
        _error(handler, 400, "is_a_directory")
        return
    try:
        size = int(target.stat().st_size)
    except OSError:
        _error(handler, 404, "not_found")
        return
    ext = target.suffix.lower()
    image_mime = _FILE_IMAGE_MIMES.get(ext, "")
    raw = (q.get("raw") or [""])[0].strip().lower() in ("1", "true", "yes")
    if raw and image_mime:
        if size > _FILE_TEXT_MAX:
            _error(handler, 413, "too_large")
            return
        try:
            data = target.read_bytes()
        except OSError:
            _error(handler, 500, "read_failed")
            return
        _send_bytes(handler, 200, data, image_mime, cache="private, max-age=60")
        return
    if image_mime:
        _send_json(handler, 200, {"kind": "image", "path": rel, "size": size, "mime": image_mime})
        return
    try:
        with target.open("rb") as fh:
            chunk = fh.read(_FILE_TEXT_MAX + 1)
    except OSError:
        _error(handler, 500, "read_failed")
        return
    truncated = len(chunk) > _FILE_TEXT_MAX
    head = chunk[:_FILE_TEXT_MAX]
    if b"\x00" in head[:8192]:
        _send_json(handler, 200, {"kind": "binary", "path": rel, "size": size,
                                  "mime": "application/octet-stream"})
        return
    _send_json(handler, 200, {
        "kind": "text", "path": rel, "size": size, "truncated": truncated,
        "language": _FILE_LANGUAGE.get(ext, ""),
        "content": head.decode("utf-8", errors="replace"),
    })


def _handle_get(handler, srv, parts, q, ident) -> None:
    caps = "full" if ident.get("caps") == "full" else "readonly"
    if parts == ["me"]:
        _send_json(handler, 200, {
            "id": srv.as_text(ident.get("id") or ""),
            "name": srv.as_text(ident.get("name") or ""),
            "caps": caps,
            "version": VERSION,
            "pushEnabled": _push_enabled(srv),
        })
        return
    if parts == ["version"]:
        _send_json(handler, 200, _version_overview(srv))
        return
    if parts == ["devices"]:
        with _DEVICES_LOCK:
            devices = _load_devices(srv)
        _send_json(handler, 200, {"devices": _devices_view(srv, devices, ident)})
        return
    if parts == ["projects"]:
        _send_json(handler, 200, _projects(srv, q))
        return
    if parts == ["workbench"]:
        focus_id = (q.get("focus") or [""])[0].strip()
        _send_json(handler, 200, _workbench(srv, caps, focus_id))
        return
    if parts == ["portfolio"]:
        _send_json(handler, 200, _portfolio(srv, caps))
        return
    if parts == ["supervisor", "brief"]:
        _send_json(handler, 200, supervisor.brief_payload(srv))
        return
    if parts == ["autoloop"]:
        _send_json(handler, 200, autoloop.overview(srv, caps))
        return
    if parts == ["sessions"]:
        project = (q.get("project") or [""])[0]
        _send_json(handler, 200, _sessions(srv, project, caps))
        return
    if parts == ["files"]:
        payload, code, err = _files_listing(srv, q)
        if err:
            _error(handler, code, err)
        else:
            _send_json(handler, 200, payload)
        return
    if parts == ["file"]:
        _file_reply(handler, srv, q)
        return
    if len(parts) >= 3 and parts[0] == "sessions":
        sid = parts[1]
        sub = parts[2]
        if len(parts) == 3 and sub in (
                "snapshot", "messages", "inputs", "history", "suggest", "events", "queue", "bglog"):
            if not _session_valid(srv, sid):
                _error(handler, 404, "session_not_found")
                return
            if sub == "snapshot":
                limit = srv.qint(q, "limit", 50, 1, 200)
                payload, _digest_value, _seq = _snapshot_payload(
                    srv, sid, limit, caps, _lang(handler, srv))
                _send_json(handler, 200, payload)
                return
            if sub == "messages":
                limit = srv.qint(q, "limit", 50, 1, 200)
                before = (q.get("before") or [""])[0]
                anchor = (q.get("anchor") or [""])[0]
                after = (q.get("after") or [""])[0]
                _send_json(handler, 200, _messages_page(srv, sid, limit, before,
                                                       anchor=anchor, after=after))
                return
            if sub == "inputs":
                _send_json(handler, 200, _inputs_payload(srv, sid))
                return
            if sub == "history":
                _send_json(handler, 200, {"items": _history_items(srv, sid)})
                return
            if sub == "suggest":
                query = (q.get("q") or [""])[0][:120]
                offset = srv.qint(q, "offset", 0, 0, 1_000_000)
                limit = srv.qint(q, "limit", 20, 1, 50)
                _send_json(handler, 200, _suggest_response(srv, sid, query, offset, limit))
                return
            if sub == "events":
                limit = srv.qint(q, "limit", 50, 1, 200)
                _stream_events(handler, srv, sid, limit, caps)
                return
            if sub == "queue":
                port = srv.bridge_port_for(sid)
                lang = _lang(handler, srv)
                if not port:
                    _error(handler, 502, srv.tr("session_no_bridge", lang), ok=False)
                    return
                status, raw, _headers = _bridge_request(srv, port, "GET", "/queue", lang=lang)
                _proxy_json(handler, srv, status, raw, lang, "queue unavailable")
                return
            if sub == "bglog":
                lang = _lang(handler, srv)
                task_id = (q.get("id") or [""])[0].strip()
                max_bytes = srv.qint(q, "max", 8000, 200, 32000)
                if not task_id:
                    _error(handler, 400, "id required", ok=False)
                    return
                port = srv.bridge_port_for(sid)
                if not port:
                    _error(handler, 502, srv.tr("session_no_bridge", lang), ok=False)
                    return
                path = "/bglog?" + urlencode({"id": task_id, "max": max_bytes})
                status, raw, _headers = _bridge_request(srv, port, "GET", path, lang=lang)
                _proxy_json(handler, srv, status, raw, lang, "bglog unavailable")
                return
        if len(parts) == 4 and sub == "subagents":
            if not _session_valid(srv, sid):
                _error(handler, 404, "session_not_found")
                return
            limit = srv.qint(q, "limit", 60, 1, 200)
            payload, code, err = _subagent_detail_payload(srv, sid, parts[3], limit)
            if err:
                _error(handler, code, err)
            else:
                _send_json(handler, 200, payload)
            return
        if len(parts) == 5 and sub == "images":
            if not _session_valid(srv, sid):
                _error(handler, 404, "session_not_found")
                return
            entry_id = parts[3]
            try:
                block_index = int(parts[4])
            except Exception:
                block_index = -1
            path = _resolve_path(srv, sid)
            image = srv.image_bytes_for(path, entry_id, block_index)
            if image is None:
                _error(handler, 404, "not_found")
                return
            _send_bytes(handler, 200, image[0], image[1], cache="private, max-age=3600")
            return
    _error(handler, 404, "not_found")


def _pair_ip(handler, srv) -> str:
    getter = getattr(srv, "client_ip", None) or getattr(srv, "peer_ip", None)
    if callable(getter):
        try:
            ip = getter(handler)
            if ip:
                return str(ip)
        except Exception:
            pass
    addr = getattr(handler, "client_address", None)
    return str(addr[0]) if addr else ""


def _pair_begin(ip: str) -> bool:
    """Atomically check the window and reserve one attempt slot for this IP."""
    now = time.time()
    with _PAIR_LOCK:
        if len(_PAIR_FAILS) > 256:
            for key in list(_PAIR_FAILS):
                fresh = [t for t in _PAIR_FAILS[key] if now - t < _PAIR_WINDOW]
                if fresh:
                    _PAIR_FAILS[key] = fresh
                else:
                    _PAIR_FAILS.pop(key, None)
        fails = [stamp for stamp in _PAIR_FAILS.get(ip, []) if now - stamp < _PAIR_WINDOW]
        if len(fails) >= _PAIR_MAX_FAILS:
            _PAIR_FAILS[ip] = fails
            return False
        fails.append(now)
        _PAIR_FAILS[ip] = fails
        return True


def _pair_clear(ip: str) -> None:
    with _PAIR_LOCK:
        _PAIR_FAILS.pop(ip, None)


def _post_pair(handler, srv) -> None:
    ip = _pair_ip(handler, srv)
    body, err = _read_json_body(handler, _PAIR_BODY_MAX)
    if err:
        _send_json(handler, err, {"error": "payload_too_large" if err == 413 else "bad_request"})
        return
    if not _pair_begin(ip):
        _send_json(handler, 429, {"error": "too_many_attempts"})
        return
    want = srv.token()
    given = srv.as_text(body.get("token") or "")
    master_ok = bool(want) and hmac.compare_digest(given, want)
    if not master_ok:
        try:
            single_use_ok = e2ee.consume_pairing_token(srv, given)
        except Exception:
            single_use_ok = False
        if not single_use_ok:
            _send_json(handler, 403, {"error": "invalid_token"})
            return
    name = srv.as_text(body.get("name") or "").strip()[:100] or "device"
    device_id = secrets.token_hex(8)
    device_token = secrets.token_urlsafe(32)
    caps = "readonly" if body.get("readonly") is True else "full"
    device = {
        "id": device_id,
        "name": name,
        "token": device_token,
        "caps": caps,
        "createdAt": int(time.time() * 1000),
    }
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        devices.append(device)
        try:
            _write_devices(srv, devices)
        except Exception:
            _send_json(handler, 500, {"error": "store_failed"})
            return
    _pair_clear(ip)
    _send_json(handler, 200, {
        "deviceToken": device_token,
        "deviceId": device_id,
        "name": name,
        "caps": caps,
    })


def _ensure_bridge_feature(srv, sid: str, port: int, feature: str, lang: str):
    """Ensure the target bridge advertises `feature`; auto-reload an idle old bridge.

    Returns `(port, None)` on success or `(None, (status, payload))` on failure.
    """
    info = srv.live_bridges().get(sid)
    status = _bridge_protocol_status(srv, sid, info) if isinstance(info, dict) else {}
    features = status.get("features") or []
    if feature in features:
        return port, None
    protocol = _int(status.get("protocol"))
    supports_reload = ("reload" in features) if protocol >= EXPECTED_BRIDGE_PROTOCOL else bool(status.get("canReload"))
    if not supports_reload:
        return None, (501, {"ok": False, "error": "unsupported",
                            "msg": srv.tr("multi_image_old", lang)})
    if status.get("busy"):
        return None, (423, {"ok": False, "error": "bridge_busy",
                            "msg": srv.tr("multi_image_busy", lang)})
    reload_data = urlencode([("text", "/reload")]).encode("utf-8")
    reload_status, _raw, _headers = _bridge_request(
        srv, port, "POST", "/act/say", data=reload_data, lang=lang, timeout=4.0)
    if reload_status >= 400:
        return None, (503, {"ok": False, "error": "reload_failed",
                            "msg": srv.tr("multi_image_reload_failed", lang)})
    deadline = time.time() + 8.0
    while time.time() < deadline:
        time.sleep(0.3)
        fresh = srv.live_bridges().get(sid)
        if not isinstance(fresh, dict):
            continue
        candidate_port = _int(fresh.get("port"))
        if not candidate_port:
            continue
        fresh_status = _bridge_protocol_status(srv, sid, fresh)
        if feature in (fresh_status.get("features") or []):
            return candidate_port, None
    return None, (504, {"ok": False, "error": "reload_timeout",
                        "msg": srv.tr("multi_image_reload_timeout", lang)})


def _post_message(handler, srv, sid: str, lang: str) -> None:
    if not _session_valid(srv, sid):
        _error(handler, 404, "session_not_found", ok=False)
        return
    body, err = _read_json_body(handler, srv.SAY_BODY_MAX)
    if err == 413:
        _error(handler, 413, srv.tr("photo_big", lang), ok=False)
        return
    if err:
        _error(handler, 400, "invalid json", ok=False)
        return
    port = srv.bridge_port_for(sid)
    if not port:
        _error(handler, 502, srv.tr("session_no_bridge", lang), ok=False)
        return
    text = srv.as_text(body.get("text") if body.get("text") is not None else "")
    images = []
    raw_images = body.get("images")
    if isinstance(raw_images, list) and raw_images:
        if len(raw_images) > _MAX_IMAGES:
            _error(handler, 400, srv.tr("photo_limit", lang), ok=False)
            return
        for item in raw_images:
            if not isinstance(item, dict) or not isinstance(item.get("data"), str) or not item.get("data"):
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            data = item["data"]
            mime_raw = item.get("mime")
            mime_text = srv.as_text(mime_raw if mime_raw is not None else "image/jpeg").strip().lower()
            if not mime_text:
                mime_text = "image/jpeg"
            if mime_text not in _IMAGE_MIMES:
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            if len(data) > _MAX_IMAGE_B64:
                _error(handler, 413, srv.tr("photo_big", lang), ok=False)
                return
            if not _valid_base64(data):
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            images.append((data, mime_text))
    elif raw_images is not None and not isinstance(raw_images, list):
        _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
        return
    else:
        image = body.get("image")
        mime = body.get("mime")
        if image is not None and image != "":
            if not isinstance(image, str):
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            mime_text = srv.as_text(mime if mime is not None else "image/jpeg").strip().lower()
            if not mime_text:
                mime_text = "image/jpeg"
            if mime_text not in _IMAGE_MIMES:
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            if len(image) > _MAX_IMAGE_B64:
                _error(handler, 413, srv.tr("photo_big", lang), ok=False)
                return
            if not _valid_base64(image):
                _error(handler, 400, srv.tr("photo_bad", lang), ok=False)
                return
            images.append((image, mime_text))
    fields = [("text", text)]
    if images:
        for data, mime_text in images:
            fields.extend([("image", data), ("mime", mime_text)])
    elif not text.strip():
        _error(handler, 400, "empty message", ok=False)
        return
    if len(images) > 1:
        port, failure = _ensure_bridge_feature(srv, sid, port, "multiImage", lang)
        if failure is not None:
            status_code, payload = failure
            _send_json(handler, status_code, payload)
            return
    deliver_raw = body.get("deliverAs")
    if deliver_raw is not None and deliver_raw != "":
        if not isinstance(deliver_raw, str):
            _error(handler, 400, "invalid deliverAs", ok=False)
            return
        deliver = deliver_raw.strip().lower()
        if deliver not in ("steer", "followup", "follow-up", "queue"):
            _error(handler, 400, "invalid deliverAs", ok=False)
            return
        fields.append(("deliverAs", deliver))
    form = urlencode(fields).encode("utf-8")
    if len(form) > srv.SAY_BODY_MAX:
        _error(handler, 413, srv.tr("photo_big", lang), ok=False)
        return
    status, raw, _headers = _bridge_request(srv, port, "POST", "/act/say", data=form, lang=lang)
    if status < 400 and raw is not None and text.strip():
        srv.history_push(sid, text)
    _proxy_json(handler, srv, status, raw, lang, "say failed")


def _action_form(srv, action: str, body: dict):
    if action == "answer":
        tool_call_id = srv.as_text(body.get("toolCallId") or body.get("id") or "").strip()
        if not tool_call_id:
            return None, "toolCallId required"
        cancel_raw = body.get("cancel")
        if isinstance(cancel_raw, bool):
            cancel = cancel_raw
        else:
            cancel = srv.as_text(cancel_raw).strip().lower() in ("1", "true", "yes")
        answers = body.get("answers")
        if answers is None:
            answers = []
        if not isinstance(answers, list):
            return None, "answers must be an array"
        try:
            answers_json = json.dumps(answers, ensure_ascii=False, separators=(",", ":"))
        except Exception:
            return None, "answers must be JSON serializable"
        return [("id", tool_call_id), ("cancel", "1" if cancel else "0"),
                ("answers", answers_json)], None
    if action == "fork":
        entry_id = srv.as_text(body.get("entryId") or "").strip()
        if not entry_id:
            return None, "entryId required"
        position = srv.as_text(body.get("position") or "at").strip().lower()
        if position not in ("at", "before"):
            return None, "position must be at or before"
        return [("entryId", entry_id), ("position", position)], None
    if action == "uianswer":
        dialog_id = srv.as_text(body.get("id") or "").strip()
        if not dialog_id:
            return None, "id required"
        cancel_raw = body.get("cancel")
        if isinstance(cancel_raw, bool):
            cancel = cancel_raw
        else:
            cancel = srv.as_text(cancel_raw).strip().lower() in ("1", "true", "yes")
        raw_value = body.get("value")
        if isinstance(raw_value, bool):
            value = "1" if raw_value else "0"
        else:
            value = srv.as_text(raw_value if raw_value is not None else "")
        return [("id", dialog_id), ("cancel", "1" if cancel else "0"), ("value", value)], None
    if action == "bgkill":
        task_id = srv.as_text(body.get("id") or "").strip()
        if not task_id:
            return None, "id required"
        return [("id", task_id)], None
    if action == "qadd":
        return [("text", srv.as_text(body.get("text") if body.get("text") is not None else ""))], None
    if action == "qedit":
        fields = []
        if body.get("i") is not None:
            fields.append(("i", srv.as_text(body.get("i"))))
        text = srv.as_text(body.get("text") if body.get("text") is not None else "")
        fields.append(("text", text))
        return fields, None
    if action in ("qdel", "qmove", "qclear", "qrun"):
        fields = []
        if body.get("i") is not None:
            fields.append(("i", srv.as_text(body.get("i"))))
        if body.get("d") is not None:
            fields.append(("d", srv.as_text(body.get("d"))))
        return fields, None
    return None, None


_TITLE_MAX = 120


def _post_title(handler, srv, sid: str, lang: str) -> None:
    """Set the session's display title through its live bridge (pi.setSessionName).

    Append-only transcript: the bridge appends a `session_info` entry; an empty title
    clears the custom name so the pickers fall back to the last question.
    """
    if not _session_valid(srv, sid):
        _error(handler, 404, "session_not_found", ok=False)
        return
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _error(handler, 413, srv.tr("body_too_big", lang), ok=False)
        return
    if err or not isinstance(body, dict) or not isinstance(body.get("title"), str):
        _error(handler, 400, "invalid_title", ok=False)
        return
    title = " ".join(body["title"].split())
    if len(title) > _TITLE_MAX:
        _error(handler, 400, "title_too_long", ok=False)
        return
    port = srv.bridge_port_for(sid)
    if not port:
        _send_json(handler, 409, {"ok": False, "error": "not_live",
                                  "msg": srv.tr("session_no_bridge", lang)})
        return
    info = srv.live_bridges().get(sid)
    bridge_status = _bridge_protocol_status(srv, sid, info) if isinstance(info, dict) else {}
    features = bridge_status.get("features") or []
    if "title" not in features:
        # Old bridge extension (loaded before /act/title existed): if it can run
        # /reload and the session is idle, reload it once and wait for a title-capable
        # registry entry, then continue with the actual rename. Busy sessions return a
        # clear retry-later code; truly legacy bridges stay explicitly unsupported.
        protocol = _int(bridge_status.get("protocol"))
        supports_reload = ("reload" in features) if protocol >= EXPECTED_BRIDGE_PROTOCOL else bool(bridge_status.get("canReload"))
        if not supports_reload:
            _send_json(handler, 501, {"ok": False, "error": "unsupported",
                                      "msg": srv.tr("rename_bridge_old", lang)})
            return
        if bridge_status.get("busy"):
            _send_json(handler, 423, {"ok": False, "error": "bridge_busy",
                                      "msg": srv.tr("rename_bridge_busy", lang)})
            return
        reload_data = urlencode([("text", "/reload")]).encode("utf-8")
        reload_status, _raw, _headers = _bridge_request(
            srv, port, "POST", "/act/say", data=reload_data, lang=lang, timeout=4.0)
        if reload_status >= 400:
            _send_json(handler, 503, {"ok": False, "error": "reload_failed",
                                      "msg": srv.tr("rename_reload_failed", lang)})
            return
        new_port = 0
        deadline = time.time() + 8.0
        while time.time() < deadline:
            time.sleep(0.3)
            fresh = srv.live_bridges().get(sid)
            if not isinstance(fresh, dict):
                continue
            candidate_port = _int(fresh.get("port"))
            if not candidate_port:
                continue
            fresh_status = _bridge_protocol_status(srv, sid, fresh)
            if "title" in (fresh_status.get("features") or []):
                new_port = candidate_port
                break
        if not new_port:
            _send_json(handler, 504, {"ok": False, "error": "reload_timeout",
                                      "msg": srv.tr("rename_reload_timeout", lang)})
            return
        port = new_port
    data = urlencode([("title", title)]).encode("utf-8")
    status, raw, _headers = _bridge_request(
        srv, port, "POST", "/act/title", data=data, lang=lang)
    if status in (404, 501):
        _send_json(handler, 501, {"ok": False, "error": "unsupported",
                                  "msg": srv.tr("rename_bridge_old", lang)})
        return
    if status >= 400:
        _proxy_json(handler, srv, status, raw, lang, "title failed")
        return
    path = _resolve_path(srv, sid)
    shown = srv.session_title(path) if path is not None else title
    _send_json(handler, 200, {"ok": True, "title": shown, "name": title})


def _post_action(handler, srv, sid: str, action: str, lang: str) -> None:
    allowed = {
        "stop", "continue", "review", "execute", "status", "approve", "deny",
        "bgkill", "answer", "uianswer", "fork", "qadd", "qedit", "qdel", "qmove", "qclear", "qrun",
        "reload",
    }
    if action not in allowed:
        _error(handler, 404, srv.tr("unknown_action", lang), ok=False)
        return
    if not _session_valid(srv, sid):
        _error(handler, 404, "session_not_found", ok=False)
        return
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _error(handler, 413, srv.tr("body_too_big", lang), ok=False)
        return
    if err:
        _error(handler, 400, "invalid json", ok=False)
        return
    port = srv.bridge_port_for(sid)
    if not port:
        _error(handler, 502, srv.tr("session_no_bridge", lang), ok=False)
        return
    if action == "reload":
        # /reload is a slash command mapped by the bridge (/act/say -> /eink:reload):
        # the extension calls cctx.reload() inside the same pi process. Keep the
        # stable action route so clients do not have to know that mapping.
        data = urlencode([("text", "/reload")]).encode("utf-8")
        status, raw, _headers = _bridge_request(
            srv, port, "POST", "/act/say", data=data, lang=lang)
        _proxy_json(handler, srv, status, raw, lang, "action failed")
        return
    fields, problem = _action_form(srv, action, body)
    if problem:
        _error(handler, 400, problem, ok=False)
        return
    data = urlencode(fields).encode("utf-8") if fields else b""
    status, raw, _headers = _bridge_request(
        srv, port, "POST", "/act/" + action, data=data, lang=lang)
    if action == "fork" and raw is not None:
        # Remember the new session file immediately so the App's follow-up snapshot
        # request for `sessionId` does not hit a transient 404 while the 1s live-bridge
        # registry cache is still stale.
        forked = _parse_bridge_body(raw)
        if isinstance(forked, dict) and forked.get("ok") is True:
            new_sid = srv.as_text(forked.get("sessionId") or "").strip()
            new_file = srv.as_text(forked.get("sessionFile") or "").strip()
            if new_sid and new_file:
                _remember_session_path(srv, new_sid, Path(new_file))
    _proxy_json(handler, srv, status, raw, lang, "action failed")


def _post_device_caps(handler, srv, device_id: str, ident) -> None:
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _send_json(handler, 413, {"ok": False, "error": "payload_too_large"})
        return
    if err:
        _send_json(handler, 400, {"ok": False, "error": "invalid json"})
        return
    caps = body.get("caps")
    if caps not in ("full", "readonly"):
        _send_json(handler, 400, {"ok": False, "error": "invalid_caps"})
        return
    ident_id = srv.as_text(ident.get("id") or "")
    if caps == "readonly" and ident_id and ident_id != "master" and ident_id == device_id:
        _send_json(handler, 400, {"ok": False, "error": "cannot_downgrade_current"})
        return
    found = None
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        for device in devices:
            if _device_id(srv, device) == device_id:
                device["caps"] = caps
                found = device
                break
        if found is not None:
            try:
                _write_devices(srv, devices)
            except Exception:
                _send_json(handler, 500, {"ok": False, "error": "store_failed"})
                return
    if found is None:
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    _send_json(handler, 200, {"ok": True, "device": _device_view(srv, found, ident)})


def _delete_device(handler, srv, device_id: str, ident) -> None:
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    found = False
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        kept = [device for device in devices if _device_id(srv, device) != device_id]
        found = len(kept) != len(devices)
        if found:
            try:
                _write_devices(srv, kept)
            except Exception:
                _send_json(handler, 500, {"ok": False, "error": "store_failed"})
                return
    if not found:
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    _send_json(handler, 200, {"ok": True})


def _post_device_push(handler, srv, ident) -> None:
    """Register this paired device's APNs token (full caps; own record only)."""
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    ident_id = srv.as_text(ident.get("id") or "")
    if not ident_id or ident_id == "master":
        # the master token is not a paired device: nowhere to store a token
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _send_json(handler, 413, {"ok": False, "error": "payload_too_large"})
        return
    if err:
        _send_json(handler, 400, {"ok": False, "error": "invalid json"})
        return
    token = body.get("token")
    if not _valid_push_token(token):
        _send_json(handler, 400, {"ok": False, "error": "invalid_token"})
        return
    platform = srv.as_text(body.get("platform") or "ios").strip().lower()
    if platform not in _PUSH_PLATFORMS:
        _send_json(handler, 400, {"ok": False, "error": "invalid_platform"})
        return
    found = None
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        for device in devices:
            if _device_id(srv, device) == ident_id:
                device["pushToken"] = token
                device["pushPlatform"] = platform
                device["pushEnabled"] = True
                found = device
                break
        if found is not None:
            try:
                _write_devices(srv, devices)
            except Exception:
                _send_json(handler, 500, {"ok": False, "error": "store_failed"})
                return
    if found is None:
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    _send_json(handler, 200, {"ok": True, "device": _device_view(srv, found, ident)})


def _delete_device_push(handler, srv, ident) -> None:
    """Unregister this paired device's APNs token (full caps; own record only)."""
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    ident_id = srv.as_text(ident.get("id") or "")
    if not ident_id or ident_id == "master":
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    found = None
    with _DEVICES_LOCK:
        devices = _load_devices(srv)
        for device in devices:
            if _device_id(srv, device) == ident_id:
                device.pop("pushToken", None)
                device.pop("pushPlatform", None)
                device["pushEnabled"] = False
                found = device
                break
        if found is not None:
            try:
                _write_devices(srv, devices)
            except Exception:
                _send_json(handler, 500, {"ok": False, "error": "store_failed"})
                return
    if found is None:
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    _send_json(handler, 200, {"ok": True, "device": _device_view(srv, found, ident)})


def _post_project_roots(handler, srv, ident) -> None:
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _send_json(handler, 413, {"ok": False, "error": "payload_too_large"})
        return
    if err:
        _send_json(handler, 400, {"ok": False, "error": "invalid json"})
        return
    cleaned, problem = srv.set_project_roots(body.get("roots"))
    if problem:
        _send_json(handler, 400, {"ok": False, "error": problem})
        return
    clear_api_caches()
    _send_json(handler, 200, {"ok": True, "roots": cleaned})


def _post_enter(handler, srv, lang: str) -> None:
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _error(handler, 413, srv.tr("body_too_big", lang), ok=False)
        return
    if err:
        _error(handler, 400, "invalid json", ok=False)
        return
    path = srv.as_text(body.get("path") or "").strip()
    if not path:
        _error(handler, 400, "path required", ok=False)
        return
    force_new = body.get("forceNew") is True
    if not force_new:
        live_sid = srv.live_session_in(path)
        if live_sid:
            _send_json(handler, 200, {"ok": True, "sessionId": live_sid})
            return
    port = srv.newest_bridge_port()
    if not port:
        _error(handler, 502, srv.tr("new_session_none", lang), ok=False)
        return
    before = set(srv.live_bridges())
    form = urlencode([("dir", path)]).encode("utf-8")
    status, raw, _headers = _bridge_request(srv, port, "POST", "/act/new", data=form, lang=lang)
    if raw is None:
        _error(handler, 502, srv.tr("bridge_not_running_short", lang), ok=False)
        return
    if status >= 400:
        _proxy_json(handler, srv, status, raw, lang, "spawn failed")
        return
    new_sid = srv.wait_for_new_session_in(path, before)
    if not new_sid:
        _error(handler, 502, srv.tr("new_session_failed", lang), ok=False)
        return
    _send_json(handler, 200, {"ok": True, "sessionId": new_sid})


def _post_resume(handler, srv, sid: str, lang: str) -> None:
    if not _session_valid(srv, sid):
        _error(handler, 404, "session_not_found", ok=False)
        return
    path = _resolve_path(srv, sid)
    if path is None:
        _error(handler, 404, srv.tr("resume_no_file", lang), ok=False)
        return
    meta = srv.session_meta(path)
    if not srv.as_text(meta.get("cwd") or ""):
        _error(handler, 404, srv.tr("resume_no_file", lang), ok=False)
        return
    if srv.bridge_port_for(sid):
        _send_json(handler, 200, {"ok": True, "sessionId": sid})
        return
    port = srv.newest_bridge_port()
    if not port:
        _error(handler, 502, srv.tr("resume_no_bridge", lang), ok=False)
        return
    form = urlencode([("file", str(path))]).encode("utf-8")
    status, raw, _headers = _bridge_request(srv, port, "POST", "/act/resume", data=form, lang=lang)
    if raw is None:
        _error(handler, 502, srv.tr("bridge_not_running_short", lang), ok=False)
        return
    if status >= 400:
        _proxy_json(handler, srv, status, raw, lang, "resume failed")
        return
    if not srv.wait_for_bridge(sid):
        _error(handler, 502, srv.tr("resume_failed", lang), ok=False)
        return
    _send_json(handler, 200, {"ok": True, "sessionId": sid})


def _post_reload_sessions(handler, srv, lang: str) -> None:
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _error(handler, 413, srv.tr("body_too_big", lang), ok=False)
        return
    if err:
        _error(handler, 400, "invalid json", ok=False)
        return
    requested = body.get("ids") if isinstance(body, dict) else None
    wanted = {srv.as_text(i) for i in requested if srv.as_text(i)} if isinstance(requested, list) else None
    entries = {item["id"]: (item, info, status) for item, info, status in _version_entries(srv)}
    session_ids = list(entries.keys())
    if wanted is not None:
        session_ids = [sid for sid in session_ids if sid in wanted]
    reloaded, skipped, failed = [], [], []
    for sid in session_ids:
        item, info, status = entries[sid]
        if wanted is None and not status["legacy"]:
            continue
        if status["busy"]:
            skipped.append({"id": sid, "reason": "busy"})
            continue
        if not status["canReload"]:
            skipped.append({"id": sid, "reason": "unsupported"})
            continue
        data = urlencode([("text", "/reload")]).encode("utf-8")
        code, raw, _headers = _bridge_request(
            srv, status["port"], "POST", "/act/say", data=data, lang=lang)
        payload = None
        try:
            if raw:
                payload = json.loads(raw.decode("utf-8"))
        except Exception:
            payload = None
        if code < 400 and not (isinstance(payload, dict) and payload.get("ok") is False):
            reloaded.append(sid)
        else:
            msg = ""
            if isinstance(payload, dict):
                msg = srv.as_text(payload.get("msg") or payload.get("error") or "")
            failed.append({"id": sid, "msg": msg or "reload failed"})
    _send_json(handler, 200, {
        "ok": True, "reloaded": reloaded, "skipped": skipped, "failed": failed,
    })


def _post_portfolio_line(handler, srv, line_id: str) -> None:
    body, err = _read_json_body(handler, _ACTION_BODY_MAX)
    if err == 413:
        _error(handler, 413, "payload_too_large", ok=False)
        return
    if err or not isinstance(body, dict):
        _error(handler, 400, "invalid json", ok=False)
        return
    if "next" not in body or "blocker" not in body \
            or not isinstance(body.get("next"), str) or not isinstance(body.get("blocker"), str):
        _send_json(handler, 400, {"ok": False, "error": "invalid_line",
                                   "msg": "invalid_line"})
        return
    path = getattr(srv, "PORTFOLIO_FILE", None)
    if not path:
        _send_json(handler, 500, {"ok": False, "error": "ledger_unreadable",
                                   "msg": "ledger_unreadable"})
        return
    try:
        updated = work_ledger.update_line(
            path, line_id, body.get("next"), body.get("blocker"),
            now_ms=int(time.time() * 1000),
        )
    except work_ledger.LedgerError as exc:
        _send_json(handler, exc.status,
                   {"ok": False, "error": exc.code, "msg": exc.code})
        return
    enriched = None
    try:
        portfolio = _portfolio(srv, "full")
        enriched = next((line for line in portfolio.get("lines") or []
                         if line.get("id") == line_id), None)
    except Exception:
        enriched = None
    if enriched is None:
        enriched = dict(updated)
        enriched["projects"] = []
        enriched["derived"] = work_ledger.derive_line(
            updated, [], [], now_ms=int(time.time() * 1000))
    _send_json(handler, 200, {"ok": True, "line": enriched})


def _post_portfolio_goal_current(handler, srv, line_id: str, goal_id: str) -> None:
    """Operator value for one `manual` goal (CONTROL_PLANE_STEP2_SPEC §4.4 error table)."""
    body, err = _read_json_body(handler, control_cards.BODY_MAX)
    if err == 413:
        _send_json(handler, 413, {"ok": False, "error": "too_large"})
        return
    if err:
        _send_json(handler, 400, {"ok": False, "error": "invalid_request"})
        return
    detail = body.get("detail")
    if "current" not in body or (detail is not None and not isinstance(detail, str)):
        _send_json(handler, 400, {"ok": False, "error": "invalid_request"})
        return
    try:
        view = control_cards.set_manual_current(
            srv, line_id, goal_id, body.get("current"), detail,
            now_ms=int(time.time() * 1000))
    except control_cards.ControlCardError as exc:
        _send_json(handler, exc.status, {"ok": False, "error": exc.code})
        return
    _send_json(handler, 200, {"ok": True, "goal": view})


def _post_autoloop_card(handler, srv, card_id: str, action: str, ident=None) -> None:
    # One request id ties the response header to the audit line; every return path
    # of this handler writes exactly one line (CONTROL_PLANE_STEP2_SPEC §5).
    request_id = autoloop.new_request_id()
    extra = (("X-Request-Id", request_id),)
    body, err = _read_json_body(handler, autoloop.BODY_MAX)
    if err == 413:
        autoloop.audit_bad_request(srv, request_id, ident, card_id, action, 413)
        _send_json(handler, 413, {"ok": False, "error": "too_large"}, extra=extra)
        return
    if err or body is None:
        autoloop.audit_bad_request(srv, request_id, ident, card_id, action, 400)
        _send_json(handler, 400, {"ok": False, "error": "invalid_request"}, extra=extra)
        return
    code, payload = autoloop.decide(srv, card_id, action, body, ident=ident,
                                    request_id=request_id)
    _send_json(handler, code, payload, extra=extra)


def _post_supervisor_read(handler, srv) -> None:
    read_at = supervisor.mark_read(srv)
    _send_json(handler, 200, {"ok": True, "readAt": read_at})


def _post_supervisor_run(handler, srv) -> None:
    out = supervisor.request_manual_run(srv)
    if out.get("accepted"):
        _send_json(handler, 202, {"ok": True, "accepted": True})
        return
    reason = str(out.get("reason") or "supervisor_unavailable")
    if reason == "supervisor_busy" or reason == "busy":
        _send_json(handler, 409, {"ok": False, "error": "supervisor_busy",
                                   "msg": "supervisor_busy"})
    elif reason == "disabled":
        _send_json(handler, 409, {"ok": False, "error": "supervisor_disabled",
                                   "msg": "supervisor_disabled"})
    else:
        _send_json(handler, 503, {"ok": False, "error": "supervisor_unavailable",
                                   "msg": reason})


def _handle_post(handler, srv, parts, q, ident) -> None:
    lang = _lang(handler, srv)
    if parts == ["maintenance", "reload-sessions"]:
        _post_reload_sessions(handler, srv, lang)
        return
    if parts == ["pair"]:
        _post_pair(handler, srv)
        return
    if parts == ["projects", "roots"]:
        _post_project_roots(handler, srv, ident)
        return
    if len(parts) == 3 and parts[0] == "devices" and parts[2] == "caps":
        _post_device_caps(handler, srv, parts[1], ident)
        return
    if parts == ["devices", "push"]:
        _post_device_push(handler, srv, ident)
        return
    if len(parts) == 3 and parts[0] == "portfolio" and parts[1] == "lines":
        _post_portfolio_line(handler, srv, parts[2])
        return
    if len(parts) == 6 and parts[0] == "portfolio" and parts[1] == "lines" \
            and parts[3] == "goals" and parts[5] == "current":
        _post_portfolio_goal_current(handler, srv, parts[2], parts[4])
        return
    if len(parts) == 4 and parts[0] == "autoloop" and parts[1] == "cards" \
            and parts[3] in ("answer", "resolve"):
        _post_autoloop_card(handler, srv, parts[2], parts[3], ident)
        return
    if parts == ["supervisor", "read"]:
        _post_supervisor_read(handler, srv)
        return
    if parts == ["supervisor", "run"]:
        _post_supervisor_run(handler, srv)
        return
    if parts == ["projects", "enter"]:
        _post_enter(handler, srv, lang)
        return
    if len(parts) == 3 and parts[0] == "sessions":
        sid = parts[1]
        if parts[2] == "messages":
            _post_message(handler, srv, sid, lang)
            return
        if parts[2] == "resume":
            _post_resume(handler, srv, sid, lang)
            return
        if parts[2] == "title":
            _post_title(handler, srv, sid, lang)
            return
    if len(parts) == 4 and parts[0] == "sessions" and parts[2] == "actions":
        _post_action(handler, srv, parts[1], parts[3], lang)
        return
    _error(handler, 404, "not_found")


def handle_get(handler, srv) -> None:
    parts = _parts(urlsplit(handler.path).path)
    if parts is None:
        _error(handler, 404, "not_found")
        return
    if e2ee.required_blocked(handler, parts, "GET"):
        _send_json(handler, 426, {"error": "e2ee_required"})
        handler.close_connection = True
        return
    if parts == ["health"]:
        _send_json(handler, 200, {"ok": True, "version": VERSION})
        return
    if parts == ["e2ee", "info"]:
        _send_json(handler, 200, e2ee.info(srv))
        return
    ident = _authenticate(handler, srv)
    if ident is None:
        _send_json(handler, 401, {"error": "unauthorized"})
        return
    q = parse_qs(urlsplit(handler.path).query)
    _handle_get(handler, srv, parts, q, ident)


def handle_post(handler, srv) -> None:
    parts = _parts(urlsplit(handler.path).path)
    if parts is None:
        _error(handler, 404, "not_found")
        return
    if e2ee.required_blocked(handler, parts, "POST"):
        _send_json(handler, 426, {"error": "e2ee_required"})
        handler.close_connection = True
        return
    if parts == ["e2ee", "handshake"]:
        e2ee.handle_handshake(handler, srv)
        return
    if parts == ["e2ee", "rpc"]:
        e2ee.handle_rpc(handler, srv)
        return
    if parts == ["pair"]:
        _post_pair(handler, srv)
        return
    ident = _authenticate(handler, srv)
    if ident is None:
        _send_json(handler, 401, {"error": "unauthorized"})
        return
    if ident.get("caps") != "full":
        _send_json(handler, 403, {"ok": False, "error": "readonly"})
        return
    q = parse_qs(urlsplit(handler.path).query)
    _handle_post(handler, srv, parts, q, ident)


def handle_delete(handler, srv) -> None:
    parts = _parts(urlsplit(handler.path).path)
    if parts is None:
        _send_json(handler, 404, {"ok": False, "error": "not_found"})
        return
    if e2ee.required_blocked(handler, parts, "DELETE"):
        _send_json(handler, 426, {"error": "e2ee_required"})
        handler.close_connection = True
        return
    ident = _authenticate(handler, srv)
    if ident is None:
        _send_json(handler, 401, {"error": "unauthorized"})
        return
    if parts == ["devices", "push"]:
        _delete_device_push(handler, srv, ident)
        return
    if len(parts) == 2 and parts[0] == "devices":
        _delete_device(handler, srv, parts[1], ident)
        return
    _send_json(handler, 404, {"ok": False, "error": "not_found"})


