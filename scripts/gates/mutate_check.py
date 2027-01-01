#!/usr/bin/env python3
"""Prove the machine gates fail when the system under test is broken.

Each case injects one controlled fault, runs the corresponding gate, asserts a
non-zero exit, and restores the original file byte-for-byte.
"""

import json
import os
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
STATE = Path("/tmp/pi-native-gate-mutate-state.json")
TOKEN = "a" * 32
SID = "01a20000-0000-7000-8000-000000000001"


def run(cmd, cwd=None, env=None, timeout=300):
    merged = os.environ.copy()
    if env:
        merged.update(env)
    try:
        proc = subprocess.run(cmd, cwd=cwd, env=merged, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        # A gate that never finished proves nothing: report it as "not caught"
        # instead of aborting the whole run and losing the earlier results.
        partial = exc.stdout or b""
        if isinstance(partial, bytes):
            partial = partial.decode("utf-8", "replace")
        return 0, partial + "\n<timed out after %ss: mutation not proven>" % timeout
    return proc.returncode, proc.stdout


def start_fixture():
    try:
        STATE.unlink()
    except FileNotFoundError:
        pass
    proc = subprocess.Popen(
        [sys.executable, str(ROOT / "scripts" / "native_fixture.py"),
         "--state-file", str(STATE)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    deadline = time.time() + 15
    while time.time() < deadline:
        if STATE.exists():
            try:
                with urllib.request.urlopen(
                        "http://127.0.0.1:8137/api/v1/health", timeout=1) as r:
                    if r.status == 200:
                        return proc, json.loads(STATE.read_text())
            except Exception:
                pass
        if proc.poll() is not None:
            break
        time.sleep(0.2)
    try:
        proc.terminate()
    except Exception:
        pass
    raise RuntimeError("fixture failed to start")


def stop_fixture(proc):
    if proc is None:
        return
    try:
        proc.terminate()
        proc.wait(timeout=4)
    except Exception:
        try:
            proc.kill()
        except Exception:
            pass


def main():
    files = {
        "api": ROOT / "viewer" / "api.py",
        "e2ee": ROOT / "viewer" / "e2ee.py",
        "client": ROOT / "client" / "PiKit" / "Sources" / "PiKit" / "APIClient.swift",
        "cards": ROOT / "client" / "Apps" / "Shared" / "CardsView.swift",
        "markdown": ROOT / "client" / "Apps" / "Shared" / "MarkdownText.swift",
        "composer": ROOT / "client" / "Apps" / "Shared" / "ComposerView.swift",
        "color": ROOT / "client" / "Apps" / "Shared" / "DesignSystem" / "Tokens" / "Color+DS.swift",
        "pair": ROOT / "client" / "Apps" / "Shared" / "PairView.swift",
        "supervisor": ROOT / "viewer" / "supervisor.py",
        "control_cards": ROOT / "viewer" / "control_cards.py",
        "autoloop": ROOT / "viewer" / "autoloop.py",
    }
    originals = {k: p.read_bytes() for k, p in files.items()}
    results = []
    fixture = None
    try:
        # --- G1: break snapshot cursor type -> schema gate must fail
        mutated = originals["api"].decode().replace(
            'out["cursor"] = str(seq)', 'out["cursor"] = 0', 1)
        assert mutated != originals["api"].decode()
        files["api"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g1_api_e2e.py"),
                       "--state-file", str(STATE)], timeout=120)
        stop_fixture(fixture)
        fixture = None
        files["api"].write_bytes(originals["api"])
        results.append(("G1", "api.py cursor=0", rc != 0, rc, out))

        # --- G1: break one audit field -> the audit pairing check must fail
        mutated = originals["autoloop"].decode().replace(
            '        "requestId": request_id,\n', '', 1)
        assert mutated != originals["autoloop"].decode()
        files["autoloop"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g1_api_e2e.py"),
                       "--state-file", str(STATE)], timeout=180)
        stop_fixture(fixture)
        fixture = None
        files["autoloop"].write_bytes(originals["autoloop"])
        results.append(("G1-audit", "audit requestId field dropped", rc != 0, rc, out))

        # --- G1: publish a brief without archiving -> historyCount check must fail
        mutated = originals["supervisor"].decode().replace(
            "    _archive_brief(srv, report, now, prompt_id)\n", "", 1)
        assert mutated != originals["supervisor"].decode()
        files["supervisor"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g1_api_e2e.py"),
                       "--state-file", str(STATE)], timeout=180)
        stop_fixture(fixture)
        fixture = None
        files["supervisor"].write_bytes(originals["supervisor"])
        results.append(("G1-archive", "brief publish no longer archives", rc != 0, rc, out))

        # --- G1: break the trackStatus threshold -> the manual-current checks must fail
        mutated = originals["control_cards"].decode().replace(
            'return "met" if current >= goal["target"] else "unmet"',
            'return "met" if current > goal["target"] else "unmet"', 1)
        assert mutated != originals["control_cards"].decode()
        files["control_cards"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g1_api_e2e.py"),
                       "--state-file", str(STATE)], timeout=180)
        stop_fixture(fixture)
        fixture = None
        files["control_cards"].write_bytes(originals["control_cards"])
        results.append(("G1-goals", "trackStatus up-threshold made strict", rc != 0, rc, out))

        # --- G1: attribute contested rules to the first claimant -> conflict check must fail
        mutated = originals["autoloop"].decode().replace(
            'line_id = claimed[0] if len(claimed) == 1 else ""',
            'line_id = claimed[0] if claimed else ""', 1)
        assert mutated != originals["autoloop"].decode()
        files["autoloop"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g1_api_e2e.py"),
                       "--state-file", str(STATE)], timeout=180)
        stop_fixture(fixture)
        fixture = None
        files["autoloop"].write_bytes(originals["autoloop"])
        results.append(("G1-mapping", "contested rule attributed to the first line", rc != 0, rc, out))

        # --- E2EE: disable per-session rid replay rejection -> e2ee tests must fail
        mutated = originals["e2ee"].decode().replace(
            "        if rid in session.rids or len(session.rids) >= RID_MAX:\n",
            "        if len(session.rids) >= RID_MAX:\n", 1)
        assert mutated != originals["e2ee"].decode()
        files["e2ee"].write_text(mutated)
        rc, out = run([sys.executable, "-m", "unittest", "test_e2ee"],
                      cwd=str(ROOT / "viewer"), timeout=120)
        files["e2ee"].write_bytes(originals["e2ee"])
        results.append(("E2EE", "replay rid check disabled", rc != 0, rc, out))

        # --- WP1b: let a script sit outside its line directory -> the boundary tests must fail
        mutated = originals["control_cards"].decode().replace(
            "    if rel.parts != (line_id, name):\n", "    if False:\n", 1)
        assert mutated != originals["control_cards"].decode()
        files["control_cards"].write_text(mutated)
        rc, out = run([sys.executable, "-m", "unittest", "test_control_cards.ScriptEvaluationTests"],
                      cwd=str(ROOT / "viewer"), timeout=300)
        files["control_cards"].write_bytes(originals["control_cards"])
        results.append(("WP1b-boundary", "script path no longer confined to its line directory",
                        rc != 0, rc, out))

        # fixture with original viewer for G2/G3
        fixture, state = start_fixture()
        env = {
            "PIKIT_E2E_BASE_URL": state["baseURL"],
            "PIKIT_E2E_TOKEN": state["token"],
            "PIKIT_E2E_SESSION": state["sessionId"],
            "PIKIT_E2E_CONTROL_URL": state["bridgeURL"],
        }

        # --- G2: break PiKit snapshot path -> real-HTTP integration must fail
        mutated = originals["client"].decode().replace(
            'suffix: ["snapshot"]',
            'suffix: ["broken"]', 1)
        assert mutated != originals["client"].decode()
        files["client"].write_text(mutated)
        rc, out = run(["swift", "test", "--filter", "APIClientIntegrationTests"],
                      cwd=str(ROOT / "client" / "PiKit"), env=env, timeout=240)
        files["client"].write_bytes(originals["client"])
        results.append(("G2", "APIClient snapshot path broken", rc != 0, rc, out))

        # --- G3: break approval button identifier -> the XCUITest flow that taps it must fail
        # (the whole PiAppUITests target needs ~19 min; one flow keeps the case inside its budget)
        mutated = originals["cards"].decode().replace(
            '.accessibilityIdentifier("approval.approve")',
            '.accessibilityIdentifier("approval.approve.broken")', 1)
        assert mutated != originals["cards"].decode()
        files["cards"].write_text(mutated)
        try:
            urllib.request.urlopen(urllib.request.Request(
                "http://127.0.0.1:8138/__control/reset", data=b"{}",
                headers={"Content-Type": "application/json"}, method="POST"), timeout=5)
        except Exception:
            pass
        rc, out = run([
            "xcodebuild", "test", "-project", "client/PiApp.xcodeproj",
            "-scheme", "PiApp-iOS",
            "-destination", "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5",
            "-derivedDataPath", "/tmp/pi-native-gate-dd-ui",
            "-only-testing:PiAppUITests/NativeE2ETests/testNativeE2EFlow", "CODE_SIGNING_ALLOWED=NO",
        ], cwd=str(ROOT), timeout=600)
        files["cards"].write_bytes(originals["cards"])
        stop_fixture(fixture)
        fixture = None
        results.append(("G3", "approval.approve identifier broken", rc != 0, rc, out))

        # --- G3 markdown cache probe: bypass the block cache -> render-cache test must fail
        mutated = originals["markdown"].decode().replace(
            "blocksCache.setObject(BlocksBox(parsed), forKey: key)",
            "_ = parsed // mutated: block cache disabled", 1)
        assert mutated != originals["markdown"].decode()
        files["markdown"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([
            "xcodebuild", "test", "-project", "client/PiApp.xcodeproj",
            "-scheme", "PiApp-iOS",
            "-destination", "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5",
            "-derivedDataPath", "/tmp/pi-native-gate-dd-ui",
            "-only-testing:PiAppUITests/NativeE2ETests/testNativeE2EMarkdownCacheProbe",
            "CODE_SIGNING_ALLOWED=NO",
        ], cwd=str(ROOT), timeout=420)
        files["markdown"].write_bytes(originals["markdown"])
        stop_fixture(fixture)
        fixture = None
        results.append(("G3-cache", "markdown block cache disabled", rc != 0, rc, out))

        # --- G3 accessibility audit: drop the attach button's VoiceOver label ->
        # the audit must report "Element has no description" and fail.
        mutated = originals["composer"].decode().replace(
            '        .accessibilityLabel(settings.t("composer.attach"))\n', "", 1)
        assert mutated != originals["composer"].decode()
        files["composer"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([
            "xcodebuild", "test", "-project", "client/PiApp.xcodeproj",
            "-scheme", "PiApp-iOS",
            "-destination", "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5",
            "-derivedDataPath", "/tmp/pi-native-gate-dd-ui",
            "-only-testing:PiAppUITests/NativeE2ETests/testNativeE2EAccessibilityAudit",
            "CODE_SIGNING_ALLOWED=NO",
        ], cwd=str(ROOT), timeout=300)
        files["composer"].write_bytes(originals["composer"])
        stop_fixture(fixture)
        fixture = None
        results.append(("G3-a11y", "attach button VoiceOver label removed", rc != 0, rc, out))

        # --- G3 contrast probes: wash out a syntax palette color -> AdaptiveA11y must fail
        mutated = originals["markdown"].decode().replace(
            ".string: (RGB(r: 0.579, g: 0.113, b: 0.098), RGB(r: 0.983, g: 0.552, b: 0.501)),",
            ".string: (RGB(r: 0.92, g: 0.88, b: 0.55), RGB(r: 0.983, g: 0.552, b: 0.501)),", 1)
        assert mutated != originals["markdown"].decode()
        files["markdown"].write_text(mutated)
        fixture, state = start_fixture()
        rc, out = run([
            "xcodebuild", "test", "-project", "client/PiApp.xcodeproj",
            "-scheme", "PiApp-iOS",
            "-destination", "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5",
            "-derivedDataPath", "/tmp/pi-native-gate-dd-ui",
            "-only-testing:PiAppUITests/NativeE2ETests/testNativeE2EAdaptiveA11y",
            "CODE_SIGNING_ALLOWED=NO",
        ], cwd=str(ROOT), timeout=300)
        files["markdown"].write_bytes(originals["markdown"])
        stop_fixture(fixture)
        fixture = None
        results.append(("G3-contrast", "code syntax palette contrast washed out", rc != 0, rc, out))

        # --- G4: wrong bearer token -> production tunnel gate must fail
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g4_tunnel.py")],
                      env={"PI_GATE_TUNNEL_TOKEN": "wrong-token-gate-mutation"},
                      timeout=120)
        results.append(("G4", "wrong tunnel bearer token", rc != 0, rc, out))

        # --- G8: palette drift from DESIGN.md -> design-system guard must fail
        mutated = originals["color"].decode().replace(
            "static let background = PiColorPair(light: 0xFFFFFF, dark: 0x161616)",
            "static let background = PiColorPair(light: 0xFFFFFF, dark: 0x171717)", 1)
        assert mutated != originals["color"].decode()
        files["color"].write_text(mutated)
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g8_design_system.py")], timeout=60)
        files["color"].write_bytes(originals["color"])
        results.append(("G8-palette", "dark background hex drifted from DESIGN.md", rc != 0, rc, out))

        # --- G8: raw hex literal in a feature view -> design-system guard must fail
        mutated = originals["pair"].decode() + "\nprivate let dsMutationHex = 0xABCDEF\n"
        files["pair"].write_text(mutated)
        rc, out = run([sys.executable, str(ROOT / "scripts" / "gates" / "g8_design_system.py")], timeout=60)
        files["pair"].write_bytes(originals["pair"])
        results.append(("G8-hex", "raw hex literal added to PairView", rc != 0, rc, out))

    finally:
        stop_fixture(fixture)
        for key, p in files.items():
            if p.read_bytes() != originals[key]:
                p.write_bytes(originals[key])

    # verify restored byte-for-byte
    for key, p in files.items():
        assert p.read_bytes() == originals[key], "restore failed: " + str(p)

    ok = True
    print("\n=== mutation check (expected: every mutated gate FAILS / non-zero) ===")
    for gate, mutation, caught, rc, out in results:
        print("[%s] %s — %s (exit=%s)" % ("PASS" if caught else "FAIL", gate, mutation, rc))
        if not caught:
            ok = False
            print(out[-1500:])
    if not ok:
        return 1
    print("MUTATION CHECK OK: all %d gates turned red on injected faults; files restored" % len(results))
    return 0


if __name__ == "__main__":
    sys.exit(main())
