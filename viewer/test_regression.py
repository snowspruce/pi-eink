"""回归契约集：把「已经确认、不能改坏」的行为钉死。

不是再测一遍实现，而是每一条断言都对应一个用户可见的验收标准或一条安全不变量。
这里的用例变红 = 有人改了契约，先确认那是故意的（并改这份契约），再往下走。

跑法：
    npm run test:regression          # 扩展 + 全部 viewer（含本文件）
    python3 -m unittest viewer/test_regression.py   # 只跑契约层

覆盖四块：
  1. 手机 / 墨水屏两套样式互斥 —— 手机炭灰 + 可点，墨水屏仍是纯黑白
  2. 可读性不变量 —— 对比度（WCAG AA）、触摸目标 ≥ 40px、输入框 ≥ 16px
  3. 页面骨架与协议形状 —— 客户端 JS 依赖的 id、/data 字段、/otp 表单
  4. 安全不变量 —— 只读网络不能动作、错码 403、主题/字号/语言开关的 cookie 语义
"""

import json
import pathlib
import re
import shutil
import sys
import tempfile
import threading
import unittest
import urllib.parse
from http.server import ThreadingHTTPServer
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import test_http as ht  # noqa: E402  (brings in test_server's temp HOME first)

server = ht.server
IPHONE_UA = ht.IPHONE_UA
KINDLE_UA = ht.KINDLE_UA

HEX = re.compile(r"#[0-9a-fA-F]{3,6}\b")
SID = "aaaabbbb-1111-2222-3333-444455556666"    # test_server 种的那个会话


# ---------------------------------------------------------------- WCAG helpers
def _lum(color: str) -> float:
    """Relative luminance of #rrggbb (WCAG 2.x)."""
    h = color.lstrip("#")
    if len(h) == 3:
        h = "".join(c * 2 for c in h)
    parts = []
    for i in (0, 2, 4):
        c = int(h[i:i + 2], 16) / 255.0
        parts.append(c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4)
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]


def _contrast(fg: str, bg: str) -> float:
    a, b = _lum(fg), _lum(bg)
    hi, lo = max(a, b), min(a, b)
    return (hi + 0.05) / (lo + 0.05)


def _rule(css: str, selector: str) -> str:
    """Last `selector { ... }` in a sheet (last wins, like the cascade)."""
    found = re.findall(re.escape(selector) + r"\s*\{([^}]*)\}", css)
    return found[-1] if found else ""


def _prop(rule: str, name: str) -> str:
    m = re.search(r"(?:^|;)\s*" + re.escape(name) + r"\s*:\s*([^;]+)", rule)
    return m.group(1).strip() if m else ""


def _color(value: str) -> str:
    """#abc / #aabbcc -> #aabbcc; "" when there is no colour in the value."""
    m = HEX.search(value or "")
    if not m:
        return ""
    h = m.group(0).lower()
    if len(h) == 4:
        h = "#" + "".join(c * 2 for c in h[1:])
    return h


