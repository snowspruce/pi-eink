"""Tests for the agent-autoloop bridge (viewer/autoloop.py + /api/v1/autoloop).

Same temp HOME / real `server.Handler` pattern as test_api.py plus a tiny stub hub
that records every request; the real hub on 127.0.0.1:3350 is never contacted.
"""

import datetime
import hashlib
import json
import os
import pathlib
import sys
import tempfile
import threading
import time
import types
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_server as base  # noqa: E402  (sets up the temp HOME first)
from contract import SchemaValidator  # noqa: E402

server = base.server
autoloop = server.autoloop
push = server.push
TOKEN = "a" * 32
READONLY_TOKEN = "d" * 43
OWNER_KEY = "owner-secret-for-tests"


class StubHub(BaseHTTPRequestHandler):
    requests: list = []
    state_payload: dict = {"cards": [], "recentCards": [], "totals": {}, "spending": {}}
    state_status: int = 200
    post_response: tuple = (200, {"changed": True, "state": "decided"})
    post_delay: float = 0.0

    def log_message(self, format, *args):
        pass

    def do_GET(self):
        StubHub.requests.append({"method": "GET", "path": self.path, "body": "",
                                 "authorization": self.headers.get("Authorization", "")})
        self._reply(StubHub.state_status, StubHub.state_payload)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        StubHub.requests.append({"method": "POST", "path": self.path,
                                 "body": raw.decode("utf-8", "replace"),
                                 "authorization": self.headers.get("Authorization", "")})
        if StubHub.post_delay:
            time.sleep(StubHub.post_delay)
        status, payload = StubHub.post_response
        self._reply(status, payload)

    def _reply(self, status, payload):
        body = payload if isinstance(payload, bytes) else json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


class Viewer:
    def __init__(self):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def api_request(port, path, method="GET", token=None, body=None, headers=None, timeout=10):
    import http.client

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    hdrs = {"User-Agent": "AutoloopTest/1.0"}
    if token is not None:
        hdrs["Authorization"] = "Bearer " + token
    payload = None
    if body is not None:
        payload = json.dumps(body).encode("utf-8")
        hdrs["Content-Type"] = "application/json"
    if headers:
        hdrs.update(headers)
    conn.request(method, path, body=payload, headers=hdrs)
    res = conn.getresponse()
    data = res.read()
    status = res.status
    conn.close()
    return status, data


def api_raw(port, path, data, token=None):
    """Raw POST (malformed / oversize bodies) → (status, headers, body)."""
    import http.client

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    hdrs = {"User-Agent": "AutoloopTest/1.0", "Content-Type": "application/json"}
    if token is not None:
        hdrs["Authorization"] = "Bearer " + token
    conn.request("POST", path, body=data, headers=hdrs)
    res = conn.getresponse()
    out = (res.status, {k.lower(): v for k, v in res.getheaders()}, res.read())
    conn.close()
    return out


def iso_ago(seconds: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - seconds))


def card_row(card_id=56, **overrides):
    row = {
        "id": card_id, "version": 2, "kind": "ask", "state": "open",
        "title": "选一个颜色", "text": "试跑：选一个颜色", "options": ["蓝色", "绿色"],
        "recommend": 1, "rule": "试跑规则", "lane": "", "tags": ["demo"],
        "createdAt": iso_ago(10), "decidedAt": None, "closedAt": None,
        "choice": None, "answer": None, "by": None,
        "link": "https://ops.huajia.cn/c/secret", "ref": "om_x", "about": "a",
        "result": "r", "fyi": False,
    }
    row.update(overrides)
    return row


def hub_state(cards=None, recent=None, totals=None, spending=None):
    return {
        "cards": cards or [],
        "recentCards": recent or [],
        "totals": totals if totals is not None else {
            "running": 1, "queued": 2, "doneToday": 3, "attention": len(cards or [])},
        "spending": spending if spending is not None else {
            "today": {"rounds": 1, "tokens": 10, "cached": 0, "cost": 0,
                      "missingTokens": 0, "missingCost": 0}},
    }


class AutoloopHarness(unittest.TestCase):
    """Starts a stub hub + per-test config/key/state files + patched server paths."""

    @classmethod
    def setUpClass(cls):
        cls.hub_httpd = ThreadingHTTPServer(("127.0.0.1", 0), StubHub)
        cls.hub_url = "http://127.0.0.1:%d" % cls.hub_httpd.server_address[1]
        cls.hub_thread = threading.Thread(target=cls.hub_httpd.serve_forever, daemon=True)
        cls.hub_thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.hub_httpd.shutdown()
        cls.hub_httpd.server_close()

    def setUp(self):
        StubHub.requests = []
        StubHub.state_payload = hub_state()
        StubHub.state_status = 200
        StubHub.post_response = (200, {"changed": True, "state": "decided"})
        StubHub.post_delay = 0.0
        self.tmp = tempfile.TemporaryDirectory(prefix="pi-autoloop-")
        self.root = pathlib.Path(self.tmp.name)
        self.config = self.root / "autoloop.json"
        self.state = self.root / "autoloop-notified.json"
        self.keyfile = self.root / "hub-config.json"
        self.keyfile.write_text(json.dumps({"owner": OWNER_KEY}))
        self.srv = types.SimpleNamespace(AUTOLOOP_CONFIG=self.config,
                                         AUTOLOOP_STATE=self.state)

    def tearDown(self):
        autoloop.reset(self.srv)
        self.tmp.cleanup()

    def write_config(self, **overrides):
        cfg = {"enabled": True, "url": self.hub_url,
               "owner_key_path": str(self.keyfile), "poll_secs": 20}
        cfg.update(overrides)
        self.config.write_text(json.dumps(cfg))

    def hub_posts(self):
        return [r for r in StubHub.requests if r["method"] == "POST"]


