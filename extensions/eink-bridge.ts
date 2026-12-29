/**
 * E-ink action bridge.
 *
 * Serves a tiny HTTP endpoint that lets an e-ink Kindle on the same LAN push
 * whitelisted actions into a running session (not a new process).
 *
 * Each pi session owns its own port (base 8010, offset by a hash of the session
 * id, escalating on collision) and registers itself in ~/.pi/eink/bridges.json,
 * so the viewer can list every running session and drive each one separately.
 * bridge.json keeps the single most recent entry for callers that only need to
 * know "is any bridge alive" (safety-gate's approval handshake).
 *
 * Only fixed actions exist, plus `/act/say` — free text into this session, and
 * only accepted from loopback so the Kindle reaches it through the viewer's proxy
 * instead of posting to the LAN-exposed bridge port directly. The agent has bash
 * access, so a free-text endpoint reachable from the LAN would be remote code
 * execution.
 *
 * Auth: HttpOnly cookie `pieink`, seeded once via ?k=<token>, where the token
 * lives in ~/.pi/eink/token. Peers are gated by ~/.pi/eink/allow_ips (IP or
 * CIDR, loopback always allowed), the same file the viewer reads.
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { BlockList, isIPv4, isIPv6 } from "node:net";
import { appendFileSync, mkdirSync, readFileSync, realpathSync, renameSync, statSync, writeFileSync, unlinkSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { homedir } from "node:os";
import { execFile } from "node:child_process";
import { join, resolve, sep } from "node:path";

const REGISTRY_FILE = join(homedir(), ".pi/eink/bridges.json");
const BASE_PORT = 8010;
const PORT_SPAN = 21;
const PORT = Number(process.env.EINK_BRIDGE_PORT ?? 0);
// 0.0.0.0 exposes the bridge on every interface (VPN, docker bridges). Same name
// and meaning as the viewer's variable; tests bind loopback with it.
// Loopback by default, and a *separate* variable from the viewer's binding.
// It used to read EINK_BIND, which the viewer's launchd job sets to 0.0.0.0 - so every
// session's bridge ended up listening on the LAN, reachable directly and without the
// viewer's OTP layer (the viewer proxies to it, nothing else needs to).
export const BIND_ADDRESS = process.env.EINK_BRIDGE_BIND ?? "127.0.0.1";
const BIND = BIND_ADDRESS;
const VIEWER_PORT = Number(process.env.EINK_PORT ?? 8000);
// Bump when the /state contract changes in a way clients must detect (protocol 2:
// uiPrompt, suggest paging metadata, features list). Older bridges omit both fields.
export const BRIDGE_PROTOCOL = 2;
const BRIDGE_FEATURES = ["reload", "suggestPaging", "uiPrompt", "uiAnswer", "uiAnswerLive", "forkAt", "spawn", "image", "multiImage", "queue", "phase", "steer", "trust", "title", "runStartedAt"];
const TOKEN_FILE = join(homedir(), ".pi/eink/token");
const COOKIE = "pieink";
// The viewer shows "the newest session file", but actions land in whichever pi
// process owns this port. Publishing the owner here lets the viewer follow it so
// the page and the buttons can never point at different sessions.
const STATE_FILE = join(homedir(), ".pi/eink/bridge.json");
// handshake with safety-gate: it parks a risky command here and waits for an answer
const PENDING_FILE = join(homedir(), ".pi/eink/pending.json");
const ANSWER_FILE = join(homedir(), ".pi/eink/answer.json");
// Messages the box queued while this session is busy.
//
// pi's own queue cannot be read or edited from an extension - ExtensionContext has
// `hasPendingMessages(): boolean` and nothing else; the steering/follow-up arrays and
// `clearQueue()` live on AgentSession and are only bound to RPC/JSON clients, and the
// `queue_update` event goes to those clients too. So the list, the delete/edit/reorder
// controls and the counter the page shows are backed by THIS queue instead: everything
// the e-ink box sends while the agent is busy lands here, and one message is delivered
// per settled run. The trade-off is stated in README: a message typed on the computer
// during a run is in pi's queue, which the box can neither see nor change.
const QUEUE_FILE = join(homedir(), ".pi/eink/queue.json");
const QUEUE_MAX = 20;
// A queue nobody came back for is dropped after a week: long enough to survive a
// weekend, short enough that the file does not grow one key per session for ever.
const QUEUE_KEEP_MS = 7 * 24 * 3600_000;
// Where a new session may be started from the page. Not a security boundary (a `full`
// credential can already drive a shell through the agent) - it stops a mistyped or
// hand-edited `dir` from putting pi in `/` or in a home directory with 10k files.
// Directories that already run pi are allowed too: the page offers them.
const PROJECT_ROOTS = (process.env.EINK_PROJECT_ROOTS || join(homedir(), "Documents", "Program"))
	.split(":")
	.map((s) => s.trim())
	.filter(Boolean);
// Why a session stopped being the bridge owner; the TUI has no room to say it.
const BRIDGE_LOG = join(homedir(), ".pi/eink/bridge.log");
// Session control (new session, reload, compact, quit) is only reachable through
// ExtensionCommandContext, i.e. a command handler. Commands are namespaced
// "eink:" so they do not collide with the TUI built-ins of the same function.
const BRIDGE_COMMANDS: Record<string, string> = {
	reload: "eink:reload",
	compact: "eink:compact",
	quit: "eink:quit",
	exit: "eink:quit",
};

/** `/reload` → `/eink:reload`. Shared by the immediate send, the queue page and the
 *  queue's delivery, so a slash command runs as a command wherever it is typed: it
 *  used to be enqueued verbatim while the agent was busy and then handed to the model
 *  as chat text ("/reload"), which did nothing at all. */
const slashMapped = (text: string): string => {
	const cmd = text.match(/^\/([a-z][a-z-]*)(?:\s+([\s\S]*))?$/i);
	if (!cmd) return text;
	const mapped = BRIDGE_COMMANDS[cmd[1].toLowerCase()];
	const rest = (cmd[2] ?? "").trim();
	return mapped ? "/" + mapped + (rest ? " " + rest : "") : text;
};

/** The models this session may switch to: the scoped list when one is configured
 *  (that is what /scoped-models shows), otherwise everything with working credentials. */
const modelLabel = (m: { provider?: string; id?: string }): string =>
	`${m.provider ?? "?"}/${m.id ?? "?"}`;

const availableModels = (ctx: any): any[] => {
	try {
		const scoped = ctx?.scopedModels as { model: any }[] | undefined;
		if (scoped && scoped.length) return scoped.map((s) => s.model);
		return ctx?.modelRegistry?.getAvailable?.() ?? [];
	} catch {
		return [];
	}
};

/** `1` (position in the list), `provider/id`, `id`, or an unambiguous id fragment. */
const pickModel = (list: any[], arg: string): any => {
	if (/^\d+$/.test(arg)) return list[Number(arg) - 1];
	const lower = arg.toLowerCase();
	const exact = list.find((m) => modelLabel(m) === arg || m.id === arg);
	if (exact) return exact;
	const hits = list.filter((m) => String(m.id ?? "").toLowerCase().includes(lower));
	return hits.length === 1 ? hits[0] : undefined;
};

/** `1. deepseek-flash  2. deepseek-v4-pro … +24 more` — nothing is silently hidden. */
const modelListText = (list: any[], lang: Lang, cap = 8): string => {
	const shown = list.slice(0, cap).map((m, i) => `${i + 1}. ${m.id}`).join("  ");
	return list.length > cap ? shown + tt(lang, "model_more", list.length - cap) : shown;
};

// Built-in commands handled inside the TUI; an extension can never invoke them.
const TUI_ONLY_COMMANDS = new Set([
	"settings", "tree", "scoped-models", "export", "import",
	"share", "bug", "copy", "name", "session", "changelog", "hotkeys", "fork",
	"clone", "trust", "login", "logout", "resume",
	// no in-process implementation any more: a new session is a new window, and a
	// spawned process is not something an extension command can do
	"new",
]);

// pi's thinking levels, in rising order (see pi-agent-core ThinkingLevel). `/thinking`
// is TUI-only, but the extension API exposes pi.getThinkingLevel/setThinkingLevel, so
// the bridge answers `/thinking [level]` itself instead of refusing it.
const THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

const MAX_LISTEN_ATTEMPTS = 4;
// Binding the live bridge's port only works on the first try in practice; the
// retries exist for the old socket the previous runtime closed asynchronously.
// A pid in bridge.json proves nothing if the entry is ancient: pids get reused.
const STATE_MAX_AGE_MS = 5 * 60_000;
// Kindle Voyage's browser reports "Kindle Build/4.0-rc2". Spoofable, so it only
// sits in front of the token check as a speed bump.
const DEFAULT_UA = "Kindle Build/";
const UA_FILE = join(homedir(), ".pi/eink/uas");
const ALLOW_FILE = join(homedir(), ".pi/eink/allow_ips");