# ------------------------------------------------------------- 1. 两套样式互斥
class DeviceSheets(unittest.TestCase):
    """手机和墨水屏是两套互斥的表，不是一套表打补丁。"""

    def test_the_phone_page_carries_the_phone_sheet(self):
        phone = server.page_css(17, False, "phone")
        self.assertIn("border-radius: 10px", phone)          # phone-only token
        self.assertIn("-webkit-text-size-adjust: none", phone)   # 共享底板还在

    def test_the_kindle_page_never_gets_the_phone_sheet(self):
        for dark in (False, True):
            kindle = server.page_css(21, dark, "kindle")
            self.assertNotIn("#1c1c1e", kindle)
            self.assertNotIn("border-radius: 10px", kindle)
            self.assertNotIn("viewport-fit", server.viewport_meta("kindle"))

    def test_kindle_night_mode_stays_pure_black_and_white(self):
        self.assertIn("body { background: #000; color: #fff; }", server.DARK_CSS)
        self.assertNotIn("1c1c1e", server.DARK_CSS.lower())

    def test_the_e_ink_sheet_keeps_its_measured_fixes(self):
        # 这些都是踩过的坑（DEVELOPMENT 19 / 31），不是可以顺手删掉的装饰
        self.assertIn("-webkit-text-size-adjust: none", server.CSS)
        self.assertIn("li { margin: 2px 0; word-wrap: break-word;", server.CSS)
        self.assertIn("#result:empty { display: none; }", server.CSS)

    def test_the_two_kinds_do_not_share_the_night_palette(self):
        phone_night = _color(_prop(_rule(server.PHONE_DARK_CSS, "body"), "background"))
        self.assertTrue(phone_night)
        self.assertNotEqual(phone_night, "#000000")

    def test_phone_night_background_is_charcoal(self):
        """深炭灰，不是纯黑（OLED 上纯黑会把卡片边界一起吃掉），也不是亮灰。"""
        bg = _color(_prop(_rule(server.PHONE_DARK_CSS, "body"), "background"))
        lum = _lum(bg)
        self.assertGreater(lum, 0.004, "太接近纯黑了: %s" % bg)
        self.assertLess(lum, 0.05, "炭灰过头了: %s" % bg)

    def test_otp_and_credential_pages_follow_the_same_palette(self):
        self.assertIn("background:#1c1c1e", server.otp_page("s", True, "", "zh", "phone"))
        self.assertIn("background:#000", server.otp_page("s", True, "", "zh", "kindle"))
        self.assertIn("background:#fff", server.otp_page("s", False, "", "zh", "phone"))
        self.assertIn("background:#1c1c1e", server.auth_page("x", True, "phone"))
        self.assertIn("background:#000", server.auth_page("x", True, "kindle"))


