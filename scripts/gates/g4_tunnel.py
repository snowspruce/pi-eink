#!/usr/bin/env python3
"""G4: machine checks through the production reverse tunnel / TLS edge."""

import http.client
import json
import os
import ssl
import sys
import time
import urllib.parse
from pathlib import Path

BASE_HOST = os.environ.get("PI_GATE_TUNNEL_HOST", "eink.blueberry.cafe")
CHECKS = []


def check(name, cond, detail=""):
    CHECKS.append((name, bool(cond), detail))
    print("[%s] %s%s" % ("PASS" if cond else "FAIL", name,
                         (" — " + str(detail)) if detail and not cond else ""))
    if not cond:
        raise AssertionError("%s: %s" % (name, detail))


def request(path, token=None, method="GET", timeout=20):
    headers = {"User-Agent": "NativeGate/1.0"}
    if token:
        headers["Authorization"] = "Bearer " + token
    last_error = None
    for attempt in range(2):
        conn = http.client.HTTPSConnection(BASE_HOST, 443, timeout=timeout,
                                           context=ssl.create_default_context())
        try:
            conn.request(method, path, headers=headers)
            res = conn.getresponse()
            raw = res.read()
            headers_out = {k.lower(): v for k, v in res.getheaders()}
            status = res.status
            conn.close()
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except Exception:
                parsed = None
            return status, headers_out, raw, parsed
        except Exception as exc:
            last_error = exc
            try:
                conn.close()
            except Exception:
                pass
            if attempt == 0:
                time.sleep(1.0)
    raise last_error


def main():
    token_file = Path.home() / ".pi/eink/token"
    token = os.environ.get("PI_GATE_TUNNEL_TOKEN")
    if token is None:
        token = token_file.read_text().strip() if token_file.exists() else ""
    check("master token available locally", bool(token))

    status, _h, raw, data = request("/api/v1/health")
    check("public /api/v1/health 200", status == 200 and data == {"ok": True, "version": "1"},
          (status, raw[:100]))
    status, _h, raw, _d = request("/healthz")
    check("existing /healthz still 200 ok", status == 200 and raw.strip() == b"ok",
          (status, raw[:50]))

    status, _h, _raw, me = request("/api/v1/me", token=token)
    check("tunnel /api/v1/me 200 full", status == 200 and me.get("caps") == "full"
          and me.get("version") == "1", (status, me))
    status, _h, _raw, projects = request("/api/v1/projects", token=token)
    check("tunnel /api/v1/projects 200", status == 200
          and isinstance(projects.get("projects"), list), (status, projects))
    status, _h, _raw, sessions = request("/api/v1/sessions", token=token)
    rows = sessions.get("sessions", []) if isinstance(sessions, dict) else []
    check("tunnel /api/v1/sessions 200 non-empty", status == 200 and len(rows) > 0,
          (status, len(rows)))
    sid = ""
    live = [s for s in rows if s.get("live")]
    if live:
        sid = str(live[0].get("id") or "")
    if not sid:
        sid = str(rows[0].get("id") or "")
    check("picked a session id", bool(sid))

    status, _h, _raw, snap = request(
        "/api/v1/sessions/%s/snapshot?limit=2" % urllib.parse.quote(sid, safe=""),
        token=token)
    check("tunnel snapshot 200 schema", status == 200 and isinstance(snap, dict)
          and {"session", "messages", "runtime", "cards", "cursor"}.issubset(snap.keys())
          and isinstance(snap.get("messages"), list), (status, list(snap.keys()) if isinstance(snap, dict) else snap))

    # SSE through nginx /api/ + tunnel: first snapshot frame must arrive promptly.
    conn = http.client.HTTPSConnection(BASE_HOST, 443, timeout=30,
                                       context=ssl.create_default_context())
    conn.request("GET", "/api/v1/sessions/%s/events?limit=1"
                 % urllib.parse.quote(sid, safe=""),
                 headers={"Authorization": "Bearer " + token,
                          "Accept": "text/event-stream"})
    res = conn.getresponse()
    check("tunnel SSE 200 content-type", res.status == 200
          and res.getheader("Content-Type", "").startswith("text/event-stream"),
          (res.status, res.getheader("Content-Type")))
    event, ident, data_lines = None, None, []
    for _ in range(80):
        line = res.readline()
        if not line:
            break
        text = line.decode("utf-8", "replace").rstrip("\r\n")
        if text == "" and (event or data_lines):
            break
        if text.startswith("event:"):
            event = text[6:].strip()
        elif text.startswith("id:"):
            ident = text[3:].strip()
        elif text.startswith("data:"):
            data_lines.append(text[5:].lstrip())
    conn.close()
    first = None
    if data_lines:
        try:
            first = json.loads("\n".join(data_lines))
        except Exception:
            first = None
    check("tunnel SSE snapshot frame", event == "snapshot" and bool(ident)
          and isinstance(first, dict) and "session" in first and "messages" in first,
          (event, ident, type(first).__name__))
    print("G4 OK: %d/%d checks passed" % (len(CHECKS), len(CHECKS)))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except AssertionError as err:
        print("G4 FAILED: %s" % err, file=sys.stderr)
        sys.exit(1)
    except Exception as err:
        print("G4 ERROR: %r" % (err,), file=sys.stderr)
        sys.exit(1)
