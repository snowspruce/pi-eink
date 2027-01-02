# 控制平面 Step 2：可验证控制底座（spec v2，审查修正版）

> 状态：v2 已拍板（§12 四项于 2027-01-01 全部选定）；批次 1（WP0 + WP4 + WP2）、批次 2 的 WP1a（声明 + manual 当前值 + 派生 + App「目标」区块）与批次 3（WP3：卡片 ↔ 业务线映射 + 每日快照 + App 入口）已实现（2027-01-01）；批次 4 的 WP1b（脚本取数，默认关闭）与 Spike S1 已完成（2027-01-02，Spike 结论见 §8）。日期：2027-01-02；**2027-01-02 晚 owner 暂停 Step 2 其余工作（G2 等在重新开启前不推进）**，生产台账 11/12 目标值已按证据填入，后续方向见 `docs/research/2027-01-02-autonomous-execution.md`。
> v1 → v2：经 kimi-k3.1-pro 独立审查（6 Critical / 17 Important / 5 Minor，判定 With fixes）后全文修订，逐条对照见 §15。
> 依据：`docs/research/2027-01-01-control-plane-step2.md`（基线与判定）。
> 上游：会话 `01a2ba57` 第 34 轮「五层控制平面」+ 第 35 轮对 `AUTOLOOP_SPEC.md` 的评价。
> Step 1 = `docs/AUTOLOOP_SPEC.md`（autoloop 卡片接入，已实现待上线）。本 spec 覆盖规划第 1 层（项目控制卡）最小版、第 3 层的审计与结果闭环、第 2 层的 brief 归档。

## 1. 目标与非目标

**一句话目标**：让每条业务线都有「目标值 + 取数方式 + 判定规则」并能被机器判定，让每一次拍板都能在 App 里看到执行结果与「谁拍的板」——为后续任何自动化（含自动修复闭环）提供可验收的底座。

**非目标（Step 2 不做）**：
- 统一 attention 归一、外部世界雷达、知识库检索、自动修复闭环试点 → Step 3+（后置依据是**范围与前置依赖**，不是基线已证明其价值低）
- `verify` 命令的自动执行、部署/回滚动作 → 只登记路径，不执行
- hub scoped token / 多机 hub（nac）→ 跨仓库提议
- 以「降低决策延迟」为目标（本样本不支持把它作为首要目标，见研究记录检查 A）
- OS 级只读沙箱：WP1b 的脚本执行边界只保证「**声明文件不能注入命令**」，不是只读沙箱（§4.2）

## 2. 基线（2027-01-01 快照 01:06 +0800，取数见研究记录 §2）

| 指标 | 基线 | 取数 |
|---|---|---|
| 具备完整目标声明的业务线 | **0 / 6**（`metrics` 非空 2 条且均为纯文本；`reviewedAt` 6/6 空） | `~/.pi/eink/portfolio.json` |
| hub 已决卡带执行结果 | 近 20 张 recentCards 中 **16 张**有 `result`（ask 6/8、notice 10/12；id 13、10 两张已决 ask 尚无结果）；App 可见 **0%**（D4 不透出） | hub `GET /v1/state` |
| 拍板审计含设备身份 | **0%**（hub 对 owner 密钥恒记 `by="本人"`） | `kernel/http.ts:32,215` |
| 卡片可归属业务线 | 近 20 张中 14 张带 `rule`、**6 张 `rule=null`（系统卡）**；`tags` 20/20 空；可映射 **0 / 14** | 同上 |
| supervisor 简报归档 | **0 份**；最近成功 2026-12-31 08:00:54（本地）；快照时 `lastError=supervisor_unavailable / bridge offline`（该字段由 preflight 与每次 watcher poll 写入，**不能据此推断「最近一次触发失败」**） | `~/.pi/eink/supervisor/` |
| hub run 执行回执 | **最新 80 条样本**（2026-12-30 09:29 ~ 12-31 09:36 UTC，`hasMore=true`，非 7 天全量）：done 70 / nothing 10；其中 **29 条 `zcode-desktop*` run 的 summary 全为「已发送到已有会话」**（投递即结束）；30/80 有 token usage；**80/80 无 cost**；`spending.week.missingCost=136/136` | hub `GET /v1/runs`（2 页） |
| 人答延迟 | ask 卡 decided-only **n=7，p50 0.85 min**，6 张 ≤1.6 min，尾部 17.9 / 197.4 min | 同上 |

## 3. 目标矩阵（metric / baseline / target / guardrail / method）

| ID | 指标 | 基线 | 目标（截止日） | 护栏 | 取数与判定 |
|---|---|---|---|---|---|
| **G1** | **schema 声明覆盖率**（名称已收窄：声明合法 ≠ 目标有业务意义） | 0/6 | 6/6 线各 ≥1 合法 goal；试点 `ai-caiwu`、`ai-crm` 各 ≥2 个**经 owner 审核**的 goal（2027-01-14） | 非法 goal fail-closed（该线 `goals=[]` + `goalsError`，不拖垮其它线）；`npm run test:viewer` 全绿 | `python3 scripts/gates/g_control_cards.py --portfolio ~/.pi/eink/portfolio.json` 输出 `declared/full/violations`；审核清单 = `viewer/testdata/control_cards/pilot-goals.json`（金标） |
| **G2** | **script goal 可判定率**（机器取数；manual 自报单独报告、不入本指标） | 0% | 试点两线**分别** ≥90%，连续 7 个日快照（2027-01-26；窗口自首个完整成功日起算） | 取数失败保留上次 `current` 并标 `error`；单脚本 ≤30s；空历史 fail-closed | `g_control_cards.py --portfolio … --state … --daily ~/.pi/eink/goals-daily`；`judgeable` = `current` 有限 ∧ `fresh` ∧ 最近一次取数成功；试点固定 `cadenceHours=24` |
| **G3** | 已决卡结果在 App 可见 | 0% | **100%**：API `recent`（≤10）中 hub 有 `result` 的卡在 recent 行显示结果摘要（2027-01-12） | recent 渲染**独立于**是否有 open 卡；默认显示 5 条、可展开到全部 10；仍不透出 `link/ref/about/fyi` | G1 断言 + XCUITest「有 open 卡时 recent 结果仍可见」 |
| **G4** | **拍板审计完整率** | 0% | **100%**：到达 autoloop POST 处理器的每个请求（含 400/413 提前返回）对应一行审计，`requestId` 与响应头一致（2027-01-12） | 日志不含 key/token/决策原文；**不声称不可抵赖**（本地文件可删改）；0600 + 轮转 | viewer 单测按请求数逐一对账；G1 断言 `! grep -q "Bearer "` 且结构化字段检查覆盖轮转后全部文件 |
| **G5** | **带规则卡片的业务线归属率** | 0/14 | **100%**：`rule` 非空的卡片映射到唯一业务线；`rule=null` 系统卡归「未分类」不入分母（2027-01-16） | conflict → `lineId=""` + `mappingError="conflict"` 且门禁红（不错误归因）；未分类卡照常显示 | `g_control_cards.py --cards ~/.pi/eink/autoloop-history.jsonl` 输出 `mapped/ruleBearing/unclassified/conflicts` |
| **G6** | supervisor 简报归档与日成功率 | 0 份 | 每次成功发布自动归档、保留 30 份；**30 个应触发日中成功 ≥90%**（截止 = 首个归档日起 30 天，预计 2027-02-10） | `scripts/eval_supervisor.py` 15 金标 15/15 不降；归档失败不阻塞发布 | `g_control_cards.py --supervisor ~/.pi/eink/supervisor`：按本地日期的应触发 slot 计算 `successDays/eligibleDays`，每天最多计一条（同日多档只报告 `maxPerDay`、不判红——App「立即运行」属正常使用），缺档即失败；冷启动无数据不得通过 |
| **G7** | 决策延迟（观察指标） | decided-only p50 0.85 min（n=7） | 不设目标；数据来自 §6 的每日卡片快照 + 审计日志，观察至 n≥20，不设期限 | — | `g_control_cards.py --cards` 输出 `latency.decided` |
| **G8** | 桌面 command run 执行回执率（观察指标） | 29/29 投递即结束 | Spike S1 后决定是否设目标；只统计 `zcode-desktop*` agent | — | hub `GET /v1/runs` 按 `agent` 前缀过滤 |

