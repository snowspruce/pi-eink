"""Project control cards (CONTROL_PLANE_STEP2_SPEC §4): declarations, state file,
derived status, manual current values and the HTTP error table."""
import datetime
import json
import os
import pathlib
import shutil
import stat
import sys
import tempfile
import threading
import time
import unittest
from http.server import ThreadingHTTPServer
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import control_cards  # noqa: E402
import test_server as base  # noqa: E402  (sets up the temp HOME first)
import work_ledger  # noqa: E402
from contract import SchemaValidator  # noqa: E402
from control_cards import ControlCardError  # noqa: E402

server = base.server

TESTDATA = pathlib.Path(__file__).parent / "testdata" / "control_cards"
TOKEN = "a" * 32
READONLY_TOKEN = "d" * 43
NOW = 1798790400000


def local_stamp(*args):
    """Local-time epoch seconds, for the once-a-day snapshot checks."""
    return datetime.datetime(*args).timestamp()

# The demo line has no `next` and no `reviewedAt`, so its ledger reasons never
# depend on the wall clock; goal reasons are appended after them.
LEDGER_REASONS = ["no_next", "stale_review"]


def goal(**overrides):
    base_goal = {"id": "tenant-live", "label": "已上线租户数", "target": 2, "targetMax": None,
                 "unit": "个", "direction": "up", "method": {"type": "manual"},
                 "verify": "scripts/gates/g_control_cards.py", "risk": "high",
                 "cadenceHours": 24}
    base_goal.update(overrides)
    return base_goal


def srv_with(root, portfolio):
    srv = mock.Mock()
    srv.PORTFOLIO_FILE = root / "portfolio.json"
    srv.GOALS_STATE = root / "eink" / "goals-state.json"
    srv.PORTFOLIO_FILE.write_text(json.dumps(portfolio, ensure_ascii=False), encoding="utf-8")
    return srv


DEMO_PORTFOLIO = {"lines": [{
    "id": "demo-line", "name": "Demo Line", "next": "", "blocker": "", "dirs": [],
    "autoloopRules": ["e2e-rule"],
    "goals": [
        goal(id="tenant-live", method={"type": "script", "script": "tenant-live"}),
        goal(id="signoffs", label="已确认租户数", target=1, unit="个", risk="medium"),
    ],
}]}


class GoalDeclarationTests(unittest.TestCase):
    def test_golden_cases(self):
        cases = json.loads((TESTDATA / "goals.json").read_text(encoding="utf-8"))["cases"]
        self.assertGreaterEqual(len(cases), 14)
        for case in cases:
            with self.subTest(case=case["name"]):
                line = case.get("line") or {"goals": [dict(case["goal"])]}
                if case.get("numeric"):
                    line["goals"][0]["target"] = float(line["goals"][0]["target"])
                goals, err = control_cards.parse_line_goals(case.get("lineId", "demo-line"), line)
                if case.get("ok", True) and "error" not in case:
                    self.assertEqual((err, len(goals)), (None, 1))
                    for key in case.get("strip", ()):
                        self.assertNotIn(key, goals[0])
                else:
                    self.assertEqual((goals, err), ([], case["error"]))

    def test_defaults_and_key_sets(self):
        parsed, err = control_cards.parse_goal(
            {"id": "minimal", "label": "最小", "target": 1, "targetMax": None, "unit": "",
             "direction": "up", "method": {"type": "manual"}, "risk": "low"})
        self.assertIsNone(err)
        self.assertEqual(parsed["cadenceHours"], 24)
        self.assertIsNone(parsed["verify"])
        self.assertEqual(tuple(parsed), control_cards.GOAL_KEYS)
        view = control_cards.goal_view(parsed, None, NOW)
        self.assertEqual(tuple(view), control_cards.VIEW_KEYS)
        self.assertEqual((view["trackStatus"], view["freshness"], view["current"]),
                         ("unknown", "none", None))

    def test_line_level_rules(self):
        self.assertEqual(control_cards.parse_line_goals("Bad_Line", {"goals": [goal()]}),
                         ([], "invalid_line_id"))
        many = [goal(id="g-%d" % index) for index in range(control_cards.MAX_GOALS_PER_LINE + 1)]
        self.assertEqual(control_cards.parse_line_goals("demo-line", {"goals": many}),
                         ([], "too_many_goals"))
        self.assertEqual(control_cards.parse_line_goals("demo-line", {}), ([], None))
        self.assertEqual(control_cards.parse_line_goals("demo-line", {"goals": []}), ([], None))
        bad = {"goals": [goal(), goal(id="other", label="x", target="bad")]}
        self.assertEqual(control_cards.parse_line_goals("demo-line", bad),
                         ([], "invalid_target"))

    def test_declarations_follow_ledger_visibility(self):
        document = {"lines": [
            {"id": "dup", "name": "Dup", "goals": [goal(id="first")]},
            {"id": "dup", "name": "Dup again", "goals": [goal(id="second")]},
            {"id": "", "name": "", "goals": [goal(id="hidden")]},
            {"id": "bad", "name": "Bad goal", "goals": [goal(id="Bad")]},
            {"id": "plain", "name": "Plain"},
        ]}
        lines = work_ledger.parse_lines(document)
        declared = control_cards.declarations(document, lines)
        self.assertEqual(sorted(declared), ["bad", "dup", "plain"])
        self.assertEqual([item["id"] for item in declared["dup"]["goals"]], ["first"])
        self.assertEqual((declared["bad"]["goals"], declared["bad"]["goalsError"]),
                         ([], "invalid_id"))
        self.assertEqual(declared["plain"], {"goals": [], "goalsError": None,
                                            "autoloopRules": []})

    def test_autoloop_rules_validation(self):
        self.assertEqual(control_cards.parse_autoloop_rules({"autoloopRules": [" a ", "b"]}),
                         ["a", "b"])
        for bad in ("a", [""], [" "], ["x" * 81], [1], ["a"] * 21, None):
            self.assertEqual(control_cards.parse_autoloop_rules({"autoloopRules": bad}), [], bad)
        self.assertEqual(control_cards.parse_autoloop_rules({}), [])

    def test_pilot_golden_file_is_valid(self):
        pilot = json.loads((TESTDATA / "pilot-goals.json").read_text(encoding="utf-8"))["lines"]
        self.assertEqual(sorted(pilot), ["ai-caiwu", "ai-crm"])
        for line_id, goals in pilot.items():
            parsed, err = control_cards.parse_line_goals(line_id, {"goals": goals})
            self.assertIsNone(err, line_id)
            self.assertGreaterEqual(len(parsed), 2, line_id)
            self.assertTrue(all(item["method"]["type"] == "manual" for item in parsed))


