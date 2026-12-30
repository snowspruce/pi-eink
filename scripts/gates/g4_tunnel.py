#!/usr/bin/env python3
"""G4: machine checks through the production reverse tunnel / TLS edge."""

import base64
import hashlib
import http.client
import json
import os
import ssl
import sys
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "gates"))
from e2ee_client import E2EEGateClient  # noqa: E402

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

    # E2EE through the public edge: public key is served, and an encrypted RPC
    # round-trip succeeds while the edge only sees /api/v1/e2ee/rpc ciphertext.
    gate = E2EEGateClient("https://%s" % BASE_HOST, timeout=20)
    info_status, info, _info_raw = gate.info()
    check("tunnel /api/v1/e2ee/info 200 enabled",
          info_status == 200 and isinstance(info, dict) and info.get("enabled") is True
          and info.get("protocol") == "Noise_NK_25519_ChaChaPoly_SHA256"
          and info.get("prologue") == "pi-eink-e2ee/v1", (info_status, info))
    pub = base64.b64decode(info.get("publicKey") or "")
    check("tunnel e2ee fingerprint matches public key",
          len(pub) == 32
          and info.get("fingerprint") == "sha256:" + hashlib.sha256(pub).hexdigest(),
          info.get("fingerprint"))
    hs_status, hs = gate.handshake()
    check("tunnel e2ee handshake 200",
          hs_status == 200 and len(str(hs.get("sid", ""))) == 32
          and hs.get("ack") == {"v": 1, "ok": True}, (hs_status, hs))
    outer, inner, _ih, body, _frames, raw = gate.rpc("GET", "/api/v1/me", token=token)
    rpc_me = json.loads(body.decode("utf-8")) if body else None
    check("tunnel e2ee rpc /me 200 full",
          outer == 200 and inner == 200 and isinstance(rpc_me, dict)
          and rpc_me.get("caps") == "full" and rpc_me.get("version") == "1"
          and token.encode() not in raw, (outer, inner, rpc_me))

    # Production default is strict E2EE: plaintext /api/v1 business endpoints must
    # be rejected at the edge (only health / e2ee/* are public).
    status, _h, _raw, plain_me = request("/api/v1/me", token=token)
    check("tunnel plaintext /api/v1/me rejected 426",
          status == 426 and plain_me == {"error": "e2ee_required"}, (status, plain_me))

    def rpc_json(method, path, body=None):
        outer, inner, _ih, data, _frames, _raw = gate.rpc(
            method, path, token=token, body=body or b"")
        parsed = None
        if data:
            try:
                parsed = json.loads(data.decode("utf-8"))
            except Exception:
                parsed = None
        return outer, inner, parsed

    outer, inner, projects = rpc_json("GET", "/api/v1/projects")
    check("tunnel e2ee rpc /projects 200",
          outer == 200 and inner == 200 and isinstance(projects, dict)
          and isinstance(projects.get("projects"), list), (outer, inner, projects))
    outer, inner, sessions = rpc_json("GET", "/api/v1/sessions")
    rows = sessions.get("sessions", []) if isinstance(sessions, dict) else []
    check("tunnel e2ee rpc /sessions 200 non-empty",
          outer == 200 and inner == 200 and len(rows) > 0, (outer, inner, len(rows)))
    sid = ""
    live = [s for s in rows if s.get("live")]
    if live:
        sid = str(live[0].get("id") or "")
    if not sid:
        sid = str(rows[0].get("id") or "")
    check("picked a session id", bool(sid))

    outer, inner, snap = rpc_json(
        "GET", "/api/v1/sessions/%s/snapshot?limit=2" % urllib.parse.quote(sid, safe=""))
    check("tunnel e2ee rpc snapshot 200 schema",
          outer == 200 and inner == 200 and isinstance(snap, dict)
          and {"session", "messages", "runtime", "cards", "cursor"}.issubset(snap.keys())
          and isinstance(snap.get("messages"), list),
          (outer, inner, list(snap.keys()) if isinstance(snap, dict) else snap))

    # E2EE SSE through nginx /api/ + tunnel: outer is an octet-stream of encrypted
    # frames; decrypt data frames back to SSE text and require the first snapshot.
    conn = None
    try:
        conn, res = gate.start_rpc_stream(
            "GET",
            "/api/v1/sessions/%s/events?limit=1" % urllib.parse.quote(sid, safe=""),
            token=token,
            headers={"Accept": "text/event-stream"},
            timeout=30,
        )
        check("tunnel e2ee SSE outer 200 octet-stream",
              res.status == 200
              and (res.getheader("Content-Type") or "").startswith("application/octet-stream"),
              (res.status, res.getheader("Content-Type")))
        sse_bytes = b""
        event, ident, data_lines = None, None, []
        found = False
        for frame in gate.iter_frames(res):
            kind = frame.get("kind")
            if kind == "head":
                headers = frame.get("headers") or {}
                check("tunnel e2ee SSE inner 200 text/event-stream",
                      frame.get("status") == 200
                      and str(headers.get("Content-Type", "")).startswith("text/event-stream"),
                      frame)
            elif kind == "data":
                sse_bytes += base64.b64decode(frame.get("b64", ""))
                while b"\n\n" in sse_bytes:
                    block, sse_bytes = sse_bytes.split(b"\n\n", 1)
                    ev, eid, lines = None, None, []
                    for raw_line in block.split(b"\n"):
                        text = raw_line.decode("utf-8", "replace").rstrip("\r")
                        if text.startswith("event:"):
                            ev = text[6:].strip()
                        elif text.startswith("id:"):
                            eid = text[3:].strip()
                        elif text.startswith("data:"):
                            lines.append(text[5:].lstrip())
                    if ev == "snapshot":
                        event, ident, data_lines = ev, eid, lines
                        found = True
                        break
                if found:
                    break
        first = None
        if data_lines:
            try:
                first = json.loads("\n".join(data_lines))
            except Exception:
                first = None
        check("tunnel e2ee SSE snapshot frame",
              found and event == "snapshot" and bool(ident)
              and isinstance(first, dict) and "session" in first and "messages" in first,
              (event, ident, type(first).__name__))
    finally:
        if conn is not None:
            conn.close()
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