> 仓库目前无 `GOALS.md` / `PRINCIPLES.md`（`elemental.py check` FAIL）；本表经批准后落为 `docs/GOALS.md`。

## 4. WP1 — 项目控制卡

### 4.0 分期与开关

- **WP1a（默认交付）**：声明 + `manual` 当前值 + 状态派生 + App 展示。试点先用 manual 填值，验证指标是否稳定、是否值得承担脚本成本。
- **WP1b（默认关闭）**：`script` 取数执行。开关文件 `~/.pi/eink/goals.json`：`{"scriptEvaluation": false, "watcher": false}`，**每次求值前读取**（v2 原定「启动时读一次、重启生效」，实现改为逐次读取：关掉无需重启、下一轮即停，这对紧急停止更安全；打开后由下一次触发生效）。文件缺失/损坏/非对象/任一键不是字面 `true` 一律按关闭。人工审核脚本并显式置 `true` 后才执行。
- 执行入口：supervisor 触发前调用 `control_cards.refresh_due(srv)`（只看 `scriptEvaluation`）；常驻线程 `control_cards.start_watcher(srv)` 在 `server.main()` 启动一次，每 15 分钟（`EINK_GOALS_WATCHER_SECS`，fixture 置 1 秒）一轮，仅当 `scriptEvaluation` 与 `watcher` 同时为 true 才求值。到期规则：距上次成功超过 `cadenceHours`，或声明指纹变了；失败后 15 分钟内不重试。

### 4.1 声明（`portfolio.json`，line 增量字段）

```json
"goals": [{
  "id": "tenant-live", "label": "已上线租户数",
  "target": 2, "targetMax": null, "unit": "个", "direction": "up",
  "method": {"type": "script", "script": "tenant-live"},
  "verify": "scripts/gates/g_control_cards.py",
  "risk": "high", "cadenceHours": 24
}],
"autoloopRules": ["苏河汇钉钉群", "苏河汇钉钉群-分诊"]
```

| 字段 | 约束 |
|---|---|
| `id` | `^[a-z0-9][a-z0-9-]{0,40}$`，线内唯一；每线 ≤12 个 goal |
| `label` | 非空 ≤60 字 |
| `target` / `targetMax` | 有限数值（拒绝 bool/NaN/Inf，`|x| ≤ 1e15`，允许负数）；`direction=up\|down` 时 `targetMax` 必须为 null；`range` 时两者必填、`target ≤ targetMax`，**闭区间** |
| `unit` | ≤8 字，可空 |
| `direction` | `up`（current ≥ target）/ `down`（current ≤ target）/ `range` |
| `method.type` | `script` 或 `manual`；`manual` **禁止**带 `script`；`script` 名同 `id` 规则 |
| `verify` | 可选，仓库相对路径字符串，只登记不执行 |
| `risk` | `low` / `medium` / `high` |
| `cadenceHours` | 整数 1–720，默认 24；试点固定 24 |
| `autoloopRules` | 非空字符串数组，每项 ≤80 字，≤20 项；空数组 = 不映射 |

- `lineId` 新增校验 `^[a-z0-9][a-z0-9-]{0,40}$`（现有 6 条线均满足）；不满足的线不得声明 goal/script。
- 非法 goal（任一约束不满足）→ 整线 `goals=[]` 并带 line 级 `goalsError`；`autoloopRules` 非法 → 当空数组。未知键忽略。旧 App 忽略新增键。
- 错误分层：`goalsError`（line 级，仅解析/校验失败）；`GoalView.error`（goal 级，取数失败原因；实现错误码共 13 个：`script_missing` / `scripts_dir_unsafe` / `script_symlink` / `script_not_regular` / `script_escapes_root` / `script_escapes_line` / `script_changed` / `script_start_failed` / `script_timeout` / `output_too_large` / `nonzero_exit` / `bad_json` / `bad_output`；v2 草拟的 `script_unsafe` / `timeout` 已拆成前述精确码）。

### 4.2 WP1b 执行边界（准确命名：声明不能注入命令；不是只读沙箱）

**威胁模型**：防范「经 API/声明文件编辑把任意命令写进系统」。脚本目录 `~/.pi/eink/goals-scripts/` 要求 owner = 运行 viewer 的用户、mode 0700。同 UID 下有 shell 权限的 agent 仍能写该目录——本边界对其**无效**，真正的隔离需要独立用户/容器，不在 Step 2。人工放置的 shell 本身仍是任意代码（可联网、写文件）。

**执行契约**：
1. 路径：对**原始路径** `lstat`，拒绝符号链接；`realpath` 后其父目录必须**恰为** `goals-scripts/<lineId>`（`commonpath` + `relative_to`，不只是位于总根目录之下）；必须是普通文件。打开文件后对 fd 做 `fstat` 再校验一次（缩小 TOCTOU 窗口）。
2. 解释器：`/bin/bash --noprofile --norc <绝对路径>`（不从 `PATH` 解析 bash，不受 cwd 内同名程序影响）。
3. 环境：**白名单** `PATH=/usr/bin:/bin`、`LANG=C.UTF-8`、`LC_ALL=C.UTF-8`、`HOME=<该线脚本目录>`；因此 `BASH_ENV`/`ENV`/`SHELLOPTS`/`BASHOPTS`/`CDPATH`/`LD_*` 及 viewer 的 `EINK_*`/APNs 变量一律不进入。
4. 进程：`start_new_session=True`；超时 30s 时 `os.killpg` 杀整个进程组。
5. 输出：stdout/stderr 各最多读取 64KB，读满即断开；stdout **首行**必须是 JSON `{"current": <有限数值>, "detail": "<≤120 字>"}`，其它行忽略。
6. 并发：单 worker 串行；同一 goal 不并发；**不持** HTTP 请求锁或状态锁等待子进程（状态写入时才短锁）。

