#!/usr/bin/env python3
"""Deterministic fixture for the native-client machine gates (G1/G2/G3).

Starts a real viewer subprocess (`viewer/server.py`) with a temp HOME, a golden
session JSONL and a fake pi bridge that records every action and exposes
`/__control/*` endpoints for gate scripts. Nothing here talks to the real pi
session or the production viewer files.
"""

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VIEWER = ROOT / "viewer" / "server.py"

TOKEN = "a" * 32
HUB_OWNER_KEY = "fixture-owner-key"


def hub_card(card_id, title, text, options, recommend=None):
    """Open ask card in the real hub's shape (the secret `link` must be dropped by
    the viewer's CardView whitelist)."""
    return {
        "id": card_id, "version": 1, "kind": "ask", "state": "open",
        "title": title, "text": text, "options": options, "recommend": recommend,
        "rule": "e2e", "lane": "", "tags": ["e2e"],
        "createdAt": "2026-12-31T00:00:00Z",
        "decidedAt": None, "closedAt": None, "choice": None, "answer": None,
        "by": None, "link": "https://example.invalid/c/secret",
    }


# Fake-hub state for control-free device UI tests (PI_FIXTURE_AUTOLOOP_BASELINE=1).
# Device tests cannot reset the hub, so each test owns a card: 61 is the scroll anchor
# for the deep-link / open-URL tests, 62 (free text) must stay hidden for the readonly
# test, 63 is answered by the device answer test.
DEVICE_AUTOLOOP_CARDS = [
    hub_card(61, "E2E 试跑：选一个颜色", "蓝色还是绿色？", ["蓝色", "绿色"], recommend=1),
    hub_card(62, "E2E 试跑：补一句说明", "这项需要你写一句说明。", []),
    hub_card(63, "E2E 试跑：选一个方向", "向前还是向后？", ["向前", "向后"], recommend=0),
]
DEVICE_AUTOLOOP_RECENT = [
    dict(hub_card(60, "E2E 已决：旧卡二", "", []), state="closed", by="本人",
         closedAt="2026-12-30T10:00:00Z", result="已处理：旧卡二"),
    dict(hub_card(59, "E2E 已决：旧卡一", "", ["同意", "拒绝"]), state="decided", by="本人",
         choice=0, decidedAt="2026-12-30T09:00:00Z", result="已按「同意」执行"),
]
SID = "01a20000-0000-7000-8000-000000000001"
SID2 = "01a20000-0000-7000-8000-000000000002"
TEMP_SID = "01a20000-0000-7000-8000-000000000003"
CHILD_ROOT_SID = "01a20000-0000-7000-8000-0000000000c1"
CHILD_NESTED_SID = "01a20000-0000-7000-8000-0000000000c2"
CHILD_DIRECT_SID = "01a20000-0000-7000-8000-0000000000c3"
CHILD_SESSION_IDS = [CHILD_ROOT_SID, CHILD_NESTED_SID, CHILD_DIRECT_SID]
HISTORY_SID = "01a20000-0000-7000-8000-0000000000f1"
BRANCHED_SID = "01a20000-0000-7000-8000-0000000000b1"
HISTORY_MESSAGES = 140
TEMP_CWD = "/tmp/pi-native-gate-temp"
# Pre-seeded paired devices for device-management/caps gate tests (no pair needed).
DEVICE_OTHER_TOKEN = "b" * 43
DEVICE_TOGGLE_TOKEN = "c" * 43
DEVICE_READONLY_TOKEN = "d" * 43
DEVICE_BASELINE = [
    {"id": "fixture-other", "name": "Other Device", "token": DEVICE_OTHER_TOKEN,
     "caps": "full", "createdAt": 1700000000000},
    {"id": "fixture-toggle", "name": "Toggle Device", "token": DEVICE_TOGGLE_TOKEN,
     "caps": "full", "createdAt": 1700000001000},
    {"id": "fixture-readonly", "name": "Readonly Device", "token": DEVICE_READONLY_TOKEN,
     "caps": "readonly", "createdAt": 1700000002000},
]
PORTFOLIO_LINES = [
    {"id": "demo-line", "name": "Demo Line", "summary": "Fixture line",
     "stage": "上线中", "next": "完成第二租户上线", "blocker": "",
     "reviewedAt": 1798461900000,
     "dirs": ["demo", "missing-dir"],
     "metrics": [{"label": "租户", "value": "2"}],
     "goals": [
         {"id": "tenant-live", "label": "已上线租户数", "target": 2, "targetMax": None, "unit": "个",
          "direction": "up", "method": {"type": "script", "script": "tenant-live"},
          "verify": "scripts/gates/g_control_cards.py", "risk": "high", "cadenceHours": 24},
         {"id": "signoffs", "label": "已确认租户数", "target": 1, "targetMax": None, "unit": "个",
          "direction": "up", "method": {"type": "manual"},
          "verify": "scripts/gates/g_control_cards.py", "risk": "medium", "cadenceHours": 24},
     ],
     "autoloopRules": ["e2e"]},
    {"id": "alpha-line", "name": "Alpha Line", "summary": "", "stage": "开发中",
     "next": "", "blocker": "盈利模式未定", "reviewedAt": 0, "dirs": ["alpha"]},
]
PNG_B64 = (
    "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"
)
BASE_ROWS = [
    {"type": "session", "id": SID, "cwd": "PLACEHOLDER"},
    {"type": "message", "id": "m1", "timestamp": 1700000001000,
     "message": {"role": "user", "content": [{"type": "text", "text": "Native E2E Session"}]}},
    {"type": "message", "id": "m2", "timestamp": 1700000002000,
     "message": {"role": "assistant", "content": [
         {"type": "thinking", "thinking": "fixture thinking"},
         {"type": "toolCall", "name": "bash", "arguments": {"command": "ls"}},
         {"type": "text", "text": "HelloNativeE2E\n\n```python\nprint(1)\n```"},
         {"type": "image", "data": PNG_B64, "mimeType": "image/png"},
     ]}},
    {"type": "message", "id": "m3", "timestamp": 1700000003000,
     "message": {"role": "toolResult", "toolName": "bash", "isError": False,
                 "content": [{"type": "text", "text": "tool output"}]}},
    {"type": "custom_message", "id": "n1", "timestamp": 1700000004000,
     "customType": "background-task-notification", "display": True,
     "content": "completed fixture build",
     "details": {"status": "completed", "name": "fixture-build", "id": "bg-fixture-1",
                 "exitCode": 0, "startTime": 1700000000000, "endTime": 1700000007000,
                 "outputPath": ".pi/tasks/fixture.output", "command": "echo fixture",
                 "error": "", "secretExtra": "must-not-leak"}},
    {"type": "custom_message", "id": "n2", "timestamp": 1700000005000,
     "customType": "subagent-notify", "display": False,
     "content": "Background task completed: **worker**",
     "details": {"runs": [{"agent": "worker", "status": "completed", "durationMs": 7300,
                          "sessionValue": "must-not-leak", "childRuns": []}],
                 "runId": "run-secret"}},
]


