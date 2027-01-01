"""Tests for the read-only supervisor collector/report/trigger (viewer/supervisor.py)."""
import json
import pathlib
import sqlite3
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import supervisor


def snapshot_fixture(now_ms=1798461900000):
    return {
        "generatedAt": now_ms,
        "windowStart": now_ms - 86400000,
        "watchlist": [{"lineId": "ai-crm", "name": "AI CRM", "dirs": ["ai-crm"]}],
        "projects": [{
            "path": "/Users/wangke/Documents/Program/ai-crm",
            "name": "ai-crm",
            "lineId": "ai-crm",
            "git": {"branch": "main", "dirty": False, "ahead": 0, "behind": 0,
                    "lastCommit": {"sha": "abc1234", "subject": "fix", "at": "2026-12-28T10:00:00Z"}},
            "sessions": {"live": 1, "busy": 0, "waiting": 0,
                         "lastActivityAt": "2026-12-28T12:00:00Z",
                         "recent": [{"id": "sess-1", "title": "ship tenant", "updatedAt": "2026-12-28T12:00:00Z"}]},
            "ledger": {"next": "ship tenant", "blocker": "", "reviewedAt": now_ms - 3600000},
            "files": ["README.md"],
            "zcode": {
                "available": True, "dbAvailable": True, "memoriesAvailable": True,
                "sessions": {"total": 2, "windowCount": 1,
                             "lastActivityAt": "2026-12-28T11:30:00Z",
                             "recent": [{"id": "sess_zcode_1", "title": "tenant rollout",
                                         "updatedAt": "2026-12-28T11:30:00Z",
                                         "outcome": "", "progress": "second tenant cutover"}]},
                "memories": [{"name": "ship-tenant", "description": "tenant rollout",
                              "type": "project", "updated": "2026-12-28",
                              "excerpt": "Tenant 2 cutover pending review"}],
            },
        }],
    }


def report_fixture(missing_evidence=False):
    suggestion = {
        "id": "s1", "title": "next", "rationale": "why", "nextAction": "do it",
        "evidence": [] if missing_evidence else [
            {"kind": "ledger", "ref": "ai-crm", "quote": "ship tenant"},
            {"kind": "session", "ref": "sess-1", "quote": "ship tenant"},
        ],
    }
    return {
        "schemaVersion": 1,
        "generatedAt": 1798461900000,
        "windowStart": 1798461800000,
        "windowEnd": 1798461900000,
        "overallGoal": "Ship AI CRM tenant 2",
        "summary": "AI CRM progressing",
        "projects": [{
            "lineId": "ai-crm", "name": "AI CRM", "status": "live", "progress": "shipping",
            "changes": [{"kind": "commit", "ref": "abc1234", "summary": "fix"}],
            "risks": [], "suggestions": [suggestion],
        }],
        "openLoops": [],
    }


class SupervisorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="pi-supervisor-")
        self.root = pathlib.Path(self.tmp.name)
        self.srv = SimpleNamespace(
            SUPERVISOR_DIR=self.root / "supervisor",
            SUPERVISOR_CONFIG=self.root / "supervisor.json",
            PORTFOLIO_FILE=self.root / "portfolio.json",
            ZCODE_DIR=self.root / "no-zcode",
        )
        self.srv.PORTFOLIO_FILE.write_text(json.dumps({"lines": [{"id": "ai-crm", "name": "AI CRM"}]}))

    def tearDown(self):
        self.tmp.cleanup()

    def test_prompt_contract_contains_paths_and_version_not_secrets(self):
        prompt = supervisor.build_prompt(
            snapshot_path="/tmp/snap.json",
            incoming_path="/tmp/incoming.json",
            previous_brief_path="/tmp/brief.json",
            prompt_id="p1",
        )
        self.assertIn(supervisor.PROMPT_VERSION, prompt)
        self.assertIn("/tmp/snap.json", prompt)
        self.assertIn("/tmp/incoming.json", prompt)
        self.assertNotIn("APNS_TOKEN", prompt)

    def test_validate_report_requires_evidence_and_allowlisted_refs(self):
        snap = snapshot_fixture()
        ok, err = supervisor.validate_report(report_fixture(), snap)
        self.assertTrue(ok, err)
        ok, err = supervisor.validate_report(report_fixture(missing_evidence=True), snap)
        self.assertFalse(ok)
        self.assertIn("evidence", err)
        bad = report_fixture()
        bad["projects"][0]["suggestions"][0]["evidence"][0]["ref"] = "ghost"
        ok, err = supervisor.validate_report(bad, snap)
        self.assertFalse(ok)
        self.assertIn("unknown", err)

    def test_collect_snapshot_uses_injected_git_and_excludes_secrets(self):
        srv = self.srv
        portfolio = {"lines": [{"id": "ai-crm", "name": "AI CRM", "next": "ship", "blocker": "",
                                "reviewedAt": 1, "derived": {"liveCount": 1, "busyCount": 0,
                                "waitingCount": 0, "lastActivityAt": "2026-12-28T12:00:00Z",
                                "status": "live", "attentionReasons": []},
                                "projects": [{"path": "/p/ai-crm", "name": "ai-crm",
                                              "live": True, "sessionIds": ["sess-1"]}]}]}
        sessions = [{"id": "sess-1", "cwd": "/p/ai-crm", "live": True, "busy": False,
                     "waiting": "", "updatedAt": "2026-12-28T12:00:00Z"}]
        def fake_git(path):
            return {"branch": "main", "dirty": True, "ahead": 1, "behind": 0,
                    "lastCommit": {"sha": "abc1234", "subject": "fix",
                                   "at": "2026-12-28T10:00:00Z"}}
        with mock.patch("api._portfolio", return_value=portfolio), \
             mock.patch("api._sessions", return_value={"sessions": sessions}), \
             mock.patch("api._workbench", return_value={"attention": [], "focus": None, "recent": []}):
            snap = supervisor.collect_snapshot(
                srv, now_ms=1798461900000, git_summary=fake_git)
        self.assertEqual(snap["watchlist"][0]["lineId"], "ai-crm")
        project = snap["projects"][0]
        self.assertTrue(project["git"]["dirty"])
        self.assertEqual(project["ledger"]["next"], "ship")
        self.assertEqual(project["sessions"]["recent"][0]["id"], "sess-1")
        self.assertNotIn("token", json.dumps(snap).lower())

    def _write_fake_zcode(self, root, project_dir="/p/ai-crm", name="ai-crm"):
        cli = root / "zcode"
        (cli / "db").mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(cli / "db" / "db.sqlite")
        try:
            conn.executescript(
                "CREATE TABLE session (id text primary key, slug text, directory text,"
                " owner_project_path text, title text, time_created integer, time_updated integer,"
                " time_deleted integer, last_outcome text, task_type text);"
                "CREATE TABLE message (id text primary key, session_id text, data text, sequence integer);"
                "CREATE TABLE part (id text primary key, message_id text, session_id text, data text, sequence integer);"
            )
            conn.execute(
                "INSERT INTO session VALUES (?,?,?,?,?,?,?,?,?,?)",
                ("sess_zcode_1", "s", project_dir, project_dir, "tenant rollout",
                 1798460000000, 1798461000000, None, "completed", "interactive"),
            )
            conn.execute(
                "INSERT INTO session VALUES (?,?,?,?,?,?,?,?,?,?)",
                ("sess_zcode_other", "s", "/p/other", "/p/other", "other project",
                 1798460000000, 1798461000000, None, "", "interactive"),
            )
            conn.execute(
                "INSERT INTO session VALUES (?,?,?,?,?,?,?,?,?,?)",
                ("sess_zcode_child", "s", project_dir, project_dir, "child task",
                 1798460000000, 1798461200000, None, "completed", "subagent_child"),
            )
            conn.execute("INSERT INTO message VALUES (?,?,?,?)",
                         ("msg_z1", "sess_zcode_1", json.dumps({"role": "assistant"}), 1))
            conn.execute("INSERT INTO part VALUES (?,?,?,?,?)",
                         ("part_z1", "msg_z1", "sess_zcode_1",
                          json.dumps({"type": "text", "text": "second tenant cutover ready"}),
                          1))
            conn.commit()
        finally:
            conn.close()
        memory_dir = cli / "memories" / "projects" / (name + "-1234567890abcdef") / "memory"
        memory_dir.mkdir(parents=True, exist_ok=True)
        (memory_dir / "MEMORY.md").write_text("index\n", encoding="utf-8")
        (memory_dir / "ship-tenant.md").write_text(
            "---\nname: ship-tenant\ndescription: tenant rollout\ntype: project\nupdated: 2026-12-28\n---\n"
            "[Current Memory]\nTenant 2 cutover pending review.\n",
            encoding="utf-8",
        )
        return cli

    def test_collect_snapshot_reads_zcode_sessions_and_memories(self):
        srv = self.srv
        srv.ZCODE_DIR = self._write_fake_zcode(self.root)
        portfolio = {"lines": [{"id": "ai-crm", "name": "AI CRM", "next": "ship", "blocker": "",
                                "reviewedAt": 1, "derived": {"liveCount": 0, "busyCount": 0,
                                "waitingCount": 0, "lastActivityAt": "", "status": "idle",
                                "attentionReasons": []},
                                "projects": [{"path": "/p/ai-crm", "name": "ai-crm",
                                              "live": False, "sessionIds": []}]}]}

        def fake_git(path):
            return {"branch": "main", "dirty": False, "ahead": 0, "behind": 0,
                    "lastCommit": {"sha": "abc1234", "subject": "fix", "at": "2026-12-28T10:00:00Z"}}

        with mock.patch("api._portfolio", return_value=portfolio), \
             mock.patch("api._sessions", return_value={"sessions": []}), \
             mock.patch("api._workbench", return_value={"attention": [], "focus": None, "recent": []}):
            snap = supervisor.collect_snapshot(srv, now_ms=1798461900000, git_summary=fake_git)
        zcode = snap["projects"][0]["zcode"]
        self.assertTrue(zcode["available"])
        self.assertEqual(zcode["sessions"]["total"], 1)
        self.assertEqual(zcode["sessions"]["childCount"], 1)
        self.assertEqual([s["id"] for s in zcode["sessions"]["windowSessions"]],
                         ["sess_zcode_1"])
        recent = zcode["sessions"]["recent"][0]
        self.assertEqual(recent["id"], "sess_zcode_1")
        self.assertEqual(recent["title"], "tenant rollout")
        self.assertIn("second tenant cutover ready", recent["progress"])
        memory = zcode["memories"][0]
        self.assertEqual(memory["name"], "ship-tenant")
        self.assertIn("Tenant 2 cutover pending review", memory["excerpt"])
        refs = supervisor._refs_by_line(snap)["ai-crm"]
        self.assertIn("sess_zcode_1", refs["session"])
        self.assertIn("ship-tenant", refs["memory"])
        # Without a zcode install the project still snapshots cleanly.
        srv.ZCODE_DIR = self.root / "missing-zcode"
        with mock.patch("api._portfolio", return_value=portfolio), \
             mock.patch("api._sessions", return_value={"sessions": []}), \
             mock.patch("api._workbench", return_value={"attention": [], "focus": None, "recent": []}):
            snap_missing = supervisor.collect_snapshot(srv, now_ms=1798461900000, git_summary=fake_git)
        zcode_missing = snap_missing["projects"][0]["zcode"]
        self.assertFalse(zcode_missing["available"])
        self.assertEqual(zcode_missing["sessions"]["recent"], [])
        self.assertEqual(zcode_missing["memories"], [])

    def test_validate_report_rejects_cross_project_zcode_refs(self):
        snap = snapshot_fixture()
        snap["watchlist"].append({"lineId": "ai-shop", "name": "AI Shop", "dirs": []})
        snap["projects"].append({
            "path": "/p/shop", "name": "shop", "lineId": "ai-shop",
            "git": {"branch": "dev", "lastCommit": {"sha": "def5678"}},
            "sessions": {"recent": []}, "ledger": {"next": ""}, "files": ["README.md"],
            "zcode": {"available": False, "dbAvailable": False, "memoriesAvailable": False,
                      "sessions": {"recent": []}, "memories": []},
        })
        bad = report_fixture()
        project = bad["projects"][0]
        project["lineId"] = "ai-shop"
        project["name"] = "AI Shop"
        project["changes"] = [{"kind": "commit", "ref": "def5678", "summary": "x"}]
        project["suggestions"] = [{
            "id": "s1", "title": "t", "rationale": "r", "nextAction": "n",
            "evidence": [{"kind": "memory", "ref": "ship-tenant", "quote": "q"}],
        }]
        ok, err = supervisor.validate_report(bad, snap)
        self.assertFalse(ok)
        self.assertIn("unknown evidence ref", err)

    def test_process_report_rejects_invalid_and_keeps_last_valid(self):
        # No snapshot -> incoming report invalid.
        supervisor.write_json(self.srv, "snapshot.json", snapshot_fixture())
        incoming = supervisor.incoming_path(self.srv, "p1")
        supervisor.write_json_path(incoming, report_fixture())
        self.assertTrue(supervisor.process_incoming(self.srv, "p1"))
        brief = supervisor.brief_payload(self.srv)
        self.assertEqual(brief["state"], "ready")
        self.assertTrue(brief["read"] is False)
        # Invalid report must not replace the valid brief.
        incoming.write_text("{broken", encoding="utf-8")
        self.assertFalse(supervisor.process_incoming(self.srv, "p1"))
        self.assertEqual(supervisor.brief_payload(self.srv)["state"], "ready")
        self.assertIsNotNone(supervisor.brief_payload(self.srv)["report"])

    def test_mark_read_and_missing_states(self):
        self.assertEqual(supervisor.brief_payload(self.srv)["state"], "disabled")
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps({
            "enabled": True, "sessionId": "sup-1", "intervalSeconds": 60,
            "projectCwd": "/p",
        }), encoding="utf-8")
        brief = supervisor.brief_payload(self.srv)
        self.assertEqual(brief["state"], "never")
        supervisor.write_json(self.srv, "snapshot.json", snapshot_fixture())
        incoming = supervisor.incoming_path(self.srv, "p1")
        supervisor.write_json_path(incoming, report_fixture())
        self.assertTrue(supervisor.process_incoming(self.srv, "p1"))
        self.assertFalse(supervisor.brief_payload(self.srv)["read"])
        supervisor.mark_read(self.srv, now_ms=1798462000000)
        self.assertTrue(supervisor.brief_payload(self.srv)["read"])
        # Unavailable state when configured but no live bridge.
        cfg = {"enabled": True, "sessionId": "sup-1", "intervalSeconds": 60, "projectCwd": "/p"}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        out = supervisor.trigger_once(
            self.srv, now_ms=1798462000000, local_hour=12,
            send=lambda sid, prompt: (_ for _ in ()).throw(AssertionError("must not send")),
            port_for=lambda sid: None)
        self.assertFalse(out["triggered"])
        self.assertEqual(out["reason"], "supervisor_unavailable")

    def test_trigger_once_respects_disabled_quiet_busy_and_interval(self):
        cfg = {"enabled": False, "sessionId": "sup-1", "intervalSeconds": 60, "projectCwd": "/p"}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        called = []

        def send(sid, prompt):
            called.append((sid, prompt))
            return {"ok": True}

        snapshot = snapshot_fixture()

        def builder(srv):
            return snapshot
        out = supervisor.trigger_once(self.srv, now_ms=1, local_hour=12, send=send,
                                      port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
                                      snapshot_builder=builder)
        self.assertEqual(out["reason"], "disabled")
        cfg["enabled"] = True
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        out = supervisor.trigger_once(self.srv, now_ms=1, local_hour=12, send=send,
                                      port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
                                      snapshot_builder=builder)
        self.assertTrue(out["triggered"], out)
        self.assertEqual(len(called), 1)
        out = supervisor.trigger_once(self.srv, now_ms=2, local_hour=12, send=send,
                                      port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
                                      snapshot_builder=builder)
        self.assertEqual(out["reason"], "interval")
        out = supervisor.trigger_once(self.srv, now_ms=61001, local_hour=12, send=send,
                                      port_for=lambda sid: 8001, state_for=lambda port: {"idle": False},
                                      snapshot_builder=builder)
        self.assertEqual(out["reason"], "busy")
        out = supervisor.trigger_once(self.srv, now_ms=122001, local_hour=23, send=send,
                                      port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
                                      snapshot_builder=builder)
        self.assertEqual(out["reason"], "quiet")

    def test_trigger_switches_supervisor_model_before_prompt(self):
        cfg = {"enabled": True, "sessionId": "sup-1", "intervalSeconds": 60,
               "projectCwd": "/p", "model": "sushi/qwen4"}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        sent = []

        def send(sid, prompt):
            sent.append(prompt)
            return {"ok": True}

        out = supervisor.trigger_once(
            self.srv, now_ms=10, local_hour=12, send=send,
            port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
            snapshot_builder=lambda _srv: snapshot_fixture())
        self.assertTrue(out["triggered"], out)
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0], "/model sushi/qwen4")
        self.assertIn("supervisor_prompt_v7", sent[1])
        # A failed model switch aborts before sending the analysis prompt.
        cfg["sessionId"] = "sup-1"
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        supervisor.write_json(self.srv, "state.json", {"lastTriggerAt": 0})
        sent.clear()
        out = supervisor.trigger_once(
            self.srv, now_ms=20, local_hour=12,
            send=lambda sid, prompt: {"ok": False, "status": 400},
            port_for=lambda sid: 8001, state_for=lambda port: {"idle": True},
            snapshot_builder=lambda _srv: snapshot_fixture())
        self.assertFalse(out["triggered"])
        self.assertEqual(out["reason"], "supervisor_unavailable")

    def test_validate_report_strict_schema_and_project_scoped_refs(self):
        snap = snapshot_fixture()
        cases = []
        bad = report_fixture()
        del bad["projects"][0]["status"]
        cases.append(bad)
        bad = report_fixture()
        bad["projects"][0]["risks"] = "not a list"
        cases.append(bad)
        bad = report_fixture()
        bad["projects"][0]["extra"] = True
        cases.append(bad)
        bad = report_fixture()
        bad["schemaVersion"] = True
        cases.append(bad)
        bad = report_fixture()
        bad["projects"][0]["suggestions"][0]["title"] = ""
        cases.append(bad)
        bad = report_fixture()
        del bad["projects"][0]["suggestions"][0]["evidence"][0]["quote"]
        cases.append(bad)
        bad = report_fixture()
        bad["generatedAt"] = 1798461900000 + 48 * 60 * 60 * 1000
        cases.append(bad)
        for bad in cases:
            ok, err = supervisor.validate_report(bad, snap)
            self.assertFalse(ok, bad)
            self.assertTrue(err)
        # Evidence for ai-shop cannot cite ai-crm's session.
        snap2 = snapshot_fixture()
        snap2["watchlist"].append({"lineId": "ai-shop", "name": "AI Shop", "dirs": []})
        snap2["projects"].append({
            "path": "/p/shop", "name": "shop", "lineId": "ai-shop",
            "git": {"branch": "dev", "lastCommit": {"sha": "def5678"}},
            "sessions": {"recent": []}, "ledger": {"next": ""}, "files": ["README.md"],
        })
        cross = report_fixture()
        cross["projects"].append({
            "lineId": "ai-shop", "name": "AI Shop", "status": "live", "progress": "",
            "changes": [], "risks": [],
            "suggestions": [{"id": "s9", "title": "t", "rationale": "r", "nextAction": "n",
                             "evidence": [{"kind": "session", "ref": "sess-1", "quote": "q"}]}],
        })
        ok, err = supervisor.validate_report(cross, snap2)
        self.assertFalse(ok)
        self.assertIn("evidence", err)
        dup = report_fixture()
        dup["projects"].append(dict(dup["projects"][0]))
        ok, _err = supervisor.validate_report(dup, snap)
        self.assertFalse(ok)

    def test_validate_report_overall_goal_optional_and_bounded(self):
        snap = snapshot_fixture()
        report = report_fixture()
        ok, err = supervisor.validate_report(report, snap)
        self.assertTrue(ok, err)
        report["overallGoal"] = "g" * 700
        ok, err = supervisor.validate_report(report, snap)
        self.assertFalse(ok)
        self.assertIn("overallGoal", err)
        report["overallGoal"] = "Ship AI CRM tenant 2"
        ok, err = supervisor.validate_report(report, snap)
        self.assertTrue(ok, err)

    def test_process_incoming_rejects_oversize_stale_and_future_reports(self):
        supervisor.write_json(self.srv, "snapshot.json", snapshot_fixture())
        incoming = supervisor.incoming_path(self.srv, "p1")
        cfg = {"enabled": False, "maxReportBytes": 2048}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        big = report_fixture()
        big["summary"] = "x" * 2500
        supervisor.write_json_path(incoming, big)
        self.assertFalse(supervisor.process_incoming(self.srv, "p1"))
        self.assertIn("report_invalid", supervisor.brief_payload(self.srv)["error"])
        supervisor.write_json_path(incoming, report_fixture())
        self.assertTrue(supervisor.process_incoming(self.srv, "p1", now_ms=1798461900000))
        older = report_fixture()
        older["generatedAt"] = 1798461890000
        supervisor.write_json_path(incoming, older)
        self.assertFalse(supervisor.process_incoming(self.srv, "p1", now_ms=1798461900000))
        self.assertEqual(supervisor.brief_payload(self.srv)["report"]["generatedAt"], 1798461900000)
        future = report_fixture()
        future["generatedAt"] = 1798461900000
        supervisor.write_json_path(incoming, future)
        self.assertFalse(supervisor.process_incoming(self.srv, "p1", now_ms=1798461800000))

    def test_poll_once_report_timeout_and_error_state_mapping(self):
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps({
            "enabled": True, "sessionId": "sup-1",
        }), encoding="utf-8")
        supervisor.write_json(self.srv, "state.json", {
            "lastPromptId": "p-old", "pendingSince": 1000, "lastTriggerAt": 1000,
        })
        out = supervisor.poll_once(self.srv, now_ms=1000 + 11 * 60 * 1000)
        self.assertEqual(out, {"polled": "timeout"})
        brief = supervisor.brief_payload(self.srv)
        self.assertEqual(brief["state"], "unavailable")
        self.assertEqual(brief["error"], "report_timeout")
        supervisor.write_json(self.srv, "state.json", {"lastError": "bridge_error"})
        self.assertEqual(supervisor.brief_payload(self.srv)["state"], "unavailable")
        supervisor.write_json(self.srv, "state.json", {"lastError": "report_invalid:x"})
        self.assertEqual(supervisor.brief_payload(self.srv)["state"], "invalid")

    def test_trigger_requires_supervisor_session_in_project_cwd(self):
        cfg = {"enabled": True, "sessionId": "sup-1", "intervalSeconds": 60,
               "projectCwd": "/expected/supervisor"}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        srv = SimpleNamespace(
            SUPERVISOR_DIR=self.root / "supervisor", SUPERVISOR_CONFIG=self.srv.SUPERVISOR_CONFIG,
            PORTFOLIO_FILE=self.srv.PORTFOLIO_FILE,
            bridge_port_for=lambda sid: 8001,
            live_bridges=lambda: {"sup-1": {"port": 8001, "cwd": "/other/project"}},
            live_bridge_is_main=lambda info: True,
            agent_state=lambda port, timeout=1.0: {"idle": True},
        )
        sent = []
        out = supervisor.trigger_once(
            srv, now_ms=1798461900000, local_hour=12,
            send=lambda sid, prompt: sent.append(prompt) or {"ok": True},
            snapshot_builder=lambda _srv: snapshot_fixture())
        self.assertFalse(out["triggered"])
        self.assertEqual(out["reason"], "supervisor_unavailable")
        self.assertEqual(sent, [])
        srv.live_bridges = lambda: {"sup-1": {"port": 8001, "cwd": "/expected/supervisor"}}
        out = supervisor.trigger_once(
            srv, now_ms=1798461900000, local_hour=12,
            send=lambda sid, prompt: sent.append(prompt) or {"ok": True},
            snapshot_builder=lambda _srv: snapshot_fixture())
        self.assertTrue(out["triggered"], out)
        self.assertEqual(len(sent), 1)

    def test_request_manual_run_preflights_and_queues_once(self):
        cfg = {"enabled": True, "sessionId": "sup-1", "intervalSeconds": 60,
               "projectCwd": "/p"}
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps(cfg), encoding="utf-8")
        srv = SimpleNamespace(
            SUPERVISOR_DIR=self.root / "supervisor", SUPERVISOR_CONFIG=self.srv.SUPERVISOR_CONFIG,
            PORTFOLIO_FILE=self.srv.PORTFOLIO_FILE,
            bridge_port_for=lambda sid: 8001,
            live_bridges=lambda: {"sup-1": {"port": 8001, "cwd": "/p"}},
            live_bridge_is_main=lambda info: True,
            agent_state=lambda port, timeout=1.0: {"idle": False},
        )
        self.assertEqual(supervisor.request_manual_run(srv, now_ms=10, spawn=False)["reason"], "busy")
        srv.agent_state = lambda port, timeout=1.0: {"idle": True}
        sent = []
        out = supervisor.request_manual_run(
            srv, now_ms=10, spawn=False, snapshot_builder=lambda _srv: snapshot_fixture(),
            send=lambda sid, prompt: sent.append(prompt) or {"ok": True})
        self.assertTrue(out["accepted"], out)
        self.assertEqual(len(sent), 1)
        out = supervisor.request_manual_run(srv, now_ms=20, spawn=False)
        self.assertEqual(out["reason"], "busy")
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps({"enabled": False}), encoding="utf-8")
        self.assertEqual(supervisor.request_manual_run(srv, spawn=False)["reason"], "disabled")


    def test_collect_snapshot_previous_brief_carries_project_deltas(self):
        srv = self.srv
        supervisor.write_json(srv, "brief.json", {
            "generatedAt": 1798461800000,
            "summary": "prev summary",
            "projects": [{
                "lineId": "ai-crm", "name": "AI CRM", "status": "live",
                "progress": "shipping tenant 2",
                "changes": [{"kind": "commit", "ref": "abc1234", "summary": "fix"}],
                "risks": ["r1", "r2"],
                "suggestions": [{"id": "s1", "title": "ship", "rationale": "why",
                                 "nextAction": "do", "evidence": []}],
            }],
            "openLoops": ["watch core"],
        })
        portfolio = {"lines": [{"id": "ai-crm", "name": "AI CRM", "next": "ship", "blocker": "",
                                "reviewedAt": 1, "projects": [
                                    {"path": "/p/ai-crm", "name": "ai-crm",
                                     "live": True, "sessionIds": ["sess-1"]}]}]}
        sessions = [{"id": "sess-1", "cwd": "/p/ai-crm", "live": True, "busy": False,
                     "waiting": "", "updatedAt": "2026-12-28T12:00:00Z"}]
        def fake_git(path):
            return {"branch": "main", "dirty": False, "ahead": 0, "behind": 0,
                    "lastCommit": {"sha": "abc1234", "subject": "fix",
                                   "at": "2026-12-28T10:00:00Z"}}
        with mock.patch("api._portfolio", return_value=portfolio), \
             mock.patch("api._sessions", return_value={"sessions": sessions}), \
             mock.patch("api._workbench", return_value={"attention": [], "focus": None, "recent": []}):
            snap = supervisor.collect_snapshot(srv, now_ms=1798461900000, git_summary=fake_git)
        prev = snap["previousBrief"]
        self.assertEqual(prev["generatedAt"], 1798461800000)
        item = prev["projects"][0]
        self.assertEqual(item["lineId"], "ai-crm")
        self.assertEqual(item["status"], "live")
        self.assertEqual(item["changeRefs"], ["abc1234"])
        self.assertEqual(item["riskCount"], 2)
        self.assertEqual(prev["openLoops"], ["watch core"])
        # Snapshot must stay bounded: no raw brief fields leak past the delta shape.
        self.assertEqual(set(item), {"lineId", "status", "progress", "changeRefs",
                                     "riskCount", "suggestionTitles"})