实现落点（2027-01-02）：`viewer/control_cards.py` 的 `resolve_script`（契约 1）/ `run_script`（2–5）/ `refresh_due`（6 + 到期与退避）/ `start_watcher`（§4.0 常驻线程）；stdout 读满 64KB 判 `output_too_large`，stderr 读满只断开不影响结果（stderr 只作诊断、不入库）。脚本作者须知：以 EOF 为结束信号，**不得留下占用 stdout/stderr 的后台子进程**（需要后台任务时重定向到文件或 `/dev/null`），否则按 30 s 超时处理；`refresh_due` 的 `reason` 区分 `ledger_unreadable`（台账不可解析）与 `no_declarations`（台账缺失或没有可解析的线）。负例见 `viewer/test_control_cards.py::ScriptEvaluationTests`（18 例 + HTTP 层 1 例，覆盖契约 1–6 与全部 13 个错误码），黑盒链路见 G1「WP1b」六条断言。

### 4.3 状态文件与派生

`~/.pi/eink/goals-state.json`（0600，原子写：tmp 带 `os.getpid()` + `fsync` + `os.replace`，沿用 `work_ledger.py` 的写法）：

```json
{"schemaVersion": 1, "goals": {"<lineId>/<goalId>": {
  "fingerprint": "<sha256 of method/unit/script/target/targetMax/direction>",
  "current": 2, "detail": "…", "checkedAt": 1798600000000,
  "lastAttemptAt": 1798600000000, "lastSuccessAt": 1798600000000, "error": ""}}}
```

- 数值统一拒绝 bool/NaN/Inf，`|x| ≤ 1e15`；`checkedAt`/`lastAttemptAt`/`lastSuccessAt` 由 server 写入。
- 指纹不符（声明改了 `method/unit/script/target` 等）→ `current` 作废为 `unknown`，直到重新取数或人工填值。
- 损坏/版本不符 → 把原文件 rename 为 `goals-state.json.corrupt-<ts>`（保留证据），内存全部 `unknown` 并带 `stateError`，**不静默当空后覆盖**；下次成功写入时重建。
- read-modify-write 全程在模块锁内。

**派生（只在 viewer）**：
- `trackStatus`：`met` / `unmet` / `unknown`（无 current）。只表示「是否达到静态阈值」，不表示按时间在轨道上（goal 无 `targetDate`）。
- `freshness`：`fresh`（`now - lastSuccessAt ≤ cadenceHours`）/ `stale`（超过）/ `error`（最近一次取数失败且无可用旧值）/ `none`。
- 业务状态与新鲜度**分开**：旧值原为 `unmet`，变 stale 后仍是 `unmet` + `stale`，不会因为数据过期而消失。
- attentionReasons 新增：`goal_unmet`（`unmet` 且 `fresh`）、`goal_stale`（`stale`）、`goal_error`（`error`）——三者都进首页业务线入口的待处理计数。

### 4.4 API

- `GET /portfolio`：line 增 `goals: [GoalView]`、`goalsError: string|null`、`autoloopRules: [string]`。`GoalView` = 声明 10 字段 + `current`(number|null) `detail`(string|null) `checkedAt`(int|null) `error`(string|null) `trackStatus` `freshness`。readonly 设备可见 goals（声明非敏感）。
- `POST /portfolio/lines/{id}/goals/{goalId}/current`（full caps；body `{"current": <有限数值>, "detail": "<≤120 字>"}`）→ 200 `{"ok":true,"goal":<GoalView>}`，并写 `lastSuccessAt=now`、清 `error`。

| 情况 | 返回 |
|---|---|
| body 非法 / 非有限数值 / detail 超长 | 400 `invalid_request` |
| body > 16KB | 413 `too_large` |
| line 不存在 | 404 `line_not_found` |
| goal 不存在 | 404 `goal_not_found` |
| goal 非 `manual` | 409 `goal_not_manual` |
| 状态文件损坏且尚未重建 | 503 `state_unavailable` |
| readonly 设备 | 403 `readonly`（全局拦截，状态不变） |

**新 App × 旧 server 缺省**（必须有解码测试）：`goals=[]`、`goalsError=nil`、`autoloopRules=[]`、`result=nil`、`lineId=""`、`lineName=""`、`historyCount=nil`（显示「未知」，不显示 0）。

### 4.5 App

- `PortfolioLineDetailView` 新增「目标」区块：每个 goal 一行 `DSListRow`（label、`current/target unit`、`trackStatus` 徽标、`freshness`、`detail` 一行、相对时间）；identifier `portfolioLine.goal.<id>`、区块 `portfolioLine.goals`。
- `manual` goal 行提供「更新当前值」（sheet：数字 + 备注）→ `updateGoalCurrent` → `WorkbenchViewModel.refreshPortfolio()`；full caps 可见。
- 业务线列表行与首页入口按 §4.3 的 attentionReasons 计数。

## 5. WP2 — 决定 → 结果闭环与审计

- **最终 API 键数**：`AutoloopCard` **20 键** = Step 1 的 17 + `result` + `lineId` + `lineName`；`AutoloopRecentCard` **12 键** = 9 + `result` + `lineId` + `lineName`。viewer 内部白名单常量同步为 20/12。
- 截断（共用一个 helper：在 `viewer/push.py` 暴露公开的 `clip_text(value, limit)`，`_clip` 改为调用它；`autoloop.py` 复用）：`result` ≤160 字；open 卡 `text` ≤2000 字；`GET /autoloop` 最多返回 50 张 open 卡。不变量：合成最大负载（50 卡 × 2000 字 + 10 recent × 160 字）响应 ≤256KB。
- **审计**：`~/.pi/eink/audit.log`（JSON lines，0600；当前文件 5MB + 3 个备份）。
  - 每个到达 `_post_autoloop_card` 的请求生成 `requestId`（UUID），写入审计并在响应头 `X-Request-Id` 返回。
  - 事件：`autoloop.answer` / `autoloop.resolve`（hub `changed:true`）、`autoloop.reconciled`、`autoloop.rejected`（409/400/404）、`autoloop.hub_error`（502）、`autoloop.bad_request`（JSON 解析失败/413 的提前返回路径）。
  - 字段：`ts`(ms)、`event`、`requestId`、`device:{id,name,caps}`、`card`、`action`、`choice`(int|null)、`textSha256`/`reasonSha256`（canonical = trim 后 UTF-8 文本的 sha256 全 64 位十六进制）、`textBytes`/`reasonBytes`、`httpStatus`。**不落原文**。
  - 写失败：决策照常返回；`push.log` 记 `audit_error`；该行进入 `~/.pi/eink/audit-retry.json` 由 watcher 重试。
  - 定位：提供**设备归因与请求对账**，不声称防篡改/不可抵赖。
