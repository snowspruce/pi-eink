"""E2EE（/api/v1 端到端加密）测试：覆盖 docs/E2EE.md §7。

复用 test_server 的临时 HOME + test_api 的 Viewer/api_request 模式，驱动真实
server.Handler。密钥/会话/重放/限流都是进程内状态，每个用例先 reset_for_tests()。
"""

import base64
import contextlib
import http.client
import io
import json
import os
import pathlib
import re
import secrets
import stat
import struct
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock
from urllib.parse import parse_qs

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import e2ee  # noqa: E402
import pairing  # noqa: E402
import test_server as base  # noqa: E402  (sets the temp HOME before server.py loads)
from cryptography.exceptions import (
    InvalidTag,  # noqa: E402  (pydeps sys.path set by e2ee)
)
from test_api import PNG_B64, Viewer, api_request  # noqa: E402

server = base.server
TOKEN = "a" * 32
VECTOR_FILE = pathlib.Path(__file__).resolve().parent / "testdata" / "noise_nk_vector.json"
VECTOR = json.loads(VECTOR_FILE.read_text(encoding="utf-8"))
BIG_PNG = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 1200  # ~307 KiB → 2 个 data 帧
SID = "dddd1111-2222-3333-4444-555566667777"
SID_SSE = "dddd1111-2222-3333-4444-555566668888"


def write_session(sid, rows):
    path = server.SESSIONS / "--e2ee-test--" / (sid + ".jsonl")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(json.dumps(row) for row in rows) + "\n")
    server.clear_rows_cache()
    server.SESSION_META_CACHE.clear()
    server.api.clear_api_caches()
    return path


def cleanup_session(path):
    try:
        path.unlink()
    except FileNotFoundError:
        pass
    try:
        path.parent.rmdir()
    except OSError:
        pass
    server.clear_rows_cache()
    server.SESSION_META_CACHE.clear()
    server.api.clear_api_caches()


class Client:
    """测试用 Noise NK initiator + RPC 客户端。"""

    def __init__(self, port, server_pub, token=TOKEN):
        self.port = port
        self.server_pub = server_pub
        self.token = token
        self.sid = None
        self.k1 = None
        self.k2 = None
        self.ack = None

    @classmethod
    def connect(cls, port, token=TOKEN):
        status, data, _h = api_request(port, "/api/v1/e2ee/info")
        assert status == 200, data[:200]
        info = json.loads(data)
        pub = base64.b64decode(info["publicKey"])
        client = cls(port, pub, token=token)
        status, _d, _h = client.handshake()
        assert status == 200, status
        return client

    def handshake(self, rid=None, ts=None, prologue=None, ephemeral=None,
                  remote_static=None, version=1):
        rs = self.server_pub if remote_static is None else remote_static
        noise = e2ee.NoiseNK(rs, prologue=prologue or e2ee.PROLOGUE)
        payload = json.dumps({
            "v": version,
            "ts": int(time.time()) if ts is None else ts,
            "rid": rid or secrets.token_hex(16),
        }).encode("utf-8")
        msg1 = noise.write_message1(payload, ephemeral=ephemeral)
        status, data, headers = api_request(
            self.port, "/api/v1/e2ee/handshake", "POST", body=msg1,
            headers={"Content-Type": "application/octet-stream"})
        if status == 200:
            self.sid = headers.get("X-Pi-E2EE-Session")
            self.ack = json.loads(noise.read_message2(data).decode("utf-8"))
            self.k1, self.k2 = noise.split()
        return status, data, headers

    def build(self, method, path, body=b"", token=None, headers=None, rid=None,
              ts=None, v=1, env_over=None):
        if token is None:
            token = self.token
        hdrs = {}
        if token:
            hdrs["Authorization"] = "Bearer " + token
        if headers:
            hdrs.update(headers)
        if isinstance(body, (dict, list)):
            body = json.dumps(body, ensure_ascii=False).encode("utf-8")
        if isinstance(body, str):
            body = body.encode("utf-8")
        env = {
            "v": v,
            "ts": int(time.time()) if ts is None else ts,
            "rid": rid or secrets.token_hex(16),
            "method": method,
            "path": path,
            "headers": hdrs,
            "body": base64.b64encode(body or b"").decode("ascii"),
        }
        if env_over:
            env.update(env_over)
        return env

    def seal_body(self, env, sid=None):
        sid = self.sid if sid is None else sid
        plain = json.dumps(env, ensure_ascii=False).encode("utf-8")
        nonce = os.urandom(12)
        aad = e2ee.REQUEST_AAD_PREFIX + sid.encode("ascii")
        return nonce + e2ee.seal(self.k1, nonce, plain, aad)

    def post_rpc(self, raw, sid=None):
        sid = self.sid if sid is None else sid
        return api_request(
            self.port, "/api/v1/e2ee/rpc", "POST", body=raw,
            headers={"X-Pi-E2EE-Session": sid,
                     "Content-Type": "application/octet-stream"})

    def frames_of(self, raw, sid=None, k2=None):
        sid = self.sid if sid is None else sid
        key = self.k2 if k2 is None else k2
        frames = []
        offset = 0
        index = 0
        while offset < len(raw):
            if len(raw) - offset < 4:
                raise AssertionError("truncated frame header")
            (length,) = struct.unpack(">I", raw[offset:offset + 4])
            offset += 4
            if not 12 <= length <= e2ee.MAX_FRAME_LEN:
                raise AssertionError("bad frame length %d" % length)
            nonce = raw[offset:offset + 12]
            ct = raw[offset + 12:offset + length]
            offset += length
            aad = (e2ee.RESPONSE_AAD_PREFIX + sid.encode("ascii")
                   + b":" + str(index).encode("ascii"))
            plain = e2ee.open_sealed(key, nonce, ct, aad)
            frames.append(json.loads(plain.decode("utf-8")))
            index += 1
        return frames

    def rpc(self, method, path, **kw):
        env = self.build(method, path, **kw)
        status, raw, _h = self.post_rpc(self.seal_body(env))
        if status != 200:
            return status, json.loads(raw).get("error"), raw
        frames = self.frames_of(raw)
        head = frames[0]
        body = b"".join(
            base64.b64decode(f["b64"]) for f in frames if f.get("kind") == "data")
        return status, head["status"], {"head": head, "frames": frames, "body": body}

    def error_of(self, env, sid=None, seal_sid=None, mutate=None):
        raw = self.seal_body(env, sid=seal_sid)
        if mutate is not None:
            raw = mutate(raw)
        status, data, _h = self.post_rpc(raw, sid=sid)
        return status, json.loads(data).get("error")


# ---------------------------------------------------------------- 密码学向量


