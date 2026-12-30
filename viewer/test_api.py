"""HTTP tests for the native client API v1 (viewer/api.py).

Uses the same temp HOME / fake bridge pattern as test_http.py. Every test drives a
real server.Handler so the `/api/` dispatch in server.py is covered too.
"""

import base64
import io
import json
import os
import pathlib
import shutil
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_server as base  # noqa: E402  (sets up the temp HOME first)

server = base.server
TOKEN = "a" * 32
PNG_B64 = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk"
           "+A8AAQUBAScY42YAAAAASUVORK5CYII=")


class ApiBridge(BaseHTTPRequestHandler):
    seen: list = []
    routes: dict = {}
    default = b'{"ok": true, "msg": "fake bridge"}'

    def log_message(self, format, *args):
        pass

    def _record(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        ApiBridge.seen.append({
            "method": self.command,
            "path": self.path,
            "body": body.decode("utf-8", "replace"),
            "headers": dict(self.headers),
        })
        route = self.path.split("?", 1)[0]
        entry = ApiBridge.routes.get(self.path, ApiBridge.routes.get(route, ApiBridge.default))
        if callable(entry):
            entry = entry(self)
        status = 200
        if isinstance(entry, tuple):
            status, entry = entry
        payload = entry if isinstance(entry, bytes) else json.dumps(entry).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = _record
    do_POST = _record


class Viewer:
    def __init__(self):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def api_request(port, path, method="GET", token=None, body=None, headers=None, timeout=5):
    import http.client

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    hdrs = {"User-Agent": "ApiTest/1.0"}
    if token is not None:
        hdrs["Authorization"] = "Bearer " + token
    payload = None
    if body is not None:
        if isinstance(body, (dict, list)):
            payload = json.dumps(body).encode("utf-8")
            hdrs["Content-Type"] = "application/json"
        elif isinstance(body, bytes):
            payload = body
        else:
            payload = body.encode("utf-8")
            hdrs["Content-Type"] = "application/json"
    if headers:
        hdrs.update(headers)
    conn.request(method, path, body=payload, headers=hdrs)
    res = conn.getresponse()
    data = res.read()
    out_headers = dict(res.getheaders())
    status = res.status
    conn.close()
    return status, data, out_headers


def write_session(sid, cwd, rows):
    path = server.SESSIONS / "--api-test--" / (sid + ".jsonl")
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


class FileBrowserApi(unittest.TestCase):
    """GET /api/v1/files + /api/v1/file: listing, text/image reads, path fences."""

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        cls.tmp = tempfile.mkdtemp(prefix="pi-eink-files-")
        root = pathlib.Path(cls.tmp)
        (root / "src").mkdir()
        (root / "src" / "main.py").write_text("print('hi')\n")
        (root / "README.md").write_text("# Title\n\nbody\n")
        (root / ".git").mkdir()
        (root / ".git" / "config").write_text("[core]\n")
        (root / "bin.dat").write_bytes(b"\x00\x01\x02")
        (root / "pixel.png").write_bytes(base64.b64decode(PNG_B64))
        (root / "big.txt").write_text("a" * (server.api._FILE_TEXT_MAX + 10))
        os.symlink(str(root / "src"), str(root / "srclink"))
        os.symlink("/etc", str(root / "etclink"))
        cls.patch = [
            mock.patch.object(server, "project_roots", lambda: [cls.tmp]),
            mock.patch.object(server, "is_temp_dir", lambda path, roots=None: False),
            mock.patch.object(server, "is_worktree_dir", lambda path: False),
        ]
        for item in cls.patch:
            item.start()

    @classmethod
    def tearDownClass(cls):
        for item in reversed(cls.patch):
            item.stop()
        shutil.rmtree(cls.tmp, ignore_errors=True)
        cls.viewer.close()

    def get(self, path):
        return api_request(self.viewer.port, path, token=TOKEN)

    def files_url(self, **params):
        return "/api/v1/files?" + urllib.parse.urlencode(params)

    def file_url(self, **params):
        return "/api/v1/file?" + urllib.parse.urlencode(params)

    def test_list_root_sorts_dirs_first_and_skips_git(self):
        status, data, _h = self.get(self.files_url(project=self.tmp))
        self.assertEqual(status, 200, data[:200])
        listing = json.loads(data)
        names = [e["name"] for e in listing["entries"]]
        self.assertEqual(listing["entries"][0]["kind"], "dir")
        self.assertLess(names.index("src"), names.index("README.md"))
        self.assertNotIn(".git", names)
        self.assertIn("README.md", names)
        self.assertEqual(listing["path"], "")
        self.assertEqual(listing["parent"], "")
        src = next(e for e in listing["entries"] if e["name"] == "src")
        self.assertEqual(src["kind"], "dir")
        self.assertEqual(src["path"], "src")

    def test_list_subdir_reports_parent(self):
        status, data, _h = self.get(self.files_url(project=self.tmp, path="src"))
        self.assertEqual(status, 200, data[:200])
        listing = json.loads(data)
        self.assertEqual([e["name"] for e in listing["entries"]], ["main.py"])
        self.assertEqual(listing["path"], "src")
        self.assertEqual(listing["parent"], "")

    def test_text_file_content_and_language(self):
        status, data, _h = self.get(self.file_url(project=self.tmp, path="README.md"))
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertEqual(payload["kind"], "text")
        self.assertEqual(payload["language"], "markdown")
        self.assertIn("# Title", payload["content"])
        self.assertFalse(payload["truncated"])
        status, data, _h = self.get(self.file_url(project=self.tmp, path="src/main.py"))
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(json.loads(data)["language"], "python")

    def test_big_text_is_truncated(self):
        status, data, _h = self.get(self.file_url(project=self.tmp, path="big.txt"))
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertTrue(payload["truncated"])
        self.assertEqual(len(payload["content"]), server.api._FILE_TEXT_MAX)
        self.assertEqual(payload["size"], server.api._FILE_TEXT_MAX + 10)

    def test_binary_returns_metadata_only(self):
        status, data, _h = self.get(self.file_url(project=self.tmp, path="bin.dat"))
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertEqual(payload["kind"], "binary")
        self.assertNotIn("content", payload)

    def test_image_metadata_and_raw_bytes(self):
        status, data, _h = self.get(self.file_url(project=self.tmp, path="pixel.png"))
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertEqual(payload["kind"], "image")
        self.assertEqual(payload["mime"], "image/png")
        self.assertNotIn("content", payload)
        status, raw, headers = self.get(self.file_url(project=self.tmp, path="pixel.png", raw=1))
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("Content-Type"), "image/png")
        self.assertEqual(raw, base64.b64decode(PNG_B64))

    def test_symlinked_directory_is_browsable_but_escape_is_refused(self):
        status, data, _h = self.get(self.files_url(project=self.tmp))
        self.assertEqual(status, 200)
        by_name = {e["name"]: e for e in json.loads(data)["entries"]}
        self.assertEqual(by_name["srclink"]["kind"], "dir")
        status, data, _h = self.get(self.files_url(project=self.tmp, path="srclink"))
        self.assertEqual(status, 200, data[:200])
        self.assertEqual([e["name"] for e in json.loads(data)["entries"]], ["main.py"])
        status, data, _h = self.get(self.files_url(project=self.tmp, path="etclink"))
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(data)["error"], "outside_project")

    def test_path_escapes_are_refused(self):
        status, data, _h = self.get(self.files_url(project=self.tmp, path="../../etc"))
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(data)["error"], "outside_project")
        status, data, _h = self.get(self.file_url(project=self.tmp, path="../../etc/passwd"))
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(data)["error"], "outside_project")
        # A leading slash is still resolved inside the project root, never against /.
        status, _d, _h = self.get(self.file_url(project=self.tmp, path="/etc/passwd"))
        self.assertEqual(status, 404)

    def test_directory_as_file_and_unknown_file(self):
        status, data, _h = self.get(self.file_url(project=self.tmp, path="src"))
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(data)["error"], "is_a_directory")
        status, _d, _h = self.get(self.file_url(project=self.tmp, path="nope.txt"))
        self.assertEqual(status, 404)

    def test_project_outside_roots_is_rejected(self):
        status, data, _h = self.get(self.files_url(project="/etc"))
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(data)["error"], "project_not_found")

    def test_files_requires_auth(self):
        status, _d, _h = api_request(
            self.viewer.port, self.files_url(project=self.tmp), token=None)
        self.assertEqual(status, 401)