- App `AutoloopSection`：
  - recent **独立于** open 卡渲染；默认 `prefix(5)`，「更多」展开到全部 10；每行显示 `title`、`rule`、`lineName`、结果摘要（第二行，`lineLimit(2)`）；identifier `autoloop.recent.<id>` / `autoloop.recent.<id>.result`。
  - 新增 XCUITest：fixture 预置 1 张 open 卡 + ≥1 张带 `result` 的 recent 卡，断言 recent 结果在有 open 卡时仍可见。

## 6. WP3 — 卡片 ↔ 业务线映射与每日快照

- 映射源：line.`autoloopRules`（规则名精确匹配，不支持通配）。
- `GET /autoloop` 的 `cards[]`/`recent[]` 增 `lineId`、`lineName`（无映射均为 `""`）。一条规则被多条线声明 → 全部置空并在响应顶层带 `mappingErrors: [{"rule","lines":[…]}]`，门禁红。
- `rule=null` 的系统卡 → `lineId=""`，归「未分类」，不进入 G5 分母。
- **每日卡片快照**：viewer 每日本地时间 00:10 把 hub `recentCards` 按 `id` 去重追加到 `~/.pi/eink/autoloop-history.jsonl`（0600，保留 90 天）；它是 G5「近 30 天」与 G7 的取数来源（hub `recentCards` 只有 20 条，不能证明 30 天覆盖）。
- App 接线：open 卡与 recent 行都显示 `lineName`；点击 → iOS `path.append(.portfolioLine(id:name:))`，macOS 打开 **`PortfolioListSheet`**（`portfolioInitialLineId`）。回调需穿过 `WorkbenchHomeView` 与 macOS detail（见 §14 的 `WorkbenchView.swift`）。
- **实现说明（2027-01-01，批次 3）**：
  - 快照去重口径：每个本地日 00:10 之后的首轮轮询只为「与文件内该卡最后一行不同」的卡各写一行，最后写一行日标记（`schemaVersion/date/capturedAt/recentCount/appended`）收尾——只有标记能宣告当天完成，中途崩溃下一轮会补（卡行 = `card` = 12 个元数据键，不含正文/回答/结果；标题 ≤120 字）——状态没变的卡不重复占行，状态变化（如 open → decided）会再占一行，校验取每卡最后一行。hub 当天始终不可达则不写、下一轮补；超过 90 天的行在写入时原子重写清掉。
  - 归属在写快照时按当时台账解析并存进 `card.lineId/lineName`；冲突规则的卡留空，由 `--cards` 的 `conflicts` 与 `--portfolio` 的 `conflicts` 一起判红；同一条线重复列出同一规则在 `parse_autoloop_rules` 里折叠成一次声明，运行时与校验器读同一份结果。映射晚于快照写入或之后调整时，下一日快照因 `lineId` 与上一行不同而重写该卡；`--cards` 的 `mapped` 按当前台账现判，不把历史行与现台账的差异判红（2027-01-02 首个线上快照先于映射写入，据此修正）。
  - 同一时刻另写 goal 日快照 `~/.pi/eink/goals-daily/<date>.json`（每线 goal 的派生视图，G2 取数源）；卡片快照挂在 autoloop 轮询循环里每轮检查，goal 快照由 60s 一拍的后台线程检查，互不依赖。
  - App：open 卡不整卡可点（卡内已有选项按钮与输入框），归属入口是卡片头部右上角的业务线胶囊（`StatusBadge` + chevron，44pt，`autoloop.card.<id>.line`）；recent 行归属时整行可点并带 `DSListRow` chevron；回调 `onOpenPortfolioLine(lineId, lineName)` 经 `WorkbenchHomeView` 穿到 `HomeView`（push）与 macOS `MacHomeView`（打开 `PortfolioListSheet` 到该线）。`mappingErrors` 非空时在状态行下显示一条警告横幅（`autoloop.mappingConflict`，只读设备同样可见）。

## 7. WP4 — supervisor 简报归档（第一天上线，为 G6 积累窗口）

- 发布点（`viewer/supervisor.py:1059`，`write_json_path(brief_path(srv), report)` 之后）写 `~/.pi/eink/supervisor/history/<YYYY-MM-DD>T<HHMMSS>.<receivedAtMs>.<promptId 前 8 位>.json`（本地日期；`receivedAtMs` 为 server 接收时间，保证唯一）。
- 创建方式 `O_CREAT | O_EXCL`（禁止覆盖——现有发布逻辑只拒绝「更旧」的 `generatedAt`，相等仍可发布）；写后 `fsync` 文件与目录。
- 按文件名排序只保留最新 30 份；清理不得删除本次刚写入的文件。`historyCount` = 当前保留的成功归档文件数。
- `SupervisorBrief.historyCount` 类型为 `Int?`，**不列入 schema `required`**；旧 server 缺键时 App 显示「未知」。
- 失败路径不变；归档失败只记 `push.log` 事件 `supervisor_archive_error`，不影响发布。
- G6 的成功率由**带时间戳的归档与触发记录**计算，不从 `state.json` 的单个 `lastError` 推断。

## 8. Spike S1 — 桌面 command run 的执行回执（跨仓库，timebox 0.5 天）

问题：`zcode-desktop*` agent 的 rule 使用 `use:"command"`（`~/.agent-autoloop/rules.json:94-151`），实际执行 `~/.local/bin/zcode-desktop-send` 只 POST `/send`、打印「已发送」后退出，hub 因此拿不到回复与 usage。
检查（**静态 + 隔离环境，不得用真实生产群规则试跑**；任何会产生真实动作的测试须单独获批）：
1. 读 `~/.agent-autoloop/app/plugins/command/agent.ts`、`~/.local/bin/zcode-desktop-send`、`~/.local/bin/zcode-desktop-watch`（后者已能只读桌面 DB 并识别 assistant stop 与 token 字段）。
2. 用隔离的 dummy profile/session 验证：多消息排队时 send ↔ stop 如何关联、崩溃场景是否一一对应。
判定：可可靠关联 → Step 3 设「桌面 command run 回执率 ≥80%」并把 run 结果接进 App；否则 G8 保持观察指标，结果闭环只依赖卡片 `result`。

**结论（2027-01-02；静态阅读 + 只读 DB 聚合。隔离 dummy 实测未做——`/open`+`/send` 会在桌面端产生真实会话动作，须单独获批）**：
- 现有工具链给不出逐次回执：`zcode-desktop-send` 只把 `sessionId / sentAt / promptHead[:160]` 写进 `sent/<label>-<id>.json`，桥 `/send` 返回值里只用了 `sessionId`；`zcode-desktop-watch` 的规则是「每出现一条新的 assistant `stop` 就消掉最早的一条发送标记」——纯位置配对，只能当「卡住」看门狗。
- 位置配对为什么不可靠（只读 `~/.zcode/cli/db/db.sqlite`，全库计数）：`turn_usage` 的结局是 `completed 15879 / cancelled 461 / error 648`（≈6.5% 的轮次不以 `stop` 收尾），`session_input` 另有 `discarded 137`（会话恢复时丢弃）、`cancelled 268`、`admitted 54`（未提升）——这些 run 永远等不到 `stop`，其标记要么误报「卡住」，要么被之后无关轮次的 `stop` 错误消费。
- 钥匙在 ZCode 自己的表里：4 个绑定会话 36 条 `session_input`（`sendText`：`startNow` 27 + `queue` 9）↔ 36 条 `turn_usage` **一一对应**（`session_input.promoted_message_id == turn_usage.user_message_id`，排队投递也各成一轮），每条带 `started_at / completed_at / model_request_count / computed_total_tokens / error_type`。缺的只是发送端没记下 input id。
- **判定：走「否则」分支——G8 保持观察指标，结果闭环只依赖卡片 `result`；Step 3 不设「桌面 command run 回执率 ≥80%」。** Step 3 若要做，前置二选一：(A) 桥 `/send` 返回 `inputId`，发送端落进标记（跨仓库改动）；(B) 不改桥，按 `sessionId + sentAt±δ` 在 `session_input` 定位（`payload` 是否含 prompt 原文未核实）。任一方案先以 ≥50 次真实 run（须含取消/出错）证明关联率 ≥95%，再把回执率立为验收项。

