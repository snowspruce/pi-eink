#!/usr/bin/env python3
"""G6: end-to-end gate against a REAL pi process + real eink-bridge extension.

Unlike G1-G5a (deterministic fake bridge), this starts the installed `pi` CLI in
RPC mode with `extensions/eink-bridge.ts`, a golden session file and the real
viewer subprocess, then exercises the read-only API surface and safe error/side-effect
contracts. It never sends prompt text to the model (no LLM calls / no cost) and
never touches the real ~/.pi/eink state.
"""

import base64
import http.client
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
VIEWER = ROOT / "viewer" / "server.py"
BRIDGE_EXT = ROOT / "extensions" / "eink-bridge.ts"
TOKEN = "a" * 32
SID = "01a2dead-beef-7000-8000-000000000001"
PNG_B64 = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk"
           "+A8AAQUBAScY42YAAAAASUVORK5CYII=")
VIEWER_PORT = 8139
BRIDGE_PORT = 8096
CHECKS = []


def check(name, cond, detail=""):
    CHECKS.append((name, bool(cond), detail))
    print("[%s] %s%s" % ("PASS" if cond else "FAIL", name,
                         (" — " + str(detail)) if detail and not cond else ""))
    if not cond:
        raise AssertionError("%s: %s" % (name, detail))


def request(base, path, method="GET", body=None, headers=None, token=TOKEN, timeout=10):
    u = urllib.parse.urlsplit(base)
    conn = http.client.HTTPConnection(u.hostname, u.port, timeout=timeout)
    hdrs = {"User-Agent": "NativeGateG6/1.0"}
    if token:
        hdrs["Authorization"] = "Bearer " + token
    payload = None
    if body is not None:
        payload = json.dumps(body, ensure_ascii=False).encode("utf-8")
        hdrs["Content-Type"] = "application/json"
    if headers:
        hdrs.update(headers)
    conn.request(method, path, body=payload, headers=hdrs)
    res = conn.getresponse()
    raw = res.read()
    out = {k.lower(): v for k, v in res.getheaders()}
    status = res.status
    conn.close()
    try:
        parsed = json.loads(raw.decode("utf-8"))
    except Exception:
        parsed = None
    return status, out, raw, parsed


def read_sse(resp, timeout_lines=600):
    event, ident, data = None, None, []
    for _ in range(timeout_lines):
        line = resp.readline()
        if not line:
            break
        text = line.decode("utf-8", "replace").rstrip("\r\n")
        if text == "":
            if event or data:
                try:
                    parsed = json.loads("\n".join(data))
                except Exception:
                    parsed = None
                return {"event": event, "id": ident, "data": parsed}
            continue
        if text.startswith(":"):
            continue
        if text.startswith("event:"):
            event = text[6:].strip()
        elif text.startswith("id:"):
            ident = text[3:].strip()
        elif text.startswith("data:"):
            data.append(text[5:].lstrip())
    return None