class AuthAndPair(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()

    def test_health_is_public(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/health")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data), {"ok": True, "version": "1"})

    def test_pair_rejects_bad_token(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/pair", "POST",
                                       body={"token": "wrong", "name": "iPhone"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(data), {"error": "invalid_token"})

    def test_pair_issues_device_token_and_me_reads_it(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/pair", "POST",
                                       body={"token": TOKEN, "name": "iPhone"})
        self.assertEqual(status, 200, data[:200])
        pair = json.loads(data)
        self.assertTrue(pair["deviceToken"])
        self.assertTrue(pair["deviceId"])
        self.assertEqual(pair["name"], "iPhone")
        self.assertEqual(pair["caps"], "full")
        devices = json.loads((server.TOKEN_FILE.parent / "devices.json").read_text())
        self.assertTrue(any(d.get("token") == pair["deviceToken"]
                            for d in devices.get("devices", [])))
        status, data, _h = api_request(self.viewer.port, "/api/v1/me", token=pair["deviceToken"])
        self.assertEqual(status, 200)
        me = json.loads(data)
        self.assertEqual(me["id"], pair["deviceId"])
        self.assertEqual(me["name"], "iPhone")
        self.assertEqual(me["caps"], "full")
        self.assertEqual(me["version"], "1")
        self.assertIs(me["pushEnabled"], False)

    def test_master_token_is_accepted(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/me", token=TOKEN)
        self.assertEqual(status, 200)
        me = json.loads(data)
        self.assertEqual(me["caps"], "full")
        self.assertIs(me["pushEnabled"], False)

    def test_push_capability_reflects_provider_config(self):
        class FakePush:
            def __init__(self, disabled):
                self._disabled = disabled
            def load_config(self):
                return {"disabled": self._disabled}
            def enabled(self, cfg):
                return not cfg.get("disabled")
        self.assertFalse(server.api._push_enabled(server))
        self.assertFalse(server.api._push_enabled(
            type("Srv", (), {"push": FakePush("missing key file")})()))
        self.assertTrue(server.api._push_enabled(
            type("Srv", (), {"push": FakePush("")})()))
        self.assertFalse(server.api._push_enabled(
            type("Srv", (), {"push": object()})()))

    def test_api_requires_bearer_not_viewer_cookie(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/me",
                                       headers={"Cookie": "pieink=" + TOKEN})
        self.assertEqual(status, 401)
        self.assertEqual(json.loads(data), {"error": "unauthorized"})
        status, _d, _h = api_request(self.viewer.port,
                                     "/api/v1/sessions/nope/snapshot", token="bad")
        self.assertEqual(status, 401)


class NoteDetailsApi(unittest.TestCase):
    """Structured `details` whitelist for role=note custom messages."""

    def messages(self, rows):
        return server.api._messages_from_rows(server, rows, "sid")

    def test_assistant_turn_elapsed_from_user_start(self):
        rows = [
            {"type": "message", "id": "u1", "timestamp": 1700000000000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
            {"type": "message", "id": "a1", "timestamp": 1700000001500,
             "message": {"role": "assistant", "stopReason": "toolUse",
                         "content": [{"type": "toolCall", "name": "bash", "arguments": {}}]}},
            {"type": "message", "id": "a2", "timestamp": 1700000009000,
             "message": {"role": "assistant", "stopReason": "stop",
                         "content": [{"type": "text", "text": "done"}]}},
            {"type": "message", "id": "u2", "timestamp": 1700000010000,
             "message": {"role": "user", "content": [{"type": "text", "text": "again"}]}},
            {"type": "message", "id": "a3", "timestamp": 1700000012500,
             "message": {"role": "assistant", "stopReason": "aborted",
                         "content": [{"type": "text", "text": "stopped"}]}},
            {"type": "message", "id": "u3", "timestamp": 1700000013000,
             "message": {"role": "user", "content": [{"type": "text", "text": "next"}]}},
            {"type": "message", "id": "a4", "timestamp": 1700000014000,
             "message": {"role": "assistant", "stopReason": "stop",
                         "content": [{"type": "text", "text": "ok"}]}},
        ]
        out = {m["id"]: m for m in self.messages(rows)}
        self.assertEqual(out["a1"]["stopReason"], "toolUse")
        self.assertNotIn("elapsedMs", out["a1"])
        self.assertEqual(out["a2"]["stopReason"], "stop")
        self.assertEqual(out["a2"]["elapsedMs"], 9000)
        self.assertEqual(out["a3"]["stopReason"], "aborted")
        self.assertNotIn("elapsedMs", out["a3"])
        # aborted closes the turn; the next user message starts a fresh one.
        self.assertEqual(out["a4"]["elapsedMs"], 1000)
        self.assertNotIn("elapsedMs", out["u1"])

    def test_compaction_clears_turn_start(self):
        rows = [
            {"type": "message", "id": "u1", "timestamp": 1700000000000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
            {"type": "compaction", "id": "c1", "timestamp": 1700000001000, "summary": "s"},
            {"type": "message", "id": "a1", "timestamp": 1700000005000,
             "message": {"role": "assistant", "stopReason": "stop",
                         "content": [{"type": "text", "text": "done"}]}},
        ]
        out = {m["id"]: m for m in self.messages(rows)}
        self.assertNotIn("elapsedMs", out["a1"])

    def test_tool_result_error_detail_is_not_a_decision_note(self):
        rows = [{
            "type": "message", "id": "err-t", "timestamp": 1700000000000,
            "message": {
                "role": "toolResult", "toolName": "edit", "isError": True,
                "content": [{"type": "text", "text": "edit failed"}],
                "details": {"error": "boom", "diff": "leak"},
            },
        }]
        out = self.messages(rows)
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["role"], "tool")
        self.assertEqual(out[0]["name"], "edit")
        self.assertNotIn("details", out[0])

    def test_ask_user_question_result_becomes_visible_decision_note(self):
        rows = [{
            "type": "message", "id": "ask-t", "timestamp": 1700000000000,
            "message": {
                "role": "toolResult", "toolName": "ask_user_question", "isError": False,
                "content": [{"type": "text", "text": "User has answered your questions"}],
                "details": {
                    "answers": [
                        {"questionIndex": 0, "question": "Pick one", "kind": "option",
                         "answer": "Option A", "notes": "ship it", "unknown": "leak"},
                        {"questionIndex": 1, "question": "Pick many", "kind": "multi",
                         "selected": ["X", "Y"], "answer": "custom Z"},
                    ],
                    "cancelled": False, "globalNote": "global", "unanswered": [2],
                    "error": "", "unknownKey": "leak",
                },
            },
        }, {
            "type": "message", "id": "ask-c", "timestamp": 1700000001000,
            "message": {
                "role": "toolResult", "toolName": "ask_user_question", "isError": False,
                "content": [{"type": "text", "text": "User declined"}],
                "details": {"answers": [], "cancelled": True},
            },
        }]
        out = self.messages(rows)
        self.assertEqual([m["id"] for m in out], ["ask-t", "ask-c"])
        first = out[0]
        self.assertEqual(first["role"], "note")
        self.assertEqual(first["customType"], "ask_user_question_result")
        self.assertEqual(first["details"], {
            "cancelled": False,
            "answers": [
                {"questionIndex": 0, "question": "Pick one", "kind": "option",
                 "answer": "Option A", "notes": "ship it"},
                {"questionIndex": 1, "question": "Pick many", "kind": "multi",
                 "selected": ["X", "Y"], "answer": "custom Z"},
            ],
            "globalNote": "global", "unanswered": [2],
        })
        self.assertEqual(out[1]["details"], {"cancelled": True})

    def test_background_details_whitelist_and_duration(self):
        rows = [{"type": "custom_message", "id": "n1", "timestamp": 1,
                 "customType": "background-task-notification", "display": True,
                 "content": "bg done",
                 "details": {"status": "failed", "name": "build", "id": "bg-1",
                             "exitCode": 0, "startTime": 1000, "endTime": 8000,
                             "outputPath": "out.log", "command": "make",
                             "error": "boom", "unknownKey": "leak"}}]
        details = self.messages(rows)[0]["details"]
        self.assertEqual(details, {
            "status": "failed", "name": "build", "id": "bg-1", "exitCode": 0,
            "startTime": 1000, "endTime": 8000, "durationMs": 7000,
            "outputPath": "out.log", "command": "make", "error": "boom",
        })

    def test_background_details_defensive_values(self):
        rows = [{"type": "custom_message", "id": "n1", "timestamp": 1,
                 "customType": "background-task-notification", "display": True,
                 "content": "bg done",
                 "details": {"status": {"a": 1}, "exitCode": True,
                             "startTime": "-5", "endTime": 0,
                             "durationMs": -12, "command": 12, "error": "  "}}]
        details = self.messages(rows)[0]["details"]
        self.assertEqual(details, {"command": "12"})
        rows[0]["details"] = {"startTime": 2000, "endTime": 9000, "durationMs": 500}
        self.assertEqual(self.messages(rows)[0]["details"], {
            "startTime": 2000, "endTime": 9000, "durationMs": 500})
        rows[0]["details"] = {"unknownKey": "leak"}
        self.assertNotIn("details", self.messages(rows)[0])
        rows[0].pop("details")
        self.assertNotIn("details", self.messages(rows)[0])

    def test_subagent_details_runs_whitelist(self):
        rows = [{"type": "custom_message", "id": "n1", "timestamp": 1,
                 "customType": "subagent-notify", "display": False,
                 "content": "Background task completed: **worker**",
                 "details": {"runId": "r1", "sessionValue": "leak",
                             "runs": [{"agent": "worker", "status": "completed",
                                       "durationMs": 7300, "sessionValue": "leak",
                                       "childRuns": [1]},
                                      {"agent": "", "status": ""},
                                      {"agent": "x", "durationMs": -1},
                                      "not-a-dict"]}}]
        details = self.messages(rows)[0]["details"]
        self.assertEqual(details, {"runs": [
            {"agent": "worker", "status": "completed", "durationMs": 7300},
            {"agent": "subagent", "status": "completed"},
            {"agent": "x", "status": "completed"},
        ]})
        rows[0]["details"] = {"runs": []}
        self.assertNotIn("details", self.messages(rows)[0])

    def test_other_custom_types_never_get_details(self):
        rows = [{"type": "custom_message", "id": "n1", "timestamp": 1,
                 "customType": "other-note", "display": True, "content": "note",
                 "details": {"status": "completed"}}]
        self.assertNotIn("details", self.messages(rows)[0])

    def test_intercom_details_whitelist_and_body_fallback(self):
        rows = [{"type": "custom_message", "id": "n1", "timestamp": 1,
                 "customType": "intercom_message", "display": True,
                 "content": "**From peer** (/repo)\n\nbody",
                 "details": {
                     "from": {"id": "fid", "name": "peer", "cwd": "/repo",
                              "pid": 42, "model": "leak"},
                     "message": {"id": "mid", "expectsReply": True,
                                 "content": {"text": "**From peer**\n\nbody"},
                                 "attachments": [{"data": "leak"}]},
                     "replyCommand": "intercom({ action: \"reply\" })",
                     "bodyText": "  Pick one  ",
                     "unknownKey": "leak"}}]
        details = self.messages(rows)[0]["details"]
        self.assertEqual(details, {
            "fromName": "peer", "fromCwd": "/repo", "messageId": "mid",
            "bodyText": "Pick one", "replyCommand": "intercom({ action: \"reply\" })",
            "expectsReply": True,
        })
        # bodyText missing: fall back to message.content.text; scalars only.
        rows[0]["details"].pop("bodyText")
        rows[0]["details"]["message"]["content"]["text"] = "  fallback body  "
        details = self.messages(rows)[0]["details"]
        self.assertEqual(details["bodyText"], "fallback body")
        rows[0]["details"] = {"from": {"name": {"bad": 1}, "id": "fallback-id"}}
        self.assertEqual(self.messages(rows)[0]["details"], {"fromName": "fallback-id"})
        rows[0]["details"] = {}
        self.assertNotIn("details", self.messages(rows)[0])

    def test_intercom_replied_flag_matches_reply_to_ask_id(self):
        ask = {"type": "custom_message", "id": "n1", "timestamp": 1,
               "customType": "intercom_message", "display": True,
               "content": "**From peer** (/repo)\n\nbody",
               "details": {"from": {"name": "peer", "cwd": "/repo"},
                           "message": {"id": "ask-id", "expectsReply": True,
                                       "content": {"text": "body"}},
                           "replyCommand": "intercom({ action: \"reply\", replyTo: \"ask-id\" })"}}
        reply_to_other = {"type": "custom", "id": "r0", "timestamp": 2,
                          "customType": "intercom_sent",
                          "data": {"to": "peer", "message": {"text": "other", "replyTo": "other-id"},
                                   "messageId": "reply-0", "timestamp": 2}}
        details = self.messages([ask, reply_to_other])[0]["details"]
        self.assertNotIn("replied", details)
        reply = {"type": "custom", "id": "r1", "timestamp": 3,
                 "customType": "intercom_sent",
                 "data": {"to": "peer", "message": {"text": "answer", "replyTo": "ask-id"},
                          "messageId": "reply-1", "timestamp": 3}}
        details = self.messages([ask, reply])[0]["details"]
        self.assertTrue(details.get("replied"))
        self.assertTrue(details.get("expectsReply"))
        # A non-reply custom entry cannot resolve the ask.
        noise = {"type": "custom", "id": "r2", "timestamp": 4,
                 "customType": "other", "data": {"message": {"replyTo": "ask-id"}}}
        details = self.messages([ask, noise])[0]["details"]
        self.assertNotIn("replied", details)


class LoadingOptimizationsRegression(unittest.TestCase):
    """Regression coverage for snapshot approval caching, subagent dirs, seq scoping,
    and the load_rows/messages stamp race introduced by the loading refactor."""

    def test_subagent_temp_dirs_uses_async_subagent_runs_subdir(self):
        with tempfile.TemporaryDirectory() as td:
            uid = os.getuid() if hasattr(os, "getuid") else 501
            runs = pathlib.Path(td) / ("pi-subagents-uid-%d" % uid) / "async-subagent-runs"
            runs.mkdir(parents=True)
            old_cache = server._SUBAGENT_DIRS_CACHE
            with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": ""}), \
                 mock.patch.object(server.tempfile, "gettempdir", return_value=td), \
                 mock.patch.object(server, "_SUBAGENT_DIRS_CACHE", {"at": 0.0, "key": None, "dirs": []}):
                dirs = server._subagent_temp_dirs()
                self.assertIn(runs, dirs)
            server._SUBAGENT_DIRS_CACHE = old_cache

    def test_snapshot_cache_drops_expired_pending_approval(self):
        sid = "99990000-1111-2222-3333-444455556666"
        path = write_session(sid, "/tmp/api-demo", [
            {"type": "session", "id": sid, "cwd": "/tmp/api-demo"},
        ])
        pending_path = server.PENDING_FILE
        old_pending = pending_path.read_text() if pending_path.exists() else None
        now_ms = int(time.time() * 1000)
        pending_path.parent.mkdir(parents=True, exist_ok=True)
        pending_path.write_text(json.dumps({
            "at": now_ms, "timeoutMs": 100, "pid": os.getpid(), "command": "rm -rf /tmp/x",
            "tool": "bash", "cwd": "/tmp/api-demo",
        }))
        bridges = {sid: {"pid": os.getpid(), "port": 8010, "state": {}}}
        try:
            with mock.patch.object(server, "live_bridges", lambda: bridges), \
                 mock.patch.object(server, "bridge_port_for", lambda _sid: 8010), \
                 mock.patch.object(server, "agent_state", lambda _port: None), \
                 mock.patch.object(server, "bridge_queue", lambda _port: None), \
                 mock.patch.object(server, "active_workflows", lambda _sid: []), \
                 mock.patch.object(server, "subagent_runs", lambda _path: []), \
                 mock.patch.object(server.time, "time") as clock:
                clock.return_value = now_ms / 1000.0
                first, _d, _s = server.api._snapshot_payload(server, sid, 50, "full")
                self.assertIsNotNone(first["cards"]["approval"])
                clock.return_value = now_ms / 1000.0 + 5.2
                second, _d, _s = server.api._snapshot_payload(server, sid, 50, "full")
                self.assertIsNone(second["cards"]["approval"])
                self.assertFalse(pending_path.exists())
        finally:
            if old_pending is not None:
                pending_path.write_text(old_pending)
            else:
                try:
                    pending_path.unlink()
                except FileNotFoundError:
                    pass
            cleanup_session(path)

    def test_snapshot_seq_scoped_by_limit_and_cache_not_mutated(self):
        sid = "99990000-1111-2222-3333-444455556667"
        path = write_session(sid, "/tmp/api-demo", [
            {"type": "session", "id": sid, "cwd": "/tmp/api-demo"},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hello"}]}},
        ])
        try:
            with mock.patch.object(server, "live_bridges", dict), \
                 mock.patch.object(server, "active_workflows", lambda _sid: []), \
                 mock.patch.object(server, "subagent_runs", lambda _path: []):
                a, da, sa = server.api._snapshot_payload(server, sid, 50, "full")
                b, db, sb = server.api._snapshot_payload(server, sid, 100, "full")
                self.assertEqual(sa, 1)
                self.assertEqual(sb, 1)  # separate seq space for limit=50 vs 100
                a2, da2, sa2 = server.api._snapshot_payload(server, sid, 50, "full")
                self.assertEqual(sa2, sa)
                self.assertEqual(da2, da)
                self.assertEqual(a["runtime"]["seq"], a["cursor"] and int(a["cursor"]))
                self.assertEqual(a2["runtime"]["seq"], a2["cursor"] and int(a2["cursor"]))
                # Template runtime must not be mutated by either call.
                self.assertEqual(b["runtime"]["epoch"], a["runtime"]["epoch"])
        finally:
            cleanup_session(path)

    def test_inputs_outline_preview_truncation_and_image_only(self):
        rows = [
            {"type": "message", "id": "u1", "timestamp": 1,
             "message": {"role": "user", "content": [{"type": "text", "text": "x" * 320}]}},
            {"type": "message", "id": "a1", "timestamp": 2,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "nope"}]}},
            {"type": "message", "id": "u2", "timestamp": 3,
             "message": {"role": "user", "content": [{"type": "image", "data": PNG_B64,
                                                      "mimeType": "image/png"}]}},
            {"type": "message", "id": "empty", "timestamp": 4,
             "message": {"role": "user", "content": [{"type": "text", "text": "  "}]}},
        ]
        items = server.api._input_outline_from_rows(server, rows)
        self.assertEqual([i["id"] for i in items], ["u1", "u2"])
        self.assertEqual(len(items[0]["preview"]), 280)
        self.assertTrue(items[0]["truncated"])
        self.assertFalse(items[0]["hasImage"])
        self.assertEqual(items[1]["preview"], "")
        self.assertTrue(items[1]["hasImage"])
        self.assertFalse(items[1]["truncated"])

    def test_messages_cache_uses_loaded_rows_stamp(self):
        sid = "99990000-1111-2222-3333-444455556668"
        path = write_session(sid, "/tmp/api-demo", [
            {"type": "session", "id": sid, "cwd": "/tmp/api-demo"},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "one"}]}},
        ])
        try:
            rows1, _totals = server.load_rows(path)
            older = server.api._messages_for_path(server, path, rows1, sid)
            self.assertEqual([m["id"] for m in older], ["m1"])
            with path.open("a") as fh:
                fh.write(json.dumps({
                    "type": "message", "id": "m2", "timestamp": 1700000002000,
                    "message": {"role": "assistant", "content": [{"type": "text", "text": "two"}]},
                }) + "\n")
            rows2, _totals = server.load_rows(path)
            fresh = server.api._messages_for_path(server, path, rows2, sid)
            self.assertEqual([m["id"] for m in fresh], ["m1", "m2"])
        finally:
            cleanup_session(path)


