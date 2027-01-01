"""Contract tests: /api/v1 OpenAPI + JSON Schema files validated against real fixture payloads.

The contract lives in `docs/api/native_api_v1.openapi.json` (OpenAPI 3.1 paths/operations)
and `docs/api/native_api_v1.schemas.json` (JSON Schema 2020-12 `$defs`, referenced by the
OpenAPI document).  These tests drive a real `server.Handler` + fake bridge (same fixture
pattern as `test_api.py`) and validate devices / projects / sessions / snapshot / actions
/ SSE payloads against the schema files, so the contract cannot drift away from behavior.
"""

import http.client
import json
import os
import pathlib
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_server as base  # noqa: E402  (sets up the temp HOME first)
from contract import (  # noqa: E402
    OPENAPI_FILE,
    SCHEMAS_FILE,
    SchemaValidator,
    collect_refs,
    load_json,
    resolve_ref,
)

server = base.server
TOKEN = "a" * 32
PNG_B64 = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk"
           "+A8AAQUBAScY42YAAAAASUVORK5CYII=")

EXPECTED_OPERATIONS = {
    ("/health", "get"),
    ("/pair", "post"),
    ("/e2ee/info", "get"),
    ("/e2ee/handshake", "post"),
    ("/e2ee/rpc", "post"),
    ("/me", "get"),
    ("/devices", "get"),
    ("/devices/{id}", "delete"),
    ("/devices/push", "post"),
    ("/devices/push", "delete"),
    ("/devices/{id}/caps", "post"),
    ("/projects", "get"),
    ("/workbench", "get"),
    ("/portfolio", "get"),
    ("/portfolio/lines/{id}", "post"),
    ("/portfolio/lines/{id}/goals/{goalId}/current", "post"),
    ("/supervisor/brief", "get"),
    ("/supervisor/read", "post"),
    ("/supervisor/run", "post"),
    ("/autoloop", "get"),
    ("/autoloop/cards/{id}/answer", "post"),
    ("/autoloop/cards/{id}/resolve", "post"),
    ("/projects/roots", "post"),
    ("/projects/enter", "post"),
    ("/sessions", "get"),
    ("/files", "get"),
    ("/file", "get"),
    ("/sessions/{sid}/snapshot", "get"),
    ("/sessions/{sid}/messages", "get"),
    ("/sessions/{sid}/messages", "post"),
    ("/sessions/{sid}/inputs", "get"),
    ("/sessions/{sid}/events", "get"),
    ("/sessions/{sid}/queue", "get"),
    ("/sessions/{sid}/bglog", "get"),
    ("/sessions/{sid}/subagents/{runId}", "get"),
    ("/sessions/{sid}/suggest", "get"),
    ("/sessions/{sid}/history", "get"),
    ("/sessions/{sid}/images/{entryId}/{blockIndex}", "get"),
    ("/sessions/{sid}/actions/{action}", "post"),
    ("/sessions/{sid}/resume", "post"),
}

EXPECTED_SCHEMAS = {
    "HealthResponse", "ErrorResponse", "PairRequest", "PairResponse", "MeResponse",
    "Device", "DevicesResponse", "DeviceCapsRequest", "DeviceCapsResponse",
    "PushPlatform", "PushRegisterRequest", "PushRegisterResponse",
    "OkResponse", "Project", "TempSession", "ProjectsResponse", "ProjectRootsRequest",
    "ProjectRootsResponse", "EnterRequest", "SessionIdResponse", "SessionSummary",
    "SessionsResponse", "WorkbenchResponse", "PortfolioResponse", "PortfolioLine",
    "PortfolioLineDerived", "PortfolioCounts", "PortfolioMeta",
    "PortfolioLineUpdateResponse", "PortfolioGoalMethod", "PortfolioGoal",
    "PortfolioGoalUpdateResponse", "SupervisorEvidence", "SupervisorChange",
    "SupervisorSuggestion", "SupervisorProjectReport", "SupervisorReport",
    "SupervisorBrief", "SupervisorReadResponse", "SupervisorRunResponse",
    "AutoloopOverview", "AutoloopCard", "AutoloopRecentCard", "AutoloopStatus",
    "AutoloopActionResponse", "AutoloopMappingError",
    "PortfolioMetric", "Message", "MessageBlock", "MessagePage", "SessionInput",
    "SessionInputsResponse", "PostMessageRequest",
    "BackgroundTaskDetails", "SubagentNotifyDetails", "SubagentNotifyRunDetails", "SubagentDetail",
    "IntercomMessageDetails", "FileEntry", "FileListing", "FileContent",
    "Snapshot", "SessionState", "Runtime", "Cards", "AskItem", "ApprovalCard",
    "QueueItem", "TodoItem", "BgTask", "Workflow", "SubagentRun", "Usage", "Context",
    "SuggestItem", "SuggestResponse", "HistoryResponse", "QueueResponse",
    "BgLogResponse", "ActionResponse", "ActionRequest", "ActionName", "AnswerActionRequest",
    "UiAnswerActionRequest", "ForkActionRequest", "UiDialog", "WaitingForUser",
    "BgkillActionRequest", "QAddActionRequest", "QEditActionRequest", "QMoveActionRequest",
    "EmptyActionRequest", "SseEvent",
    "E2eeInfoResponse", "E2eeHandshakeRequest", "E2eeHandshakeAck",
    "E2eeEnvelope", "E2eeFrame",
}

