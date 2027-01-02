# Project Goals

How success is measured for the Pi Work control plane (pi-eink). Every goal has a
metric, a baseline, a target, and a guardrail. Ordering = priority when goals
conflict. IDs are fixed to `docs/CONTROL_PLANE_STEP2_SPEC.md` §3 (the matrix was
approved on 2027-01-01); an ID never changes and is never reused. Baselines are the
2027-01-01 snapshot in spec §2 / `docs/research/2027-01-01-control-plane-step2.md`.

The daily-snapshot methods (`--cards`, `--daily`) landed with Step 2 batch 3 (WP3,
2027-01-01): the commands exist and run on the daily snapshots, which only start
accumulating after the first 00:10 following deployment — until a goal has its window
of data it reads "not yet measurable" rather than "met". G2's `--slo` verdict
additionally needs script goals (WP1b), which is not started. `--cards` also fails
closed on a history without any card row (markers only), so a cold start never reads
as "met".

## Project goals

### G1 — 目标声明覆盖：每条业务线都有机器可判定的目标

- **Metric:** 合法 goal 声明数 / 业务线数（`declared/full/violations`），及试点线经 owner 审核的 goal 数。声明合法 ≠ 目标有业务意义。
- **Baseline:** 0 / 6 线具备完整目标声明（`metrics` 非空 2 条且均为纯文本，`reviewedAt` 6/6 空），测于 2027-01-01
- **Target:** 6/6 线各 ≥1 合法 goal；试点 `ai-caiwu`、`ai-crm` 各 ≥2 个经 owner 审核的 goal，by 2027-01-14
- **Guardrail:** 非法 goal fail-closed（该线 `goals=[]` + `goalsError`，不拖垮其它线）；`npm run test:viewer` 全绿
- **Method:** `python3 scripts/gates/g_control_cards.py --portfolio ~/.pi/eink/portfolio.json` 输出 `declared/full/violations/conflicts`；审核清单 = `viewer/testdata/control_cards/pilot-goals.json`（金标，owner 已于 2027-01-01 审核；`full` 只在试点线存在于台账时与它逐条比对）
- **Progress:** 2027-01-01（Step 2 批次 2 上线后）生产台账 `declared=2/6 full=2/2 violations=0 conflicts=0`——试点两线已声明 owner 审核过的 goal（`ai-caiwu` 2、`ai-crm` 3，均为 manual/24h）；其余 4 条线待 owner 补 goal 后再测
- **Progress:** 2027-01-02 **目标达成**：`declared=6/6 full=2/2 violations=0 conflicts=0`（12 个 goal，全部 manual）——owner 当天批准并写入 `ai-photo`（2）、`ai-shop`（2）、`startup`（1），并按「先从黑云杉最近几周会话梳理核心目标」的要求定下 `heiyunshan` 2 条（总 Agent 化率 ≥90% 月更、本人每周人工投入 ≤20 小时周更）；备份 `portfolio.json.bak-20270102T122957` / `-125439`。当前值全部待填；`goal_unmet`/`goal_stale` 要等填值后才会计入首页待处理

### G2 — 目标可判定：script goal 能机器取数并给出判定

- **Metric:** script goal 可判定率 = `current` 有限 ∧ `fresh` ∧ 最近一次取数成功 的比例；manual 自报单独报告、不入本指标
- **Baseline:** 0%（无 script goal），测于 2027-01-01
- **Target:** 试点两线分别 ≥90%，连续 7 个日快照，by 2027-01-26（窗口自首个完整成功日起算）
- **Guardrail:** 取数失败保留上次 `current` 并标 `error`；单脚本 ≤30s；空历史 fail-closed；WP1b 开关默认关闭，人工审核脚本并显式置 `scriptEvaluation:true` 才执行
- **Method:** `python3 scripts/gates/g_control_cards.py --portfolio ~/.pi/eink/portfolio.json --state ~/.pi/eink/goals-state.json --daily ~/.pi/eink/goals-daily --slo`（`--daily` 自 batch 3 起可用；`--slo` 要连续 7 个日快照、每个试点线 ≥90% script goal 可判定；没有 script goal 时 fail-closed 必然不过）
- **Progress:** 2027-01-02 首个线上日快照（`days=1`）：`ai-caiwu script=0/0 manual=0/2`、`ai-crm script=0/0 manual=0/3`——没有 script goal，manual 当前值尚未填写；not yet measurable
- **Progress:** 2027-01-02（批次 4）WP1b 执行器已实现并部署，**默认关闭**（生产 `~/.pi/eink/goals.json` 不存在 = 关闭，5 个 goal 全为 manual）：脚本取数要走 `goals-scripts/<lineId>/<script>` + 人工审核后显式开开关，契约见 spec §4.2；要有 script goal 并打开开关后才开始计数，窗口 = 首个成功取数日起连续 7 个日快照
- **Progress:** 2027-01-02（晚）owner 暂停 Step 2 其余工作——G2 在重新开启前不推进（原截止 2027-01-26 作废，重启时重定）；manual 当前值已按证据填入 11/12（`goals-state.json` `entries=11 violations=0`；`agent-rate` 缺逐任务工时记账未填）；后续方向见 `docs/research/2027-01-02-autonomous-execution.md`

