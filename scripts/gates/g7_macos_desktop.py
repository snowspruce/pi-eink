#!/usr/bin/env python3
"""G7: macOS desktop shell gate (logic harness + live app menu/split-view probe).

Three deterministic checks for the M-DESKTOP workstream:
  1. Standalone Swift harness compiles `client/Apps/Shared/MacDesktopLogic.swift` and
     asserts the pure logic (selection/window-restore codec, project detail identity,
     session link builder, sidebar + ⌘1–⌘9 order, shortcut spec + conflict audit,
     drop-link resolution with host filtering, recent sessions); plus source contract
     assertions (project pane `.id` identity, refresh task id, drop host filter).
  2. `xcodebuild build` for the macOS scheme succeeds (`BUILD SUCCEEDED`).
  3. The built DEBUG app is copied under an isolated bundle id + temp HOME (never reads
     or writes the developer's real defaults / scene storage) and launched against the
     deterministic fixture with `PI_E2E_MAC_PROBE=<json>`; the in-app probe dumps the
     live `NSMenu` tree, window list, split-view/outline hierarchy and fires the ⌃⌘S
     (sidebar collapse + restore) and ⌘K commands through focused scene values. Asserts:
       - no duplicate shortcuts, no missing required shortcut, no custom reserved
         shortcut (⌘Q/⌘H/⌘M/⌘W/⌘,/⌘Z/⌘X/⌘C/⌘V/⌘A), ⌘, exactly once (system Settings);
       - `NavigationSplitView` is live (2-column NSSplitView + sidebar NSOutlineView);
       - ⌃⌘S collapses and restores the key window sidebar;
       - ⌘K routes to the key window's sidebar search field (first responder is a field
         editor), proving focused-scene menu routing targets the right window;
       - session jump items enabled count matches the sidebar rows and out-of-range
         items stay disabled.

Not covered (manual / G5): actual window restoration across relaunch with "Close
windows when quitting an app" disabled, drag & drop pointer gestures, VoiceOver.
"""

import argparse
import json
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
LOGIC_SRC = ROOT / "client/Apps/Shared/MacDesktopLogic.swift"
HARNESS_SRC = ROOT / "client/Apps/macOS/LogicTests/main.swift"
VIEWER_PORT = 8139
BRIDGE_PORT = 8140
ISOLATED_BUNDLE_ID = "com.wangke.pi.g7.isolated"


def log(msg):
    print(msg, flush=True)


