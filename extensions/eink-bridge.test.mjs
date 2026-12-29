/**
 * Tests for the eink bridge, run with `npm test`.
 *
 * The extension is loaded for real: a stubbed pi API collects what it would send,
 * and every request goes through its HTTP handler. HOME points at a temp dir, so
 * tokens, the allowlist and the bridge registry never touch ~/.pi/eink and two
 * test runs cannot collide.
 */
import { after, before, describe, it } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";

const HOME = mkdtempSync(join(tmpdir(), "pi-eink-test-"));
let TEST_BASE = 8030;
const EINK = join(HOME, ".pi/eink");
// random per run: a fixed weak token plus a LAN-bound port made the bridge
// reachable by anyone on the same network while the tests ran
const TOKEN = randomUUID();
// no fixed port on purpose: the suite exercises the per-session hash path, and the
// collision test below needs `preferredPort() + n` to be reachable
const TEST_PORT = 0;

const PENDING = join(EINK, "pending.json");
const ANSWER = join(EINK, "answer.json");

let spawnPiWindow, shellQuote, spawnRunner;
let handlers = {};
let commands = {};
let aborted = 0;
let sent = [];
let port = 0;
let mod;

/** Absolute paths are resolved from homedir() at module load, so HOME comes first. */
async function load() {
	mkdirSync(EINK, { recursive: true });
	writeFileSync(join(EINK, "token"), TOKEN);
	writeFileSync(join(EINK, "allow_ips"), "127.0.0.1\n# a CIDR the old env-only gate could not express\n192.168.0.0/16\n");
	writeFileSync(join(EINK, "uas"), "kindle build/\n");
	process.env.HOME = HOME;
	// 0.0.0.0: a request from this machine's LAN address is not loopback, which is
	// the only way to exercise the UA gate without a second host. The bridge reads its
	// own variable - EINK_BIND belongs to the viewer.
	process.env.EINK_BRIDGE_BIND = "0.0.0.0";
	// the suite's fixtures live in a mkdtemp dir; project roots are what /act/new checks
	process.env.EINK_PROJECT_ROOTS = tmpdir();
	// The suite used to inherit the hashed port (8010 + hash % 21). On a machine where
	// several pi sessions are already bridged, that port is taken by a real bridge: the
	// test then talked to somebody else's server and 39 assertions failed with 403.
	// Find a port nobody holds and pin it, so the suite does not depend on the desktop.
	const net = await import("node:net");
	for (let candidate = 8030; candidate < 8070; candidate += 1) {
		// Probe the address the requests will use (127.0.0.1), and also try to *connect*:
		// binding 0.0.0.0 on macOS happily coexists with an existing 127.0.0.1 listener
		// (SO_REUSEADDR), so a bind-only probe called a port free while a real pi bridge
		// was serving on it - every request then landed on that bridge and came back 403.
		const taken = await new Promise((resolve) => {
			const sock = net.connect({ host: "127.0.0.1", port: candidate });
			sock.once("connect", () => { sock.destroy(); resolve(true); });
			sock.once("error", () => resolve(false));
		});
		if (taken) { continue; }
		const free = await new Promise((resolve) => {
			const probe = net.createServer();
			probe.once("error", () => resolve(false));
			probe.listen(candidate, "127.0.0.1", () => probe.close(() => resolve(true)));
		});
		if (free) {
			process.env.EINK_BRIDGE_PORT = String(candidate);
			TEST_BASE = candidate;
			break;
		}
	}
	mod = await import("../extensions/eink-bridge.ts");
	spawnPiWindow = mod.spawnPiWindow;
	shellQuote = mod.shellQuote;
	spawnRunner = mod.spawnRunner;
}

const eventHandlers = new Map();
const pi = {
	events: {
		on: (name, fn) => {
			if (!eventHandlers.has(name)) eventHandlers.set(name, []);
			eventHandlers.get(name).push(fn);
			return () => {
				const list = eventHandlers.get(name) || [];
				const i = list.indexOf(fn);
				if (i >= 0) list.splice(i, 1);
			};
		},
		emit: (name, data) => {
			for (const fn of [...(eventHandlers.get(name) || [])]) {
				try { fn(data); } catch { /* a listener must not break the emitter */ }
			}
		},
	},
	on: (name, fn) => {
		handlers[name] = fn;
	},
	registerCommand: (name, options) => { commands[name] = options; },
	getCommands: () => [
		// this bridge's own namespaced copy of a built-in: must not be offered twice
		{ name: "eink:reload", description: "Kindle: reload", source: "extension", sourceInfo: {} },
		{ name: "review", description: "Review the diff", source: "prompt", sourceInfo: {} },
		{ name: "skill:triage", description: "Triage a bug", source: "skill", sourceInfo: {} },
	],
	getActiveTools: () => ["read", "bash", "edit"],
	getAllTools: () => [{ name: "read" }, { name: "bash" }, { name: "edit" }, { name: "write" }],
	sendUserMessage: async (text, opts) => {
		sent.push({ text, opts });
	},
	setModel: async (model) => {
		setModels.push(model);
		return model?.id !== "no-auth";
	},
	getThinkingLevel: () => thinkingLevel,
	setThinkingLevel: (level) => {
		setThinking.push(level);
		thinkingLevel = thinkingClamp(level);
	},
	setSessionName: (name) => {
		setNames.push(name);
	},
};
let setModels = [];
let thinkingLevel = "high";
let thinkingClamp = (level) => level;
let setThinking = [];
let setNames = [];

const ctx = {
	hasUI: false,
	cwd: HOME,
	sessionManager: {
		getSessionId: () => "test-session",
		getSessionFile: () => join(HOME, "test-session.jsonl"),
	},
	isIdle: () => true,
	modelRegistry: {
		getAvailable: () => [
			{ provider: "test", id: "model" },
			{ provider: "test", id: "other-model" },
			{ provider: "test", id: "no-auth" },
		],
	},
	scopedModels: [],
	abort: () => { aborted += 1; },
	isProjectTrusted: () => true,
	hasPendingMessages: () => false,
	model: { provider: "test", id: "model" },
	thinkingLevel: "high",
	getContextUsage: () => ({ tokens: 10, contextWindow: 1000, percent: 1 }),
};

const post = async (path, body = "") => {
	const res = await fetch(`http://127.0.0.1:${port}${path}`, {
		method: "POST",
		// the viewer always asks for JSON: status + msg is the contract the page reads
		headers: {
			Cookie: `pieink=${TOKEN}`,
			Accept: "application/json",
			"Content-Type": "application/x-www-form-urlencoded",
		},
		body,
	});
	return { status: res.status, json: await res.json().catch(() => null) };
};

/** The queue the bridge owns, as the viewer reads it to render /queue. */
const queued = async () => {
	const res = await fetch(`http://127.0.0.1:${port}/queue`, {
		headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
	});
	return (await res.json()).items;
};

const park = (id, pid) => {
	writeFileSync(PENDING, JSON.stringify({
		id, pid, reason: "rm -rf on a protected path", command: "rm -rf /tmp/x",
		at: Date.now(), timeoutMs: 120_000,
	}));
};