# --------------------------------------------------------- 2. 可读性不变量
class Readability(unittest.TestCase):
    """对比度 / 触摸目标 / 输入框字号 —— 改样式时最先被波及的三条。"""

    # (样式表, 选择器, 前景属性, 背景属性, 最低对比度)
    PAIRS = [
        ("PHONE_DARK_CSS", "body", "color", "background", 7.0),
        ("PHONE_DARK_CSS", ".dim", "color", "page", 4.5),
        ("PHONE_DARK_CSS", "#bar", "color", "page", 4.5),
        ("PHONE_DARK_CSS", "#bar a", "color", "page", 4.5),
        ("PHONE_DARK_CSS", "code", "color", "background", 4.5),
        ("PHONE_DARK_CSS", "pre", "color", "background", 4.5),
        ("PHONE_DARK_CSS", ".role.assistant", "color", "background", 4.5),
        ("PHONE_DARK_CSS", ".role.user", "color", "background", 4.5),
        ("PHONE_CSS", ".dim", "color", "page_light", 4.5),
        ("PHONE_CSS", "#bar a", "color", "page_light", 4.5),
        ("PHONE_CSS", ".role.assistant", "color", "background", 4.5),
        ("PHONE_CSS", ".role.user", "color", "background", 4.5),
        ("PHONE_CSS", ".msg .mono.dim", "color", "background", 4.5),
        ("PHONE_DARK_CSS", ".msg .mono.dim", "color", "background", 4.5),
        ("PHONE_CSS", ".role.assistant:has(.spin)", "color", "background", 4.5),
        ("PHONE_DARK_CSS", ".role.assistant:has(.spin)", "color", "background", 4.5),
        ("PHONE_CSS", "#picprev.on", "color", "page_light", 4.5),
        ("PHONE_CSS", ".upimgcap", "color", "page_light", 4.5),
        ("PHONE_CSS", ".todo-row.done .todo-subj", "color", "page_light", 4.5),
        ("PHONE_CSS", ".todo-row.todo-more .todo-subj", "color", "page_light", 4.5),
        ("PHONE_CSS", ".wf-row.wf-more .wf-name", "color", "page_light", 4.5),
        ("PHONE_DARK_CSS", ".askcustom::placeholder", "color", "page", 4.5),
    ]

    def _bg(self, table: str, css: str, selector: str, prop: str, fallback: str) -> str:
        if prop == "page":
            return _color(_prop(_rule(css, "body"), "background")) or "#1c1c1e"
        if prop == "page_light":
            return "#ffffff"
        return _color(_prop(_rule(css, selector), prop)) or fallback

    def test_text_meets_wcag_aa_on_both_palettes(self):
        for table, selector, fg_prop, bg_prop, floor in self.PAIRS:
            css = getattr(server, table)
            rule = _rule(css, selector)
            fg = _color(_prop(rule, fg_prop))
            self.assertTrue(fg, "%s %s has no %s" % (table, selector, fg_prop))
            bg = self._bg(table, css, selector, bg_prop, "")
            ratio = _contrast(fg, bg)
            with self.subTest(table=table, selector=selector):
                self.assertGreaterEqual(
                    ratio, floor,
                    "%s %s: %s on %s = %.2f (< %.1f)" % (table, selector, fg, bg, ratio, floor))

    def test_the_night_surfaces_are_not_pure_black(self):
        css = server.PHONE_DARK_CSS
        for selector in ("body", "#bar", "#pending", "#acts button, .btn"):
            bg = _color(_prop(_rule(css, selector), "background"))
            self.assertTrue(bg, selector)
            self.assertNotEqual(bg, "#000000", "%s is pure black again" % selector)

    def test_primary_touch_targets_are_at_least_40px(self):
        css = server.PHONE_CSS
        for selector in ("#acts button, .btn", "#acts .resume .btn", "#acts #picbtn",
                         "#picprev button", ".bgsmall"):
            height = _prop(_rule(css, selector), "min-height").replace("px", "")
            self.assertGreaterEqual(float(height or 0), 40, selector)

    def test_inputs_never_trigger_the_ios_zoom(self):
        """iOS Safari 在输入框字号 < 16px 时会把整页放大，这是实测过的坑。"""
        css = server.PHONE_CSS
        for selector in ("#acts #sayform textarea, #acts #sayform input", "#qadd textarea",
                         "#home form input, #home form button", ".askcustom"):
            size = _prop(_rule(css, selector), "font-size").replace("px", "")
            self.assertGreaterEqual(float(size or 0), 16, selector)

    def test_the_footer_links_have_a_real_tap_area(self):
        link = _rule(server.PHONE_CSS, "#bar a")
        self.assertIn("padding", link)
        self.assertNotIn("display: none", link)

    def test_the_acts_row_wraps_on_a_phone_and_not_on_the_kindle(self):
        self.assertIn("white-space: normal", _rule(server.PHONE_CSS, "#acts"))
        self.assertIn("white-space: nowrap", _rule(server.CSS, "#acts"))

    def test_the_running_indicator_is_a_dot_matrix_on_a_phone_only(self):
        """执行中的转圈是给水墨屏的：4 帧 ASCII 文字每 700ms 重写两个字符。
        手机上这串字读起来就是坏掉的文本，所以 phones 隐藏字形、改用 CSS 点阵扫描；
        水墨屏那边一个动画也不能有（持续重绘 = 持续耗电）。"""
        self.assertIn("@keyframes pieink-scan", server.PHONE_CSS)
        self.assertIn(".spin { font-size: 0; }", server.PHONE_CSS)
        rule = _rule(server.PHONE_CSS, ".spin::after")
        self.assertIn("content: \"\"", rule)
        self.assertIn("radial-gradient(#0b57d0 0, #0b57d0 1.3px, transparent 1.3px)", rule)  # 点阵本体（色标贴死）
        self.assertNotIn("currentColor", rule)                       # 老 WebKit 伪元素渐变坑
        self.assertIn("mask-image: repeating-linear-gradient", rule)  # 循环无接缝的扫描列
        self.assertIn("-webkit-mask-size: 20px 100%", rule)           # 周期 = 点阵宽 20px
        self.assertIn("-webkit-mask-position: 20px 0", server.PHONE_CSS)  # 走满一个周期 → 首尾相接
        self.assertIn("background-size: 5px 4.5px", rule)            # 4 列 × 3 行
        self.assertIn("pieink-glow", rule)                           # 不依赖 mask 的兜底动画
        self.assertIn("radial-gradient(#e8f0fe", server.PHONE_DARK_CSS)   # 夜间点阵自己的颜色
        for sheet in (server.CSS, server.DARK_CSS):
            self.assertNotIn("pieink-scan", sheet)
            self.assertNotIn(".spin", sheet)

    def test_phone_badges_are_not_shouted_and_trace_lines_are_cards(self):
        # e-ink 需要全大写+大字距在 511px 上看清；手机上那就只是噪声
        self.assertIn("text-transform: none", _rule(server.PHONE_CSS, ".role"))
        # 执行中大多数新行是工具调用/思考：墨水屏是左黑线的 Courier 块，手机上是卡片
        self.assertIn("border-radius: 8px", _rule(server.PHONE_CSS, ".msg .mono"))
        self.assertIn("border-left: 0", _rule(server.PHONE_CSS, ".msg .mono"))