## 9. 门禁先行与测试

**WP0（先红后绿）**
1. `viewer/test_control_cards.py`（新）：goal 合法/非法 14 例（逐条见 `viewer/testdata/control_cards/goals.json`：合法 up/down/range/manual/script、非法 id、缺 target、range 缺 targetMax、up 带 targetMax、bool/NaN/Inf/超界、manual 带 script、cadence 非整数/越界、重复 id）；`trackStatus × freshness` 派生；状态文件损坏恢复与指纹作废；`manual` 写入错误表全部；WP1b 安全负例（缺失/符号链接/逃逸到其它线目录/超时杀进程组/输出超限/非 JSON/非 0 退出保留旧值/`BASH_ENV` 不生效）。
2. `viewer/test_autoloop.py` 增：键集合 == 20/12；`result`/`text` 截断；最大负载 ≤256KB；审计请求数逐一对账（含 400/413 路径）；`requestId` 与响应头一致；无原文无密钥；`lineId/lineName` 与 conflict 置空；每日快照去重。
3. `viewer/test_supervisor.py` 增：归档写入/`O_EXCL`/0600/保留 30/`historyCount`/同 `generatedAt` 不覆盖。
4. PiKit：新 App × 旧 server 缺省表逐字段解码测试。
5. `scripts/gates/g_control_cards.py`（新，离线校验器）：`--portfolio <path>`（必需）+ `--state <path>` + `--daily <dir>` + `--cards <path>` + `--supervisor <dir>`；golden 模式（CI）与 `--slo` 模式（7/30 天窗口，独立 scheduled runner，不进 CI）。
6. CI 接线：`scripts/ci_local.sh` 显式新增 `run g_control_cards python3 scripts/gates/g_control_cards.py --supervisor viewer/testdata/control_cards/supervisor-history`（批次 1 金标；批次 2 起同一行加 `--portfolio viewer/testdata/control_cards/portfolio.json --state viewer/testdata/control_cards/state.json`，金标 13/13）；fixture 的真实 `~/.pi/eink`（临时 HOME）由 **G1 在归档断言之后调用同一校验器**（`validate_supervisor`）——不能放在 G1 结束之后：G1 后半段的 `/__control/reset` 会重建 `supervisor/` 并清掉归档（2027-01-01 首跑门禁因此变红）。
7. G1 新增断言（逐条）：① `GET /portfolio` demo-line `goals` 长度 2 且 schema 通过；② `GoalView.trackStatus/freshness` 枚举合法；③ manual current 写入 200 并反映在 `GET /portfolio`；④ 非 manual goal 写入 409 `goal_not_manual`；⑤ NaN/Inf 400；⑥ readonly 写入 403 且状态不变；⑦ `GET /autoloop` 卡键集合 20、recent 12；⑧ `audit.log` 行数 == 请求数且无 `Bearer `/原文；⑨ `X-Request-Id` 与审计一致；⑩ brief 发布后 `history/` 新增且 `historyCount` 递增。⑪ WP1b（2027-01-02，靠常驻 watcher 黑盒验证）：开关文件缺失时不采样（脚本计数为 0）→ 写入 `{"scriptEvaluation":true,"watcher":true}` 后 20 s 内恰采样一次（`current=2`、`met`、`fresh`）且过 contract 校验 → 状态文件按声明指纹落值、0600、`validate_state` 通过 → 关掉开关并删掉该条状态后 3 s 内不再采样。
8. `scripts/native_fixture.py`：demo-line 带 1 个 script goal（fixture 专用脚本 `<临时 HOME>/.pi/eink/goals-scripts/demo-line/tenant-live`——文件名即 `script` 名、不带扩展名，与 `id` 规则一致；首行输出固定 JSON，并把每次运行记到 `$HOME/runs`）+ 1 个 manual goal + `autoloopRules`（批次 2）。「1 张带 `result` 的 recent 卡与 1 张 open 卡」由用例经控制面 `/__control/autoloop {cards, recent}` 预置，**不改 fixture 默认基线**（默认带 open 卡会让十余条依赖「无卡」状态的 E2E 与快图全部漂移）；真机基线 `DEVICE_AUTOLOOP_RECENT` 带 `result`。另增 `/__control/supervisor/publish`：按 pi 扩展的方式植入 `incoming-<pid>.json` + `state.lastPromptId` + `snapshot.json`，由 viewer watcher 在下一轮（30s）真实发布并归档。
9. G3 新增：`portfolioLine.goals` 区块存在；有 open 卡时 `autoloop.recent.<id>.result` 可见。
10. `mutate_check.py` 增「改坏 `trackStatus` 派生 → G1 红」「改坏审计字段 → G1 红」「脚本逃出本线目录不再被拒（`WP1b-boundary`）→ `test_control_cards.ScriptEvaluationTests` 红」。

## 10. 验收标准（全部机器可判定）

1. `g_control_cards.py --portfolio` 输出 `declared=6/6`、`full=2/2`、`violations=0`、`conflicts=0`；试点 goal 清单与 `pilot-goals.json` 一致。
2. 试点两线分别存在连续 7 个日快照满足 `judgeable ≥90%`（script 与 manual 分开报告）。
3. `GET /api/v1/autoloop` 每张 recent 卡键集合 == 12 且含 `result`；无 `link/ref/about/fyi`；XCUITest「有 open 卡时 recent 结果仍可见」通过。
4. autoloop POST 请求数 == 审计行数（单测逐一对账）；`! grep -q "Bearer " audit.log*`；结构化字段检查通过。
5. `g_control_cards.py --cards` 对近 30 天快照输出 `mapped == ruleBearing`、`conflicts=0`。
6. 首个归档日起每个应触发日有且仅有一份归档；`eval_supervisor.py` 15/15。
7. `scripts/ci_local.sh` → `CI LOCAL OK`；`scripts/native_gate.sh` → 单份全绿日志。
8. 真机（G5 人工，不声称机器证明）：业务线详情目标区块；autoloop recent 结果与业务线名；manual 更新当前值。