describe("eink bridge", () => {
	before(async () => {
		await load();
		mod.default(pi);
		await handlers.session_start({}, ctx);
		const reg = JSON.parse(readFileSync(join(EINK, "bridges.json"), "utf8"));
		port = reg["test-session"].port;
	});

	after(async () => {
		// stop the server, but keep HOME: the allowlist suites below read allow_ips
		await handlers.session_shutdown({});
	});

	it("registers this session in the bridge registry", () => {
		const reg = JSON.parse(readFileSync(join(EINK, "bridges.json"), "utf8"));
		assert.deepEqual(Object.keys(reg), ["test-session"]);
		// the pinned port from load(), or the next free one after it
		assert.ok(reg["test-session"].port >= TEST_BASE && reg["test-session"].port < TEST_BASE + 40,
			`unexpected bridge port ${reg["test-session"].port}`);
		assert.equal(reg["test-session"].pid, process.pid);
	});

	it("drops the old registry key when the process switches sessions", async () => {
		const switched = {
			...ctx,
			sessionManager: {
				getSessionId: () => "switched-session",
				getSessionFile: () => join(HOME, "switched-session.jsonl"),
			},
		};
		await handlers.session_start({}, switched);
		let reg = JSON.parse(readFileSync(join(EINK, "bridges.json"), "utf8"));
		assert.deepEqual(Object.keys(reg), ["switched-session"]);
		await handlers.session_start({}, ctx);
		reg = JSON.parse(readFileSync(join(EINK, "bridges.json"), "utf8"));
		assert.deepEqual(Object.keys(reg), ["test-session"]);
	});

	it("reports state", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		});
		assert.equal(res.status, 200);
		const body = await res.json();
		assert.equal(body.idle, true);
		assert.equal(body.model, "test/model");
		assert.equal(body.context.window, 1000);
		assert.equal(body.image, true, "advertises image upload support");
		assert.equal(body.uiPrompt, null);
		assert.equal(body.protocol, 2);
		assert.ok(body.features.includes("reload"));
		assert.ok(body.features.includes("suggestPaging"));
		assert.ok(body.features.includes("uiPrompt"));
	});

	it("reports run phase, project trust and resource counts without failing on old runtimes", async () => {
		const readState = async () => {
			const res = await fetch(`http://127.0.0.1:${port}/state`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			});
			return res.json();
		};
		await handlers.agent_settled({ aborted: false }, ctx);
		let state = await readState();
		assert.equal(state.phase, "idle");
		assert.equal(state.runStartedAt, null);
		assert.equal(state.trusted, true);
		assert.deepEqual(state.resources, {
			tools: 3, toolsAvailable: 4, commands: 3, skills: 1, prompts: 1,
		});
		assert.ok(state.features.includes("phase"));
		assert.ok(state.features.includes("steer"));
		assert.ok(state.features.includes("trust"));
		assert.ok(state.features.includes("title"));
		assert.ok(state.features.includes("runStartedAt"));
		assert.ok(state.features.includes("multiImage"));

		const wasIdle = ctx.isIdle;
		const beforeStart = Date.now();
		await handlers.agent_start({}, ctx);
		state = await readState();
		assert.equal(state.phase, "running");
		assert.equal(state.liveText, "");
		await handlers.message_start({ message: { role: "assistant" } }, ctx);
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "thinking", thinking: "工具调用前的决策思考\n第二行" },
			{ type: "toolCall", name: "bash", arguments: "{}" },
		] } }, ctx);
		// Thinking content is never streamed to the App (only the phase label).
		assert.equal((await readState()).liveText, "");
		assert.equal((await readState()).liveTextKind, "thinking");
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "thinking", thinking: "空白 text 不能吞掉 thinking" },
			{ type: "text", text: "   " },
		] } }, ctx);
		assert.equal((await readState()).liveText, "");
		assert.equal((await readState()).liveTextKind, "thinking");
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "thinking", thinking: "hidden" },
			{ type: "text", text: "决定先检查文件" },
		] } }, ctx);
		assert.equal((await readState()).liveText, "决定先检查文件");
		assert.equal((await readState()).liveTextKind, "text");
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "text", text: "决定先检查文件" },
			{ type: "toolCall", name: "bash", arguments: "{}" },
		] } }, ctx);
		assert.equal((await readState()).liveText, "决定先检查文件");
		await handlers.message_end({ message: { role: "assistant" } }, ctx);
		assert.equal((await readState()).liveText, "");
		// A thinking-only tool call streams no content; tool output is captured separately.
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "thinking", thinking: "工具执行期间保留" },
			{ type: "toolCall", name: "bash", arguments: "{}" },
		] } }, ctx);
		await handlers.message_end({ message: { role: "assistant", content: [
			{ type: "thinking", thinking: "工具执行期间保留" },
			{ type: "toolCall", name: "bash", arguments: "{}" },
		] } }, ctx);
		assert.equal((await readState()).liveText, "");
		await handlers.tool_execution_start({ toolCallId: "tc-1", toolName: "bash" }, ctx);
		await handlers.tool_execution_update({
			toolCallId: "tc-1", toolName: "bash",
			partialResult: { content: [{ type: "text", text: "line one\nline two" }] },
		}, ctx);
		assert.equal((await readState()).toolText, "line one\nline two");
		await handlers.tool_execution_end({ toolCallId: "tc-1", toolName: "bash" }, ctx);
		assert.equal((await readState()).toolText, "");
		await handlers.message_start({ message: { role: "assistant" } }, ctx);
		assert.equal((await readState()).liveText, "");
		// A new message_start clears any stale live preview (e.g. after an interrupted turn).
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "text", text: "stale preview" },
		] } }, ctx);
		assert.equal((await readState()).liveText, "stale preview");
		await handlers.message_start({ message: { role: "assistant" } }, ctx);
		assert.equal((await readState()).liveText, "");
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "text", text: "settled preview" },
		] } }, ctx);
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.equal((await readState()).liveText, "");
		await handlers.agent_start({}, ctx);
		state = await readState();
		assert.equal(typeof state.runStartedAt, "number");
		assert.ok(state.runStartedAt >= beforeStart && state.runStartedAt <= Date.now());
		const runStart = state.runStartedAt;
		// agent_end is not final: pi may still retry/compact/settle
		await handlers.agent_end({ messages: [] }, ctx);
		assert.equal((await readState()).phase, "settling");
		await handlers.agent_before_settle({}, ctx);
		assert.equal((await readState()).phase, "settling");

		// auto-compaction mid-run -> compacting, then back to running. ctx.isIdle() is
		// false while pi compacts (otherwise the stale-phase guard would say idle).
		ctx.isIdle = () => false;
		await handlers.session_before_compact({ reason: "threshold", willRetry: false }, ctx);
		assert.equal((await readState()).phase, "compacting");
		await handlers.session_compact({ reason: "threshold", willRetry: false }, ctx);
		assert.equal((await readState()).phase, "running");
		// overflow recovery compaction with retry
		await handlers.session_before_compact({ reason: "overflow", willRetry: true }, ctx);
		await handlers.session_compact_failed({ reason: "overflow", willRetry: true, aborted: false, errorMessage: "boom" }, ctx);
		state = await readState();
		assert.equal(state.phase, "retrying");
		assert.equal(state.compactError, "boom");
		// manual /compact while idle has no agent_settled follow-up: must return to idle
		await handlers.agent_settled({ aborted: false }, ctx);
		await handlers.session_before_compact({ reason: "manual", willRetry: false }, ctx);
		assert.equal((await readState()).phase, "compacting");
		await handlers.session_compact({ reason: "manual", willRetry: false }, ctx);
		state = await readState();
		assert.equal(state.phase, "idle");
		assert.equal(state.compactError, null);

		// Stale-phase guard: a lost compact-end event while pi is idle must report idle.
		await handlers.session_before_compact({ reason: "manual", willRetry: false }, ctx);
		ctx.isIdle = wasIdle;
		await handlers.agent_settled({ aborted: false }, ctx);
		runPhaseReset: {
			// simulate the lost end event by setting compacting again without an active run
			await handlers.session_before_compact({ reason: "manual", willRetry: false }, ctx);
			state = await readState();
			assert.equal(state.phase, "idle");
		}
		await handlers.session_compact({ reason: "manual", willRetry: false }, ctx);
		state = await readState();
		assert.equal(state.phase, "idle");
		assert.equal(state.runStartedAt, null);

		// A new run starts a new elapsed anchor; settling keeps it until settled.
		await handlers.agent_start({}, ctx);
		state = await readState();
		assert.equal(typeof state.runStartedAt, "number");
		await handlers.agent_end({ messages: [] }, ctx);
		assert.equal((await readState()).runStartedAt, state.runStartedAt);
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.equal((await readState()).runStartedAt, null);
		// Keep prior assertion variable referenced (runStart was captured for mid-run checks).
		assert.ok(runStart > 0);
	});

	it("exposes blocking ctx.ui prompts as observe-only waiting state", async () => {
		const readState = async () => {
			const res = await fetch(`http://127.0.0.1:${port}/state`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			});
			return res.json();
		};
		await handlers.ui_prompt_start({ reason: "ui_prompt", kind: "select", title: "Allow dangerous command?" }, ctx);
		let state = await readState();
		assert.equal(state.uiPrompt.active, true);
		assert.equal(state.uiPrompt.kind, "select");
		assert.equal(state.uiPrompt.title, "Allow dangerous command?");
		assert.equal(typeof state.uiPrompt.at, "number");
		await handlers.ui_prompt_end({}, ctx);
		assert.equal((await readState()).uiPrompt, null);
		// unknown kinds collapse to custom; title is trimmed/bounded
		await handlers.ui_prompt_start({ kind: "weird", title: "  x  " }, ctx);
		state = await readState();
		assert.equal(state.uiPrompt.kind, "custom");
		assert.equal(state.uiPrompt.title, "x");
		// agent_settled is a defensive cleanup for a missed ui_prompt_end
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.equal((await readState()).uiPrompt, null);
	});

	it("approves a parked command and clears the parking spot", async () => {
		park("p1", process.pid);
		assert.deepEqual(await post("/act/approve"), { status: 200, json: { ok: true, msg: "已允许" } });
		assert.deepEqual(JSON.parse(readFileSync(ANSWER, "utf8")).id, "p1");
		assert.equal(JSON.parse(readFileSync(ANSWER, "utf8")).approved, true);
		assert.equal(existsSync(PENDING), false);
	});

	it("answers 409 for a second tap instead of pretending it worked", async () => {
		const res = await post("/act/approve");
		assert.equal(res.status, 409);
		assert.equal(res.json.ok, false);
	});

	it("refuses a parking spot owned by another pi process", async () => {
		rmSync(ANSWER, { force: true });
		park("p2", 999_999);
		const res = await post("/act/deny");
		assert.equal(res.status, 409);
		assert.equal(existsSync(ANSWER), false);
	});

	it("sends free text into the session", async () => {
		rmSync(PENDING, { force: true });
		sent = [];
		assert.equal((await post("/act/say", "text=hello")).status, 200);
		assert.deepEqual(sent, [{ text: "hello", opts: { expandPromptTemplates: true } }]);
	});

	it("maps /compact to the extension command and refuses TUI-only built-ins", async () => {
		sent = [];
		assert.equal((await post("/act/say", "text=%2Fcompact")).status, 200);
		assert.equal(sent[0].text, "/eink:compact");
		const refused = await post("/act/say", "text=%2Fsettings");
		assert.equal(refused.status, 400);
		assert.equal(sent.length, 1);
	});

	it("rejects an empty message without bothering the agent", async () => {
		sent = [];
		const res = await post("/act/say", "text=");
		assert.equal(res.status, 400);
		assert.equal(sent.length, 0);
	});

	it("opens a window in the chosen directory instead of moving this session", async () => {
		sent = [];
		const dir = mkdtempSync(join(tmpdir(), "eink-project-"));
		const spawned = [];
		const run = spawnRunner.run;
		spawnRunner.run = (_cmd, argv, _opts, cb) => { spawned.push(argv); if (cb) cb(null, "", ""); };
		try {
			const res = await post("/act/new", "dir=" + encodeURIComponent(dir));
			assert.equal(res.status, 200);
			assert.match(res.json.msg, /新窗口|new window/);
		} finally {
			spawnRunner.run = run;
		}
		// nothing is sent to the model, no command runs in this session
		await new Promise((r) => setTimeout(r, 200));
		assert.equal(sent.length, 0);
		assert.equal(spawned.length, 1);
		assert.ok(spawned[0].at(-1).includes(dir), spawned[0].at(-1));
	});

	it("resumes a dead session with pi --session, in that session's own directory", async () => {
		// The Mac side exited: the box could read the transcript and nothing else. The
		// bridge opens a window that continues THAT conversation - `pi --session <file>`,
		// not a fresh session in the same directory.
		const dir = mkdtempSync(join(tmpdir(), "eink-resume-"));
		const sid = "ccccdddd-1111-2222-3333-444455556666";
		const sessions = join(HOME, ".pi", "agent", "sessions", "proj");
		mkdirSync(sessions, { recursive: true });
		const file = join(sessions, sid + '.jsonl');
		writeFileSync(file, JSON.stringify({ type: "session", id: sid, cwd: dir }) + "\n");
		const spawned = [];
		const run = spawnRunner.run;
		// PI_* stripping only applies to variables that exist in this process: set one
		// explicitly so the assertion does not depend on the ambient environment (a
		// developer shell has PI_SESSION_FILE, a CI runner does not).
		const priorSessionFile = process.env.PI_SESSION_FILE;
		process.env.PI_SESSION_FILE = file;
		spawnRunner.run = (_cmd, argv, _o, cb) => { spawned.push(argv); if (cb) cb(null, "", ""); };
		try {
			const res = await post("/act/resume", "file=" + encodeURIComponent(file));
			assert.equal(res.status, 200, JSON.stringify(res.json));
		} finally {
			spawnRunner.run = run;
			if (priorSessionFile === undefined) delete process.env.PI_SESSION_FILE;
			else process.env.PI_SESSION_FILE = priorSessionFile;
		}
		assert.equal(spawned.length, 1);
		const command = spawned[0].at(-1);
		assert.ok(command.includes("cd " + shellQuote(dir)), command);
		// quoted, and pointing at that very file
		assert.ok(command.includes("--session"), command);
		assert.ok(command.includes(sid + '.jsonl'), command);
		// inherited PI_* variables are unset, not passed: a fresh shell would otherwise
		// attach to the session that is already open here
		assert.ok(command.includes("-u PI_SESSION_FILE"), command);
	});

	it("refuses anything that is not a session file", async () => {
		const spawned = [];
		const run = spawnRunner.run;
		spawnRunner.run = (_c, argv, _o, cb) => { spawned.push(argv); if (cb) cb(null, "", ""); };
		try {
			// a well-formed session file that simply is not in pi's session directory: the
		// header alone must not be enough to make the bridge run a window anywhere
		const planted = join(mkdtempSync(join(tmpdir(), "eink-planted-")), "evil.jsonl");
		writeFileSync(planted, JSON.stringify({ type: "session", id: "x", cwd: "/tmp" }) + "\n");
		for (const bad of ["/etc/passwd",
			join(HOME, ".pi", "agent", "sessions", "..", "..", "token"), planted]) {
				const res = await post("/act/resume", "file=" + encodeURIComponent(bad));
				assert.equal(res.status, 400, bad);
			}
		} finally {
			spawnRunner.run = run;
		}
		assert.equal(spawned.length, 0);
	});

	it("opens a window even while this session is busy", async () => {
		// the whole point: the reader keeps their run, the new session is elsewhere
		const dir = mkdtempSync(join(tmpdir(), "eink-project-"));
		const idle = ctx.isIdle;
		ctx.isIdle = () => false;
		let calls = 0;
		const run = spawnRunner.run;
		spawnRunner.run = (_c, _a, _o, cb) => { calls++; if (cb) cb(null, "", ""); };
		try {
			const res = await post("/act/new", "dir=" + encodeURIComponent(dir));
			assert.equal(res.status, 200);
			assert.equal(calls, 1);
		} finally {
			ctx.isIdle = idle;
			spawnRunner.run = run;
		}
	});

	it("refuses a directory outside the project roots", async () => {
		const res = await post("/act/new", "dir=" + encodeURIComponent("/etc"));
		assert.equal(res.status, 400);
		assert.match(res.json.msg, /不能在这个目录|Cannot start/);
	});

	it("redirects the bare bridge port to the viewer", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/`, {
			redirect: "manual",
			headers: { Cookie: `pieink=${TOKEN}` },
		});
		assert.ok([301, 302].includes(res.status));
		assert.match(res.headers.get("location") ?? "", /^http:\/\//);
	});

	it("refuses a request without a cookie or a k parameter", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/state`);
		assert.equal(res.status, 403);
	});

	it("accepts ?k=<token> once and seeds the cookie", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/state?k=${TOKEN}`, { redirect: "manual" });
		assert.ok([200, 303].includes(res.status));
		assert.match(res.headers.get("set-cookie") ?? "", new RegExp(`pieink=${TOKEN}`));
	});

	it("answers a plain browser with html, not json", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/done/say?m=ok`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		});
		assert.equal(res.status, 200);
		const body = await res.text();
		assert.match(body, /<html/);
		assert.match(body, /ok/);
	});

	it("renders the status page for a browser", async () => {
		// status answers with its own HTML page, so it is a POST like every action
		const res = await fetch(`http://127.0.0.1:${port}/act/status`, {
			method: "POST",
			headers: { Cookie: `pieink=${TOKEN}`, Accept: "text/html" },
		});
		assert.equal(res.status, 200);
		assert.match(await res.text(), /Status|状态/);
	});

	it("answers 404 for an unknown action", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/act/nope`, {
			method: "POST",
			headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
		});
		assert.equal(res.status, 404);
	});

	it("keeps the language header for the answers", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/act/status`, {
			method: "POST",
			headers: { Cookie: `pieink=${TOKEN}`, Accept: "text/html", "X-Eink-Lang": "en" },
		});
		assert.match(await res.text(), /Status/);
	});

	it("maps the slash commands it can perform", async () => {
		for (const cmd of ["/compact", "/reload", "/quit"]) {
			sent = [];
			const res = await post("/act/say", "text=" + encodeURIComponent(cmd));
			assert.equal(res.status, 200, cmd);
			assert.equal(sent.length, 1, cmd);
		}
	});

	it("refuses a command that cannot run while the agent is busy, instead of queueing it", async () => {
		// queued as text it used to come back as a plain "/reload" message to the model:
		// the command silently never ran, and the reader saw "已排队（第 1 条）"
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			for (const cmd of ["/reload", "/compact", "/quit"]) {
				sent = [];
				const res = await post("/act/say", "text=" + encodeURIComponent(cmd));
				assert.equal(res.status, 400, cmd);
				assert.match(res.json.msg, /忙|Busy/, cmd);
				assert.equal(sent.length, 0, cmd);
				assert.deepEqual(await queued(), [], cmd);
			}
		} finally {
			ctx.isIdle = wasIdle;
			await post("/act/qclear");
		}
	});

	it("refuses a TUI-only command while busy too, instead of queueing it", async () => {
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("/tree"));
			assert.equal(res.status, 400);
			assert.match(res.json.msg, /TUI|电脑/);
		} finally {
			ctx.isIdle = wasIdle;
			await post("/act/qclear");
		}
	});

	it("handles /thinking itself: reads, sets, reports clamping, rejects bad levels", async () => {
		thinkingLevel = "medium";
		thinkingClamp = (level) => level;
		setThinking = [];
		sent = [];
		const listed = await post("/act/say", "text=" + encodeURIComponent("/thinking"));
		assert.equal(listed.status, 200);
		assert.match(listed.json.msg, /medium/);
		const set = await post("/act/say", "text=" + encodeURIComponent("/thinking high"));
		assert.equal(set.status, 200);
		assert.deepEqual(setThinking, ["high"]);
		assert.match(set.json.msg, /high/);
		thinkingClamp = (level) => (level === "xhigh" ? "high" : level);
		const clamped = await post("/act/say", "text=" + encodeURIComponent("/thinking xhigh"));
		assert.equal(clamped.status, 200);
		assert.match(clamped.json.msg, /clamped|限制/);
		const bad = await post("/act/say", "text=" + encodeURIComponent("/thinking turbo"));
		assert.equal(bad.status, 400);
		assert.equal(sent.length, 0, "/thinking must not go to the model as chat text");
		thinkingClamp = (level) => level;
	});

	it("renames the session via pi.setSessionName and reports clearing", async () => {
		setNames = [];
		const res = await post("/act/title", "title=" + encodeURIComponent("  我的  会话\n标题 "));
		assert.equal(res.status, 200);
		assert.deepEqual(setNames, ["我的 会话 标题"]);
		assert.match(res.json.msg, /我的 会话 标题/);
		// over-long titles are clipped, newlines collapse to single spaces
		const long = await post("/act/title", "title=" + encodeURIComponent("x".repeat(200)));
		assert.equal(long.status, 200);
		assert.equal(setNames[1].length, 120);
		const cleared = await post("/act/title", "title=");
		assert.equal(cleared.status, 200);
		assert.equal(setNames[2], "");
		assert.match(cleared.json.msg, /清除|cleared/);
		const old = pi.setSessionName;
		pi.setSessionName = undefined;
		try {
			const missing = await post("/act/title", "title=x");
			assert.equal(missing.status, 501);
		} finally {
			pi.setSessionName = old;
		}
	});

	it("still queues a skill command as a message while busy", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("/skill:foo"));
			assert.equal(res.status, 200);
			assert.match(res.json.msg, /第 1 条|#1/);
		} finally {
			ctx.isIdle = wasIdle;
		}
		assert.deepEqual((await queued()).map((x) => x.text), ["/skill:foo"]);
		await post("/act/qclear");
	});

	it("maps a slash command that was queued from the queue page when it is delivered", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("/compact"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.deepEqual(sent.map((s) => s.text), ["/eink:compact"]);
		await post("/act/qclear");
	});

	it("keeps a queued slash command for the next settle instead of steering it as text", async () => {
		// the run starts between the idle check and the send: a steered message is
		// delivered as-is, so "/eink:compact" would reach the model as chat text
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("/compact"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		const original = pi.sendUserMessage;
		let calls = 0;
		pi.sendUserMessage = async (text, opts) => {
			calls += 1;
			if (calls === 1) throw new Error("a run already started");
			sent.push({ text, opts });
		};
		try {
			await handlers.agent_settled({ aborted: false }, ctx);
			assert.equal(calls, 1, "must not steer the slash command as text");
			assert.deepEqual((await queued()).map((x) => x.text), ["/compact"]);
			// the retry that keeps the queue from stalling delivers it on the next tick
			await new Promise((r) => setTimeout(r, 700));
			assert.deepEqual(sent.map((s) => s.text), ["/eink:compact"]);
			assert.deepEqual(await queued(), []);
		} finally {
			pi.sendUserMessage = original;
		}
	});

	it("lists the models with /model and switches with an index or an id", async () => {
		setModels = [];
		sent = [];
		const listed = await post("/act/say", "text=" + encodeURIComponent("/model"));
		assert.equal(listed.status, 200);
		assert.match(listed.json.msg, /test\/model/);
		assert.match(listed.json.msg, /1\. model/);
		assert.equal(sent.length, 0, "/model must not go to the model as chat text");

		const byIndex = await post("/act/say", "text=" + encodeURIComponent("/model 2"));
		assert.equal(byIndex.status, 200);
		assert.match(byIndex.json.msg, /已切换|Switched/);
		assert.equal(setModels.length, 1);
		assert.equal(setModels[0].id, "other-model");

		const byId = await post("/act/say", "text=" + encodeURIComponent("/model test/other-model"));
		assert.equal(byId.status, 200);
		assert.equal(setModels.length, 2);

		const unknown = await post("/act/say", "text=" + encodeURIComponent("/model nope"));
		assert.equal(unknown.status, 400);
		assert.match(unknown.json.msg, /没有这个模型|No such model/);
	});

	it("lists one provider's models with /model <provider> and keeps the numbering", async () => {
		setModels = [];
		const res = await post("/act/say", "text=" + encodeURIComponent("/model test"));
		assert.equal(res.status, 200);
		assert.match(res.json.msg, /test (models|的模型)/);
		assert.match(res.json.msg, /1\. model/);
		const pick = await post("/act/say", "text=" + encodeURIComponent("/model 2"));
		assert.equal(pick.status, 200);
		assert.equal(setModels[0].id, "other-model");
	});

	it("says how many models the list left out", async () => {
		const original = ctx.modelRegistry.getAvailable;
		ctx.modelRegistry.getAvailable = () =>
			Array.from({ length: 12 }, (_, i) => ({ provider: "test", id: "m" + (i + 1) }));
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("/model"));
			assert.equal(res.status, 200);
			assert.match(res.json.msg, /\+4|4 more/);
		} finally {
			ctx.modelRegistry.getAvailable = original;
		}
	});

	it("says so instead of pretending when the model has no credentials", async () => {
		setModels = [];
		const res = await post("/act/say", "text=" + encodeURIComponent("/model no-auth"));
		assert.equal(res.status, 400);
		assert.match(res.json.msg, /凭据|credentials/);
	});

	it("switches the model even while the agent is busy", async () => {
		setModels = [];
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("/model 2"));
			assert.equal(res.status, 200);
			assert.equal(setModels.length, 1);
		} finally {
			ctx.isIdle = wasIdle;
		}
	});

	it("steers a busy session explicitly without enqueueing it", async () => {
		await post("/act/qclear");
		sent = [];
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("change direction")
				+ "&deliverAs=steer");
			assert.equal(res.status, 200, JSON.stringify(res.json));
			assert.match(res.json.msg, /插话|Steered/);
			assert.equal(sent.length, 1);
			assert.equal(sent[0].text, "change direction");
			assert.equal(sent[0].opts?.deliverAs, "steer");
			assert.equal(sent[0].opts?.expandPromptTemplates, undefined);
			assert.deepEqual(await queued(), [], "steer must not land in the editable queue");
			const slashSteer = await post("/act/say", "text=" + encodeURIComponent("/skill:demo do it")
				+ "&deliverAs=steer");
			assert.equal(slashSteer.status, 400, JSON.stringify(slashSteer.json));
			assert.equal(sent.length, 1, "slash steer must not reach pi as literal text");
			// invalid deliverAs is rejected loudly instead of silently queueing
			const bad = await post("/act/say", "text=hello&deliverAs=teleport");
			assert.equal(bad.status, 400);
			assert.equal(bad.json.ok, false);
			// followUp is the explicit alias for the editable box queue
			const follow = await post("/act/say", "text=" + encodeURIComponent("after that")
				+ "&deliverAs=followUp");
			assert.equal(follow.status, 200, JSON.stringify(follow.json));
			assert.match(follow.json.msg, /排队|queued/i);
			assert.equal((await queued())[0]?.text, "after that");
			assert.equal(sent.length, 1, "followUp must queue, not send directly");
		} finally {
			ctx.isIdle = wasIdle;
			await post("/act/qclear");
		}
		// idle + deliverAs=steer is just a normal prompt
		sent = [];
		const idle = await post("/act/say", "text=hello&deliverAs=steer");
		assert.equal(idle.status, 200);
		assert.equal(sent.length, 1);
		assert.equal(sent[0].opts?.deliverAs, undefined);
	});

	it("suggests the slash commands this bridge can actually perform", async () => {
		const get = async (q) => {
			const res = await fetch(`http://127.0.0.1:${port}/suggest?q=${encodeURIComponent(q)}`, {
				headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
			});
			assert.equal(res.status, 200);
			return (await res.json()).items;
		};
		// "/mo" is still a command name: no space yet, so no argument
		const mo = await get("/mo");
		assert.deepEqual(mo.map((i) => i.label), ["/model"]);
		assert.equal(mo[0].insert, "/model ");
		// a bare "/" offers the whitelist plus prompt/skill commands, never eink:*
		const all = await get("/");
		const labels = all.map((i) => i.label);
		for (const want of ["/model", "/reload", "/compact", "/quit", "/review", "/skill:triage"]) {
			assert.ok(labels.includes(want), `${want} missing from ${labels.join(" ")}`);
		}
		assert.ok(!labels.some((l) => l.startsWith("/eink:")), labels.join(" "));
		// items carry a stable group so clients can section commands/skills/prompts/models
		const groupOf = (label) => all.find((i) => i.label === label)?.group;
		assert.equal(groupOf("/compact"), "builtin");
		assert.equal(groupOf("/review"), "prompt");
		assert.equal(groupOf("/skill:triage"), "skill");
		const modelList = await get("/model ");
		assert.ok(modelList.every((i) => i.group === "model"));
		// TUI-only built-ins would answer 400, so they are not offered at all
		assert.ok(!labels.includes("/settings"), labels.join(" "));
		// a prefix narrows to both the built-in and the registered prompt
		assert.deepEqual((await get("/re")).map((i) => i.label), ["/reload", "/review"]);
		// not a slash command: nothing to offer
		assert.deepEqual(await get("hello"), []);
		assert.deepEqual(await get("/reload now"), []);
	});

	it("suggests the models for a /model argument and stops once one is named", async () => {
		const get = async (q) => {
			const res = await fetch(`http://127.0.0.1:${port}/suggest?q=${encodeURIComponent(q)}`, {
				headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
			});
			return (await res.json()).items;
		};
		const list = await get("/model ");
		// the model in use comes first, and every row inserts the full provider/id
		assert.equal(list[0].label, "model");
		assert.match(list[0].desc, /当前|current/);
		assert.deepEqual(list.map((i) => i.insert),
			["/model test/model ", "/model test/other-model ", "/model test/no-auth "]);
		assert.deepEqual((await get("/model other")).map((i) => i.insert), ["/model test/other-model "]);
		// the argument already names a model: the list has to go away, not repeat itself
		assert.deepEqual(await get("/model test/other-model "), []);
		assert.deepEqual(await get("/model other-model"), []);
	});

	it("cuts a long /model list and says so instead of silently hiding the rest", async () => {
		const original = ctx.modelRegistry.getAvailable;
		ctx.modelRegistry.getAvailable = () =>
			Array.from({ length: 25 }, (_, i) => ({ provider: "test", id: "m" + (i + 1) }));
		try {
			const res = await fetch(`http://127.0.0.1:${port}/suggest?q=${encodeURIComponent("/model ")}`, {
				headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
			});
			const page1 = await res.json();
			const items = page1.items;
			assert.equal(items.length, 21);
			// the note is not a tap target: no insert means the page draws it as text
			assert.equal(items[20].insert, "");
			assert.match(items[20].desc, /5/);
			// paging: the sentinel says how many are left, and offset loads the next page
			assert.equal(page1.total, 25);
			assert.equal(page1.hasMore, true);
			const page2Res = await fetch(
				`http://127.0.0.1:${port}/suggest?q=${encodeURIComponent("/model ")}&offset=20&limit=20`,
				{ headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" } });
			const page2 = await page2Res.json();
			assert.equal(page2.total, 25);
			assert.equal(page2.offset, 20);
			assert.equal(page2.hasMore, false);
			assert.equal(page2.items.length, 5);
			assert.equal(page2.items[0].label, "m21");
			assert.equal(page2.items[4].label, "m25");
			assert.ok(page2.items.every((it) => it.insert));
		} finally {
			ctx.modelRegistry.getAvailable = original;
		}
	});

	it("passes an unknown slash command through as text", async () => {
		sent = [];
		const res = await post("/act/say", "text=" + encodeURIComponent("/foo bar"));
		assert.equal(res.status, 200);
		assert.equal(sent[0].text, "/foo bar");
	});

	it("ignores a second tap inside the dedupe window", async () => {
		const first = await post("/act/continue");
		const second = await post("/act/continue");
		assert.equal(first.status, 200);
		assert.match(second.json.msg, /忽略|Ignored/);
	});

	it("retries as a steer when a run starts between the idle check and the send", async () => {
		const original = pi.sendUserMessage;
		let calls = 0;
		pi.sendUserMessage = async (_text, opts) => {
			calls += 1;
			if (!opts) throw new Error("a run already started");
		};
		try {
			const res = await post("/act/execute");
			assert.equal(res.status, 200);
			assert.equal(calls, 2);
		} finally {
			pi.sendUserMessage = original;
		}
	});

	it("answers 405 to a GET on an action", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/act/say`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		});
		assert.equal(res.status, 405);
	});

	it("keeps ipv6 loopback and unknown addresses straight", () => {
		assert.equal(mod.ipAllowed("::1"), true);
		assert.equal(mod.ipAllowed("fe80::1"), false);
		assert.equal(mod.ipAllowed(""), false);
	});

	it("rejects a Host header that is not an address", async () => {
		const http = await import("node:http");
		const status = await new Promise((resolve, reject) => {
			const req = http.request({
				host: "127.0.0.1",
				port,
				path: "/",
				// a bare hostname is fine (the regex allows it); a colon is not
				headers: { Host: "evil:example", Cookie: `pieink=${TOKEN}` },
			}, (res) => {
				res.resume();
				resolve(res.statusCode);
			});
			req.on("error", reject);
			req.end();
		});
		assert.equal(status, 400);
	});

	it("stops a LAN peer whose user agent is not allowed", async () => {
		const os = await import("node:os");
		const lan = Object.values(os.networkInterfaces()).flat()
			.find((i) => i && i.family === "IPv4" && !i.internal)?.address;
		if (!lan) {
			return; // no LAN address on this machine: nothing to test
		}
		const res = await fetch(`http://${lan}:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}`, "User-Agent": "curl/8" },
		});
		assert.equal(res.status, 403);
	});

	it("lets a LAN peer with the Kindle user agent read state", async () => {
		const os = await import("node:os");
		const lan = Object.values(os.networkInterfaces()).flat()
			.find((i) => i && i.family === "IPv4" && !i.internal)?.address;
		if (!lan) {
			return;
		}
		const res = await fetch(`http://${lan}:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}`, "User-Agent": "Kindle Build/4.0-rc2" },
		});
		assert.equal(res.status, 200);
	});

	it("stops the current run and clears live text", async () => {
		await handlers.message_update({ message: { role: "assistant", content: [
			{ type: "text", text: "正在输出" },
		] } }, ctx);
		let state = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.equal(state.liveText, "正在输出");
		const res = await post("/act/stop");
		assert.equal(res.status, 200);
		assert.match(res.json.msg, /中止|Nothing|没有/);
		state = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.equal(state.liveText, "");
	});

	it("sends an attached image to the session as content blocks", async () => {
		sent = [];
		const img = "A".repeat(9000);   // > 8 KB: the old body cap would have dropped it
		const res = await post("/act/say",
			"text=" + encodeURIComponent("看看这张图") + "&image=" + img + "&mime=image%2Fjpeg");
		assert.equal(res.status, 200);
		assert.equal(sent.length, 1);
		assert.deepEqual(sent[0].text, [
			{ type: "text", text: "看看这张图" },
			{ type: "image", data: img, mimeType: "image/jpeg" },
		]);
	});

	it("sends multiple images in one message and rejects more than four", async () => {
		sent = [];
		const a = Buffer.from("first-image").toString("base64");
		const b = Buffer.from("second-image").toString("base64");
		const body = new URLSearchParams();
		body.append("text", "two pictures");
		body.append("image", a);
		body.append("mime", "image/png");
		body.append("image", b);
		body.append("mime", "image/jpeg");
		const res = await post("/act/say", body.toString());
		assert.equal(res.status, 200, JSON.stringify(res.json));
		assert.equal(sent.length, 1);
		assert.deepEqual(sent[0].text, [
			{ type: "text", text: "two pictures" },
			{ type: "image", data: a, mimeType: "image/png" },
			{ type: "image", data: b, mimeType: "image/jpeg" },
		]);

		sent = [];
		const tooMany = new URLSearchParams();
		tooMany.append("text", "five");
		for (let i = 0; i < 5; i += 1) {
			tooMany.append("image", a);
			tooMany.append("mime", "image/png");
		}
		const rejected = await post("/act/say", tooMany.toString());
		assert.equal(rejected.status, 400);
		assert.equal(sent.length, 0);
	});

	it("accepts an image with no text and adds a default text block", async () => {
		sent = [];
		const img = Buffer.from("image-bytes").toString("base64");
		const res = await post("/act/say", "image=" + encodeURIComponent(img) + "&mime=image%2Fpng");
		assert.equal(res.status, 200);
		assert.deepEqual(sent[0].text, [
			{ type: "text", text: "请看这张图片" },
			{ type: "image", data: img, mimeType: "image/png" },
		]);
	});

	it("refuses an image with an unsupported mime or bad base64", async () => {
		sent = [];
		const bad = await post("/act/say", "text=x&image=AAAA&mime=text%2Fhtml");
		assert.equal(bad.status, 400);
		const bad64 = await post("/act/say", "image=" + encodeURIComponent("<svg/>") + "&mime=image%2Fpng");
		assert.equal(bad64.status, 400);
		// 字符集合法但不是规范 base64：坏 padding / 长度非 4 倍数 / 非规范位
		for (const raw of ["A===", "AAAAA", "aGVsbG8"]) {
			const res = await post("/act/say", "image=" + encodeURIComponent(raw) + "&mime=image%2Fpng");
			assert.equal(res.status, 400, raw);
		}
		assert.equal(sent.length, 0);
	});

	it("queues an image behind a running turn and delivers it as content blocks", async () => {
		await post("/act/qclear");
		sent = [];
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		const img = Buffer.from("queued-image").toString("base64");
		try {
			const res = await post("/act/say",
				"text=later&image=" + encodeURIComponent(img) + "&mime=image%2Fjpeg");
			assert.equal(res.status, 200);
			const items = await queued();
			assert.equal(items.length, 1);
			assert.equal(items[0].image, true);
		} finally {
			ctx.isIdle = wasIdle;
		}
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.equal(sent.length, 1);
		assert.deepEqual(sent[0].text, [
			{ type: "text", text: "later" },
			{ type: "image", data: img, mimeType: "image/jpeg" },
		]);
		assert.deepEqual(await queued(), []);
	});

	it("queues multiple images and delivers all content blocks", async () => {
		await post("/act/qclear");
		sent = [];
		const a = Buffer.from("queue-a").toString("base64");
		const b = Buffer.from("queue-b").toString("base64");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const body = new URLSearchParams();
			body.append("text", "later two");
			body.append("image", a);
			body.append("mime", "image/png");
			body.append("image", b);
			body.append("mime", "image/jpeg");
			const res = await post("/act/say", body.toString());
			assert.equal(res.status, 200, JSON.stringify(res.json));
			const items = await queued();
			assert.equal(items.length, 1);
			assert.equal(items[0].image, true);
		} finally {
			ctx.isIdle = wasIdle;
		}
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.equal(sent.length, 1);
		assert.deepEqual(sent[0].text, [
			{ type: "text", text: "later two" },
			{ type: "image", data: a, mimeType: "image/png" },
			{ type: "image", data: b, mimeType: "image/jpeg" },
		]);
		assert.deepEqual(await queued(), []);
	});

	it("exposes background tasks in /state and supports kill and logs", async () => {
		const baseCmds = pi.getCommands;
		pi.getCommands = () => [...baseCmds(),
			{ name: "bg", description: "bg", source: "extension", sourceInfo: {} }];
		const seen = [];
		const off = pi.events.on("pi-background-tasks:request:v1", (req) => {
			seen.push(req.operation);
			let result = {};
			if (req.operation === "status") {
				result = { tasks: [
					{ id: "b1", name: "构建", status: "running", command: "npm run build",
						outputPath: ".pi/tasks/b1.output", startTime: 1000, endTime: 0,
						exitCode: null, error: "", isAgent: false },
					{ id: "b0", name: "完成", status: "completed", command: "echo ok",
						outputPath: ".pi/tasks/b0.output", startTime: 1000, endTime: 61000,
						exitCode: 0, error: "", isAgent: false },
				] };
			} else if (req.operation === "logs") {
				result = { text: "hello log", taskId: req.payload.taskId };
			} else if (req.operation === "kill") {
				result = { task: { id: req.payload.taskId, name: "构建", status: "killed" }, message: "killed" };
			}
			pi.events.emit("pi-background-tasks:response:v1", {
				schema_version: "pi-background-tasks.extension-response.v1",
				request_id: req.request_id, operation: req.operation, ok: true, result,
			});
		});
		try {
			const st = await (await fetch(`http://127.0.0.1:${port}/state`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			})).json();
			assert.equal(st.bg.length, 2);
			assert.equal(st.bg[0].id, "b1");
			assert.equal(st.bg[0].name, "构建");
			assert.equal(st.bg[0].status, "running");
			const killed = await post("/act/bgkill", "id=b1");
			assert.equal(killed.status, 200);
			assert.match(killed.json.msg, /构建/);
			const logRes = await fetch(`http://127.0.0.1:${port}/bglog?id=b1`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			});
			assert.equal(logRes.status, 200);
			const logJson = await logRes.json();
			assert.equal(logJson.text, "hello log");
			assert.deepEqual(seen, ["status", "kill", "logs"]);
		} finally {
			off();
			pi.getCommands = baseCmds;
		}
	});

	it("exposes ask_user_question questionnaires on /state and posts the answer back", async () => {
		const questions = [
			{ question: "Which?", header: "Type", multiSelect: false,
				options: [{ label: "Bug fix", description: "fix it", hasPreview: false },
					{ label: "Feature", description: "new", hasPreview: false }] },
			{ question: "Tests?", header: "Testing", multiSelect: true,
				options: [{ label: "Unit", description: "u", hasPreview: false },
					{ label: "E2E", description: "e", hasPreview: true }] },
		];
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-ask-1", questions });
		const getState = async () => (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		let st = await getState();
		const open = st.ask.find((x) => x.toolCallId === "tc-ask-1");
		assert.ok(open, "prompt shows up in /state");
		assert.equal(open.questions[0].options[0].label, "Bug fix");
		assert.equal(open.questions[1].multiSelect, true);
		let captured = null;
		const off = pi.events.on("rpiv:ask-user:answer", (p) => {
			captured = p;
			pi.events.emit("rpiv:ask-user:answer-result", { ok: true, requestId: p.requestId, toolCallId: p.toolCallId });
		});
		try {
			const answers = [
				{ questionIndex: 0, optionIndexes: [1] },
				{ questionIndex: 1, optionIndexes: [0, 1], text: "plus docs" },
			];
			const res = await post("/act/answer", "id=tc-ask-1&answers=" + encodeURIComponent(JSON.stringify(answers)));
			assert.equal(res.status, 200);
			assert.equal(captured.toolCallId, "tc-ask-1");
			assert.deepEqual(captured.answers, answers);
			st = await getState();
			assert.equal(st.ask.some((x) => x.toolCallId === "tc-ask-1"), false, "closed after answering");
		} finally { off(); }
	});

	it("cancels a questionnaire and clears it on the blocked=false event", async () => {
		const questions = [{ question: "Q", header: "H", multiSelect: false,
			options: [{ label: "A", description: "", hasPreview: false }] }];
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-cancel", questions });
		let captured = null;
		const off = pi.events.on("rpiv:ask-user:answer", (p) => {
			captured = p;
			pi.events.emit("rpiv:ask-user:answer-result", { ok: true, requestId: p.requestId, toolCallId: p.toolCallId });
		});
		try {
			const res = await post("/act/answer", "id=tc-cancel&cancel=1");
			assert.equal(res.status, 200);
			assert.equal(captured.cancel, true);
		} finally { off(); }
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-par", questions });
		pi.events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "tc-par" });
		const st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.equal(st.ask.some((x) => x.toolCallId === "tc-cancel" || x.toolCallId === "tc-par"), false);
	});

	it("exposes parallel questionnaires separately and hides unsupported_host ones", async () => {
		const questions = [{ question: "Q", header: "H", multiSelect: false,
			options: [{ label: "A", description: "", hasPreview: false }] }];
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-p1", questions });
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-p2", questions });
		let st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.deepEqual(st.ask.map((x) => x.toolCallId), ["tc-p1", "tc-p2"]);
		const off = pi.events.on("rpiv:ask-user:answer", (p) => {
			pi.events.emit("rpiv:ask-user:answer-result", {
				ok: false, code: "unsupported_host", reason: "host dialogs",
				requestId: p.requestId, toolCallId: p.toolCallId,
			});
		});
		try {
			const res = await post("/act/answer", "id=tc-p1&answers=" + encodeURIComponent("[]"));
			assert.equal(res.status, 400);
			assert.match(res.json.msg, /宿主|host/);
		} finally { off(); }
		st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.deepEqual(st.ask.map((x) => x.toolCallId), ["tc-p2"], "only the unsupported one is hidden");
		pi.events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "tc-p2" });
	});

	it("keeps the questionnaire open when the answer is rejected or unknown", async () => {
		const questions = [{ question: "Q", header: "H", multiSelect: false,
			options: [{ label: "A", description: "", hasPreview: false }] }];
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-bad", questions });
		const off = pi.events.on("rpiv:ask-user:answer", (p) => {
			pi.events.emit("rpiv:ask-user:answer-result", {
				ok: false, code: "invalid_answer", reason: "no answer for question 0",
				requestId: p.requestId, toolCallId: p.toolCallId,
			});
		});
		try {
			const res = await post("/act/answer", "id=tc-bad&answers=" + encodeURIComponent("[]"));
			assert.equal(res.status, 400);
		} finally { off(); }
		let st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.ok(st.ask.some((x) => x.toolCallId === "tc-bad"), "still open for another try");
		const gone = await post("/act/answer", "id=nope&answers=%5B%5D");
		assert.equal(gone.status, 404);
		pi.events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "tc-bad" });
		st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.equal(st.ask.some((x) => x.toolCallId === "tc-bad"), false);
	});

	it("clamps oversized ask payloads before exposing them on /state", async () => {
		pi.events.emit("rpiv:ask-user:prompt", {
			toolCallId: "tc-bigask",
			questions: Array.from({ length: 12 }, (_, qi) => ({
				question: "Q".repeat(5000), header: "H".repeat(300), multiSelect: false,
				options: Array.from({ length: 20 }, (_, oi) => ({
					label: "L".repeat(400), description: "D".repeat(3000), hasPreview: false,
				})),
			})),
		});
		const st = await (await fetch(`http://127.0.0.1:${port}/state`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		const q = st.ask.find((x) => x.toolCallId === "tc-bigask");
		assert.ok(q);
		assert.equal(q.questions.length, 8);
		assert.ok(q.questions[0].question.length <= 2001);
		assert.equal(q.questions[0].options.length, 12);
		assert.ok(q.questions[0].options[0].label.length <= 161);
		pi.events.emit("rpiv:ask-user:blocked", { active: false, toolCallId: "tc-bigask" });
	});

	it("keeps running/latest background tasks when more than 24 exist", async () => {
		const baseCmds = pi.getCommands;
		pi.getCommands = () => [...baseCmds(),
			{ name: "bg", description: "bg", source: "extension", sourceInfo: {} }];
		const tasks = Array.from({ length: 30 }, (_, i) => ({
			id: "b" + (i + 1), name: "task" + (i + 1),
			status: i === 29 ? "running" : "completed",
			command: "echo " + i, outputPath: ".pi/tasks/b" + (i + 1), startTime: 1000 + i,
			endTime: i === 29 ? 0 : 2000 + i, exitCode: 0, error: "", isAgent: false,
		}));
		const off = pi.events.on("pi-background-tasks:request:v1", (req) => {
			if (req.operation !== "status") return;
			pi.events.emit("pi-background-tasks:response:v1", {
				schema_version: "pi-background-tasks.extension-response.v1",
				request_id: req.request_id, operation: "status", ok: true, result: { tasks },
			});
		});
		try {
			const st = await (await fetch(`http://127.0.0.1:${port}/state`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			})).json();
			assert.equal(st.bg.length, 30);
			assert.equal(st.bg[29].id, "b30");
			assert.equal(st.bg[29].status, "running");
		} finally {
			off();
			pi.getCommands = baseCmds;
		}
	});

	it("accepts a long URL-encoded answer body (> 8 KB)", async () => {
		const questions = [{ question: "Q", header: "H", multiSelect: false,
			options: [{ label: "A", description: "", hasPreview: false }] }];
		pi.events.emit("rpiv:ask-user:prompt", { toolCallId: "tc-long", questions });
		let captured = null;
		const off = pi.events.on("rpiv:ask-user:answer", (p) => {
			captured = p;
			pi.events.emit("rpiv:ask-user:answer-result", { ok: true, requestId: p.requestId, toolCallId: p.toolCallId });
		});
		try {
			const longText = "答".repeat(2000);
			const answers = JSON.stringify([{ questionIndex: 0, text: longText }]);
			const body = "id=tc-long&answers=" + encodeURIComponent(answers);
			assert.ok(body.length > 8192, "body must exceed the old 8 KB cap");
			const res = await post("/act/answer", body);
			assert.equal(res.status, 200);
			assert.equal(captured.answers[0].text, longText);
		} finally { off(); }
	});

	it("stops auto-retrying a queued image whose send keeps failing", async () => {
		await post("/act/qclear");
		sent = [];
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		const img = Buffer.from("doomed-image").toString("base64");
		try {
			await post("/act/say", "image=" + encodeURIComponent(img) + "&mime=image%2Fjpeg");
		} finally {
			ctx.isIdle = wasIdle;
		}
		const original = pi.sendUserMessage;
		let calls = 0;
		pi.sendUserMessage = async () => { calls += 1; throw new Error("model has no vision"); };
		try {
			await handlers.agent_settled({ aborted: false }, ctx);
			// Wait past the 1 s queue pump so an automatic retry would have fired.
			await new Promise((r) => setTimeout(r, 1400));
			// 第一次直发 + 一次 steer 重试；两次都失败后既不再 400ms 重试，1s pump 也不再碰它
			assert.equal(calls, 2);
			assert.equal((await queued()).length, 1, "the item stays queued for a deliberate retry");

			// 显式「开始投递」才会再试一次（仍然失败也继续留在队列里）
			assert.equal((await post("/act/qrun")).status, 200);
			await new Promise((r) => setTimeout(r, 200));
			assert.equal(calls, 4, "qrun retries the blocked item once");
			assert.equal((await queued()).length, 1, "still queued after the deliberate retry fails");
		} finally {
			pi.sendUserMessage = original;
			await post("/act/qclear");
		}
	});

	it("queues text behind a running turn", async () => {
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			const res = await post("/act/say", "text=" + encodeURIComponent("later"));
			assert.equal(res.status, 200);
			assert.match(res.json.msg, /第 1 条|#1/);
		} finally {
			ctx.isIdle = wasIdle;
		}
		assert.deepEqual((await queued()).map((x) => x.text), ["later"]);
		await post("/act/qclear");
	});

	it("lists, reorders, edits and drops what was queued", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("first"));
			const second = await post("/act/qadd", "text=" + encodeURIComponent("second"));
			assert.match(second.json.msg, /第 2 条|#2/);
			let items = await queued();
			assert.deepEqual(items.map((x) => x.text), ["first", "second"]);

			assert.equal((await post("/act/qmove", "i=" + items[1].i + "&d=-1")).status, 200);
			items = await queued();
			assert.deepEqual(items.map((x) => x.text), ["second", "first"]);

			const edit = await post("/act/qedit", "i=" + items[0].i + "&text=edited");
			assert.equal(edit.status, 200);
			assert.match(edit.json.msg, /已修改第|Updated/);
			items = await queued();
			assert.equal(items[0].text, "edited");

			const dropped = await post("/act/qdel", "i=" + items[0].i);
			assert.equal(dropped.status, 200);
			assert.match(dropped.json.msg, /第 1 条|#1/, "the page numbers rows by position");
			assert.deepEqual((await queued()).map((x) => x.text), ["first"]);

			// an id that is not in the queue is refused, not "deleted something else"
			assert.equal((await post("/act/qdel", "i=9999")).status, 404);
			assert.equal((await post("/act/qedit", "i=9999&text=x")).status, 404);

			const cleared = await post("/act/qclear");
			assert.match(cleared.json.msg, /1/);
			assert.deepEqual(await queued(), []);
		} finally {
			ctx.isIdle = wasIdle;
			await post("/act/qclear");
		}
	});

	it("delivers one queued message per settled run", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("one"));
			await post("/act/qadd", "text=" + encodeURIComponent("two"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.deepEqual(sent.map((s) => s.text), ["one"]);
		// a queued message must be expanded like an immediate send, or a queued
		// /skill:foo would reach the model as chat text
		assert.deepEqual(sent[0].opts, { expandPromptTemplates: true });
		assert.deepEqual((await queued()).map((x) => x.text), ["two"], "the rest waits for the next run");
		await handlers.agent_settled({ aborted: false }, ctx);
		assert.deepEqual(sent.map((s) => s.text), ["one", "two"]);
		assert.deepEqual(await queued(), []);
	});

	it("does not pipeline a second message into a run that already started", async () => {
		// the retry that keeps a swallowed message from stalling the queue must not turn
		// "one per run" into "two at once" when a run starts slowly
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("one"));
			await post("/act/qadd", "text=" + encodeURIComponent("two"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await handlers.agent_settled({ aborted: false }, ctx);   // delivers "one"
		await handlers.agent_start({}, ctx);                     // the run is now real
		await new Promise((r) => setTimeout(r, 700));
		assert.deepEqual(sent.map((s) => s.text), ["one"], "the rest waits for the next settle");
		assert.deepEqual((await queued()).map((x) => x.text), ["two"]);
		await post("/act/qclear");
	});

	it("delivers a queued message once a non-run busy period ends (explicit /compact)", async () => {
		// An explicit /compact sets isCompacting, so the box queues; compaction ending
		// fires no run event, so the settle pump can never pick it up.
		await post("/act/qclear");
		await handlers.agent_settled({ aborted: false }, ctx);   // clear a stale run flag from an earlier case
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;   // compaction in flight
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("after compact"));
		} finally {
			// compaction finished: idle again, but no agent_settled will ever arrive
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await new Promise((r) => setTimeout(r, 1400));
		assert.deepEqual(sent.map((s) => s.text), ["after compact"]);
		assert.deepEqual(await queued(), []);
	});

	it("keeps going when a hook swallows the message and no run starts", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("one"));
			await post("/act/qadd", "text=" + encodeURIComponent("two"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await handlers.agent_settled({ aborted: false }, ctx);
		await new Promise((r) => setTimeout(r, 700));   // no agent_start: nothing ran
		assert.deepEqual(sent.map((s) => s.text), ["one", "two"]);
		assert.deepEqual(await queued(), []);
	});

	it("drops the queue when the run is stopped, and says how many", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=a");
			await post("/act/qadd", "text=b");
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		const res = await post("/act/stop");
		assert.match(res.json.msg, /丢弃|dropped/);
		assert.deepEqual(await queued(), []);
		assert.deepEqual(sent, [], "stop must not immediately start the next run");
	});

	it("reloads the queue from the file on session_start", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("in memory"));
			// what a /reload (or a resumed session) actually faces: the file is the state
			writeFileSync(join(EINK, "queue.json"), JSON.stringify({
				"test-session": [{ i: 99, text: "from the file", at: Date.now() }],
			}));
			await handlers.session_start({ reason: "new" }, ctx);
			assert.deepEqual((await queued()).map((x) => x.text), ["from the file"]);
		} finally {
			ctx.isIdle = wasIdle;
			await post("/act/qclear");
		}
		const file = JSON.parse(readFileSync(join(EINK, "queue.json"), "utf8"));
		assert.equal(file["test-session"], undefined, "an emptied queue leaves no dead entry");
	});

	it("does not run a resumed session's leftovers by itself", async () => {
		// three messages queued before a crash must not execute a week later
		await post("/act/qclear");
		writeFileSync(join(EINK, "queue.json"), JSON.stringify({
			"test-session": [{ i: 3, text: "left over", at: Date.now() - 5 * 864e5 }],
		}));
		sent = [];
		await handlers.session_start({ reason: "resume" }, ctx);
		await new Promise((r) => setTimeout(r, 200));
		assert.deepEqual(sent, [], "a resume shows the leftovers, it does not run them");
		assert.deepEqual((await queued()).map((x) => x.text), ["left over"]);
		const state = await (await fetch(`http://127.0.0.1:${port}/queue`, {
			headers: { Cookie: `pieink=${TOKEN}` },
		})).json();
		assert.equal(state.armed, false);
		// and a run settling in that session must not flush it either
		await handlers.agent_settled({ aborted: false }, ctx);
		await new Promise((r) => setTimeout(r, 150));
		assert.deepEqual(sent, [], "not even a settle may start a restored queue");

		// 开始投递 is the explicit way out
		assert.equal((await post("/act/qrun")).status, 200);
		await new Promise((r) => setTimeout(r, 150));
		assert.deepEqual(sent.map((s) => s.text), ["left over"]);
		assert.deepEqual(await queued(), []);
	});

	it("keeps delivering across a reload", async () => {
		// the reader was mid-flight: a reload must not strand what they queued
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=" + encodeURIComponent("across"));
		} finally {
			ctx.isIdle = wasIdle;
		}
		sent = [];
		await handlers.session_start({ reason: "reload" }, ctx);
		await new Promise((r) => setTimeout(r, 150));
		assert.deepEqual(sent.map((s) => s.text), ["across"]);
	});

	it("sends an added message right away when the session is idle", async () => {
		await post("/act/qclear");
		sent = [];
		const res = await post("/act/qadd", "text=" + encodeURIComponent("now"));
		// the reply has to match what happens: it is sent, not queued
		assert.equal(res.json.msg, "已发送");
		assert.deepEqual(sent.map((s) => s.text), ["now"]);
		assert.deepEqual(await queued(), []);
	});

	it("refuses an empty message without a 500", async () => {
		const res = await post("/act/qadd", "text=");
		assert.equal(res.status, 400);
		assert.match(res.json.msg, /没有输入内容|Nothing to send/);
	});

	it("reports the queue count in /state", async () => {
		await post("/act/qclear");
		const wasIdle = ctx.isIdle;
		ctx.isIdle = () => false;
		try {
			await post("/act/qadd", "text=x");
		} finally {
			ctx.isIdle = wasIdle;
		}
		const res = await fetch(`http://127.0.0.1:${port}/state`, { headers: { Cookie: `pieink=${TOKEN}` } });
		assert.equal((await res.json()).queued, 1);
		await post("/act/qclear");
	});

	it("refuses /new typed into the box: a new session is a new window", async () => {
		sent = [];
		const created = await post("/act/say", "text=" + encodeURIComponent("/new"));
		assert.equal(created.status, 400);
		assert.match(created.json.msg, /TUI/);
		assert.equal(sent.length, 0);
		const refused = await post("/act/say", "text=" + encodeURIComponent("/settings"));
		assert.equal(refused.status, 400);
		assert.match(refused.json.msg, /TUI/);
	});

	it("reviews when asked", async () => {
		sent = [];
		const res = await post("/act/review");
		assert.equal(res.status, 200);
		assert.equal(sent.length, 1);
	});

	it("reports a missing token instead of crashing", async () => {
		const tokenPath = join(EINK, "token");
		const saved = readFileSync(tokenPath, "utf8");
		rmSync(tokenPath);
		try {
			const res = await fetch(`http://127.0.0.1:${port}/state`, {
				headers: { Cookie: `pieink=${TOKEN}` },
			});
			assert.equal(res.status, 503);
		} finally {
			writeFileSync(tokenPath, saved);
		}
	});

	it("refuses a POST to a path that is not an action", async () => {
		const res = await fetch(`http://127.0.0.1:${port}/nope`, {
			method: "POST",
			headers: { Cookie: `pieink=${TOKEN}`, Accept: "application/json" },
		});
		assert.equal(res.status, 404);
	});
});