class SessionApi(unittest.TestCase):
    SID = "11112222-3333-4444-5555-666677778888"

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        rows = [
            {"type": "session", "id": cls.SID, "cwd": "/tmp/api-demo"},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hello"}]}},
            {"type": "message", "id": "m2", "timestamp": 1700000002000,
             "message": {"role": "assistant", "content": [
                 {"type": "thinking", "thinking": "think"},
                 {"type": "toolCall", "name": "bash", "arguments": {"command": "ls"}},
                 {"type": "text", "text": "answer"},
             ]}},
            {"type": "message", "id": "m3", "timestamp": 1700000003000,
             "message": {"role": "toolResult", "toolName": "bash", "isError": False,
                         "content": [{"type": "text", "text": "ok"}]}},
            {"type": "message", "id": "m4", "timestamp": 1700000004000,
             "message": {"role": "user", "content": [
                 {"type": "text", "text": "look"},
                 {"type": "image", "data": PNG_B64, "mimeType": "image/png"},
             ]}},
            {"type": "custom_message", "id": "cm1", "timestamp": 1700000005000,
             "customType": "other-note", "display": True, "content": "visible note"},
            {"type": "custom_message", "id": "cm2", "timestamp": 1700000006000,
             "customType": "other-note", "display": False, "content": "hidden note"},
            {"type": "custom_message", "id": "cm3", "timestamp": 1700000007000,
             "customType": "subagent-notify", "display": False, "content": "sub done"},
            {"type": "custom_message", "id": "cm4", "timestamp": 1700000008000,
             "customType": "background-task-notification", "display": True,
             "content": "bg done"},
            {"type": "compaction", "id": "cp1", "timestamp": 1700000009000,
             "tokensBefore": 100, "summary": "compacted summary"},
        ]
        cls.path = write_session(cls.SID, "/tmp/api-demo", rows)
        cls.patch = mock.patch.object(server, "live_bridges", dict)
        cls.patch.start()

    @classmethod
    def tearDownClass(cls):
        cls.patch.stop()
        cleanup_session(cls.path)
        cls.viewer.close()

    def test_snapshot_has_session_runtime_cards_and_messages(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot?limit=50" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        snap = json.loads(data)
        session = snap["session"]
        self.assertEqual(session["id"], self.SID)
        self.assertEqual(session["cwd"], "/tmp/api-demo")
        self.assertEqual(session["project"], "/tmp/api-demo")
        self.assertEqual(session["title"], "look")
        self.assertFalse(session["live"])
        self.assertIsNone(session["port"])
        self.assertFalse(session["busy"])
        self.assertIsNone(session["busySinceMs"])
        self.assertEqual(session["caps"], "full")
        self.assertEqual(set(session["usage"]), {"input", "output"})
        self.assertEqual(snap["runtime"]["usage"], session["usage"])
        self.assertIsInstance(snap["runtime"]["seq"], int)
        self.assertEqual(snap["cursor"], str(snap["runtime"]["seq"]))
        self.assertIsInstance(snap["runtime"]["epoch"], str)
        self.assertTrue(snap["runtime"]["epoch"])
        self.assertEqual(set(snap["cards"]),
                         {"ask", "approval", "queue", "todos", "bg", "workflows", "subagents"})
        self.assertIsNone(snap["cards"]["approval"])
        self.assertEqual(snap["cards"]["ask"], [])

        roles = [m["role"] for m in snap["messages"]]
        self.assertEqual(roles, [
            "user", "assistant", "tool", "user", "note", "note", "note", "compaction",
        ])
        assistant = snap["messages"][1]
        self.assertEqual(assistant["blocks"][0], {"type": "thinking", "text": "think"})
        self.assertEqual(assistant["blocks"][1]["type"], "tool_call")
        self.assertEqual(assistant["blocks"][1]["name"], "bash")
        self.assertEqual(json.loads(assistant["blocks"][1]["arguments"]), {"command": "ls"})
        self.assertEqual(assistant["blocks"][2], {"type": "text", "text": "answer"})
        tool = snap["messages"][2]
        self.assertEqual(tool["name"], "bash")
        self.assertFalse(tool["isError"])
        image = snap["messages"][3]["blocks"][1]
        self.assertEqual(image["type"], "image")
        self.assertEqual(image["mime"], "image/png")
        self.assertEqual(image["url"],
                         "/api/v1/sessions/%s/images/m4/1" % self.SID)
        notes = snap["messages"][4:7]
        self.assertEqual([n["customType"] for n in notes],
                         ["other-note", "subagent-notify", "background-task-notification"])
        self.assertEqual(notes[0]["text"], "visible note")
        self.assertEqual(notes[1]["text"], "sub done")
        self.assertEqual(snap["messages"][-1]["role"], "compaction")

    def test_inputs_outline_and_anchor_after_pages(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/inputs" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertEqual(payload["total"], 2)
        self.assertEqual([i["id"] for i in payload["inputs"]], ["m1", "m4"])
        self.assertEqual(payload["inputs"][0]["preview"], "hello")
        self.assertFalse(payload["inputs"][0]["hasImage"])
        self.assertEqual(payload["inputs"][1]["preview"], "look")
        self.assertTrue(payload["inputs"][1]["hasImage"])
        self.assertNotIn(PNG_B64.encode(), data)

        status, data, _h = api_request(
            self.viewer.port,
            "/api/v1/sessions/%s/messages?limit=4&anchor=m4" % self.SID, token=TOKEN)
        page = json.loads(data)
        self.assertEqual(status, 200)
        self.assertEqual([m["id"] for m in page["messages"]], ["m3", "m4", "cm1", "cm3"])
        self.assertEqual(page["nextBefore"], "m3")
        self.assertEqual(page["nextAfter"], "cm3")
        self.assertEqual(page["total"], 8)
        status, data, _h = api_request(
            self.viewer.port,
            "/api/v1/sessions/%s/messages?limit=2&after=cm3" % self.SID, token=TOKEN)
        page = json.loads(data)
        self.assertEqual([m["id"] for m in page["messages"]], ["cm4", "cp1"])
        self.assertIsNone(page["nextAfter"])
        status, data, _h = api_request(
            self.viewer.port,
            "/api/v1/sessions/%s/messages?limit=4&anchor=missing" % self.SID, token=TOKEN)
        page = json.loads(data)
        self.assertEqual(page["messages"], [])
        self.assertIsNone(page["nextBefore"])
        self.assertIsNone(page["nextAfter"])

    def test_messages_pagination_tail_and_before_cursor(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages?limit=2" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:200])
        page = json.loads(data)
        self.assertEqual([m["id"] for m in page["messages"]], ["cm4", "cp1"])
        self.assertEqual(page["nextBefore"], "cm4")
        self.assertEqual(page["total"], 8)
        status, data, _h = api_request(
            self.viewer.port,
            "/api/v1/sessions/%s/messages?limit=2&before=cm4" % self.SID, token=TOKEN)
        page = json.loads(data)
        self.assertEqual([m["id"] for m in page["messages"]], ["cm1", "cm3"])
        self.assertEqual(page["nextBefore"], "cm1")
        self.assertEqual(page["total"], 8)
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages?limit=100" % self.SID, token=TOKEN)
        page = json.loads(data)
        self.assertEqual(len(page["messages"]), 8)
        self.assertIsNone(page["nextBefore"])

    def test_images_serves_bytes_with_bearer(self):
        status, data, headers = api_request(
            self.viewer.port, "/api/v1/sessions/%s/images/m4/1" % self.SID, token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(data, base64.b64decode(PNG_B64))
        self.assertEqual(headers.get("Content-Type"), "image/png")
        status, _d, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/images/m4/1" % self.SID)
        self.assertEqual(status, 401)
        status, _d, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/images/m4/0" % self.SID, token=TOKEN)
        self.assertEqual(status, 404)

    def test_history_merges_box_history_and_past_user_messages(self):
        server.history_push(self.SID, "from box")
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/history" % self.SID, token=TOKEN)
        self.assertEqual(status, 200)
        items = json.loads(data)["items"]
        self.assertEqual(items[0], "from box")
        self.assertIn("look", items)
        self.assertIn("hello", items)

    def test_unknown_session_is_404_json(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/missing/snapshot", token=TOKEN)
        self.assertEqual(status, 404)
        self.assertIn("error", json.loads(data))


class LiveActions(unittest.TestCase):
    SID = "aaaa1111-2222-3333-4444-555566667777"

    @classmethod
    def setUpClass(cls):
        cls.bridge = ThreadingHTTPServer(("127.0.0.1", 0), ApiBridge)
        cls.bridge_port = cls.bridge.server_address[1]
        threading.Thread(target=cls.bridge.serve_forever, daemon=True).start()
        cls.viewer = Viewer()
        cls.tmp = tempfile.mkdtemp(prefix="pi-eink-api-proj-")
        rows = [
            {"type": "session", "id": cls.SID, "cwd": cls.tmp},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
            {"type": "message", "id": "m2", "timestamp": 1700000002000,
             "message": {"role": "assistant", "content": [
                 {"type": "toolCall", "name": "bash", "arguments": {"command": "sleep"}},
             ]}},
        ]
        cls.path = write_session(cls.SID, cls.tmp, rows)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
        cls.live = {
            cls.SID: {"pid": os.getpid(), "port": cls.bridge_port, "cwd": cls.tmp,
                      "updatedAt": stamp},
        }
        cls.patch = mock.patch.object(server, "live_bridges", lambda: cls.live)
        cls.patch.start()

    @classmethod
    def tearDownClass(cls):
        cls.patch.stop()
        cleanup_session(cls.path)
        shutil.rmtree(cls.tmp, ignore_errors=True)
        cls.viewer.close()
        cls.bridge.shutdown()
        cls.bridge.server_close()

    def setUp(self):
        ApiBridge.seen = []
        ApiBridge.routes = {
            "/state": {
                "idle": False,
                "ask": [{"toolCallId": "tc1", "at": 1, "questions": [
                    {"question": "Pick?", "header": "H", "multiSelect": False,
                     "options": [{"label": "A", "description": "first"}]}]}],
                "bg": [{"id": "b1", "name": "job", "status": "running",
                        "startTime": 1000, "endTime": 0, "error": ""}],
                "pending": False,
                "queued": 1,
                "image": True,
                "model": "openai/gpt",
                "thinking": "medium",
                "context": {"tokens": 10, "window": 100, "percent": 10},
                "runStartedAt": 1700000000123,
                "features": ["reload", "suggestPaging", "uiPrompt", "uiAnswer",
                              "uiAnswerLive", "forkAt", "spawn", "image", "multiImage", "queue",
                              "phase", "steer", "trust", "title", "runStartedAt"],
            },
            "/queue": {"items": [{"i": 1, "text": "queued", "at": 123}],
                       "pending": False, "armed": True},
            "/suggest": {"items": [
                {"label": "/model", "desc": "pick model", "insert": "/model "},
                {"label": "gpt", "desc": "当前 \u00b7 openai", "insert": "/model openai/gpt "},
                {"text": "/help", "desc": "help", "current": False},
                {"text": "/reload", "desc": "reload", "current": False},
            ]},
            "/bglog": {"ok": True, "id": "b1", "text": "line one\nline two"},
        }

    def test_snapshot_reflects_live_bridge_runtime_and_cards(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        snap = json.loads(data)
        session = snap["session"]
        self.assertTrue(session["live"])
        self.assertEqual(session["port"], self.bridge_port)
        self.assertTrue(session["busy"])
        self.assertEqual(session["model"], "openai/gpt")
        self.assertEqual(session["thinking"], "medium")
        self.assertEqual(session["context"], {"tokens": 10, "window": 100, "percent": 10})
        self.assertEqual(session["queued"], 1)
        self.assertEqual(session["busySinceMs"], 1700000000123)
        self.assertTrue(snap["runtime"]["activity"].startswith("\u25b8"))
        self.assertEqual(snap["session"]["activityKind"], "tool")
        self.assertEqual(snap["runtime"]["activityKind"], "tool")
        self.assertIsNone(session["waitingForUser"])
        self.assertEqual(snap["cards"]["ask"][0]["toolCallId"], "tc1")
        self.assertEqual(snap["cards"]["ask"][0]["questions"][0]["options"][0]["label"], "A")
        self.assertEqual(snap["cards"]["bg"][0]["id"], "b1")
        self.assertEqual(snap["cards"]["queue"][0]["text"], "queued")

    def test_live_body_and_tool_text_tails_text_only(self):
        # Multi-line streaming text: liveBody keeps the full tail incl. newlines while
        # legacy liveText stays single-line clipped.
        long_tail = "第一行\n第二行\n第三行需要保留很长很长很长很长很长很长很长的一段文字"
        ApiBridge.routes["/state"]["liveText"] = long_tail
        ApiBridge.routes["/state"]["liveTextKind"] = "text"
        ApiBridge.routes["/state"]["toolText"] = "tool out 1\ntool out 2"
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        session = json.loads(data)["session"]
        self.assertEqual(session.get("liveBody"), long_tail)
        self.assertEqual(session.get("liveToolText"), "tool out 1\ntool out 2")
        self.assertNotIn("\n", session.get("liveText", ""))
        self.assertTrue(session["liveText"].endswith("…"))
        # Thinking content (kind=thinking) is never exposed, even if a legacy bridge
        # put it in liveText; persisted thinking rows are not used as a fallback.
        ApiBridge.routes["/state"]["liveText"] = "秘密思考不该出现"
        ApiBridge.routes["/state"]["liveTextKind"] = "thinking"
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        session = json.loads(data)["session"]
        self.assertNotIn("liveBody", session)
        self.assertNotIn("秘密思考不该出现", data.decode("utf-8"))
        self.assertIs(session.get("liveTextPlaceholder"), True)
        self.assertIn(session["liveText"], server.api._LIVE_PLACEHOLDERS)
        ApiBridge.routes["/state"]["liveTextKind"] = ""
        clipped = server.api._clip_live_text(server, "line\n" * 20 + "x" * 1000)
        self.assertNotIn("\n", clipped)
        self.assertLessEqual(len(clipped), 37)
        self.assertTrue(clipped.endswith("…"))
        self.assertEqual(server.api._live_body(server, "a\n" * 2000), "a\n" * 599 + "a")

    def test_snapshot_exposes_live_streaming_text_only_while_busy(self):
        ApiBridge.routes["/state"]["liveText"] = "决定先检查文件"
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        snap = json.loads(data)
        self.assertEqual(snap["session"]["liveText"], "决定先检查文件")
        self.assertEqual(snap["session"].get("liveBody"), "决定先检查文件")
        ApiBridge.routes["/state"]["liveText"] = "   "
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        snap = json.loads(data)
        self.assertIn(snap["session"]["liveText"], server.api._LIVE_PLACEHOLDERS)
        self.assertIs(snap["session"]["liveTextPlaceholder"], True)
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        snap2 = json.loads(data)
        self.assertEqual(snap2["session"]["liveText"], snap["session"]["liveText"],
                         "placeholder must stay stable within one run")
        self.assertIs(snap2["session"]["liveTextPlaceholder"], True)
        ApiBridge.routes["/state"]["idle"] = True
        ApiBridge.routes["/state"]["liveText"] = "idle stale text"
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        snap = json.loads(data)
        self.assertNotIn("liveText", snap["session"])
        self.assertNotIn("liveTextPlaceholder", snap["session"])

    def test_live_placeholder_language_and_activity_suppression(self):
        self.assertIn(server.api._live_placeholder("sid", 1, "en"), server.api._LIVE_PLACEHOLDERS_EN)
        self.assertIn(server.api._live_placeholder("sid", 1, "zh"), server.api._LIVE_PLACEHOLDERS)
        self.assertEqual(server.api._live_activity_text("▸ think", "thinking", "x", False), "▸ …")
        self.assertEqual(server.api._live_activity_text("▸ text", "text", "x", False), "")
        self.assertEqual(server.api._live_activity_text("▸ bash ls", "tool", "x", False), "▸ bash ls")
        self.assertEqual(server.api._live_activity_text("▸ think", "thinking", "x", True), "▸ …")
        self.assertEqual(server.api._live_activity_text("", "", "", False), "")
        self.assertEqual(server.api._live_activity_kind("", "x", False, "thinking"), "thinking")
        self.assertEqual(server.api._live_activity_kind("", "x", False, "text"), "text")
        self.assertEqual(server.api._live_activity_kind("", "x", False, ""), "thinking")
        self.assertEqual(server.api._live_activity_kind("", "x", True, ""), "thinking")
        self.assertEqual(server.api._live_activity_kind("tool", "x", False, "thinking"), "tool")

    def test_intercom_sent_custom_entry_becomes_outgoing_note(self):
        rows = [
            {"type": "custom", "customType": "intercom_sent", "id": "sent-1",
             "timestamp": 1700000000000,
             "data": {"to": "持续优化", "message": {"text": "hello **there**"},
                      "messageId": "m-1", "timestamp": 1700000000000}},
            {"type": "custom", "customType": "other_entry", "id": "skip-1",
             "data": {"to": "nobody"}},
        ]
        msgs = server.api._messages_from_rows(server, rows, "sid")
        self.assertEqual(len(msgs), 1)
        msg = msgs[0]
        self.assertEqual(msg["role"], "note")
        self.assertEqual(msg["customType"], "intercom_sent")
        self.assertEqual(msg["details"], {"toName": "持续优化",
                                          "bodyText": "hello **there**",
                                          "messageId": "m-1"})
        self.assertEqual(msg["text"], "hello **there**")

    def test_live_text_is_clipped_to_one_phone_line(self):
        self.assertEqual(server.api._clip_live_text(server, "a\n\nb  c"), "a b c")
        clipped = server.api._clip_live_text(server, "思考内容" * 40)
        self.assertNotIn("\n", clipped)
        self.assertTrue(clipped.endswith("…"))
        self.assertLessEqual(len(clipped), 19)
        # 17pt CJK glyphs must fit a 343pt iPhone SE content width including ellipsis.
        self.assertLessEqual(len(clipped) * 17, 343)
        self.assertEqual(server.api._clip_live_text(server, "   "), "")

    def test_queue_bglog_and_suggest_proxy(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/queue" % self.SID, token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["items"][0]["text"], "queued")
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/bglog?id=b1&max=8000" % self.SID,
            token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data), {"ok": True, "id": "b1", "text": "line one\nline two"})
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/suggest?q=%%2Fmo" % self.SID, token=TOKEN)
        self.assertEqual(status, 200)
        items = json.loads(data)["items"]
        self.assertEqual(items[0], {"text": "/model", "desc": "pick model", "current": False})
        self.assertEqual(items[1]["text"], "/model openai/gpt")
        self.assertTrue(items[1]["current"])
        self.assertEqual(items[2], {"text": "/help", "desc": "help", "current": False})

    def test_rename_posts_title_to_live_bridge_and_returns_shown_title(self):
        ApiBridge.routes["/act/title"] = {"ok": True, "msg": "renamed"}
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
            token=TOKEN, body={"title": "  My  title\nnow "})
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["name"], "My title now")
        seen = ApiBridge.seen[-1]
        self.assertEqual(seen["path"], "/act/title")
        form = urllib.parse.parse_qs(seen["body"])
        self.assertEqual(form["title"], ["My title now"])
        # the viewer never writes the transcript itself: without a session_info entry
        # the shown title still falls back to the last question
        self.assertEqual(payload["title"], "hi")

    def test_rename_rejects_oversize_and_invalid_payload(self):
        for body in ({"title": "x" * (server.api._TITLE_MAX + 1)}, {"title": 5}, {},
                     "not-an-object"):
            ApiBridge.seen = []
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
                token=TOKEN, body=body)
            self.assertEqual(status, 400, (body, data[:200]))
            self.assertFalse(json.loads(data)["ok"])
            self.assertEqual(ApiBridge.seen, [])
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
            token=TOKEN, body={"title": "  "})
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(json.loads(data)["name"], "")

    def test_rename_without_title_feature_returns_501_unsupported(self):
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched.pop("features", None)
        ApiBridge.routes["/state"] = patched
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
                token=TOKEN, body={"title": "x"}, headers={"X-Eink-Lang": "en"})
            self.assertEqual(status, 501, data[:200])
            payload = json.loads(data)
            self.assertFalse(payload["ok"])
            self.assertEqual(payload["error"], "unsupported")
            self.assertIn("reload", payload["msg"])
            self.assertFalse(any(r["path"] == "/act/title" for r in ApiBridge.seen))
        finally:
            ApiBridge.routes["/state"] = original

    def test_rename_auto_reloads_old_bridge_when_idle(self):
        original = dict(ApiBridge.routes["/state"])
        old_state = dict(original)
        old_state["idle"] = True
        old_state["protocol"] = 2
        old_state["features"] = [f for f in original["features"] if f != "title"]
        ApiBridge.routes["/state"] = old_state
        ApiBridge.routes["/act/title"] = {"ok": True, "msg": "renamed"}

        def reload_route(_handler):
            ApiBridge.routes["/state"] = original
            return {"ok": True, "msg": "reloading"}

        ApiBridge.routes["/act/say"] = reload_route
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
                token=TOKEN, body={"title": "auto reload"})
            self.assertEqual(status, 200, data[:300])
            payload = json.loads(data)
            self.assertTrue(payload["ok"])
            self.assertEqual(payload["name"], "auto reload")
            paths = [r["path"] for r in ApiBridge.seen]
            self.assertIn("/act/say", paths)
            self.assertIn("/act/title", paths)
            self.assertLess(paths.index("/act/say"), paths.index("/act/title"))
            say = next(r for r in ApiBridge.seen if r["path"] == "/act/say")
            self.assertEqual(urllib.parse.parse_qs(say["body"]).get("text"), ["/reload"])
        finally:
            ApiBridge.routes["/state"] = original
            ApiBridge.routes.pop("/act/say", None)
            ApiBridge.routes.pop("/act/title", None)

    def test_snapshot_auto_reloads_old_bridge_missing_ui_answer(self):
        server.api._UI_ANSWER_UPGRADE.clear()
        original = dict(ApiBridge.routes["/state"])
        old = dict(original)
        old["idle"] = True
        old["protocol"] = 2
        old["features"] = [f for f in original["features"] if f != "uiAnswerLive"]
        ApiBridge.routes["/state"] = old
        ApiBridge.routes["/act/say"] = {"ok": True, "msg": "reloading"}
        try:
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertEqual(status, 200)
            says = [r for r in ApiBridge.seen if r["path"] == "/act/say"]
            self.assertEqual(len(says), 1)
            self.assertEqual(urllib.parse.parse_qs(says[0]["body"]).get("text"), ["/reload"])
            # Cooldown keeps the 1.2s snapshot poll from reloading on every request.
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertEqual(status, 200)
            self.assertEqual(len([r for r in ApiBridge.seen if r["path"] == "/act/say"]), 1)
            # A busy session cannot process /reload; skip it.
            busy = dict(old)
            busy["idle"] = False
            server.api._UI_ANSWER_UPGRADE.clear()
            ApiBridge.routes["/state"] = busy
            api_request(self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertEqual(len([r for r in ApiBridge.seen if r["path"] == "/act/say"]), 1)
            # Once the upgraded bridge reports uiAnswer the attempt record is cleared.
            fresh = dict(old)
            fresh["features"] = list(original["features"])
            ApiBridge.routes["/state"] = fresh
            server.api._UI_ANSWER_UPGRADE[self.SID] = {"at": time.monotonic(), "tries": 1}
            api_request(self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertNotIn(self.SID, server.api._UI_ANSWER_UPGRADE)
        finally:
            ApiBridge.routes["/state"] = original
            ApiBridge.routes.pop("/act/say", None)
            server.api._UI_ANSWER_UPGRADE.pop(self.SID, None)

    def test_sessions_list_auto_reloads_old_bridge_missing_ui_answer(self):
        server.api._UI_ANSWER_UPGRADE.clear()
        original = dict(ApiBridge.routes["/state"])
        old = dict(original)
        old["idle"] = True
        old["protocol"] = 2
        old["features"] = [f for f in original["features"] if f != "uiAnswerLive"]
        ApiBridge.routes["/state"] = old
        ApiBridge.routes["/act/say"] = {"ok": True, "msg": "reloading"}
        try:
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]), \
                 mock.patch.object(server, "is_temp_dir", lambda path, roots=None: False), \
                 mock.patch.object(server, "is_worktree_dir", lambda path: False), \
                 mock.patch.object(server, "is_main_workdir", lambda cwd, roots=None: True):
                status, data, _h = api_request(
                    self.viewer.port,
                    "/api/v1/sessions?" + urllib.parse.urlencode({"project": self.tmp}),
                    token=TOKEN)
            self.assertEqual(status, 200, data[:200])
            says = [r for r in ApiBridge.seen if r["path"] == "/act/say"]
            self.assertEqual(len(says), 1)
            self.assertEqual(urllib.parse.parse_qs(says[0]["body"]).get("text"), ["/reload"])
        finally:
            ApiBridge.routes["/state"] = original
            ApiBridge.routes.pop("/act/say", None)
            server.api._UI_ANSWER_UPGRADE.pop(self.SID, None)

    def test_rename_old_bridge_busy_returns_423_without_reload(self):
        original = dict(ApiBridge.routes["/state"])
        busy = dict(original)
        busy["idle"] = False
        busy["protocol"] = 2
        busy["features"] = [f for f in original["features"] if f != "title"]
        ApiBridge.routes["/state"] = busy
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
                token=TOKEN, body={"title": "x"}, headers={"X-Eink-Lang": "en"})
            self.assertEqual(status, 423, data[:200])
            payload = json.loads(data)
            self.assertFalse(payload["ok"])
            self.assertEqual(payload["error"], "bridge_busy")
            self.assertIn("running", payload["msg"].lower())
            self.assertFalse(any(r["path"] == "/act/say" for r in ApiBridge.seen))
            self.assertFalse(any(r["path"] == "/act/title" for r in ApiBridge.seen))
        finally:
            ApiBridge.routes["/state"] = original

    def test_rename_maps_old_bridge_404_to_501_unsupported(self):
        ApiBridge.routes["/act/title"] = (404, b"<html>unknown_action</html>")
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/title" % self.SID, "POST",
                token=TOKEN, body={"title": "x"})
            self.assertEqual(status, 501, data[:200])
            payload = json.loads(data)
            self.assertFalse(payload["ok"])
            self.assertEqual(payload["error"], "unsupported")
            self.assertNotIn("<html", payload["msg"])
        finally:
            ApiBridge.routes.pop("/act/title", None)

    def test_rename_of_non_live_session_is_409(self):
        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/title" % "99991111-2222-3333-4444-555566667777",
            "POST", token=TOKEN, body={"title": "x"})
        self.assertEqual(status, 404)
        self.assertFalse(json.loads(data)["ok"])
        path = write_session("eeee1111-2222-3333-4444-555566667777", self.tmp, [
            {"type": "session", "id": "eeee1111-2222-3333-4444-555566667777", "cwd": self.tmp},
            {"type": "message", "id": "m1", "message": {"role": "user", "content": "hello"}},
        ])
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/eeee1111-2222-3333-4444-555566667777/title",
                "POST", token=TOKEN, body={"title": "x"})
            self.assertEqual(status, 409)
            self.assertEqual(json.loads(data)["error"], "not_live")
            self.assertEqual(ApiBridge.seen, [])
        finally:
            cleanup_session(path)

    def test_session_title_uses_latest_session_info_and_clears(self):
        path = self.path
        original = path.read_text()
        try:
            with path.open("a", encoding="utf-8") as fh:
                for name in ("第一版", "自定义 标题"):
                    fh.write(json.dumps({"type": "session_info", "id": "si-" + name,
                                         "name": name}) + "\n")
            server.SESSION_META_CACHE.clear()
            self.assertEqual(server.session_name(path), "自定义 标题")
            self.assertEqual(server.session_title(path), "自定义 标题")
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(data)["session"]["title"], "自定义 标题")
            with path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps({"type": "session_info", "id": "si-clear", "name": ""}) + "\n")
            self.assertEqual(server.session_name(path), "")
            self.assertEqual(server.session_title(path), "hi")
        finally:
            path.write_text(original)
            server.SESSION_META_CACHE.clear()

    def test_session_name_found_early_after_large_transcript_and_updates_incrementally(self):
        path = self.path
        original = path.read_text()
        try:
            rows = [
                {"type": "session", "id": self.SID, "cwd": self.tmp},
                {"type": "session_info", "id": "si-early", "name": "早上会话"},
                {"type": "message", "id": "u1", "timestamp": 1,
                 "message": {"role": "user", "content": "first"}},
                {"type": "message", "id": "a1", "timestamp": 2,
                 "message": {"role": "assistant", "content": [{"type": "text", "text": "x" * 1_200_000}]}},
                {"type": "message", "id": "u2", "timestamp": 3,
                 "message": {"role": "user", "content": "last question"}},
            ]
            path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
            server.SESSION_META_CACHE.clear()
            self.assertEqual(server.session_name(path), "早上会话")
            self.assertEqual(server.session_title(path), "早上会话")
            # The cached scan advances incrementally as the append-only file grows.
            with path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps({"type": "session_info", "id": "si-late", "name": "新名字"},
                                    ensure_ascii=False) + "\n")
            self.assertEqual(server.session_name(path), "新名字")
            self.assertEqual(server.session_title(path), "新名字")
            with path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps({"type": "session_info", "id": "si-clear", "name": ""}) + "\n")
            self.assertEqual(server.session_name(path), "")
            self.assertEqual(server.session_title(path), "last question")
        finally:
            path.write_text(original)
            server.SESSION_META_CACHE.clear()

    def test_answer_action_maps_json_to_bridge_form(self):
        body = {"toolCallId": "tc1", "cancel": False,
                "answers": [{"questionIndex": 0, "optionIndexes": [0], "text": ""}]}
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/answer" % self.SID, "POST",
            token=TOKEN, body=body, headers={"X-Eink-Lang": "en"})
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(json.loads(data), {"ok": True, "msg": "fake bridge"})
        self.assertEqual(len(ApiBridge.seen), 1)
        seen = ApiBridge.seen[0]
        self.assertEqual(seen["path"], "/act/answer")
        form = urllib.parse.parse_qs(seen["body"])
        self.assertEqual(form["id"], ["tc1"])
        self.assertEqual(form["cancel"], ["0"])
        self.assertEqual(json.loads(form["answers"][0]), body["answers"])
        self.assertEqual(seen["headers"].get("Accept"), "application/json")
        self.assertEqual(seen["headers"].get("X-Eink-Lang"), "en")
        self.assertEqual(seen["headers"].get("Cookie"), "pieink=" + TOKEN)

    def test_action_forms_for_bgkill_queue_and_plain_actions(self):
        cases = [
            ("bgkill", {"id": "b1"}, "/act/bgkill", {"id": ["b1"]}),
            ("qadd", {"text": "later"}, "/act/qadd", {"text": ["later"]}),
            ("qedit", {"text": "changed"}, "/act/qedit", {"text": ["changed"]}),
            ("qdel", {"i": 2}, "/act/qdel", {"i": ["2"]}),
            ("qmove", {"i": 2, "d": -1}, "/act/qmove", {"i": ["2"], "d": ["-1"]}),
        ]
        for action, body, path, expected in cases:
            ApiBridge.seen = []
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/actions/%s" % (self.SID, action),
                "POST", token=TOKEN, body=body)
            self.assertEqual(status, 200, (action, data[:200]))
            self.assertEqual(ApiBridge.seen[0]["path"], path)
            form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
            for key, value in expected.items():
                self.assertEqual(form[key], value)
        ApiBridge.seen = []
        status, _data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/stop" % self.SID,
            "POST", token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(ApiBridge.seen[0]["path"], "/act/stop")
        self.assertEqual(ApiBridge.seen[0]["body"], "")

    def test_qedit_forwards_item_and_text_while_qadd_stays_text_only(self):
        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/qedit" % self.SID,
            "POST", token=TOKEN, body={"i": 3, "text": "edited"})
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(ApiBridge.seen[0]["path"], "/act/qedit")
        form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
        self.assertEqual(form["i"], ["3"])
        self.assertEqual(form["text"], ["edited"])

        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/qadd" % self.SID,
            "POST", token=TOKEN, body={"i": 9, "text": "queued"})
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(ApiBridge.seen[0]["path"], "/act/qadd")
        form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
        self.assertEqual(form["text"], ["queued"])
        self.assertNotIn("i", form)

    def test_unknown_action_and_bridge_error_status(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/nope" % self.SID,
            "POST", token=TOKEN, body={})
        self.assertEqual(status, 404)
        self.assertFalse(json.loads(data)["ok"])
        ApiBridge.routes["/act/approve"] = (409, {"ok": False, "msg": "already answered"})
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/approve" % self.SID,
            "POST", token=TOKEN)
        self.assertEqual(status, 409)
        self.assertEqual(json.loads(data), {"ok": False, "msg": "already answered"})

    def test_snapshot_waiting_for_user_prompt_is_observe_only(self):
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["uiPrompt"] = {
            "active": True, "kind": "select",
            "title": "Allow dangerous command?", "at": 1700000000000,
        }
        ApiBridge.routes["/state"] = patched
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        finally:
            ApiBridge.routes["/state"] = original
        self.assertEqual(status, 200, data[:300])
        snap = json.loads(data)
        self.assertEqual(snap["session"]["waitingForUser"], {
            "active": True, "kind": "select",
            "title": "Allow dangerous command?", "at": 1700000000000,
        })
        # No response endpoint is invented for observe-only TUI prompts.
        status, _d, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/interactions/p/respond" % self.SID,
            "POST", token=TOKEN, body={})
        self.assertEqual(status, 404)

    def test_snapshot_exposes_answerable_ui_dialog_for_full_caps(self):
        original = ApiBridge.routes["/state"]
        dialog = {
            "id": "uid-1", "kind": "select", "title": "Send message",
            "message": "", "options": ["peer-a", "peer-b"], "placeholder": "",
            "at": 1700000000000, "timeoutMs": 12000,
        }
        patched = dict(original)
        patched["uiDialog"] = dialog
        ApiBridge.routes["/state"] = patched
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
            self.assertEqual(status, 200, data[:300])
            snap = json.loads(data)
            self.assertEqual(snap["session"]["uiDialog"], dialog)
            for bad in ({"id": "", "kind": "confirm"}, {"id": "x", "kind": "editor"},
                        "nope"):
                bad_state = dict(original)
                bad_state["uiDialog"] = bad
                ApiBridge.routes["/state"] = bad_state
                status, data, _h = api_request(
                    self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID,
                    token=TOKEN)
                self.assertEqual(status, 200, data[:300])
                self.assertIsNone(json.loads(data)["session"]["uiDialog"])
        finally:
            ApiBridge.routes["/state"] = original

    def test_fork_action_maps_json_to_bridge_and_returns_session_id(self):
        ApiBridge.seen = []
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False) as fh:
            fh.write(json.dumps({"type": "session", "id": "new-fork-sid", "cwd": "/tmp"}) + "\n")
            fork_file = fh.name
        new_sid = "01a2f0f0-0000-7000-8000-0000000000f0"
        ApiBridge.routes["/act/fork"] = {
            "ok": True, "msg": "已在新分叉打开",
            "sessionId": new_sid, "sessionFile": fork_file,
        }
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/actions/fork" % self.SID, "POST",
                token=TOKEN, body={"entryId": "a1b2c3d4", "position": "at"})
            self.assertEqual(status, 200, data[:200])
            payload = json.loads(data)
            self.assertEqual(payload.get("sessionId"), new_sid)
            seen = ApiBridge.seen[-1]
            self.assertEqual(seen["path"], "/act/fork")
            self.assertEqual(urllib.parse.parse_qs(seen["body"]),
                             {"entryId": ["a1b2c3d4"], "position": ["at"]})
            # The viewer primes the fork session path so the very next snapshot is not
            # a transient 404 while the live-bridge registry cache expires.
            status, snap, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % new_sid, token=TOKEN)
            self.assertEqual(status, 200, snap[:200])
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/actions/fork" % self.SID, "POST",
                token=TOKEN, body={"entryId": ""})
            self.assertEqual(status, 400)
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/actions/fork" % self.SID, "POST",
                token=TOKEN, body={"entryId": "x", "position": "bogus"})
            self.assertEqual(status, 400)
        finally:
            ApiBridge.routes.pop("/act/fork", None)
            try:
                os.unlink(fork_file)
            except OSError:
                pass

    def test_uianswer_action_maps_json_to_bridge_form(self):
        ApiBridge.seen = []
        cases = [
            ({"id": "uid-1", "value": True}, {"id": ["uid-1"], "cancel": ["0"], "value": ["1"]}),
            ({"id": "uid-2", "value": "peer-a"}, {"id": ["uid-2"], "cancel": ["0"], "value": ["peer-a"]}),
            ({"id": "uid-3", "cancel": True}, {"id": ["uid-3"], "cancel": ["1"]}),
        ]
        for body, expected in cases:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/actions/uianswer" % self.SID,
                "POST", token=TOKEN, body=body)
            self.assertEqual(status, 200, data[:200])
            seen = ApiBridge.seen[-1]
            self.assertEqual(seen["path"], "/act/uianswer")
            self.assertEqual(urllib.parse.parse_qs(seen["body"]), expected)
        status, _data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/uianswer" % self.SID,
            "POST", token=TOKEN, body={"value": True})
        self.assertEqual(status, 400)

    def test_sessions_list_reports_busy_for_live_session(self):
        def fetch():
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]), \
                 mock.patch.object(server, "is_temp_dir", lambda path, roots=None: False), \
                 mock.patch.object(server, "is_worktree_dir", lambda path: False), \
                 mock.patch.object(server, "is_main_workdir",
                                   lambda cwd, roots=None: True):
                status, data, _h = api_request(
                    self.viewer.port,
                    "/api/v1/sessions?" + urllib.parse.urlencode({"project": self.tmp}),
                    token=TOKEN)
            self.assertEqual(status, 200, data[:200])
            return next(item for item in json.loads(data)["sessions"]
                        if item["id"] == self.SID)

        row = fetch()
        self.assertTrue(row["live"])
        self.assertTrue(row["busy"])
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["idle"] = True
        ApiBridge.routes["/state"] = patched
        try:
            row = fetch()
            self.assertTrue(row["live"])
            self.assertFalse(row["busy"])
        finally:
            ApiBridge.routes["/state"] = original

    def test_sessions_list_reports_running_background_tasks(self):
        def fetch():
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]), \
                 mock.patch.object(server, "is_temp_dir", lambda path, roots=None: False), \
                 mock.patch.object(server, "is_worktree_dir", lambda path: False), \
                 mock.patch.object(server, "is_main_workdir",
                                   lambda cwd, roots=None: True):
                status, data, _h = api_request(
                    self.viewer.port,
                    "/api/v1/sessions?" + urllib.parse.urlencode({"project": self.tmp}),
                    token=TOKEN)
            self.assertEqual(status, 200, data[:200])
            return next(item for item in json.loads(data)["sessions"]
                        if item["id"] == self.SID)

        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["bg"] = [
            {"id": "bg-run", "name": "job", "status": "running", "startTime": 1},
            {"id": "bg-done", "name": "done", "status": "completed", "startTime": 1},
            {"id": "bg-fail", "name": "fail", "status": "failed", "startTime": 1},
        ]
        ApiBridge.routes["/state"] = patched
        try:
            row = fetch()
            self.assertTrue(row["live"])
            self.assertEqual(row["bgRunning"], 1)
            patched["bg"] = [{"id": "bg-done", "name": "done", "status": "completed"}]
            ApiBridge.routes["/state"] = dict(patched)
            self.assertEqual(fetch()["bgRunning"], 0)
        finally:
            ApiBridge.routes["/state"] = original

    def test_sessions_list_reports_waiting_kind(self):
        def fetch():
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]), \
                 mock.patch.object(server, "is_temp_dir", lambda path, roots=None: False), \
                 mock.patch.object(server, "is_worktree_dir", lambda path: False), \
                 mock.patch.object(server, "is_main_workdir",
                                   lambda cwd, roots=None: True):
                status, data, _h = api_request(
                    self.viewer.port,
                    "/api/v1/sessions?" + urllib.parse.urlencode({"project": self.tmp}),
                    token=TOKEN)
            self.assertEqual(status, 200, data[:200])
            return next(item for item in json.loads(data)["sessions"]
                        if item["id"] == self.SID)

        # The fixture bridge state carries an open ask questionnaire.
        self.assertEqual(fetch()["waiting"], "ask")
        with mock.patch.object(server, "pending_approval", lambda: {"id": "p1", "at": 1}), \
             mock.patch.object(server, "pending_owned_by", lambda port, data: True):
            self.assertEqual(fetch()["waiting"], "approval")
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["ask"] = []
        ApiBridge.routes["/state"] = patched
        try:
            self.assertEqual(fetch()["waiting"], "")
            patched["uiPrompt"] = {"active": True, "kind": "confirm", "title": "Confirm"}
            ApiBridge.routes["/state"] = dict(patched)
            self.assertEqual(fetch()["waiting"], "ui")
        finally:
            ApiBridge.routes["/state"] = original

    def test_waiting_kind_hides_approval_and_ask_from_readonly(self):
        waiting = server.api._waiting_kind
        ask_state = {"idle": True,
                     "ask": [{"toolCallId": "tc1", "questions": [{"question": "Q"}]}]}
        with mock.patch.object(server, "pending_owned_by", lambda port, data: True):
            self.assertEqual(waiting(server, 8012, ask_state, "full", {"id": "p1"}), "approval")
            self.assertEqual(waiting(server, 8012, ask_state, "readonly", {"id": "p1"}), "")
        self.assertEqual(waiting(server, 8012, ask_state, "full", None), "ask")
        self.assertEqual(waiting(server, 8012, ask_state, "readonly", None), "")
        ui_state = {"idle": True, "uiPrompt": {"active": True}}
        self.assertEqual(waiting(server, 8012, ui_state, "readonly", None), "ui")
        self.assertEqual(waiting(server, 0, ask_state, "full", None), "")

    def test_version_overview_marks_legacy_bridge_and_reloads_idle(self):
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["idle"] = True
        ApiBridge.routes["/state"] = patched
        ApiBridge.seen = []
        try:
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(self.viewer.port, "/api/v1/version", token=TOKEN)
            self.assertEqual(status, 200, data[:300])
            overview = json.loads(data)
            self.assertEqual(overview["apiVersion"], "1")
            self.assertEqual(overview["bridgeProtocol"], 2)
            self.assertTrue(overview["minAppVersion"])
            row = next(item for item in overview["sessions"] if item["id"] == self.SID)
            self.assertTrue(row["legacy"])
            self.assertIsNone(row["protocol"])
            self.assertFalse(row["busy"])
            self.assertTrue(row["canReload"])

            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(
                    self.viewer.port, "/api/v1/maintenance/reload-sessions", "POST",
                    token=TOKEN, body={})
            self.assertEqual(status, 200, data[:300])
            result = json.loads(data)
            self.assertTrue(result["ok"])
            self.assertIn(self.SID, result["reloaded"])
            self.assertEqual(ApiBridge.seen[-1]["path"], "/act/say")
            form = urllib.parse.parse_qs(ApiBridge.seen[-1]["body"])
            self.assertEqual(form["text"], ["/reload"])
        finally:
            ApiBridge.routes["/state"] = original

    def test_version_overview_does_not_assume_legacy_reload_support(self):
        original_state = ApiBridge.routes["/state"]
        original_suggest = ApiBridge.routes["/suggest"]
        patched = dict(original_state)
        patched["idle"] = True
        ApiBridge.routes["/state"] = patched
        ApiBridge.routes["/suggest"] = {"items": [{"text": "/model", "desc": "model", "current": False}]}
        try:
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(self.viewer.port, "/api/v1/version", token=TOKEN)
            row = next(item for item in json.loads(data)["sessions"] if item["id"] == self.SID)
            self.assertTrue(row["legacy"])
            self.assertFalse(row["canReload"])
            ApiBridge.seen = []
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(
                    self.viewer.port, "/api/v1/maintenance/reload-sessions", "POST",
                    token=TOKEN, body={})
            result = json.loads(data)
            self.assertEqual(status, 200)
            self.assertEqual(result["reloaded"], [])
            self.assertEqual(result["skipped"][0]["reason"], "unsupported")
            self.assertFalse(any(req["path"].startswith("/act/") for req in ApiBridge.seen))
        finally:
            ApiBridge.routes["/state"] = original_state
            ApiBridge.routes["/suggest"] = original_suggest

    def test_version_overview_detects_busy_and_new_protocol(self):
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["idle"] = True
        patched["protocol"] = 2
        patched["features"] = ["reload", "suggestPaging", "uiPrompt", "spawn", "image", "queue"]
        ApiBridge.routes["/state"] = patched
        try:
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(self.viewer.port, "/api/v1/version", token=TOKEN)
            row = next(item for item in json.loads(data)["sessions"] if item["id"] == self.SID)
            self.assertFalse(row["legacy"])
            self.assertEqual(row["protocol"], 2)
            self.assertTrue(row["canReload"])
            patched["idle"] = False
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(self.viewer.port, "/api/v1/version", token=TOKEN)
            row = next(item for item in json.loads(data)["sessions"] if item["id"] == self.SID)
            self.assertTrue(row["busy"])
            self.assertFalse(row["canReload"])
            ApiBridge.seen = []
            with mock.patch.object(server, "project_roots", lambda: [self.tmp]):
                status, data, _h = api_request(
                    self.viewer.port, "/api/v1/maintenance/reload-sessions", "POST",
                    token=TOKEN, body={"ids": [self.SID]})
            result = json.loads(data)
            self.assertEqual(status, 200)
            self.assertEqual(result["reloaded"], [])
            self.assertEqual(result["skipped"][0]["reason"], "busy")
            self.assertFalse(any(req["path"].startswith("/act/") for req in ApiBridge.seen))
        finally:
            ApiBridge.routes["/state"] = original

    def test_waiting_for_user_normalizes_invalid_kind_and_drops_empty_at(self):
        original = ApiBridge.routes["/state"]
        patched = dict(original)
        patched["uiPrompt"] = {"kind": "weird", "title": "  Pick one  ", "at": 0}
        ApiBridge.routes["/state"] = patched
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID, token=TOKEN)
        finally:
            ApiBridge.routes["/state"] = original
        self.assertEqual(status, 200, data[:300])
        snap = json.loads(data)
        self.assertEqual(snap["session"]["waitingForUser"], {
            "active": True, "kind": "custom", "title": "Pick one",
        })

    def test_reload_action_proxies_slash_reload_to_bridge_say(self):
        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/actions/reload" % self.SID,
            "POST", token=TOKEN)
        self.assertEqual(status, 200, data[:200])
        self.assertTrue(json.loads(data)["ok"])
        self.assertEqual(ApiBridge.seen[0]["path"], "/act/say")
        form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
        self.assertEqual(form["text"], ["/reload"])

    def test_post_message_text_and_image_validation(self):
        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "hello"})
        self.assertEqual(status, 200, data[:200])
        self.assertEqual(ApiBridge.seen[0]["path"], "/act/say")
        form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
        self.assertEqual(form["text"], ["hello"])
        self.assertNotIn("image", form)

        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "pic", "image": "aGVsbG8=", "mime": "image/png"})
        self.assertEqual(status, 200, data[:200])
        form = urllib.parse.parse_qs(ApiBridge.seen[0]["body"])
        self.assertEqual(form["image"], ["aGVsbG8="])
        self.assertEqual(form["mime"], ["image/png"])

        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "x", "image": "aGVsbG8=", "mime": "image/svg+xml"})
        self.assertEqual(status, 400)
        self.assertFalse(json.loads(data)["ok"])
        status, _d, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "x", "image": "not-base64!!", "mime": "image/png"})
        self.assertEqual(status, 400)
        self.assertEqual(ApiBridge.seen, [])

        # Multi-image payload: images[] wins over legacy fields, forwards repeated
        # image/mime form fields, and rejects >4 / malformed entries before bridge.
        ApiBridge.seen = []
        multi = [
            {"data": "aGVsbG8=", "mime": "image/png"},
            {"data": "d29ybGQ=", "mime": "image/jpeg"},
        ]
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "two", "images": multi})
        self.assertEqual(status, 200, data[:300])
        says = [r for r in ApiBridge.seen if r["path"] == "/act/say"]
        self.assertEqual(len(says), 1)
        form = urllib.parse.parse_qs(says[0]["body"])
        self.assertEqual(form["image"], ["aGVsbG8=", "d29ybGQ="])
        self.assertEqual(form["mime"], ["image/png", "image/jpeg"])
        for bad in (
            {"text": "x", "images": multi * 3},
            {"text": "x", "images": [{"data": "aGVsbG8=", "mime": "image/svg+xml"}]},
            {"text": "x", "images": [{"data": "bad!base64"}]},
            {"text": "x", "images": "nope"},
        ):
            ApiBridge.seen = []
            status, _d, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
                token=TOKEN, body=bad)
            self.assertEqual(status, 400, bad)
            self.assertFalse(any(r["path"].startswith("/act/") for r in ApiBridge.seen))

        # A busy bridge without multiImage returns 423 instead of silently dropping images.
        original = dict(ApiBridge.routes["/state"])
        old_state = dict(original)
        old_state["idle"] = False
        old_state["protocol"] = 2
        old_state["features"] = [f for f in original["features"] if f != "multiImage"]
        ApiBridge.routes["/state"] = old_state
        ApiBridge.seen = []
        try:
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
                token=TOKEN, body={"text": "two", "images": multi})
            self.assertEqual(status, 423, data[:300])
            self.assertEqual(json.loads(data)["error"], "bridge_busy")
            self.assertFalse(any(r["path"].startswith("/act/") for r in ApiBridge.seen))
        finally:
            ApiBridge.routes["/state"] = original

    def test_post_message_oversized_image_is_413(self):
        ApiBridge.seen = []
        huge = "A" * 1_300_004
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.SID, "POST",
            token=TOKEN, body={"text": "", "image": huge, "mime": "image/png"})
        self.assertEqual(status, 413, data[:200])
        payload = json.loads(data)
        self.assertFalse(payload["ok"])
        self.assertEqual(ApiBridge.seen, [])

    def test_projects_and_sessions_list(self):
        status, data, _h = api_request(self.viewer.port, "/api/v1/projects", token=TOKEN)
        self.assertEqual(status, 200)
        payload = json.loads(data)
        # Temp scratch projects/sessions are hidden from native lists (main working
        # dirs + main sessions only).
        self.assertFalse(any(p["path"] == self.tmp for p in payload["projects"]))
        self.assertEqual(payload["tempSessions"], [])
        for key in ("total", "hidden", "hasMore", "roots"):
            self.assertIn(key, payload)
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions?" + urllib.parse.urlencode({"project": self.tmp}),
            token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["sessions"], [])

    def test_projects_enter_running_directory(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/projects/enter", "POST", token=TOKEN,
            body={"path": self.tmp})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data), {"ok": True, "sessionId": self.SID})

    def test_projects_enter_force_new_skips_live_session(self):
        ApiBridge.seen = []
        with mock.patch.object(server, "wait_for_new_session_in", return_value="fresh-sid"):
            status, data, _h = api_request(
                self.viewer.port, "/api/v1/projects/enter", "POST", token=TOKEN,
                body={"path": self.tmp, "forceNew": True})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data), {"ok": True, "sessionId": "fresh-sid"})
        new_calls = [c for c in ApiBridge.seen if c["path"].startswith("/act/new")]
        self.assertEqual(len(new_calls), 1)
        form = urllib.parse.parse_qs(new_calls[0]["body"])
        self.assertEqual(form["dir"], [self.tmp])