class AutoloopUnit(AutoloopHarness):
    def test_allowed_url_only_loopback_or_https(self):
        self.assertTrue(autoloop.allowed_url("http://127.0.0.1:3350"))
        self.assertTrue(autoloop.allowed_url("http://localhost:3350"))
        self.assertTrue(autoloop.allowed_url("http://[::1]:3350"))
        self.assertTrue(autoloop.allowed_url("https://hub.example.com"))
        self.assertFalse(autoloop.allowed_url("http://hub.example.com"))
        self.assertFalse(autoloop.allowed_url("http://192.168.1.9:3350"))
        self.assertFalse(autoloop.allowed_url("file:///etc/passwd"))

    def test_missing_config_is_disabled_shape(self):
        out = autoloop.overview(self.srv, "full")
        self.assertEqual(out, {"enabled": False, "ok": False, "error": "disabled",
                               "cards": [], "recent": [], "status": None,
                               "mappingErrors": []})
        self.assertIsNone(autoloop.start_watcher(self.srv))

    def test_invalid_url_disables_before_anything_sent(self):
        self.write_config(url="http://hub.example.com:3350")
        cfg = autoloop.load_config(self.srv)
        self.assertFalse(cfg["enabled"])
        self.assertEqual(cfg["error"], "invalid_url")
        self.assertIsNone(autoloop.start_watcher(self.srv))
        out = autoloop.overview(self.srv, "full")
        self.assertEqual((out["enabled"], out["ok"], out["error"]),
                         (False, False, "invalid_url"))
        self.assertEqual(StubHub.requests, [])

    def test_first_poll_pending_has_null_ok(self):
        self.write_config()
        out = autoloop.overview(self.srv, "full")
        self.assertEqual((out["enabled"], out["ok"], out["error"]),
                         (True, None, None))
        self.assertEqual((out["cards"], out["recent"], out["status"]), ([], [], None))

    def test_owner_key_missing_reported_and_never_sent(self):
        self.write_config(owner_key_path=str(self.root / "missing.json"))
        autoloop.poll_once(self.srv)
        out = autoloop.overview(self.srv, "full")
        self.assertEqual((out["ok"], out["error"]), (False, "owner_key_missing"))
        self.assertEqual(StubHub.requests, [])

    def test_hub_state_status_mapping(self):
        self.write_config()
        StubHub.state_status = 401
        StubHub.state_payload = {"error": "要本人自己的密钥"}
        autoloop.poll_once(self.srv)
        self.assertEqual(autoloop.overview(self.srv, "full")["error"], "hub_auth_failed")
        StubHub.state_status = 200
        StubHub.state_payload = b"not json"
        autoloop.poll_once(self.srv)
        self.assertEqual(autoloop.overview(self.srv, "full")["error"], "hub_bad_response")

    def test_card_whitelist_and_recent_truncation(self):
        self.write_config()
        raw = card_row(56)
        raw["extra_field"] = "x"
        recent = [card_row(i, state="done") for i in range(100, 112)]
        StubHub.state_payload = hub_state(
            cards=[raw], recent=recent,
            totals={"running": 1, "queued": 2, "doneToday": 3, "attention": 4},
            spending={"today": {"rounds": 2, "tokens": 9, "cached": 1, "cost": 1.25,
                                "missingTokens": 0, "missingCost": 0}})
        autoloop.poll_once(self.srv)
        out = autoloop.overview(self.srv, "full")
        self.assertEqual(len(out["cards"]), 1)
        card = out["cards"][0]
        self.assertEqual(set(card), set(autoloop.CARD_KEYS))
        # Step 2 (CONTROL_PLANE_STEP2_SPEC §5): `result` is exposed as a summary;
        # everything that identifies or links the hub card stays out.
        for forbidden in ("link", "ref", "about", "fyi", "extra_field"):
            self.assertNotIn(forbidden, card)
        self.assertEqual(card["result"], "r")
        self.assertEqual(card["id"], 56)
        self.assertEqual(card["recommend"], 1)
        self.assertEqual(len(out["recent"]), autoloop.RECENT_LIMIT)
        self.assertEqual(set(out["recent"][0]), set(autoloop.RECENT_KEYS))
        self.assertEqual(out["recent"][0]["result"], "r")
        status = out["status"]
        self.assertEqual(set(status), {"running", "queued", "doneToday", "openCards",
                                       "costToday", "costMissing", "updatedAt"})
        self.assertEqual((status["running"], status["queued"], status["doneToday"],
                          status["openCards"]), (1, 2, 3, 4))
        self.assertEqual(status["costToday"], 1.25)
        self.assertEqual(status["costMissing"], 0)
        self.assertIsInstance(status["updatedAt"], int)

    def test_cost_today_is_null_when_missing_cost_positive(self):
        self.write_config()
        StubHub.state_payload = hub_state(spending={"today": {
            "rounds": 7, "tokens": 1, "cached": 0, "cost": 0,
            "missingTokens": 2, "missingCost": 7}})
        autoloop.poll_once(self.srv)
        status = autoloop.overview(self.srv, "full")["status"]
        self.assertIsNone(status["costToday"])
        self.assertEqual(status["costMissing"], 7)

    def test_notice_closed_at_kept_and_bad_cards_dropped(self):
        self.write_config()
        closed = card_row(57, kind="notice", state="closed", decidedAt=None,
                          closedAt="2026-12-30T05:00:00Z", options=["已处理"])
        bad = card_row(0)
        bad2 = {"title": "no id"}
        StubHub.state_payload = hub_state(cards=[closed, bad, bad2])
        autoloop.poll_once(self.srv)
        cards = autoloop.overview(self.srv, "full")["cards"]
        self.assertEqual([c["id"] for c in cards], [57])
        self.assertEqual(cards[0]["closedAt"], "2026-12-30T05:00:00Z")
        self.assertIsNone(cards[0]["decidedAt"])
        self.assertIsNone(cards[0]["choice"])

    def test_readonly_overview_hides_cards_but_keeps_status(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)], totals={
            "running": 0, "queued": 0, "doneToday": 2, "attention": 1})
        autoloop.poll_once(self.srv)
        out = autoloop.overview(self.srv, "readonly")
        self.assertEqual(out["cards"], [])
        self.assertEqual(out["recent"], [])
        self.assertEqual(out["status"]["openCards"], 1)
        self.assertTrue(out["ok"])

    def test_older_generation_cannot_overwrite_newer_snapshot(self):
        gen1 = autoloop._next_gen(self.srv)
        gen2 = autoloop._next_gen(self.srv)
        snap2 = {"enabled": True, "ok": True, "error": None, "cards": [],
                 "recent": [], "status": None, "fetched_at": 2}
        snap1 = dict(snap2, fetched_at=1)
        self.assertTrue(autoloop._commit(self.srv, gen2, snap2))
        self.assertFalse(autoloop._commit(self.srv, gen1, snap1))
        self.assertEqual(autoloop.snapshot(self.srv)["fetched_at"], 2)

    def test_autoloop_payload_shape_strings(self):
        payload = push.autoloop_payload({
            "id": 56, "kind": "ask", "title": "群里回复草稿确认", "text": "t",
            "rule": "苏河汇钉钉群", "state": "open"})
        self.assertEqual(payload["kind"], "autoloop")
        self.assertEqual(payload["cardId"], "56")
        self.assertEqual(payload["action"], {"type": "autoloop", "id": "56"})
        self.assertEqual(payload["aps"]["category"], push.CATEGORY_AUTOLOOP)
        self.assertEqual(payload["aps"]["alert"]["subtitle"], "苏河汇钉钉群")
        self.assertEqual(payload["aps"]["alert"]["title"], "等你拍板")
        bare = push.autoloop_payload({"id": 7, "kind": "ask", "title": "",
                                      "text": "用正文", "rule": None})
        self.assertEqual(bare["aps"]["alert"]["body"], "用正文")
        self.assertEqual(bare["aps"]["alert"]["subtitle"], "")

    def test_notify_wrapper_holds_the_notify_lock(self):
        seen = {}

        def fake_notify_locked(srv, kind, session_id, pending_id, payload, **kwargs):
            seen["locked"] = push._NOTIFY_LOCK.locked()
            return {"sent": 1}

        with mock.patch.object(push, "_notify_locked", fake_notify_locked):
            result = push.notify(self.srv, "autoloop", "autoloop", "al-1", {})
        self.assertEqual(result, {"sent": 1})
        self.assertTrue(seen.get("locked"))