describe("port collision", () => {
	let blocker;
	let firstPort;

	before(async () => {
		firstPort = port;                        // the port the suite above used
		const net = await import("node:net");
		blocker = net.createServer();
		await new Promise((resolve) => blocker.listen(firstPort, "0.0.0.0", resolve));
		mod.default(pi);
		await handlers.session_start({}, ctx);
	});

	after(async () => {
		await handlers.session_shutdown({});
		await new Promise((resolve) => blocker.close(resolve));
	});

	it("walks forward instead of dying when its port is taken", () => {
		const reg = JSON.parse(readFileSync(join(EINK, "bridges.json"), "utf8"));
		const now = reg["test-session"].port;
		assert.notEqual(now, firstPort);
		assert.ok(now >= TEST_BASE && now < TEST_BASE + 40, `unexpected bridge port ${now}`);
	});
});

describe("bridge binding", () => {
	// The bridge has no second factor of its own (the OTP gate is in the viewer), so it
	// must not be reachable from the LAN. It used to read EINK_BIND - the viewer's
	// variable, set to 0.0.0.0 by its launchd job - which put every session's bridge on
	// every interface. Asserted in a child process so the parent's env cannot hide it.
	it("is loopback even when the viewer's EINK_BIND says otherwise", async () => {
		const { execFileSync } = await import("node:child_process");
		const file = new URL("../extensions/eink-bridge.ts", import.meta.url).pathname;
		const code = `import(${JSON.stringify(file)}).then(m => process.stdout.write(m.BIND_ADDRESS))`;
		const out = execFileSync(process.execPath,
			["--experimental-strip-types", "-e", code],
			{ env: { HOME: HOME, EINK_BIND: "0.0.0.0", PATH: process.env.PATH }, encoding: "utf8" });
		assert.equal(out.trim(), "127.0.0.1");
	});
});

