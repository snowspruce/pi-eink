"""Rendering, parsing and small-helper tests.

These cover the layers the HTTP tests only touch incidentally: markdown -> html,
one row -> one message block, the session picker, the approval block, the trust
helpers, and the session-resolution glue. Assertions are on behaviour (what the
page would show), not on call counts.
"""

import json
import os
import pathlib
import re
import shutil
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_server as base  # noqa: E402  (sets up the temp HOME first)

server = base.server
EINK = base.EINK
SID = "aaaabbbb-1111-2222-3333-444455556666"


def write_session(folder: str, name: str, rows: list) -> pathlib.Path:
    d = server.SESSIONS / folder
    d.mkdir(parents=True, exist_ok=True)
    p = d / name
    p.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
    return p


def clean(folder: str) -> None:
    shutil.rmtree(server.SESSIONS / folder, ignore_errors=True)


class DeviceKind(unittest.TestCase):
    """Which sheet a request gets. The phone and the Kindle must never share one:
    the Kindle's sheet is 2px pure black/white tuned on a 511px 16-grey panel."""

    IPHONE = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 "
              "(KHTML, like Gecko) Version/26.6 Mobile/15E148 Safari/604.1")
    KINDLE_VOYAGE = ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/534.24 "
                     "(KHTML, like Gecko) Chrome/11.0.696.34 Safari/534.24")
    KINDLE_OLD = "kindle build/"

    def test_an_iphone_is_a_phone(self):
        self.assertEqual(server.device_kind(self.IPHONE), "phone")

    def test_the_kindle_build_ua_is_the_kindle(self):
        self.assertEqual(server.device_kind(self.KINDLE_OLD), "kindle")

    def test_the_desktop_chrome_ua_the_voyage_reports_is_not_a_phone(self):
        # it carries no "Kindle" token at all - what matters is that it never
        # lands in the phone branch and gets the e-ink sheet
        self.assertNotEqual(server.device_kind(self.KINDLE_VOYAGE), "phone")

    def test_a_kindle_ua_that_also_says_android_is_still_the_kindle(self):
        ua = "Mozilla/5.0 (Linux; Android 4.4; KFTHWI Build/xxx; wv) Kindle/3.0"
        self.assertEqual(server.device_kind(ua), "kindle")

    def test_the_kiosk_webview_default_ua_is_not_a_phone(self):
        """Kiosk.java sets no User-Agent: the stock Android WebView string says
        "Android" and never says "Kindle". Treating it as a phone would give the
        e-ink panel the charcoal night sheet and 17px text, dark by default."""
        ua = ("Mozilla/5.0 (Linux; Android 4.4.3; KFTHWI Build/KTU84M; wv) "
              "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 "
              "Chrome/30.0.0.0 Safari/537.36")
        self.assertNotEqual(server.device_kind(ua), "phone")
        self.assertNotIn("#1c1c1e", server.page_css(21, True, server.device_kind(ua)))

    def test_an_android_phone_is_still_a_phone(self):
        ua = ("Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")
        self.assertEqual(server.device_kind(ua), "phone")

    def test_an_android_tablet_falls_back_to_the_e_ink_sheet(self):
        # no "Mobile": browsers on tablets/webviews do not promise a phone layout
        ua = ("Mozilla/5.0 (Linux; Android 13; SM-X700) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/120.0 Safari/537.36")
        self.assertNotEqual(server.device_kind(ua), "phone")

    def test_curl_and_an_unknown_agent_get_the_plain_sheet(self):
        self.assertEqual(server.device_kind("curl/8.7.1"), "curl")
        self.assertEqual(server.device_kind("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"),
                         "other")

    def test_the_phone_sheet_replaces_the_e_ink_one_instead_of_patching_it(self):
        phone = server.page_css(17, True, "phone")
        kindle = server.page_css(21, True, "kindle")
        self.assertIn("body { background: #1c1c1e; color: #ececf0; }", phone)
        self.assertNotIn("body { background: #000; color: #fff; }", phone)
        self.assertIn("body { background: #000; color: #fff; }", kindle)
        self.assertNotIn("#1c1c1e", kindle)

    def test_the_phone_font_default_differs_from_the_kindle_one(self):
        self.assertIn("font-size: 17px", server.page_css(17, False, "phone"))
        self.assertEqual(server.FS_DEFAULT_PHONE, 17)
        self.assertEqual(server.FS_DEFAULT_OTHER, 21)


class ResultLine(unittest.TestCase):
    """The outcome line under the input box must not leave its box behind.

    It is created on demand ("sent", "failed"), then cleared after 5 s. Clearing used to
    set textContent = "" and keep the element: 20px min-height + 6px padding = 26 CSS px
    of blank under the input, a whole text line on a 511px e-ink screen, for the rest of
    the page's life. Measured on the device: input bottom border at y=1266, footer top
    border at y=1321 (dpr 2.1) = 26 CSS px.
    """

    def test_the_empty_outcome_box_collapses(self):
        self.assertIn("#result:empty", server.CSS)
        self.assertIn("display: none", server.CSS.split("#result:empty")[1].split("}")[0])
        # and the 5 s cleanup removes the node instead of emptying it
        self.assertIn("removeChild(node)", server.SHELL)
        self.assertNotIn('node.textContent = ""', server.SHELL)


class BridgeNote(unittest.TestCase):
    """The status line must describe the session the page shows, not the bridge that
    registered last (bridge.json) - two parallel pi sessions made it lie."""

    def setUp(self):
        self.path = write_session("--bridgenote--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "m", "timestamp": "t",
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
        ])

    def tearDown(self):
        clean("--bridgenote--")

    def _status(self, port, agent_state):
        with mock.patch.object(server, "agent_state", lambda _p=0: agent_state):
            return server.render(self.path, 20, False, False, port=port)[2]

    def test_live_bridge_for_this_session_says_nothing(self):
        status = self._status(8123, {"idle": True})
        self.assertNotIn("bridge", status)

    def test_no_bridge_for_this_session_is_reported(self):
        self.assertIn("bridge 未激活", self._status(0, None))

    def test_registered_but_silent_bridge_is_reported_as_stale(self):
        self.assertIn("bridge 旧版", self._status(8123, None))


class Markdown(unittest.TestCase):
    def test_bold_italic_strike_and_code(self):
        out = server.md("**b** *i* ~~s~~ `c`")
        for frag in ("<b>b</b>", "<i>i</i>", "<s>s</s>", "<code>c</code>"):
            self.assertIn(frag, out)

    def test_code_span_is_not_italicised(self):
        # a `*` inside backticks must survive as text
        out = server.inline("`a*b*c`")
        self.assertIn("<code>a*b*c</code>", out)
        self.assertNotIn("<i>", out)

    def test_links_become_underlined_text(self):
        self.assertIn("<u>docs</u>", server.inline("[docs](http://example.com/x)"))

    def test_html_in_input_is_escaped(self):
        out = server.inline("<script>alert(1)</script>")
        self.assertNotIn("<script>", out)
        self.assertIn("&lt;script&gt;", out)

    def test_headings_bullets_numbers_rules_quotes(self):
        html = server.md("# H1\n## H2\n\n- a\n- b\n\n1. one\n2. two\n\n---\n\n> quoted\n")
        self.assertIn("<h2>H1</h2>", html)      # one level down: it is a message, not a document
        self.assertIn("<h3>H2</h3>", html)
        self.assertIn("<li>a</li>", html)
        self.assertIn("<ol>", html)
        self.assertIn("<hr>", html)
        self.assertIn("<blockquote>quoted</blockquote>", html)

    def test_fenced_block_is_escaped_and_preformatted(self):
        html = server.md("```\nif a < b:\n    pass\n```\n")
        self.assertIn("<pre>", html)
        self.assertIn("a &lt; b", html)

    def test_single_line_fence_becomes_a_block(self):
        html = server.md("```ls -la```")
        self.assertIn("<pre>ls -la</pre>", html)

    def test_table_rendering_and_escaped_pipes(self):
        table = "| a | b |\n|---|---|\n| 1 \\| x | 2 |\n"
        html = server.md(table)
        self.assertIn("<table>", html)
        self.assertIn("1 | x", html)

    def test_table_cells_keeps_pipes_inside_code_spans(self):
        self.assertEqual(server.table_cells("| a `x|y` b | c |"), ["a `x|y` b", "c"])

    def test_table_cells_strips_outer_pipes_and_spaces(self):
        self.assertEqual(server.table_cells("|  one  |  two |"), ["one", "two"])

    def test_crlf_does_not_leak_into_output(self):
        self.assertNotIn("\r", server.md("a\r\nb\r\n"))

    def test_empty_and_none_input(self):
        # an empty message still gets a body div: the page digest must not change shape
        self.assertEqual(server.md(""), '<div class="body"></div>')
        self.assertEqual(server.md(None), '<div class="body"></div>')


class BlockText(unittest.TestCase):
    def test_text_thinking_and_toolcall(self):
        self.assertEqual(server.block_text({"type": "text", "text": "hi"}), ("text", "hi"))
        kind, text = server.block_text({"type": "thinking", "thinking": "hmm"})
        self.assertEqual(kind, "thinking")
        self.assertIn("hmm", text)
        kind, text = server.block_text({"type": "toolCall", "name": "bash", "arguments": {"cmd": "ls"}})
        self.assertEqual(kind, "toolcall")
        self.assertIn("bash", text)
        self.assertIn("ls", text)

    def test_unknown_block_falls_back_to_json(self):
        kind, text = server.block_text({"type": "weird", "v": 1})
        self.assertEqual(kind, "weird")
        self.assertIn('"v"', text)


class Rows(unittest.TestCase):
    def test_compaction_marker_shows_token_count(self):
        res = server.build_row({"type": "compaction", "tokensBefore": 12000}, 0, False, False)
        self.assertIn("上下文已压缩", res[1])
        self.assertIn("12k", res[1])

    def test_compaction_marker_without_count(self):
        res = server.build_row({"type": "compaction"}, 0, False, False)
        self.assertIn("上下文已压缩", res[1])
        self.assertNotIn("tokens", res[1])

    def test_english_language_marker(self):
        res = server.build_row({"type": "compaction"}, 0, False, False, "en")
        self.assertIn("context compacted", res[1])

    def test_non_message_rows_render_nothing(self):
        self.assertFalse(server.build_row({"type": "session"}, 0, False, False))
        self.assertFalse(server.build_row({"type": "message", "message": "not a dict"}, 0, False, False))
        self.assertFalse(server.build_row({"type": "message", "message": {"role": "system"}}, 0, False, False))

    def test_tool_result_hidden_unless_tools_enabled(self):
        row = {"type": "message", "id": "t1",
               "message": {"role": "toolResult", "toolName": "bash",
                           "content": [{"type": "text", "text": "out"}]}}
        self.assertFalse(server.build_row(row, 0, False, False))
        res = server.build_row(row, 0, False, True)
        self.assertIn("out", res[1])
        self.assertIn('class="mono "', res[1])

    def test_tool_result_error_class(self):
        row = {"type": "message", "id": "t2",
               "message": {"role": "toolResult", "toolName": "bash", "isError": True,
                           "content": [{"type": "text", "text": "boom"}]}}
        self.assertIn("mono err", server.build_row(row, 0, False, True)[1])

    def test_thinking_hidden_unless_enabled(self):
        row = {"type": "message", "id": "th",
               "message": {"role": "assistant", "content": [{"type": "thinking", "thinking": "deep"}]}}
        self.assertFalse(server.build_row(row, 0, False, False))
        self.assertIn("[thinking]", server.build_row(row, 0, True, False)[1])

    def test_tool_call_block(self):
        row = {"type": "message", "id": "tc",
               "message": {"role": "assistant",
                           "content": [{"type": "toolCall", "name": "read", "arguments": {"p": "x"}}]}}
        self.assertIn('class="toolname"', server.build_row(row, 0, False, True)[1])

    def test_user_and_assistant_labels(self):
        user = {"type": "message", "id": "u", "message": {"role": "user", "content": "hey"}}
        assistant = {"type": "message", "id": "a", "message": {"role": "assistant", "content": "yo"}}
        self.assertIn(">you<", server.build_row(user, 0, False, False)[1])
        self.assertIn(">agent<", server.build_row(assistant, 0, False, False)[1])

    def test_long_text_is_clipped(self):
        row = {"type": "message", "id": "long",
               "message": {"role": "assistant", "content": "x" * 5000}}
        self.assertIn("clipped", server.build_row(row, 0, False, False)[1])