**验收台账（2027-01-02，批次 4 上线后；全部可复跑，命令见各条）**：

| # | 状态 | 证据与缺口 |
|---|---|---|
| 1 | **达成：`declared=6/6`**（2027-01-02） | `python3 scripts/gates/g_control_cards.py --portfolio ~/.pi/eink/portfolio.json` → `declared=6/6 full=2/2 violations=0 conflicts=0`（全 PASS）。6 条线共 12 个 goal：试点 `ai-caiwu` 2 / `ai-crm` 3（与 `pilot-goals.json` 一致）；2027-01-02 owner 批准并写入 `ai-photo` 2、`ai-shop` 2、`startup` 1（备份 `portfolio.json.bak-20270102T122957`）；`heiyunshan` 2 按下方梳理经 owner 定数后写入（备份 `portfolio.json.bak-20270102T125439`）。全部 `manual`；当前值待 owner 在 App 填写。 |
| 2 | **窗口未到，不可判** | `--daily ~/.pi/eink/goals-daily` → `ai-caiwu days=1 script=0/0 manual=0/2`、`ai-crm days=1 script=0/0 manual=0/3`；`--slo` 按设计 fail-closed（rc=1）。前置未满足：还没有 script goal、开关关闭、manual 当前值未填（生产 `goals-state.json` 尚不存在）。窗口自「首个成功取数日」起连续 7 个日快照，最早也要在 owner 声明 script goal + 审核脚本 + 打开开关之后。WP1b 执行器本身已验证：单测 18 + HTTP 1、G1 黑盒 6 条、mutate `WP1b-boundary`。 |
| 3 | **机器部分达成** | G1 `autoloop recent view is the 12-key set` / `autoloop recent carries the outcome summary only` PASS；XCUITest `testNativeE2EAutoloopRecentResultVisibleBesideOpenCards` passed（含在 G3 62 tests 0 failures 内）。真机项未做（见 8）。 |
| 4 | **达成** | `viewer/test_autoloop.py` 逐请求对账（viewer 756 绿）；G1 `autoloop audit: …` 五条 PASS（含 `no bearer, owner key or raw text`）；线上 `grep -q "Bearer " ~/.pi/eink/audit.log*` 无命中。 |
| 5 | **单日达成，30 天窗口积累中** | `--cards ~/.pi/eink/autoloop-history.jsonl` → `cards: mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1 latency.decided=0.85 min (n=3)`，全 PASS。窗口自 2027-01-02 起算，需持续到 2027-01-16。 |
| 6 | **窗口已开始（1/1 天）** | 首个归档 `~/.pi/eink/supervisor/history/2027-01-02T080133.1798848093522.p1798848.json`（2027-01-02 08:01 触发，归档功能上线后的第一次简报）；线上 `--supervisor ~/.pi/eink/supervisor` → `g_control_cards OK: 7/7 checks passed (files=1)`。`python3 scripts/eval_supervisor.py` → 15/15；归档逻辑由单测 + G1 `supervisor publish archives the brief`（mutate `G1-archive` 证红）覆盖。30 个应触发日窗口自 2027-01-02 起算，截止约 2027-02-01，成功率目标 ≥90%。 |
| 7 | **达成** | `scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-015439`）→ ALL GATES GREEN；`scripts/ci_local.sh`（`/tmp/pi-ci-local/20270102-021613`）→ CI LOCAL OK；`python3 scripts/gates/mutate_check.py` → 15/15 变红。 |
| 8 | **三个真机项已定向验证（2027-01-02，iPhone 15 Pro / iOS 27.2.1）；人工项仍未做** | 新增两条仅真机用例（模拟器自动跳过）：`testNativeE2EDevicePortfolioGoalsManualValue`（业务线详情「Goals · 2」两行，手工目标经表单填 1 → `1 / ≥ 1` + `Met`）与 `testNativeE2EDeviceAutoloopLineNames`（open 卡「Demo Line ›」胶囊、recent 结果行 + 业务线名、整行一个按钮、点行进业务线详情），连 `AutoloopDeviceCardAnswer`、`DynamicTypeAndMotion` 两条回归共 **4/4 passed**（`/tmp/pi-device-g5-20270102/`，截图 `shots/named/`）；模拟器 G3 64 tests / 3 skipped / 0 failures。仍是人工项、未做：VoiceOver 实际朗读、触觉、HEIC/IME；G5a 全量未跑；手机为开发签名包，需从 TestFlight 重装 0.1.12 (23) 才恢复推送。 |

**其余 4 条线的 goal（2027-01-02 全部经 owner 确认并写入生产台账）**：

| 线 | 状态与内容（全部 `manual`、`cadenceHours=24`，`verify` = `scripts/gates/g_control_cards.py`） |
|---|---|
| `ai-photo` AI Photo | **已写入**（owner 2027-01-02「其它几个都过」）：`design-backlog`「芬芬设计需求待处理积压」0 份 down（risk medium）；`design-turnaround-p50`「设计需求交付时长 p50」120 分钟 down（medium）。 |
| `ai-shop` AI Shop | **已写入**：`profit-model-decided`「盈利模式已定」1 项 up（high，把台账阻塞变成可判定目标）；`tenants-live`「上线的租户网店数」1 家 up（high）。 |
| `startup` 机会引擎 | **已写入**：`deep-dives-done`「已完成深度分析并给出结论的机会数」5 个 up（high）。 |
| `heiyunshan` 黑云杉 | **已写入**（2027-01-02 12:54，owner 定「每周人工投入上限 = 20 小时」）：`agent-rate`「总 Agent 化率（工时加权，见 heiyunshan/docs/agent-rate.md）」≥ 90 %，up，risk high，`cadenceHours=720`（月更）；`human-hours-weekly`「本人每周人工投入（执行+审批+修改+返工）」≤ 20 小时，down，risk high，`cadenceHours=168`（周更）。初稿（官网可访问 / 冒烟卡积压）已被 owner 否掉，改为从最近几周会话梳理核心目标： |

**黑云杉核心目标梳理（2027-01-02；来源 = ZCode 会话「核心商业模式探讨」12-01~12-28、「黑云杉商业目标、模式与路径总结」12-17、多租户/域名大会话 12-21~01-01，pi 会话 `01a2ba57` 12-28/29，及它们沉淀的 `heiyunshan/docs/agent-rate.md`）**：