class DeviceManagement(unittest.TestCase):
    OTHER_TOKEN = "b" * 43
    TOGGLE_TOKEN = "c" * 43
    READONLY_TOKEN = "d" * 43
    SID = "dddd1111-2222-3333-4444-555566667777"
    BASELINE = [
        {"id": "fixture-other", "name": "Other Device", "token": OTHER_TOKEN,
         "caps": "full", "createdAt": 1700000000000},
        {"id": "fixture-toggle", "name": "Toggle Device", "token": TOGGLE_TOKEN,
         "caps": "full", "createdAt": 1700000001000},
        {"id": "fixture-readonly", "name": "Readonly Device", "token": READONLY_TOKEN,
         "caps": "readonly", "createdAt": 1700000002000},
    ]

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        cls.devices_file = server.TOKEN_FILE.parent / "devices.json"

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()

    def setUp(self):
        server.api._PAIR_FAILS.clear()
        self._saved = self.devices_file.read_bytes() if self.devices_file.exists() else None
        self._write_devices(self.BASELINE)

    def tearDown(self):
        server.api._PAIR_FAILS.clear()
        if self._saved is None:
            try:
                self.devices_file.unlink()
            except FileNotFoundError:
                pass
        else:
            self.devices_file.parent.mkdir(parents=True, exist_ok=True)
            self.devices_file.write_bytes(self._saved)

    def _write_devices(self, devices):
        self.devices_file.parent.mkdir(parents=True, exist_ok=True)
        self.devices_file.write_text(
            json.dumps({"devices": devices}, ensure_ascii=False, indent=2))
        os.chmod(self.devices_file, 0o600)

    def _read_devices(self):
        return json.loads(self.devices_file.read_text()).get("devices", [])

    def test_devices_list_hides_tokens_sorts_and_marks_current(self):
        status, raw, _h = api_request(self.viewer.port, "/api/v1/devices", token=TOKEN)
        self.assertEqual(status, 200, raw[:200])
        payload = json.loads(raw)
        devices = payload["devices"]
        self.assertEqual([d["id"] for d in devices],
                         ["fixture-other", "fixture-toggle", "fixture-readonly"])
        for device in devices:
            self.assertEqual(set(device), {"id", "name", "caps", "createdAt", "current",
                                         "pushEnabled"})
            self.assertFalse(device["current"])
        for secret in (self.OTHER_TOKEN, self.TOGGLE_TOKEN, self.READONLY_TOKEN):
            self.assertNotIn(secret.encode("utf-8"), raw)

        status, raw, _h = api_request(self.viewer.port, "/api/v1/devices",
                                      token=self.OTHER_TOKEN)
        self.assertEqual(status, 200)
        by_id = {d["id"]: d for d in json.loads(raw)["devices"]}
        self.assertTrue(by_id["fixture-other"]["current"])
        self.assertFalse(by_id["fixture-toggle"]["current"])
        self.assertFalse(by_id["fixture-readonly"]["current"])
        self.assertEqual(by_id["fixture-readonly"]["caps"], "readonly")

    def test_pair_readonly_flag_sets_caps(self):
        status, raw, _h = api_request(self.viewer.port, "/api/v1/pair", "POST",
                                      body={"token": TOKEN, "name": "Reader",
                                            "readonly": True})
        self.assertEqual(status, 200, raw[:200])
        pair = json.loads(raw)
        self.assertEqual(pair["caps"], "readonly")
        stored = [d for d in self._read_devices() if d["id"] == pair["deviceId"]]
        self.assertEqual(len(stored), 1)
        self.assertEqual(stored[0]["caps"], "readonly")
        status, raw, _h = api_request(self.viewer.port, "/api/v1/me",
                                      token=pair["deviceToken"])
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw)["caps"], "readonly")

        status, raw, _h = api_request(self.viewer.port, "/api/v1/pair", "POST",
                                      body={"token": TOKEN, "name": "Writer"})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw)["caps"], "full")

    def test_delete_device_requires_full_and_persists(self):
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other", "DELETE")
        self.assertEqual(status, 401)
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other", "DELETE",
            token=self.READONLY_TOKEN)
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "readonly"})
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/missing", "DELETE", token=TOKEN)
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "not_found"})
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other", "DELETE", token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw), {"ok": True})
        self.assertFalse(any(d["id"] == "fixture-other" for d in self._read_devices()))
        self.assertEqual(self.devices_file.stat().st_mode & 0o777, 0o600)
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other", "DELETE", token=TOKEN)
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "not_found"})

    def test_caps_update_validates_persists_and_requires_full(self):
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other/caps", "POST",
            token=self.READONLY_TOKEN, body={"caps": "full"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "readonly"})
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other/caps", "POST",
            token=TOKEN, body={"caps": "admin"})
        self.assertEqual(status, 400)
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/missing/caps", "POST",
            token=TOKEN, body={"caps": "readonly"})
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(raw), {"ok": False, "error": "not_found"})

        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other/caps", "POST",
            token=TOKEN, body={"caps": "readonly"})
        self.assertEqual(status, 200, raw[:200])
        payload = json.loads(raw)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["device"], {
            "id": "fixture-other", "name": "Other Device", "caps": "readonly",
            "createdAt": 1700000000000, "current": False, "pushEnabled": False,
        })
        stored = [d for d in self._read_devices() if d["id"] == "fixture-other"][0]
        self.assertEqual(stored["caps"], "readonly")
        status, raw, _h = api_request(self.viewer.port, "/api/v1/me",
                                      token=self.OTHER_TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw)["caps"], "readonly")

        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/devices/fixture-other/caps", "POST",
            token=TOKEN, body={"caps": "full"})
        self.assertEqual(status, 200, raw[:200])
        self.assertEqual(json.loads(raw)["device"]["caps"], "full")
        self.assertEqual(self.devices_file.stat().st_mode & 0o777, 0o600)

    def test_readonly_caps_blocks_posts_but_allows_reads(self):
        path = write_session(self.SID, "/tmp/api-demo", [
            {"type": "session", "id": self.SID, "cwd": "/tmp/api-demo"},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
        ])
        self.addCleanup(cleanup_session, path)
        with mock.patch.object(server, "live_bridges", dict):
            status, raw, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/snapshot" % self.SID,
                token=self.READONLY_TOKEN)
            self.assertEqual(status, 200, raw[:200])
            self.assertEqual(json.loads(raw)["session"]["caps"], "readonly")
            status, raw, _h = api_request(self.viewer.port, "/api/v1/projects",
                                          token=self.READONLY_TOKEN)
            self.assertEqual(status, 200)
            status, raw, _h = api_request(
                self.viewer.port, "/api/v1/sessions/%s/queue" % self.SID,
                token=self.READONLY_TOKEN)
            self.assertNotEqual(status, 403)

            cases = [
                ("/api/v1/projects/roots", "POST", {"roots": ["/tmp"]}),
                ("/api/v1/projects/enter", "POST", {"path": "/tmp"}),
                ("/api/v1/sessions/%s/messages" % self.SID, "POST", {"text": "hi"}),
                ("/api/v1/sessions/%s/actions/stop" % self.SID, "POST", None),
                ("/api/v1/sessions/%s/resume" % self.SID, "POST", None),
                ("/api/v1/devices/fixture-other/caps", "POST", {"caps": "full"}),
                ("/api/v1/portfolio/lines/demo-line", "POST", {"next": "x", "blocker": ""}),
                ("/api/v1/supervisor/read", "POST", {}),
                ("/api/v1/supervisor/run", "POST", {}),
            ]
            for route, method, body in cases:
                status, raw, _h = api_request(
                    self.viewer.port, route, method, token=self.READONLY_TOKEN, body=body)
                self.assertEqual(status, 403, (route, status, raw[:200]))
                self.assertEqual(json.loads(raw), {"ok": False, "error": "readonly"})

    def test_pair_failures_are_rate_limited_and_success_clears(self):
        for _ in range(5):
            status, raw, _h = api_request(
                self.viewer.port, "/api/v1/pair", "POST",
                body={"token": "wrong", "name": "x"})
            self.assertEqual(status, 403, raw[:200])
            self.assertEqual(json.loads(raw), {"error": "invalid_token"})
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/pair", "POST",
            body={"token": "wrong", "name": "x"})
        self.assertEqual(status, 429)
        self.assertEqual(json.loads(raw), {"error": "too_many_attempts"})
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/pair", "POST",
            body={"token": TOKEN, "name": "blocked"})
        self.assertEqual(status, 429)

        server.api._PAIR_FAILS.clear()
        for _ in range(4):
            status, _raw, _h = api_request(
                self.viewer.port, "/api/v1/pair", "POST",
                body={"token": "wrong", "name": "x"})
            self.assertEqual(status, 403)
        status, raw, _h = api_request(
            self.viewer.port, "/api/v1/pair", "POST",
            body={"token": TOKEN, "name": "clears"})
        self.assertEqual(status, 200, raw[:200])
        self.assertEqual(server.api._PAIR_FAILS.get("127.0.0.1"), None)

        for _ in range(4):
            status, _raw, _h = api_request(
                self.viewer.port, "/api/v1/pair", "POST",
                body={"token": "wrong", "name": "x"})
            self.assertEqual(status, 403)