class LoadRows(unittest.TestCase):
    def test_bad_lines_are_skipped(self):
        p = server.SESSIONS / "--load--" / "s.jsonl"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text('{"type":"message"}\nnot json\n\n{"type":"session"}\n')
        try:
            rows, _totals = server.load_rows(p)
            self.assertEqual(len(rows), 2)
        finally:
            clean("--load--")

    def test_missing_file_yields_nothing(self):
        rows, totals = server.load_rows(pathlib.Path("/nonexistent/nope.jsonl"))
        self.assertEqual(rows, [])
        self.assertEqual(totals["input"], 0)


class RenderPage(unittest.TestCase):
    def setUp(self):
        self.path = write_session("--render--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "m1", "timestamp": "t1",
             "message": {"role": "user", "content": [{"type": "text", "text": "hello"}]}},
            {"type": "message", "id": "m2", "timestamp": "t2",
             "message": {"role": "assistant", "usage": {"input": 100, "output": 20,
                                                        "cacheRead": 50, "cost": {"total": 0.5}},
                         "content": [{"type": "text", "text": "world"}]}},
        ])

    def tearDown(self):
        clean("--render--")

    def test_fragment_status_and_foot(self):
        digest, frag, status, foot, items, busy = server.render(self.path, 20, False, False)
        self.assertIn("hello", frag)
        self.assertIn("world", frag)
        self.assertIn("↑100", status)
        # the dollar total is deliberately not on the page any more
        self.assertNotIn("$", status)
        self.assertIn("重绘", foot)
        self.assertFalse(busy)
        self.assertEqual(len(items), 2)
        self.assertTrue(digest)

    def test_non_string_text_block_does_not_break_the_page(self):
        """A session row whose text block is a JSON object used to 500 the whole page."""
        path = write_session("--render-obj--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "m1", "timestamp": "t1",
             "message": {"role": "assistant",
                         "content": [{"type": "text", "text": {"weird": "object"}}]}},
        ])
        try:
            _d, frag, _s, _f, _i, _b = server.render(path, 20, False, False)
            self.assertIn("weird", frag)      # rendered as JSON, not a crash
        finally:
            clean("--render-obj--")

    def test_limit_keeps_the_tail(self):
        _d, frag, _s, _f, items, _b = server.render(self.path, 1, False, False)
        self.assertEqual(len(items), 1)
        self.assertIn("world", frag)
        self.assertNotIn("hello", frag)

    def test_busy_state_replaces_the_last_agent_card_with_a_spinner(self):
        with mock.patch.object(server, "agent_state", lambda _p=0: {"idle": False}):
            _d, frag, _s, _f, _i, busy = server.render(self.path, 20, False, False, port=1)
        self.assertTrue(busy)
        self.assertTrue(any(frame in frag for frame in server.SPIN))

    def test_busy_digest_is_stable_so_the_client_animates_the_spinner(self):
        # The frame used to be baked in, which made every tick a server round trip plus a
        # whole-card rewrite. If the digest starts changing with time again, this breaks.
        with mock.patch.object(server, "agent_state", lambda _p=0: {"idle": False}):
            d1, frag, _s, _f, _i, _b = server.render(self.path, 20, False, False, port=1)
            d2 = server.render(self.path, 20, False, False, port=1)[0]
        self.assertEqual(d1, d2)
        self.assertIn('class="spin"', frag)

    def test_busy_with_no_agent_card_yet_appends_one(self):
        path = write_session("--render2--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "u1", "timestamp": "t1",
             "message": {"role": "user", "content": [{"type": "text", "text": "go"}]}},
        ])
        try:
            with mock.patch.object(server, "agent_state", lambda _p=0: {"idle": False}):
                _d, frag, _s, _f, _i, busy = server.render(path, 20, False, False, port=1)
            self.assertTrue(busy)
            self.assertIn('class="role assistant"', frag)
        finally:
            clean("--render2--")

    # ---- 「现在在干什么」那一行（手机专用，不参与 digest） -------------------
    def test_running_activity_shows_the_pending_tool(self):
        rows = [
            {"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": "go"}]}},
            {"type": "message", "message": {"role": "assistant", "content": [
                {"type": "thinking", "thinking": "先看看文件"},
                {"type": "toolCall", "id": "c1", "name": "bash",
                 "arguments": {"command": "ls -la /tmp"}}]}},
        ]
        line, kind = server.running_activity_info(rows)
        self.assertTrue(line.startswith("\u25b8 "), line)
        self.assertIn("bash", line)
        self.assertIn("ls -la /tmp", line)
        self.assertEqual(kind, "tool")
        self.assertEqual(server.running_activity(rows), line)

    def test_running_activity_skips_a_finished_tool_for_the_decision(self):
        rows = [
            {"type": "message", "message": {"role": "assistant", "content": [
                {"type": "thinking", "thinking": "先看看文件"},
                {"type": "toolCall", "id": "c1", "name": "bash", "arguments": {"command": "ls"}}]}},
            {"type": "message", "message": {"role": "toolResult", "toolName": "bash",
                                            "toolCallId": "c1",
                                            "content": [{"type": "text", "text": "ok"}]}},
        ]
        line, kind = server.running_activity_info(rows)
        self.assertIn("先看看文件", line)
        self.assertNotIn("bash", line)
        self.assertEqual(kind, "thinking")

    def test_running_activity_does_not_leak_the_previous_turn(self):
        # 新消息刚发出去、本轮 assistant 还没产出：不能把上一轮的思考当成「现在」
        rows = [
            {"type": "message", "message": {"role": "assistant", "content": [
                {"type": "thinking", "thinking": "上一轮的思考"}]}},
            {"type": "message", "message": {"role": "user",
                                            "content": [{"type": "text", "text": "新一轮问题"}]}},
        ]
        self.assertEqual(server.running_activity(rows), "")

    def test_running_activity_is_empty_when_nothing_was_produced_yet(self):
        rows = [{"type": "message", "message": {"role": "user",
                                                "content": [{"type": "text", "text": "go"}]}}]
        self.assertEqual(server.running_activity(rows), "")

    def test_running_agent_duration_is_rounded_to_5s(self):
        """现算的时长要按 5 秒取整，否则 digest 每轮都变、/data 每次回完整 payload。"""
        now = int(time.time() * 1000)
        raw = [{"label": "a", "state": "running", "startedAt": now - 12500}]
        first = server._wf_agents(raw)[0]["ms"]
        time.sleep(0.25)
        second = server._wf_agents(raw)[0]["ms"]
        self.assertEqual(first % 5000, 0)
        self.assertEqual(first, second)
        self.assertEqual(server._wf_elapsed(first), "00:10")

    def test_workflow_phase_is_not_marked_done_while_agents_are_queued_or_absent(self):
        """queued / 还没起 agent 的 phase 不能显示 ✓（曾把 else 当成 completed）。"""
        w = {"name": "wf", "state": "running", "phase": "P",
             "history": [{"phase": "P", "after": 0}],
             "agents": [{"label": "a", "state": "queued", "model": "", "tokens": 0, "cost": 0, "ms": 0}],
             "tokens": 0, "cost": 0, "ms": 0}
        html = server._wf_rich(w)
        self.assertNotIn("\u2713", html)
        self.assertIn("\u00b7 P \u00b7 0/1", html)
        empty = dict(w, agents=[])
        html0 = server._wf_rich(empty)
        self.assertNotIn("\u2713", html0)
        self.assertIn("\u00b7 P \u00b7 0/0", html0)

    def test_workflow_text_is_escaped_and_bad_sid_is_ignored(self):
        """state.json 里的名字/标签是不可信文本；sid 不能借 active_workflows 穿越路径。"""
        wdir = pathlib.Path(os.environ["HOME"]) / ".pi/workflows/projects/proj-1/sessions" / SID / "runs" / "r1"
        wdir.mkdir(parents=True, exist_ok=True)
        payload = {
            "workflowName": "<img src=x onerror=alert(1)>", "state": "running", "phase": "P<1>",
            "phaseHistory": [{"phase": "P<1>", "after": 0}],
            "agents": [{"label": "<script>alert(2)</script>", "state": "running",
                        "model": {"model": "m<x>", "thinking": "high"},
                        "accounting": {"input": 1, "output": 1, "cost": 0}}],
            "usage": {"tokens": 2, "costUsd": 0, "durationMs": 1000},
        }
        try:
            (wdir / "state.json").write_text(json.dumps(payload))
            _d, frag, *_ = server.render(self.path, 20, False, False, sid=SID, kind="phone")
            self.assertNotIn("<img src=x", frag)
            self.assertNotIn("<script>alert(2)", frag)
            self.assertNotIn("m<x>", frag)
            self.assertIn("&lt;script&gt;", frag)
            # 穿越路径的 sid 不进入文件系统
            self.assertEqual(server.active_workflows("../../../../tmp"), [])
            self.assertEqual(server.active_workflows("proj/../x"), [])
        finally:
            shutil.rmtree(wdir.parents[4], ignore_errors=True)

    def test_bg_panel_on_phone_with_kill_only_on_full_network(self):
        state = {"idle": False, "bg": [
            {"id": "b1", "name": "构建<1>", "status": "running",
             "startTime": int(time.time() * 1000) - 12000, "endTime": 0, "error": ""},
            {"id": "b0", "name": "完成项", "status": "completed",
             "startTime": 1000, "endTime": 61000, "error": "boom<x>"},
        ]}
        with mock.patch.object(server, "agent_state", lambda _p: state):
            _d, _f, _s, _f2, items, _b = server.render(self.path, 20, False, False,
                                                       sid=SID, kind="phone")
            html = dict(items)["bg"]
            self.assertIn("1 \u8fd0\u884c\u4e2d / 2", html)
            self.assertIn("构建&lt;1&gt;", html)
            self.assertIn("wf-dots", html)
            self.assertIn("/bglog?s=%s&amp;id=b1" % SID, html)
            self.assertIn('/act/bgkill?s=%s' % SID, html)
            self.assertIn('name="id" value="b1"', html)
            self.assertIn("01:00", html)
            self.assertIn("boom&lt;x&gt;", html)
            _d, _f, _s, _f2, kindle_items, _b = server.render(self.path, 20, False, False, sid=SID)
            self.assertFalse(any(k == "bg" for k, _h in kindle_items))
        with mock.patch.object(server, "agent_state", lambda _p: state):
            _d, _f, _s, _f2, ro_items, _b = server.render(self.path, 20, False, False,
                                                          sid=SID, caps="readonly", kind="phone")
            ro_html = dict(ro_items)["bg"]
            self.assertIn("/bglog?", ro_html)
            self.assertNotIn("/act/bgkill", ro_html)

    def test_bg_logs_page_escapes_log_text(self):
        page = server.bg_logs_page("<script>x</script>\nline2", "/?s=1", True, "phone", "zh")
        self.assertIn("&lt;script&gt;x&lt;/script&gt;", page)
        self.assertIn("line2", page)
        self.assertIn('href="/?s=1"', page)
        self.assertNotIn("<script>x", page)

    def test_background_task_notification_card_on_phone(self):
        path = write_session("--render-bg--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "custom_message", "id": "cm1", "customType": "background-task-notification",
             "display": True, "content": "<background-task-notification>...",
             "details": {"id": "b1ce4c57e", "name": "下载<包>", "status": "completed",
                         "exitCode": 0, "startTime": 1000, "endTime": 61000,
                         "outputPath": ".pi/tasks/x.output", "command": "curl x"}},
            {"type": "custom_message", "id": "cm2", "customType": "background-task-notification",
             "display": True, "content": "...",
             "details": {"id": "bfail", "name": "坏任务", "status": "failed",
                         "error": "boom <x>", "exitCode": 2}},
            {"type": "custom_message", "id": "cm3", "customType": "background-task-notification",
             "display": False, "content": "hidden", "details": {"name": "隐藏任务"}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("bg-stat done", phone)
            self.assertIn("\u2713 completed", phone)
            self.assertIn("下载&lt;包&gt;", phone)
            self.assertIn("(b1ce4c57e)", phone)
            self.assertIn("exit 0", phone)
            self.assertIn("01:00", phone)
            self.assertIn(".pi/tasks/x.output", phone)
            self.assertIn("curl x", phone)
            self.assertIn("bg-stat fail", phone)
            self.assertIn("boom &lt;x&gt;", phone)
            self.assertNotIn("隐藏任务", phone)
            _d, kindle, *_ = server.render(path, 20, False, False, sid=SID)
            self.assertNotIn("bg-stat", kindle)
        finally:
            clean("--render-bg--")

    def test_todo_card_renders_latest_snapshot_on_phone_only(self):
        path = write_session("--render-todo--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "custom", "customType": "rpiv-todo-state", "id": "t1", "timestamp": "t1",
             "data": {"action": "create", "params": {}, "nextId": 2,
                      "tasks": [{"id": 1, "subject": "旧任务", "status": "pending"}]}},
            {"type": "message", "id": "m1", "timestamp": "t2",
             "message": {"role": "user", "content": [{"type": "text", "text": "hi"}]}},
            {"type": "custom", "customType": "rpiv-todo-state", "id": "t2", "timestamp": "t3",
             "data": {"action": "update", "params": {}, "nextId": 5, "tasks": [
                 {"id": 1, "subject": "实现 A", "status": "completed"},
                 {"id": 2, "subject": "补测试 <x>", "status": "in_progress",
                  "activeForm": "写测试<i>", "blockedBy": [1]},
                 {"id": 3, "subject": "已删除", "status": "deleted"}]}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("任务清单 (1/2)", phone)
            self.assertIn("todo-head", phone)
            self.assertNotIn("旧任务", phone)
            self.assertNotIn("已删除", phone)
            self.assertIn("补测试 &lt;x&gt;", phone)
            self.assertIn("(写测试&lt;i&gt;)", phone)
            self.assertIn("#1 ✓ 实现 A", phone)
            self.assertIn("← #1", phone)
            _d, kindle, *_ = server.render(path, 20, False, False, sid=SID)
            self.assertNotIn("todo-head", kindle)
            self.assertNotIn("任务清单 (", kindle)
            rows, _tot = server.load_rows(path)
            self.assertEqual([t["status"] for t in server.todo_state(rows)],
                             ["completed", "in_progress"])
            self.assertEqual(server.todo_html(rows, "zh", rich=False), "")
        finally:
            clean("--render-todo--")

    def test_todo_card_shows_only_current_active_batch_from_cumulative_snapshot(self):
        rows = [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "u1", "timestamp": "t1",
             "message": {"role": "user", "content": [{"type": "text", "text": "old"}]}},
            {"type": "custom", "customType": "rpiv-todo-state", "id": "s1", "timestamp": "t2",
             "data": {"action": "create", "params": {}, "nextId": 3, "tasks": [
                 {"id": 1, "subject": "旧完成 A", "status": "completed"},
                 {"id": 2, "subject": "旧完成 B", "status": "completed"},
             ]}},
            {"type": "message", "id": "u2", "timestamp": "t3",
             "message": {"role": "user", "content": [{"type": "text", "text": "new turn"}]}},
            {"type": "custom", "customType": "rpiv-todo-state", "id": "s2", "timestamp": "t4",
             "data": {"action": "update", "params": {}, "nextId": 6, "tasks": [
                 {"id": 1, "subject": "旧完成 A", "status": "completed"},
                 {"id": 2, "subject": "旧完成 B", "status": "completed"},
                 {"id": 3, "subject": "本批完成", "status": "completed"},
                 {"id": 4, "subject": "本批进行中", "status": "in_progress",
                  "activeForm": "执行当前批次"},
                 {"id": 5, "subject": "本批待办", "status": "pending"},
             ]}},
        ]
        self.assertEqual([t["id"] for t in server.todo_display_tasks(rows)], [3, 4, 5])
        html = server.todo_html(rows, "zh", rich=True)
        self.assertIn("任务清单 (1/3)", html)
        self.assertIn("本批完成", html)
        self.assertIn("本批进行中", html)
        self.assertIn("(执行当前批次)", html)
        self.assertIn("本批待办", html)
        self.assertNotIn("旧完成", html)

    def test_completed_todos_disappear_after_the_turn_or_next_user_message(self):
        def rows_with(todo_tasks, tail):
            return [
                {"type": "session", "id": SID, "cwd": "/tmp/demo"},
                {"type": "message", "id": "u1", "timestamp": "t0",
                 "message": {"role": "user", "content": [{"type": "text", "text": "go"}]}},
                {"type": "custom", "customType": "rpiv-todo-state", "id": "s1", "timestamp": "t1",
                 "data": {"action": "update", "params": {}, "nextId": 9, "tasks": todo_tasks}},
            ] + tail
        done_tasks = [{"id": 1, "subject": "做完的事", "status": "completed"},
                      {"id": 2, "subject": "另一件", "status": "completed"}]
        # all done + assistant final answer -> card gone
        path = write_session("--render-todo-done--", "s.jsonl", rows_with(done_tasks, [
            {"type": "message", "id": "a1", "timestamp": "t2",
             "message": {"role": "assistant", "stopReason": "stop",
                         "content": [{"type": "text", "text": "all done"}]}},
        ]))
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertNotIn("todo-head", phone)
            self.assertNotIn("做完的事", phone)
        finally:
            clean("--render-todo-done--")
        # all done, turn still open (no assistant stop yet) -> visible for now
        path = write_session("--render-todo-open--", "s.jsonl", rows_with(done_tasks, []))
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("任务清单 (2/2)", phone)
        finally:
            clean("--render-todo-open--")
        # completed rows from an earlier turn are hidden once a new user turn starts,
        # while pending work from the snapshot stays visible
        mixed = [{"id": 1, "subject": "旧的已完成", "status": "completed"},
                 {"id": 2, "subject": "新任务", "status": "pending"}]
        path = write_session("--render-todo-stale--", "s.jsonl", rows_with(mixed, [
            {"type": "message", "id": "u2", "timestamp": "t2",
             "message": {"role": "user", "content": [{"type": "text", "text": "next"}]}},
        ]))
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("任务清单 (0/1)", phone)
            self.assertIn("新任务", phone)
            self.assertNotIn("旧的已完成", phone)
        finally:
            clean("--render-todo-stale--")

    def test_todo_card_truncates_and_hides_when_only_deleted(self):
        rows = [{"type": "custom", "customType": "rpiv-todo-state",
                 "data": {"nextId": 16, "tasks": [
                     {"id": i, "subject": "t%d" % i, "status": "pending"} for i in range(1, 16)]}}]
        html = server.todo_html(rows, "zh", rich=True)
        self.assertIn("任务清单 (0/15)", html)
        self.assertIn("另 3 项", html)
        html_en = server.todo_html(rows, "en", rich=True)
        self.assertIn("Todos (0/15)", html_en)
        self.assertIn("3 more", html_en)
        deleted = [{"type": "custom", "customType": "rpiv-todo-state",
                    "data": {"nextId": 2, "tasks": [
                        {"id": 1, "subject": "gone", "status": "deleted"}]}}]
        self.assertEqual(server.todo_html(deleted, "zh", rich=True), "")
        self.assertEqual(server.todo_html([], "zh", rich=True), "")

    def test_subagents_panel_reads_async_run_status_for_this_session(self):
        import tempfile as _tf
        root = pathlib.Path(_tf.mkdtemp(prefix="subagents-test-"))
        runs = root / "async-subagent-runs"
        now_ms = int(time.time() * 1000)
        target = os.path.realpath(str(self.path))

        def write_run(rid, payload):
            d = runs / rid
            d.mkdir(parents=True)
            (d / "status.json").write_text(json.dumps(payload))

        try:
            write_run("run-running", {
                "runId": "run-running", "sessionId": target, "state": "running",
                "mode": "single", "startedAt": now_ms - 12000, "lastUpdate": now_ms - 1000,
                "currentStep": 0, "chainStepCount": 1,
                "steps": [{"agent": "worker", "label": "实现 <x>",
                           "sessionName": "worker: 实现 <x>",
                           "recentTools": [{"tool": "read", "args": "src/a<b>.ts"}]}],
                "totalTokens": {"total": 18000}, "totalCost": {"costUsd": 0.12},
                "turnCount": 5, "toolCount": 12,
            })
            # A pi-subagents workflow parent is not a subagent row of its own; its
            # child runs are the rows to show.
            write_run("run-workflow-parent", {
                "runId": "run-workflow-parent", "sessionId": target, "state": "running",
                "mode": "workflow", "startedAt": now_ms - 12000, "lastUpdate": now_ms - 1000,
                "currentStep": 0, "chainStepCount": 3,
                "steps": [{"agent": "worker", "label": "实现 <x>",
                           "sessionName": "worker: 实现 <x>", "status": "running"}],
                "turnCount": 9, "toolCount": 20,
            })
            write_run("run-old", {
                "runId": "run-old", "sessionId": target, "state": "complete",
                "startedAt": now_ms - 3 * 3600 * 1000, "endedAt": now_ms - 3 * 3600 * 1000 + 60000,
                "lastUpdate": now_ms - 3 * 3600 * 1000,
                "steps": [{"agent": "old-run"}],
            })
            write_run("run-failed", {
                "runId": "run-failed", "sessionId": target, "state": "failed",
                "startedAt": now_ms - 600000, "endedAt": now_ms - 540000,
                "lastUpdate": now_ms - 540000,
                "steps": [{"agent": "reviewer", "sessionName": "审查"}],
            })
            write_run("run-other", {
                "runId": "run-other", "sessionId": "/some/other/session.jsonl",
                "state": "running", "startedAt": now_ms - 5000, "lastUpdate": now_ms - 1000,
                "steps": [{"agent": "other"}],
            })
            with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(root)}):
                _d, phone, *_ = server.render(self.path, 20, False, False, sid=SID, kind="phone")
                self.assertIn('class="msg workflow bgcard subagents-card"', phone)
                self.assertIn("1 运行中 / 2", phone)
                self.assertIn("worker", phone)
                self.assertIn("实现 &lt;x&gt;", phone)
                self.assertNotIn("worker: 实现 &lt;x&gt;", phone)
                self.assertNotIn("run-workflow-parent", phone)
                self.assertIn("read src/a&lt;b&gt;.ts", phone)
                self.assertIn("18kt", phone)
                self.assertIn("$0.12", phone)
                self.assertIn("00:10", phone)
                self.assertIn("turns 5/ tools 12", phone)
                self.assertIn("reviewer", phone)
                self.assertIn("failed", phone)
                self.assertNotIn("old-run", phone)
                self.assertNotIn("other", phone)
                _d, kindle, *_ = server.render(self.path, 20, False, False, sid=SID)
                self.assertNotIn("subagents-card", kindle)
                self.assertEqual([r["state"] for r in server.subagent_runs(self.path)],
                                 ["running", "failed"])
        finally:
            shutil.rmtree(root, ignore_errors=True)

    def test_subagent_workflow_relation_groups(self):
        import tempfile as _tf
        root = pathlib.Path(_tf.mkdtemp(prefix="subagent-workflow-test-"))
        runs = root / "async-subagent-runs"
        now_ms = int(time.time() * 1000)
        target = os.path.realpath(str(self.path))

        def write_run(rid, payload):
            d = runs / rid
            d.mkdir(parents=True)
            (d / "status.json").write_text(json.dumps(payload))

        try:
            write_run("wf-par", {
                "runId": "wf-par", "sessionId": target, "state": "running",
                "mode": "workflow", "startedAt": now_ms - 12000, "lastUpdate": now_ms,
                "workflow": {"resource": {"kind": "workflow", "name": "parallel"}},
                "steps": [
                    {"agent": "worker-a", "label": "task-a", "status": "running",
                     "startedAt": now_ms - 12000, "durationMs": 10000},
                    {"agent": "worker-b", "label": "task-b", "status": "running",
                     "startedAt": now_ms - 12000, "durationMs": 10000},
                ],
            })
            for key, agent, label in (("a", "worker-a", "task-a"), ("b", "worker-b", "task-b")):
                write_run("child-" + key, {
                    "runId": "child-" + key, "sessionId": target, "state": "running",
                    "mode": "single", "parentWorkflowRunId": "wf-par",
                    "startedAt": now_ms - 12000, "lastUpdate": now_ms,
                    "currentStep": 0, "chainStepCount": 1,
                    "steps": [{"agent": agent, "label": label,
                               "sessionName": agent + ": " + label}],
                })
            write_run("wf-ser", {
                "runId": "wf-ser", "sessionId": target, "state": "complete",
                "mode": "workflow", "startedAt": now_ms - 30000, "lastUpdate": now_ms - 15000,
                "steps": [
                    {"agent": "worker-c", "label": "step-c", "status": "completed",
                     "startedAt": now_ms - 30000, "durationMs": 5000},
                    {"agent": "worker-d", "label": "step-d", "status": "completed",
                     "startedAt": now_ms - 20000, "durationMs": 5000},
                ],
            })
            for key, agent, label, started in (("c", "worker-c", "step-c", now_ms - 30000),
                                               ("d", "worker-d", "step-d", now_ms - 20000)):
                write_run("child-" + key, {
                    "runId": "child-" + key, "sessionId": target, "state": "complete",
                    "mode": "single", "parentWorkflowRunId": "wf-ser",
                    "startedAt": started, "endedAt": started + 5000, "lastUpdate": started + 5000,
                    "currentStep": 0, "chainStepCount": 1,
                    "steps": [{"agent": agent, "label": label,
                               "sessionName": agent + ": " + label}],
                })
            with mock.patch.dict(os.environ, {"PI_SUBAGENTS_TEMP_ROOT": str(root)}):
                items = server.subagent_runs(self.path)
                by_task = {item["task"]: item for item in items}
                self.assertEqual(sorted(by_task), ["step-c", "step-d", "task-a", "task-b"])
                self.assertEqual(by_task["task-a"]["id"], "child-a")
                self.assertEqual(by_task["task-a"]["workflowId"], "wf-par")
                self.assertEqual(by_task["task-a"]["workflowRelation"], "parallel")
                self.assertEqual(by_task["task-b"]["workflowRelation"], "parallel")
                self.assertEqual(by_task["step-c"]["workflowId"], "wf-ser")
                self.assertEqual(by_task["step-c"]["workflowRelation"], "serial")
                self.assertNotIn("wf-par", [item.get("task") for item in items])
                html_zh = server.subagents_html(items, "zh")
                self.assertIn("并行", html_zh)
                self.assertIn("2 个子代理", html_zh)
                self.assertIn("串行", html_zh)
                self.assertNotIn("worker-a: task-a", html_zh)
                html_en = server.subagents_html(items, "en")
                self.assertIn("parallel", html_en)
                self.assertIn("2 subagents", html_en)
                self.assertIn("serial", html_en)
        finally:
            shutil.rmtree(root, ignore_errors=True)

    def test_subagent_notify_renders_structured_on_phone_and_one_line_on_e_ink(self):
        path = write_session("--render-sub-notify--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "custom_message", "id": "sn1", "customType": "subagent-notify",
             "display": False, "content": "Background task completed: **reviewer**  huge result",
             "details": {"runs": [{"agent": "reviewer", "status": "completed",
                                   "durationMs": 61000, "runId": "r1"}]}},
            {"type": "custom_message", "id": "sn2", "customType": "subagent-notify",
             "display": True, "content": "Background task failed: **worker**\nboom <x>",
             "details": {"runs": [{"agent": "worker", "status": "failed",
                                   "durationMs": 5000, "runId": "r2"}]}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("subagents-card", phone)
            self.assertIn("reviewer", phone)
            self.assertIn("01:01", phone)
            self.assertIn("worker", phone)
            self.assertIn("boom &lt;x&gt;", phone)
            # success (display:false) stays quiet on e-ink; failed shows one line
            _d, kindle, *_ = server.render(path, 20, False, False, sid=SID)
            self.assertNotIn("01:01", kindle)
            self.assertIn("boom &lt;x&gt;", kindle)
            self.assertNotIn("huge result", kindle)
        finally:
            clean("--render-sub-notify--")

    def test_malformed_workflow_state_does_not_break_render(self):
        wdir = pathlib.Path(os.environ["HOME"]) / ".pi/workflows/projects/proj-1/sessions" / SID / "runs" / "rbad"
        wdir.mkdir(parents=True, exist_ok=True)
        try:
            (wdir / "state.json").write_text(json.dumps({
                "workflowName": "w", "state": "running", "phase": "P",
                "phaseHistory": [{"phase": "P", "afterAgent": "x"}],
                "agents": [{"label": "a", "state": "completed",
                            "accounting": {"input": "12.5", "output": {"bad": 1}, "cost": "n/a"}}],
                "usage": {"tokens": "oops", "costUsd": None, "durationMs": "?"},
            }))
            _d, phone, *_ = server.render(self.path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("wf-head", phone)
            self.assertEqual(server._num_int("12.5"), 12)
            self.assertEqual(server._num_int("not-a-number"), 0)
            empty = server._wf_rich({"name": "w", "state": "running", "phase": "",
                                     "history": [], "agents": [],
                                     "tokens": "bad", "cost": "bad", "ms": "bad"}, "en")
            self.assertIn('class="wf-row wf-head"', empty)
        finally:
            shutil.rmtree(wdir.parents[4], ignore_errors=True)

    def test_image_with_unsupported_mime_or_too_large_stays_a_placeholder(self):
        path = write_session("--render-img-bad--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "svgrow", "timestamp": "t1",
             "message": {"role": "user", "content": [
                 {"type": "image", "data": "PHN2Zy8+", "mimeType": "image/svg+xml"}]}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertNotIn('class="upimg"', phone)
            self.assertIn("[图片] image/svg+xml", phone)
        finally:
            clean("--render-img-bad--")

    def test_custom_message_with_array_content_extracts_text_and_image_placeholder(self):
        path = write_session("--render-cm-arr--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "custom_message", "id": "cm-arr", "customType": "other-note", "display": True,
             "content": [{"type": "text", "text": "hello <x>"},
                         {"type": "image", "data": "aGVsbG8=", "mimeType": "image/png"}]},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("hello &lt;x&gt;", phone)
            self.assertIn("[图片]", phone)
            self.assertNotIn("aGVsbG8=", phone)
        finally:
            clean("--render-cm-arr--")

    def test_todo_snapshot_validation_and_old_toolresult_fallback(self):
        # toolResult fallback for sessions written before custom entries existed
        old_rows = [{"type": "message", "id": "tr1", "timestamp": "t1",
                     "message": {"role": "toolResult", "toolName": "todo",
                                 "content": [{"type": "text", "text": "ok"}],
                                 "details": {"action": "create", "params": {}, "nextId": 3,
                                             "tasks": [{"id": 1, "subject": "旧任务",
                                                        "status": "pending"}]}}}]
        self.assertEqual([t["subject"] for t in server.todo_state(old_rows)], ["旧任务"])
        html = server.todo_html(old_rows, "zh", rich=True)
        self.assertIn("任务清单 (0/1)", html)
        # custom snapshot is authoritative even when toolResult agrees; a corrupt newer
        # snapshot is skipped whole instead of replacing the last valid one
        rows = [
            {"type": "custom", "customType": "rpiv-todo-state",
             "data": {"nextId": 3, "tasks": [{"id": 1, "subject": "有效", "status": "pending"}]}},
            {"type": "custom", "customType": "rpiv-todo-state",
             "data": {"nextId": "bad", "tasks": [{"id": 1, "subject": "坏的", "status": "done?"}]}},
        ]
        self.assertEqual([t["subject"] for t in server.todo_state(rows)], ["有效"])
        self.assertEqual(server.todo_state([{"type": "custom", "customType": "rpiv-todo-state",
                                            "data": {"tasks": []}}]), [])

    def test_ask_html_renders_questionnaires_with_options_and_escapes(self):
        state = {"ask": [{"toolCallId": "tc1", "questions": [
            {"question": "选哪个？\n<第二行>", "header": "类型<1>", "multiSelect": False,
             "options": [{"label": "A<b>", "description": "aa"},
                         {"label": "B", "description": ""}]},
            {"question": "支持哪些", "header": "测试", "multiSelect": True,
             "options": [{"label": "单测", "description": "u"}]},
        ]}]}
        html = server.ask_html(state, SID, "full", "zh")
        self.assertIn('data-id="tc1"', html)
        self.assertIn('action="/act/answer?s=%s"' % SID, html)
        self.assertIn('name="id" value="tc1"', html)
        self.assertIn('type="radio" name="o_0" value="0"', html)
        self.assertIn('type="checkbox" name="o_1" value="0"', html)
        self.assertIn("选哪个？<br>&lt;第二行&gt;", html)
        self.assertIn("A&lt;b&gt;", html)
        self.assertIn("类型&lt;1&gt;", html)
        self.assertNotIn("<b>选", html)
        self.assertEqual(html.count('class="askcustom"'), 2)
        self.assertIn('class="btn askcancel"', html)
        self.assertEqual(server.ask_html(state, SID, "readonly", "zh"), "")
        self.assertEqual(server.ask_html({"ask": []}, SID, "full", "zh"), "")
        self.assertEqual(server.ask_html(None, SID, "full", "zh"), "")

    def test_open_questionnaire_becomes_an_item_and_changes_the_digest(self):
        state = {"idle": False, "ask": [{"toolCallId": "tc9", "questions": [
            {"question": "Q?", "header": "H", "multiSelect": False,
             "options": [{"label": "A", "description": "a"}]}]}]}
        with mock.patch.object(server, "agent_state", lambda _p: state):
            digest, _frag, _s, _f, items, _b = server.render(self.path, 20, False, False,
                                                             sid=SID, kind="phone")
            self.assertTrue(any(k == "ask:tc9" for k, _h in items))
            html = dict(items)["ask:tc9"]
            self.assertIn("Q?", html)
            self.assertIn("/act/answer", html)
        with mock.patch.object(server, "agent_state", lambda _p: {"idle": False, "ask": []}):
            digest2, _frag, _s, _f, items2, _b = server.render(self.path, 20, False, False,
                                                               sid=SID, kind="phone")
            self.assertFalse(any(k.startswith("ask:") for k, _h in items2))
            self.assertNotEqual(digest, digest2)

    def test_parallel_questionnaires_get_separate_item_keys(self):
        state = {"idle": False, "ask": [
            {"toolCallId": "tc-a", "questions": [
                {"question": "A?", "header": "A", "multiSelect": False,
                 "options": [{"label": "a1", "description": ""}]}]},
            {"toolCallId": "tc-b", "questions": [
                {"question": "B?", "header": "B", "multiSelect": False,
                 "options": [{"label": "b1", "description": ""}]}]},
        ]}
        boxes = server.ask_boxes(state, SID, "full", "zh")
        self.assertEqual([k for k, _h in boxes], ["ask:tc-a", "ask:tc-b"])
        with mock.patch.object(server, "agent_state", lambda _p: state):
            _d, _f, _s, _f2, items, _b = server.render(self.path, 20, False, False,
                                                       sid=SID, kind="phone")
            keys = [k for k, _h in items]
            self.assertIn("ask:tc-a", keys)
            self.assertIn("ask:tc-b", keys)

    def test_image_blocks_render_as_image_on_phone_and_placeholder_on_e_ink(self):
        """ImageContent 不能走 JSON fallback（会把 base64 灌进页面和 digest）。"""
        path = write_session("--render-img--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "imgrow", "timestamp": "t1",
             "message": {"role": "user", "content": [
                 {"type": "text", "text": "look"},
                 {"type": "image", "data": "aGVsbG8=", "mimeType": "image/png"}]}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, False, sid=SID, kind="phone")
            self.assertIn('<img class="upimg" src="/img?s=%s&amp;e=imgrow&amp;b=1"' % SID, phone)
            self.assertIn("[图片]", phone)
            self.assertNotIn("aGVsbG8=", phone)
            self.assertNotIn('"type": "image"', phone)
            _d, kindle, *_ = server.render(path, 20, False, False, sid=SID)
            self.assertIn("[图片]", kindle)
            self.assertNotIn('class="upimg"', kindle)
            self.assertNotIn("/img?", kindle)
            self.assertNotIn("aGVsbG8=", kindle)
            raw = server.image_bytes_for(path, "imgrow", 1)
            self.assertEqual(raw, (b"hello", "image/png"))
            self.assertIsNone(server.image_bytes_for(path, "imgrow", 0))
            self.assertIsNone(server.image_bytes_for(path, "imgrow", 99))
            self.assertIsNone(server.image_bytes_for(path, "nope", 1))
            # non-whitelisted mime is never served
            self.assertIsNone(server.image_bytes_for(path, "svgrow", 1))
        finally:
            clean("--render-img--")

    def test_tool_result_image_renders_on_phone_too(self):
        path = write_session("--render-toolimg--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/demo"},
            {"type": "message", "id": "toolrow", "timestamp": "t1",
             "message": {"role": "toolResult", "toolName": "read", "content": [
                 {"type": "text", "text": "Read image file [image/png]"},
                 {"type": "image", "data": "aGVsbG8=", "mimeType": "image/png"}]}},
        ])
        try:
            _d, phone, *_ = server.render(path, 20, False, True, sid=SID, kind="phone")
            self.assertIn('<img class="upimg" src="/img?s=%s&amp;e=toolrow&amp;b=1"' % SID, phone)
            self.assertIn("Read image file", phone)
            _d, kindle, *_ = server.render(path, 20, False, True, sid=SID)
            self.assertNotIn('class="upimg"', kindle)
            self.assertIn("[图片]", kindle)
        finally:
            clean("--render-toolimg--")

    def test_running_workflows_show_as_a_card_and_finish_disappears(self):
        """pi-extensible-workflows 在后台跑时 agent 是空闲的，只看 busy 就永远看不到它。"""
        wdir = pathlib.Path(os.environ["HOME"]) / ".pi/workflows/projects/proj-1/sessions" / SID / "runs" / "r1"
        wdir.mkdir(parents=True, exist_ok=True)
        state = wdir / "state.json"
        payload = {
            "workflowName": "p0-p4", "state": "running", "phase": "阶段 3 收口",
            "phaseHistory": [{"phase": "阶段 0", "afterAgent": 0}, {"phase": "阶段 3 收口", "afterAgent": 1}],
            "agents": [
                {"label": "建基线", "state": "completed", "durationMs": 60000,
                 "model": {"model": "deepseek-flash", "thinking": "high"},
                 "accounting": {"input": 90000, "output": 2000, "cost": 0.05}},
                {"label": "阶段 3 收口 dev 2", "state": "running",
                 "model": {"model": "deepseek-flash", "thinking": "high"},
                 "accounting": {"input": 10000, "output": 1000, "cost": 0.004}},
            ],
            "usage": {"tokens": 103000, "costUsd": 0.054, "durationMs": 3700000},
        }
        try:
            state.write_text(json.dumps(payload))
            # 手机：phase 树（阶段行 + 当前阶段展开的 agent 行 + 数字）
            _d, frag, *_ = server.render(self.path, 20, False, False, sid=SID, kind="phone")
            self.assertIn("p0-p4", frag)
            self.assertIn("1/2", frag)
            self.assertIn("阶段 3 收口 dev 2", frag)
            self.assertIn("deepseek-flash:high", frag)
            self.assertIn("103kt", frag)
            self.assertIn("$0.05", frag)
            self.assertIn('class="wf-row wf-head"', frag)
            self.assertIn('class="wf-dots"', frag)          # 运行中的标记是点阵动画，不是 ⠿ 字符
            # 其他设备（墨水屏）：还是一行文字，不做树
            _d, simple, *_ = server.render(self.path, 20, False, False, sid=SID)
            self.assertNotIn("wf-row", simple)
            self.assertIn("p0-p4", simple)
            # 终态不再显示
            state.write_text(json.dumps(dict(payload, state="completed")))
            _d, frag3, *_ = server.render(self.path, 20, False, False, sid=SID, kind="phone")
            self.assertNotIn("p0-p4", frag3)
        finally:
            shutil.rmtree(wdir.parents[4], ignore_errors=True)

    def test_note_is_rendered_inside_the_fragment(self):
        _d, frag, _s, _f, items, _b = server.render(self.path, 20, False, False,
                                                    note="会话 deadbeef 已不可用")
        self.assertIn("已不可用", frag)
        self.assertEqual(items[-1][0], "gone")

    def test_english_labels_in_the_footer(self):
        _d, _frag, _s, foot, _i, _b = server.render(self.path, 20, False, False, lang="en")
        self.assertIn("Redraw", foot)
        self.assertIn("Night", foot)
        self.assertIn("中文", foot)

    def test_missing_path_renders_an_empty_page(self):
        _d, frag, _s, _f, _i, _b = server.render(pathlib.Path("/nope.jsonl"), 20, False, False)
        self.assertIn("no messages yet", frag)


class QueueRendering(unittest.TestCase):
    """The queue page: what the box typed while the agent was busy."""

    ITEMS = [{"i": 4, "text": "first", "at": 1767225600000},
             {"i": 8, "text": "second", "at": 1767225660000}]

    def test_each_row_offers_only_what_it_can_do(self):
        html = server.queue_html(self.ITEMS, False, SID)
        self.assertEqual(html.count("/act/qmove"), 2)   # two rows, one direction each
        self.assertNotIn('value="-1"', html.split("/act/qmove")[1])  # first row: no 上移
        self.assertEqual(html.count("/act/qdel"), 2)
        self.assertIn('value="4"', html)
        self.assertIn('value="8"', html)

    def test_queue_row_marks_an_attached_image(self):
        html = server.queue_html([{"i": 1, "text": "look", "at": 0, "image": True}],
                                 False, SID, "full", "zh")
        self.assertIn("[图片]", html)
        html2 = server.queue_html([{"i": 1, "text": "", "at": 0, "image": True}],
                                  False, SID, "full", "zh")
        self.assertIn("[图片]", html2)

    def test_a_readonly_network_gets_the_list_without_buttons(self):
        # the mutations would only 403: rendering them is the fake control this
        # project keeps warning about
        html = server.queue_html(self.ITEMS, False, SID, "readonly")
        self.assertIn("first", html)
        self.assertNotIn("/act/qdel", html)
        self.assertNotIn("/act/qmove", html)
        self.assertIn("只读", html)

    def test_an_empty_queue_says_how_to_fill_it(self):
        html = server.queue_html([], False, SID)
        self.assertIn("队列空着", html)
        self.assertIn("/act/qadd", html)
        self.assertNotIn("/act/qclear", html)   # nothing to clear

    def test_text_is_escaped_and_bounded(self):
        html = server.queue_html([{"i": 1, "text": "<b>x</b>" + "y" * 900, "at": 0}], False, SID)
        self.assertNotIn("<b>x</b>", html)
        self.assertIn("&lt;b&gt;", html)
        self.assertLess(html.count("y"), 500)

    def test_pi_side_pending_is_admitted_not_hidden(self):
        html = server.queue_html(self.ITEMS, True, SID)
        self.assertIn("电脑端", html)

    def test_no_time_is_shown_when_the_item_has_none(self):
        # epoch 0 used to render as 08:00, i.e. a made-up timestamp
        html = server.queue_html([{"i": 1, "text": "x", "at": 0}], False, SID)
        meta = html.split('class="mono dim">')[1].split("</div>")[0]
        self.assertEqual(meta, "1")   # position only: no made-up clock

    def test_a_restored_queue_shows_the_deliver_button(self):
        html = server.queue_html(self.ITEMS, False, SID, armed=False)
        self.assertIn("/act/qrun", html)
        self.assertIn("开始投递", html)
        self.assertIn("不会自己跑", html)

    def test_an_armed_queue_has_no_deliver_button(self):
        self.assertNotIn("/act/qrun", server.queue_html(self.ITEMS, False, SID))

    def test_editing_escapes_the_message_into_the_textarea(self):
        html = server.queue_edit_html(4, "</textarea><script>x</script>", SID)
        self.assertNotIn("</textarea><script>", html)
        self.assertIn("&lt;/textarea&gt;", html)


class SessionPicker(unittest.TestCase):
    def _main_session_file(self, sid=SID, cwd=None):
        cwd = cwd or str(pathlib.Path(__file__).resolve().parents[1])
        path = server.SESSIONS / "--live-picker--" / (sid + ".jsonl")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"type": "session", "id": sid, "cwd": cwd}) + "\n")
        self.addCleanup(shutil.rmtree, path.parent, True)
        server.SESSION_META_CACHE.clear()
        return path, cwd

    def test_live_bridges_are_listed_first(self):
        path, cwd = self._main_session_file()
        entry = {"port": 8123, "pid": os.getpid(), "cwd": cwd, "sessionFile": str(path)}
        with mock.patch.object(server, "live_bridges", lambda: {SID: entry}):
            html = server.sessions_html()
        self.assertIn(SID, html)
        self.assertIn("运行中", html)

    def test_temp_and_worktree_live_bridges_are_hidden(self):
        temp_entry = {"port": 8123, "pid": os.getpid(), "cwd": "/tmp/live",
                      "sessionFile": "/tmp/live.jsonl"}
        wt = server.SESSIONS / "--live-picker--" / (SID + ".jsonl")
        wt.parent.mkdir(parents=True, exist_ok=True)
        wt.write_text(json.dumps({"type": "session", "id": SID, "cwd": "/tmp/wt"}) + "\n")
        self.addCleanup(shutil.rmtree, wt.parent, True)
        server.SESSION_META_CACHE.clear()
        entry = {"port": 8123, "pid": os.getpid(), "cwd": "/tmp/wt", "sessionFile": str(wt)}
        with mock.patch.object(server, "live_bridges",
                               lambda: {"temp-1": temp_entry, "wt-1": entry}):
            html = server.sessions_html()
        self.assertNotIn("temp-1", html)
        self.assertNotIn("wt-1", html)

    def test_empty_state_says_so(self):
        with mock.patch.object(server, "live_bridges", dict), \
             mock.patch.object(server, "SESSIONS", pathlib.Path("/nonexistent")):
            html = server.sessions_html("en")
        self.assertIn("(no sessions)", html)

    def test_the_picker_offers_one_new_session_entry(self):
        """"+ new session" is one entry at the top, not a button on every row: the second
        step is picking the project, and two sessions in the same directory would offer
        the same choice twice."""
        path, cwd = self._main_session_file()
        entry = {"port": 8123, "pid": os.getpid(), "cwd": cwd,
                 "sessionFile": str(path), "updatedAt": "2026-01-01T00:00:00Z"}
        with mock.patch.object(server, "live_bridges", lambda: {SID: entry}):
            html = server.sessions_html()
        self.assertEqual(html.count('href="/new'), 1)
        self.assertNotIn("/act/new", html)

    def test_the_new_session_page_lists_directories(self):
        """The choice is a directory: a session has no cwd of its own, so the page lists
        the project root's sub-directories plus the directories that already run pi."""
        root = pathlib.Path(tempfile.mkdtemp(prefix="eink-projects-"))
        (root / "alpha").mkdir()
        (root / "beta").mkdir()
        (root / ".hidden").mkdir()
        self.addCleanup(shutil.rmtree, root, True)
        live_dir = root / "live-project"
        live_dir.mkdir()
        live = {"running-here": {"port": 1, "pid": os.getpid(), "cwd": str(live_dir),
                                 "updatedAt": "2026-01-01T00:00:00Z"},
                "temp-here": {"port": 2, "pid": os.getpid(), "cwd": "/tmp/live-project",
                              "updatedAt": "2026-01-01T00:00:00Z"}}
        with mock.patch.object(server, "PROJECT_ROOTS", [str(root)]), \
             mock.patch.object(server, "live_bridges", lambda: live), \
             mock.patch.object(server, "bridge_port_for", lambda _sid: 1), \
             mock.patch.object(server, "agent_state", lambda _p=0: {"idle": True, "spawn": True}), \
             mock.patch.object(server, "rendered_session_id", lambda: "running-here"):
            html = server.new_session_html("running-here")
        self.assertIn('/act/new?s=running-here', html)
        for name in ("alpha", "beta", "live-project"):
            self.assertIn('name="dir" value="%s"' % (str(root / name) if name in ("alpha", "beta") else str(live_dir)), html)
        self.assertNotIn("/tmp/live-project", html)
        self.assertNotIn(".hidden", html)
        self.assertIn("pi 在这里跑着", html)     # the live one is marked

    def test_a_directory_name_cannot_break_out_of_the_attribute(self):
        """`esc()` used to leave quotes alone, and the dir lands in `value="..."`: a
        directory called `x" onmouseover="..."` injected a live attribute."""
        root = pathlib.Path(tempfile.mkdtemp(prefix="eink-projects-"))
        (root / 'hey" onmouseover="alert(1)').mkdir()
        self.addCleanup(shutil.rmtree, root, True)
        with mock.patch.object(server, "PROJECT_ROOTS", [str(root)]), \
             mock.patch.object(server, "live_bridges", dict), \
             mock.patch.object(server, "bridge_port_for", lambda _sid: 1), \
             mock.patch.object(server, "agent_state", lambda _p=0: {"idle": True, "spawn": True}), \
             mock.patch.object(server, "rendered_session_id", lambda: "some-session"):
            html = server.new_session_html("some-session")
        hit = re.search(r'<input type="hidden" name="dir"[^>]*>', html)
        assert hit is not None, html
        tag = hit.group(0)
        self.assertIn("&quot;", tag)
        self.assertNotIn(' onmouseover="', tag)      # no live attribute

    def test_the_otp_page_escapes_its_session_field(self):
        # same class of bug, pre-auth surface: `s` comes straight from the URL
        html = server.otp_page('x" onfocus="alert(1)', False, "", "en")
        hit = re.search(r'<input type="hidden" name="s"[^>]*>', html)
        assert hit is not None, html
        tag = hit.group(0)
        self.assertIn("&quot;", tag)
        self.assertNotIn(' onfocus="', tag)

    def test_a_directory_row_needs_a_capable_bridge(self):
        root = pathlib.Path(tempfile.mkdtemp(prefix="eink-projects-"))
        (root / "alpha").mkdir()
        self.addCleanup(shutil.rmtree, root, True)
        with mock.patch.object(server, "PROJECT_ROOTS", [str(root)]), \
             mock.patch.object(server, "live_bridges", dict), \
             mock.patch.object(server, "bridge_port_for", lambda _sid: 1), \
             mock.patch.object(server, "agent_state", lambda _p=0: {"idle": True, "spawn": False}), \
             mock.patch.object(server, "rendered_session_id", lambda: "some-session"):
            html = server.new_session_html("some-session")
        self.assertNotIn("/act/new", html)       # no button that can only 404
        self.assertIn("/reload", html)

    def test_the_new_session_page_explains_an_empty_list(self):
        with mock.patch.object(server, "PROJECT_ROOTS", ["/nonexistent-root"]), \
             mock.patch.object(server, "live_bridges", dict), \
             mock.patch.object(server, "rendered_session_id", lambda: ""):
            html = server.new_session_html()
        self.assertIn("新会话只能建在", html)
        self.assertNotIn("/act/new", html)

    def test_files_without_a_session_header_are_not_listed(self):
        """`*_transcript.jsonl` (subagent artifacts) have no session row: listing them
        produced a row whose id was the file stem, and tapping it could only fall back
        to another conversation."""
        path = write_session("--picker--", "aaaa_abc_transcript.jsonl", [
            {"type": "message", "id": "m", "timestamp": "t",
             "message": {"role": "user", "content": "subagent log"}},
        ])
        self.addCleanup(clean, "--picker--")
        self.assertTrue(path.exists())
        with mock.patch.object(server, "live_bridges", dict):
            html = server.sessions_html()
        self.assertNotIn("transcript", html)
        self.assertNotIn("subagent log", html)

    def test_every_row_a_reader_can_tap_resolves(self):
        """The picker is only useful if `?s=` from it renders that session: a row whose
        id cannot be resolved answers "gone" and shows the running conversation again,
        which is what "tapping a session does nothing" looked like."""
        # the header id and the file name disagree here, the way they do for real
        # sessions that were written into an existing file, and this id appears in no
        # file name at all
        unique = "99990000-1111-2222-3333-444488889999"
        main_cwd = str(pathlib.Path(__file__).resolve().parents[1])
        write_session("--picker--", "2026-01-01T00-00-00-000Z_ffffffff-0000-1111-2222-333333333333.jsonl", [
            {"type": "session", "id": unique, "cwd": main_cwd},
        ])
        self.addCleanup(clean, "--picker--")
        with mock.patch.object(server, "live_bridges", dict):
            html = server.sessions_html()
        links = re.findall(r'href="/\?s=([^"]+)"', html)
        self.assertIn(unique, links)
        for sid in links:
            self.assertTrue(server.session_selected(sid), sid)