class Fixture:
    def __init__(self, viewer_port: int, bridge_port: int, workdir: Path,
                 bind_host: str = "127.0.0.1", public_host: str = "", apns_port: int = 0,
                 hub_port: int = 0):
        self.viewer_port = viewer_port
        self.bridge_port = bridge_port
        # 8141 keeps clear of G6/G7 viewers (8139) and the G7 bridge (8140)
        self.apns_port = apns_port or (viewer_port + 4)
        self.hub_port = hub_port or (viewer_port + 5)
        self.bind_host = bind_host
        self.public_host = public_host or "127.0.0.1"
        self.home = workdir
        self.projects_root = workdir / "projects"
        self.project_dir = self.projects_root / "demo"
        self.project_dir.mkdir(parents=True, exist_ok=True)
        # Files for the native file-browser tests (kept small and deterministic).
        (self.project_dir / "README.md").write_text("# Demo\n\nfixture file\n")
        (self.project_dir / "notes.txt").write_text("hello notes\n")
        (self.project_dir / "report.md").write_text("# Report\n\nfixture report\n")
        (self.project_dir / "src").mkdir(exist_ok=True)
        (self.project_dir / "src" / "main.py").write_text("print('demo')\n")
        for extra in ("alpha", "zeta"):
            (self.projects_root / extra).mkdir(parents=True, exist_ok=True)
        (workdir / "extra-projects" / "gamma").mkdir(parents=True, exist_ok=True)
        self.eink_dir = workdir / ".pi" / "eink"
        self.eink_dir.mkdir(parents=True, exist_ok=True)
        self.session_path = (workdir / ".pi" / "agent" / "sessions" / "--native-gate--"
                             / (SID + ".jsonl"))
        self.session_path.parent.mkdir(parents=True, exist_ok=True)
        self.session2_path = self.session_path.parent / (SID2 + ".jsonl")
        self.temp_session_path = self.session_path.parent / (TEMP_SID + ".jsonl")
        self.history_session_path = self.session_path.parent / (HISTORY_SID + ".jsonl")
        self.branched_session_path = self.session_path.parent / (BRANCHED_SID + ".jsonl")
        self.subagent_root = workdir / "subagents-root"
        (self.subagent_root / "async-subagent-runs").mkdir(parents=True, exist_ok=True)
        self.lock = threading.RLock()
        self.spawned_bridges = {}
        self.spawned_paths = []
        self.spawn_counter = 0
        self.actions = []
        self.queue = []
        self.pending = None
        self.extra_rows = []
        self.state = self.baseline_state()
        self.apns_requests = []
        self.apns_reply = {"status": 200, "reason": ""}
        self.apns_httpd = None
        self.apns_thread = None
        self.hub_cards = []
        self.hub_recent = []
        self.hub_totals = None
        self.hub_spending = None
        self.hub_requests = []
        self.hub_fail = None
        self.hub_httpd = None
        self.hub_thread = None
        self.viewer_proc = None
        self.httpd = None
        self.thread = None
        self._reset_locked(first=True)

    def baseline_state(self):
        return {
            "idle": True, "ask": [], "bg": [], "pending": False, "queued": 0,
            "liveText": "", "liveTextKind": "", "toolText": "",
            "spawn": True, "image": True, "armed": 0, "uiPrompt": None, "uiDialog": None,
            "protocol": 2,
            "features": ["reload", "suggestPaging", "uiPrompt", "uiAnswer", "uiAnswerLive", "forkAt", "spawn", "image", "multiImage", "queue", "phase", "steer", "trust", "title", "runStartedAt"],
            "phase": "idle", "runStartedAt": None, "compactError": None, "trusted": True,
            "resources": {"tools": 3, "toolsAvailable": 4, "commands": 5, "skills": 1, "prompts": 2},
            "legacyBridge": False, "legacySuggest": False,
            "model": "fixture/model", "thinking": "medium",
            "context": {"tokens": 1200, "window": 100000, "percent": 1.2},
        }


    def write_history_session(self):
        """A main session with 140 messages so clients can exercise paging/auto-load."""
        cwd = str(self.project_dir)
        rows = [{"type": "session", "version": "3", "id": HISTORY_SID, "cwd": cwd}]
        base = 1700000100000
        count = HISTORY_MESSAGES
        pairs = count // 2
        for index in range(1, pairs + 1):
            rows.append({
                "type": "message", "id": "hist-u-%03d" % index, "timestamp": base + index * 2000,
                "message": {"role": "user", "content": [{"type": "text", "text": "history message %03d" % index}]},
            })
            rows.append({
                "type": "message", "id": "hist-a-%03d" % index, "timestamp": base + index * 2000 + 1000,
                "message": {"role": "assistant", "content": [{"type": "text", "text": "history reply %03d" % index}]},
            })
        self.history_session_path.write_text(
            "\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")

    def write_branched_session(self):
        """A tree-shaped session (id/parentId) with an abandoned branch, a branch_summary,
        a compaction entry and the active leaf, for active-branch filtering tests.
        Lives under alpha so the demo project's session list counts stay unchanged."""
        cwd = str(self.projects_root / "alpha")
        rows = [
            {"type": "session", "version": 3, "id": BRANCHED_SID, "cwd": cwd},
            {"type": "message", "id": "br-u1", "parentId": None, "timestamp": 1700000200000,
             "message": {"role": "user", "content": [{"type": "text", "text": "Branch root question"}]}},
            {"type": "message", "id": "br-a1", "parentId": "br-u1", "timestamp": 1700000201000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Common answer"}]}},
            {"type": "message", "id": "br-u2a", "parentId": "br-a1", "timestamp": 1700000202000,
             "message": {"role": "user", "content": [{"type": "text", "text": "Abandoned branch question"}]}},
            {"type": "message", "id": "br-a2a", "parentId": "br-u2a", "timestamp": 1700000203000,
             "message": {"role": "assistant", "content": [{"type": "text", "text": "Abandoned branch reply"}]}},
            {"type": "branch_summary", "id": "br-sum", "parentId": "br-a1", "fromId": "br-a2a",
             "timestamp": 1700000204000,
             "summary": "## Goal\n- explored the abandoned branch\n\n## Key Decisions\n- none"},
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
        self.branched_session_path.write_text(
            "\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")

    def write_child_sessions(self):
        """Workflow/subagent child sessions that must never appear in main lists."""
        cwd = str(self.project_dir)
        rows = [
            {"type": "session", "version": "3", "id": CHILD_ROOT_SID, "cwd": cwd},
            {"type": "session_info", "id": "c1", "name": "native:worker:attempt-1"},
            {"type": "message", "id": "c1-m", "timestamp": 1700000001000,
             "message": {"role": "user", "content": [{"type": "text", "text": "child root"}]}},
        ]
        root_file = self.home / ".pi" / "agent" / "sessions" / ("2026-12-24T00-00-00-000Z_%s.jsonl" % CHILD_ROOT_SID)
        root_file.parent.mkdir(parents=True, exist_ok=True)
        root_file.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
        nested = self.session_path.parent / SID / "worker-run" / "run-0" / "session.jsonl"
        nrows = [
            {"type": "session", "version": "3", "id": CHILD_NESTED_SID, "cwd": cwd},
            {"type": "session_info", "id": "c2", "name": "worker"},
            {"type": "message", "id": "c2-m", "timestamp": 1700000002000,
             "message": {"role": "user", "content": [{"type": "text", "text": "child nested"}]}},
        ]
        nested.parent.mkdir(parents=True, exist_ok=True)
        nested.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in nrows) + "\n")
        direct = self.session_path.parent / (CHILD_DIRECT_SID + ".jsonl")
        drows = [
            {"type": "session", "version": "3", "id": CHILD_DIRECT_SID, "cwd": cwd,
             "parentSession": str(self.session_path)},
            {"type": "session_info", "id": "c3", "name": "reviewer"},
            {"type": "message", "id": "c3-m", "timestamp": 1700000003000,
             "message": {"role": "user", "content": [{"type": "text", "text": "child direct"}]}},
        ]
        direct.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in drows) + "\n")
        # Worktree-like directories under the project root must not be listed.
        for name in ("demo-wt", "demo-worktrees", "demo-worktree-copy"):
            wdir = self.project_dir.parent / name
            wdir.mkdir(parents=True, exist_ok=True)
            if name == "demo-wt":
                (wdir / ".git").write_text("gitdir: %s\n" % (self.project_dir / ".git" / "worktrees" / name))
            (wdir / "README.md").write_text("worktree fixture\n")

    def write_bridges(self):
        now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        data = {
            SID: {"port": self.bridge_port, "pid": os.getpid(), "cwd": str(self.project_dir),
                  "sessionFile": str(self.session_path), "updatedAt": now},
            SID2: {"port": self.bridge_port, "pid": os.getpid(), "cwd": str(self.project_dir),
                   "sessionFile": str(self.session2_path), "updatedAt": now},
            TEMP_SID: {"port": self.bridge_port, "pid": os.getpid(), "cwd": TEMP_CWD,
                       "sessionFile": str(self.temp_session_path), "updatedAt": now},
        }
        with self.lock:
            data.update(self.spawned_bridges)
        (self.eink_dir / "bridges.json").write_text(json.dumps(data, ensure_ascii=False))

    def spawn_session(self, directory: str) -> str:
        """Simulate `/act/new`: a fresh main session appears in `directory`."""
        with self.lock:
            self.spawn_counter += 1
            sid = "01a20000-0000-7000-8000-0000000001%02x" % self.spawn_counter
            path = self.session_path.parent / (sid + ".jsonl")
            rows = [
                {"type": "session", "version": "3", "id": sid, "cwd": directory},
            ]
            path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
            now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            self.spawned_bridges[sid] = {
                "port": self.bridge_port, "pid": os.getpid(), "cwd": directory,
                "sessionFile": str(path), "updatedAt": now,
            }
            self.spawned_paths.append(path)
        self.write_bridges()
        return sid

    def write_session_rows(self, rows):
        self.session_path.write_text(
            "\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")

    def write_main_session(self):
        rows = []
        source = self.replace_rows if isinstance(self.replace_rows, list) else BASE_ROWS
        if not any(isinstance(r, dict) and r.get("type") == "session" for r in source):
            rows.append({"type": "session", "id": SID, "cwd": str(self.project_dir)})
        for row in source:
            copy = json.loads(json.dumps(row))
            if copy.get("type") == "session":
                copy["cwd"] = str(self.project_dir)
                copy.setdefault("id", SID)
            rows.append(copy)
        for row in self.extra_rows:
            if isinstance(row, dict):
                rows.append(json.loads(json.dumps(row)))
        self.write_session_rows(rows)

    def _reset_locked(self, first=False):
        self.actions = []
        self.queue = []
        self.pending = None
        self.apns_requests = []
        self.apns_reply = {"status": 200, "reason": ""}
        self.hub_cards = []
        self.hub_recent = []
        self.hub_totals = None
        self.hub_spending = None
        self.hub_requests = []
        self.hub_fail = None
        for leftover in (self.eink_dir / "push-sent.json",
                         self.eink_dir / "autoloop-notified.json"):
            try:
                leftover.unlink()
            except FileNotFoundError:
                pass
        self.spawned_bridges = {}
        for spawned_path in self.spawned_paths:
            try:
                spawned_path.unlink()
            except FileNotFoundError:
                pass
        self.spawned_paths = []
        self.spawn_counter = 0
        self.state = self.baseline_state()
        pending_file = self.eink_dir / "pending.json"
        try:
            pending_file.unlink()
        except FileNotFoundError:
            pass
        self.extra_rows = []
        self.replace_rows = None
        runs_dir = self.subagent_root / "async-subagent-runs"
        shutil.rmtree(runs_dir, ignore_errors=True)
        runs_dir.mkdir(parents=True, exist_ok=True)
        self.write_main_session()
        devices_file = self.eink_dir / "devices.json"
        devices_file.write_text(json.dumps({"devices": DEVICE_BASELINE}, ensure_ascii=False, indent=2))
        try:
            os.chmod(devices_file, 0o600)
        except OSError:
            pass
        now_ms = int(time.time() * 1000)
        fixture_lines = [dict(line) for line in PORTFOLIO_LINES]
        fixture_lines[0]["reviewedAt"] = now_ms - 3600_000
        portfolio_file = self.eink_dir / "portfolio.json"
        portfolio_file.write_text(
            json.dumps({"lines": fixture_lines}, ensure_ascii=False, indent=2))
        # Goal values start empty on every reset. Script evaluation is off by default
        # (spec §4.0 WP1b): the fixture script is placed where the contract expects it
        # (`goals-scripts/<lineId>/<script>`, owner-only root) and runs only once G1
        # writes `goals.json` with `scriptEvaluation: true`.
        for stale_state in self.eink_dir.glob("goals-state.json*"):
            stale_state.unlink()
        (self.eink_dir / "goals.json").unlink(missing_ok=True)
        scripts_root = self.eink_dir / "goals-scripts"
        scripts_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        scripts_root.chmod(0o700)
        script_dir = scripts_root / "demo-line"
        script_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        # `$HOME` is the line directory: the counter lets G1 prove the script ran
        # exactly once and only while the switches were on.
        (script_dir / "tenant-live").write_text(
            "#!/bin/bash\necho x >> \"$HOME/runs\"\n"
            "printf '%s\\n' '{\"current\": 2, \"detail\": \"fixture\"}'\n",
            encoding="utf-8")
        supervisor_dir = self.eink_dir / "supervisor"
        shutil.rmtree(supervisor_dir, ignore_errors=True)
        supervisor_dir.mkdir(parents=True, exist_ok=True)
        (self.eink_dir / "supervisor.json").write_text(json.dumps({
            "enabled": False, "sessionId": "", "intervalSeconds": 86400,
            "projectCwd": str(self.project_dir),
        }, ensure_ascii=False, indent=2))
        (supervisor_dir / "state.json").write_text("{}")
        brief_ms = now_ms - 3600_000
        (supervisor_dir / "brief.json").write_text(json.dumps({
            "schemaVersion": 1,
            "generatedAt": brief_ms,
            "windowStart": brief_ms - 86400000,
            "windowEnd": brief_ms,
            "overallGoal": "Fixture overall goal: ship every demo line",
            "summary": "Fixture supervisor summary",
            "projects": [{
                "lineId": "demo-line", "name": "Demo Line", "status": "live",
                "progress": "Tenant rollout in progress",
                "changes": [{"kind": "commit", "ref": "abc1234", "summary": "fixture commit"}],
                "risks": ["fixture risk"],
                "suggestions": [{
                    "id": "s1", "title": "Finish tenant rollout",
                    "rationale": "fixture rationale", "nextAction": "Complete second tenant",
                    "evidence": [{"kind": "ledger", "ref": "demo-line", "quote": "完成第二租户上线"}],
                }],
            }],
            "openLoops": ["Fixture open loop"],
        }, ensure_ascii=False, indent=2))
        for extra_sid, title in ((SID2, "Second Demo Session"), (TEMP_SID, "Temp Session")):
            extra_rows = [
                {"type": "session", "id": extra_sid,
                 "cwd": TEMP_CWD if extra_sid == TEMP_SID else str(self.project_dir)},
                {"type": "message", "id": extra_sid + "-m1", "timestamp": 1700000001000,
                 "message": {"role": "user", "content": [{"type": "text", "text": title}]}},
            ]
            target = self.temp_session_path if extra_sid == TEMP_SID else self.session2_path
            target.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in extra_rows) + "\n")
        self.write_bridges()
        self.write_child_sessions()
        self.write_history_session()
        self.write_branched_session()
        if not first:
            time.sleep(0.02)
            os.utime(self.session_path, None)

    def reset(self):
        with self.lock:
            self._reset_locked()

    def append_message(self, role: str, text: str, message_id: str = ""):
        with self.lock:
            seq = len(self.actions) + int(time.time() * 1000) % 100000
            mid = message_id or ("appended-%s" % seq)
            row = {
                "type": "message", "id": mid,
                "timestamp": int(time.time() * 1000),
                "message": {"role": role or "assistant",
                            "content": [{"type": "text", "text": text}]},
            }
            with self.session_path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")
            return mid

    def set_state(self, patch: dict):
        with self.lock:
            for key in ("idle", "pending", "queued", "liveText", "liveTextKind", "toolText",
                        "model", "thinking", "spawn", "image",
                        "armed", "context", "legacySuggest", "legacyBridge",
                        "phase", "runStartedAt", "compactError", "trusted", "resources"):
                if key in patch:
                    self.state[key] = patch[key]
            if "ask" in patch:
                self.state["ask"] = patch["ask"] if isinstance(patch["ask"], list) else []
            if "bg" in patch:
                self.state["bg"] = patch["bg"] if isinstance(patch["bg"], list) else []
            if "queue" in patch:
                self.queue = patch["queue"] if isinstance(patch["queue"], list) else []
                self.state["queued"] = len(self.queue)
            if "uiPrompt" in patch:
                prompt = patch["uiPrompt"]
                self.state["uiPrompt"] = prompt if isinstance(prompt, dict) else None
            if "uiDialog" in patch:
                dialog = patch["uiDialog"]
                self.state["uiDialog"] = dialog if isinstance(dialog, dict) else None
            if "replaceRows" in patch:
                rows = patch["replaceRows"]
                self.replace_rows = rows if isinstance(rows, list) else None
                self.write_main_session()
            if "sessionRows" in patch:
                rows = patch["sessionRows"]
                self.extra_rows = rows if isinstance(rows, list) else []
                self.write_main_session()
            if "approval" in patch:
                approval = patch["approval"]
                pending_file = self.eink_dir / "pending.json"
                if isinstance(approval, dict):
                    self.pending = approval
                    pending_file.write_text(json.dumps({
                        "id": str(approval.get("id") or "appr-1"),
                        "pid": os.getpid(),
                        "command": str(approval.get("command") or ""),
                        "reason": str(approval.get("reason") or ""),
                        "at": int(time.time() * 1000),
                        "timeoutMs": int(approval.get("timeoutMs") or 120000),
                    }, ensure_ascii=False))
                else:
                    self.pending = None
                    try:
                        pending_file.unlink()
                    except FileNotFoundError:
                        pass
            self.write_bridges()

    def record_action(self, action: str, form: dict, raw_body: str):
        with self.lock:
            self.actions.append({
                "action": action, "fields": form, "raw": raw_body,
                "at": int(time.time() * 1000),
            })

    def pop_actions(self):
        with self.lock:
            out = list(self.actions)
            self.actions = []
            return out

    def handle_bridge(self, handler: BaseHTTPRequestHandler):
        parsed = urllib.parse.urlsplit(handler.path)
        path = parsed.path
        q = urllib.parse.parse_qs(parsed.query)
        if path == "/state":
            with self.lock:
                body = dict(self.state)
                body["queued"] = len(self.queue) if self.queue else body.get("queued", 0)
                if body.get("legacyBridge"):
                    body.pop("protocol", None)
                    body.pop("features", None)
            return handler_reply(handler, 200, body)
        if path == "/queue":
            with self.lock:
                items = list(self.queue)
            return handler_reply(handler, 200, {"items": items, "pending": False, "armed": False})
        if path == "/suggest":
            query = (q.get("q") or [""])[0]
            low = query.lower()
            if low.startswith("/skill"):
                try:
                    offset = max(0, int((q.get("offset") or ["0"])[0]))
                except ValueError:
                    offset = 0
                try:
                    limit = min(50, max(1, int((q.get("limit") or ["20"])[0])))
                except ValueError:
                    limit = 20
                term = low[len("/skill:"):].strip() if low.startswith("/skill:") else ""
                if low.strip() not in ("/skill", "/skill:") and not low.startswith("/skill:"):
                    return handler_reply(handler, 200, {"items": [], "total": 0, "offset": offset, "limit": limit, "hasMore": False})
                catalog = [
                    ("brainstorming", "Refine a feature idea into an approved design"),
                    ("code-reviewer", "Review code changes for bugs and risk"),
                    ("frontend-design", "Shape a distinctive product UI direction"),
                ]
                hits = [(name, desc) for name, desc in catalog
                        if not term or term in name.lower() or term in desc.lower()]
                total = len(hits)
                start = min(offset, total)
                page = hits[start:start + limit]
                items = [{
                    "text": "/skill:" + name,
                    "desc": desc,
                    "current": False,
                    "group": "skill",
                } for name, desc in page]
                return handler_reply(handler, 200, {
                    "items": items, "total": total, "offset": start,
                    "limit": limit, "hasMore": start + len(page) < total,
                })
            if low.startswith("/model "):
                try:
                    offset = max(0, int((q.get("offset") or ["0"])[0]))
                except ValueError:
                    offset = 0
                try:
                    limit = min(50, max(1, int((q.get("limit") or ["20"])[0])))
                except ValueError:
                    limit = 20
                arg = query[len("/model "):].strip().lower()
                with self.lock:
                    current_model = str(self.state.get("model") or "fixture/model")
                models = ["fixture/model", "fixture/other-model"] + [
                    "fixture/model-%02d" % i for i in range(3, 26)
                ]
                if arg and any(m.lower() == arg for m in models):
                    return handler_reply(handler, 200, {
                        "items": [], "total": 0, "offset": offset, "limit": limit, "hasMore": False,
                    })
                hits = [m for m in models if not arg or arg in m.lower()]
                if current_model in hits:
                    hits = [current_model] + [m for m in hits if m != current_model]
                total = len(hits)
                with self.lock:
                    legacy = bool(self.state.get("legacySuggest"))
                if legacy:
                    page = hits[:20]
                    items = [{
                        "text": "/model " + model,
                        "desc": ("当前 · fixture" if model == current_model else "fixture"),
                        "current": model == current_model,
                        "group": "model",
                    } for model in page]
                    if total > len(page):
                        items.append({
                            "text": "",
                            "desc": "…还有 %d 个（直接发 /model 看全部）" % (total - len(page)),
                            "current": False,
                        })
                    return handler_reply(handler, 200, {"items": items})
                start = min(offset, total)
                page = hits[start:start + limit]
                items = [{
                    "text": "/model " + model,
                    "desc": ("当前 · fixture" if model == current_model else "fixture"),
                    "current": model == current_model,
                    "group": "model",
                } for model in page]
                has_more = start + len(page) < total
                if has_more:
                    items.append({
                        "text": "",
                        "desc": "…还有 %d 个（直接发 /model 看全部）" % (total - start - len(page)),
                        "current": False,
                    })
                return handler_reply(handler, 200, {
                    "items": items, "total": total, "offset": start,
                    "limit": limit, "hasMore": has_more,
                })
            if low == "/":
                items = [
                    {"text": "/model", "desc": "pick model", "current": False, "group": "builtin"},
                    {"text": "/review", "desc": "Review the diff", "current": False, "group": "prompt"},
                    {"text": "/skill:triage", "desc": "Triage a bug", "current": False, "group": "skill"},
                ]
                return handler_reply(handler, 200, {"items": items})
            if low.startswith("/reload"):
                items = [{"text": "/reload", "desc": "reload extensions", "current": False, "group": "builtin"}]
                return handler_reply(handler, 200, {"items": items})
            if low.startswith("/mo"):
                items = [{"text": "/model", "desc": "fixture model command", "current": False, "group": "builtin"}]
                return handler_reply(handler, 200, {"items": items})
            return handler_reply(handler, 200, {"items": []})
        if path == "/bglog":
            return handler_reply(handler, 200, {"ok": True, "id": (q.get("id") or [""])[0],
                                                "text": "fixture bg log"})
        if path.startswith("/act/"):
            action = path[5:]
            length = int(handler.headers.get("Content-Length") or 0)
            raw = handler.rfile.read(length).decode("utf-8", "replace") if length else ""
            pairs = urllib.parse.parse_qs(raw, keep_blank_values=True)
            form = {k: (v[0] if len(v) == 1 else v) for k, v in pairs.items()}
            self.record_action(action, form, raw)
            if action == "new":
                directory = str(form.get("dir") or "").strip()
                if not directory or not os.path.isdir(directory):
                    return handler_reply(handler, 400, {"ok": False, "msg": "new_dir_refused"})
                self.spawn_session(directory)
                return handler_reply(handler, 200, {"ok": True, "msg": "new_spawning"})
            if action == "say":
                text = form.get("text", "")
                if text.strip() == "/reload":
                    with self.lock:
                        self.state["legacySuggest"] = False
                        self.state["legacyBridge"] = False
                    return handler_reply(handler, 200, {"ok": True, "msg": "正在重载扩展与配置"})
                if text.strip().startswith("/model "):
                    model = text.strip()[len("/model "):].strip()
                    with self.lock:
                        self.state["model"] = model
                    return handler_reply(handler, 200, {"ok": True, "msg": "已切换到 " + model})
                stripped = text.strip()
                if stripped == "/thinking" or stripped.startswith("/thinking "):
                    level = stripped[len("/thinking"):].strip().lower()
                    levels = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
                    if not level:
                        with self.lock:
                            cur = str(self.state.get("thinking") or "medium")
                        return handler_reply(handler, 200,
                                             {"ok": True, "msg": "当前思考强度 " + cur})
                    if level not in levels:
                        return handler_reply(handler, 400,
                                             {"ok": False, "msg": "不支持的思考强度：" + level})
                    with self.lock:
                        self.state["thinking"] = level
                    return handler_reply(handler, 200,
                                         {"ok": True, "msg": "思考强度已切为 " + level})
                if not text.strip():
                    text = "[image]"
                if str(form.get("deliverAs") or "").lower() == "steer":
                    return handler_reply(handler, 200,
                                         {"ok": True, "msg": "已插话，将在当前回合结束后送达"})
                self.append_message("user", text)
                return handler_reply(handler, 200, {"ok": True, "msg": "发送成功"})
            if action == "title":
                title = " ".join(str(form.get("title") or "").split())[:120]
                row = {"type": "session_info", "id": "fixture-title",
                       "timestamp": int(time.time() * 1000), "name": title}
                with self.lock:
                    with self.session_path.open("a", encoding="utf-8") as fh:
                        fh.write(json.dumps(row, ensure_ascii=False) + "\n")
                return handler_reply(handler, 200, {
                    "ok": True, "msg": "已重命名" if title else "已清除自定义标题"})
            if action == "fork":
                entry_id = str(form.get("entryId") or "").strip()
                if not entry_id:
                    return handler_reply(handler, 400, {"ok": False, "msg": "entryId required"})
                position = str(form.get("position") or "at").strip().lower()
                if position not in ("at", "before"):
                    return handler_reply(handler, 400, {"ok": False, "msg": "position must be at or before"})
                return handler_reply(handler, 200, {
                    "ok": True, "msg": "已在新分叉打开",
                    "sessionId": "01a2f0f0-0000-7000-8000-0000000000f0",
                })
            if action == "uianswer":
                with self.lock:
                    dialog = self.state.get("uiDialog")
                    if not isinstance(dialog, dict) or form.get("id") != dialog.get("id"):
                        return handler_reply(handler, 409, {"ok": False, "msg": "该对话框已不在等待回复"})
                    self.state["uiDialog"] = None
                    if form.get("cancel") == "1":
                        result = {"cancel": True}
                    else:
                        result = {"value": form.get("value", "")}
                return handler_reply(handler, 200, {"ok": True, "msg": "已回复", "result": result})
            if action == "answer":
                with self.lock:
                    self.state["ask"] = []
                return handler_reply(handler, 200, {"ok": True, "msg": "已提交选择"})
            if action == "approve":
                self.set_state({"approval": None})
                return handler_reply(handler, 200, {"ok": True, "msg": "已允许"})
            if action == "deny":
                self.set_state({"approval": None})
                return handler_reply(handler, 200, {"ok": True, "msg": "已拒绝"})
            if action in ("stop", "continue", "review", "execute", "status"):
                return handler_reply(handler, 200, {"ok": True, "msg": "已处理"})
            if action == "qadd":
                with self.lock:
                    ident = max([int(i.get("i", 0)) for i in self.queue] + [0]) + 1
                    self.queue.append({"i": ident, "text": form.get("text", ""),
                                       "at": int(time.time() * 1000)})
                    self.state["queued"] = len(self.queue)
                return handler_reply(handler, 200, {"ok": True, "msg": "已排队"})
            if action == "qdel":
                with self.lock:
                    ident = int(form.get("i", "0") or 0)
                    self.queue = [i for i in self.queue if int(i.get("i", 0)) != ident]
                    self.state["queued"] = len(self.queue)
                return handler_reply(handler, 200, {"ok": True, "msg": "已删除"})
            if action == "qclear":
                with self.lock:
                    self.queue = []
                    self.state["queued"] = 0
                return handler_reply(handler, 200, {"ok": True, "msg": "已清空"})
            if action == "qrun":
                return handler_reply(handler, 200, {"ok": True, "msg": "开始投递"})
            if action == "qmove":
                return handler_reply(handler, 200, {"ok": True, "msg": "已移动"})
            if action == "qedit":
                return handler_reply(handler, 200, {"ok": True, "msg": "已修改"})
            if action == "bgkill":
                return handler_reply(handler, 200, {"ok": True, "msg": "已停止"})
            return handler_reply(handler, 404, {"ok": False, "msg": "unknown action"})
        if path == "/__control/apns":
            if handler.command == "DELETE":
                with self.lock:
                    self.apns_requests = []
                return handler_reply(handler, 200, {"ok": True})
            with self.lock:
                return handler_reply(handler, 200, {
                    "requests": list(self.apns_requests),
                    "reply": dict(self.apns_reply),
                })
        if path == "/__control/apns/reply" and handler.command == "POST":
            body = read_json(handler)
            with self.lock:
                self.apns_reply = {
                    "status": int(body.get("status") or 200),
                    "reason": str(body.get("reason") or ""),
                }
            return handler_reply(handler, 200, {"ok": True, "reply": dict(self.apns_reply)})
        if path == "/__control/reset":
            self.reset()
            return handler_reply(handler, 200, {"ok": True})
        if path == "/__control/autoloop" and handler.command == "POST":
            body = read_json(handler)
            with self.lock:
                if isinstance(body.get("cards"), list):
                    self.hub_cards = [dict(c) for c in body["cards"]]
                if isinstance(body.get("recent"), list):
                    self.hub_recent = [dict(c) for c in body["recent"]]
                if "totals" in body:
                    self.hub_totals = body["totals"]
                if "spending" in body:
                    self.hub_spending = body["spending"]
                if "fail" in body:
                    # "auth": every owner call answers 401 (viewer -> hub_auth_failed).
                    self.hub_fail = body["fail"] or None
            return handler_reply(handler, 200, {"ok": True})
        if path == "/__control/autoloop/requests":
            with self.lock:
                return handler_reply(handler, 200, {"requests": list(self.hub_requests)})
        if path == "/__control/actions":
            if handler.command == "GET":
                return handler_reply(handler, 200, {"actions": self.pop_actions()})
            if handler.command == "DELETE":
                self.pop_actions()
                return handler_reply(handler, 200, {"ok": True})
        if path == "/__control/state":
            with self.lock:
                return handler_reply(handler, 200, {
                    "ok": True, "state": dict(self.state), "queue": list(self.queue),
                    "sessionFile": str(self.session_path), "sessionId": SID,
                })
        if path == "/__control/append" and handler.command == "POST":
            body = read_json(handler)
            mid = self.append_message(str(body.get("role") or "assistant"),
                                      str(body.get("text") or ""),
                                      str(body.get("id") or ""))
            return handler_reply(handler, 200, {"ok": True, "id": mid})
        if path == "/__control/set" and handler.command == "POST":
            body = read_json(handler)
            self.set_state(body)
            return handler_reply(handler, 200, {"ok": True})
        if path == "/__control/subagent" and handler.command == "POST":
            body = read_json(handler)
            if body.get("clear") is True:
                shutil.rmtree(self.subagent_root / "async-subagent-runs", ignore_errors=True)
                (self.subagent_root / "async-subagent-runs").mkdir(parents=True, exist_ok=True)
                return handler_reply(handler, 200, {"ok": True})
            rid = str(body.get("runId") or "run-subagent-fixture").strip()
            if not rid or rid != os.path.basename(rid) or rid in (".", ".."):
                return handler_reply(handler, 400, {"ok": False, "error": "invalid runId"})
            now_ms = int(time.time() * 1000)
            child = self.session_path.parent / rid / "run-0" / "session.jsonl"
            child.parent.mkdir(parents=True, exist_ok=True)
            rows = body.get("rows")
            if isinstance(rows, list):
                rows_out = [{"type": "session", "id": "child-" + rid, "cwd": str(self.project_dir)}] + rows
                child.write_text(
                    "\n".join(json.dumps(r, ensure_ascii=False) for r in rows_out) + "\n")
            elif not child.exists():
                child.write_text(json.dumps({
                    "type": "session", "id": "child-" + rid, "cwd": str(self.project_dir),
                }) + "\n")
            state = str(body.get("state") or "running")
            active = state in ("running", "queued", "pending", "starting")
            run_dir = self.subagent_root / "async-subagent-runs" / rid
            run_dir.mkdir(parents=True, exist_ok=True)
            status = {
                "runId": rid,
                "sessionId": os.path.realpath(str(self.session_path)),
                "state": state,
                "mode": "single",
                "startedAt": now_ms - 12000,
                "lastUpdate": now_ms,
                "currentStep": 0,
                "chainStepCount": 1,
                "steps": [{
                    "agent": str(body.get("agent") or "worker"),
                    "label": str(body.get("label") or "Fixture subagent task"),
                    "sessionName": str(body.get("sessionName") or "worker: Fixture subagent task"),
                    "sessionFile": str(child),
                    "status": "running" if active else "completed",
                    "recentTools": [{"tool": "bash", "args": "pytest -q"}],
                }],
                "totalTokens": {"total": 1200},
                "totalCost": {"costUsd": 0.01},
                "turnCount": 3,
                "toolCount": 5,
            }
            if not active:
                status["endedAt"] = now_ms
            (run_dir / "status.json").write_text(json.dumps(status, ensure_ascii=False))
            return handler_reply(handler, 200, {"ok": True, "runId": rid,
                                                "sessionFile": str(child)})
        if path == "/__control/subagent/append" and handler.command == "POST":
            body = read_json(handler)
            rid = str(body.get("runId") or "run-subagent-fixture").strip()
            if not rid or rid != os.path.basename(rid) or rid in (".", ".."):
                return handler_reply(handler, 400, {"ok": False, "error": "invalid runId"})
            child = self.session_path.parent / rid / "run-0" / "session.jsonl"
            rows = body.get("rows")
            if not isinstance(rows, list) or not rows:
                return handler_reply(handler, 400, {"ok": False, "error": "rows required"})
            child.parent.mkdir(parents=True, exist_ok=True)
            if not child.exists():
                child.write_text(json.dumps({
                    "type": "session", "id": "child-" + rid, "cwd": str(self.project_dir),
                }) + "\n")
            with child.open("a") as fh:
                for row in rows:
                    fh.write(json.dumps(row, ensure_ascii=False) + "\n")
            return handler_reply(handler, 200, {"ok": True, "runId": rid,
                                                "sessionFile": str(child)})
        if path == "/__control/supervisor" and handler.command == "POST":
            body = read_json(handler)
            sup_dir = self.eink_dir / "supervisor"
            with self.lock:
                sup_dir.mkdir(parents=True, exist_ok=True)
                if "config" in body:
                    cfg = body.get("config")
                    cfg_path = self.eink_dir / "supervisor.json"
                    if cfg is None:
                        try:
                            cfg_path.unlink()
                        except FileNotFoundError:
                            pass
                    else:
                        cfg_path.write_text(json.dumps(cfg, ensure_ascii=False, indent=2),
                                            encoding="utf-8")
                if "brief" in body:
                    brief = body.get("brief")
                    brief_path = sup_dir / "brief.json"
                    if brief is None:
                        try:
                            brief_path.unlink()
                        except FileNotFoundError:
                            pass
                    else:
                        brief_path.write_text(json.dumps(brief, ensure_ascii=False, indent=2),
                                              encoding="utf-8")
                if "state" in body:
                    state = body.get("state")
                    state_path = sup_dir / "state.json"
                    if state is None:
                        try:
                            state_path.unlink()
                        except FileNotFoundError:
                            pass
                    else:
                        state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2),
                                              encoding="utf-8")
            return handler_reply(handler, 200, {"ok": True})
        if path == "/__control/supervisor/publish" and handler.command == "POST":
            # Plant a finished report the way the pi extension does (incoming file +
            # state pointer) by re-stamping the seeded brief; the viewer's watcher
            # publishes and archives it on its next poll. The snapshot is the one
            # the trigger would have written: it vouches for the brief's refs.
            sup_dir = self.eink_dir / "supervisor"
            brief_path = sup_dir / "brief.json"
            with self.lock:
                try:
                    brief = json.loads(brief_path.read_text(encoding="utf-8"))
                except (OSError, ValueError):
                    brief = None
                if not isinstance(brief, dict):
                    return handler_reply(handler, 409, {"ok": False, "error": "no brief seeded"})
                prompt_id = "publish-%d" % int(time.time() * 1000)
                brief["generatedAt"] = int(time.time() * 1000) - 60_000
                state_path = sup_dir / "state.json"
                try:
                    state = json.loads(state_path.read_text(encoding="utf-8") or "{}")
                except (OSError, ValueError):
                    state = {}
                state["lastPromptId"] = prompt_id
                state_path.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")
                (sup_dir / "snapshot.json").write_text(json.dumps({
                    "generatedAt": brief["generatedAt"], "watchlist": [],
                    "projects": [{"lineId": "demo-line", "name": "Demo Line",
                                  "git": {"lastCommit": {"sha": "abc1234"}, "branch": "fixture"},
                                  "sessions": {}}],
                }), encoding="utf-8")
                (sup_dir / ("incoming-%s.json" % prompt_id)).write_text(
                    json.dumps(brief, ensure_ascii=False), encoding="utf-8")
            return handler_reply(handler, 200, {"ok": True, "promptId": prompt_id})
        if path == "/__control/queue/run" and handler.command == "POST":
            with self.lock:
                items = list(self.queue)
                self.queue = []
                self.state["queued"] = 0
            for item in items:
                self.append_message("user", str(item.get("text") or ""))
            return handler_reply(handler, 200, {"ok": True, "delivered": len(items)})
        return handler_reply(handler, 404, {"error": "not found"})

    def handle_hub(self, handler: BaseHTTPRequestHandler):
        """Fake agent-autoloop hub: /healthz + owner-authenticated /v1/state and
        /v1/cards/<id>/answer|resolve. Records every request for gate assertions."""
        path = handler.path.split("?", 1)[0]
        length = int(handler.headers.get("Content-Length") or 0)
        raw = handler.rfile.read(length) if length else b""
        auth = handler.headers.get("Authorization", "")
        with self.lock:
            self.hub_requests.append({
                "method": handler.command, "path": path,
                "body": raw.decode("utf-8", "replace"), "authorization": auth,
            })
        if path == "/healthz":
            return handler_reply(handler, 200, {"ok": True, "commit": "fixture"})
        if self.hub_fail == "auth":
            return handler_reply(handler, 401, {"error": "要本人自己的密钥"})
        if auth != "Bearer " + HUB_OWNER_KEY:
            return handler_reply(handler, 401, {"error": "要本人自己的密钥"})
        if handler.command == "GET" and path == "/v1/state":
            with self.lock:
                cards = [dict(c) for c in self.hub_cards
                         if c.get("state", "open") == "open"]
                recent = [dict(c) for c in self.hub_recent]
                totals = dict(self.hub_totals) if self.hub_totals is not None else {
                    "running": 0, "queued": 0, "doneToday": 0, "attention": len(cards)}
                spending = self.hub_spending if self.hub_spending is not None else {
                    "today": {"rounds": 0, "tokens": 0, "cached": 0, "cost": 0,
                              "missingTokens": 0, "missingCost": 0}}
            return handler_reply(handler, 200, {
                "cards": cards, "recentCards": recent, "totals": totals,
                "spending": spending,
                "now": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())})
        match = re.match(r"^/v1/cards/(\d+)/(answer|resolve)$", path)
        if handler.command == "POST" and match:
            card_id, action = int(match.group(1)), match.group(2)
            try:
                body = json.loads(raw.decode("utf-8")) if raw else {}
            except Exception:
                body = {}
            if not isinstance(body, dict):
                body = {}
            with self.lock:
                card = next((c for c in self.hub_cards
                             if int(c.get("id", 0)) == card_id), None)
                if card is None:
                    return handler_reply(handler, 404, {"error": "没有这张卡片"})
                if card.get("state", "open") != "open":
                    return handler_reply(handler, 200, {"changed": False,
                                                         "state": card.get("state")})
                now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
                if action == "answer":
                    if body.get("choice") is None and not str(body.get("text") or "").strip():
                        return handler_reply(handler, 400, {"error": "invalid"})
                    card["choice"] = body.get("choice")
                    card["answer"] = str(body.get("text") or "") or None
                    card["by"] = "本人"
                    card["decidedAt"] = now_iso
                    card["state"] = "decided"
                    reply = {"changed": True, "state": card["state"]}
                else:
                    if not str(body.get("reason") or "").strip():
                        return handler_reply(handler, 400,
                                             {"error": "写一句处理结果，最多 1000 字"})
                    card["answer"] = str(body.get("reason") or "")
                    card["by"] = "本人"
                    card["closedAt"] = now_iso
                    card["state"] = "closed"
                    reply = {"changed": True}
                self.hub_recent.insert(0, dict(card))
                self.hub_recent = self.hub_recent[:20]
            return handler_reply(handler, 200, reply)
        return handler_reply(handler, 404, {"error": "没有这个地址"})

    def start_hub(self):
        fixture = self

        class HubHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def do_GET(self):
                fixture.handle_hub(self)

            def do_POST(self):
                fixture.handle_hub(self)

            def log_message(self, fmt, *args):
                pass

        self.hub_httpd = ThreadingHTTPServer((self.bind_host, self.hub_port), HubHandler)
        self.hub_thread = threading.Thread(target=self.hub_httpd.serve_forever, daemon=True)
        self.hub_thread.start()

    def handle_apns(self, handler: BaseHTTPRequestHandler):
        """Fake APNs endpoint: records the request and replies with the fixture status."""
        length = int(handler.headers.get("Content-Length") or 0)
        raw = handler.rfile.read(length) if length else b""
        try:
            body = json.loads(raw.decode("utf-8")) if raw else None
        except Exception:
            body = None
        with self.lock:
            self.apns_requests.append({
                "method": handler.command,
                "path": handler.path,
                "headers": {k.lower(): v for k, v in handler.headers.items()},
                "body": body,
                "at": int(time.time() * 1000),
            })
            reply = dict(self.apns_reply)
        status = int(reply.get("status") or 200)
        payload = {}
        if reply.get("reason"):
            payload = {"reason": reply["reason"]}
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        handler.send_response(status)
        handler.send_header("Content-Type", "application/json; charset=utf-8")
        handler.send_header("Content-Length", str(len(data)))
        handler.end_headers()
        handler.wfile.write(data)

    def start_apns(self):
        fixture = self

        class ApnsHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def do_POST(self):
                fixture.handle_apns(self)

            def log_message(self, fmt, *args):
                pass

        self.apns_httpd = ThreadingHTTPServer((self.bind_host, self.apns_port), ApnsHandler)
        self.apns_thread = threading.Thread(target=self.apns_httpd.serve_forever, daemon=True)
        self.apns_thread.start()

    def start(self):
        fixture = self
        self.start_apns()
        self.start_hub()
        hub_key = self.home / "hub-config.json"
        hub_key.write_text(json.dumps({"owner": HUB_OWNER_KEY}))
        os.chmod(hub_key, 0o600)
        (self.eink_dir / "autoloop.json").write_text(json.dumps({
            "enabled": True,
            # The viewer talks to the fake hub locally even when `--bind 0.0.0.0` (that
            # flag only serves the phone), and it rejects non-loopback http hub URLs.
            "url": "http://127.0.0.1:%d" % self.hub_port,
            "owner_key_path": str(hub_key),
            "poll_secs": 5,
        }))

        class BridgeHandler(BaseHTTPRequestHandler):
            def do_GET(self):
                fixture.handle_bridge(self)

            def do_POST(self):
                fixture.handle_bridge(self)

            def do_DELETE(self):
                fixture.handle_bridge(self)

            def log_message(self, fmt, *args):
                pass

        self.httpd = ThreadingHTTPServer((self.bind_host, self.bridge_port), BridgeHandler)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        token_file = self.eink_dir / "token"
        token_file.write_text(TOKEN + "\n")
        env = os.environ.copy()
        env.update({
            "HOME": str(self.home),
            # G1 exercises the legacy plaintext /api/v1 contract alongside E2EE;
            # production default is strict E2EE (no plaintext window).
            "EINK_E2EE_LEGACY_PLAINTEXT": "1",
            "EINK_BIND": self.bind_host,
            "EINK_PORT": str(self.viewer_port),
            "EINK_NO_PIN": "1",
            "EINK_GOALS_WATCHER_SECS": "1",
            "EINK_PROJECT_ROOTS": str(self.home / "projects"),
            "PI_SUBAGENTS_TEMP_ROOT": str(self.subagent_root),
            "PYTHONUNBUFFERED": "1",
        })
        env.pop("EINK_TOTP_FILE", None)
        # Fake APNs endpoint + throwaway ES256 key (never the real Apple key).
        apns_key = self.home / "apns-fixture-key.p8"
        openssl = shutil.which("openssl")
        apns_env = {}
        if openssl:
            subprocess.run(  # noqa: S603 - fixed argv, throwaway key in temp workdir
                [openssl, "genpkey", "-algorithm", "EC",
                 "-pkeyopt", "ec_paramgen_curve:P-256", "-out", str(apns_key)],
                check=True, capture_output=True)
            os.chmod(apns_key, 0o600)
            apns_env = {
                "EINK_APNS_KEY_PATH": str(apns_key),
                "EINK_APNS_KEY_ID": "FIXTUREKEYID",
                "EINK_APNS_TEAM_ID": "FIXTURETEAM",
                "EINK_APNS_ENV": "sandbox",
                "EINK_APNS_HOST": "http://%s:%d" % (self.bind_host, self.apns_port),
                "EINK_APNS_POLL_INTERVAL": "0.5",
                # Gate-driven: flush delayed digests (bg completed / intercom) in the same
                # poll so G1 can assert them without waiting out the production window.
                "PI_PUSH_DELAY_SECONDS": "0",
                "PI_PUSH_REMIND_SECONDS": "9999",
            }
        env.update(apns_env)
        log_path = self.home / "viewer.log"
        self.log_file = open(log_path, "ab")
        self.viewer_proc = subprocess.Popen(
            [sys.executable, str(VIEWER)], env=env,
            stdout=self.log_file, stderr=subprocess.STDOUT)
        deadline = time.time() + 12
        while time.time() < deadline:
            try:
                with urllib.request.urlopen(
                        "http://127.0.0.1:%d/api/v1/health" % self.viewer_port,
                        timeout=1) as resp:
                    if resp.status == 200:
                        return
            except Exception:
                time.sleep(0.1)
        try:
            self.log_file.flush()
            print(log_path.read_text(), file=sys.stderr)
        except Exception:
            pass
        raise RuntimeError("viewer did not start")

    def stop(self):
        if self.viewer_proc is not None:
            try:
                self.viewer_proc.terminate()
                self.viewer_proc.wait(timeout=3)
            except Exception:
                try:
                    self.viewer_proc.kill()
                except Exception:
                    pass
        if self.httpd is not None:
            try:
                self.httpd.shutdown()
                self.httpd.server_close()
            except Exception:
                pass
        if self.apns_httpd is not None:
            try:
                self.apns_httpd.shutdown()
                self.apns_httpd.server_close()
            except Exception:
                pass
        if self.hub_httpd is not None:
            try:
                self.hub_httpd.shutdown()
                self.hub_httpd.server_close()
            except Exception:
                pass