class EventsStream(unittest.TestCase):
    SID = "bbbb1111-2222-3333-4444-555566667777"

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        cls.patch = mock.patch.object(server, "live_bridges", dict)
        cls.patch.start()

    @classmethod
    def tearDownClass(cls):
        cls.patch.stop()
        cls.viewer.close()

    def test_events_sends_snapshot_then_update_on_change(self):
        path = write_session(self.SID, "/tmp/api-sse", [
            {"type": "session", "id": self.SID, "cwd": "/tmp/api-sse"},
            {"type": "message", "id": "s1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "one"}]}},
        ])
        self.addCleanup(cleanup_session, path)
        import http.client

        conn = http.client.HTTPConnection("127.0.0.1", self.viewer.port, timeout=5)
        conn.request("GET", "/api/v1/sessions/%s/events" % self.SID, headers={
            "Authorization": "Bearer " + TOKEN,
            "Accept": "text/event-stream",
        })
        res = conn.getresponse()
        self.assertEqual(res.status, 200)
        self.assertEqual(res.getheader("Content-Type"), "text/event-stream; charset=utf-8")

        def read_event():
            lines = []
            while True:
                raw = res.readline()
                if not raw:
                    return None
                line = raw.decode("utf-8").rstrip("\n")
                if line == "":
                    if lines:
                        break
                    continue
                lines.append(line)
            event = {"event": "", "id": "", "data": ""}
            for line in lines:
                if line.startswith("event: "):
                    event["event"] = line[7:]
                elif line.startswith("id: "):
                    event["id"] = line[4:]
                elif line.startswith("data: "):
                    event["data"] = line[6:]
            return event

        first = read_event()
        self.assertIsNotNone(first)
        self.assertEqual(first["event"], "snapshot")
        first_payload = json.loads(first["data"])
        self.assertEqual(first_payload["cursor"], first["id"])
        self.assertEqual(len(first_payload["messages"]), 1)

        with path.open("a") as fh:
            fh.write(json.dumps({
                "type": "message", "id": "s2", "timestamp": 1700000002000,
                "message": {"role": "assistant", "content": [{"type": "text", "text": "two"}]},
            }) + "\n")
        server.clear_rows_cache()
        server.SESSION_META_CACHE.clear()

        second = read_event()
        self.assertIsNotNone(second)
        self.assertEqual(second["event"], "update")
        self.assertGreater(int(second["id"]), int(first["id"]))
        update = json.loads(second["data"])
        self.assertEqual(update["cursor"], second["id"])
        self.assertEqual([m["id"] for m in update["messages"]], ["s1", "s2"])
        conn.close()



class P0RunPhaseBranchingApi(unittest.TestCase):
    """runPhase / trust / resources / branch filtering / compaction metadata /
    deliverAs passthrough / suggest groups."""

    LIVE_SID = "bbbb1111-2222-3333-4444-555566667777"
    BRANCH_SID = "bbbb1111-2222-3333-4444-555566668888"

    @classmethod
    def setUpClass(cls):
        cls.bridge = ThreadingHTTPServer(("127.0.0.1", 0), ApiBridge)
        cls.bridge_port = cls.bridge.server_address[1]
        threading.Thread(target=cls.bridge.serve_forever, daemon=True).start()
        cls.viewer = Viewer()
        cls.tmp = tempfile.mkdtemp(prefix="pi-eink-p0-")
        cls.live_rows = [
            {"type": "session", "id": cls.LIVE_SID, "cwd": cls.tmp},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
        ]
        cls.live_path = write_session(cls.LIVE_SID, cls.tmp, cls.live_rows)
        cls.branch_rows = [
            {"type": "session", "version": 3, "id": cls.BRANCH_SID, "cwd": cls.tmp},
            {"type": "message", "id": "br-u1", "parentId": None, "timestamp": 1700000200000,
             "message": {"role": "user", "content": [{"type": "text", "text": "Branch root question"}]}},
            {"type": "message", "id": "br-a1", "parentId": "br-u1", "timestamp": 1700000201000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Common answer"}]}},
            {"type": "message", "id": "br-u2a", "parentId": "br-a1", "timestamp": 1700000202000,
             "message": {"role": "user", "content": [{"type": "text", "text": "Abandoned branch question"}]}},
            {"type": "message", "id": "br-a2a", "parentId": "br-u2a", "timestamp": 1700000203000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Abandoned branch reply"}]}},
            {"type": "branch_summary", "id": "br-sum", "parentId": "br-a1", "fromId": "br-a2a",
             "timestamp": 1700000204000, "summary": "## Goal\n- explored the abandoned branch"},
            {"type": "message", "id": "br-u2b", "parentId": "br-sum", "timestamp": 1700000205000,
             "message": {"role": "user", "content": [{"type": "text", "text": "Active branch question"}]}},
            {"type": "message", "id": "br-a2b", "parentId": "br-u2b", "timestamp": 1700000206000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Active branch reply"}]}},
            {"type": "compaction", "id": "br-cmp", "parentId": "br-a2b", "timestamp": 1700000207000,
             "summary": "## Goal\n- compacted active branch", "tokensBefore": 42000,
             "firstKeptEntryId": "br-u2b"},
            {"type": "message", "id": "br-u3", "parentId": "br-cmp", "timestamp": 1700000208000,
             "message": {"role": "user", "content": [{"type": "text", "text": "After compaction question"}]}},
            {"type": "message", "id": "br-a3", "parentId": "br-u3", "timestamp": 1700000209000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Final active answer"}]}},
        ]
        cls.branch_path = write_session(cls.BRANCH_SID, cls.tmp, cls.branch_rows)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
        cls.live = {
            cls.LIVE_SID: {"pid": os.getpid(), "port": cls.bridge_port, "cwd": cls.tmp,
                           "updatedAt": stamp},
        }
        cls.patch = mock.patch.object(server, "live_bridges", lambda: cls.live)
        cls.patch.start()

    @classmethod
    def tearDownClass(cls):
        cls.patch.stop()
        cleanup_session(cls.live_path)
        cleanup_session(cls.branch_path)
        shutil.rmtree(cls.tmp, ignore_errors=True)
        cls.viewer.close()
        cls.bridge.shutdown()
        cls.bridge.server_close()

    def setUp(self):
        ApiBridge.seen = []
        ApiBridge.routes = {
            "/state": {
                "idle": False, "phase": "compacting", "compactError": "boom",
                "trusted": False,
                "resources": {"tools": 3, "toolsAvailable": 4, "commands": 6,
                              "skills": 1, "prompts": 2},
                "ask": [], "bg": [], "pending": False, "queued": 0,
                "model": "openai/gpt", "thinking": "medium",
                "context": {"tokens": 10, "window": 100, "percent": 10},
            },
            "/act/say": {"ok": True, "msg": "sent"},
            "/suggest": {"items": [
                {"text": "/compact", "desc": "compact", "current": False, "group": "builtin"},
                {"text": "/review", "desc": "review", "current": False, "group": "prompt"},
                {"text": "/model x", "desc": "model", "current": False, "group": "model"},
                {"text": "/legacy", "desc": "no group", "current": False},
            ]},
        }

    def snapshot(self, sid):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/snapshot" % sid, token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        return json.loads(data)

    def test_snapshot_exposes_live_phase_trust_and_resources(self):
        snap = self.snapshot(self.LIVE_SID)
        session = snap["session"]
        self.assertEqual(session["runPhase"], "compacting")
        self.assertIs(session["trusted"], False)
        self.assertEqual(session["resources"], {
            "tools": 3, "toolsAvailable": 4, "commands": 6, "skills": 1, "prompts": 2,
        })
        # old bridge without the new fields falls back to busy-derived phase
        original = ApiBridge.routes["/state"]
        ApiBridge.routes["/state"] = {
            "idle": False, "ask": [], "bg": [], "pending": False, "queued": 0,
            "model": "openai/gpt", "thinking": "medium",
            "context": {"tokens": 10, "window": 100, "percent": 10},
        }
        try:
            legacy = self.snapshot(self.LIVE_SID)["session"]
        finally:
            ApiBridge.routes["/state"] = original
        self.assertEqual(legacy["runPhase"], "running")
        self.assertIsNone(legacy["busySinceMs"])
        self.assertIsNone(legacy["trusted"])
        self.assertIsNone(legacy["resources"])

    def test_active_branch_filtering_and_summary_metadata(self):
        snap = self.snapshot(self.BRANCH_SID)
        session = snap["session"]
        self.assertEqual(session["branching"]["count"], 2)
        self.assertEqual(session["branching"]["points"], ["br-a1"])
        self.assertEqual(session["branching"]["summaries"], 1)
        ids = [m["id"] for m in snap["messages"]]
        self.assertEqual(ids, ["br-u1", "br-a1", "br-sum", "br-u2b", "br-a2b", "br-cmp", "br-u3", "br-a3"])
        self.assertNotIn("br-u2a", ids)
        self.assertNotIn("br-a2a", ids)
        by_id = {m["id"]: m for m in snap["messages"]}
        self.assertEqual(by_id["br-cmp"]["role"], "compaction")
        self.assertEqual(by_id["br-cmp"]["compaction"], {
            "kind": "compaction", "tokensBefore": 42000, "firstKeptEntryId": "br-u2b",
        })
        self.assertIn("compacted active branch", by_id["br-cmp"]["text"])
        self.assertEqual(by_id["br-sum"]["compaction"], {
            "kind": "branchSummary", "fromId": "br-a2a",
        })
        self.assertIn("explored the abandoned branch", by_id["br-sum"]["text"])
        # minimap inputs follow the active branch only
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/inputs" % self.BRANCH_SID, token=TOKEN)
        self.assertEqual(status, 200, data[:200])
        previews = [i["preview"] for i in json.loads(data)["inputs"]]
        self.assertIn("Active branch question", previews)
        self.assertIn("After compaction question", previews)
        self.assertIn("Branch root question", previews)
        self.assertNotIn("Abandoned branch question", previews)

    def test_linear_legacy_session_has_single_branch_and_no_compaction_meta(self):
        snap = self.snapshot(self.LIVE_SID)
        self.assertEqual(snap["session"]["branching"], {"count": 1, "points": [], "summaries": 0})
        self.assertEqual([m["id"] for m in snap["messages"]], ["m1"])
        self.assertNotIn("compaction", snap["messages"][0])

    def test_message_deliver_as_passthrough_and_validation(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.LIVE_SID,
            "POST", token=TOKEN, body={"text": "change direction", "deliverAs": "steer"})
        self.assertEqual(status, 200, data[:200])
        says = [r for r in ApiBridge.seen if r["path"] == "/act/say"]
        self.assertEqual(len(says), 1)
        form = urllib.parse.parse_qs(says[0]["body"])
        self.assertEqual(form.get("deliverAs"), ["steer"])
        self.assertEqual(form.get("text"), ["change direction"])
        # followUp alias is accepted and forwarded verbatim for the bridge
        ApiBridge.seen = []
        status, _d, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.LIVE_SID,
            "POST", token=TOKEN, body={"text": "later", "deliverAs": "followUp"})
        self.assertEqual(status, 200)
        form = urllib.parse.parse_qs(ApiBridge.seen[-1]["body"])
        self.assertEqual(form.get("deliverAs"), ["followup"])
        # invalid value is rejected before reaching the bridge
        ApiBridge.seen = []
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/messages" % self.LIVE_SID,
            "POST", token=TOKEN, body={"text": "x", "deliverAs": "teleport"})
        self.assertEqual(status, 400)
        self.assertFalse(json.loads(data)["ok"])
        self.assertEqual(ApiBridge.seen, [])

    def test_server_page_and_helpers_use_active_branch(self):
        # Shared canonical tree walk: server page / history recall / api all agree.
        active, meta = server.active_branch_rows(self.branch_rows)
        self.assertEqual(meta, {"count": 2, "points": ["br-a1"], "summaries": 1})
        active_ids = [row.get("id") for row in active]
        self.assertEqual(active_ids, [
            "br-u1", "br-a1", "br-sum", "br-u2b", "br-a2b", "br-cmp", "br-u3", "br-a3",
        ])
        self.assertNotIn("br-u2a", active_ids)
        # Linear rows without parentId (even with id-less trailing rows) stay linear.
        linear = [
            {"type": "session", "id": "x", "cwd": "/p"},
            {"type": "message", "id": "m1", "message": {"role": "user", "content": "hi"}},
            {"type": "custom", "customType": "rpiv-todo-state", "data": {}},
        ]
        rows, linear_meta = server.active_branch_rows(linear)
        self.assertIs(rows, linear)
        self.assertEqual(linear_meta, {"count": 1, "points": [], "summaries": 0})
        # Branch summary rows render as a divider instead of being dropped.
        row_res = server.build_row({"type": "branch_summary", "id": "br-sum",
                                    "parentId": "br-a1", "summary": "x"}, 0, False, False, lang="en")
        self.assertTrue(row_res)
        self.assertIn("branch summary", row_res[1])

    def test_suggest_passthrough_group(self):
        status, data, _h = api_request(
            self.viewer.port, "/api/v1/sessions/%s/suggest?q=/" % self.LIVE_SID, token=TOKEN)
        self.assertEqual(status, 200, data[:200])
        items = json.loads(data)["items"]
        groups = {item["text"]: item.get("group") for item in items}
        self.assertEqual(groups["/compact"], "builtin")
        self.assertEqual(groups["/review"], "prompt")
        self.assertEqual(groups["/model x"], "model")
        self.assertNotIn("group", items[3])


if __name__ == "__main__":
    unittest.main()


class WorkbenchApi(unittest.TestCase):
    """`GET /workbench` aggregation: attention priority, focus fallback, recent cap."""

    def test_workbench_orders_attention_focus_and_recent(self):
        rows = [
            {"id": "a-ui", "cwd": "/work/a", "project": "/work/a", "title": "ui",
             "live": True, "port": 1, "busy": False, "waiting": "ui",
             "updatedAt": "2026-12-27T10:00:00Z", "messageCount": 1},
            {"id": "b-approval", "cwd": "/work/b", "project": "/work/b", "title": "appr",
             "live": True, "port": 2, "busy": False, "waiting": "approval",
             "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 1},
            {"id": "c-ask", "cwd": "/work/c", "project": "/work/c", "title": "ask",
             "live": True, "port": 3, "busy": False, "waiting": "ask",
             "updatedAt": "2026-12-27T11:00:00Z", "messageCount": 1},
            {"id": "d-focus", "cwd": "/work/demo", "project": "/work/demo", "title": "focus",
             "live": True, "port": 4, "busy": True, "waiting": "",
             "updatedAt": "2026-12-27T12:00:00Z", "messageCount": 2},
            {"id": "e-recent", "cwd": "/work/e", "project": "/work/e", "title": "recent",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T08:00:00Z", "messageCount": 3},
            {"id": "f-recent2", "cwd": "/work/f", "project": "/work/f", "title": "recent2",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T07:00:00Z", "messageCount": 0},
        ]
        live = rows[:4]
        dead = rows[4:]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}) as sessions, \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead):
            out = server.api._workbench(server, "full")
        self.assertEqual(sessions.call_args.kwargs.get("include_dead"), False)
        self.assertEqual([s["id"] for s in out["attention"]],
                         ["b-approval", "c-ask", "a-ui"])
        self.assertEqual(out["focus"]["id"], "d-focus")
        self.assertEqual(out["focus"]["projectName"], "demo")
        self.assertEqual([s["id"] for s in out["recent"]], ["e-recent", "f-recent2"])
        self.assertEqual(out["recent"][0]["projectName"], "e")

    def test_workbench_attention_only_has_no_dead_focus(self):
        live = [
            {"id": "a", "cwd": "/work/a", "project": "/work/a", "title": "a",
             "live": True, "port": 1, "busy": False, "waiting": "ask",
             "updatedAt": "2026-12-27T10:00:00Z", "messageCount": 1},
        ]
        dead = [
            {"id": "b", "cwd": "/work/b", "project": "/work/b", "title": "b",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 0},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead):
            out = server.api._workbench(server, "full")
        self.assertEqual([s["id"] for s in out["attention"]], ["a"])
        self.assertIsNone(out["focus"])
        self.assertEqual([s["id"] for s in out["recent"]], ["b"])

    def test_workbench_no_live_session_falls_back_to_recent_focus(self):
        dead = [
            {"id": "a", "cwd": "/work/a", "project": "/work/a", "title": "a",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T10:00:00Z", "messageCount": 1},
            {"id": "b", "cwd": "/work/b", "project": "/work/b", "title": "b",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 0},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": []}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead):
            out = server.api._workbench(server, "full")
        self.assertEqual(out["attention"], [])
        self.assertEqual(out["focus"]["id"], "a")
        self.assertEqual([s["id"] for s in out["recent"]], ["b"])

    def test_workbench_pinned_focus_overrides_auto_and_falls_back(self):
        live = [
            {"id": "a", "cwd": "/work/a", "project": "/work/a", "title": "a",
             "live": True, "port": 1, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T10:00:00Z", "messageCount": 1},
            {"id": "b", "cwd": "/work/b", "project": "/work/b", "title": "b",
             "live": True, "port": 2, "busy": False, "waiting": "ask",
             "updatedAt": "2026-12-27T11:00:00Z", "messageCount": 1},
        ]
        dead = [
            {"id": "c", "cwd": "/work/c", "project": "/work/c", "title": "c",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 0},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead):
            pinned_dead = server.api._workbench(server, "full", "c")
            pinned_attention = server.api._workbench(server, "full", "b")
            stale = server.api._workbench(server, "full", "missing-sid")
            auto = server.api._workbench(server, "full")
        self.assertEqual(pinned_dead["focus"]["id"], "c")
        self.assertNotIn("c", [s["id"] for s in pinned_dead["recent"]])
        # An explicit pin wins even when the session is waiting; attention stays
        # complete (the client de-duplicates the focus card from the attention list).
        self.assertEqual(pinned_attention["focus"]["id"], "b")
        self.assertEqual([s["id"] for s in pinned_attention["attention"]], ["b"])
        self.assertEqual(stale["focus"]["id"], "a")
        self.assertEqual(auto["focus"]["id"], "a")

    def test_workbench_auto_focus_prefers_busy_then_activity(self):
        live = [
            {"id": "idle-newer", "cwd": "/work/a", "project": "/work/a", "title": "idle",
             "live": True, "port": 1, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T12:00:00Z", "messageCount": 1},
            {"id": "busy-older", "cwd": "/work/b", "project": "/work/b", "title": "busy",
             "live": True, "port": 2, "busy": True, "waiting": "",
             "updatedAt": "2026-12-27T11:00:00Z", "messageCount": 1},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=[]):
            out = server.api._workbench(server, "full")
        self.assertEqual(out["focus"]["id"], "busy-older")
        self.assertEqual([s["id"] for s in out["recent"]], ["idle-newer"])

    def test_workbench_auto_focus_prefers_running_background_tasks(self):
        live = [
            {"id": "idle-newer", "cwd": "/work/a", "project": "/work/a", "title": "idle",
             "live": True, "port": 1, "busy": False, "waiting": "", "bgRunning": 0,
             "updatedAt": "2026-12-27T12:00:00Z", "messageCount": 1},
            {"id": "bg-older", "cwd": "/work/b", "project": "/work/b", "title": "bg",
             "live": True, "port": 2, "busy": False, "waiting": "", "bgRunning": 1,
             "updatedAt": "2026-12-27T11:00:00Z", "messageCount": 1},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=[]):
            out = server.api._workbench(server, "full")
        self.assertEqual(out["focus"]["id"], "bg-older")
        self.assertEqual([s["id"] for s in out["recent"]], ["idle-newer"])

    def test_workbench_auto_focus_skips_degraded_live_rows(self):
        live = [
            {"id": "unreachable", "cwd": "/work/a", "project": "/work/a", "title": "dead-bridge",
             "live": True, "port": 1, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T12:00:00Z", "messageCount": 1, "_stateOk": False},
            {"id": "reachable", "cwd": "/work/b", "project": "/work/b", "title": "ok",
             "live": True, "port": 2, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T11:00:00Z", "messageCount": 1, "_stateOk": True},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": live}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=[]):
            out = server.api._workbench(server, "full")
        self.assertEqual(out["focus"]["id"], "reachable")
        self.assertNotIn("_stateOk", out["focus"])
        self.assertNotIn("_stateOk", out["recent"][0])
        self.assertEqual([s["id"] for s in out["recent"]], ["unreachable"])

    def test_workbench_live_updated_at_prefers_last_completed_turn(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            path = root / "s-done.jsonl"
            path.write_text("{}\n", encoding="utf-8")
            os.utime(path, (1700000000, 1700000000))
            done_ms = 1700000100000
            later_tool_ms = done_ms + 5000
            rows = [
                {"type": "message", "timestamp": done_ms,
                 "message": {"role": "assistant", "stopReason": "stop", "content": []}},
                {"type": "message", "timestamp": later_tool_ms,
                 "message": {"role": "assistant", "stopReason": "toolUse", "content": []}},
            ]
            expected = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(done_ms / 1000.0))
            srv = mock.Mock()
            srv.SESSIONS = root / "sessions"
            srv.live_bridges.return_value = {
                "s-done": {"port": 0, "cwd": str(root), "sessionFile": str(path),
                           "updatedAt": "2099-01-01T00:00:00.000Z"},
            }
            srv.project_roots.return_value = [str(root)]
            srv.pending_approval.return_value = None
            srv.live_bridge_is_main.return_value = True
            srv.session_meta.return_value = {"id": "s-done", "cwd": str(root)}
            srv.session_is_main.return_value = True
            srv.is_main_workdir.return_value = True
            srv.is_temp_dir.return_value = False
            srv.is_worktree_dir.return_value = False
            srv.as_text.side_effect = lambda v: "" if v is None else str(v)
            srv.load_rows.return_value = (rows, {})
            with mock.patch.object(server.api, "_session_summary", return_value=("done", 1)):
                out = server.api._sessions(srv, "", "full", include_dead=False)
            self.assertEqual(out["sessions"][0]["updatedAt"], expected)

    def test_api_todo_tasks_only_current_active_batch(self):
        rows = [
            {"type": "message", "id": "u1", "timestamp": "t1",
             "message": {"role": "user", "content": [{"type": "text", "text": "old"}]}},
            {"type": "custom", "customType": "rpiv-todo-state", "timestamp": "t2",
             "data": {"nextId": 3, "tasks": [
                 {"id": 1, "subject": "old done", "status": "completed"},
             ]}},
            {"type": "message", "id": "u2", "timestamp": "t3",
             "message": {"role": "user", "content": [{"type": "text", "text": "new"}]}},
            {"type": "custom", "customType": "rpiv-todo-state", "timestamp": "t4",
             "data": {"nextId": 4, "tasks": [
                 {"id": 1, "subject": "old done", "status": "completed"},
                 {"id": 2, "subject": "now done", "status": "completed"},
                 {"id": 3, "subject": "now pending", "status": "pending"},
             ]}},
        ]
        out = server.api._todo_tasks(server, rows)
        self.assertEqual([t["id"] for t in out], [2, 3])

    def test_workbench_live_updated_at_is_session_mtime_not_bridge_heartbeat(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            path = root / "s-live.jsonl"
            path.write_text("{}\n", encoding="utf-8")
            os.utime(path, (1700000000, 1700000000))
            expected = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(1700000000))
            srv = mock.Mock()
            srv.SESSIONS = root / "sessions"
            srv.live_bridges.return_value = {
                "s-live": {"port": 0, "cwd": str(root), "sessionFile": str(path),
                           "updatedAt": "2099-01-01T00:00:00.000Z"},
            }
            srv.project_roots.return_value = [str(root)]
            srv.pending_approval.return_value = None
            srv.live_bridge_is_main.return_value = True
            srv.session_meta.return_value = {"id": "s-live", "cwd": str(root)}
            srv.session_is_main.return_value = True
            srv.is_main_workdir.return_value = True
            srv.is_temp_dir.return_value = False
            srv.is_worktree_dir.return_value = False
            srv.as_text.side_effect = lambda v: "" if v is None else str(v)
            with mock.patch.object(server.api, "_session_summary", return_value=("live", 1)):
                out = server.api._sessions(srv, "", "full", include_dead=False)
            self.assertEqual(out["sessions"][0]["updatedAt"], expected)
            self.assertNotEqual(out["sessions"][0]["updatedAt"], "2099-01-01T00:00:00.000Z")

    def test_project_roots_post_clears_workbench_cache(self):
        with server.api._WORKBENCH_RECENT_LOCK:
            server.api._WORKBENCH_RECENT_CACHE.update(
                key=("stale",), at=time.monotonic(), rows=[{"id": "stale"}])
        payload = json.dumps({"roots": ["/tmp"]}).encode()
        handler = mock.Mock()
        handler.headers = {"Content-Length": str(len(payload))}
        handler.rfile = io.BytesIO(payload)
        with mock.patch.object(server, "set_project_roots", return_value=(["/tmp"], None)), \
             mock.patch.object(server.api, "_send_json"):
            server.api._post_project_roots(handler, server, {"caps": "full"})
        self.assertIsNone(server.api._WORKBENCH_RECENT_CACHE["key"])
        self.assertEqual(server.api._WORKBENCH_RECENT_CACHE["rows"], [])

    def test_workbench_empty_sessions(self):
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": []}), \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=[]):
            out = server.api._workbench(server, "readonly")
        self.assertEqual(out, {"attention": [], "focus": None, "recent": []})

    def test_workbench_pinned_focus_resolves_beyond_recent_limit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            path = root / "s13.jsonl"
            path.write_text("{}\n", encoding="utf-8")
            srv = mock.Mock()
            srv.SESSIONS = root / "sessions"
            srv.project_roots.return_value = [str(root)]
            srv.as_text.side_effect = lambda v: "" if v is None else str(v)
            srv.live_bridges.return_value = {}
            srv.session_is_main.return_value = True
            srv.session_meta.return_value = {"id": "s13", "cwd": str(root)}
            srv.is_main_workdir.return_value = True
            dead = [{"id": "recent-1", "cwd": str(root), "project": str(root),
                     "title": "recent", "live": False, "port": None, "busy": False,
                     "waiting": "", "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 0}]
            with mock.patch.object(server.api, "_sessions", return_value={"sessions": []}), \
                 mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead), \
                 mock.patch.object(server.api, "_resolve_path", return_value=path), \
                 mock.patch.object(server.api, "_session_summary", return_value=("pinned", 2)):
                out = server.api._workbench(srv, "full", "s13")
            self.assertEqual(out["focus"]["id"], "s13")
            self.assertEqual(out["focus"]["title"], "pinned")
            self.assertFalse(out["focus"]["live"])
            self.assertEqual([s["id"] for s in out["recent"]], ["recent-1"])

    def test_workbench_recent_cache_serves_stale_and_refreshes_async(self):
        server.api.clear_api_caches()
        srv = mock.Mock()
        srv.SESSIONS = "/tmp/sessions"
        srv.project_roots.return_value = ["/work"]
        old_rows = [{"id": "old", "cwd": "/work/a", "project": "/work/a", "title": "old",
                     "live": False, "port": None, "busy": False, "waiting": "",
                     "bgRunning": 0, "updatedAt": "", "messageCount": 0,
                     "projectName": "a"}]
        key = ("/tmp/sessions", ("/work",))
        with server.api._WORKBENCH_RECENT_LOCK:
            server.api._WORKBENCH_RECENT_CACHE.update(
                key=key, at=0.0, rows=old_rows, refreshing=False)
        fresh_rows = [{"id": "fresh", "cwd": "/work/b", "project": "/work/b", "title": "fresh",
                       "live": False, "port": None, "busy": False, "waiting": "",
                       "bgRunning": 0, "updatedAt": "", "messageCount": 0,
                       "projectName": "b"}]
        started = threading.Event()
        release = threading.Event()
        def build(_srv, _roots):
            started.set()
            release.wait(timeout=2)
            return fresh_rows
        with mock.patch.object(server.api, "_build_workbench_recent_rows", side_effect=build):
            rows = server.api._workbench_recent_rows(srv)
            self.assertEqual([r["id"] for r in rows], ["old"],
                             "stale rows must be served without blocking")
            self.assertTrue(started.wait(timeout=2), "background refresh did not start")
            release.set()
            deadline = time.monotonic() + 2.0
            refreshed = []
            while time.monotonic() < deadline:
                refreshed = server.api._workbench_recent_rows(srv)
                if refreshed and refreshed[0]["id"] == "fresh":
                    break
                time.sleep(0.02)
            self.assertEqual([r["id"] for r in refreshed], ["fresh"])
        server.api.clear_api_caches()

    def test_load_rows_incremental_append_uses_cached_prefix(self):
        server.clear_rows_cache()
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "s.jsonl"
            path.write_text('{"type":"session","id":"s1"}\n'
                            '{"type":"message","id":"m1","message":{"role":"user","content":"hi"}}\n',
                            encoding="utf-8")
            rows1, totals1 = server.load_rows(path)
            self.assertEqual(len(rows1), 2)
            with path.open("a", encoding="utf-8") as fh:
                fh.write('{"type":"message","id":"m2","message":{"role":"assistant",'
                         '"content":"ok","usage":{"input":3,"output":4,"cost":0.5}}}\n')
            rows2, totals2 = server.load_rows(path)
            self.assertEqual([r.get("id") for r in rows2], ["s1", "m1", "m2"])
            self.assertEqual(len(rows1), 2, "old cached rows must not be mutated in place")
            self.assertEqual(totals1["input"], 0)
            self.assertEqual(totals2["input"], 3)
            self.assertEqual(totals2["output"], 4)
            self.assertNotIn("usage", rows2[1].get("message", {}))
        server.clear_rows_cache()

    def test_workbench_recent_cache_isolated_by_roots_and_clearable(self):
        server.api.clear_api_caches()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            path = root / "s1.jsonl"
            path.write_text("{}\n", encoding="utf-8")
            srv = mock.Mock()
            srv.SESSIONS = root / "sessions"
            srv.project_roots.return_value = [str(root)]
            srv.as_text.side_effect = lambda v: "" if v is None else str(v)
            srv.session_index.return_value = {"s1": path}
            srv.session_is_main.return_value = True
            srv.session_meta.return_value = {"id": "s1", "cwd": str(root)}
            srv.is_main_workdir.side_effect = lambda cwd, roots: cwd in roots
            with mock.patch.object(server.api, "_session_summary", return_value=("t", 1)):
                first = server.api._workbench_recent_rows(srv)
                self.assertEqual([r["id"] for r in first], ["s1"])
                # A root change misses the cache key and re-filters candidates.
                srv.project_roots.return_value = [str(root / "other")]
                second = server.api._workbench_recent_rows(srv)
                self.assertEqual(second, [])
                self.assertIsNotNone(server.api._WORKBENCH_RECENT_CACHE["key"])
            server.api.clear_api_caches()
            self.assertIsNone(server.api._WORKBENCH_RECENT_CACHE["key"])
            self.assertEqual(server.api._WORKBENCH_RECENT_CACHE["rows"], [])

    def test_workbench_recent_rows_cache_and_live_overlay(self):
        server.api.clear_api_caches()
        rows = [
            {"id": "live", "cwd": "/work/live", "project": "/work/live", "title": "live",
             "live": True, "port": 1, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T10:00:00Z", "messageCount": 1},
        ]
        dead = [
            {"id": "dead", "cwd": "/work/dead", "project": "/work/dead", "title": "dead",
             "live": False, "port": None, "busy": False, "waiting": "",
             "updatedAt": "2026-12-27T09:00:00Z", "messageCount": 0},
        ]
        with mock.patch.object(server.api, "_sessions", return_value={"sessions": rows}) as sessions, \
             mock.patch.object(server.api, "_workbench_recent_rows", return_value=dead):
            out = server.api._workbench(server, "full")
        self.assertTrue(sessions.called)
        self.assertEqual(out["focus"]["id"], "live")
        self.assertEqual([s["id"] for s in out["recent"]], ["dead"])
        self.assertEqual(out["recent"][0]["projectName"], "dead")


class ProjectRunningApi(unittest.TestCase):
    def test_project_running_tracks_busy_bg_and_waiting(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            proj = root / "projects" / "demo"
            proj.mkdir(parents=True)
            srv = mock.Mock()
            srv.project_roots.return_value = [str(root / "projects")]
            srv.live_bridges.return_value = {}
            srv.live_bridge_is_main.return_value = True
            srv.live_session_in.return_value = ""
            srv.project_entries.return_value = [(str(proj), False)]
            srv.is_main_workdir.return_value = True
            srv.short_path.return_value = "demo"
            srv.as_text.side_effect = lambda value: "" if value is None else str(value)
            def rows(live_rows):
                out, _roots = server.api._project_rows(srv, live_rows=live_rows)
                return out[0]
            busy = rows([{"cwd": str(proj), "live": True, "busy": True,
                          "waiting": "", "bgRunning": 0}])
            self.assertTrue(busy["running"])
            self.assertTrue(busy["live"])
            waiting = rows([{"cwd": str(proj), "live": True, "busy": True,
                             "waiting": "approval", "bgRunning": 0}])
            self.assertFalse(waiting["running"])
            bg = rows([{"cwd": str(proj), "live": True, "busy": False,
                        "waiting": "", "bgRunning": 2}])
            self.assertTrue(bg["running"])
            idle = rows([{"cwd": str(proj), "live": True, "busy": False,
                          "waiting": "", "bgRunning": 0}])
            self.assertFalse(idle["running"])


class PortfolioApi(unittest.TestCase):
    """`GET /portfolio`: declared business lines enriched with their project rows."""

    @staticmethod
    def make_srv(root, portfolio, dirs=("demo", "alpha", "beta")):
        srv = mock.Mock()
        srv.PORTFOLIO_FILE = root / "portfolio.json"
        srv.as_text.side_effect = lambda value: "" if value is None else str(value)
        srv.project_roots.return_value = [str(root / "projects")]
        srv.is_main_workdir.return_value = True
        srv.live_bridges.return_value = {}
        srv.live_bridge_is_main.return_value = True
        srv.live_session_in.return_value = ""
        srv.short_path.side_effect = lambda path: path
        srv.project_entries.return_value = [
            (str(root / "projects" / name), False) for name in dirs
        ]
        if portfolio is not None:
            srv.PORTFOLIO_FILE.write_text(json.dumps(portfolio), encoding="utf-8")
        return srv

    def test_portfolio_attaches_declared_main_projects_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            for name in ("demo", "alpha", "beta"):
                (root / "projects" / name).mkdir(parents=True)
            portfolio = {"lines": [
                {"id": "core", "name": "核心业务", "summary": "一句话", "stage": "上线中",
                 "next": "完成上线", "blocker": "", "dirs": ["demo", "missing"],
                 "metrics": [{"label": "租户", "value": "2"}, "junk", {"label": ""}],
                 "notes": "ignored"},
                {"name": "第二阶段", "dirs": ["alpha", "demo"]},
                {"name": "", "dirs": ["beta"]},
                {"id": "core", "name": "重复 id", "dirs": ["beta"]},
            ]}
            srv = self.make_srv(root, portfolio)
            out = server.api._portfolio(srv)
        self.assertEqual([line["id"] for line in out["lines"]], ["core", "第二阶段"])
        first = out["lines"][0]
        self.assertEqual([p["name"] for p in first["projects"]], ["demo"])
        self.assertEqual(first["metrics"], [{"label": "租户", "value": "2"}])
        self.assertEqual(first["stage"], "上线中")
        self.assertEqual(first["next"], "完成上线")
        second = out["lines"][1]
        self.assertEqual(second["id"], "第二阶段")
        self.assertEqual([p["name"] for p in second["projects"]], ["alpha"])

    def test_portfolio_missing_and_malformed_file_yield_empty_lines(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            srv = self.make_srv(root, None)
            for payload in (None, "{not json", json.dumps({"lines": "bad"})):
                if payload is not None:
                    srv.PORTFOLIO_FILE.write_text(payload, encoding="utf-8")
                out = server.api._portfolio(srv)
                self.assertEqual(out["lines"], [])
                self.assertEqual(out["meta"]["counts"],
                                 {"total": 0, "attention": 0, "unreadBrief": False})
                self.assertEqual(out["meta"]["staleAfterDays"], 7)

    def test_portfolio_resolves_absolute_and_secondary_root_dirs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "projects").mkdir()
            (root / "extra" / "gamma").mkdir(parents=True)
            absolute = root / "projects" / "abs"
            absolute.mkdir()
            srv = self.make_srv(root, {"lines": [
                {"id": "abs", "name": "Absolute", "dirs": [str(absolute)]},
                {"id": "gamma", "name": "Gamma", "dirs": ["gamma"]},
            ]}, dirs=("abs",))
            srv.project_roots.return_value = [str(root / "projects"), str(root / "extra")]
            srv.project_entries.return_value = [
                (str(absolute), False), (str(root / "extra" / "gamma"), False),
            ]
            out = server.api._portfolio(srv)
        self.assertEqual([p["name"] for p in out["lines"][0]["projects"]], ["abs"])
        self.assertEqual([p["name"] for p in out["lines"][1]["projects"]], ["gamma"])

    def test_ui_dialog_counts_as_waiting_ui(self):
        self.assertEqual(
            server.api._waiting_kind(server, 1, {"uiDialog": {"id": "uid-1"}}, "full", None),
            "ui")
        self.assertEqual(
            server.api._waiting_kind(server, 1, {"uiDialog": {"id": "uid-1"}}, "readonly", None),
            "ui")
        self.assertEqual(
            server.api._waiting_kind(server, 1, {"uiDialog": None, "uiPrompt": None},
                                     "full", None),
            "")

    def test_portfolio_endpoint_requires_auth_and_returns_lines(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "portfolio.json"
            path.write_text(json.dumps({"lines": [
                {"id": "core", "name": "核心", "dirs": []},
            ]}), encoding="utf-8")
            viewer = Viewer()
            try:
                with mock.patch.object(server, "PORTFOLIO_FILE", path):
                    status, _data, _h = api_request(viewer.port, "/api/v1/portfolio")
                    self.assertEqual(status, 401)
                    status, data, _h = api_request(viewer.port, "/api/v1/portfolio", token=TOKEN)
            finally:
                viewer.close()
        self.assertEqual(status, 200, data[:200])
        payload = json.loads(data)
        self.assertEqual(payload["lines"][0]["id"], "core")
        self.assertEqual(payload["lines"][0]["projects"], [])


class WorkLedgerAndSupervisorApi(unittest.TestCase):
    """HTTP routes for the editable ledger + read-only supervisor handshake."""

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="pi-ledger-api-")
        self.root = pathlib.Path(self.tmp.name)
        self.portfolio = self.root / "portfolio.json"
        self.sup_dir = self.root / "supervisor"
        self.sup_cfg = self.root / "supervisor.json"
        self.sup_dir.mkdir()
        self.portfolio.write_text(json.dumps({"lines": [{
            "id": "a", "name": "Alpha", "next": "old", "blocker": "",
            "dirs": [], "metrics": [], "extra": "keep",
        }]}), encoding="utf-8")
        self.sup_cfg.write_text(json.dumps({"enabled": False}), encoding="utf-8")
        now = int(time.time() * 1000)
        (self.sup_dir / "brief.json").write_text(json.dumps({
            "schemaVersion": 1,
            "generatedAt": now - 3600000,
            "summary": "s",
            "projects": [{
                "lineId": "a", "name": "Alpha", "status": "live", "progress": "",
                "changes": [], "risks": [], "suggestions": [{
                    "id": "s1", "title": "t", "rationale": "r", "nextAction": "n",
                    "evidence": [{"kind": "ledger", "ref": "a", "quote": "q"}],
                }],
            }],
        }), encoding="utf-8")
        (self.sup_dir / "state.json").write_text("{}", encoding="utf-8")
        self.patches = [
            mock.patch.object(server, "PORTFOLIO_FILE", self.portfolio),
            mock.patch.object(server, "SUPERVISOR_DIR", self.sup_dir),
            mock.patch.object(server, "SUPERVISOR_CONFIG", self.sup_cfg),
        ]
        for item in self.patches:
            item.start()
        server.api.clear_api_caches()

    def tearDown(self):
        for item in reversed(self.patches):
            item.stop()
        server.api.clear_api_caches()
        self.tmp.cleanup()

    def request(self, path, method="GET", body=None):
        status, raw, _h = api_request(self.viewer.port, path, method, token=TOKEN, body=body)
        return status, json.loads(raw or b"{}")

    def test_portfolio_get_and_edit_response_matches_enriched_line(self):
        status, payload = self.request("/api/v1/portfolio")
        self.assertEqual(status, 200, payload)
        line = payload["lines"][0]
        self.assertEqual(line["derived"]["status"], "no_sessions")
        self.assertEqual(line["derived"]["attentionReasons"], ["stale_review"])
        self.assertEqual(payload["meta"]["counts"]["attention"], 1)
        for body in ({}, {"next": "x"}, {"next": 1, "blocker": ""},
                     {"next": "x" * 201, "blocker": ""}):
            status, payload = self.request("/api/v1/portfolio/lines/a", "POST", body)
            self.assertEqual(status, 400, (body, payload))
            self.assertEqual(payload["error"], "invalid_line")
        status, payload = self.request("/api/v1/portfolio/lines/a", "POST",
                                       {"next": "new", "blocker": "blocked"})
        self.assertEqual(status, 200, payload)
        line = payload["line"]
        self.assertEqual(line["next"], "new")
        self.assertEqual(line["blocker"], "blocked")
        self.assertGreater(line["reviewedAt"], 0)
        self.assertIn("derived", line)
        self.assertEqual(line["projects"], [])
        self.assertNotIn("extra", line)
        saved = json.loads(self.portfolio.read_text())
        self.assertEqual(saved["lines"][0]["extra"], "keep")
        status, payload = self.request("/api/v1/portfolio/lines/missing", "POST",
                                       {"next": "x", "blocker": ""})
        self.assertEqual((status, payload["error"]), (404, "line_not_found"))

    def test_supervisor_disabled_brief_state(self):
        (self.sup_dir / "brief.json").unlink()
        self.sup_cfg.write_text(json.dumps({"enabled": False}), encoding="utf-8")
        status, payload = self.request("/api/v1/supervisor/brief")
        self.assertEqual((status, payload["state"]), (200, "disabled"))
        self.sup_cfg.write_text(json.dumps({
            "enabled": True, "sessionId": "sup-1", "projectCwd": str(self.root),
        }), encoding="utf-8")
        status, payload = self.request("/api/v1/supervisor/brief")
        self.assertEqual((status, payload["state"]), (200, "never"))

    def test_supervisor_brief_read_and_run_routes(self):
        status, payload = self.request("/api/v1/supervisor/brief")
        self.assertEqual(status, 200)
        self.assertEqual((payload["state"], payload["read"]), ("ready", False))
        self.assertEqual(self.request("/api/v1/portfolio")[1]["meta"]["counts"]["unreadBrief"], True)
        status, payload = self.request("/api/v1/supervisor/read", "POST", {})
        self.assertEqual((status, payload["ok"]), (200, True))
        self.assertEqual(self.request("/api/v1/supervisor/brief")[1]["read"], True)
        self.assertEqual(self.request("/api/v1/portfolio")[1]["meta"]["counts"]["unreadBrief"], False)
        status, payload = self.request("/api/v1/supervisor/run", "POST", {})
        self.assertEqual((status, payload["error"]), (409, "supervisor_disabled"))
        with mock.patch.object(server.supervisor, "request_manual_run",
                               return_value={"accepted": True}):
            status, payload = self.request("/api/v1/supervisor/run", "POST", {})
            self.assertEqual((status, payload), (202, {"ok": True, "accepted": True}))
        with mock.patch.object(server.supervisor, "request_manual_run",
                               return_value={"accepted": False, "reason": "busy"}):
            status, payload = self.request("/api/v1/supervisor/run", "POST", {})
            self.assertEqual((status, payload["error"]), (409, "supervisor_busy"))
        with mock.patch.object(server.supervisor, "request_manual_run",
                               return_value={"accepted": False, "reason": "offline"}):
            status, payload = self.request("/api/v1/supervisor/run", "POST", {})
            self.assertEqual((status, payload["error"]), (503, "supervisor_unavailable"))

    def test_supervisor_enabled_run_is_202_async_and_single_flight(self):
        self.sup_cfg.write_text(json.dumps({
            "enabled": True, "sessionId": "sup-1", "intervalSeconds": 86400,
            "projectCwd": str(self.root),
        }), encoding="utf-8")
        snap = {"generatedAt": int(time.time() * 1000), "windowStart": 0,
                "watchlist": [], "projects": []}
        with mock.patch.object(server, "live_bridges",
                               return_value={"sup-1": {"port": 8001, "cwd": str(self.root)}}), \
             mock.patch.object(server, "live_bridge_is_main", lambda info: True), \
             mock.patch.object(server, "agent_state",
                               lambda port, timeout=1.0: {"idle": True}), \
             mock.patch.object(server.supervisor, "collect_snapshot", return_value=snap), \
             mock.patch.object(server.supervisor, "_default_send",
                               return_value={"ok": True}):
            started = time.monotonic()
            status, payload = self.request("/api/v1/supervisor/run", "POST", {})
            elapsed = time.monotonic() - started
            self.assertEqual((status, payload), (202, {"ok": True, "accepted": True}))
            self.assertLess(elapsed, 1.0, "manual run must not block on snapshot/send")
            deadline = time.time() + 3
            while time.time() < deadline:
                if server.supervisor._load_state(server).get("lastPromptId"):
                    break
                time.sleep(0.02)
            state = server.supervisor._load_state(server)
            self.assertTrue(state.get("lastPromptId"), state)
            self.assertNotIn("manualQueuedAt", state)
            status, payload = self.request("/api/v1/supervisor/run", "POST", {})
            self.assertEqual((status, payload.get("error")), (409, "supervisor_busy"))

    def test_portfolio_live_cache_is_short_lived_and_caps_scoped(self):
        srv = PortfolioApi.make_srv(self.root, {"lines": [{"id": "a", "name": "A"}]})
        srv.SESSIONS = self.root / "sessions"
        with mock.patch.object(server.api, "_sessions",
                               return_value={"sessions": []}) as sessions:
            server.api._portfolio(srv, "full")
            server.api._portfolio(srv, "full")
            self.assertEqual(sessions.call_count, 1)
            self.assertEqual(sessions.call_args[0][2], "full")
            server.api._portfolio(srv, "readonly")
            self.assertEqual(sessions.call_count, 2)
            self.assertEqual(sessions.call_args[0][2], "readonly")
            server.api.clear_api_caches()
            server.api._portfolio(srv, "full")
            self.assertEqual(sessions.call_count, 3)


class SubagentDetailApi(unittest.TestCase):
    """GET /api/v1/sessions/{sid}/subagents/{runId}: live child transcript."""

    @classmethod
    def setUpClass(cls):
        cls.viewer = Viewer()
        cls.sid = "01a90000-0000-7000-8000-000000000001"
        cls.other_sid = "01a90000-0000-7000-8000-000000000002"
        cls.parent = write_session(cls.sid, "/tmp/subagent-parent", [
            {"type": "session", "id": cls.sid, "cwd": "/tmp/subagent-parent"},
            {"type": "message", "id": "p-u1", "timestamp": 1700000000000,
             "message": {"role": "user", "content": [{"type": "text", "text": "parent"}]}},
        ])
        cls.other = write_session(cls.other_sid, "/tmp/subagent-other", [
            {"type": "session", "id": cls.other_sid, "cwd": "/tmp/subagent-other"},
        ])
        cls.root = pathlib.Path(tempfile.mkdtemp(prefix="pi-subagent-detail-"))
        cls.now_ms = int(time.time() * 1000)
        cls.child_dirs = []

    @classmethod
    def tearDownClass(cls):
        for child_dir in cls.child_dirs:
            shutil.rmtree(child_dir, ignore_errors=True)
        cleanup_session(cls.parent)
        cleanup_session(cls.other)
        shutil.rmtree(cls.root, ignore_errors=True)
        cls.viewer.close()

    def setUp(self):
        self.old_cache = dict(server._SUBAGENT_DIRS_CACHE)
        server._SUBAGENT_DIRS_CACHE.update({"at": 0.0, "key": None, "dirs": []})

    def tearDown(self):
        server._SUBAGENT_DIRS_CACHE.clear()
        server._SUBAGENT_DIRS_CACHE.update(self.old_cache)

    def write_run(self, rid, payload, child_rows=None):
        runs = self.root / "async-subagent-runs" / rid
        runs.mkdir(parents=True, exist_ok=True)
        if child_rows is not None:
            child_dir = self.parent.parent / rid
            self.child_dirs.append(child_dir)
            child = child_dir / "run-0" / "session.jsonl"
            child.parent.mkdir(parents=True, exist_ok=True)
            child.write_text("\n".join(json.dumps(r) for r in child_rows) + "\n")
            payload["steps"][0]["sessionFile"] = str(child)
        (runs / "status.json").write_text(json.dumps(payload))
        return runs

    def status_payload(self, rid, **overrides):
        data = {
            "runId": rid, "sessionId": os.path.realpath(str(self.parent)),
            "state": "running", "mode": "single",
            "startedAt": self.now_ms - 12000, "lastUpdate": self.now_ms - 500,
            "currentStep": 0, "chainStepCount": 1,
            "steps": [{"agent": "worker", "label": "实现子任务",
                       "sessionName": "worker: 实现子任务",
                       "recentTools": [{"tool": "bash", "args": "pytest -q"}]}],
            "totalTokens": {"total": 1200}, "totalCost": {"costUsd": 0.01},
            "turnCount": 3, "toolCount": 5,
        }
        data.update(overrides)
        return data

    def test_detail_returns_live_transcript_with_thinking_tools_and_results(self):
        rid = "run-detail"
        rows = [
            {"type": "session", "id": "child-sid", "cwd": "/tmp"},
            {"type": "message", "id": "c-u1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "do the task"}]}},
            {"type": "message", "id": "c-a1", "timestamp": 1700000002000,
             "message": {"role": "assistant", "content": [
                 {"type": "thinking", "thinking": "plan step"},
                 {"type": "text", "text": "running tests"},
                 {"type": "toolCall", "name": "bash", "arguments": {"command": "pytest -q"}},
             ]}},
            {"type": "message", "id": "c-t1", "timestamp": 1700000003000,
             "message": {"role": "toolResult", "toolName": "bash", "isError": False,
                         "content": [{"type": "text", "text": "1 passed"}]}},
        ]
        self.write_run(rid, self.status_payload(rid), rows)
        with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(self.root)}):
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/%s" % (self.sid, rid),
                token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        payload = json.loads(data)
        self.assertEqual(payload["run"]["id"], rid)
        self.assertTrue(payload["run"]["active"])
        self.assertEqual(payload["run"]["state"], "running")
        self.assertTrue(payload["hasTranscript"])
        self.assertEqual(payload["totalMessages"], 3)
        self.assertFalse(payload["truncated"])
        roles = [m["role"] for m in payload["messages"]]
        self.assertEqual(roles, ["user", "assistant", "tool"])
        assistant = payload["messages"][1]
        kinds = [b["type"] for b in assistant["blocks"]]
        self.assertEqual(kinds, ["thinking", "text", "tool_call"])
        tool_call = assistant["blocks"][2]
        self.assertEqual(tool_call["name"], "bash")
        self.assertIn("pytest -q", tool_call["arguments"])
        tool = payload["messages"][2]
        self.assertEqual(tool["name"], "bash")
        self.assertEqual(tool["blocks"][0]["text"], "1 passed")

    def test_detail_never_returns_parent_session_as_child_transcript(self):
        rid = "run-parent-file"
        payload = self.status_payload(rid)
        # Simulate a status.json whose step has no child file and whose top-level
        # sessionFile points at the parent/main transcript.
        payload["sessionFile"] = os.path.realpath(str(self.parent))
        self.write_run(rid, payload)
        with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(self.root)}):
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/%s" % (self.sid, rid),
                token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        body = json.loads(data)
        self.assertFalse(body["hasTranscript"])
        self.assertEqual(body["messages"], [])
        self.assertEqual(body["totalMessages"], 0)

    def test_detail_clips_long_blocks_and_windows_old_messages(self):
        rid = "run-long"
        rows = [{"type": "session", "id": "child-long", "cwd": "/tmp"}]
        for i in range(8):
            rows.append({
                "type": "message", "id": "c-long-%d" % i, "timestamp": 1700000000000 + i,
                "message": {"role": "assistant", "content": [
                    {"type": "text", "text": "x" * 5000 if i == 7 else "message %d" % i},
                ]},
            })
        self.write_run(rid, self.status_payload(rid), rows)
        with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(self.root)}):
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/%s?limit=3" % (self.sid, rid),
                token=TOKEN)
        self.assertEqual(status, 200, data[:300])
        payload = json.loads(data)
        self.assertTrue(payload["truncated"])
        self.assertEqual(payload["totalMessages"], 8)
        self.assertEqual(len(payload["messages"]), 3)
        last_text = payload["messages"][-1]["blocks"][0]["text"]
        self.assertEqual(len(last_text), 4001, "block clipped to 4000 chars + ellipsis")
        self.assertTrue(last_text.endswith("…"))

    def test_detail_rejects_foreign_missing_and_unsafe_paths(self):
        rid = "run-only-parent"
        bad = self.status_payload(rid)
        bad["steps"][0]["sessionFile"] = "/etc/passwd"
        self.write_run(rid, bad)
        with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(self.root)}):
            # run belongs to another parent session
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/%s" % (self.other_sid, rid), token=TOKEN)
            self.assertEqual(status, 404)
            self.assertEqual(json.loads(data).get("error"), "subagent_not_found")
            # unknown run id
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/nope" % self.sid, token=TOKEN)
            self.assertEqual(status, 404)
            self.assertEqual(json.loads(data).get("error"), "subagent_not_found")
            # child file outside sessions root is not read
            status, data, _h = api_request(
                self.viewer.port,
                "/api/v1/sessions/%s/subagents/%s" % (self.sid, rid), token=TOKEN)
            self.assertEqual(status, 200)
            payload = json.loads(data)
            self.assertFalse(payload["hasTranscript"])
            self.assertEqual(payload["messages"], [])