class DerivationTests(unittest.TestCase):
    def setUp(self):
        self.goal = control_cards.parse_goal(goal())[0]
        self.key = {"fingerprint": control_cards.fingerprint(self.goal)}

    def entry(self, **fields):
        entry = {"current": 2, "detail": "", "checkedAt": NOW, "lastAttemptAt": NOW,
                 "lastSuccessAt": NOW, "error": ""}
        entry.update(self.key)
        entry.update(fields)
        return entry

    def test_track_status_thresholds(self):
        up = self.goal
        self.assertEqual([control_cards.track_status(up, value) for value in (2, 3, 1.99, None)],
                         ["met", "met", "unmet", "unknown"])
        down = control_cards.parse_goal(goal(id="d", direction="down", target=0))[0]
        self.assertEqual([control_cards.track_status(down, value) for value in (0, -1, 0.01)],
                         ["met", "met", "unmet"])
        rng = control_cards.parse_goal(goal(id="r", direction="range", target=5,
                                            targetMax=30))[0]
        self.assertEqual([control_cards.track_status(rng, value) for value in (5, 30, 4.9, 30.1)],
                         ["met", "met", "unmet", "unmet"])

    def test_freshness_states(self):
        hour = 60 * 60 * 1000
        view = control_cards.goal_view(self.goal, self.entry(), NOW)
        self.assertEqual((view["trackStatus"], view["freshness"], view["checkedAt"],
                          view["current"]), ("met", "fresh", NOW, 2))
        view = control_cards.goal_view(self.goal, self.entry(current=1, lastSuccessAt=NOW - 25 * hour), NOW)
        # Business status and freshness stay apart: an old unmet value is still unmet.
        self.assertEqual((view["trackStatus"], view["freshness"]), ("unmet", "stale"))
        view = control_cards.goal_view(self.goal, self.entry(current=None, error="timeout"), NOW)
        self.assertEqual((view["trackStatus"], view["freshness"], view["error"]),
                         ("unknown", "error", "timeout"))
        # A failed latest attempt with an older good value keeps showing the value.
        view = control_cards.goal_view(self.goal, self.entry(error="timeout", lastSuccessAt=NOW - 2 * hour), NOW)
        self.assertEqual((view["current"], view["freshness"]), (2, "fresh"))
        self.assertEqual(control_cards.goal_view(self.goal, {}, NOW)["freshness"], "none")

    def test_fingerprint_change_invalidates_the_value(self):
        entry = self.entry()
        changed = dict(self.goal, target=5)
        view = control_cards.goal_view(changed, entry, NOW)
        self.assertEqual((view["current"], view["trackStatus"], view["freshness"]),
                         (None, "unknown", "none"))
        self.assertEqual(control_cards.fingerprint(changed) != entry["fingerprint"], True)
        same = dict(self.goal, label="renamed", risk="low")
        self.assertEqual(control_cards.fingerprint(same), entry["fingerprint"])

    def test_attention_reasons_order_and_dedup(self):
        def view(track, fresh):
            return {"trackStatus": track, "freshness": fresh}
        self.assertEqual(control_cards.goal_reasons([view("unmet", "fresh"), view("met", "fresh"),
                                                     view("unknown", "stale"), view("unknown", "error"),
                                                     view("unmet", "fresh"), view("unknown", "none")]),
                         ["goal_unmet", "goal_stale", "goal_error"])
        self.assertEqual(control_cards.goal_reasons([view("unmet", "stale")]), ["goal_stale"])
        self.assertEqual(control_cards.goal_reasons([]), [])

    def test_views_are_keyed_by_line_and_goal(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            srv = srv_with(root, DEMO_PORTFOLIO)
            declared, err = control_cards.ledger_declarations(srv.PORTFOLIO_FILE)
            self.assertIsNone(err)
            views, state_error = control_cards.views(srv, declared, NOW)
            self.assertIsNone(state_error)
            self.assertEqual(views,
                             {"demo-line": [control_cards.goal_view(item, None, NOW)
                                            for item in declared["demo-line"]["goals"]]})


class StateFileTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="pi-goals-state-")
        self.root = pathlib.Path(self._tmp.name)
        self.srv = srv_with(self.root, DEMO_PORTFOLIO)

    def tearDown(self):
        self._tmp.cleanup()

    def test_corrupt_file_is_kept_as_evidence_and_rebuilt(self):
        path = control_cards.state_path(self.srv)
        path.parent.mkdir(parents=True)
        path.write_text("{not json", encoding="utf-8")
        goals, err = control_cards.load_state(self.srv)
        self.assertEqual((goals, err), ({}, "state_corrupt"))
        kept = list(path.parent.glob("goals-state.json.corrupt-*"))
        self.assertEqual(len(kept), 1)
        self.assertEqual(kept[0].read_text(encoding="utf-8"), "{not json")
        self.assertFalse(path.exists())
        view = control_cards.set_manual_current(self.srv, "demo-line", "signoffs", 1, "", NOW)
        self.assertEqual((view["trackStatus"], view["freshness"]), ("met", "fresh"))
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        saved = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual(saved["schemaVersion"], 1)
        self.assertEqual(sorted(saved["goals"]), ["demo-line/signoffs"])
        # A foreign version is treated the same way as corruption.
        path.write_text(json.dumps({"schemaVersion": 2, "goals": {}}), encoding="utf-8")
        self.assertEqual(control_cards.load_state(self.srv), ({}, "state_corrupt"))

    def test_unreadable_state_refuses_manual_writes(self):
        path = control_cards.state_path(self.srv)
        path.parent.mkdir(parents=True)
        path.write_text("{", encoding="utf-8")
        with mock.patch.object(control_cards.os, "replace", side_effect=OSError("read-only")):
            self.assertEqual(control_cards.load_state(self.srv), ({}, "state_unavailable"))
            with self.assertRaises(ControlCardError) as ctx:
                control_cards.set_manual_current(self.srv, "demo-line", "signoffs", 1, "", NOW)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("state_unavailable", 503))

    def test_unreadable_state_file_is_never_moved_aside(self):
        # A read error (permissions, I/O) is not corruption: the intact file stays put.
        path = control_cards.state_path(self.srv)
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({"schemaVersion": 1, "goals": {}}), encoding="utf-8")
        path.chmod(0)
        try:
            self.assertEqual(control_cards.load_state(self.srv), ({}, "state_unavailable"))
            with self.assertRaises(ControlCardError) as ctx:
                control_cards.set_manual_current(self.srv, "demo-line", "signoffs", 1, "", NOW)
            self.assertEqual((ctx.exception.code, ctx.exception.status), ("state_unavailable", 503))
            self.assertEqual(list(path.parent.glob("goals-state.json*")), [path])
        finally:
            path.chmod(0o600)


class ManualCurrentTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="pi-goals-manual-")
        self.root = pathlib.Path(self._tmp.name)
        self.srv = srv_with(self.root, DEMO_PORTFOLIO)

    def tearDown(self):
        self._tmp.cleanup()

    def set(self, goal_id, current, detail="", line_id="demo-line"):
        return control_cards.set_manual_current(self.srv, line_id, goal_id, current, detail, NOW)

    def test_success_writes_value_and_derivation(self):
        view = self.set("signoffs", 1, " 租户 A 已确认 ")
        self.assertEqual(tuple(view), control_cards.VIEW_KEYS)
        self.assertEqual((view["trackStatus"], view["freshness"], view["current"],
                          view["detail"], view["checkedAt"], view["error"]),
                         ("met", "fresh", 1, "租户 A 已确认", NOW, None))
        self.assertEqual(self.set("signoffs", 0)["trackStatus"], "unmet")
        declared, _err = control_cards.ledger_declarations(self.srv.PORTFOLIO_FILE)
        views = control_cards.views(self.srv, declared, NOW + 1000)[0]["demo-line"]
        by_id = {item["id"]: item for item in views}
        self.assertEqual((by_id["signoffs"]["trackStatus"], by_id["signoffs"]["current"]),
                         ("unmet", 0))
        self.assertEqual((by_id["tenant-live"]["trackStatus"], by_id["tenant-live"]["freshness"]),
                         ("unknown", "none"))

    def test_error_table(self):
        cases = [
            (("nope", "signoffs", 1, ""), ("line_not_found", 404)),
            (("demo-line", "nope", 1, ""), ("goal_not_found", 404)),
            (("demo-line", "tenant-live", 1, ""), ("goal_not_manual", 409)),
            (("demo-line", "signoffs", True, ""), ("invalid_request", 400)),
            (("demo-line", "signoffs", float("nan"), ""), ("invalid_request", 400)),
            (("demo-line", "signoffs", float("inf"), ""), ("invalid_request", 400)),
            (("demo-line", "signoffs", 1e15 + 1, ""), ("invalid_request", 400)),
            (("demo-line", "signoffs", "1", ""), ("invalid_request", 400)),
            (("demo-line", "signoffs", 1, "x" * 121), ("invalid_request", 400)),
            (("demo-line", "signoffs", 1, 5), ("invalid_request", 400)),
        ]
        for args, expected in cases:
            with self.subTest(args=args):
                with self.assertRaises(ControlCardError) as ctx:
                    control_cards.set_manual_current(self.srv, *args, NOW)
                self.assertEqual((ctx.exception.code, ctx.exception.status), expected)
        self.assertFalse(control_cards.state_path(self.srv).exists())
        self.assertEqual(self.set("signoffs", 1, None)["detail"], None)

    def test_declaration_change_invalidates_stored_value(self):
        self.set("signoffs", 1)
        document = json.loads(self.srv.PORTFOLIO_FILE.read_text(encoding="utf-8"))
        document["lines"][0]["goals"][1]["target"] = 5
        self.srv.PORTFOLIO_FILE.write_text(json.dumps(document), encoding="utf-8")
        declared, _err = control_cards.ledger_declarations(self.srv.PORTFOLIO_FILE)
        view = control_cards.views(self.srv, declared, NOW + 1000)[0]["demo-line"][1]
        self.assertEqual((view["trackStatus"], view["freshness"]), ("unknown", "none"))

    def test_invalid_declaration_hides_every_goal_of_the_line(self):
        document = json.loads(self.srv.PORTFOLIO_FILE.read_text(encoding="utf-8"))
        document["lines"][0]["goals"].append(goal(id="Broken"))
        self.srv.PORTFOLIO_FILE.write_text(json.dumps(document), encoding="utf-8")
        with self.assertRaises(ControlCardError) as ctx:
            self.set("signoffs", 1)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("goal_not_found", 404))

    def test_unreadable_ledger(self):
        self.srv.PORTFOLIO_FILE.write_text("{", encoding="utf-8")
        with self.assertRaises(ControlCardError) as ctx:
            self.set("signoffs", 1)
        self.assertEqual((ctx.exception.code, ctx.exception.status), ("ledger_unreadable", 500))

    def test_wp1b_hooks_are_off_by_default(self):
        self.assertEqual(control_cards.load_config(self.srv),
                         {"scriptEvaluation": False, "watcher": False})
        self.assertEqual(control_cards.refresh_due(self.srv, NOW),
                         {"refreshed": 0, "failed": 0, "reason": "script_evaluation_disabled"})

    def test_autoloop_rules_dedupe_within_a_line(self):
        """A rule listed twice by one line is one claim: runtime mapping and the
        `--portfolio` validator both read the list through this parser."""
        parse = control_cards.parse_autoloop_rules
        self.assertEqual(parse({"autoloopRules": ["b", "a", " b "]}), ["b", "a"])
        self.assertEqual(parse({"autoloopRules": ["a", 1]}), [])
        self.assertEqual(parse({"autoloopRules": [""]}), [])
        self.assertEqual(parse({"autoloopRules": ["x"] * 21}), [])

    def test_daily_goal_snapshot_writes_one_file_per_local_day(self):
        early = control_cards.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 9))
        self.assertEqual((early["written"], early["reason"]), (False, "before_0010"))
        self.assertFalse(control_cards.daily_dir(self.srv).exists())
        due = local_stamp(2027, 1, 2, 0, 10)
        self.set("signoffs", 1)
        first = control_cards.daily_snapshot(self.srv, now=due + 60)
        path = control_cards.daily_dir(self.srv) / "2027-01-02.json"
        self.assertEqual((first["written"], first["goals"], first["file"]), (True, 2, path.name))
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        # Like `supervisor/`: the directory itself is not listable by other users.
        self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
        doc = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual((doc["schemaVersion"], doc["date"], doc["goalsStateError"]),
                         (1, "2027-01-02", None))
        self.assertEqual([(g["id"], g["trackStatus"], g["freshness"]) for g in doc["lines"]["demo-line"]],
                         [("tenant-live", "unknown", "none"), ("signoffs", "met", "fresh")])
        # One file per day: a later value on the same day is not re-recorded.
        self.set("signoffs", 0)
        again = control_cards.daily_snapshot(self.srv, now=due + 3600)
        self.assertEqual((again["written"], again["reason"]), (False, "done"))
        reread = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual(reread["lines"]["demo-line"][1]["trackStatus"], "met")
        # Files older than 90 days are pruned on the next write.
        daily = control_cards.daily_dir(self.srv)
        (daily / "2026-09-01.json").write_text("{}")
        (daily / "2026-10-05.json").write_text("{}")
        control_cards.daily_snapshot(self.srv, now=local_stamp(2027, 1, 3, 0, 10))
        self.assertEqual(sorted(p.name for p in daily.glob("*.json")),
                         ["2026-10-05.json", "2027-01-02.json", "2027-01-03.json"])

    def test_daily_goal_snapshot_records_an_unreadable_ledger(self):
        self.srv.PORTFOLIO_FILE.write_text("{", encoding="utf-8")
        done = control_cards.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 10))
        self.assertEqual((done["written"], done["goals"]), (True, 0))
        doc = json.loads((control_cards.daily_dir(self.srv) / "2027-01-02.json").read_text(
            encoding="utf-8"))
        self.assertEqual((doc["lines"], doc["ledgerError"]), ({}, "ledger_unreadable"))

    def test_daily_snapshot_lists_every_ledger_line(self):
        document = json.loads(self.srv.PORTFOLIO_FILE.read_text(encoding="utf-8"))
        document["lines"].append({"id": "plain", "name": "Plain Line"})
        self.srv.PORTFOLIO_FILE.write_text(json.dumps(document), encoding="utf-8")
        control_cards.daily_snapshot(self.srv, now=local_stamp(2027, 1, 2, 0, 10))
        doc = json.loads((control_cards.daily_dir(self.srv) / "2027-01-02.json").read_text(
            encoding="utf-8"))
        # Every parsed line is present; one without goals is an empty list.
        self.assertEqual({key: len(value) for key, value in doc["lines"].items()},
                         {"demo-line": 2, "plain": 0})