describe("spawnPiWindow", () => {
	// A new session is a new `pi` in a new terminal window: pi is a full-screen TUI and
	// takes its cwd from the process, not from a flag. The command travels as an
	// osascript argument, so the only string that reaches a shell is our own - and it
	// has to survive any directory name.
	const capture = (dir, app) => {
		const calls = [];
		spawnPiWindow(dir, app, (cmd, argv, _opts, cb) => {
			calls.push({ cmd, argv });
			if (cb) cb(null, "", "");
		});
		return calls[0];
	};

	it("runs pi in the directory, quoted for a shell", () => {
		process.env.PI_SESSION_FILE = "/tmp/parent-session.jsonl";
		const call = capture("/tmp/plain dir");
		delete process.env.PI_SESSION_FILE;
		assert.equal(call.cmd, "osascript");
		// PI_* stripped: a child that inherits PI_SESSION_FILE tries to open the session
		// already running here and exits (the empty window the viewer waited 30s for).
		assert.ok(call.argv.at(-1).includes("-u PI_SESSION_FILE"), call.argv.at(-1));
		assert.ok(call.argv.at(-1).endsWith(" pi"), call.argv.at(-1));
		assert.ok(call.argv.at(-1).includes("exec env -u "), call.argv.at(-1));
		assert.ok(call.argv.join(" ").includes("create window with default profile"));
	});

	it("survives a directory name that would end the quoting", () => {
		const dir = "/tmp/x'; rm -rf ~; '";
		assert.equal(shellQuote(dir), "'/tmp/x'\\''; rm -rf ~; '\\'''");
		process.env.PI_SESSION_FILE = "/tmp/parent-session.jsonl";
		const cmd = capture(dir).argv.at(-1);
		delete process.env.PI_SESSION_FILE;
		assert.ok(cmd.startsWith("cd " + shellQuote(dir) + " && exec env"), cmd);
	});

	it("keeps the directory out of the AppleScript source", () => {
		const call = capture('/tmp/a" & (do shell script "kaboom")');
		assert.ok(!call.argv[1].includes("kaboom"),
			"the path must travel as argv, not as script text");
	});

	it("takes the terminal from the environment or the argument", () => {
		assert.ok(capture("/tmp/x", "Terminal").argv[1].includes('tell application "Terminal"'));
	});
});