def main():
    pi_bin = shutil.which("pi")
    check("pi CLI available", bool(pi_bin), pi_bin)
    agent_dir = Path.home() / ".pi" / "agent"
    check("real pi agent dir exists for auth/settings", agent_dir.is_dir())

    temp_root = Path(tempfile.mkdtemp(prefix="pi-native-g6-"))
    home = temp_root / "home"
    project = home / "projects" / "g6"
    eink = home / ".pi" / "eink"
    sessions = home / ".pi" / "agent" / "sessions" / "--g6--"
    for d in (project, eink, sessions):
        d.mkdir(parents=True, exist_ok=True)
    (eink / "token").write_text(TOKEN + "\n")
    session_file = sessions / (SID + ".jsonl")
    rows = [
        {"type": "session", "id": SID, "cwd": str(project)},
        {"type": "message", "id": "u1", "timestamp": 1700000001000,
         "message": {"role": "user", "content": [{"type": "text", "text": "G6 hello"}]}},
        {"type": "message", "id": "a1", "timestamp": 1700000002000,
         "message": {"role": "assistant", "content": [
             {"type": "text", "text": "G6 reply from real session file"},
             {"type": "image", "data": PNG_B64, "mimeType": "image/png"},
         ]}},
    ]
    session_file.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")

    env = os.environ.copy()
    env.update({
        "HOME": str(home),
        "EINK_BRIDGE_PORT": str(BRIDGE_PORT),
        "EINK_PROJECT_ROOTS": str(home / "projects"),
        "EINK_PORT": str(VIEWER_PORT),
    })
    # Second extension that asks ctx.ui.confirm on demand: proves the bridge intercepts
    # the shared ExtensionUIContext and that an app reply resolves the caller's promise.
    probe_ext = temp_root / "probe-ext.ts"
    probe_trigger = temp_root / "probe.trigger"
    probe_out = temp_root / "probe.out"
    probe_ext.write_text(
        "import { existsSync, writeFileSync } from \"node:fs\";\n"
        "export default function (pi: any) {\n"
        "  pi.on(\"session_start\", async (_event: any, ctx: any) => {\n"
        "    const trigger = process.env.PROBE_TRIGGER ?? \"\";\n"
        "    const out = process.env.PROBE_OUT ?? \"\";\n"
        "    if (!trigger || !out) return;\n"
        "    const timer = setInterval(async () => {\n"
        "      if (!existsSync(trigger)) return;\n"
        "      clearInterval(timer);\n"
        "      try {\n"
        "        const answer = await ctx.ui.confirm(\"Send message\", \"Send to peer\");\n"
        "        writeFileSync(out, JSON.stringify({ answer }));\n"
        "      } catch (err) {\n"
        "        writeFileSync(out, JSON.stringify({ error: String(err) }));\n"
        "      }\n"
        "    }, 100);\n"
        "  });\n"
        "}\n", encoding="utf-8")
    env.update({"PROBE_TRIGGER": str(probe_trigger), "PROBE_OUT": str(probe_out)})
    pi_log = open(temp_root / "pi.log", "wb")
    pi_proc = subprocess.Popen([
        pi_bin, "--mode", "rpc",
        "--no-extensions", "--extension", str(BRIDGE_EXT),
        "--extension", str(probe_ext),
        "--agent-dir", str(agent_dir),
        "--session", str(session_file),
        "--no-tools", "--no-skills", "--no-context-files",
        "--no-prompt-templates", "--no-mcp",
    ], cwd=str(project), env=env, stdin=subprocess.PIPE,
        stdout=pi_log, stderr=subprocess.STDOUT)
    viewer_proc = None
    viewer_log = open(temp_root / "viewer.log", "wb")
    try:
        # wait for the real bridge to register
        bridges = {}
        deadline = time.time() + 20
        while time.time() < deadline:
            try:
                bridges = json.loads((eink / "bridges.json").read_text())
            except Exception:
                bridges = {}
            if SID in bridges:
                break
            if pi_proc.poll() is not None:
                break
            time.sleep(0.2)
        check("real pi bridge registered session", SID in bridges,
              {"pi_rc": pi_proc.poll(), "bridges": bridges,
               "pi_log": (temp_root / "pi.log").read_text(errors="replace")[-800:]})
        info = bridges[SID]
        port = int(info.get("port") or 0)
        check("real bridge port allocated", BRIDGE_PORT <= port < BRIDGE_PORT + 20, port)
        check("real bridge registered session file", info.get("sessionFile") == str(session_file),
              info.get("sessionFile"))

        v_env = env.copy()
        v_env.update({
            "EINK_BIND": "127.0.0.1",
            "EINK_NO_PIN": "1",
            # G6 exercises the legacy plaintext /api/v1 contract like G1's fixture;
            # production default is strict E2EE (no plaintext window).
            "EINK_E2EE_LEGACY_PLAINTEXT": "1",
        })
        viewer_proc = subprocess.Popen([sys.executable, str(VIEWER)], env=v_env,
                                       stdout=viewer_log, stderr=subprocess.STDOUT)
        base = "http://127.0.0.1:%d" % VIEWER_PORT
        deadline = time.time() + 12
        up = False
        while time.time() < deadline:
            try:
                st, _h, _raw, _d = request(base, "/api/v1/health", token=None, timeout=1)
                if st == 200:
                    up = True
                    break
            except Exception:
                pass
            time.sleep(0.15)
        check("real viewer started", up, (temp_root / "viewer.log").read_text(errors="replace")[-800:])

        # sessions list includes the live real pi session
        status, _h, _raw, data = request(base, "/api/v1/sessions")
        rows_api = data.get("sessions", []) if isinstance(data, dict) else []
        hit = [s for s in rows_api if s.get("id") == SID]
        check("sessions lists real bridge session live",
              status == 200 and len(hit) == 1 and hit[0].get("live") is True
              and hit[0].get("port") == port, hit)

        # snapshot: real bridge state + real session messages + image
        status, _h, _raw, snap = request(base, "/api/v1/sessions/%s/snapshot" % SID)
        check("real snapshot 200", status == 200 and isinstance(snap, dict), snap)
        session = snap["session"]
        check("real snapshot live/model/thinking",
              session.get("live") is True and bool(session.get("model"))
              and bool(session.get("thinking")), session)
        check("real snapshot busy false while idle", session.get("busy") is False)
        check("real snapshot context tokens > 0",
              isinstance(session.get("context"), dict)
              and int(session["context"].get("tokens") or 0) > 0, session.get("context"))
        texts = [b.get("text", "") for m in snap.get("messages", [])
                 for b in m.get("blocks", []) if b.get("type") == "text"]
        check("real snapshot messages from session file",
              "G6 hello" in texts and any("G6 reply" in t for t in texts), texts)
        image_blocks = [b for m in snap.get("messages", []) for b in m.get("blocks", [])
                        if b.get("type") == "image"]
        check("real snapshot image block url", len(image_blocks) == 1
              and image_blocks[0].get("url", "").startswith("/api/v1/sessions/%s/images/" % SID),
              image_blocks)
        if image_blocks:
            status, headers, raw, _d = request(base, image_blocks[0]["url"])
            check("real viewer serves session image", status == 200
                  and headers.get("content-type") == "image/png" and raw.startswith(b"\x89PNG"))
        cards = snap.get("cards", {})
        check("real snapshot cards empty", cards.get("ask") == [] and cards.get("approval") is None
              and cards.get("queue") == [], cards)

        # real bridge /suggest proxy
        status, _h, _raw, sug = request(base, "/api/v1/sessions/%s/suggest?q=/" % SID)
        items = sug.get("items", []) if isinstance(sug, dict) else []
        check("real bridge suggest returns commands",
              status == 200 and any(str(i.get("text", "")).startswith("/") for i in items),
              items)
        check("real bridge suggest includes /model",
              any(i.get("text") == "/model" for i in items), items)

        # real bridge /queue read
        status, _h, _raw, queue = request(base, "/api/v1/sessions/%s/queue" % SID)
        check("real bridge queue proxy empty", status == 200
              and isinstance(queue, dict) and queue.get("items") == [], queue)

        # safe error contracts (no LLM calls / no queue mutations)
        status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/approve" % SID, "POST")
        check("real bridge approve with no pending -> 409", status == 409
              and isinstance(data, dict) and data.get("ok") is False and data.get("msg"), (status, data))
        status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/answer" % SID, "POST",
                                         body={"toolCallId": "nonexistent-ask", "cancel": False,
                                               "answers": []})
        check("real bridge answer unknown questionnaire -> 404", status == 404
              and isinstance(data, dict) and data.get("ok") is False, (status, data))
        status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/qdel" % SID, "POST",
                                         body={"i": 999})
        check("real bridge qdel missing queue item -> 404", status == 404
              and isinstance(data, dict) and data.get("ok") is False, (status, data))
        status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/stop" % SID, "POST")
        check("real bridge stop while idle -> 200 ok", status == 200
              and isinstance(data, dict) and data.get("ok") is True, (status, data))
        status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % SID, "POST",
                                         body={"text": ""})
        check("empty say rejected before bridge (400)", status == 400)

        # SSE: real bridge state + append to session file -> update event
        u = urllib.parse.urlsplit(base)
        conn = http.client.HTTPConnection(u.hostname, u.port, timeout=10)
        conn.request("GET", "/api/v1/sessions/%s/events?limit=50" % SID,
                     headers={"Authorization": "Bearer " + TOKEN,
                              "Accept": "text/event-stream"})
        res = conn.getresponse()
        check("real SSE 200 event-stream", res.status == 200
              and res.getheader("Content-Type", "").startswith("text/event-stream"))
        first = read_sse(res)
        check("real SSE first snapshot", first and first["event"] == "snapshot"
              and isinstance(first["data"], dict)
              and first["data"]["session"]["model"] == session["model"], first)
        appended = {
            "type": "message", "id": "a2", "timestamp": 1700000003000,
            "message": {"role": "assistant",
                        "content": [{"type": "text", "text": "G6 real bridge SSE update"}]},
        }
        with session_file.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(appended, ensure_ascii=False) + "\n")
        update = None
        for _ in range(15):
            evt = read_sse(res)
            if evt and evt["event"] == "update":
                update = evt
                break
        check("real SSE update after session append", update is not None)
        utexts = [b.get("text", "") for m in update["data"]["messages"]
                  for b in m.get("blocks", []) if b.get("type") == "text"]
        check("real SSE update contains appended text",
              any("G6 real bridge SSE update" in t for t in utexts), utexts)
        check("real SSE update keeps real bridge model",
              update["data"]["session"]["model"] == session["model"])
        conn.close()

        # App-answerable blocking ctx.ui dialog: another extension calls
        # ctx.ui.confirm; the bridge offers it as session.uiDialog and the app's
        # actions/uianswer resolves that caller's promise.
        status, _h, _raw, ver = request(base, "/api/v1/version")
        live_row = next((s for s in (ver or {}).get("sessions", [])
                         if s.get("id") == SID), {})
        check("real bridge advertises uiAnswer",
              "uiAnswer" in (live_row.get("features") or [])
              and "uiAnswerLive" in (live_row.get("features") or []),
              live_row.get("features"))
        request(base, "/api/v1/sessions/%s/snapshot" % SID)
        probe_trigger.write_text("go", encoding="utf-8")
        dialog = None
        deadline = time.time() + 10
        while time.time() < deadline:
            status, _h, _raw, snap_d = request(base, "/api/v1/sessions/%s/snapshot" % SID)
            if isinstance(snap_d, dict):
                dialog = snap_d.get("session", {}).get("uiDialog")
            if dialog:
                break
            time.sleep(0.3)
        check("real pi ctx.ui.confirm surfaces as uiDialog",
              isinstance(dialog, dict) and dialog.get("kind") == "confirm"
              and dialog.get("title") == "Send message"
              and dialog.get("message") == "Send to peer", dialog)
        status, _h, _raw, answered = request(
            base, "/api/v1/sessions/%s/actions/uianswer" % SID, "POST",
            body={"id": dialog["id"], "value": True})
        check("real uiDialog answered from app",
              status == 200 and isinstance(answered, dict) and answered.get("ok") is True,
              (status, answered))
        answer = None
        deadline = time.time() + 8
        while time.time() < deadline:
            if probe_out.exists():
                try:
                    answer = json.loads(probe_out.read_text())
                except Exception:
                    answer = None
                if answer is not None:
                    break
            time.sleep(0.15)
        check("real ctx.ui.confirm resolved with app answer", answer == {"answer": True}, answer)
        status, _h, _raw, snap_after = request(base, "/api/v1/sessions/%s/snapshot" % SID)
        check("real uiDialog and desktop banner clear after answer",
              status == 200
              and snap_after.get("session", {}).get("uiDialog") is None
              and snap_after.get("session", {}).get("waitingForUser") is None,
              snap_after.get("session", {}))

        # Real fork at an assistant reply: original session file stays untouched, the
        # fork session is created with parentSession, contains the history through that
        # reply, and registers a new live bridge whose session id comes back to the app.
        original_text = session_file.read_text()
        # Use the entry id from the session file itself (pi migrates legacy rows to
        # generated ids on load; the raw-appended SSE row is not in pi's in-memory tree).
        assistant_entry = None
        for line in original_text.splitlines():
            try:
                row = json.loads(line)
            except Exception:
                continue
            if (row.get("type") == "message"
                    and (row.get("message") or {}).get("role") == "assistant"):
                assistant_entry = row.get("id")
                break
        check("fork target assistant entry is addressable",
              isinstance(assistant_entry, str) and len(assistant_entry) > 0, assistant_entry)
        status, _h, _raw, fork_res = request(
            base, "/api/v1/sessions/%s/actions/fork" % SID, "POST",
            body={"entryId": assistant_entry, "position": "at"})
        new_sid = (fork_res or {}).get("sessionId") if isinstance(fork_res, dict) else None
        check("real fork returns ok and a new session id",
              status == 200 and fork_res.get("ok") is True
              and isinstance(new_sid, str) and new_sid and new_sid != SID,
              (status, fork_res))
        check("original session file unchanged after fork",
              session_file.read_text() == original_text)
        new_bridge = None
        deadline = time.time() + 15
        while time.time() < deadline:
            try:
                registry = json.loads((eink / "bridges.json").read_text())
            except Exception:
                registry = {}
            if new_sid in registry:
                new_bridge = registry[new_sid]
                break
            time.sleep(0.25)
        check("fork registers a new live bridge", isinstance(new_bridge, dict)
              and new_bridge.get("sessionId") == new_sid, new_bridge)
        fork_path = None
        if isinstance(new_bridge, dict) and new_bridge.get("sessionFile"):
            fork_path = Path(str(new_bridge.get("sessionFile")))
        check("fork session file created", bool(fork_path) and fork_path.is_file(), fork_path)
        if fork_path and fork_path.is_file():
            fork_rows = [json.loads(line) for line in fork_path.read_text().splitlines() if line.strip()]
            header = fork_rows[0] if fork_rows else {}
            check("fork header links parentSession to original",
                  header.get("id") == new_sid
                  and header.get("parentSession") == str(session_file), header)
            fork_texts = [b.get("text", "") for r in fork_rows
                          if r.get("type") == "message"
                          for b in (r.get("message", {}).get("content") or [])
                          if isinstance(b, dict) and b.get("type") == "text"]
            check("fork keeps history through the reply",
                  any("G6 hello" in t for t in fork_texts)
                  and any("G6 reply" in t for t in fork_texts), fork_texts)
            check("fork excludes later appended messages",
                  not any("G6 real bridge SSE update" in t for t in fork_texts), fork_texts)
        status, _h, _raw, new_snap = request(
            base, "/api/v1/sessions/%s/snapshot?limit=20" % new_sid) if new_sid else (0, {}, b"", None)
        check("viewer serves the forked session",
              status == 200 and isinstance(new_snap, dict)
              and new_snap.get("session", {}).get("id") == new_sid,
              (status, new_sid))

        # verify safety: no queue file entries created / no pending touched
        check("no real queue file mutation", not (eink / "queue.json").exists()
              or json.loads((eink / "queue.json").read_text() or "{}") == {})
        print("G6 OK: %d/%d checks passed" % (len(CHECKS), len(CHECKS)))
        return 0
    finally:
        if viewer_proc is not None:
            viewer_proc.terminate()
            try:
                viewer_proc.wait(timeout=4)
            except Exception:
                viewer_proc.kill()
        try:
            pi_proc.terminate()
            pi_proc.wait(timeout=4)
        except Exception:
            try:
                pi_proc.kill()
            except Exception:
                pass
        for fh in (pi_log, viewer_log):
            try:
                fh.close()
            except Exception:
                pass
        shutil.rmtree(temp_root, ignore_errors=True)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except AssertionError as err:
        print("G6 FAILED: %s" % err, file=sys.stderr)
        sys.exit(1)
    except Exception as err:
        print("G6 ERROR: %r" % (err,), file=sys.stderr)
        sys.exit(1)