class AutoloopPush(AutoloopHarness):
    def test_first_poll_baselines_without_push(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_not_called()
        saved = json.loads(self.state.read_text())
        self.assertEqual(saved["seen"], [56])
        self.assertTrue(saved["lastOkAt"])

    def test_restart_catchup_pushes_card_created_after_last_ok(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "lastOkAt": iso_ago(120)}))
        StubHub.state_payload = hub_state(cards=[card_row(57, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_called_once()
        args = notify.call_args.args
        self.assertEqual(args[:4], (self.srv, "autoloop", "autoloop", "al-57"))
        self.assertEqual(args[4]["cardId"], "57")
        self.assertEqual(args[4]["aps"]["category"], "PI_AUTOLOOP")

    def test_card_older_than_last_ok_is_baseline_not_pushed(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "lastOkAt": iso_ago(30)}))
        StubHub.state_payload = hub_state(cards=[card_row(58, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_not_called()
        self.assertIn(58, json.loads(self.state.read_text())["seen"])

    def test_seen_card_is_not_pushed_again(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [56], "lastOkAt": iso_ago(120)}))
        StubHub.state_payload = hub_state(cards=[card_row(56, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_not_called()

    def test_no_devices_keeps_pending_and_retries(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "lastOkAt": iso_ago(120)}))
        StubHub.state_payload = hub_state(cards=[card_row(56, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 0,
                                                             "skipped": "no_devices"}):
            autoloop.poll_once(self.srv)
        saved = json.loads(self.state.read_text())
        self.assertNotIn(56, saved["seen"])
        self.assertEqual(saved["pending"], [56])
        # second poll: notify succeeds and the pending card is marked seen
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_called_once()
        saved = json.loads(self.state.read_text())
        self.assertIn(56, saved["seen"])
        self.assertEqual(saved["pending"], [])

    def test_pending_survives_restart(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "pending": [56],
                                          "lastOkAt": iso_ago(5)}))
        StubHub.state_payload = hub_state(cards=[card_row(56, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_called_once()

    def test_pending_is_cleared_when_card_closes(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "pending": [56],
                                          "lastOkAt": iso_ago(5)}))
        StubHub.state_payload = hub_state(cards=[])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_not_called()
        self.assertEqual(json.loads(self.state.read_text())["pending"], [])

    def test_dropped_bad_token_marks_seen(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "lastOkAt": iso_ago(120)}))
        StubHub.state_payload = hub_state(cards=[card_row(56, createdAt=iso_ago(60))])
        with mock.patch.object(push, "notify", return_value={"sent": 0, "dropped": 1}):
            autoloop.poll_once(self.srv)
        self.assertIn(56, json.loads(self.state.read_text())["seen"])

    def test_unknown_kind_and_stale_cards_are_absorbed(self):
        self.write_config()
        self.state.write_text(json.dumps({"seen": [], "lastOkAt": iso_ago(120)}))
        StubHub.state_payload = hub_state(cards=[
            card_row(60, kind="other", createdAt=iso_ago(60)),
            card_row(61, createdAt=iso_ago(25 * 3600)),
        ])
        with mock.patch.object(push, "notify", return_value={"sent": 1}) as notify:
            autoloop.poll_once(self.srv)
        notify.assert_not_called()
        saved = json.loads(self.state.read_text())
        self.assertEqual(saved["seen"], [60, 61])


class AutoloopApi(AutoloopHarness):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.viewer = Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()
        super().tearDownClass()

    def setUp(self):
        super().setUp()
        self.devices_file = server.TOKEN_FILE.parent / "devices.json"
        self._saved_devices = (self.devices_file.read_bytes()
                               if self.devices_file.exists() else None)
        self.devices_file.parent.mkdir(parents=True, exist_ok=True)
        self.devices_file.write_text(json.dumps({"devices": [{
            "id": "fixture-readonly", "name": "Reader", "token": READONLY_TOKEN,
            "caps": "readonly", "createdAt": 1700000002000}]}, ensure_ascii=False))
        os.chmod(self.devices_file, 0o600)
        self.patches = [
            mock.patch.object(server, "AUTOLOOP_CONFIG", self.config),
            mock.patch.object(server, "AUTOLOOP_STATE", self.state),
        ]
        for item in self.patches:
            item.start()
        autoloop.reset(server)
        server.api.clear_api_caches()

    def tearDown(self):
        autoloop.reset(server)
        for item in reversed(self.patches):
            item.stop()
        if self._saved_devices is None:
            try:
                self.devices_file.unlink()
            except FileNotFoundError:
                pass
        else:
            self.devices_file.write_bytes(self._saved_devices)
        super().tearDown()

    def get(self, path, token=TOKEN):
        status, raw = api_request(self.viewer.port, path, token=token)
        return status, json.loads(raw or b"{}")

    def post(self, path, body, token=TOKEN):
        status, raw = api_request(self.viewer.port, path, "POST", token=token, body=body)
        return status, json.loads(raw or b"{}")

    def test_disabled_shape(self):
        self.config.write_text(json.dumps({"enabled": False}))
        status, payload = self.get("/api/v1/autoloop")
        self.assertEqual(status, 200)
        self.assertEqual(payload, {"enabled": False, "ok": False, "error": "disabled",
                                   "cards": [], "recent": [], "status": None,
                                   "mappingErrors": []})
        self.assertEqual(SchemaValidator().validate(payload, "AutoloopOverview"), [])

    def test_first_poll_pending_http_shape(self):
        self.write_config()
        status, payload = self.get("/api/v1/autoloop")
        self.assertEqual(status, 200)
        self.assertEqual((payload["enabled"], payload["ok"], payload["error"]),
                         (True, None, None))

    def test_readonly_sees_status_only_and_post_is_blocked_without_hub_call(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        autoloop.poll_once(server)
        StubHub.requests.clear()
        status, payload = self.get("/api/v1/autoloop", token=READONLY_TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(payload["cards"], [])
        self.assertEqual(payload["recent"], [])
        self.assertEqual(payload["status"]["openCards"], 1)
        status, payload = self.post("/api/v1/autoloop/cards/56/answer",
                                    {"choice": 1}, token=READONLY_TOKEN)
        self.assertEqual(status, 403)
        self.assertEqual(payload, {"ok": False, "error": "readonly"})
        self.assertEqual(StubHub.requests, [])

    def test_full_sees_whitelisted_cards(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56, choice=0)])
        autoloop.poll_once(server)
        status, payload = self.get("/api/v1/autoloop")
        self.assertEqual(status, 200)
        self.assertEqual(len(payload["cards"]), 1)
        card = payload["cards"][0]
        self.assertEqual(set(card), set(autoloop.CARD_KEYS))
        self.assertEqual(card["choice"], 0)
        self.assertEqual(SchemaValidator().validate(payload, "AutoloopOverview"), [])

    def test_answer_success_forwards_zero_based_choice(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        autoloop.poll_once(server)
        StubHub.requests.clear()
        StubHub.post_response = (200, {"changed": True, "state": "decided"})
        status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0})
        self.assertEqual(status, 200, payload)
        self.assertEqual(payload, {"ok": True, "changed": True, "state": "decided"})
        self.assertEqual(
            SchemaValidator().validate(payload, "AutoloopActionResponse"), [])
        posts = self.hub_posts()
        self.assertEqual(len(posts), 1)
        self.assertEqual(posts[0]["path"], "/v1/cards/56/answer")
        self.assertEqual(json.loads(posts[0]["body"]), {"choice": 0})
        self.assertEqual(posts[0]["authorization"], "Bearer " + OWNER_KEY)
        gets = [r for r in StubHub.requests if r["method"] == "GET"]
        self.assertGreaterEqual(len(gets), 1)  # refresh_now after the decision

    def test_answer_text_and_resolve_forwarding(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        autoloop.poll_once(server)
        StubHub.requests.clear()
        status, payload = self.post("/api/v1/autoloop/cards/56/answer",
                                    {"text": "  改绿色  "})
        self.assertEqual(status, 200, payload)
        self.assertEqual(json.loads(self.hub_posts()[0]["body"]), {"text": "改绿色"})
        StubHub.post_response = (200, {"changed": True})
        status, payload = self.post("/api/v1/autoloop/cards/56/resolve",
                                    {"reason": "  用颜色二 "})
        self.assertEqual(status, 200, payload)
        self.assertEqual(payload, {"ok": True, "changed": True, "state": None})
        last = self.hub_posts()[-1]
        self.assertEqual(last["path"], "/v1/cards/56/resolve")
        self.assertEqual(json.loads(last["body"]), {"reason": "用颜色二"})

    def test_already_answered_and_hub_error_mapping(self):
        self.write_config()
        autoloop.poll_once(server)
        cases = [
            ((200, {"changed": False, "state": "decided"}), 409, "already_answered"),
            ((404, {"error": "没有这张卡片"}), 404, "card_not_found"),
            ((400, {"error": "写一句处理结果"}), 400, "invalid_request"),
            ((401, {"error": "要本人自己的密钥"}), 502, "hub_auth_failed"),
            ((500, {"error": "boom"}), 502, "hub_bad_response"),
        ]
        for response, want_status, want_error in cases:
            StubHub.post_response = response
            status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 1})
            self.assertEqual(status, want_status, (response, payload))
            self.assertEqual(payload, {"ok": False, "error": want_error})

    def test_invalid_card_id_and_body_never_reach_hub(self):
        self.write_config()
        autoloop.poll_once(server)
        StubHub.requests.clear()
        for bad_id in ("abc", "0", "-1"):
            status, payload = self.post("/api/v1/autoloop/cards/%s/answer" % bad_id,
                                        {"choice": 1})
            self.assertEqual(status, 400, (bad_id, payload))
            self.assertEqual(payload["error"], "invalid_request")
        for body in ({"choice": 1, "text": "x"}, {}, {"choice": "1"},
                     {"choice": True}, {"choice": -1}, {"text": ""},
                     {"text": "x" * 501}):
            status, payload = self.post("/api/v1/autoloop/cards/56/answer", body)
            self.assertEqual(status, 400, (body, payload))
            self.assertEqual(payload["error"], "invalid_request")
        for body in ({"reason": ""}, {"reason": "   "}, {"reason": "x" * 1001}, {}):
            status, payload = self.post("/api/v1/autoloop/cards/56/resolve", body)
            self.assertEqual(status, 400, (body, payload))
        self.assertEqual(StubHub.requests, [])

    def test_disabled_post_returns_404(self):
        self.config.write_text(json.dumps({"enabled": False}))
        status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0})
        self.assertEqual(status, 404)
        self.assertEqual(payload, {"ok": False, "error": "not_found"})

    def test_owner_key_missing_post_reports_502(self):
        self.write_config(owner_key_path=str(self.root / "missing.json"))
        status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0})
        self.assertEqual(status, 502)
        self.assertEqual(payload, {"ok": False, "error": "owner_key_missing"})

    def test_timeout_reconciles_against_state(self):
        self.write_config()
        autoloop.poll_once(server)
        StubHub.post_delay = 0.4
        StubHub.state_payload = hub_state(cards=[])  # card no longer open: decision applied
        with mock.patch.object(autoloop, "HUB_TIMEOUT", 0.15):
            status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0})
        self.assertEqual(status, 200, payload)
        self.assertEqual(payload, {"ok": True, "changed": True, "state": None})

    def test_timeout_with_card_still_open_is_502(self):
        self.write_config()
        autoloop.poll_once(server)
        StubHub.post_delay = 0.4
        StubHub.state_payload = hub_state(cards=[card_row(56)])  # still open
        with mock.patch.object(autoloop, "HUB_TIMEOUT", 0.15):
            status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0})
        self.assertEqual(status, 502, payload)
        self.assertEqual(payload, {"ok": False, "error": "hub_unreachable"})