/** Same precedence as the viewer: the file wins, then the env list. */
function allowEntries(): string[] {
	try {
		const items = readFileSync(ALLOW_FILE, "utf8")
			.split("\n")
			.map((line) => line.replace(/#.*$/, "").trim())
			.filter(Boolean);
		if (items.length > 0) return items;
	} catch {
		// fall through to the env list
	}
	return (process.env.EINK_ALLOW_IPS ?? "")
		.split(",")
		.map((s) => s.trim())
		.filter(Boolean);
}

function familyOf(ip: string): "ipv4" | "ipv6" | null {
	if (isIPv4(ip)) return "ipv4";
	if (isIPv6(ip)) return "ipv6";
	return null;
}

function sameV4Slash24(a: string, b: string): boolean {
	const pa = a.split(".");
	const pb = b.split(".");
	return pa.length === 4 && pb.length === 4 && pa[0] === pb[0] && pa[1] === pb[1] && pa[2] === pb[2];
}

/**
 * Mirrors viewer/server.py:ip_allowed() so the page and the buttons agree on who
 * may talk to us. Exported for tests; pi only uses the default export.
 */
export function ipAllowed(rawIp: string, localIp = ""): boolean {
	const ip = rawIp.startsWith("::ffff:") ? rawIp.slice(7) : rawIp;
	if (isLoopback(ip)) return true;
	const family = familyOf(ip);
	if (!family) return false;

	const block = new BlockList();
	for (const entry of allowEntries()) {
		const [addr, bits] = entry.split("/");
		const entryFamily = familyOf(addr ?? "");
		if (!entryFamily) continue;
		try {
			if (bits === undefined) block.addAddress(addr, entryFamily);
			else block.addSubnet(addr, Number(bits), entryFamily);
		} catch {
			// a malformed line must not take the whole gate down
		}
	}
	if (block.check(ip, family)) return true;

	// Opt-in convenience: any peer in the host's own /24. Off unless asked for.
	return (
		process.env.EINK_ALLOW_SAME_SUBNET !== "0" &&
		family === "ipv4" &&
		localIp !== "" &&
		sameV4Slash24(ip, localIp)
	);
}

/** Existing directory, inside a project root or already running pi.
 *  Exported for tests, like the other gates in this file. */
/** Single-quote for /bin/sh. A directory name is filesystem input: `x'; rm -rf ~; '`
 *  is a legal name, and this string is typed into a shell by iTerm. */
export function shellQuote(s: string): string {
	return "'" + s.replace(/'/g, `'\\''`) + "'";
}

/** Open a new terminal window at `dir` and run pi there.
 *
 * This is the only way to get a session without disturbing the current one: pi is a
 * full-screen TUI, its `--print`/`--mode` flags do not start an interactive session,
 * and its cwd comes from the process, not a flag. So: a fresh `pi` in a fresh shell.
 *
 * The command travels as an osascript *argument* (`on run argv`), not inside the
 * AppleScript source: one less quoting layer over an attacker-adjacent string.
 */
export const spawnRunner: { run: typeof execFile } = { run: execFile };

export function spawnPiWindow(dir: string, app = process.env.EINK_TERMINAL || "iTerm",
	run: typeof execFile = spawnRunner.run, args: string[] = []): void {
	const script = [
		"on run argv",
		"\tset cmd to item 1 of argv",
		'\ttell application "' + app.replace(/"/g, "") + '"',
		"\t\tactivate",
		"\t\tset w to (create window with default profile)",
		"\t\ttell current session of w to write text cmd",
		"\tend tell",
		"end run",
	].join("\n");
	// Strip inherited PI_* variables. A spawned shell inherits this process's environment,
	// and PI_SESSION_FILE points at the session that is already open here: a fresh pi
	// started with it attaches to that file (or gives up on it) and exits immediately -
	// the new window opened and closed, and the viewer waited 30s for a session that
	// never appeared.
	const strip = Object.keys(process.env)
		.filter((k) => k.startsWith("PI_"))
		.map((k) => " -u " + k)
		.join("");
	const command = "cd " + shellQuote(dir) + " && exec env" + strip + " pi"
		+ args.map((a) => " " + shellQuote(a)).join("");
	run("osascript", ["-e", script, "--", command], (err, _out, errOut) => {
		if (!err) return;
		const why = (errOut || err.message).trim();
		console.error("[eink] could not open a window in " + app + ":", why);
		logBridge("spawn osascript failed app=" + app + " dir=" + dir + " err=" + why);
		// Some host terminals/IDEs do not have the macOS Automation grant needed to
		// drive iTerm via AppleScript. LaunchServices (`open`) does not need that
		// permission, so a small executable `.command` file run in Terminal is a
		// reliable fallback that still opens pi in a brand-new process/window.
		try {
			const dirPath = join(homedir(), ".pi", "eink");
			mkdirSync(dirPath, { recursive: true });
			const file = join(dirPath, `spawn-${process.pid}-${Date.now()}.command`);
			const script = "#!/bin/sh\nexport PATH=" + shellQuote(process.env.PATH || "")
				+ "\n" + command + "\n";
			writeFileSync(file, script, { mode: 0o700 });
			execFile("open", ["-a", "Terminal", file], (openErr) => {
				if (openErr) {
					console.error("[eink] fallback Terminal spawn failed:", openErr.message);
					logBridge("spawn fallback failed dir=" + dir + " err=" + openErr.message);
				}
				setTimeout(() => {
					try { unlinkSync(file); } catch { /* already gone */ }
				}, 60_000).unref?.();
			});
		} catch (fallbackErr) {
			console.error("[eink] fallback spawn setup failed:", (fallbackErr as Error).message);
		}
	});
}

/** A session file, if `file` really is one: the page may only resume what pi itself wrote.
 *
 *  The path arrives in a request body, so it is resolved and then checked against the
 *  session directory - `../../etc/passwd` and symlinks out of it are simply not sessions.
 */
export function sessionFileFor(file: string, root = join(homedir(), ".pi", "agent", "sessions")): string {
	let resolved: string;
	try {
		resolved = realpathSync(file);
	} catch {
		return "";
	}
	let allowed: string;
	try {
		allowed = realpathSync(root);
	} catch {
		return "";
	}
	if (!resolved.startsWith(allowed + sep) || !resolved.endsWith(".jsonl")) return "";
	try {
		if (!statSync(resolved).isFile()) return "";
	} catch {
		return "";
	}
	return resolved;
}

/** cwd from the session header: the window must open where that conversation lived. */
export function sessionCwdOf(file: string): string {
	try {
		const first = readFileSync(file, "utf8").split("\n", 1)[0];
		const row = JSON.parse(first) as { type?: string; cwd?: string };
		if (row?.type !== "session" || typeof row.cwd !== "string") return "";
		return row.cwd;
	} catch {
		return "";
	}
}

export function mayStartSessionIn(dir: string, roots: string[] = [], known: string[] = []): boolean {
	let resolved: string;
	try {
		if (!statSync(dir).isDirectory()) return false;
		resolved = resolve(dir);
	} catch {
		return false;
	}
	if (known.some((k) => k && resolve(k) === resolved)) return true;
	return roots.some((root) => {
		const base = resolve(root);
		return resolved === base || resolved.startsWith(base.endsWith(sep) ? base : base + sep);
	});
}

function uaAllowList(): string[] {
	try {
		const items = readFileSync(UA_FILE, "utf8")
			.split("\n")
			.map((line) => line.replace(/#.*$/, "").trim().toLowerCase())
			.filter(Boolean);
		if (items.length > 0) return items;
	} catch {
		// fall through to the env default
	}
	return (process.env.EINK_ALLOW_UA ?? DEFAULT_UA)
		.split(",")
		.map((s) => s.trim().toLowerCase())
		.filter(Boolean);
}

function logBridge(message: string): void {
	try {
		appendFileSync(BRIDGE_LOG, `${new Date().toISOString()}\tpid=${process.pid}\t${message}\n`);
	} catch {
		// logging must never break the bridge
	}
}

function pidAlive(pid: number): boolean {
	try {
		process.kill(pid, 0);
		return true;
	} catch (err) {
		return (err as NodeJS.ErrnoException).code === "EPERM";
	}
}

/** Actions a non-loopback peer may run on the bridge port directly.
 *  Everything else - free text, approvals, prompts - is loopback-only: the viewer
 *  proxies from 127.0.0.1, so the Kindle keeps working while a LAN client cannot
 *  drive the agent even if it holds the token. Exported for tests. */
export function loopbackOnly(action: string): boolean {
	return action !== "" && action !== "stop" && action !== "status";
}

// A viewer running on another host proxies with its own LAN address, not loopback,
// so those actions would be refused there. EINK_VIEWER_IPS names that host; empty
// (the default) keeps this machine as the only trusted proxy.
const VIEWER_IPS = (process.env.EINK_VIEWER_IPS ?? "")
	.split(",")
	.map((s) => s.trim())
	.filter(Boolean);

/** True when this peer may run loopback-only actions. Exported for tests. */
export function mayProxy(ip: string, trusted: string[] = VIEWER_IPS): boolean {
	return isLoopback(ip) || trusted.includes(ip);
}

/** null = allowed; otherwise the reason to refuse. Kept as one function so the
 *  handler has a single call site and the rules themselves can be tested. */
export function gate(ip: string, action: string, path = "", localIp = "",
	trusted: string[] = VIEWER_IPS, lang: Lang = "zh"): string | null {
	// localIp matters: the same-subnet rule needs the address this socket answered on
	if (!ipAllowed(ip, localIp)) return tt(lang, "gate_ip");
	// /state exposes the same model/context/idle the status action returns
	if (!mayProxy(ip, trusted) && ((action !== "" && loopbackOnly(action))
		|| path === "/state" || path === "/queue" || path === "/suggest" || path === "/bglog")) {
		return tt(lang, "gate_loopback");
	}
	return null;
}

function isLoopback(ip: string): boolean {
	return ip.startsWith("127.") || ip === "::1" || ip === "localhost";
}

function token(): string {
	try {
		return readFileSync(TOKEN_FILE, "utf8").trim();
	} catch {
		return "";
	}
}

function clientIp(req: IncomingMessage): string {
	const ip = req.socket.remoteAddress ?? "";
	return ip.startsWith("::ffff:") ? ip.slice(7) : ip;
}

const HOST_OK = /^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$/;

function escAttr(value: string): string {
	return value
		.replace(/&/g, "&amp;")
		.replace(/</g, "&lt;")
		.replace(/>/g, "&gt;")
		.replace(/"/g, "&quot;");
}

function cookies(req: IncomingMessage): Record<string, string> {
	const out: Record<string, string> = {};
	for (const part of (req.headers.cookie ?? "").split(";")) {
		const i = part.indexOf("=");
		if (i > 0) out[part.slice(0, i).trim()] = part.slice(i + 1).trim();
	}
	return out;
}

function html(title: string, body: string): string {
	return [
		"<!DOCTYPE html><html><head>",
		'<meta name="viewport" content="width=device-width, initial-scale=1">',
		"<title>", title, "</title>",
		"<style>",
		"body{font-family:-apple-system,Helvetica,sans-serif;font-size:26px;line-height:1.4;",
		"background:#fff;color:#000;padding:24px}",
		"a{color:#000}",
		"</style></head><body>",
		body,
		"</body></html>",
	].join("");
}

type Action = "stop" | "continue" | "review" | "execute" | "status";

const PROMPTS: Record<Exclude<Action, "stop" | "status">, string> = {
	continue: "继续",
	review: "对以上优化和修复做一个审查",
	execute: "根据建议执行",
};

type Lang = "zh" | "en";

// Strings the bridge hands back to the reader. The prompts sent to the agent
// (PROMPTS) stay Chinese on purpose: those are instructions to the model, not UI.
const TEXT: Record<string, [string, string]> = {
	gate_ip: ["不在允许列表", "not in the allow list"],
	gate_loopback: ["该动作只接受本机转发（通过 eink 页面操作）", "loopback only: drive it from the e-ink page"],
	queued_n: ["已排队（第 %s 条）", "Queued (#%s)"],
	queue_full: ["排队最多 %s 条", "The queue holds at most %s"],
	queue_started: ["已开始投递（一条一轮）", "Delivery started (one per run)"],
	title_set: ["已重命名为 %s", "Renamed to %s"],
	title_cleared: ["已清除自定义标题", "Custom title cleared"],
	title_unsupported: ["当前 pi 版本不支持重命名", "This pi build cannot rename sessions"],
	queue_cleared: ["已清空排队（%s 条）", "Cleared %s queued"],
	queue_deleted: ["已删除第 %s 条", "Removed #%s"],
	queue_edited: ["已修改第 %s 条", "Updated #%s"],
	queue_moved: ["已移动", "Moved"],
	queue_missing: ["没有这条排队消息", "No such queued message"],
	queue_dropped: ["（丢弃排队 %s 条）", " (dropped %s queued)"],
	sent_run: ["已发送（立即执行）", "Sent (running now)"],
	sent_steer: ["已插入当前运行（立即执行）", "Sent into the current run"],
	sent: ["已发送", "Sent"],
	already_answered: ["该确认已处理，无需再点", "Already answered"],
	fork_ok: ["已在新分叉打开", "Forked"],
	fork_bad: ["缺少要分叉的消息", "Missing entry to fork"],
	fork_busy: ["会话正忙或已有分叉在进行", "Session is busy or a fork is already in flight"],
	fork_timeout: ["分叉超时", "Fork timed out"],
	fork_cancelled: ["分叉已取消", "Fork cancelled"],
	ui_answer_ok: ["已回复", "Answered"],
	ui_answer_gone: ["该对话框已不在等待回复", "This dialog is no longer waiting"],
	ui_answer_bad: ["回复内容不匹配：%s", "Invalid answer: %s"],
	other_session: ["该确认属于另一个会话（pid %s）", "That approval belongs to another session (pid %s)"],
	allowed: ["已允许", "Allowed"],
	denied: ["已拒绝", "Denied"],
	aborted: ["已中止当前运行", "Stopped the current run"],
	nothing_running: ["当前没有运行", "Nothing is running"],
	empty_input: ["没有输入内容", "Nothing to send"],
	new_spawning: ["正在新窗口里开会话：%s", "Opening a new window in %s"],
	resume_spawning: ["正在新窗口里接着这个会话", "Picking this session up in a new window"],
	resume_no_file: ["不是会话文件", "not a session file"],
	resume_no_dir: ["会话头里没有目录", "the session header has no cwd"],
	new_no_dir: ["没有指定目录", "No directory given"],
	new_dir_refused: ["不能在这个目录开会话：%s（要项目根目录下、或已经跑着 pi 的目录）",
		"Cannot start a session there: %s (must be under a project root or already running pi)"],
	reloading: ["正在重载扩展与配置", "Reloading extensions and config"],
	compacting: ["开始压缩上下文", "Compacting the context"],
	quitting: ["正在退出该 pi 会话", "Quitting this pi session"],
	tui_only: ["该命令只能在电脑的 TUI 里执行（Kindle 上可用：/new /reload /compact /quit /skill:xxx）",
		"That only works in the desktop TUI (on the Kindle: /new /reload /compact /quit /skill:xxx)"],
	busy_slash: ["现在正忙：%s 要等这一轮结束（也可以先点「停下」）",
		"Busy: %s waits for the current run (press Stop first if you need it now)"],
	dedupe: ["%s 秒内重复点击，已忽略", "Ignored: tapped again within %s s"],
	failed: ["失败：%s", "Failed: %s"],
	unknown_action: ["未知动作", "Unknown action"],
	refused: ["拒绝", "Refused"],
	missing_token: ["缺少 token", "Missing token"],
	unauthorized: ["未授权", "Unauthorized"],
	bad_host: ["错误", "Error"],
	method: ["方法错误", "Method not allowed"],
	post_only: ["只接受 POST", "POST only"],
	done: ["完成", "Done"],
	back: ["返回", "Back"],
	status_title: ["状态", "Status"],
	status_idle: ["空闲", "idle"],
	status_busy: ["运行中", "running"],
	status_queue: ["排队", "Queued"],
	status_yes: ["有", "yes"],
	status_no: ["无", "no"],
	status_model: ["模型", "Model"],
	status_thinking: ["思考", "Thinking"],
	unknown: ["未知", "unknown"],
	model_now: ["当前模型 %s", "Current model %s"],
	model_list: ["当前模型 %s ；可用：%s（用 /model <序号|id> 切换）",
		"Current model %s ; available: %s (use /model <n|id> to switch)"],
	model_none: ["当前模型 %s；没有可用模型（API key 没配？）",
		"Current model %s; no models available (no API key?)"],
	model_set: ["已切换到 %s", "Switched to %s"],
	model_noauth: ["没有 %s 的凭据，没切换", "No credentials for %s - not switched"],
	model_missing: ["没有这个模型：%s（发 /model 看列表）", "No such model: %s (send /model for the list)"],
	model_more: [" …+%s 个（/model <provider> 看该家全部）", " ...+%s more (/model <provider> to list them)"],
	model_provider: ["%s 的模型（%s 个）：%s", "%s models (%s): %s"],
	thinking_now: ["当前思考强度 %s（可选：%s）", "Current thinking %s (options: %s)"],
	thinking_set: ["思考强度已切为 %s", "Thinking level set to %s"],
	thinking_clamped: ["思考强度已切为 %s（%s 不被当前模型支持，已限制）",
		"Thinking level set to %s (%s unsupported by this model, clamped)"],
	thinking_bad: ["不支持的思考强度：%s（可选：%s）", "Unsupported thinking level: %s (options: %s)"],
	// Desc of the slash candidates, and the two facts the /model argument list has to
	// say out loud: which one is in use, and that the list was cut.
	suggest_model: ["切换模型（再点一次列表里的那个）", "Switch model (tap the one in the list)"],
	suggest_reload: ["重载扩展/技能/提示/主题", "Reload extensions, skills, prompts, themes"],
	suggest_compact: ["压缩会话上下文", "Compact the session context"],
	suggest_quit: ["退出这个 pi 会话", "Quit this pi session"],
	suggest_current: ["当前", "current"],
	suggest_more: ["…还有 %s 个（直接发 /model 看全部）", "...%s more (send /model for all)"],
	photo_bad: ["图片格式不支持（只收 jpeg/png/webp/gif）", "Unsupported image (jpeg/png/webp/gif only)"],
	photo_big: ["图片太大（压缩后仍超过上限）", "Image too large (still over the limit)"],
	photo_limit: ["最多上传 4 张图片", "Up to 4 images"],
	photo_default: ["请看这张图片", "Please look at this image"],
	ask_answered: ["已提交选择", "Answer submitted"],
	ask_cancelled: ["已取消提问", "Question declined"],
	ask_gone: ["这个问题已经关闭", "That question is already closed"],
	ask_bad: ["答案无效：%s", "Invalid answer: %s"],
	ask_unavailable: ["当前 pi 没有回答事件总线（ask-user-question 未加载或版本过旧）",
		"pi has no answer event bus (ask-user-question missing or too old)"],
	ask_unsupported: ["这个提问由宿主的原生对话框接管，手机端无法回答（请在电脑/RPC 宿主界面回答）",
		"This questionnaire runs in the host's own dialogs; answer it in the host UI"],
	bg_killed: ["已停止后台任务：%s", "Stopped background task: %s"],
	bg_kill_fail: ["停止失败", "Kill failed"],
	bg_logs_fail: ["读不到任务日志", "Could not read task log"],
	bg_bad_id: ["缺少任务 id", "Missing task id"],
	too_big: ["内容太长", "Payload too large"],
	steered: ["已插话，将在当前回合结束后送达", "Steered — delivered after the current turn"],
	bad_deliver: ["deliverAs 参数无效", "Invalid deliverAs"],
};

/** The slash commands this bridge can actually perform, in the order the page offers
 *  them. `arg` = takes a trailing argument, so the tap leaves a space for it.
 *  The TUI's own built-ins are deliberately absent: offering a candidate that only
 *  answers 400 is worse than offering none. */
const COMMAND_SUGGESTIONS: { name: string; desc: string; arg: boolean }[] = [
	{ name: "model", desc: "suggest_model", arg: true },
	{ name: "reload", desc: "suggest_reload", arg: false },
	{ name: "compact", desc: "suggest_compact", arg: true },
	{ name: "quit", desc: "suggest_quit", arg: false },
];

function tt(lang: Lang, key: string, ...args: (string | number)[]): string {
	const pair = TEXT[key];
	let out = pair ? (lang === "en" ? pair[1] : pair[0]) : key;
	for (const a of args) out = out.replace("%s", String(a));
	return out;
}

type QueuedImage = { data: string; mimeType: string };
type QueuedItem = { i: number; text: string; at: number; images?: QueuedImage[] };
const IMAGE_MIMES = new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]);
// base64 characters only: the phone canvas re-encodes to JPEG and sends base64; anything
// else (data URL, html, path) is refused instead of being passed into a user message.
const MAX_IMAGE_B64 = 1_300_000;
const MAX_IMAGES = 4;
const SAY_BODY_MAX = 7_000_000;

/** Canonical base64 only: 4-char blocks, padding only at the end, and the decoded
 *  bytes must re-encode to exactly the same string. A regex alone lets "A===" or a
 *  truncated body through, which then fails inside the model call instead of here. */
function validBase64(raw: string): boolean {
	if (raw.length === 0 || raw.length % 4 !== 0) return false;
	if (!/^[A-Za-z0-9+/]+={0,2}$/.test(raw)) return false;
	try {
		const buf = Buffer.from(raw, "base64");
		return buf.length > 0 && buf.toString("base64") === raw;
	} catch {
		return false;
	}
}

function parseImageField(data: unknown, mime: unknown): { image?: QueuedImage; error?: string } {
	const raw = typeof data === "string" ? data : "";
	if (!raw) return {};
	const mimeType = String(mime ?? "").trim().toLowerCase();
	if (!IMAGE_MIMES.has(mimeType)) return { error: "photo_bad" };
	if (raw.length > MAX_IMAGE_B64 || !validBase64(raw)) return { error: "photo_bad" };
	return { image: { data: raw, mimeType } };
}

/** Parse repeated `image`/`mime` form fields into one ordered image list. */
function parseImageFields(fields: URLSearchParams): { images: QueuedImage[]; error?: string } {
	const raws = fields.getAll("image");
	const mimes = fields.getAll("mime");
	if (raws.length > MAX_IMAGES) return { images: [], error: "photo_limit" };
	const images: QueuedImage[] = [];
	for (let i = 0; i < raws.length; i += 1) {
		const raw = raws[i] ?? "";
		if (!raw) continue;
		const parsed = parseImageField(raw, mimes[i] ?? mimes[0] ?? "");
		if (parsed.error) return { images: [], error: parsed.error };
		if (parsed.image) images.push(parsed.image);
	}
	return { images };
}

function imagesFromStored(rawImages: unknown, legacyRaw?: unknown): QueuedImage[] {
	const out: QueuedImage[] = [];
	const push = (raw: unknown) => {
		if (!raw || typeof raw !== "object") return;
		const rec = raw as { data?: unknown; mimeType?: unknown };
		const parsed = parseImageField(rec.data, rec.mimeType);
		if (parsed.image) out.push(parsed.image);
	};
	if (Array.isArray(rawImages)) {
		for (const item of rawImages.slice(0, MAX_IMAGES)) push(item);
	}
	if (out.length === 0 && legacyRaw) push(legacyRaw);
	return out.slice(0, MAX_IMAGES);
}

type AskOption = { label: string; description: string; hasPreview: boolean };
type AskQuestion = { question: string; header: string; multiSelect: boolean; options: AskOption[] };

/** The `rpiv:ask-user:prompt` payload, reduced to what the page needs. Option previews
 *  are not shipped by the event (`hasPreview` only), so the phone shows label + description. */
function clipAsk(value: unknown, max: number): string {
	const s = String(value ?? "").trim();
	return s.length > max ? s.slice(0, max) + "\u2026" : s;
}

function normalizeAskQuestions(raw: unknown): AskQuestion[] {
	if (!Array.isArray(raw)) return [];
	const out: AskQuestion[] = [];
	// Question/description carry no maxLength in the ask-user-question tool schema, so
	// clamp here: this payload rides /state on every 1–3 s poll and the card HTML.
	for (const q of raw.slice(0, 8)) {
		if (!q || typeof q !== "object") continue;
		const rec = q as Record<string, unknown>;
		const optionsRaw = Array.isArray(rec.options) ? rec.options : [];
		const options: AskOption[] = [];
		for (const o of optionsRaw.slice(0, 12)) {
			if (!o || typeof o !== "object") continue;
			const or = o as Record<string, unknown>;
			const label = clipAsk(or.label, 160);
			if (!label) continue;
			options.push({
				label,
				description: clipAsk(or.description, 800),
				hasPreview: or.hasPreview === true,
			});
		}
		const question = clipAsk(rec.question, 2000);
		if (!question || options.length === 0) continue;
		out.push({
			question,
			header: clipAsk(rec.header, 120),
			multiSelect: rec.multiSelect === true,
			options,
		});
	}
	return out;
}

/** User-message content for optional images: pi accepts the content-array form
 *  ([{type:"text"},{type:"image",data,mimeType}, ...]) and a plain string otherwise. */
function contentFor(text: string, images: QueuedImage[] = []): any {
	if (images.length === 0) return text;
	const parts: any[] = [];
	if (text) parts.push({ type: "text", text });
	for (const image of images) {
		parts.push({ type: "image", data: image.data, mimeType: image.mimeType });
	}
	return parts;
}

/** Current in-flight assistant text blocks (message_update partial content).
 *  Only ordinary `text` blocks are streamed: the App shows a fixed placeholder
 *  when there is no text yet and never displays thinking content. `kind` still
 *  reports `thinking` so the viewer/App can label the phase without leaking the
 *  thinking body. */
function assistantTextInfo(message: unknown): { text: string; kind: string } {
	const rec = (message && typeof message === "object" ? message : null) as { content?: unknown } | null;
	if (!rec) return { text: "", kind: "" };
	const content = rec.content;
	if (typeof content === "string") {
		return { text: content.slice(-12000), kind: content.trim() ? "text" : "" };
	}
	if (!Array.isArray(content)) return { text: "", kind: "" };
	const texts: string[] = [];
	let hasThinking = false;
	for (const block of content) {
		if (!block || typeof block !== "object") continue;
		const b = block as Record<string, unknown>;
		if (b.type === "text" && typeof b.text === "string" && b.text.trim()) {
			texts.push(b.text);
		} else if (b.type === "thinking") {
			hasThinking = true;
		}
	}
	if (texts.length > 0) return { text: texts.join("\n").slice(-12000), kind: "text" };
	return { text: "", kind: hasThinking ? "thinking" : "" };
}

/** Text tail from a tool_execution_update partialResult (bash streams stdout/stderr
 *  as a text content block; other tools may send a string or content array). */
function toolPartialText(value: unknown): string {
	if (typeof value === "string") return value;
	if (Array.isArray(value)) {
		const parts: string[] = [];
		for (const item of value) {
			const text = toolPartialText(item);
			if (text) parts.push(text);
		}
		return parts.join("\n");
	}
	if (!value || typeof value !== "object") return "";
	const rec = value as Record<string, unknown>;
	const content = rec.content;
	if (typeof content === "string") return content;
	if (Array.isArray(content)) {
		const parts: string[] = [];
		for (const block of content) {
			if (!block || typeof block !== "object") continue;
			const b = block as Record<string, unknown>;
			if (b.type === "text" && typeof b.text === "string" && b.text) parts.push(b.text);
		}
		return parts.join("\n");
	}
	if (typeof rec.text === "string") return rec.text;
	return "";
}

function langOf(req: IncomingMessage): Lang {
	return String(req.headers["x-eink-lang"] ?? "").toLowerCase() === "en" ? "en" : "zh";
}


export default function einkBridge(pi: ExtensionAPI) {
	let server: ReturnType<typeof createServer> | null = null;
	// Session id this instance last published to bridges.json. An in-process session
	// switch keeps the same server/pid but changes the id; publishState must drop the
	// old key or the registry keeps a ghost live session for up to 10 minutes.
	let publishedSessionId = "";
	// The list last printed by /model (or /model <provider>): numbers in a later
	// /model <n> refer to it, so the reader can switch to #12 of what they just saw.
	let modelView: any[] = [];
	let ctx: ExtensionContext | null = null;
	let heartbeat: ReturnType<typeof setInterval> | null = null;
	/** Current effective thinking level (`off`…`max`), preferring the extension API. */
	const thinkingLevelNow = (liveCtx: any): string => {
		try {
			const level = (pi as any).getThinkingLevel?.() ?? liveCtx?.thinkingLevel;
			return typeof level === "string" ? level : "";
		} catch {
			return "";
		}
	};
	// The queue used to be pumped by `agent_settled` alone, so an item added while the
	// session was busy for a reason that ends without a run — an explicit `/compact` in
	// flight makes `isIdle()` false via `isCompacting`, and compaction finishing fires no
	// run event — stayed queued for ever (2026-12-25: /compact at 08:53:46, message
	// queued 08:54:19, compaction ended 08:55:14, queue never moved again). A 1 s pump
	// that only acts on `armed && queue.length > 0 && idle` closes every such hole.
	const QUEUE_PUMP_MS = 1000;
	let queuePump: ReturnType<typeof setInterval> | null = null;
	let boundPort = 0;
	// e-ink taps double-fire easily and a page reload replays a POST. Side-effecting
	// actions are deduped by name within this window.
	const DEDUPE_MS = 8000;
	const lastFired = new Map<string, number>();

	// Open ask_user_question questionnaires (rpiv-ask-user-question's public event
	// contract: rpiv:ask-user:prompt / blocked / answer / answer-result). The package
	// documents a phone or web bridge as an intended answerer, so the mobile page shows
	// the options and posts back through /act/answer. Keyed by toolCallId because Pi
	// runs parallel tool calls (and several questionnaires can be open at once).
	const askOpen = new Map<string, { toolCallId: string; questions: AskQuestion[]; at: number }>();
	const askPending = new Map<string, (verdict: Record<string, unknown>) => void>();
	// Blocking extension UI dialogs (ctx.ui.select/confirm/input/editor/custom). Pi only
	// publishes lifecycle metadata (ui_prompt_start/ui_prompt_end); there is no external
	// response channel in TUI mode, so this is an observe-only "waiting for desktop UI"
	// signal for the viewer/App.
	let uiPrompt: { kind: string; title: string; at: number } | null = null;
	// App-answerable blocking ctx.ui dialogs. Pi only emits lifecycle events
	// (uiPrompt above) in TUI mode; every extension shares the same runner.uiContext
	// object, so patch select/confirm/input on it to run BOTH channels at once: the
	// desktop TUI dialog opens immediately as before, and the same prompt stays
	// published as /state.uiDialog for the App until either side answers. An App answer
	// aborts the TUI dialog through its AbortSignal option; a desktop answer clears
	// uiDialog. editor/custom stay desktop-only (uiPrompt banner).
	type UiDialogView = {
		id: string;
		kind: "select" | "confirm" | "input";
		title: string;
		message: string;
		options?: string[];
		placeholder?: string;
		at: number;
		timeoutMs: number;
	};
	let uiDialog: UiDialogView | null = null;
	let uiDialogAnswer: ((answer: { value?: string | boolean; cancel?: boolean }) => void) | null = null;
	// In-flight /act/fork waiters: the action handler resolves after the eink:fork command
	// handler finishes cctx.fork (which tears this session down and starts the fork).
	let forkRequest: {
		token: symbol;
		entryId: string;
		position: "at" | "before";
		lang: string;
		resolve: (result: { ok: boolean; msg?: string; sessionId?: string; sessionFile?: string; cancelled?: boolean; code?: number }) => void;
	} | null = null;
	const uiDialogPatched = new WeakSet<object>();
	const installUiDialogBridge = (uiContext: unknown): void => {
		if (!uiContext || typeof uiContext !== "object") return;
		const ui = uiContext as Record<string, unknown>;
		if (uiDialogPatched.has(ui)) return;
		const origConfirm = ui.confirm;
		const origSelect = ui.select;
		const origInput = ui.input;
		if (typeof origConfirm !== "function" || typeof origSelect !== "function" || typeof origInput !== "function") return;
		uiDialogPatched.add(ui);
		const bridged = (
			kind: "select" | "confirm" | "input",
			title: string,
			message: string,
			options: string[] | undefined,
			placeholder: string | undefined,
			opts: { signal?: AbortSignal; timeout?: number } | undefined,
			fallback: (mergedOpts: unknown) => Promise<unknown>,
		): Promise<unknown> => {
			// Another dialog is already open: keep the desktop path untouched (queueing
			// multiple interactive dialogs has no UI to represent it).
			if (uiDialog) return fallback(opts);
			const id = `uid-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
			const controller = new AbortController();
			return new Promise((resolve) => {
				let settled = false;
				const detach = () => {
					if (uiDialog && uiDialog.id === id) uiDialog = null;
					if (uiDialogAnswer === answer) uiDialogAnswer = null;
					opts?.signal?.removeEventListener("abort", onExternalAbort);
				};
				const settle = (value: unknown) => {
					if (settled) return;
					settled = true;
					detach();
					resolve(value);
				};
				const onExternalAbort = () => answer({ cancel: true });
				const answer = (payload: { value?: string | boolean; cancel?: boolean }) => {
					if (settled) return;
					let value: unknown;
					if (payload.cancel) value = kind === "confirm" ? false : undefined;
					else if (kind === "confirm") value = payload.value === true;
					else value = typeof payload.value === "string" ? payload.value : undefined;
					settle(value);
					// Dismiss the desktop dialog still open for this prompt.
					controller.abort();
				};
				uiDialog = {
					id, kind,
					title: String(title ?? "").trim().slice(0, 200),
					message: kind === "confirm" ? String(message ?? "").slice(0, 2000) : "",
					...(options ? { options: options.slice(0, 50).map((o) => String(o).slice(0, 200)) } : {}),
					...(placeholder ? { placeholder: String(placeholder).slice(0, 200) } : {}),
					at: Date.now(),
					timeoutMs: Number(opts?.timeout) > 0 ? Number(opts?.timeout) : 0,
				};
				uiDialogAnswer = answer;
				if (opts?.signal) {
					if (opts.signal.aborted) {
						answer({ cancel: true });
						return;
					}
					opts.signal.addEventListener("abort", onExternalAbort, { once: true });
				}
				const mergedOpts = { ...(opts ?? {}), signal: controller.signal };
				void Promise.resolve().then(() => fallback(mergedOpts)).then((value) => {
					// Desktop answered (or the dialog was dismissed) before the App did.
					settle(value);
				}, () => settle(kind === "confirm" ? false : undefined));
			});
		};
		const callOrig = (fn: unknown, args: unknown[]): Promise<unknown> =>
			Promise.resolve((fn as (...a: unknown[]) => unknown).apply(ui, args));
		ui.confirm = (title: string, message: string, opts?: { signal?: AbortSignal; timeout?: number }) =>
			bridged("confirm", title, message, undefined, undefined, opts,
				(merged) => callOrig(origConfirm, [title, message, merged]));
		ui.select = (title: string, options: string[], opts?: { signal?: AbortSignal; timeout?: number }) =>
			bridged("select", title, "", Array.isArray(options) ? options : [], undefined, opts,
				(merged) => callOrig(origSelect, [title, options, merged]));
		ui.input = (title: string, placeholder?: string, opts?: { signal?: AbortSignal; timeout?: number }) =>
			bridged("input", title, "", undefined, placeholder, opts,
				(merged) => callOrig(origInput, [title, placeholder, merged]));
	};
	const bus = (pi as unknown as {
		events?: {
			on?: (name: string, fn: (data: unknown) => void) => unknown;
			emit?: (name: string, data: unknown) => unknown;
		};
	}).events;
	if (bus && typeof bus.on === "function") {
		try {
			bus.on("rpiv:ask-user:prompt", (data: unknown) => {
				const rec = (data && typeof data === "object" ? data : {}) as Record<string, unknown>;
				const id = typeof rec.toolCallId === "string" ? rec.toolCallId : "";
				const questions = normalizeAskQuestions(rec.questions);
				if (!id || questions.length === 0) return;
				askOpen.set(id, { toolCallId: id, questions, at: Date.now() });
			});
			bus.on("rpiv:ask-user:blocked", (data: unknown) => {
				const rec = (data && typeof data === "object" ? data : {}) as Record<string, unknown>;
				if (rec.active === false && typeof rec.toolCallId === "string") askOpen.delete(rec.toolCallId);
			});
			bus.on("rpiv:ask-user:answer-result", (data: unknown) => {
				const rec = (data && typeof data === "object" ? data : {}) as Record<string, unknown>;
				const rid = typeof rec.requestId === "string" ? rec.requestId : "";
				const cb = rid ? askPending.get(rid) : undefined;
				if (cb) {
					askPending.delete(rid);
					cb(rec);
				}
			});
		} catch {
			// an older pi without the event bus: questionnaire support stays dark
		}
	}

	// pi-background-tasks exposes a request/response event API (status/logs/kill).
	// Used by /state (live task list for the phone), /bglog and /act/bgkill. Only
	// queried when its commands are registered, so a machine without the plugin pays
	// no timeout on every poll.
	type BgTask = {
		id: string; name: string; status: string; command: string; outputPath: string;
		startTime: number; endTime: number; exitCode: number | null; error: string; isAgent: boolean;
	};
	const bgPending = new Map<string, (resp: Record<string, unknown>) => void>();
	if (bus && typeof bus.on === "function") {
		try {
			bus.on("pi-background-tasks:response:v1", (data: unknown) => {
				const rec = (data && typeof data === "object" ? data : {}) as Record<string, unknown>;
				const rid = typeof rec.request_id === "string" ? rec.request_id : "";
				const cb = rid ? bgPending.get(rid) : undefined;
				if (cb) {
					bgPending.delete(rid);
					cb(rec);
				}
			});
		} catch {
			// no event bus: background-task panel stays dark
		}
	}
	const bgPresent = (): boolean => {
		try {
			const cmds = typeof pi.getCommands === "function" ? pi.getCommands() : [];
			return Array.isArray(cmds) && cmds.some((c) =>
				c && ["bg", "jobs", "tasks", "bg-tasks"].includes(String((c as { name?: unknown }).name ?? "")));
		} catch {
			return false;
		}
	};
	const bgRequest = (operation: string, payload: Record<string, unknown>, timeoutMs = 450): Promise<Record<string, unknown> | null> =>
		new Promise((resolve) => {
			if (!bus || typeof bus.emit !== "function" || !bgPresent()) {
				resolve(null);
				return;
			}
			const requestId = randomUUID();
			const timer = setTimeout(() => {
				bgPending.delete(requestId);
				resolve(null);
			}, timeoutMs);
			bgPending.set(requestId, (resp) => {
				clearTimeout(timer);
				resolve(resp);
			});
			try {
				bus.emit?.("pi-background-tasks:request:v1", {
					schema_version: "pi-background-tasks.extension-request.v1",
					request_id: requestId,
					operation,
					payload,
				});
			} catch {
				clearTimeout(timer);
				bgPending.delete(requestId);
				resolve(null);
			}
		});
	let bgFailUntil = 0;
	const bgTasks = async (): Promise<BgTask[]> => {
		// If the commands exist but nothing answers the event API, stop paying the
		// 450 ms timeout on every poll; retry after a short cool-down.
		if (Date.now() < bgFailUntil) return [];
		const resp = await bgRequest("status", {}, 450);
		if (resp === null) {
			bgFailUntil = Date.now() + 15_000;
			return [];
		}
		const result = resp && resp.ok === true && resp.result && typeof resp.result === "object"
			? (resp.result as Record<string, unknown>) : null;
		const raw = result && Array.isArray(result.tasks) ? result.tasks : [];
		const out: BgTask[] = [];
		// Keep running + newest terminal tasks: registry caps recent tasks at 100 and
		// allTasks() is insertion order, so slicing the head used to drop the newest
		// (possibly running) tasks once more than 24 existed in one session.
		const list = raw.slice(0, 120);
		for (const t of list) {
			if (!t || typeof t !== "object") continue;
			const rec = t as Record<string, unknown>;
			const id = String(rec.id ?? "");
			if (!id) continue;
			out.push({
				id,
				name: String(rec.name ?? ""),
				status: String(rec.status ?? ""),
				command: String(rec.command ?? "").slice(0, 400),
				outputPath: String(rec.outputPath ?? ""),
				startTime: Number(rec.startTime) || 0,
				endTime: Number(rec.endTime) || 0,
				exitCode: typeof rec.exitCode === "number" ? rec.exitCode : null,
				error: String(rec.error ?? "").slice(0, 300),
				isAgent: rec.isAgent === true,
			});
		}
		return out;
	};

	const send = async (action: Exclude<Action, "stop" | "status">, lang: Lang = "zh") => {
		const text = PROMPTS[action];
		if (!ctx) throw new Error("no session context");
		// Busy: the message joins the box's own queue, so it can be seen, edited and
		// dropped from the page. Idle: a plain user message starts a turn.
		if (!ctx.isIdle()) {
			enqueue(text, lang);
			return tt(lang, "queued_n", queue.length);
		}
		try {
			await pi.sendUserMessage(text);
			return tt(lang, "sent_run");
		} catch (err) {
			// A run can start between the idle check and the send; sendUserMessage
			// rejects without deliverAs in that case, so retry as a steer.
			await pi.sendUserMessage(text, { deliverAs: "steer" });
			return tt(lang, "sent_steer");
		}
	};

	const wantsJson = (req: IncomingMessage) => (req.headers.accept ?? "").includes("application/json");

	// ---- the queue the box owns (see QUEUE_FILE) -----------------------------
	// Two states are visible to the reader and they are not the same thing:
	// `queue` (here) is what the e-ink box typed while the agent was busy, fully
	// editable; `ctx.hasPendingMessages()` is pi's own queue (typed in the TUI, or a
	// steer), which no extension can read. The page says so instead of pretending.
	let queue: QueuedItem[] = [];
	let delivering = false;
	// Did a run actually start? The retry below must not pipeline the next message
	// into the same run just because `isIdle()` had not flipped yet (a slow provider
	// preflight or a delaying hook is enough). `agent_start` is the fact; a timer is a
	// guess, so the retry asks this instead of the clock.
	let runStarted = false;
	// Coarse run phase for clients that must distinguish "still settling/retrying"
	// from a genuinely idle session (pi's agent_end is not final: retries, auto
	// compaction, queued follow-ups and settle hooks can still follow). Derived from
	// the extension lifecycle events; agent_settled is the only transition to idle.
	let runPhase: "idle" | "running" | "settling" | "compacting" | "retrying" = "idle";
	// Wall-clock start of the current agent run (ms since epoch), cleared on settle/stop.
	// Viewer exposes it so clients reopening a running session show real elapsed time
	// instead of restarting their local timer at 00:00.
	let runStartedAt: number | null = null;
	let inAgentRun = false;
	let lastCompactError: string | null = null;
	// Streaming assistant text captured from message_update partial messages; shown by
	// the viewer/App above the running activity card until message_end persists the
	// complete message (the JSONL has no partial assistant rows).
	let liveText = "";
	let liveTextKind = "";
	let toolText = "";
	let toolTextId = "";
	const clearLiveText = () => {
		liveText = "";
		liveTextKind = "";
		toolText = "";
		toolTextId = "";
	};
	// Resource counts for the visible "what does this session have loaded" summary;
	// refreshed lazily (tools/commands can change after /reload) with a short TTL so
	// the 1–3 s /state polling never rebuilds the command table needlessly.
	let resourcesCache: {
		at: number;
		value: { tools: number | null; toolsAvailable: number | null; commands: number | null; skills: number | null; prompts: number | null };
	} | null = null;
	const resourceSummary = () => {
		const now = Date.now();
		if (resourcesCache && now - resourcesCache.at < 5000) return resourcesCache.value;
		const out = { tools: null as number | null, toolsAvailable: null as number | null, commands: null as number | null, skills: null as number | null, prompts: null as number | null };
		try {
			const active = (pi as unknown as { getActiveTools?: () => string[] }).getActiveTools;
			const all = (pi as unknown as { getAllTools?: () => unknown[] }).getAllTools;
			if (typeof active === "function") {
				const list = active.call(pi);
				if (Array.isArray(list)) out.tools = list.length;
			}
			if (typeof all === "function") {
				const list = all.call(pi);
				if (Array.isArray(list)) out.toolsAvailable = list.length;
			}
		} catch {
			// older runtime without tool introspection: leave nulls, never fail /state
		}
		try {
			const list = typeof pi.getCommands === "function" ? pi.getCommands() : null;
			if (Array.isArray(list)) {
				out.commands = list.length;
				out.skills = list.filter((c) => c?.source === "skill").length;
				out.prompts = list.filter((c) => c?.source === "prompt").length;
			}
		} catch {
			// runner shut down / older runtime
		}
		resourcesCache = { at: now, value: out };
		return out;
	};
	// Whether this process is allowed to deliver the queue by itself. Set by anything
	// that queues here, and by a reload (so `/reload` is transparent). NOT set when a
	// session is merely resumed: three messages queued before a crash must not fire by
	// themselves a week later - they stay listed on the page until the reader taps
	// 开始投递 or queues something new.
	let armed = false;
	// Queue items whose delivery permanently failed (e.g. an image rejected by a model
	// without vision). Automatic triggers (settle / 1 s pump / restore / the 400 ms
	// retry) must skip them: retrying a hard error every second was an endless loop and
	// log spam. They stay queued until the reader retries deliberately (qrun) or edits
	// the item. Not persisted: a fresh session gets one attempt again.
	const failedQueueIds = new Set<number>();

	const sessionId = () => ctx?.sessionManager.getSessionId() ?? "";

	const readQueueFile = (): Record<string, unknown> => {
		try {
			return JSON.parse(readFileSync(QUEUE_FILE, "utf8")) as Record<string, unknown>;
		} catch {
			return {};
		}
	};

	const saveQueue = () => {
		const sid = sessionId();
		if (!sid) return;
		try {
			const all = readQueueFile();
			if (queue.length > 0) all[sid] = queue;
			else delete all[sid];
			// Drop queues nobody came back for: one key per session that ever queued
			// something would otherwise accumulate for ever.
			const stale = Date.now() - QUEUE_KEEP_MS;
			for (const [key, value] of Object.entries(all)) {
				if (key === sid || !Array.isArray(value) || value.length === 0) continue;
				const newest = value.reduce((max, item) => Math.max(max, Number(item?.at) || 0), 0);
				if (newest < stale) delete all[key];
			}
			// read-modify-write without a lock: two pi processes saving in the same instant
			// can lose one write, exactly like bridges.json. Losing an enqueue is a visible
			// loss (the page shows an empty queue), so the window stays short and small.
			const tmp = `${QUEUE_FILE}.${process.pid}.tmp`;
			writeFileSync(tmp, JSON.stringify(all, null, 2));
			renameSync(tmp, QUEUE_FILE);
		} catch {
			// best effort: a lost queue file must not break the page
		}
	};

	/** Reload this session's queue from disk (a `/reload` keeps the messages). */
	const loadQueue = (): number => {
		const sid = sessionId();
		queue = [];
		const raw = sid ? readQueueFile()[sid] : undefined;
		if (Array.isArray(raw)) {
			queue = raw
				.filter((r) => r && typeof r === "object")
				.map((r, n) => {
					const item = r as { i?: unknown; text?: unknown; at?: unknown; image?: unknown; images?: unknown };
					const out: QueuedItem = {
						i: Number(item.i) || n + 1,
						text: String(item.text ?? "").slice(0, 2000),
						at: Number(item.at) || Date.now(),
					};
					const images = imagesFromStored(item.images, item.image);
					if (images.length > 0) out.images = images;
					return out;
				})
				.filter((item) => item.text.trim() || (item.images?.length ?? 0) > 0)
				.slice(0, QUEUE_MAX);
		}
		return queue.length;
	};

	const nextQueueId = () => queue.reduce((max, item) => Math.max(max, item.i), 0) + 1;

	/** Index of the queued item named by the form's `i` field, or -1. */
	const findQueued = (body: string) => {
		const id = Number(new URLSearchParams(body).get("i") ?? "");
		if (!Number.isFinite(id)) return -1;
		return queue.findIndex((item) => item.i === id);
	};

	const enqueue = (text: string, lang: Lang, images: QueuedImage[] = []) => {
		const clipped = text.trim().slice(0, 2000);
		if (!clipped && images.length === 0) throw new Error(tt(lang, "empty_input"));
		if (queue.length >= QUEUE_MAX) throw new Error(tt(lang, "queue_full", QUEUE_MAX));
		const item: QueuedItem = { i: nextQueueId(), text: clipped, at: Date.now() };
		if (images.length > 0) item.images = images.slice(0, MAX_IMAGES);
		queue.push(item);
		armed = true;
		saveQueue();
		return item;
	};

	/** Deliver the head of the queue once the session is idle.
	 *  One message per settled run: sending starts a turn, and the next item waits for
	 *  `agent_settled`. The delayed retry covers the case where a hook swallows the
	 *  message and no run starts (otherwise the queue would stall for ever).
	 *  `expandPromptTemplates` matches what an immediate send from the page does: a
	 *  queued `/skill:foo` or prompt template must not silently become chat text. */
	const deliverNext = async (manual = false) => {
		if (!armed || delivering || !ctx || queue.length === 0 || !ctx.isIdle()) return;
		const head = queue[0];
		if (failedQueueIds.has(head.i)) {
			if (!manual) return;
			failedQueueIds.delete(head.i);
		}
		delivering = true;
		runStarted = false;
		const item = head;
		const images = item.images ?? [];
		const hasImages = images.length > 0;
		const text = hasImages ? item.text : slashMapped(item.text);
		const payload = contentFor(text, images);
		let permanent = false;
		try {
			try {
				await pi.sendUserMessage(payload, hasImages ? undefined : { expandPromptTemplates: true });
			} catch (err) {
				// a run started between the idle check and the send; a steered message is
				// delivered as-is (pi expands templates only for an idle send). Steering a
				// slash command would hand "/eink:reload" or "/skill:foo" to the model as
				// chat text, so leave it at the head of the queue for the next settle.
				if (!hasImages && text.startsWith("/")) throw new Error("keep the slash command queued");
				try {
					await pi.sendUserMessage(payload, { deliverAs: "steer" });
				} catch (err2) {
					// Both attempts rejected: this is not the idle/streaming race but a
					// message pi refuses (bad image, model without vision, ...). Leave the
					// item queued for a deliberate retry, but do NOT schedule the 400ms pump
					// below - that turned a permanent failure into an endless retry loop.
					permanent = true;
					throw err2;
				}
			}
			failedQueueIds.delete(item.i);
			queue = queue.filter((q) => q.i !== item.i);
			saveQueue();
		} catch {
			// still queued: a deliberate retry (开始投递 / edit) tries again; automatic
			// pumps skip it so a permanent rejection does not loop forever.
			if (permanent) {
				failedQueueIds.add(item.i);
				logBridge(`queue deliver failed id=${item.i}: ${hasImages ? "image" : "text"}`);
			}
		} finally {
			delivering = false;
		}
		// Only when nothing started: a hook may swallow the message and no run would
		// ever settle to pump the rest, which would stall the queue for ever.
		if (!permanent && queue.length > 0 && !runStarted && ctx?.isIdle()) {
			setTimeout(() => {
				if (!runStarted) void deliverNext();
			}, 400);
		}
	};

	const reply = (res: ServerResponse, key: string, msg: string, req: IncomingMessage, code = 200) => {
		if (wantsJson(req)) {
			res.writeHead(code, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
			res.end(JSON.stringify({ ok: code < 400, msg }));
			return;
		}
		done(res, key, msg);
	};

	const done = (res: ServerResponse, key: string, msg: string) => {
		// POST-Redirect-GET: the confirmation is fetched with GET, so refreshing or
		// re-entering the page can never replay the action.
		res.writeHead(303, { Location: `/done/${key}?m=${encodeURIComponent(msg)}`, "Cache-Control": "no-store" });
		res.end();
	};

	const handle = async (action: string, res: ServerResponse, req: IncomingMessage, body = "") => {
		const viewer = "/";
		const lang = langOf(req);
		try {
			if (action === "approve" || action === "deny") {
				let pending: { id?: string; command?: string; pid?: number } = {};
				try {
					pending = JSON.parse(readFileSync(PENDING_FILE, "utf8"));
				} catch {
					// a second tap on a block that was just answered lands here; the old
					// wording ("nothing pending") read like a bug instead of "already done"
					reply(res, "approve", tt(lang, "already_answered"), req, 409);
					return;
				}
				// pending.json is shared by every pi process. Answering another session's
				// parking spot would approve a command the e-ink page never showed as this
				// session's, so refuse instead of guessing. 409, not 200: the viewer turns
				// any 2xx into "已允许" on the page.
				if (pending.pid !== process.pid) {
					reply(res, action, tt(lang, "other_session", pending.pid ?? "unknown"), req, 409);
					return;
				}
				// tmp+rename: the pi that parked this reads it in a tight loop, and a
				// half-written file parses as "no answer yet" forever
				const answerTmp = `${ANSWER_FILE}.${process.pid}.tmp`;
				writeFileSync(answerTmp, JSON.stringify({
					id: pending.id,
					approved: action === "approve",
					at: Date.now(),
				}));
				renameSync(answerTmp, ANSWER_FILE);
				// drop the parking spot right away: the page keeps polling, and a block
				// that is already answered must not stay tappable
				try {
					const still = JSON.parse(readFileSync(PENDING_FILE, "utf8")) as { id?: string };
					if (still?.id === pending.id) unlinkSync(PENDING_FILE);
				} catch {
					// already gone
				}
				reply(res, action, tt(lang, action === "approve" ? "allowed" : "denied"), req);
				return;
			}
			if (action === "bgkill") {
				const id = (new URLSearchParams(body).get("id") ?? "").trim();
				if (!id) {
					reply(res, "bgkill", tt(lang, "bg_bad_id"), req, 400);
					return;
				}
				const resp = await bgRequest("kill", { taskId: id }, 1200);
				if (!resp || resp.ok !== true) {
					const why = resp && typeof resp.error === "string" ? resp.error : tt(lang, "bg_kill_fail");
					reply(res, "bgkill", why, req, 400);
					return;
				}
				const result = resp.result && typeof resp.result === "object"
					? (resp.result as Record<string, unknown>) : {};
				const task = result.task && typeof result.task === "object"
					? (result.task as Record<string, unknown>) : {};
				reply(res, "bgkill", tt(lang, "bg_killed", String(task.name || task.id || id)), req);
				return;
			}
			if (action === "fork") {
				const params = new URLSearchParams(body);
				const entryId = (params.get("entryId") ?? "").trim();
				const rawPosition = (params.get("position") ?? "at").trim().toLowerCase();
				const position: "at" | "before" = rawPosition === "before" ? "before" : "at";
				if (!entryId) {
					reply(res, "fork", tt(lang, "fork_bad"), req, 400);
					return;
				}
				if (!ctx || !ctx.isIdle() || forkRequest) {
					reply(res, "fork", tt(lang, "fork_busy"), req, 409);
					return;
				}
				const token = Symbol("fork");
				const result = await new Promise<{ ok: boolean; msg?: string; sessionId?: string; sessionFile?: string; cancelled?: boolean; code?: number }>((resolve) => {
					const timer = setTimeout(() => {
						if (forkRequest && forkRequest.token === token) forkRequest = null;
						resolve({ ok: false, code: 504, msg: tt(lang, "fork_timeout") });
					}, 15000);
					forkRequest = {
						token, entryId, position, lang,
						resolve: (value) => {
							clearTimeout(timer);
							resolve(value);
						},
					};
					void (async () => {
						try {
							await pi.sendUserMessage("/eink:fork", { expandPromptTemplates: true });
						} catch (err) {
							if (forkRequest && forkRequest.token === token) forkRequest = null;
							clearTimeout(timer);
							resolve({ ok: false, code: 400, msg: String((err as { message?: string })?.message ?? err) });
						}
					})();
				});
				const code = result.code ?? (result.ok ? 200 : 400);
				res.writeHead(code, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
				res.end(JSON.stringify({
					ok: result.ok,
					msg: result.msg ?? (result.ok ? tt(lang, "fork_ok") : ""),
					...(result.sessionId ? { sessionId: result.sessionId } : {}),
					...(result.sessionFile ? { sessionFile: result.sessionFile } : {}),
					...(result.cancelled ? { cancelled: true } : {}),
				}));
				return;
			}
			if (action === "uianswer") {
				const params = new URLSearchParams(body);
				const id = (params.get("id") ?? "").trim();
				const answer = uiDialogAnswer;
				if (!id || !uiDialog || uiDialog.id !== id || !answer) {
					reply(res, "uianswer", tt(lang, "ui_answer_gone"), req, 409);
					return;
				}
				const cancel = params.get("cancel") === "1";
				let payload: { value?: string | boolean; cancel?: boolean };
				if (cancel) {
					payload = { cancel: true };
				} else {
					const raw = params.get("value") ?? "";
					if (uiDialog.kind === "confirm") {
						payload = { value: raw === "1" || raw.toLowerCase() === "true" || raw.toLowerCase() === "yes" };
					} else if (uiDialog.kind === "select") {
						if (!(uiDialog.options ?? []).includes(raw)) {
							reply(res, "uianswer", tt(lang, "ui_answer_bad", "value must be one of the options"), req, 400);
							return;
						}
						payload = { value: raw };
					} else {
						payload = { value: raw };
					}
				}
				answer(payload);
				reply(res, "uianswer", tt(lang, "ui_answer_ok"), req);
				return;
			}
			if (action === "answer") {
				const params = new URLSearchParams(body);
				const id = (params.get("id") ?? "").trim();
				if (!id || !askOpen.has(id)) {
					reply(res, "answer", tt(lang, "ask_gone"), req, 404);
					return;
				}
				const cancel = params.get("cancel") === "1";
				const requestId = randomUUID();
				let payload: Record<string, unknown>;
				if (cancel) {
					payload = { toolCallId: id, requestId, cancel: true };
				} else {
					let answers: unknown;
					try {
						answers = JSON.parse(params.get("answers") ?? "");
					} catch {
						answers = null;
					}
					if (!Array.isArray(answers)) {
						reply(res, "answer", tt(lang, "ask_bad", "answers must be a JSON array"), req, 400);
						return;
					}
					const entries: Record<string, unknown>[] = [];
					for (const raw of answers) {
						if (!raw || typeof raw !== "object") continue;
						const rec = raw as Record<string, unknown>;
						const qi = Number(rec.questionIndex);
						if (!Number.isInteger(qi)) continue;
						const entry: Record<string, unknown> = { questionIndex: qi };
						if (Array.isArray(rec.optionIndexes)) {
							const idxs = rec.optionIndexes.filter((n) => Number.isInteger(n)).map((n) => Number(n));
							if (idxs.length > 0) entry.optionIndexes = idxs;
						}
						if (typeof rec.text === "string" && rec.text.trim()) entry.text = rec.text.trim();
						entries.push(entry);
					}
					payload = { toolCallId: id, requestId, answers: entries };
				}
				if (!bus || typeof bus.emit !== "function") {
					reply(res, "answer", tt(lang, "ask_unavailable"), req, 503);
					return;
				}
				const verdict = await new Promise<Record<string, unknown>>((resolve) => {
					const timer = setTimeout(() => {
						askPending.delete(requestId);
						resolve({ ok: false, code: "timeout", reason: "no verdict from ask-user-question" });
					}, 1000);
					askPending.set(requestId, (v) => {
						clearTimeout(timer);
						resolve(v);
					});
					try {
						bus.emit?.("rpiv:ask-user:answer", payload);
					} catch (err) {
						clearTimeout(timer);
						askPending.delete(requestId);
						resolve({ ok: false, code: "emit_failed", reason: err instanceof Error ? err.message : String(err) });
					}
				});
				if (verdict.ok === true) {
					askOpen.delete(id);
					reply(res, "answer", tt(lang, cancel ? "ask_cancelled" : "ask_answered"), req);
					return;
				}
				const code = typeof verdict.code === "string" ? verdict.code : "";
				const why = typeof verdict.reason === "string" ? verdict.reason : code || "rejected";
				if (code === "not_found") {
					askOpen.delete(id);
					reply(res, "answer", tt(lang, "ask_gone"), req, 404);
					return;
				}
				if (code === "unsupported_host") {
					// the questionnaire belongs to an RPC/ACP host dialog that cannot be
					// answered from outside: hide the dead card instead of looping 400s
					askOpen.delete(id);
					reply(res, "answer", tt(lang, "ask_unsupported"), req, 400);
					return;
				}
				reply(res, "answer", tt(lang, "ask_bad", why), req, 400);
				return;
			}
			if (action === "new") {
				// A new session is a NEW pi process in a new terminal window - not this one.
				// `ctx.newSession()` ends the conversation the reader is looking at, and
				// `switchSession` (with a header cwd) moves this very process to another
				// directory; both hijack what is open. Nothing below touches the current
				// session, so this also works while a run is in progress.
				const dir = (new URLSearchParams(body).get("dir") ?? "").trim();
				if (!dir) {
					reply(res, "new", tt(lang, "new_no_dir"), req, 400);
					return;
				}
				const fresh = Date.now() - STATE_MAX_AGE_MS;
				const running = Object.values(readRegistry())
					.filter((e) => {
						const at = Date.parse(String((e as { updatedAt?: string })?.updatedAt ?? ""));
						return Number.isFinite(at) && at >= fresh;
					})
					.map((e) => String((e as { cwd?: string })?.cwd ?? ""));
				// the same gate the page uses: only directories the reader was offered
				if (!mayStartSessionIn(dir, PROJECT_ROOTS, running)) {
					reply(res, "new", tt(lang, "new_dir_refused", dir), req, 400);
					return;
				}
				// Answer first: the window takes seconds to come up, and the viewer waits
				// for the new session to register in bridges.json, not for this reply.
				reply(res, "new", tt(lang, "new_spawning", dir), req);
				try {
					spawnPiWindow(dir);
				} catch (err) {
					console.error("[eink] spawn failed:", (err as Error).message);
				}
				return;
			}
			if (action === "resume") {
				// A dead session keeps its file. `pi --session <file>` opens that very
				// conversation in a new window, so the reader can keep going after the Mac
				// side exited - which used to be the one thing the box could not do.
				const wanted = (new URLSearchParams(body).get("file") ?? "").trim();
				const file = sessionFileFor(wanted);
				if (!file) {
					reply(res, "resume", tt(lang, "resume_no_file"), req, 400);
					return;
				}
				const dir = sessionCwdOf(file);
				if (!dir) {
					reply(res, "resume", tt(lang, "resume_no_dir"), req, 400);
					return;
				}
				reply(res, "resume", tt(lang, "resume_spawning"), req);
				try {
					spawnPiWindow(dir, undefined, undefined, ["--session", file]);
				} catch (err) {
					console.error("[eink] resume spawn failed:", (err as Error).message);
				}
				return;
			}
			if (action === "stop") {
				if (!ctx) throw new Error("no session context");
				const wasBusy = !ctx.isIdle();
				// Same meaning as Escape in the TUI: the queued messages go too, otherwise
				// "stop" would immediately start the next run. Reported, never silent.
				const dropped = queue.length;
				queue = [];
				failedQueueIds.clear();
				saveQueue();
				runPhase = "idle";
				inAgentRun = false;
				runStarted = false;
				runStartedAt = null;
				clearLiveText();
				ctx.abort();
				reply(res, "stop", tt(lang, wasBusy ? "aborted" : "nothing_running")
					+ (dropped > 0 ? tt(lang, "queue_dropped", dropped) : ""), req);
				return;
			}
			if (action === "qadd") {
				const clipped = (new URLSearchParams(body).get("text") ?? "").trim().slice(0, 2000);
				if (!clipped) {
					reply(res, "qadd", tt(lang, "empty_input"), req, 400);
					return;
				}
				if (!ctx) throw new Error("no session context");
				if (ctx.isIdle()) {
					// nothing to wait for: send it now and say so, instead of claiming it is
					// queued and then delivering it a millisecond later
					await pi.sendUserMessage(slashMapped(clipped), { expandPromptTemplates: true });
					reply(res, "qadd", tt(lang, "sent"), req);
					return;
				}
				enqueue(clipped, lang);
				reply(res, "qadd", tt(lang, "queued_n", queue.length), req);
				return;
			}
			if (action === "qrun") {
				// The reader's way out of "loaded from disk but not armed" (a resumed
				// session): 开始/恢复投递 is an explicit act, never a side effect.
				armed = true;
				reply(res, "qrun", tt(lang, "queue_started"), req);
				void deliverNext(true);
				return;
			}
			if (action === "qedit") {
				const clipped = (new URLSearchParams(body).get("text") ?? "").trim().slice(0, 2000);
				const idx = findQueued(body);
				if (idx < 0) {
					reply(res, "qedit", tt(lang, "queue_missing"), req, 404);
					return;
				}
				if (!clipped && (queue[idx].images?.length ?? 0) === 0) {
					reply(res, "qedit", tt(lang, "empty_input"), req, 400);
					return;
				}
				queue[idx].text = clipped;
				failedQueueIds.delete(queue[idx].i);
				saveQueue();
				reply(res, "qedit", tt(lang, "queue_edited", idx + 1), req);
				return;
			}
			if (action === "qdel") {
				const idx = findQueued(body);
				if (idx < 0) {
					reply(res, "qdel", tt(lang, "queue_missing"), req, 404);
					return;
				}
				failedQueueIds.delete(queue[idx].i);
				queue.splice(idx, 1);
				saveQueue();
				reply(res, "qdel", tt(lang, "queue_deleted", idx + 1), req);
				return;
			}
			if (action === "qmove") {
				const idx = findQueued(body);
				if (idx < 0) {
					reply(res, "qmove", tt(lang, "queue_missing"), req, 404);
					return;
				}
				const dir = new URLSearchParams(body).get("d") === "-1" ? -1 : 1;
				const to = Math.min(queue.length - 1, Math.max(0, idx + dir));
				const [moved] = queue.splice(idx, 1);
				queue.splice(to, 0, moved);
				saveQueue();
				reply(res, "qmove", tt(lang, "queue_moved"), req);
				return;
			}
			if (action === "qclear") {
				const dropped = queue.length;
				queue = [];
				failedQueueIds.clear();
				saveQueue();
				reply(res, "qclear", tt(lang, "queue_cleared", dropped), req);
				return;
			}
			if (action === "status") {
				if (!ctx) throw new Error("no session context");
				const rows = [
					[tt(lang, "status_title"), tt(lang, ctx.isIdle() ? "status_idle" : "status_busy")],
					[tt(lang, "status_queue"), tt(lang, ctx.hasPendingMessages() || queue.length > 0 ? "status_yes" : "status_no")],
					[tt(lang, "status_model"), ctx.model ? `${ctx.model.provider}/${ctx.model.id}` : tt(lang, "unknown")],
					[tt(lang, "status_thinking"), ctx.thinkingLevel ?? tt(lang, "unknown")],
				];
				const body = rows
					.map(([k, v]) => `<p>${k}：<b>${escAttr(v)}</b></p>`)
					.join("") + `<p><a href="${viewer}">${tt(lang, "back")}</a></p>`;
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(html(tt(lang, "status_title"), body));
				return;
			}
			if (action === "title") {
				// pi stores the display name as an appended session_info entry (latest wins,
				// empty clears); the viewer reads it back from the transcript tail.
				const title = (new URLSearchParams(body).get("title") ?? "").replace(/\s+/g, " ").trim().slice(0, 120);
				const setter = (pi as any).setSessionName;
				if (typeof setter !== "function") {
					reply(res, "title", tt(lang, "title_unsupported"), req, 501);
					return;
				}
				setter.call(pi, title);
				reply(res, "title", title ? tt(lang, "title_set", title) : tt(lang, "title_cleared"), req);
				return;
			}
			if (action === "say") {
				// also gated below for every loopback-only action; kept here so a future
				// refactor of the dispatcher cannot quietly reopen the free-text path
				const fields = new URLSearchParams(body);
				let text = fields.get("text")?.trim() ?? "";
				const parsedImgs = parseImageFields(fields);
				if (parsedImgs.error) {
					const status = parsedImgs.error === "photo_limit" ? 400 : 400;
					reply(res, "say", tt(lang, parsedImgs.error), req, status);
					return;
				}
				const images = parsedImgs.images;
				const hasImages = images.length > 0;
				if (!text && !hasImages) {
					reply(res, "say", tt(lang, "empty_input"), req, 400);
					return;
				}
				if (!ctx) throw new Error("no session context");
				// 只有图片时补一句固定文本：有的 provider 不接受没有 text block 的
				// user 消息，宁可这里补一句，也不要等模型调用才失败。
				if (hasImages && !text) text = tt(lang, "photo_default");
				const clipped = text.slice(0, 2000);
				// Built-in slash commands live in the TUI, not in sendUserMessage:
				// expandPromptTemplates only covers extension commands, /skill: and
				// prompt templates. Anything built in that this bridge cannot perform
				// is refused loudly instead of being sent to the model as chat.
				// A message with an image is never a slash command: "/x" would otherwise
				// be dispatched as a command and the image silently dropped.
				const cmd = hasImages ? null : clipped.match(/^\/([a-z][a-z-]*)(?:\s+([\s\S]*))?$/i);
				if (cmd) {
					const name = cmd[1].toLowerCase();
					const rest = (cmd[2] ?? "").trim();
					const mapped = BRIDGE_COMMANDS[name];
					if (mapped) {
						if (!ctx.isIdle()) {
							// a reload/compact/quit cannot run under a running turn (pi refuses
							// the reload outright). Queueing it used to deliver "/reload" to the
							// model as plain text - the command silently never happened.
							reply(res, "say", tt(lang, "busy_slash", "/" + name), req, 400);
							return;
						}
						const label: Record<string, string> = {
							reload: tt(lang, "reloading"),
							compact: tt(lang, "compacting"),
							quit: tt(lang, "quitting"),
							exit: tt(lang, "quitting"),
						};
						reply(res, "say", label[name] ?? "ok", req);
						await pi.sendUserMessage("/" + mapped + (rest ? " " + rest : ""),
							{ expandPromptTemplates: true });
						return;
					}
					if (name === "model") {
						// /model alone lists what the session may use; /model <provider> narrows to
						// that provider; /model <n|id> switches. The TUI's picker cannot open from a
						// page, so the list has to be text - and a machine with github-copilot
						// configured has 30+ models, more than one line can show.
						const list = availableModels(ctx);
						const cur = ctx.model ? modelLabel(ctx.model) : tt(lang, "unknown");
						if (!rest) {
							if (!list.length) {
								reply(res, "say", tt(lang, "model_none", cur), req);
								return;
							}
							modelView = list;
							reply(res, "say", tt(lang, "model_list", cur, modelListText(list, lang)), req);
							return;
						}
						// a provider name (not an exact model id) lists that provider's models
						const providers = [...new Set(list.map((m) => String(m.provider ?? "")))];
						const prov = providers.find((p) => p.toLowerCase() === rest.toLowerCase());
						if (prov && !list.some((m) => m.id === rest)) {
							const mine = list.filter((m) => m.provider === prov);
							modelView = mine;
							reply(res, "say", tt(lang, "model_provider", prov,
								String(mine.length), modelListText(mine, lang, 12)), req);
							return;
						}
						const pool = modelView.length ? modelView : list;
						const picked = pickModel(pool, rest) ?? pickModel(list, rest);
						if (!picked) {
							reply(res, "say", tt(lang, "model_missing", rest), req, 400);
							return;
						}
						let ok = false;
						try {
							ok = await pi.setModel(picked);
						} catch {
							ok = false;
						}
						reply(res, "say", tt(lang, ok ? "model_set" : "model_noauth", modelLabel(picked)),
							req, ok ? 200 : 400);
						return;
					}
					if (name === "thinking") {
						// pi's `/thinking` picker is TUI-only, but the extension API can read and set
						// the level directly; the value is clamped to the current model's capability.
						const cur = thinkingLevelNow(ctx) || tt(lang, "unknown");
						const options = THINKING_LEVELS.join(" / ");
						if (!rest) {
							reply(res, "say", tt(lang, "thinking_now", cur, options), req);
							return;
						}
						const want = rest.toLowerCase();
						if (!THINKING_LEVELS.includes(want)) {
							reply(res, "say", tt(lang, "thinking_bad", rest, options), req, 400);
							return;
						}
						let applied = want;
						try {
							pi.setThinkingLevel(want as any);
							applied = thinkingLevelNow(ctx) || want;
						} catch (err) {
							reply(res, "say", tt(lang, "failed", String(err)), req, 400);
							return;
						}
						reply(res, "say", applied === want
							? tt(lang, "thinking_set", applied)
							: tt(lang, "thinking_clamped", applied, want), req);
						return;
					}
					if (TUI_ONLY_COMMANDS.has(name)) {
						reply(res, "say", tt(lang, "tui_only"), req, 400);
						return;
					}
				}
				const rawDeliver = (fields.get("deliverAs") ?? "").trim().toLowerCase();
				const deliverAs = rawDeliver === "follow-up" ? "followup" : rawDeliver;
				if (deliverAs && !["steer", "followup", "queue"].includes(deliverAs)) {
					reply(res, "say", tt(lang, "bad_deliver"), req, 400);
					return;
				}
				if (ctx.isIdle()) {
					const payload = contentFor(hasImages ? clipped : slashMapped(clipped), images);
					try {
						await pi.sendUserMessage(payload, hasImages ? undefined : { expandPromptTemplates: true });
					} catch (err) {
						// a run can start between the idle check and the send; sendUserMessage
						// rejects without deliverAs in that case. Retry as steer for text and
						// images alike; surface the original error only if that also fails.
						if (!hasImages && clipped.startsWith("/")) throw err;
						try {
							await pi.sendUserMessage(payload, { deliverAs: "steer" });
						} catch {
							throw err;
						}
					}
					reply(res, "say", tt(lang, "sent"), req);
					return;
				}
				// Busy + explicit steer: pi injects the message after the current
				// assistant turn (before the next model call) instead of waiting for the
				// run to settle like the editable box queue does.
				if (deliverAs === "steer") {
					// pi only expands skills/prompt templates on idle sends. Steering a
					// `/skill:...` (or any slash command) would hand the literal text to the
					// model while claiming "steered"; reject loudly so it stays in the queue.
					if (!hasImages && clipped.startsWith("/")) {
						reply(res, "say", tt(lang, "busy_slash", clipped.split(/\s+/)[0] || "/"), req, 400);
						return;
					}
					const payload = contentFor(hasImages ? clipped : slashMapped(clipped), images);
					try {
						await pi.sendUserMessage(payload, { deliverAs: "steer" });
					} catch (err) {
						reply(res, "say", tt(lang, "failed", err instanceof Error ? err.message : String(err)), req, 400);
						return;
					}
					reply(res, "say", tt(lang, "steered"), req);
					return;
				}
				// Busy default / followUp / queue: join the box's queue instead of pi's
				// unreadable one, so the message can be seen, edited, reordered and
				// dropped from the page.
				enqueue(clipped, lang, images);
				reply(res, "say", tt(lang, "queued_n", queue.length), req);
				return;
			}
			if (action === "continue" || action === "review" || action === "execute") {
				const now = Date.now();
				const prev = lastFired.get(action) ?? 0;
				if (now - prev < DEDUPE_MS) {
					reply(res, action,
						tt(lang, "dedupe", Math.round((DEDUPE_MS - (now - prev)) / 1000)), req);
					return;
				}
				lastFired.set(action, now);
				try {
					const msg = await send(action, lang);
					reply(res, action, msg, req);
				} catch (err) {
					lastFired.delete(action);
					throw err;
				}
				return;
			}
			res.writeHead(404, { "Content-Type": "text/html; charset=utf-8" });
			res.end(html(tt(lang, "unknown_action"), `<p>${tt(lang, "unknown_action")}</p>`));
		} catch (err) {
			const msg = err instanceof Error ? err.message : String(err);
			reply(res, "error", tt(lang, "failed", msg), req, 500);
		}
	};

	/** What the page's input box can be completed to. One shape, two layers:
	 *  `/mo` → command names, `/model d` → the models this session may switch to.
	 *  The bridge is the only side that knows either (the model registry and the
	 *  registered extension/prompt/skill commands live in this process), which is why
	 *  the list is served here and not derived in the viewer. */
	const suggest = (raw: string, lang: Lang, offset = 0, limit = 20) => {
		const start = Math.max(0, Math.floor(Number.isFinite(offset) ? offset : 0));
		const size = Math.min(50, Math.max(1, Math.floor(Number.isFinite(limit) ? limit : 20)));
		const empty = { items: [] as { label: string; desc: string; insert: string; group?: string }[], total: 0, offset: start, limit: size, hasMore: false };
		const m = raw.replace(/^\s+/, "").match(/^\/([a-z0-9:_-]*)([\s\S]*)$/i);
		if (!m) return empty;
		const name = m[1].toLowerCase();
		const rest = m[2];
		if (!/\s/.test(rest)) {
			// the command name is still being typed: no space yet, so no argument
			const out: { label: string; desc: string; insert: string; group?: string }[] = [];
			for (const c of COMMAND_SUGGESTIONS) {
				if (!c.name.startsWith(name)) continue;
				out.push({ label: "/" + c.name, desc: tt(lang, c.desc), insert: "/" + c.name + (c.arg ? " " : ""), group: "builtin" });
			}
			let registered: { name?: string; description?: string }[] = [];
			try {
				// absent on an older runtime, and it throws once the runner is shut down
				registered = typeof pi.getCommands === "function" ? pi.getCommands() : [];
			} catch {
				registered = [];
			}
			for (const c of registered) {
				const cname = String(c?.name ?? "");
				// eink: is this bridge's own namespacing of the bare commands above
				if (!cname || cname.startsWith("eink:")) continue;
				if (!cname.toLowerCase().startsWith(name)) continue;
				if (out.some((it) => it.label === "/" + cname)) continue;
				const source = String((c as { source?: string } | null)?.source ?? "");
				const group = source === "skill" ? "skill" : source === "prompt" ? "prompt" : "extension";
				out.push({ label: "/" + cname, desc: String(c?.description ?? ""), insert: "/" + cname + " ", group });
			}
			const total = out.length;
			return { items: out.slice(start, start + size), total, offset: start, limit: size, hasMore: start + size < total };
		}
		// Only /model has an argument list to offer: the other commands take free text
		// or nothing, and pi exposes no argument enumeration for skills/templates.
		if (name !== "model") return empty;
		const arg = rest.trim().toLowerCase();
		const cur = ctx?.model ? modelLabel(ctx.model) : "";
		const pool = availableModels(ctx).map((mdl) => ({
			id: String(mdl.id ?? "?"),
			provider: String(mdl.provider ?? "?"),
			full: modelLabel(mdl),
		}));
		// the argument already names one model: nothing left to choose from, and a list
		// that keeps offering the one that was just tapped cannot be put away
		if (arg && pool.some((x) => x.full.toLowerCase() === arg || x.id.toLowerCase() === arg)) return empty;
		const hits = pool.filter((x) => !arg || x.full.toLowerCase().includes(arg));
		const total = hits.length;
		if (start >= total) return { ...empty, total };
		// the model in use first: it is what the reader is most likely to compare against
		const ordered = hits.filter((x) => x.full === cur).concat(hits.filter((x) => x.full !== cur));
		const slice = ordered.slice(start, start + size);
		const out = slice.map((x) => ({
			label: x.id,
			desc: x.full === cur ? tt(lang, "suggest_current") + " · " + x.provider : x.provider,
			insert: "/model " + x.full + " ",
			group: "model",
		}));
		const hasMore = start + slice.length < total;
		if (hasMore) {
			// a row with no insert: the page renders it as text, not as a tap target
			out.push({ label: "", desc: tt(lang, "suggest_more", total - start - slice.length), insert: "", group: "model" });
		}
		return { items: out, total, offset: start, limit: size, hasMore };
	};

	const requestHandler = (req: IncomingMessage, res: ServerResponse) => {
		const url = new URL(req.url ?? "/", "http://localhost");
		const ip = clientIp(req);
		const lang = langOf(req);
		const path = url.pathname;
		const action = path.startsWith("/act/") ? path.slice(5) : "";

		const refused = gate(ip, action, path, req.socket.localAddress ?? "", undefined, lang);
		if (refused) {
			if (wantsJson(req) || path === "/state") {
				reply(res, action || "state", refused, req, 403);
			} else {
				res.writeHead(403, { "Content-Type": "text/html; charset=utf-8" });
				res.end(html(tt(lang, "refused"),
					`<p>${tt(lang, "refused")}: ${escAttr(refused)} (${escAttr(ip || "unknown")})</p>`));
			}
			return;
		}

		const uas = uaAllowList();
		const ua = (req.headers["user-agent"] ?? "").toLowerCase();
		if (uas.length > 0 && !isLoopback(ip) && !uas.some((a) => ua.includes(a))) {
			res.writeHead(403, { "Content-Type": "text/html; charset=utf-8" });
			res.end(html(tt(lang, "refused"),
				`<p>${tt(lang, "refused")}: user agent not in the allow list</p>`));
			return;
		}

		const want = token();
		if (!want) {
			res.writeHead(503, { "Content-Type": "text/html; charset=utf-8" });
			res.end(html(tt(lang, "missing_token"),
				`<p>${tt(lang, "missing_token")}: ~/.pi/eink/token</p>`));
			return;
		}

		const hasCookie = cookies(req)[COOKIE] === want;
		if (!hasCookie) {
			if (url.searchParams.get("k") !== want) {
				res.writeHead(403, { "Content-Type": "text/html; charset=utf-8" });
				res.end(html(tt(lang, "unauthorized"),
					`<p>${tt(lang, "unauthorized")}: ?k=&lt;token&gt;</p>`));
				return;
			}
			res.setHeader("Set-Cookie", `${COOKIE}=${want}; Path=/; Max-Age=2592000; HttpOnly; SameSite=Lax`);
		}

		if (path === "/state") {
			const respond = (bg: BgTask[]) => {
				const usage = ctx?.getContextUsage();
				const ask = [...askOpen.values()]
					.sort((a, b) => a.at - b.at)
					.map((q) => ({ toolCallId: q.toolCallId, questions: q.questions, at: q.at }));
				const body = JSON.stringify({
					idle: ctx ? ctx.isIdle() : true,
					ask,
					bg,
					// pending = pi's own queue (TUI typing, steers): not readable here
					pending: ctx ? ctx.hasPendingMessages() : false,
					// queued = the box's queue, which the page renders and edits
					queued: queue.length,
					// spawn = "/act/new" opens a window elsewhere instead of moving this
					// process: a bridge without it must not be offered the button
					spawn: true,
					// image = this build understands the image/mime fields on /act/say; the
					// viewer refuses to send an upload to an older bridge instead of letting
					// it answer "没有输入内容"
					image: true,
					armed,
					model: ctx?.model ? `${ctx.model.provider}/${ctx.model.id}` : null,
					thinking: ctx?.thinkingLevel ?? null,
					context: usage ? { tokens: usage.tokens, window: usage.contextWindow, percent: usage.percent } : null,
					uiPrompt: uiPrompt ? { active: true, ...uiPrompt } : null,
					uiDialog: uiDialog ? { ...uiDialog } : null,
					// Defensive: if a compaction/retry end event was ever lost (or a manual
					// /compact has no agent_settled follow-up), an idle session must not
					// report compacting/retrying for ever.
					phase: ((runPhase === "compacting" || runPhase === "retrying")
						&& !inAgentRun && !runStarted && ctx && ctx.isIdle()) ? "idle" : runPhase,
					liveText,
					liveTextKind,
					toolText,
					runStartedAt,
					compactError: lastCompactError,
					trusted: (() => {
						try {
							const fn = (ctx as unknown as { isProjectTrusted?: () => boolean } | null)?.isProjectTrusted;
							return typeof fn === "function" && ctx ? Boolean(fn.call(ctx)) : null;
						} catch {
							return null;
						}
					})(),
					resources: resourceSummary(),
					protocol: BRIDGE_PROTOCOL,
					features: BRIDGE_FEATURES,
				});
				res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
				res.end(body);
			};
			if (bgPresent()) {
				void bgTasks().then((bg) => {
					try {
						respond(bg);
					} catch {
						// client went away while the status round-trip was pending
					}
				});
			} else {
				respond([]);
			}
			return;
		}

		if (req.method === "GET" && path === "/queue") {
			// Read by the viewer, which renders the page. Kept out of /state: that one is
			// polled every 1.2 s and only needs the count.
			const body = JSON.stringify({
				items: queue.map((item) => ({
					i: item.i, text: item.text, at: item.at,
					...((item.images?.length ?? 0) > 0 ? { image: true } : {}),
				})),
				pending: ctx ? ctx.hasPendingMessages() : false,
				armed,
			});
			res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
			res.end(body);
			return;
		}

		if (req.method === "GET" && path === "/suggest") {
			// Read while the reader types in the page's box. Kept off /state: that one is
			// polled every 1.2 s and must not carry a command list. `offset`/`limit` let
			// clients page through large model pools; absent means the first 20.
			const offset = Number(url.searchParams.get("offset") ?? 0);
			const limit = Number(url.searchParams.get("limit") ?? 20);
			const body = JSON.stringify(suggest(url.searchParams.get("q") ?? "", lang,
				Number.isFinite(offset) ? offset : 0, Number.isFinite(limit) ? limit : 20));
			res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
			res.end(body);
			return;
		}

		if (req.method === "GET" && path === "/bglog") {
			const id = (url.searchParams.get("id") ?? "").trim();
			const rawMax = Number(url.searchParams.get("max") ?? 8000);
			const maxBytes = Math.min(32000, Math.max(200, Number.isFinite(rawMax) ? Math.floor(rawMax) : 8000));
			if (!id) {
				res.writeHead(400, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
				res.end(JSON.stringify({ ok: false, msg: tt(lang, "bg_bad_id") }));
				return;
			}
			void bgRequest("logs", { taskId: id, maxBytes, tail: true }, 1500).then((resp) => {
				try {
					if (!resp || resp.ok !== true || !resp.result || typeof resp.result !== "object") {
						const msg = resp && typeof resp.error === "string" ? resp.error : tt(lang, "bg_logs_fail");
						res.writeHead(404, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
						res.end(JSON.stringify({ ok: false, msg }));
						return;
					}
					const text = String((resp.result as Record<string, unknown>).text ?? "");
					res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
					res.end(JSON.stringify({ ok: true, id, text }));
				} catch {
					// client gone
				}
			});
			return;
		}

		if (req.method === "GET" && path === "/") {
			const direct = (req.headers.host ?? "").replace(/:\d+$/, "");
			if (!HOST_OK.test(direct)) {
				res.writeHead(400, { "Content-Type": "text/html; charset=utf-8" });
				res.end(html(tt(lang, "bad_host"), "<p>bad host</p>"));
				return;
			}
			res.writeHead(302, { Location: `http://${direct}:${VIEWER_PORT}/` });
			res.end();
			return;
		}

		if (path.startsWith("/done/")) {
			const key = path.slice(6);
			const msg = url.searchParams.get("m") ?? "";
			res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
			res.end(html(tt(lang, "done"),
			`<p>${escAttr(msg)}</p><p><a href="/">${tt(lang, "back")}</a></p>`));
			return;
		}

		if (req.method !== "POST" && action) {
			res.writeHead(405, { "Content-Type": "text/html; charset=utf-8" });
			res.end(html(tt(lang, "method"), `<p>${tt(lang, "post_only")}</p>`));
			return;
		}

		if (req.method === "POST") {
			// Image uploads (phone → viewer → bridge) carry a base64 JPEG in the form;
			// everything else keeps the old 8 KB cap. Over the cap is a visible 413, not
			// a silently truncated form.
			// Form-text actions carry up to 2000 chars per field, which URL-encodes to
			// ~18 KB for Chinese; 8 KB silently truncated queue/answer submissions.
			const limit = action === "say" ? SAY_BODY_MAX
				: (action === "answer" || action === "uianswer" || action === "qadd" || action === "qedit") ? 131_072 : 8192;
			const chunks: Buffer[] = [];
			let size = 0;
			let tooBig = false;
			req.on("data", (chunk: Buffer) => {
				size += chunk.length;
				if (size <= limit) chunks.push(chunk);
				else tooBig = true;
			});
			req.on("end", () => {
				if (tooBig && (action === "say" || action === "answer" || action === "uianswer" || action === "qadd" || action === "qedit")) {
					reply(res, action, tt(lang, action === "say" ? "photo_big" : "too_big"), req, 413);
					return;
				}
				void handle(action, res, req, Buffer.concat(chunks).toString("utf8"));
			});
			return;
		}
		void handle(action, res, req);
	};

	// Resolves false when this process must run without a bridge, so the caller can
	// tell the user instead of leaving them wondering why the Kindle page is dead.
	const listen = (attempt = 0, offset = 0): Promise<boolean> =>
		new Promise((resolve, reject) => {
			// An explicit EINK_BRIDGE_PORT is a preference, not a pin: if it is taken the
			// bridge still walks forward instead of disabling itself for the session.
			const targetPort = (PORT || preferredPort()) + offset;
			const srv = createServer(requestHandler);
			srv.on("error", (err: NodeJS.ErrnoException) => {
				if (err.code !== "EADDRINUSE") {
					reject(err);
					return;
				}
				// Reload closes the old socket asynchronously, so a fresh runtime can briefly race it.
				try {
					srv.close();
				} catch {
					// never listened
				}
				// Someone else holds this port: another session (hash collision) or our own
				// stale socket from before /reload. Walk forward a few ports first, then
				// retry the same one a bounded number of times — never unbounded, because
				// session_start AWAITS this promise and an endless retry hangs /reload.
				if (offset < 12) {
					setTimeout(() => {
						void listen(attempt, offset + 1).then(resolve, reject);
					}, 120);
					return;
				}
				if (attempt >= MAX_LISTEN_ATTEMPTS) {
					logBridge(`no free bridge port in ${BASE_PORT}-${BASE_PORT + PORT_SPAN + 12}; bridge disabled here`);
					resolve(false);
					return;
				}
				setTimeout(() => {
					void listen(attempt + 1, 0).then(resolve, reject);
				}, Math.min(250 * (attempt + 1), 3000));
			});
			srv.listen(targetPort, BIND, () => {
				server = srv;
				boundPort = targetPort;
				publishState();
				resolve(true);
			});
		});

	const readRegistry = (): Record<string, unknown> => {
		try {
			return JSON.parse(readFileSync(REGISTRY_FILE, "utf8")) as Record<string, unknown>;
		} catch {
			return {};
		}
	};

	/** Delete only entries this very extension instance published.
	 *
	 *  `/reload` replaces the extension *inside the same process*, so the old
	 *  instance's shutdown ran with the same pid as the new instance and wiped the
	 *  entry the new one had just written. The reader then saw "this session is not
	 *  running" for up to a minute, on a session that was answering.
	 */
	const INSTANCE = `${process.pid.toString(36)}-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;

	const writeRegistry = (mutate: (reg: Record<string, unknown>) => void, own?: string) => {
		// The temp name must be per process: with one shared "bridges.json.tmp" two
		// heartbeats could interleave and one of them would lose its entry - the
		// registry is how the page decides "running" vs "read-only view".
		const tmp = `${REGISTRY_FILE}.${process.pid}.tmp`;
		for (let attempt = 0; attempt < 3; attempt += 1) {
			const reg = readRegistry();
			mutate(reg);
			try {
				writeFileSync(tmp, JSON.stringify(reg, null, 2));
				renameSync(tmp, REGISTRY_FILE);
			} catch {
				continue; // registry is best effort; the viewer falls back to no bridges
			}
			if (!own) return;
			// Another session's heartbeat may have written a snapshot taken before ours
			// landed, dropping our key. Merge again rather than staying invisible.
			if (readRegistry()[own]) return;
		}
	};

	const sessionKey = () => ctx?.sessionManager.getSessionId() ?? "unknown";

	const preferredPort = () => {
		if (PORT) return PORT;
		const id = sessionKey();
		let h = 0;
		for (let i = 0; i < id.length; i++) h = (h * 31 + id.charCodeAt(i)) % 100000;
		return BASE_PORT + (h % PORT_SPAN);
	};

	const publishState = () => {
		if (!ctx) return;
		const nextId = sessionKey();
		const previousId = publishedSessionId;
		const payload = {
			sessionId: nextId,
			sessionFile: ctx.sessionManager.getSessionFile() ?? null,
			port: boundPort || PORT,
			pid: process.pid,
			cwd: ctx.cwd ?? null,
			updatedAt: new Date().toISOString(),
			instance: INSTANCE,
		};
		try {
			writeFileSync(STATE_FILE, JSON.stringify(payload, null, 2));
		} catch {
			// non-fatal
		}
		writeRegistry((reg) => {
			if (previousId && previousId !== nextId) {
				const old = reg[previousId] as { instance?: string; pid?: number } | undefined;
				if (old?.instance === INSTANCE || (!old?.instance && old?.pid === process.pid)) {
					delete reg[previousId];
				}
			}
			reg[nextId] = payload;
		}, nextId);
		publishedSessionId = nextId;
	};

	pi.registerCommand("eink:fork", {
		description: "Kindle: fork this session at an entry (new session, original kept)",
		handler: async (_args, cctx) => {
			const pending = forkRequest;
			if (!pending) return;
			forkRequest = null;
			if (!cctx.isIdle()) {
				// Idle at the HTTP check but a run started before the command was dispatched.
				pending.resolve({ ok: false, code: 409, msg: tt(pending.lang === "en" ? "en" : "zh", "fork_busy") });
				return;
			}
			let sessionId = "";
			let sessionFile = "";
			let cancelled = false;
			try {
				const result = await cctx.fork(pending.entryId, {
					position: pending.position,
					withSession: async (nextCtx) => {
						try {
							sessionId = String(nextCtx.sessionManager.getSessionId() ?? "");
							sessionFile = String(nextCtx.sessionManager.getSessionFile() ?? "");
						} catch {
							// keep empty; viewer can still resolve the new bridge later
						}
					},
				});
				cancelled = Boolean(result?.cancelled);
				pending.resolve(cancelled
					? { ok: false, cancelled: true, code: 409, msg: tt(pending.lang === "en" ? "en" : "zh", "fork_cancelled") }
					: { ok: true, sessionId, sessionFile });
			} catch (err) {
				pending.resolve({ ok: false, code: 400, msg: String((err as { message?: string })?.message ?? err) });
			}
		},
	});
	pi.registerCommand("eink:reload", {
		description: "Kindle: reload extensions, skills, prompts, themes",
		// the reply has to flush before the runtime (and this HTTP server) is replaced
		handler: async (_args, cctx) => {
			setTimeout(() => void cctx.reload(), 600);
		},
	});
	pi.registerCommand("eink:compact", {
		description: "Kindle: compact the session context",
		handler: async (args, cctx) => {
			const custom = args.trim();
			cctx.compact(custom ? { customInstructions: custom } : {});
		},
	});
	pi.registerCommand("eink:quit", {
		description: "Kindle: quit this pi session",
		handler: async (_args, cctx) => {
			setTimeout(() => cctx.shutdown(), 600);
		},
	});

	pi.on("ui_prompt_start", async (event) => {
		const rec = (event && typeof event === "object" ? event : {}) as Record<string, unknown>;
		const rawKind = typeof rec.kind === "string" ? rec.kind.trim().toLowerCase() : "";
		const kind = ["select", "confirm", "input", "editor", "custom"].includes(rawKind) ? rawKind : "custom";
		const title = typeof rec.title === "string" ? rec.title.trim().slice(0, 200) : "";
		uiPrompt = { kind, title, at: Date.now() };
	});

	pi.on("ui_prompt_end", async () => {
		uiPrompt = null;
	});

	pi.on("session_start", async (event, sessionCtx) => {
		ctx = sessionCtx;
		uiPrompt = null;
		uiDialog = null;
		uiDialogAnswer = null;
		installUiDialogBridge((sessionCtx as unknown as { ui?: unknown } | null)?.ui);
		// The queue is on disk, so it outlives the extension instance: load it, and arm
		// delivery only when this is a reload (the reader was mid-flight and expects the
		// messages to keep flowing). A resumed session shows the leftovers on the queue
		// page instead of running them: three messages queued before a crash must not
		// execute by themselves a week later.
		armed = event?.reason === "reload";
		failedQueueIds.clear();
		runPhase = "idle";
		clearLiveText();
		runStartedAt = null;
		inAgentRun = false;
		lastCompactError = null;
		resourcesCache = null;
		const restored = loadQueue();
		if (restored > 0 && armed) void deliverNext();
		if (server) {
			// a new session in this process: the registry must name the new id and drop
			// the old one, or the picker offers a session whose buttons act on this one
			if (restored > 0) saveQueue();
			publishState();
			return;
		}
		const bound = await listen();
		if (!bound) {
			if (sessionCtx.hasUI) {
				sessionCtx.ui.notify(
					`eink bridge 没抢到端口 ${BASE_PORT}-${BASE_PORT + PORT_SPAN + 12}，本会话没有 Kindle 按钮`,
					"warning",
				);
			}
			return;
		}
		if (!heartbeat) {
			// keep bridge.json fresh: safety-gate treats a stale entry as "no bridge"
			heartbeat = setInterval(publishState, 60_000);
			heartbeat.unref?.();
		}
		if (!queuePump) {
			queuePump = setInterval(() => {
				if (armed && queue.length > 0 && !delivering && !runStarted && ctx?.isIdle()) void deliverNext();
			}, QUEUE_PUMP_MS);
			queuePump.unref?.();
		}
	});

	// Streaming assistant text is not in the session JSONL until message_end (pi only
	// persists finalized messages). Capture text deltas from message_update so the App
	// can render the decision text above the activity card while the run is live.
	pi.on("message_start", async (event) => {
		const role = (event as { message?: { role?: unknown } } | null)?.message?.role;
		if (role === "user" || role === "assistant") clearLiveText();
	});
	pi.on("message_update", async (event) => {
		const message = (event as { message?: { role?: unknown } } | null)?.message;
		if (!message || message.role !== "assistant") return;
		const info = assistantTextInfo(message);
		liveText = info.text;
		liveTextKind = info.kind;
	});
	pi.on("message_end", async (event) => {
		const message = (event as { message?: { role?: unknown; content?: unknown } } | null)?.message;
		if (!message || message.role !== "assistant") return;
		// Finalized text/toolCall blocks live in the transcript; drop the streaming tail.
		clearLiveText();
	});
	// Bash streams partial stdout/stderr through tool_execution_update. Expose only
	// the tail so the App card can roll real tool output bottom-up like the TUI.
	pi.on("tool_execution_start", async (event) => {
		const rec = (event && typeof event === "object" ? event : {}) as { toolCallId?: unknown };
		toolTextId = typeof rec.toolCallId === "string" ? rec.toolCallId : "";
		toolText = "";
	});
	pi.on("tool_execution_update", async (event) => {
		const rec = (event && typeof event === "object" ? event : {}) as {
			toolCallId?: unknown;
			partialResult?: unknown;
		};
		const text = toolPartialText(rec.partialResult);
		if (!text) return;
		if (typeof rec.toolCallId === "string" && rec.toolCallId) toolTextId = rec.toolCallId;
		toolText = text.slice(-8000);
	});
	pi.on("tool_execution_end", async (event) => {
		const rec = (event && typeof event === "object" ? event : {}) as { toolCallId?: unknown };
		const id = typeof rec.toolCallId === "string" ? rec.toolCallId : "";
		if (!id || id === toolTextId) {
			toolText = "";
			toolTextId = "";
		}
	});

	// The queue's delivery point: one message per settled run. `aborted` is ignored on
	// purpose - an abort clears the queue in the stop handler, and pi's own abort rule
	// ("continue queued messages") is not what a panic button should do here.
	pi.on("agent_start", async () => {
		runStarted = true;
		inAgentRun = true;
		runPhase = "running";
		clearLiveText();
		runStartedAt = Date.now();
	});

	// agent_end is not final: retries, auto-compaction, queued follow-ups and
	// settle hooks can still run. Only agent_settled returns to idle.
	pi.on("agent_end", async () => {
		if (runPhase !== "compacting") runPhase = "settling";
	});

	pi.on("agent_before_settle", async () => {
		if (runPhase !== "compacting") runPhase = "settling";
	});

	pi.on("session_before_compact", async () => {
		runPhase = "compacting";
		lastCompactError = null;
	});

	pi.on("session_compact", async (event) => {
		const willRetry = Boolean((event as { willRetry?: boolean } | null)?.willRetry);
		if (willRetry) runPhase = "retrying";
		else if (inAgentRun) runPhase = "running";
		else runPhase = "idle";
	});

	pi.on("session_compact_failed", async (event) => {
		const rec = (event && typeof event === "object" ? event : {}) as { errorMessage?: unknown; aborted?: unknown; willRetry?: unknown };
		lastCompactError = typeof rec.errorMessage === "string" && rec.errorMessage
			? rec.errorMessage
			: (rec.aborted === true ? "" : "compaction failed");
		if (rec.willRetry === true) runPhase = "retrying";
		else if (inAgentRun) runPhase = "running";
		else runPhase = "idle";
	});

	pi.on("agent_settled", async () => {
		runStarted = false;
		inAgentRun = false;
		runPhase = "idle";
		clearLiveText();
		runStartedAt = null;
		uiPrompt = null;
		await deliverNext();
	});

	pi.on("session_shutdown", async () => {
		if (heartbeat) {
			clearInterval(heartbeat);
			heartbeat = null;
		}
		if (queuePump) {
			clearInterval(queuePump);
			queuePump = null;
		}
		// the queue file is written on every mutation; this only flushes the last state
		saveQueue();
		ctx = null;
		clearLiveText();
		uiPrompt = null;
		uiDialog = null;
		uiDialogAnswer = null;
		try {
			const state = JSON.parse(readFileSync(STATE_FILE, "utf8"));
			if (state.pid === process.pid) unlinkSync(STATE_FILE);
		} catch {
			// already gone
		}
		writeRegistry((reg) => {
			for (const [key, value] of Object.entries(reg)) {
				const entry = value as { pid?: number; instance?: string };
				// An entry without an instance predates this field: fall back to pid.
				if (entry?.instance === INSTANCE || (!entry?.instance && entry?.pid === process.pid)) {
					delete reg[key];
				}
			}
		});
		if (server) {
			server.close();
			server = null;
		}
	});
}