def handler_reply(handler: BaseHTTPRequestHandler, code: int, payload) -> None:
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    handler.send_response(code)
    handler.send_header("Content-Type", "application/json; charset=utf-8")
    handler.send_header("Content-Length", str(len(data)))
    handler.end_headers()
    handler.wfile.write(data)


def read_json(handler: BaseHTTPRequestHandler) -> dict:
    length = int(handler.headers.get("Content-Length") or 0)
    if not length:
        return {}
    try:
        value = json.loads(handler.rfile.read(length).decode("utf-8"))
        return value if isinstance(value, dict) else {}
    except Exception:
        return {}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--viewer-port", type=int, default=8137)
    parser.add_argument("--bridge-port", type=int, default=8138)
    parser.add_argument("--apns-port", type=int, default=0,
                        help="0 = viewer_port + 4 (keeps multi-fixture gates on distinct ports)")
    parser.add_argument("--hub-port", type=int, default=0,
                        help="0 = viewer_port + 5 (fake agent-autoloop hub)")
    parser.add_argument("--state-file", default="/tmp/pi-native-gate-state.json")
    parser.add_argument("--workdir", default="")
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--public-host", default="")
    parser.add_argument("--device-baseline", action="store_true",
                        help="seed approval/ask/queue/bg cards for control-free device UI tests")
    args = parser.parse_args()

    workdir = Path(args.workdir) if args.workdir else Path(tempfile.mkdtemp(prefix="pi-native-gate-"))
    fixture = Fixture(args.viewer_port, args.bridge_port, workdir,
                      bind_host=args.bind, public_host=args.public_host,
                      apns_port=args.apns_port, hub_port=args.hub_port)
    public_host = args.public_host or "127.0.0.1"
    state = {
        "baseURL": "http://%s:%d" % (public_host, args.viewer_port),
        "bridgeURL": "http://%s:%d" % (public_host, args.bridge_port),
        "token": TOKEN,
        "sessionId": SID,
        "sessionId2": SID2,
        "tempSessionId": TEMP_SID,
        "childSessionIds": CHILD_SESSION_IDS,
        "historySessionId": HISTORY_SID,
        "branchedSessionId": BRANCHED_SID,
        "projectRoot": str(fixture.projects_root),
        "extraRoot": str(workdir / "extra-projects"),
        "projectDir": str(fixture.project_dir),
        "otherDeviceId": "fixture-other",
        "toggleDeviceId": "fixture-toggle",
        "readonlyDeviceId": "fixture-readonly",
        "otherDeviceToken": DEVICE_OTHER_TOKEN,
        "toggleDeviceToken": DEVICE_TOGGLE_TOKEN,
        "readonlyDeviceToken": DEVICE_READONLY_TOKEN,
        "workdir": str(workdir),
        "apnsEnabled": bool(shutil.which("openssl")),
        "apnsPort": fixture.apns_port,
        "hubPort": fixture.hub_port,
        "hubOwnerKey": HUB_OWNER_KEY,
    }
    Path(args.state_file).write_text(json.dumps(state, ensure_ascii=False, indent=2))
    if args.device_baseline:
        fixture.set_state({
            "idle": True,
            "ask": [{"toolCallId": "ask-e2e", "at": 1700000000000, "questions": [{
                "question": "Pick one", "header": "Q", "multiSelect": False,
                "options": [{"label": "Option A", "description": "first"}]}]}],
            "queue": [{"i": 1, "text": "queued item", "at": 1700000000000}],
            "bg": [{"id": "bg-1", "name": "sleep 30", "status": "running",
                    "startTime": 1700000000000, "isAgent": False}],
            "approval": {"command": "rm -rf /tmp/e2e", "reason": "gate test",
                         "timeoutMs": 3600000},
        })
    if args.device_baseline and os.environ.get("PI_FIXTURE_AUTOLOOP_BASELINE") == "1":
        # Opt-in: the device UI-test runner cannot reach the control plane, so the
        # fake hub is seeded here. Off by default to keep other device baselines.
        with fixture.lock:
            fixture.hub_cards = [dict(c) for c in DEVICE_AUTOLOOP_CARDS]
            fixture.hub_recent = [dict(c) for c in DEVICE_AUTOLOOP_RECENT]
    fixture.start()
    stop = False

    def shutdown(_signum, _frame):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    print(json.dumps({"ready": True, "viewerPort": args.viewer_port,
                      "bridgePort": args.bridge_port, "workdir": str(workdir)}), flush=True)
    try:
        while not stop:
            time.sleep(0.2)
    finally:
        fixture.stop()
        try:
            fixture.log_file.close()
        except Exception:
            pass
        shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    main()