# ------------------------------------------------- 3. 页面骨架与协议形状
class PageContract(unittest.TestCase):
    """客户端脚本和外部调用方依赖的 id / 字段名 —— 改名就是破坏契约。"""

    @classmethod
    def setUpClass(cls):
        cls.bridge = ThreadingHTTPServer(("127.0.0.1", 0), ht.FakeBridge)
        cls.bridge_port = cls.bridge.server_address[1]
        threading.Thread(target=cls.bridge.serve_forever, daemon=True).start()
        cls.viewer = ht.Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()
        cls.bridge.shutdown()
        cls.bridge.server_close()

    def setUp(self):
        ht.FakeBridge.seen = []
        ht.FakeBridge.reply_status = 200
        ht.FakeBridge.reply_body = b'{"ok": true, "msg": "fake bridge"}'
        ht.FakeBridge.reply_headers = []
        server.VIEW_FILE.unlink(missing_ok=True)
        for name, value in (("caps_for", lambda _h: "full"),
                            ("bridge_port_for", lambda _sid: self.bridge_port),
                            ("rendered_session_id", lambda: "session-id")):
            mock.patch.object(server, name, value).start()
        self.addCleanup(mock.patch.stopall)

    def _get(self, path, **kw):
        seen = {}
        status, data = ht.request(self.viewer.port, path, out=seen, **kw)
        if status == 303:
            status, data = ht.request(self.viewer.port, seen.get("Location", "/"), **kw)
        return status, data.decode("utf-8", "replace")

    def test_the_shell_keeps_every_id_the_client_script_drives(self):
        status, body = self._get("/", ua=IPHONE_UA)
        self.assertEqual(status, 200)
        for anchor in ('id="wrap"', 'id="content"', 'id="acts"', 'id="bar"',
                       'id="status"', 'id="foottxt"'):
            self.assertIn(anchor, body)
        for fn in ("fitToScreen", "fetchData", "atBottom", "showResult", "histRender"):
            self.assertIn(fn, body)

    def test_the_data_endpoint_keeps_the_shape_the_client_reads(self):
        status, body = ht.request(self.viewer.port, "/data", ua=IPHONE_UA)
        self.assertEqual(status, 200)
        payload = json.loads(body)
        for key in ("v", "html", "status", "foot", "items", "busy", "spin"):
            self.assertIn(key, payload, "client reads j.%s" % key)

    def test_the_footer_keeps_every_entry_point(self):
        status, body = ht.request(self.viewer.port, "/data", ua=IPHONE_UA)
        foot = json.loads(body)["foot"]
        for href in ("/sessions", "/theme?d=", "/fs?d=-2", "/fs?d=2", "/lang?l="):
            self.assertIn(href, foot)

    def test_phone_has_image_upload_and_kindle_does_not(self):
        phone = server.acts_html(True, "", "full", "zh", "phone")
        kindle = server.acts_html(True, "", "full", "zh")
        for needle in ('id="picbtn"', 'id="picfile"', 'id="picprev"'):
            self.assertIn(needle, phone)
            self.assertNotIn(needle, kindle)
        self.assertNotIn("/act/readonly", phone)
        self.assertNotIn("/act/readonly", kindle)
        page = self._get("/", ua=IPHONE_UA)[1]
        for fn in ("picShow", "picClear", "photoFail"):
            self.assertIn(fn, page)
        # 图片自适应：限宽 + 等比高度，不能再写死 max-height 把竖图压成小图
        self.assertIn(".upimg { display: block; max-width: 100%; width: auto; height: auto;", page)
        self.assertNotIn("max-height: 320px", page)

    def test_the_action_row_keeps_its_controls(self):
        acts = server.acts_html(True, "sid1", "full", "zh")
        for needle in ('action="/act/stop', 'action="/act/continue', 'id="sayform"',
                       'name="text"', 'id="hist"', 'id="morebtn"'):
            self.assertIn(needle, acts)

    def test_the_theme_switch_sets_the_cookie_both_ways(self):
        for want in ("1", "0"):
            seen = {}
            status, _d = ht.request(self.viewer.port, "/theme?d=" + want, out=seen)
            self.assertEqual(status, 303)
            self.assertIn("piedark=%s" % want, seen.get("Set-Cookie", ""))

    def test_the_font_switch_starts_from_the_pages_own_default(self):
        """手机默认 17：第一下 A- 应该是 15，不是从硬编码的 21 减到 19（反而变大）。"""
        seen = {}
        ht.request(self.viewer.port, "/fs?d=-2", out=seen, ua=IPHONE_UA)
        self.assertIn("piefs=15", seen.get("Set-Cookie", ""))
        seen = {}
        ht.request(self.viewer.port, "/fs?d=-2", out=seen, ua=KINDLE_UA)
        self.assertIn("piefs=19", seen.get("Set-Cookie", ""))

    def test_the_font_switch_is_bounded_and_remembered(self):
        seen = {}
        ht.request(self.viewer.port, "/fs?d=2", out=seen)
        self.assertIn("piefs=", seen.get("Set-Cookie", ""))
        seen = {}
        ht.request(self.viewer.port, "/fs?d=999", out=seen)
        cookie = seen.get("Set-Cookie", "")
        hit = re.search(r"piefs=(\d+)", cookie)
        assert hit is not None, cookie
        value = int(hit.group(1))
        self.assertLessEqual(value, 48)
        self.assertGreaterEqual(value, 10)

    def test_the_phone_font_default_and_the_e_ink_one(self):
        self.assertIn("font-size: 17px", self._get("/", ua=IPHONE_UA)[1])
        self.assertIn("font-size: 21px", self._get("/", ua=KINDLE_UA)[1])

    def test_theme_default_is_night_on_the_phone_and_day_on_the_kindle(self):
        phone = self._get("/", ua=IPHONE_UA)[1]
        kindle = self._get("/", ua=KINDLE_UA)[1]
        self.assertIn("body { background: #1c1c1e; color: #ececf0; }", phone)
        self.assertNotIn("#1c1c1e", kindle)
        # cookie 仍然能盖过默认
        self.assertNotIn("body { background: #1c1c1e", self._get("/", ua=IPHONE_UA, cookies="; piedark=0")[1])
        self.assertIn("body { background: #000; color: #fff; }",
                      self._get("/", ua=KINDLE_UA, cookies="; piedark=1")[1])

    def test_every_page_carries_the_phone_sheet(self):
        """页面模板不止一个：漏了 head/bodyclass 的那一个会 500 或退回墨水屏表。"""
        for path in ("/", "/sessions", "/new", "/menu", "/home", "/queue", "/static"):
            status, body = self._get(path, ua=IPHONE_UA)
            with self.subTest(path=path):
                self.assertEqual(status, 200)
                self.assertIn("#1c1c1e", body, path)
                self.assertIn("viewport-fit=cover", body, path)

    def test_the_kindle_webview_is_not_served_the_phone_sheet(self):
        """Kiosk.java 没设 UA：默认 Android WebView 串里一个 Kindle 字都没有，
        按 Android 判手机就会把炭灰底 + 17px 推到墨水屏上。"""
        ua = ("Mozilla/5.0 (Linux; Android 4.4.3; KFTHWI Build/KTU84M; wv) "
              "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 "
              "Chrome/30.0.0.0 Safari/537.36")
        body = self._get("/", ua=ua)[1]
        self.assertNotIn('class="phone"', body)
        self.assertNotIn("#1c1c1e", body)
        self.assertIn("font-size: 21px", body)
        self.assertIn("background: #fff", body)      # 没有 cookie 时默认白天

    def test_the_activity_line_exists_on_the_phone_only(self):
        """执行中的一行「现在在干什么」只在手机端有：水墨屏连 DOM 都不输出，
        它也不参与 digest（same 响应里照样带，前端单独更新那一行）。"""
        phone = self._get("/", ua=IPHONE_UA)[1]
        kindle = self._get("/", ua=KINDLE_UA)[1]
        self.assertIn('id="activity"', phone)
        self.assertNotIn('id="activity"', kindle)
        self.assertIn("#activity", server.PHONE_CSS)
        self.assertNotIn("#activity", server.CSS)
        self.assertNotIn("#activity", server.DARK_CSS)
        # 这一行挂在点阵徽章下面（.role 之后），不是输入框下面
        self.assertIn("function placeActivity", phone)
        self.assertIn("role.parentNode.insertBefore(el, role.nextSibling)", phone)

    def test_the_phone_page_declares_its_viewport_and_status_bar_colour(self):
        phone = self._get("/", ua=IPHONE_UA)[1]
        self.assertIn("viewport-fit=cover", phone)
        self.assertIn('<meta name="theme-color" content="#1c1c1e">', phone)
        self.assertIn("env(safe-area-inset-bottom)", phone)

    def test_the_otp_form_keeps_its_field_names(self):
        page = server.otp_page("sid-1", False, "", "zh", "phone")
        self.assertIn('action="/otp"', page)
        for field in ('name="c"', 'name="s"'):
            self.assertIn(field, page)

    def test_the_status_button_does_not_get_intercepted_by_the_ajax_handler(self):
        """表单 action 带 ?s=<sid>：旧的 /status$ 锚定匹配不上，点击被当成普通 XHR，
        bridge 的 HTML 状态页被丢弃，只回一句「已发送」。"""
        shell = self._get("/", ua=IPHONE_UA)[1]
        self.assertIn(r"/^\/act\/status(\?|$)/", shell)

    def test_the_status_button_shows_the_bridges_own_page(self):
        """状态是原生表单提交（浏览器带 Accept: text/html），bridge 答的是一个 HTML 页。
        viewer 以前把它当成“没有 JSON”而 303 回 /static?msg=已发送，状态页根本出不来。"""
        ht.FakeBridge.routes = {"/act/status": "<!DOCTYPE html><html><body>状态：闲置</body></html>".encode()}
        ht.FakeBridge.ctypes = {"/act/status": "text/html; charset=utf-8"}
        self.addCleanup(setattr, ht.FakeBridge, "ctypes", {})
        self.addCleanup(setattr, ht.FakeBridge, "routes", {})
        status, body = ht.request(self.viewer.port, "/act/status?s=" + SID, "POST", "",
                                  accept="text/html", ua=IPHONE_UA)
        self.assertEqual(status, 200)
        self.assertIn("状态：闲置", body.decode("utf-8"))

    # ---- 排队：页脚计数与「队列非空时直接发」的提醒 ------------------------

    def test_the_queue_count_reaches_the_client_and_moves_the_digest(self):
        """排队中（N）在页脚里。digest 以前只算 frag+status，只改队列条数时客户端收到
        same:true，页脚一直是旧数字（看上去就是排队没生效）。"""
        ht.FakeBridge.routes = {"/state": b'{"idle": false, "pending": false, "queued": 0}'}
        self.addCleanup(setattr, ht.FakeBridge, "routes", {})
        _st, d0 = ht.request(self.viewer.port, "/data?s=" + SID, ua=IPHONE_UA)
        j0 = json.loads(d0)
        self.assertEqual(j0["queued"], 0)
        ht.FakeBridge.routes = {"/state": b'{"idle": false, "pending": false, "queued": 2}'}
        _st, d1 = ht.request(self.viewer.port, "/data?s=" + SID + "&v=" + j0["v"], ua=IPHONE_UA)
        j1 = json.loads(d1)
        self.assertEqual(j1["queued"], 2)
        self.assertFalse(j1.get("same"), "队列条数变了却说 nothing to paint")
        self.assertNotEqual(j1["v"], j0["v"])
        self.assertIn("排队中（2）", j1["foot"])

    def test_sending_while_the_queue_is_not_empty_asks_once(self):
        shell = self._get("/", ua=IPHONE_UA)[1]
        self.assertIn("QUEUED > 0 && !SAY_ARMED", shell)
        self.assertIn("queueWait", shell)
        self.assertIn("ev=queue_warn", shell)
        # 慢屏上的连点不能当成"确认"：armed 状态会过期
        self.assertIn("ARM_TIMER", shell)

    # ---- 排队页面的删除/修改（手机上报过“排队功能失效”） ------------------

    def test_deleting_an_already_delivered_item_says_so(self):
        """条目已被投递 → bridge 答 404 JSON 「没有这条排队消息」。
        不能被改写成「bridge 是旧版（/reload 后可用）」——那会让读者去重载一个本来正常的桥。"""
        ht.FakeBridge.routes = {"/act/qdel": json.dumps(
            {"ok": False, "msg": "没有这条排队消息"}, ensure_ascii=False).encode("utf-8")}
        ht.FakeBridge.reply_status = 404
        self.addCleanup(setattr, ht.FakeBridge, "routes", {})
        seen = {}
        status, _d = ht.request(self.viewer.port, "/act/qdel?s=" + SID, "POST", "i=1",
                                out=seen, ua=IPHONE_UA)
        self.assertEqual(status, 303)
        loc = urllib.parse.unquote(seen.get("Location", ""))
        self.assertIn("没有这条排队消息", loc)
        self.assertNotIn("旧版", loc)

    def test_an_old_bridge_without_the_queue_still_says_old_bridge(self):
        ht.FakeBridge.missing = {"/act/qdel"}
        self.addCleanup(setattr, ht.FakeBridge, "missing", set())
        seen = {}
        status, _d = ht.request(self.viewer.port, "/act/qdel?s=" + SID, "POST", "i=1",
                                out=seen, ua=IPHONE_UA)
        self.assertEqual(status, 303)
        self.assertIn("旧版", urllib.parse.unquote(seen.get("Location", "")))

    # ---- 输入框旁的 ↑ 历史召回（手机上报过“点了没反应”） ------------------

    def test_recall_has_something_to_offer_on_a_desktop_driven_session(self):
        """history.json 只在“从页面上发过指令”时才有一条；一个从电脑上驱动的
        会话（手机上看的那种）是空的，↑ 就成了死按钮。回退到对话框里用户自己写过的话。"""
        server.HISTORY_FILE.unlink(missing_ok=True)
        status, body = ht.request(self.viewer.port, "/hist?s=" + SID, ua=IPHONE_UA)
        self.assertEqual(status, 200)
        items = json.loads(body)["items"]
        self.assertTrue(items, "↑ 又变回死按钮了")
        self.assertEqual(items[0], "hi")

    def test_recorded_history_still_wins_over_the_transcript(self):
        server.HISTORY_FILE.unlink(missing_ok=True)
        server.history_push(SID, "from the box")
        status, body = ht.request(self.viewer.port, "/hist?s=" + SID, ua=IPHONE_UA)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["items"], ["from the box"])

    def test_the_feedback_line_is_placed_above_the_input_on_a_phone(self):
        """否则键盘一弹，“没有历史指令”就落在输入行下面被遮住，看上去就是点了没反应。"""
        phone = self._get("/", ua=IPHONE_UA)[1]
        kindle = self._get("/", ua=KINDLE_UA)[1]
        self.assertIn('<body class="phone">', phone)
        self.assertNotIn('class="phone"', kindle)
        self.assertIn("above ? acts : acts.nextSibling", phone)