class IndexMemo(unittest.TestCase):
    """One request resolves the same id several times; one walk must serve them all.
    Caching longer than a request would be worse than slow: a stale id reads as "gone",
    which is the failure that swaps the conversation."""

    def setUp(self):
        real = server.SESSIONS
        self.addCleanup(setattr, server, "SESSIONS", real)

        class CountingPath:
            walks = 0

            def __init__(self, inner):
                self.inner = inner

            def rglob(self, pattern):
                CountingPath.walks += 1
                return self.inner.rglob(pattern)

            def iterdir(self):
                CountingPath.walks += 1
                return self.inner.iterdir()

            def __getattr__(self, name):
                return getattr(self.inner, name)

        CountingPath.walks = 0
        self.walks = lambda: CountingPath.walks
        server.SESSIONS = CountingPath(real)   # type: ignore[attr-defined]
        # the per-request memo is only cleared by the HTTP handlers; a test that opens a
        # request scope has to close it, or the next test gets a stale index
        self.addCleanup(setattr, server._INDEX_MEMO, "active", False)
        self.addCleanup(setattr, server._INDEX_MEMO, "value", None)
        server._INDEX_MEMO.value = None

    def test_repeated_lookups_inside_one_request_walk_once(self):
        server.begin_request()
        for _ in range(4):
            server.session_path_by_id(SID)
        self.assertEqual(self.walks(), 1)

    def test_direct_calls_outside_a_request_always_rebuild(self):
        server._INDEX_MEMO.active = False
        server._INDEX_MEMO.value = None
        server.session_path_by_id(SID)
        server.session_path_by_id(SID)
        self.assertEqual(self.walks(), 2)