class NoiseVectorTest(unittest.TestCase):
    """Noise NK 官方向量（cacophony / noise-c）逐字节验证 + 原语测试。"""

    def test_golden_vector_byte_exact(self):
        vec = VECTOR
        rs = bytes.fromhex(vec["init_remote_static"])
        init = e2ee.NoiseNK(rs, prologue=bytes.fromhex(vec["init_prologue"]))
        msg1 = init.write_message1(
            bytes.fromhex(vec["messages"][0]["payload"]),
            ephemeral=bytes.fromhex(vec["init_ephemeral"]))
        self.assertEqual(msg1, bytes.fromhex(vec["messages"][0]["ciphertext"]))

        resp = e2ee.NoiseNK(rs, prologue=bytes.fromhex(vec["resp_prologue"]))
        plain1 = resp.read_message1(
            bytes.fromhex(vec["messages"][0]["ciphertext"]),
            bytes.fromhex(vec["resp_static"]))
        self.assertEqual(plain1, bytes.fromhex(vec["messages"][0]["payload"]))

        msg2 = resp.write_message2(
            bytes.fromhex(vec["resp_static"]),
            bytes.fromhex(vec["messages"][1]["payload"]),
            ephemeral=bytes.fromhex(vec["resp_ephemeral"]))
        self.assertEqual(msg2, bytes.fromhex(vec["messages"][1]["ciphertext"]))

        plain2 = init.read_message2(bytes.fromhex(vec["messages"][1]["ciphertext"]))
        self.assertEqual(plain2, bytes.fromhex(vec["messages"][1]["payload"]))

        k1, k2 = init.split()
        self.assertEqual((k1, k2), resp.split())
        for index, key, counter in ((2, k1, 0), (3, k2, 0), (4, k1, 1), (5, k2, 1)):
            item = vec["messages"][index]
            nonce = b"\x00" * 4 + struct.pack("<Q", counter)
            sealed = e2ee.seal(key, nonce, bytes.fromhex(item["payload"]), b"")
            self.assertEqual(sealed, bytes.fromhex(item["ciphertext"]),
                             "transport message %d" % index)

    def test_contract_prologue_is_default(self):
        rs = e2ee._x25519_pub(os.urandom(32))
        a = e2ee.NoiseNK(rs)
        b = e2ee.NoiseNK(rs, prologue=b"pi-eink-e2ee/v1")
        eph = os.urandom(32)
        self.assertEqual(a.write_message1(b"hi", ephemeral=eph),
                         b.write_message1(b"hi", ephemeral=eph))

    def test_wrong_prologue_or_static_key_fails(self):
        server_priv = os.urandom(32)
        server_pub = e2ee._x25519_pub(server_priv)
        init = e2ee.NoiseNK(server_pub, prologue=b"pi-eink-e2ee/v1")
        msg1 = init.write_message1(b"payload")
        wrong_prologue = e2ee.NoiseNK(server_pub, prologue=b"other/v1")
        with self.assertRaises(e2ee.NoiseError):
            wrong_prologue.read_message1(msg1, server_priv)
        wrong_key = e2ee._x25519_pub(os.urandom(32))
        init_bad = e2ee.NoiseNK(wrong_key)
        msg1_bad = init_bad.write_message1(b"payload")
        good = e2ee.NoiseNK(server_pub)
        with self.assertRaises(e2ee.NoiseError):
            good.read_message1(msg1_bad, server_priv)

    def test_handshake_roundtrip_and_split_keys(self):
        server_priv = os.urandom(32)
        server_pub = e2ee._x25519_pub(server_priv)
        init = e2ee.NoiseNK(server_pub)
        resp = e2ee.NoiseNK(server_pub)
        msg1 = init.write_message1(json.dumps({"v": 1}).encode("utf-8"))
        self.assertEqual(resp.read_message1(msg1, server_priv),
                         json.dumps({"v": 1}).encode("utf-8"))
        msg2 = resp.write_message2(server_priv, b'{"v":1,"ok":true}')
        self.assertEqual(init.read_message2(msg2), b'{"v":1,"ok":true}')
        self.assertEqual(init.split(), resp.split())
        self.assertNotEqual(init.split()[0], init.split()[1])

    def test_transport_seal_binds_aad_nonce_and_key(self):
        key = os.urandom(32)
        other = os.urandom(32)
        nonce = os.urandom(12)
        aad = b"pi-eink-e2ee/v1 request:abc"
        ct = e2ee.seal(key, nonce, b"hello", aad)
        self.assertEqual(e2ee.open_sealed(key, nonce, ct, aad), b"hello")
        with self.assertRaises(InvalidTag):
            e2ee.open_sealed(key, nonce, ct, aad + b"x")
        with self.assertRaises(InvalidTag):
            e2ee.open_sealed(other, nonce, ct, aad)
        with self.assertRaises(InvalidTag):
            e2ee.open_sealed(key, os.urandom(12), ct, aad)
        tampered = bytearray(ct)
        tampered[0] ^= 0x01
        with self.assertRaises(InvalidTag):
            e2ee.open_sealed(key, nonce, bytes(tampered), aad)

    def test_fingerprint_and_encodings(self):
        pub = os.urandom(32)
        fp = e2ee.fingerprint(pub)
        self.assertRegex(fp, r"^sha256:[0-9a-f]{64}$")
        self.assertEqual(len(e2ee.b64_std(pub)), 44)
        self.assertTrue(e2ee.b64_std(pub).endswith("="))
        self.assertEqual(len(e2ee.b64url(pub)), 43)
        self.assertNotIn("=", e2ee.b64url(pub))
        self.assertEqual(base64.urlsafe_b64decode(e2ee.b64url(pub) + "="), pub)

    def test_protocol_constants(self):
        self.assertEqual(e2ee.PROTOCOL, "Noise_NK_25519_ChaChaPoly_SHA256")
        self.assertEqual(e2ee.PROLOGUE, b"pi-eink-e2ee/v1")
        self.assertEqual(e2ee.TIME_WINDOW, 300)
        self.assertEqual(e2ee.HANDSHAKE_REPLAY_TTL, 600)
        self.assertEqual(e2ee.HANDSHAKE_REPLAY_MAX, 8192)
        self.assertEqual(e2ee.HANDSHAKE_RATE_WINDOW, 600)
        self.assertEqual(e2ee.HANDSHAKE_RATE_MAX, 60)
        self.assertEqual(e2ee.SESSION_IDLE, 2 * 3600)
        self.assertEqual(e2ee.SESSION_ABSOLUTE, 24 * 3600)
        self.assertEqual(e2ee.PAIR_TOKEN_TTL, 60 * 60)
        self.assertEqual(e2ee.SESSION_MAX, 256)
        self.assertEqual(e2ee.RID_TTL, 600)
        self.assertEqual(e2ee.MAX_HANDSHAKE_BODY, 1024)
        self.assertEqual(e2ee.MAX_RPC_BODY, 16 * 1024 * 1024)
        self.assertEqual(e2ee.MAX_FRAME_LEN, 1024 * 1024)
        self.assertEqual(e2ee.MAX_DATA_CHUNK, 256 * 1024)
        self.assertEqual(e2ee.MAX_HEADERS_LEN, 8 * 1024)


# ------------------------------------------------------------- 静态密钥文件