# --------------------------------------------------------- 4. 安全不变量
class SecurityContract(unittest.TestCase):
    """这几条是门禁：改坏了要立刻变红，不等上线。"""

    @classmethod
    def setUpClass(cls):
        cls.bridge = ThreadingHTTPServer(("127.0.0.1", 0), ht.FakeBridge)
        cls.bridge_port = cls.bridge.server_address[1]
        threading.Thread(target=cls.bridge.serve_forever, daemon=True).start()
        cls.viewer = ht.Viewer()

    @classmethod
    def tearDownClass(cls):
        cls.viewer.close()
        cls.bridge.shutdown()
        cls.bridge.server_close()

    def setUp(self):
        ht.FakeBridge.seen = []
        server.VIEW_FILE.unlink(missing_ok=True)
        self.addCleanup(mock.patch.stopall)

    def test_the_wrong_otp_code_is_refused_and_sets_no_cookie(self):
        secret = "JBSWY3DPEHPK3PXP"
        pdir = pathlib.Path(tempfile.mkdtemp(prefix="pi-eink-reg-totp-"))
        self.addCleanup(shutil.rmtree, pdir, True)
        (pdir / "totp").write_text(secret)
        for name, value in (("TOTP_FILE", pdir / "totp"), ("caps_for", lambda _h: "full"),
                            ("bridge_port_for", lambda _s: 0),
                            ("rendered_session_id", lambda: "session-id")):
            mock.patch.object(server, name, value).start()
        server._OTP_SESSIONS.clear()
        server._OTP_CACHE[0] = None
        server._OTP_CACHE[1] = None

        seen = {}
        status, data = ht.request(self.viewer.port, "/otp", "POST", "c=000000", out=seen)
        self.assertEqual(status, 403)
        self.assertNotIn("pieink_otp=", seen.get("Set-Cookie", ""))

        seen = {}
        status, _d = ht.request(self.viewer.port, "/otp", "POST",
                                "c=" + server.totp_code(secret), out=seen)
        self.assertEqual(status, 303)
        self.assertIn("pieink_otp=", seen.get("Set-Cookie", ""))

    def test_a_read_only_network_cannot_drive_the_agent(self):
        mock.patch.object(server, "caps_for", lambda _h: "readonly").start()
        mock.patch.object(server, "bridge_port_for", lambda _s: self.bridge_port).start()
        mock.patch.object(server, "rendered_session_id", lambda: "session-id").start()
        status, _d = ht.request(self.viewer.port, "/act/say", "POST", "text=hello",
                                accept="application/json")
        self.assertEqual(status, 403)
        self.assertEqual(ht.FakeBridge.seen, [])

    def test_the_action_buttons_are_never_wired_without_the_token_cookie(self):
        # 页面 HTML 可以是静态的，但动作必须经过 cookie；没凭据只拿到 401/403
        status, _d = ht.request(self.viewer.port, "/act/say", "POST", "text=x", cookie=False)
        self.assertIn(status, (401, 403))
        self.assertEqual(ht.FakeBridge.seen, [])

    def test_a_phone_ua_does_not_weaken_the_auth_gate(self):
        # 手机分支只该换样式，不能顺手放行任何东西：没有 token cookie 一样被挡
        status, _d = ht.request(self.viewer.port, "/", ua=IPHONE_UA, cookie=False)
        self.assertEqual(status, 403)


if __name__ == "__main__":
    unittest.main()