class NewSessionDiscovery(unittest.TestCase):
    """`/act/new` opens a terminal window elsewhere, so the reply cannot name the new
    session: it appears in bridges.json a few seconds later, and is recognised by its
    working directory among the ids that were not live before the tap."""

    def setUp(self):
        self.saved = server.BRIDGES_FILE.read_text() if server.BRIDGES_FILE.exists() else None
        self.addCleanup(self._restore)

    def _restore(self):
        if self.saved is None:
            server.BRIDGES_FILE.unlink(missing_ok=True)
        else:
            server.BRIDGES_FILE.write_text(self.saved)

    def _registry(self, entries):
        server.BRIDGES_FILE.parent.mkdir(parents=True, exist_ok=True)
        fresh = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
        for info in entries.values():
            info.setdefault("updatedAt", fresh)
        server.BRIDGES_FILE.write_text(json.dumps(entries))
        server._LIVE_CACHE[0] = 0    # else the previous test's registry is still cached

    def test_finds_the_session_that_appeared_in_that_directory(self):
        root = pathlib.Path(tempfile.mkdtemp(prefix="eink-projects-"))
        (root / "alpha").mkdir()
        self.addCleanup(shutil.rmtree, root, True)
        # live_bridges() keeps only entries whose pid answers: use our own
        self._registry({"old-session": {"pid": os.getpid(), "cwd": str(root / "alpha")},
                        "new-session": {"pid": os.getpid(), "cwd": str(root / "alpha")},
                        "elsewhere": {"pid": os.getpid(), "cwd": str(root)}})
        self.assertEqual(
            server.wait_for_new_session_in(str(root / "alpha"), {"old-session"}, timeout=0),
            "new-session")

    def test_a_session_that_was_already_running_there_is_not_it(self):
        root = pathlib.Path(tempfile.mkdtemp(prefix="eink-projects-"))
        (root / "alpha").mkdir()
        self.addCleanup(shutil.rmtree, root, True)
        self._registry({"old-session": {"pid": os.getpid(), "cwd": str(root / "alpha")}})
        self.assertEqual(
            server.wait_for_new_session_in(str(root / "alpha"), {"old-session"}, timeout=0.2), "")


