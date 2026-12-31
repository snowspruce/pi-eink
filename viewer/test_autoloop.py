"""Tests for the agent-autoloop bridge (viewer/autoloop.py + /api/v1/autoloop).

Same temp HOME / real `server.Handler` pattern as test_api.py plus a tiny stub hub
that records every request; the real hub on 127.0.0.1:3350 is never contacted.
"""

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
                               "cards": [], "recent": [], "status": None})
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
        for forbidden in ("link", "ref", "about", "result", "fyi", "extra_field"):
            self.assertNotIn(forbidden, card)
        self.assertEqual(card["id"], 56)
        self.assertEqual(card["recommend"], 1)
        self.assertEqual(len(out["recent"]), autoloop.RECENT_LIMIT)
        self.assertEqual(set(out["recent"][0]), set(autoloop.RECENT_KEYS))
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
                                   "cards": [], "recent": [], "status": None})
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


if __name__ == "__main__":
    unittest.main()