def audit_lines(path):
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()
            if line.strip()]


class AutoloopStep2Unit(AutoloopHarness):
    """WP2 primitives: shared clip helper, key sets, response cap, audit storage."""

    def test_key_sets_are_20_and_12(self):
        self.assertEqual(len(autoloop.CARD_KEYS), 20)
        self.assertEqual(len(autoloop.RECENT_KEYS), 12)
        self.assertTrue({"result", "lineId", "lineName"} <= set(autoloop.CARD_KEYS))
        self.assertTrue({"result", "lineId", "lineName"} <= set(autoloop.RECENT_KEYS))
        for forbidden in ("link", "ref", "about", "fyi"):
            self.assertNotIn(forbidden, autoloop.CARD_KEYS)
            self.assertNotIn(forbidden, autoloop.RECENT_KEYS)

    def test_clip_text_is_shared_and_marks_the_cut(self):
        self.assertEqual(push.clip_text(None, 5), "")
        self.assertEqual(push.clip_text("abcde", 5), "abcde")
        self.assertEqual(push.clip_text("abcdef", 5), "abcd…")
        # push alerts still flatten newlines; the public helper keeps them.
        self.assertEqual(push._clip("a\nb", 10), "a b")
        self.assertEqual(push.clip_text("a\nb", 10), "a\nb")
        self.assertEqual(push._clip("a\nbcdefg", 5), "a bc…")
        # A zero budget is the last resort of `_fit_response`: it must shrink.
        self.assertEqual(push.clip_text("abcd", 0), "")
        self.assertEqual(push.clip_text("abcd", -1), "")
        self.assertEqual(push.clip_text("abcd", 1), "…")

    def test_digest_never_raises_and_a_good_write_replays_the_queue(self):
        # JSON accepts lone surrogates; hashing them must not turn into a 500.
        # Built at runtime: a surrogate escape in source breaks the module import.
        lone = chr(0xD800)
        sha, size = autoloop._digest(lone)
        self.assertEqual((len(sha), size), (64, 3))
        autoloop.audit(self.srv, "r0", None, 56, "answer", "autoloop.rejected",
                       {"text": lone}, 400)
        self.assertEqual([r["requestId"] for r in audit_lines(autoloop.audit_path(self.srv))],
                         ["r0"])
        # Queued by a failed write, replayed by the next successful one even
        # without a watcher (autoloop disabled).
        (self.root / "audit.log").unlink()
        (self.root / "audit.log").mkdir()
        autoloop.audit(self.srv, "r1", None, 56, "answer", "autoloop.answer",
                       {"choice": 1}, 200)
        (self.root / "audit.log").rmdir()
        self.assertTrue(autoloop.audit_retry_path(self.srv).exists())
        autoloop.audit(self.srv, "r2", None, 56, "answer", "autoloop.answer",
                       {"choice": 1}, 200)
        # The new line lands first; the replayed one follows it.
        self.assertEqual([r["requestId"] for r in audit_lines(autoloop.audit_path(self.srv))],
                         ["r2", "r1"])
        self.assertEqual(json.loads(autoloop.audit_retry_path(self.srv).read_text(
            encoding="utf-8"))["pending"], [])

    def test_overview_caps_text_cards_and_result_length(self):
        payload = hub_state(
            cards=[card_row(56, text="文" * 3000, result="r" * 400)],
            recent=[card_row(55, result="结" * 400)])
        snap = autoloop._build_snapshot(payload, 1700000000)
        self.assertEqual(len(snap["cards"][0]["text"]), autoloop.CARD_TEXT_MAX)
        self.assertEqual(snap["cards"][0]["result"], "r" * 159 + "…")
        self.assertEqual(len(snap["recent"][0]["result"]), autoloop.RESULT_MAX)
        self.assertEqual(snap["recent"][0]["lineId"], "")
        self.assertEqual(snap["recent"][0]["lineName"], "")

    def test_overview_caps_open_cards_and_total_bytes(self):
        cards = [card_row(index, text="字" * 2000) for index in range(1, 61)]
        recent = [card_row(1000 + index, result="果" * 160) for index in range(10)]
        payload = hub_state(cards=cards, recent=recent)
        self.write_config()
        autoloop._commit(self.srv, autoloop._next_gen(self.srv),
                         autoloop._build_snapshot(payload, 1700000000))
        out = autoloop.overview(self.srv, "full")
        self.assertEqual(len(out["cards"]), autoloop.OPEN_CARDS_MAX)
        size = len(json.dumps(out, ensure_ascii=False).encode("utf-8"))
        self.assertLessEqual(size, autoloop.RESPONSE_MAX_BYTES, size)
        # The byte cap trims the response copies only; the snapshot keeps its text.
        self.assertLess(len(out["cards"][0]["text"]), 2000)
        self.assertEqual(len(autoloop.snapshot(self.srv)["cards"][0]["text"]), 2000)

    def test_audit_append_creates_0600_file(self):
        self.assertTrue(autoloop._audit_append(self.srv, {"event": "autoloop.answer"}))
        path = autoloop.audit_path(self.srv)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(audit_lines(path), [{"event": "autoloop.answer"}])

    def test_audit_rotates_at_cap_keeping_three_backups(self):
        # ~49-byte lines; a 700-byte cap rotates every 15 lines, so 70 lines means four
        # rotations and the oldest generation (lines 0-14) is dropped.
        with mock.patch.object(autoloop, "AUDIT_MAX_BYTES", 700):
            for index in range(70):
                self.assertTrue(autoloop._audit_append(
                    self.srv, {"event": "t", "n": index, "pad": "x" * 20}))
        names = sorted(p.name for p in self.root.glob("audit.log*"))
        self.assertEqual(names, ["audit.log", "audit.log.1", "audit.log.2", "audit.log.3"])
        records = []
        for name in ("audit.log.3", "audit.log.2", "audit.log.1", "audit.log"):
            records += audit_lines(self.root / name)
        numbers = [r["n"] for r in records]
        self.assertEqual(numbers, list(range(15, 70)))
        self.assertLessEqual((self.root / "audit.log").stat().st_size, 700)

    def test_audit_failure_is_queued_logged_and_flushed_by_the_watcher(self):
        # A directory in place of the log makes every append fail, like a full disk.
        (self.root / "audit.log").mkdir()
        autoloop.audit(self.srv, "r1", None, 56, "answer", "autoloop.answer",
                       {"choice": 1}, 200)
        autoloop.audit(self.srv, "r2", None, 56, "answer", "autoloop.rejected",
                       {"choice": 1}, 409)
        queued = json.loads(autoloop.audit_retry_path(self.srv).read_text(encoding="utf-8"))
        self.assertEqual([r["requestId"] for r in queued["pending"]], ["r1", "r2"])
        log = (server.TOKEN_FILE.parent / "push.log").read_text(encoding="utf-8")
        self.assertEqual(log.count('"event":"audit_error"'), 2)
        # Nothing to flush while the disk is still "full".
        self.assertEqual(autoloop.audit_retry_flush(self.srv), 0)
        (self.root / "audit.log").rmdir()
        self.assertEqual(autoloop.audit_retry_flush(self.srv), 2)
        self.assertEqual(autoloop.audit_retry_flush(self.srv), 0)
        self.assertEqual(json.loads(autoloop.audit_retry_path(self.srv).read_text(
            encoding="utf-8"))["pending"], [])
        self.assertEqual([r["requestId"] for r in audit_lines(autoloop.audit_path(self.srv))],
                         ["r1", "r2"])