ACTION_SCHEMAS = {
    "stop": "EmptyActionRequest",
    "continue": "EmptyActionRequest",
    "review": "EmptyActionRequest",
    "execute": "EmptyActionRequest",
    "status": "EmptyActionRequest",
    "approve": "EmptyActionRequest",
    "deny": "EmptyActionRequest",
    "answer": "AnswerActionRequest",
    "uianswer": "UiAnswerActionRequest",
    "fork": "ForkActionRequest",
    "bgkill": "BgkillActionRequest",
    "qadd": "QAddActionRequest",
    "qedit": "QEditActionRequest",
    "qdel": "QMoveActionRequest",
    "qmove": "QMoveActionRequest",
    "qclear": "EmptyActionRequest",
    "qrun": "EmptyActionRequest",
}

ACTION_SAMPLES = {
    "stop": {},
    "continue": {},
    "review": {},
    "execute": {},
    "status": {},
    "approve": {},
    "deny": {},
    "answer": {"toolCallId": "ask-1", "cancel": False,
               "answers": [{"questionIndex": 0, "optionIndexes": [0], "text": ""}]},
    "uianswer": {"id": "uid-1", "value": True, "cancel": False},
    "fork": {"entryId": "a1b2c3d4", "position": "at"},
    "bgkill": {"id": "bg-1"},
    "qadd": {"text": "later"},
    "qedit": {"i": 1, "text": "edited"},
    "qdel": {"i": 1},
    "qmove": {"i": 1, "d": -1},
    "qclear": {},
    "qrun": {},
}


class Bridge(BaseHTTPRequestHandler):
    state: dict = {}
    queue: dict = {}
    suggest: dict = {}
    bglog: dict = {}
    seen: list = []
    default = {"ok": True, "msg": "ok"}

    def log_message(self, format, *args):
        pass

    def _reply(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        route = self.path.split("?", 1)[0]
        Bridge.seen.append({"method": self.command, "path": self.path,
                            "body": raw.decode("utf-8", "replace")})
        if route == "/state":
            payload = Bridge.state
        elif route == "/queue":
            payload = Bridge.queue
        elif route == "/suggest":
            payload = Bridge.suggest
        elif route == "/bglog":
            payload = Bridge.bglog
        else:
            payload = Bridge.default
        body = json.dumps(payload).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = _reply
    do_POST = _reply


class Viewer:
    def __init__(self):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def api(port, path, method="GET", token=None, body=None, headers=None, timeout=6):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    hdrs = {"User-Agent": "ContractTest/1.0"}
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
    out_headers = {k.lower(): v for k, v in res.getheaders()}
    status = res.status
    conn.close()
    return status, out_headers, data


def write_session(sid, cwd, rows):
    path = server.SESSIONS / "--contract-test--" / (sid + ".jsonl")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(json.dumps(row) for row in rows) + "\n")
    server.clear_rows_cache()
    server.SESSION_META_CACHE.clear()
    return path


def read_sse_event(res):
    event, ident, data = "", "", []
    for _ in range(200):
        raw = res.readline()
        if not raw:
            return None
        line = raw.decode("utf-8", "replace").rstrip("\r\n")
        if line == "":
            if data or event:
                return {"event": event, "id": ident, "data": json.loads("\n".join(data))}
            continue
        if line.startswith(":"):
            continue
        if line.startswith("event:"):
            event = line[6:].strip()
        elif line.startswith("id:"):
            ident = line[3:].strip()
        elif line.startswith("data:"):
            data.append(line[5:].lstrip())
    return None


class ContractFilesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.openapi = load_json(OPENAPI_FILE)
        cls.schemas = load_json(SCHEMAS_FILE)

    def test_openapi_paths_cover_every_api_v1_route(self):
        paths = self.openapi.get("paths") or {}
        found = {(path, method) for path, item in paths.items()
                 for method in item if method.lower() in {
                     "get", "post", "put", "patch", "delete"}}
        missing = EXPECTED_OPERATIONS - found
        self.assertFalse(missing, "missing operations: %s" % sorted(missing))
        for path, method in EXPECTED_OPERATIONS:
            op = paths[path][method]
            self.assertIn("responses", op, "%s %s has no responses" % (method, path))

    def test_openapi_is_bearer_authenticated_except_health_and_pair(self):
        self.assertTrue(str(self.openapi.get("openapi", "")).startswith("3.1"))
        schemes = self.openapi["components"]["securitySchemes"]
        self.assertEqual(schemes["bearerAuth"]["scheme"], "bearer")
        self.assertEqual(self.openapi.get("security"), [{"bearerAuth": []}])
        self.assertEqual(self.openapi["paths"]["/health"]["get"].get("security"), [])
        self.assertEqual(self.openapi["paths"]["/pair"]["post"].get("security"), [])
        self.assertEqual(self.openapi["paths"]["/e2ee/info"]["get"].get("security"), [])
        self.assertEqual(self.openapi["paths"]["/e2ee/handshake"]["post"].get("security"), [])
        self.assertEqual(self.openapi["paths"]["/e2ee/rpc"]["post"].get("security"), [])
        self.assertEqual(self.openapi.get("servers"), [{"url": "/api/v1"}])
        self.assertEqual(
            self.openapi.get("jsonSchemaDialect"),
            "https://json-schema.org/draft/2020-12/schema")

    def test_every_openapi_ref_resolves_in_schemas_file(self):
        refs = collect_refs(self.openapi)
        self.assertTrue(refs, "openapi has no $refs")
        schema_doc = self.schemas
        for ref in sorted(set(refs)):
            target = resolve_ref(self.openapi, ref, OPENAPI_FILE)
            self.assertIsNotNone(target, "unresolved $ref %s" % ref)
            if ref.startswith("./native_api_v1.schemas.json#/$defs/"):
                pointer = ref.split("#", 1)[1].replace("/$defs/", "")
                self.assertIn(pointer, schema_doc["$defs"],
                              "schema def missing: %s" % pointer)
            elif not ref.startswith("#/"):
                self.fail("unexpected $ref %s" % ref)

    def test_schema_document_has_required_defs_and_2020_12_dialect(self):
        self.assertEqual(self.schemas.get("$schema"),
                         "https://json-schema.org/draft/2020-12/schema")
        defs = self.schemas.get("$defs") or {}
        missing = EXPECTED_SCHEMAS - set(defs)
        self.assertFalse(missing, "missing schema defs: %s" % sorted(missing))
        refs = collect_refs(defs)
        for ref in sorted(set(refs)):
            target = resolve_ref(self.schemas, ref, SCHEMAS_FILE)
            self.assertIsNotNone(target, "unresolved $ref %s in schemas" % ref)

    def test_openapi_documents_sse_and_image_transports(self):
        events = self.openapi["paths"]["/sessions/{sid}/events"]["get"]
        content = events["responses"]["200"]["content"]
        self.assertIn("text/event-stream", content)
        schema = content["text/event-stream"]["schema"]
        self.assertEqual(schema.get("type"), "string")
        image = self.openapi["paths"][
            "/sessions/{sid}/images/{entryId}/{blockIndex}"]["get"]
        image_content = image["responses"]["200"]["content"]
        self.assertIn("image/*", image_content)
        self.assertEqual(image_content["image/*"]["schema"].get("format"), "binary")

    def test_action_parameter_enumerates_all_actions(self):
        op = self.openapi["paths"]["/sessions/{sid}/actions/{action}"]["post"]
        params = []
        for raw in op["parameters"]:
            resolved = resolve_ref(self.openapi, raw["$ref"], OPENAPI_FILE) if "$ref" in raw else raw
            params.append(resolved)
        action = [p for p in params if p["name"] == "action"][0]
        enum = resolve_ref(self.schemas, action["schema"]["$ref"], SCHEMAS_FILE)["enum"]
        self.assertEqual(set(enum), set(ACTION_SCHEMAS))


class ValidatorSelfTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.validator = SchemaValidator()

    def test_validator_accepts_minimal_snapshot_and_rejects_mutations(self):
        valid = {
            "session": {
                "id": "s1", "cwd": "/tmp/x", "project": "/tmp/x", "title": "t",
                "live": False, "port": None, "busy": False, "activity": "",
                "model": "", "thinking": "",
                "context": {"tokens": 0, "window": 0, "percent": 0},
                "queued": 0, "pending": False, "caps": "full",
                "usage": {"input": 0, "output": 0},
            },
            "messages": [{"id": "m1", "role": "user", "timestamp": 1,
                          "blocks": [{"type": "text", "text": "hi"}]}],
            "runtime": {"busy": False, "activity": "",
                        "usage": {"input": 0, "output": 0}, "seq": 1},
            "cards": {"ask": [], "approval": None, "queue": [], "todos": [],
                      "bg": [], "workflows": [], "subagents": []},
            "cursor": "1",
        }
        self.assertEqual(self.validator.validate(valid, "Snapshot"), [])
        broken = json.loads(json.dumps(valid))
        broken["session"]["caps"] = "admin"
        broken["messages"][0]["blocks"][0] = {"type": "bogus", "text": "hi"}
        broken["cursor"] = 1
        del broken["cards"]["todos"]
        errors = self.validator.validate(broken, "Snapshot")
        self.assertTrue(errors, "validator accepted broken snapshot")
        joined = "\n".join(errors)
        for needle in ("caps", "blocks", "cursor", "todos"):
            self.assertIn(needle, joined)

    def test_message_details_schema(self):
        base_message = {"id": "n1", "role": "note", "timestamp": 1, "blocks": []}
        # details is optional (historical rows).
        self.assertEqual(self.validator.validate(base_message, "Message"), [])
        bg = dict(base_message, details={
            "status": "completed", "name": "build", "id": "bg-1", "exitCode": 0,
            "startTime": 1000, "endTime": 8000, "durationMs": 7000,
            "outputPath": "out.log", "command": "make", "error": "",
        })
        self.assertEqual(self.validator.validate(bg, "Message"), [])
        sub = dict(base_message, details={
            "runs": [{"agent": "worker", "status": "completed", "durationMs": 7300}],
        })
        self.assertEqual(self.validator.validate(sub, "Message"), [])
        # Missing optional fields inside details are fine.
        sparse = dict(base_message, details={"runs": [{"agent": "worker", "status": "failed"}]})
        self.assertEqual(self.validator.validate(sparse, "Message"), [])
        intercom = dict(base_message, details={
            "fromName": "peer", "fromCwd": "/repo", "messageId": "mid",
            "bodyText": "Pick one\n\n- A\n- B",
            "replyCommand": "intercom({ action: \"reply\" })", "expectsReply": True,
            "replied": True,
        })
        self.assertEqual(self.validator.validate(intercom, "Message"), [])
        intercom_leak = dict(base_message, details={"fromName": "peer", "pid": 42})
        self.assertTrue(self.validator.validate(intercom_leak, "Message"))
        intercom_type = dict(base_message, details={"fromName": "peer", "expectsReply": "yes"})
        self.assertTrue(self.validator.validate(intercom_type, "Message"))
        intercom_replied_type = dict(base_message, details={"fromName": "peer", "replied": "yes"})
        self.assertTrue(self.validator.validate(intercom_replied_type, "Message"))
        # Whitelist: undeclared details/run fields and wrong types are rejected.
        leaky = dict(base_message, details={"status": "completed", "sessionValue": "leak"})
        self.assertTrue(self.validator.validate(leaky, "Message"))
        bad_run = dict(base_message, details={
            "runs": [{"agent": "worker", "status": "completed", "sessionValue": "leak"}],
        })
        self.assertTrue(self.validator.validate(bad_run, "Message"))
        negative = dict(base_message, details={"durationMs": -1})
        self.assertTrue(self.validator.validate(negative, "Message"))
        bad_type = dict(base_message, details={"exitCode": "zero"})
        self.assertTrue(self.validator.validate(bad_type, "Message"))
        self.assertTrue(self.validator.validate(dict(base_message, details="oops"), "Message"))

    def test_portfolio_schema_rejects_unknown_and_missing_fields(self):
        project = {"path": "/p/demo", "name": "demo", "shortPath": "~/p/demo",
                   "live": False, "sessionId": None, "sessionIds": []}
        derived = {"liveCount": 0, "busyCount": 0, "waitingCount": 0,
                   "lastActivityAt": "", "status": "no_sessions", "attentionReasons": []}
        line = {"id": "core", "name": "核心", "summary": "s", "stage": "上线中",
                "next": "", "blocker": "", "reviewedAt": 0, "derived": derived,
                "dirs": ["demo"], "metrics": [{"label": "租户", "value": "2"}],
                "goals": [], "goalsError": None, "autoloopRules": [],
                "projects": [project]}
        meta = {"generatedAt": 1, "staleAfterDays": 7,
                "counts": {"total": 1, "attention": 0, "unreadBrief": False}}
        self.assertEqual(self.validator.validate({"lines": [line], "meta": meta}, "PortfolioResponse"), [])
        self.assertEqual(self.validator.validate({"lines": []}, "PortfolioResponse"), [])
        leaky = json.loads(json.dumps(line))
        leaky["extra"] = True
        self.assertTrue(self.validator.validate({"lines": [leaky]}, "PortfolioResponse"))
        missing = json.loads(json.dumps(line))
        del missing["stage"]
        self.assertTrue(self.validator.validate({"lines": [missing]}, "PortfolioResponse"))
        bad_metric = json.loads(json.dumps(line))
        bad_metric["metrics"] = [{"label": "租户", "value": 2}]
        self.assertTrue(self.validator.validate({"lines": [bad_metric]}, "PortfolioResponse"))
        bad_derived = json.loads(json.dumps(line))
        bad_derived["derived"]["status"] = "weird"
        self.assertTrue(self.validator.validate({"lines": [bad_derived]}, "PortfolioResponse"))
        self.assertTrue(self.validator.validate({}, "PortfolioResponse"))
        brief = {"state": "ready", "generatedAt": 1, "read": False,
                 "report": {"schemaVersion": 1, "generatedAt": 1, "summary": "s",
                            "projects": [{"lineId": "core", "name": "Core", "status": "live",
                                          "progress": "p", "changes": [], "risks": [],
                                          "suggestions": [{"id": "s1", "title": "t", "rationale": "r",
                                                           "nextAction": "n",
                                                           "evidence": [{"kind": "ledger", "ref": "core", "quote": "next"}]}]}]},
                 "error": None}
        self.assertEqual(self.validator.validate(brief, "SupervisorBrief"), [])
        self.assertEqual(self.validator.validate(
            {"state": "disabled", "generatedAt": None, "read": True,
             "report": None, "error": None}, "SupervisorBrief"), [])
        bad_brief = json.loads(json.dumps(brief))
        bad_brief["report"]["projects"][0]["suggestions"][0]["evidence"] = []
        self.assertTrue(self.validator.validate(bad_brief, "SupervisorBrief"))
        no_quote = json.loads(json.dumps(brief))
        del no_quote["report"]["projects"][0]["suggestions"][0]["evidence"][0]["quote"]
        self.assertTrue(self.validator.validate(no_quote, "SupervisorBrief"))
        no_generated = json.loads(json.dumps(brief))
        del no_generated["report"]["generatedAt"]
        self.assertTrue(self.validator.validate(no_generated, "SupervisorBrief"))
        extra_project = json.loads(json.dumps(brief))
        extra_project["report"]["projects"][0]["extra"] = 1
        self.assertTrue(self.validator.validate(extra_project, "SupervisorBrief"))

    def test_ui_dialog_schema_and_action_request(self):
        dialog = {"id": "uid-1", "kind": "confirm", "title": "Send message",
                  "message": "Send to peer", "options": [], "placeholder": "",
                  "at": 1700000000000, "timeoutMs": 12000}
        snapshot = {
            "session": {
                "id": "s1", "cwd": "/tmp/x", "project": "/tmp/x", "title": "t",
                "live": True, "port": 1, "busy": True, "activity": "",
                "model": "", "thinking": "",
                "context": {"tokens": 0, "window": 0, "percent": 0},
                "queued": 0, "pending": False, "caps": "full",
                "usage": {"input": 0, "output": 0}, "uiDialog": dialog,
            },
            "messages": [], "runtime": {"busy": True, "activity": "",
            "usage": {"input": 0, "output": 0}, "seq": 1},
            "cards": {"ask": [], "approval": None, "queue": [], "todos": [],
                      "bg": [], "workflows": [], "subagents": []},
            "cursor": "1",
        }
        self.assertEqual(self.validator.validate(snapshot, "Snapshot"), [])
        bad_kind = json.loads(json.dumps(snapshot))
        bad_kind["session"]["uiDialog"]["kind"] = "editor"
        self.assertTrue(self.validator.validate(bad_kind, "Snapshot"))
        leaky = json.loads(json.dumps(snapshot))
        leaky["session"]["uiDialog"]["extra"] = 1
        self.assertTrue(self.validator.validate(leaky, "Snapshot"))
        snapshot["session"]["uiDialog"] = None
        self.assertEqual(self.validator.validate(snapshot, "Snapshot"), [])
        self.assertEqual(self.validator.validate(
            {"id": "uid-1", "value": "yes"}, "UiAnswerActionRequest"), [])
        self.assertEqual(self.validator.validate(
            {"id": "uid-1", "cancel": True}, "UiAnswerActionRequest"), [])
        self.assertTrue(self.validator.validate({}, "UiAnswerActionRequest"))
        self.assertTrue(self.validator.validate(
            {"id": "uid-1", "value": 2}, "UiAnswerActionRequest"))

    def test_error_response_accepts_all_documented_error_shapes(self):
        for payload in ({"error": "unauthorized"},
                        {"ok": False, "error": "readonly"},
                        {"ok": False, "msg": "empty message"}):
            self.assertEqual(self.validator.validate(payload, "ErrorResponse"), [],
                             payload)
        self.assertTrue(self.validator.validate({"ok": True}, "ErrorResponse"))
        self.assertTrue(self.validator.validate({}, "ErrorResponse"))


