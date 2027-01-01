#!/usr/bin/env python3
"""G1: black-box API contract test against a real viewer process + fake bridge.

Starts nothing itself: `scripts/native_fixture.py` must be running and its state file
passed via `--state-file`. Every assertion is a machine check; failures exit non-zero.
"""

import argparse
import base64
import http.client
import json
import os
import stat
import sys
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "viewer"))
from contract import SchemaValidator  # noqa: E402
from e2ee_client import E2EEGateClient  # noqa: E402

VALIDATOR = SchemaValidator()
PNG_B64 = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk"
           "+A8AAQUBAScY42YAAAAASUVORK5CYII=")
CHECKS = []


def check(name, condition, detail=""):
    CHECKS.append((name, bool(condition), detail))
    mark = "PASS" if condition else "FAIL"
    print("[%s] %s%s" % (mark, name, (" — " + str(detail)) if detail and not condition else ""))
    if not condition:
        raise AssertionError("%s: %s" % (name, detail))


def validate_contract(name, payload, schema):
    errors = VALIDATOR.validate(payload, schema)
    check(name, not errors, "; ".join(errors[:6]))


def request(base_url, path, method="GET", token=None, body=None, headers=None, timeout=8):
    u = urllib.parse.urlsplit(base_url)
    conn = http.client.HTTPConnection(u.hostname, u.port, timeout=timeout)
    hdrs = {"User-Agent": "NativeGate/1.0"}
    if token is not None:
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
    out_headers = {k.lower(): v for k, v in res.getheaders()}
    status = res.status
    conn.close()
    try:
        parsed = json.loads(raw.decode("utf-8"))
    except Exception:
        parsed = None
    return status, out_headers, raw, parsed


def control(control_url, path, method="GET", body=None):
    status, _h, _raw, parsed = request(control_url, path, method=method, body=body)
    if status != 200:
        raise AssertionError("control %s -> %s" % (path, status))
    return parsed


def validate_snapshot(snap, sid):
    check("snapshot is object", isinstance(snap, dict))
    for key in ("session", "messages", "runtime", "cards", "cursor"):
        check("snapshot has %s" % key, key in snap)
    session = snap["session"]
    for key, typ in (("id", str), ("cwd", str), ("project", str), ("title", str),
                     ("live", bool), ("busy", bool), ("activity", str), ("model", str),
                     ("thinking", str), ("queued", int), ("pending", bool), ("caps", str)):
        check("session.%s type %s" % (key, typ.__name__), isinstance(session.get(key), typ),
              repr(session.get(key)))
    check("session.id matches", session["id"] == sid)
    check("session.context is object", isinstance(session.get("context"), dict))
    check("session.usage is object", isinstance(session.get("usage"), dict))
    check("messages is list", isinstance(snap["messages"], list))
    for msg in snap["messages"]:
        for key in ("id", "role", "blocks"):
            check("message has %s" % key, key in msg)
        check("message.role str", isinstance(msg["role"], str))
        check("message.blocks list", isinstance(msg["blocks"], list))
    runtime = snap["runtime"]
    check("runtime.busy bool", isinstance(runtime.get("busy"), bool))
    check("runtime.seq int", isinstance(runtime.get("seq"), int))
    check("runtime.epoch non-empty string", isinstance(runtime.get("epoch"), str) and bool(runtime.get("epoch")))
    check("cursor matches runtime.seq", snap["cursor"] == str(runtime.get("seq")))
    cards = snap["cards"]
    for key in ("ask", "approval", "queue", "todos", "bg", "workflows", "subagents"):
        check("cards.%s present" % key, key in cards)
    check("cursor string", isinstance(snap["cursor"], str) and snap["cursor"].isdigit())


def read_sse_event(resp, timeout_lines=400):
    event = None
    ident = None
    data_lines = []
    for _ in range(timeout_lines):
        line = resp.readline()
        if not line:
            break
        text = line.decode("utf-8", "replace").rstrip("\r\n")
        if text == "":
            if data_lines or event:
                try:
                    parsed = json.loads("\n".join(data_lines))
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
            data_lines.append(text[5:].lstrip())
    return None


def open_sse(base_url, path, token, last_event_id=None, timeout=8):
    u = urllib.parse.urlsplit(base_url)
    conn = http.client.HTTPConnection(u.hostname, u.port, timeout=timeout)
    headers = {"Authorization": "Bearer " + token, "Accept": "text/event-stream"}
    if last_event_id:
        headers["Last-Event-ID"] = str(last_event_id)
    conn.request("GET", path, headers=headers)
    res = conn.getresponse()
    return conn, res