class AutoloopStep2Api(AutoloopApi):
    """WP2 over HTTP: 20/12-key views and one audit line per request."""

    def audit(self):
        return audit_lines(autoloop.audit_path(server))

    def test_views_carry_result_line_fields_and_pass_the_schema(self):
        self.write_config()
        StubHub.state_payload = hub_state(
            cards=[card_row(56, text="字" * 3000, result="r" * 400)],
            recent=[card_row(55, result="结" * 400, link="https://x.invalid/c/secret")])
        autoloop.poll_once(server)
        status, payload = self.get("/api/v1/autoloop")
        self.assertEqual(status, 200)
        card, recent = payload["cards"][0], payload["recent"][0]
        self.assertEqual(set(card), set(autoloop.CARD_KEYS))
        self.assertEqual(set(recent), set(autoloop.RECENT_KEYS))
        self.assertEqual(len(card["text"]), autoloop.CARD_TEXT_MAX)
        self.assertEqual(card["result"], "r" * 159 + "…")
        self.assertEqual(recent["result"], "结" * 159 + "…")
        self.assertEqual((recent["lineId"], recent["lineName"]), ("", ""))
        self.assertEqual(SchemaValidator().validate(payload, "AutoloopOverview"), [])

    def test_one_audit_line_per_request_with_matching_request_id(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        autoloop.poll_once(server)
        seen = []

        def post(path, body, want_status, want_event):
            status, headers, raw = api_raw(self.viewer.port, "/api/v1" + path,
                                           json.dumps(body).encode("utf-8"), token=TOKEN)
            self.assertEqual(status, want_status, raw)
            self.assertIn("x-request-id", headers)
            seen.append((headers["x-request-id"], want_status, want_event))

        def raw(data, want_status, want_event):
            status, headers, raw_body = api_raw(self.viewer.port,
                                                "/api/v1/autoloop/cards/56/answer", data,
                                                token=TOKEN)
            self.assertEqual(status, want_status, raw_body)
            seen.append((headers["x-request-id"], want_status, want_event))

        StubHub.post_response = (200, {"changed": True, "state": "decided"})
        post("/autoloop/cards/56/answer", {"choice": 1}, 200, "autoloop.answer")
        post("/autoloop/cards/56/answer", {"text": "  改绿色  "}, 200, "autoloop.answer")
        StubHub.post_response = (200, {"changed": True, "state": "closed"})
        post("/autoloop/cards/56/resolve", {"reason": "用颜色二"}, 200, "autoloop.resolve")
        StubHub.post_response = (200, {"changed": False, "state": "decided"})
        post("/autoloop/cards/56/answer", {"choice": 1}, 409, "autoloop.rejected")
        post("/autoloop/cards/56/answer", {"choice": 1, "text": "x"}, 400, "autoloop.rejected")
        StubHub.post_response = (200, {"changed": True})
        post("/autoloop/cards/abc/answer", {"choice": 1}, 400, "autoloop.rejected")
        StubHub.post_response = (401, {"error": "要本人自己的密钥"})
        post("/autoloop/cards/56/answer", {"choice": 1}, 502, "autoloop.hub_error")
        raw(b'{"choice": 1, "text": "' + b"x" * (autoloop.BODY_MAX) + b'"}', 413,
            "autoloop.bad_request")
        raw(b"{not json", 400, "autoloop.bad_request")
        StubHub.post_response = (200, {"changed": True})
        StubHub.post_delay = 0.4
        StubHub.state_payload = hub_state(cards=[card_row(56)])  # still open: not applied
        with mock.patch.object(autoloop, "HUB_TIMEOUT", 0.15):
            post("/autoloop/cards/56/answer", {"choice": 0}, 502, "autoloop.hub_error")
        StubHub.post_delay = 0
        self.config.write_text(json.dumps({"enabled": False}))
        post("/autoloop/cards/56/answer", {"choice": 1}, 404, "autoloop.rejected")
        self.write_config()

        lines = self.audit()
        self.assertEqual(len(lines), len(seen), json.dumps(lines, ensure_ascii=False))
        self.assertEqual([(entry["requestId"], entry["httpStatus"], entry["event"]) for entry in lines], seen)
        self.assertEqual(len({entry["requestId"] for entry in lines}), len(seen))
        first, second, third = lines[0], lines[1], lines[2]
        self.assertEqual(first["device"], {"id": "master", "name": "master", "caps": "full"})
        self.assertEqual((first["card"], first["action"], first["choice"]), (56, "answer", 1))
        self.assertIsNone(first["textSha256"])
        canonical = "改绿色".encode()
        self.assertEqual(second["textSha256"], hashlib.sha256(canonical).hexdigest())
        self.assertEqual(second["textBytes"], len(canonical))
        self.assertIsNone(second["choice"])
        self.assertEqual(third["reasonSha256"],
                         hashlib.sha256("用颜色二".encode()).hexdigest())
        self.assertEqual(third["event"], "autoloop.resolve")
        self.assertIsNone(lines[5]["card"])  # unparsable card id
        self.assertEqual([entry["httpStatus"] for entry in lines[6:9]], [502, 413, 400])
        for line in lines:
            for key in ("ts", "event", "requestId", "device", "card", "action", "choice",
                        "textSha256", "textBytes", "reasonSha256", "reasonBytes",
                        "httpStatus"):
                self.assertIn(key, line)
        text = autoloop.audit_path(server).read_text(encoding="utf-8")
        self.assertNotIn("Bearer ", text)
        self.assertNotIn("改绿色", text)
        self.assertNotIn("用颜色二", text)
        self.assertNotIn(OWNER_KEY, text)

    def test_lone_surrogate_text_is_rejected_400_and_audited(self):
        self.write_config()
        StubHub.state_payload = hub_state(cards=[card_row(56)])
        autoloop.poll_once(server)
        StubHub.post_response = (200, {"changed": True, "state": "decided"})
        before = len(self.audit())
        posts = len([r for r in StubHub.requests if r["method"] == "POST"])
        # `\ud800` is valid JSON but not UTF-8: refused before the hub, and the
        # request still gets its one audit line instead of a 500 with none.
        for path, body in (("answer", b'{"text": "\\ud800"}'),
                           ("resolve", b'{"reason": "\\udfff"}')):
            status, headers, raw = api_raw(self.viewer.port,
                                           "/api/v1/autoloop/cards/56/" + path, body,
                                           token=TOKEN)
            self.assertEqual(status, 400, raw)
            self.assertEqual(json.loads(raw)["error"], "invalid_request")
            self.assertIn("x-request-id", headers)
        self.assertEqual(len([r for r in StubHub.requests if r["method"] == "POST"]), posts)
        lines = self.audit()[before:]
        self.assertEqual([(r["event"], r["httpStatus"]) for r in lines],
                         [("autoloop.rejected", 400), ("autoloop.rejected", 400)])
        self.assertEqual((len(lines[0]["textSha256"]), lines[0]["textBytes"]), (64, 3))
        self.assertEqual((len(lines[1]["reasonSha256"]), lines[1]["reasonBytes"]), (64, 3))
        self.assertNotIn("ud800", json.dumps(lines))

    def test_timeout_reconciled_success_is_audited_as_reconciled(self):
        self.write_config()
        autoloop.poll_once(server)
        StubHub.post_delay = 0.4
        StubHub.state_payload = hub_state(cards=[])
        with mock.patch.object(autoloop, "HUB_TIMEOUT", 0.15):
            status, headers, raw = api_raw(self.viewer.port, "/api/v1/autoloop/cards/56/answer",
                                           b'{"choice": 0}', token=TOKEN)
        self.assertEqual(status, 200, raw)
        lines = self.audit()
        self.assertEqual([(entry["event"], entry["httpStatus"], entry["requestId"]) for entry in lines],
                         [("autoloop.reconciled", 200, headers["x-request-id"])])

    def test_readonly_post_is_refused_before_the_handler_and_not_audited(self):
        self.write_config()
        status, payload = self.post("/api/v1/autoloop/cards/56/answer", {"choice": 0},
                                    token=READONLY_TOKEN)
        self.assertEqual(status, 403)
        self.assertEqual(self.audit(), [])


STEP3_LEDGER = [
    {"id": "demo-line", "name": "Demo Line", "autoloopRules": ["e2e", "shared"]},
    {"id": "alpha-line", "name": "Alpha Line", "autoloopRules": ["shared", "alpha-rule"]},
    {"id": "gamma-line", "name": "Gamma Line"},
]


def local_stamp(*args):
    return datetime.datetime(*args).timestamp()


class AutoloopStep3Unit(AutoloopHarness):
    """WP3 primitives: rule → business line mapping and the daily card snapshot."""

    def write_ledger(self, lines=STEP3_LEDGER):
        path = self.root / "portfolio.json"
        path.write_text(json.dumps({"lines": lines}, ensure_ascii=False), encoding="utf-8")
        self.srv.PORTFOLIO_FILE = path
        return path

    def commit(self, cards, recent):
        self.write_config()
        autoloop._commit(self.srv, autoloop._next_gen(self.srv),
                         autoloop._build_snapshot(hub_state(cards=cards, recent=recent),
                                                  1700000000))

    def test_line_map_reports_owners_names_and_conflicts(self):
        path = self.write_ledger()
        owners, names, conflicts = autoloop.line_map(path)
        self.assertEqual(owners, {"e2e": ["demo-line"], "shared": ["demo-line", "alpha-line"],
                                  "alpha-rule": ["alpha-line"]})
        self.assertEqual(names["gamma-line"], "Gamma Line")
        self.assertEqual(conflicts, [{"rule": "shared", "lines": ["demo-line", "alpha-line"]}])
        # No ledger at all: nothing is attributed and nothing conflicts.
        self.assertEqual(autoloop.line_map(self.root / "missing.json"), ({}, {}, []))

    def test_one_line_listing_a_rule_twice_owns_it_once(self):
        """Runtime and `g_control_cards --portfolio` must read the same ledger the
        same way: a repeated rule inside one line is one claim, not a conflict."""
        path = self.write_ledger([
            {"id": "solo", "name": "Solo", "autoloopRules": ["e2e", "e2e", " solo-rule "]},
        ])
        owners, names, conflicts = autoloop.line_map(path)
        self.assertEqual(owners, {"e2e": ["solo"], "solo-rule": ["solo"]})
        self.assertEqual(conflicts, [])
        self.commit(cards=[card_row(56, rule="e2e")], recent=[])
        out = autoloop.overview(self.srv, "full")
        self.assertEqual((out["cards"][0]["lineId"], out["mappingErrors"]), ("solo", []))

    def test_line_name_is_bounded_on_every_served_view(self):
        path = self.write_ledger([{"id": "long", "name": "名" * 300, "autoloopRules": ["e2e"]}])
        self.commit(cards=[card_row(56, rule="e2e")], recent=[card_row(55, rule="e2e")])
        out = autoloop.overview(self.srv, "full")
        # `clip_text` keeps room for its ellipsis, like every other bounded field.
        clipped = "名" * (autoloop.LINE_NAME_MAX - 1) + "…"
        self.assertEqual(out["cards"][0]["lineName"], clipped)
        self.assertEqual(out["recent"][0]["lineName"], clipped)
        autoloop.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 10, 0))
        rows = audit_lines(autoloop.history_path(self.srv))
        self.assertEqual(rows[0]["card"]["lineName"], clipped)
        self.assertEqual(len(json.loads(path.read_text(encoding="utf-8"))["lines"][0]["name"]),
                         300, "the ledger itself is untouched")

    def test_overview_attributes_cards_by_rule(self):
        self.write_ledger()
        self.commit(
            cards=[card_row(56, rule="e2e"), card_row(57, rule="shared"),
                   card_row(58, rule="unknown-rule")],
            recent=[card_row(55, rule="e2e"), card_row(54, rule=None)])
        out = autoloop.overview(self.srv, "full")
        self.assertEqual([(c["rule"], c["lineId"], c["lineName"]) for c in out["cards"]],
                         [("e2e", "demo-line", "Demo Line"), ("shared", "", ""),
                          ("unknown-rule", "", "")])
        self.assertEqual([(r["rule"], r["lineId"], r["lineName"]) for r in out["recent"]],
                         [("e2e", "demo-line", "Demo Line"), ("", "", "")])
        self.assertEqual(out["mappingErrors"],
                         [{"rule": "shared", "lines": ["demo-line", "alpha-line"]}])
        # The stored snapshot stays unattributed; mapping is derived per response.
        self.assertEqual(autoloop.snapshot(self.srv)["cards"][0]["lineId"], "")

    def test_overview_without_ledger_leaves_every_line_empty(self):
        self.commit(cards=[card_row(56, rule="e2e")], recent=[card_row(55, rule="e2e")])
        out = autoloop.overview(self.srv, "full")
        self.assertEqual([(c["lineId"], c["lineName"]) for c in out["cards"]], [("", "")])
        self.assertEqual(out["mappingErrors"], [])

    def test_readonly_overview_hides_cards_but_still_reports_conflicts(self):
        self.write_ledger()
        self.commit(cards=[card_row(56, rule="e2e")], recent=[card_row(55, rule="e2e")])
        out = autoloop.overview(self.srv, "readonly")
        self.assertEqual(out["cards"], [])
        self.assertEqual(out["recent"], [])
        self.assertEqual(out["mappingErrors"],
                         [{"rule": "shared", "lines": ["demo-line", "alpha-line"]}])

    def test_daily_snapshot_waits_for_0010_and_runs_once_a_day(self):
        self.write_ledger()
        self.commit(cards=[], recent=[
            card_row(55, rule="e2e", createdAt="2027-01-01T16:00:00Z"),
            card_row(54, rule="alpha-rule")])
        path = autoloop.history_path(self.srv)
        early = autoloop.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 9, 59))
        self.assertEqual((early["written"], early["reason"]), (False, "before_0010"))
        self.assertFalse(path.exists())
        due = local_stamp(2027, 1, 2, 0, 10, 0)
        first = autoloop.daily_snapshot(self.srv, now=due)
        self.assertEqual((first["written"], first["date"], first["appended"]),
                         (True, "2027-01-02", 2))
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        records = audit_lines(path)
        # Card rows land first and the day marker last: a crash mid-write leaves the
        # day unclosed (and retried) instead of closed with its rows missing.
        self.assertTrue(all(r.get("card") for r in records[:-1]), records)
        marker = records[-1]
        self.assertEqual((marker["schemaVersion"], marker["date"], marker["recentCount"]),
                         (1, "2027-01-02", 2))
        card = records[0]["card"]
        self.assertEqual((card["id"], card["rule"], card["lineId"], card["lineName"]),
                         (55, "e2e", "demo-line", "Demo Line"))
        # Decision latency (G7) needs the hub's creation time on the stored row.
        self.assertEqual(card["createdAt"], "2027-01-01T16:00:00Z")
        self.assertEqual(tuple(card), autoloop.HISTORY_CARD_KEYS)
        # The served recent view stays the 12 public keys.
        self.assertEqual(set(autoloop.overview(self.srv, "full")["recent"][0]),
                         set(autoloop.RECENT_KEYS))
        # The same day never writes again, whatever the hub does meanwhile.
        again = autoloop.daily_snapshot(self.srv, now=due + 3600)
        self.assertEqual((again["written"], again["reason"]), (False, "done"))
        # Next day only cards whose state changed are appended again.
        self.commit(cards=[], recent=[
            card_row(55, rule="e2e", state="decided", decidedAt=iso_ago(60), by="本人", choice=0),
            card_row(54, rule="alpha-rule")])
        second = autoloop.daily_snapshot(self.srv, now=local_stamp(2027, 1, 3, 0, 10, 0))
        self.assertEqual((second["written"], second["appended"]), (True, 1))
        rows = audit_lines(path)
        self.assertEqual([r["date"] for r in rows if not r.get("card")],
                         ["2027-01-02", "2027-01-03"])
        decided = [r["card"] for r in rows if r.get("card") and r["card"]["id"] == 55][-1]
        self.assertEqual((decided["state"], decided["by"], decided["choice"]), ("decided", "本人", 0))

    def test_daily_snapshot_retries_until_the_hub_answers(self):
        self.write_config()
        due = local_stamp(2027, 1, 2, 0, 10, 0)
        self.assertEqual(autoloop.daily_snapshot(self.srv, now=due)["reason"], "hub_unavailable")
        self.assertFalse(autoloop.history_path(self.srv).exists())

    def test_daily_snapshot_keeps_90_days(self):
        path = autoloop.history_path(self.srv)
        stale = {"schemaVersion": 1, "date": "2026-09-01", "capturedAt": 1,
                 "card": {"id": 1, "rule": "r", "state": "closed"}}
        edge = dict(stale, date="2026-10-04", card=dict(stale["card"], id=2))
        path.write_text("".join(json.dumps(r) + "\n" for r in (stale, edge)), encoding="utf-8")
        self.commit(cards=[], recent=[card_row(55, rule="e2e")])
        autoloop.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 10, 0))
        rows = audit_lines(path)
        self.assertEqual([r.get("card", {}).get("id") for r in rows if r.get("card")][0], 2)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)