class SessionResolutionById(unittest.TestCase):
    def test_a_running_session_counts_before_its_file_lands(self):
        """A session created from the picker has a bridge and no jsonl for a second or
        two; answering "gone" would bounce the reader back where they came from."""
        new_sid = "99999999-8888-7777-6666-555555555555"
        entry = {"port": 8123, "pid": os.getpid(), "sessionFile": "/tmp/not-written-yet.jsonl"}
        with mock.patch.object(server, "live_bridges", lambda: {new_sid: entry}):
            self.assertTrue(server.session_selected(new_sid))
            self.assertEqual(server.newest_session(new_sid), pathlib.Path("/tmp/not-written-yet.jsonl"))

    def test_id_is_found_even_when_the_file_name_says_otherwise(self):
        """A session written into an existing file keeps the old name; the header row is
        the only authority. Resolving by `id[-8:] in name` missed these, so the picker's
        link fell through to "gone" and the page showed the running session instead."""
        write_session("--resolve--", "2026-01-01T00-00-00-000Z_ffffffff-1111-2222-3333-444455556666.jsonl", [
            {"type": "session", "id": SID, "cwd": "/tmp/resolve"},
        ])
        self.addCleanup(clean, "--resolve--")
        self.assertIsNotNone(server.session_path_by_id(SID))
        self.assertIsNone(server.session_path_by_id("ffffffff-1111-2222-3333-444455556666"))