def run(cmd, cwd=None, env=None, timeout=900):
    return subprocess.run(cmd, cwd=cwd, env=env, timeout=timeout,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def check(cond, message, failures):
    if cond:
        log("  ok   %s" % message)
    else:
        log("  FAIL %s" % message)
        failures.append(message)


def logic_harness(workdir, failures):
    log("== logic harness (MacDesktopLogic.swift) ==")
    binary = workdir / "mac-logic-tests"
    res = run(["xcrun", "swiftc", "-o", str(binary), str(LOGIC_SRC), str(HARNESS_SRC)], timeout=300)
    if res.returncode != 0:
        log(res.stdout[-4000:])
        failures.append("logic harness compile failed")
        return
    out = run([str(binary)], timeout=120)
    log(out.stdout.strip())
    check(out.returncode == 0 and "MAC DESKTOP LOGIC OK" in out.stdout,
          "MacDesktopLogic self-check passes", failures)


def source_contract(failures):
    """Structural guard for the project-pane state reuse fix (Blocker from review)."""
    log("== source contract (project pane identity / refresh) ==")
    src = (ROOT / "client/Apps/Shared/MacHomeView.swift").read_text()
    check(".id(MacDetailIdentity.project(path:" in src,
          "MacProjectPane keyed by project path identity (no cross-project state reuse)", failures)
    check(".task(id: refreshToken)" in src,
          "project pane reload task re-runs on ⌘R refresh token", failures)
    drop_src = (ROOT / "client/Apps/Shared/MacDesktopLogic.swift").read_text()
    check("allowedHosts" in drop_src,
          "dropped web session links are restricted to the configured server host", failures)
    shell_src = (ROOT / "client/Apps/Shared/MacShell.swift").read_text()
    check("MacUpdater.shared.checkForUpdates()" in shell_src
          and "CommandGroup(after: .appInfo)" in shell_src,
          "app menu exposes Check for Updates via Sparkle", failures)
    updater_path = ROOT / "client/Apps/Shared/MacUpdater.swift"
    updater_src = updater_path.read_text() if updater_path.exists() else ""
    check("#if os(macOS)" in updater_src and "import Sparkle" in updater_src
          and "SPUStandardUpdaterController" in updater_src,
          "Sparkle updater is macOS-only and uses SPUStandardUpdaterController", failures)
    project_yml = (ROOT / "client/project.yml").read_text()
    check("github.com/sparkle-project/Sparkle" in project_yml
          and "SUFeedURL" in project_yml and "SUPublicEDKey" in project_yml
          and "SUEnableAutomaticChecks" in project_yml,
          "project.yml wires the Sparkle package and Info.plist keys", failures)


def isolated_app(app, workdir):
    """Copy the built app under a fresh bundle id + temp HOME so the gate never reads or
    writes the developer's real `com.wangke.pi.app.mac` defaults / scene storage."""
    dest = workdir / "PiApp.app"
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(app, dest, symlinks=True)
    plist = dest / "Contents/Info.plist"
    res = run(["plutil", "-replace", "CFBundleIdentifier", "-string", ISOLATED_BUNDLE_ID, str(plist)], timeout=60)
    if res.returncode != 0:
        log(res.stdout[-1000:])
        return None
    home = workdir / "home"
    (home / "Library/Preferences").mkdir(parents=True, exist_ok=True)
    subprocess.run(["defaults", "delete", ISOLATED_BUNDLE_ID], capture_output=True)
    saved_state = Path.home() / "Library/Saved Application State" / (ISOLATED_BUNDLE_ID + ".savedState")
    shutil.rmtree(saved_state, ignore_errors=True)
    return dest, home


def build_macos(derived, failures):
    log("== xcodebuild PiApp-macOS build ==")
    gen = run(["xcodegen", "generate"], cwd=ROOT / "client", timeout=180)
    if gen.returncode != 0:
        log(gen.stdout[-2000:])
        failures.append("xcodegen generate failed")
        return None
    res = run([
        "xcodebuild", "-project", "PiApp.xcodeproj", "-scheme", "PiApp-macOS",
        "-destination", "platform=macOS", "-derivedDataPath", str(derived),
        "CODE_SIGNING_ALLOWED=NO", "build",
    ], cwd=ROOT / "client", timeout=1800)
    ok = res.returncode == 0 and "** BUILD SUCCEEDED **" in res.stdout
    if not ok:
        tail = [line for line in res.stdout.splitlines() if "error:" in line][:20]
        log("\n".join(tail) or res.stdout[-3000:])
    check(ok, "macOS build succeeds", failures)
    app = derived / "Build/Products/Debug/PiApp.app"
    if ok and not app.exists():
        failures.append("built app missing: %s" % app)
        return None
    return app


def wait_health(url, timeout=25):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=1) as resp:
                if resp.status == 200:
                    return True
        except Exception:
            time.sleep(0.25)
    return False


def flatten_menu(menus):
    """Yields (menu_title, item) for every item with a shortcut."""
    for menu in menus:
        for item in menu.get("items", []):
            if "shortcut" in item:
                yield menu.get("title", ""), item


