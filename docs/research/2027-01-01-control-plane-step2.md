# 研究记录：控制平面下一步（Step 2）该做什么

> 日期：2027-01-01（v2，按 kimi-k3.1-pro 独立审查修正数字与口径）。方法：只读测量现有系统（rung 2），未改代码/配置。
> 来源会话：pi `01a2ba57-6b62-715c-8cff-a19d4b4d7bd5` 第 29–36 轮（2026-12-29 ~ 12-31）。
> 注：本记录写于仓库尚无 `PRINCIPLES.md` / `GOALS.md` 时（当时 `elemental.py check` → FAIL），用 `AGENTS.md` 的不变量与已定决策代替原则。
> 2027-01-01 更新：目标矩阵已获批准并落为 `docs/GOALS.md`（G1–G8 与本记录 §目标矩阵同名同义），原则落为 `docs/PRINCIPLES.md`。

## 1. 待检验的主张

把会话第 35 轮的建议重述为可证伪形式：

> 「先实施 autoloop 卡片接入，随后另开三个 spec（项目控制卡+verify、信号/知识库+外部雷达、单项目闭环试点）」
> 能推进目标 **「用极少精力控制所有项目」**，且不会破坏既有护栏（readonly 边界、pi 语义单一实现、不重造 autoloop）。

判据：(a) 规划对现状的描述是否与实测一致；(b) 三个后续 spec 的相对优先级是否被数据支持。

## 2. 基线（2027-01-01 01:06 +0800 快照，可复现）

| 维度 | 实测值 | 取数方式 |
|---|---|---|
| 业务线可验证目标 | **0 / 6** 条线具备「目标值+取数方式+判定规则」；`metrics` 非空仅 2 条且都是纯文本 `{"label":"租户","value":"N"}`；`reviewedAt` 6/6 为空 | `~/.pi/eink/portfolio.json` |
| autoloop 卡片（近 20 张） | notice 12（全部 `by=None` 自动关闭）/ ask 8（全部人答：钉钉·企微 7、本人 1）；`tags` **20/20 为空**；`rule` 14 张有值、**6 张为 null（系统卡）**；带 `result` 文本 **16/20**（ask 6/8、notice 10/12；id 13、10 两张已决 ask 尚无结果） | hub `GET /v1/state` → `recentCards` |
| 人答延迟 | ask 卡 decided-only **n=7，p50 = 0.85 分钟**；6 张 ≤1.6 min；尾部 17.9 min 与 197.4 min 两条。若对无 `decidedAt` 的卡用 `closedAt` 回退则 n=8、p50 0.85（本记录固定用 decided-only） | 同上，`createdAt → decidedAt` |
| autoloop runs | **最新 80 条样本**（2026-12-30 09:29 ~ 12-31 09:36 UTC，`hasMore=true`，不是 7 天全量）：`done` 70 / `nothing` 10；其中 **29 条 `zcode-desktop*` run 的 summary 全为「已发送到已有会话」**（投递即结束）；30/80 有 token usage；**成本上报 0/80**；错误 0 | hub `GET /v1/runs`（2 页） |
| hub 费用 | 周：136 轮、`cost=0`、`missingCost=136`（**100% 未上报**）；全量累计 $9.56 | `GET /v1/state` → `spending` |
| viewer APNs（7 天） | ask 10、approval 2（仅 12-26）、intercom 32、bg 134（仅 12-26~28，旧行为已修）；`apns_rate_limited` 133（全在 12-27） | `~/.pi/eink/push.log` 按 `event`/`kind` 计数 |
| supervisor | 每日 1 次（deepseek-flash）；目录**无历史归档**；最近成功 2026-12-31 08:00:54（本地）；快照时 `lastError=supervisor_unavailable / bridge offline`——该字段由 preflight 与每次 watcher poll 写入，**不能据此推断「最近一次触发失败」** | `~/.pi/eink/supervisor/{state,brief}.json` + 目录列表 |
| 审计身份 | hub 对 owner 密钥回答恒记 `by="本人"`，无设备维度；viewer 的 `autoloop_answered` 事件不含设备 id | `kernel/http.ts:32,215`；`viewer/autoloop.py` |