class PendingBlock(unittest.TestCase):
    def setUp(self):
        self.saved = server.PENDING_FILE.read_text() if server.PENDING_FILE.exists() else None
        server.PENDING_FILE.parent.mkdir(parents=True, exist_ok=True)
        server.PENDING_FILE.write_text(json.dumps({
            "id": "p1", "pid": os.getpid(), "command": "rm -rf build", "reason": "destructive",
            "at": int(time.time() * 1000), "timeoutMs": 60000,
        }))
        # the block only renders when a live bridge with this pid *and* port exists
        self.bridge = {"port": 8123, "pid": os.getpid()}
        self.patch = mock.patch.object(server, "live_bridges", lambda: {SID: self.bridge})
        self.patch.start()

    def tearDown(self):
        self.patch.stop()
        if self.saved is None:
            server.PENDING_FILE.unlink(missing_ok=True)
        else:
            server.PENDING_FILE.write_text(self.saved)

    def test_block_shows_command_and_both_buttons(self):
        html = server.pending_html(SID, 8123, "full")
        self.assertIn("rm -rf build", html)
        self.assertIn("等待确认", html)
        self.assertIn("允许", html)
        self.assertIn("拒绝", html)

    def test_english_block(self):
        html = server.pending_html(SID, 8123, "full", "en")
        self.assertIn("Waiting for approval", html)
        self.assertIn("Allow", html)

    def test_long_command_is_truncated(self):
        server.PENDING_FILE.write_text(json.dumps({
            "id": "p2", "pid": os.getpid(), "command": "x" * 900,
            "at": int(time.time() * 1000), "timeoutMs": 60000,
        }))
        self.assertIn("已截断", server.pending_html(SID, 8123, "full"))

    def test_readonly_never_shows_command_text(self):
        self.assertEqual(server.pending_html(SID, 8123, "readonly"), "")

    def test_block_of_another_pid_is_not_shown(self):
        self.assertEqual(server.pending_html(SID, 9999, "full"), "")

    def test_stale_block_is_dropped(self):
        server.PENDING_FILE.write_text(json.dumps({
            "id": "p3", "pid": os.getpid(), "command": "old",
            "at": int(time.time() * 1000) - 600000, "timeoutMs": 1000,
        }))
        self.assertEqual(server.pending_html(SID, 8123, "full"), "")
        self.assertFalse(server.PENDING_FILE.exists())


