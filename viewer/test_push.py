"""Tests for APNs push (viewer/push.py) and `/api/v1/devices/push` registration.

Same temp HOME / real-Handler pattern as test_api.py: `import test_server` first so
HOME points at a throwaway dir (the real APNs key is never touched or read).
"""

import base64
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_server as base  # noqa: E402  (sets up the temp HOME first)

server = base.server
import push  # noqa: E402

TOKEN = "a" * 32
EINK = server.TOKEN_FILE.parent
DEVICES_FILE = EINK / "devices.json"
PUSH_LOG = EINK / "push.log"
SENT_FILE = EINK / "push-sent.json"
OTHER_TOKEN = "b" * 43
READONLY_TOKEN = "d" * 43
BASELINE = [
    {"id": "fixture-other", "name": "Other Device", "token": OTHER_TOKEN,
     "caps": "full", "createdAt": 1700000000000},
    {"id": "fixture-readonly", "name": "Readonly Device", "token": READONLY_TOKEN,
     "caps": "readonly", "createdAt": 1700000002000},
]
APNS_TOKEN = "ab" * 32  # 64 hex chars, shaped like a real APNs device token


def api_request(port, path, method="GET", token=None, body=None, headers=None, timeout=5):
    import http.client

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    hdrs = {"User-Agent": "PushTest/1.0"}
    if token is not None:
        hdrs["Authorization"] = "Bearer " + token
    payload = None
    if body is not None:
        if isinstance(body, (dict, list)):
            payload = json.dumps(body).encode("utf-8")
            hdrs["Content-Type"] = "application/json"
        elif isinstance(body, bytes):
            payload = body
            hdrs["Content-Type"] = "application/json"
        else:
            payload = body.encode("utf-8")
            hdrs["Content-Type"] = "application/json"
    if headers:
        hdrs.update(headers)
    conn.request(method, path, body=payload, headers=hdrs)
    res = conn.getresponse()
    data = res.read()
    status = res.status
    conn.close()
    return status, data


class Viewer:
    def __init__(self):
        from http.server import ThreadingHTTPServer

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def _clean_state():
    for path in (DEVICES_FILE, PUSH_LOG, SENT_FILE):
        try:
            path.unlink()
        except FileNotFoundError:
            pass


def _write_devices(devices):
    DEVICES_FILE.parent.mkdir(parents=True, exist_ok=True)
    DEVICES_FILE.write_text(json.dumps({"devices": devices}, ensure_ascii=False, indent=2))
    os.chmod(DEVICES_FILE, 0o600)


def _read_devices():
    return json.loads(DEVICES_FILE.read_text()).get("devices", [])


def _restore_devices(_testcase=None):
    _clean_state()


