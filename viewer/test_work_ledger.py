"""Tests for the editable work ledger (viewer/work_ledger.py)."""
import json
import os
import pathlib
import stat
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import work_ledger


class WorkLedgerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="pi-ledger-")
        self.path = pathlib.Path(self.tmp.name) / "portfolio.json"

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, data):
        self.path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")

    def test_load_missing_or_malformed_is_empty(self):
        lines, doc, err = work_ledger.load_ledger(self.path)
        self.assertEqual(lines, [])
        self.assertIsNone(doc)
        self.assertIsNone(err)
        self.path.write_text("{broken", encoding="utf-8")
        lines, doc, err = work_ledger.load_ledger(self.path)
        self.assertEqual(lines, [])
        self.assertIsNone(doc)
        self.assertEqual(err, "ledger_unreadable")

    def test_parse_keeps_legacy_fields_and_reviewed_at(self):
        self.write({"lines": [{
            "id": "ai-crm", "name": "AI CRM", "summary": "legacy", "stage": "x",
            "next": "  ship tenant  ", "blocker": "  pricing ", "reviewedAt": 1700000000000,
            "metrics": [{"label": "租户", "value": "2"}, {"label": ""}],
            "dirs": ["ai-crm", "ai-crm"], "unknown": {"keep": True},
        }, {"name": "No Id"}, {"id": "ai-crm", "name": "Dup"}]})
        lines, _doc, err = work_ledger.load_ledger(self.path)
        self.assertIsNone(err)
        self.assertEqual([line["id"] for line in lines], ["ai-crm", "No Id"])
        line = lines[0]
        self.assertEqual(line["next"], "ship tenant")
        self.assertEqual(line["blocker"], "pricing")
        self.assertEqual(line["reviewedAt"], 1700000000000)
        self.assertEqual(line["summary"], "legacy")
        self.assertEqual(line["dirs"], ["ai-crm"])
        self.assertEqual(line["metrics"], [{"label": "租户", "value": "2"}])
        self.assertEqual(lines[1]["id"], "No Id")

    def test_update_preserves_unknown_keys_sets_reviewed_at_and_0600(self):
        self.write({"version": 3, "lines": [{
            "id": "ai-crm", "name": "AI CRM", "next": "old", "blocker": "",
            "dirs": ["ai-crm"], "keepMe": [1, 2],
        }], "meta": {"owner": "me"}})
        updated = work_ledger.update_line(
            self.path, "ai-crm", "  new next\nline  ", " blocked ",
            now_ms=1798461900000)
        self.assertEqual(updated["next"], "new next line")
        self.assertEqual(updated["blocker"], "blocked")
        self.assertEqual(updated["reviewedAt"], 1798461900000)
        doc = json.loads(self.path.read_text(encoding="utf-8"))
        self.assertEqual(doc["version"], 3)
        self.assertEqual(doc["meta"], {"owner": "me"})
        self.assertEqual(doc["lines"][0]["keepMe"], [1, 2])
        self.assertEqual(stat.S_IMODE(os.stat(self.path).st_mode), 0o600)

    def test_update_rejects_unknown_id_long_fields_and_corrupt_file(self):
        self.write({"lines": [{"id": "a", "name": "A"}]})
        with self.assertRaises(work_ledger.LedgerError) as ctx:
            work_ledger.update_line(self.path, "missing", "x", "", now_ms=1)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("line_not_found", 404))
        with self.assertRaises(work_ledger.LedgerError) as ctx:
            work_ledger.update_line(self.path, "a", "x" * 201, "", now_ms=1)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("invalid_line", 400))
        self.path.write_text("{bad", encoding="utf-8")
        with self.assertRaises(work_ledger.LedgerError) as ctx:
            work_ledger.update_line(self.path, "a", "x", "", now_ms=1)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("ledger_unreadable", 500))

    def test_derive_line_state_priority_and_reasons(self):
        line = {"id": "a", "name": "A", "next": "", "blocker": "pricing",
                "reviewedAt": 0}
        projects = [{"path": "/p/a"}]
        sessions = [{"id": "s1", "cwd": "/p/a", "live": True, "busy": False,
                     "waiting": "ui", "updatedAt": "2026-12-28T10:00:00Z"},
                    {"id": "s2", "cwd": "/p/a", "live": True, "busy": True,
                     "waiting": "", "updatedAt": "2026-12-28T12:00:00Z"}]
        derived = work_ledger.derive_line(line, projects, sessions,
                                          now_ms=1798461900000, stale_days=7)
        self.assertEqual(derived["status"], "waiting")
        self.assertEqual(derived["liveCount"], 2)
        self.assertEqual(derived["busyCount"], 1)
        self.assertEqual(derived["waitingCount"], 1)
        self.assertEqual(derived["lastActivityAt"], "2026-12-28T12:00:00Z")
        self.assertEqual(derived["attentionReasons"], ["blocker", "waiting", "no_next", "stale_review"])

        healthy = {"id": "a", "name": "A", "next": "ship", "blocker": "",
                   "reviewedAt": 1798461800000}
        derived = work_ledger.derive_line(healthy, projects, [], now_ms=1798461900000)
        self.assertEqual(derived["status"], "idle")
        self.assertEqual(derived["attentionReasons"], [])
        derived = work_ledger.derive_line(healthy, [], [], now_ms=1798461900000)
        self.assertEqual(derived["status"], "no_sessions")
        busy = work_ledger.derive_line(healthy, projects, sessions[1:], now_ms=1798461900000)
        self.assertEqual(busy["status"], "busy")
        live = work_ledger.derive_line(
            healthy, projects,
            [{"id": "s3", "cwd": "/p/a", "live": True, "busy": False, "waiting": "",
              "updatedAt": "2026-12-28T13:00:00Z"}],
            now_ms=1798461900000)
        self.assertEqual(live["status"], "live")
        idle = work_ledger.derive_line(
            healthy, projects,
            [{"id": "s4", "cwd": "/p/a", "live": False, "busy": False, "waiting": "",
              "updatedAt": "2026-12-28T09:00:00Z"}],
            now_ms=1798461900000)
        self.assertEqual(idle["status"], "idle")
        self.assertEqual(idle["lastActivityAt"], "2026-12-28T09:00:00Z")

    def test_atomic_write_uses_pid_tmp_and_handles_infinite_reviewed_at(self):
        self.write({"lines": [{"id": "a", "name": "A", "reviewedAt": 1e999}]})
        lines, _doc, err = work_ledger.load_ledger(self.path)
        self.assertIsNone(err)
        self.assertEqual(lines[0]["reviewedAt"], 0)
        real_replace = work_ledger.os.replace
        seen = []

        def recording_replace(src, dst):
            seen.append((str(src), str(dst)))
            return real_replace(src, dst)

        with mock.patch.object(work_ledger.os, "replace", side_effect=recording_replace):
            work_ledger.update_line(self.path, "a", "next", "", now_ms=10)
        self.assertEqual(len(seen), 1)
        self.assertIn(".%d." % os.getpid(), pathlib.Path(seen[0][0]).name)
        self.assertFalse([p for p in self.path.parent.iterdir() if p.name.endswith(".tmp")])

    def test_update_skips_invisible_duplicate_and_missing_name_rows(self):
        self.write({"lines": [
            {"id": "a"},
            {"id": "a", "name": "A", "next": "old"},
            {"id": "a", "name": "A duplicate", "next": "dup"},
        ]})
        updated = work_ledger.update_line(self.path, "a", "new", "", now_ms=1)
        self.assertEqual(updated["next"], "new")
        lines, _doc, _err = work_ledger.load_ledger(self.path)
        self.assertEqual(lines[0]["next"], "new")


if __name__ == "__main__":
    unittest.main()