class ScriptEvaluationTests(unittest.TestCase):
    """WP1b (spec §4.2): `script` goals only run once `goals.json` switches the
    evaluator on, under the execution contract — exact path, fixed interpreter,
    whitelisted environment, killed process group, bounded output, first-line JSON."""

    HOUR = 3600_000

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="pi-goals-script-")
        self.root = pathlib.Path(self._tmp.name)
        self.srv = srv_with(self.root, DEMO_PORTFOLIO)
        self.srv.GOALS_SCRIPTS = self.root / "eink" / "goals-scripts"
        self.srv.GOALS_CONFIG = self.root / "eink" / "goals.json"

    def tearDown(self):
        # A watcher started by a test is a daemon loop on this case's own paths;
        # joining it would only wait out the timeout.
        self._tmp.cleanup()

    def enable(self, watcher=False):
        self.srv.GOALS_CONFIG.parent.mkdir(parents=True, exist_ok=True)
        self.srv.GOALS_CONFIG.write_text(
            json.dumps({"scriptEvaluation": True, "watcher": watcher}), encoding="utf-8")

    def install(self, body, name="tenant-live", line_id="demo-line", root_mode=0o700):
        """Write a script for `line_id` (default: the demo line's declared one)."""
        root = self.srv.GOALS_SCRIPTS
        line_dir = root / line_id
        line_dir.mkdir(parents=True, exist_ok=True)
        root.chmod(root_mode)
        target = line_dir / name
        target.write_text("#!/bin/bash\n" + body + "\n", encoding="utf-8")
        return target

    def refresh(self, now=NOW):
        return control_cards.refresh_due(self.srv, now_ms=now)

    def view(self, goal_id="tenant-live"):
        declared, _err = control_cards.ledger_declarations(self.srv.PORTFOLIO_FILE)
        views, _state_error = control_cards.views(self.srv, declared, now_ms=NOW)
        return next(item for item in views["demo-line"] if item["id"] == goal_id)

    def test_disabled_by_default_never_runs_a_script(self):
        self.install('touch "$HOME/ran"; printf \'%s\\n\' \'{"current": 2}\'')
        self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 0,
                                          "reason": "script_evaluation_disabled"})
        self.assertFalse((self.srv.GOALS_SCRIPTS / "demo-line" / "ran").exists())
        self.assertFalse(control_cards.state_path(self.srv).exists())

    def test_success_records_the_value_under_a_whitelisted_environment(self):
        self.enable()
        target = self.install(
            'env | LC_ALL=C sort > "$HOME/env.txt"\n'
            'printf \'%s\\n\' \'{"current": 2, "detail": "两个租户已上线"}\'')
        with mock.patch.object(control_cards.subprocess, "Popen",
                               wraps=control_cards.subprocess.Popen) as popen, \
                mock.patch.dict(os.environ, {"BASH_ENV": "/nonexistent", "EINK_APNS_ENV": "production",
                                             "TERM": "xterm", "TMPDIR": "/tmp"}):
            self.assertEqual(self.refresh(), {"refreshed": 1, "failed": 0, "reason": None})
        # The interpreter is fixed and the script is its only argument, in its own session.
        self.assertEqual(popen.call_args.args[0],
                         ["/bin/bash", "--noprofile", "--norc", str(target)])
        self.assertTrue(popen.call_args.kwargs["start_new_session"])
        self.assertEqual(popen.call_args.kwargs["cwd"], str(target.parent))
        view = self.view()
        self.assertEqual((view["current"], view["detail"], view["trackStatus"], view["freshness"],
                          view["error"], view["checkedAt"]),
                         (2, "两个租户已上线", "met", "fresh", None, NOW))
        env = dict(line.split("=", 1) for line in
                   (target.parent / "env.txt").read_text(encoding="utf-8").splitlines() if "=" in line)
        self.assertEqual(env["PATH"], "/usr/bin:/bin")
        self.assertEqual((env["LANG"], env["LC_ALL"]), ("C.UTF-8", "C.UTF-8"))
        self.assertEqual(env["HOME"], str(target.parent))
        # bash itself only adds PWD / SHLVL / `_`; nothing of the viewer leaks in.
        self.assertLessEqual(set(env), {"PATH", "LANG", "LC_ALL", "HOME", "PWD", "SHLVL", "_"}, env)
        self.assertEqual(control_cards.state_path(self.srv).stat().st_mode & 0o777, 0o600)
        self.assertEqual(control_cards.goal_reasons([view]), [])

    def test_viewer_shell_hooks_are_not_inherited(self):
        self.enable()
        bootstrap = self.root / "bootstrap.sh"
        bootstrap.write_text('touch "%s/ran"\n' % self.root, encoding="utf-8")
        self.install('printf \'%s\\n\' \'{"current": 1}\'')
        with mock.patch.dict(os.environ, {"BASH_ENV": str(bootstrap), "ENV": str(bootstrap),
                                          "SHELLOPTS": "xtrace", "BASHOPTS": "extglob"}):
            self.assertEqual(self.refresh()["refreshed"], 1)
        self.assertFalse((self.root / "ran").exists())
        self.assertEqual(self.view()["current"], 1)

    def test_missing_script_is_an_error_not_a_crash(self):
        self.enable()
        self.srv.GOALS_SCRIPTS.mkdir(parents=True, mode=0o700)
        self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 1, "reason": None})
        view = self.view()
        self.assertEqual((view["current"], view["error"], view["freshness"], view["trackStatus"]),
                         (None, "script_missing", "error", "unknown"))
        self.assertEqual(control_cards.goal_reasons([view]), ["goal_error"])

    def test_symlinks_and_escaped_directories_are_rejected(self):
        self.enable()
        root = self.srv.GOALS_SCRIPTS
        body = 'touch "$HOME/../ran"; printf \'%s\\n\' \'{"current": 2}\''
        other = root / "other-line"
        other.mkdir(parents=True)
        root.chmod(0o700)
        (other / "tenant-live").write_text("#!/bin/bash\n" + body + "\n", encoding="utf-8")
        line_dir = root / "demo-line"

        def linked_file():
            line_dir.mkdir()
            (line_dir / "tenant-live").symlink_to(other / "tenant-live")

        def linked_sibling():
            line_dir.symlink_to(other)

        def linked_outside():
            (self.root / "tenant-live").write_text("#!/bin/bash\n" + body + "\n", encoding="utf-8")
            line_dir.symlink_to(self.root, target_is_directory=True)

        for index, (code, arrange) in enumerate((("script_symlink", linked_file),
                                                  ("script_escapes_line", linked_sibling),
                                                  ("script_escapes_root", linked_outside))):
            with self.subTest(code=code):
                if line_dir.is_symlink():
                    line_dir.unlink()
                elif line_dir.exists():
                    shutil.rmtree(line_dir)
                arrange()
                # Each case is its own attempt, past the failure backoff window.
                result = self.refresh(NOW + index * control_cards.SCRIPT_RETRY_MS)
                self.assertEqual((result["refreshed"], result["failed"]), (0, 1), result)
                self.assertEqual(self.view()["error"], code)
        self.assertFalse((root / "ran").exists(), "no rejected script may run")

    def test_unsafe_scripts_directory_is_rejected(self):
        self.enable()
        self.install('touch "$HOME/ran"', root_mode=0o755)
        self.assertEqual(self.refresh()["failed"], 1)
        self.assertEqual(self.view()["error"], "scripts_dir_unsafe")
        # The owner matters as much as the mode: a directory owned by somebody
        # else is refused even when it is 0700.
        self.install('touch "$HOME/ran"', root_mode=0o700)
        with mock.patch.object(control_cards.os, "getuid", return_value=os.getuid() + 1):
            self.assertEqual(self.refresh(NOW + control_cards.SCRIPT_RETRY_MS)["failed"], 1)
        self.assertEqual(self.view()["error"], "scripts_dir_unsafe")
        self.assertFalse((self.srv.GOALS_SCRIPTS / "demo-line" / "ran").exists())

    def test_non_regular_script_is_rejected(self):
        self.enable()
        root = self.srv.GOALS_SCRIPTS
        root.mkdir(parents=True, mode=0o700)
        root.chmod(0o700)
        target = root / "demo-line" / "tenant-live"
        target.parent.mkdir()
        os.mkfifo(target)
        self.assertEqual(self.refresh()["failed"], 1)
        self.assertEqual(self.view()["error"], "script_not_regular")
        target.unlink()
        target.mkdir()
        self.assertEqual(self.refresh(NOW + control_cards.SCRIPT_RETRY_MS)["failed"], 1)
        self.assertEqual(self.view()["error"], "script_not_regular")

    def test_script_replaced_between_check_and_open_is_rejected(self):
        self.enable()
        target = self.install('printf \'%s\\n\' \'{"current": 2}\'')
        goal = control_cards.ledger_declarations(self.srv.PORTFOLIO_FILE)[0]["demo-line"]["goals"][0]
        checked = os.lstat(target)
        # `fstat` on the opened file reports another inode than the `lstat` before it.
        swapped = os.stat_result((checked.st_mode, checked.st_ino + 1, checked.st_dev) + (0,) * 7)
        with mock.patch.object(control_cards.os, "fstat", return_value=swapped), \
                self.assertRaises(control_cards.ScriptError) as ctx:
            control_cards.resolve_script(self.srv, "demo-line", goal)
        self.assertEqual(ctx.exception.code, "script_changed")

    def test_start_failure_is_an_error(self):
        self.enable()
        self.install('printf \'%s\\n\' \'{"current": 2}\'')
        with mock.patch.object(control_cards.subprocess, "Popen", side_effect=OSError("nope")):
            self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 1, "reason": None})
        self.assertEqual(self.view()["error"], "script_start_failed")

    def test_refresh_reasons_when_the_ledger_or_state_is_unavailable(self):
        self.enable()
        self.install('touch "$HOME/ran"')
        self.srv.PORTFOLIO_FILE.write_text("{not json", encoding="utf-8")
        self.assertEqual(self.refresh()["reason"], "ledger_unreadable")
        self.srv.PORTFOLIO_FILE.write_text(json.dumps({"lines": []}), encoding="utf-8")
        self.assertEqual(self.refresh()["reason"], "no_declarations")
        self.srv.PORTFOLIO_FILE.write_text(json.dumps(DEMO_PORTFOLIO), encoding="utf-8")
        with mock.patch.object(control_cards, "load_state", return_value=({}, "state_unavailable")):
            self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 0,
                                              "reason": "state_unavailable"})
        self.assertFalse((self.srv.GOALS_SCRIPTS / "demo-line" / "ran").exists())
        self.assertFalse(control_cards.state_path(self.srv).exists())

    def test_timeout_kills_the_whole_process_group(self):
        self.enable()
        self.install('(sleep 300 & echo $! > "$HOME/child.pid"); sleep 300')
        with mock.patch.object(control_cards, "SCRIPT_TIMEOUT", 1.0):
            started = time.monotonic()
            self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 1, "reason": None})
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual(self.view()["error"], "script_timeout")
        child = int((self.srv.GOALS_SCRIPTS / "demo-line" / "child.pid").read_text().strip())
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.kill(child, 0)
            except ProcessLookupError:
                break
            time.sleep(0.1)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_output_is_bounded(self):
        self.enable()
        self.install('printf \'%s\\n\' \'{"current": 2}\'\n'
                     'for i in $(seq 1 20000); do echo "noise-$i"; done')
        started = time.monotonic()
        self.assertEqual(self.refresh()["failed"], 1)
        self.assertLess(time.monotonic() - started, 20)
        self.assertEqual(self.view()["error"], "output_too_large")
        # stderr is diagnostic only: filling it to the cap closes that pipe (the
        # writer gets EPIPE) and the run still succeeds on its stdout line.
        self.install('yes warn >&2\nprintf \'%s\\n\' \'{"current": 3}\'')
        self.assertEqual(self.refresh(NOW + control_cards.SCRIPT_RETRY_MS),
                         {"refreshed": 1, "failed": 0, "reason": None})
        self.assertEqual(self.view()["current"], 3)
        self.assertNotIn("warn", control_cards.state_path(self.srv).read_text(encoding="utf-8"))

    def test_output_contract_on_the_first_line(self):
        self.enable()
        too_long = json.dumps({"current": 2, "detail": "x" * 121})
        cases = [("bad_json", "echo not-json"),
                 ("bad_output", "echo '{\"current\": true}'"),
                 ("bad_output", "echo '{\"current\": \"2\"}'"),
                 ("bad_output", "echo '{\"current\": NaN}'"),
                 ("bad_output", "echo '{\"current\": 1e16}'"),
                 ("bad_output", "echo '{}'"),
                 ("bad_output", "echo '%s'" % too_long),
                 ("bad_json", "echo; echo '{\"current\": 2}'")]
        for code, body in cases:
            with self.subTest(body=body):
                self.install(body)
                self.assertEqual(self.refresh()["failed"], 1, body)
                self.assertEqual(self.view()["error"], code)
                control_cards.state_path(self.srv).unlink()
        # Later lines are ignored.
        self.install('printf \'%s\\n\' \'{"current": 5}\' "trailing" ""')
        self.assertEqual(self.refresh()["refreshed"], 1)
        self.assertEqual(self.view()["current"], 5)

    def test_nonzero_exit_keeps_the_previous_value(self):
        self.enable()
        self.install('printf \'%s\\n\' \'{"current": 2, "detail": "ok"}\'')
        self.assertEqual(self.refresh()["refreshed"], 1)
        self.install('printf \'%s\\n\' \'{"current": 9}\'; exit 3')
        later = NOW + 25 * self.HOUR   # stale, hence due
        self.assertEqual(self.refresh(later), {"refreshed": 0, "failed": 1, "reason": None})
        view = control_cards.views(
            self.srv, control_cards.ledger_declarations(self.srv.PORTFOLIO_FILE)[0], now_ms=later
        )[0]["demo-line"][0]
        # The old value survives the failure (still `met`), flagged by error and staleness.
        self.assertEqual((view["current"], view["trackStatus"], view["error"], view["freshness"]),
                         (2, "met", "nonzero_exit", "stale"))
        self.assertEqual(control_cards.goal_reasons([view]), ["goal_stale"])
        entry = control_cards.load_state(self.srv)[0]["demo-line/tenant-live"]
        self.assertEqual((entry["checkedAt"], entry["lastAttemptAt"], entry["lastSuccessAt"]),
                         (NOW, later, NOW))

    def test_due_logic_and_failure_backoff(self):
        self.enable()
        self.install('printf \'%s\\n\' \'{"current": 2}\'')
        self.assertEqual(self.refresh(NOW)["refreshed"], 1)
        # Fresh inside its 24h cadence: nothing to do.
        self.assertEqual(self.refresh(NOW + self.HOUR), {"refreshed": 0, "failed": 0, "reason": None})
        self.assertEqual(self.refresh(NOW + 25 * self.HOUR)["refreshed"], 1)
        self.install('exit 7')
        failed_at = NOW + 50 * self.HOUR
        self.assertEqual(self.refresh(failed_at)["failed"], 1)
        # A failed attempt is not retried before the backoff window.
        self.assertEqual(self.refresh(failed_at + 60_000), {"refreshed": 0, "failed": 0, "reason": None})
        self.assertEqual(self.refresh(failed_at + control_cards.SCRIPT_RETRY_MS)["failed"], 1)

    def test_declaration_change_invalidates_and_re_evaluates(self):
        self.enable()
        self.install('printf \'%s\\n\' \'{"current": 2}\'')
        self.assertEqual(self.refresh()["refreshed"], 1)
        document = json.loads(self.srv.PORTFOLIO_FILE.read_text(encoding="utf-8"))
        document["lines"][0]["goals"][0]["target"] = 5
        self.srv.PORTFOLIO_FILE.write_text(json.dumps(document), encoding="utf-8")
        view = self.view()
        self.assertEqual((view["current"], view["trackStatus"], view["freshness"]),
                         (None, "unknown", "none"))
        self.assertEqual(self.refresh(NOW + 60_000)["refreshed"], 1)
        self.assertEqual((self.view()["trackStatus"], self.view()["freshness"]), ("unmet", "fresh"))

    def test_runs_serially_without_holding_the_state_lock(self):
        self.enable()
        self.install('sleep 0.8; printf \'%s\\n\' \'{"current": 2}\'')
        results = []
        worker = threading.Thread(target=lambda: results.append(self.refresh()))
        worker.start()
        time.sleep(0.2)
        try:
            # A second pass does not pile up, and the manual endpoint is not blocked.
            self.assertEqual(self.refresh(), {"refreshed": 0, "failed": 0, "reason": "busy"})
            started = time.monotonic()
            control_cards.set_manual_current(self.srv, "demo-line", "signoffs", 1, "", NOW)
            self.assertLess(time.monotonic() - started, 0.4)
        finally:
            worker.join(timeout=10)
        self.assertEqual(results, [{"refreshed": 1, "failed": 0, "reason": None}])

    def test_watcher_evaluates_only_while_both_switches_are_on(self):
        self.enable(watcher=False)
        target = self.install('echo x >> "$HOME/runs"; printf \'%s\\n\' \'{"current": 2}\'')
        runs = target.parent / "runs"
        with mock.patch.object(control_cards, "WATCHER_SECS", 0.05):
            thread = control_cards.start_watcher(self.srv)
            self.assertIs(thread, control_cards.start_watcher(self.srv))
            # Ticks pass with the watcher off: nothing is evaluated.
            time.sleep(0.3)
            self.assertFalse(runs.exists())
            self.enable(watcher=True)
            deadline = time.monotonic() + 5
            while self.view()["current"] is None and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertEqual(self.view()["current"], 2)
            self.assertEqual(runs.read_text(encoding="utf-8").splitlines(), ["x"])
            # `watcher` off again: the value stays, later ticks evaluate nothing.
            self.enable(watcher=False)
            control_cards.state_path(self.srv).unlink()
            time.sleep(0.3)
            self.assertIsNone(self.view()["current"])
            self.assertEqual(runs.read_text(encoding="utf-8").splitlines(), ["x"])
            self.assertTrue(thread.is_alive())