class AutoloopStep3Api(AutoloopApi):
    """WP3 over HTTP: `lineId/lineName` on the views and `mappingErrors` on the body."""

    def test_autoloop_http_attributes_lines_and_reports_conflicts(self):
        ledger = server.PORTFOLIO_FILE
        saved = ledger.read_bytes() if ledger.exists() else None
        ledger.parent.mkdir(parents=True, exist_ok=True)
        ledger.write_text(json.dumps({"lines": STEP3_LEDGER}, ensure_ascii=False),
                          encoding="utf-8")
        try:
            self.write_config()
            StubHub.state_payload = hub_state(
                cards=[card_row(56, rule="e2e")],
                recent=[card_row(55, rule="shared"), card_row(54, rule=None)])
            autoloop.poll_once(server)
            status, payload = self.get("/api/v1/autoloop")
            self.assertEqual(status, 200)
            self.assertEqual((payload["cards"][0]["lineId"], payload["cards"][0]["lineName"]),
                             ("demo-line", "Demo Line"))
            self.assertEqual([r["lineId"] for r in payload["recent"]], ["", ""])
            self.assertEqual(payload["mappingErrors"],
                             [{"rule": "shared", "lines": ["demo-line", "alpha-line"]}])
            self.assertEqual(SchemaValidator().validate(payload, "AutoloopOverview"), [])
            _status, readonly = self.get("/api/v1/autoloop", token=READONLY_TOKEN)
            self.assertEqual((readonly["cards"], readonly["recent"]), ([], []))
            self.assertEqual(readonly["mappingErrors"], payload["mappingErrors"])
        finally:
            if saved is None:
                ledger.unlink(missing_ok=True)
            else:
                ledger.write_bytes(saved)


if __name__ == "__main__":
    unittest.main()