def wait_apns(control_url, predicate, timeout=8.0, interval=0.2):
    """Poll the fixture's fake APNs capture until `predicate(requests)` is true."""
    deadline = time.time() + timeout
    requests = []
    while time.time() < deadline:
        requests = control(control_url, "/__control/apns")["requests"]
        if predicate(requests):
            return requests
        time.sleep(interval)
    return requests


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--state-file", default="/tmp/pi-native-gate-state.json")
    args = parser.parse_args()
    state = json.loads(Path(args.state_file).read_text())
    base = state["baseURL"]
    control_url = state["bridgeURL"]
    token = state["token"]
    sid = state["sessionId"]
    sid2 = state.get("sessionId2", "")
    child_sids = state.get("childSessionIds", [])
    history_sid = state.get("historySessionId", "")
    project = state["projectDir"]
    project_root = state.get("projectRoot", "")
    extra_root = state.get("extraRoot", "")
    workdir = Path(state["workdir"])
    other_device_id = state.get("otherDeviceId", "fixture-other")
    toggle_device_id = state.get("toggleDeviceId", "fixture-toggle")
    readonly_device_id = state.get("readonlyDeviceId", "fixture-readonly")
    other_device_token = state.get("otherDeviceToken", "")
    toggle_device_token = state.get("toggleDeviceToken", "")
    readonly_device_token = state.get("readonlyDeviceToken", "")

    control(control_url, "/__control/reset", "POST", {})

    # --- health / auth
    status, _h, raw, data = request(base, "/api/v1/health")
    check("health 200", status == 200)
    check("health json", data == {"ok": True, "version": "1"}, data)
    validate_contract("contract health schema", data, "HealthResponse")
    status, _h, _raw, data = request(base, "/api/v1/me")
    check("me without bearer is 401", status == 401 and data == {"error": "unauthorized"},
          (status, data))
    validate_contract("contract unauthorized schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/snapshot" % sid, token="bad")
    check("bad bearer is 401", status == 401)
    validate_contract("contract bad bearer schema", data, "ErrorResponse")

    # --- pair + me
    status, _h, _raw, data = request(base, "/api/v1/pair", "POST",
                                     body={"token": "wrong", "name": "gate"})
    check("pair wrong token 403", status == 403 and data == {"error": "invalid_token"})
    validate_contract("contract pair error schema", data, "ErrorResponse")
    status, _h, _raw, pair = request(base, "/api/v1/pair", "POST",
                                     body={"token": token, "name": "gate-phone"})
    check("pair ok", status == 200 and pair.get("deviceToken") and pair.get("deviceId"), pair)
    validate_contract("contract pair response schema", pair, "PairResponse")
    device = pair["deviceToken"]
    status, _h, _raw, me = request(base, "/api/v1/me", token=device)
    check("me via device token", status == 200 and me.get("name") == "gate-phone"
          and me.get("caps") == "full" and me.get("version") == "1"
          and me.get("pushEnabled") is True, me)
    validate_contract("contract me schema", me, "MeResponse")
    # --- E2EE (/api/v1): info contract, handshake/RPC, replay/tamper rejection,
    # readonly enforcement and legacy plaintext window.
    gate = E2EEGateClient(base)
    info_status, info, _info_raw = gate.info()
    check("e2ee info 200", info_status == 200 and isinstance(info, dict),
          (info_status, info))
    validate_contract("contract e2ee info schema", info, "E2eeInfoResponse")
    check("e2ee info enabled with contract protocol/prologue",
          info.get("enabled") is True
          and info.get("protocol") == "Noise_NK_25519_ChaChaPoly_SHA256"
          and info.get("prologue") == "pi-eink-e2ee/v1", info)
    pub = base64.b64decode(info.get("publicKey") or "")
    check("e2ee info public key is 32-byte base64",
          len(pub) == 32
          and base64.b64encode(pub).decode("ascii") == info.get("publicKey"))
    import hashlib as _hashlib
    check("e2ee info fingerprint matches public key",
          info.get("fingerprint") == "sha256:" + _hashlib.sha256(pub).hexdigest())

    hs_status, hs = gate.handshake()
    check("e2ee handshake 200 with session id and ack",
          hs_status == 200 and len(str(hs.get("sid", ""))) == 32
          and hs.get("ack") == {"v": 1, "ok": True}, (hs_status, hs))
    replay_rid = "b" * 32
    hs_replay_status, hs_replay = gate.handshake(rid=replay_rid)
    check("e2ee handshake first rid 200", hs_replay_status == 200, hs_replay)
    hs_dup_status, hs_dup = gate.handshake(rid=replay_rid)
    check("e2ee handshake replay rid rejected",
          hs_dup_status == 400 and hs_dup == {"error": "e2ee_bad_handshake"},
          (hs_dup_status, hs_dup))
    hs_ts_status, hs_ts = gate.handshake(ts=int(time.time()) - 301)
    check("e2ee handshake stale ts rejected",
          hs_ts_status == 400 and hs_ts == {"error": "e2ee_bad_handshake"},
          (hs_ts_status, hs_ts))

    outer, inner, _ih, body, frames, raw = gate.rpc("GET", "/api/v1/me", token=device)
    rpc_me = json.loads(body.decode("utf-8")) if body else None
    check("e2ee rpc /me 200 decrypted full caps",
          outer == 200 and inner == 200 and isinstance(rpc_me, dict)
          and rpc_me.get("name") == "gate-phone" and rpc_me.get("caps") == "full",
          (outer, inner, rpc_me))
    validate_contract("contract e2ee rpc me schema", rpc_me, "MeResponse")
    check("e2ee rpc frames start with head and end with end frame",
          isinstance(frames, list) and len(frames) >= 2
          and frames[0].get("kind") == "head" and frames[-1].get("kind") == "end",
          frames[:1])
    check("e2ee rpc wire hides token/path/plaintext",
          bool(raw) and device.encode() not in raw
          and b"gate-phone" not in raw and b"/api/v1/me" not in raw)

    rid = "c" * 32
    env = gate.envelope("GET", "/api/v1/me", token=device, rid=rid)
    sealed = gate.seal(env)
    st1, _h1, raw1 = gate.rpc_raw(sealed)
    check("e2ee rpc first rid 200", st1 == 200, st1)
    st2, _h2, raw2 = gate.rpc_raw(sealed)
    check("e2ee rpc replay rejected",
          st2 == 400 and json.loads(raw2.decode("utf-8")) == {"error": "e2ee_replay"},
          (st2, raw2[:120]))
    tampered = sealed[:-1] + bytes([sealed[-1] ^ 0x01])
    st3, _h3, raw3 = gate.rpc_raw(tampered)
    check("e2ee rpc tampered ciphertext rejected",
          st3 == 400 and json.loads(raw3.decode("utf-8")) == {"error": "e2ee_bad_envelope"},
          (st3, raw3[:120]))
    st4, _h4, raw4 = gate.rpc_raw(sealed, sid="f" * 32)
    check("e2ee rpc unknown session rejected",
          st4 == 401 and json.loads(raw4.decode("utf-8")) == {"error": "e2ee_session_expired"},
          (st4, raw4[:120]))

    outer, inner, _ih, body, _frames, _raw = gate.rpc(
        "POST", "/api/v1/maintenance/reload-sessions", token=readonly_device_token, body={})
    ro = json.loads(body.decode("utf-8")) if body else None
    check("e2ee rpc enforces readonly caps",
          outer == 200 and inner == 403 and ro == {"ok": False, "error": "readonly"},
          (outer, inner, ro))
    outer, inner, _ih, body, _frames, _raw = gate.rpc("GET", "/api/v1/me")
    check("e2ee rpc without token stays 401",
          outer == 200 and inner == 401
          and json.loads(body.decode("utf-8")) == {"error": "unauthorized"},
          (outer, inner, body[:120]))
    legacy_status, _lvh, _lvraw, legacy_me = request(base, "/api/v1/me", token=device)
    check("legacy plaintext /me still works by default",
          legacy_status == 200 and legacy_me.get("name") == "gate-phone",
          (legacy_status, legacy_me))

    status, _h, _raw, version = request(base, "/api/v1/version", token=device)
    check("version overview exposes protocol metadata",
          status == 200 and version.get("apiVersion") == "1"
          and version.get("bridgeProtocol") == 2 and version.get("minAppVersion")
          and isinstance(version.get("sessions"), list), version)
    validate_contract("contract version schema", version, "VersionResponse")
    version_row = next((s for s in version.get("sessions", []) if s.get("id") == sid), {})
    check("version overview lists current main session as current bridge",
          version_row.get("legacy") is False and version_row.get("protocol") == 2
          and "reload" in version_row.get("features", []), version_row)
    control(control_url, "/__control/set", "POST", {"legacyBridge": True})
    status, _h, _raw, stale = request(base, "/api/v1/version", token=device)
    stale_row = next((s for s in stale.get("sessions", []) if s.get("id") == sid), {})
    check("version overview marks legacy bridge",
          status == 200 and stale_row.get("legacy") is True
          and stale_row.get("protocol") is None and stale_row.get("canReload") is True,
          stale_row)
    control(control_url, "/__control/actions", "DELETE")
    status, _h, _raw, reloaded = request(
        base, "/api/v1/maintenance/reload-sessions", "POST", token=device, body={})
    check("bulk reload reloads stale idle session",
          status == 200 and reloaded.get("ok") is True and sid in reloaded.get("reloaded", []),
          reloaded)
    validate_contract("contract reload sessions schema", reloaded, "ReloadSessionsResponse")
    acts = control(control_url, "/__control/actions")["actions"]
    check("bulk reload sends /reload slash via bridge",
          len(acts) >= 1 and all(a["action"] == "say" and a["fields"].get("text") == "/reload"
                                 for a in acts),
          acts)
    status, _h, _raw, fresh = request(base, "/api/v1/version", token=device)
    fresh_row = next((s for s in fresh.get("sessions", []) if s.get("id") == sid), {})
    check("bulk reload upgrades legacy session status",
          status == 200 and fresh_row.get("legacy") is False and fresh_row.get("protocol") == 2,
          fresh_row)
    control(control_url, "/__control/set", "POST", {"idle": False, "legacyBridge": True})
    status, _h, _raw, busy_reload = request(
        base, "/api/v1/maintenance/reload-sessions", "POST", token=device, body={})
    check("bulk reload skips busy stale session",
          status == 200 and any(s.get("id") == sid and s.get("reason") == "busy"
                                for s in busy_reload.get("skipped", [])), busy_reload)
    control(control_url, "/__control/set", "POST", {"idle": True, "legacyBridge": False})

    devices_path = workdir / ".pi" / "eink" / "devices.json"
    check("devices.json written", devices_path.exists())
    mode = stat.S_IMODE(devices_path.stat().st_mode)
    check("devices.json mode 0600", mode == 0o600, oct(mode))
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s/caps" % pair.get("deviceId", ""), "POST",
        token=device, body={"caps": "readonly"})
    check("current device cannot self-downgrade -> 400", status == 400
          and data == {"ok": False, "error": "cannot_downgrade_current"}, (status, data))

    # --- devices / caps management
    status, _h, raw, data = request(base, "/api/v1/devices", token=token)
    check("devices list 200 with master token", status == 200 and isinstance(data, dict)
          and isinstance(data.get("devices"), list), (status, data))
    validate_contract("contract devices schema", data, "DevicesResponse")
    listed = {d.get("id"): d for d in data.get("devices", [])}
    check("devices list contains fixture-other current=false",
          other_device_id in listed and listed[other_device_id].get("current") is False,
          listed.get(other_device_id))
    check("devices list readonly fixture has readonly caps",
          readonly_device_id in listed
          and listed[readonly_device_id].get("caps") == "readonly",
          listed.get(readonly_device_id))
    check("devices list never returns token",
          all("token" not in d for d in data.get("devices", []))
          and (not other_device_token or other_device_token.encode() not in raw)
          and (not readonly_device_token or readonly_device_token.encode() not in raw), data)
    status2, _h, _raw, again = request(base, "/api/v1/devices", token=token)
    check("devices list stable order", status2 == 200
          and [d.get("id") for d in again.get("devices", [])]
          == [d.get("id") for d in data.get("devices", [])], again)
    status, _h, _raw, data = request(base, "/api/v1/devices", token=other_device_token)
    views = {d.get("id"): d for d in data.get("devices", [])} if status == 200 else {}
    check("devices list marks current for device token",
          status == 200 and views.get(other_device_id, {}).get("current") is True
          and views.get(toggle_device_id, {}).get("current") is False,
          (status, data))

    status, _h, _raw, pair_ro = request(base, "/api/v1/pair", "POST",
                                        body={"token": token, "name": "gate-readonly",
                                              "readonly": True})
    check("pair readonly caps", status == 200 and pair_ro.get("caps") == "readonly"
          and pair_ro.get("deviceToken"), (status, pair_ro))
    status, _h, _raw, me_ro = request(base, "/api/v1/me",
                                      token=pair_ro.get("deviceToken", "") if pair_ro else "")
    check("pair readonly token reports readonly caps",
          status == 200 and me_ro.get("caps") == "readonly", (status, me_ro))

    status, _h, _raw, snap_ro = request(
        base, "/api/v1/sessions/%s/snapshot?limit=50" % sid, token=readonly_device_token)
    check("readonly device GET snapshot 200", status == 200
          and snap_ro.get("session", {}).get("caps") == "readonly", (status, snap_ro))
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/stop" % sid,
                                     "POST", token=readonly_device_token)
    check("readonly device POST action 403", status == 403
          and data == {"ok": False, "error": "readonly"}, (status, data))
    validate_contract("contract readonly error schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid,
                                     "POST", token=readonly_device_token,
                                     body={"text": "blocked"})
    check("readonly device POST message 403", status == 403
          and data == {"ok": False, "error": "readonly"}, (status, data))

    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s/caps" % toggle_device_id, "POST", token=token,
        body={"caps": "readonly"})
    check("caps set readonly 200", status == 200 and data.get("ok") is True
          and data.get("device", {}).get("caps") == "readonly", (status, data))
    validate_contract("contract device caps response schema", data, "DeviceCapsResponse")
    status, _h, _raw, me_toggle = request(base, "/api/v1/me", token=toggle_device_token)
    check("caps update applies to device token",
          status == 200 and me_toggle.get("caps") == "readonly", (status, me_toggle))
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s/caps" % toggle_device_id, "POST", token=token,
        body={"caps": "full"})
    check("caps restore full 200", status == 200 and data.get("ok") is True
          and data.get("device", {}).get("caps") == "full", (status, data))
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s/caps" % toggle_device_id, "POST", token=token,
        body={"caps": "admin"})
    check("caps invalid 400", status == 400, (status, data))
    validate_contract("contract caps invalid schema", data, "ErrorResponse")
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s/caps" % toggle_device_id, "POST",
        token=readonly_device_token, body={"caps": "full"})
    check("readonly token caps 403", status == 403
          and data == {"ok": False, "error": "readonly"}, (status, data))
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s" % other_device_id, "DELETE",
        token=readonly_device_token)
    check("readonly token revoke 403", status == 403
          and data == {"ok": False, "error": "readonly"}, (status, data))
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s" % other_device_id, "DELETE", token=token)
    check("delete device 200", status == 200 and data == {"ok": True}, (status, data))
    validate_contract("contract delete device schema", data, "OkResponse")
    status, _h, _raw, data = request(
        base, "/api/v1/devices/%s" % other_device_id, "DELETE", token=token)
    check("delete device again 404", status == 404
          and data == {"ok": False, "error": "not_found"}, (status, data))
    validate_contract("contract delete device 404 schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/devices", token=token)
    check("devices list excludes deleted device", status == 200
          and other_device_id not in [d.get("id") for d in data.get("devices", [])], data)

    # The fixture restores devices.json on /__control/reset, so use the seeded full
    # device token from here on; the paired token is checked above.
    device = toggle_device_token

    # --- projects / sessions
    status, _h, _raw, projects = request(base, "/api/v1/projects", token=device)
    check("projects 200", status == 200 and isinstance(projects.get("projects"), list))
    validate_contract("contract projects schema", projects, "ProjectsResponse")
    for key in ("total", "hidden", "hasMore", "roots", "tempSessions"):
        check("projects has %s" % key, key in projects, projects)
    check("projects roots match configured root",
          isinstance(projects.get("roots"), list) and projects["roots"] == [project_root],
          projects.get("roots"))
    demo = [p for p in projects["projects"] if p.get("path") == project]
    check("projects exposes running flag", len(demo) == 1
          and isinstance(demo[0].get("running"), bool), demo[0].get("running") if demo else None)
    check("projects contains demo live", len(demo) == 1 and demo[0].get("live") is True
          and demo[0].get("sessionId") == sid, projects)
    check("projects returns all live sessionIds", isinstance(demo[0].get("sessionIds"), list)
          and sid in demo[0]["sessionIds"]
          and (not sid2 or sid2 in demo[0]["sessionIds"]), demo[0].get("sessionIds"))
    paths = [p.get("path") for p in projects["projects"]]
    check("temp live dir excluded from projects",
          "/tmp/pi-native-gate-temp" not in paths, paths)
    check("temp sessions hidden from native lists",
          projects.get("tempSessions") == [], projects.get("tempSessions"))
    check("worktree dirs excluded from projects",
          not any(str(p).endswith(("-wt", "-worktrees", "-worktree-copy")) for p in paths),
          paths)
    # pagination + search
    status, _h, _raw, p1 = request(base, "/api/v1/projects?limit=1", token=device)
    check("projects limit=1 pagination", status == 200 and len(p1.get("projects", [])) == 1
          and p1.get("total", 0) >= 3 and p1.get("hidden", 0) >= 2
          and p1.get("hasMore") is True and p1.get("nextOffset") == 1, p1)
    status, _h, _raw, p2 = request(base, "/api/v1/projects?limit=1&offset=1", token=device)
    check("projects offset=1 pagination", status == 200 and len(p2.get("projects", [])) == 1
          and p2["projects"][0].get("path") != p1["projects"][0].get("path"), p2)
    status, _h, _raw, ps = request(base, "/api/v1/projects?q=alp", token=device)
    check("projects search q=alp", status == 200
          and [p.get("name") for p in ps.get("projects", [])] == ["alpha"]
          and ps.get("total") == 1 and ps.get("hidden") == 0, ps)
    status, _h, _raw, pz = request(base, "/api/v1/projects?q=zzz", token=device)
    check("projects search empty", status == 200 and pz.get("projects") == []
          and pz.get("total") == 0 and pz.get("hasMore") is False, pz)
    # roots configuration
    status, _h, _raw, _d = request(base, "/api/v1/projects/roots", "POST",
                                   body={"roots": [extra_root]})
    check("project roots update requires auth", status == 401)
    status, _h, _raw, _d = request(base, "/api/v1/projects/roots", "POST", token=device,
                                   body={"roots": ["relative/path"]})
    check("project roots reject relative path", status == 400)
    status, _h, _raw, _d = request(base, "/api/v1/projects/roots", "POST", token=device,
                                   body={"roots": ["/definitely/not/here"]})
    check("project roots reject missing dir", status == 400)
    status, _h, _raw, updated = request(base, "/api/v1/projects/roots", "POST", token=device,
                                        body={"roots": [extra_root]})
    check("project roots update ok", status == 200 and updated.get("ok") is True
          and updated.get("roots") == [extra_root], (status, updated))
    validate_contract("contract project roots schema", updated, "ProjectRootsResponse")
    status, _h, _raw, pg = request(base, "/api/v1/projects", token=device)
    check("projects reflect new root", any(p.get("name") == "gamma"
          for p in pg.get("projects", [])) and pg.get("roots") == [extra_root], pg)
    status, _h, _raw, restored = request(base, "/api/v1/projects/roots", "POST", token=device,
                                         body={"roots": [project_root]})
    check("project roots restore", status == 200 and restored.get("roots") == [project_root])
    status, _h, _raw, projects = request(base, "/api/v1/projects", token=device)
    check("projects back to default root", any(p.get("path") == project
          for p in projects.get("projects", [])) and projects.get("roots") == [project_root],
          projects.get("roots"))
    status, _h, _raw, sessions = request(
        base, "/api/v1/sessions?project=" + urllib.parse.quote(project, safe=""), token=device)
    rows = sessions.get("sessions", [])
    hit = [s for s in rows if s.get("id") == sid]
    check("sessions lists fixture", len(hit) == 1 and hit[0].get("live") is True
          and hit[0].get("title") == "Native E2E Session", rows)
    listed_ids = {s.get("id") for s in rows}
    check("sessions list excludes workflow/subagent child sessions",
          not (listed_ids & set(child_sids)), (listed_ids, child_sids))
    expected_ids = {sid} | ({sid2} if sid2 else set()) | ({history_sid} if history_sid else set())
    check("sessions list includes all main sessions only", listed_ids == expected_ids, listed_ids)
    validate_contract("contract sessions schema", sessions, "SessionsResponse")
    control(control_url, "/__control/set", "POST", {
        "bg": [{"id": "bg-run", "name": "sleep 30", "status": "running",
                "startTime": 1700000000000, "isAgent": False},
               {"id": "bg-done", "name": "done", "status": "completed",
                "startTime": 1700000000000, "endTime": 1700000001000, "isAgent": False}],
    })
    status, _h, _raw, sessions_bg = request(
        base, "/api/v1/sessions?project=" + urllib.parse.quote(project, safe=""), token=device)
    bg_rows = [s for s in (sessions_bg or {}).get("sessions", []) if s.get("id") == sid]
    check("sessions reports running background tasks",
          status == 200 and len(bg_rows) == 1 and bg_rows[0].get("live") is True
          and bg_rows[0].get("bgRunning") == 1, sessions_bg)
    validate_contract("contract sessions bg schema", sessions_bg, "SessionsResponse")
    control(control_url, "/__control/set", "POST", {"bg": []})

    # --- home workbench summary (attention / focus / recent)
    status, _h, _raw, workbench = request(base, "/api/v1/workbench", token=device)
    check("workbench 200", status == 200 and isinstance(workbench, dict))
    validate_contract("contract workbench schema", workbench, "WorkbenchResponse")
    focus = workbench.get("focus")
    attention_ids = {s.get("id") for s in workbench.get("attention", [])}
    recent_ids = [s.get("id") for s in workbench.get("recent", [])]
    check("workbench focus is a live main session",
          isinstance(focus, dict) and focus.get("live") is True and focus.get("id") == sid,
          focus)
    wb_rows = workbench.get("attention", []) + workbench.get("recent", []) + ([focus] if focus else [])
    check("workbench session rows carry projectName",
          focus.get("projectName") == "demo"
          and all(s.get("projectName") == Path(s.get("cwd") or s.get("project") or "").name
                  for s in wb_rows),
          workbench)
    check("workbench recent excludes focus",
          focus.get("id") not in recent_ids and focus.get("id") not in attention_ids
          and len(recent_ids) <= 5, (attention_ids, recent_ids))
    if sid2:
        status, _h, _raw, wb_pin = request(base, "/api/v1/workbench?focus=" + sid2, token=device)
        pinned = (wb_pin or {}).get("focus") if isinstance(wb_pin, dict) else None
        check("workbench pinned focus overrides auto",
              status == 200 and isinstance(pinned, dict) and pinned.get("id") == sid2
              and sid2 not in [s.get("id") for s in (wb_pin or {}).get("recent", [])],
              wb_pin)
        validate_contract("contract workbench pinned schema", wb_pin, "WorkbenchResponse")
    control(control_url, "/__control/set", "POST", {
        "bg": [{"id": "bg-run", "name": "sleep 30", "status": "running",
                "startTime": 1700000000000, "isAgent": False}],
    })
    status, _h, _raw, wb_bg = request(base, "/api/v1/workbench", token=device)
    wb_bg_focus = (wb_bg or {}).get("focus") if isinstance(wb_bg, dict) else None
    check("workbench focus reports running background tasks",
          status == 200 and isinstance(wb_bg_focus, dict)
          and wb_bg_focus.get("id") == sid and wb_bg_focus.get("bgRunning") == 1,
          wb_bg)
    validate_contract("contract workbench bg schema", wb_bg, "WorkbenchResponse")
    control(control_url, "/__control/set", "POST", {"bg": []})
    # --- home portfolio (declared business lines + attached projects)
    status, _h, _raw, portfolio = request(base, "/api/v1/portfolio", token=device)
    check("portfolio 200", status == 200 and isinstance(portfolio, dict), (status, portfolio))
    validate_contract("contract portfolio schema", portfolio, "PortfolioResponse")
    plines = portfolio.get("lines", [])
    check("portfolio keeps declared line order",
          [line.get("id") for line in plines] == ["demo-line", "alpha-line"], portfolio)
    first_line = plines[0] if plines else {}
    check("portfolio line carries stage/next/blocker/metrics",
          first_line.get("stage") == "上线中"
          and first_line.get("next") == "完成第二租户上线"
          and first_line.get("blocker") == ""
          and first_line.get("metrics") == [{"label": "租户", "value": "2"}],
          first_line)
    check("portfolio line attaches demo and drops unknown dirs",
          [p.get("path") for p in first_line.get("projects", [])] == [project],
          first_line.get("projects"))
    check("portfolio project rows match /projects live state",
          bool(first_line.get("projects")) and first_line["projects"][0].get("live") is True
          and sid in (first_line["projects"][0].get("sessionIds") or []),
          first_line.get("projects"))
    second_line = plines[1] if len(plines) > 1 else {}
    check("portfolio second line blocker and project",
          second_line.get("blocker") == "盈利模式未定"
          and [p.get("name") for p in second_line.get("projects", [])] == ["alpha"],
          second_line)
    meta = portfolio.get("meta", {}) if isinstance(portfolio, dict) else {}
    check("portfolio meta counts and derived state",
          meta.get("staleAfterDays") == 7
          and meta.get("counts", {}).get("total") == 2
          and meta.get("counts", {}).get("attention") == 1
          and isinstance(first_line.get("reviewedAt"), int)
          and first_line.get("derived", {}).get("status") in ("waiting", "busy", "live")
          and "blocker" in second_line.get("derived", {}).get("attentionReasons", [])
          and "no_next" in second_line.get("derived", {}).get("attentionReasons", []),
          (meta, first_line.get("derived"), second_line.get("derived")))
    status, _h, _raw, updated = request(
        base, "/api/v1/portfolio/lines/demo-line", "POST", token=device,
        body={"next": "完成第三租户上线", "blocker": "等待合同"})
    check("portfolio line edit 200 with reviewedAt",
          status == 200 and (updated or {}).get("ok") is True
          and (updated or {}).get("line", {}).get("next") == "完成第三租户上线"
          and (updated or {}).get("line", {}).get("blocker") == "等待合同"
          and int((updated or {}).get("line", {}).get("reviewedAt") or 0) > 0,
          (status, updated))
    validate_contract("contract portfolio edit schema", updated, "PortfolioLineUpdateResponse")
    status, _h, _raw, _missing_key = request(
        base, "/api/v1/portfolio/lines/demo-line", "POST", token=device, body={"next": "x"})
    check("portfolio line edit missing blocker 400",
          status == 400 and (_missing_key or {}).get("error") == "invalid_line",
          (status, _missing_key))
    status, _h, _raw, _after = request(base, "/api/v1/portfolio", token=device)
    edited = next((l for l in (_after or {}).get("lines", []) if l.get("id") == "demo-line"), {})
    check("portfolio line edit persists", edited.get("next") == "完成第三租户上线"
          and edited.get("blocker") == "等待合同", edited)
    status, _h, _raw, _bad = request(
        base, "/api/v1/portfolio/lines/missing", "POST", token=device,
        body={"next": "x", "blocker": ""})
    check("portfolio edit unknown line 404", status == 404, (status, _bad))
    status, _h, _raw, brief = request(base, "/api/v1/supervisor/brief", token=device)
    check("supervisor brief 200 ready/unread", status == 200
          and (brief or {}).get("state") == "ready"
          and (brief or {}).get("read") is False, (status, brief))
    validate_contract("contract supervisor brief schema", brief, "SupervisorBrief")
    status, _h, _raw, read = request(base, "/api/v1/supervisor/read", "POST", token=device, body={})
    check("supervisor mark read 200", status == 200 and (read or {}).get("ok") is True,
          (status, read))
    validate_contract("contract supervisor read schema", read, "SupervisorReadResponse")
    status, _h, _raw, brief2 = request(base, "/api/v1/supervisor/brief", token=device)
    check("supervisor brief read state persists", (brief2 or {}).get("read") is True, brief2)
    # --- Step 2 WP4: plant a finished report the way the pi extension does; the
    # viewer's watcher publishes + archives it on its next 30s poll. Checked after
    # the autoloop section (later sections reset the fixture, which wipes it).
    eink_dir = workdir / ".pi" / "eink"
    history_dir = eink_dir / "supervisor" / "history"

    def archives():
        return sorted(history_dir.glob("*.json")) if history_dir.is_dir() else []
    archives_before = archives()
    check("supervisor brief historyCount equals the retained archives",
          (brief2 or {}).get("historyCount") == len(archives_before),
          ((brief2 or {}).get("historyCount"), archives_before))
    control(control_url, "/__control/supervisor/publish", "POST", body={})
    status, _h, _raw, _run = request(base, "/api/v1/supervisor/run", "POST", token=device, body={})
    check("supervisor run disabled 409", status == 409
          and (_run or {}).get("error") == "supervisor_disabled", (status, _run))
    # --- Step 2 WP1a: goal declarations, derived views and the manual-current
    # endpoint (spec §9.7 ①-⑥). Goal values are stored per fixture run, so a reset
    # clears them and this section always starts from `unknown`/`none`.
    goals_state = eink_dir / "goals-state.json"
    goal_current = "/api/v1/portfolio/lines/demo-line/goals/%s/current"

    def demo_line():
        status, _h, _raw, doc = request(base, "/api/v1/portfolio", token=device)
        line = next((row for row in (doc or {}).get("lines", [])
                     if row.get("id") == "demo-line"), {})
        return status, doc, line, {g.get("id"): g for g in line.get("goals", [])}

    status, doc_goals, line_goals, view_goals = demo_line()
    check("portfolio line declares a script goal and a manual goal",
          status == 200 and list(view_goals) == ["tenant-live", "signoffs"]
          and line_goals.get("goalsError") is None
          and line_goals.get("autoloopRules") == ["e2e"]
          and view_goals.get("tenant-live", {}).get("method")
          == {"type": "script", "script": "tenant-live"}, (status, line_goals))
    validate_contract("contract portfolio schema with goals", doc_goals, "PortfolioResponse")
    check("goal views start unknown/none with legal enums and no attention",
          all(g.get("trackStatus") == "unknown" and g.get("freshness") == "none"
              and g.get("current") is None and g.get("error") is None
              for g in view_goals.values())
          and "goal_unmet" not in line_goals.get("derived", {}).get("attentionReasons", [])
          and not goals_state.exists(), (view_goals, goals_state.exists()))
    status, _h, _raw, goal_set = request(
        base, goal_current % "signoffs", "POST", token=device,
        body={"current": 0, "detail": "等待第一租户确认"})
    check("goal manual current 200 -> unmet + fresh",
          status == 200 and (goal_set or {}).get("ok") is True
          and (goal_set or {}).get("goal", {}).get("id") == "signoffs"
          and (goal_set or {}).get("goal", {}).get("trackStatus") == "unmet"
          and (goal_set or {}).get("goal", {}).get("freshness") == "fresh"
          and (goal_set or {}).get("goal", {}).get("detail") == "等待第一租户确认",
          (status, goal_set))
    validate_contract("contract goal update schema", goal_set, "PortfolioGoalUpdateResponse")
    status, doc_goals, line_goals, view_goals = demo_line()
    check("goal manual current is reflected in GET /portfolio and its attention",
          status == 200 and view_goals.get("signoffs", {}).get("current") == 0
          and view_goals.get("signoffs", {}).get("trackStatus") == "unmet"
          and view_goals.get("signoffs", {}).get("freshness") == "fresh"
          and line_goals.get("derived", {}).get("attentionReasons", [])[-1:] == ["goal_unmet"],
          (view_goals.get("signoffs"), line_goals.get("derived")))
    state_doc = json.loads(goals_state.read_text(encoding="utf-8")) if goals_state.exists() else {}
    check("goal state file is 0600 JSON keyed by <line>/<goal>",
          oct(stat.S_IMODE(goals_state.stat().st_mode)) == "0o600"
          and state_doc.get("schemaVersion") == 1
          and list(state_doc.get("goals", {})) == ["demo-line/signoffs"]
          and state_doc["goals"]["demo-line/signoffs"]["current"] == 0, state_doc)
    bad_bodies = ({"current": True}, {"current": "1"}, {"current": float("nan")},
                  {"current": float("inf")}, {"current": 2e15}, {"detail": "x" * 121},
                  {"current": 1, "detail": 5}, {})
    for index, bad_body in enumerate(bad_bodies, 1):
        status, _h, _raw, goal_bad = request(
            base, goal_current % "signoffs", "POST", token=device, body=bad_body)
        check("goal manual current rejects invalid body #%d with 400 invalid_request" % index,
              status == 400 and (goal_bad or {}).get("error") == "invalid_request",
              (status, goal_bad))
    check("rejected goal updates leave the stored value untouched",
          json.loads(goals_state.read_text(encoding="utf-8")) == state_doc, state_doc)
    status, _h, _raw, goal_script = request(
        base, goal_current % "tenant-live", "POST", token=device, body={"current": 2})
    check("goal script current 409 goal_not_manual",
          status == 409 and (goal_script or {}).get("error") == "goal_not_manual",
          (status, goal_script))
    status, _h, _raw, goal_unknown = request(
        base, goal_current % "nope", "POST", token=device, body={"current": 1})
    check("goal unknown goal 404 goal_not_found",
          status == 404 and (goal_unknown or {}).get("error") == "goal_not_found",
          (status, goal_unknown))
    status, _h, _raw, goal_noline = request(
        base, "/api/v1/portfolio/lines/missing/goals/signoffs/current", "POST",
        token=device, body={"current": 1})
    check("goal unknown line 404 line_not_found",
          status == 404 and (goal_noline or {}).get("error") == "line_not_found",
          (status, goal_noline))
    status, _h, _raw, goal_met = request(
        base, goal_current % "signoffs", "POST", token=device, body={"current": 1})
    check("goal manual current at target -> met",
          status == 200 and (goal_met or {}).get("goal", {}).get("trackStatus") == "met",
          (status, goal_met))
    status, doc_goals, line_goals, view_goals = demo_line()
    check("met goal drops goal_unmet from the line's attention",
          view_goals.get("signoffs", {}).get("trackStatus") == "met"
          and "goal_unmet" not in line_goals.get("derived", {}).get("attentionReasons", []),
          (view_goals.get("signoffs"), line_goals.get("derived")))
    # The offline validator behind `g_control_cards.py --portfolio/--state` (CI runs
    # it on the golden sample) must accept this live ledger and state too.
    sys.path.insert(0, str(ROOT / "scripts" / "gates"))
    import g_control_cards  # noqa: E402
    judged = len(g_control_cards.CHECKS)
    declared_live = g_control_cards.validate_portfolio(eink_dir / "portfolio.json")
    g_control_cards.validate_state(goals_state, declared_live)
    check("g_control_cards accepts the fixture's ledger and goal state",
          all(ok for _n, ok, _d in g_control_cards.CHECKS[judged:])
          and bool(declared_live.get("demo-line", {}).get("goals")),
          [n for n, ok, _d in g_control_cards.CHECKS[judged:] if not ok])
    if readonly_device_token:
        state_before = goals_state.read_bytes()
        status, _h, _raw, _ro_goal = request(
            base, goal_current % "signoffs", "POST", token=readonly_device_token,
            body={"current": 5})
        check("readonly device goal current 403", status == 403
              and (_ro_goal or {}).get("error") == "readonly", (status, _ro_goal))
        check("readonly device goal current leaves the state file untouched",
              goals_state.read_bytes() == state_before)
        status, _h, _raw, portfolio_ro = request(
            base, "/api/v1/portfolio", token=readonly_device_token)
        check("readonly device GET portfolio 200", status == 200
              and isinstance((portfolio_ro or {}).get("lines"), list), (status, portfolio_ro))
        status, _h, _raw, _ro_edit = request(
            base, "/api/v1/portfolio/lines/demo-line", "POST", token=readonly_device_token,
            body={"next": "x", "blocker": ""})
        check("readonly device edit portfolio 403", status == 403, (status, _ro_edit))
        status, _h, _raw, _ro_brief = request(
            base, "/api/v1/supervisor/brief", token=readonly_device_token)
        check("readonly device GET supervisor brief 200", status == 200, (status, _ro_brief))
        status, _h, _raw, _ro_read = request(
            base, "/api/v1/supervisor/read", "POST", token=readonly_device_token, body={})
        check("readonly device supervisor read 403", status == 403, (status, _ro_read))
    # --- agent-autoloop cards (fake hub + viewer bridge)
    status, _h, _raw, ov = request(base, "/api/v1/autoloop", token=device)
    check("autoloop overview 200 enabled", status == 200
          and (ov or {}).get("enabled") is True, (status, ov))
    validate_contract("contract autoloop overview schema", ov, "AutoloopOverview")
    now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    control(control_url, "/__control/autoloop", "POST", body={
        "cards": [{
            "id": 56, "version": 1, "kind": "ask", "state": "open",
            "title": "E2E 试跑：选一个颜色", "text": "蓝色还是绿色？",
            "options": ["蓝色", "绿色"], "recommend": 1, "rule": "e2e",
            "lane": "", "tags": ["e2e"],
            "createdAt": now_iso,
            "decidedAt": None, "closedAt": None, "choice": None, "answer": None,
            "by": None, "link": "https://example.invalid/c/secret",
            "result": "must not reach the open-card view as anything but a summary",
        }],
        "recent": [{
            "id": 55, "version": 1, "kind": "ask", "state": "decided",
            "title": "E2E 已决：带结果", "text": "", "options": [], "recommend": None,
            "rule": "e2e.done", "lane": "", "tags": [], "createdAt": now_iso,
            "decidedAt": now_iso, "closedAt": None, "choice": 0, "answer": None,
            "by": "本人", "result": "已按推荐执行", "ref": "must-not-leak",
        }],
    })
    deadline = time.time() + 12
    card = None
    ov2 = {}
    while time.time() < deadline:
        status, _h, _raw, ov2 = request(base, "/api/v1/autoloop", token=device)
        cards = (ov2 or {}).get("cards") or []
        if cards:
            card = cards[0]
            break
        time.sleep(0.5)
    check("autoloop open card appears via viewer", bool(card) and card.get("id") == 56,
          (status, ov2))
    check("autoloop card whitelist hides link", card is not None and "link" not in card,
          card)
    validate_contract("contract autoloop overview with card", ov2, "AutoloopOverview")
    # Step 2 WP2: every request that reaches the handler writes one audit line and
    # gets an `X-Request-Id`; the readonly 403 below is refused earlier (not audited).
    audit_path = eink_dir / "audit.log"

    def audit_lines():
        return audit_path.read_text(encoding="utf-8").splitlines() if audit_path.exists() else []
    audit_before = len(audit_lines())
    request_ids = []
    status, h_ans, _raw, ans = request(base, "/api/v1/autoloop/cards/56/answer", "POST",
                                      token=device, body={"choice": 1})
    request_ids.append(h_ans.get("x-request-id"))
    check("autoloop answer 200 decided", status == 200
          and (ans or {}).get("ok") is True and (ans or {}).get("changed") is True
          and (ans or {}).get("state") == "decided", (status, ans))
    validate_contract("contract autoloop action schema", ans, "AutoloopActionResponse")
    reqs = control(control_url, "/__control/autoloop/requests")
    answers = [r for r in reqs.get("requests", [])
               if r.get("path") == "/v1/cards/56/answer"]
    check("autoloop answer forwarded to hub with 0-based choice",
          len(answers) == 1 and json.loads(answers[0]["body"]) == {"choice": 1}, answers)
    check("autoloop hub request carries owner bearer",
          bool(answers) and answers[0].get("authorization")
          == "Bearer " + str(state.get("hubOwnerKey") or ""), answers[:1])
    status, h_again, _raw, again = request(base, "/api/v1/autoloop/cards/56/answer", "POST",
                                           token=device, body={"choice": 0})
    request_ids.append(h_again.get("x-request-id"))
    check("autoloop second answer 409 already_answered", status == 409
          and (again or {}).get("error") == "already_answered", (status, again))
    status, h_bad, _raw, bad = request(base, "/api/v1/autoloop/cards/56/answer", "POST",
                                       token=device, body={"choice": "second"})
    request_ids.append(h_bad.get("x-request-id"))
    check("autoloop non-integer choice 400", status == 400
          and (bad or {}).get("error") == "invalid_request", (status, bad))
    status, h_missing, _raw, missing = request(
        base, "/api/v1/autoloop/cards/999999/answer", "POST", token=device, body={"choice": 0})
    request_ids.append(h_missing.get("x-request-id"))
    check("autoloop unknown card 404", status == 404
          and (missing or {}).get("error") == "card_not_found", (status, missing))
    status, h_big, _raw, big = request(
        base, "/api/v1/autoloop/cards/56/answer", "POST", token=device,
        body={"text": "x" * 20000})
    request_ids.append(h_big.get("x-request-id"))
    check("autoloop oversized body 413", status == 413
          and (big or {}).get("error") == "too_large", (status, big))
    if readonly_device_token:
        status, _h, _raw, ro_ans = request(
            base, "/api/v1/autoloop/cards/56/answer", "POST",
            token=readonly_device_token, body={"choice": 0})
        check("readonly device autoloop answer 403", status == 403, (status, ro_ans))
        status, _h, _raw, ro_ov = request(base, "/api/v1/autoloop",
                                          token=readonly_device_token)
        check("readonly autoloop overview hides cards", status == 200
              and (ro_ov or {}).get("cards") == []
              and (ro_ov or {}).get("status") is not None, (status, ro_ov))
    audit_raw = audit_lines()[audit_before:]
    audit = []
    for line in audit_raw:
        try:
            audit.append(json.loads(line))
        except ValueError:
            audit.append({})
    check("autoloop audit: one line per request that reached the handler",
          len(audit_raw) == 5, audit_raw)
    check("autoloop audit: X-Request-Id pairs every response with its record",
          all(request_ids) and [r.get("requestId") for r in audit] == request_ids,
          (request_ids, [r.get("requestId") for r in audit]))
    check("autoloop audit: event per outcome",
          [r.get("event") for r in audit]
          == ["autoloop.answer", "autoloop.rejected", "autoloop.rejected",
              "autoloop.rejected", "autoloop.bad_request"], audit)
    check("autoloop audit: no bearer, owner key or raw text",
          all("Bearer " not in line and str(state.get("hubOwnerKey") or "") not in line
              and "xxxxx" not in line for line in audit_raw), audit_raw)
    check("autoloop audit: structured fields, file 0600",
          all({"ts", "event", "requestId", "device", "card", "action", "httpStatus"}
              <= set(r) for r in audit)
          and audit_path.exists()
          and stat.S_IMODE(audit_path.stat().st_mode) == 0o600, audit)
    deadline = time.time() + 12
    ov3 = {}
    recent = []
    while time.time() < deadline:
        status, _h, _raw, ov3 = request(base, "/api/v1/autoloop", token=device)
        recent = (ov3 or {}).get("recent") or []
        if len(recent) >= 2:
            break
        time.sleep(0.5)
    card_keys = {"id", "version", "kind", "state", "title", "text", "options", "recommend",
                 "rule", "lane", "tags", "createdAt", "decidedAt", "closedAt", "choice",
                 "answer", "by", "result", "lineId", "lineName"}
    recent_keys = {"id", "kind", "state", "title", "rule", "by", "choice", "decidedAt",
                   "closedAt", "result", "lineId", "lineName"}
    check("autoloop recent lists the seeded and the answered card", len(recent) == 2,
          recent)
    check("autoloop card view is the 20-key set",
          card is not None and set(card) == card_keys, sorted(set(card or {}) ^ card_keys))
    check("autoloop recent view is the 12-key set",
          bool(recent) and all(set(r) == recent_keys for r in recent),
          [sorted(set(r) ^ recent_keys) for r in recent])
    seeded = next((r for r in recent if r.get("id") == 55), {})
    check("autoloop recent carries the outcome summary only",
          seeded.get("result") == "已按推荐执行" and "ref" not in seeded
          and "must-not-leak" not in json.dumps(ov3, ensure_ascii=False), seeded)
    # --- Step 2 WP3: cards are attributed by exact rule name from the ledger.
    answered = next((r for r in recent if r.get("id") == 56), {})
    check("autoloop card maps its rule to the declaring line",
          (card or {}).get("lineId") == "demo-line"
          and (card or {}).get("lineName") == "Demo Line"
          and (ov2 or {}).get("mappingErrors") == [], card)
    check("autoloop recent keeps the line and leaves unknown rules blank",
          answered.get("lineId") == "demo-line" and answered.get("lineName") == "Demo Line"
          and (seeded.get("lineId"), seeded.get("lineName")) == ("", "")
          and (ov3 or {}).get("mappingErrors") == [], (answered, seeded))
    # A second line claiming the same rule: reported in ledger order, cards blank.
    ledger_path = eink_dir / "portfolio.json"
    ledger_bytes = ledger_path.read_bytes()
    contested = json.loads(ledger_bytes.decode("utf-8"))
    for raw_line in contested.get("lines", []):
        if raw_line.get("id") == "alpha-line":
            raw_line["autoloopRules"] = ["e2e"]
    ledger_path.write_text(json.dumps(contested, ensure_ascii=False, indent=2), encoding="utf-8")
    status, _h, _raw, ov_conflict = request(base, "/api/v1/autoloop", token=device)
    contested_card = next((r for r in (ov_conflict or {}).get("recent", [])
                           if r.get("id") == 56), {})
    conflicts = (ov_conflict or {}).get("mappingErrors") or []
    check("autoloop rule claimed by two lines is reported and left unattributed",
          status == 200
          and len(conflicts) == 1 and conflicts[0].get("rule") == "e2e"
          and sorted(conflicts[0].get("lines") or []) == ["alpha-line", "demo-line"]
          and (contested_card.get("lineId"), contested_card.get("lineName")) == ("", ""),
          (conflicts, contested_card))
    validate_contract("contract autoloop overview with mapping errors", ov_conflict,
                      "AutoloopOverview")
    ledger_path.write_bytes(ledger_bytes)
    status, _h, _raw, ov_restored = request(base, "/api/v1/autoloop", token=device)
    check("autoloop mapping follows the ledger again once the conflict is gone",
          (ov_restored or {}).get("mappingErrors") == []
          and any(r.get("id") == 56 and r.get("lineId") == "demo-line"
                  for r in (ov_restored or {}).get("recent", [])), ov_restored)
    # --- Step 2 WP4 (planted above): the published brief is archived and counted
    deadline = time.time() + 40
    archives_after = archives_before
    while time.time() < deadline:
        archives_after = archives()
        if len(archives_after) > len(archives_before):
            break
        time.sleep(1.0)
    status, _h, _raw, brief3 = request(base, "/api/v1/supervisor/brief", token=device)
    check("supervisor publish archives the brief",
          len(archives_after) == len(archives_before) + 1,
          (len(archives_before), len(archives_after)))
    archived = {}
    if archives_after:
        try:
            archived = json.loads(archives_after[-1].read_text(encoding="utf-8"))
        except (OSError, ValueError):
            archived = {}
    check("supervisor archive is the published report, 0600",
          bool(archives_after)
          and archived.get("generatedAt") == (brief3.get("report") or {}).get("generatedAt")
          and stat.S_IMODE(archives_after[-1].stat().st_mode) == 0o600,
          (archived.get("generatedAt"), (brief3.get("report") or {}).get("generatedAt")))
    check("supervisor historyCount increments after publish",
          (brief3 or {}).get("historyCount") == len(archives_after)
          == len(archives_before) + 1, ((brief3 or {}).get("historyCount"), archives_after))
    validate_contract("contract supervisor brief schema after publish", brief3,
                      "SupervisorBrief")
    # The offline validator behind `g_control_cards.py --supervisor` (CI runs it on
    # the golden sample) must accept this live directory too; later sections reset
    # the fixture and wipe it, so it runs here.
    sys.path.insert(0, str(ROOT / "scripts" / "gates"))
    import g_control_cards  # noqa: E402
    judged = len(g_control_cards.CHECKS)
    g_control_cards.validate_supervisor(eink_dir / "supervisor", False, 30, 0.9)
    check("g_control_cards accepts the fixture's supervisor directory",
          all(ok for _n, ok, _d in g_control_cards.CHECKS[judged:]),
          [n for n, ok, _d in g_control_cards.CHECKS[judged:] if not ok])

    # --- Step 2 WP1b: script goals are sampled only while goals.json switches the
    # evaluator on. The fixture's goal watcher ticks every second (EINK_GOALS_WATCHER_SECS),
    # so the switches are read without restarting the viewer.
    goals_state_path = eink_dir / "goals-state.json"
    runs_path = eink_dir / "goals-scripts" / "demo-line" / "runs"

    def script_goal(document):
        line = next((item for item in (document or {}).get("lines", [])
                     if item.get("id") == "demo-line"), {})
        return next((goal for goal in line.get("goals", []) if goal.get("id") == "tenant-live"), {})

    def sampled(document):
        view = script_goal(document)
        return view if view.get("current") is not None or view.get("error") else {}

    def runs():
        return len(runs_path.read_text(encoding="utf-8").splitlines()) if runs_path.exists() else 0

    status, _h, _raw, pf_off = request(base, "/api/v1/portfolio", token=device)
    stored_off = {}
    if goals_state_path.exists():
        stored_off = json.loads(goals_state_path.read_text(encoding="utf-8")).get("goals", {})
    view_off = script_goal(pf_off)
    check("script goal is not sampled while the evaluator is off",
          status == 200 and view_off.get("current") is None and view_off.get("freshness") == "none"
          and "demo-line/tenant-live" not in stored_off and runs() == 0, (view_off, runs()))
    (eink_dir / "goals.json").write_text(
        json.dumps({"scriptEvaluation": True, "watcher": True}), encoding="utf-8")
    view_on = {}
    deadline = time.time() + 20
    while time.time() < deadline:
        status, _h, _raw, pf_on = request(base, "/api/v1/portfolio", token=device)
        view_on = sampled(pf_on) if status == 200 else {}
        if view_on:
            break
        time.sleep(0.5)
    check("switching the evaluator on samples the script goal exactly once",
          (view_on.get("current"), view_on.get("trackStatus"), view_on.get("freshness"),
           view_on.get("error"), runs()) == (2, "met", "fresh", None, 1), (view_on, runs()))
    validate_contract("contract portfolio after script evaluation", pf_on, "PortfolioResponse")
    stored_on = {}
    if goals_state_path.exists():
        stored_on = json.loads(goals_state_path.read_text(encoding="utf-8")).get("goals", {})
    entry = stored_on.get("demo-line/tenant-live") or {}
    check("script value is stored under the declaration fingerprint, file 0600",
          goals_state_path.exists()
          and stat.S_IMODE(goals_state_path.stat().st_mode) == 0o600
          and bool(entry.get("fingerprint")) and entry.get("error") == ""
          and entry.get("lastAttemptAt") == entry.get("lastSuccessAt"), (entry,))
    judged = len(g_control_cards.CHECKS)
    g_control_cards.validate_state(goals_state_path,
                                   g_control_cards.validate_portfolio(eink_dir / "portfolio.json"))
    check("g_control_cards accepts the sampled script value",
          all(ok for _n, ok, _d in g_control_cards.CHECKS[judged:]),
          [n for n, ok, _d in g_control_cards.CHECKS[judged:] if not ok])
    # Both switches off again: the stored value stays readable and nothing re-runs.
    (eink_dir / "goals.json").write_text(
        json.dumps({"scriptEvaluation": False, "watcher": False}), encoding="utf-8")
    # Drop only the script entry so the goal is due again; manual values stay.
    state_doc = json.loads(goals_state_path.read_text(encoding="utf-8"))
    state_doc["goals"].pop("demo-line/tenant-live", None)
    goals_state_path.write_text(json.dumps(state_doc, ensure_ascii=False), encoding="utf-8")
    time.sleep(3)
    status, _h, _raw, pf_back = request(base, "/api/v1/portfolio", token=device)
    check("switching the evaluator off stops sampling",
          status == 200 and script_goal(pf_back).get("current") is None and runs() == 1,
          (script_goal(pf_back), runs()))

    # --- snapshot contract
    status, _h, _raw, snap = request(base, "/api/v1/sessions/%s/snapshot?limit=50" % sid,
                                     token=device)
    check("snapshot 200", status == 200)
    validate_snapshot(snap, sid)
    validate_contract("contract snapshot schema", snap, "Snapshot")
    check("snapshot waitingForUser is null by default",
          snap["session"].get("waitingForUser") is None, snap["session"].get("waitingForUser"))
    control(control_url, "/__control/set", "POST", {
        "uiPrompt": {"kind": "select", "title": "Allow dangerous command?", "at": 1700000000000},
    })
    status, _h, _raw, snap_wait = request(base, "/api/v1/sessions/%s/snapshot?limit=50" % sid,
                                          token=device)
    waiting = (snap_wait or {}).get("session", {}).get("waitingForUser")
    check("snapshot waitingForUser exposes observe-only prompt",
          status == 200 and waiting == {
              "active": True, "kind": "select",
              "title": "Allow dangerous command?", "at": 1700000000000,
          }, waiting)
    validate_contract("contract waitingForUser snapshot schema", snap_wait, "Snapshot")
    status, _h, _raw, wb_ui = request(base, "/api/v1/workbench", token=device)
    check("workbench uiPrompt attention",
          status == 200 and any(s.get("id") == sid and s.get("waiting") == "ui"
                                for s in (wb_ui or {}).get("attention", []))
          and (wb_ui or {}).get("focus") is None,
          wb_ui)
    validate_contract("contract workbench uiPrompt schema", wb_ui, "WorkbenchResponse")
    control(control_url, "/__control/set", "POST", {"uiPrompt": None})
    # --- app-answerable blocking ctx.ui dialog (uiAnswer)
    status, _h, _raw, snap_base = request(
        base, "/api/v1/sessions/%s/snapshot?limit=10" % sid, token=device)
    check("snapshot uiDialog is null by default",
          status == 200 and snap_base.get("session", {}).get("uiDialog") is None,
          (snap_base or {}).get("session", {}).get("uiDialog"))
    dialog = {"id": "uid-1", "kind": "select", "title": "Send message",
              "message": "", "options": ["demo", "alpha"], "placeholder": "",
              "at": 1700000000000, "timeoutMs": 12000}
    control(control_url, "/__control/set", "POST", {"uiDialog": dialog})
    status, _h, _raw, snap_dialog = request(
        base, "/api/v1/sessions/%s/snapshot?limit=10" % sid, token=device)
    check("snapshot uiDialog is exposed", status == 200
          and snap_dialog.get("session", {}).get("uiDialog") == dialog,
          (snap_dialog or {}).get("session", {}).get("uiDialog"))
    validate_contract("contract snapshot uiDialog schema", snap_dialog, "Snapshot")
    if readonly_device_token:
        status, _h, _raw, snap_ro_dialog = request(
            base, "/api/v1/sessions/%s/snapshot?limit=10" % sid,
            token=readonly_device_token)
        check("readonly snapshot hides uiDialog", status == 200
              and snap_ro_dialog.get("session", {}).get("uiDialog") is None,
              (snap_ro_dialog or {}).get("session", {}).get("uiDialog"))
    control(control_url, "/__control/actions", "DELETE")
    status, _h, _raw, answered = request(
        base, "/api/v1/sessions/%s/actions/uianswer" % sid, "POST", token=device,
        body={"id": "uid-1", "value": "alpha"})
    check("uianswer action 200", status == 200
          and (answered or {}).get("ok") is True, (status, answered))
    acts = control(control_url, "/__control/actions")["actions"]
    check("bridge saw uianswer", len(acts) == 1 and acts[0].get("action") == "uianswer"
          and acts[0].get("fields", {}).get("id") == "uid-1"
          and acts[0].get("fields", {}).get("value") == "alpha"
          and acts[0].get("fields", {}).get("cancel") == "0", acts)
    status, _h, _raw, snap_cleared = request(
        base, "/api/v1/sessions/%s/snapshot?limit=10" % sid, token=device)
    check("answered uiDialog clears from snapshot", status == 200
          and snap_cleared.get("session", {}).get("uiDialog") is None,
          (snap_cleared or {}).get("session", {}).get("uiDialog"))
    status, _h, _raw, stale = request(
        base, "/api/v1/sessions/%s/actions/uianswer" % sid, "POST", token=device,
        body={"id": "uid-1", "cancel": True})
    check("stale uianswer is refused", status == 409
          and (stale or {}).get("ok") is False, (status, stale))
    control(control_url, "/__control/set", "POST", {"uiDialog": None})
    # --- fork a session at a transcript entry (original kept; response carries new id)
    control(control_url, "/__control/actions", "DELETE")
    status, _h, _raw, forked = request(
        base, "/api/v1/sessions/%s/actions/fork" % sid, "POST", token=device,
        body={"entryId": "m1", "position": "at"})
    check("fork action 200 returns new session id", status == 200
          and (forked or {}).get("ok") is True
          and forked.get("sessionId") == "01a2f0f0-0000-7000-8000-0000000000f0",
          (status, forked))
    acts = control(control_url, "/__control/actions")["actions"]
    check("bridge saw fork", len(acts) == 1 and acts[0].get("action") == "fork"
          and acts[0].get("fields", {}).get("entryId") == "m1"
          and acts[0].get("fields", {}).get("position") == "at", acts)
    status, _h, _raw, bad_fork = request(
        base, "/api/v1/sessions/%s/actions/fork" % sid, "POST", token=device,
        body={"entryId": ""})
    check("fork rejects missing entryId", status == 400
          and (bad_fork or {}).get("ok") is False, (status, bad_fork))
    status, _h, _raw, snap_cleared = request(
        base, "/api/v1/sessions/%s/snapshot?limit=50" % sid, token=device)
    check("snapshot waitingForUser clears after prompt end",
          status == 200 and (snap_cleared or {}).get("session", {}).get("waitingForUser") is None,
          (snap_cleared or {}).get("session", {}).get("waitingForUser"))
    roles = [m["role"] for m in snap["messages"]]
    # --- P0 semantics: runPhase / trusted / resources / branching / compaction meta
    control(control_url, "/__control/set", "POST", {
        "phase": "compacting", "trusted": False,
        "resources": {"tools": 3, "toolsAvailable": 4, "commands": 6,
                      "skills": 1, "prompts": 2},
    })
    status, _h, _raw, snap_p0 = request(
        base, "/api/v1/sessions/%s/snapshot?limit=50" % sid, token=device)
    session_p0 = snap_p0.get("session", {}) if isinstance(snap_p0, dict) else {}
    check("snapshot exposes runPhase from bridge", status == 200
          and session_p0.get("runPhase") == "compacting", session_p0.get("runPhase"))
    check("snapshot exposes project trust", session_p0.get("trusted") is False,
          session_p0.get("trusted"))
    check("snapshot exposes resource counts", session_p0.get("resources") == {
        "tools": 3, "toolsAvailable": 4, "commands": 6, "skills": 1, "prompts": 2,
    }, session_p0.get("resources"))
    check("linear session branching defaults",
          session_p0.get("branching") == {"count": 1, "points": [], "summaries": 0},
          session_p0.get("branching"))
    validate_contract("contract snapshot p0 schema", snap_p0, "Snapshot")
    control(control_url, "/__control/set", "POST", {
        "phase": "idle", "trusted": True,
        "resources": {"tools": 3, "toolsAvailable": 4, "commands": 5,
                      "skills": 1, "prompts": 2},
    })
    branched_sid = state.get("branchedSessionId")
    check("fixture provides branched session id", bool(branched_sid), branched_sid)
    status, _h, _raw, snap_branch = request(
        base, "/api/v1/sessions/%s/snapshot?limit=50" % branched_sid, token=device)
    check("branched snapshot 200", status == 200, status)
    validate_contract("contract branched snapshot schema", snap_branch, "Snapshot")
    branch_session = snap_branch.get("session", {})
    check("branched session reports tree metadata", branch_session.get("branching") == {
        "count": 2, "points": ["br-a1"], "summaries": 1,
    }, branch_session.get("branching"))
    branch_ids = [m.get("id") for m in snap_branch.get("messages", [])]
    check("snapshot keeps only active branch messages", branch_ids == [
        "br-u1", "br-a1", "br-sum", "br-u2b", "br-a2b", "br-cmp", "br-u3", "br-a3",
    ], branch_ids)
    by_id = {m.get("id"): m for m in snap_branch.get("messages", [])}
    check("compaction message exposes metadata", by_id.get("br-cmp", {}).get("compaction") == {
        "kind": "compaction", "tokensBefore": 42000, "firstKeptEntryId": "br-u2b",
    }, by_id.get("br-cmp", {}).get("compaction"))
    check("branch summary message exposes metadata", by_id.get("br-sum", {}).get("compaction") == {
        "kind": "branchSummary", "fromId": "br-a2a",
    }, by_id.get("br-sum", {}).get("compaction"))
    status, _h, _raw, branch_inputs = request(
        base, "/api/v1/sessions/%s/inputs" % branched_sid, token=device)
    previews = [i.get("preview") for i in branch_inputs.get("inputs", [])] if status == 200 else []
    check("inputs follow the active branch only", status == 200
          and "Active branch question" in previews
          and "Abandoned branch question" not in previews, previews)

    check("snapshot roles", roles == ["user", "assistant", "tool", "note", "note"], roles)
    assistant = [m for m in snap["messages"] if m["role"] == "assistant"][0]
    kinds = [b.get("type") for b in assistant["blocks"]]
    check("assistant blocks include thinking/tool_call/text/image",
          {"thinking", "tool_call", "text", "image"}.issubset(set(kinds)), kinds)
    text_blocks = [b.get("text", "") for b in assistant["blocks"] if b.get("type") == "text"]
    check("assistant text marker", any("HelloNativeE2E" in t for t in text_blocks), text_blocks)
    image_block = [b for b in assistant["blocks"] if b.get("type") == "image"][0]
    image_url = image_block.get("url", "")
    check("image url route", image_url.startswith(
        "/api/v1/sessions/%s/images/m2/" % sid), image_url)

    # --- image bytes
    status, headers, raw, _data = request(base, image_url, token=device)
    check("image 200 png", status == 200 and headers.get("content-type") == "image/png"
          and raw.startswith(b"\x89PNG"), (status, headers))
    status, _h, _raw, _data = request(base, image_url)
    check("image requires auth", status == 401)

    # --- messages pagination
    status, _h, _raw, page = request(base, "/api/v1/sessions/%s/messages?limit=2" % sid,
                                     token=device)
    ids = [m["id"] for m in page.get("messages", [])]
    check("messages tail page", status == 200 and ids == ["n1", "n2"]
          and page.get("nextBefore") == "n1" and page.get("total") == 5, page)
    validate_contract("contract message page schema", page, "MessagePage")
    notes = {m["id"]: m for m in page.get("messages", [])}
    bg_details = (notes.get("n1") or {}).get("details") or {}
    check("messages note bg details", bg_details.get("status") == "completed"
          and bg_details.get("exitCode") == 0
          and bg_details.get("durationMs") == 7000
          and bg_details.get("command") == "echo fixture"
          and bg_details.get("name") == "fixture-build"
          and "secretExtra" not in bg_details, bg_details)
    sub_details = (notes.get("n2") or {}).get("details") or {}
    sub_runs = sub_details.get("runs") or []
    check("messages note subagent details", len(sub_runs) == 1
          and sub_runs[0].get("agent") == "worker"
          and sub_runs[0].get("status") == "completed"
          and sub_runs[0].get("durationMs") == 7300
          and "sessionValue" not in sub_runs[0]
          and "runId" not in sub_details, sub_details)
    status, _h, _raw, page2 = request(
        base, "/api/v1/sessions/%s/messages?limit=2&before=n1" % sid, token=device)
    check("messages older page", status == 200
          and [m["id"] for m in page2.get("messages", [])] == ["m2", "m3"]
          and page2.get("nextBefore") == "m2", page2)
    validate_contract("contract message older page schema", page2, "MessagePage")
    status, _h, _raw, page3 = request(
        base, "/api/v1/sessions/%s/messages?limit=2&before=m2" % sid, token=device)
    check("messages oldest page", status == 200
          and [m["id"] for m in page3.get("messages", [])] == ["m1"]
          and page3.get("nextBefore") is None, page3)
    validate_contract("contract message oldest page schema", page3, "MessagePage")
    status, _h, _raw, anchored = request(
        base, "/api/v1/sessions/%s/messages?limit=2&anchor=m3" % sid, token=device)
    anchor_ids = [m["id"] for m in anchored.get("messages", [])]
    check("messages anchor page", status == 200 and anchor_ids == ["m3", "n1"]
          and anchored.get("nextAfter") == "n1" and anchored.get("total") == 5, anchored)
    validate_contract("contract message anchor page schema", anchored, "MessagePage")
    status, _h, _raw, after_page = request(
        base, "/api/v1/sessions/%s/messages?limit=2&after=m3" % sid, token=device)
    check("messages after page", status == 200
          and [m["id"] for m in after_page.get("messages", [])] == ["n1", "n2"]
          and after_page.get("nextAfter") is None, after_page)
    validate_contract("contract message after page schema", after_page, "MessagePage")
    status, _h, _raw, inputs = request(
        base, "/api/v1/sessions/%s/inputs" % sid, token=device)
    check("session inputs outline", status == 200 and inputs.get("total", 0) >= 1
          and inputs.get("inputs", [{}])[0].get("id") == "m1"
          and "preview" in inputs["inputs"][0], inputs)
    validate_contract("contract session inputs schema", inputs, "SessionInputsResponse")

    # --- suggest / history
    status, _h, _raw, sug = request(base, "/api/v1/sessions/%s/suggest?q=/mo" % sid,
                                    token=device)
    check("suggest proxy", status == 200
          and any(i.get("text") == "/model" for i in sug.get("items", [])), sug)
    check("suggest command item carries builtin group",
          any(i.get("text") == "/model" and i.get("group") == "builtin"
              for i in sug.get("items", [])), sug)
    validate_contract("contract suggest schema", sug, "SuggestResponse")
    status, _h, _raw, sug_models = request(
        base, "/api/v1/sessions/%s/suggest?q=%%2Fmodel%%20" % sid, token=device)
    model_texts = [i.get("text") for i in sug_models.get("items", [])]
    check("suggest model args keep full /model command",
          status == 200 and any(str(t).startswith("/model fixture/") for t in model_texts),
          sug_models)
    status, _h, _raw, sug_page = request(
        base, "/api/v1/sessions/%s/suggest?q=%%2Fmodel%%20&offset=0&limit=20" % sid, token=device)
    validate_contract("contract suggest paging schema", sug_page, "SuggestResponse")
    check("suggest paging page 1 metadata",
          status == 200 and sug_page.get("total") == 25
          and sug_page.get("offset") == 0 and sug_page.get("hasMore") is True
          and len(sug_page.get("items", [])) == 21, sug_page)
    status, _h, _raw, sug_page2 = request(
        base, "/api/v1/sessions/%s/suggest?q=%%2Fmodel%%20&offset=20&limit=20" % sid, token=device)
    validate_contract("contract suggest paging schema page 2", sug_page2, "SuggestResponse")
    page2_texts = [i.get("text") for i in sug_page2.get("items", [])]
    check("suggest paging page 2 continues",
          status == 200 and sug_page2.get("total") == 25
          and sug_page2.get("offset") == 20 and sug_page2.get("hasMore") is False
          and any(str(t).endswith("fixture/model-25") for t in page2_texts)
          and len(sug_page2.get("items", [])) == 5, sug_page2)
    check("suggest model items carry model group",
          all(i.get("group") == "model" for i in sug_page2.get("items", []) if i.get("text")),
          sug_page2)
    status, _h, _raw, hist = request(base, "/api/v1/sessions/%s/history" % sid, token=device)
    check("history proxy", status == 200 and isinstance(hist.get("items"), list)
          and any("Native E2E Session" in str(x) for x in hist["items"]), hist)
    validate_contract("contract history schema", hist, "HistoryResponse")
    status, _h, _raw, queue = request(base, "/api/v1/sessions/%s/queue" % sid, token=device)
    check("queue proxy", status == 200 and isinstance(queue.get("items"), list), queue)
    validate_contract("contract queue schema", queue, "QueueResponse")
    status, _h, _raw, bglog = request(base, "/api/v1/sessions/%s/bglog?id=bg-1" % sid,
                                      token=device)
    check("bglog proxy", status == 200 and bglog.get("text") == "fixture bg log", bglog)
    validate_contract("contract bglog schema", bglog, "BgLogResponse")

    # --- SSE snapshot -> append -> update, then reconnect
    conn, res = open_sse(base, "/api/v1/sessions/%s/events?limit=50" % sid, device)
    check("SSE 200 content-type", res.status == 200
          and res.getheader("Content-Type", "").startswith("text/event-stream"),
          (res.status, res.getheader("Content-Type")))
    first = read_sse_event(res)
    check("SSE first snapshot event", first and first["event"] == "snapshot"
          and isinstance(first["data"], dict) and first["id"], first)
    validate_snapshot(first["data"], sid)
    validate_contract("contract SSE snapshot event schema", first, "SseEvent")
    snap_seq = int(first["id"])
    control(control_url, "/__control/append", "POST",
            {"role": "assistant", "text": "SSE_UPDATE_MARKER"})
    update = None
    for _ in range(12):
        evt = read_sse_event(res)
        if evt and evt["event"] == "update":
            update = evt
            break
        if evt and evt["event"] == "snapshot":
            continue
    check("SSE update after append", update is not None)
    check("SSE update id increased", int(update["id"]) > snap_seq,
          (snap_seq, update.get("id")))
    validate_contract("contract SSE update event schema", update, "SseEvent")
    texts = [b.get("text", "") for m in update["data"]["messages"]
             for b in m.get("blocks", []) if b.get("type") == "text"]
    check("SSE update contains marker", any("SSE_UPDATE_MARKER" in t for t in texts))
    conn.close()
    update_id = update["id"]
    conn2, res2 = open_sse(base, "/api/v1/sessions/%s/events?limit=50" % sid, device,
                          last_event_id=update_id)
    reconnect = read_sse_event(res2)
    check("SSE reconnect snapshot", reconnect and reconnect["event"] == "snapshot"
          and int(reconnect["id"]) >= int(update_id), reconnect)
    validate_contract("contract SSE reconnect event schema", reconnect, "SseEvent")
    # marker message should be present in reconnected snapshot
    rtexts = [b.get("text", "") for m in reconnect["data"]["messages"]
              for b in m.get("blocks", []) if b.get("type") == "text"]
    check("SSE reconnect snapshot has marker", any("SSE_UPDATE_MARKER" in t for t in rtexts))
    conn2.close()

    # --- cards reflect bridge state
    control(control_url, "/__control/reset", "POST", {})
    control(control_url, "/__control/set", "POST", {
        "idle": False,
        "ask": [{"toolCallId": "ask-1", "at": 1700000000000, "questions": [{
            "question": "Pick one", "header": "Q", "multiSelect": False,
            "options": [{"label": "Option A", "description": "first"}]}]}],
        "queue": [{"i": 1, "text": "queued item", "at": 1700000000000}],
        "approval": {"command": "rm -rf /tmp/e2e", "reason": "gate test"},
        "bg": [{"id": "bg-1", "name": "sleep 30", "status": "running",
                "startTime": 1700000000000, "isAgent": False}],
    })
    status, _h, _raw, snap2 = request(base, "/api/v1/sessions/%s/snapshot" % sid, token=device)
    check("busy snapshot", status == 200 and snap2["session"]["busy"] is True)
    cards = snap2["cards"]
    check("ask card", len(cards["ask"]) == 1 and cards["ask"][0]["toolCallId"] == "ask-1",
          cards["ask"])
    check("approval card", isinstance(cards["approval"], dict)
          and cards["approval"].get("command") == "rm -rf /tmp/e2e", cards["approval"])
    check("queue card", len(cards["queue"]) == 1 and cards["queue"][0]["text"] == "queued item",
          cards["queue"])
    check("bg card", len(cards["bg"]) == 1 and cards["bg"][0]["id"] == "bg-1", cards["bg"])

    # --- actions exact payloads
    control(control_url, "/__control/reset", "POST", {})
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/stop" % sid,
                                     "POST", token=device)
    check("action stop", status == 200 and data.get("ok") is True, data)
    validate_contract("contract action response schema", data, "ActionResponse")
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw stop", len(actions) == 1 and actions[0]["action"] == "stop", actions)

    answer_body = {"toolCallId": "ask-1", "cancel": False, "answers": [
        {"questionIndex": 0, "optionIndexes": [1], "text": "custom"}]}
    for action_name, payload, schema_name in (
            ("stop", {}, "EmptyActionRequest"),
            ("answer", answer_body, "AnswerActionRequest"),
            ("bgkill", {"id": "bg-1"}, "BgkillActionRequest"),
            ("qadd", {"text": "queued text"}, "QAddActionRequest"),
            ("qedit", {"i": 1, "text": "edited"}, "QEditActionRequest"),
            ("qdel", {"i": 1}, "QMoveActionRequest")):
        validate_contract("contract action body %s" % action_name, payload, schema_name)
        validate_contract("contract ActionRequest accepts %s" % action_name,
                          payload, "ActionRequest")
    control(control_url, "/__control/reset", "POST", {})
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/reload" % sid, "POST",
                                     token=device)
    actions = control(control_url, "/__control/actions")["actions"]
    check("reload action proxies /reload slash to bridge",
          status == 200 and data.get("ok") is True
          and len(actions) == 1 and actions[0]["action"] == "say"
          and actions[0]["fields"].get("text") == "/reload", (data, actions))

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/answer" % sid,
                                     "POST", token=device, body=answer_body)
    check("action answer", status == 200 and data.get("ok") is True, data)
    validate_contract("contract answer response schema", data, "ActionResponse")
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw answer", len(actions) == 1 and actions[0]["action"] == "answer", actions)
    fields = actions[0]["fields"]
    check("answer fields id/cancel", fields.get("id") == "ask-1" and fields.get("cancel") == "0",
          fields)
    check("answer fields answers", json.loads(fields.get("answers", "[]")) == answer_body["answers"],
          fields.get("answers"))

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/bgkill" % sid, "POST",
                                     token=device, body={"id": "bg-1"})
    check("action bgkill", status == 200 and data.get("ok") is True)
    validate_contract("contract bgkill response schema", data, "ActionResponse")
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw bgkill", actions and actions[0]["action"] == "bgkill"
          and actions[0]["fields"].get("id") == "bg-1", actions)

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/qadd" % sid, "POST",
                                     token=device, body={"text": "queued text"})
    check("action qadd", status == 200 and data.get("ok") is True)
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw qadd", actions and actions[0]["action"] == "qadd"
          and actions[0]["fields"].get("text") == "queued text", actions)
    st = control(control_url, "/__control/state")
    check("qadd mutated fixture queue", st["queue"] and st["queue"][0]["text"] == "queued text", st)

    item_id = st["queue"][0]["i"]
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/qedit" % sid, "POST",
                                     token=device, body={"i": item_id, "text": "edited"})
    check("action qedit", status == 200 and data.get("ok") is True, data)
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw qedit i and text", len(actions) == 1
          and actions[0]["action"] == "qedit"
          and str(actions[0]["fields"].get("i")) == str(item_id)
          and actions[0]["fields"].get("text") == "edited", actions)

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/unknown" % sid, "POST",
                                     token=device)
    check("unknown action 404", status == 404 and data and data.get("ok") is False, (status, data))
    validate_contract("contract unknown action schema", data, "ErrorResponse")

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/actions/qdel" % sid, "POST",
                                     token=device, body={"i": 1})
    check("action qdel", status == 200 and data.get("ok") is True)
    control(control_url, "/__control/actions")

    # --- message sending + validation
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": "from-gate-api"})
    check("post message text", status == 200 and data.get("ok") is True, data)
    validate_contract("contract post message schema", data, "ActionResponse")
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw say text", len(actions) == 1 and actions[0]["action"] == "say"
          and actions[0]["fields"].get("text") == "from-gate-api", actions)
    status, _h, _raw, snap3 = request(base, "/api/v1/sessions/%s/snapshot" % sid, token=device)
    texts = [b.get("text", "") for m in snap3["messages"] for b in m.get("blocks", [])
             if b.get("type") == "text"]
    check("sent message appears in snapshot", any("from-gate-api" in t for t in texts), texts)

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device,
                                     body={"text": "img", "image": PNG_B64, "mime": "image/png"})
    check("post message image", status == 200 and data.get("ok") is True, data)
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw say image/mime", actions and actions[0]["fields"].get("image") == PNG_B64
          and actions[0]["fields"].get("mime") == "image/png", actions)
    control(control_url, "/__control/actions")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": "steer-now",
                                                         "deliverAs": "steer"})
    check("post message steer deliverAs", status == 200 and data.get("ok") is True
          and "插话" in str(data.get("msg", "")), data)
    actions = control(control_url, "/__control/actions")["actions"]
    check("bridge saw say deliverAs steer", len(actions) == 1
          and actions[0]["action"] == "say"
          and actions[0]["fields"].get("text") == "steer-now"
          and actions[0]["fields"].get("deliverAs") == "steer", actions)
    control(control_url, "/__control/actions")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": "x", "deliverAs": "teleport"})
    check("invalid deliverAs 400", status == 400 and data.get("ok") is False, data)
    validate_contract("contract invalid deliverAs schema", data, "ErrorResponse")
    check("invalid deliverAs never reaches bridge",
          control(control_url, "/__control/actions")["actions"] == [])

    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": "bad", "image": PNG_B64,
                                                         "mime": "application/pdf"})
    check("bad image mime 400", status == 400 and data and data.get("ok") is False)
    validate_contract("contract bad image mime schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": ""})
    check("empty message 400", status == 400)
    validate_contract("contract empty message schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/sessions/%s/messages" % sid, "POST",
                                     token=device, body={"text": "big", "image": "A" * 1_400_000,
                                                         "mime": "image/png"})
    check("oversized image 413", status == 413 and data and data.get("ok") is False,
          (status, data))
    validate_contract("contract oversized image schema", data, "ErrorResponse")

    # --- APNs push registration + delivery (W2 B, fake APNs endpoint in fixture)
    push_token = "cd" * 32
    apns_enabled = bool(state.get("apnsEnabled"))
    check("fixture advertises APNs push", apns_enabled, state.get("apnsEnabled"))
    control(control_url, "/__control/apns", "DELETE")
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "POST",
                                     token=readonly_device_token,
                                     body={"token": push_token, "platform": "ios"})
    check("push register readonly is 403", status == 403
          and data == {"ok": False, "error": "readonly"}, (status, data))
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "DELETE",
                                     token=readonly_device_token)
    check("push unregister readonly is 403", status == 403, (status, data))
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "POST",
                                     token=device, body={"token": "zz", "platform": "ios"})
    check("push register bad token is 400", status == 400
          and data == {"ok": False, "error": "invalid_token"}, (status, data))
    validate_contract("contract push bad token schema", data, "ErrorResponse")
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "POST",
                                     token=device,
                                     body={"token": push_token, "platform": "android"})
    check("push register bad platform is 400", status == 400
          and data == {"ok": False, "error": "invalid_platform"}, (status, data))
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "POST",
                                     token=device,
                                     body={"token": push_token, "platform": "ios"})
    check("push register 200 and pushEnabled", status == 200
          and data.get("ok") is True and data.get("device", {}).get("pushEnabled") is True,
          (status, data))
    check("push register response never echoes the token",
          push_token.encode() not in _raw, _raw[:200])
    validate_contract("contract push register schema", data, "PushRegisterResponse")
    status, _h, raw_devices, data = request(base, "/api/v1/devices", token=device)
    listed = {d.get("id"): d for d in data.get("devices", [])}
    check("devices list reports pushEnabled without the token",
          status == 200 and listed.get(toggle_device_id, {}).get("pushEnabled") is True
          and push_token.encode() not in raw_devices, listed)
    validate_contract("contract devices list with push schema", data, "DevicesResponse")
    devices_file = workdir / ".pi" / "eink" / "devices.json"
    stored = {d.get("id"): d for d in json.loads(devices_file.read_text()).get("devices", [])}
    check("push token stored privately in devices.json",
          stored.get(toggle_device_id, {}).get("pushToken") == push_token
          and stored.get(toggle_device_id, {}).get("pushPlatform") == "ios"
          and stat.S_IMODE(devices_file.stat().st_mode) == 0o600,
          stat.S_IMODE(devices_file.stat().st_mode))

    def _matches(requests_list, kind, pending, session=sid):
        return [r for r in requests_list
                if isinstance(r.get("body"), dict) and r["body"].get("kind") == kind
                and r["body"].get("pendingId") == pending
                and r["body"].get("sessionId") == session]

    ask_questions = [{"question": "Push me", "header": "Q", "multiSelect": False,
                      "options": [{"label": "Option A", "description": "first"}]}]
    control(control_url, "/__control/set", "POST", {
        "ask": [{"toolCallId": "ask-push-1", "at": 1700000000000,
                 "questions": ask_questions}],
    })
    captured = wait_apns(control_url, lambda rs: bool(_matches(rs, "ask", "ask-push-1")))
    hits = _matches(captured, "ask", "ask-push-1")
    check("watcher pushes new pending ask to APNs", len(hits) >= 1, len(captured))
    first = hits[0]
    headers = first.get("headers", {})
    check("apns request method/path", first.get("method") == "POST"
          and first.get("path") == "/3/device/" + push_token, first.get("path"))
    check("apns headers topic/push-type/priority/expiration",
          headers.get("apns-topic") == "com.wangke.pi.app"
          and headers.get("apns-push-type") == "alert"
          and headers.get("apns-priority") == "10"
          and headers.get("apns-expiration", "").isdigit(), headers)
    auth = headers.get("authorization", "")
    jwt = auth.split(" ", 1)[1] if auth.lower().startswith("bearer ") else ""
    jwt_parts = jwt.split(".")
    check("apns provider token is ES256 JWT", len(jwt_parts) == 3, jwt_parts[:1])

    def _b64json(part):
        pad = "=" * (-len(part) % 4)
        return json.loads(base64.urlsafe_b64decode(part + pad).decode("utf-8"))

    jwt_header = _b64json(jwt_parts[0])
    jwt_claims = _b64json(jwt_parts[1])
    check("apns JWT header alg/kid", jwt_header == {"alg": "ES256", "kid": "FIXTUREKEYID"},
          jwt_header)
    check("apns JWT claims iss/iat", jwt_claims.get("iss") == "FIXTURETEAM"
          and isinstance(jwt_claims.get("iat"), int), jwt_claims)
    body = first.get("body", {})
    check("ask payload shape", body.get("action") == {"type": "ask", "id": "ask-push-1"}
          and body.get("aps", {}).get("category") == "PI_ASK"
          and "Push me" in str(body.get("aps", {}).get("alert", {}).get("body", "")), body)
    time.sleep(1.5)
    again = _matches(control(control_url, "/__control/apns")["requests"], "ask", "ask-push-1")
    check("same pending ask is pushed only once", len(again) == len(hits), (len(again), len(hits)))

    control(control_url, "/__control/set", "POST", {
        "ask": [],
        "approval": {"id": "appr-push-1", "command": "rm -rf /tmp/gate-push",
                     "reason": "push gate", "timeoutMs": 3600000},
    })
    captured = wait_apns(control_url, lambda rs: bool(_matches(rs, "approval", "appr-push-1")))
    approval_hits = _matches(captured, "approval", "appr-push-1")
    check("watcher pushes pending approval to APNs", len(approval_hits) >= 1, len(captured))
    approval_body = approval_hits[0].get("body", {}) if approval_hits else {}
    check("approval payload action identifiers",
          approval_body.get("action") == {"type": "approval", "id": "appr-push-1",
                                          "approve": "approve", "deny": "deny"}
          and approval_body.get("aps", {}).get("category") == "PI_APPROVAL", approval_body)

    control(control_url, "/__control/set", "POST", {
        "approval": None,
        "bg": [{"id": "bg-push-1", "name": "gate build", "status": "completed",
                "startTime": 1700000000000, "endTime": 1700000007000}],
    })
    time.sleep(1.5)
    captured = control(control_url, "/__control/apns").get("requests", [])
    bg_hits = [r for r in captured if isinstance(r.get("body"), dict)
               and (r["body"].get("kind") == "bg" or r["body"].get("taskId") == "bg-push-1")]
    check("background task status never pushes APNs", not bg_hits, bg_hits)

    # unregister stops delivery. Drain the watcher's in-flight poll after clearing
    # the fixture state (poll interval is 0.5s): otherwise a bg send started before
    # the state clear can land after our capture reset and look like post-unregister
    # delivery (flaky 2026-12-27 gate).
    control(control_url, "/__control/set", "POST", {"bg": [], "ask": []})
    time.sleep(1.2)
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "DELETE", token=device)
    check("push unregister 200", status == 200
          and data.get("device", {}).get("pushEnabled") is False, (status, data))
    validate_contract("contract push unregister schema", data, "PushRegisterResponse")
    control(control_url, "/__control/apns", "DELETE")
    control(control_url, "/__control/set", "POST", {
        "ask": [{"toolCallId": "ask-push-2", "at": 1700000000000,
                 "questions": ask_questions}],
    })
    time.sleep(1.8)
    after = control(control_url, "/__control/apns")["requests"]
    check("no APNs delivery after unregister", after == [], after[:1])
    control(control_url, "/__control/set", "POST", {"ask": []})

    # 410 BadDeviceToken drops the stored token, device stays paired
    status, _h, _raw, data = request(base, "/api/v1/devices/push", "POST",
                                     token=device,
                                     body={"token": push_token, "platform": "ios"})
    check("push re-register 200", status == 200, (status, data))
    control(control_url, "/__control/apns/reply", "POST",
            {"status": 410, "reason": "BadDeviceToken"})
    control(control_url, "/__control/apns", "DELETE")
    control(control_url, "/__control/set", "POST", {
        "ask": [{"toolCallId": "ask-push-3", "at": 1700000000000,
                 "questions": ask_questions}],
    })
    deadline = time.time() + 8
    cleared = False
    while time.time() < deadline:
        saved = {d.get("id"): d for d in
                 json.loads(devices_file.read_text()).get("devices", [])}
        entry = saved.get(toggle_device_id, {})
        if entry.get("pushEnabled") is False and "pushToken" not in entry:
            cleared = True
            break
        time.sleep(0.2)
    check("410 BadDeviceToken clears stored push token", cleared, entry)
    status, _h, raw_devices, data = request(base, "/api/v1/devices", token=device)
    listed = {d.get("id"): d for d in data.get("devices", [])}
    check("devices list drops pushEnabled after 410",
          listed.get(toggle_device_id, {}).get("pushEnabled") is False
          and push_token.encode() not in raw_devices, listed.get(toggle_device_id))
    control(control_url, "/__control/set", "POST", {"ask": []})
    control(control_url, "/__control/apns/reply", "POST", {"status": 200, "reason": ""})
    logs = []
    for log_name in ("viewer.log",):
        try:
            logs.append((workdir / log_name).read_text(errors="replace"))
        except OSError:
            pass
    push_log = workdir / ".pi" / "eink" / "push.log"
    check("push.log exists (structured provider log)", push_log.exists())
    logs.append(push_log.read_text(errors="replace"))
    check("logs never contain the full device token",
          all(push_token not in text for text in logs))
    # the fixture endpoint speaks plain http (HTTP/1.1), so a 200 is logged as
    # apns_http1_ok rather than apns_sent - both are successful deliveries
    check("push.log records structured send + token cleared events",
          ("apns_sent" in logs[-1] or "apns_http1_ok" in logs[-1])
          and "apns_token_cleared" in logs[-1], logs[-1][:400])

    # --- pair failure rate limit (last: no /pair calls after this)
    for attempt in range(5):
        status, _h, _raw, data = request(
            base, "/api/v1/pair", "POST",
            body={"token": "wrong-%d" % attempt, "name": "gate"})
        check("pair failure %d is 403" % (attempt + 1),
              status == 403 and data == {"error": "invalid_token"}, (status, data))
    status, _h, _raw, data = request(base, "/api/v1/pair", "POST",
                                     body={"token": "wrong-final", "name": "gate"})
    check("pair 6th failure is 429", status == 429
          and data == {"error": "too_many_attempts"}, (status, data))
    validate_contract("contract pair rate limit schema", data, "ErrorResponse")

    passed = sum(1 for _n, ok, _d in CHECKS if ok)
    print("G1 OK: %d/%d checks passed" % (passed, len(CHECKS)))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except AssertionError as err:
        print("G1 FAILED: %s" % err, file=sys.stderr)
        sys.exit(1)