class ContractFixtureTest(unittest.TestCase):
    SID = "cccc1111-2222-3333-4444-555566660001"
    SID2 = "cccc1111-2222-3333-4444-555566660002"

    @classmethod
    def setUpClass(cls):
        cls.validator = SchemaValidator()
        cls.bridge_server = ThreadingHTTPServer(("127.0.0.1", 0), Bridge)
        cls.bridge_port = cls.bridge_server.server_address[1]
        threading.Thread(target=cls.bridge_server.serve_forever, daemon=True).start()
        cls.viewer = Viewer()
        cls.tmp = tempfile.mkdtemp(prefix="pi-eink-contract-proj-",
                                  dir="/var/tmp" if pathlib.Path("/var/tmp").is_dir() else None)
        cls.sessions_root = server.SESSIONS / "--contract-test--"
        cls.eink_dir = server.TOKEN_FILE.parent
        cls.devices_file = cls.eink_dir / "devices.json"
        cls.roots_file = cls.eink_dir / "project-roots.json"
        cls.pending_file = server.PENDING_FILE
        cls.backup = {
            path: (path.read_text() if path.exists() else None)
            for path in (cls.devices_file, cls.roots_file, cls.pending_file)
        }
        cls.workflow_run = (server.WORKFLOWS_DIR / "contract-proj" / "sessions"
                            / cls.SID / "runs" / "run-1")
        cls.subagents_root = pathlib.Path(tempfile.mkdtemp(prefix="contract-subagents-"))
        cls.patch_env = mock.patch.dict(
            os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(cls.subagents_root)})
        cls.patch_env.start()
        rows = [
            {"type": "session", "id": cls.SID, "cwd": cls.tmp},
            {"type": "message", "id": "m1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "fixture"}]}},
            {"type": "message", "id": "m2", "timestamp": 1700000002000,
             "message": {"role": "assistant", "content": [
                 {"type": "thinking", "thinking": "why"},
                 {"type": "toolCall", "name": "bash", "arguments": {"command": "ls"}},
                 {"type": "text", "text": "fixture answer"},
                 {"type": "image", "data": PNG_B64, "mimeType": "image/png"},
             ]}},
            {"type": "message", "id": "m3", "timestamp": 1700000003000,
             "message": {"role": "toolResult", "toolName": "bash", "isError": False,
                         "content": [{"type": "text", "text": "out"}]}},
            {"type": "custom_message", "id": "n1", "timestamp": 1700000004000,
             "customType": "subagent-notify", "display": False, "content": "sub done",
             "details": {"runs": [{"agent": "worker", "status": "completed",
                                     "durationMs": 7300, "sessionValue": "leak"}]}},
            {"type": "custom_message", "id": "n2", "timestamp": 1700000004500,
             "customType": "background-task-notification", "display": True,
             "content": "bg done",
             "details": {"status": "completed", "name": "build", "id": "bg-1",
                         "exitCode": 0, "startTime": 1000, "endTime": 8000,
                         "command": "make", "error": "", "extraKey": "drop"}},
            {"type": "custom", "customType": "rpiv-todo-state", "timestamp": 1700000005000,
             "data": {"nextId": 3, "tasks": [
                 {"id": 1, "subject": "task one", "status": "in_progress",
                  "activeForm": "doing", "blockedBy": [2]},
                 {"id": 2, "subject": "task two", "status": "pending"},
             ]}},
        ]
        cls.path = write_session(cls.SID, cls.tmp, rows)
        cls.path2 = write_session(cls.SID2, cls.tmp, [
            {"type": "session", "id": cls.SID2, "cwd": cls.tmp},
            {"type": "message", "id": "d1", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "dead"}]}},
        ])
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        cls.live = {
            cls.SID: {"pid": os.getpid(), "port": cls.bridge_port, "cwd": cls.tmp,
                      "sessionFile": str(cls.path), "updatedAt": stamp},
        }
        cls.patch_bridges = mock.patch.object(server, "live_bridges", lambda: cls.live)
        cls.patch_bridges.start()
        cls.devices_file.write_text(json.dumps({"devices": []}))
        for stale in (cls.roots_file, cls.pending_file):
            try:
                stale.unlink()
            except FileNotFoundError:
                pass
        cls.pending_file.write_text(json.dumps({
            "id": "appr-1", "pid": os.getpid(), "command": "rm -rf /tmp/contract",
            "reason": "contract fixture", "at": int(time.time() * 1000),
            "timeoutMs": 120000,
        }))
        cls.workflow_run.mkdir(parents=True, exist_ok=True)
        (cls.workflow_run / "state.json").write_text(json.dumps({
            "workflowName": "wf-contract", "state": "running", "phase": "phase 1",
            "phaseHistory": [{"phase": "phase 1", "afterAgent": 0}],
            "agents": [{"label": "dev", "state": "running",
                        "model": {"model": "fixture/model", "thinking": "high"},
                        "accounting": {"input": 100, "output": 20, "cost": 0.01}}],
            "usage": {"tokens": 120, "costUsd": 0.01, "durationMs": 1000},
        }))
        sub_run = cls.subagents_root / "async-subagent-runs" / "run-1"
        sub_run.mkdir(parents=True, exist_ok=True)
        now_ms = int(time.time() * 1000)
        (sub_run / "status.json").write_text(json.dumps({
            "runId": "run-1", "sessionId": os.path.realpath(str(cls.path)),
            "state": "running", "startedAt": now_ms - 5000, "lastUpdate": now_ms - 500,
            "currentStep": 0, "chainStepCount": 1,
            "steps": [{"agent": "worker", "sessionName": "task",
                       "recentTools": [{"tool": "read", "args": "a.ts"}]}],
            "totalTokens": {"total": 500}, "totalCost": {"costUsd": 0.005},
            "turnCount": 2, "toolCount": 3,
        }))

    @classmethod
    def tearDownClass(cls):
        cls.patch_bridges.stop()
        cls.patch_env.stop()
        for path, content in cls.backup.items():
            if content is None:
                try:
                    path.unlink()
                except FileNotFoundError:
                    pass
            else:
                path.write_text(content)
        for path in (cls.path, cls.path2):
            try:
                path.unlink()
            except FileNotFoundError:
                pass
        try:
            cls.sessions_root.rmdir()
        except OSError:
            pass
        import shutil
        shutil.rmtree(cls.tmp, ignore_errors=True)
        shutil.rmtree(cls.subagents_root, ignore_errors=True)
        shutil.rmtree(server.WORKFLOWS_DIR / "contract-proj", ignore_errors=True)
        cls.viewer.close()
        cls.bridge_server.shutdown()
        cls.bridge_server.server_close()

    def setUp(self):
        Bridge.seen = []
        Bridge.state = {
            "idle": False, "pending": False, "queued": 1, "image": True,
            "model": "fixture/model", "thinking": "medium",
            "context": {"tokens": 10, "window": 100, "percent": 10},
            "ask": [{"toolCallId": "ask-1", "at": 1700000000000, "questions": [
                {"question": "Pick one", "header": "Q", "multiSelect": False,
                 "options": [{"label": "A", "description": "first"}]}]}],
            "bg": [{"id": "bg-1", "name": "sleep 30", "status": "running",
                    "startTime": 1700000000000, "endTime": 0, "error": ""}],
        }
        Bridge.queue = {"items": [{"i": 1, "text": "queued item", "at": 1700000000000,
                                   "image": True}], "pending": False, "armed": True}
        Bridge.suggest = {"items": [{"text": "/model", "desc": "pick model",
                                     "current": False}]}
        Bridge.bglog = {"ok": True, "id": "bg-1", "text": "fixture log"}

    def assert_schema(self, payload, name):
        errors = self.validator.validate(payload, name)
        if errors:
            self.fail("%s invalid: %s" % (name, "; ".join(errors[:8])))

    def json_of(self, path, method="GET", token=TOKEN, body=None):
        status, headers, raw = api(self.viewer.port, path, method, token=token, body=body)
        self.assertIn("application/json", headers.get("content-type", ""),
                      (path, status, headers))
        payload = json.loads(raw)
        return status, payload

    def test_e2ee_info_and_frame_payloads_match_schema(self):
        status, payload = self.json_of("/api/v1/e2ee/info", token=None)
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "E2eeInfoResponse")
        if payload.get("enabled"):
            self.assertEqual(len(payload["publicKey"]), 44)
            self.assertTrue(payload["fingerprint"].startswith("sha256:"))
        self.assert_schema({"v": 1, "ts": 1700000000, "rid": "a" * 32},
                           "E2eeHandshakeRequest")
        self.assert_schema({"v": 1, "ok": True}, "E2eeHandshakeAck")
        self.assert_schema({
            "v": 1, "ts": 1700000000, "rid": "b" * 32, "method": "GET",
            "path": "/api/v1/me", "headers": {"Authorization": "Bearer x"},
            "body": "",
        }, "E2eeEnvelope")
        self.assert_schema({
            "v": 1, "kind": "head", "status": 200,
            "headers": {"Content-Type": "application/json; charset=utf-8"},
        }, "E2eeFrame")
        self.assert_schema({"v": 1, "kind": "data", "b64": "aGk="}, "E2eeFrame")
        self.assert_schema({"v": 1, "kind": "end"}, "E2eeFrame")
        # frame kind is a closed union: an unknown kind must not validate
        self.assertTrue(self.validator.validate({"v": 1, "kind": "ping"}, "E2eeFrame"))

    def test_devices_contract_matches_fixture_payloads(self):
        status, payload = self.json_of("/api/v1/health", token=None)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "HealthResponse")

        status, payload = self.json_of("/api/v1/pair", method="POST", token=None,
                                       body={"token": TOKEN, "name": "contract",
                                             "readonly": True})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "PairResponse")
        device_token = payload["deviceToken"]
        device_id = payload["deviceId"]

        status, payload = self.json_of("/api/v1/me", token=device_token)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "MeResponse")
        self.assertIsInstance(payload.get("pushEnabled"), bool)

        status, payload = self.json_of("/api/v1/devices")
        self.assertEqual(status, 200)
        self.assert_schema(payload, "DevicesResponse")
        self.assertTrue(payload["devices"])

        status, payload = self.json_of("/api/v1/devices/%s/caps" % device_id,
                                       method="POST", body={"caps": "readonly"})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "DeviceCapsResponse")

        # readonly device cannot register push tokens; a full one can
        status, payload = self.json_of("/api/v1/devices/push", method="POST",
                                       token=device_token,
                                       body={"token": "ab" * 32, "platform": "ios"})
        self.assertEqual(status, 403, payload)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of("/api/v1/devices/%s/caps" % device_id,
                                       method="POST", body={"caps": "full"})
        self.assertEqual(status, 200, payload)
        status, payload = self.json_of("/api/v1/devices/push", method="POST",
                                       token=device_token,
                                       body={"token": "ab" * 32, "platform": "ios"})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "PushRegisterResponse")
        self.assertTrue(payload["device"]["pushEnabled"])

        status, payload = self.json_of("/api/v1/devices/push", method="POST",
                                       token=device_token,
                                       body={"token": "not-hex", "platform": "ios"})
        self.assertEqual(status, 400, payload)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of("/api/v1/devices/push", method="DELETE",
                                       token=device_token)
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "PushRegisterResponse")
        self.assertFalse(payload["device"]["pushEnabled"])

        status, payload = self.json_of("/api/v1/devices/%s" % device_id, method="DELETE")
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "OkResponse")

        status, payload = self.json_of("/api/v1/devices/%s" % device_id, method="DELETE")
        self.assertEqual(status, 404)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of("/api/v1/me", token="bad")
        self.assertEqual(status, 401)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of("/api/v1/pair", method="POST", token=None,
                                       body={"token": "wrong", "name": "x"})
        self.assertEqual(status, 403)
        self.assert_schema(payload, "ErrorResponse")

    def test_projects_sessions_and_roots_contract(self):
        # The session files were written moments before the viewer started; under load
        # the first scan can still miss them (gate log 20270101-210412), so give
        # discovery a moment before judging the payload.
        payload = {}
        for _attempt in range(25):
            status, payload = self.json_of("/api/v1/projects")
            self.assertEqual(status, 200)
            if payload["projects"]:
                break
            server.api.clear_api_caches()
            time.sleep(0.2)
        self.assert_schema(payload, "ProjectsResponse")
        self.assertTrue(payload["projects"])

        status, payload = self.json_of(
            "/api/v1/sessions?project=" + self.tmp.replace("/", "%2F"))
        self.assertEqual(status, 200)
        self.assert_schema(payload, "SessionsResponse")
        self.assertTrue(any(s["id"] == self.SID and s["live"] for s in payload["sessions"]))

        status, payload = self.json_of("/api/v1/workbench")
        self.assertEqual(status, 200)
        self.assert_schema(payload, "WorkbenchResponse")
        # No explicit pin here: auto focus must not be an attention row. A pinned
        # waiting session may intentionally appear in both (API keeps attention intact;
        # clients de-duplicate it from the attention cards).
        self.assertNotIn(payload["focus"], payload["attention"])
        focus_id = payload["focus"]["id"] if payload["focus"] else None
        recent_ids = [s["id"] for s in payload["recent"]]
        self.assertNotIn(focus_id, recent_ids)
        for item in payload["attention"]:
            self.assertTrue(item["live"])
            self.assertIn(item["waiting"], ("approval", "ask", "ui"))
        for item in payload["attention"] + payload["recent"] + ([payload["focus"]] if payload["focus"] else []):
            self.assertEqual(item.get("projectName"), pathlib.Path(item["cwd"]).name)
        all_ids = {s["id"] for s in payload["attention"]} | set(recent_ids)
        if focus_id:
            all_ids.add(focus_id)
        self.assertIn(self.SID, all_ids)

        status, payload = self.json_of("/api/v1/projects/roots", method="POST",
                                       body={"roots": [self.tmp]})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "ProjectRootsResponse")

        status, payload = self.json_of("/api/v1/projects/enter", method="POST",
                                       body={"path": self.tmp})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "SessionIdResponse")
        self.assertEqual(payload["sessionId"], self.SID)

        status, payload = self.json_of("/api/v1/projects/roots", method="POST",
                                       body={"roots": ["relative/path"]})
        self.assertEqual(status, 400)
        self.assert_schema(payload, "ErrorResponse")

    def test_snapshot_messages_cards_and_media_contract(self):
        status, payload = self.json_of(
            "/api/v1/sessions/%s/snapshot?limit=50" % self.SID)
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "Snapshot")
        cards = payload["cards"]
        self.assertEqual(cards["ask"][0]["toolCallId"], "ask-1")
        self.assertEqual(cards["approval"]["command"], "rm -rf /tmp/contract")
        self.assertEqual(cards["queue"][0]["text"], "queued item")
        self.assertEqual(cards["todos"][0]["subject"], "task one")
        self.assertEqual(cards["bg"][0]["id"], "bg-1")
        self.assertEqual(cards["workflows"][0]["name"], "wf-contract")
        self.assertEqual(cards["subagents"][0]["agent"], "worker")
        roles = [m["role"] for m in payload["messages"]]
        self.assertEqual(roles, ["user", "assistant", "tool", "note", "note"])
        notes = {m["id"]: m for m in payload["messages"] if m["role"] == "note"}
        self.assertEqual(notes["n1"]["details"], {"runs": [
            {"agent": "worker", "status": "completed", "durationMs": 7300}]})
        self.assertEqual(notes["n2"]["details"], {
            "status": "completed", "name": "build", "id": "bg-1", "exitCode": 0,
            "startTime": 1000, "endTime": 8000, "durationMs": 7000,
            "command": "make"})
        # A user/assistant/tool message never carries details.
        self.assertNotIn("details", payload["messages"][0])
        image_url = payload["messages"][1]["blocks"][3]["url"]
        status, headers, raw = api(self.viewer.port, image_url, token=TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("content-type"), "image/png")
        self.assertTrue(raw.startswith(b"\x89PNG"))

        status, payload = self.json_of(
            "/api/v1/sessions/%s/messages?limit=2" % self.SID)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "MessagePage")

        status, payload = self.json_of("/api/v1/sessions/%s/suggest?q=%%2Fmo" % self.SID)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "SuggestResponse")

        status, payload = self.json_of("/api/v1/sessions/%s/history" % self.SID)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "HistoryResponse")

        status, payload = self.json_of("/api/v1/sessions/%s/queue" % self.SID)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "QueueResponse")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/bglog?id=bg-1&max=8000" % self.SID)
        self.assertEqual(status, 200)
        self.assert_schema(payload, "BgLogResponse")

        status, payload = self.json_of("/api/v1/sessions/missing/snapshot")
        self.assertEqual(status, 404)
        self.assert_schema(payload, "ErrorResponse")

    def test_action_requests_and_responses_match_contract(self):
        for action, sample in ACTION_SAMPLES.items():
            schema_name = ACTION_SCHEMAS[action]
            self.assert_schema(sample, schema_name)
            self.assertEqual(self.validator.validate(sample, "ActionRequest"), [],
                             "ActionRequest must accept %s sample" % action)
            status, payload = self.json_of(
                "/api/v1/sessions/%s/actions/%s" % (self.SID, action),
                method="POST", body=sample)
            self.assertEqual(status, 200, (action, payload))
            self.assert_schema(payload, "ActionResponse")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/actions/unknown" % self.SID, method="POST", body={})
        self.assertEqual(status, 404)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/messages" % self.SID, method="POST",
            body={"text": "from contract"})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "ActionResponse")
        self.assert_schema({"text": "from contract"}, "PostMessageRequest")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/messages" % self.SID, method="POST", body={"text": ""})
        self.assertEqual(status, 400)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/actions/stop" % self.SID, method="POST",
            token="bad", body={})
        self.assertEqual(status, 401)
        self.assert_schema(payload, "ErrorResponse")

        status, payload = self.json_of(
            "/api/v1/sessions/%s/resume" % self.SID, method="POST", body={})
        self.assertEqual(status, 200, payload)
        self.assert_schema(payload, "SessionIdResponse")

    def test_sse_fixture_events_validate_against_sse_and_snapshot_schemas(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.viewer.port, timeout=6)
        conn.request("GET", "/api/v1/sessions/%s/events?limit=50" % self.SID, headers={
            "Authorization": "Bearer " + TOKEN,
            "Accept": "text/event-stream",
        })
        res = conn.getresponse()
        self.assertEqual(res.status, 200)
        self.assertTrue(res.getheader("Content-Type", "").startswith("text/event-stream"))
        first = read_sse_event(res)
        self.assertIsNotNone(first)
        self.assertEqual(first["event"], "snapshot")
        self.assert_schema(first, "SseEvent")
        self.assert_schema(first["data"], "Snapshot")
        snap_id = int(first["id"])

        with self.path.open("a") as fh:
            fh.write(json.dumps({
                "type": "message", "id": "m4", "timestamp": 1700000006000,
                "message": {"role": "assistant",
                            "content": [{"type": "text", "text": "contract update"}]},
            }) + "\n")
        server.clear_rows_cache()
        server.SESSION_META_CACHE.clear()
        update = read_sse_event(res)
        self.assertIsNotNone(update)
        self.assertEqual(update["event"], "update")
        self.assert_schema(update, "SseEvent")
        self.assertGreater(int(update["id"]), snap_id)
        conn.close()

        conn2 = http.client.HTTPConnection("127.0.0.1", self.viewer.port, timeout=6)
        conn2.request("GET", "/api/v1/sessions/%s/events?limit=50" % self.SID, headers={
            "Authorization": "Bearer " + TOKEN,
            "Accept": "text/event-stream",
            "Last-Event-ID": update["id"],
        })
        res2 = conn2.getresponse()
        self.assertEqual(res2.status, 200)
        reconnect = read_sse_event(res2)
        self.assertIsNotNone(reconnect)
        self.assertEqual(reconnect["event"], "snapshot")
        self.assert_schema(reconnect, "SseEvent")
        self.assertGreaterEqual(int(reconnect["id"]), int(update["id"]))
        conn2.close()


if __name__ == "__main__":
    unittest.main()