### G3 — 拍板结果在 App 可见

- **Metric:** `GET /api/v1/autoloop` 的 `recent`（≤10）中 hub 带 `result` 的卡在 App「最近决策」行显示结果摘要的比例
- **Baseline:** 0%（hub 近 20 张已决卡 16 张有 `result`，App 可见 0%——D4 不透出），测于 2027-01-01
- **Target:** 100%，且 recent 渲染独立于是否有 open 卡，by 2027-01-12
- **Guardrail:** 仍不透出 `link/ref/about/fyi`；`result` ≤160 字；recent 默认 5 条、可展开到全部 10
- **Method:** `python3 scripts/gates/g1_api_e2e.py --state-file <state>` 断言 `autoloop recent view is the 12-key set` 与 `autoloop recent carries the outcome summary only`；`xcodebuild test -project client/PiApp.xcodeproj -scheme PiApp-iOS -only-testing:PiAppUITests/NativeE2ETests/testNativeE2EAutoloopRecentResultVisibleBesideOpenCards`（有 open 卡时 `autoloop.recent.<id>.result` 可见）

### G4 — 拍板审计完整且可归因到设备

- **Metric:** 到达 autoloop POST 处理器的请求数 vs `~/.pi/eink/audit.log` 行数（含 400/404/409/413/502），及 `requestId` 与响应头 `X-Request-Id` 一致的比例
- **Baseline:** 0% 审计含设备身份（hub 对 owner 密钥恒记 `by="本人"`），测于 2027-01-01
- **Target:** 100%：每个到达处理器的请求恰好一行审计、`requestId` 与响应头一致，by 2027-01-12
- **Guardrail:** 日志不含 key/token/决策原文（只存 sha256 + 字节数）；不声称不可抵赖（本地文件可删改）；0600 + 5MB 轮转 3 份备份
- **Method:** `cd viewer && python3 -m unittest test_autoloop`（`test_one_audit_line_per_request_with_matching_request_id`）；`python3 scripts/gates/g1_api_e2e.py --state-file <state>` 的 `autoloop audit: …` 五条断言；线上 `! grep -q "Bearer " ~/.pi/eink/audit.log*`

### G5 — 带规则的卡片可归属到唯一业务线

- **Metric:** `rule` 非空的卡片映射到唯一业务线的比例（`mapped/ruleBearing`）；`rule=null` 系统卡归「未分类」不入分母
- **Baseline:** 0 / 14（近 20 张中 14 张带 `rule`，`tags` 20/20 空），测于 2027-01-01
- **Target:** 100%，by 2027-01-16
- **Guardrail:** 一条规则被多条线声明 → 该规则的所有卡片 `lineId=""`，响应顶层带 `mappingErrors:[{rule,lines}]`，`--cards` 与 G1 判红（不错误归因）；未分类卡照常显示
- **Method:** `python3 scripts/gates/g_control_cards.py --cards ~/.pi/eink/autoloop-history.jsonl` 输出 `mapped/ruleBearing/unclassified/conflicts/days`（取每日卡片快照，每张卡以最后一行为准；有台账时按当前台账现判归属，历史行记录的 `lineId` 与现台账不同不判红）
- **Progress:** 2027-01-02 生产台账写入 owner 选定的 4 条线映射（`ai-caiwu` 2 条规则、`ai-crm` 2、`ai-photo` 1、`heiyunshan` 2；`ai-crm 自动修复` 按 owner 决定不映射）；首个线上日快照 `mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1`——单日 6/6，近 30 天口径要等快照积累

### G6 — 主管简报每日归档，成功率可回溯

- **Metric:** 成功发布并归档的简报数；30 个应触发日中的成功率（`successDays/eligibleDays`，每天最多计一条）
- **Baseline:** 0 份归档（最近成功 2026-12-31 08:00:54 本地），测于 2027-01-01
- **Target:** 每次成功发布自动归档、保留 30 份；首个归档日起 30 个应触发日中成功 ≥90%（预计 2027-02-10）
- **Guardrail:** `python3 scripts/eval_supervisor.py` 15 金标 15/15 不降；归档失败不阻塞发布（只记 `push.log supervisor_archive_error`）；冷启动无完整日不得判通过
- **Method:** `python3 scripts/gates/g_control_cards.py --supervisor ~/.pi/eink/supervisor --slo --days 30 --min-ratio 0.9`；`python3 scripts/eval_supervisor.py`

### G7 — 决策延迟有数据（观察指标，不设改善目标）

