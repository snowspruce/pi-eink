#!/usr/bin/env python3
"""Gate-side client for `/api/v1` E2EE (Noise NK initiator over HTTP/1.1).

Used by G1 (fixture viewer) and G4 (production tunnel) to prove the public wire
contract from outside the viewer process. Mirrors docs/E2EE.md §4; the protocol
crypto module is `viewer/e2ee.py` (same implementation the server uses) and the
standard Noise NK vector is covered separately by viewer/test_e2ee.py and
PiKitTests.NoiseNKTests.
"""

import base64
import http.client
import json
import os
import secrets
import struct
import sys
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "viewer"))
import e2ee  # noqa: E402

REQUEST_AAD = b"pi-eink-e2ee/v1 request:"
RESPONSE_AAD = b"pi-eink-e2ee/v1 response:"


class E2EEGateClient:
    def __init__(self, base_url: str, timeout: float = 10):
        parsed = urllib.parse.urlsplit(base_url)
        if parsed.scheme not in ("http", "https"):
            raise ValueError("unsupported scheme: %r" % (parsed.scheme,))
        self.base_url = base_url.rstrip("/")
        self.scheme = parsed.scheme
        self.host = parsed.hostname
        self.port = parsed.port
        self.timeout = timeout
        self.sid = None
        self.k1 = None
        self.k2 = None
        self.server_public = None

    # ------------------------------------------------------------ raw HTTP

    def raw_request(self, path, method="GET", body=None, headers=None, timeout=None):
        cls = http.client.HTTPSConnection if self.scheme == "https" else http.client.HTTPConnection
        conn = cls(self.host, self.port, timeout=timeout or self.timeout)
        hdrs = {"User-Agent": "NativeGate/1.0"}
        if headers:
            hdrs.update(headers)
        try:
            conn.request(method, path, body=body, headers=hdrs)
            res = conn.getresponse()
            raw = res.read()
            out_headers = {k.lower(): v for k, v in res.getheaders()}
            status = res.status
        finally:
            conn.close()
        return status, out_headers, raw

    # ------------------------------------------------------------ endpoints

    def info(self):
        status, _headers, raw = self.raw_request("/api/v1/e2ee/info")
        try:
            payload = json.loads(raw.decode("utf-8"))
        except Exception:
            payload = None
        return status, payload, raw

    def handshake(self, ts=None, rid=None, client_ephemeral=None, remote_static=None):
        status, info, raw = self.info()
        if status != 200 or not isinstance(info, dict):
            return status, {"error": "info_failed", "raw": raw[:120].decode("utf-8", "replace")}
        if not info.get("enabled"):
            return 503, {"error": "not_enabled"}
        server_pub = base64.b64decode(info.get("publicKey") or "")
        rs = server_pub if remote_static is None else remote_static
        noise = e2ee.NoiseNK(rs)
        payload = json.dumps({
            "v": 1,
            "ts": int(time.time()) if ts is None else ts,
            "rid": rid or secrets.token_hex(16),
        }).encode("utf-8")
        msg1 = noise.write_message1(payload, ephemeral=client_ephemeral)
        status, headers, raw = self.raw_request(
            "/api/v1/e2ee/handshake",
            method="POST",
            body=msg1,
            headers={"Content-Type": "application/octet-stream"},
        )
        if status != 200:
            try:
                return status, json.loads(raw.decode("utf-8"))
            except Exception:
                return status, {"error": "bad_handshake_response"}
        sid = headers.get("x-pi-e2ee-session", "")
        ack = json.loads(noise.read_message2(raw).decode("utf-8"))
        k1, k2 = noise.split()
        self.sid = sid
        self.k1, self.k2 = k1, k2
        self.server_public = server_pub
        return 200, {"sid": sid, "ack": ack, "enabled": True}

    def envelope(self, method, path, token=None, body=b"", headers=None, rid=None, ts=None):
        hdrs = dict(headers or {})
        if token:
            hdrs["Authorization"] = "Bearer " + token
        if isinstance(body, (dict, list)):
            body = json.dumps(body, ensure_ascii=False).encode("utf-8")
        elif isinstance(body, str):
            body = body.encode("utf-8")
        return {
            "v": 1,
            "ts": int(time.time()) if ts is None else ts,
            "rid": rid or secrets.token_hex(16),
            "method": method,
            "path": path,
            "headers": hdrs,
            "body": base64.b64encode(body or b"").decode("ascii"),
        }

    def seal(self, envelope, sid=None):
        sid = self.sid if sid is None else sid
        nonce = os.urandom(12)
        aad = REQUEST_AAD + sid.encode("ascii")
        return nonce + e2ee.seal(
            self.k1, nonce, json.dumps(envelope, ensure_ascii=False).encode("utf-8"), aad
        )

    def rpc_raw(self, sealed, sid=None):
        return self.raw_request(
            "/api/v1/e2ee/rpc",
            method="POST",
            body=sealed,
            headers={
                "X-Pi-E2EE-Session": self.sid if sid is None else sid,
                "Content-Type": "application/octet-stream",
            },
        )

    def decode(self, raw, sid=None):
        sid = self.sid if sid is None else sid
        frames = []
        offset = 0
        index = 0
        while offset < len(raw):
            if offset + 4 > len(raw):
                raise ValueError("truncated frame header")
            length = struct.unpack(">I", raw[offset:offset + 4])[0]
            offset += 4
            if length < 28 or offset + length > len(raw):
                raise ValueError("invalid frame length")
            frame = raw[offset:offset + length]
            offset += length
            aad = RESPONSE_AAD + ("%s:%d" % (sid, index)).encode("ascii")
            plain = e2ee.open_sealed(self.k2, frame[:12], frame[12:], aad)
            frames.append(json.loads(plain.decode("utf-8")))
            index += 1
        head = frames[0] if frames else {}
        body = b"".join(
            base64.b64decode(f.get("b64", "")) for f in frames if f.get("kind") == "data"
        )
        return head.get("status"), head.get("headers") or {}, body, frames

    def start_rpc_stream(self, method, path, token=None, headers=None, timeout=None):
        """Open an encrypted RPC stream; caller reads frames via iter_frames()."""
        env = self.envelope(method, path, token=token, headers=headers)
        sealed = self.seal(env)
        cls = http.client.HTTPSConnection if self.scheme == "https" else http.client.HTTPConnection
        conn = cls(self.host, self.port, timeout=timeout or self.timeout)
        conn.request(
            "POST",
            "/api/v1/e2ee/rpc",
            body=sealed,
            headers={
                "User-Agent": "NativeGate/1.0",
                "X-Pi-E2EE-Session": self.sid,
                "Content-Type": "application/octet-stream",
                "Accept": "application/octet-stream",
            },
        )
        return conn, conn.getresponse()

    def iter_frames(self, response, sid=None):
        sid = self.sid if sid is None else sid
        index = 0
        while True:
            header = response.read(4)
            if len(header) < 4:
                if header:
                    raise ValueError("truncated frame header")
                return
            length = struct.unpack(">I", header)[0]
            if length < 28 or length > 1024 * 1024:
                raise ValueError("invalid frame length")
            frame = response.read(length)
            if len(frame) < length:
                raise ValueError("truncated frame")
            aad = RESPONSE_AAD + ("%s:%d" % (sid, index)).encode("ascii")
            plain = e2ee.open_sealed(self.k2, frame[:12], frame[12:], aad)
            index += 1
            yield json.loads(plain.decode("utf-8"))

    def rpc(self, method, path, token=None, body=b"", headers=None, rid=None, ts=None):
        env = self.envelope(method, path, token=token, body=body, headers=headers, rid=rid, ts=ts)
        outer_status, _headers, raw = self.rpc_raw(self.seal(env))
        if outer_status != 200:
            try:
                err = json.loads(raw.decode("utf-8"))
            except Exception:
                err = None
            return outer_status, None, {}, raw, None, err
        inner_status, inner_headers, inner_body, frames = self.decode(raw)
        return outer_status, inner_status, inner_headers, inner_body, frames, raw