describe("mayStartSessionIn", () => {
	it("allows a project root, rejects the rest of the filesystem", async () => {
		const root = mkdtempSync(join(tmpdir(), "eink-root-"));
		const inside = join(root, "some-project");
		mkdirSync(inside);
		assert.equal(mod.mayStartSessionIn(inside, [root]), true);
		assert.equal(mod.mayStartSessionIn(root, [root]), true);
		assert.equal(mod.mayStartSessionIn(tmpdir(), [root]), false);
		assert.equal(mod.mayStartSessionIn(join(root, "missing"), [root]), false);
		// a file is not a directory
		const file = join(root, "a.txt");
		writeFileSync(file, "x");
		assert.equal(mod.mayStartSessionIn(file, [root]), false);
	});
});

describe("loopbackOnly", () => {
	it("keeps only read/stop reachable from the LAN", () => {
		assert.equal(mod.loopbackOnly("stop"), false);
		assert.equal(mod.loopbackOnly("status"), false);
		for (const action of ["say", "approve", "deny", "continue", "review", "execute", "new"]) {
			assert.equal(mod.loopbackOnly(action), true, action);
		}
		// no action at all is not an action: the handler gates on `action &&`
		assert.equal(mod.loopbackOnly(""), false);
	});
});

describe("mayProxy", () => {
	it("trusts loopback and nothing else by default", () => {
		assert.equal(mod.mayProxy("127.0.0.1", []), true);
		assert.equal(mod.mayProxy("192.168.3.9", []), false);
	});

	it("trusts an explicitly listed viewer host", () => {
		// a viewer on another machine proxies with its LAN address, not loopback
		assert.equal(mod.mayProxy("192.168.3.9", ["192.168.3.9"]), true);
		assert.equal(mod.mayProxy("192.168.3.10", ["192.168.3.9"]), false);
	});
});

