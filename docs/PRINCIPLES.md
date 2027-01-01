# Design Principles

The durable decision rules for pi-eink (Pi Work control plane), in priority
order. When two principles conflict, the earlier one wins. Agents: load this
file before proposing options on any tradeoff. Humans approve changes to this
file. These rules restate decisions already fixed in `AGENTS.md` (invariants,
hard constraints) so they can be cited by ID; `AGENTS.md` remains the longer
form.

## P1 — 门禁先于功能

**Rule:** When a change has no machine check that would turn red if the change
were wrong, we hold the change instead of relying on review or on a demo.
**Because:** every regression this project recorded (lazy-row tests, validator
regex, archive wiped by a fixture reset) was caught by a gate, none by reading.
**Example:** Step 2 batch 1 wrote the red tests and the G1 assertions beside the
viewer code; `scripts/gates/mutate_check.py` proves the gate turns red when the
audit field or the archive call is removed.

## P2 — 身份与能力分开，只读必须零副作用

**Rule:** If a read-only device could trigger a real action or reveal a
credential, we refuse before the action handler (403, zero downstream calls)
even when that costs a feature on that device.
**Because:** capability, not identity, decides what a network can do; a readonly
session that can still act is not readonly.
**Example:** `POST /autoloop/cards/{id}/answer` from readonly caps → 403 before
the handler (not audited), hub receives zero requests; `link/ref/about/fyi`
never reach `/api/v1`.

## P3 — 凭证与原文不落盘

**Rule:** When debuggability conflicts with leaving secrets or raw decision text
on disk, we store hashes, byte counts and paths, never the values.
**Because:** audit and history files are local and copyable; a hash lets us
reconcile a request without turning the log into a second copy of the secret.
**Example:** the hub owner key is read from `owner_key_path` on each call and
never logged; `~/.pi/eink/audit.log` stores `textSha256`/`textBytes` only; the
ASC issuer lives in a shell variable read from `/tmp/asc.jwt`, never in docs.

## P4 — 契约同步，缺一不算完成

**Rule:** If an `/api/v1` field, status code or header changes without
`openapi.json`, `schemas.json`, `NATIVE_API_V1.md` and `test_contract.py`
updated in the same change, the change is not done.
**Because:** the native App ships separately from the viewer; the four contract
files are the only thing both sides can be checked against.
**Example:** Step 2 added `result/lineId/lineName` (keys 20/12), `X-Request-Id`,
413 `too_large` and `historyCount` in all four places plus PiKit decode tests.

## P5 — 桥在 pi 进程内，viewer 独立且只读会话文件

**Rule:** When a feature needs something only an in-process pi extension can do
(`sendUserMessage`, `abort`, queue, approvals), we extend the in-process bridge
rather than let an external process fake it, and we never change hub/pi config
to make a gate pass.
**Because:** pi crashes must not take the dashboard down, and the viewer must
stay a reader; crossing that line moves actions into a process with no session
context.
**Example:** autoloop answers are proxied by the viewer with the owner key and
executed inside the pi process; agent-autoloop hub config and rules are
untouched (nac hub stays off-limits).

## P6 — 回滚只停新增，不删历史

**Rule:** When a rollback would delete audit, archive or snapshot data, we stop
writing or rename (quarantine) instead of deleting.
**Because:** the audit and the brief archive are the evidence later goals (G4,
G6) are judged on; deleting them to "roll back" destroys the measurement window.
**Example:** spec §11: rollback reverts code only; `audit.log` and
`supervisor/history/` are kept; new fields stay optional so an old App ignores
them and a new App defaults on an old server.

## P7 — 机器证据优先于人工断言

**Rule:** When a claim of "done / passed / shipped" is needed, a single green
gate log, a version stamp read back from the running service, or an ASC
readback wins over reasoning, partial runs or a successful upload message.
**Because:** partial runs and optimistic logs have produced false "pass" claims
before (locked phone, stale viewer, `altool UPLOAD SUCCEEDED`).
**Example:** "ALL GATES GREEN" must come from one `scripts/native_gate.sh` log;
viewer deploy is proven by `healthz=200` + `rev:` == HEAD; a locked device is
reported as not run, never as passed.

## P8 — 组合设计系统，不新造样式

**Rule:** When a UI need can be met by composing DesignSystem tokens and
components, we compose; a genuinely new token or component ships only with
`DESIGN.md` updated and G8 green.
**Because:** the frozen design system is what keeps ten parallel sessions from
producing ten visual dialects; passing G8 alone does not prove composition.
**Example:** the autoloop recent rows got their outcome line as a `detail` slot
on `DSListRow` (registered in `DESIGN.md`) instead of a hand-built row.

## P9 — 新 App 必须能在旧 server 上工作

**Rule:** If a new client field has no documented default for a server that
predates it, the field does not ship.
**Because:** the App is distributed through TestFlight/Sparkle and the viewer is
deployed separately; a missing key must degrade, never crash or show a false
zero.
**Example:** `result`/`lineId`/`lineName` default to `""`, `historyCount` to
nil and renders as「未知」(not 0); `Localization.swift` keeps every new key in
both zh and en.

## Changelog

- 2027-01-01 — Initial set, extracted from `AGENTS.md` invariants and the
  Step 2 spec's decided decisions; approved by wangke on 2027-01-01 together
  with `docs/GOALS.md`.