- **Metric:** ask 卡 `decidedAt - createdAt` 的分布（p50 / p90 / 长尾），样本 n
- **Baseline:** decided-only p50 0.85 min（n=7；6 张 ≤1.6 min，尾部 17.9 / 197.4 min），测于 2027-01-01
- **Target:** 样本 n≥20 并产出 p50/p90 报告（milestone：hub `recentCards` 只有 20 条，须等每日卡片快照 + 审计日志积累；不设期限）
- **Guardrail:** 只统计真实卡；不以「降低延迟」为目标（研究记录检查 A：样本不支持把它作为首要目标）
- **Method:** `python3 scripts/gates/g_control_cards.py --cards ~/.pi/eink/autoloop-history.jsonl` 输出 `latency.decided`（自 batch 3 起每天 00:10 后追加快照）
- **Progress:** 2027-01-02 首个线上日快照 `latency.decided` p50 0.85 min（n=3）；目标 n≥20

### G8 — 桌面 command run 的执行回执有结论（观察指标）

- **Metric:** `zcode-desktop*` agent 的 run 中「投递即结束」（summary=已发送到已有会话）的占比，及 send ↔ stop 可可靠关联的比例
- **Baseline:** 最新 80 条样本（2026-12-30 09:29 ~ 12-31 09:36 UTC）中 29/29 条 `zcode-desktop*` run 投递即结束，测于 2027-01-01
- **Target:** 完成 Spike S1 并记录 adopt/adapt/reject 结论（隔离 dummy profile，不得用真实生产规则试跑）；可可靠关联 → 设「回执率 ≥80%」目标，否则保持观察（milestone）
- **Guardrail:** 任何会产生真实动作的测试须单独获批；结果闭环只依赖卡片 `result`，不依赖回执率
- **Method:** 只读 `GET http://127.0.0.1:3350/v1/runs`（owner key 经环境变量注入请求头，永不打印）按 `agent` 前缀 `zcode-desktop` 过滤；结论记入 `docs/CONTROL_PLANE_STEP2_SPEC.md` §8
- **Progress:** 2027-01-02 Spike S1 完成 → **reject：Step 3 不设「回执率 ≥80%」目标，G8 保持观察**。依据（静态阅读 + 只读 DB 聚合，未做会产生真实动作的 dummy 实测）：`zcode-desktop-send` 只记 `sessionId/sentAt/promptHead`，`zcode-desktop-watch` 按「新出现的 assistant `stop` 消掉最早的发送标记」做位置配对；全库 `turn_usage` 有 ≈6.5% 的轮次（cancelled 461 + error 648 / 16988）不以 `stop` 收尾、`session_input` 另有 137 条被丢弃，这些 run 的标记只会误报或被错误消费。可靠关联的钥匙在 ZCode DB（4 个绑定会话 36 条 `session_input` ↔ 36 条 `turn_usage` 一一对应），缺的只是发送端没记 input id——Step 3 若要做，先补桥 `/send` 返回 `inputId` 或按 `sentAt` 定位，并以 ≥50 次真实 run 证明关联率 ≥95%

## Subsystem goals

### autoloop 决策闭环（viewer `autoloop.py` + `AutoloopSection`） → serves G3, G4

- **Metric:** 负载上限与旧端兼容——`GET /autoloop` 合成最大负载（50 卡 × 2000 字 + 10 recent × 160 字）的字节数；新 App 对旧 server 缺省字段解码通过率
- **Baseline:** 无上限、无缺省表，测于 2027-01-01
- **Target:** 合成最大负载 ≤256KB；缺省表（`result=""`、`lineId=""`、`lineName=""`、`historyCount=nil`）逐字段解码测试 100% 通过（standard，自 2027-01-01 起常驻）
- **Guardrail:** 超限只裁响应副本的 `text`，快照不裁；`viewer/test_regression.py` 不变红
- **Method:** `cd viewer && python3 -m unittest test_autoloop.AutoloopStep2Unit`；`cd client/PiKit && swift test --filter AutoloopTests`

### supervisor 简报归档（viewer `supervisor.py`） → serves G6

- **Metric:** 每次成功发布产生的归档数与 `historyCount` 一致性；保留文件数
- **Baseline:** 0 份，测于 2027-01-01
- **Target:** 每次发布恰好 +1、`historyCount` = 保留文件数、最多保留 30（standard，自 2027-01-01 起常驻）
- **Guardrail:** `O_CREAT|O_EXCL` 不覆盖；0600 + fsync 文件与目录；清理不得删本次刚写入的文件；归档失败不影响发布
- **Method:** `cd viewer && python3 -m unittest test_supervisor.SupervisorArchiveTests`；`python3 scripts/gates/g_control_cards.py --supervisor viewer/testdata/control_cards/supervisor-history`（CI 金标）

## Met goals

<!-- Move achieved goals here with the date and final number. Don't delete
     them; they are the evidence the system works. -->