class PushDeviceApi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()

    def setUp(self):
        _clean_state()
        _write_devices(BASELINE)

    def tearDown(self):
        _restore_devices(self)

    def test_register_and_unregister_own_token(self):
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                  token=OTHER_TOKEN, body={"token": APNS_TOKEN,
                                                           "platform": "ios"})
        self.assertEqual(status, 200, raw[:200])
        payload = json.loads(raw)
        self.assertEqual(payload["ok"], True)
        self.assertEqual(payload["device"]["id"], "fixture-other")
        self.assertTrue(payload["device"]["pushEnabled"])
        self.assertNotIn(APNS_TOKEN.encode(), raw)
        saved = {d["id"]: d for d in _read_devices()}
        self.assertEqual(saved["fixture-other"]["pushToken"], APNS_TOKEN)
        self.assertEqual(saved["fixture-other"]["pushPlatform"], "ios")
        self.assertTrue(saved["fixture-other"]["pushEnabled"])
        self.assertNotIn("pushToken", saved["fixture-readonly"])
        self.assertEqual(DEVICES_FILE.stat().st_mode & 0o777, 0o600)

        status, raw = api_request(self.viewer.port, "/api/v1/devices", token=TOKEN)
        self.assertEqual(status, 200)
        self.assertNotIn(APNS_TOKEN.encode(), raw)
        listed = {d["id"]: d for d in json.loads(raw)["devices"]}
        self.assertTrue(listed["fixture-other"]["pushEnabled"])
        self.assertFalse(listed["fixture-readonly"]["pushEnabled"])

        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "DELETE",
                                  token=OTHER_TOKEN)
        self.assertEqual(status, 200, raw[:200])
        self.assertFalse(json.loads(raw)["device"]["pushEnabled"])
        saved = {d["id"]: d for d in _read_devices()}
        self.assertNotIn("pushToken", saved["fixture-other"])
        self.assertNotIn("pushPlatform", saved["fixture-other"])
        self.assertFalse(saved["fixture-other"]["pushEnabled"])
        # unregistering twice stays idempotent and keeps the device paired
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "DELETE",
                                  token=OTHER_TOKEN)
        self.assertEqual(status, 200)
        self.assertFalse(json.loads(raw)["device"]["pushEnabled"])

    def test_token_and_platform_validation(self):
        bad_bodies = [
            ({"platform": "ios"}, "invalid_token"),
            ({"token": "not-hex" * 8, "platform": "ios"}, "invalid_token"),
            ({"token": "ab" * 8, "platform": "ios"}, "invalid_token"),       # too short
            ({"token": "ab" * 120, "platform": "ios"}, "invalid_token"),    # too long
            ({"token": "z" * 64, "platform": "ios"}, "invalid_token"),
            ({"token": 1234, "platform": "ios"}, "invalid_token"),
            ({"token": APNS_TOKEN, "platform": "android"}, "invalid_platform"),
        ]
        for body, error in bad_bodies:
            status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                      token=OTHER_TOKEN, body=body)
            self.assertEqual(status, 400, (body, raw[:200]))
            self.assertEqual(json.loads(raw), {"ok": False, "error": error})
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                  token=OTHER_TOKEN, body=b"not json")
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "invalid json"})
        # nothing persisted by the rejected calls
        saved = {d["id"]: d for d in _read_devices()}
        self.assertNotIn("pushToken", saved["fixture-other"])

    def test_permissions_readonly_and_master(self):
        status, _raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                   body={"token": APNS_TOKEN, "platform": "ios"})
        self.assertEqual(status, 401)
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                  token=READONLY_TOKEN,
                                  body={"token": APNS_TOKEN, "platform": "ios"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "readonly"})
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "DELETE",
                                  token=READONLY_TOKEN)
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "readonly"})
        # master is not a paired device record: nowhere to store a token
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "POST",
                                  token=TOKEN, body={"token": APNS_TOKEN, "platform": "ios"})
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "not_found"})
        status, raw = api_request(self.viewer.port, "/api/v1/devices/push", "DELETE",
                                  token=TOKEN)
        self.assertEqual(status, 404)
        saved = {d["id"]: d for d in _read_devices()}
        self.assertNotIn("pushToken", saved["fixture-other"])
        self.assertNotIn("pushToken", saved["fixture-readonly"])