## 3. 对照原则（以 AGENTS.md 不变量代替）

- 「不重造 autoloop」「viewer 独立进程」「身份与能力分开」：后续方案均不触碰 hub 调度内核，沿用 owner/readonly 边界 → 无冲突。
- 「已定决策别推翻」：控制卡作为 `portfolio.json` 的**增量字段**（不改 `metrics` 语义、旧 App 忽略未知键）→ 无冲突。Step 1 的 D1/D4 如需修订必须显式登记。
- 「pi 语义别在客户端重造」：控制卡派生状态只在 viewer 计算 → 无冲突。

## 4. 最便宜的证伪检查及其结果

**检查 A（不支持一个假设，但不足以证伪）**：若「审批延迟」是主要痛点，人答延迟应很长。实测 decided-only p50 0.85 分钟（n=7）——本样本**不支持**把降低中位延迟作为首要目标。但样本小、只覆盖单一近期窗口、存在 17.9 / 197.4 分钟长尾，且没有测跨入口切换成本，因此不能据此「证伪」；延迟与统一入口价值保留为观察项（G7）。

**检查 B（修正规划里的一句话）**：规划称「自动化中台已经存在，接成执行层即可」。实测 29 条 `zcode-desktop*` run 全部「已发送到已有会话」后立即结束（这些 rule 用 `use:"command"`，由 `~/.local/bin/zcode-desktop-send` 只投递不等待），成本上报 0/80 → **固定桌面 command 这条链路是派单而非执行追踪**。结论不推广到整个 hub：triage / `zcode-group` 等其它 agent 的 run 语义不同，30/80 有 token usage。链路是否可补上回执由 Spike S1 验证。

**检查 C（确认最大空缺）**：「结果可验证」需要每条业务线有目标值、取数方式、判定规则。实测 0/6 → 这是所有自动化（含 P2 自动修复闭环）的前置条件：没有判定规则，自动修复无法被客观验收，只能 agent 自评（规划自己列出的反模式）。

**检查 D（可行性约束）**：卡片归属业务线若依赖 hub 规则 `tags` 则 20/20 为空、不可行 → 映射必须声明在 pi-eink 侧（业务线 → 规则名）；且 6/20 的 `rule=null` 系统卡无法按规则名映射，指标需把系统卡排除出分母。

**检查 E（权限缺口的能力边界）**：hub 的密钥持有者只有 owner / worker / channel / source 四类（`kernel/http.ts:32`），没有只读或限定动作的 owner 密钥 → 「scoped action token」无法由 pi-eink 单方面实现，属跨仓库提议。

## 5. 判定

**Verdict:** Adapt

会话第 34–35 轮的规划与对 AUTOLOOP_SPEC 的评价成立（方向正确、定位准确：卡片接入是五层控制平面第 3 层的一条通道，是第一步）。后续顺序按**范围与前置依赖**调整（只有「暂缓自动修复」被基线直接支持；其余后置项是范围选择，不是基线证明了其价值低）：

- **保留**：卡片接入作为 Step 1，完成上线部署。
- **合并为 Step 2（可验证控制底座）**：WP4 简报归档（第一天上线，为 30 天窗口计时）、WP1a 控制卡声明 + 人工当前值、WP2 决定→结果闭环（`result` 透出 + 带设备身份的审计）、WP3 卡片↔业务线映射 + 每日卡片快照；WP1b（脚本取数执行）默认关闭，待 WP1a 证明指标可用后再做。
- **后置到 Step 3+**：统一 attention 归一（审批量低，先靠每日快照与审计埋点）、外部雷达、单项目自动修复闭环试点（前置条件 = ≥2 条业务线具备可判定的 goal）。
- **不做**：以「降低决策延迟」为目标；在 pi-eink 单方面实现 scoped token；把本地审计文件包装成「不可抵赖」。

完整方案见 `docs/CONTROL_PLANE_STEP2_SPEC.md`（v2）。

**Outcome:** pending