class SmallHelpers(unittest.TestCase):
    def test_human(self):
        self.assertEqual(server.human(999), "999")
        self.assertEqual(server.human(1500), "2k")
        self.assertEqual(server.human(2_500_000), "2.5M")
        self.assertEqual(server.human(None), "0")

    def test_short_path_keeps_two_segments(self):
        self.assertEqual(server.short_path("/a/b/c/d"), "c/d")
        self.assertEqual(server.short_path(str(pathlib.Path.home()) + "/x/y"), "\u2026/x/y")

    def test_as_int_and_as_float_tolerate_garbage(self):
        self.assertEqual(server.as_int("12"), 12)
        self.assertEqual(server.as_int("x"), 0)
        self.assertAlmostEqual(server.as_float("1.5"), 1.5)
        self.assertEqual(server.as_float(None), 0.0)

    def test_usage_totals_sums_only_assistant_rows(self):
        rows = [
            {"type": "message", "message": {"role": "assistant",
                                            "usage": {"input": 10, "output": 2, "cost": 0.5}}},
            {"type": "message", "message": {"role": "user", "usage": {"input": 99}}},
        ]
        total = server.usage_totals(rows)
        self.assertEqual(total["input"], 10)
        self.assertAlmostEqual(total["cost"], 0.5)

    def test_parse_cookies_and_qint(self):
        self.assertEqual(server.parse_cookies("a=1; b=2")["b"], "2")
        self.assertEqual(server.qint({"n": ["7"]}, "n", 12, 1, 200), 7)
        self.assertEqual(server.qint({"n": ["999"]}, "n", 12, 1, 200), 200)
        self.assertEqual(server.qint({}, "n", 12, 1, 200), 12)

    def test_mask_text_leaves_short_fragments_alone(self):
        # only lines long enough to be a real credential are masked, otherwise the
        # page would gut ordinary words that happen to sit in masked_secrets
        self.assertEqual(server.mask_text("x short y"), "x short y")

    def test_atomic_write_leaves_no_temp_files(self):
        target = EINK / "atomic-test.json"
        server.atomic_write(target, "{}")
        self.assertEqual(target.read_text(), "{}")
        self.assertEqual(sorted(p.name for p in EINK.glob("atomic-test*")), ["atomic-test.json"])
        target.unlink()

    def test_trust_hours_from_env(self):
        with mock.patch.dict(os.environ, {"EINK_TRUST_HOURS": "6"}):
            self.assertEqual(server.trust_hours(), 6.0)
        with mock.patch.dict(os.environ, {"EINK_TRUST_HOURS": ""}):
            self.assertEqual(server.trust_hours(), 0.0)

    def test_client_ip_prefers_the_socket_peer(self):
        handler = types.SimpleNamespace(client_address=("10.0.0.9", 1234))
        self.assertEqual(server.client_ip(handler), "10.0.0.9")

    def test_ipv6_loopback_and_cidr(self):
        self.assertTrue(server.ip_allowed("::1", "")[0])
        (EINK / "allow_ips").write_text("10.9.0.0/16\n")
        try:
            self.assertTrue(server.ip_allowed("10.9.1.2", "")[0])
            self.assertFalse(server.ip_allowed("10.10.1.2", "")[0])
        finally:
            (EINK / "allow_ips").write_text("127.0.0.1\n")

    def test_git_branch_reads_head_without_spawning_git(self):
        repo = EINK / "fake-repo"
        (repo / ".git" / "refs" / "heads").mkdir(parents=True)
        (repo / ".git" / "HEAD").write_text("ref: refs/heads/topic\n")
        (repo / ".git" / "refs" / "heads" / "topic").write_text("deadbeef\n")
        try:
            server.BRANCH_CACHE.clear()
            self.assertEqual(server.git_branch(str(repo)), "topic")
            server.BRANCH_CACHE.clear()
            self.assertEqual(server.git_branch("/nonexistent"), "")
        finally:
            shutil.rmtree(repo, ignore_errors=True)
            server.BRANCH_CACHE.clear()


class SessionResolution(unittest.TestCase):
    def setUp(self):
        self.path = write_session("--resolve--", "2026-03-03T00-00-00-000Z_%s.jsonl" % SID, [
            {"type": "session", "id": SID, "cwd": "/tmp/resolve"},
        ])
        server.VIEW_FILE.unlink(missing_ok=True)

    def tearDown(self):
        clean("--resolve--")
        server.VIEW_FILE.unlink(missing_ok=True)

    def test_session_path_by_id_matches_the_tail(self):
        self.assertEqual(server.session_path_by_id(SID), self.path)

    def test_unknown_id_is_not_selected(self):
        self.assertFalse(server.session_selected("ffffffff-0000-1111-2222-333333333333"))
        self.assertTrue(server.session_selected(SID))
        self.assertTrue(server.session_selected(""))

    def test_remember_and_read_back(self):
        self.assertEqual(server.remembered_sid(), "")
        server.remember_sid(SID)
        self.assertEqual(server.remembered_sid(), SID)

    def test_corrupt_view_file_is_ignored(self):
        server.VIEW_FILE.write_text("{not json")
        self.assertEqual(server.remembered_sid(), "")

    def test_resolve_prefers_the_remembered_session(self):
        server.remember_sid(SID)
        path, sid, gone = server.resolve_view("", "full")
        self.assertEqual(sid, SID)
        self.assertEqual(path, self.path)
        self.assertEqual(gone, "")

    def test_resolve_reports_a_stale_id(self):
        _path, sid, gone = server.resolve_view("ffffffff-0000-1111-2222-333333333333", "full")
        self.assertEqual(sid, "")
        self.assertEqual(gone, "ffffffff-0000-1111-2222-333333333333")

    def test_resolve_drops_a_choice_on_a_readonly_network(self):
        server.remember_sid(SID)
        _path, sid, gone = server.resolve_view("ffffffff-0000-1111-2222-333333333333", "readonly")
        self.assertEqual(sid, SID)      # the remembered one, never the client's pick
        self.assertEqual(gone, "")

    def test_rendered_session_id_follows_the_pin(self):
        server.remember_sid(SID)
        self.assertEqual(server.rendered_session_id(), SID)


class CapabilityEdges(unittest.TestCase):
    def setUp(self):
        self.saved = (EINK / "trust.json").read_text() if (EINK / "trust.json").exists() else None

    def tearDown(self):
        if self.saved is None:
            (EINK / "trust.json").unlink(missing_ok=True)
        else:
            (EINK / "trust.json").write_text(self.saved)

    def test_corrupt_trust_file_means_readonly(self):
        (EINK / "trust.json").write_text("not json")
        handler = base.fake_handler(cookie="pieink=" + "a" * 32, ip="192.168.3.25", local="192.168.3.45")
        self.assertEqual(server.caps_for(handler), "readonly")

    def test_confirmation_expires_after_the_configured_window(self):
        (EINK / "trust.json").write_text(json.dumps({
            "confirmed": ["192.168.3.0/24"], "peers": ["192.168.3.0/24"],
            "readonly": False,
            "stamp": {"subnet": "192.168.3.0/24", "at": 0.5},   # unlocked in 1970
        }))
        handler = base.fake_handler(cookie="pieink=" + "a" * 32, ip="192.168.3.25", local="192.168.3.45")
        with mock.patch.dict(os.environ, {"EINK_TRUST_HOURS": "1"}):
            self.assertEqual(server.caps_for(handler), "readonly")


class InfraHelpers(unittest.TestCase):
    """The small pieces the page depends on but never shows directly."""

    def test_ua_allow_list_falls_back_to_the_env(self):
        saved = (EINK / "uas").read_text()
        (EINK / "uas").write_text("# everything commented out\n")
        try:
            with mock.patch.dict(os.environ, {"EINK_ALLOW_UA": "Firefox, Chrome"}):
                self.assertEqual(server.ua_allow_list(), ["firefox", "chrome"])
        finally:
            (EINK / "uas").write_text(saved)

    def test_append_bounded_rotates_past_the_limit(self):
        log = EINK / "bounded.log"
        log.unlink(missing_ok=True)
        (log.parent / "bounded.log.1").unlink(missing_ok=True)
        try:
            server.append_bounded(log, "x" * 200, limit=100)
            server.append_bounded(log, "second", limit=100)
            self.assertTrue((log.parent / "bounded.log.1").exists())
            self.assertIn("second", log.read_text())
        finally:
            log.unlink(missing_ok=True)
            (log.parent / "bounded.log.1").unlink(missing_ok=True)

    def test_diag_seen_reads_the_log_once(self):
        saved = server.DIAG_LOG.read_text() if server.DIAG_LOG.exists() else None
        server.DIAG_LOG.write_text("12:00:00\tip=1.2.3.4\tev=x\nnot a beacon line\n")
        server._DIAG_SEEN = None   # type: ignore[attr-defined]
        try:
            seen = server._diag_seen()
            self.assertIn("ip=1.2.3.4\tev=x", seen)
        finally:
            server._DIAG_SEEN = None   # type: ignore[attr-defined]
            if saved is None:
                server.DIAG_LOG.unlink(missing_ok=True)
            else:
                server.DIAG_LOG.write_text(saved)

    def test_load_fails_ignores_garbage_and_expired_entries(self):
        saved = server.FAILS_FILE.read_text() if server.FAILS_FILE.exists() else None
        server.FAILS_FILE.write_text(json.dumps({
            "fails": {"1.1.1.1": [2, time.time()], "2.2.2.2": ["x"], "3.3.3.3": [9, 0]},
            "blocked": {"4.4.4.4": time.time() + 60, "5.5.5.5": "soon", "6.6.6.6": 0},
        }))
        try:
            server._FAILS.clear()
            server._BLOCKED.clear()
            server.load_fails()
            self.assertIn("1.1.1.1", server._FAILS)
            self.assertNotIn("2.2.2.2", server._FAILS)
            self.assertNotIn("3.3.3.3", server._FAILS)      # older than 10 minutes
            self.assertIn("4.4.4.4", server._BLOCKED)
            self.assertNotIn("5.5.5.5", server._BLOCKED)
            self.assertNotIn("6.6.6.6", server._BLOCKED)
        finally:
            server._FAILS.clear()
            server._BLOCKED.clear()
            if saved is None:
                server.FAILS_FILE.unlink(missing_ok=True)
            else:
                server.FAILS_FILE.write_text(saved)

    def test_load_fails_with_a_corrupt_file_is_a_noop(self):
        saved = server.FAILS_FILE.read_text() if server.FAILS_FILE.exists() else None
        server.FAILS_FILE.write_text("{not json")
        try:
            server._FAILS.clear()
            server.load_fails()
            self.assertEqual(server._FAILS, {})
        finally:
            if saved is None:
                server.FAILS_FILE.unlink(missing_ok=True)
            else:
                server.FAILS_FILE.write_text(saved)

    def test_pid_alive_variants(self):
        self.assertTrue(server.pid_alive(os.getpid()))
        self.assertFalse(server.pid_alive(0))
        self.assertFalse(server.pid_alive(-5))
        self.assertFalse(server.pid_alive("nope"))
        self.assertFalse(server.pid_alive(999999))

    def test_git_head_reads_this_checkout(self):
        self.assertRegex(server.git_head(), r"^[0-9a-f?]{1,7}$")

    def test_git_branch_detached_head(self):
        repo = EINK / "detached"
        (repo / ".git").mkdir(parents=True)
        (repo / ".git" / "HEAD").write_text("abc1234def\n")
        try:
            server.BRANCH_CACHE.clear()
            self.assertEqual(server.git_branch(str(repo)), "abc1234")
        finally:
            shutil.rmtree(repo, ignore_errors=True)
            server.BRANCH_CACHE.clear()

    def test_git_branch_missing_dot_git(self):
        server.BRANCH_CACHE.clear()
        self.assertEqual(server.git_branch(str(EINK)), "")
        server.BRANCH_CACHE.clear()

    def test_session_meta_without_a_session_line(self):
        p = server.SESSIONS / "--meta--" / "plain.jsonl"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text('{"type": "message", "message": {"role": "user", "content": "first line"}}\n')
        try:
            meta = server.session_meta(p)
            self.assertEqual(meta["first"], "first line")
            self.assertEqual(meta["id"], "")
        finally:
            clean("--meta--")

    def test_session_meta_of_a_missing_file(self):
        self.assertEqual(server.session_meta(pathlib.Path("/nope.jsonl")), {})

    def test_session_is_main_allows_renamed_main_and_hides_child_markers(self):
        base = server.SESSIONS / "--child-detection--"
        base.mkdir(parents=True, exist_ok=True)
        main = base / "main.jsonl"
        main.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in [
            {"type": "session", "id": "main-1", "cwd": "/tmp/project"},
            {"type": "session_info", "id": "si-1", "name": "开发新功能"},
            {"type": "message", "id": "m1", "message": {"role": "user", "content": "hi"}},
        ]) + "\n")
        child_parent = base / "child-parent.jsonl"
        child_parent.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in [
            {"type": "session", "id": "child-1", "cwd": "/tmp/project",
             "parentSession": str(main)},
            {"type": "session_info", "id": "si-2", "name": "reviewer"},
        ]) + "\n")
        child_workflow = base / "child-workflow.jsonl"
        child_workflow.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in [
            {"type": "session", "id": "child-2", "cwd": "/tmp/project"},
            {"type": "session_info", "id": "si-3", "name": "native:worker:attempt-1"},
        ]) + "\n")
        try:
            self.assertTrue(server.session_is_main(main))
            self.assertFalse(server.session_is_main(child_parent))
            self.assertFalse(server.session_is_main(child_workflow))
        finally:
            clean("--child-detection--")

    def test_newest_session_uses_pi_session_file_as_a_last_resort(self):
        p = server.SESSIONS / "--env--" / "s.jsonl"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text('{"type": "session"}\n')
        try:
            with mock.patch.dict(os.environ, {"PI_SESSION_FILE": str(p)}), \
                 mock.patch.object(server, "live_bridges", dict), \
                 mock.patch.object(server, "bridge_state", lambda: None):
                self.assertEqual(server.newest_session(""), p)
        finally:
            clean("--env--")

    def test_newest_session_follows_bridge_json(self):
        p = server.SESSIONS / "--bj--" / "s.jsonl"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text('{"type": "session"}\n')
        try:
            with mock.patch.object(server, "live_bridges", dict), \
                 mock.patch.object(server, "bridge_state",
                                   lambda: {"sessionFile": str(p), "port": 1, "pid": os.getpid()}):
                self.assertEqual(server.newest_session(""), p)
        finally:
            clean("--bj--")

    def test_bridge_state_needs_a_live_pid_and_a_session(self):
        saved = server.STATE_FILE.read_text() if server.STATE_FILE.exists() else None
        try:
            server.STATE_FILE.write_text(json.dumps({"pid": 0, "port": 1}))
            self.assertIsNone(server.bridge_state())
            server.STATE_FILE.write_text(json.dumps({"pid": os.getpid(), "port": 1}))
            self.assertIsNone(server.bridge_state())     # no sessionFile
            server.STATE_FILE.write_text(json.dumps(
                {"pid": os.getpid(), "port": 1, "sessionFile": "/tmp/x.jsonl"}))
            self.assertEqual(server.bridge_state()["port"], 1)
        finally:
            if saved is None:
                server.STATE_FILE.unlink(missing_ok=True)
            else:
                server.STATE_FILE.write_text(saved)

    def test_bridge_alive_is_false_without_a_listener(self):
        with mock.patch.object(server, "bridge_port", lambda: 1):
            self.assertFalse(server.bridge_alive())

    def test_ip_allowed_rejects_rubbish_entries(self):
        (EINK / "allow_ips").write_text("not-an-ip\n10.0.0.0/99\n")
        try:
            self.assertFalse(server.ip_allowed("10.0.0.5", "")[0])
        finally:
            (EINK / "allow_ips").write_text("127.0.0.1\n")

    def test_md_multiline_quote_and_list_continuation(self):
        html = server.md("> line one\n> line two\n\n- item **bold**\ncontinued\n")
        self.assertIn("line one", html)
        self.assertIn("line two", html)
        self.assertIn("<b>bold</b>", html)
        self.assertIn("continued", html)