def runtime_probe(app, workdir, failures):
    log("== live app probe (menu + split view + focus routing) ==")
    state_file = workdir / "fixture-state.json"
    fixture_log = open(workdir / "fixture.log", "w")
    fixture = subprocess.Popen([
        sys.executable, str(ROOT / "scripts/native_fixture.py"),
        "--viewer-port", str(VIEWER_PORT), "--bridge-port", str(BRIDGE_PORT),
        "--state-file", str(state_file),
    ], stdout=fixture_log, stderr=subprocess.STDOUT)
    probe_path = workdir / "mac-probe.json"
    isolated = None
    try:
        if not wait_health("http://127.0.0.1:%d/api/v1/health" % VIEWER_PORT):
            failures.append("fixture did not start for macOS probe")
            return
        state = json.loads(state_file.read_text())
        prepared = isolated_app(app, workdir)
        if prepared is None:
            failures.append("failed to prepare isolated app copy")
            return
        isolated, home = prepared
        env = [
            "open", "-n",
            "--env", "HOME=%s" % home,
            "--env", "CFFIXED_USER_HOME=%s" % home,
            "--env", "PI_E2E_BASE_URL=http://127.0.0.1:%d" % VIEWER_PORT,
            "--env", "PI_E2E_TOKEN=%s" % state["token"],
            "--env", "PI_E2E_MAC_PROBE=%s" % probe_path,
            "--env", "PI_E2E_MAC_PROBE_DELAY=10",
            str(isolated),
        ]
        launched = run(env, timeout=120)
        if launched.returncode != 0:
            log(launched.stdout[-2000:])
            failures.append("failed to launch macOS app: %s" % launched.stdout.strip())
            return
        deadline = time.time() + 90
        while time.time() < deadline and not probe_path.exists():
            time.sleep(0.5)
        if not probe_path.exists():
            failures.append("macOS probe JSON was not written within 90s")
            return
        time.sleep(0.5)
        probe = json.loads(probe_path.read_text())
        validate_probe(probe, failures)
    finally:
        # Kill only the isolated app copy launched by this probe; never touch a real
        # developer PiApp running from the normal build path.
        if isolated is not None:
            subprocess.run(["pkill", "-f", str(Path(isolated) / "Contents/MacOS/PiApp")], capture_output=True)
        fixture.send_signal(signal.SIGTERM)
        try:
            fixture.wait(timeout=10)
        except Exception:
            fixture.kill()
        fixture_log.close()
        subprocess.run(["defaults", "delete", ISOLATED_BUNDLE_ID], capture_output=True)
        pref_file = Path.home() / "Library/Preferences" / (ISOLATED_BUNDLE_ID + ".plist")
        try:
            pref_file.unlink()
        except FileNotFoundError:
            pass
        saved_state = Path.home() / "Library/Saved Application State" / (ISOLATED_BUNDLE_ID + ".savedState")
        shutil.rmtree(saved_state, ignore_errors=True)


def validate_probe(probe, failures):
    check(probe.get("logicFailures") == [], "in-app logic self-check clean", failures)

    menus = probe.get("menus", [])
    audit = probe.get("audit", {})
    log("  menus: %s" % ", ".join(m.get("title", "") for m in menus))
    check(len(menus) >= 7, "menu bar has >= 7 top-level menus (app/File/Edit/View/Session/Window/Help)", failures)
    check(audit.get("duplicates") == [], "no duplicate menu shortcuts: %s" % audit.get("duplicates"), failures)
    check(audit.get("missing") == [], "all required shortcuts present: %s" % audit.get("missing"), failures)
    check(audit.get("customReserved") == [], "custom menus avoid reserved system shortcuts: %s" % audit.get("customReserved"), failures)
    check(audit.get("settingsCount") == 1, "⌘, bound exactly once: %s" % audit.get("settingsCount"), failures)

    # ⌘, must come from the app menu (system Settings scene), not a custom menu.
    app_menu_title = menus[0].get("title", "") if menus else ""
    settings_items = [
        (menu_title, item) for menu_title, item in flatten_menu(menus)
        if item.get("shortcut") == "⌘,"
    ]
    check(len(settings_items) == 1 and settings_items[0][0] == app_menu_title,
          "⌘, lives in the app menu only (no custom Settings duplicate)", failures)

    # Required shortcut presence in the real NSMenu dump.
    actual = {item.get("shortcut") for _, item in flatten_menu(menus)}
    for required in probe.get("requiredShortcuts", []):
        check(required["shortcut"] in actual,
              "menu shortcut %s present (%s)" % (required["shortcut"], required["actionId"]), failures)

    # Session jump items: enabled count == sidebar rows (3 main projects; temporary
    # sessions are hidden), out-of-range items disabled.
    jump_items = [
        item for _, item in flatten_menu(menus)
        if item.get("shortcut", "") in {"⌘%d" % i for i in range(1, 10)}
    ]
    enabled_jumps = [item for item in jump_items if item.get("enabled")]
    check(len(jump_items) == 9, "⌘1–⌘9 session jump items exported", failures)
    check(len(enabled_jumps) == 3,
          "⌘1–⌘3 enabled for fixture sidebar rows (3 main projects), got %d" % len(enabled_jumps), failures)
    disabled_jumps = [item for item in jump_items if not item.get("enabled")]
    check(len(disabled_jumps) == 6, "⌘4–⌘9 disabled (no rows)", failures)

    # New session (⌘N) and focus search (⌘K) enabled proves window commands reached the
    # key window through the focused scene value.
    by_shortcut = {item.get("shortcut"): item for _, item in flatten_menu(menus)}
    check(by_shortcut.get("⌘n", {}).get("enabled") is True, "⌘N New Session enabled via focused scene value", failures)
    check(by_shortcut.get("⌘k", {}).get("enabled") is True, "⌘K Focus Search enabled via focused scene value", failures)
    # Session-scoped items stay disabled while no session is selected (never act on the
    # wrong window/session).
    check(by_shortcut.get("⌘.", {}).get("enabled") is not True,
          "⌘. Stop disabled with no active session in the key window", failures)
    check(by_shortcut.get("⌘\r", {}).get("enabled") is not True,
          "⌘↩ Send disabled with no composer focus in the key window", failures)

    split = probe.get("splitView") or {}
    check(split.get("found") is True, "NavigationSplitView rendered", failures)
    check(split.get("columns") == 2, "master-detail split has 2 columns: %s" % split.get("columns"), failures)
    check(split.get("sidebarOutline") is True, "sidebar NSOutlineView present", failures)

    toggle = probe.get("sidebarToggle") or {}
    check(toggle.get("found") is True, "sidebar toggle menu item found", failures)
    check(toggle.get("before") is False and toggle.get("after") is True,
          "⌃⌘S collapses the key window sidebar (before=%s after=%s)" % (toggle.get("before"), toggle.get("after")),
          failures)
    check(toggle.get("restored") is False,
          "⌃⌘S toggles the sidebar back (restored=%s)" % toggle.get("restored"), failures)

    routing = probe.get("commandRouting", {})
    check(routing.get("focusMenuItemFound") is True, "⌘K menu item found", failures)
    check(routing.get("focusMenuHasAction") is True and routing.get("focusMenuHasTarget") is True,
          "⌘K menu item bound to a live action", failures)
    check(routing.get("firstResponderIsText") is True,
          "⌘K routed to key window sidebar search field (first responder: %s)" % routing.get("firstResponder"),
          failures)