class Viewer:
    def __init__(self):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.port = self.httpd.server_address[1]
        self.httpd_thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.httpd_thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def api(port, path, method="GET", token=TOKEN, body=None, raw=None):
    import http.client

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    hdrs = {"User-Agent": "GoalsTest/1.0"}
    if token is not None:
        hdrs["Authorization"] = "Bearer " + token
    payload = raw if raw is not None else (
        json.dumps(body).encode("utf-8") if body is not None else None)
    if payload is not None:
        hdrs["Content-Type"] = "application/json"
    conn.request(method, path, body=payload, headers=hdrs)
    res = conn.getresponse()
    data = res.read()
    status = res.status
    conn.close()
    try:
        return status, json.loads(data.decode("utf-8"))
    except ValueError:
        return status, {"raw": data[:80].decode("utf-8", "replace")}


CURRENT = "/api/v1/portfolio/lines/demo-line/goals/%s/current"


class GoalHttpApi(unittest.TestCase):
    """`GET /portfolio` goal fields and the manual-current endpoint over HTTP."""

    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory(prefix="pi-goals-api-")
        cls.root = pathlib.Path(cls._tmp.name)
        cls.portfolio = cls.root / "portfolio.json"
        cls.state = cls.root / "goals-state.json"
        cls.devices = server.TOKEN_FILE.parent / "devices.json"
        cls.viewer = Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()
        cls._tmp.cleanup()

    def setUp(self):
        self.portfolio.write_text(json.dumps(DEMO_PORTFOLIO, ensure_ascii=False), encoding="utf-8")
        self.state.unlink(missing_ok=True)
        self._devices = self.devices.read_bytes() if self.devices.exists() else None
        self.devices.write_text(json.dumps({"devices": [
            {"id": "fixture-readonly", "name": "Readonly Device", "token": READONLY_TOKEN,
             "caps": "readonly", "createdAt": 1700000002000}]}), encoding="utf-8")
        self.scripts = self.root / "goals-scripts"
        self.scripts_config = self.root / "goals.json"
        shutil.rmtree(self.scripts, ignore_errors=True)
        self.scripts_config.unlink(missing_ok=True)
        self._patches = [mock.patch.object(server, "PORTFOLIO_FILE", self.portfolio),
                         mock.patch.object(server, "GOALS_STATE", self.state, create=True),
                         mock.patch.object(server, "GOALS_SCRIPTS", self.scripts, create=True),
                         mock.patch.object(server, "GOALS_CONFIG", self.scripts_config, create=True)]
        for patch in self._patches:
            patch.start()

    def tearDown(self):
        for patch in self._patches:
            patch.stop()
        server.api.clear_api_caches()
        if self._devices is None:
            self.devices.unlink(missing_ok=True)
        else:
            self.devices.write_bytes(self._devices)

    def portfolio_line(self, token=TOKEN):
        status, payload = api(self.viewer.port, "/api/v1/portfolio", token=token)
        self.assertEqual(status, 200, payload)
        self.assertEqual(SchemaValidator().validate(payload, "PortfolioResponse"), [])
        return payload["lines"][0]

    def test_get_portfolio_carries_goals_and_rules(self):
        line = self.portfolio_line()
        self.assertEqual([item["id"] for item in line["goals"]], ["tenant-live", "signoffs"])
        self.assertIsNone(line["goalsError"])
        self.assertEqual(line["autoloopRules"], ["e2e-rule"])
        for view in line["goals"]:
            self.assertEqual(tuple(view), control_cards.VIEW_KEYS)
            self.assertIn(view["trackStatus"], control_cards.TRACK_STATUSES)
            self.assertIn(view["freshness"], control_cards.FRESHNESS)
        self.assertEqual(line["derived"]["attentionReasons"], LEDGER_REASONS)
        readonly = self.portfolio_line(token=READONLY_TOKEN)
        self.assertEqual([item["id"] for item in readonly["goals"]], ["tenant-live", "signoffs"])

    def test_script_goal_value_reaches_the_portfolio_once_evaluated(self):
        (self.scripts / "demo-line").mkdir(parents=True, mode=0o700)
        self.scripts.chmod(0o700)
        (self.scripts / "demo-line" / "tenant-live").write_text(
            "#!/bin/bash\nprintf '%s\\n' '{\"current\": 2}'\n", encoding="utf-8")
        before = self.portfolio_line()["goals"][0]
        self.assertEqual((before["current"], before["trackStatus"], before["freshness"]),
                         (None, "unknown", "none"))
        self.scripts_config.write_text(json.dumps({"scriptEvaluation": True}), encoding="utf-8")
        self.assertEqual(control_cards.refresh_due(server, now_ms=NOW)["refreshed"], 1)
        after = self.portfolio_line()["goals"][0]
        self.assertEqual((after["current"], after["trackStatus"], after["freshness"], after["error"]),
                         (2, "met", "fresh", None))
        self.assertEqual(after["checkedAt"], NOW)
        self.assertEqual(self.portfolio_line()["derived"]["attentionReasons"], LEDGER_REASONS)
        readonly = next(item for item in self.portfolio_line(token=READONLY_TOKEN)["goals"]
                        if item["id"] == "tenant-live")
        self.assertEqual((readonly["current"], readonly["trackStatus"]), (2, "met"))

    def test_manual_current_round_trip_and_attention(self):
        status, payload = api(self.viewer.port, CURRENT % "signoffs", "POST",
                              body={"current": 0, "detail": "还没人确认"})
        self.assertEqual((status, payload["ok"]), (200, True))
        self.assertEqual(SchemaValidator().validate(payload, "PortfolioGoalUpdateResponse"), [])
        self.assertEqual((payload["goal"]["trackStatus"], payload["goal"]["freshness"]),
                         ("unmet", "fresh"))
        line = self.portfolio_line()
        self.assertEqual(line["derived"]["attentionReasons"], LEDGER_REASONS + ["goal_unmet"])
        status, payload = api(self.viewer.port, CURRENT % "signoffs", "POST", body={"current": 1})
        self.assertEqual(payload["goal"]["trackStatus"], "met")
        self.assertEqual(self.portfolio_line()["derived"]["attentionReasons"], LEDGER_REASONS)

    def test_goal_error_table_over_http(self):
        current = CURRENT % "signoffs"
        self.assertEqual(api(self.viewer.port, CURRENT % "tenant-live", "POST", body={"current": 1}),
                         (409, {"ok": False, "error": "goal_not_manual"}))
        self.assertEqual(api(self.viewer.port, "/api/v1/portfolio/lines/nope/goals/signoffs/current",
                             "POST", body={"current": 1})[0], 404)
        self.assertEqual(api(self.viewer.port, CURRENT % "nope", "POST", body={"current": 1})[1]["error"],
                         "goal_not_found")
        for body in ({"current": True}, {"current": "1"}, {"current": 2e15}, {"detail": "x" * 121},
                     {"current": float("nan")}, {}):
            status, payload = api(self.viewer.port, current, "POST", body=body)
            self.assertEqual((status, payload), (400, {"ok": False, "error": "invalid_request"}), body)
        # `1e999` is valid JSON that Python reads as infinity.
        status, payload = api(self.viewer.port, current, "POST", raw=b'{"current": 1e999}')
        self.assertEqual((status, payload["error"]), (400, "invalid_request"))
        status, payload = api(self.viewer.port, current, "POST", raw=b'{"current": ')
        self.assertEqual(status, 400)
        status, payload = api(self.viewer.port, current, "POST", raw=b'{"current": 1, "detail": "' +
                              b"x" * 17000 + b'"}')
        self.assertEqual((status, payload["error"]), (413, "too_large"))
        self.assertFalse(self.state.exists())

    def test_readonly_cannot_set_current(self):
        status, payload = api(self.viewer.port, CURRENT % "signoffs", "POST", token=READONLY_TOKEN,
                              body={"current": 1})
        self.assertEqual((status, payload), (403, {"ok": False, "error": "readonly"}))
        self.assertFalse(self.state.exists())
        self.assertEqual(api(self.viewer.port, CURRENT % "signoffs", "POST", token=None,
                             body={"current": 1})[0], 401)

    def test_invalid_goal_reports_goals_error(self):
        document = json.loads(self.portfolio.read_text(encoding="utf-8"))
        document["lines"][0]["goals"][1]["cadenceHours"] = 0
        self.portfolio.write_text(json.dumps(document), encoding="utf-8")
        line = self.portfolio_line()
        self.assertEqual((line["goals"], line["goalsError"]), ([], "invalid_cadence"))
        self.assertEqual(api(self.viewer.port, CURRENT % "signoffs", "POST", body={"current": 1})[1]["error"],
                         "goal_not_found")


if __name__ == "__main__":
    unittest.main()