describe("gate", () => {
	it("refuses a peer outside the allowlist", () => {
		assert.equal(mod.gate("8.8.8.8", "stop"), "不在允许列表");
	});

	it("lets a LAN peer stop and read status, but nothing else", () => {
		assert.equal(mod.gate("192.168.3.9", "stop", "", "192.168.3.45"), null);
		assert.equal(mod.gate("192.168.3.9", "status", "", "192.168.3.45"), null);
		for (const action of ["say", "approve", "deny", "continue", "review", "execute", "new"]) {
			assert.notEqual(mod.gate("192.168.3.9", action, "", "192.168.3.45"), null, action);
		}
	});

	it("treats /state like an action, not like a static page", () => {
		assert.notEqual(mod.gate("192.168.3.9", "", "/state", "192.168.3.45"), null);
		assert.equal(mod.gate("127.0.0.1", "", "/state", "192.168.3.45"), null);
	});

	it("keeps the queue readable only from this machine", () => {
		// it quotes what the reader typed: same rule as /state and free text
		assert.notEqual(mod.gate("192.168.3.9", "", "/queue", "192.168.3.45"), null);
		assert.equal(mod.gate("127.0.0.1", "", "/queue", "192.168.3.45"), null);
	});

	it("trusts a listed viewer host as a proxy", () => {
		const trusted = ["192.168.3.9"];
		assert.equal(mod.gate("192.168.3.9", "say", "", "192.168.3.45", trusted), null);
		assert.notEqual(mod.gate("192.168.3.10", "say", "", "192.168.3.45", trusted), null);
	});
});