class BridgeRegistry(unittest.TestCase):
    """live_bridges() decides which sessions the page may act on. Every entry that
    cannot be proven alive must be dropped: acting on a reused pid would send the
    button to an unrelated process."""

    def setUp(self):
        self.saved = server.BRIDGES_FILE.read_text() if server.BRIDGES_FILE.exists() else None
        server._LIVE_CACHE[0] = 0
        self.addCleanup(setattr, server._LIVE_CACHE, "__getitem__", None) if False else None

    def tearDown(self):
        if self.saved is None:
            server.BRIDGES_FILE.unlink(missing_ok=True)
        else:
            server.BRIDGES_FILE.write_text(self.saved)
        server._LIVE_CACHE[0] = 0
        server._LIVE_CACHE[1] = {}

    def _write(self, entries):
        server.BRIDGES_FILE.write_text(json.dumps(entries))
        server._LIVE_CACHE[0] = 0    # else the previous test's registry is still cached
        server._LIVE_CACHE[0] = 0

    def test_only_entries_with_a_live_pid_and_a_recent_heartbeat_survive(self):
        now = time.time()
        def iso(offset):
            return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(now + offset)) + ".000Z"
        self._write({
            "ok": {"pid": os.getpid(), "port": 8123, "updatedAt": iso(0)},
            "not-a-dict": "x",
            "zero-pid": {"pid": 0, "port": 1, "updatedAt": iso(0)},
            "dead-pid": {"pid": 999999, "port": 1, "updatedAt": iso(0)},
            "bad-time": {"pid": os.getpid(), "port": 1, "updatedAt": "yesterday"},
            "stale": {"pid": os.getpid(), "port": 1, "updatedAt": iso(-3600)},
        })
        live = server.live_bridges()
        self.assertEqual(list(live), ["ok"])

    def test_missing_registry_is_empty(self):
        server.BRIDGES_FILE.unlink(missing_ok=True)
        server._LIVE_CACHE[0] = 0
        self.assertEqual(server.live_bridges(), {})

    def test_newest_session_follows_the_latest_heartbeat(self):
        old = write_session("--live1--", "old.jsonl", [{"type": "session", "id": "old"}])
        new = write_session("--live2--", "new.jsonl", [{"type": "session", "id": "new"}])
        live = {
            "old": {"sessionFile": str(old), "updatedAt": "2026-01-01T00:00:00.000Z"},
            "new": {"sessionFile": str(new), "updatedAt": "2026-01-02T00:00:00.000Z"},
        }
        try:
            with mock.patch.object(server, "live_bridges", lambda: live):
                # str(): /var and /private/var are the same file but not the same Path
                self.assertEqual(str(server.newest_session("")), str(new))
            live["new"]["sessionFile"] = "/nonexistent.jsonl"
            with mock.patch.object(server, "live_bridges", lambda: live), \
                 mock.patch.object(server, "bridge_state", lambda: None), \
                 mock.patch.dict(os.environ, {"PI_SESSION_FILE": ""}):
                # the heartbeat points at a file that no longer exists: never hand
                # back a path the page cannot read
                fallback = server.newest_session("")
                self.assertTrue(fallback is None or fallback.exists())
        finally:
            clean("--live1--")
            clean("--live2--")

    def test_pending_block_and_status_marker_reach_the_page(self):
        server.PENDING_FILE.write_text(json.dumps({
            "id": "p", "pid": os.getpid(), "command": "rm -rf x",
            "at": int(time.time() * 1000), "timeoutMs": 60000}))
        self.addCleanup(server.PENDING_FILE.unlink, missing_ok=True)
        p = write_session("--pend--", "s.jsonl", [{"type": "session", "id": SID}])
        live = {SID: {"pid": os.getpid(), "port": 8123}}
        try:
            with mock.patch.object(server, "live_bridges", lambda: live):
                _d, frag, status, _f, items, _b = server.render(p, 20, False, False, port=8123)
            self.assertIn("等待确认", frag)
            self.assertEqual(items[-1][0], "pending")
            self.assertIn("待确认", status)
        finally:
            clean("--pend--")

    def test_branch_and_cache_write_reach_the_status_line(self):
        repo = EINK / "branchrepo"
        (repo / ".git" / "refs" / "heads").mkdir(parents=True)
        (repo / ".git" / "HEAD").write_text("ref: refs/heads/feature\n")
        (repo / ".git" / "refs" / "heads" / "feature").write_text("abc\n")
        p = write_session("--branch--", "s.jsonl", [
            {"type": "session", "id": SID, "cwd": str(repo)},
            {"type": "message", "id": "m", "timestamp": "t",
             "message": {"role": "assistant",
                         "usage": {"input": 1, "output": 2, "cacheRead": 3, "cacheWrite": 4},
                         "content": [{"type": "text", "text": "ok"}]}},
        ])
        try:
            server.BRANCH_CACHE.clear()
            _d, _f, status, _ft, _i, _b = server.render(p, 20, False, False)
            self.assertIn("feature", status)
            # cacheWrite/cacheRead/cache-hit were dropped from the status line: it is
            # one 9px line that also carries the footer links, and those numbers never
            # changed a decision. See render().
            self.assertNotIn("W4", status)
        finally:
            clean("--branch--")
            shutil.rmtree(repo, ignore_errors=True)
            server.BRANCH_CACHE.clear()

    def test_row_cache_is_cleared_when_it_grows_too_large(self):
        server.ROW_HTML.clear()
        for i in range(20001):
            server.ROW_HTML[("k", i)] = False
        p = write_session("--rows--", "s.jsonl", [{"type": "session", "id": SID}])
        try:
            server.row_html(str(p), {"type": "message", "id": "x",
                                     "message": {"role": "user", "content": "hi"}}, 0, False, False)
            self.assertLess(len(server.ROW_HTML), 20001)
        finally:
            clean("--rows--")
            server.ROW_HTML.clear()

    def test_log_action_rotates_past_a_megabyte(self):
        log = server.ACTION_LOG
        saved = log.read_text() if log.exists() else None
        rotated = pathlib.Path(str(log) + ".1")
        rotated.unlink(missing_ok=True)
        log.write_text("x" * (1_000_001))
        try:
            server.log_action("1.2.3.4", "full", "say", 200, "abcdef12")
            self.assertTrue(rotated.exists())
            self.assertIn("action=say", log.read_text())
        finally:
            log.unlink(missing_ok=True)
            rotated.unlink(missing_ok=True)
            if saved is not None:
                log.write_text(saved)

    def test_confirm_network_stamps_the_subnet(self):
        saved = server.TRUST_FILE.read_text() if server.TRUST_FILE.exists() else None
        server.TRUST_FILE.write_text(json.dumps({"confirmed": [], "peers": [], "readonly": True}))
        handler = base.fake_handler(cookie="pieink=" + "a" * 32, ip="192.168.3.25", local="192.168.3.45")
        try:
            with mock.patch.object(server, "host_subnet", lambda _h: "192.168.3.0/24"), \
                 mock.patch.object(server, "peer_subnet", lambda _h: "192.168.3.0/24"):
                server.confirm_network(handler)
            state = json.loads(server.TRUST_FILE.read_text())
            self.assertIn("192.168.3.0/24", state["confirmed"])
            self.assertFalse(state["readonly"])
            self.assertEqual(state["stamp"]["subnet"], "192.168.3.0/24")
            self.assertGreater(state["stamp"]["at"], 0)
        finally:
            if saved is None:
                server.TRUST_FILE.unlink(missing_ok=True)
            else:
                server.TRUST_FILE.write_text(saved)

    def test_git_branch_follows_a_worktree_gitdir_file(self):
        real = EINK / "realgit" / ".git"
        (real / "refs" / "heads").mkdir(parents=True)
        (real / "HEAD").write_text("ref: refs/heads/wt\n")
        (real / "refs" / "heads" / "wt").write_text("def\n")
        work = EINK / "worktree"
        work.mkdir()
        (work / ".git").write_text("gitdir: %s\n" % real)
        try:
            server.BRANCH_CACHE.clear()
            self.assertEqual(server.git_branch(str(work)), "wt")
        finally:
            shutil.rmtree(EINK / "realgit", ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)
            server.BRANCH_CACHE.clear()

    def test_short_path_of_home_itself(self):
        self.assertTrue(server.short_path(str(pathlib.Path.home())))


if __name__ == "__main__":
    unittest.main(verbosity=2)