- 一句话：**用 Agent 把整个公司及旗下所有项目管起来、跑起来，人只保留必须由人做的那部分**。
- 总目标（12-01 定稿、12-17 扩展）：「在一个输入框里管理整个电商公司」→ 多项目并行、每个项目完整公司级架构的 Agent 自动化运营；对外表述「整合数据与流程的电商 All-in-One AI 运营平台」。
- 主 KPI（12-17 定稿）：**Agent 化率**（工时加权：1 − 实际人工工时 ÷ 纯人工标准工时），终局约 **90%**（85–93%），公司只剩 **2–4 人**；配套口径：可替代 Agent 化率、可替代上限、任务级全自动闭环率、编制当量。
- 业务双线（12-17）：对外按环节卖服务（结果），定价锚 = 被替代的人力成本；自营电商由 Agent 运营，最低成本最高产出。首个点火 = 财务三流合一（99%+ 准确 / 一亿次凭证 / 90% 自动化，执行落在 `ai-caiwu`）。
- 三条底层逻辑（12-17）：AI 能力范围逐步扩大；智能体核心路径 = 上下文获取能力（维度 + 深度 + 实时 + 精度）；竞争力 = 进化速度（修改 / 回归 / 新增闭环）。
- 模块闭环（12-21）：`ai-caiwu` / `ai-crm` / `ai-shop` 等是黑云杉下的独立模块，最终连成「纯 Agent 驱动的商业系统」。
- 控制平面（12-28/29）：App 是「控制界面」，黑云杉是「对所有项目进行管理的地方」——更好地控制所有项目，甚至自动化持续优化核心项目。
- **已入台账**（owner 2027-01-02 定数）：① `agent-rate`「总 Agent 化率（工时加权）」≥ 90 %，manual、`cadenceHours=720`（月更）；② `human-hours-weekly`「本人每周人工投入（执行 + 审批 + 修改 + 返工）」≤ 20 小时，manual、`cadenceHours=168`（周更）。可替代率、可替代上限、任务级全自动闭环率、编制当量先作观察项，等任务级记账落地后转 script goal。

## 11. 回滚

- `goals` / `autoloopRules` / `result` / `lineId` / `lineName` / `mappingErrors` / `historyCount` 均为增量字段：旧 App 忽略，新 App 对旧 server 按 §4.4 缺省表处理。
- 停脚本取数：`~/.pi/eink/goals.json` 置 `scriptEvaluation:false`，**无需重启**（开关逐次读取，下一轮触发即停）；已取到的值保留并按 `cadenceHours` 自然变为 `stale`（不会立刻变 `unknown`），其它功能不受影响。
- **审计与历史不删除**：回滚只停止新增写入并保留只读历史；需要隔离时 rename（如 `audit.log.quarantine-<ts>`），不默认删除。
- `goals-state.json` 损坏恢复见 §4.3（保留 `.corrupt-*` 副本）；schema 升级按版本号迁移，不靠 revert 代码。
- 代码回滚 = revert 提交；hub 侧零改动。

## 12. 待拍板 → 已拍板（2027-01-01，owner 经对话框逐项选定）

| # | 问题 | 决定 | 落点 |
|---|---|---|---|
| 1 | 试点业务线定为 `ai-caiwu`（苏河汇）与 `ai-crm`？ | **两条一起**；试点 goal 清单已于 2027-01-01 经 owner 对话框逐条审核通过（`ai-caiwu` 2 条：做账+申报表试点 ≥2 家、待审查积压 = 0；`ai-crm` 3 条：ToFlower 渠道上线 ≥2、会话存档配置完成 = 1、AI 客服响应 p50 ≤30 分钟；全部 `manual`、24h），并选定直接写入生产台账；金标 `viewer/testdata/control_cards/pilot-goals.json` | 批次 2 WP1a |
| 2 | 接受 WP1b 的威胁模型——只防「声明注入命令」，不防有 shell 权限的 agent，也不是只读沙箱 | **接受，默认关闭**；先做 WP1a 验证指标，之后人工审核脚本并显式置 `scriptEvaluation:true` 才执行（执行器已于批次 4 实现，2027-01-02；生产开关保持关闭、无脚本） | 批次 2（WP1a 之后）→ 批次 4 WP1b |
| 3 | 审计只存决策文本的 sha256 + 字节数、不存原文，并明确「不声称不可抵赖」？ | **只存哈希**（保持 spec 默认，批次 1 已按此实现，无需改动） | 已落地 `viewer/autoloop.py` |
| 4 | 批准 §3 目标矩阵落为 `docs/GOALS.md`（并补 `docs/PRINCIPLES.md`）？ | **批准** | `docs/GOALS.md`（G1–G8 + 两个子系统目标）、`docs/PRINCIPLES.md`（P1–P9）；`elemental.py check` OK |

## 13. 工期（估算）与顺序

| 工作包 | 估算 | 依赖 |
|---|---|---|
| WP0 门禁先行（红测试 + 校验器 + 样本 + CI 接线） | 1 天 | — |
| WP4 简报归档（第一天上线，为 G6 积累窗口） | 0.5 天 | WP0 |
| WP1a 声明 + manual + 派生 + App（含试点填卡） | 1.5 天 | WP0 |
| WP2 结果闭环 + 审计 | 1.25 天 | WP0 |
| WP3 映射 + 每日快照 + App 接线 | 1 天 | WP1a（`autoloopRules`） |
| WP1b 安全脚本执行（默认关闭） | 1.75 天 | WP1a 验证指标稳定后 |
| 门禁/文档/真机 | 1 天 | WP1–4 |
| Spike S1 | 0.5 天 | 独立 |
| **合计** | **≈ 8 天** | |

顺序理由：WP4 独立且决定 G6 的 30 天窗口何时开始，所以第一天上线；WP1a 提供声明与归因键，是 WP3 的前置；WP2/WP3 与 WP1 触及同一批单写者文件（`Models.swift`、`APIClient.swift`、`Localization.swift`、`viewer/api.py`），因此**在同一 worktree 串行**（Step 1 先提交推送，再从 main 开 Step 2 分支），开工前跑 `./scripts/session-wt.sh conflicts <name>`，不得让两个 WP 并行修改同一模型/API 文件；WP1b 承担安全成本，放到 WP1a 证明指标可用之后。

## 14. 文件清单