def screen_lock_state():
    """Return (screen_locked, console_locked) from IOKit; G7 needs a foreground,
    unlocked session or focused-scene menu routing fails with misleading results."""
    try:
        import plistlib
        res = run(["ioreg", "-n", "Root", "-d1", "-a"], timeout=20)
        data = plistlib.loads((res.stdout or "").encode("utf-8"))

        def has_key(obj, wanted):
            if isinstance(obj, dict):
                if wanted in obj:
                    return bool(obj[wanted])
                return any(has_key(v, wanted) for v in obj.values())
            if isinstance(obj, list):
                return any(has_key(v, wanted) for v in obj)
            return False

        return (has_key(data, "CGSSessionScreenIsLocked"),
                has_key(data, "IOConsoleLocked"))
    except Exception:
        return (False, False)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--workdir", default="")
    parser.add_argument("--derived-data", default="/tmp/pi-native-g7-mac-dd")
    args = parser.parse_args()

    workdir = Path(args.workdir) if args.workdir else Path("/tmp/pi-g7-desktop-%d" % int(time.time()))
    workdir.mkdir(parents=True, exist_ok=True)
    failures = []

    screen_locked, console_locked = screen_lock_state()
    log("== preflight ==")
    log("  CGSSessionScreenIsLocked=%s IOConsoleLocked=%s" % (screen_locked, console_locked))
    if screen_locked or console_locked:
        failures.append("screen is locked (CGSSessionScreenIsLocked=%s IOConsoleLocked=%s); "
                        "unlock the Mac and rerun G7" % (screen_locked, console_locked))
        log("G7 FAILED: %d checks failed" % len(failures))
        for failure in failures:
            log("  - %s" % failure)
        return 1

    logic_harness(workdir, failures)
    source_contract(failures)
    app = build_macos(Path(args.derived_data), failures)
    if app is not None:
        # The live probe checks focused-scene menu state in a freshly launched isolated
        # app; transient key-window/focus races can flip session-scoped commands for one
        # launch. Retry once with a fresh isolated copy before failing the gate.
        probe_failures = []
        for attempt in range(2):
            probe_dir = workdir / ("probe-%d" % attempt)
            probe_dir.mkdir(parents=True, exist_ok=True)
            round_failures = []
            runtime_probe(app, probe_dir, round_failures)
            if not round_failures:
                probe_failures = []
                break
            probe_failures = round_failures
            log("  probe attempt %d failed: %s" % (attempt + 1, "; ".join(round_failures)))
        failures.extend(probe_failures)

    if failures:
        log("G7 FAILED: %d checks failed" % len(failures))
        for failure in failures:
            log("  - %s" % failure)
        return 1
    log("G7 OK: macOS desktop shell checks passed")
    if not args.workdir:
        shutil.rmtree(workdir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