class PushProvider(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = pathlib.Path(tempfile.mkdtemp(prefix="pi-eink-push-key-"))
        cls.key = cls.tmp / "AuthKey_TESTKEY123.p8"
        subprocess.run(  # noqa: S603 - fixed argv, throwaway key in a temp dir
            [push._exe("openssl"), "genpkey", "-algorithm", "EC",
             "-pkeyopt", "ec_paramgen_curve:P-256", "-out", str(cls.key)],
            check=True, capture_output=True)
        cls.env = {
            "EINK_APNS_KEY_PATH": str(cls.key),
            "EINK_APNS_KEY_ID": "TESTKEY123",
            "EINK_APNS_TEAM_ID": "TEAM123456",
            "EINK_APNS_ENV": "sandbox",
        }

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self):
        _clean_state()
        _write_devices([dict(BASELINE[0], pushToken=APNS_TOKEN, pushPlatform="ios",
                             pushEnabled=True), dict(BASELINE[1])])
        push._JWT_CACHE.clear()
        self._rate_max = push.RATE_MAX
        self.srv = SimpleNamespace(
            TOKEN_FILE=server.TOKEN_FILE, EINK_DIR=EINK,
            as_text=lambda v: "" if v is None else str(v).strip(),
            live_bridges=dict, bridge_port_for=lambda sid: 0,
            agent_state=lambda port: None, pending_approval=lambda: None,
            pending_owned_by=lambda port, data: False, ask_boxes=lambda *a: [],
        )
        self.sent_calls = []

    def tearDown(self):
        push.RATE_MAX = self._rate_max
        _restore_devices(self)

    def _fake_send(self, result=None, exc=None):
        calls = self.sent_calls

        def _send(cfg, device_token, body_json, headers):
            calls.append({"cfg": cfg, "token": device_token,
                          "body": json.loads(body_json), "headers": dict(headers)})
            if exc is not None:
                raise exc
            return result or {"status": 200, "http": "2", "reason": "", "rc": 0}

        return _send

    # ------------------------------------------------------------ config

    def test_disabled_without_credentials(self):
        for env, needle in (
                ({}, "EINK_APNS_KEY_ID"),
                ({"EINK_APNS_KEY_ID": "K"}, "EINK_APNS_TEAM_ID"),
                ({"EINK_APNS_KEY_ID": "K", "EINK_APNS_TEAM_ID": "T",
                  "EINK_APNS_KEY_PATH": "/nonexistent/key.p8"}, "missing key file")):
            cfg = push.load_config(env)
            self.assertFalse(push.enabled(cfg), env)
            self.assertIn(needle, cfg["disabled"])
        cfg = push.load_config(self.env)
        self.assertTrue(push.enabled(cfg))
        self.assertEqual(cfg["host"], "api.sandbox.push.apple.com")
        prod = push.load_config(dict(self.env, EINK_APNS_ENV="production"))
        self.assertEqual(prod["host"], "api.push.apple.com")

    def test_disabled_startup_logs_once_and_sends_nothing(self):
        with mock.patch.object(push, "_send_http", side_effect=AssertionError("must not send")):
            thread = push.start_watcher(self.srv, environ={})
        self.assertIsNone(thread)
        self.assertEqual(push.poll_once(self.srv, environ={})["sent"], 0)
        result = push.notify(self.srv, "ask", "sid", "ask-1", {"kind": "ask"},
                             environ={"EINK_APNS_KEY_ID": "K"})
        self.assertEqual(result["sent"], 0)
        self.assertIn("missing", result["skipped"])
        log = PUSH_LOG.read_text()
        self.assertIn("push_disabled", log)
        self.assertEqual(push.start_watcher(self.srv, environ={}), None)

    # --------------------------------------------------------------- JWT

    def test_jwt_structure_and_es256_signature(self):
        cfg = push.load_config(self.env)
        token = push.provider_token(cfg, now=1700000000)
        header_b64, claims_b64, sig_b64 = token.split(".")
        header = json.loads(base64.urlsafe_b64decode(header_b64 + "=="))
        claims = json.loads(base64.urlsafe_b64decode(claims_b64 + "=="))
        self.assertEqual(header, {"alg": "ES256", "kid": "TESTKEY123"})
        self.assertEqual(claims, {"iss": "TEAM123456", "iat": 1700000000})
        raw_sig = base64.urlsafe_b64decode(sig_b64 + "==")
        self.assertEqual(len(raw_sig), 64)
        # verify with openssl against the public key: proves it is a real ES256 sig
        pub = self.tmp / "pub.pem"
        subprocess.run(  # noqa: S603 - fixed argv on our own temp key
            [push._exe("openssl"), "pkey", "-in", str(self.key),
             "-pubout", "-out", str(pub)],
            check=True, capture_output=True)
        sig_file = self.tmp / "sig.der"
        der = _raw_to_der(raw_sig)
        sig_file.write_bytes(der)
        signing_input = (header_b64 + "." + claims_b64).encode("ascii")
        proc = subprocess.run(  # noqa: S603 - fixed argv, temp key from our test
            [push._exe("openssl"), "dgst", "-sha256", "-verify", str(pub),
             "-signature", str(sig_file)],
            input=signing_input, capture_output=True, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        # cached: a second call within the refresh window returns the same token
        self.assertEqual(push.provider_token(cfg, now=1700000100), token)
        self.assertNotEqual(push.provider_token(cfg, now=1700009999), token)

    # ----------------------------------------------------------- payloads

    def test_payload_shapes(self):
        approval = push.approval_payload("sid-1", "appr-9", command="rm -rf /tmp/x",
                                        reason="danger", title="demo")
        self.assertEqual(approval["kind"], "approval")
        self.assertEqual(approval["sessionId"], "sid-1")
        self.assertEqual(approval["pendingId"], "appr-9")
        self.assertEqual(approval["action"], {"type": "approval", "id": "appr-9",
                                              "approve": "approve", "deny": "deny"})
        self.assertEqual(approval["aps"]["category"], push.CATEGORY_APPROVAL)
        self.assertEqual(approval["aps"]["alert"]["title"], "需要审批")
        self.assertIn("rm -rf /tmp/x", approval["aps"]["alert"]["body"])
        self.assertEqual(approval["aps"]["sound"], "default")

        ask = push.ask_payload("sid-2", "ask-7", [
            {"question": "Pick one", "header": "Q", "options": []}], title="demo")
        self.assertEqual(ask["kind"], "ask")
        self.assertEqual(ask["pendingId"], "ask-7")
        self.assertEqual(ask["action"], {"type": "ask", "id": "ask-7"})
        self.assertEqual(ask["questionCount"], 1)
        self.assertIn("Pick one", ask["aps"]["alert"]["body"])
        self.assertEqual(ask["aps"]["category"], push.CATEGORY_ASK)

        silent = push.silent_payload("sid-4")
        self.assertEqual(silent["aps"], {"content-available": 1})
        self.assertEqual(silent["kind"], "sync")

        huge = push.ask_payload("s" * 40, "ask-1",
                                [{"question": "Q" * 5000}], title="T" * 500)
        self.assertLessEqual(len(json.dumps(huge, ensure_ascii=False).encode()), 4096)

    # ------------------------------------------------- send / dedupe / 410

    def test_notify_dedupes_same_pending_and_rate_limits(self):
        fake = self._fake_send()
        payload = push.ask_payload("sid-1", "ask-1", [{"question": "Pick one"}])
        with mock.patch.object(push, "_send_http", fake):
            first = push.notify(self.srv, "ask", "sid-1", "ask-1", payload,
                                environ=self.env)
            second = push.notify(self.srv, "ask", "sid-1", "ask-1", payload,
                                 environ=self.env)
            other = push.notify(self.srv, "ask", "sid-1", "ask-2", payload,
                                environ=self.env)
        self.assertEqual(first["sent"], 1)
        self.assertEqual(second["sent"], 0)
        self.assertEqual(other["sent"], 1)
        self.assertEqual(len(self.sent_calls), 2)
        headers = self.sent_calls[0]["headers"]
        self.assertEqual(headers["apns-topic"], "com.wangke.pi.app")
        self.assertEqual(headers["apns-push-type"], "alert")
        self.assertEqual(headers["apns-priority"], "10")
        self.assertIn("apns-expiration", headers)
        # state file is private and never stores a token
        self.assertEqual(SENT_FILE.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(APNS_TOKEN, SENT_FILE.read_text())

        push.RATE_MAX = 1
        with mock.patch.object(push, "_send_http", fake):
            blocked = push.notify(self.srv, "ask", "sid-1", "ask-3", payload,
                                  environ=self.env)
        self.assertEqual(blocked["sent"], 0)
        self.assertEqual(len(self.sent_calls), 2)
        self.assertIn("apns_rate_limited", PUSH_LOG.read_text())

    def test_410_bad_device_token_clears_stored_token(self):
        fake = self._fake_send({"status": 410, "http": "2", "reason": "BadDeviceToken",
                                "rc": 0})
        payload = push.ask_payload("sid-1", "ask-1", [{"question": "Pick one"}])
        with mock.patch.object(push, "_send_http", fake):
            result = push.notify(self.srv, "ask", "sid-1", "ask-1", payload,
                                 environ=self.env)
        self.assertEqual(result["dropped"], 1)
        saved = {d["id"]: d for d in _read_devices()}
        self.assertNotIn("pushToken", saved["fixture-other"])
        self.assertFalse(saved["fixture-other"]["pushEnabled"])
        self.assertEqual(DEVICES_FILE.stat().st_mode & 0o777, 0o600)
        log = PUSH_LOG.read_text()
        self.assertIn("apns_token_cleared", log)
        self.assertNotIn(APNS_TOKEN, log)

    def test_failures_are_logged_structured_without_token_and_never_raise(self):
        payload = push.ask_payload("sid-1", "ask-1", [{"question": "Pick one"}])
        fake = self._fake_send({"status": 503, "http": "2", "reason": "ServiceUnavailable",
                                "rc": 0})
        with mock.patch.object(push, "_send_http", fake):
            result = push.notify(self.srv, "ask", "sid-1", "ask-1", payload,
                                 environ=self.env)
        self.assertEqual(result["sent"], 0)
        log = PUSH_LOG.read_text()
        line = [json.loads(row) for row in log.splitlines() if "apns_failed" in row][-1]
        self.assertEqual(line["status"], 503)
        self.assertEqual(line["reason"], "ServiceUnavailable")
        self.assertEqual(line["device"], "fixture-other")
        self.assertEqual(line["tokenFp"], push._fingerprint(APNS_TOKEN))
        self.assertNotIn(APNS_TOKEN, log)
        # a failed send is not marked as sent, so a later tick can retry
        ok_fake = self._fake_send()
        with mock.patch.object(push, "_send_http", ok_fake):
            retry = push.notify(self.srv, "ask", "sid-1", "ask-1", payload,
                                environ=self.env)
        self.assertEqual(retry["sent"], 1)

        http1 = self._fake_send({"status": 200, "http": "1.1", "reason": "", "rc": 0})
        with mock.patch.object(push, "_send_http", http1):
            push.notify(self.srv, "ask", "sid-1", "ask-2", payload, environ=self.env)
        self.assertIn("apns_http1_ok", PUSH_LOG.read_text())

        boom = self._fake_send(exc=RuntimeError("curl exploded"))
        with mock.patch.object(push, "_send_http", boom):
            crashed = push.notify(self.srv, "ask", "sid-1", "ask-3", payload,
                                  environ=self.env)
        self.assertEqual(crashed["sent"], 0)
        self.assertIn("apns_error", PUSH_LOG.read_text())

    def test_publish_skips_when_payload_too_large_and_logs_no_token(self):
        cfg = push.load_config(self.env)
        big = {"aps": {"alert": {"title": "x" * 5000, "body": "y" * 5000}}}
        with mock.patch.object(push, "_send_http", self._fake_send()):
            result = push.publish(self.srv, cfg, "fixture-other", APNS_TOKEN, big)
        self.assertFalse(result["ok"])
        self.assertEqual(result["skipped"], "payload_too_large")
        self.assertEqual(self.sent_calls, [])

    # ------------------------------------------------------------ trigger

    def _push_srv(self, state, rows=None, pending=None):
        srv = SimpleNamespace(
            TOKEN_FILE=server.TOKEN_FILE, EINK_DIR=EINK,
            as_text=lambda v: "" if v is None else str(v).strip(),
            live_bridges=lambda: {"sid-1": {"port": 8123, "cwd": "/tmp/demo"}},
            bridge_port_for=lambda sid: 8123,
            agent_state=lambda port: state,
            pending_approval=(lambda: pending) if pending is not None else (lambda: None),
            pending_owned_by=lambda port, data: port == 8123 if pending else False,
            ask_boxes=lambda *a: [],
        )
        if rows is not None:
            srv.load_rows = lambda path: (list(rows), {})
        return srv

    def test_background_task_status_never_sends_push(self):
        state = {
            "bg": [
                {"id": "bg-1", "name": "build", "status": "completed", "endTime": 1000},
                {"id": "bg-2", "name": "test", "status": "completed", "endTime": 2000},
                {"id": "bg-3", "name": "deploy", "status": "failed", "endTime": 3000,
                 "error": "boom"},
            ],
        }
        srv = self._push_srv(state)
        env = dict(self.env, PI_PUSH_DELAY_SECONDS="45", PI_PUSH_REMIND_SECONDS="9999")
        fake = self._fake_send()
        with mock.patch.object(push, "_send_http", fake):
            first = push.poll_once(srv, environ=env)
            self.assertEqual(first["events"], 0)
            self.assertEqual(first["sent"], 0)
            push._enqueue_delayed(srv, "bg:sid-1:old", "bg", "sid-1", "old",
                                  {"kind": "bg", "aps": {"alert": {"body": "old"}}},
                                  time.time() - 1)
            sent = push._flush_delayed(srv, time.time() + 120, env)
        self.assertEqual(sent, 0)
        self.assertEqual(self.sent_calls, [])

    def test_unhandled_approval_gets_one_reminder_push(self):
        srv = self._push_srv({"bg": [], "ask": []},
                             pending={"id": "appr-1", "command": "rm -rf /tmp/x", "pid": 42})
        env = dict(self.env, PI_PUSH_DELAY_SECONDS="45", PI_PUSH_REMIND_SECONDS="0")
        fake = self._fake_send()
        with mock.patch.object(push, "_send_http", fake):
            first = push.poll_once(srv, environ=env)
            self.assertEqual(first["sent"], 2)
            self.assertNotIn("reminder", self.sent_calls[0]["body"])
            reminder = self.sent_calls[1]["body"]
            self.assertTrue(reminder.get("reminder"))
            self.assertIn("仍未处理", reminder["aps"]["alert"]["title"])
            second = push.poll_once(srv, environ=env)
            self.assertEqual(second["sent"], 0)

    def test_intercom_baseline_silent_then_new_message_is_digested(self):
        import api

        def row(mid, sender, body):
            return {"type": "custom_message", "id": mid, "customType": "intercom_message",
                    "content": "**From %s**\n\n%s" % (sender, body), "display": True,
                    "details": {"from": {"name": sender}, "message": {"id": mid},
                                "bodyText": body}}

        rows = [row("im-1", "planner", "hello")]
        srv = self._push_srv({"bg": [], "ask": []}, rows=rows)
        env = dict(self.env, PI_PUSH_DELAY_SECONDS="45", PI_PUSH_REMIND_SECONDS="9999")
        fake = self._fake_send()
        with mock.patch.object(push, "_send_http", fake), \
             mock.patch.object(api, "_resolve_path", lambda s, sid: "fixture.jsonl"):
            baseline = push.poll_once(srv, environ=env)
            self.assertEqual(baseline["events"], 0)
            self.assertEqual(len(self.sent_calls), 0)
            rows.append(row("im-2", "planner", "need review"))
            fresh = push.poll_once(srv, environ=env)
            self.assertEqual(fresh["events"], 1)
            self.assertEqual(fresh["sent"], 0)
            sent = push._flush_delayed(srv, time.time() + 120, env)
        self.assertEqual(sent, 1)
        body = self.sent_calls[-1]["body"]
        self.assertEqual(body["kind"], "intercom")
        self.assertTrue(body["digest"])
        self.assertIn("planner", body["aps"]["alert"]["body"])
        self.assertEqual(body["sessionId"], "sid-1")

    def test_intercom_poll_reads_only_the_session_tail(self):
        import api

        work = pathlib.Path(tempfile.mkdtemp(dir=EINK))
        self.addCleanup(shutil.rmtree, work, True)
        path = work / "big.jsonl"

        def row(mid, sender, body):
            return {"type": "custom_message", "id": mid, "customType": "intercom_message",
                    "content": "**From %s**\n\n%s" % (sender, body), "display": True,
                    "details": {"from": {"name": sender}, "message": {"id": mid},
                                "bodyText": body}}

        with path.open("w") as fh:
            for i in range(400):
                fh.write(json.dumps({"type": "message", "id": "m-%d" % i,
                                     "pad": "x" * 200}) + "\n")
            fh.write(json.dumps(row("im-1", "planner", "hello")) + "\n")
        srv = self._push_srv({"bg": [], "ask": []}, rows=[])

        def full_load(_path):
            raise AssertionError("poll_once must not load_rows() the full session")

        srv.load_rows = full_load
        env = dict(self.env, PI_PUSH_DELAY_SECONDS="45", PI_PUSH_REMIND_SECONDS="9999")
        fake = self._fake_send()
        with mock.patch.object(push, "_send_http", fake), \
             mock.patch.object(api, "_resolve_path", lambda s, sid: str(path)):
            baseline = push.poll_once(srv, environ=env)
            self.assertEqual(baseline["events"], 0)
            with path.open("a") as fh:
                fh.write(json.dumps(row("im-2", "planner", "need review")) + "\n")
            fresh = push.poll_once(srv, environ=env)
            self.assertEqual(fresh["events"], 1)
            sent = push._flush_delayed(srv, time.time() + 120, env)
        self.assertEqual(sent, 1)
        self.assertIn("planner", self.sent_calls[-1]["body"]["aps"]["alert"]["body"])

    def test_poll_once_pushes_pending_approval_and_ask_once(self):
        state = {
            "ask": [{"toolCallId": "ask-1", "questions": [{"question": "Pick one"}]}],
            "bg": [{"id": "bg-1", "name": "build", "status": "failed",
                    "endTime": 1700000007000}],
        }
        srv = SimpleNamespace(
            TOKEN_FILE=server.TOKEN_FILE, EINK_DIR=EINK,
            as_text=lambda v: "" if v is None else str(v).strip(),
            live_bridges=lambda: {"sid-1": {"port": 8123, "cwd": "/tmp/demo"}},
            bridge_port_for=lambda sid: 8123,
            agent_state=lambda port: state,
            pending_approval=lambda: {"id": "appr-1", "command": "rm -rf /tmp/x",
                                      "reason": "gate", "pid": 42},
            pending_owned_by=lambda port, data: port == 8123,
            ask_boxes=lambda st, sid, caps, lang: [("ask:ask-1", "<html>")],
        )
        fake = self._fake_send()
        env_d0 = dict(self.env, PI_PUSH_DELAY_SECONDS="0", PI_PUSH_REMIND_SECONDS="9999")
        with mock.patch.object(push, "_send_http", fake):
            first = push.poll_once(srv, environ=env_d0)
            second = push.poll_once(srv, environ=env_d0)
        self.assertEqual(first, {"events": 2, "sent": 2})
        self.assertEqual(second, {"events": 2, "sent": 0})
        self.assertEqual(len(self.sent_calls), 2)
        by_kind = {c["body"]["kind"]: c["body"] for c in self.sent_calls}
        self.assertEqual(set(by_kind), {"approval", "ask"})
        for body in by_kind.values():
            self.assertEqual(body["sessionId"], "sid-1")
        self.assertEqual(by_kind["approval"]["pendingId"], "appr-1")
        self.assertEqual(by_kind["approval"]["action"]["approve"], "approve")
        self.assertEqual(by_kind["ask"]["action"]["id"], "ask-1")
        self.assertEqual(self.sent_calls[0]["token"], APNS_TOKEN)

        # nothing pending anymore → no events, no sends
        quiet = SimpleNamespace(
            TOKEN_FILE=server.TOKEN_FILE, EINK_DIR=EINK,
            as_text=srv.as_text,
            live_bridges=lambda: {"sid-1": {"port": 8123, "cwd": "/tmp/demo"}},
            bridge_port_for=lambda sid: 8123,
            agent_state=lambda port: {"ask": [], "bg": []},
            pending_approval=lambda: {"id": "appr-1", "pid": 99},
            pending_owned_by=lambda port, data: False,
            ask_boxes=lambda *a: [],
        )
        with mock.patch.object(push, "_send_http", fake):
            third = push.poll_once(quiet, environ=env_d0)
        self.assertEqual(third, {"events": 0, "sent": 0})
        self.assertEqual(len(self.sent_calls), 2)


def _raw_to_der(raw: bytes) -> bytes:
    def _int(chunk: bytes) -> bytes:
        chunk = chunk.lstrip(b"\x00") or b"\x00"
        if chunk[0] & 0x80:
            chunk = b"\x00" + chunk
        return b"\x02" + bytes([len(chunk)]) + chunk

    body = _int(raw[:32]) + _int(raw[32:])
    return b"\x30" + bytes([len(body)]) + body


if __name__ == "__main__":
    unittest.main()