class KeypairFileTest(unittest.TestCase):
    def setUp(self):
        e2ee.reset_for_tests()
        self.tmp = pathlib.Path(self._tmpdir())
        self.addCleanup(lambda: __import__("shutil").rmtree(self.tmp, ignore_errors=True))
        (self.tmp / "token").write_text(TOKEN)
        self.patch = mock.patch.object(server, "TOKEN_FILE", self.tmp / "token")
        self.patch.start()
        self.addCleanup(self.patch.stop)
        self.path = self.tmp / "daemon-keypair.json"

    @staticmethod
    def _tmpdir():
        import tempfile

        return tempfile.mkdtemp(prefix="pi-eink-keypair-test-")

    def capture(self, fn, *args, **kwargs):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            result = fn(*args, **kwargs)
        return result, buf.getvalue()

    def test_keypair_file_is_0600_standard_base64_and_v1(self):
        keypair, out = self.capture(e2ee.ensure_keypair, server)
        self.assertIsNotNone(keypair)
        self.assertEqual(e2ee.keypair_path(server), self.path)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        raw = json.loads(self.path.read_text(encoding="utf-8"))
        self.assertEqual(raw["v"], 1)
        pub = base64.b64decode(raw["publicKeyB64"])
        secret = base64.b64decode(raw["secretKeyB64"])
        self.assertEqual(len(pub), 32)
        self.assertEqual(len(secret), 32)
        self.assertEqual(e2ee.b64_std(pub), raw["publicKeyB64"])
        self.assertEqual(e2ee.b64_std(secret), raw["secretKeyB64"])
        self.assertEqual(e2ee._x25519_pub(secret), pub)
        self.assertEqual(keypair["public"], pub)
        self.assertEqual(keypair["fingerprint"], e2ee.fingerprint(pub))
        self.assertEqual(out, "")
        self.assertNotIn(raw["secretKeyB64"], out)

    def test_keypair_is_not_overwritten_across_restart(self):
        first, _out = self.capture(e2ee.ensure_keypair, server)
        raw_before = self.path.read_text(encoding="utf-8")
        e2ee.reset_for_tests()
        second, _out = self.capture(e2ee.ensure_keypair, server)
        self.assertEqual(first["public"], second["public"])
        self.assertEqual(first["secret"], second["secret"])
        self.assertEqual(self.path.read_text(encoding="utf-8"), raw_before)

    def test_corrupt_keypair_is_regenerated_with_warning_no_secret_log(self):
        self.path.write_text("{not json", encoding="utf-8")
        keypair, out = self.capture(e2ee.ensure_keypair, server)
        self.assertIsNotNone(keypair)
        self.assertIn("损坏", out)
        self.assertNotIn(e2ee.b64_std(keypair["secret"]), out)
        self.assertNotIn(TOKEN, out)
        again = e2ee._read_keypair_file(self.path)
        self.assertEqual(again["public"], keypair["public"])

    def test_corrupt_keypair_with_wrong_public_part_is_regenerated(self):
        keypair, _out = self.capture(e2ee.ensure_keypair, server)
        raw = json.loads(self.path.read_text(encoding="utf-8"))
        raw["publicKeyB64"] = e2ee.b64_std(e2ee._x25519_pub(os.urandom(32)))
        self.path.write_text(json.dumps(raw), encoding="utf-8")
        fresh, out = self.capture(e2ee.ensure_keypair, server)
        self.assertNotEqual(fresh["public"], keypair["public"])
        self.assertIn("损坏", out)

    def test_permissive_permissions_are_tightened_with_warning(self):
        keypair, _out = self.capture(e2ee.ensure_keypair, server)
        os.chmod(self.path, 0o644)
        same, out = self.capture(e2ee.ensure_keypair, server)
        self.assertEqual(same["public"], keypair["public"])
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        self.assertIn("0600", out)

    def test_atomic_write_tmp_name_has_pid_and_uses_replace(self):
        seen = {}
        real_replace = os.replace

        def fake_replace(src, dst):
            seen["src"] = str(src)
            seen["dst"] = str(dst)
            return real_replace(src, dst)

        with mock.patch.object(os, "replace", side_effect=fake_replace):
            e2ee._atomic_write_0600(self.path, b"payload")
        self.assertIn(str(os.getpid()), seen["src"])
        self.assertTrue(seen["src"].endswith(".tmp"))
        self.assertEqual(seen["dst"], str(self.path))
        self.assertEqual(self.path.read_text(encoding="utf-8"), "payload")
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        leftovers = list(self.tmp.glob("daemon-keypair.json.*.tmp"))
        self.assertEqual(leftovers, [])

    def test_atomic_write_failure_cleans_tmp_and_keeps_target(self):
        self.path.write_text("keep", encoding="utf-8")
        with mock.patch.object(os, "fsync", side_effect=OSError("disk full")), \
                self.assertRaises(OSError):
            e2ee._atomic_write_0600(self.path, b"new")
        self.assertEqual(self.path.read_text(encoding="utf-8"), "keep")
        self.assertEqual(list(self.tmp.glob("daemon-keypair.json.*.tmp")), [])

    def test_startup_creates_keypair_and_logs_no_secret_or_token(self):
        ok, out = self.capture(e2ee.startup, server)
        self.assertTrue(ok)
        keypair = e2ee._read_keypair_file(self.path)
        self.assertIsNotNone(keypair)
        self.assertNotIn(e2ee.b64_std(keypair["secret"]), out)
        self.assertNotIn(TOKEN, out)
        info, out2 = self.capture(e2ee.info, server)
        self.assertTrue(info["enabled"])
        self.assertEqual(info["publicKey"], e2ee.b64_std(keypair["public"]))
        self.assertNotIn(e2ee.b64_std(keypair["secret"]), out2)
        self.assertNotIn(TOKEN, out2)

    def test_startup_and_required_gate_when_crypto_missing(self):
        with mock.patch.object(e2ee, "available", return_value=False):
            ok, out = self.capture(e2ee.startup, server)
            self.assertFalse(ok)
            self.assertEqual(out, "")
            info, _out = self.capture(e2ee.info, server)
            self.assertFalse(info["enabled"])
            self.assertEqual(info["publicKey"], "")
            self.assertEqual(info["fingerprint"], "")
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("EINK_E2EE_LEGACY_PLAINTEXT", None)
                with contextlib.redirect_stdout(io.StringIO()), \
                        self.assertRaises(SystemExit) as ctx:
                    server.startup_e2ee()
                self.assertNotEqual(ctx.exception.code, 0)
            with mock.patch.dict(os.environ, {"EINK_E2EE_LEGACY_PLAINTEXT": "1"}):
                buf = io.StringIO()
                with contextlib.redirect_stdout(buf):
                    server.startup_e2ee()
                self.assertIn("e2ee disabled", buf.getvalue())

    def test_real_import_error_fails_closed(self):
        """真实 ImportError（cryptography 不可导入）下 enabled=false，不崩溃、不降级。"""
        code = (
            "import sys\n"
            "sys.modules['cryptography'] = None\n"
            "import e2ee\n"
            "assert not e2ee.available()\n"
            "info = e2ee.info(None)\n"
            "assert info['enabled'] is False and info['publicKey'] == ''\n"
            "assert info['fingerprint'] == ''\n"
        )
        proc = subprocess.run(  # noqa: S603 - fixed argv, python -c 字面量
            [sys.executable, "-c", code],
            cwd=str(pathlib.Path(__file__).resolve().parent),
            capture_output=True, text=True, timeout=20, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_e2ee_required_by_default_and_legacy_env_truthiness(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("EINK_E2EE_LEGACY_PLAINTEXT", None)
            self.assertTrue(e2ee.required())
            self.assertFalse(e2ee.legacy_plaintext_allowed())
        for value in ("1", "true", "TRUE", "yes", "On"):
            with mock.patch.dict(os.environ, {"EINK_E2EE_LEGACY_PLAINTEXT": value}):
                self.assertFalse(e2ee.required(), value)
                self.assertTrue(e2ee.legacy_plaintext_allowed(), value)
        for value in ("", "0", "false", "no", "off"):
            with mock.patch.dict(os.environ, {"EINK_E2EE_LEGACY_PLAINTEXT": value}):
                self.assertTrue(e2ee.required(), value)


# ---------------------------------------------------------------- HTTP 全链路


class PairTokenTest(unittest.TestCase):
    """一次性配对令牌：15min TTL、只存 sha256、0600、单次消费、不泄露 master token。"""

    def setUp(self):
        path = e2ee.pair_token_path(server)
        try:
            path.unlink()
        except FileNotFoundError:
            pass

    def test_issue_consume_one_time_hashed_0600(self):
        path = e2ee.pair_token_path(server)
        token = e2ee.issue_pairing_token(server)
        self.assertNotEqual(token, TOKEN)
        self.assertEqual(len(token), 43)
        raw = path.read_text(encoding="utf-8")
        self.assertNotIn(token, raw)
        self.assertNotIn(TOKEN, raw)
        self.assertIn(e2ee._pair_token_digest(token), raw)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertTrue(e2ee.consume_pairing_token(server, token))
        self.assertFalse(e2ee.consume_pairing_token(server, token))
        self.assertFalse(e2ee.consume_pairing_token(server, ""))
        self.assertFalse(e2ee.consume_pairing_token(server, token + "x"))
        self.assertFalse(e2ee.consume_pairing_token(server, None))

    def test_expired_and_cap(self):
        now = 1000.0
        short = e2ee.issue_pairing_token(server, ttl=1, now=now)
        self.assertFalse(e2ee.consume_pairing_token(server, short, now=now + 2))
        self.assertTrue(e2ee.consume_pairing_token(server, short, now=now + 0.5))
        for _ in range(e2ee.PAIR_TOKEN_MAX + 5):
            e2ee.issue_pairing_token(server, ttl=60, now=now)
        entries = e2ee._pair_tokens_locked(e2ee.pair_token_path(server), now)
        self.assertEqual(len(entries), e2ee.PAIR_TOKEN_MAX)


class E2eeHttpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        cls.patch_live = mock.patch.object(server, "live_bridges", dict)
        cls.patch_live.start()
        rows = [
            {"type": "session", "id": SID, "cwd": "/tmp/e2ee-demo"},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hello"}]}},
            {"type": "message", "id": "m4", "timestamp": 1700000004000,
             "message": {"role": "user", "content": [
                 {"type": "text", "text": "look"},
                 {"type": "image", "data": PNG_B64, "mimeType": "image/png"},
                 {"type": "image", "data": base64.b64encode(BIG_PNG).decode("ascii"),
                  "mimeType": "image/png"},
             ]}},
        ]
        cls.path = write_session(SID, rows)
        cls.sse_path = write_session(SID_SSE, [
            {"type": "session", "id": SID_SSE, "cwd": "/tmp/e2ee-sse"},
            {"type": "message", "id": "s1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "one"}]}},
        ])

    @classmethod
    def tearDownClass(cls):
        cls.patch_live.stop()
        cleanup_session(cls.path)
        cleanup_session(cls.sse_path)
        cls.viewer.close()

    def setUp(self):
        e2ee.reset_for_tests()
        server.api._PAIR_FAILS.clear()
        os.environ["EINK_E2EE_LEGACY_PLAINTEXT"] = "1"
        e2ee.ensure_keypair(server)

    def tearDown(self):
        e2ee.reset_for_tests()
        os.environ["EINK_E2EE_LEGACY_PLAINTEXT"] = "1"

    # ---- info / 缺库

    def test_info_plaintext_contract(self):
        status, data, headers = api_request(self.viewer.port, "/api/v1/e2ee/info")
        self.assertEqual(status, 200, data[:200])
        self.assertIn("application/json", headers.get("Content-Type", ""))
        info = json.loads(data)
        self.assertEqual(info["version"], 1)
        self.assertTrue(info["enabled"])
        self.assertFalse(info["required"])
        self.assertEqual(info["protocol"], "Noise_NK_25519_ChaChaPoly_SHA256")
        self.assertEqual(info["prologue"], "pi-eink-e2ee/v1")
        self.assertEqual(len(info["publicKey"]), 44)
        pub = base64.b64decode(info["publicKey"])
        self.assertEqual(e2ee.b64_std(pub), info["publicKey"])
        self.assertEqual(info["fingerprint"], e2ee.fingerprint(pub))
        self.assertRegex(info["fingerprint"], r"^sha256:[0-9a-f]{64}$")
        keypair = e2ee._read_keypair_file(e2ee.keypair_path(server))
        self.assertEqual(info["publicKey"], e2ee.b64_std(keypair["public"]))

    def test_missing_cryptography_disables_e2ee_and_returns_503(self):
        with mock.patch.object(e2ee, "available", return_value=False):
            status, data, _h = api_request(self.viewer.port, "/api/v1/e2ee/info")
            self.assertEqual(status, 200)
            info = json.loads(data)
            self.assertFalse(info["enabled"])
            self.assertEqual(info["publicKey"], "")
            self.assertEqual(info["fingerprint"], "")
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/e2ee/handshake", "POST", body=b"x" * 64,
                headers={"Content-Type": "application/octet-stream"})
            self.assertEqual((status, json.loads(data)["error"]),
                             (503, "e2ee_unavailable"))
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/e2ee/rpc", "POST", body=b"x",
                headers={"X-Pi-E2EE-Session": "a" * 32})
            self.assertEqual((status, json.loads(data)["error"]),
                             (503, "e2ee_unavailable"))
            # 默认明文旧路径完全不受影响
            status, data, _h = api_request(self.viewer.port, "/api/v1/health")
            self.assertEqual(status, 200)
            status, data, _h = api_request(self.viewer.port, "/api/v1/me", token=TOKEN)
            self.assertEqual(status, 200)

    # ---- 握手

    def test_handshake_response_contract(self):
        client = Client(self.viewer.port, base64.b64decode(
            json.loads(api_request(self.viewer.port, "/api/v1/e2ee/info")[1])["publicKey"]))
        status, body, headers = client.handshake()
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("Content-Type"), "application/octet-stream")
        self.assertEqual(headers.get("Cache-Control"), "no-store")
        sid = headers.get("X-Pi-E2EE-Session")
        self.assertRegex(sid, r"^[0-9a-f]{32}$")
        self.assertEqual(client.sid, sid)
        self.assertEqual(client.ack, {"v": 1, "ok": True})
        self.assertIsNotNone(e2ee._get_session(sid, time.time()))

    def test_handshake_rejections(self):
        client = Client(self.viewer.port, base64.b64decode(
            json.loads(api_request(self.viewer.port, "/api/v1/e2ee/info")[1])["publicKey"]))
        # 重放 rid
        rid = secrets.token_hex(16)
        status, _d, _h = client.handshake(rid=rid)
        self.assertEqual(status, 200)
        status, data, _h = client.handshake(rid=rid)
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 时间窗 ±300s
        status, data, _h = client.handshake(ts=int(time.time()) - 301)
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        status, data, _h = client.handshake(ts=int(time.time()) + 301)
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 非有限/超大 ts（NaN/Infinity 不能绕过时间窗）
        for bad_ts in (float("nan"), float("inf"), 10 ** 400):
            status, data, _h = client.handshake(ts=bad_ts)
            self.assertEqual((status, json.loads(data)["error"]),
                             (400, "e2ee_bad_handshake"), bad_ts)
        # v != 1
        status, data, _h = client.handshake(version=2)
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 非法 rid 格式
        status, data, _h = client.handshake(rid="not-hex")
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 错误静态公钥（中继替换公钥 → 握手失败）
        status, data, _h = client.handshake(
            remote_static=e2ee._x25519_pub(os.urandom(32)))
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 垃圾 body
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/e2ee/handshake", "POST", body=b"\x00" * 80,
            headers={"Content-Type": "application/octet-stream"})
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))
        # 超限 body（> 1024 字节）
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/e2ee/handshake", "POST", body=b"x" * 1100,
            headers={"Content-Type": "application/octet-stream"})
        self.assertEqual((status, json.loads(data)["error"]),
                         (400, "e2ee_bad_handshake"))

    def test_handshake_rate_limit_per_ip(self):
        client = Client(self.viewer.port, base64.b64decode(
            json.loads(api_request(self.viewer.port, "/api/v1/e2ee/info")[1])["publicKey"]))
        with mock.patch.object(e2ee, "HANDSHAKE_RATE_MAX", 2):
            self.assertEqual(client.handshake()[0], 200)
            self.assertEqual(client.handshake()[0], 200)
            status, data, _h = client.handshake()
            self.assertEqual((status, json.loads(data)["error"]),
                             (429, "too_many_attempts"))
            # 另一个受信任 X-Real-IP 是独立桶
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/e2ee/info")
            self.assertEqual(status, 200)
        # 直接用新 IP 发一次合法握手（不能复用上一次的 msg1）
        with mock.patch.object(e2ee, "HANDSHAKE_RATE_MAX", 1):
            noise = e2ee.NoiseNK(client.server_pub)
            payload = json.dumps({"v": 1, "ts": int(time.time()),
                                  "rid": secrets.token_hex(16)}).encode("utf-8")
            msg1 = noise.write_message1(payload)
            status, _b, headers = api_request(
                self.viewer.port, "/api/v1/e2ee/handshake", "POST", body=msg1,
                headers={"Content-Type": "application/octet-stream",
                         "X-Real-IP": "10.9.8.7"})
            self.assertEqual(status, 200)
            self.assertRegex(headers.get("X-Pi-E2EE-Session"), r"^[0-9a-f]{32}$")

    def test_handshake_replay_cache_ttl_and_eviction(self):
        now = time.time()
        rid = secrets.token_hex(16)
        self.assertTrue(e2ee._handshake_replay_register(rid, now))
        self.assertFalse(e2ee._handshake_replay_register(rid, now))
        self.assertTrue(e2ee._handshake_replay_register(
            rid, now + e2ee.HANDSHAKE_REPLAY_TTL + 1))
        with mock.patch.object(e2ee, "HANDSHAKE_REPLAY_MAX", 2):
            e2ee.reset_for_tests()
            first = secrets.token_hex(16)
            self.assertTrue(e2ee._handshake_replay_register(first, now))
            self.assertTrue(e2ee._handshake_replay_register(secrets.token_hex(16), now))
            self.assertTrue(e2ee._handshake_replay_register(secrets.token_hex(16), now))
            # 最旧的被逐出
            self.assertTrue(e2ee._handshake_replay_register(first, now + 1))

    # ---- RPC 全链路

    def test_rpc_pair_with_one_time_pairing_token(self):
        client = Client.connect(self.viewer.port)
        token = e2ee.issue_pairing_token(server)
        self.assertNotEqual(token, TOKEN)
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": token, "name": "one-time-phone"},
            token="")
        self.assertEqual((status, inner), (200, 200), res)
        paired = json.loads(res["body"])
        self.assertTrue(paired["deviceToken"])
        self.assertNotEqual(paired["deviceToken"], TOKEN)
        # 同一配对令牌再次使用（重放）必须失效
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": token, "name": "again"}, token="")
        self.assertEqual((status, inner), (200, 403))
        self.assertEqual(json.loads(res["body"]), {"error": "invalid_token"})
        # 过期配对令牌同样 403
        expired = e2ee.issue_pairing_token(server, ttl=1, now=time.time() - 100)
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": expired, "name": "old"}, token="")
        self.assertEqual((status, inner), (200, 403))
        self.assertEqual(json.loads(res["body"]), {"error": "invalid_token"})
        # master token 仍可作为离线恢复凭据（经加密 RPC），但不会出现在配对码里
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": TOKEN, "name": "master-recovery"},
            token="")
        self.assertEqual((status, inner), (200, 200))

    def test_rpc_get_me_auth_and_pair_register_delete(self):
        client = Client.connect(self.viewer.port)
        status, inner, res = client.rpc("GET", "/api/v1/me")
        self.assertEqual((status, inner), (200, 200))
        self.assertEqual(res["frames"][-1]["kind"], "end")
        self.assertEqual([f["kind"] for f in res["frames"]],
                         ["head"] + ["data"] * (len(res["frames"]) - 2) + ["end"])
        me = json.loads(res["body"])
        self.assertEqual(me["id"], "master")
        self.assertEqual(me["caps"], "full")
        self.assertEqual(res["head"]["headers"]["Content-Type"],
                         "application/json; charset=utf-8")

        # 无 token / 错误 token → 内层 401
        status, inner, res = client.rpc("GET", "/api/v1/me", token="")
        self.assertEqual((status, inner), (200, 401))
        self.assertEqual(json.loads(res["body"]), {"error": "unauthorized"})
        status, inner, res = client.rpc("GET", "/api/v1/me", token="wrong-token")
        self.assertEqual((status, inner), (200, 401))
        self.assertEqual(json.loads(res["body"]), {"error": "unauthorized"})

        # /pair 经 RPC（无需 Bearer）：full 设备
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": TOKEN, "name": "e2ee-full"},
            token="")
        self.assertEqual((status, inner), (200, 200))
        paired = json.loads(res["body"])
        self.assertEqual(paired["caps"], "full")
        full_token = paired["deviceToken"]
        full_id = paired["deviceId"]
        self.assertNotEqual(full_token, TOKEN)

        # 只读设备：GET 可读，写操作 403 readonly
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": TOKEN, "name": "e2ee-ro",
                                          "readonly": True}, token="")
        self.assertEqual((status, inner), (200, 200))
        ro = json.loads(res["body"])
        self.assertEqual(ro["caps"], "readonly")
        ro_token = ro["deviceToken"]
        status, inner, res = client.rpc(
            "POST", "/api/v1/projects/roots", body={"roots": ["/tmp"]},
            token=ro_token)
        self.assertEqual((status, inner), (200, 403))
        self.assertEqual(json.loads(res["body"]),
                         {"ok": False, "error": "readonly"})
        status, inner, res = client.rpc("GET", "/api/v1/me", token=ro_token)
        self.assertEqual((status, inner), (200, 200))
        self.assertEqual(json.loads(res["body"])["caps"], "readonly")

        # /pair 错误 master token → 403 invalid_token
        status, inner, res = client.rpc(
            "POST", "/api/v1/pair", body={"token": "bad", "name": "x"}, token="")
        self.assertEqual((status, inner), (200, 403))
        self.assertEqual(json.loads(res["body"]), {"error": "invalid_token"})

        # DELETE /devices/{id}
        status, inner, res = client.rpc(
            "DELETE", "/api/v1/devices/%s" % full_id, token=full_token)
        self.assertEqual((status, inner), (200, 200))
        self.assertEqual(json.loads(res["body"]), {"ok": True})
        status, inner, res = client.rpc("GET", "/api/v1/me", token=full_token)
        self.assertEqual((status, inner), (200, 401))

    def test_rpc_autoloop_overview_and_disabled_answer(self):
        with tempfile.TemporaryDirectory(prefix="pi-e2ee-autoloop-") as tmp:
            cfg = pathlib.Path(tmp) / "autoloop.json"
            cfg.write_text(json.dumps({"enabled": False}))
            with mock.patch.object(server, "AUTOLOOP_CONFIG", cfg):
                server.autoloop.reset(server)
                try:
                    client = Client.connect(self.viewer.port)
                    status, inner, res = client.rpc("GET", "/api/v1/autoloop")
                    self.assertEqual((status, inner), (200, 200))
                    self.assertEqual(json.loads(res["body"]), {
                        "enabled": False, "ok": False, "error": "disabled",
                        "cards": [], "recent": [], "status": None, "mappingErrors": []})
                    status, inner, res = client.rpc(
                        "POST", "/api/v1/autoloop/cards/56/answer",
                        body={"choice": 0})
                    self.assertEqual((status, inner), (200, 404))
                    self.assertEqual(json.loads(res["body"]),
                                     {"ok": False, "error": "not_found"})
                finally:
                    server.autoloop.reset(server)

    def test_rpc_get_sessions_snapshot_json(self):
        client = Client.connect(self.viewer.port)
        status, inner, res = client.rpc(
            "GET", "/api/v1/sessions/%s/snapshot?limit=50" % SID)
        self.assertEqual((status, inner), (200, 200))
        snap = json.loads(res["body"])
        self.assertEqual(snap["session"]["id"], SID)
        self.assertEqual(snap["session"]["caps"], "full")
        self.assertGreaterEqual(len(snap["messages"]), 2)

    def test_rpc_image_binary_small_and_large_chunking(self):
        client = Client.connect(self.viewer.port)
        status, inner, res = client.rpc(
            "GET", "/api/v1/sessions/%s/images/m4/1" % SID)
        self.assertEqual((status, inner), (200, 200))
        self.assertEqual(res["head"]["headers"]["Content-Type"], "image/png")
        self.assertEqual(res["body"], base64.b64decode(PNG_B64))
        self.assertEqual(len(res["frames"]), 3)  # head + 1 data + end

        # ~307 KiB 图片必须切成 2 个 data 帧（单帧原始字节 ≤ 256 KiB）
        status, inner, res = client.rpc(
            "GET", "/api/v1/sessions/%s/images/m4/2" % SID)
        self.assertEqual((status, inner), (200, 200))
        data_frames = [f for f in res["frames"] if f["kind"] == "data"]
        self.assertEqual(len(data_frames), 2)
        for frame in data_frames:
            self.assertLessEqual(len(base64.b64decode(frame["b64"])),
                                 e2ee.MAX_DATA_CHUNK)
        self.assertEqual(res["body"], BIG_PNG)
        # 认证失败时图片也返回密文 401（不泄露原始字节）
        status, inner, res = client.rpc(
            "GET", "/api/v1/sessions/%s/images/m4/1" % SID, token="")
        self.assertEqual((status, inner), (200, 401))

    # ---- SSE

    def read_frame(self, res, client, index):
        head = res.read(4)
        if len(head) < 4:
            return None
        (length,) = struct.unpack(">I", head)
        rest = res.read(length)
        if len(rest) < length:
            return None
        nonce, ct = rest[:12], rest[12:]
        aad = (e2ee.RESPONSE_AAD_PREFIX + client.sid.encode("ascii")
               + b":" + str(index).encode("ascii"))
        plain = e2ee.open_sealed(client.k2, nonce, ct, aad)
        return json.loads(plain.decode("utf-8"))

    def open_sse(self, client, sid, headers=None):
        env = client.build(
            "GET", "/api/v1/sessions/%s/events?limit=50" % sid,
            headers=dict({"Accept": "text/event-stream"}, **(headers or {})))
        raw = client.seal_body(env)
        conn = http.client.HTTPConnection("127.0.0.1", client.port, timeout=10)
        conn.request("POST", "/api/v1/e2ee/rpc", body=raw, headers={
            "X-Pi-E2EE-Session": client.sid,
            "Content-Type": "application/octet-stream",
            "Accept": "application/octet-stream",
        })
        res = conn.getresponse()
        return conn, res

    def test_rpc_sse_frames_heartbeat_and_last_event_id(self):
        client = Client.connect(self.viewer.port)
        with mock.patch.object(server.api, "_SSE_POLL", 0.05), \
                mock.patch.object(server.api, "_SSE_HEARTBEAT", 0.2):
            conn, res = self.open_sse(client, SID_SSE)
            self.addCleanup(conn.close)
            self.assertEqual(res.status, 200)
            self.assertEqual(res.getheader("Content-Type"), "application/octet-stream")
            self.assertEqual(res.getheader("Cache-Control"), "no-store")
            self.assertEqual(res.getheader("X-Accel-Buffering"), "no")
            self.assertEqual(res.getheader("Connection"), "close")
            self.assertIsNone(res.getheader("Content-Length"))

            index = 0
            head = self.read_frame(res, client, index)
            self.assertEqual(head["kind"], "head")
            self.assertEqual(head["status"], 200)
            self.assertEqual(head["headers"]["Content-Type"],
                             "text/event-stream; charset=utf-8")
            index += 1
            first = self.read_frame(res, client, index)
            index += 1
            self.assertEqual(first["kind"], "data")
            text = base64.b64decode(first["b64"]).decode("utf-8")
            self.assertIn("event: snapshot\n", text)
            match = re.search(r"id: (\d+)", text)
            self.assertIsNotNone(match)
            first_id = int(match.group(1))

            with self.sse_path.open("a") as fh:
                fh.write(json.dumps({
                    "type": "message", "id": "s2", "timestamp": 1700000002000,
                    "message": {"role": "assistant",
                                "content": [{"type": "text", "text": "two"}]},
                }) + "\n")
            server.clear_rows_cache()
            server.SESSION_META_CACHE.clear()

            chunks = []
            saw_update = False
            saw_ping = False
            deadline = time.time() + 6
            while time.time() < deadline and not (saw_update and saw_ping):
                frame = self.read_frame(res, client, index)
                self.assertIsNotNone(frame)
                self.assertEqual(frame["kind"], "data")
                index += 1
                chunk = base64.b64decode(frame["b64"]).decode("utf-8")
                chunks.append(chunk)
                if "event: update\n" in chunk:
                    saw_update = True
                    self.assertGreater(int(re.search(r"id: (\d+)", chunk).group(1)),
                                       first_id)
                if chunk == ": ping\n\n":
                    saw_ping = True
            self.assertTrue(saw_update, "未收到 update 事件帧")
            self.assertTrue(saw_ping, "未收到 SSE 心跳帧")
            conn.close()

            # SSE 重连：Last-Event-ID 在加密信封 headers 内透传到内层
            client2 = Client.connect(self.viewer.port)
            conn2, res2 = self.open_sse(
                client2, SID_SSE, headers={"Last-Event-ID": str(first_id + 7)})
            self.addCleanup(conn2.close)
            self.assertEqual(res2.status, 200)
            idx2 = 0
            head2 = self.read_frame(res2, client2, idx2)
            self.assertEqual(head2["kind"], "head")
            idx2 += 1
            snap = self.read_frame(res2, client2, idx2)
            self.assertEqual(snap["kind"], "data")
            snap_text = base64.b64decode(snap["b64"]).decode("utf-8")
            self.assertIn("event: snapshot\n", snap_text)
            self.assertGreaterEqual(
                int(re.search(r"id: (\d+)", snap_text).group(1)), first_id + 7)
            conn2.close()

    # ---- RPC 拒绝路径

    def test_rpc_rejections_envelope_stale_replay_and_tamper(self):
        client = Client.connect(self.viewer.port)
        # 篡改密文
        env = client.build("GET", "/api/v1/me")
        status, err = client.error_of(
            env, mutate=lambda raw: raw[:-1] + bytes([raw[-1] ^ 0x01]))
        self.assertEqual((status, err), (400, "e2ee_bad_envelope"))
        # 截断 body
        env = client.build("GET", "/api/v1/me")
        status, err = client.error_of(env, mutate=lambda _raw: b"short")
        self.assertEqual((status, err), (400, "e2ee_bad_envelope"))
        # 未知/非法会话
        env = client.build("GET", "/api/v1/me")
        status, err = client.error_of(env, sid="f" * 32)
        self.assertEqual((status, err), (401, "e2ee_session_expired"))
        status, err = client.error_of(env, sid="not-a-sid")
        self.assertEqual((status, err), (401, "e2ee_session_expired"))
        status, err = client.error_of(env, sid="")
        self.assertEqual((status, err), (401, "e2ee_session_expired"))
        # 用别的会话 sid 发（AAD/密钥不匹配 → 解密失败）
        other = Client.connect(self.viewer.port)
        env = client.build("GET", "/api/v1/me")
        status, err = client.error_of(env, sid=other.sid, seal_sid=client.sid)
        self.assertEqual((status, err), (400, "e2ee_bad_envelope"))
        # rid 重放
        rid = secrets.token_hex(16)
        status, inner, _res = client.rpc("GET", "/api/v1/me", rid=rid)
        self.assertEqual((status, inner), (200, 200))
        env = client.build("GET", "/api/v1/me", rid=rid)
        status, err = client.error_of(env)
        self.assertEqual((status, err), (400, "e2ee_replay"))
        # 过期 ts（过去与未来）
        for ts in (time.time() - 301, time.time() + 301):
            env = client.build("GET", "/api/v1/me", ts=ts)
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_stale"), ts)
        # 非法 rid 格式
        for rid in ("abc", "A" * 32, "g" * 32, "a" * 31):
            env = client.build("GET", "/api/v1/me", rid=rid)
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"), rid)
        # v != 1 / 类型错误
        for over in ({"v": 2}, {"v": True}, {"ts": "now"},
                     {"ts": float("nan")}, {"ts": float("inf")}, {"ts": 10 ** 400},
                     {"method": 5}, {"method": "PUT"}, {"path": 5},
                     {"headers": ["x"]}, {"body": 12}):
            env = client.build("GET", "/api/v1/me", env_over=over)
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"), over)

    def test_rpc_rejects_illegal_and_recursive_paths(self):
        client = Client.connect(self.viewer.port)
        bad_paths = [
            "https://evil.example/api/v1/me",
            "api/v1/me",
            "/api/v2/me",
            "/api/v1",
            "/api/v1/../etc/passwd",
            "/api/v1/sessions/../../etc/passwd",
            "/api/v1/sessions/..%2f..%2fetc",
            "/api/v1/sessions/%252e%252e/x",
            "/api/v1/me\x00",
            "/api/v1/me ",
            "/api/v1/me#frag",
            "/api/v1\\me",
            "/api/v1/e2ee",
            "/api/v1/e2ee/info",
            "/api/v1/e2ee/handshake",
            "/api/v1/e2ee/rpc",
            "/api/v1/e2ee/anything",
            "/api/v1/%652ee/info",
            "/api/v1/e%32ee/rpc",
            "/api/v1/%25652ee/rpc",
        ]
        for path in bad_paths:
            env = client.build("GET", path)
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"), path)
        # 合法 path 仍可用（带 query）；/api/v1/ 本身合法但内层无此路由 → 加密 404
        status, inner, _res = client.rpc(
            "GET", "/api/v1/sessions/%s/snapshot?limit=10" % SID)
        self.assertEqual((status, inner), (200, 200))
        status, inner, _res = client.rpc("GET", "/api/v1/")
        self.assertEqual((status, inner), (200, 404))

    def test_rpc_rejects_bad_headers_body_and_oversize(self):
        client = Client.connect(self.viewer.port)
        # 非白名单 header 被忽略（但仍合法）
        status, inner, res = client.rpc(
            "GET", "/api/v1/me",
            headers={"X-Forwarded-For": "1.2.3.4", "X-Custom": "hi"})
        self.assertEqual((status, inner), (200, 200))
        # 非法 header：非字符串 / 含 CRLF / 超 8 KiB 总长
        for hdrs in (
            {"Authorization": 123},
            {"Authorization": "Bearer x\r\nX-Evil: 1"},
            {"X-Custom": "a\r\nb"},
            {"Authorization": "Bearer " + "a" * 9000},
            {"X-Custom": "y" * 9000},
        ):
            env = client.build("GET", "/api/v1/me")
            env["headers"] = hdrs
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"), hdrs)
        # 非法 base64 body
        for payload in ("@@@", "aGk"):
            env = client.build("GET", "/api/v1/me")
            env["body"] = payload
            status, err = client.error_of(env)
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"), payload)
        # 合法 base64 body 正常派发
        status, inner, _res = client.rpc("GET", "/api/v1/me", body="hello")
        self.assertEqual((status, inner), (200, 200))
        # 超限外层 body（16 MiB；测试用缩小上限验证同一路径）
        with mock.patch.object(e2ee, "MAX_RPC_BODY", 64):
            env = client.build("GET", "/api/v1/me")
            raw = client.seal_body(env)
            self.assertGreater(len(raw), 64)
            status, data, _h = client.post_rpc(raw)
            self.assertEqual((status, json.loads(data)["error"]),
                             (413, "e2ee_too_large"))

    def test_inner_headers_whitelist_and_trusted_real_ip(self):
        outer = types.SimpleNamespace(headers={}, client_address=("127.0.0.1", 51234))
        inner = e2ee._inner_headers({
            "Authorization": "Bearer t",
            "Accept-Language": "en",
            "X-Eink-Lang": "zh",
            "Last-Event-ID": "12",
            "Content-Type": "application/json",
            "Accept": "text/event-stream",
            "X-Forwarded-For": "9.9.9.9",
            "X-Real-IP": "9.9.9.9",
        }, outer, server)
        self.assertEqual(inner.get("Authorization"), "Bearer t")
        self.assertEqual(inner.get("Last-Event-ID"), "12")
        self.assertIsNone(inner.get("X-Forwarded-For"))
        # 内层 X-Real-IP 只来自外层受信任地址，不接受信封伪造
        self.assertEqual(inner.get("X-Real-IP"), "127.0.0.1")
        # 大小写不敏感匹配白名单
        inner2 = e2ee._inner_headers({"authorization": "Bearer x"}, outer, server)
        self.assertEqual(inner2.get("Authorization"), "Bearer x")
        with self.assertRaises(e2ee.EnvelopeError):
            e2ee._inner_headers({"Authorization": "a\r\nb"}, outer, server)
        with self.assertRaises(e2ee.EnvelopeError):
            e2ee._inner_headers({"Authorization": 7}, outer, server)
        with self.assertRaises(e2ee.EnvelopeError):
            e2ee._inner_headers({"Authorization": "a" * (8 * 1024 + 1)}, outer, server)

    # ---- 会话过期 / 上限

    def test_session_expiry_idle_and_absolute(self):
        client = Client.connect(self.viewer.port)
        session = e2ee._get_session(client.sid, time.time())
        self.assertIsNotNone(session)
        session.last_used -= e2ee.SESSION_IDLE + 1
        status, err = client.error_of(client.build("GET", "/api/v1/me"))
        self.assertEqual((status, err), (401, "e2ee_session_expired"))
        self.assertIsNone(e2ee._get_session(client.sid, time.time()))

        client2 = Client.connect(self.viewer.port)
        session2 = e2ee._get_session(client2.sid, time.time())
        session2.created -= e2ee.SESSION_ABSOLUTE + 1
        status, err = client2.error_of(client2.build("GET", "/api/v1/me"))
        self.assertEqual((status, err), (401, "e2ee_session_expired"))

    def test_session_rid_ttl_and_table_cap(self):
        client = Client.connect(self.viewer.port)
        session = e2ee._get_session(client.sid, time.time())
        rid = secrets.token_hex(16)
        now = time.time()
        self.assertTrue(e2ee._use_rid(session, rid, now))
        self.assertFalse(e2ee._use_rid(session, rid, now))
        # TTL 之后同一 rid 可再次使用（键已过期清理）
        self.assertTrue(e2ee._use_rid(session, rid, now + e2ee.RID_TTL + 1))

        with mock.patch.object(e2ee, "SESSION_MAX", 2):
            e2ee.reset_for_tests()
            clients = [Client.connect(self.viewer.port) for _ in range(3)]
            self.assertEqual(len(e2ee._SESSIONS), 2)
            status, err = clients[0].error_of(clients[0].build("GET", "/api/v1/me"))
            self.assertEqual((status, err), (401, "e2ee_session_expired"))
            status, inner, _res = clients[2].rpc("GET", "/api/v1/me")
            self.assertEqual((status, inner), (200, 200))

    def test_reset_for_tests_clears_state(self):
        client = Client.connect(self.viewer.port)
        self.assertTrue(e2ee._SESSIONS)
        self.assertTrue(e2ee._HANDSHAKE_RATE)
        rid = secrets.token_hex(16)
        self.assertTrue(e2ee._handshake_replay_register(rid, time.time()))
        e2ee.reset_for_tests()
        self.assertEqual(e2ee._SESSIONS, {})
        self.assertEqual(e2ee._HANDSHAKE_RATE, {})
        self.assertEqual(e2ee._HANDSHAKE_REPLAY, {})
        status, err = client.error_of(client.build("GET", "/api/v1/me"))
        self.assertEqual((status, err), (401, "e2ee_session_expired"))

    # ---- required 模式

    def test_required_mode_plaintext_426_and_public_endpoints(self):
        e2ee.reset_for_tests()
        strict = mock.patch.dict(os.environ, {}, clear=False)
        with strict:
            os.environ.pop("EINK_E2EE_LEGACY_PLAINTEXT", None)
            # 公开端点不受影响
            status, data, _h = api_request(self.viewer.port, "/api/v1/health")
            self.assertEqual(status, 200)
            status, data, _h = api_request(self.viewer.port, "/api/v1/e2ee/info")
            self.assertEqual(status, 200)
            self.assertTrue(json.loads(data)["required"])
            # 明文业务端点在鉴权前 426（无 Authorization 也应是 426 而非 401）
            status, data, _h = api_request(self.viewer.port, "/api/v1/me", token=TOKEN)
            self.assertEqual((status, json.loads(data)), (426, {"error": "e2ee_required"}))
            status, data, _h = api_request(self.viewer.port, "/api/v1/sessions")
            self.assertEqual((status, json.loads(data)), (426, {"error": "e2ee_required"}))
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/pair", "POST",
                body={"token": TOKEN, "name": "plain"})
            self.assertEqual((status, json.loads(data)), (426, {"error": "e2ee_required"}))
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/devices/x", "DELETE", token=TOKEN)
            self.assertEqual((status, json.loads(data)), (426, {"error": "e2ee_required"}))
            # /api/v2 不受影响（仍是 404）
            status, _data, _h = api_request(self.viewer.port, "/api/v2/me", token=TOKEN)
            self.assertEqual(status, 404)
            # 加密通道在 required 模式下正常工作（内层跳过 426）
            client = Client.connect(self.viewer.port)
            status, inner, res = client.rpc("GET", "/api/v1/me")
            self.assertEqual((status, inner), (200, 200))
            self.assertEqual(json.loads(res["body"])["id"], "master")
            # e-ink Web 通道不受严格 E2EE 影响
            for path in ("/", "/data"):
                status, _data, _h = api_request(self.viewer.port, path)
                self.assertNotEqual(status, 426, path)
            status, _data, _h = api_request(
                self.viewer.port, "/act/say", "POST", body=b"text=x",
                headers={"Content-Type": "application/x-www-form-urlencoded"})
            self.assertNotEqual(status, 426)

    # ---- 日志与错误响应不含凭据

    def test_logs_and_error_responses_never_leak_secrets(self):
        keypair = e2ee._read_keypair_file(e2ee.keypair_path(server))
        secret_b64 = e2ee.b64_std(keypair["secret"])
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            client = Client.connect(self.viewer.port)
            status, inner, res = client.rpc("GET", "/api/v1/me")
            self.assertEqual((status, inner), (200, 200))
            status, inner, res = client.rpc(
                "POST", "/api/v1/pair", body={"token": TOKEN, "name": "leak"},
                token="")
            self.assertEqual((status, inner), (200, 200))
            env = client.build("GET", "/api/v1/me")
            status, err = client.error_of(
                env, mutate=lambda raw: raw[:-1] + bytes([raw[-1] ^ 0x01]))
            self.assertEqual((status, err), (400, "e2ee_bad_envelope"))
            # 内层错误响应只含错误码
            status, inner, res = client.rpc("GET", "/api/v1/me", token="secret-bad")
            self.assertEqual((status, inner), (200, 401))
            self.assertEqual(json.loads(res["body"]), {"error": "unauthorized"})
        logged = buf.getvalue()
        self.assertNotIn(secret_b64, logged)
        self.assertNotIn(keypair["secret"].hex(), logged)
        self.assertNotIn(TOKEN, logged)
        self.assertNotIn("secret-bad", logged)

    # ---- pairing.py

    def test_pairing_uri_and_fingerprint_cli(self):
        keypair = e2ee._read_keypair_file(e2ee.keypair_path(server))
        uri = pairing.pairing_uri("https://eink.example.com", keypair["public"], TOKEN)
        self.assertTrue(uri.startswith("piapp://pair#v=1&"))
        _scheme, fragment = uri.split("#", 1)
        parsed = parse_qs(fragment)
        self.assertEqual(parsed["v"], ["1"])
        self.assertEqual(parsed["server"], ["https://eink.example.com"])
        self.assertEqual(parsed["pub"], [e2ee.b64url(keypair["public"])])
        self.assertEqual(len(parsed["pub"][0]), 43)
        self.assertNotIn("=", parsed["pub"][0])
        self.assertEqual(parsed["token"], [TOKEN])
        self.assertNotIn(e2ee.b64_std(keypair["secret"]), uri)
        self.assertNotIn("token", fragment.split("&")[0])

        # --fingerprint 只输出指纹，不含 token/私钥
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = pairing.main(["--fingerprint"])
        self.assertEqual(code, 0)
        out = buf.getvalue().strip()
        self.assertEqual(out, keypair["fingerprint"])
        self.assertNotIn(TOKEN, out)

        # 默认输出指纹 + 配对码（--server 覆盖；EINK_PAIR_SERVER 同效）
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = pairing.main(["--server", "https://eink.blueberry.cafe"])
        self.assertEqual(code, 0)
        lines = buf.getvalue().strip().splitlines()
        self.assertEqual(lines[0], keypair["fingerprint"])
        self.assertIn("piapp://pair#", lines[1])
        self.assertIn("server=https%3A%2F%2Feink.blueberry.cafe", lines[1])
        cli_frag = parse_qs(lines[1].split("#", 1)[1])
        self.assertNotEqual(cli_frag["token"][0], TOKEN)
        self.assertNotIn(TOKEN, lines[1])
        self.assertNotIn(cli_frag["token"][0],
                         e2ee.pair_token_path(server).read_text())
        with mock.patch.dict(os.environ, {"EINK_PAIR_SERVER": "http://box.lan:8000"}):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                pairing.main([])
            self.assertIn("server=http%3A%2F%2Fbox.lan%3A8000", buf.getvalue())

    def test_pairing_uses_installed_server_default_and_tty_qr(self):
        pair_server = server.TOKEN_FILE.with_name("pair-server")
        pair_server.write_text("http://box.lan:8000\n")
        try:
            with mock.patch.dict(os.environ, {"EINK_PAIR_SERVER": ""}):
                buf = io.StringIO()
                with contextlib.redirect_stdout(buf):
                    self.assertEqual(pairing.main([]), 0)
                self.assertIn("server=http%3A%2F%2Fbox.lan%3A8000", buf.getvalue())
                # --server 覆盖文件与环境；EINK_PAIR_SERVER 覆盖文件
                buf = io.StringIO()
                with contextlib.redirect_stdout(buf):
                    pairing.main(["--server", "https://eink.example.com"])
                self.assertIn("server=https%3A%2F%2Feink.example.com", buf.getvalue())
                with mock.patch.dict(os.environ, {"EINK_PAIR_SERVER": "http://env.lan:8000"}):
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        pairing.main([])
                    self.assertIn("server=http%3A%2F%2Fenv.lan%3A8000", buf.getvalue())
        finally:
            pair_server.unlink(missing_ok=True)

    def test_pairing_auto_qr_on_tty_and_no_qr_flag(self):
        class Tty(io.StringIO):
            def isatty(self):
                return True

        def fake_run(argv, **kwargs):
            return types.SimpleNamespace(returncode=0, stdout="ANSIQR\n")

        with mock.patch.object(pairing.shutil, "which", return_value="/usr/bin/qrencode"), \
                mock.patch.object(pairing.subprocess, "run", side_effect=fake_run):
            buf = Tty()
            with contextlib.redirect_stdout(buf):
                self.assertEqual(pairing.main([]), 0)
            self.assertIn("ANSIQR", buf.getvalue())
            buf = Tty()
            with contextlib.redirect_stdout(buf):
                self.assertEqual(pairing.main(["--no-qr"]), 0)
            self.assertNotIn("ANSIQR", buf.getvalue())

    def test_pairing_qr_without_qrencode_prints_hint(self):
        with mock.patch.object(pairing.shutil, "which", return_value=None):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = pairing.main(["--qr"])
        self.assertEqual(code, 0)
        out = buf.getvalue()
        self.assertIn("qrencode", out)
        self.assertIn("piapp://pair#", out)

    def test_pairing_qr_with_qrencode_outputs_ansi_qr(self):
        seen = {}

        def fake_run(argv, **kwargs):
            seen["argv"] = argv
            return types.SimpleNamespace(returncode=0, stdout="\u2588\u2588 QR \u2588\u2588\n")

        with mock.patch.object(pairing.shutil, "which", return_value="/usr/bin/qrencode"), \
                mock.patch.object(pairing.subprocess, "run", side_effect=fake_run):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = pairing.main(["--qr"])
        self.assertEqual(code, 0)
        self.assertEqual(seen["argv"][0], "/usr/bin/qrencode")
        self.assertIn("ANSIUTF8", seen["argv"])
        self.assertIn("piapp://pair#", seen["argv"][-1])
        self.assertIn("\u2588\u2588 QR \u2588\u2588", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