describe("ipAllowed", () => {
	after(() => rmSync(HOME, { recursive: true, force: true }));

	it("always allows loopback", () => {
		assert.equal(mod.ipAllowed("127.0.0.1"), true);
		assert.equal(mod.ipAllowed("::1"), true);
	});

	it("honours CIDR entries from allow_ips, which the old env-only gate could not", () => {
		assert.equal(mod.ipAllowed("192.168.3.25"), true);
		assert.equal(mod.ipAllowed("192.168.139.3"), true);
		assert.equal(mod.ipAllowed("8.8.8.8"), false);
	});

	it("strips the IPv4-mapped prefix Node reports on dual-stack sockets", () => {
		assert.equal(mod.ipAllowed("::ffff:192.168.3.25"), true);
	});

	it("allows the host's own /24 by default, like the viewer", () => {
		// the two sides disagreeing here is what makes the page work while every
		// button returns 403, so the default is pinned on both
		assert.equal(mod.ipAllowed("10.1.2.3", "10.1.2.99"), true);
		assert.equal(mod.ipAllowed("10.2.2.3", "10.1.2.99"), false);
	});

	it("can be turned off with EINK_ALLOW_SAME_SUBNET=0", () => {
		process.env.EINK_ALLOW_SAME_SUBNET = "0";
		try {
			assert.equal(mod.ipAllowed("10.1.2.3", "10.1.2.99"), false);
		} finally {
			delete process.env.EINK_ALLOW_SAME_SUBNET;
		}
	});
});