| 文件 | 改动 |
|---|---|
| `viewer/work_ledger.py` | `goals[]`/`autoloopRules` 解析与校验、`lineId` 校验、派生 `trackStatus/freshness` |
| `viewer/control_cards.py`（新） | 状态文件、manual 写入、WP1b 执行器（安全契约）、`refresh_due`、`start_watcher`、每日 goal 快照 |
| `viewer/api.py` | `GET /portfolio` 增字段；`POST …/goals/{goalId}/current` 及错误表；`GET /autoloop` 增 `lineId/lineName/mappingErrors`；autoloop POST 的 `requestId` 与全部提前返回路径审计 |
| `viewer/autoloop.py` | 键 20/12；`text`/`result` 截断；`_audit` + 重试队列；`decide(..., ident, request_id)`；每日卡片快照 |
| `viewer/push.py` | 公开 `clip_text`；`audit_error`/`supervisor_archive_error` 事件 |
| `viewer/supervisor.py` | 发布后归档（`O_EXCL`、唯一文件名、fsync、保留 30）、`historyCount` |
| `viewer/server.py` | `control_cards.start_watcher`；`GOALS_CONFIG`/`GOALS_STATE` 路径 |
| `viewer/test_control_cards.py`（新）、`test_autoloop.py`、`test_supervisor.py`、`test_contract.py`、`test_e2ee.py` | 测试与契约登记 |
| `viewer/testdata/control_cards/{goals.json,pilot-goals.json,portfolio.json,state.json,cards.jsonl}`（新） | 金标样本 |
| `scripts/gates/g_control_cards.py`（新）、`g1_api_e2e.py`、`mutate_check.py`、`scripts/ci_local.sh`、`scripts/native_gate.sh` | 校验器与 CI/门禁接线 |
| `scripts/native_fixture.py` | demo-line goals + fixture 脚本 + 预置 recent/open 卡 |
| `client/PiKit/Sources/PiKit/Models.swift` | `PortfolioGoal`、`AutoloopCard`(20)/`AutoloopRecentCard`(12)、`lineId/lineName`、`mappingErrors`、`SupervisorBrief.historyCount: Int?` |
| `client/PiKit/Sources/PiKit/APIClient.swift` | `updateGoalCurrent` |
| `client/Apps/Shared/PortfolioView.swift` | 目标区块、更新当前值 sheet、attentionReasons |
| `client/Apps/Shared/AutoloopSection.swift` | recent 独立渲染与展开、结果行、`rule`/`lineName`、点击回调 |
| `client/Apps/Shared/WorkbenchView.swift` | 回调穿过 `WorkbenchHomeView`；`updateGoalCurrent` 后 `refreshPortfolio` |
| `client/Apps/Shared/{HomeView,MacHomeView}.swift`、`Localization.swift` | 跳转接线（`PortfolioListSheet`）、zh/en 文案 |
| `client/Apps/UITests/NativeE2ETests.swift` | G3 新用例 |
| `docs/api/native_api_v1.{openapi,schemas}.json`、`docs/NATIVE_API_V1.md` | 契约 |
| `docs/AUTOLOOP_SPEC.md` | **登记 D1/D4 的有意修订**（见下）与键数 20/12 |
| `docs/NATIVE_GATES.md`、`docs/NATIVE_CLIENT_PLAN.md`、`CHANGELOG.md` | 登记 |

**对 Step 1 已定决策的有意修订**（须在 `AUTOLOOP_SPEC.md` 增补「Step 2 修订」一节）：
- D1「审计落 hub 事件日志」→ 补充分工：hub 记 `by="本人"`，**设备归因由 viewer 审计日志承担**。
- D4「不透出 `link/ref/about/result/fyi`」→ 改为「不透出 `link/ref/about/fyi`」；`result` 以 ≤160 字摘要透出。
- CardView 17 键 → 20 键；RecentCardView 9 键 → 12 键。

## 15. 审查修正记录（kimi-k3.1-pro，2027-01-01）

| 审查发现 | v2 修正 |
|---|---|
| C1 键数矛盾（18/10 vs 20/12）、D1/D4 修订未登记 | §5 统一最终 API 20/12；§10.3 改 12；§14 增 `AUTOLOOP_SPEC.md` 修订登记与同步清单 |
| C2 脚本执行边界不足 | §4.0 默认关闭 + WP1a/1b 分期；§4.2 完整执行契约（`lineId` 校验、原始路径 `lstat`、父目录恰为该线目录、fd `fstat`、`/bin/bash --noprofile --norc`、环境白名单、`killpg`、输出上限、单 worker、不持锁）与威胁模型；§9 安全负例 |
| C3 结果可见性 100% 不可达 | §3 G3 定义分母 = API recent ≤10；§5 recent 独立渲染 + 展开；新增 XCUITest |
| C4 映射口径不一致、30 天取数不可达 | §3 G5 拆 `ruleBearing`/`unclassified`；conflict 置空 + 门禁红；§6 每日卡片快照作为 30 天数据源 |
| C5 数值与状态文件防污染缺失 | §4.1 数值约束；§4.3 `schemaVersion`/指纹/损坏保留副本/锁内 RMW |
| C6 归档文件名冲突 | §7 `receivedAtMs` + `promptId` 唯一名、`O_EXCL`、fsync 文件与目录 |
| I1 `result` 基线 18/20 错 | 改为 16/20（§2、研究记录） |
| I2 延迟口径与「证伪」过强 | 固定 decided-only n=7、p50 0.85；结论改为「本样本不支持把降低中位延迟作为首要目标」（研究记录检查 A） |
| I3 run 基线口径 | 改为「最新 80 条样本（约 24 小时）」；29/29 `zcode-desktop*` 投递即结束；30/80 有 usage；G8 只统计桌面 command run（研究记录检查 B） |
| I4 Spike 查错适配器 | §8 改查 `plugins/command/agent.ts`、`zcode-desktop-send`、`zcode-desktop-watch`；禁止真实群规则试跑 |
| I5 supervisor 时间与「最近一次触发失败」 | §2 改为 08:00:54 与「快照时 lastError」；G6 基于归档与触发记录 |
| I6 G2 连续 7 天不可执行 | §3 G2 每日快照、`judgeable` 定义、两线分别、窗口起算、fail-closed |
| I7 G6 成功率公式与窗口 | §3 G6 按应触发 slot 计算；WP4 第一天上线；截止改为首个归档日起 30 天 |
| I8 G7 n≥20 无取数路径 | §3 G7 改为不设期限，数据源 = 每日快照 + 审计 |
| I9 审计闭环缺失 | §5 `requestId`、全路径审计、`httpStatus`、canonical 全 64 位 sha256、写失败重试、不声称不可抵赖 |
| I10 契约开口与兼容 | §4.1 约束补全；§4.4 错误表与缺省表；`historyCount: Int?` 不入 required |
| I11 freshness 与业务状态混杂 | §4.3 拆 `trackStatus`/`freshness`；`goal_unmet/goal_stale/goal_error` 均进 attention |
| I12 App 接线与文件清单 | §6/§14 更正 `PortfolioListSheet`、补 `WorkbenchView.swift` 与回调、recent 行显示 rule/lineName |
| I13 测试与门禁不可自动执行 | §9 CI 显式接线、CLI 形状、fixture 细节、G1 十条断言、mutation anchor |
| I14 单写者边界 | §13 同一 worktree 串行、开工前冲突雷达 |
| I15 范围论证跳跃、更便宜方案 | §1 非目标依据改为范围/依赖；WP1a/1b 分期；执行入口挂 supervisor 触发前；研究记录判定改写 |
| I16 回滚删除审计/历史 | §11 只停写入、保留历史、rename 隔离、状态文件迁移 |
| I17 覆盖率可被做绿 | G1 收窄为「schema 声明覆盖率」+ owner 审核清单；G2 分开机器/人工；`met/unmet` 取代 `on-track` |
| M1 模块名 | 统一 `control_cards.start_watcher`，启动一次，启动读配置 |
| M2 轮转与 grep 语义 | 当前 + 3 个备份；门禁用 `! grep -q` + 结构化检查覆盖全部文件 |
| M3 64KB 无保证 | open 卡 ≤50、`text` ≤2000 字、合成最大负载 ≤256KB |
| M4 归档时区与计数 | 本地日期；`historyCount` = 当前保留文件数 |
| M5 `_clip` 不在 autoloop | `push.clip_text` 公开共用 |