class SupervisorArchiveTests(unittest.TestCase):
    """WP4 (CONTROL_PLANE_STEP2_SPEC §7): every successful publish is archived."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="pi-supervisor-archive-")
        self.root = pathlib.Path(self.tmp.name)
        self.srv = SimpleNamespace(
            SUPERVISOR_DIR=self.root / "supervisor",
            SUPERVISOR_CONFIG=self.root / "supervisor.json",
            PORTFOLIO_FILE=self.root / "portfolio.json",
            ZCODE_DIR=self.root / "no-zcode",
            TOKEN_FILE=self.root / "eink" / "token",
        )
        self.srv.PORTFOLIO_FILE.write_text(json.dumps({"lines": [{"id": "ai-crm", "name": "AI CRM"}]}))
        self.srv.SUPERVISOR_CONFIG.write_text(json.dumps({"enabled": True}), encoding="utf-8")
        supervisor.write_json(self.srv, "snapshot.json", snapshot_fixture())

    def tearDown(self):
        self.tmp.cleanup()

    def publish(self, prompt_id, now_ms, generated_at=1798461900000):
        report = report_fixture()
        report["generatedAt"] = generated_at
        supervisor.write_json_path(supervisor.incoming_path(self.srv, prompt_id), report)
        return supervisor.process_incoming(self.srv, prompt_id, now_ms=now_ms)

    def archives(self):
        history = supervisor.history_dir(self.srv)
        return sorted(history.glob("*.json")) if history.is_dir() else []

    def test_publish_archives_the_report_as_0600_and_counts_it(self):
        self.assertEqual(supervisor.brief_payload(self.srv)["historyCount"], 0)
        self.assertTrue(self.publish("prompt-ab12cd34", now_ms=1798461900123))
        stamp = time.strftime("%Y-%m-%dT%H%M%S", time.localtime(1798461900123 / 1000.0))
        files = self.archives()
        self.assertEqual([p.name for p in files],
                         ["%s.1798461900123.promptab.json" % stamp])
        self.assertEqual(json.loads(files[0].read_text(encoding="utf-8")),
                         supervisor.brief_payload(self.srv)["report"])
        self.assertEqual(files[0].stat().st_mode & 0o777, 0o600)
        self.assertEqual(supervisor.brief_payload(self.srv)["historyCount"], 1)

    def test_same_generated_at_publishes_never_overwrite_an_archive(self):
        self.assertTrue(self.publish("prompt-aaaaaaaa", now_ms=1798461900000))
        first = self.archives()[0]
        before = first.read_bytes()
        self.assertTrue(self.publish("prompt-bbbbbbbb", now_ms=1798461900400))
        files = self.archives()
        self.assertEqual(len(files), 2)
        self.assertEqual(first.read_bytes(), before)
        self.assertEqual(supervisor.brief_payload(self.srv)["historyCount"], 2)

    def test_history_keeps_only_the_latest_30(self):
        for index in range(35):
            self.assertTrue(self.publish("prompt-%08d" % index,
                                         now_ms=1798461900000 + index * 1000))
        files = self.archives()
        self.assertEqual(len(files), 30)
        # The newest 30 stay: the first retained archive is the 6th publish (index 5).
        self.assertIn(".%d.prompt" % (1798461900000 + 5 * 1000), files[0].name)
        self.assertIn(".%d.prompt" % (1798461900000 + 34 * 1000), files[-1].name)
        self.assertEqual(supervisor.brief_payload(self.srv)["historyCount"], 30)

    def test_archive_failure_does_not_block_publish_and_is_logged(self):
        (self.srv.SUPERVISOR_DIR / "history").write_text("not a directory", encoding="utf-8")
        self.assertTrue(self.publish("prompt-cccccccc", now_ms=1798461900000))
        self.assertEqual(supervisor.brief_payload(self.srv)["state"], "ready")
        self.assertEqual(supervisor.brief_payload(self.srv)["historyCount"], 0)
        log = (self.srv.TOKEN_FILE.parent / "push.log").read_text(encoding="utf-8")
        self.assertIn('"event":"supervisor_archive_error"', log)
        self.assertNotIn("AI CRM progressing", log)


class SupervisorBrevityTest(unittest.TestCase):
    """Quota + no-change compaction contracts (prompt v6)."""

    def test_validate_report_enforces_length_quotas(self):
        snap = snapshot_fixture()
        ok, _ = supervisor.validate_report(report_fixture(), snap)
        self.assertTrue(ok)

        long_summary = report_fixture()
        long_summary["summary"] = "x" * (supervisor.MAX_SUMMARY + 1)
        ok, err = supervisor.validate_report(long_summary, snap)
        self.assertFalse(ok)
        self.assertIn("summary", err)

        long_progress = report_fixture()
        long_progress["projects"][0]["progress"] = "x" * (supervisor.MAX_PROGRESS + 1)
        ok, err = supervisor.validate_report(long_progress, snap)
        self.assertFalse(ok)
        self.assertIn("progress", err)

        long_rationale = report_fixture()
        long_rationale["projects"][0]["suggestions"][0]["rationale"] = (
            "x" * (supervisor.MAX_RATIONALE + 1))
        ok, err = supervisor.validate_report(long_rationale, snap)
        self.assertFalse(ok)
        self.assertIn("rationale", err)

        long_quote = report_fixture()
        long_quote["projects"][0]["suggestions"][0]["evidence"][0]["quote"] = (
            "x" * (supervisor.MAX_QUOTE + 1))
        ok, err = supervisor.validate_report(long_quote, snap)
        self.assertFalse(ok)
        self.assertIn("quote", err)

    def test_validate_report_caps_suggestions_evidence_and_open_loops(self):
        snap = snapshot_fixture()
        base = report_fixture()
        suggestion = dict(base["projects"][0]["suggestions"][0])
        too_many = report_fixture()
        too_many["projects"][0]["suggestions"] = [
            dict(suggestion, id="s%d" % i)
            for i in range(supervisor.MAX_SUGGESTIONS_PER_PROJECT + 1)]
        ok, err = supervisor.validate_report(too_many, snap)
        self.assertFalse(ok)
        self.assertIn("suggestions", err)

        third_evidence = report_fixture()
        ev = third_evidence["projects"][0]["suggestions"][0]["evidence"][0]
        third_evidence["projects"][0]["suggestions"][0]["evidence"] = [ev, dict(ev), dict(ev)]
        ok, err = supervisor.validate_report(third_evidence, snap)
        self.assertFalse(ok)
        self.assertIn("evidence", err)

        too_many_loops = report_fixture()
        too_many_loops["openLoops"] = ["x"] * (supervisor.MAX_OPEN_LOOPS + 1)
        ok, err = supervisor.validate_report(too_many_loops, snap)
        self.assertFalse(ok)
        self.assertIn("openLoops", err)

        long_loop = report_fixture()
        long_loop["openLoops"] = ["x" * (supervisor.MAX_OPEN_LOOP_CHARS + 1)]
        ok, err = supervisor.validate_report(long_loop, snap)
        self.assertFalse(ok)
        self.assertIn("openLoops", err)

    def test_unchanged_project_is_accepted_with_empty_details(self):
        snap = snapshot_fixture()
        report = report_fixture()
        report["projects"][0]["status"] = "unchanged"
        report["projects"][0]["progress"] = "no change"
        report["projects"][0]["changes"] = []
        report["projects"][0]["risks"] = []
        report["projects"][0]["suggestions"] = []
        ok, err = supervisor.validate_report(report, snap)
        self.assertTrue(ok, err)

    def test_snapshot_previous_brief_carries_project_deltas(self):
        text = supervisor.build_prompt("/s.json", "/i.json", "/b.json", "pid-1")
        self.assertIn("status='unchanged'", text)
        self.assertIn("previousBrief", text)
        self.assertIn("<=" + str(supervisor.MAX_SUMMARY), text.replace("summary MUST be <=", "<=", 1))
        self.assertIn("summary <=300", text)

if __name__ == "__main__":
    unittest.main()