describe("bridge registry ownership", () => {
	// /reload replaces the extension inside the same process, so the outgoing instance
	// shuts down with the same pid the incoming one is publishing under. Deleting by pid
	// therefore wiped the fresh entry, and the reader saw "this session is not running"
	// on a session that was answering.
	before(async () => {
		await load();
		mod.default(pi);
		await handlers.session_start({}, ctx);
	});

	it("leaves an entry that a newer instance published", async () => {
		const file = join(EINK, "bridges.json");
		const reg = JSON.parse(readFileSync(file, "utf8"));
		reg["test-session"] = { ...reg["test-session"], instance: "a-newer-instance" };
		writeFileSync(file, JSON.stringify(reg));
		await handlers.session_shutdown({});
		const after = JSON.parse(readFileSync(file, "utf8"));
		assert.equal(after["test-session"]?.instance, "a-newer-instance");
	});

	it("still removes its own entry", async () => {
		await handlers.session_start({}, ctx);
		const file = join(EINK, "bridges.json");
		const reg = JSON.parse(readFileSync(file, "utf8"));
		const mine = reg["test-session"]?.instance;
		assert.ok(mine && mine !== "a-newer-instance", "expected a fresh instance token");
		await handlers.session_shutdown({});
		const after = JSON.parse(readFileSync(file, "utf8"));
		assert.equal(after["test-session"], undefined);
	});
});
