#!/usr/bin/env python3
"""E-ink friendly viewer for a pi session jsonl.

GET /       -> shell page (ES5 JS, polls /data, only repaints when content changes)
GET /data   -> {"v": "<hash>", "html": "<fragment>"}
GET /static -> plain page with meta refresh (JS-less fallback)

Env: PI_SESSION_FILE (default: newest *.jsonl under ~/.pi/agent/sessions)
"""

import base64
import datetime
import hashlib
import hmac
import html
import ipaddress
import json
import mmap
import os
import re
import secrets
import socket
import struct
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, urlencode, urlparse, urlsplit

import api
import autoloop
import control_cards
import e2ee
import push
import supervisor

PORT = int(os.environ.get("EINK_PORT", "8000"))
# Bind one interface when the box has more (utun, docker bridges): 0.0.0.0 exposes
# the page on every one of them.
BIND = os.environ.get("EINK_BIND", "0.0.0.0")
# Public ingress (reverse tunnel / TLS terminator) must not accept the 6-digit pin:
# it is a LAN convenience, and on an internet-facing endpoint the 32-char token is
# the only credential strong enough to guard a shell-capable agent.
NO_PIN = os.environ.get("EINK_NO_PIN") == "1"
BRIDGE_PORT = int(os.environ.get("EINK_BRIDGE_PORT", "8001"))
SESSIONS = Path.home() / ".pi/agent/sessions"
TOKEN_FILE = Path.home() / ".pi/eink/token"
ALLOW_FILE = Path.home() / ".pi/eink/allow_ips"
# 7 days, refreshed on use. A month-long cookie on a Kindle carried between home,
# office and cafés is a long time to have someone else's token in your pocket.
COOKIE_MAX_AGE = 7 * 24 * 3600
TRUST_FILE = Path.home() / ".pi/eink/trust.json"
FAILS_FILE = Path.home() / ".pi/eink/fails.json"
ACTION_LOG = Path.home() / ".pi/eink/actions.log"
# short code for the Kindle's awful keyboard; the long token still works for scripts
PIN_FILE = Path.home() / ".pi/eink/pin"
PENDING_FILE = Path.home() / ".pi/eink/pending.json"
UA_FILE = Path.home() / ".pi/eink/uas"
UA_SEEN = Path.home() / ".pi/eink/ua_seen.log"
DIAG_LOG = Path.home() / ".pi/eink/diag.log"
MASK_FILE = Path.home() / ".pi/eink/masked_secrets"
# the session the viewer last rendered; server-written, so a read-only client
# cannot use it to reach a session it was not already shown
VIEW_FILE = Path.home() / ".pi/eink/view.json"
# written by the pi extension: which session and port actually accept actions
STATE_FILE = Path.home() / ".pi/eink/bridge.json"
BRIDGES_FILE = Path.home() / ".pi/eink/bridges.json"  # sessionId -> {port, pid, cwd, sessionFile, updatedAt}
HISTORY_FILE = Path.home() / ".pi/eink/history.json"
# pi-extensible-workflows 的 run 目录：<home>/.pi/workflows/projects/<proj>/sessions/<sid>/runs/<runId>/summary.json
WORKFLOWS_DIR = Path.home() / ".pi/workflows/projects"
ACCESS_LOG = Path.home() / ".pi/eink/access.log"   # one line per page view, not per poll  # sessionId -> commands sent from the box
API_PERF_LOG = Path.home() / ".pi/eink/api-perf.log"
# Stable per-process epoch: snapshot seq resets when the viewer restarts; clients use
# (epoch, seq) together to reject stale REST/SSE snapshots without sticking after reset.
VIEWER_EPOCH = "%d-%s" % (int(time.time() * 1000), os.urandom(4).hex())
# Where "+ new session" may start one: the sub-directories listed here, plus any
# directory that already runs pi. Mirrors the bridge's EINK_PROJECT_ROOTS gate - the
# bridge refuses a dir outside it, so the page must not offer one.
PROJECT_ROOTS = [p.strip() for p in
                 os.environ.get("EINK_PROJECT_ROOTS", str(Path.home() / "Documents" / "Program")).split(":")
                 if p.strip()]
PROJECT_ROOTS_FILE = Path.home() / ".pi/eink/project-roots.json"
PORTFOLIO_FILE = Path.home() / ".pi/eink/portfolio.json"
SUPERVISOR_DIR = Path.home() / ".pi/eink/supervisor"
SUPERVISOR_CONFIG = Path.home() / ".pi/eink/supervisor.json"
AUTOLOOP_CONFIG = Path.home() / ".pi/eink/autoloop.json"
AUTOLOOP_STATE = Path.home() / ".pi/eink/autoloop-notified.json"
# A phone uploads a (canvas-resized) JPEG as base64 in the /act/say form; everything
# else keeps the old 8 KB cap. The VPS edge allows 2 MB per request.
SAY_BODY_MAX = 7_000_000
# Form-text actions (ask answers, queued text) carry up to 2000 chars per field; a
# Chinese string URL-encodes to ~9 bytes per char, so 8 KB silently dropped valid input
# before it reached the bridge.
FORM_BODY_MAX = 131_072  # 4 questions x 2000 CJK chars URL-encoded (~72 KB) + JSON overhead
COOKIE = "pieink"
LANG_COOKIE = "pielang"
FONT_COOKIE = "piefs"
# Page furniture only (~35 strings). Conversation content is never translated.
# Default is Chinese: that is what the reader uses daily; English is opt-in with
# ?lang or /lang?l=en, because an English README reader should still be able to
# read the buttons.
STRINGS = {
    "stop": ("\u505c\u4e0b", "Stop"),
    "continue": ("\u7ee7\u7eed", "Continue"),
    "review": ("\u5ba1\u67e5", "Review"),
    "execute": ("\u6267\u884c", "Run"),
    "status": ("\u72b6\u6001", "Status"),
    "unlock": ("\u89e3\u9501", "Unlock"),
    "send": ("\u53d1\u9001", "Send"),
    "photo": ("\u56fe\u7247", "Image"),
    "photo_pick": ("\u4e0a\u4f20\u56fe\u7247", "Attach an image"),
    "photo_tag": ("[\u56fe\u7247]", "[image]"),
    "photo_fail": ("\u56fe\u7247\u8bfb\u4e0d\u51fa\u6765\uff0c\u6362\u4e00\u5f20\u8bd5\u8bd5",
                   "Could not read that image - try another"),
    "photo_big": ("\u56fe\u7247\u592a\u5927\uff08\u538b\u7f29\u540e\u4ecd\u8d85\u8fc7\u4e0a\u9650\uff09",
                  "Image too large (still over the limit)"),
    "photo_bad": ("\u56fe\u7247\u683c\u5f0f\u4e0d\u652f\u6301", "Unsupported image"),
    "photo_limit": ("\u6700\u591a\u4e0a\u4f20 4 \u5f20\u56fe\u7247", "Up to 4 images"),
    "bridge_no_image": ("\u8be5\u4f1a\u8bdd\u7684 bridge \u662f\u65e7\u7248\uff08\u4e0d\u652f\u6301\u56fe\u7247\uff09\uff0c\u5728\u7535\u8111\u4e0a\u8f93\u5165 /reload \u6216\u91cd\u542f pi \u540e\u518d\u53d1",
                        "This session's bridge is an older build (no image support) - run /reload in pi or restart it first"),
    "ask_title": ("\u4ee3\u7406\u5728\u7b49\u4f60\u9009\u62e9", "The agent is asking"),
    "ask_submit": ("\u63d0\u4ea4", "Submit"),
    "ask_cancel": ("\u53d6\u6d88", "Cancel"),
    "ask_custom": ("\u5176\u4ed6\u7b54\u6848\uff08\u53ef\u9009\uff09", "Other answer (optional)"),
    "ask_need": ("\u6bcf\u9898\u81f3\u5c11\u9009\u4e00\u4e2a\u6216\u586b\u5199\u7b54\u6848", "Answer every question"),
    "bg_role": ("bg", "bg"),
    "note_role": ("note", "note"),
    "bg_panel_head": ("\u540e\u53f0\u4efb\u52a1 \u00b7 %s \u8fd0\u884c\u4e2d / %s",
                      "Background tasks \u00b7 %s running / %s"),
    "bg_logs_btn": ("\u65e5\u5fd7", "Log"),
    "bg_kill_btn": ("\u505c\u6b62", "Stop"),
    "bg_logs_title": ("\u4efb\u52a1\u65e5\u5fd7", "Task log"),
    "bg_logs_fail": ("\u8bfb\u4e0d\u5230\u4efb\u52a1\u65e5\u5fd7", "Could not read task log"),
    "body_too_big": ("\u5185\u5bb9\u592a\u957f", "Payload too large"),
    "more_agents": ("\u2026 \u53e6 %s \u4e2a agent", "\u2026 %s more agent(s)"),
    "more_tasks": ("\u2026 \u53e6 %s \u9879", "\u2026 %s more"),
    "more_bg": ("\u2026 \u53e6 %s \u4e2a", "\u2026 %s more"),
    "todo_heading": ("\u4efb\u52a1\u6e05\u5355 (%s/%s)", "Todos (%s/%s)"),
    "subagents_role": ("subagents", "subagents"),
    "subagents_head": ("\u5b50\u4ee3\u7406 \u00b7 %s \u8fd0\u884c\u4e2d / %s", "subagents \u00b7 %s running / %s"),
    "subagents_relation_parallel": ("\u5e76\u884c", "parallel"),
    "subagents_relation_serial": ("\u4e32\u884c", "serial"),
    "subagents_relation_mixed": ("\u6df7\u5408", "mixed"),
    "subagents_relation_unknown": ("\u5de5\u4f5c\u6d41", "workflow"),
    "subagents_group": ("%s \u00b7 %d \u4e2a\u5b50\u4ee3\u7406", "%s \u00b7 %d subagents"),
    "allow": ("\u5141\u8bb8", "Allow"),
    "deny": ("\u62d2\u7edd", "Deny"),
    "say_placeholder": ("\u8f93\u5165\u6307\u4ee4\uff0c\u56de\u8f66\u53d1\u9001", "Type a command, Enter to send"),
    "awaiting": ("\u7b49\u5f85\u786e\u8ba4", "Waiting for approval"),
    "theme_day": ("\u65e5\u95f4", "Day"),
    "theme_night": ("\u591c\u95f4", "Night"),
    "redraw": ("\u91cd\u7ed8", "Redraw"),
    "sessions": ("\u4f1a\u8bdd\u5217\u8868", "Sessions"),
    "sessions_short": ("\u4f1a\u8bdd", "Sessions"),
    "lang_switch": ("EN", "\u4e2d\u6587"),
    "bridge_stale": (" / bridge \u65e7\u7248\uff08\u4f1a\u8bdd\u672a\u4e0a\u62a5\uff09", " / bridge out of date"),
    "bridge_off": (" / bridge \u672a\u6fc0\u6d3b", " / bridge not running"),
    "pending_note": (" / \u5f85\u786e\u8ba4", " / awaiting approval"),
    "no_bridge_view": ("\u8be5\u4f1a\u8bdd\u672a\u5728\u8fd0\u884c\uff0c\u53ea\u80fd\u67e5\u770b\uff08\u6ca1\u6709\u53ef\u7528\u7684\u52a8\u4f5c\u6309\u94ae\uff09",
                       "This session is not running - nothing to press"),
    "readonly_prompt": ("\u6b64\u7f51\u7edc\u4e3a\u53ea\u8bfb\u3002\u8f93\u5165 PIN \u624d\u80fd\u6253\u5b57\u6216\u6267\u884c\uff1a",
                        "Read-only network. Enter the PIN to type or run:"),
    "readonly_hint": ("\u8be5\u7f51\u7edc\u53ea\u8bfb\uff1a\u53ea\u80fd\u67e5\u770b\u4e0e\u505c\u4e0b\u3002",
                      "Read-only network: view and stop only."),
    "gone_notice": ("\u4f1a\u8bdd %s \u5df2\u4e0d\u53ef\u7528\uff08\u6587\u4ef6\u4e0d\u5728\u6216\u5df2\u79fb\u8d70\uff09\uff0c\u5df2\u5207\u5230\u5f53\u524d\u4f1a\u8bdd",
                    "Session %s is gone (file missing or moved) - showing the current session"),
    "note_label": ("\u63d0\u793a", "Note"),
    "workflow_role": ("workflow", "workflow"),
    "workflow_running": ("%s · %s/%s 完成 · 正在跑 %s", "%s · %s/%s done · running %s"),
    "workflow_waiting": ("%s · %s/%s 完成 · %s", "%s · %s/%s done · %s"),
    "compacted": ("\u4e0a\u4e0b\u6587\u5df2\u538b\u7f29", "context compacted"),
    "compacted_before": ("\uff08\u6b64\u524d %s tokens\uff09", " (%s tokens before)"),
    "branch_summary": ("\u5206\u652f\u6458\u8981", "branch summary"),
    "no_sessions": ("(\u6ca1\u6709\u4f1a\u8bdd)", "(no sessions)"),
    "empty_value": ("(\u7a7a)", "(empty)"),
    "running_at": ("%s \u8fd0\u884c\u4e2d :%s", "%s running :%s"),
    "new_session": ("\uff0b \u65b0\u4f1a\u8bdd", "+ New session"),
    "new_session_hint": ("\u9009\u4e00\u4e2a\u9879\u76ee\u76ee\u5f55", "pick a project directory"),
    "new_session_none": ("\u6ca1\u6709\u8fd0\u884c\u4e2d\u7684 pi \u4f1a\u8bdd\uff1a\u65b0\u4f1a\u8bdd\u53ea\u80fd\u5efa\u5728\u5df2\u7ecf\u8dd1\u7740 pi \u7684\u76ee\u5f55\u91cc",
                         "No running pi session: a new session can only start in a directory that already runs pi"),
    "new_session_running": ("%d \u4e2a\u4f1a\u8bdd\u5728\u8fd0\u884c", "%d sessions running"),
    "new_session_hidden": ("\u8fd8\u6709 %d \u4e2a\u76ee\u5f55\u672a\u5217\u51fa\uff08\u8fd9\u91cc\u53ea\u5217\u6700\u8fd1\u52a8\u8fc7\u7684\uff09",
                            "%d more directories not listed (recently touched first)"),
    "new_here_hint": ("\u65b0\u7a97\u53e3\u91cc\u6253\u5f00\uff0c\u4e0d\u5f71\u54cd\u5f53\u524d\u4f1a\u8bdd",
                      "opens in a new window; this session stays as it is"),
    "new_session_here": ("\uff0b \u65b0\u5efa\u4f1a\u8bdd", "+ New session"),
    "port_label": ("\u7aef\u53e3 %s", "port %s"),
    "running_label": ("\u8fd0\u884c\u4e2d", "running"),
    "run_chip": ("\u5728\u8dd1", "live"),
    "menu_title": ("\u83dc\u5355", "Menu"),
    "menu_home": ("\u4e3b\u9875", "Home"),
    "menu_reload": ("\u91cd\u65b0\u52a0\u8f7d", "Reload"),
    "menu_font_up": ("\u5b57\u53f7 A\uff0b", "Font A+"),
    "menu_font_down": ("\u5b57\u53f7 A\uff0d", "Font A\u2212"),
    "menu_desktop": ("\u684c\u9762", "Desktop"),
    "menu_open": ("\u6253\u5f00", "Open"),
    "all_projects": ("\u6240\u6709\u9879\u76ee", "All projects"),
    "new_session_live": ("pi \u5728\u8fd9\u91cc\u8dd1\u7740", "pi is running here"),
    "new_session_old_bridge": ("\u8fd9\u4e2a\u9875\u9762\u7684 bridge \u662f\u65e7\u7248\uff0c\u5728\u8be5\u4f1a\u8bdd\u91cc /reload \u540e\u624d\u80fd\u5f00\u65b0\u7a97\u53e3",
                                "that project's bridge is an older build - /reload there first"),
    "new_session_failed": ("\u65b0\u7a97\u53e3\u6ca1\u51fa\u73b0\uff08\u7b49\u4e86 30 \u79d2\u6ca1\u6709\u65b0\u4f1a\u8bdd\u6ce8\u518c\uff09",
                           "The new session did not appear (no bridge reported it)"),
    "queue": ("\u6392\u961f\u4e2d\uff08%d\uff09", "Queued (%d)"),
    "queue_title": ("\u6392\u961f\u4e2d\uff08%d \u6761\uff09", "Queued (%d)"),
    "queue_empty": ("\u961f\u5217\u7a7a\u7740\u3002\u4f1a\u8bdd\u8fd0\u884c\u4e2d\u65f6\uff0c\u8f93\u5165\u6846\u91cc\u53d1\u7684\u8bdd\u4f1a\u6392\u5728\u8fd9\u91cc\u3002",
                     "Nothing queued. While the agent is busy, what you type waits here."),
    "queue_external": ("\u7535\u8111\u7aef\u8fd8\u6392\u7740\u6d88\u606f\uff0c\u8fd9\u91cc\u770b\u4e0d\u5230\u4e5f\u6539\u4e0d\u4e86",
                       "pi also has queued messages from the terminal - not shown or editable here"),
    "queue_add": ("\u52a0\u5230\u6392\u961f", "Add to queue"),
    "queue_clear": ("\u6e05\u7a7a\uff08%d\uff09", "Clear (%d)"),
    "queue_up": ("\u4e0a\u79fb", "Up"),
    "queue_down": ("\u4e0b\u79fb", "Down"),
    "queue_edit": ("\u6539", "Edit"),
    "queue_del": ("\u5220", "Delete"),
    "queue_save": ("\u4fdd\u5b58", "Save"),
    "queue_cancel": ("\u53d6\u6d88", "Cancel"),
    "queue_edit_title": ("\u6539\u6392\u961f\u7b2c %d \u6761", "Edit queued #%d"),
    "queue_back": ("\u8fd4\u56de\u6392\u961f", "Back to the queue"),
    "queue_refresh": ("\u5237\u65b0", "Refresh"),
    "queue_run": ("\u5f00\u59cb\u6295\u9012", "Deliver now"),
    "queue_paused": ("\u961f\u5217\u4ece\u4e0a\u6b21\u4f1a\u8bdd\u6062\u590d\uff0c\u4e0d\u4f1a\u81ea\u5df1\u8dd1\uff1a\u70b9 \u5f00\u59cb\u6295\u9012 \u624d\u4f1a\u53d1",
                     "This queue was restored with the session and will not run by itself: tap Deliver now"),
    "queue_no_bridge": ("\u8be5\u4f1a\u8bdd\u672a\u5728\u8fd0\u884c\uff0c\u6ca1\u6709\u961f\u5217",
                        "This session is not running, so there is no queue"),
    "queue_stale": ("\u8be5\u4f1a\u8bdd\u7684 bridge \u662f\u65e7\u7248\uff1a\u6392\u961f\u8981\u5728 pi \u91cc /reload \u4e4b\u540e\u624d\u6709",
                    "This session's bridge is an older build - queueing needs a /reload in pi"),
    "bridge_old": ("\u8be5\u4f1a\u8bdd\u7684 bridge \u662f\u65e7\u7248\uff08\u5728 pi \u91cc /reload \u540e\u53ef\u7528\uff09",
                   "This session's bridge is an older build (run /reload in pi)"),
    "truncated": ("\u2026 \u5df2\u622a\u65ad\uff08\u5171 %d \u5b57\u7b26\uff09", "\u2026 clipped (%d chars)"),
    "ua_not_allowed": ("ua not allowed\uff08\u5df2\u8bb0\u5f55\uff0c\u53ef\u52a0\u5165 ~/.pi/eink/uas\uff09",
                       "ua not allowed (logged; add it to ~/.pi/eink/uas)"),
    "too_many": ("\u9519\u8bef\u6b21\u6570\u8fc7\u591a\uff0c%d \u5206\u949f\u540e\u518d\u8bd5", "Too many attempts, retry in %d min"),
    "bad_pin": ("PIN \u4e0d\u5bf9", "Wrong PIN"),
    "unlocked": ("\u5df2\u5728\u8fd9\u4e2a\u7f51\u7edc\u89e3\u9501\uff0c\u53ef\u4ee5\u6253\u5b57\u4e86", "Network unlocked - typing enabled"),
    "now_readonly": ("\u5df2\u5207\u4e3a\u53ea\u8bfb", "Switched to read-only"),
    "readonly_need_pin": ("\u672c\u7f51\u7edc\u53ea\u8bfb\uff08\u672a\u89e3\u9501\uff09\uff1a\u8f93\u5165 PIN \u624d\u80fd\u6253\u5b57\u6216\u6267\u884c",
                          "Read-only network (locked): enter the PIN to type or run"),
    "resume_here": ("\u5728\u65b0\u7a97\u53e3\u7ee7\u7eed", "Continue in a new window"),
    "resume_hint": ("\u7535\u8111\u4e0a\u4f1a\u5f00\u4e00\u4e2a\u7ec8\u7aef\u7a97\u53e3\u63a5\u7740\u8fd9\u4e2a\u4f1a\u8bdd\uff0cKindle \u81ea\u5df1\u8ddf\u8fc7\u53bb",
                    "opens a terminal window on the Mac and picks this session up; the box follows"),
    "resume_no_file": ("\u627e\u4e0d\u5230\u8fd9\u4e2a\u4f1a\u8bdd\u7684\u6587\u4ef6", "no session file for this"),
    "resume_no_bridge": ("\u6ca1\u6709\u6b63\u5728\u8fd0\u884c\u7684\u4f1a\u8bdd\u53ef\u4ee5\u8f6c\u8fbe\uff1a\u5148\u5728\u7535\u8111\u4e0a\u5f00\u4e00\u4e2a pi",
                         "no running session to ask: start pi on the Mac first"),
    "resume_failed": ("\u7a97\u53e3\u5f00\u4e86\u4f46\u4f1a\u8bdd\u6ca1\u63a5\u4e0a", "the window opened but the session did not come up"),
    "session_no_bridge": ("\u8be5\u4f1a\u8bdd\u672a\u5728\u8fd0\u884c\uff08\u6ca1\u6709\u53ef\u7528\u7684 bridge\uff09", "This session has no bridge"),
    "rename_bridge_old": ("该会话扩展版本过旧，请在会话设置里重载扩展后重试", "This session's bridge is too old to rename; reload extensions in session settings and retry"),
    "multi_image_old": ("该会话扩展版本过旧（不支持多图），请在会话设置里重载扩展后重试", "This session's bridge is too old for multiple images; reload extensions in session settings and retry"),
    "multi_image_busy": ("会话正在运行，结束后再发送多张图片", "The session is running; send multiple images after it settles"),
    "multi_image_reload_failed": ("重载会话扩展失败，请重试", "Failed to reload the session extensions; try again"),
    "multi_image_reload_timeout": ("会话扩展重载超时，请稍后重试", "Timed out waiting for the session extensions to reload"),
    "rename_bridge_busy": ("会话正在运行，结束本轮后会自动重载扩展并支持重命名", "Session is running; finish the current reply, then rename again (the old bridge will reload automatically)"),
    "rename_reload_failed": ("重载会话扩展失败，请在会话设置里重载扩展后重试", "Failed to reload the session extensions; reload extensions in session settings and retry"),
    "rename_reload_timeout": ("会话扩展重载超时，请稍后重试或在会话设置里重载扩展", "Timed out waiting for the session extensions to reload; try again or reload extensions in session settings"),
    "unknown_action": ("\u672a\u77e5\u52a8\u4f5c", "Unknown action"),
    "bridge_not_running": ("bridge \u672a\u6fc0\u6d3b\uff1a%s", "bridge not running: %s"),
    "bridge_not_running_short": ("bridge \u672a\u6fc0\u6d3b", "bridge not running"),
    "failed": ("\u5931\u8d25\uff1a", "Failed: "),
    "failed_code": ("\u5931\u8d25\uff08%d\uff09", "Failed (%d)"),
    "sent": ("\u5df2\u53d1\u9001", "Sent"),
    "allowed": ("\u5df2\u5141\u8bb8", "Allowed"),
    "denied": ("\u5df2\u62d2\u7edd", "Denied"),
    "list_locked": ("\u53ea\u8bfb\u7f51\u7edc\uff1a\u4f1a\u8bdd\u5217\u8868\u8981\u5148\u89e3\u9501\uff08\u9875\u9762\u4e0a\u8f93\u5165 PIN\uff09",
                    "Read-only network: unlock first to list sessions"),
    "back_to_session": ("\u8fd4\u56de\u5f53\u524d\u4f1a\u8bdd", "Back to the current session"),
    "glyphs_prompt": ("\u54ea\u4e9b\u884c\u663e\u793a\u6b63\u5e38\uff1a", "Which rows render correctly:"),
    "glyphs_braille": ("\u76f2\u6587 (pi TUI)", "Braille (pi TUI)"),
    "glyphs_quadrant": ("\u56db\u8c61\u9650", "Quadrants"),
    "glyphs_half": ("\u534a\u5706", "Half circles"),
    "glyphs_triangle": ("\u4e09\u89d2\u5f69", "Triangles"),
    "js_timeout": ("\u8d85\u65f6\uff0c\u8bf7\u91cd\u8bd5", "Timed out, try again"),
    "js_net_error": ("\u7f51\u7edc\u9519\u8bef", "network error"),
    "js_no_history": ("\u6ca1\u6709\u5386\u53f2\u6307\u4ee4", "no history yet"),
    # 队列非空时直接发消息：先提示一次，再按一次才真的发出去（见 SHELL 的 SAY_ARMED）
    "js_queue_pending": ("\u961f\u5217\u91cc\u8fd8\u6709 {n} \u6761\uff0c\u4f1a\u4f9d\u6b21\u6295\u9012\uff1b\u518d\u6309\u4e00\u6b21\u300c\u53d1\u9001\u300d\u7acb\u5373\u53d1\u51fa",
                         "{n} still queued - press Send again to send now"),
    "otp_prompt": ("\u8f93\u5165 6 \u4f4d\u52a8\u6001\u7801", "Enter the 6-digit code"),
    "otp_submit": ("\u786e\u8ba4", "Verify"),
    "otp_bad": ("\u52a8\u6001\u7801\u4e0d\u5bf9", "wrong code"),
    "otp_needed": ("\u9700\u8981\u52a8\u6001\u7801", "2FA code required"),
    "readonly_no_pin": ("\u672c\u7f51\u7edc\u53ea\u8bfb\uff0c\u4e14 PIN \u89e3\u9501\u5df2\u5173\u95ed",
                        "read-only, and pin unlock is disabled"),
}
DEFAULT_LANG = "en" if os.environ.get("EINK_LANG", "").lower().startswith("en") else "zh"


def tr(key: str, lang: str = "", *args) -> str:
    zh, en = STRINGS.get(key, (key, key))
    text = en if lang == "en" else zh
    return text % args if args else text


def lang_of(handler=None) -> str:
    """Page language: cookie wins (set by /lang?l=), then EINK_LANG, then Chinese."""
    if handler is not None:
        want = parse_cookies(handler.headers.get("Cookie") or "").get(LANG_COOKIE) or ""
        if want in ("zh", "en"):
            return want
    return DEFAULT_LANG
DEFAULT_ALLOW = "127.0.0.1,::1"
_UA_SEEN = set()
_FAILS = {}    # ip -> (wrong guesses, window start)
_BLOCKED = {}  # ip -> unix time until which auth is refused
_COOKIE_REFRESH = {}  # ip -> unix time the cookie was last re-issued
# A pin login seeds a random secret here, never the token itself: the token
# also authenticates install.sh and the bridge, and it survives a pin change.
_PIN_SESSIONS: dict[str, float] = {}  # random per-session secret -> unix time it was minted
_PIN_LOCK = threading.Lock()
# Devices allowed to use the page: ~/.pi/eink/uas, one substring per line.
# A UA is trivially spoofable: this is a speed bump in front of the token, not a boundary.


def ua_allow_list() -> list:
    try:
        # same rule as the bridge: '#' starts a comment, so a commented-out UA is
        # not silently treated as an allowed substring
        text = "\n".join(ln.split("#", 1)[0] for ln in UA_FILE.read_text().splitlines())
        items = [ln.strip().lower() for ln in text.splitlines() if ln.strip()]
        if items:
            return items
    except Exception:
        pass
    return [u.strip().lower() for u in
            os.environ.get("EINK_ALLOW_UA", "Kindle Build/").split(",") if u.strip()]


def append_bounded(path: Path, line: str, limit: int = 256 * 1024) -> None:
    """Append one line, rotating to .1 past `limit`: some of these paths are
    reachable unauthenticated, and an unbounded log is a disk-fill primitive."""
    try:
        with _WRITE_LOCK:
            if path.exists() and path.stat().st_size > limit:
                os.replace(path, str(path) + ".1")
            with path.open("a") as fh:
                fh.write(line + "\n")
    except Exception:
        pass


def note_unknown_ua(ip: str, ua: str) -> None:
    """Record a rejected UA so it can be added to ~/.pi/eink/uas deliberately."""
    try:
        seen = UA_SEEN.read_text(errors="replace") if UA_SEEN.exists() else ""
        if ua not in seen:
            append_bounded(UA_SEEN, "%s\t%s\t%s" % (time.strftime("%Y-%m-%d %H:%M:%S"),
                                                      ip, _diag_clean(ua, 200)))
    except Exception:
        pass


def token() -> str:
    try:
        return TOKEN_FILE.read_text().strip()
    except Exception:
        return ""


def pin() -> str:
    try:
        return PIN_FILE.read_text().strip()
    except Exception:
        return ""


def mask_text(fragment: str) -> str:
    """Never render a live or retired token verbatim: the page is the leak surface."""
    values = []
    try:
        values.append(TOKEN_FILE.read_text().strip())
    except Exception:
        pass
    try:
        values.extend(x.strip() for x in MASK_FILE.read_text().split())
    except Exception:
        pass
    for v in values:
        if len(v) >= 8 and v in fragment:
            fragment = fragment.replace(v, "%s\u2026%s" % (v[:4], v[-3:]))
    return fragment


_LIVE_CACHE = [0.0, {}]


def live_bridges() -> dict:
    """Every pi session currently serving a bridge, keyed by session id."""
    if time.time() - _LIVE_CACHE[0] < 1.0:
        return _LIVE_CACHE[1]
    try:
        raw = json.loads(BRIDGES_FILE.read_text())
    except Exception:
        return {}
    out = {}
    now = time.time()
    for sid, info in raw.items():
        if not isinstance(info, dict):
            continue
        try:
            pid = int(info.get("pid") or 0)
        except Exception:
            continue
        if pid <= 0:
            continue  # os.kill(0, 0) succeeds: it signals the whole process group
        try:
            os.kill(pid, 0)
        except Exception:
            continue
        try:
            age = now - datetime.datetime.fromisoformat(
                str(info.get("updatedAt", "")).replace("Z", "+00:00")).timestamp()
        except Exception:
            continue  # unparseable timestamp: cannot prove it is alive
        if age > 600:  # heartbeat is every 60s; older than 10min means dead
            continue
        out[sid] = info
    _LIVE_CACHE[0] = time.time()
    _LIVE_CACHE[1] = out
    return out


def bridge_port_for(session_id: str) -> int:
    """Port of that session's bridge, or 0 when it is not running (read-only view)."""
    info = live_bridges().get(session_id)
    try:
        return int(info["port"]) if info else 0
    except Exception:
        return 0


def live_session_in(directory: str) -> str:
    """The session id of a pi running in this directory, or "" - the home screen's
    "enter it" vs "start one" decision."""
    try:
        want = os.path.realpath(directory)
    except Exception:
        return ""
    for sid, info in live_bridges().items():
        if not isinstance(info, dict) or not live_bridge_is_main(info):
            continue
        cwd = str(info.get("cwd") or "")
        try:
            if cwd and os.path.realpath(cwd) == want:
                return sid
        except Exception:
            continue
    return ""


def wait_for_new_session_in(directory: str, known: set, timeout: float = 30.0) -> str:
    """The session that appeared in `directory` after we asked for a new window.

    A new session is now a new pi process (a spawned terminal window), so it is not the
    bridge's reply that names it: the reply is written before the window is even up.
    Wait for an entry in bridges.json whose cwd is that directory and whose id was not
    there before the tap - an already-running pi in the same directory is in `known`,
    so it cannot be mistaken for the one we just opened.
    """
    try:
        want = os.path.realpath(directory)
    except Exception:
        return ""
    end = time.time() + timeout
    while True:
        for sid, info in live_bridges().items():
            if sid in known or not isinstance(info, dict):
                continue
            cwd = str(info.get("cwd") or "")
            try:
                if cwd and os.path.realpath(cwd) == want:
                    return sid
            except Exception:
                continue
        if time.time() >= end:
            print("%s WARN new window in %s did not register within %.0fs"
                  % (time.strftime("%H:%M:%S"), directory, timeout), flush=True)
            return ""
        time.sleep(0.4)


def wait_for_bridge(session_id: str, timeout: float = 30.0) -> bool:
    """True once that session id is serving again.

    A resumed session keeps its id (`pi --session <file>`), so unlike a new window there
    is nothing to discover - only to wait for: the window takes seconds to come up.
    """
    end = time.time() + timeout
    while True:
        if bridge_port_for(session_id):
            return True
        if time.time() >= end:
            print("%s WARN resumed session %s did not register within %.0fs"
                  % (time.strftime("%H:%M:%S"), session_id[:8], timeout), flush=True)
            return False
        time.sleep(0.4)


def newest_bridge_port() -> int:
    """Port of the most recently updated live bridge, 0 when nothing is running.

    Resume has no bridge of its own to ask (the session is dead): any live pi can run the
    osascript that opens the window, so pick the freshest one.
    """
    live = live_bridges()
    if not live:
        return 0
    # Prefer a main session's bridge: workflow/subagent child bridges may live in a
    # different process context with different project roots; fall back to any live
    # bridge when only children are around.
    mains = {sid: info for sid, info in live.items() if live_bridge_is_main(info)}
    pool = mains or live
    try:
        best = max(pool.values(), key=lambda info: str(info.get("updatedAt") or ""))
        return int(best.get("port") or 0)
    except Exception:
        return 0


SESSION_META_CACHE = {}


def session_meta(path: Path) -> dict:
    """cwd + first user line, cached by mtime: the picker lists ~50 files."""
    key = str(path)
    try:
        stamp = path.stat().st_mtime
    except Exception:
        return {}
    cached = SESSION_META_CACHE.get(key)
    if cached and cached[0] == stamp:
        return cached[1]
    meta = {"cwd": "", "first": "", "id": "", "name": "", "parentSession": ""}
    try:
        with path.open("r", encoding="utf-8", errors="replace") as fh:
            for i, line in enumerate(fh):
                if i > 60:
                    break
                line = line.strip()
                if not line:
                    continue
                try:
                    row = json.loads(line)
                except Exception:
                    continue
                if row.get("type") == "session":
                    meta["cwd"] = row.get("cwd") or ""
                    meta["id"] = row.get("id") or ""
                    meta["parentSession"] = row.get("parentSession") or ""
                elif row.get("type") == "session_info":
                    name = row.get("name")
                    if isinstance(name, str) and name.strip():
                        meta["name"] = name.strip()
                elif row.get("type") == "message" and row.get("message", {}).get("role") == "user":
                    content = row["message"].get("content")
                    text = content if isinstance(content, str) else "".join(
                        b.get("text", "") for b in content if isinstance(b, dict))
                    meta["first"] = " ".join(text.split())[:60]
                    break
    except Exception:
        pass
    SESSION_META_CACHE[key] = (stamp, meta)
    return meta


_WORKTREE_NAME = re.compile(r"(?:^|[-_.])(?:worktrees?|wt)(?:$|[-_.])", re.I)


def is_temp_dir(path: str, roots=None) -> bool:
    """True for a temp scratch directory (unless it is explicitly under a project root)."""
    if not path:
        return False
    try:
        real = os.path.realpath(os.path.abspath(os.path.expanduser(str(path))))
    except Exception:
        return False
    for root in roots or []:
        try:
            rr = os.path.realpath(str(root)).rstrip("/")
        except Exception:
            continue
        if rr and (real == rr or real.startswith(rr + "/")):
            return False
    prefixes = {"/tmp", "/private/tmp", "/var/folders", "/private/var/folders"}  # noqa: S108
    try:
        prefixes.add(os.path.realpath(tempfile.gettempdir()))
    except Exception:
        pass
    for prefix in prefixes:
        pp = prefix.rstrip("/")
        if pp and (real == pp or real.startswith(pp + "/")):
            return True
    return False


def is_worktree_dir(path: str) -> bool:
    """True for git worktrees / worktree containers (never project-list entries)."""
    if not path:
        return False
    try:
        real = os.path.realpath(os.path.abspath(os.path.expanduser(str(path))))
    except Exception:
        return False
    # The viewer's own checkout is the project being viewed, not an agent scratch
    # worktree. When the viewer runs from a linked worktree (dev / workflow runs),
    # its own repo root must still resolve as a main workdir.
    if real == os.path.realpath(str(Path(__file__).resolve().parent.parent)):
        return False
    try:
        if (Path(real) / ".git").is_file():
            return True
    except Exception:
        pass
    for part in Path(real).parts:
        low = part.lower()
        if "worktree" in low or _WORKTREE_NAME.search(low):
            return True
    return False


def is_main_workdir(path: str, roots=None) -> bool:
    """Main working directory: not a temp scratch dir, not a git worktree."""
    try:
        if not path or not os.path.isdir(os.path.abspath(os.path.expanduser(str(path)))):
            # A live bridge whose directory vanished cannot be a main workdir.
            return False
    except Exception:
        return False
    return not is_temp_dir(path, roots) and not is_worktree_dir(path)


_CHILD_SESSION_NAME = re.compile(r"(?:^subagent-|:attempt-\d+(?:\.jsonl)?$)")


def session_is_main(path) -> bool:
    """Main conversation session (not a workflow/subagent child transcript).

    Main sessions live directly under a project directory (`--<cwd>--/<file>.jsonl`)
    and may carry a user-chosen `session_info` name (pi `/name` or App rename), including
    when the name is written near the top of a newly created session. Workflow/subagent
    children are excluded by path (flat sessions root / nested run folder), by the
    session header's `parentSession` link, or by workflow attempt labels
    (`<workflow>:...:attempt-N` / `subagent-...`). A plain custom title must never hide
    a main session.
    """
    if path is None:
        return False
    try:
        p = Path(path)
        parent = p.parent
        if parent.parent != SESSIONS:
            return False
        if not (parent.name.startswith("--") and parent.name.endswith("--")):
            return False
    except Exception:
        return False
    meta = session_meta(p)
    if str(meta.get("parentSession") or "").strip():
        return False
    name = str(meta.get("name") or "").strip()
    if name and _CHILD_SESSION_NAME.search(name):
        return False
    return bool(meta.get("id")) and bool(meta.get("cwd"))


def live_bridge_is_main(info: dict) -> bool:
    """Whether a live bridge entry points at a main session (not a child transcript)."""
    if not isinstance(info, dict):
        return False
    raw = str(info.get("sessionFile") or "").strip()
    if not raw:
        return True
    try:
        path = Path(raw)
        if not path.exists():
            # A session created moments ago has a bridge before its jsonl lands; it is
            # not a child transcript until a file proves it.
            return True
        return session_is_main(path)
    except Exception:
        return False


def session_last_user(path: Path, chunk: int = 128 * 1024, budget: int = 1024 * 1024) -> str:
    """The last thing the reader asked in this session, clipped.

    The picker used to show the *first* user line, which for a long session is an
    introduction ("hi", a pasted brief) and says nothing about which conversation this
    is. The last question is what the reader recognises.

    Read backwards in chunks: one busy turn writes megabytes of tool output, and a single
    128 KB tail of an active conversation can contain no user message at all.
    """
    key = "last:" + str(path)
    try:
        st = path.stat()
    except Exception:
        return ""
    cached = SESSION_META_CACHE.get(key)
    if cached and cached[0] == (st.st_mtime, st.st_size):
        return cached[1]
    text = ""
    try:
        with path.open("rb") as fh:
            fh.seek(0, 2)
            size = fh.tell()
            end = size
            seen = 0
            while end > 0 and seen < budget:
                start = max(0, end - chunk)
                fh.seek(start)
                blob = fh.read(end - start)
                lines = blob.splitlines()
                if start > 0 and lines:
                    lines = lines[1:]      # probably cut in half by the chunk boundary
                found = ""
                for raw in reversed(lines):
                    raw = raw.strip()
                    if not raw:
                        continue
                    try:
                        row = json.loads(raw.decode("utf-8", "replace"))
                    except Exception:
                        continue
                    if row.get("type") != "message":
                        continue
                    msg = row.get("message") or {}
                    if msg.get("role") != "user":
                        continue
                    content = msg.get("content")
                    found = content if isinstance(content, str) else "".join(
                        b.get("text", "") for b in (content or []) if isinstance(b, dict))
                    break
                if found:
                    text = " ".join(str(found).split())[:90]
                    break
                seen += len(blob)
                end = start
    except Exception:
        text = ""
    SESSION_META_CACHE[key] = ((st.st_mtime, st.st_size), text)
    return text


def _session_info_names_in(data: bytes) -> list:
    """Names from complete `session_info` JSONL lines in `data`, oldest first."""
    if b"session_info" not in data:
        return []
    out = []
    for raw in data.split(b"\n"):
        if b"session_info" not in raw:
            continue
        try:
            row = json.loads(raw.decode("utf-8", "replace"))
        except Exception:
            continue
        if isinstance(row, dict) and row.get("type") == "session_info":
            out.append(" ".join(str(row.get("name") or "").split()))
    return out


_SESSION_INFO_PATTERNS = (b'"type":"session_info"', b'"type": "session_info"')


def _last_session_info_name_mmap(path: Path, size: int):
    """Last `session_info` name anywhere in a large file, via mmap reverse search."""
    if size <= 0:
        return None
    try:
        with path.open("rb") as fh, mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ) as mm:
            pos = size
            while pos > 0:
                idx = -1
                for pat in _SESSION_INFO_PATTERNS:
                    at = mm.rfind(pat, 0, pos)
                    if at > idx:
                        idx = at
                if idx < 0:
                    return None
                start = mm.rfind(b"\n", 0, idx) + 1
                end = mm.find(b"\n", idx)
                if end < 0:
                    end = size
                raw = mm[start:end]
                pos = start
                try:
                    row = json.loads(raw.decode("utf-8", "replace"))
                except Exception:
                    continue
                if isinstance(row, dict) and row.get("type") == "session_info":
                    return " ".join(str(row.get("name") or "").split())
    except Exception:
        return None
    return None


def session_name(path: Path, chunk: int = 128 * 1024, budget: int = 1024 * 1024) -> str:
    """The custom session title (pi `session_info` name), or "" when unset/cleared.

    pi appends a `session_info` entry every time the name changes (the latest one wins and
    an empty name clears it). Names can sit near the top of a newly created session or
    become more than `budget` bytes away from the tail after a long conversation, so the
    cold path scans the tail first and falls back to an mmap reverse search over the whole
    file; append-only growth is then tracked incrementally from the last scanned offset.
    """
    key = "name:" + str(path)
    try:
        st = path.stat()
        dev, ino, size, mtime_ns = st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns
    except Exception:
        return ""
    cached = SESSION_META_CACHE.get(key)
    if isinstance(cached, tuple) and len(cached) == 5:
        c_dev, c_ino, c_mtime, c_size, c_name = cached
        if c_dev == dev and c_ino == ino and c_size == size and c_mtime == mtime_ns:
            return c_name
        if c_dev == dev and c_ino == ino and size > c_size:
            try:
                with path.open("rb") as fh:
                    fh.seek(c_size)
                    delta = fh.read(size - c_size)
                nl = delta.rfind(b"\n")
                if nl < 0:
                    return c_name
                names = _session_info_names_in(delta[: nl + 1])
                name = names[-1] if names else c_name
                new_size = c_size + nl + 1
                SESSION_META_CACHE[key] = (dev, ino, mtime_ns, new_size, name)
                return name
            except Exception:
                pass
    name = ""
    try:
        with path.open("rb") as fh:
            start = max(0, size - budget)
            fh.seek(start)
            tail = fh.read(size - start)
        if start > 0:
            nl = tail.find(b"\n")
            tail = tail[nl + 1:] if nl >= 0 else b""
        names = _session_info_names_in(tail)
        if names:
            name = names[-1]
        else:
            found = _last_session_info_name_mmap(path, size)
            if found is not None:
                name = found
    except Exception:
        name = ""
    SESSION_META_CACHE[key] = (dev, ino, mtime_ns, size, name)
    return name


def session_title(path: Path, meta: dict = None) -> str:
    """What the pickers show: the custom name when set, else the last question."""
    name = session_name(path)
    if name:
        return name
    if meta is None:
        meta = session_meta(path)
    return session_last_user(path) or str((meta or {}).get("first") or "")


# One request resolves the same id several times (resolve_view -> session_selected ->
# session_path_by_id, then newest_session -> session_path_by_id again). Each walk is a
# directory listing plus a stat per file, so it is memoized for the duration of ONE
# request - and never longer: a stale index reads as "this session is gone", which is
# the failure that swaps the conversation. Direct calls (tests, main()) get no memo.
_INDEX_MEMO = threading.local()


def begin_request() -> None:
    """Start a fresh per-request memo. Called once at the top of both handlers."""
    _INDEX_MEMO.active = True
    _INDEX_MEMO.value = None


def session_index() -> dict:
    """{id -> path} for every real pi session file on disk.

    The id has to come from the file's own header row, not from the file name. pi
    names a file `<timestamp>_<id>.jsonl` when it creates it, but writing into an
    existing file (or `--session <path>`) keeps the old name, so id and file name
    disagree for real sessions - 14 of 60 on this machine. Looking the id up as
    `id[-8:] in name` missed those, and the picker's `?s=` then did not resolve: the
    viewer read it as "that session is gone" and fell back to the newest live one,
    so tapping a session in the list showed the running conversation again and the
    page jumped to whichever agent had started last. Files with no session header
    are not pi sessions at all (subagent `*_transcript.jsonl`) and stay out.

    Cached for exactly one request (see `_INDEX_MEMO`), never longer. One walk is a
    directory listing plus a `stat` per file (the header parse behind it is cached by
    mtime), and a request resolves the same id up to four times; but a session written
    seconds ago is exactly the one a fresh link points at, and a stale index reads as
    "gone" - the failure that swaps the conversation. So the memo dies with the
    request. Duplicate ids (a copied file) resolve to the newest copy.
    """
    memo = getattr(_INDEX_MEMO, "value", None)
    if memo is not None:
        return memo
    index, seen = {}, {}
    # Only main-session directories directly under SESSIONS are candidates:
    # `--<cwd>--/<file>.jsonl` (the same rule as `session_is_main`). Walking the
    # whole tree with rglob() used to stat/parse thousands of flat child/subreel
    # transcripts (4000+ on this machine) on every request.
    try:
        parents = list(SESSIONS.iterdir())
    except OSError:
        parents = []
    for parent in parents:
        try:
            name = parent.name
            if not parent.is_dir():
                continue
            if not (name.startswith("--") and name.endswith("--")):
                continue
            children = list(parent.iterdir())
        except OSError:
            continue
        for path in children:
            try:
                if not path.is_file() or path.suffix != ".jsonl":
                    continue
            except OSError:
                continue
            sid = str(session_meta(path).get("id") or "")
            if not sid:
                continue
            try:
                stamp = path.stat().st_mtime
            except Exception:
                continue
            if sid not in seen or stamp > seen[sid]:
                seen[sid] = stamp
                index[sid] = path
    if getattr(_INDEX_MEMO, "active", False):
        _INDEX_MEMO.value = index
    return index


def session_path_by_id(session_id: str):
    if not session_id:
        return None
    return session_index().get(session_id)


def session_selected(session_id: str) -> bool:
    """True when an explicit ?s= still names a session the viewer can read.

    `newest_session()` falls back to the newest live bridge when an id does not
    resolve, which is how a page showing a deleted or forked session silently
    turned into another conversation. The caller has to tell "the reader picked
    this one" apart from "that one is gone".
    """
    if not session_id:
        return True
    if session_id in live_bridges():
        # running counts even before its file lands: a session created from the
        # picker a second ago has a bridge and no jsonl yet, and answering "gone"
        # would bounce the reader back to the session they just left
        return True
    return session_path_by_id(session_id) is not None


def remembered_sid() -> str:
    """The session the viewer last rendered, as written by the server itself.

    A read-only network may not *choose* a session, but without this the page
    followed "the newest live session" and hopped to another conversation whenever
    a second pi heartbeat landed later. Written only server-side: a client cannot
    use it to reach a session the network was not already shown.
    """
    try:
        return str(json.loads(VIEW_FILE.read_text()).get("sid") or "")
    except Exception:
        return ""


def remember_sid(session_id: str) -> None:
    if not session_id or session_id == remembered_sid():
        return
    try:
        atomic_write(VIEW_FILE, json.dumps({"sid": session_id}))
    except Exception:
        pass  # a lost hint must never break the page


def resolve_view(requested_sid: str, caps: str) -> tuple:
    """(path, sid, gone): what this request renders, and the id it lost.

    One function for GET and for the POST routing, so a button can never target a
    session other than the one on screen.
    """
    sid, gone = requested_sid, ""
    if caps != "full" and sid:
        # read-only: the network may not choose another project's history
        sid = ""
    elif sid and not session_selected(sid):
        gone, sid = sid, ""
    if not sid:
        kept = remembered_sid()
        if kept and session_selected(kept):
            sid = kept
    return newest_session(sid), sid, gone


def sessions_html(lang: str = "", sid: str = "", cwd: str = "") -> str:
    """This project's sessions, newest first - pi's /resume, not a global index.

    It used to list every session on the machine, which made it a second project chooser:
    the home screen already answers "which project", so this answers the narrower question
    the reader has while sitting in one. `cwd` is the directory of the session the picker
    was opened from; with no cwd (a page with no session) it stays a global list.
    """
    live = live_bridges()
    rows = []
    want = ""
    if cwd:
        try:
            want = os.path.realpath(cwd)
        except Exception:
            want = cwd
    roots = project_roots()
    new_suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    if want:
        # The button comes first: "new session" is the one action that is not about
        # picking an existing conversation. No directory to pick either - the directory IS
        # this page's project. It goes to /act/new (a new window), never /act/enter:
        # entering would jump to the session already running here and nothing new happens.
        rows.append('<div class="sess"><form method="POST" action="/act/new%s">'
                    '<input type="hidden" name="dir" value="%s">'
                    '<button class="btn" type="submit">%s</button></form>'
                    '<div class="mono dim">%s</div></div>'
                    % (new_suffix, esc(want), esc(tr("new_session_here", lang)),
                       esc(tr("new_here_hint", lang))))
        rows.append('<div class="sess"><a href="/home"><b>%s</b></a>'
                    '<div class="mono dim">%s</div></div>'
                    % (esc(tr("all_projects", lang)), esc(short_path(cwd) or cwd)))
    elif live:
        rows.append('<div class="sess"><a href="/new%s"><b>%s</b></a>'
                    '<div class="mono dim">%s</div></div>'
                    % (new_suffix, esc(tr("new_session", lang)),
                       esc(tr("new_session_hint", lang))))
    for sid_live, info in sorted(live.items(), key=lambda kv: kv[1].get("updatedAt", ""), reverse=True):
        if not live_bridge_is_main(info):
            continue
        cwd = info.get("cwd") or ""
        if not is_main_workdir(cwd, roots):
            continue
        if want:
            try:
                if os.path.realpath(cwd) != want:
                    continue
            except Exception:
                continue
        live_path = session_index().get(str(sid_live))
        live_last = session_last_user(live_path) if live_path else ""
        if want:
            # scoped: the project is in the header, so the row says what differs - the last
            # question the reader asked in it, not a port number nobody can map to a topic
            rows.append('<div class="sess"><a href="/?s=%s"><b>%s</b></a>'
                        '<div class="dotrow"><span class="dot"></span>%s</div>'
                        '<div class="body">%s</div></div>'
                        % (quote(str(sid_live), safe=""), esc(tr("running_label", lang)),
                           esc(tr("port_label", lang, str(info.get("port", "")))),
                           esc(live_last or tr("empty_value", lang))))
        else:
            rows.append('<div class="sess"><a href="/?s=%s"><b>%s</b></a>'
                        '<div class="mono dim">%s</div></div>'
                        % (quote(str(sid_live), safe=""), esc(short_path(cwd) or sid_live[:8]),
                           esc(tr("running_at", lang, short_path(cwd), str(info.get("port", ""))))))

    files = sorted(session_index().values(), key=lambda f: f.stat().st_mtime, reverse=True)
    shown = 0
    for path in files:
        if not session_is_main(path):
            continue   # workflow/subagent child session, or a non-session transcript
        meta = session_meta(path)
        sid = str(meta.get("id") or "")
        if not sid or sid in live:
            continue
        if not is_main_workdir(str(meta.get("cwd") or ""), roots):
            continue
        if want:
            try:
                if os.path.realpath(str(meta.get("cwd") or "")) != want:
                    continue          # another project's history: not what /resume means
            except Exception:
                continue
        when = time.strftime("%m-%d %H:%M", time.localtime(path.stat().st_mtime))
        last = session_last_user(path)
        if want:
            rows.append('<div class="sess"><a href="/?s=%s"><b>%s</b></a>'
                        '<div class="body">%s</div></div>'
                        % (quote(str(sid), safe=""), esc(when),
                           esc(last or meta.get("first") or tr("empty_value", lang))))
        else:
            rows.append('<div class="sess"><a href="/?s=%s"><b>%s</b></a>'
                        '<div class="mono dim">%s \u00b7 %s</div>'
                        '<div class="body">%s</div></div>'
                        % (quote(str(sid), safe=""), esc(when + "  " + (short_path(str(meta.get("cwd") or "")) or "?")),
                           esc(short_path(str(meta.get("cwd") or ""))), esc(when),
                           esc(last or meta.get("first") or tr("empty_value", lang))))
        shown += 1
        if shown >= 25:
            break
    return "".join(rows) or '<div class="body">%s</div>' % esc(tr("no_sessions", lang))


def project_roots() -> list:
    """Effective project roots: app-saved override else EINK_PROJECT_ROOTS env list."""
    try:
        data = json.loads(PROJECT_ROOTS_FILE.read_text())
    except Exception:
        data = None
    if isinstance(data, dict) and isinstance(data.get("roots"), list):
        out = []
        for item in data["roots"]:
            if not isinstance(item, str):
                continue
            text = item.strip()
            if not text:
                continue
            try:
                path = os.path.abspath(os.path.expanduser(text))
            except Exception:
                continue
            if os.path.isdir(path) and path not in out:
                out.append(path)
        if out:
            return out
    return list(PROJECT_ROOTS)


def set_project_roots(roots):
    """Validate + persist the project root override. Returns (cleaned, error)."""
    if not isinstance(roots, list):
        return None, "roots must be an array"
    cleaned = []
    for item in roots:
        if not isinstance(item, str):
            return None, "roots must be strings"
        text = item.strip()
        if not text or len(text) > 1024:
            return None, "invalid root"
        if not os.path.isabs(os.path.expanduser(text)):
            return None, "roots must be absolute: %s" % text
        path = os.path.abspath(os.path.expanduser(text))
        if not os.path.isdir(path):
            return None, "not a directory: %s" % text
        if path not in cleaned:
            cleaned.append(path)
    if not cleaned:
        return None, "at least one root required"
    if len(cleaned) > 20:
        return None, "too many roots (max 20)"
    try:
        atomic_write(PROJECT_ROOTS_FILE, json.dumps({"roots": cleaned}, ensure_ascii=False, indent=2))
        try:
            os.chmod(PROJECT_ROOTS_FILE, 0o600)
        except OSError:
            pass
    except Exception as err:
        return None, "could not save roots: %s" % type(err).__name__
    return cleaned, None


def project_entries() -> list:
    """All [(dir, has_live_pi)] main working-directory candidates, uncapped, live first.

    Only main working directories: temporary scratch dirs and git worktrees (including
    `*-wt`, `*-worktrees`, and dirs whose `.git` is a pointer file) are filtered out.
    """
    live = live_bridges()
    roots = project_roots()
    live_dirs = {
        str(i.get("cwd") or "")
        for i in live.values()
        if i.get("cwd") and live_bridge_is_main(i) and is_main_workdir(str(i.get("cwd") or ""), roots)
    }
    seen, out = set(), []
    for cwd in sorted(live_dirs):
        seen.add(cwd)
        out.append((cwd, True))
    rest = []
    for root in roots:
        try:
            entries = list(Path(root).expanduser().iterdir())
        except Exception:
            continue
        for entry in entries:
            try:
                if not entry.is_dir() or entry.name.startswith("."):
                    continue
                if is_worktree_dir(str(entry)) or is_temp_dir(str(entry), roots):
                    continue
                stamp = entry.stat().st_mtime
            except Exception:
                continue
            if str(entry) in seen:
                continue
            seen.add(str(entry))
            rest.append((stamp, str(entry)))
    rest.sort(reverse=True)
    for _stamp, path in rest:
        out.append((path, path in live_dirs))
    return out


def project_choices(limit: int = 40) -> tuple:
    """([(dir, has_live_pi)], hidden_count) for the directories a new session may start in.

    Two sources: directories that already run pi (a session there is simply started in
    that project), then the immediate sub-directories of every effective project root.
    Nothing deeper: a Kindle has no path keyboard worth using, and the bridge refuses
    anything outside its roots anyway.

    Recently-touched first, capped: this machine has 90 project directories, and 90 rows
    of scrolling on a 511px screen is not a chooser, it is a wall. The cap is reported,
    never silent.
    """
    entries = project_entries()
    hidden = max(0, len(entries) - limit)
    return entries[:limit], hidden



HOME_CSS = """
#home { padding: 0; }
#home .brand { text-align: center; padding: 22px 0 14px; }
#home .brand img { width: 96px; height: 96px; }
#home .brand .name { font-size: 15px; letter-spacing: 3px; margin-top: 6px; color: #000; }
#home ul { list-style: none; margin: 0; padding: 0; }
#home li { border-bottom: 1px solid #000; }
#home li a, #home li button, #home li form { display: block; margin: 0; }
#home li a, #home li button {
  display: block; width: 100%; text-align: left; background: #fff; color: #000;
  border-radius: 0; -webkit-appearance: none; appearance: none;
  font-family: inherit; font-size: 16px; line-height: 1.2;
  /* 2 CSS px: 这块屏上 1px 会摊成浅灰（DEVELOPMENT 31） */
  border: 0; border-left: 2px solid #fff; padding: 14px 10px; margin: 0;
  -webkit-box-sizing: border-box; box-sizing: border-box;
}
#home li a { text-decoration: none; }
#home li .dir { font-size: 11px; color: #444; margin-top: 3px; }
/* 活着的项目后面一个实心圆点：10px 直径在 511px 宽的屏上刚好，且不靠颜色区分
   （这块屏是灰阶，颜色没有意义）。 */
#home li .row { display: -webkit-box; display: flex; -webkit-box-align: center;
                align-items: center; }
#home li .nm { -webkit-box-flex: 1; flex: 1 1 auto; min-width: 0; }
#home li .state { -webkit-box-flex: 0; flex: 0 0 auto; font-size: 11px; color: #000;
                  margin-left: 10px; white-space: nowrap; }
#home li .dot {
  display: inline-block; width: 10px; height: 10px; border-radius: 5px;
  background: #000; margin-right: 6px; vertical-align: 0;
}
#home { padding-bottom: 56px; }   /* 给固定的「菜单」按钮留位，别压住最后一行 */
#home li .live { font-size: 11px; color: #000; margin-top: 3px; }
#home .foot { padding: 12px 10px 4px; font-size: 11px; color: #444; }
/* 系统导航栏被 kiosk 隐藏了，菜单入口只能放在页面里 */
#menu {
  position: fixed; right: 8px; bottom: 8px;
  min-width: 46px; height: 38px; line-height: 34px; text-align: center;
  padding: 0 6px;
  /* 2 CSS px: 这块屏上 1px 会摊成浅灰（DEVELOPMENT 31） */
  font-size: 14px; background: #fff; color: #000; border: 2px solid #000;
  text-decoration: none; z-index: 9;
}
/* 主页不是会话页：底部的状态行/链接在这里是噪音（而且显示的是上一个会话的数字） */
#bar { display: none; }
#wrap { padding: 0 0 8px 0; }
"""


# The menu is a page, not a JS dialog: the WebView's javascript interface did not reach
# this page (no error, no effect), and a page works in any browser. The one item that is
# not a URL - "desktop" - uses a custom scheme the kiosk app intercepts.
def menu_button(lang: str = "") -> str:
    """The corner link to /menu. It used to carry a literal 菜单 and stayed Chinese
    on an English page (the fixed button is the one label a reader cannot miss)."""
    return '<a id="menu" href="/menu">%s</a>' % esc(tr("menu_title", lang))




def menu_html(lang: str = "", next_url: str = "/home") -> str:
    rows = [
        (tr("menu_home", lang), "/home"),
        (tr("menu_reload", lang), next_url or "/home"),
        # 字号：页脚那两个 9px 的 A-/A+ 在触屏上点不中，菜单里给整行
        (tr("menu_font_up", lang), "/fs?d=2&next=/menu"),
        (tr("menu_font_down", lang), "/fs?d=-2&next=/menu"),
        (tr("menu_desktop", lang), "pi-eink://desktop"),
    ]
    out = ['<div id="home">',
           '<div class="brand"><img src="/logo.png" alt="pi"><div class="name">pi</div></div>',
           "<ul>"]
    for label, href in rows:
        out.append('<li><a href="%s">%s</a></li>' % (esc(href), esc(label)))
    out.append("</ul>")
    out.append('<form method="POST" action="/act/openurl">'
               '<input name="url" type="text" value="" placeholder="http://\u2026" '
               'autocapitalize="off" autocorrect="off" spellcheck="false">'
               '<button type="submit">%s</button></form>' % esc(tr("menu_open", lang)))
    out.append("</div>")
    return "".join(out)


def home_html(lang: str = "", target: str = "") -> str:
    """The device's home screen: the mark, then the projects, nothing else.

    Tapping a project enters it - and "entering" means different things depending on
    whether pi already runs there, which is exactly the choice a reader should not have to
    make on an e-ink screen: a running session is opened (its id is right there in the
    registry), otherwise a new window is started in that directory by the existing
    /act/new path. Both end on the same page.
    """
    choices, hidden = project_choices()
    suffix = ("?s=" + quote(target, safe="")) if target else ""
    rows = []
    for path, live in choices:
        rows.append(("live" if live else "idle", path))
    out = ['<div id="home">',
           '<div class="brand"><img src="/logo.png" alt="pi"><div class="name">pi</div></div>',
           "<ul>"]
    for live, path in rows:
        label = esc(Path(path).name or path)
        # 运行状态在右侧单独一列（原设计的"● 在跑"），不挤在名字后面
        name = ('<span class="row"><span class="nm">%s</span>'
                '<span class="state"><span class="dot"></span>%s</span></span>'
                % (label, esc(tr("run_chip", lang)))
                if live == "live" else '<span class="row"><span class="nm">%s</span></span>' % label)
        note = ('<div class="live">%s</div>' % esc(short_path(path) or path)
                if live == "live" else
                '<div class="dir">%s</div>' % esc(short_path(path) or path))
        if live == "live":
            sid = live_session_in(path)
            if sid:
                out.append('<li><a href="/?s=%s">%s%s</a></li>' % (quote(sid, safe=""), name, note))
                continue
        out.append('<li><form method="POST" action="/act/enter%s">'
                   '<input type="hidden" name="dir" value="%s">'
                   '<button type="submit">%s%s</button></form></li>'
                   % (suffix, esc(path), name, note))
    out.append("</ul>")
    if not rows:
        out.append('<div class="foot">%s</div>' % esc(tr("new_session_none", lang)))
    if hidden:
        out.append('<div class="foot">%s</div>' % esc(tr("new_session_hidden", lang, hidden)))
    out.append("</div>")
    out.append(menu_button(lang))
    return "".join(out)


IDLE_CSS = """
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body { height: 100%; background: #fff; color: #000; }
body { font-family: "Courier New", Courier, monospace; }
#idle { position: fixed; top: 16px; left: 16px; right: 16px; bottom: 16px;
        border: 2px solid #000; padding: 20px 18px;
        display: -webkit-box; display: -webkit-flex; display: flex;
        -webkit-box-orient: vertical; -webkit-flex-direction: column; flex-direction: column; }
.tick { position: absolute; width: 26px; height: 26px; }
.tick i { position: absolute; background: #000; }
.tick .h { width: 26px; height: 2px; } .tick .v { width: 2px; height: 26px; }
.tl { top: -2px; left: -2px; } .tl .h { top: 0; left: 0; } .tl .v { top: 0; left: 0; }
.tr { top: -2px; right: -2px; } .tr .h { top: 0; right: 0; } .tr .v { top: 0; right: 0; }
.bl { bottom: -2px; left: -2px; } .bl .h { bottom: 0; left: 0; } .bl .v { bottom: 0; left: 0; }
.br { bottom: -2px; right: -2px; } .br .h { bottom: 0; right: 0; } .br .v { bottom: 0; right: 0; }
.head { font-size: 14px; letter-spacing: 3px; text-transform: uppercase;
        display: -webkit-box; display: -webkit-flex; display: flex;
        -webkit-box-pack: justify; -webkit-justify-content: space-between; justify-content: space-between; }
.rule { height: 2px; background: #000; margin-top: 10px; }
.rule.thin { height: 1px; background: #888; margin-top: 6px; }
.grow { -webkit-box-flex: 1; -webkit-flex: 1 1 auto; flex: 1 1 auto; }
/* the mark, rebuilt from pi.dev/logo-auto.svg on a 470-unit grid.
   Three parts, three treatments - no colour on this panel: solid, hatch, outline. */
.mark { position: relative; width: 260px; height: 260px; margin: 0 auto; }
.mark div { position: absolute; }
.solid { background: #000; }
.hatch { background-image: repeating-linear-gradient(45deg, #000 0, #000 2px, #fff 2px, #fff 7px); }
.outline { background: #fff; border: 2px solid #000; }
.mark .a { left: 0; top: 0; width: 74.9%; height: 24.9%; }
.mark .b { left: 50%; top: 24.9%; width: 24.9%; height: 25.1%; }
.mark .c { left: 0; top: 24.9%; width: 24.9%; height: 25.1%; }
.mark .d { left: 24.9%; top: 50%; width: 25.1%; height: 24.9%; }
.mark .e { left: 0; top: 74.9%; width: 24.9%; height: 25.1%; }
.mark .f { left: 74.9%; top: 50%; width: 25.1%; height: 50%; }
.word { text-align: center; font-size: 19px; letter-spacing: 0.06em; margin-top: 14px;
        text-indent: 0.06em; color: #222; }
/* measurement ticks either side of the mark: enough machinery to read as a terminal
   without turning the empty half of the screen into decoration */
.marks { position: relative; height: 0; }
.marks i { position: absolute; top: 130px; width: 2px; height: 14px; background: #000; }
.marks .l { left: 0; } .marks .r { right: 0; }
.foot .cols { font-size: 12px; letter-spacing: 1px; margin-top: 8px; color: #333;
        display: -webkit-box; display: -webkit-flex; display: flex;
        -webkit-box-pack: justify; -webkit-justify-content: space-between; justify-content: space-between; }
.dots { position: absolute; right: 20px; top: 58px; width: 58px; height: 58px;
        background-image: radial-gradient(#000 1px, transparent 1px);
        background-size: 11px 11px; }
"""


def idle_page() -> str:
    """What the panel keeps while the device sleeps.

    There is no keyguard on this ROM and no Kindle screensaver service: waking goes straight
    to the kiosk. On e-ink the last frame drawn *is* the lock screen, so the app paints this
    when the screen turns off. Mono by necessity (16 grey levels): the three parts of the
    mark are told apart by fill, hatch and outline rather than by colour.
    """
    parts = [("a", "solid"), ("b", "solid"), ("c", "hatch"), ("d", "hatch"),
             ("e", "hatch"), ("f", "outline")]
    mark = "".join('<div class="%s %s"></div>' % (cls, name) for cls, name in parts)
    return ("<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            "<style>%s</style></head><body>"
            '<div id="idle">'
            '<span class="tick tl"><i class="h"></i><i class="v"></i></span>'
            '<span class="tick tr"><i class="h"></i><i class="v"></i></span>'
            '<span class="tick bl"><i class="h"></i><i class="v"></i></span>'
            '<span class="tick br"><i class="h"></i><i class="v"></i></span>'
            '<div class="head"><span>pi / eink</span><span>terminal</span></div>'
            '<div class="rule"></div><div class="rule thin"></div>'
            '<div class="dots"></div>'
            '<div class="grow"></div>'
            '<div class="marks"><i class="l"></i><i class="r"></i></div>'
            '<div class="mark">%s</div><div class="word">pi</div>'
            '<div class="grow"></div>'
            '<div class="foot"><div class="rule thin"></div><div class="rule"></div>'
            '<div class="cols"><span>511x690</span><span>e-ink</span><span>idle</span></div>'
            "</div></div></body></html>") % (IDLE_CSS, mark)


def home_page(lang: str = "", target: str = "", fs: float = 1.0, dark: bool = False,
              kind: str = "other") -> str:
    """The home screen as a standalone document: no poll, no status bar, no JS.

    Rendering it through the session shell put the page under the shell's polling code,
    whose "stick to the bottom" scroll ran on every paint - the list opened scrolled into
    the middle. A home screen is static; it does not need any of that.
    """
    css = page_css(fs, dark, kind,
                   HOME_CSS + "body { margin: 0; } #home ul { margin: 0; }")
    return ("<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            + viewport_meta(kind)
            + '<meta name="theme-color" content="%s">' % theme_color(dark, kind)
            + '<link rel="icon" type="image/png" href="/favicon.png">'
            "<style>%s</style></head><body>%s</body></html>"
            % (css, home_html(lang, target)))


def new_session_html(sid: str = "", lang: str = "") -> str:
    """Choose the DIRECTORY a new session starts in.

    The session is created by the pi process that is showing this page, and it moves to
    the chosen directory: `ctx.newSession()` has no cwd option, so the bridge writes a
    session file whose header names that cwd and switches to it. That is why the page
    offers directories, not sessions.
    """
    # The session that will move is the one this page was opened from; with no id the
    # one the viewer renders (POST routing falls back to the same place).
    target = sid or rendered_session_id()
    cap = agent_state(bridge_port_for(target)) if target else None
    rows = []
    choices, hidden = project_choices()
    for path, live in choices:
        label = "\uff0b " + (Path(path).name or path)
        note = (" \u00b7 %s" % esc(tr("new_session_live", lang))) if live else ""
        if cap is not None and cap.get("spawn"):
            action = ('<form method="POST" action="/act/new?s=%s">'
                      '<input type="hidden" name="dir" value="%s">'
                      '<button class="btn" type="submit">%s</button></form>'
                      % (quote(target, safe=""), esc(path), esc(label)))
        else:
            action = '<div class="body dim">%s</div>' % esc(label)
        rows.append('<div class="sess">%s<div class="mono dim">%s%s</div></div>'
                    % (action, esc(short_path(path) or path), note))
    if cap is None or not cap.get("spawn"):
        # this bridge cannot spawn a window: say why instead of rendering buttons that
        # would hijack the open session (older builds moved the process)
        head = '<div class="body dim">%s</div>' % esc(
            tr("new_session_old_bridge" if target else "new_session_none", lang))
        return head + "".join(rows)
    if not rows:
        return '<div class="body dim">%s</div>' % esc(tr("new_session_none", lang))
    if hidden:
        rows.append('<div class="body dim">%s</div>' % esc(tr("new_session_hidden", lang, hidden)))
    return "".join(rows)


def bridge_state():
    """Session + port of the pi process that owns the action bridge, if it is alive."""
    try:
        state = json.loads(STATE_FILE.read_text())
        pid = int(state.get("pid") or 0)
        if pid <= 0:
            return None   # os.kill(0, 0) succeeds and would fake a live bridge
        os.kill(pid, 0)
    except Exception:
        return None
    if not state.get("sessionFile"):
        return None
    return state


def rendered_session_id() -> str:
    """Id of the session a page without ?s= is showing.

    Actions used to fall back to `bridge.json` (whichever pi wrote it last), while
    the page renders the newest live bridge - with two sessions running, "stop" on
    one page halted the other. Resolving the id makes both sides agree.

    It goes through `resolve_view()` with the read-only path forced, so the routing
    follows the same remembered session the page displays instead of re-deriving
    "newest" (which was the second half of the hopping bug).
    """
    path, sid, _gone = resolve_view("", "readonly")
    if sid:
        return sid
    return str(session_meta(path or Path("/nonexistent")).get("id") or "")


def bridge_port() -> int:
    state = bridge_state()
    try:
        return int(state["port"]) if state else BRIDGE_PORT
    except Exception:
        return BRIDGE_PORT


def allow_entries() -> list:
    """Allowlist from ~/.pi/eink/allow_ips (one IP or CIDR per line), else the env default.
    A file makes "switch WiFi" a one-line edit instead of a code change."""
    try:
        text = "\n".join(ln.split("#", 1)[0] for ln in ALLOW_FILE.read_text().splitlines())
        items = [x.strip() for x in re.split(r"[\s,]+", text) if x.strip()]
        if items:
            return items
    except Exception:
        pass
    return [x.strip() for x in os.environ.get("EINK_ALLOW_IPS", DEFAULT_ALLOW).split(",") if x.strip()]


def local_ip(handler) -> str:
    try:
        return handler.request.getsockname()[0]
    except Exception:
        return ""


def same_subnet_allowed() -> bool:
    """On by default: peers must live in the host's own /24 unless allow_ips
    lists them. This is connectivity, not security - see caps_for()."""
    return os.environ.get("EINK_ALLOW_SAME_SUBNET", "1") != "0"


def ip_allowed(ip: str, host_ip: str) -> tuple:
    """True when the peer is loopback, matches an allowlist entry, or lives in the
    same /24 as this machine (EINK_ALLOW_SAME_SUBNET=0 disables the last one)."""
    if is_loopback(ip):
        return True, ""
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False, "bad peer address"
    for entry in allow_entries():
        try:
            if "/" in entry:
                if addr in ipaddress.ip_network(entry, strict=False):
                    return True, ""
            elif addr == ipaddress.ip_address(entry):
                return True, ""
        except ValueError:
            continue
    if same_subnet_allowed() and host_ip:
        try:
            if addr in ipaddress.ip_network(host_ip + "/24", strict=False):
                return True, ""
        except ValueError:
            pass
    return False, "ip %s not allowed" % ip


# Actions that stay available on a network nobody has unlocked yet. stop is here
# on purpose: cutting a runaway agent loose from an untrusted LAN is the one
# action that is safe without a secret.
READONLY_ACTIONS = {"stop", "status", "unlock", "readonly"}
# The queue lives in the session's bridge; these actions read and mutate it.
QUEUE_ACTIONS = {"qadd", "qdel", "qedit", "qmove", "qclear", "qrun"}
BRIDGE_ACTIONS = {"say", "continue", "review", "execute", "approve", "deny", "enter",
                  "stop", "status", "new", "resume", "qadd", "qdel", "qedit", "qmove",
                  "qclear", "qrun", "answer", "bgkill"}


def action_allowed(caps: str, action: str) -> bool:
    """The enforcement point for read-only networks, kept pure so the gate itself is
    unit-tested and not only the decision that feeds it."""
    return caps == "full" or action in READONLY_ACTIONS


_TRUST_CACHE = [None, {}]
_WRITE_LOCK = threading.Lock()
# Separate from _WRITE_LOCK: auth accounting must never wait on disk IO.
_AUTH_LOCK = threading.Lock()
_LAST_FAIL_COUNTED = {}   # ip -> unix time of the last counted cookie failure


def atomic_write(path: Path, text: str) -> None:
    """tmp+rename with a unique tmp name: a fixed `.tmp` is shared by every
    handler thread, and two concurrent writers leave a broken file behind."""
    # pid AND thread: two viewer processes on the same host have identical
    # main-thread idents, so a thread-only name made them overwrite each other
    tmp = "%s.%d.%d.tmp" % (path, os.getpid(), threading.get_ident())
    try:
        with open(tmp, "w") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except OSError:
        # a failed write must not leave a half-written .tmp behind for the next
        # writer to trip over; the caller still sees the error (raise below)
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


HISTORY_MAX = 10


def _history_all() -> dict:
    try:
        data = json.loads(HISTORY_FILE.read_text())
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}


def history_list(sid: str) -> list:
    """Commands sent from this session's box, newest first.

    Server side on purpose: `localStorage` is a per-app switch in Android WebView
    (`setDomStorageEnabled`) and this browser is not guaranteed to have it, which
    showed up as a history button that did nothing at all.
    """
    items = _history_all().get(sid or "")
    return [str(x) for x in items] if isinstance(items, list) else []


def history_push(sid: str, text: str) -> None:
    text = (text or "").strip()
    if not text or not sid:
        return
    with _WRITE_LOCK:
        data = _history_all()
        items = [str(x) for x in (data.get(sid) or []) if str(x) != text]
        items.insert(0, text)
        data[sid] = items[:HISTORY_MAX]
        if len(data) > 50:      # bounded: one entry per session ever opened
            data = dict(sorted(data.items(), key=lambda kv: len(kv[1]), reverse=True)[:50])
        try:
            atomic_write(HISTORY_FILE, json.dumps(data, indent=2, ensure_ascii=False))
        except Exception:
            pass


def past_user_messages(path: Path, limit: int = HISTORY_MAX) -> list:
    """What the reader typed in this session, newest first.

    `↑` was fed by history.json alone, which only gets an entry when a command is
    sent *from the page*: on a session driven from the laptop (or one that was just
    opened) the list was empty and the button did nothing at all. The transcript
    already holds what the reader wrote, so recall falls back to it.
    """
    if path is None:
        return []
    rows, _totals = load_rows(path)
    rows, _branch = active_branch_rows(rows)
    out = []
    for row in reversed(rows):
        if not isinstance(row, dict) or row.get("type") != "message":
            continue
        mm = row.get("message")
        if not isinstance(mm, dict) or mm.get("role") != "user":
            continue
        content = mm.get("content")
        blocks = content if isinstance(content, list) else [{"type": "text", "text": content or ""}]
        text = "\n".join(block_text(b)[1] for b in blocks
                         if isinstance(b, dict) and block_text(b)[0] == "text").strip()
        if not text:
            continue
        text = clip(text, 2000)      # the box itself takes at most 2000
        if text not in out:
            out.append(text)
        if len(out) >= limit:
            break
    return out


def trust_hours() -> float:
    """EINK_TRUST_HOURS=8 also expires a confirmation after eight hours. Off (0) by
    default: the network change check below is what actually matters."""
    try:
        return max(0.0, float(os.environ.get("EINK_TRUST_HOURS") or 0))
    except Exception:
        return 0.0


def trust_stamp(state: dict) -> tuple:
    """(subnet, at) of the network that was unlocked last, and when."""
    stamp = state.get("stamp") or {}
    if not isinstance(stamp, dict):
        return "", 0.0
    subnet = str(stamp.get("subnet") or "")
    try:
        at = float(stamp.get("at") or 0)
    except Exception:
        at = 0.0
    return subnet, at


def trust_state() -> dict:
    """Cached by (mtime, size): this is read on every poll, and the page polls at
    1.2s while the agent works."""
    try:
        st = TRUST_FILE.stat()
        key = (st.st_mtime, st.st_size)
    except Exception:
        return {"confirmed": [], "peers": [], "readonly": False}
    if _TRUST_CACHE[0] == key:
        return _TRUST_CACHE[1]
    try:
        data = json.loads(TRUST_FILE.read_text())
    except Exception:
        return {"confirmed": [], "peers": [], "readonly": False}
    state = {
        "confirmed": [str(x) for x in (data.get("confirmed") or [])],
        "peers": [str(x) for x in (data.get("peers") or [])],
        "readonly": bool(data.get("readonly")),
        "stamp": data.get("stamp") if isinstance(data.get("stamp"), dict) else {},
    }
    _TRUST_CACHE[0] = key
    _TRUST_CACHE[1] = state
    return state


def save_trust(state: dict) -> None:
    try:
        with _WRITE_LOCK:
            atomic_write(TRUST_FILE, json.dumps(state, indent=2))
        _TRUST_CACHE[0] = None   # a same-size write within one mtime tick must not stick
    except Exception:
        pass


def confirm_network(handler) -> None:
    """Remember the host's current /24 and the peer's /24 as unlocked.

    Both are needed: office networks often put the wired host and the Wi-Fi Kindle
    in different subnets, and only the peer address is visible per request.
    """
    host = host_subnet(handler)
    peer = peer_subnet(handler)
    state = trust_state()
    state["readonly"] = False
    if host:
        state["stamp"] = {"subnet": host, "at": time.time()}
    if host and host not in state["confirmed"]:
        state["confirmed"].append(host)
    if peer and peer not in state["peers"]:
        state["peers"].append(peer)
    save_trust(state)


def host_subnet(handler) -> str:
    """The /24 this instance is serving on: the only thing that distinguishes
    "home", "office" and "some café" when the peer is just another LAN client."""
    try:
        return str(ipaddress.ip_network(local_ip(handler) + "/24", strict=False))
    except Exception:
        return ""


def peer_subnet(handler) -> str:
    try:
        return str(ipaddress.ip_network(peer_ip(handler) + "/24", strict=False))
    except Exception:
        return ""


def caps_for(handler) -> str:
    """"full" or "readonly" for this peer.

    The peer address cannot separate home from a café - both are simply the LAN
    the laptop is on. So the capability follows the network the host itself is
    attached to, and every network is unlocked once by entering the pin from it.
    A network the viewer has never served on therefore opens read-only, and a peer
    that is routed in from another subnet does not inherit the host's trust.
    """
    if is_loopback(peer_ip(handler)):
        return "full"
    state = trust_state()
    if state["readonly"]:
        return "readonly"
    host = host_subnet(handler)
    if not host or host not in state["confirmed"]:
        return "readonly"
    if peer_subnet(handler) not in state["peers"]:
        return "readonly"
    # Confirmed-once used to mean confirmed forever: a café that happens to use the
    # same /24 as home inherited `full` months later. A confirmation now belongs to
    # the network it was given on, and optionally expires.
    stamped, at = trust_stamp(state)
    if not stamped:
        # trust.json from before stamps existed: the network serving this request is
        # the one that was unlocked, so record it (once) instead of dropping to
        # read-only - or, worse, re-deriving a fresh confirmation on every network.
        try:
            at = TRUST_FILE.stat().st_mtime
        except Exception:
            at = time.time()
        stamped = host
        state["stamp"] = {"subnet": host, "at": at}
        save_trust(state)
    if stamped != host:
        return "readonly"
    hours = trust_hours()
    if hours and time.time() - at > hours * 3600:
        return "readonly"
    return "full"


# A small burst, because one tap sends two beacons within a second (submit, then
# done) and dropping the second would hide exactly the signal this is here for.
_DIAG_HITS = {}   # ip -> [hits, window start]
_DIAG_BURST, _DIAG_WINDOW = 8, 10.0
_DIAG_SEEN = None


def _diag_allow(ip: str) -> bool:
    now = time.time()
    hits, start = _DIAG_HITS.get(ip, [0, now])
    if now - start > _DIAG_WINDOW:
        hits, start = 0, now
    hits += 1
    _DIAG_HITS[ip] = [hits, start]
    return hits <= _DIAG_BURST


def _diag_clean(value: str, limit: int) -> str:
    """One log field: no tabs/newlines (they would forge a record) and bounded."""
    return re.sub(r"[\x00-\x1f\x7f\t]", " ", str(value))[:limit]


def _diag_seen() -> set:
    """Read the log once, not once per beacon: a beacon costs a request."""
    global _DIAG_SEEN
    if _DIAG_SEEN is None:
        _DIAG_SEEN = set()
        try:
            for line in DIAG_LOG.read_text(errors="replace").splitlines():
                if "\t" in line:
                    _DIAG_SEEN.add(line.split("\t", 1)[1])
        except Exception:
            pass
    return _DIAG_SEEN


def _token_ok_for(url: str, request_host: str) -> bool:
    """May the token be appended to this hand-typed address?

    Two cases only: the host this very page was served from (the reader re-typing the
    entry they are already on), and a private/loopback address (the LAN entry, which the
    reader types while reading the public page). Everything else - a portal login page, a
    typo, a host someone talked them into - gets no token: it is the master credential,
    and appending it to a stranger's URL hands it to them.
    """
    try:
        target = (urlsplit(url).hostname or "").lower()
    except Exception:
        return False
    if not target:
        return False
    if target == (request_host or "").split(":")[0].lower():
        return True
    if target in ("localhost", "127.0.0.1", "::1"):
        return True
    if re.match(r"^10\.", target) or re.match(r"^192\.168\.", target):
        return True
    return bool(re.match(r"^172\.(1[6-9]|2\d|3[01])\.", target))


def device_kind(ua: str = "") -> str:
    """Which screen is reading the page: "phone" gets its own sheet, the Kindle keeps
    the e-ink one. Same rule the access log uses, so the two never disagree.

    Only a UA that is certainly a phone gets the phone sheet - the e-ink sheet is the
    safe default, since it works everywhere and only looks plainer. Android alone is
    not enough: the kiosk WebView sets no User-Agent of its own, so it reports the
    default `Mozilla/5.0 (Linux; Android 4.4.3; KFTHWI Build/...) ...` - a Kindle
    that carries the word Android and not one word of Kindle. A phone browser always
    says "Mobile" (iPhone has it in `Mobile/15E148`; Android Chrome in
    `... Mobile Safari`), a tablet/WebView does not.
    """
    ua = ua or ""
    if "kindle" in ua.lower():
        return "kindle"
    if "iPhone" in ua or ("Android" in ua and "Mobile" in ua):
        return "phone"
    if ua.startswith("curl"):
        return "curl"
    return "other"


def log_visit(ip: str, caps: str, path: str, status: int, ua: str = "") -> None:
    """One line per page view: who (UA - the tunnel hides the IP), what, and the verdict.

    `/data` is a poll (1.2-3 s) and `/static`/`/logo.png` are furniture: logging those
    would bury the answer to "did the phone open it, and when".
    """
    if path.startswith(("/data", "/static", "/logo", "/favicon", "/img")):
        return
    # strip the token from what we write: the log outlives the URL
    shown = re.sub(r"([?&])k=[^&]*", r"\1k=***", path)[:80]
    kind = device_kind(ua)
    append_bounded(ACCESS_LOG, "%s\t%-6s %-7s %s\t%s\t%s" % (
        time.strftime("%Y-%m-%d %H:%M:%S"), kind, caps, shown, status, ua[:60]))


def log_action(ip: str, caps: str, action: str, status: int, sid: str = "") -> None:
    """One line per action: who drove the agent, from which kind of network, on
    which session, and whether it worked. The only record after a stolen cookie."""
    try:
        if ACTION_LOG.exists() and ACTION_LOG.stat().st_size > 1_000_000:
            os.replace(ACTION_LOG, str(ACTION_LOG) + ".1")
        # sid/action come from the request line: control characters would forge
        # records (a %0D%0A in ?s= used to split one action into two lines)
        clean_sid = _diag_clean(sid, 8)
        clean_action = _diag_clean(action, 64)
        with ACTION_LOG.open("a") as fh:
            fh.write("%s\tip=%s\tcaps=%s\tsid=%s\taction=%s\tstatus=%d\n" % (
                time.strftime("%Y-%m-%d %H:%M:%S"), ip, caps, clean_sid, clean_action,
                status))
    except Exception:
        pass


def load_fails() -> None:
    """Restart must not clear the lockout: 5 guesses per 10 minutes only means
    something if a crash or a `kickstart -k` does not reset the counter."""
    try:
        data = json.loads(FAILS_FILE.read_text())
    except Exception:
        return
    now = time.time()
    for ip, row in (data.get("fails") or {}).items():
        try:
            fails, since = int(row[0]), float(row[1])
        except Exception:
            continue
        if now - since <= 600:
            _FAILS[ip] = (fails, since)
    for ip, until in (data.get("blocked") or {}).items():
        try:
            until = float(until)
        except Exception:
            continue
        if until > now:
            _BLOCKED[ip] = until


def save_fails() -> None:
    now = time.time()
    with _WRITE_LOCK:
        payload = {
            "fails": {ip: [f, s] for ip, (f, s) in _FAILS.items() if now - s <= 600},
            "blocked": {ip: until for ip, until in _BLOCKED.items() if until > now},
        }
        try:
            atomic_write(FAILS_FILE, json.dumps(payload))
        except Exception:
            pass


BRANCH_CACHE = {}


def human(n) -> str:
    n = float(n or 0)
    if n >= 1_000_000:
        return "%.1fM" % (n / 1_000_000)
    if n >= 1_000:
        return "%.0fk" % (n / 1_000)
    return "%d" % n


def short_path(path: str) -> str:
    """Last two path segments: the full cwd pushes the status line past 511px."""
    parts = [p for p in path.split("/") if p]
    if not parts:
        return path
    tail = "/".join(parts[-2:])
    home = str(Path.home())
    if path.startswith(home):
        rel = path[len(home):].strip("/")
        return "~/" + rel if "/" not in rel else "…/" + tail
    return tail if len(parts) > 2 else path


def git_branch(cwd: str) -> str:
    """Read .git/HEAD directly: under launchd the service has a minimal PATH and
    spawning `git` is unreliable, while plain file reads always work."""
    cached = BRANCH_CACHE.get(cwd)
    if cached and time.time() - cached[1] < 15:
        return cached[0]

    branch = ""
    try:
        dot = Path(cwd) / ".git"
        head = dot / "HEAD"
        if dot.is_file():  # worktree: .git is a pointer file
            for line in dot.read_text().splitlines():
                if line.startswith("gitdir:"):
                    head = Path(line.split(":", 1)[1].strip()) / "HEAD"
                    break
        ref = head.read_text().strip()
        if ref.startswith("ref:"):
            branch = ref.rsplit("/", 1)[-1]
        elif ref:
            branch = ref[:7]
    except Exception:
        branch = ""

    BRANCH_CACHE[cwd] = (branch, time.time())
    return branch


def as_int(value) -> int:
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        return 0


def as_float(value) -> float:
    try:
        return float(value or 0)
    except (TypeError, ValueError):
        return 0.0


def usage_totals(rows: list) -> dict:
    total = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "cost": 0.0}
    for row in rows:
        if row.get("type") != "message":
            continue
        msg = row.get("message")
        if not isinstance(msg, dict) or msg.get("role") != "assistant":
            continue
        u = msg.get("usage") or {}
        if not isinstance(u, dict):
            continue
        for key in ("input", "output", "cacheRead", "cacheWrite"):
            total[key] += as_int(u.get(key))
        cost = u.get("cost")
        if isinstance(cost, dict):
            total["cost"] += as_float(cost.get("total"))
        else:
            total["cost"] += as_float(cost)
    return total


# ASCII box, kept as the default: it is the only set that is certainly present on any
# client. Measured on the device (Voyage / ED060TC1) by rendering each candidate and
# screenshotting it: braille U+2800 comes out as *tofu boxes*, and quarter blocks, half
# circles, quadrant circles and corner arcs (the U+2596, U+25D0, U+25F4, U+259C families)
# render as nothing at all - not even a placeholder, which looks like a broken page.
# What does render: the eight-way arrows, block fills (U+2581-U+2588, U+258F-U+2588),
# up/down triangles but not left/right, circles, dots, and box drawing U+2500-U+2524.
SPIN = ("[-]", "[\\]", "[|]", "[/]")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None  # never follow a bridge redirect: it would carry the token


_BRIDGE_OPENER = None
_BRIDGE_OPENER_LOCK = threading.Lock()


def _bridge_opener():
    """Shared loopback opener: bypass env proxies (127.0.0.1 must never go through
    HTTP_PROXY), never follow redirects, and avoid rebuilding SSL contexts per call."""
    global _BRIDGE_OPENER
    if _BRIDGE_OPENER is None:
        with _BRIDGE_OPENER_LOCK:
            if _BRIDGE_OPENER is None:
                _BRIDGE_OPENER = urllib.request.build_opener(
                    urllib.request.ProxyHandler({}), _NoRedirect)
    return _BRIDGE_OPENER


def bridge_queue(port: int = 0):
    """(items, pi_has_its_own, armed) for this session's bridge queue, or None.

    The bridge owns the queue: pi's own pending messages are a boolean behind
    ctx.hasPendingMessages() and cannot be listed, edited or reordered from an
    extension, so what the page below lists is what the box queued itself.
    """
    if port <= 0:
        return None
    try:
        req = urllib.request.Request("http://127.0.0.1:%d/queue" % port,  # noqa: S310 - loopback bridge url, built here
                                     headers={"Cookie": "%s=%s" % (COOKIE, token()),
                                              "User-Agent": "viewer"})
        with _bridge_opener().open(req, timeout=2.0) as resp:
            data = json.loads(resp.read())
    except Exception:
        return None
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        return None
    return data["items"], bool(data.get("pending")), bool(data.get("armed", True))


def agent_state(port: int = 0, timeout: float = 1.0):
    """Ask the bridge whether the agent is running. None when unavailable."""
    if port <= 0:
        return None  # reading a session that has no bridge: never claim it is busy
    try:
        req = urllib.request.Request("http://127.0.0.1:%d/state" % (port or bridge_port()),  # noqa: S310 - loopback bridge url, built here
                                     headers={"Cookie": "%s=%s" % (COOKIE, token()),
                                              "User-Agent": "viewer"})
        with _bridge_opener().open(req, timeout=timeout) as resp:
            return json.loads(resp.read())
    except Exception:
        return None


def bridge_suggest_page(port: int = 0, text: str = "", offset=None, limit=None):
    """Raw `/suggest` payload from that session's bridge (with paging metadata).

    Returns None when the bridge does not answer or the payload is malformed. The
    older bridge only returns `{items}`; extra fields are optional and passed
    through only when the bridge provides them.
    """
    if port <= 0:
        return None
    params = {"q": text}
    if offset is not None:
        params["offset"] = str(max(0, int(offset)))
    if limit is not None:
        params["limit"] = str(max(1, min(50, int(limit))))
    try:
        url = "http://127.0.0.1:%d/suggest?%s" % (port, urlencode(params))
        req = urllib.request.Request(url, headers={"Cookie": "%s=%s" % (COOKIE, token()),  # noqa: S310 - loopback bridge url, built here
                                                    "User-Agent": "viewer"})
        with _bridge_opener().open(req, timeout=1.5) as resp:
            data = json.loads(resp.read())
    except Exception:
        return None
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        return None
    return data


def bridge_suggest(port: int = 0, text: str = ""):
    """What the input box can be completed to, asked from that session's bridge.

    The command list and the model pool only exist inside the pi process (a model
    registry and the registered extension/prompt/skill commands), so the viewer
    cannot derive either of them. None = that bridge does not answer /suggest (an
    older build), which the page treats as "no candidates", not as an error.
    """
    data = bridge_suggest_page(port, text)
    if data is None:
        return None
    return [it for it in data["items"] if isinstance(it, dict)]


def pid_alive(pid) -> bool:
    try:
        pid = int(pid)
    except Exception:
        return False
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True  # exists, owned by someone else
    except Exception:
        return False


def pending_approval():
    """A risky command parked by safety-gate, waiting for yes/no on the e-ink page."""
    try:
        data = json.loads(PENDING_FILE.read_text())
        timeout = int(data.get("timeoutMs") or 120000)
        stale = time.time() * 1000 - int(data.get("at") or 0) > timeout + 5000
        # a pi killed mid-approval leaves the file behind; never show a confirmation
        # that no process is waiting for
        if stale or not pid_alive(data.get("pid")):
            try:
                PENDING_FILE.unlink()
            except Exception:
                pass
            return None
        return data
    except Exception:
        return None


def pending_owned_by(port: int, data: dict) -> bool:
    """True when the parked command belongs to the session this page renders.

    pending.json is shared by every pi process; without this check the command
    text of another session's risky tool call shows up on this page, where the
    buttons cannot answer it.
    """
    if not port:
        return False
    parked = data.get("pid")
    for info in live_bridges().values():
        if info.get("pid") == parked:
            try:
                return int(info.get("port") or 0) == port
            except Exception:
                return False
    return False


def ask_boxes(state, sid: str = "", caps: str = "full", lang: str = ""):
    """One (item_key, html) per open ask_user_question questionnaire.

    A separate item per toolCallId (not one combined "ask" block): the client replaces
    an item node whenever its html changes, so combining parallel questionnaires would
    wipe whatever the reader is typing in another one when one of them updates.
    Read-only networks get nothing: answering is a mutation and would 403.
    """
    if caps != "full" or not isinstance(state, dict):
        return []
    items = state.get("ask")
    if not isinstance(items, list) or not items:
        return []
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    boxes = []
    for item in items:
        if not isinstance(item, dict):
            continue
        ident = str(item.get("toolCallId") or "")
        questions = item.get("questions")
        if not ident or not isinstance(questions, list) or not questions:
            continue
        qhtml = []
        for qi, q in enumerate(questions):
            if not isinstance(q, dict):
                continue
            opts = q.get("options") if isinstance(q.get("options"), list) else []
            rows = []
            for oi, o in enumerate(opts):
                if not isinstance(o, dict):
                    continue
                lab = str(o.get("label") or "")
                desc = str(o.get("description") or "")
                rows.append(
                    '<label class="askopt"><input type="%s" name="o_%d" value="%d">'
                    '<span><b>%s</b>%s</span></label>'
                    % ("checkbox" if q.get("multiSelect") else "radio", qi, oi, esc(lab),
                       (' <span class="dim">%s</span>' % esc(desc)) if desc else ""))
            qhtml.append(
                '<div class="askq" data-i="%d" data-multi="%d">%s'
                '<div class="asktext">%s</div>%s'
                '<input class="askcustom" type="text" name="t_%d" maxlength="2000" '
                'autocapitalize="off" autocomplete="off" placeholder="%s"></div>'
                % (qi, 1 if q.get("multiSelect") else 0,
                   ('<div class="askhdr">%s</div>' % esc(str(q.get("header") or "")))
                   if q.get("header") else "",
                   esc(str(q.get("question") or "")).replace("\n", "<br>"),
                   "".join(rows), qi, esc(tr("ask_custom", lang))))
        if not qhtml:
            continue
        boxes.append(("ask:" + ident,
            '<div class="ask" data-id="%s"><div class="asktitle">%s</div>'
            '<form method="POST" action="/act/answer%s" class="askform">'
            '<input type="hidden" name="id" value="%s">'
            '<input type="hidden" name="cancel" value="0">%s'
            '<div class="askrow"><button class="btn" type="submit">%s</button>'
            '<button class="btn askcancel" type="button">%s</button></div></form></div>'
            % (esc(ident), esc(tr("ask_title", lang)), suffix, esc(ident), "".join(qhtml),
               esc(tr("ask_submit", lang)), esc(tr("ask_cancel", lang)))))
    return boxes


def ask_html(state, sid: str = "", caps: str = "full", lang: str = "") -> str:
    return "".join(html for _k, html in ask_boxes(state, sid, caps, lang))


def pending_html(sid: str = "", port: int = 0, caps: str = "full", lang: str = "") -> str:
    data = pending_approval()
    if not data or not pending_owned_by(port, data):
        return ""
    if caps != "full":
        # the buttons could only 403, and the block quotes the parked command:
        # an unlocked network must not be shown another session's command text
        return ""
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    reason = esc(str(data.get("reason") or ""))
    raw_cmd = str(data.get("command") or "")
    if len(raw_cmd) > 600:
        raw_cmd = raw_cmd[:600] + tr("truncated", lang, len(raw_cmd))
    command = esc(raw_cmd)
    return (
        '<div id="pending"><div class="body"><b>%s</b>\uff1a%s</div>'
        "<pre>%s</pre>"
        '<form method="POST" action="/act/approve%s"><button type="submit">%s</button></form>'
        '<form method="POST" action="/act/deny%s"><button type="submit">%s</button></form>'
        "</div>"
    ) % (esc(tr("awaiting", lang)), reason, command, suffix, esc(tr("allow", lang)),
         suffix, esc(tr("deny", lang)))


def queue_html(items: list, external: bool = False, sid: str = "", caps: str = "full",
               lang: str = "", armed: bool = True) -> str:
    """The queue page: what the box typed while the agent was busy.

    One row per message, with only the controls that can act on that row (no 上移 on
    the first, no 下移 on the last), because a button that does nothing is a fake
    control and this device has room for about four of them.

    `armed` is the bridge saying "this process may deliver by itself". A queue restored
    with a resumed session is not armed: it is listed, and 开始投递 is the only way to
    start it, so a week-old plan cannot execute behind the reader's back.
    """
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    can_edit = caps == "full"
    rows = []
    for n, item in enumerate(items):
        try:
            ident = int(item.get("i"))
        except Exception:
            continue
        text = str(item.get("text") or "")
        when = ""
        try:
            at = float(item.get("at") or 0)
            if at > 0:
                when = time.strftime("%H:%M", time.localtime(at / 1000.0))
        except Exception:
            when = ""
        buttons = ""
        if can_edit:
            if n > 0:
                buttons += ('<form method="POST" action="/act/qmove%s">'
                            '<input type="hidden" name="i" value="%d">'
                            '<input type="hidden" name="d" value="-1">'
                            '<button class="btn" type="submit">%s</button></form>'
                            % (suffix, ident, esc(tr("queue_up", lang))))
            if n < len(items) - 1:
                buttons += ('<form method="POST" action="/act/qmove%s">'
                            '<input type="hidden" name="i" value="%d">'
                            '<input type="hidden" name="d" value="1">'
                            '<button class="btn" type="submit">%s</button></form>'
                            % (suffix, ident, esc(tr("queue_down", lang))))
            buttons += ('<a class="btn" href="/queue/edit%s&amp;i=%d">%s</a>'
                        % (suffix, ident, esc(tr("queue_edit", lang))))
            buttons += ('<form method="POST" action="/act/qdel%s">'
                        '<input type="hidden" name="i" value="%d">'
                        '<button class="btn" type="submit">%s</button></form>'
                        % (suffix, ident, esc(tr("queue_del", lang))))
        shown = text[:400]
        if item.get("image"):
            tag = tr("photo_tag", lang)
            shown = (shown + " " + tag) if shown else tag
        rows.append('<div class="sess"><div class="mono dim">%s</div>'
                    '<div class="body">%s</div><div class="qacts">%s</div></div>'
                    % (esc(("%d \u00b7 " % (n + 1)) + when if when else str(n + 1)),
                       esc(shown), buttons))
    head = '<div class="body"><b>%s</b></div>' % esc(tr("queue_title", lang, len(items)))
    if external:
        head += '<div class="body dim">%s</div>' % esc(tr("queue_external", lang))
    if items and not armed:
        head += '<div class="body dim">%s</div>' % esc(tr("queue_paused", lang))
    if not items:
        head += '<div class="body dim">%s</div>' % esc(tr("queue_empty", lang))
    if not can_edit:
        return head + "".join(rows) + '<div class="body dim">%s</div>' % esc(tr("readonly_hint", lang))
    run = ""
    if items and not armed:
        run = ('<form method="POST" action="/act/qrun%s">'
               '<button class="btn" type="submit">%s</button></form>'
               % (suffix, esc(tr("queue_run", lang))))
    add = ('<form method="POST" action="/act/qadd%s" id="qadd">'
           '<textarea name="text" rows="2" maxlength="2000" placeholder="%s"></textarea>'
           '<button class="btn" type="submit">%s</button></form>'
           % (suffix, esc(tr("queue_add", lang)), esc(tr("queue_add", lang))))
    clear = ""
    if items:
        clear = ('<form method="POST" action="/act/qclear%s">'
                 '<button class="btn" type="submit">%s</button></form>'
                 % (suffix, esc(tr("queue_clear", lang, len(items)))))
    return head + "".join(rows) + run + add + clear


def queue_edit_html(ident: int, text: str, sid: str = "", lang: str = "", pos: int = 0) -> str:
    """Edit one queued message. Its own page: a textarea per row would not fit.

    `ident` is the item's stable id (what the form posts); `pos` is where it sits now,
    which is what the reader sees - an id that jumps around after a reorder would be
    the only number on the page they cannot match to a row.
    """
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    title = tr("queue_edit_title", lang, pos or ident)
    return ('<div class="body"><b>%s</b></div>'
            '<form method="POST" action="/act/qedit%s" id="qadd">'
            '<input type="hidden" name="i" value="%d">'
            '<textarea name="text" rows="6" maxlength="2000">%s</textarea>'
            '<button class="btn" type="submit">%s</button></form>'
            '<div class="body"><a href="/queue%s">%s</a></div>'
            % (esc(title), suffix, ident, esc(text),
               esc(tr("queue_save", lang)), suffix, esc(tr("queue_cancel", lang))))


def bridge_alive() -> bool:
    """The action buttons live on a port owned by the pi extension. When that
    extension is not bound, buttons silently fail; surface it instead."""
    try:
        with socket.create_connection(("127.0.0.1", bridge_port()), timeout=0.4):
            return True
    except OSError:
        return False


def is_loopback(ip: str) -> bool:
    return ip.startswith("127.") or ip in ("::1", "localhost")


def peer_ip(handler) -> str:
    """The socket peer. This is what the trust decisions use: behind the public entry
    the only way in is the local proxy, so loopback means "came through nginx"."""
    ip = handler.client_address[0] if handler.client_address else ""
    return ip[7:] if ip.startswith("::ffff:") else ip


def client_ip(handler) -> str:
    """Who to *name* in logs: the peer, or the address the local TLS proxy saw.

    Behind the public entry every request arrives on loopback, so the socket address
    says 127.0.0.1 for a Kindle in a café - useless in logs, and it made caps_for()
    treat the whole internet as "the machine itself". The proxy passes X-Real-IP and
    only this process can reach 127.0.0.1:8000, so the header is trusted from loopback
    and from nowhere else.
    """
    ip = peer_ip(handler)
    if is_loopback(ip):
        headers = getattr(handler, "headers", None) or {}
        seen = (headers.get("X-Real-IP") or "").strip()
        if seen and _is_ip(seen):
            return seen
    return ip


def _is_ip(text: str) -> bool:
    try:
        ipaddress.ip_address(text)
        return True
    except ValueError:
        return False


def parse_cookies(header: str) -> dict:
    out = {}
    for part in (header or "").split(";"):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def qint(q, name: str, default: int, lo: int, hi: int) -> int:
    """Query int that cannot 500 the handler: ?n=abc used to raise ValueError."""
    try:
        value = int((q.get(name) or [""])[0] or default)
    except Exception:
        return default
    return max(lo, min(hi, value))
ANSI = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")

CSS = """
* { box-sizing: border-box; }
body {
  margin: 0; padding: 0;
  background: #fff; color: #000;
  font-family: -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif;
  font-size: __FS__px; line-height: 1.45;
  /* Android Chromium (the Kindle's WebView) inflates body text for narrow
     viewports and ignores author font sizes unless this is disabled. */
  -webkit-text-size-adjust: none;
  text-size-adjust: none;
}
/* The status line sits at the BOTTOM, above the footer, not pinned to the top.
   Pinned to the top it was unusable: with the browser's quick-controls mode (the
   only way to hide the URL bar on the Kindle) the WebView is offset vertically by
   an amount that changes with the toolbar state, so a fixed top:0 element either
   lost its first half or vanished entirely - and no padding value worked for both.
   In flow at the end of the document it is drawn where the geometry is known. */
#bar {
  background: #fff; border-top: 1px solid #000;
  padding: 1px 8px 2px; font-size: 9px; line-height: 13px;
  white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  color: #777;
}
#bar #status { color: #000; }
/* separated by space, not a character: links must not run into the numbers */
#bar #foottxt { margin-left: 10px; }
#wrap { padding: 16px 12px 6px 12px; }   /* clears #top: 18px line + 10px offset + 6px */
/* #bar is in flow (see above), so a short transcript left it floating mid-screen with a
   blank half below. fitToScreen() below tops the log up to a full viewport - a CSS
   min-height would need 100vh, and this WebView reports it smaller than the screen. */
.msg { margin: 0 0 26px 0; }
.role {
  font-size: 11px; letter-spacing: 1px; text-transform: uppercase;
  border: 2px solid #000; padding: 0 8px; display: inline-block;
  margin-bottom: 6px;
}
.role.user { background: #000; color: #fff; }
.role.assistant { background: #fff; color: #000; }
.role.tool { background: #fff; color: #000; border-style: dashed; }
.role.sys { border: none; color: #555; padding: 0; }
.body { white-space: pre-wrap; word-wrap: break-word; }
.body + .body, .body + table, .body + pre, .body + ul, .body + ol,
table + .body, pre + .body, ul + .body, ol + .body, .body + blockquote { margin-top: 0.55em; }
.mono {
  font-family: "Courier New", Courier, monospace;
  font-size: 0.78em; line-height: 1.35;
  border-left: 5px solid #000; padding-left: 10px;
}
.dim { color: #444; }
code { font-family: "Courier New", Courier, monospace; font-size: 0.9em; background: #eee; padding: 0 3px; }
pre {
  font-family: "Courier New", Courier, monospace;
  font-size: 0.78em; line-height: 1.35;
  background: #f2f2f2; border-left: 5px solid #000;
  padding: 6px 10px; margin: 8px 0; white-space: pre-wrap; word-wrap: break-word;
}
h1, h2, h3, h4 { font-size: 1.05em; margin: 14px 0 6px; }
ul, ol { margin: 6px 0; padding-left: 26px; }
/* A list item is rendered OUTSIDE .body (which carries word-wrap), so a long token -
   a path, a key=value, a URL - pushed the li wider than the page: 21 CSS px of overflow
   and a horizontal scrollbar on every page that had such a bullet. Measured on the
   Kindle with the /diag beacon (dw 520 vs iw 511), see DEVELOPMENT.md 19. */
li { margin: 2px 0; word-wrap: break-word; overflow-wrap: break-word; }
table { border-collapse: collapse; margin: 10px 0; font-size: 0.82em; width: 100%; table-layout: fixed; }
th, td { border: 1px solid #000; padding: 3px 6px; text-align: left; vertical-align: top; word-wrap: break-word; overflow-wrap: anywhere; }
th { background: #eee; }
blockquote { margin: 10px 0; padding-left: 12px; border-left: 5px solid #888; color: #222; }
hr { border: none; border-top: 2px solid #000; margin: 16px 0; }
.err { border-left-color: #000; background: #eee; }
.toolname { font-weight: bold; font-family: "Courier New", monospace; font-size: 0.8em; }
#pending {
  border: 3px solid #000; padding: 10px; margin: 18px 0 0 0;
  background: #fff;
}
#pending form { display: inline-block; margin: 8px 10px 0 0; line-height: 1; }
.ask { border: 2px solid #000; padding: 10px; margin: 14px 0 0 0; background: #fff; white-space: normal; }
.asktitle { font-weight: bold; margin: 0 0 6px 0; }
.askq { margin: 8px 0; }
.askhdr { font-size: 0.82em; font-weight: bold; }
.asktext { margin: 2px 0 4px 0; }
.askopt { display: block; padding: 3px 0; }
.askopt input { margin-right: 6px; }
.askcustom { width: 100%; box-sizing: border-box; margin-top: 4px; font: inherit; padding: 4px 6px; }
.askrow { margin-top: 8px; }
.askrow .btn { margin: 0 8px 0 0; }
#acts {
  margin: 6px 0 0 0; padding: 3px 0 0 0;
  border-top: 1px solid #000;
  line-height: 1; height: auto;
  white-space: nowrap; overflow: hidden;
}
#acts form { display: inline-block; vertical-align: top; margin: 0 6px 0 0; line-height: 1; }
/* A dead session's "continue" is the only thing on this row, and it carries a sentence.
   #acts itself is a one-line button strip (nowrap, line-height 1, overflow hidden); text
   dropped straight into it inherited all three and looked broken. */
#acts .resume { white-space: normal; }
#acts .resume form { margin: 0 0 8px 0; }
#acts .resume .btn { font-size: 15px; min-height: 34px; padding: 4px 14px; }
#acts .rhint { font-size: 12px; line-height: 1.45; margin: 0; white-space: normal; }
#more { display: none; }
#acts #more.open { display: inline; }
#acts #morebtn { min-width: 0; width: auto; padding: 1px 8px; }
/* One row: field then button. `-webkit-box` is the 2009 flexbox that the older
   Kindle browser understands, `flex` the one Chromium 30 uses; both are written so
   neither engine falls back to stacked block boxes. No `gap`: neither has it, so the
   spacing is a margin on the button. */
#acts #sayform {
  display: -webkit-box; display: flex;
  -webkit-box-align: stretch; align-items: stretch;
  margin-top: 4px; white-space: normal;
  width: 100%; -webkit-box-sizing: border-box; box-sizing: border-box;
}
#acts #sayform textarea, #acts #sayform input {
  display: block;
  -webkit-box-flex: 1; flex: 1 1 auto; min-width: 0;
  -webkit-box-sizing: border-box; box-sizing: border-box;
  font-family: inherit; font-size: 14px; line-height: 1.3;
  border: 2px solid #000; padding: 4px 8px; margin: 0;
  background: #fff; color: #000; resize: none;
}
#acts #sayform button {
  display: block;
  -webkit-box-flex: 0; flex: 0 0 auto;
  width: auto; min-width: 64px; margin: 0 0 0 8px; padding: 4px 12px;
}
/* History recall sits left of the box, so it needs its own rule: the generic button
   rule above forces min-width 64px, which would eat a tenth of a 511px screen. */
#acts #sayform #hist { min-width: 0; width: auto; margin: 0 8px 0 0; padding: 4px 8px; }
#acts button, .btn {
  font-family: inherit; font-size: 12px; min-height: 26px;
  background: #fff; color: #000; border: 2px solid #000;
  padding: 1px 9px; margin: 0;
}
.sess { border-bottom: 1px solid #000; padding: 8px 0; }
.sess a { color: #000; }
.sess .btn { font-size: 11px; min-height: 20px; padding: 0 6px; line-height: 16px; }
.sess .dotrow { font-size: 11px; color: #444; margin-top: 3px; }
.sess .dot { display: inline-block; width: 10px; height: 10px; border-radius: 5px;
             background: #000; margin-right: 6px; vertical-align: 0; }
/* Queue page: one action row per message. `a.btn` has to look like the buttons next
   to it (改 is a link because editing needs its own page), so it carries the same
   border and gets `display:inline-block` - the shared `.btn` rule is written for
   <button>, which is a block-level-ish box in these engines. */
.qacts { margin-top: 6px; }
.qacts form { display: inline-block; margin: 0 6px 0 0; line-height: 1; }
.qacts .btn { font-size: 11px; min-height: 20px; padding: 0 6px; line-height: 16px; }
a.btn { display: inline-block; text-decoration: none; font-size: 11px;
  min-height: 20px; padding: 0 6px; line-height: 16px; }
#qadd { margin-top: 12px; }
#qadd textarea {
  display: block; width: 100%; -webkit-box-sizing: border-box; box-sizing: border-box;
  font-family: inherit; font-size: 14px; line-height: 1.3;
  border: 2px solid #000; padding: 4px 8px; margin: 0 0 6px 0; background: #fff; color: #000;
}
#note { font-size: 20px; font-weight: bold; padding: 6px 0 0; }
/* The outcome line is created on demand and cleared after 5 s. Clearing it used to leave
   the box behind: 20px min-height + 6px padding = 26 CSS px of blank under the input, a
   whole text line on this screen, for the rest of the page's life. */
#result { padding: 3px 8px; font-size: 14px; font-weight: bold; color: #000; min-height: 20px; }
#result:empty { display: none; }
/* Slash candidates while typing: one tap target per row, sitting directly above the
   input row. It is a tappable div rather than a <button>: seven buttons filled this
   511px sheet once already, and these rows carry two columns (name + why). */
#sugg { padding: 0 6px; border-top: 1px solid #000; }
#sugg .sg { padding: 5px 4px; border-bottom: 1px solid #bbb; font-size: 13px; }
#sugg .sg b { font-weight: bold; }
#sugg .sg.tap:active { background: #000; color: #fff; }

"""

# Night mode: the Kindle frontlight plus a white page is painful in the dark.
# Inverted, high-contrast rules appended after the base sheet so they win.
DARK_CSS = """
body { background: #000; color: #fff; }
#bar { background: #000; border-top-color: #fff; color: #999; }
#bar #status { color: #fff; }
.role { border-color: #fff; }
.role.user { background: #fff; color: #000; }
.role.assistant, .role.tool { background: #000; color: #fff; }
.role.sys { color: #bbb; }
.mono { border-left-color: #fff; }
.dim { color: #bbb; }
code { background: #222; color: #fff; }
pre { background: #111; border-left-color: #fff; color: #fff; }
th, td { border-color: #fff; }
th { background: #222; color: #fff; }
blockquote { border-left-color: #888; color: #eee; }
hr { border-top-color: #fff; }
.err { border-left-color: #fff; background: #111; }
#pending { border-color: #fff; background: #000; }
.ask { border-color: #fff; background: #000; }
.askcustom { background: #000; color: #fff; border: 2px solid #fff; }
#acts { border-top-color: #fff; }
#acts button, .btn { background: #000; color: #fff; border-color: #fff; }
#acts #sayform textarea, #acts #sayform input { background: #000; color: #fff; border-color: #fff; }
/* Chromium 30 (the Kindle) only knows the -webkit- prefixed pseudo element */
#acts #sayform textarea::-webkit-input-placeholder,
#acts #sayform input::-webkit-input-placeholder { color: #eee; }
#acts #sayform textarea::placeholder, #acts #sayform input::placeholder { color: #eee; }
.sess { border-bottom-color: #fff; }
.sess a { color: #fff; }
#qadd textarea { background: #000; color: #fff; border-color: #fff; }
#note, #result { color: #fff; }
#sugg { border-top-color: #fff; }
#sugg .sg { border-bottom-color: #555; }
#sugg .sg.tap:active { background: #fff; color: #000; }
a { color: #fff; }
"""

# ---- phone sheet -----------------------------------------------------------
# The phone is a colour iPhone (393 CSS px, iOS Safari), not the 511px 16-grey
# panel: the e-ink sheet's 2px pure-black rules and 9-12px labels read as cramped
# boxes with text too small to hit. This sheet replaces it instead of patching it.
# Sizes are in `em` so A+/A- (__FS__) still scales the whole page; the input is a
# fixed 16px because iOS Safari zooms the page whenever a focused field is smaller.
PHONE_CSS = """
body { line-height: 1.6; -webkit-tap-highlight-color: transparent; }
#wrap { padding: 14px 16px calc(10px + env(safe-area-inset-bottom)); }
.msg { margin: 0 0 18px 0; }
.role {
  font-size: 0.7em; font-weight: 600; letter-spacing: 0.02em;
  text-transform: none;   /* the e-ink sheet shouts AGENT/TOOL: a 511px screen needs it */
  border: 0; border-radius: 6px; padding: 2px 9px; margin-bottom: 5px;
}
.role.user { background: #0066cc; color: #fff; }
.role.assistant { background: #e9e9ee; color: #1c1c1e; }
.role.tool { background: transparent; color: #6c6c70; border: 1px dashed #c7c7cc; }
.role.sys { background: transparent; color: #6c6c70; padding: 0; }
.mono { font-size: 0.86em; line-height: 1.45; border-left: 3px solid #c7c7cc; padding-left: 10px; }
/* ---- what the page shows WHILE the agent runs ----------------------------------
   Everything below replaces an e-ink answer to an e-ink problem. */
/* The ASCII frames ([-] [\\] [|] [/]) exist because a 4-frame text swap repaints two
   glyphs instead of the whole card. On a phone they read as a broken string, so the
   glyphs stay in the DOM - the poll keeps writing them - and are painted 0px wide.
   In their place: a 4x3 LED dot matrix with a light column sweeping across it (the
   mask, not the dots, moves - one composited layer, no per-dot elements). */
.spin { font-size: 0; }
.spin::after {
  content: ""; display: inline-block; vertical-align: -3px;
  width: 20px; height: 13px; margin: 0 0 0 8px;
  /* 色标贴死（1.3px 实色 → 1.3px 透明）：iOS Safari 会在有间隙的色标之间插一段
     插值，圆点变成空心/看不见；也不写 CSS 取色关键字 —— 伪元素 + 渐变里用它
     是老 WebKit 的已知坑。颜色在两套表里各写一遍。 */
  background-image: radial-gradient(#0b57d0 0, #0b57d0 1.3px, transparent 1.3px);
  background-size: 5px 4.5px;
  /* 高亮列用「一个周期的重复渐变」做 mask（周期 20px = 点阵宽度）：动画只走一个周期，
     末帧和首帧一模一样，扫描列从最右出去、下一列从最左进来 —— 无接缝的循环。
     以前是一整条 linear-gradient 从 0% 划到 100% 再跳回去，看上去就是左右闪一下。 */
  -webkit-mask-image: repeating-linear-gradient(90deg, rgba(0,0,0,.16) 0px, rgba(0,0,0,.16) 5px, #000 9px, #000 11px, rgba(0,0,0,.16) 15px, rgba(0,0,0,.16) 20px);
  mask-image: repeating-linear-gradient(90deg, rgba(0,0,0,.16) 0px, rgba(0,0,0,.16) 5px, #000 9px, #000 11px, rgba(0,0,0,.16) 15px, rgba(0,0,0,.16) 20px);
  -webkit-mask-size: 20px 100%; mask-size: 20px 100%;
  -webkit-mask-repeat: repeat; mask-repeat: repeat;
  -webkit-animation: pieink-scan 1.6s linear infinite, pieink-glow 3.2s ease-in-out infinite;
  animation: pieink-scan 1.6s linear infinite, pieink-glow 3.2s ease-in-out infinite;
}
@keyframes pieink-scan {
  0% { -webkit-mask-position: 0px 0; mask-position: 0px 0; }
  100% { -webkit-mask-position: 20px 0; mask-position: 20px 0; }
}
/* 兜底动画：整个点阵轻微呼吸（幅度很小，不抢扫描列的戏）。引擎不认 mask 动画时点阵也还在动。 */
@keyframes pieink-glow { 0%, 100% { opacity: .88; } 50% { opacity: 1; } }
/* the badge of the turn that is still running: tinted, so "which card is working" is
   answered by colour and not only by the dot. :has() is ignored by an engine that
   does not know it - the dot still says it. */
.role.assistant:has(.spin) { background: #e7f0fb; color: #0b57d0; }
/* Tool call and thinking lines are most of what appears while the agent runs. On e-ink
   they are a Courier block behind a 5px black rule (that rule is a page gutter there);
   on a phone they become a light card so a moving transcript stays scannable. */
.msg .mono {
  font-size: 0.8em; line-height: 1.5;
  background: #f2f2f7; border-left: 0; border-radius: 8px;
  padding: 6px 10px; margin: 0 0 8px 0;
}
.msg .mono.dim { background: #f2f2f7; color: #48484a; }
.msg .toolname { font-weight: 600; color: #1c1c1e; }
.dim { color: #6c6c70; }
code { font-size: 0.88em; background: #ececf0; border-radius: 5px; padding: 1px 5px; }
pre {
  font-size: 0.84em; line-height: 1.5; background: #f2f2f7;
  border-left: 0; border-radius: 10px; padding: 10px 12px; margin: 10px 0;
  overflow-x: auto; -webkit-overflow-scrolling: touch;
}
h1, h2, h3, h4 { margin: 18px 0 8px; }
table { font-size: 0.86em; }
th, td { border: 1px solid #d1d1d6; padding: 6px 8px; }
th { background: #f2f2f7; }
blockquote { border-left: 3px solid #c7c7cc; color: #3a3a3c; padding-left: 12px; }
hr { border-top: 1px solid #d1d1d6; }
.err { border-left-color: #ff3b30; background: #ffeceb; }
.toolname { font-size: 0.85em; }
/* the footer links (theme / font / sessions) are 9px on e-ink and unclickable
   with a finger: give them a real target and let the status wrap instead of clip */
#bar {
  background: #fff; border-top: 1px solid #e5e5ea;
  padding: 8px 16px calc(8px + env(safe-area-inset-bottom));
  font-size: 0.7em; line-height: 1.5; color: #8e8e93;
  white-space: normal; overflow: visible;
}
#bar #status { color: #1c1c1e; display: block; }
#bar #foottxt { margin-left: 0; }
#bar a { color: #0066cc; text-decoration: none; display: inline-block; padding: 6px 8px 6px 0; }
#pending { border: 1px solid #d1d1d6; border-radius: 12px; padding: 12px 14px; background: #f7f7fa; }
#pending form { margin: 10px 10px 0 0; }
.ask { border: 1px solid #d1d1d6; border-radius: 12px; padding: 12px 14px; background: #f7f7fa; margin-top: 12px; }
.asktitle { font-size: 0.95em; margin-bottom: 4px; }
.askq { margin: 12px 0; }
.askhdr { font-size: 0.78em; color: #6c6c70; }
.asktext { font-size: 0.95em; margin: 2px 0 8px 0; }
.askopt { display: flex; align-items: flex-start; gap: 8px; min-height: 40px;
  padding: 8px 10px; margin: 6px 0; border: 1px solid #d1d1d6; border-radius: 10px; background: #fff; }
.askopt input { width: 20px; height: 20px; margin: 2px 0 0 0; flex: 0 0 auto; }
.askcustom { font-size: 16px; line-height: 1.35; border: 1px solid #d1d1d6; border-radius: 10px;
  padding: 9px 12px; background: #fff; color: #1c1c1e; width: 100%; box-sizing: border-box; margin-top: 6px; }
/* #acts is a nowrap strip in the e-ink sheet (7 buttons on one 511px row). With
   40px touch targets that clips, so on a phone it wraps instead. */
#acts {
  margin: 12px 0 0 0; padding: 0; border-top: 0;
  line-height: 1; white-space: normal; overflow: visible;
}
#acts form { margin: 0 8px 8px 0; }
#acts .resume .btn { font-size: 1em; min-height: 40px; padding: 8px 16px; }
#acts .rhint { font-size: 0.85em; }
#acts button, .btn {
  font-size: 0.88em; min-height: 40px; padding: 6px 14px; margin: 0;
  border: 1px solid #d1d1d6; border-radius: 10px;
  background: #fff; color: #1c1c1e;
}
#acts #morebtn { min-width: 0; padding: 6px 14px; }
#acts #sayform { margin-top: 0; align-items: stretch; }
#acts #sayform textarea, #acts #sayform input {
  font-size: 16px;   /* below 16px iOS Safari zooms the page on focus */
  line-height: 1.35; border: 1px solid #d1d1d6; border-radius: 10px;
  padding: 9px 12px; background: #f7f7fa; color: #1c1c1e;
}
#acts #sayform button { min-width: 0; margin: 0 0 0 8px; padding: 6px 16px; }
/* 按钮行：停下/继续/▼/更多 + 右侧 ↑/图片；输入行只留 textarea + 发送 */
#actsrow { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 8px; }
#actsrow form { margin: 0; }
#acts #actsrow #more.open { display: inline-flex; gap: 8px; }
#saytools { margin-left: auto; display: inline-flex; gap: 8px; }
#saytools button { min-width: 0; margin: 0; padding: 6px 12px; }
#acts #picbtn {
  display: inline-flex; align-items: center; justify-content: center;
  font-size: 0.88em; min-height: 40px; padding: 6px 12px; margin: 0;
  border: 1px solid #d1d1d6; border-radius: 10px;
  background: #fff; color: #1c1c1e; -webkit-user-select: none; user-select: none;
}
/* 视觉隐藏而不是 display:none：<label for> 触发更稳，也不改变布局 */
#acts #picfile { position: absolute; width: 1px; height: 1px; opacity: 0; overflow: hidden; }
#picprev { display: none; }
#picprev.on { display: flex; align-items: center; gap: 8px; margin: 0 0 8px 0; font-size: 0.8em; color: #6c6c70; }
#picprev img { width: 48px; height: 48px; object-fit: cover; border-radius: 8px; border: 1px solid #d1d1d6; }
#picprev button { min-width: 40px; min-height: 40px; padding: 0 12px; margin: 0; }
/* 自适应：宽度不超过气泡（大图缩到屏宽、小图保持原尺寸），高度按比例走。
   之前写死 max-height:320px，竖屏截图被压成一条 147px 宽的小图。 */
.upimg { display: block; max-width: 100%; width: auto; height: auto;
  border-radius: 10px; border: 1px solid #d1d1d6; margin: 4px 0 2px 0; }
.upimgcap { font-size: 0.72em; color: #6c6c70; margin: 0 0 4px 0; }
/* rpiv-todo 的 Todos 卡片（手机）：对应 TUI 的 overlay 列表 */
.todo { margin-top: 6px; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.68em; line-height: 1.6; color: #1c1c1e; }
.todo-head { font-weight: 600; margin-bottom: 2px; }
.todo-head.done { color: #6c6c70; font-weight: 500; }
.todo-subj { white-space: normal; word-break: break-word; }
.todo-row.done .todo-subj { color: #6c6c70; text-decoration: line-through; }
.todo-row.cur .todo-subj { color: #0066cc; font-weight: 600; }
.todo-row.todo-more .todo-subj { color: #6c6c70; }
/* 后台任务完成通知（pi-background-tasks 的 background-task-notification custom_message） */
.bg { margin-top: 6px; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.7em; line-height: 1.5; color: #1c1c1e; }
.bg-head { font-weight: 600; white-space: normal; word-break: break-word; }
.bg-stat.done { color: #1a7f37; }
.bg-stat.fail { color: #c62828; }
.bg-stat.kill { color: #8a6d1d; }
.bg-row { white-space: normal; word-break: break-word; }
.bg-row.dim { color: #6c6c70; }
.bg-row.err { color: #c62828; }
/* background task panel (running + recent terminal tasks, log/kill actions) */
.bglist { margin-top: 6px; font-size: 0.78em; color: #1c1c1e; }
.bgphead { font-size: 0.85em; color: #6c6c70; margin-bottom: 4px; }
.bgtask { padding: 6px 0; border-top: 1px solid #e5e5ea; }
.bgline { line-height: 1.45; word-break: break-word; }
.bgtask .dim { color: #6c6c70; }
.bgtask.fail .bgline b, .bgtask.fail .bgerr { color: #c62828; }
.bgerr { font-size: 0.9em; margin-top: 2px; word-break: break-word; }
.bgacts { margin-top: 4px; display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
.bgacts form { margin: 0; }
.bgsmall { display: inline-flex; align-items: center; justify-content: center; font: inherit;
  font-size: 0.88em; min-height: 40px; padding: 4px 12px; margin: 0;
  border: 1px solid #d1d1d6; border-radius: 8px; background: #fff; color: #1c1c1e;
  text-decoration: none; }
.sess { border-bottom: 1px solid #e5e5ea; padding: 12px 0; }
.sess a { color: #1c1c1e; }
.sess .btn { font-size: 0.85em; min-height: 36px; padding: 0 12px; }
.sess .dotrow { font-size: 0.8em; }
.sess .dot { background: #0066cc; }
.qacts { margin-top: 8px; }
.qacts form { margin: 0 8px 8px 0; }
.qacts .btn, a.btn { font-size: 0.85em; min-height: 36px; padding: 0 12px; line-height: 34px; }
#qadd textarea {
  font-size: 16px; line-height: 1.35; border: 1px solid #d1d1d6; border-radius: 10px;
  padding: 9px 12px; background: #f7f7fa; color: #1c1c1e;
}
#note { font-size: 1.1em; }
#result { font-size: 0.95em; }
/* 执行中的那一行「现在在干什么」（工具名+参数 / assistant 的思考首行）：手机独有，
   元素只对 phone 输出（水墨屏那边连 DOM 都没有），所以这里直接定样式。 */
#activity {
  margin: 4px 0 2px 0;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.72em; line-height: 1.5;
  color: #6c6c70;
  white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
}
#activity:empty { display: none; }
/* 运行中的 workflow：手机版 phase 树（TUI 那个 widget 的移植，窄屏用 flex 代替列对齐） */
.msg.workflow .wf { margin-top: 6px; }
.wf-row {
  display: flex; justify-content: space-between; gap: 8px;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.68em; line-height: 1.6; color: #1c1c1e;
}
.wf-row .wf-name { min-width: 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.wf-row .wf-stat { flex: 0 0 auto; color: #6c6c70; white-space: nowrap; }
.wf-row.wf-agent .wf-name { color: #6c6c70; }
.wf-row.wf-more .wf-name { color: #6c6c70; }
.wf-row.wf-head .wf-name { font-weight: 600; }
/* 手机太窄：agent 行（名字 + 模型/tokens/成本/时长）放不下同一行——名字独占一行、
   数据折到第二行（第一版 name 只剩 "P…"） */
.wf-row.wf-agent { display: block; }
.wf-row.wf-agent .wf-name { white-space: normal; }
.wf-row.wf-agent .wf-stat { display: block; padding-left: 14px; }
/* workflow 行首的「运行中」标记：3×3 LED 点阵 + 一条亮列无缝循环扫描（点阵徽章那套的缩小版） */
.wf-dots {
  display: inline-block; width: 9px; height: 9px; vertical-align: -1px;
  background-image: radial-gradient(#0066cc 0, #0066cc 1px, transparent 1px);
  background-size: 3px 3px;
  -webkit-mask-image: repeating-linear-gradient(90deg, rgba(0,0,0,.2) 0px, rgba(0,0,0,.2) 2px, #000 3.5px, #000 5.5px, rgba(0,0,0,.2) 7px, rgba(0,0,0,.2) 9px);
  mask-image: repeating-linear-gradient(90deg, rgba(0,0,0,.2) 0px, rgba(0,0,0,.2) 2px, #000 3.5px, #000 5.5px, rgba(0,0,0,.2) 7px, rgba(0,0,0,.2) 9px);
  -webkit-mask-size: 9px 100%; mask-size: 9px 100%;
  -webkit-mask-repeat: repeat; mask-repeat: repeat;
  -webkit-animation: wf-scan 1.2s linear infinite;
  animation: wf-scan 1.2s linear infinite;
}
@keyframes wf-scan {
  0% { -webkit-mask-position: 0px 0; mask-position: 0px 0; }
  100% { -webkit-mask-position: 9px 0; mask-position: 9px 0; }
}
#sugg { padding: 0; }
#sugg .sg { padding: 9px 4px; border-bottom: 1px solid #e5e5ea; font-size: 0.95em; }
#sugg .sg.tap:active { background: #e5e5ea; }
#home .brand { padding: 28px 0 18px; }
#home .brand img { width: 72px; height: 72px; }
#home li { border-bottom: 1px solid #e5e5ea; }
#home li a, #home li button { font-size: 1em; padding: 16px; }
#home li .dir, #home .foot { font-size: 0.75em; color: #6c6c70; }
#home li .state, #home li .live { font-size: 0.75em; }
#home li .dot { background: #0066cc; }
#home form input, #home form button {
  font-size: 16px; border: 1px solid #d1d1d6; border-radius: 10px;
  background: #f7f7fa; color: #1c1c1e;
}
#menu {
  right: 16px; bottom: calc(16px + env(safe-area-inset-bottom));
  min-width: 0; height: 44px; line-height: 42px; padding: 0 16px;
  border: 1px solid #d1d1d6; border-radius: 22px;
  background: #fff; color: #1c1c1e;
}
"""

# 深炭灰 #1c1c1e rather than #000: on an OLED panel pure black erases the page
# edges and the cards float in nothing; charcoal stays dark without being a hole.
PHONE_DARK_CSS = """
body { background: #1c1c1e; color: #ececf0; }
#bar { background: #1c1c1e; border-top-color: #38383a; color: #8e8e93; }
#bar #status { color: #ececf0; }
#bar a { color: #4da3ff; }
.role.user { background: #1a73e8; color: #fff; }
.role.assistant { background: #2c2c2e; color: #f2f2f7; }
.role.tool { background: transparent; color: #98989d; border-color: #48484a; }
.role.sys { color: #98989d; }
.mono { border-left-color: #48484a; }
.dim { color: #98989d; }
code { background: #2c2c2e; color: #ececf0; }
pre { background: #242426; color: #ececf0; }
th, td { border-color: #38383a; }
th { background: #2c2c2e; }
blockquote { border-left-color: #48484a; color: #c7c7cc; }
hr { border-top-color: #38383a; }
.err { background: #3a2224; border-left-color: #ff453a; }
.role.assistant:has(.spin) { background: #16406e; color: #e8f0fe; }
.msg .mono { background: #242426; }
.msg .mono.dim { background: #242426; color: #c7c7cc; }
.msg .toolname { color: #ececf0; }
#pending { border-color: #38383a; background: #242426; }
.ask { border-color: #38383a; background: #242426; }
.askhdr { color: #98989d; }
.askopt { border-color: #3a3a3c; background: #2c2c2e; }
.askcustom { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
.askcustom::placeholder { color: #98989d; }
#acts button, .btn { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
#acts #picbtn { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
#acts #sayform textarea, #acts #sayform input {
  background: #2c2c2e; color: #ececf0; border-color: #3a3a3c;
}
#acts #sayform textarea::-webkit-input-placeholder,
#acts #sayform input::-webkit-input-placeholder { color: #98989d; }
#acts #sayform textarea::placeholder, #acts #sayform input::placeholder { color: #98989d; }
.sess { border-bottom-color: #38383a; }
.sess a { color: #ececf0; }
.sess .dot { background: #4da3ff; }
#qadd textarea { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
#note, #result { color: #ececf0; }
#activity { color: #98989d; }
#picprev { color: #98989d; }
#picprev img { border-color: #3a3a3c; }
.upimg { border-color: #3a3a3c; }
.upimgcap { color: #98989d; }
.wf-row { color: #ececf0; }
.wf-row .wf-stat { color: #98989d; }
.wf-row.wf-agent .wf-name { color: #98989d; }
.wf-dots { background-image: radial-gradient(#4da3ff 0, #4da3ff 1px, transparent 1px); }
.todo { color: #ececf0; }
.todo-head.done { color: #98989d; }
.todo-row.done .todo-subj { color: #98989d; }
.todo-row.cur .todo-subj { color: #4da3ff; }
.todo-row.todo-more .todo-subj { color: #98989d; }
.bg { color: #ececf0; }
.bg-stat.done { color: #6fdc8c; }
.bg-stat.fail { color: #ff6b5e; }
.bg-stat.kill { color: #ffd60a; }
.bg-row.dim { color: #98989d; }
.bg-row.err { color: #ff6b5e; }
.bglist { color: #ececf0; }
.bgphead, .bgtask .dim { color: #98989d; }
.bgtask { border-top-color: #38383a; }
.bgtask.fail .bgline b, .bgtask.fail .bgerr { color: #ff6b5e; }
.bgsmall { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
.spin::after { background-image: radial-gradient(#e8f0fe 0, #e8f0fe 1.3px, transparent 1.3px); }
a { color: #4da3ff; }
#home li { border-bottom-color: #38383a; }
#home li a, #home li button { background: #1c1c1e; color: #ececf0; border-left-color: #1c1c1e; }
#home li .dir, #home .foot { color: #98989d; }
#home li .state, #home li .live { color: #ececf0; }
#home li .dot { background: #4da3ff; }
#home form input, #home form button { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
#menu { background: #2c2c2e; color: #ececf0; border-color: #3a3a3c; }
"""

# A phone in a dark room: 17px is what Safari's own body text is, and on a 393px
# viewport it gives roughly the same characters per line as 21px on the Kindle.
FS_DEFAULT_OTHER = 21
FS_DEFAULT_PHONE = 17


def page_css(fs, dark: bool = False, kind: str = "other", extra: str = "") -> str:
    """The stylesheet for one request.

    Two sheets, never mixed: the e-ink one (base + DARK_CSS) is tuned for a 511px
    16-grey panel and its old browser; the phone one replaces it wholesale and swaps
    its night palette from pure black to charcoal.
    """
    css = CSS.replace("__FS__", str(fs)) + (extra or "")
    if kind == "phone":
        return css + PHONE_CSS + (PHONE_DARK_CSS if dark else "")
    return css + (DARK_CSS if dark else "")


def auth_colors(dark: bool, kind: str = "other") -> tuple:
    """(fg, bg) for the two credential pages: charcoal on a phone, pure black on e-ink."""
    if not dark:
        return ("#000", "#fff")
    return ("#ececf0", "#1c1c1e") if kind == "phone" else ("#fff", "#000")


def viewport_meta(kind: str = "other") -> str:
    """viewport-fit=cover only on the phone: it is what env(safe-area-inset-*) needs,
    and the Kindle browser (Chrome 11) does not know the token."""
    if kind == "phone":
        return '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
    return '<meta name="viewport" content="width=device-width, initial-scale=1">'


def theme_color(dark: bool, kind: str = "other") -> str:
    """Safari's toolbar tint, so the address bar does not sit white on a charcoal page."""
    if not dark:
        return "#ffffff"
    return "#1c1c1e" if kind == "phone" else "#000000"


def _load_logo() -> bytes:
    """128x128 PNG of the pi mark, white background: the home screen's only decoration."""
    try:
        return (Path(__file__).resolve().parent / "logo.png").read_bytes()
    except Exception:
        return _make_icon()


def _make_icon() -> bytes:
    """32x32 white square with a black pi glyph: browsers cache favicons per origin,
    and without one the Kindle keeps showing the icon of whatever served this port."""
    W = H = 32
    px = [[255] * W for _ in range(H)]

    def rect(x0, y0, x1, y1):
        for y in range(max(0, y0), min(H, y1)):
            for x in range(max(0, x0), min(W, x1)):
                px[y][x] = 0

    rect(0, 0, W, 2)            # frame
    rect(0, H - 2, W, H)
    rect(0, 0, 2, H)
    rect(W - 2, 0, W, H)
    rect(7, 9, 25, 12)          # pi: top bar
    rect(10, 12, 14, 24)        # left leg
    rect(20, 12, 24, 24)        # right leg
    rect(9, 23, 25, 25)         # serif foot

    raw = b"".join(b"\x00" + bytes(row) for row in px)

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

    header = struct.pack(">IIBBBBB", W, H, 8, 0, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))


FAVICON = _make_icon()
LOGO = _load_logo()

SHELL = r"""<!DOCTYPE html>
<html><head>
%(viewport)s
<meta name="theme-color" content="%(themecolor)s">
<meta http-equiv="Content-Type" content="text/html; charset=utf-8">
<link rel="icon" type="image/png" href="/favicon.png">
<link rel="apple-touch-icon" href="/favicon.png">
<title>pi / eink</title>
<style>%(css)s</style>
</head><body%(bodyclass)s>
<div id="wrap"><div id="content"></div><div id="acts">%(acts)s</div>%(activity)s</div>
<div id="bar"><span id="status">loading</span><span id="foottxt"></span></div>
<script>
var T = %(i18n)s;
var V = "", KEYS = [], NODES = {};
// The Kindle has no console: any JS error or send attempt is reported to /diag
// so it can be read from ~/.pi/eink/diag.log on the computer.
function diag(q) {
  try { var d = new XMLHttpRequest(); d.open("GET", "/diag?" + q, true); d.send(null); } catch (e) {}
}
window.onerror = function (m, src, line) {
  diag("ev=err&m=" + encodeURIComponent(String(m)) + "&ln=" + line);
  return false;
};
// Only follow the tail while the reader is already at the bottom. While the agent
// works the spinner changes every poll; scrolling unconditionally yanked the page
// back down 1.2s after every attempt to scroll up. The threshold stays small: at
// 140px on a 573px-tall viewport a short flick up still counted as "at the
// bottom" and the next repaint dragged the reader back down.
var STICK = true;
/* How tall the page really is. `documentElement.scrollHeight` and `body.scrollHeight`
   are BOTH clamped to the viewport by this WebView (measured: 625 with 347px of content),
   which made atBottom() true at any scroll position - the reader was dragged back to the
   bottom on every repaint and could never read upwards. The footer is the last thing in
   the flow, so its offsetTop+offsetHeight is the number we can trust. */
function pageHeight() {
  var bar = document.getElementById("bar");
  if (bar) { return bar.offsetTop + bar.offsetHeight; }
  var b = document.body;
  return (b && (b.offsetHeight || b.scrollHeight)) || 0;
}
function atBottom() {
  var y = window.pageYOffset || document.documentElement.scrollTop || document.body.scrollTop || 0;
  var vh = window.innerHeight || document.documentElement.clientHeight || 0;
  var h = pageHeight();
  if (h <= vh + 40) { return true; }      // page fits: there is nothing to scroll up to
  return (y + vh) >= (h - 40);
}
var SCROLL_SENT = false;
window.addEventListener("scroll", function () {
  STICK = atBottom();
  // One beacon per page load when the reader leaves the bottom: the numbers say whether
  // the page height and the scroll offset this WebView reports are usable at all.
  if (!STICK && !SCROLL_SENT) {
    SCROLL_SENT = true;
    diag("ev=up&y=" + Math.round(window.pageYOffset || document.documentElement.scrollTop || 0) +
         "&h=" + Math.round(pageHeight()) + "&vh=" + Math.round(window.innerHeight || 0));
  }
}, false);
// The soft keyboard shrinks the viewport, and the box is the last thing on the page:
// something has to scroll it back into view. That used to be a side effect of every
// poll repainting (scrollTo at the bottom of paint), which went away when unchanged
// polls stopped shipping the transcript - the box then sat under the keyboard. Do it
// where it belongs: on the resize the IME causes, and when the box takes focus.
/* The keyboard shrinks the viewport, so the input box ends up under it: this scrolls it
   back. ONLY while the keyboard is actually up - iOS Safari resizes the viewport on every
   address-bar collapse while scrolling, and an unconditional scrollTo(bottom) there meant
   "scroll up, get yanked back to the bottom". The keyboard takes 120+ px; a toolbar
   appearing takes ~60. */
var MAX_VH = window.innerHeight || 0;
function keyboardUp() {
  return (window.innerHeight || 0) < MAX_VH - 120;
}
function inContent(el) {
  while (el && el !== document) {
    if (el.id === "content") { return true; }
    el = el.parentNode;
  }
  return false;
}
function showBox() {
  if (!keyboardUp()) { return; }
  var active = document.activeElement;
  // The keyboard also opens for an inline questionnaire field (.askcustom): bring that
  // field into view instead of jumping to the bottom (which is the input row and would
  // scroll the question being typed out of the viewport).
  if (active && active.tagName && active.tagName.toUpperCase() === "INPUT" && inContent(active)) {
    try { active.scrollIntoView({ block: "center" }); } catch (e) {
      try { active.scrollIntoView(false); } catch (e2) {}
    }
    return;
  }
  var box = document.querySelector("#sayform textarea");
  if (!box) { return; }
  try { window.scrollTo(0, document.body.scrollHeight); } catch (e) {}
}
/* A dead session's transcript can be shorter than the screen. #bar is in flow (a fixed
   bar cannot be trusted in this WebView), so the page would end mid-screen with a blank
   half under the footer. Measure, then top the log up by exactly what is missing.
   vh/calc is not an option: this engine reports 100vh smaller than the visible area. */
function fitToScreen() {
  var c = document.getElementById("content");
  if (!c) { return; }
  c.style.minHeight = "0px";
  // scrollHeight of <html> and <body> both came back clamped to the viewport (625 px
  // with 347 px of content), so measure the last thing on the page instead: the footer
  // is a sibling of #wrap, its offsetTop is where the document really ends.
  var bar = document.getElementById("bar");
  if (!bar) { return; }
  var vh = window.innerHeight || document.documentElement.clientHeight || 0;
  var end = bar.offsetTop + bar.offsetHeight;
  var missing = vh - end;
  if (missing > 0) { c.style.minHeight = (c.offsetHeight + missing) + "px"; }
}
window.addEventListener("resize", function () {
  var vh = window.innerHeight || 0;
  if (vh > MAX_VH) { MAX_VH = vh; }        // a taller viewport is not a keyboard
  setTimeout(showBox, 120);
}, false);
window.addEventListener("resize", function () { setTimeout(fitToScreen, 160); }, false);
document.addEventListener("focus", function (e) {
  var el = e.target;
  if (!el || !el.tagName) { return; }
  var tag = el.tagName.toUpperCase();
  if (tag === "TEXTAREA" || (tag === "INPUT" && inContent(el))) { setTimeout(showBox, 350); }
}, true);
// 「现在在干什么」那一行放到正在跑的那张卡的 agent 徽章（点阵）下面，而不是输入框下面。
// 文本为空（空闲 / 本轮还没产出）就清空，元素由 #activity:empty { display:none } 收起来。
// 卡片重画（node.innerHTML 被换掉）会把这一行冲掉，所以每次 paint 之后都要重新挂。
function placeActivity(text) {
  var el = document.getElementById("activity");
  var spin = document.querySelector(".spin");
  var role = spin ? spin.parentNode : null;
  if (!text || !role) {
    if (el && el.textContent !== "") { el.textContent = ""; }
    return;
  }
  if (!el) { el = document.createElement("div"); el.id = "activity"; }
  if (el.textContent !== text) { el.textContent = text; }
  if (el.parentNode !== role.parentNode || el.previousSibling !== role) {
    role.parentNode.insertBefore(el, role.nextSibling);
  }
}
function paint(j) {
  setSpin(!!j.busy, j.spin);
  POLL_MS = j.busy ? POLL_MS_BUSY : POLL_MS_IDLE;
  // 「现在在干什么」那一行：手机独有、不参与 digest，所以要在 same 的早退之前更新
  if (typeof j.activity === "string") { placeActivity(j.activity); }
  if (j.v === V) { return; }        // {"same":true} or an unchanged tick: nothing to paint
  V = j.v;
  QUEUED = (typeof j.queued === "number") ? j.queued : 0;
  if (!QUEUED) { disarmSend(); }
  // Measure instead of trusting the flag: this WebView does not reliably deliver scroll
  // events, so STICK can still read true after the reader scrolled up - and then every
  // repaint pulled them back to the bottom ("I scroll up, two seconds later it jumps
  // down again"). Measured here, before the DOM grows, so following new messages still
  // works: at the bottom -> we were at the bottom -> keep following.
  var stick = atBottom();
  var content = document.getElementById("content");
  var items = j.items || [], i, k, wanted = {};
  for (i = 0; i < items.length; i++) { wanted[items[i].k] = 1; }

  for (i = 0; i < KEYS.length; i++) {
    k = KEYS[i];
    if (!wanted[k]) {
      if (NODES[k] && NODES[k].parentNode) { NODES[k].parentNode.removeChild(NODES[k]); }
      delete NODES[k];
    }
  }

  var prev = null, newKeys = [];
  for (i = 0; i < items.length; i++) {
    k = items[i].k;
    var html = items[i].h, node = NODES[k];
    if (!node) {
      node = document.createElement("div");
      node.innerHTML = html;
      NODES[k] = node;
    } else if (node.__h !== html) {
      node.innerHTML = html;
    }
    node.__h = html;
    newKeys.push(k);
    // Keep unchanged nodes where they are: moving every node through a fragment on
    // each repaint blurs any focused input inside it (typing an ask answer would lose
    // focus and collapse the iOS keyboard whenever an unrelated item changes).
    var wantNext = prev ? prev.nextSibling : content.firstChild;
    if (node !== wantNext) { content.insertBefore(node, wantNext); }
    prev = node;
  }
  KEYS = newKeys;
  if (!items.length) { content.innerHTML = j.html; }
  // 卡片 html 刚被换过：那一行跟着重新挂回点阵徽章下面
  if (typeof j.activity === "string") { placeActivity(j.activity); }
  document.getElementById("status").innerHTML = j.status;
  document.getElementById("foottxt").innerHTML = j.foot;
  if (stick) {
    window.scrollTo(0, document.body.scrollHeight);
    STICK = true;   // the synthetic scroll event lands after this paint
  }
  fitToScreen();
  if (!GEO) { GEO = true; geoBeacon(); }
}
var POLL_MS_BUSY = 1200, POLL_MS_IDLE = 3000, POLL_MS = POLL_MS_IDLE;
// The working indicator is animated here, not on the server: a server-side frame had to
// travel through /data and rewrite the whole card, so it could not go faster than a few
// seconds. This only touches one span's text, and the glyphs are all the same width, so
// the ghosting is confined to that box.
var SPIN = ["[-]", "[\\]", "[|]", "[/]"], SPIN_MS = 700, SPIN_I = 0, SPIN_T = null;
function spinTick() {
  // On a phone the LED dot matrix is a CSS animation (PHONE_CSS .spin::after), so
  // the text frames are not painted at all: rewriting them every 700ms would be
  // layout work nobody sees.
  if (document.body.className.indexOf("phone") >= 0) { return; }
  SPIN_I = SPIN_I + 1;
  if (SPIN_I >= SPIN.length) { SPIN_I = 0; }
  var el = document.getElementsByClassName("spin")[0];
  if (!el) { return; }   // the card was replaced or the turn ended: nothing to animate
  el.innerHTML = SPIN[SPIN_I];
}
function setSpin(busy, list) {
  if (list && list.length) { SPIN = list; }
  if (busy && !SPIN_T) { SPIN_T = setInterval(spinTick, SPIN_MS); }
  if (!busy && SPIN_T) { clearInterval(SPIN_T); SPIN_T = null; SPIN_I = 0; }
}
function fetchData(done) {
  var x = new XMLHttpRequest();
  x.open("GET", "/data%(qs)st=" + (new Date().getTime()) + "&v=" + encodeURIComponent(V), true);
  x.onreadystatechange = function () {
    if (x.readyState !== 4) { return; }
    if (x.status === 200) {
      try { paint(JSON.parse(x.responseText)); }
      catch (e) { document.getElementById("status").innerHTML = "parse error"; }
    } else {
      document.getElementById("status").innerHTML = "offline";
    }
    if (done) { done(); }
  };
  x.send(null);
}
function poll() {
  fetchData(function () { setTimeout(poll, POLL_MS); });
}
poll();
// One-shot geometry beacon so the server side can see the device's real viewport.
// Fired after the FIRST PAINT, not on load: the shell is empty until /data lands, and a
// beacon taken before that measured an empty document (dw == iw) and hid the very
// overflow it was added to find.
var GEO = false;
function geoBeacon() {
  try {
    var x = new XMLHttpRequest();
    // sw/dw vs iw: a horizontal scrollbar means some box is wider than the viewport.
    // `who` names it (tag#id.class + its width), because "the page is 3px too wide" is
    // otherwise unattributable on a device with no devtools.
    var de = document.documentElement, iw = de.clientWidth, who = "";
    try {
      // Two shapes of overflow: a box wider than the viewport, and a box whose CONTENT
      // is wider than the box (long unbreakable text inside a pre-wrap block - the box
      // stays 511 wide, so only scrollWidth gives it away).
      var all = document.getElementsByTagName("*"), hits = [];
      for (var n = 0; n < all.length; n++) {
        var el = all[n], r = el.getBoundingClientRect();
        var over = Math.max(r.right - iw, el.scrollWidth - el.clientWidth);
        if (over > 0.5) {
          var name = el.tagName.toLowerCase() +
            (el.id ? "#" + el.id : "") +
            (el.className ? "." + String(el.className).split(" ")[0] : "");
          var d = 0, up = el;
          while (up.parentNode) { d++; up = up.parentNode; }
          hits.push({ o: over, d: d, s: name + ":" + Math.round(over) });
        }
      }
      // deepest first: the ancestors overflow for the same reason, only the innermost
      // box says which element is actually too wide
      hits.sort(function (a, b) { return (b.d - a.d) || (b.o - a.o); });
      who = hits.slice(0, 3).map(function (h) { return h.s; }).join(",");
    } catch (e) { who = "err"; }
    // The band between the input row and the status line: 26 CSS px on a fresh page is
    // more than #wrap's 6px padding + #bar's 1px border, and the only way to find what
    // owns the rest is to have the device say where each box actually ends.
    var gap = -1, actsH = -1, resH = -1;
    try {
      var actsEl = document.getElementById("acts"), barEl = document.getElementById("bar");
      if (actsEl && barEl) {
        actsH = Math.round(actsEl.getBoundingClientRect().bottom);
        gap = Math.round(barEl.getBoundingClientRect().top - actsEl.getBoundingClientRect().bottom);
      }
      var resEl = document.getElementById("result");
      resH = resEl ? Math.round(resEl.getBoundingClientRect().height) : 0;
    } catch (e) { gap = -2; }
    x.open("GET", "/diag?w=" + window.innerWidth + "&h=" + window.innerHeight +
      "&gap=" + gap + "&acts=" + actsH + "&res=" + resH +
      "&sw=" + document.body.scrollWidth + "&dpr=" + (window.devicePixelRatio || 1) +
      "&iw=" + iw + "&dw=" + de.scrollWidth + "&who=" + encodeURIComponent(who), true);
    x.send(null);
  } catch (e) {}
}
// Queued messages waiting for the agent to settle. When there are any, sending a
// message straight from the box still works - but the same text would also be
// delivered from the queue a moment later, which reads as "it sent twice". So the
// first tap only says so; the second one sends.
var QUEUED = 0, SAY_ARMED = 0, ARM_TIMER = null;
function disarmSend() {
  SAY_ARMED = 0;
  if (ARM_TIMER) { clearTimeout(ARM_TIMER); ARM_TIMER = null; }
}
// Phone-only image attach. The picked file is decoded, drawn onto a canvas (long side
// capped at 1280px) and re-encoded as JPEG, so a 4 MB camera shot becomes a few hundred
// KB of base64 - the VPS edge allows 2 MB per request and the bridge 1.6 MB of form.
// The preview + remove button live in #picprev, above the input row.
var PIC = null, PIC_GEN = 0;
function picClear() {
  PIC_GEN++;   // invalidate an in-flight decode so it cannot repopulate a cleared picker
  PIC = null;
  var el = document.getElementById("picprev");
  if (el) {
    while (el.firstChild) { el.removeChild(el.firstChild); }
    el.className = "";
  }
}
function picShow() {
  var el = document.getElementById("picprev");
  if (!el) { return; }
  while (el.firstChild) { el.removeChild(el.firstChild); }
  if (!PIC) { el.className = ""; return; }
  var img = document.createElement("img");
  img.src = PIC.url;
  el.appendChild(img);
  var lab = document.createElement("span");
  lab.textContent = PIC.w + "x" + PIC.h + "  " + Math.round(PIC.bytes / 1024) + "KB";
  el.appendChild(lab);
  var rm = document.createElement("button");
  rm.type = "button";
  rm.id = "picrm";
  rm.textContent = "\u2715";
  rm.onclick = function () { picClear(); };
  el.appendChild(rm);
  el.className = "on";
}
(function () {
  var f = document.getElementById("picfile");
  if (!f) { return; }
  var b = document.getElementById("picbtn");
  if (b) {
    b.onkeydown = function (e) {
      var k = e.key || "";
      if (k === "Enter" || k === " " || e.keyCode === 13 || e.keyCode === 32) {
        e.preventDefault();
        try { f.click(); } catch (err) {}
      }
    };
  }
  f.onchange = function () {
    var file = f.files && f.files[0];
    f.value = "";
    if (!file) { return; }
    if (file.size > 20971520) { showResult(T.photoBig); return; }
    var gen = ++PIC_GEN;
    var fr = new FileReader();
    fr.onload = function () {
      if (gen !== PIC_GEN) { return; }
      var im = new Image();
      im.onload = function () {
        if (gen !== PIC_GEN) { return; }
        try {
          var MAX = 1280, w = im.naturalWidth || im.width, h = im.naturalHeight || im.height;
          if (!w || !h) { showResult(T.photoFail); return; }
          if (w > MAX || h > MAX) {
            var sc = Math.min(MAX / w, MAX / h);
            w = Math.round(w * sc);
            h = Math.round(h * sc);
          }
          var cv = document.createElement("canvas");
          cv.width = w; cv.height = h;
          var cx = cv.getContext("2d");
          cx.fillStyle = "#fff"; cx.fillRect(0, 0, w, h);
          cx.drawImage(im, 0, 0, w, h);
          var url = cv.toDataURL("image/jpeg", 0.82);
          var data = url.split(",")[1] || "";
          if (!data) { showResult(T.photoFail); return; }
          if (data.length > 1300000) { showResult(T.photoBig); return; }
          PIC = { url: url, data: data, mime: "image/jpeg", w: w, h: h, bytes: Math.round(data.length * 0.75) };
          picShow();
          diag("ev=pic&w=" + w + "&h=" + h + "&n=" + data.length);
        } catch (e) { showResult(T.photoFail); }
      };
      im.onerror = function () { if (gen === PIC_GEN) { showResult(T.photoFail); } };
      im.src = String(fr.result || "");
    };
    fr.onerror = function () { if (gen === PIC_GEN) { showResult(T.photoFail); } };
    fr.readAsDataURL(file);
  };
})();
document.addEventListener("submit", function (e) {
  var form = e.target;
  var action = form.getAttribute("action") || "";
  if (action.indexOf("/act/") !== 0) { return; }
  // status posts natively to the bridge's own page. Match the path, not "/status$":
  // every form action carries "?s=<sid>", so the anchored regex never matched and
  // the button was sent as an XHR, answered "已发送", and the status page never showed.
  if (/^\/act\/status(\?|$)/.test(action)) { return; }
  e.preventDefault();
  if (/\/act\/say/.test(action) && QUEUED > 0 && !SAY_ARMED) {
    SAY_ARMED = 1;
    // the armed state expires: an abandoned first tap must not turn a send minutes
    // later into "already confirmed" without the warning again
    if (ARM_TIMER) { clearTimeout(ARM_TIMER); }
    ARM_TIMER = setTimeout(disarmSend, 4000);
    showResult(String(T.queueWait).replace("{n}", QUEUED));
    diag("ev=queue_warn&n=" + QUEUED);
    return;
  }
  disarmSend();
  var isSay = /\/act\/say/.test(action);
  var isAsk = /\/act\/answer/.test(action);
  var body = "", els, i;
  if (isAsk) {
    var idEl = form.querySelector('input[name="id"]');
    var canEl = form.querySelector('input[name="cancel"]');
    body = "id=" + encodeURIComponent(idEl ? idEl.value : "");
    if (canEl && canEl.value === "1") {
      body += "&cancel=1";
      canEl.value = "0";   // a failed cancel must not turn the next submit into another cancel
    } else {
      var answers = [], bad = "", qs = form.querySelectorAll(".askq"), qi, k;
      for (qi = 0; qi < qs.length; qi++) {
        var q = qs[qi], idx = Number(q.getAttribute("data-i"));
        var multi = q.getAttribute("data-multi") === "1";
        var picked = [], ins = q.querySelectorAll('input[type="radio"],input[type="checkbox"]');
        for (k = 0; k < ins.length; k++) { if (ins[k].checked) { picked.push(Number(ins[k].value)); } }
        var tEl = q.querySelector(".askcustom");
        var txt = tEl ? String(tEl.value || "").replace(/^\s+|\s+$/g, "") : "";
        var entry = { questionIndex: idx };
        if (multi) {
          if (picked.length === 0 && !txt) { bad = String(T.askNeed); break; }
          if (picked.length > 0) { entry.optionIndexes = picked; }
          if (txt) { entry.text = txt; }
        } else if (txt) {
          entry.text = txt;
          // single-select custom answer replaces the option: clear the radio so the
          // page does not keep showing a choice that is not being sent
          for (k = 0; k < ins.length; k++) { ins[k].checked = false; }
        } else if (picked.length === 1) {
          entry.optionIndexes = picked;
        } else { bad = String(T.askNeed); break; }
        answers.push(entry);
      }
      if (bad) { showResult(bad); return; }
      body += "&answers=" + encodeURIComponent(JSON.stringify(answers));
    }
  } else {
    els = form.querySelectorAll("textarea,input");
    for (i = 0; i < els.length; i++) {
      if (!els[i].name) { continue; }
      body += (body ? "&" : "") + encodeURIComponent(els[i].name) + "=" + encodeURIComponent(els[i].value);
    }
    if (isSay && PIC) {
      body += (body ? "&" : "") + "image=" + encodeURIComponent(PIC.data) + "&mime=" + encodeURIComponent(PIC.mime);
    }
  }
  showResult("…");
  diag("ev=submit&a=" + encodeURIComponent(action));
  // One tap is the decision: without this a second tap on a slow e-ink screen lands
  // after the request was answered. The buttons must come back afterwards — the
  // page shell is never re-rendered by the poll, so a button left disabled stays
  // dead until the reader reloads the page by hand.
  var btns = form.querySelectorAll("button"), bi;
  for (bi = 0; bi < btns.length; bi++) { btns[bi].disabled = true; }
  var release = function () {
    for (bi = 0; bi < btns.length; bi++) { btns[bi].disabled = false; }
  };
  // An e-ink browser on flaky WiFi may never reach readyState 4; without this the
  // button stays disabled and the only way out is the 9px "redraw" link in the footer.
  // A new session waits for a whole terminal window to come up on the desktop; the
  // 8s meant for a slow WiFi POST would abort it and, worse, invite a second tap that
  // opens a second window.
  var guard = setTimeout(function () {
    try { x.abort(); } catch (e) {}
    release();
    showResult(T.timeout);
  }, /\/act\/new/.test(action) ? 45000 : (isSay && PIC ? 60000 : 8000));
  var x = new XMLHttpRequest();
  x.open("POST", action, true);
  x.setRequestHeader("Content-Type", "application/x-www-form-urlencoded");
  x.setRequestHeader("Accept", "application/json");
  x.onreadystatechange = function () {
    if (x.readyState !== 4) { return; }
    clearTimeout(guard);
    release();
    var j = null;
    try { j = JSON.parse(x.responseText); } catch (err) { j = null; }
    // status 0 = the request never reached the server (WiFi drop, abort);
    // counting it as success made a dead send look delivered
    var ok = x.status >= 200 && x.status < 400;
    var msg = (j && j.msg) ? j.msg : (ok ? T.sent : T.failed + (x.status || T.netError));
    diag("ev=done&a=" + encodeURIComponent(action) + "&st=" + x.status + "&m=" + encodeURIComponent(msg));
    if (ok && j && j.sid) {
      // a session that was just created: the page belongs to it now, and the outcome
      // line ("opening a window in ...") would otherwise sit above its input box
      location.href = "/?s=" + encodeURIComponent(j.sid);
      return;
    }
    showResult(msg);
    if (ok) {
      var ta = form.querySelector("textarea");
      if (ta) {
        if (/\/act\/say/.test(action)) { histRemember(ta.value); }
        ta.value = "";
        suggestHide();   // the candidates belonged to the text that was just sent
      }
      if (isSay) { picClear(); }
    }
    if (ok && /\/act\/(unlock|readonly)/.test(action)) {
      // #acts comes from the shell, not from /data: without a reload the reader
      // keeps seeing the PIN box, and typing a command into it counts as a bad PIN
      location.reload();
      return;
    }
    if (ok && /\/act\/(approve|deny)/.test(action)) {
      var pend = document.getElementById("pending");
      if (pend && pend.parentNode) { pend.parentNode.removeChild(pend); }
    }
    V = "";
    // one extra fetch, not another polling loop
    setTimeout(function () { fetchData(null); }, 400);
  };
  x.send(body);
}, false);
// The 取消 button only flips the form's hidden cancel field and re-submits through the
// normal handler above (same XHR, same guard, same refresh); no second code path.
document.addEventListener("click", function (e) {
  var t = e.target;
  while (t && t !== document) {
    if (t.className && String(t.className).indexOf("askcancel") >= 0) {
      var f = t.form;
      if (f) {
        var hid = f.querySelector('input[name="cancel"]');
        if (hid) { hid.value = "1"; }
        var sub = f.querySelector('button[type="submit"]');
        if (sub) { sub.click(); }
      }
      return;
    }
    t = t.parentNode;
  }
}, false);

// The on-screen keyboard is the slowest part of this page, so "\u2191" refills the box with a
// previous command instead of retyping it. Deliberately not focused: focusing opens the
// keyboard, which is exactly what this button exists to avoid.
// The list lives on the server, not in localStorage: DOM storage is a per-app switch in
// Android WebView and this browser may not have it on - a dead button was the result.
var HIST = [], HPOS = -1;
function histRender() {
  var box = document.querySelector("#sayform textarea");
  if (!box) { return; }
  if (!HIST.length) { showResult(T.noHistory); return; }   // never a silent no-op
  HPOS = HPOS + 1;
  if (HPOS >= HIST.length) { HPOS = 0; }   // no modulo: SHELL is a formatted template
  box.value = HIST[HPOS];
  try { box.setSelectionRange(box.value.length, box.value.length); } catch (e) {}
}
function histFetch(done) {
  try {
    var x = new XMLHttpRequest();
    x.open("GET", "/hist%(qs)st=" + (new Date().getTime()), true);
    x.onreadystatechange = function () {
      if (x.readyState !== 4) { return; }
      if (x.status === 200) {
        try { HIST = JSON.parse(x.responseText).items || []; } catch (e) { HIST = []; }
      }
      if (done) { done(); }
    };
    x.send(null);
  } catch (e) { if (done) { done(); } }
}
function histRemember(text) {
  text = String(text || "").replace(/^\s+/, "").replace(/\s+$/, "");
  if (!text) { return; }
  var i;
  for (i = 0; i < HIST.length; i++) { if (HIST[i] === text) { HIST.splice(i, 1); break; } }
  HIST.unshift(text);
  if (HIST.length > 10) { HIST.length = 10; }
  HPOS = -1;
}
(function () {
  var b = document.getElementById("hist");
  if (!b) { return; }   // read-only networks get a PIN box instead
  b.onclick = function () { histRender(); };
  histFetch(null);      // fill on load so the list survives a reload
})();

// The hidden action buttons: one tap to show them, one to put them away. No storage -
// the previous attempt to keep state in localStorage failed silently on this WebView.
(function () {
  var b = document.getElementById("morebtn");
  if (!b) { return; }
  b.onclick = function () {
    var m = document.getElementById("more");
    if (!m) { return; }
    var open = m.className.indexOf("open") >= 0;
    m.className = open ? "" : "open";
    b.innerHTML = open ? "\u25bc" : "\u25b2";   // down = more below, up = put away
  };
})();

// Slash candidates while typing: "/mo" lists the commands this bridge can perform,
// "/model d" lists the models the session may switch to. Both answers come from the
// bridge through /slash - the page has no model registry and no command list of its
// own. The box lives in the shell, not in the polled fragment: /data never repaints
// #acts, so anything drawn there has to be taken down by its own code.
var SUGG_T = null, SUGG_N = 0;
function suggestHide() {
  SUGG_N = SUGG_N + 1;   // answers still in flight belong to the previous text
  if (SUGG_T) { clearTimeout(SUGG_T); SUGG_T = null; }
  var el = document.getElementById("sugg");
  if (el && el.parentNode) { el.parentNode.removeChild(el); }
}
function suggestPick(text) {
  var box = document.querySelector("#sayform textarea");
  if (!box) { return; }
  box.value = text;
  try { box.setSelectionRange(text.length, text.length); } catch (e) {}
  // a trailing space means the command takes an argument: ask what fits there.
  // Anything else was a finished command, and a list left open under it is only a
  // box the reader has to dismiss.
  if (/\s$/.test(text)) { suggestQuery(text); } else { suggestHide(); }
}
function suggestDraw(items) {
  var acts = document.getElementById("acts");
  if (!acts || !acts.parentNode) { return; }
  var el = document.getElementById("sugg");
  if (!el) {
    el = document.createElement("div");
    el.id = "sugg";
    acts.parentNode.insertBefore(el, acts);
  }
  while (el.firstChild) { el.removeChild(el.firstChild); }
  var n, it, row, lab, desc;
  for (n = 0; n < items.length; n++) {
    it = items[n] || {};
    row = document.createElement("div");
    row.className = "sg";
    lab = document.createElement("b");
    lab.textContent = String(it.label || "");
    row.appendChild(lab);
    if (it.desc) {
      desc = document.createElement("span");
      desc.textContent = (it.label ? " " : "") + String(it.desc);
      row.appendChild(desc);
    }
    // no insert = a note from the bridge ("…+N more"): text, not a tap target
    if (it.insert) {
      row.className = "sg tap";
      // keep the focus (and its keyboard) in the box: a tap that blurs it closes the
      // keyboard on the phone, so the argument the tap just made room for could not
      // be typed without reopening it.
      row.onmousedown = function (e) { try { if (e && e.preventDefault) { e.preventDefault(); } } catch (x) {} };
      row.onclick = (function (ins) { return function () { suggestPick(ins); }; })(String(it.insert));
    }
    el.appendChild(row);
  }
}
function suggestQuery(text) {
  text = String(text || "");
  if (text.charAt(0) !== "/") { suggestHide(); return; }
  if (SUGG_T) { clearTimeout(SUGG_T); }
  SUGG_N = SUGG_N + 1;
  var mine = SUGG_N;
  SUGG_T = setTimeout(function () {
    SUGG_T = null;
    try {
      var x = new XMLHttpRequest();
      x.open("GET", "/slash%(qs)sq=" + encodeURIComponent(text) + "&t=" + (new Date().getTime()), true);
      x.onreadystatechange = function () {
        if (x.readyState !== 4) { return; }
        if (mine !== SUGG_N) { return; }      // the box moved on while this was out
        var items = [];
        if (x.status === 200) {
          try { items = JSON.parse(x.responseText).items || []; } catch (e) { items = []; }
        }
        if (items.length) { suggestDraw(items); } else { suggestHide(); }
      };
      x.send(null);
    } catch (e) {}
  }, 250);
}
(function () {
  var box = document.querySelector("#sayform textarea");
  if (!box) { return; }   // read-only networks get a PIN box instead
  // oninput alone is not enough: the Kindle browser (Chrome 11) does not deliver it
  // for IME-committed text. Both handlers share the debounce, so the duplicate is free.
  box.oninput = function () { suggestQuery(box.value); };
  box.onkeyup = function () { suggestQuery(box.value); };
})();

var resultTimer = null;
function showResult(msg) {
  // Right below the input: that is where the reader's eye is after tapping send.
  var el = document.getElementById("result");
  if (!el) {
    el = document.createElement("div");
    el.id = "result";
    var acts = document.getElementById("acts");
    // On the phone the input row owns the bottom of the screen and the keyboard
    // covers anything under it: a line appended below #acts ("没有历史指令") was
    // never seen there - tapped ↑ and nothing appeared to happen.
    var above = document.body.className.indexOf("phone") >= 0;
    if (acts && acts.parentNode) { acts.parentNode.insertBefore(el, above ? acts : acts.nextSibling); }
  }
  el.textContent = msg;
  if (resultTimer) { clearTimeout(resultTimer); resultTimer = null; }
  if (msg !== "…") {
    resultTimer = setTimeout(function () {
      // remove it, do not merely empty it: an empty box still takes its min-height
      var node = document.getElementById("result");
      if (node && node.parentNode) { node.parentNode.removeChild(node); }
      resultTimer = null;
    }, 5000);
  }
}</script>
</body></html>
"""


def newest_session(session_id: str = "") -> Path | None:
    # explicit selection from the picker wins
    if session_id:
        info = live_bridges().get(session_id)
        if info and info.get("sessionFile"):
            # the file may not exist yet (a session created moments ago); render()
            # copes with a missing path, and jumping to "the newest" instead would
            # show a different conversation under the id the page asked for
            return Path(str(info["sessionFile"]))
        target = session_path_by_id(session_id)
        if target:
            return target
    # otherwise follow the most recently active main live bridge
    roots = project_roots()
    live = {
        sid: info for sid, info in live_bridges().items()
        if isinstance(info, dict) and live_bridge_is_main(info)
        and is_main_workdir(str(info.get("cwd") or ""), roots)
    }
    if live:
        newest = max(live.values(), key=lambda i: i.get("updatedAt", ""))
        if newest.get("sessionFile"):
            target = Path(str(newest["sessionFile"]))
            if target.exists():
                return target
    state = bridge_state()
    if state:
        target = Path(state["sessionFile"])
        if target.exists():
            return target
    env = os.environ.get("PI_SESSION_FILE")
    if env and Path(env).exists():
        return Path(env)
    files = sorted(session_index().values(), key=lambda p: p.stat().st_mtime, reverse=True)
    return files[0] if files else None


def esc(text: str) -> str:
    """Escape for HTML. Quotes too, on purpose: this value also lands inside attributes
    (`value="<dir>"` on /new, `value="<s>"` on the OTP page), and there a bare `"` ends
    the attribute - a directory named `x" onmouseover="..."` was enough to inject one.
    `&quot;` in a text node renders as `"`, so nothing is lost by escaping it."""
    return html.escape(ANSI.sub("", text or ""), quote=True)


FENCE = re.compile(r"```[a-zA-Z0-9+#._-]*\n(.*?)```", re.S)
# 1 or 2 backticks, so ``x`` and `` `a` `` both become code instead of leaking ticks
INLINE_CODE = re.compile(r"(`{1,2})(?!`)(.+?)\1(?!`)", re.S)
BOLD = re.compile(r"\*\*(?=\S)(.+?)(?<=\S)\*\*")
ITALIC = re.compile(r"(?<![A-Za-z0-9*])\*(?=[^\s*])([^*\n]+?)(?<=[^\s*])\*(?!\*)")
STRIKE = re.compile(r"~~(?=\S)(.+?)(?<=\S)~~")
LINK = re.compile(r"\[([^\]]{1,120})\]\(([^)\s]{1,300})\)")
HEAD = re.compile(r"^(#{1,6})[ \t]+(.+?)[ \t#]*$")
ULI = re.compile(r"^([ \t]*)[-*+][ \t]+(.+)$")
OLI = re.compile(r"^([ \t]*)\d+[.)][ \t]+(.+)$")
TABLE_SEP = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$")
HR = re.compile(r"^\s*([-*_])\s*(\1\s*){2,}$")


def inline(text: str) -> str:
    """Inline markdown -> html. Escapes first, protects code spans from bold/italic."""
    slots = []
    sentinel = "\x00%s\x00" % os.urandom(8).hex()

    def keep(frag: str) -> str:
        slots.append(frag)
        return "%s%d%s" % (sentinel, len(slots) - 1, sentinel)

    text = INLINE_CODE.sub(lambda m: keep("<code>%s</code>" % html.escape(m.group(2), quote=False)), text)
    text = html.escape(text, quote=False)
    text = BOLD.sub(r"<b>\1</b>", text)
    text = ITALIC.sub(r"<i>\1</i>", text)
    text = STRIKE.sub(r"<s>\1</s>", text)
    text = LINK.sub(r"<u>\1</u>", text)
    for i, frag in enumerate(slots):
        text = text.replace("%s%d%s" % (sentinel, i, sentinel), frag)
    return text


def table_cells(line: str) -> list:
    """Split a table row on real pipes only: escaped \\| and pipes inside code
    spans stay part of the cell. A naive split turned `a \\| b` into extra columns,
    which collapsed every cell to a couple of characters."""
    row = line.strip()
    cells, cur, i, in_code = [], [], 0, False
    while i < len(row):
        ch = row[i]
        if ch == "\\" and i + 1 < len(row) and row[i + 1] == "|":
            cur.append("|")
            i += 2
            continue
        if ch == "`":
            in_code = not in_code
        elif ch == "|" and not in_code:
            cells.append("".join(cur))
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    cells.append("".join(cur))
    if cells and not cells[0].strip():
        cells.pop(0)
    if cells and not cells[-1].strip():
        cells.pop()
    return [c.strip() for c in cells]


INLINE_FENCE = re.compile(r"```([^`\n]{1,400}?)```")


def md(text) -> str:
    """Small markdown subset -> html: fences, tables, headings, lists, quotes,
    rules, bold/italic/strike/code/links. Input is raw text.

    `text` is typed loosely on purpose: a session row may carry a JSON object where a
    string was expected (a tool that logs structured output), and `(text or "").replace`
    raised AttributeError -> every page of that session returned 500 until the file was
    edited by hand. Coerce instead of trusting the transcript.
    """
    if text is None:
        text = ""
    elif not isinstance(text, str):
        try:
            text = json.dumps(text, ensure_ascii=False)
        except Exception:
            text = str(text)
    # normalise line endings: CRLF left a stray \r inside <li> and pre blocks
    raw = ANSI.sub("", (text or "").replace("\r\n", "\n").replace("\r", "\n"))
    # a single-line ```x``` is a code block, not three stray backticks
    raw = INLINE_FENCE.sub(lambda m: "```\n%s\n```" % m.group(1), raw)
    blocks = []
    pos = 0
    for m in FENCE.finditer(raw):
        blocks.append(("text", raw[pos:m.start()]))
        blocks.append(("code", m.group(1)))
        pos = m.end()
    blocks.append(("text", raw[pos:]))

    pieces = []

    def flush_para(buf):
        """Emit the paragraphs collected since the last block. The buffer is passed
        in, not closed over: a closure would be re-created per block, and reading a
        name that the enclosing loop rebinds is exactly what B023 warns about."""
        if buf:
            pieces.append('<div class="body">%s</div>' % "\n".join(inline(x) for x in buf))
            del buf[:]

    for kind, chunk in blocks:
        if kind == "code":
            pieces.append("<pre>%s</pre>" % html.escape(chunk.strip("\n"), quote=False))
            continue

        lines = chunk.split("\n")
        i = 0
        para = []
        while i < len(lines):
            line = lines[i]
            stripped = line.strip()

            # table: header row + |---| separator
            if stripped.startswith("|") and i + 1 < len(lines) and TABLE_SEP.match(lines[i + 1]):
                flush_para(para)
                start = i
                head = table_cells(line)
                i += 2
                rows = []
                while i < len(lines) and lines[i].strip().startswith("|"):
                    rows.append(table_cells(lines[i]))
                    i += 1
                ragged = any(len(r) != len(head) for r in rows) or not 1 <= len(head) <= 6
                if ragged:
                    # Not a real table: show the raw lines instead of a broken grid.
                    raw_block = "\n".join(lines[start:i])
                    pieces.append("<pre>%s</pre>" % html.escape(raw_block, quote=False))
                    continue
                buf = ["<table><thead><tr>"]
                buf += ["<th>%s</th>" % inline(c) for c in head]
                buf.append("</tr></thead><tbody>")
                for r in rows:
                    buf.append("<tr>" + "".join("<td>%s</td>" % inline(c) for c in r) + "</tr>")
                buf.append("</tbody></table>")
                pieces.append("".join(buf))
                continue

            m_head = HEAD.match(stripped)
            if m_head:
                flush_para(para)
                level = min(len(m_head.group(1)), 3)
                pieces.append("<h%d>%s</h%d>" % (level + 1, inline(m_head.group(2)), level + 1))
                i += 1
                continue

            if HR.match(stripped):
                flush_para(para)
                pieces.append("<hr>")
                i += 1
                continue

            if stripped.startswith(">"):
                flush_para(para)
                quote = []
                while i < len(lines) and lines[i].strip().startswith(">"):
                    quote.append(lines[i].strip()[1:].lstrip())
                    i += 1
                pieces.append("<blockquote>%s</blockquote>" % "<br>".join(inline(q) for q in quote))
                continue

            m_ul = ULI.match(line)
            m_ol = OLI.match(line)
            if m_ul or m_ol:
                flush_para(para)
                tag = "ul" if m_ul else "ol"
                items = []
                while i < len(lines):
                    mu = ULI.match(lines[i])
                    mo = OLI.match(lines[i])
                    if mu and tag == "ul":
                        items.append(mu.group(2))
                    elif mo and tag == "ol":
                        items.append(mo.group(2))
                    elif mu or mo:
                        break
                    else:
                        break
                    i += 1
                pieces.append("<%s>%s</%s>" % (tag, "".join("<li>%s</li>" % inline(x) for x in items), tag))
                continue

            if not stripped:
                flush_para(para)
                i += 1
                continue

            para.append(line)
            i += 1

        flush_para(para)

    return "".join(pieces) or '<div class="body"></div>'


def block_text(block: dict) -> tuple[str, str]:
    """Return (kind, text) for one content block."""
    t = block.get("type")
    if t == "text":
        # tool output is not always a string (a dict/number showed up in a
        # session once); md()/esc() only accept str, so coerce instead of 500ing
        # every page until the row scrolls out of the file
        return "text", as_text(block.get("text", ""))
    if t == "thinking":
        return "thinking", as_text(block.get("thinking") or block.get("text", ""))
    if t == "toolCall":
        name = block.get("name") or block.get("toolName") or "tool"
        args = block.get("arguments") or block.get("args") or block.get("input") or {}
        try:
            flat = json.dumps(args, ensure_ascii=False)
        except Exception:
            flat = str(args)
        return "toolcall", f"{name} {flat}"
    if t == "image":
        # build_row renders this itself (placeholder on e-ink, /img thumbnail on phone).
        # Returning the JSON fallback dumped the base64 into the page and digest.
        return "image", ""
    return t or "?", json.dumps(block, ensure_ascii=False)[:200]


def bg_logs(port: int, task_id: str, max_bytes: int = 12000):
    """Read the tail of a background task's output through the bridge (/bglog)."""
    if port <= 0 or not task_id:
        return None
    try:
        url = "http://127.0.0.1:%d/bglog?%s" % (  # noqa: S310 - loopback bridge url, built here
            port, urlencode({"id": task_id, "max": max_bytes}))
        req = urllib.request.Request(url, headers={"Cookie": "%s=%s" % (COOKIE, token()),  # noqa: S310 - loopback bridge url, built here
                                                    "User-Agent": "viewer"})
        with _bridge_opener().open(req, timeout=2.5) as resp:
            data = json.loads(resp.read())
    except Exception:
        return None
    if isinstance(data, dict) and data.get("ok") and isinstance(data.get("text"), str):
        return data["text"]
    return None


def bg_logs_page(text: str, back_url: str = "/", dark: bool = False,
                 kind: str = "other", lang: str = "") -> str:
    fg, bg = auth_colors(dark, kind)
    link = "#4da3ff" if dark else "#0066cc"
    return ('<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">'
            '<meta name="theme-color" content="%s"><title>%s</title>'
            '<style>body{margin:0;padding:14px;background:%s;color:%s;'
            'font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:%dpx}'
            'pre{white-space:pre-wrap;word-break:break-word;margin:10px 0 0 0}'
            'a{color:%s}</style></head><body>'
            '<div><a href="%s">%s</a></div><pre>%s</pre></body></html>'
            % (theme_color(dark, kind), esc(tr("bg_logs_title", lang)), bg, fg,
               14 if kind == "phone" else 16, link, esc(back_url),
               esc(tr("back", lang)), esc(text)))


def bg_html(state, sid: str = "", caps: str = "full", lang: str = "") -> str:
    """Phone background-task panel from bridge /state.bg (pi-background-tasks events).

    Running tasks first with a dot-matrix mark + live elapsed (5 s bucket, same as
    workflow cards, so polling stays on the same:true path), then recent terminal
    tasks; 日志 links to /bglog, 停止 posts /act/bgkill (full networks only).
    """
    if caps not in ("full", "readonly") or not isinstance(state, dict):
        return ""
    raw = state.get("bg")
    if not isinstance(raw, list) or not raw:
        return ""
    tasks = []
    for t in raw:
        if not isinstance(t, dict):
            continue
        ident = str(t.get("id") or "").strip()
        if not ident:
            continue
        tasks.append({
            "id": ident,
            "name": str(t.get("name") or "").strip(),
            "status": str(t.get("status") or ""),
            "startTime": _num_int(t.get("startTime")),
            "endTime": _num_int(t.get("endTime")),
            "error": str(t.get("error") or "").strip(),
        })
    if not tasks:
        return ""

    def _sort_key(t):
        active = t["status"] == "running"
        ts = t["startTime"] if active else (t["endTime"] or t["startTime"])
        return (0 if active else 1, -ts)

    tasks.sort(key=_sort_key)
    shown, hidden = tasks[:6], max(0, len(tasks) - 6)
    active_n = sum(1 for t in tasks if t["status"] == "running")
    now_ms = int(time.time() * 1000)
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    rows_html = []
    for t in shown:
        active = t["status"] == "running"
        if active:
            mark = '<span class="wf-dots"></span>'
            dur = max(0, now_ms - t["startTime"]) if t["startTime"] else 0
            dur = (dur // _WF_TICK_MS) * _WF_TICK_MS
            cls = "bgtask run"
        else:
            mark = {"completed": "\u2713", "failed": "\u2717", "killed": "\u25a0"}.get(t["status"], "?")
            dur = max(0, t["endTime"] - t["startTime"]) if t["endTime"] and t["startTime"] else 0
            cls = "bgtask " + ("done" if t["status"] == "completed"
                               else "fail" if t["status"] == "failed" else "kill")
        dur_txt = (" \u00b7 " + _wf_elapsed(dur)) if dur > 0 else ""
        line = ('%s <b>%s</b> <span class="dim">(%s)</span><span class="dim">%s</span>'
                % (mark, esc(t["name"] or t["id"]), esc(t["id"]), esc(dur_txt)))
        err = ('<div class="bgerr">%s</div>' % esc(t["error"])) if t["error"] else ""
        log_q = urlencode([("s", sid), ("id", t["id"])] if sid else [("id", t["id"])])
        acts = ['<a class="bgsmall" href="/bglog?%s">%s</a>'
                % (esc(log_q), esc(tr("bg_logs_btn", lang)))]
        if active and caps == "full":
            acts.append('<form method="POST" action="/act/bgkill%s">'
                        '<input type="hidden" name="id" value="%s">'
                        '<button class="bgsmall" type="submit">%s</button></form>'
                        % (suffix, esc(t["id"]), esc(tr("bg_kill_btn", lang))))
        rows_html.append('<div class="%s"><div class="bgline">%s</div>%s'
                         '<div class="bgacts">%s</div></div>'
                         % (cls, line, err, "".join(acts)))
    if hidden > 0:
        rows_html.append('<div class="bgtask"><div class="bgline dim">%s</div></div>'
                         % esc(tr("more_bg", lang, hidden)))
    head = tr("bg_panel_head", lang, active_n, len(tasks))
    return ('<div class="msg workflow bgpanel"><span class="role tool">%s</span>'
            '<div class="bglist"><div class="bgphead">%s</div>%s</div></div>'
            % (esc(tr("bg_role", lang)), esc(head), "".join(rows_html)))


_SUB_STATUS_CACHE: dict = {}
_SUB_ACTIVE_STATES = {"queued", "running", "starting", "pending", "blocked"}


def _cached_json(path: Path, cache: dict):
    try:
        st = path.stat()
    except Exception:
        return None
    key = (st.st_mtime, st.st_size)
    hit = cache.get(str(path))
    if hit is not None and hit[0] == key:
        return hit[1]
    try:
        data = json.loads(path.read_text())
    except Exception:
        return None
    if len(cache) > 128:
        cache.clear()
    cache[str(path)] = (key, data)
    return data


_SUBAGENT_DIRS_CACHE: dict = {"at": 0.0, "key": None, "dirs": []}
_SUBAGENT_DIRS_TTL = 15.0
_SUBAGENT_DIRS_EMPTY_TTL = 2.0
_SUBAGENT_DIRS_LOCK = threading.Lock()


def _subagent_temp_dirs() -> list:
    """Directories that CONTAIN run subdirs (`.../async-subagent-runs`), not the
    temp scope root. pi-subagents uses `$TMPDIR/pi-subagents-uid-<uid>/async-subagent-runs`
    on POSIX (or `PI_SUBAGENTS_TEMP_ROOT/async-subagent-runs`); cache the resolved
    list briefly to avoid scanning a huge $TMPDIR on every snapshot/SSE poll."""
    env = (os.environ.get("PI_SUBAGENTS_TEMP_ROOT") or "").strip()
    try:
        base = Path(tempfile.gettempdir())
        base_key = str(base)
    except Exception:
        base = None
        base_key = ""
    cache_key = (env, base_key)
    now = time.monotonic()
    with _SUBAGENT_DIRS_LOCK:
        cache = _SUBAGENT_DIRS_CACHE
        ttl = _SUBAGENT_DIRS_TTL if cache.get("dirs") else _SUBAGENT_DIRS_EMPTY_TTL
        if cache.get("key") == cache_key and now - float(cache.get("at") or 0) < ttl:
            return list(cache.get("dirs") or [])
    dirs = []
    if env:
        dirs.append(Path(env) / "async-subagent-runs")
    if base is not None:
        try:
            uid = os.getuid() if hasattr(os, "getuid") else None
            if uid is not None:
                dirs.append(base / ("pi-subagents-uid-%d" % uid) / "async-subagent-runs")
            else:
                dirs.extend(p / "async-subagent-runs" for p in base.glob("pi-subagents-*"))
        except Exception:
            pass
    seen, out = set(), []
    for d in dirs:
        try:
            key = str(d)
            if key in seen or not d.is_dir():
                continue
            seen.add(key)
            out.append(d)
        except Exception:
            pass
    with _SUBAGENT_DIRS_LOCK:
        _SUBAGENT_DIRS_CACHE.update({"at": now, "key": cache_key, "dirs": out})
    return list(out)


def _subagent_state_style(state: str) -> tuple:
    st = state.lower()
    glyph = {"running": None, "complete": "\u2713", "completed": "\u2713",
             "failed": "\u2717", "stopped": "\u25a0", "paused": "\u2016"}.get(st, "\u00b7")
    if st in ("complete", "completed"):
        cls = "done"
    elif st == "failed":
        cls = "fail"
    elif st in ("stopped", "paused", "blocked"):
        cls = "kill"
    else:
        cls = ""
    return glyph, cls


def _subagent_task(step: dict, agent: str) -> str:
    """Lane/task label without repeating the agent name shown on the row title."""
    label = str(step.get("label") or "").strip()
    if label:
        return label
    session_name = str(step.get("sessionName") or "").strip()
    if session_name:
        prefix = agent + ":"
        if agent and session_name.lower().startswith(prefix.lower()):
            session_name = session_name[len(prefix):].strip()
        if session_name and session_name != agent:
            return session_name
    description = str(step.get("description") or "").strip()
    if description and description != "[prompt redacted]":
        return description
    return ""


def _subagent_workflow_relation(data: dict, now_ms: int) -> str:
    """Infer a workflow's branch relation from its resource/trace/step intervals."""
    wf = data.get("workflow") if isinstance(data.get("workflow"), dict) else {}
    resource = wf.get("resource") if isinstance(wf.get("resource"), dict) else {}
    name = str(resource.get("name") or "").strip().lower()
    if name == "parallel":
        return "parallel"
    if name in ("serial", "chain"):
        return "serial"
    steps = data.get("steps") if isinstance(data.get("steps"), list) else []
    intervals = []
    for step in steps:
        if not isinstance(step, dict):
            continue
        started = _num_int(step.get("startedAt"))
        if started <= 0:
            continue
        duration = _num_int(step.get("durationMs"))
        if duration > 0:
            end = started + duration
        else:
            status = str(step.get("status") or step.get("state") or "").lower()
            end = now_ms if status in ("running", "queued", "pending", "started", "") else started
        intervals.append((started, max(started, end)))
    if len(intervals) <= 1:
        return ""
    intervals.sort()
    groups = []
    current_end = intervals[0][1]
    current_size = 1
    for started, end in intervals[1:]:
        if started < current_end:
            current_size += 1
            current_end = max(current_end, end)
        else:
            groups.append(current_size)
            current_size = 1
            current_end = end
    groups.append(current_size)
    has_parallel = any(size > 1 for size in groups)
    if not has_parallel:
        return "serial"
    return "mixed" if len(groups) > 1 else "parallel"


def _subagent_run_item(data: dict, now_ms: int):
    try:
        state = str(data.get("state") or "").strip()
        if not state:
            return None
        active = state in _SUB_ACTIVE_STATES
        started = _num_int(data.get("startedAt"))
        ended = _num_int(data.get("endedAt"))
        last_update = _num_int(data.get("lastUpdate")) or started
        # retention may leave old files around: active only when recent enough, terminal
        # only for the last 30 minutes, so an old completed run does not linger forever.
        if active:
            if last_update and now_ms - last_update > 24 * 3600 * 1000:
                return None
        elif last_update and now_ms - last_update > 30 * 60 * 1000:
            return None
        steps = data.get("steps") if isinstance(data.get("steps"), list) else []
        cur = _num_int(data.get("currentStep"))
        if cur < 0 or cur >= len(steps):
            cur = 0
        step = steps[cur] if steps and isinstance(steps[cur], dict) else {}
        agent = str(step.get("agent") or data.get("agent") or data.get("mode") or "subagent")
        task = _subagent_task(step, agent)
        last_tool = ""
        tools = step.get("recentTools")
        if isinstance(tools, list) and tools and isinstance(tools[-1], dict):
            t = tools[-1]
            last_tool = ("%s %s" % (str(t.get("tool") or ""), str(t.get("args") or ""))).strip()[:80]
        tot = data.get("totalTokens") if isinstance(data.get("totalTokens"), dict) else {}
        cost_raw = data.get("totalCost") if isinstance(data.get("totalCost"), dict) else {}
        step_count = _num_int(data.get("chainStepCount")) or len(steps) or 1
        if active:
            dur = max(0, now_ms - started) if started else 0
            dur = (dur // _WF_TICK_MS) * _WF_TICK_MS
        else:
            dur = max(0, ended - started) if (ended and started) else 0
        return {
            "active": active, "state": state, "agent": agent, "task": task,
            "lastTool": last_tool, "tokens": _num_int(tot.get("total")),
            "cost": _num_float(cost_raw.get("costUsd")),
            "turns": _num_int(data.get("turnCount")), "tools": _num_int(data.get("toolCount")),
            "step": cur + 1, "stepCount": step_count,
            "startTime": started, "endTime": ended, "ms": dur,
        }
    except Exception:
        return None


def subagent_runs(path: Path | None) -> list:
    """Active/recent pi-subagents async runs whose parent session is this file.

    pi-subagents mirrors background/async children into
    $TMPDIR/pi-subagents-<scope>/async-subagent-runs/<runId>/status.json with
    `sessionId` = the parent session JSONL path. Workflow parents are not rendered as
    rows themselves; their relation (parallel/serial/mixed) is attached to child rows
    so one workflow gets one group header and its children stay deduplicated.
    """
    if path is None:
        return []
    try:
        target = os.path.realpath(str(path))
    except Exception:
        target = str(path)
    now_ms = int(time.time() * 1000)
    matched = []
    for root in _subagent_temp_dirs():
        try:
            run_dirs = list(root.iterdir())
        except Exception:
            continue
        for rd in run_dirs:
            if not rd.is_dir() or rd.name.startswith("."):
                continue
            data = _cached_json(rd / "status.json", _SUB_STATUS_CACHE)
            if not isinstance(data, dict):
                continue
            sid = str(data.get("sessionId") or "")
            if not sid:
                continue
            try:
                if os.path.realpath(sid) != target:
                    continue
            except Exception:
                continue
            matched.append((rd.name, data))
    workflows = {}
    for name, data in matched:
        if str(data.get("mode") or "").strip().lower() != "workflow":
            continue
        wid = str(data.get("runId") or name)
        workflows[wid] = _subagent_workflow_relation(data, now_ms)
    out = []
    for name, data in matched:
        if str(data.get("mode") or "").strip().lower() == "workflow":
            continue
        item = _subagent_run_item(data, now_ms)
        if not item:
            continue
        item["id"] = str(data.get("runId") or name).strip()
        parent_id = str(data.get("parentWorkflowRunId") or "").strip()
        if parent_id:
            item["workflowId"] = parent_id
            relation = workflows.get(parent_id, "")
            if relation:
                item["workflowRelation"] = relation
        out.append(item)
    out.sort(key=lambda r: (0 if r["active"] else 1, -(r["endTime"] or r["startTime"] or 0)))
    return out


def subagent_run_detail(path: Path | None, run_id: str):
    """Resolve one async subagent run by id for clicking into its live transcript.

    Only runs whose status.json belongs to this parent session are returned; the
    run id is matched as a single directory name under the temp run roots.
    """
    if path is None:
        return None
    run_id = str(run_id or "").strip()
    if not run_id or run_id != os.path.basename(run_id) or run_id in (".", ".."):
        return None
    try:
        target = os.path.realpath(str(path))
    except Exception:
        target = str(path)
    now_ms = int(time.time() * 1000)
    for root in _subagent_temp_dirs():
        rd = root / run_id
        try:
            if not rd.is_dir():
                continue
        except Exception:
            continue
        data = _cached_json(rd / "status.json", _SUB_STATUS_CACHE)
        if not isinstance(data, dict):
            continue
        sid = str(data.get("sessionId") or "")
        if not sid:
            continue
        try:
            if os.path.realpath(sid) != target:
                continue
        except Exception:
            continue
        item = _subagent_run_item(data, now_ms)
        if not item:
            continue
        item["id"] = str(data.get("runId") or run_id).strip()
        parent_id = str(data.get("parentWorkflowRunId") or "").strip()
        if parent_id:
            item["workflowId"] = parent_id
            if parent_id == os.path.basename(parent_id) and parent_id not in (".", ".."):
                wf_data = _cached_json(root / parent_id / "status.json", _SUB_STATUS_CACHE)
                if isinstance(wf_data, dict):
                    relation = _subagent_workflow_relation(wf_data, now_ms)
                    if relation:
                        item["workflowRelation"] = relation
        steps = data.get("steps") if isinstance(data.get("steps"), list) else []
        cur = _num_int(data.get("currentStep"))
        if cur < 0 or cur >= len(steps):
            cur = 0
        step = steps[cur] if steps and isinstance(steps[cur], dict) else {}
        session_file = str(step.get("sessionFile") or "").strip()
        if not session_file:
            session_file = str(step.get("transcriptPath") or "").strip()
        if not session_file:
            session_file = str(data.get("sessionFile") or "").strip()
        if session_file:
            try:
                # Never serve the parent/main transcript as a subagent detail: some
                # older/partial status files may carry the parent session path in
                # top-level sessionFile. Only the child run transcript is valid here.
                if os.path.realpath(session_file) == target:
                    session_file = ""
            except Exception:
                session_file = ""
        return {"run": item, "sessionFile": session_file}
    return None


def subagents_html(runs: list, lang: str = "") -> str:
    if not runs:
        return ""
    shown, hidden = runs[:6], max(0, len(runs) - 6)
    active_n = sum(1 for r in runs if r["active"])
    groups = []
    by_workflow = {}
    for r in shown:
        wid = str(r.get("workflowId") or "").strip()
        if wid:
            if wid in by_workflow:
                groups[by_workflow[wid]]["runs"].append(r)
            else:
                by_workflow[wid] = len(groups)
                groups.append({"workflowId": wid,
                               "relation": str(r.get("workflowRelation") or ""),
                               "runs": [r]})
        else:
            groups.append({"workflowId": "", "relation": "", "runs": [r]})

    def run_row(r):
        glyph, cls_stat = _subagent_state_style(r["state"])
        mark = '<span class="wf-dots"></span>' if r["active"] else glyph
        cls = "bgtask run" if r["active"] else ("bgtask " + (cls_stat or "run"))
        bits = []
        if r["task"]:
            bits.append(r["task"][:80])
        if r["stepCount"] > 1:
            bits.append("step %d/%d" % (r["step"], r["stepCount"]))
        if r["tokens"]:
            bits.append(_wf_tokens(r["tokens"]))
        if r["cost"]:
            bits.append(_wf_cost(r["cost"]))
        if r["ms"]:
            bits.append(_wf_elapsed(r["ms"]))
        if r["turns"] or r["tools"]:
            bits.append("turns %d/ tools %d" % (r["turns"], r["tools"]))
        line2 = ('<div class="bg-row dim">%s</div>' % esc(" \u00b7 ".join(bits))) if bits else ""
        tool = ('<div class="bg-row dim">\u21b3 %s</div>' % esc(r["lastTool"])) if r["lastTool"] else ""
        return ('<div class="%s"><div class="bgline">%s <b>%s</b> <span class="dim">%s</span></div>%s%s</div>'
                % (cls, mark, esc(r["agent"]), esc(r["state"]), line2, tool))

    rows = []
    for group in groups:
        if group["workflowId"]:
            rel = group["relation"].lower()
            if rel not in ("parallel", "serial", "mixed"):
                rel = "unknown"
            label = tr("subagents_relation_" + rel, lang)
            rows.append('<div class="bg-row dim"><b>%s</b></div>'
                        % esc(tr("subagents_group", lang, label, len(group["runs"]))))
        for r in group["runs"]:
            rows.append(run_row(r))
    if hidden > 0:
        rows.append('<div class="bgtask"><div class="bgline dim">%s</div></div>'
                    % esc(tr("more_bg", lang, hidden)))
    head = tr("subagents_head", lang, active_n, len(runs))
    return ('<div class="msg workflow bgcard subagents-card">'
            '<span class="role tool">%s</span><div class="bglist"><div class="bgphead">%s</div>%s</div></div>'
            % (esc(tr("subagents_role", lang)), esc(head), "".join(rows)))


def subagent_notify_html(row: dict, lang: str = "", device: str = "phone") -> str:
    """`subagent-notify` custom_message from pi-subagents.

    details.runs carries the structured outcome; content is the markdown notification.
    Phone: structured card (even for display:false successful completions, where TUI
    stays quiet, since the phone has no FleetView/OSC). E-ink: one summary line only
    for display:true (failed/paused/detached), display:false stays hidden like TUI.
    """
    details = row.get("details") if isinstance(row.get("details"), dict) else {}
    raw_runs = details.get("runs") if isinstance(details.get("runs"), list) else []
    runs = []
    for r in raw_runs:
        if not isinstance(r, dict):
            continue
        runs.append({
            "agent": str(r.get("agent") or "subagent"),
            "state": str(r.get("status") or "completed"),
            "ms": _num_int(r.get("durationMs")),
        })
    display = row.get("display") is not False
    content = as_text(row.get("content") or "").strip()
    if device != "phone":
        if not display:
            return ""
        first = _one_line(content or "subagents", 180)
        return ('<div class="msg"><span class="role tool">%s</span>'
                '<div class="body mono">%s</div></div>'
                % (esc(tr("subagents_role", lang)), esc(first)))
    if not runs and not content:
        return ""
    bits = []
    for r in runs:
        glyph, cls_stat = _subagent_state_style(r["state"])
        bits.append('<div class="bgline"><span class="bg-stat %s">%s</span> <b>%s</b> '
                    '<span class="dim">%s%s</span></div>'
                    % (esc(cls_stat), glyph, esc(r["agent"]), esc(r["state"]),
                       (" \u00b7 " + _wf_elapsed(r["ms"])) if r["ms"] else ""))
    if not bits and content:
        bits.append('<div class="bgline"><b>%s</b></div>' % esc(_one_line(content, 180)))
    if display and content:
        bits.append('<div class="bg-row dim">%s</div>' % esc(clip(content, 900)))
    return ('<div class="msg workflow bgcard subagents-card">'
            '<span class="role tool">%s</span><div class="bg">%s</div></div>'
            % (esc(tr("subagents_role", lang)), "".join(bits)))


def custom_message_html(row: dict, lang: str = "") -> str:
    """A visible extension message (session entry type custom_message, display:true).

    pi-background-tasks reports finished/killed jobs as customType
    background-task-notification with a task snapshot in `details`; TUI renders it via
    registerMessageRenderer, the viewer used to drop the entry entirely. Phone gets a
    small card (status, name, exit/duration, output path, error); e-ink keeps the old
    transcript.
    """
    ct = str(row.get("customType") or "")
    if ct == "background-task-notification":
        d = row.get("details") if isinstance(row.get("details"), dict) else {}
        status = str(d.get("status") or "completed")
        glyph = {"completed": "\u2713", "failed": "\u2717", "killed": "\u25a0"}.get(status, "\u25b7")
        cls = {"completed": "done", "failed": "fail", "killed": "kill"}.get(status, "")
        name = str(d.get("name") or "")
        ident = str(d.get("id") or "")
        meta = []
        if d.get("exitCode") is not None:
            meta.append("exit %s" % d.get("exitCode"))
        try:
            st, en = int(d.get("startTime") or 0), int(d.get("endTime") or 0)
            if st > 0 and en >= st:
                meta.append(_wf_elapsed(en - st))
        except Exception:
            pass
        out = str(d.get("outputPath") or "")
        if out:
            meta.append(out)
        bits = ['<div class="bg-head"><span class="bg-stat %s">%s %s</span> %s%s</div>'
                % (esc(cls), glyph, esc(status), esc(name),
                   (" " + esc("(%s)" % ident)) if ident else "")]
        if meta:
            bits.append('<div class="bg-row dim">%s</div>' % esc(" \u00b7 ".join(meta)))
        cmd = str(d.get("command") or "")
        if cmd:
            bits.append('<div class="bg-row dim">%s</div>'
                        % esc(cmd[:240] + ("\u2026" if len(cmd) > 240 else "")))
        err = str(d.get("error") or "")
        if err:
            bits.append('<div class="bg-row err">%s</div>' % esc(err[:400]))
        return ('<div class="msg workflow bgcard"><span class="role tool">%s</span>'
                '<div class="bg">%s</div></div>' % (esc(tr("bg_role", lang)), "".join(bits)))
    raw_content = row.get("content")
    if isinstance(raw_content, list):
        pieces = []
        for b in raw_content:
            if isinstance(b, dict):
                kind, text = block_text(b)
                if kind == "text" and text.strip():
                    pieces.append(text)
                elif kind == "image":
                    pieces.append(tr("photo_tag", lang))
            elif isinstance(b, str) and b.strip():
                pieces.append(b)
        content = "\n".join(pieces).strip()
    else:
        content = as_text(raw_content or "").strip()
    if not content:
        return ""
    return ('<div class="msg workflow"><span class="role tool">%s</span>'
            '<div class="body">%s</div></div>'
            % (esc(tr("note_role", lang)), esc(clip(content, 1200))))


def clip(text: str, limit: int) -> str:
    if limit and len(text) > limit:
        return text[:limit] + "\n... [%d chars clipped]" % (len(text) - limit)
    return text


def as_text(value) -> str:
    """A session row can carry a non-string where text is expected (a tool that
    returned a JSON object): render it as JSON instead of crashing the page."""
    if isinstance(value, str):
        return value
    if not value:
        return ""
    try:
        return json.dumps(value, ensure_ascii=False)
    except Exception:
        return str(value)


ROWS_CACHE: dict = {}          # (path, mtime_ns, size) -> (rows, totals, file_size)
ROWS_STAMPS: dict = {}         # path -> (mtime_ns, size) actually used for the cached rows
_ROWS_META: dict = {}          # path -> {dev, ino, offset, ends_newline} for append-only reuse
_ROWS_CACHE_MAX_ENTRIES = 6
_ROWS_CACHE_MAX_BYTES = 256 * 1024 * 1024
_ROWS_CACHE_BYTES = 0
_ROWS_CACHE_LOCK = threading.Lock()
ROW_HTML = {}                 # (path, row id, timestamp, flags) -> (key, html) or False


def clear_rows_cache() -> None:
    global _ROWS_CACHE_BYTES
    with _ROWS_CACHE_LOCK:
        ROWS_CACHE.clear()
        ROWS_STAMPS.clear()
        _ROWS_META.clear()
        _ROWS_CACHE_BYTES = 0


def load_rows(path: Path):
    """Parsed rows + usage totals, bounded LRU cached by (path, mtime_ns, size).

    Session files are append-only; a busy 90MB session costs ~0.2s to parse. The
    previous single-slot cache thrashed whenever two sessions or /messages and
    /snapshot alternated; keep a few entries under a total source-byte budget.
    """
    global _ROWS_CACHE_BYTES
    try:
        st = path.stat()
    except Exception:
        return [], usage_totals([])
    key = (str(path), st.st_mtime_ns, st.st_size)
    with _ROWS_CACHE_LOCK:
        hit = ROWS_CACHE.get(key)
        if hit is not None:
            ROWS_CACHE.pop(key)
            ROWS_CACHE[key] = hit
            ROWS_STAMPS[str(path)] = (st.st_mtime_ns, st.st_size)
            return hit[0], hit[1]
    spath = str(path)
    existing = None
    meta_prev = None
    with _ROWS_CACHE_LOCK:
        for old_key in reversed(list(ROWS_CACHE.keys())):
            if old_key[0] == spath:
                existing = ROWS_CACHE[old_key]
                meta_prev = _ROWS_META.get(spath)
                break
    rows = []
    totals = None
    offset = 0
    ends_newline = False
    reused = False
    if (existing is not None and meta_prev is not None
            and meta_prev.get("dev") == st.st_dev
            and meta_prev.get("ino") == st.st_ino
            and meta_prev.get("ends_newline")
            and int(meta_prev.get("offset") or 0) > 0
            and st.st_size >= int(meta_prev.get("offset") or 0)):
        base_offset = int(meta_prev["offset"])
        tail_prev = meta_prev.get("tail") or b""
        tail_ok = False
        try:
            with path.open("rb") as fh:
                if tail_prev:
                    fh.seek(base_offset - len(tail_prev))
                    tail_ok = fh.read(len(tail_prev)) == tail_prev
                else:
                    tail_ok = True
                if tail_ok and st.st_size > base_offset:
                    fh.seek(base_offset)
                    chunk = fh.read()
                else:
                    chunk = b""
        except OSError:
            tail_ok = False
            chunk = b""
        if tail_ok and st.st_size == base_offset:
            # File reverted to the already-parsed prefix (e.g. trailing partial line
            # removed); reuse without reading.
            rows = list(existing[0])
            totals = dict(existing[1])
            offset = base_offset
            ends_newline = True
            reused = True
        elif tail_ok and st.st_size > base_offset:
            cut = chunk.rfind(b"\n")
            if cut >= 0:
                complete = chunk[:cut + 1]
                added = []
                for line in complete.decode("utf-8", "replace").splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        row = json.loads(line)
                    except Exception:
                        continue
                    if isinstance(row, dict):
                        added.append(row)
                rows = list(existing[0]) + added
                totals = dict(existing[1])
                extra = usage_totals(added)
                for k, v in extra.items():
                    totals[k] = totals.get(k, 0) + v
                offset = base_offset + len(complete)
                ends_newline = True
                reused = True
    if not reused:
        rows = []
        with path.open("rb") as fh:
            raw_bytes = fh.read()
        raw_text = raw_bytes.decode("utf-8", "replace")
        for line in raw_text.splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                row = json.loads(line)
            except Exception:
                continue
            if isinstance(row, dict):
                rows.append(row)
        totals = usage_totals(rows)
        offset = len(raw_bytes)
        ends_newline = raw_bytes.endswith(b"\n")
        tail_bytes = raw_bytes[-256:]
    if reused:
        if st.st_size > base_offset and tail_ok:
            tail_bytes = (tail_prev + complete)[-256:]
        else:
            tail_bytes = tail_prev
    size = int(st.st_size)
    with _ROWS_CACHE_LOCK:
        old = ROWS_CACHE.pop(key, None)
        if old is not None:
            _ROWS_CACHE_BYTES -= int(old[2])
        for old_key in [k for k in ROWS_CACHE if k[0] == spath]:
            _old_rows, _old_totals, old_size = ROWS_CACHE.pop(old_key)
            _ROWS_CACHE_BYTES -= int(old_size)
        ROWS_CACHE[key] = (rows, totals, size)
        ROWS_STAMPS[spath] = (st.st_mtime_ns, st.st_size)
        _ROWS_META[spath] = {"dev": st.st_dev, "ino": st.st_ino,
                             "offset": offset, "ends_newline": ends_newline,
                             "tail": tail_bytes}
        _ROWS_CACHE_BYTES += size
        while len(ROWS_CACHE) > 1 and (
            len(ROWS_CACHE) > _ROWS_CACHE_MAX_ENTRIES
            or _ROWS_CACHE_BYTES > _ROWS_CACHE_MAX_BYTES
        ):
            victim = next(iter(ROWS_CACHE))
            if victim == key:
                break
            _rows_v, _totals_v, size_v = ROWS_CACHE.pop(victim)
            _ROWS_CACHE_BYTES -= int(size_v)
            _ROWS_META.pop(victim[0], None)
    return rows, totals


_IMG_TYPES = {"image/jpeg", "image/png", "image/webp", "image/gif"}
_IMG_CACHE: dict = {}
_IMG_LOCK = threading.Lock()
_IMG_CACHE_MAX_BYTES = 32 * 1024 * 1024   # bound decoded bytes held in memory
_IMG_MAX_B64 = 8_000_000                  # session blocks larger than this are not served



def active_branch_rows(rows: list):
    """(active_rows, branching_meta) for a Pi v2/v3 session tree.

    Entries with `id`/`parentId` form a tree: the active branch walks from the last
    appended entry (the leaf) to the root; linear/legacy files without `parentId`
    return every row. Rows without an `id` attach to the preceding entry so migration
    or metadata rows are not silently dropped. Shared by the e-ink/Web page and
    `/api/v1` so every client shows the same active branch.
    """
    default_meta = {"count": 1, "points": [], "summaries": 0}
    has_tree = any(isinstance(row, dict) and "parentId" in row for row in rows)
    if not has_tree:
        return rows, default_meta
    items = []
    prev = ""
    for idx, row in enumerate(rows):
        if not isinstance(row, dict) or row.get("type") == "session":
            continue
        rid = as_text(row.get("id") or "")
        if rid:
            items.append((rid, row))
            prev = rid
            continue
        rid = "row-%d" % idx
        attached = dict(row)
        if prev:
            attached["parentId"] = prev
        items.append((rid, attached))
        prev = rid
    if not items:
        return rows, default_meta
    by_id = dict(items)
    order = [rid for rid, _ in items]
    children: dict = {}
    for rid, row in items:
        pid = row.get("parentId")
        pid_text = as_text(pid) if pid is not None else ""
        if pid_text:
            children.setdefault(pid_text, []).append(rid)
    chain = []
    seen = set()
    cur = order[-1]
    while cur and cur in by_id and cur not in seen:
        seen.add(cur)
        chain.append(by_id[cur])
        pid = by_id[cur].get("parentId")
        cur = as_text(pid) if pid is not None else ""
    chain.reverse()
    if not chain:
        return rows, default_meta
    # Defensive: a single-root tree whose root is a compaction (or no fork at all)
    # is a linear history with an unusual parent link, not a real branch.
    if (not any(len(kids) > 1 for kids in children.values())
            and as_text(chain[0].get("type") or "") == "compaction"):
        return rows, default_meta
    leaves = [rid for rid in order if not children.get(rid)]
    active_ids = {as_text(row.get("id") or "") for row in chain}
    points = [rid for rid in order if rid in active_ids and len(children.get(rid, [])) > 1]
    summaries = sum(1 for row in chain if as_text(row.get("type") or "") == "branch_summary")
    meta = {"count": max(1, len(leaves)), "points": points, "summaries": summaries}
    return chain, meta


def image_html_for_block(block: dict, block_index: int, row: dict, sid: str,
                         device: str, lang: str) -> str:
    """One ImageContent block -> phone thumbnail (/img) or e-ink placeholder."""
    data = block.get("data")
    if not isinstance(data, str) or not data:
        return ""
    mime = as_text(block.get("mimeType") or block.get("mime_type") or "image/jpeg")
    kb = max(1, (len(data) * 3 // 4 + 1023) // 1024)
    desc = "%s %s %dKB" % (tr("photo_tag", lang), mime, kb)
    # /img refuses non-whitelisted mime / oversized blocks with 404; do not emit an
    # <img> that can only show a broken-image icon - keep the placeholder instead.
    if mime.lower() not in _IMG_TYPES or len(data) > _IMG_MAX_B64:
        return '<div class="body dim">%s</div>' % esc(desc)
    if device == "phone" and sid and row.get("id"):
        src = "/img?s=%s&e=%s&b=%d" % (quote(sid, safe=""),
                                       quote(str(row.get("id")), safe=""), block_index)
        return ('<div class="body"><a href="%s" target="_blank" rel="noopener">'
                '<img class="upimg" src="%s" alt="%s"></a>'
                '<div class="upimgcap">%s</div></div>'
                % (esc(src), esc(src), esc(desc), esc(desc)))
    return '<div class="body dim">%s</div>' % esc(desc)


def image_bytes_for(path: Path | None, entry_id: str, block_index: int):
    """(bytes, mime) for one ImageContent block in the session file, or None.

    The session JSONL holds every image as base64; the page must not inline that
    (a single phone upload is ~600 KB of base64 - it would land in /data every
    poll that repaints the row). The transcript carries an <img src="/img?...">
    and this serves the decoded bytes, cached by (file, mtime, size, entry, block).
    """
    if path is None or not entry_id or block_index < 0:
        return None
    try:
        st = path.stat()
    except Exception:
        return None
    key = (str(path), st.st_mtime, st.st_size, entry_id, block_index)
    with _IMG_LOCK:
        hit = _IMG_CACHE.get(key)
    if hit is not None:
        return hit
    rows, _tot = load_rows(path)
    target = None
    for row in rows:
        if isinstance(row, dict) and str(row.get("id") or "") == entry_id:
            target = row
            break
    if target is None:
        return None
    mm = target.get("message") if isinstance(target.get("message"), dict) else None
    content = mm.get("content") if isinstance(mm, dict) else None
    if not isinstance(content, list) or block_index >= len(content):
        return None
    block = content[block_index]
    if not isinstance(block, dict) or block.get("type") != "image":
        return None
    data = block.get("data")
    if not isinstance(data, str) or not data or len(data) > _IMG_MAX_B64:
        return None
    mime = as_text(block.get("mimeType") or block.get("mime_type") or "").lower()
    if mime not in _IMG_TYPES:
        return None
    try:
        raw = base64.b64decode(data, validate=True)
    except Exception:
        return None
    with _IMG_LOCK:
        _IMG_CACHE[key] = (raw, mime)
        total = sum(len(v[0]) for v in _IMG_CACHE.values())
        while total > _IMG_CACHE_MAX_BYTES and len(_IMG_CACHE) > 1:
            oldest = next(iter(_IMG_CACHE))
            if oldest == key:
                break
            total -= len(_IMG_CACHE.pop(oldest)[0])
    return raw, mime


def row_html(path_key: str, row: dict, index: int, show_thinking: bool, show_tools: bool, version=(),
             lang: str = "", sid: str = "", device: str = "other"):
    """(key, html) for one row, or False when the row renders nothing.

    Cached per row: rows are append-only, so only the tail is new on each poll. The
    (mtime, size) of the file is part of the key, otherwise a file rewritten in
    place keeps serving the HTML of its previous content, digest included.
    """
    # the index is part of the key: rows without an id would otherwise collide
    ck = (path_key, version, row.get("id") or index, row.get("timestamp"), show_thinking, show_tools,
          lang, sid, device)
    if ck in ROW_HTML:
        return ROW_HTML[ck]
    if len(ROW_HTML) > 20000:
        ROW_HTML.clear()  # one long-lived viewer across many sessions
    res = build_row(row, index, show_thinking, show_tools, lang, sid, device)
    ROW_HTML[ck] = res
    return res


def build_row(row: dict, index: int, show_thinking: bool, show_tools: bool, lang: str = "",
              sid: str = "", device: str = "other"):
    if row.get("type") in ("compaction", "branch_summary"):
        # raw history stays in the file after /compact, so mark the boundary:
        # without this the page silently keeps showing pre-compaction messages
        before = row.get("tokensBefore")
        note = tr("branch_summary" if row.get("type") == "branch_summary" else "compacted", lang)
        if row.get("type") == "compaction" and isinstance(before, int) and before > 0:
            note += tr("compacted_before", lang, human(before))
        return ("cmp-" + str(row.get("id") or index),
                '<div class="msg mono dim">\u2014 %s \u2014</div>' % note)
    if row.get("type") == "custom_message":
        # extension-injected messages (background-task-notification, ...); display:false
        # was model-only context. Phone gets the card, e-ink keeps its old transcript.
        if str(row.get("customType") or "") == "subagent-notify":
            html = subagent_notify_html(row, lang, device)
            if not html:
                return False
            return (str(row.get("id") or index), html)
        if device != "phone" or row.get("display") is False:
            return False
        html = custom_message_html(row, lang)
        if not html:
            return False
        return (str(row.get("id") or index), html)
    if row.get("type") != "message":
        return False
    mm = row.get("message")
    if not isinstance(mm, dict):
        return False
    role = mm.get("role") or "?"
    if role == "system":
        return False
    if role == "toolResult" and not show_tools:
        return False
    content = mm.get("content")
    blocks = content if isinstance(content, list) else [{"type": "text", "text": content or ""}]

    parts = []
    for bi, b in enumerate(blocks):
        if not isinstance(b, dict):
            continue
        kind, text = block_text(b)
        if kind == "image":
            html = image_html_for_block(b, bi, row, sid, device, lang)
            if html:
                parts.append(html)
            continue
        if not text or not str(text).strip():
            continue
        if kind == "thinking":
            if not show_thinking:
                continue
            parts.append('<div class="mono dim">[thinking] %s</div>' % esc(clip(text, 400)))
        elif kind == "toolcall":
            if not show_tools:
                continue
            parts.append('<div class="mono dim"><span class="toolname">%s</span></div>'
                         % esc(clip(text, 240)))
        else:
            parts.append(md(clip(text, 4000)))

    if not parts:
        return False

    if role == "toolResult":
        name = mm.get("toolName") or "result"
        cls = "err" if mm.get("isError") else ""
        # Images a tool returned (Read screenshot / image viewer) go through the same
        # /img renderer: on a phone the image itself, on e-ink just the placeholder.
        imgs = "".join(
            image_html_for_block(b, bi, row, sid, device, lang)
            for bi, b in enumerate(blocks)
            if isinstance(b, dict) and block_text(b)[0] == "image")
        return (str(row.get("id") or index),
                '<div class="msg"><span class="role tool">%s</span>'
                '<div class="mono %s">%s</div>%s</div>'
                % (esc(name), cls, esc(clip("\n".join(
                    block_text(b)[1] for b in blocks
                    if isinstance(b, dict) and block_text(b)[0] == "text"), 900)), imgs))

    label = {"user": "you", "assistant": "agent"}.get(role, role)
    return (str(row.get("id") or index),
            '<div class="msg"><span class="role %s">%s</span>%s</div>'
            % ("user" if role == "user" else "assistant", esc(label), "".join(parts)))


def _one_line(text: str, limit: int = 72) -> str:
    line = " ".join(str(text or "").split())
    return line if len(line) <= limit else line[: limit - 1] + "\u2026"


def _tool_peek(block: dict) -> str:
    """`bash rm -rf …` / `read /path` — tool name plus the argument that says what it does."""
    name = str(block.get("name") or block.get("toolName") or "tool")
    args = block.get("arguments") or block.get("args") or block.get("input") or {}
    if isinstance(args, dict):
        for key in ("command", "path", "file", "pattern", "query", "url"):
            val = args.get(key)
            if isinstance(val, str) and val.strip():
                return "%s %s" % (name, val)
        for val in args.values():
            if isinstance(val, str) and val.strip():
                return "%s %s" % (name, val)
    return name


def running_activity_info(rows: list) -> tuple:
    """``(text, kind)`` for the running turn: kind is ``tool`` / ``thinking`` /
    ``text`` / ``""`` (nothing produced yet).

    `text` keeps the historical ``▸ ...`` Web line; clients can use `kind` to render a
    phase label (thinking vs executing a tool) instead of parsing a plain string.
    """
    done = set()
    for row in reversed(rows[-80:]):
        if not isinstance(row, dict) or row.get("type") != "message":
            continue
        mm = row.get("message")
        if not isinstance(mm, dict):
            continue
        role = mm.get("role")
        if role == "toolResult":
            cid = mm.get("toolCallId")
            if isinstance(cid, str) and cid:
                done.add(cid)
            continue
        if role == "user":
            # 当前这一轮还没产出：不能拿上一轮的 thinking/文本冒充当下「在干什么」
            return "", ""
        if role != "assistant":
            continue
        content = mm.get("content")
        blocks = content if isinstance(content, list) else []
        calls = [b for b in blocks
                 if isinstance(b, dict) and block_text(b)[0] == "toolcall"
                 and not (b.get("id") and b.get("id") in done)]
        if calls:
            label = _tool_peek(calls[0])
            if len(calls) > 1:
                label += " +%d" % (len(calls) - 1)
            return "\u25b8 " + _one_line(label), "tool"
        for b in blocks:
            if not isinstance(b, dict):
                continue
            kind, text = block_text(b)
            if kind == "thinking" and text.strip():
                return "\u25b8 " + _one_line(text), "thinking"
            if kind == "text" and text.strip():
                return "\u25b8 " + _one_line(text), "text"
    return "", ""


def running_activity(rows: list) -> str:
    """One line for the phone: what the running turn is doing right now.

    Walks the tail backwards. The newest toolCall with no matching toolResult is the
    tool executing now; without one, the latest assistant thinking (or text) is the
    decision it is on. Empty when the turn has produced nothing yet.
    """
    return running_activity_info(rows)[0]


# pi-extensible-workflows 的终态：不再显示在页面上
_WORKFLOW_DONE = {"completed", "failed", "stopped", "interrupted", "budget_exhausted", "cancelled"}
_WORKFLOW_SETTLED = {"completed", "failed", "cancelled"}
# 正在跑的 agent 时长是每次 render 用 now - startedAt 现算的：不取整的话 digest 每轮都变，
# 页面每次都要收完整 payload（而不是 same:true）。按 5 秒一档取整，5 秒内 digest 稳定。
_WF_TICK_MS = 5000
# state.json 有几 MB：按 (path, mtime, size) 缓存，poll 每 1-3 秒一次不重复解析
_WF_STATE_CACHE: dict = {}


def _workflow_state(path: Path):
    try:
        st = path.stat()
    except Exception:
        return None
    key = (st.st_mtime, st.st_size)
    hit = _WF_STATE_CACHE.get(str(path))
    if hit is not None and hit[0] == key:
        return hit[1]
    try:
        data = json.loads(path.read_text())
    except Exception:
        return None
    if not isinstance(data, dict):
        return None
    if len(_WF_STATE_CACHE) > 32:
        _WF_STATE_CACHE.clear()
    _WF_STATE_CACHE[str(path)] = (key, data)
    return data


def _wf_tokens(n) -> str:
    try:
        val = int(n or 0)
    except Exception:
        return ""
    if val <= 0:
        return ""
    if val < 1000:
        return "%dt" % val
    k = val / 1000.0
    return ("%.1fkt" % k) if k < 10 else ("%dkt" % round(k))


def _wf_cost(c) -> str:
    try:
        val = float(c or 0)
    except Exception:
        return ""
    if val <= 0:
        return ""
    return "$%.3f" % val if val < 0.01 else "$%.2f" % val


def _wf_elapsed(ms) -> str:
    try:
        total = max(0, int(ms or 0)) // 1000
    except Exception:
        return ""
    return "%02d:%02d" % (total // 60, total % 60)


def _wf_mark(state: str) -> str:
    """Running is an HTML dot-matrix (CSS animation); the rest stay glyphs."""
    if state == "running":
        return '<span class="wf-dots"></span>'
    if state == "completed":
        return "\u2713"
    if state in ("failed", "budget_exhausted"):
        return "\u2717"
    return "\u00b7"


def _wf_agents(raw) -> list:
    out = []
    if not isinstance(raw, list):
        return out
    now_ms = int(time.time() * 1000)
    for a in raw:
        if not isinstance(a, dict):
            continue
        acc_raw = a.get("accounting")
        acc = acc_raw if isinstance(acc_raw, dict) else {}
        model_raw = a.get("model")
        model = model_raw if isinstance(model_raw, dict) else {}
        state = str(a.get("state") or "")
        dur = a.get("durationMs")
        started = a.get("startedAt")
        try:
            dur = int(dur) if dur is not None else 0
        except Exception:
            dur = 0
        try:
            started = int(started) if started is not None else None
        except Exception:
            started = None
        if state == "running" and started is not None:
            dur = max(0, now_ms - started)
            dur = (dur // _WF_TICK_MS) * _WF_TICK_MS
        mn = str(model.get("model") or "")
        th = str(model.get("thinking") or "")
        out.append({
            "label": str(a.get("label") or a.get("name") or ""),
            "state": state,
            "model": ("%s:%s" % (mn, th)) if (mn and th) else mn,
            "tokens": _num_int(acc.get("input")) + _num_int(acc.get("output")),
            "cost": _num_float(acc.get("cost")),
            "ms": dur,
        })
    return out


def _num_float(value) -> float:
    try:
        if isinstance(value, bool):
            return 0.0
        return float(value) if value is not None else 0.0
    except Exception:
        return 0.0


def _num_int(value) -> int:
    """int() that never raises on dict/str/float from third-party state files."""
    try:
        if isinstance(value, bool):
            return 0
        if isinstance(value, (int, float)):
            return int(value)
        return int(float(str(value).strip()))
    except Exception:
        return 0


def _workflow_item(data: dict):
    """One active workflow dict from its state.json payload, or None when unusable."""
    try:
        state = str(data.get("state") or "")
        if not state or state in _WORKFLOW_DONE:
            return None
        agents = _wf_agents(data.get("agents"))
        usage_raw = data.get("usage")
        usage = usage_raw if isinstance(usage_raw, dict) else {}
        history = []
        raw_hist = data.get("phaseHistory")
        if isinstance(raw_hist, list):
            for h in raw_hist:
                if isinstance(h, dict) and str(h.get("phase") or "").strip():
                    history.append({"phase": str(h.get("phase")).strip(),
                                    "after": max(0, _num_int(h.get("afterAgent")))})
        phase = str(data.get("phase") or "")
        if not history and phase.strip():
            history = [{"phase": phase.strip(), "after": 0}]
        return {
            "name": str(data.get("workflowName") or ""),
            "state": state,
            "phase": phase,
            "history": history,
            "agents": agents,
            "tokens": usage.get("tokens") or 0,
            "cost": usage.get("costUsd") or 0,
            "ms": usage.get("durationMs") or 0,
        }
    except Exception:
        return None


def active_workflows(sid: str) -> list:
    """pi-extensible-workflows 里还在跑的 workflow（后台运行，agent 空闲时也在跑）。

    数据来自它写的 state.json（projects/<proj>/sessions/<sid>/runs/<run>/state.json），
    读不到/解析失败就当没有——这只是额外展示，不该让页面 500。
    """
    # 调用方（resolve_view → session_selected）已把 sid 校成真实 session；这里再做一道
    # 纵深防御：sid 会直接拼进路径，含分隔符/.. 的一律不认。
    if not sid or "/" in sid or "\\" in sid or ".." in sid:
        return []
    out = []
    try:
        projects = list(WORKFLOWS_DIR.iterdir())
    except Exception:
        return []
    for proj in projects:
        runs = proj / "sessions" / sid / "runs"
        if not runs.is_dir():
            continue
        try:
            run_dirs = list(runs.iterdir())
        except Exception:
            continue
        for run in run_dirs:
            data = _workflow_state(run / "state.json")
            if data is None:
                continue
            item = _workflow_item(data)
            if item is not None:
                out.append(item)
    return out


def _wf_stats(*parts) -> str:
    return " \u00b7 ".join(p for p in parts if p)


def _wf_row(cls: str, left_html: str, right: str = "") -> str:
    # left 是预拼好的 HTML（里面可能有 <span class="wf-dots">）；动态文本由调用方 esc
    stat = ('<span class="wf-stat">%s</span>' % esc(right)) if right else ""
    return '<div class="wf-row %s"><span class="wf-name">%s</span>%s</div>' % (cls, left_html, stat)


def _wf_rich(w: dict, lang: str = "") -> str:
    """一张 workflow 卡的富版（手机）：照 TUI 的 phase 树 —— 标题行 + 每个 phase 一行 +
    当前 phase 展开最近几个 agent（模型 / tokens / 成本 / 已跑时长）。"""
    agents = w["agents"]
    total = len(agents)
    done = sum(1 for a in agents if a["state"] in _WORKFLOW_SETTLED)
    head = "%s %s \u00b7 %s/%s" % (_wf_mark(w["state"]), esc(w["name"]), done, total)
    rows = [_wf_row("wf-head", head, _wf_stats(_wf_tokens(w["tokens"]), _wf_cost(w["cost"]), _wf_elapsed(w["ms"])))]

    history = w["history"]
    if not history:
        history = [{"phase": w["phase"] or w["name"], "after": 0}]
    slices = []
    for i, h in enumerate(history):
        start = min(max(0, h["after"]), total)
        end = min(max(start, history[i + 1]["after"] if i + 1 < len(history) else total), total)
        slices.append((h["phase"], agents[start:end]))

    for i, (pname, ags) in enumerate(slices):
        last = i == len(slices) - 1
        ptok = sum(a["tokens"] for a in ags)
        pcost = sum(a["cost"] for a in ags)
        pdone = sum(1 for a in ags if a["state"] in _WORKFLOW_SETTLED)
        if any(a["state"] == "running" for a in ags):
            pstate = "running"
        elif any(a["state"] in ("failed", "budget_exhausted") for a in ags):
            pstate = "failed"
        elif ags and all(a["state"] in _WORKFLOW_SETTLED for a in ags):
            pstate = "completed"
        else:
            # queued / awaiting_input / 还没有 agent：不能标成已完成（会显示 ✓）
            pstate = "pending"
        rows.append(_wf_row(
            "wf-phase" + (" wf-cur" if (last and pstate == "running") else ""),
            "%s %s %s \u00b7 %s/%s" % ("\u2570\u2500" if last else "\u251c\u2500",
                                        _wf_mark(pstate), esc(pname), pdone, len(ags)),
            _wf_stats(_wf_tokens(ptok), _wf_cost(pcost)),
        ))
        # 当前 phase（或最后一个正在跑的）展开最近 4 个 agent；别的 phase 只留汇总行
        if not (last or pstate == "running") or not ags:
            continue
        shown = ags[-4:]
        hidden = len(ags) - len(shown)
        stem = "   " if last else "  \u2502"
        for j, a in enumerate(shown):
            branch = "\u2514\u2500" if j == len(shown) - 1 else "\u251c\u2500"
            rows.append(_wf_row(
                "wf-agent",
                "%s %s %s %s" % (stem, branch, _wf_mark(a["state"]), esc(a["label"])),
                _wf_stats(a["model"], _wf_tokens(a["tokens"]), _wf_cost(a["cost"]), _wf_elapsed(a["ms"])),
            ))
        if hidden > 0:
            rows.append(_wf_row("wf-agent wf-more", "%s %s" % (stem, tr("more_agents", lang, hidden))))
    return '<div class="wf">%s</div>' % "".join(rows)


def workflow_html(sid: str, lang: str = "", rich: bool = False) -> str:
    """运行中的 workflow 卡片。agent 空闲时它们也在后台跑，所以不看 busy。

    rich=True（手机）走 _wf_rich 的 phase 树；其他设备保持一行文字。
    """
    rows = []
    for w in active_workflows(sid):
        if rich:
            rows.append(_wf_rich(w, lang))
            continue
        running = [a["label"] for a in w["agents"] if a["state"] == "running"]
        done = sum(1 for a in w["agents"] if a["state"] in _WORKFLOW_SETTLED)
        if running:
            text = tr("workflow_running", lang, w["name"], done, len(w["agents"]), running[0])
        else:
            text = tr("workflow_waiting", lang, w["name"], done, len(w["agents"]), w["state"])
        rows.append('<div class="body">%s</div>' % esc(text))
    if not rows:
        return ""
    return ('<div class="msg workflow"><span class="role tool">%s</span>%s</div>'
            % (esc(tr("workflow_role", lang)), "".join(rows)))


_TODO_STATUSES = {"pending", "in_progress", "completed", "deleted"}


def _todo_is_task(t) -> bool:
    if not isinstance(t, dict):
        return False
    tid = t.get("id")
    if not isinstance(tid, int) or isinstance(tid, bool):
        return False
    if not isinstance(t.get("subject"), str) or t.get("status") not in _TODO_STATUSES:
        return False
    for key in ("description", "activeForm", "owner"):
        if t.get(key) is not None and not isinstance(t.get(key), str):
            return False
    if t.get("blockedBy") is not None:
        b = t.get("blockedBy")
        if not isinstance(b, list) or any(not isinstance(x, int) or isinstance(x, bool) for x in b):
            return False
    return t.get("metadata") is None or isinstance(t.get("metadata"), dict)


def _todo_is_details(value) -> bool:
    if not isinstance(value, dict):
        return False
    tasks = value.get("tasks")
    if not isinstance(tasks, list) or not all(_todo_is_task(t) for t in tasks):
        return False
    nid = value.get("nextId")
    return isinstance(nid, int) and not isinstance(nid, bool)


def _todo_snapshot(rows: list):
    """(details, snapshot_index, from_custom) mirroring rpiv-todo's replay.

    `custom / rpiv-todo-state` entries are authoritative once any valid one exists
    (last-write-wins); older sessions without them fall back to `toolResult` messages
    for the `todo` tool whose `details` is a valid TaskDetails. A corrupt snapshot is
    skipped whole so it never hides an earlier valid list.
    """
    custom = None
    custom_idx = -1
    tool = None
    tool_idx = -1
    for i, row in enumerate(rows):
        if not isinstance(row, dict):
            continue
        if row.get("type") == "custom" and row.get("customType") == "rpiv-todo-state":
            data = row.get("data")
            if _todo_is_details(data):
                custom = data
                custom_idx = i
            continue
        if row.get("type") == "message":
            msg = row.get("message")
            if (isinstance(msg, dict) and msg.get("role") == "toolResult"
                    and msg.get("toolName") == "todo" and _todo_is_details(msg.get("details"))):
                tool = msg.get("details")
                tool_idx = i
    if custom is not None:
        return custom, custom_idx, True
    if tool is not None:
        return tool, tool_idx, False
    return None, -1, False


def todo_state(rows: list) -> list:
    """Latest rpiv-todo snapshot on this session, or [] when there is none.

    @juicesharp/rpiv-todo appends a custom entry (`customType: rpiv-todo-state`,
    data = TaskDetails {tasks, nextId}) on every successful todo tool call and rebuilds
    its state by last-write-wins from the session, so the viewer can show the list
    without any bridge event. `deleted` tasks are tombstones and stay hidden.
    """
    snap, _idx, _custom = _todo_snapshot(rows)
    if not snap:
        return []
    out = []
    for t in snap.get("tasks") or []:
        if not isinstance(t, dict):
            continue
        status = str(t.get("status") or "pending")
        if status == "deleted":
            continue
        try:
            tid = int(t.get("id"))
        except Exception:
            tid = 0
        blocked = []
        if isinstance(t.get("blockedBy"), list):
            for x in t["blockedBy"]:
                try:
                    blocked.append(int(x))
                except Exception:
                    pass
        subject = str(t.get("subject") or "").strip()
        if not subject:
            continue
        out.append({
            "id": tid,
            "subject": subject,
            "status": status,
            "active": str(t.get("activeForm") or "").strip(),
            "blocked": blocked,
        })
    return out


def todo_display_tasks(rows: list) -> list:
    """Tasks the overlay should show right now (not the whole cumulative history).

    rpiv-todo keeps one cumulative TaskDetails list for a session (completed tasks
    from old batches stay in the snapshot), while its TUI overlay hides completed
    tasks that were already done at the start of the current user turn. Mirror that
    persisted rule: keep pending/in_progress tasks, keep only completed tasks that
    completed during the current turn (or were created in it), and hide a list whose
    only displayed rows are completed after the assistant stopped.
    """
    snap, snap_idx, _custom = _todo_snapshot(rows)
    if not snap:
        return []
    tasks = todo_state(rows)
    if not tasks:
        return []
    _snap_idx, last_user, ended_after = todo_turn_state(rows)
    if last_user > -1:
        if snap_idx < last_user:
            tasks = [t for t in tasks if t["status"] != "completed"]
        else:
            prior = todo_state(rows[:last_user]) if last_user > 0 else []
            prior_completed = {t["id"] for t in prior if t["status"] == "completed"}
            tasks = [
                t for t in tasks
                if t["status"] != "completed" or t["id"] not in prior_completed
            ]
    if not tasks:
        return []
    if not any(t["status"] != "completed" for t in tasks) and ended_after:
        return []
    return tasks


_TODO_GLYPH = {"pending": "○", "in_progress": "◐", "completed": "✓"}


def todo_turn_state(rows: list) -> tuple:
    """(snapshot_index, last_user_index, turn_ended_after) for the todo card.

    Mirrors rpiv-todo's TUI overlay lifecycle: completed rows stay for the rest of the
    turn they were completed in, then disappear. `turn_ended_after` is an assistant
    message with a non-toolUse stop after the snapshot; `last_user > snapshot` means a
    later turn started. todo_html uses both to drop finished rows instead of leaving a
    completed list on the phone forever.
    """
    snap, snap_idx, _custom = _todo_snapshot(rows)
    if snap is None:
        return -1, -1, False
    last_user = -1
    ended_after = False
    for i, row in enumerate(rows):
        if not isinstance(row, dict) or row.get("type") != "message":
            continue
        msg = row.get("message")
        if not isinstance(msg, dict):
            continue
        role = msg.get("role")
        if role == "user":
            last_user = i
        elif role == "assistant" and i > snap_idx:
            stop = str(msg.get("stopReason") or "")
            if stop and stop not in ("toolUse", "pending"):
                ended_after = True
    return snap_idx, last_user, ended_after


def todo_html(rows: list, lang: str = "", rich: bool = False) -> str:
    """Phone todo card, mirroring rpiv-todo's TUI overlay (heading done/total, tree
    glyphs, activeForm, blockedBy ids, <=12 rows with an overflow line)."""
    if not rich:
        return ""
    tasks = todo_display_tasks(rows)
    if not tasks:
        return ""
    done = sum(1 for t in tasks if t["status"] == "completed")
    total = len(tasks)
    active = any(t["status"] in ("pending", "in_progress") for t in tasks)
    shown, hidden = tasks, 0
    if len(tasks) > 12:
        incom = [t for t in tasks if t["status"] != "completed"]
        comp = [t for t in tasks if t["status"] == "completed"]
        if len(incom) >= 12:
            keep = {id(t) for t in incom[:12]}
        else:
            keep = {id(t) for t in incom} | {id(t) for t in comp[:12 - len(incom)]}
        shown = [t for t in tasks if id(t) in keep]
        hidden = len(tasks) - len(shown)
    show_ids = any(t["blocked"] for t in shown)
    body = []
    for i, t in enumerate(shown):
        branch = "└─" if i == len(shown) - 1 else "├─"
        label = "%s %s" % (_TODO_GLYPH.get(t["status"], "○"), t["subject"])
        if show_ids and t["id"]:
            label = "#%d %s" % (t["id"], label)
        if t["status"] == "in_progress" and t["active"]:
            label += " (%s)" % t["active"]
        if t["blocked"]:
            label += " · ← " + ",".join("#%d" % x for x in t["blocked"])
        cls = "todo-row"
        if t["status"] == "completed":
            cls += " done"
        elif t["status"] == "in_progress":
            cls += " cur"
        body.append('<div class="%s"><span class="todo-subj">%s %s</span></div>'
                    % (cls, branch, esc(label)))
    if hidden > 0:
        body.append('<div class="todo-row todo-more"><span class="todo-subj">%s</span></div>'
                    % esc(tr("more_tasks", lang, hidden)))
    head = "%s %s" % ("●" if active else "○", tr("todo_heading", lang, done, total))
    head_cls = "todo-head" + ("" if active else " done")
    return ('<div class="msg workflow todo-msg"><span class="role tool">todos</span>'
            '<div class="todo"><div class="%s">%s</div>%s</div></div>'
            % (head_cls, esc(head), "".join(body)))


def render(path: Path | None, limit: int, show_thinking: bool, show_tools: bool, port: int = 0,
           dark: bool = False,
           sid: str = "", caps: str = "full", note: str = "", lang: str = "", meta: dict | None = None,
           kind: str = "other"):
    path_key = str(path) if path else ""
    if path and path.exists():
        rows, total = load_rows(path)
    else:
        rows = []
        total = usage_totals(rows)

    try:
        st = path.stat() if path else None
        version = (st.st_mtime, st.st_size) if st else ()
    except Exception:
        version = ()

    rows, _branching = active_branch_rows(rows)
    out = []  # list of (key, html)
    for idx, row in enumerate(rows):
        res = row_html(path_key, row, idx, show_thinking, show_tools, version, lang, sid, kind)
        if res:
            out.append(res)

    if limit > 0:
        out = out[-limit:]

    state = agent_state(port)
    busy = bool(state) and state.get("idle") is False
    if busy:
        # The frame is NOT baked into the HTML any more: it used to be part of the page
        # digest, so every tick rewrote the whole card (server round trip + row
        # innerHTML). The client animates a dedicated span locally instead, which keeps
        # the digest stable while the agent works and makes the rate a client constant.
        spin = '<span class="spin">%s</span>' % esc(SPIN[0])
        # only the current turn's card may spin: everything above the last user
        # message belongs to earlier turns
        last_user = -1
        for idx, (_key, body) in enumerate(out):
            if 'class="role user"' in body:
                last_user = idx
        target = -1
        for idx in range(len(out) - 1, last_user, -1):
            if 'class="role assistant">agent</span>' in out[idx][1]:
                target = idx
                break
        if target >= 0:
            key, html = out[target]
            out[target] = (key, html.replace(
                'class="role assistant">agent</span>',
                'class="role assistant">agent %s</span>' % spin, 1))
        else:
            # agent has not produced anything yet this turn: show a fresh card
            out.append(("working", '<div class="msg"><span class="role assistant">agent %s</span></div>'
                        % spin))
    for _ask_key, _ask_html in ask_boxes(state, sid, caps, lang):
        out.append((_ask_key, _ask_html))
    pend = pending_html(sid, port, caps, lang)
    if note:
        # inside the fragment, before the approval block: the reader must see that
        # the conversation changed before they see a button that targets the new one
        out.append(("gone", '<div class="msg"><span class="role tool">%s</span>'
                            '<div class="body dim">%s</div></div>'
                            % (esc(tr("note_label", lang)), esc(note))))
    # 只有手机出 phase 树：.wf-row / .wf-dots 的样式只写在 PHONE_CSS / PHONE_DARK_CSS 里，
    # 别的设备看到的是 workflow_html 的一行文字版。
    todo = todo_html(rows, lang, rich=(kind == "phone")) if caps == "full" else ""
    if todo:
        out.append(("todo", todo))
    wf = workflow_html(sid, lang, rich=(kind == "phone")) if caps == "full" else ""
    if wf:
        out.append(("workflow", wf))
    if kind == "phone":
        bgp = bg_html(state, sid, caps, lang)
        if bgp:
            out.append(("bg", bgp))
        subs = subagents_html(subagent_runs(path), lang)
        if subs:
            out.append(("subagents", subs))
    if pend:
        # end of the list: the page auto-scrolls to the bottom
        out.append(("pending", pend))
    items = [(key, mask_text(html)) for key, html in out]
    frag = "".join(html for _, html in items) or '<div class="body">(no messages yet)</div>'

    cwd = ""
    for row in rows[:1]:
        cwd = row.get("cwd") or ""
    line1 = esc(short_path(cwd)) if cwd else ""
    branch = git_branch(cwd) if cwd else ""
    if branch:
        line1 += " (%s)" % esc(branch)

    # One short line, not three: the reader glances at this, so it keeps only what
    # changes a decision - how much context is left. Dropped: the dollar total (asked
    # for: it is a number to look up on the computer, not something to act on from a
    # Kindle), cache-read total, cache-hit ratio, cache-write, and the raw window size -
    # all of them were noise on a 9px line that also has to carry the footer links.
    parts = ["\u2191%s" % human(total["input"]), "\u2193%s" % human(total["output"])]
    if state and state.get("context"):
        pct = state["context"].get("percent")
        if pct is not None:
            parts.append("%.0f%%" % pct)

    # The note must describe the session this page SHOWS. `bridge.json` holds whichever
    # pi process registered last, so with two sessions running (a normal day) the page
    # claimed "bridge 未激活" while its own bridge was answering every poll - the
    # buttons worked, the line just lied. `port` is this session's bridge port
    # (resolved in _do_get) and `state` is what that port answered.
    if state is not None:
        bridge_note = ""
    elif port:
        # the session has a registered bridge that is not answering
        bridge_note = tr("bridge_stale", lang)
    else:
        bridge_note = tr("bridge_off", lang)
    if pend:
        bridge_note += tr("pending_note", lang)
    short = ""
    if path:
        # the id from the header row, not the file name: they disagree for sessions
        # written into an existing file, and the picker's links use the header id
        tail = str(session_meta(path).get("id") or "") or path.stem.rsplit("_", 1)[-1]
        short = tail[:8]
    line2 = " ".join(parts) + bridge_note
    status = (line1 + " \u00b7 " + line2) if line1 else line2
    if short:
        status = esc(short) + " \u00b7 " + status
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    # ?d= is already in the query, so the id needs an &amp;, not a second ?
    more = ("&amp;s=" + quote(sid, safe="")) if sid else ""
    theme_link = ('<a href="/theme?d=0%s">%s</a>' % (more, esc(tr("theme_day", lang))) if dark
                  else '<a href="/theme?d=1%s">%s</a>' % (more, esc(tr("theme_night", lang))))
    reload_link = '<a href="/%s">%s</a>' % (suffix, esc(tr("redraw", lang)))
    picker = ('<a href="/sessions">%s</a> \u00b7 ' % esc(tr("sessions", lang))) if caps == "full" else ""
    # The queue link is shown while a queue exists and while the agent is busy (then
    # there is something to queue *into*), never as a bare "0" on every page.
    # `queued` only exists on a bridge that has the queue: an older build returns a
    # /state without it, and offering the link there would advertise a page that can
    # only answer "unknown action".
    queued = (state or {}).get("queued")
    try:
        queued = int(queued or 0)
    except Exception:
        queued = 0
    # Always there when the bridge supports the queue: hiding it while the agent was
    # idle and nothing was queued made the page undiscoverable exactly when the reader
    # wants to look at it (after a run), and a footer is not a place to be clever.
    queue_link = ""
    if caps == "full" and sid and state is not None and "queued" in state:
        queue_link = '<a href="/queue%s">%s</a> \u00b7 ' % (suffix, esc(tr("queue", lang, queued)))
    # target language is the other one: the label doubles as the switch
    lang_link = '<a href="/lang?l=%s%s">%s</a>' % (
        "zh" if lang == "en" else "en",
        more,
        esc(tr("lang_switch", lang)))
    fs_suffix = (("&amp;" if sid else "?") + "s=" + quote(sid, safe="")) if sid else ""
    font_links = ('<a href="/fs?d=-2%s">A-</a> <a href="/fs?d=2%s">A+</a>'
                  % (fs_suffix, fs_suffix))
    foot = (queue_link + picker + reload_link + " \u00b7 " + theme_link + " \u00b7 "
            + font_links + " \u00b7 " + lang_link)
    if path:
        # the picker lists every project on this machine: not on a read-only network
        picker = ('<a href="/sessions">%s</a> \u00b7 ' % esc(tr("sessions_short", lang))) if caps == "full" else ""
        foot = (queue_link + picker + reload_link + " \u00b7 " + theme_link + " \u00b7 "
                + font_links + " \u00b7 " + lang_link)
    # hash all three: the page repaints when any of them changes. foot used to be
    # outside the hash, so the queue count in the footer ("排队中（1）") stayed at its
    # old value until a message happened to change the transcript.
    digest = hashlib.sha256((frag + status + foot).encode("utf-8")).hexdigest()[:12]
    if meta is not None:
        meta["queued"] = queued
        meta["activity"] = running_activity(rows) if busy else ""
    return digest, frag, status, foot, items, busy


ACTIONS = ["stop", "continue", "review", "execute", "status"]   # labels live in STRINGS


class _ServerModuleProxy:
    """Live attribute view of this module for tests that load server.py via
    importlib.util.spec_from_file_location without registering it in sys.modules."""

    def __getattr__(self, name):
        try:
            return globals()[name]
        except KeyError:
            raise AttributeError(name) from None


def _server_module():
    return sys.modules.get(__name__) or _ServerModuleProxy()


def cookie_value(value: str = "", ttl: int = COOKIE_MAX_AGE, secure: bool = False) -> str:
    """The token cookie. `secure` is set when the TLS terminator says the request arrived
    over https (X-Forwarded-Proto): without it, a cookie handed out on the public entry
    would also be sent over plain http if anything ever served that origin without TLS.
    It stays off for the LAN http origin, where a Secure cookie would simply be dropped."""
    return "%s=%s; Path=/; Max-Age=%d; HttpOnly; SameSite=Lax%s" % (
        COOKIE, value or token(), ttl, "; Secure" if secure else "")


def pin_session_value() -> str:
    """Mint the cookie secret for a pin login. Random and per-session: the
    six-digit pin is a convenience factor for the Kindle, and handing out the
    token for it made one lucky guess worth the master credential."""
    now = time.time()
    with _PIN_LOCK:
        for stale in [k for k, at in _PIN_SESSIONS.items() if now - at > COOKIE_MAX_AGE]:
            _PIN_SESSIONS.pop(stale, None)
        if len(_PIN_SESSIONS) > 256:
            _PIN_SESSIONS.pop(min(_PIN_SESSIONS, key=lambda k: _PIN_SESSIONS[k]), None)
        value = secrets.token_hex(16)
        _PIN_SESSIONS[value] = now
    return value


def pin_session_ok(value) -> bool:
    if not value:
        return False
    with _PIN_LOCK:
        at = _PIN_SESSIONS.get(value)
    return at is not None and time.time() - at <= COOKIE_MAX_AGE


# base32 secret; absent = 2FA off. Overridable so the secret can live next to the
# TLS material instead of inside the pi state dir.
TOTP_FILE = Path(os.environ.get("EINK_TOTP_FILE") or (Path.home() / ".pi/eink/totp"))
OTP_COOKIE = "pieink_otp"
# Sessions survive a restart: a viewer restart used to invalidate every 2FA
# session, so each device had to be handed a fresh code by whoever ran the box.
OTP_STORE = Path(os.environ.get("EINK_OTP_STORE") or (Path.home() / ".pi/eink/otp_sessions.json"))
_OTP_SESSIONS: dict = {}
_OTP_LOCK = threading.Lock()
_OTP_CACHE: dict | list = [None, None]      # (mtime, secret)


def totp_secret() -> str:
    """base32 secret from ~/.pi/eink/totp, or "" when 2FA is not configured.

    Second factor for an internet-facing deployment: the Basic Auth password alone
    must not be enough, because that password is also what a browser remembers for
    us and what a shoulder-surfer can read.
    """
    try:
        st = TOTP_FILE.stat()
        key = (st.st_mtime, st.st_size)
    except Exception:
        return ""
    if _OTP_CACHE[0] == key:
        return _OTP_CACHE[1] or ""
    try:
        secret = TOTP_FILE.read_text().strip().replace(" ", "").upper()
    except Exception:
        return ""
    _OTP_CACHE[0] = key
    _OTP_CACHE[1] = secret
    return secret


def totp_code(secret: str, at: float = 0.0, step: int = 30) -> str:
    """RFC 6238, 6 digits, SHA1 - what every authenticator app shows."""
    if not secret:
        return ""
    counter = int((at or time.time()) // step)
    key = base64.b32decode(secret + "=" * ((8 - len(secret) % 8) % 8), casefold=True)
    digest = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    off = digest[-1] & 0x0F
    return "%06d" % ((struct.unpack(">I", digest[off:off + 4])[0] & 0x7FFFFFFF) % 1000000)


def totp_verify(code: str) -> bool:
    """+-1 step of drift, constant time. Empty secret never matches."""
    secret = totp_secret()
    if not secret or not code or not code.strip().isdigit():
        return False
    given = code.strip()
    now = time.time()
    for drift in (-1, 0, 1):
        want = totp_code(secret, now + drift * 30)
        if want and hmac.compare_digest(want, given):
            return True
    return False


def _otp_load() -> dict:
    try:
        data = json.loads(OTP_STORE.read_text())
    except Exception:
        return {}
    out = {}
    now = time.time()
    for k, at in (data.items() if isinstance(data, dict) else []):
        try:
            at = float(at)
        except Exception:
            continue
        if now - at <= COOKIE_MAX_AGE:
            out[str(k)] = at
    return out


def _otp_save() -> None:
    try:
        OTP_STORE.parent.mkdir(parents=True, exist_ok=True)
        tmp = str(OTP_STORE) + ".%d.tmp" % os.getpid()
        with open(tmp, "w") as fh:
            json.dump(_OTP_SESSIONS, fh)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, OTP_STORE)
    except Exception:
        pass


def otp_session_value() -> str:
    now = time.time()
    with _OTP_LOCK:
        if not _OTP_SESSIONS:
            _OTP_SESSIONS.update(_otp_load())
        for stale in [k for k, at in _OTP_SESSIONS.items() if now - at > COOKIE_MAX_AGE]:
            _OTP_SESSIONS.pop(stale, None)
        if len(_OTP_SESSIONS) > 256:
            _OTP_SESSIONS.pop(min(_OTP_SESSIONS, key=lambda k: _OTP_SESSIONS[k]), None)
        value = secrets.token_hex(16)
        _OTP_SESSIONS[value] = now
        _otp_save()
    return value


def otp_session_ok(value) -> bool:
    if not value:
        return False
    with _OTP_LOCK:
        at = _OTP_SESSIONS.get(value)
        if at is None:
            # a session minted before the last restart
            _OTP_SESSIONS.update(_otp_load())
            at = _OTP_SESSIONS.get(value)
    return at is not None and time.time() - at <= COOKIE_MAX_AGE


def cookie_refresh(ip: str, current: str = "") -> list:
    """Rolling expiry: a page polled every few seconds must not ask for the pin
    again, but a cookie left on a lost Kindle stops working within a week."""
    now = time.time()
    if now - _COOKIE_REFRESH.get(ip, 0) < 3600:
        return []
    _COOKIE_REFRESH[ip] = now
    # a pin session is refreshed with its own secret: re-issuing the token
    # here would promote a six-digit login to the master credential
    return [("Set-Cookie", cookie_value(current or token()))]


def acts_html(live: bool = True, sid: str = "", caps: str = "full", lang: str = "",
              kind: str = "other") -> str:
    # relative URLs: the viewer proxies them, so one port covers actions too
    if not live:
        hint = '<div class="body dim">%s</div>' % esc(tr("no_bridge_view", lang))
        # A dead session is not a dead end: `pi --session <file>` picks it up in a new
        # terminal window on the Mac. Only offered when there is a file to resume and the
        # reader may act (a read-only network cannot open windows anywhere).
        if sid and caps == "full" and session_index().get(str(sid)):
            return ('<div class="resume">'
                    '<form method="POST" action="/act/resume?s=%s">'
                    '<button class="btn" type="submit">%s</button></form>'
                    '<div class="rhint dim">%s</div></div>'
                    % (quote(str(sid), safe=""), esc(tr("resume_here", lang)),
                       esc(tr("resume_hint", lang))))
        return hint
    suffix = ("?s=" + quote(sid, safe="")) if sid else ""
    if caps != "full":
        buttons = "".join(
            '<form method="POST" action="/act/%s%s"><button type="submit">%s</button></form>'
            % (name, suffix, esc(tr(name, lang))) for name in ACTIONS if name in READONLY_ACTIONS)
        if NO_PIN:
            # No pin form at all: rendering one that can never succeed is the "fake
            # control" this project keeps warning about.
            return buttons + '<div class="body dim">%s</div>' % esc(tr("readonly_no_pin", lang))
        return buttons + (
            '<div class="body dim">%s</div>'
            # <input>, not <textarea>: Android WebView capitalises the first letter of
            # a textarea, and one capital letter silently fails the PIN - which then
            # costs a 10 minute lockout.
            '<form method="POST" action="/act/unlock%s" id="sayform">'
            '<input type="text" name="k" inputmode="numeric" maxlength="64" placeholder="PIN" '
            'autocapitalize="off" autocorrect="off" autocomplete="off" spellcheck="false">'
            '<button type="submit">%s</button></form>'
        ) % (esc(tr("readonly_prompt", lang)), suffix, esc(tr("unlock", lang)))
    def form(name: str) -> str:
        return ('<form method="POST" action="/act/%s%s"><button type="submit">%s</button></form>'
                % (name, suffix, esc(tr(name, lang))))

    # Two always-visible buttons, the rest behind a tap: seven buttons filled the whole
    # 511px row and still wrapped the eye around a wall of borders. The hidden ones stay
    # in the markup (display:none), so a no-JS client still has them and read-only
    # networks keep their own, shorter row.
    primary = "".join(form(name) for name in ("stop", "continue"))
    more = "".join(form(name) for name in ACTIONS if name not in ("stop", "continue"))
    # The manual "read-only" button is gone: switching a network read-only was a
    # foot-gun with no recovery path from the page (the PIN box only returned when
    # caps_for said so), and it duplicated what the allow_ips/trust rules already do.
    # Phone-only: an image attach button + preview + hidden file input. The Kindle
    # markup stays byte-identical (old WebView has no file/canvas support).
    pic_pre = ""
    pic_btn = ""
    if kind == "phone":
        pic_pre = ('<div id="picprev"></div>'
                   '<input type="file" accept="image/*" id="picfile">')
        # <label for> opens the picker natively: more reliable on iOS Safari than
        # JS-clicking a hidden input (and the input is visually hidden, not display:none).
        pic_btn = ('<label for="picfile" id="picbtn" role="button" tabindex="0" title="%s" '
                   'aria-label="%s">%s</label>'
                   % (esc(tr("photo_pick", lang)), esc(tr("photo_pick", lang)),
                      esc(tr("photo", lang))))
        # 手机（393px）里 [图片][↑][输入框][发送] 四件挤一行，输入框只剩一半：
        # 把 ↑ / 图片 挪到上面的按钮行右侧（停下 继续 ▼ ... ↑ 图片），
        # 输入行只留 textarea + 发送。
        row = (primary
               + '<span id="more">' + more + '</span>'
               + '<button type="button" id="morebtn">\u25bc</button>'
               + '<span id="saytools">'
               + '<button type="button" id="hist">\u2191</button>'
               + pic_btn
               + '</span>')
        return ('<div id="actsrow">' + row + '</div>'
                + pic_pre
                + '<form method="POST" action="/act/say%s" id="sayform">'
                '<textarea name="text" rows="1" maxlength="2000" '
                'placeholder="%s"></textarea>'
                '<button type="submit">%s</button></form>'
        ) % (suffix, esc(tr("say_placeholder", lang)), esc(tr("send", lang)))
    return (primary
            + '<span id="more">' + more + '</span>'
            # U+22EF (midline ellipsis) is NOT in this font: it rendered as an empty box.
            # U+25BC is one of the shapes measured to be present on the device.
            + '<button type="button" id="morebtn">\u25bc</button>'
            + '<form method="POST" action="/act/say%s" id="sayform">'
        '<button type="button" id="hist">\u2191</button>'
        '<textarea name="text" rows="1" maxlength="2000" '
        'placeholder="%s"></textarea>'
        '<button type="submit">%s</button></form>'
    ) % (suffix, esc(tr("say_placeholder", lang)), esc(tr("send", lang)))



def otp_page(sid: str = "", dark: bool = False, err: str = "", lang: str = "",
             kind: str = "other") -> str:
    """Six-digit prompt. Shown only after the password/token gates pass, so the second
    factor cannot be reached by anyone who has not already got past the first."""
    fg, bg = auth_colors(dark, kind)
    style = ("font-family:-apple-system,sans-serif;font-size:26px;padding:20px;"
             "background:%s;color:%s" % (bg, fg))
    errhtml = ('<p style="font-size:20px">%s</p>' % esc(err)) if err else ""
    return (
        '<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width">'
        "<style>body{%s} input{font-size:28px;width:60%%;padding:8px;"
        "border:2px solid %s;background:%s;color:%s}"
        " button{font-size:24px;padding:8px 18px;border:2px solid %s;"
        "background:%s;color:%s}</style></head><body>"
        "<p>%s</p>%s"
        '<form method="POST" action="/otp">'
        '<input type="hidden" name="s" value="%s">'
        '<input name="c" inputmode="numeric" maxlength="8" autocomplete="off" '
        'autocapitalize="off" spellcheck="false" placeholder="000000"> '
        '<button type="submit">%s</button></form></body></html>'
        % (style, fg, bg, fg, fg, bg, fg,
           esc(tr("otp_prompt", lang)), errhtml, esc(sid), esc(tr("otp_submit", lang)))
    )


def auth_page(msg: str, dark: bool = False, kind: str = "other") -> str:
    fg, bg = auth_colors(dark, kind)
    style = ("font-family:-apple-system,sans-serif;font-size:28px;padding:24px"
             + ";background:%s;color:%s" % (bg, fg))
    return ('<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width">'
            "<style>body{%s}</style></head><body><p>%s</p></body></html>" % (style, esc(msg)))


class Handler(BaseHTTPRequestHandler):
    # one thread per connection and no keep-alive: a client that opens a socket
    # and never finishes its request line holds the thread (and its fd) forever
    timeout = 30

    def log_message(self, format, *args):
        pass

    def _ua(self) -> str:
        return self.headers.get("User-Agent") or ""

    def _kind(self) -> str:
        return device_kind(self._ua())

    def _dark(self) -> bool:
        """Night mode. The phone has no cookie on the first visit: it opens dark rather
        than lighting up a 393px white screen in a dark room, and the 日间 link in the
        footer pins the choice from then on. The Kindle keeps its white default."""
        cookie = parse_cookies(self.headers.get("Cookie") or "").get("piedark")
        if cookie is None:
            return device_kind(self._ua()) == "phone"
        return cookie == "1"

    def _note_fail(self, ip: str, guess: bool) -> None:
        """Count one failed credential attempt.

        `guess` is True for a ?k= attempt (a deliberate guess) and False for a
        cookie that simply does not match. A browser holding one stale cookie
        repeats it on every poll; counting each repeat locked the reader out of
        the page (and out of the ?k= recovery path) within seconds, so the same
        cookie can only cost one failure per minute.
        """
        now = time.time()
        with _AUTH_LOCK:
            if not guess:
                if now - _LAST_FAIL_COUNTED.get(ip, 0) < 60:
                    return
                _LAST_FAIL_COUNTED[ip] = now
            fails, since = _FAILS.get(ip, (0, now))
            if now - since > 600:
                fails, since = 0, now
            fails += 1
            if fails >= 5:
                _FAILS[ip] = (0, now)
                _BLOCKED[ip] = now + 600
            else:
                _FAILS[ip] = (fails, since)
        save_fails()

    def _clear_fails(self, ip: str) -> None:
        with _AUTH_LOCK:
            # both pops must run: `or` short-circuits, and a lockout always
            # leaves an entry in _FAILS, so the block survived a successful
            # login and kept refusing the weaker credential for ten minutes
            had_fails = _FAILS.pop(ip, None) is not None
            had_block = _BLOCKED.pop(ip, None) is not None
            touched = had_fails or had_block
        if touched:
            save_fails()

    def _https(self) -> bool:
        return (self.headers.get("X-Forwarded-Proto") or "").lower() == "https"

    def _ck(self, value: str = "", ttl: int = COOKIE_MAX_AGE) -> tuple:
        return ("Set-Cookie", cookie_value(value, ttl, secure=self._https()))

    def _send(self, body: bytes, ctype: str, code: int = 200, extra=(), cache: str = "no-store"):
        # One access line per page view (log_visit filters out the poll). Deliberately here:
        # every route ends in _send, so nothing can answer without being recorded.
        try:
            log_visit(client_ip(self), caps_for(self), self.path or "",
                      code, self.headers.get("User-Agent") or "")
        except Exception:
            pass
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        # one Cache-Control only: sending no-store plus a max-age made browsers
        # keep re-fetching the favicon (first header wins)
        self.send_header("Cache-Control", cache)
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    def _otp_gate(self, q, extra=()) -> bool:
        """Second factor. True when satisfied (or when 2FA is not configured).

        `extra` carries the headers the caller already decided to send - notably the
        Set-Cookie for `?k=<token>`. Dropping them here made the token arrive only on
        the request that was answered by this page, so a network behind the OTP form
        could never authenticate with ?k= at all: the form posts without it.
        """
        if not totp_secret():
            return True
        if otp_session_ok(parse_cookies(self.headers.get("Cookie", "")).get(OTP_COOKIE)):
            return True
        lang = lang_of(self)
        if self.command == "POST":
            self._send(auth_page(tr("otp_needed", lang), self._dark(), self._kind()).encode("utf-8"),
                       "text/html; charset=utf-8", 403, extra=list(extra))
            return False
        sid = (q.get("s") or [""])[0]
        self._send(otp_page(sid, self._dark(), "", lang, self._kind()).encode("utf-8"),
                   "text/html; charset=utf-8", extra=list(extra))
        return False

    def _authorized(self, q) -> tuple[bool, list, str]:
        """Return (ok, headers-to-set, reason). Cookie, or ?k=<token> which sets the cookie."""
        extra = []
        ip = peer_ip(self)
        # The token is checked before the lockout on purpose: after a token
        # rotation the reader must not be locked out of their own page for ten
        # minutes. Weaker credentials - the 6-digit pin, a stale cookie - wait
        # the block out: compared mid-block, a correct pin was a lucky guess
        # that walked straight in, and the lockout only slowed the guessing.
        lang = lang_of(self)
        ok_ip, why = ip_allowed(ip, local_ip(self))
        if not ok_ip:
            return False, extra, why
        ua = (self.headers.get("User-Agent") or "").lower()
        ua_strict = os.environ.get("EINK_UA_STRICT") == "1"
        allowed_ua = ua_allow_list()
        if allowed_ua and (ua_strict or not is_loopback(ip)) and not any(a in ua for a in allowed_ua):
            if not is_loopback(ip) and ua:
                note_unknown_ua(ip, self.headers.get("User-Agent") or "")
            return False, extra, tr("ua_not_allowed", lang)
        want = token()
        if not want:
            return False, extra, "token file missing or empty"
        have = parse_cookies(self.headers.get("Cookie", "")).get(COOKIE)
        given = (q.get("k") or [""])[0]
        # The TLS terminator (nginx on this machine) injects the token, so the URL a
        # reader bookmarks holds no secret at all. nginx overwrites any client-sent
        # value, and it is the only process that can reach this port.
        hdr = (self.headers.get("X-Eink-Token") or "").strip()
        if hdr and hmac.compare_digest(hdr, want):
            self._clear_fails(ip)
            # Also hand out the cookie. Behind the public entry the header arrives on
            # every request, so this looked unnecessary - but the entry's own gate (Basic)
            # is in front of the subresource requests too, and after the OTP form posts
            # and redirects to "/" there is no token in the URL to carry. With the cookie
            # set, the proxy lets the rest of the page through on the token alone.
            if not (have and have == want):
                extra.append(self._ck())
            return True, extra, ""
        if have and have == want:
            self._clear_fails(ip)
            return True, extra + cookie_refresh(ip, have), ""
        if given == want:
            self._clear_fails(ip)
            _COOKIE_REFRESH[ip] = time.time()
            extra.append(self._ck())
            return True, extra, ""
        if have and pin_session_ok(have):
            # a pin login holds a session secret, not the token: it stays
            # valid for the same week but is worthless anywhere else
            self._clear_fails(ip)
            return True, extra + cookie_refresh(ip, have), ""

        # A guess is a ?k= attempt or a cookie that does not match. A request with
        # no credential at all is an anonymous probe and must not count, or anyone
        # could lock the real device out by polling it.
        presented = bool(given) or have is not None
        until = _BLOCKED.get(ip, 0)
        blocked = until > time.time()
        # The block is authoritative for everything weaker than the token, so
        # the pin is only compared once it cannot matter: accepting a correct
        # pin mid-block meant five guesses bought ten minutes of unlimited
        # guessing at full speed.
        if not blocked and not NO_PIN and given and given == pin():
            self._clear_fails(ip)
            _COOKIE_REFRESH[ip] = time.time()
            extra.append(self._ck(pin_session_value()))
            return True, extra, ""
        if presented:
            self._note_fail(ip, guess=bool(given))
        if blocked:
            return False, extra, tr("too_many", lang, max(1, round((until - time.time()) / 60)))
        return False, extra, "bad or missing token"

    def do_POST(self):
        begin_request()
        try:
            self._do_post()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as err:  # never leave a client without a response
            self._fail(err)

    def do_GET(self):
        begin_request()
        try:
            self._do_get()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as err:
            self._fail(err)

    def do_DELETE(self):
        begin_request()
        try:
            if urlparse(self.path).path.startswith("/api/"):
                api.handle_delete(self, _server_module())
                return
            self.send_error(501, "Unsupported method (%r)" % self.command)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as err:
            self._fail(err)

    def _fail(self, err: Exception) -> None:
        try:
            # path only, never the query: the credential travels in ?k=, and a
            # traceback into server.log must not archive it
            print("%s ERROR %s %s: %s" % (time.strftime("%H:%M:%S"), urlparse(self.path).path,
                                          type(err).__name__, err), flush=True)
            self._send(("error: %s" % type(err).__name__).encode("utf-8"),
                       "text/plain; charset=utf-8", 500)
        except Exception:
            self.close_connection = True

    def _do_post(self):
        u = urlparse(self.path)
        if u.path.startswith("/api/"):
            api.handle_post(self, _server_module())
            return
        q = parse_qs(u.query)
        if u.path == "/otp":
            raw_len = (self.headers.get("Content-Length") or "").strip()
            length = int(raw_len) if raw_len.isdigit() else 0
            body = self.rfile.read(length) if 0 < length <= 512 else b""
            form = parse_qs(body.decode("utf-8", "replace"))
            code = (form.get("c") or [""])[0]
            sid = (form.get("s") or [""])[0]
            if totp_verify(code):
                self._clear_fails(peer_ip(self))
                cookie = "%s=%s; Path=/; Max-Age=%d; HttpOnly; SameSite=Lax%s" % (
                    OTP_COOKIE, otp_session_value(), COOKIE_MAX_AGE,
                    "; Secure" if self._https() else "")
                loc = "/" + (("?s=" + quote(sid, safe="")) if sid else "")
                self._send(b"", "text/html; charset=utf-8", 303,
                           extra=[("Set-Cookie", cookie), ("Location", loc)])
                return
            self._note_fail(peer_ip(self), guess=True)
            self._send(otp_page(sid, self._dark(), tr("otp_bad", lang_of(self)),
                                lang_of(self), self._kind()).encode("utf-8"),
                       "text/html; charset=utf-8", 403)
            return

        if not u.path.startswith("/act/"):
            self._send(b"not found", "text/plain; charset=utf-8", 404)
            return
        # Actions are rare, and a tap that never reaches the server leaves no other
        # trace: the Kindle has no console. server.log is the only place to look.
        # the path is attacker bytes: strip control characters or a terminal
        # tailing server.log could be fed escape sequences
        print("%s POST %s ip=%s ua=%s" % (time.strftime("%H:%M:%S"), _diag_clean(u.path, 300),
                                          client_ip(self), _diag_clean(self.headers.get("User-Agent") or "-", 40)),
              flush=True)
        if u.path == "/healthz":
            # Before the token gate on purpose: a phone (or eink-link) needs one URL that
            # proves "this host answers" without holding a credential. Says nothing else.
            self._send(b"ok\n", "text/plain; charset=utf-8", extra=[])
            return

        ok, extra, reason = self._authorized(q)
        if not ok:
            print("%s DENY %s ip=%s reason=%s" % (time.strftime("%H:%M:%S"), _diag_clean(u.path, 300),
                                                  client_ip(self), reason), flush=True)
            self._send(auth_page("denied: %s" % esc(reason), self._dark(), self._kind()).encode("utf-8"),
                       "text/html; charset=utf-8", 403)
            return
        if not self._otp_gate(q, extra):
            return

        raw_len = (self.headers.get("Content-Length") or "").strip()
        try:
            length = int(raw_len) if raw_len.isdigit() else 0
        except ValueError:
            # superscripts and other unicode digits pass str.isdigit() but are
            # not ints; this used to 500 the request instead of ignoring it
            length = 0
        action = u.path.rsplit("/", 1)[-1]
        if action == "say":
            cap = SAY_BODY_MAX
        elif action in ("answer", "qadd", "qedit"):
            cap = FORM_BODY_MAX
        else:
            cap = 8192
        if length > cap and action in ("say", "answer", "qadd", "qedit"):
            # Read nothing: we are not going to proxy a body this size. Close the
            # socket so the unread bytes are not parsed as a second request.
            self.close_connection = True
            msg = tr("photo_big", lang_of(self)) if action == "say" else tr("body_too_big", lang_of(self))
            self._send(json.dumps({"ok": False, "msg": msg}, ensure_ascii=False).encode("utf-8"),
                       "application/json; charset=utf-8", 413, extra=extra)
            return
        body = self.rfile.read(length) if 0 < length <= cap else b""

        ip = client_ip(self)
        caps = caps_for(self)
        sid_hint = (q.get("s") or [""])[0]
        lang = lang_of(self)
        keep = [(k, q[k][0]) for k in ("n", "think", "tools", "s") if k in q]

        def back(msg: str, status: int = 200) -> None:
            """Answer a viewer-local action: JSON for the page's XHR, a redirect for a
            plain form post. A 3xx with a JSON body would be followed by the XHR and
            the page handler would then parse the HTML it lands on."""
            log_action(ip, caps, action, status, sid_hint)
            if "json" in (self.headers.get("Accept") or "").lower():
                self._send(json.dumps({"ok": status < 400, "msg": msg}, ensure_ascii=False).encode("utf-8"),
                           "application/json; charset=utf-8", status if status >= 400 else 200, extra=extra)
                return
            # no JS: `/?msg=` is a shell whose message list is filled in by script
            self._send(b"", "text/html; charset=utf-8", 303,
                       extra=extra + [("Location", "/static?" + urlencode(keep + [("msg", msg[:60])]))])

        # Both of these belong to the viewer, not to the bridge: they change what
        # this network is allowed to do, they do not touch the agent.
        if action == "unlock":
            given = (parse_qs(body.decode("utf-8", "replace")).get("k") or [""])[0].strip()
            give = given or (q.get("k") or [""])[0]
            # Only the pin unlocks a network. The cookie's value *is* the token, so
            # accepting the token here let anyone who sniffed a cookie upgrade an
            # unknown network to full and write it into trust.json.
            expected = "" if NO_PIN else pin()
            if not give or not expected or give != expected:
                self._note_fail(ip, guess=True)
                back(tr("bad_pin", lang), 403)
                return
            confirm_network(self)
            back(tr("unlocked", lang))
            return
        if action == "enter":
            # The home screen's tap. Entering a project that already runs pi means going
            # to that session; only an idle directory needs a new window, which is what
            # /act/new does - so rewrite and fall through to the normal proxy.
            try:
                want = (parse_qs(body.decode("utf-8", "replace")).get("dir") or [""])[0]
            except Exception:
                want = ""
            if not want:
                back("no directory", 400)
                return
            hit = live_session_in(want)
            if hit:
                log_action(ip, caps, action, 200, hit)
                if "json" in (self.headers.get("Accept") or "").lower():
                    self._send(json.dumps({"ok": True, "sid": hit}, ensure_ascii=False).encode("utf-8"),
                               "application/json; charset=utf-8", extra=extra)
                else:
                    self._send(b"", "text/html; charset=utf-8", 303,
                               extra=extra + [("Location", "/?" + urlencode([("s", hit)]))])
                return
            action = "new"        # idle directory: start one there, then follow it
        if action == "openurl":
            try:
                want = (parse_qs(body.decode("utf-8", "replace")).get("url") or [""])[0].strip()
            except Exception:
                want = ""
            if not want.startswith(("http://", "https://")):
                want = "http://" + want if want else "/menu"
            if "k=" not in want and token() and _token_ok_for(want, self.headers.get("Host") or ""):
                # A typed address arrives without the token (a redirect is not under our
                # control), so it is appended here - but ONLY when the target is this very
                # host. It used to be appended to any URL, which sent the master token to
                # whatever host the reader typed (a portal page, a typo).
                want += ("&" if "?" in want else "?") + "k=" + quote(token(), safe="")
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [("Location", want)])
            return
        if action == "readonly":
            state = trust_state()
            state["readonly"] = True
            save_trust(state)
            back(tr("now_readonly", lang))
            return
        if action not in BRIDGE_ACTIONS:
            # The path segment is client-controlled and used to be forwarded
            # verbatim; the bridge re-parses it, so the two must not disagree.
            back(tr("unknown_action", lang), 404)
            return
        if not action_allowed(caps, action):
            back(tr("readonly_need_pin", lang), 403)
            return

        # Routing: follow the session the page names, because that is the session it
        # shows. Every request from a full-capability page carries that id (the
        # viewer pins the resolved one into the poll and the buttons), so two devices
        # can read two projects without tapping each other's stop button - routing
        # from one global "rendered" slot is what made the buttons land in the wrong
        # conversation. It is not a widening of authority: the same credential can
        # open any session with ?s= anyway. On a read-only network ?s= stays ignored
        # (the page may not choose), so the id comes from what the viewer renders.
        post_sid = ""
        if caps == "full" and sid_hint:
            post_sid = sid_hint if session_selected(sid_hint) else ""
            if not post_sid:
                # the page named a session that no longer resolves: refuse instead of
                # quietly steering whichever one the viewer happens to render
                if action == "resume":
                    back(tr("resume_no_file", lang), 404)
                else:
                    back(tr("session_no_bridge", lang), 502)
                return
        post_sid = post_sid or rendered_session_id()
        if not post_sid:
            # approval requests belong to whichever session parked them: match its pid
            try:
                parked = int(json.loads(PENDING_FILE.read_text()).get("pid") or 0)
            except Exception:
                parked = 0
            for live_sid, info in live_bridges().items():
                if parked and info.get("pid") == parked:
                    post_sid = live_sid
                    break
        port_target = bridge_port_for(post_sid) if post_sid else 0
        resumed = False
        if action == "resume":
            # The session is not running, so there is no bridge of its own to ask. Any live
            # pi can open the window; the file is what names the conversation.
            path = session_index().get(str(post_sid or ""))
            cwd = str(session_meta(path).get("cwd") or "") if path else ""
            if not path or not cwd:
                back(tr("resume_no_file", lang), 404)
                return
            if port_target:
                self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [
                    ("Location", "/?" + urlencode([("s", str(post_sid))]))])
                return
            port_target = newest_bridge_port()
            if not port_target:
                back(tr("resume_no_bridge", lang), 502)
                return
            resumed = True
            body = urlencode([("file", str(path))]).encode()
        if not port_target:
            # Never fall back to BRIDGE_PORT: that is a different process, or nothing
            back(tr("session_no_bridge", lang), 502)
            return
        # "+ new session" opens a terminal window elsewhere; which session it becomes is
        # only known once that process registers, so remember who was already live.
        new_dir, before_sids = "", set()
        if action == "new":
            try:
                new_dir = (parse_qs(body.decode("utf-8", "replace")).get("dir") or [""])[0]
            except Exception:
                new_dir = ""
            before_sids = set(live_bridges())
        img_field = []
        if action == "say" and b"image=" in body:
            try:
                img_field = parse_qs(body.decode("utf-8", "replace")).get("image") or []
            except Exception:
                img_field = []
        if action == "say" and any(v for v in img_field):
            # An old bridge ignores the image/mime fields and answers "没有输入内容" for
            # an image-only send (misleading: something WAS sent). Ask /state whether this
            # build advertises image support and say what to do instead. A None state means
            # the bridge did not answer at all: fall through so the normal 502 path runs.
            st = agent_state(port_target)
            if st is not None and not st.get("image"):
                self._send(json.dumps({"ok": False, "msg": tr("bridge_no_image", lang)},
                                      ensure_ascii=False).encode("utf-8"),
                           "application/json; charset=utf-8", 400, extra=extra)
                return
        target = "http://127.0.0.1:%d/act/%s" % (port_target, action)
        req = urllib.request.Request(target, data=body, method="POST")  # noqa: S310 - loopback bridge url, built here
        # forward credentials: the bridge gates on the same cookie
        if self.headers.get("Cookie"):
            # rebuilt from the server's own token: a client Cookie header must not
            # travel to the bridge (or anywhere a redirect might point)
            req.add_header("Cookie", "%s=%s" % (COOKIE, token()))
        req.add_header("User-Agent", self.headers.get("User-Agent") or "")
        # Always ask the bridge for JSON, whatever the browser sent: the outcome is
        # data (status + msg), while the bridge's HTML redirect leads to a /done/
        # page this proxy would have to scrape for the message.
        req.add_header("Accept", "application/json")
        # the bridge answers in the language the page is being read in
        req.add_header("X-Eink-Lang", lang)
        js_client = "json" in (self.headers.get("Accept") or "").lower()
        if body:
            req.add_header("Content-Type",
                           self.headers.get("Content-Type") or "application/x-www-form-urlencoded")
        opener = _bridge_opener()
        status, resp_body, resp_headers = 502, b"", []
        try:
            with opener.open(req, timeout=10) as resp:
                resp_body = resp.read()
                status = 200
                resp_headers = [(k, v) for k, v in resp.getheaders()
                                if k.lower() in ("location", "content-type")]
        except urllib.error.HTTPError as err:
            status, resp_body = err.code, err.read()
            if err.headers.get("Location"):
                resp_headers = [("Location", err.headers["Location"])]
        except Exception as err:
            resp_body = tr("bridge_not_running", lang, err).encode("utf-8")
            status = 502
        log_action(ip, caps, action, status, post_sid)
        if action == "say" and status < 400 and body:
            # Recorded here, not in the browser: the page may be reloaded, or read on
            # another device, and the box's history should still be there.
            try:
                hist_text = (parse_qs(body.decode("utf-8", "replace")).get("text") or [""])[0]
            except Exception:
                hist_text = ""
            history_push(post_sid, hist_text)

        # A plain form post (no JS, or a page cached before the inline handler
        # existed) must not land on the bridge's own page with a manual 返回:
        # bounce it straight back to the session view with the outcome inline.
        payload = {}
        try:
            parsed = json.loads(resp_body.decode("utf-8"))
            if isinstance(parsed, dict):
                payload = parsed
        except Exception:
            payload = {}

        if status == 404 and (action == "new" or action in QUEUE_ACTIONS) and not payload:
            # An HTML 404 ("unknown action") is the old bridge: it predates this button
            # (a viewer is upgraded by a restart, a bridge only by /reload inside pi).
            # A JSON 404 is the bridge talking - "没有这条排队消息" after the item was
            # already delivered - and rewriting that into "bridge 是旧版" sent the reader
            # off to /reload while the queue was working fine.
            payload["msg"] = tr("bridge_old", lang)

        if action == "enter" and status < 400:
            # "/act/enter" is answered by the viewer itself: a running session in that
            # directory is entered directly (no reason to spawn a second pi there), and
            # only an idle directory is forwarded to the bridge's /act/new.
            pass
        if action == "new" and status < 400:
            # The bridge replies before the window is up, so the new session is not in
            # its answer: wait for that directory to register a session we had not seen.
            new_sid = wait_for_new_session_in(new_dir, before_sids)
            if new_sid:
                payload["sid"] = new_sid
                # the page is about to move there; a note about it would sit above the
                # input box of the new page until something else replaced it
                payload["msg"] = ""
                payload["quiet"] = True     # nothing to report: the page is moving
            else:
                payload["msg"] = str(payload.get("msg") or "") + " " + tr("new_session_failed", lang)

        if resumed and status < 400:
            # the resumed session keeps its id, so the page can simply move to it
            if wait_for_bridge(str(post_sid)):
                payload["sid"] = str(post_sid)
                payload["msg"] = ""
                payload["quiet"] = True
            else:
                payload["msg"] = str(payload.get("msg") or "") + " " + tr("resume_failed", lang)

        # The /status button posts natively (the page has no JS for it) and the bridge
        # answers its own HTML page. That is the one answer that is not JSON on purpose:
        # hand it to the browser untouched. Without this it fell into the redirect below
        # and came back as "已发送" - the status page was never shown.
        html_page = action == "status" and not payload and status < 400 and bool(resp_body)
        if not js_client and not html_page:
            what = u.path.rsplit("/", 1)[-1]
            text = str(payload.get("msg") or "").strip()
            if status >= 400 and text:
                text = tr("failed", lang) + text
            if not text:
                # older bridge build: no JSON body to quote
                text = {"approve": tr("allowed", lang), "deny": tr("denied", lang)}.get(what, tr("sent", lang))
                if status >= 400:
                    text = tr("failed_code", lang, status)
            if payload.get("sid"):
                # a session that was just created: land on it, not back on the old one.
                # No note there: "opening a window in ..." describes the page we are
                # leaving, and it would sit above the new page's input box.
                params = [("s", str(payload["sid"]))]
                if text and not payload.get("quiet"):
                    params.append(("msg", text[:60]))
                loc = "/?" + urlencode(params)
                self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [("Location", loc)])
                return
            if action in QUEUE_ACTIONS:
                # the reader was on the queue page: come back to it, with the outcome
                loc = "/queue?" + urlencode([("s", post_sid), ("msg", text[:60])])
                self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [("Location", loc)])
                return
            back_to = "/static?" + urlencode(keep + [("msg", text[:60])])
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [("Location", back_to)])
            return

        if payload:
            # the page's inline handler already speaks this shape
            self._send(json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                       "application/json; charset=utf-8", status, extra=extra)
            return
        if 300 <= status < 400 and resp_headers:
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + resp_headers)
            return
        ctype = dict(resp_headers).get("Content-Type", "text/html; charset=utf-8")
        self._send(resp_body or b"bridge error", ctype, status, extra=extra)

    def _do_get(self):
        u = urlparse(self.path)
        if u.path.startswith("/api/"):
            api.handle_get(self, _server_module())
            return
        q = parse_qs(u.query)
        if u.path in ("/favicon.ico", "/favicon.png"):
            self._send(FAVICON, "image/png", cache="public, max-age=86400")
            return
        if u.path == "/logo.png":
            self._send(LOGO, "image/png", cache="public, max-age=86400")
            return
        requested = (q.get("s") or [""])[0]
        caps = caps_for(self)
        kind = device_kind(self.headers.get("User-Agent") or "")
        # A bookmark from a trusted network must not 403 every poll on a network that
        # is not unlocked, and a read-only network may not *choose* another project's
        # history. Both drop ?s=; both then fall back to the session this viewer last
        # rendered, so the page stops hopping between running sessions.
        path, sid, gone = resolve_view(requested, caps)
        if not sid and path is not None:
            # nothing requested and nothing remembered (a fresh viewer): pin the id of
            # the session about to be rendered, or this page would re-derive "the"
            # session from view.json on every poll and follow another device's pick
            sid = str(session_meta(path).get("id") or "")
        port = bridge_port_for(sid) if sid else bridge_port_for(rendered_session_id())
        live_here = (sid in live_bridges()) if sid else bool(live_bridges())
        # What every later request from THIS page must carry. A page that does not
        # name its session re-derives "the" session on every poll, and there is only
        # one such slot for the whole viewer: another device browsing, or a new pi
        # session starting on the laptop, then swapped the conversation under the
        # reader. Naming the resolved id in the poll (and in the buttons, which take
        # the same id) makes each page follow its own session; view.json only decides
        # which session a page with no id at all lands on.
        keep = [(k, q[k][0]) for k in ("n", "think", "tools") if k in q]
        if caps == "full" and sid:
            keep.insert(0, ("s", sid))
        limit = qint(q, "n", 12, 1, 200)
        show_thinking = q.get("think", ["0"])[0] == "1"
        show_tools = q.get("tools", ["0"])[0] == "1"
        # 字号：?fs= 优先（一次性的链接），否则用 cookie 记住的选择，否则按屏幕取默认
        # ——Kindle 511px 宽、2.1dpr 的屏上 21 刚好；手机的 393px 屏上 17 才是 Safari
        # 自己的正文尺寸，21 会只剩十七八个字一行。
        fs_cookie = parse_cookies(self.headers.get("Cookie") or "").get(FONT_COOKIE, "")
        fs_default = FS_DEFAULT_PHONE if kind == "phone" else FS_DEFAULT_OTHER
        try:
            fs_default = max(10, min(48, int(fs_cookie)))
        except Exception:
            pass
        if q.get("fs"):
            fs = qint(q, "fs", fs_default, 10, 48)
            fs_one_shot = True
        else:
            fs = fs_default
            fs_one_shot = False
        lang = lang_of(self)
        hint = ('<div class="body dim">%s</div>' % esc(tr("readonly_hint", lang))
                if caps != "full" else "")
        # Carried into render() so it lands inside the polled fragment: /data never
        # repaints #acts, so a notice only in the shell would not show up.
        gone_note = tr("gone_notice", lang, gone[:8]) if gone else ""
        dark = self._dark()
        css = page_css(fs, dark, kind)
        head = (viewport_meta(kind)
                + '<meta name="theme-color" content="%s">' % theme_color(dark, kind))

        if os.environ.get("EINK_LOG_UA"):
            # log once per (ip, user-agent): the page polls every 2.5s, and logging
            # every request would grow the file by hundreds of lines a minute
            seen = (client_ip(self), self.headers.get("User-Agent", "-"))
            if seen not in _UA_SEEN:
                _UA_SEEN.add(seen)
                print("UA %s %s" % seen, flush=True)

        if u.path == "/whois":
            # n = nonce from the device. With it, prove we know the token without ever
            # sending it: a rogue host on the LAN can answer "/whois" too, and the device
            # would otherwise hand it the token (it appends ?k= to whatever it finds).
            nonce = (q.get("n") or [""])[0][:64]
            proof = ""
            if nonce:
                proof = " " + hmac.new(token().encode(), nonce.encode(), hashlib.sha256).hexdigest()[:32]
            self._send(("PI-EINK %d" % PORT + proof).encode("utf-8"),
                       "text/plain; charset=utf-8")
            return

        if u.path == "/healthz":
            # Before the token gate on purpose: a phone (or eink-link) needs one URL that
            # proves "this host answers" without holding a credential. Says nothing else.
            self._send(b"ok\n", "text/plain; charset=utf-8", extra=[])
            return

        ok, extra, reason = self._authorized(q)
        if not ok:
            self._send(auth_page("denied: %s" % esc(reason), self._dark(), self._kind()).encode("utf-8"),
                       "text/html; charset=utf-8", 403)
            return
        if fs_one_shot:
            # `?fs=` is a one-shot link (the A-/A+ buttons use /fs instead): the cookie
            # has to ride on a response the gate already approved, and `extra` only
            # exists after _authorized - reading it here used to raise NameError.
            extra = extra + [("Set-Cookie", "%s=%d; Path=/; Max-Age=%d; SameSite=Lax"
                              % (FONT_COOKIE, fs, COOKIE_MAX_AGE))]
        if not self._otp_gate(q, extra):
            return

        # The only writer of view.json: whatever this page is about to show becomes
        # "the session" a page with no id of its own lands on.
        if u.path == "/" and path is not None:
            remember_sid(sid or str(session_meta(path).get("id") or ""))

        # A page opened by a bare URL (a bookmark, or the address bar after a
        # reboot) gets the resolved id pinned into its address once, so the URL in
        # the bar is the session on screen - and stays that session after a reload.
        # Read-only networks skip this on purpose: ?s= is dropped there, so the
        # redirect would loop.
        if not requested and caps == "full" and u.path == "/" and sid:
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [
                ("Location", "/?" + urlencode(keep))])
            return
        if caps != "full" and u.path in ("/sessions", "/new"):
            self._send(auth_page(tr("list_locked", lang), self._dark(), self._kind()).encode("utf-8"),
                       "text/html; charset=utf-8", 403, extra=extra)
            return
        if u.path == "/lang":
            want = (q.get("l") or ["en"])[0]
            if want not in ("zh", "en"):
                want = "en"
            keep_lang = [(k, q[k][0]) for k in ("n", "think", "tools", "s") if k in q]
            back = "/?" + urlencode(keep_lang) if keep_lang else "/"
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [
                ("Location", back),
                ("Set-Cookie", "%s=%s; Path=/; Max-Age=31536000; SameSite=Lax" % (LANG_COOKIE, want)),
            ])
            return

        if u.path == "/fs":
            # 字号没有输入框：两个链接就够，改动写进 cookie，之后每个页面都跟着变。
            # The starting point is the same default the page uses: it used to be a
            # fixed 21, so the first A- on a phone (default 17) made the text BIGGER.
            cur = (FS_DEFAULT_PHONE if device_kind(self.headers.get("User-Agent") or "") == "phone"
                   else FS_DEFAULT_OTHER)
            try:
                cur = int(parse_cookies(self.headers.get("Cookie") or "").get(FONT_COOKIE, str(cur)))
            except Exception:
                pass
            try:
                step = int((q.get("d") or ["0"])[0])
            except Exception:
                step = 0
            want = max(10, min(48, cur + step))
            keep_fs = [(k, q[k][0]) for k in ("n", "think", "tools", "s") if k in q]
            nxt = (q.get("next") or [""])[0]
            if keep_fs:
                back = "/?" + urlencode(keep_fs)
            elif nxt.startswith("/") and not nxt.startswith("//"):
                # /home or /menu: without this the redirect to "/" makes the viewer pick
                # "the newest session" and the reader lands somewhere else entirely.
                back = nxt
            else:
                back = "/"
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [
                ("Location", back),
                ("Set-Cookie", "%s=%d; Path=/; Max-Age=%d; SameSite=Lax"
                               % (FONT_COOKIE, want, COOKIE_MAX_AGE)),
            ])
            return

        if u.path == "/theme":
            want = (q.get("d") or ["1"])[0] == "1"
            keep_dark = [(k, q[k][0]) for k in ("n", "think", "tools", "s") if k in q]
            back = "/?" + urlencode(keep_dark) if keep_dark else "/"
            self._send(b"", "text/html; charset=utf-8", 303, extra=extra + [
                ("Location", back),
                ("Set-Cookie", "piedark=%d; Path=/; Max-Age=31536000; SameSite=Lax" % (1 if want else 0)),
            ])
            return

        if u.path.startswith("/done/"):
            # rebuilt from validated parts: the bridge only knows /done/<key>?m=
            done_key = quote(u.path[len("/done/"):].split("?", 1)[0], safe="")
            done_msg = (q.get("m") or [""])[0]
            target = "http://127.0.0.1:%d/done/%s?%s" % (bridge_port(), done_key,
                                                         urlencode({"m": done_msg}))
            req = urllib.request.Request(target)  # noqa: S310 - loopback bridge url, built here
            if self.headers.get("Cookie"):
                # authenticate to the bridge, but never relay an arbitrary client
                # Cookie header onto a hop the viewer did not choose
                req.add_header("Cookie", "%s=%s" % (COOKIE, token()))
            req.add_header("User-Agent", self.headers.get("User-Agent") or "")
            try:
                with _bridge_opener().open(req, timeout=10) as resp:
                    self._send(resp.read(), "text/html; charset=utf-8", extra=extra)
            except Exception:
                self._send(auth_page(tr("bridge_not_running_short", lang), self._dark(), self._kind()).encode("utf-8"),
                           "text/html; charset=utf-8", 502, extra=extra)
            return

        if u.path == "/glyphs":
            groups = [
                (tr("glyphs_braille", lang), "\u280b \u2819 \u2839 \u2838 \u283c \u2834 \u2826 \u2827 \u2807 \u280f"),
                (tr("glyphs_quadrant", lang), "\u25f0 \u25f3 \u25f2 \u25f1"),
                (tr("glyphs_half", lang), "\u25d0 \u25d3 \u25d1 \u25d2"),
                (tr("glyphs_triangle", lang), "\u25e2 \u25e3 \u25e4 \u25e5"),
                ("ASCII", "[|] [/] [-] [\\]"),
            ]
            body = "".join(
                '<div style="margin:14px 0"><span style="font-size:20px">%s</span><br>'
                '<span style="font-size:44px">%s</span></div>' % (esc(name), esc(chars))
                for name, chars in groups)
            page = ("<!DOCTYPE html><html><head>"
                    '<meta name="viewport" content="width=device-width, initial-scale=1">'
                    "<style>body{font-family:sans-serif;background:#fff;color:#000;padding:16px}"
                    "div{border-bottom:1px solid #000}</style></head><body>"
                    "<p>%s</p>%s</body></html>" % (esc(tr("glyphs_prompt", lang)), body))
            self._send(page.encode("utf-8"), "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/diag":
            # Any query key: the page reports taps, outcomes and JS errors here, since
            # a Kindle has no console. Everything in it is attacker-controlled text,
            # so values are stripped of control characters (a %0A would forge log
            # lines) and one peer can only add a line every few seconds.
            ip = client_ip(self)
            if not _diag_allow(ip):
                self._send(b"slow down", "text/plain; charset=utf-8", 429, extra=extra)
                return
            vals = {}
            for k, v in list(q.items())[:10]:
                vals[_diag_clean(k, 20)] = _diag_clean((v or [""])[0], 60)
            line = "%s\tip=%s\t%s\tua=%s" % (
                time.strftime("%H:%M:%S"), ip,
                " ".join("%s=%s" % (k, v) for k, v in vals.items()),
                _diag_clean(self.headers.get("User-Agent") or "", 60))
            seen = _diag_seen()
            key = line.split("\t", 1)[1]
            if key not in seen:
                seen.add(key)
                append_bounded(DIAG_LOG, line)
            self._send(b"ok", "text/plain; charset=utf-8", extra=extra)
            return

        if u.path == "/bglog":
            tid = (q.get("id") or [""])[0]
            back = "/" + (("?s=" + quote(sid, safe="")) if sid else "")
            text = bg_logs(port, tid) if tid else None
            if text is None:
                self._send(bg_logs_page(tr("bg_logs_fail", lang), back, self._dark(),
                                        kind, lang).encode("utf-8"),
                           "text/html; charset=utf-8", 404, extra=extra)
                return
            self._send(bg_logs_page(text, back, self._dark(), kind, lang).encode("utf-8"),
                       "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/img":
            entry = (q.get("e") or [""])[0]
            try:
                bidx = int((q.get("b") or [""])[0])
            except Exception:
                bidx = -1
            img = image_bytes_for(path, entry, bidx)
            if img is None:
                self._send(b"not found", "text/plain; charset=utf-8", 404, extra=extra)
                return
            self._send(img[0], img[1], extra=extra, cache="private, max-age=3600")
            return

        if u.path == "/hist":
            # The reader's own past commands for this session, newest first. Served
            # from disk so it survives a reload and is identical on every device.
            # Same notion of "the session on screen" as the POST routing below, or the
            # list read back would not be the list the box wrote.
            hist_sid = ((q.get("s") or [""])[0] if caps_for(self) == "full" else "") or rendered_session_id()
            items = history_list(hist_sid)
            if not items:
                # 没在这个页面上发过指令（会话是从电脑上驱动的）：↑ 不能是个死按钮
                hist_path = session_path_by_id(hist_sid)
                if hist_path is not None:
                    items = past_user_messages(hist_path)
            self._send(json.dumps({"items": items}, ensure_ascii=False).encode("utf-8"),
                       "application/json; charset=utf-8", extra=extra)
            return

        if u.path == "/slash":
            # 输入框里打 / 时的实时候选。命令名与模型池都只存在于 pi 进程（模型 registry、
            # 已注册的 extension/prompt/skill 命令），所以问的是页面正在看的那个会话的
            # bridge，不是 viewer 自己算；没有 bridge / 旧 bridge → 空列表，不当报错。
            text = (q.get("q") or [""])[0][:120]
            items = bridge_suggest(port, text) if caps == "full" else None
            self._send(json.dumps({"items": items or []}, ensure_ascii=False).encode("utf-8"),
                       "application/json; charset=utf-8", extra=extra)
            return

        if u.path == "/data":
            meta = {}
            digest, frag, status, foot, items, busy = render(path, limit, show_thinking, show_tools, port, dark, sid, caps,
                                                              note=gone_note, lang=lang, meta=meta, kind=kind)
            queued = meta.get("queued", 0)
            # 手机专属：「现在在干什么」那一行（工具/决策）。它不参与 digest —— 每次轮询
            # 在 same 响应里也带上，客户端单独更新那个元素，转录没变就不重刷整页。
            activity = meta.get("activity", "") if kind == "phone" else ""
            # A poll that changes nothing is the common case (idle window, or a long
            # agent turn). The full fragment is 14-26 KB and it used to cross the link
            # every tick - 1.4 MB/min from this machine's own access log, over a
            # 250ms/12%-loss tunnel. `v` is the digest the client already has: if it
            # still matches, nothing needs to travel but this.
            if (q.get("v") or [""])[0] == digest:
                self._send(json.dumps({"v": digest, "same": True, "busy": busy,
                                       "queued": queued, "activity": activity,
                                       "spin": list(SPIN)}).encode("utf-8"),
                           "application/json; charset=utf-8", extra=extra)
                return
            payload = json.dumps({"v": digest, "html": frag, "status": status, "foot": foot,
                                  "items": [{"k": k, "h": h} for k, h in items],
                                  "busy": busy, "queued": queued, "activity": activity,
                                  "spin": list(SPIN)},
                                 ensure_ascii=False)
            self._send(payload.encode("utf-8"), "application/json; charset=utf-8", extra=extra)
            return


        qs = ("?" + "&".join("%s=%s" % (k, quote(str(v), safe="")) for k, v in keep) + "&") if keep else "?"

        note = (q.get("msg") or [""])[0]
        note_html = ('<div id="note">%s</div>' % esc(note[:40])) if note else ""

        if u.path in ("/queue", "/queue/edit"):
            # The queue belongs to the session this page names (the same id the poll and
            # the buttons carry), and its content comes from that session's bridge: the
            # viewer keeps no queue state of its own.
            suffix = ("?s=" + quote(sid, safe="")) if sid else ""
            got = bridge_queue(port)
            note_msg = (q.get("msg") or [""])[0][:60]
            if u.path == "/queue/edit":
                # the way back from an edit is the queue it came from, not the session
                back_path = "/queue" + suffix
                back_label = "queue_back"
                refresh = ""
            else:
                back_path = ("/?" + urlencode(keep)) if keep else "/"
                back_label = "back_to_session"
                # No meta refresh on this page: it shares the add box with the list, and a
                # reload would wipe what the reader is typing. One tap re-reads instead.
                refresh = (' \u00b7 <a href="/queue%s">%s</a>'
                           % (suffix, esc(tr("queue_refresh", lang))))
            body = ('<div class="body"><a href="%(back_url)s">%(back)s</a>%(refresh)s</div>'
                    '%(note)s%(queue)s')
            if got is None:
                # a bridge that answers /state but not /queue is an older build, not a
                # session that is gone: saying "not running" sends the reader hunting a
                # pi process that is right there
                stale = agent_state(port) is not None
                inner = '<div class="body dim">%s</div>' % esc(
                    tr("queue_stale" if stale else "queue_no_bridge", lang))
            elif u.path == "/queue/edit":
                want = (q.get("i") or [""])[0]
                pos, item = next(((n + 1, x) for n, x in enumerate(got[0])
                                  if str(x.get("i")) == want), (0, None))
                inner = (queue_edit_html(int(item["i"]), str(item.get("text") or ""),
                                         sid, lang, pos=pos)
                         if item else '<div class="body dim">%s</div>' % esc(tr("queue_empty", lang)))
            else:
                inner = queue_html(got[0], got[1], sid, caps, lang, armed=got[2])
            page = ("<!DOCTYPE html><html><head>%(head)s"
                    '<link rel="icon" type="image/png" href="/favicon.png">'
                    "<style>%(css)s</style></head><body>"
                    '<div id="wrap">%(body)s</div></body></html>')
            self._send((page % {"css": css, "head": head, "body": body % {
                "back_url": esc(back_path),
                "back": esc(tr(back_label, lang)),
                "refresh": refresh,
                "note": ('<div id="note">%s</div>' % esc(note_msg)) if note_msg else "",
                "queue": inner}}).encode("utf-8"),
                       "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/idle":
            self._send(idle_page().encode("utf-8"), "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/menu":
            nxt = (q.get("next") or ["/home"])[0]
            css = page_css(fs, dark, kind, HOME_CSS
                           + "body { margin: 0; }"
                           + "#home form { padding: 16px 10px 20px; }"
                           + "#home form input { display: block; width: 100%; font-size: 15px; "
                             "padding: 9px 10px; border: 2px solid #000; margin: 0 0 10px 0; "
                             "-webkit-box-sizing: border-box; box-sizing: border-box; "
                             "background: #fff; color: #000; }"
                           + "#home form button { display: block; width: 100%; font-size: 16px; "
                             "padding: 11px; border: 2px solid #000; background: #fff; color: #000; }")
            page = ("<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
                    "%s<style>%s</style></head><body>%s</body></html>"
                    % (head, css, menu_html(lang, nxt)))
            self._send(page.encode("utf-8"), "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/home":
            # 设备的主屏：logo + 项目列表。只读网络也能看，但不给"进入"的表单按钮
            # ——那是动作，和 /new 一样的规矩。
            page = home_page(lang, sid if caps == "full" else "", fs, dark, kind)
            if caps != "full":
                page = page.replace('<form method="POST"', '<form onsubmit="return false" method="POST"')
            self._send(page.encode("utf-8"), "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/new":
            # Step two of "+ new session": which project. The rows are POSTs to
            # /act/new?s=<that project's live session>, i.e. the process that will host
            # the new conversation.
            page = ("<!DOCTYPE html><html><head>%(head)s"
                    '<link rel="icon" type="image/png" href="/favicon.png">'
                    "<style>%(css)s</style></head><body>"
                    '<div id="wrap"><div class="body"><a href="/sessions?s=%(sid)s">%(back)s</a></div>'
                    '<div class="body"><b>%(title)s</b></div>%(list)s</div></body></html>')
            self._send((page % {"css": css, "head": head, "sid": quote(sid, safe=""),
                                "back": esc(tr("sessions", lang)),
                                "title": esc(tr("new_session", lang)),
                                "list": new_session_html(sid, lang)}).encode("utf-8"),
                       "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/sessions":
            # The way back is the session this picker was opened from, not "whatever the
            # viewer rendered last": with two devices in use that is the other one's pick.
            back_path = ("/?" + urlencode(keep)) if keep else "/"
            # /resume semantics: the sessions of the project this page belongs to.
            here = session_meta(path).get("cwd") if path is not None else ""
            page = ("<!DOCTYPE html><html><head>%(head)s"
                    '<link rel="icon" type="image/png" href="/favicon.png">'
                    "<style>%(css)s</style></head><body>"
                    '<div id="wrap"><div class="body"><a href="%(back_url)s">%(back)s</a></div>'
                    "%(list)s</div></body></html>")
            self._send((page % {"css": css, "head": head, "list": sessions_html(lang, sid, str(here or "")),
                                "back_url": esc(back_path),
                                "back": esc(tr("back_to_session", lang))}).encode("utf-8"),
                       "text/html; charset=utf-8", extra=extra)
            return

        if u.path == "/static":
            digest, frag, status, foot, items, busy = render(path, limit, show_thinking, show_tools, port, dark, sid, caps,
                                                              note=gone_note, lang=lang, kind=kind)
            page = ("<!DOCTYPE html><html><head>"
                    '<meta http-equiv="refresh" content="15">'
                    "%(head)s"
                    '<link rel="icon" type="image/png" href="/favicon.png">'
                    "<style>%(css)s</style></head><body>"
                    '<div id="top">%(status)s</div><div id="wrap">%(frag)s<div id="acts">%(acts)s</div></div>'
                    '<div id="foot">%(foot)s</div></body></html>')
            self._send((page % {"css": css, "head": head, "status": status,
                               "acts": note_html + hint + acts_html(live_here, sid, caps, lang, kind),
                               "frag": frag, "foot": foot}).encode("utf-8"),
                       "text/html; charset=utf-8", extra=extra)
            return

        i18n = json.dumps({"sent": tr("sent", lang), "failed": tr("failed", lang),
                           "timeout": tr("js_timeout", lang),
                           "netError": tr("js_net_error", lang),
                           "noHistory": tr("js_no_history", lang),
                           "queueWait": tr("js_queue_pending", lang),
                           "photoFail": tr("photo_fail", lang),
                           "photoBig": tr("photo_big", lang),
                           "askNeed": tr("ask_need", lang)}, ensure_ascii=False)
        self._send((SHELL % {"css": css, "acts": note_html + hint + acts_html(live_here, sid, caps, lang, kind),
                            "qs": qs, "i18n": i18n,
                            "viewport": viewport_meta(kind),
                            "bodyclass": ' class="phone"' if kind == "phone" else "",
                            "activity": '<div id="activity"></div>' if kind == "phone" else "",
                            "themecolor": theme_color(dark, kind)}).encode("utf-8"),
                   "text/html; charset=utf-8", extra=extra)


def git_head() -> str:
    """Short HEAD of the checkout this file lives in, without spawning git."""
    try:
        root = Path(__file__).resolve().parent.parent
        ref = (root / ".git/HEAD").read_text().strip()
        if ref.startswith("ref:"):
            return (root / ".git" / ref.split(":", 1)[1].strip()).read_text().strip()[:7]
        return ref[:7]
    except Exception:
        return "?"


DISCOVERY_PORT = int(os.environ.get("EINK_DISCOVERY_PORT", "8099"))
DISCOVERY_ASK = b"PI-EINK-DISCOVER?"
_DISCOVERY_SEEN = [0]
DISCOVERY_ANSWER = b"PI-EINK-HERE"


def discovery_answer(payload: bytes, tcp_port: int = PORT) -> bytes:
    """What to reply to a broadcast probe, or b"" to stay quiet.

    The reader device cannot resolve .local (no mDNS on Android 4.4) and must not depend
    on a router-reserved address, so it broadcasts and uses the *source* address of the
    reply: whoever answered is the machine to load the page from. That means this side
    never has to know its own LAN address.
    """
    if payload.strip() != DISCOVERY_ASK:
        return b""
    return DISCOVERY_ANSWER + b" " + str(int(tcp_port)).encode()


def discovery_loop(port: int = DISCOVERY_PORT, tcp_port: int = PORT):
    """Answer LAN probes forever. One datagram in, one out - no state to corrupt."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind(("", port))
    except Exception as exc:
        print("discovery: cannot bind udp/%d (%s)" % (port, exc), flush=True)
        return
    print("discovery: answering broadcasts on udp/%d" % port, flush=True)
    while True:
        try:
            data, peer = sock.recvfrom(256)
        except Exception:
            continue
        answer = discovery_answer(data, tcp_port)
        if not answer:
            if _DISCOVERY_SEEN[0] < 5:
                _DISCOVERY_SEEN[0] += 1
                print("discovery: ignored %r from %s" % (data[:40], peer[0]), flush=True)
            continue
        if _DISCOVERY_SEEN[0] < 5:
            _DISCOVERY_SEEN[0] += 1
            print("discovery: answered %s" % (peer[0],), flush=True)
        try:
            sock.sendto(answer, peer)
        except Exception:
            pass


def startup_e2ee() -> None:
    """启动 E2EE：有 cryptography 时确保静态密钥已生成；required 且不可用则 fail-closed 退出。"""
    if e2ee.startup(_server_module()):
        return
    stamp = time.strftime("%H:%M:%S")
    if e2ee.required():
        print(
            "%s FATAL E2EE is required but unavailable "
            "(install cryptography into ~/.pi/eink/pydeps; or set "
            "EINK_E2EE_LEGACY_PLAINTEXT=1 for legacy plaintext compatibility)" % stamp,
            flush=True,
        )
        raise SystemExit(2)
    print(
        "%s e2ee disabled (legacy plaintext allowed by "
        "EINK_E2EE_LEGACY_PLAINTEXT=1)" % stamp,
        flush=True,
    )


def main():
    startup_e2ee()
    load_fails()
    threading.Thread(target=discovery_loop, daemon=True).start()
    # APNs push watcher: one line at startup whether enabled or disabled; a
    # missing credential never stops the viewer from serving pages.
    push.start_watcher(_server_module())
    supervisor.start_watcher(_server_module())
    control_cards.start_watcher(_server_module())
    control_cards.start_daily_watcher(_server_module())
    autoloop.start_watcher(_server_module())
    # A restart can fail to bind for a while: the previous instance left sockets in
    # CLOSE_WAIT, and launchd's KeepAlive then restarts in a tight loop - during which the
    # device sees "connection refused" and shows the retry page. Retry here instead, so a
    # restart is a few seconds of waiting rather than a storm of dying processes.
    srv = None
    for attempt in range(20):
        try:
            srv = ThreadingHTTPServer((BIND, PORT), Handler)
            break
        except OSError as exc:
            if attempt == 0:
                print("port %d busy (%s), waiting for the old instance to let go" % (PORT, exc), flush=True)
            time.sleep(1)
    if srv is None:
        raise SystemExit("could not bind %s:%d after 20s" % (BIND, PORT))
    print("listening on http://%s:%d/ (file: %s, rev: %s, session: %s)"
          % (BIND, PORT, Path(__file__).resolve(), git_head(), newest_session()), flush=True)
    # Warm the expensive home-workbench caches (main-session index + recent summaries
    # + live session summaries) before accepting clients so the first Home entry is
    # instant instead of paying the cold index/file-parse cost on its request.
    api.prewarm_workbench_caches(srv)
    srv.serve_forever()


if __name__ == "__main__":
    main()
