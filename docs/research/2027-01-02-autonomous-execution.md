# 研究记录：哪些方案真能减少人工并自动推进项目（广度 + 深度）

> 日期：2027-01-02（v2，按 kimi-k3.1-pro 独立审查修正测量口径、做账试点事实与安全边界）。方法：只读测量本地系统（ZCode/pi 会话库、`hub.db`、业务线仓库、生产台账）+ 4 路并行联网调研（长跑自主 Agent 与编排 / 自进化与评测 / 电脑操作 Agent 与数字员工 / 把人工介入降到最低的治理）。来源见 §9。
> 触发：owner「就现在的方案，并没看到有助于减少人工精力同时还能自动化推进项目的可能性，只是机械的做数据结构化」；Step 2 其余工作（G2 等）已暂停。
> 上游：`docs/CONTROL_PLANE_STEP2_SPEC.md`、`docs/research/2027-01-01-control-plane-step2.md`、`heiyunshan/docs/agent-rate.md`。
> 同日已做：生产台账 12 个目标里 11 个按历史会话/日志/仓库取证后填值（§2.4）；`agent-rate` 因无逐任务工时记账未填。

## 1. 结论

**Verdict: 建议转向，幅度待试点验证。**

- **成立的判断**：控制平面（台账/目标/卡片/简报）只负责把状态显示清楚，本身不推进任何工作——这是设计事实，owner 的判断对。
- **测量到的事实**：卡片段的拍板量很小（3 周 28 张卡、14 张 ask、0 张未决，人答 p50 不到 1 分钟）；精力主要花在几十个交互会话里。近 14 天 2515 条本人消息中，「继续」111 条、「根据建议执行」109 条、点名要「审查」170 条（精确匹配合计 18%，≤8 字的短消息占 23%）。
- **待验证的推断**：本人主要在充当**调度员 + 审批员 + 评审触发器**，把这三件事交给机器，精力会显著下降。消息构成支持这个推断，但其余时间是在阅读、判断还是等待，现有数据分不开——所以先在两条线试点、用同一把尺子复测，再决定是否推广。

外部有数据支撑、且直接对应这三件事的做法：

1. **长跑闭环**：工作项带验收与预算，Agent 跑到完成，不再每轮停下等「继续」。
2. **信任拨盘**：可逆动作预授权，影子 → 抽检 → 自动逐级放权，首次失误降档；人只保留不可逆 / 超阈值 / 低置信三类例外。
3. **评审前置**：独立评审进入「完成的定义」，人只看每日摘要。
4. **例外驿站 + 每日批处理**：必须人做的动作（法人扫码、实名、U 盾、续费）做成两分钟卡并自动校验续跑；每天一个窗口集中处理。
5. **自动度量**：本人会话活跃时长、无人工介入完成率、Agent 化率从日志算出来，不再自报——这是判断前四件事有没有用的唯一标尺。

评测集是放权的前置地板。多 Agent 团队、自改代码、通用浏览器操作税务/网银后台属于「不做」。

## 2. 现状测量（2027-01-02，只读，可复现）

### 2.1 本人的时间去了哪里（会话活跃代理值）

取数：ZCode `db.sqlite` 与 pi 会话 JSONL 里本人发言的时间戳（UTC，已统一时区），过滤 harness 注入与自动化会话；相邻两条消息间隔不超过阈值算连续，每段时长记到**前一条消息所属的项目**，孤立消息按 2 分钟计。它是「人在 Agent 会话里活跃」的代理值：不含会议/钉钉/电话（偏低），间隔内也未必一直在工作（偏高），**不是人工工时的严格下界或上界**。阈值取 5 分钟与 15 分钟各算一次，给出区间。

| 指标 | 值 | 说明 |
|---|---|---|
| 会话活跃时长，近 7 天 | **26.7 h ~ 50.5 h** | 间隔阈值 ≤5 分钟 / ≤15 分钟 |
| 会话活跃时长，近 14 天 | **55.9 h ~ 106.7 h** | 同上 |
| 会话数 | 近 7 天 60 个有人类发言的 ZCode 顶层会话（另有 pi 会话） | |
| 消息构成（14 天 2515 条） | 精确催动 **11%**（继续×111、根据建议执行×109、执行×13…）；点名审查 **7%**；≤8 字 **23%**；>200 字 4% | 独立审查复现一致 |

按项目（间隔 ≤15 分钟）：

| 项目 | 近 7 天 | 近 14 天 |
|---|---|---|
| pi-eink | 23.7 h（**47%**） | 38.0 h（**36%**） |
| ai-crm | 5.7 h（11%） | 11.7 h（11%） |
| suhehui | 4.3 h（8%） | 10.6 h（10%） |
| design-engine | — | 10.1 h（9%） |
| ai-photo | 5.3 h（11%） | 8.0 h（8%） |
| heiyunshan | 2.9 h（6%） | 6.8 h（6%） |
| ZCodeProject / autoloop / 其它 | 各 ≤5% | 各 ≤8% |

两点读法：① 建控制平面本身是近两周最大的单项精力去处（36%，近 7 天 47%），超过任何一条业务线；② 即使按最紧的 5 分钟口径，近 7 天也有 26.7 h，已高于「每周 ≤20 h」的目标。

### 2.2 已经在无人值守跑的闭环（hub，2026-12-08 ~ 12-31）

| 项 | 值 |
|---|---|
| 运行总数 | 220（done 152 / nothing 35 / cancelled 33） |
| 「投递即结束」 | 36 条（`zcode-desktop*`：把活送到桌面会话就结束，之后由人盯着） |
| 卡片 | 28 张（ask 14、notice 14），0 张未决；已决 ask 人答 p50 0.85 分钟（Step 2 基线，n=7） |
| 端到端样本 | 「AI客服问题反馈」2 单从发现到修复、部署、群内回复（19 / 120 分钟）；「ai-crm 自动修复」9 runs；「芬芬设计需求」处理型 done 30 次（12-22 ~ 12-30）p50 4.8 分钟 |

结论：事件触发的短闭环已经成立，缺的是**目标驱动、可跨夜、自己判断完成**的长闭环，以及把人从「继续 / 同意 / 审查」里拿出来。

### 2.3 阻塞的类型（2027-01-02 晨报）

收款预订单卡在商户号未开通、外部数据套餐 30 天后到期需续费、886 家前置无进展、盈利模式未定、仓库落后 905 个提交。除「盈利模式」属业务口径外，其余都是**必须人做的第三方/法定动作**或**可逆的技术工作**——前者需要「两分钟卡 + 自动校验」，后者需要长跑闭环，两者都不是再建一个面板能解决的。

### 2.4 目标值的可取证性

| 目标 | 值 | 证据 | 口径强度 |
|---|---|---|---|
| startup/deep-dives-done | 10 | `startup/analyses/analysis-*.md` 中带裁决/结论的 10 篇：O55 / O66 / O67 / O68 / O69 / ai-coding-agent-dual / design-engine-commercialization / ecommerce-ai-cs-moat / ecommerce-design-moat / ecommerce-product-ops-moat；不含 consistency-test 复现测试与礼品鲜花回诊（非机会），42 篇 `opportunity-*` 扫描稿未计 | 中：计数规则是判断 |
| heiyunshan/human-hours-weekly | 50.5 | §2.1 代理值（15 分钟口径；5 分钟口径 26.7） | 中：代理值 |
| ai-crm/toflower-channels | 2 | 会话 `af196a99804c`：服务号账号 38 于 12-31 13:12 开 AI 接管并验证；企微客服账号 36 在线、有真实会话 | 强 |
| ai-crm/archive-configured | 1 | 会话 `9e51751ffdca`：01-01 19:33 两条群消息解密落库零失败 | 强 |
| ai-crm/cs-response-p50 | 69.5 分钟 | hub 已修复并群内回复的 2 单 119.9 / 19.2 分钟 | 弱：n=2 的观察值，不是稳定 p50 |
| ai-photo/design-backlog | 0 | hub 无未决卡片、无进行中运行 | 中：只覆盖 hub 入口 |
| ai-photo/design-turnaround-p50 | 4.8 分钟 | hub 处理型 done 30 次（12-22 ~ 12-30） | 中：只覆盖 hub 派发的需求 |
| ai-caiwu/pilot-bookkeeping | 0 | 会话 `2639d2809091` 12-31 13:25 结论：尚无一条「自动做账 → 申报表填写」可走通 | 强 |
| ai-caiwu/review-backlog | 0 | 批量未开跑，无产出进入审查 | 强 |
| ai-shop/profit-model-decided | 0 | 台账 blocker + 晨报 | 强 |
| ai-shop/tenants-live | 1 | 「上线」取「公开可达的租户店铺页」：`shop.heiyunshan.com/zh` 展示 wildwind 品牌与商品入口（01-02 探测 200）；未核是否有真实订单 | 中：定义待 owner 确认 |
| heiyunshan/agent-rate | 未填 | 需 `agent-rate.md` 的逐任务记账（标准工时冻结 + 实际人工分钟），目前不存在 | — |

11 个有机器可取的证据，其中 3 个口径偏弱；只有 Agent 化率需要先建任务记账。所有值与备注在 `~/.pi/eink/goals-state.json`。

## 3. 广度：候选方向全景

证据等级分三档：**规模化外部数据**（有公开量化数据的案例）、**外部案例**（厂商或个人自报，方向可信、数字未独立复核）、**研究或预览**（尚无生产证据）。

| # | 方向 | 证据等级 | 对本公司 | 结论 |
|---|---|---|---|---|
| 1 | 后台长跑闭环（issue → 沙箱 → PR；计划文件 + 测试作背压；断点续跑） | 规模化外部数据（Copilot coding agent；40% 的 PR 有 Agent 参与）+ 外部案例（Anthropic 长跑 harness、Codex `/goal`、Ralph） | 全部业务线的开发与运维工作；去掉「继续」 | 做 |
| 2 | 渐进放权 / 信任拨盘（影子 → 抽检 → 自动；首次失误降档） | 外部案例（Claude Code auto mode：手动审批 93% 本就会被接受；Brightlume 判据；kirupa 一人软件工厂） | 去掉「根据建议执行」 | 做 |
| 3 | 评审前置（机器评审进 DoD，人只看 PR） | 规模化外部数据（Copilot 评审 6000 万次、71% 给出可执行意见） | 去掉「做一个审查」 | 做 |
| 4 | 例外管理 + 每日批处理摘要 | 外部案例（kirupa；例外管理六阶段框架；无「减少 X%」量化） | 几十个会话间的切换与碎片化打断 | 做 |
| 5 | 自动度量（活跃时长 / 完成率 / Agent 化率从日志算） | 无业界成品；本地已验证可行（§2） | 替代自报；让两个黑云杉 KPI 可判 | 做 |
| 6 | 评测集作为放权地板（20–50 条真实 badcase，确定性评分优先） | 外部案例（Anthropic 实践）；ai-crm 已有部署门禁 evals | 方向 2 的前置 | 做 |
| 7 | 外部系统自动化：官方 API 优先 + RPA 兜底 + 关键节点人审 | 外部案例（电商订单、数电票乐企 API、网银 U 盾柜）；电子税务局 RPA 易因改版失效 | 苏河汇申报/开票、商户进件 | 有条件做 |
| 8 | 必须人做的动作远程化（法人确认二维码转发、材料预填） | 外部案例（微信商户开户官方流程） | 商户号、实名、续费 | 做（并入例外驿站） |
| 9 | 自进化：提示/技能优化（GEPA 类）、案例记忆（Memento 类） | 研究 + 早期案例：改 artifact 可行；改权重、自改代码无生产案例且已出现作弊 | 客服话术、设计需求理解 | 有条件做 |
| 10 | 数字员工平台（Fin / Sierra / Agentforce） | 规模化外部数据（ARR、单量）+ 厂商自报解决率 60–76% | ai-crm 客服已是同一形态 | 观察对标 |
| 11 | 通用电脑/浏览器操作 Agent | 厂商自报跑分高（OSWorld 85%+），独立评测真实长流程约 20% | 税务/网银后台 | 不做 |
| 12 | 多 Agent 团队 / 对等协作 | 研究或预览；token ×15；Cognition 明确反对并行写码 | 全部 | 不做；只读子代理 + 单写者 |
| 13 | 平台身份化接入（微信 AI 生态、淘宝闪购 MCP、Amazon Agent Policy、Web Bot Auth） | 趋势（2026） | ai-shop / ai-crm 渠道 | 观察 |

## 4. 深度：要做的方向如何落到现有栈

### 4.1 长跑闭环

- **机制**：工作项 = 目标 + 可执行验收 + 计划文件（JSON 清单，每轮重载，防上下文腐烂）+ 预算（时间/token/金额）+ 门禁（测试/编译/契约测试）作终止条件；小步 git 提交即检查点；端到端验证后才标 done；连续失败 N 次升级到人。
- **落点**：hub（`agent-autoloop` 已有 rules / schedules / runs / timers）增加「loop」型 run，驱动 pi 无头会话（pi 已有 subagents / background-tasks / schedule-prompt / safety-gate 扩展）；ZCode 侧已有 automation 与无头会话。pi-eink 只展示 run 的状态、预算、产物链接和最终结果。
- **护栏**：生产写默认不给（Replit 在明令冻结下删库的事故）；冻结要基础设施硬执行；拒绝即降级重试；每轮重载计划与规范。

### 4.2 信任拨盘

- **四档**：全自动 / 抽检 / PR 式审批 / 人写。升档判据借 Brightlume：近 500 个决策零关键错误、人工改动率 <15% 持续两周、回归通过；**首次失误即降档**；永久保留 1–5% 影子抽检。
- **保留动作（无论金额一律人批）**：付款/退款、改银行账户、对外发送（钉钉/微信/短信群发）、删除数据、生产库直写、覆盖他人未提交改动、强推。
- **无人值守部署的边界**（在任何自动放权之前逐项验证）：只在会话 worktree 内写；部署目标目录与环境走白名单，先 staging 后生产；启用前先做一次 kill switch 与恢复演练；每一类生产写/部署单独授权，不做「一键全放」。
- **落点**：pi-safety-gate 与 ai-shop 的 Agent 控制面（scope、高危工具审批、kill switch、调用审计）已有同类机制；把本人全局规则里的「修复/实现类：改完自行提交并部署 + 三类例外」形式化为每条线的策略文件，由机器执行而不靠 Agent 自觉。
- **验收**：「根据建议执行」类消息 → 0；每线每周例外数、每例外处理分钟数下降。

### 4.3 评审前置

- **机制**：完成 = 实现 + 自测 + 独立评审（只读子代理，读 diff、transcript、测试输出；确定性检查优先）+ 修完评审项。人只在每日摘要里看「已评审并合并」清单并抽查。
- **护栏**：评审器也会被博弈（DGM 伪造测试日志；评分器假收率约 20%）——评审必须读原始 transcript 与测试输出，且评审上下文与实现上下文分离。
- **落点**：pi-subagents / ZCode `general-purpose` 只读评审席（本仓库已在用），改为流程内自动触发。

### 4.4 例外驿站 + 每日批处理

- **卡片只留三类**：不可逆、超阈值、低置信（Agent 自报不确定）。**未批即拒绝（fail-closed）**：不提供「过期视为同意」；超过截止未批的例外把被阻塞的工作项标为 blocked，第二天在摘要里再出现一次。
- **人工例外驿站**：每个必须人做的动作生成一张「两分钟卡」——做什么、链接/二维码、截止时间、完成后 Agent 自动校验并续跑被阻塞的工作。法人确认二维码可远程转发；实名/人脸/U 盾/短信码/合同签署/监管报送不能交 Agent。
- **每日一个窗口**（30 分钟）看例外队列 + 摘要；推送只保留不可逆与告警。
- **落点**：hub cards（已有 ask / fyi / quiet）+ pi-eink autoloop 卡片 + 推送策略。

### 4.5 自动度量

- 本人会话活跃时长、消息构成、会话数：从会话库算（§2.1 方法，固定窗口、逐段归属、两个阈值都报）；无人工介入完成率：从 `hub.db` 的 runs 算；Agent 化率：按 `agent-rate.md` 的最小记账字段，从各线日志自动生成任务记录（ai-crm 审批队列、suhehui 审核、design-engine 采纳、hub runs），标准工时由本人一次性冻结。
- **落点**：先作为独立的只读脚本按周跑出数（不经过 viewer 的 script goal，G2 保持暂停）。之后若 owner 重新开启 WP1b，再把两个黑云杉 KPI 接成 script goal；脚本经人工审核后才开开关。

### 4.6 外部系统（有条件）

- 苏河汇：实名、短信、U 盾、签章是人工档；批量走官方接口（乐企有营收/开票量门槛）、否则 RPA + 改版监控；批量操作要限速留痕，避免触发风控核查。
- 商户进件/资质：材料预填 + 法人远程确认。

### 4.7 自进化（有条件）

- 每条线先有 20–50 条真实 badcase（ai-crm 已有），改提示/技能前先过 eval；再用 GEPA/DSPy 类工具自动调提示与技能；把「会话考古」产品化成案例记忆——Agent 遇到问题先检索过往成功解法，不训练权重。

## 5. 目标如何从「显示」变成「推进」

以 `pilot-bookkeeping`（0 / ≥2）为例，12-31 的会话把现状分得很清楚：

- **本地可逆、步骤已明确的部分**：只读导出两家试点公司的数据到本地隔离库，以 `data_mode=benchmark_audit` 跑管道 B（做账），生成本地报表与申报表草稿。这部分没有任何一步需要人盯着，却停在 0——因为现在没有东西负责把它做完，台账只负责显示 0。
- **完整目标还缺的五环**（会话同一结论里列出）：本地总账不是亿企账套；非零申报没有独立入口；校验规则只服务零申报；税种映射有缺口；申报提交单的确认门禁未接通。这是实打实的开发工作，可以进长跑闭环（在仓库里、带测试、可回滚），但真实亿企/税局填写必须有人质检与法定动作。

改法：目标未达 → 规划 Agent 依据目标定义与晨报生成「下一个实验」工作项（带验收）→ 进入长跑闭环 → 结果自动回填目标值（脚本取数，或带出处的取证备注）。人只在遇到生产写入/法定动作时收到例外卡。

## 6. 推荐路线与量化目标

| 阶段 | 进入条件 | 做什么 | Agent 工作量（估） | owner 投入 | 判定 |
|---|---|---|---|---|---|
| P0 度量 | 无 | 活跃时长/消息构成/完成率脚本化（独立只读脚本，按周跑）；hub runs 补成本与 token 用量记录；冻结控制平面新功能 | 0.5–1 天 | 一次 15 分钟确认口径 | 每周自动出数，与 §2.1 对得上 |
| P1 两线试点 | P0 出数；每线 10–30 条金标样本 + 返工率基线；策略文件初稿经 owner 过目 | ai-crm 问题反馈 + ai-caiwu「本地做账 + 申报草稿」跑「长跑闭环 + 策略文件 + 评审进 DoD」 | 3–5 天 | 两次 30 分钟（策略文件、结果复盘） | 两线催动类消息 → 0；返工率不高于基线 |
| P2 例外化 | P1 达标；kill switch 与恢复演练通过 | 卡片三类化、每日窗口、人工例外驿站、推送收敛 | 3–5 天 | 定每日窗口 | 会话活跃时长较 P0 基线 −50% |
| P3 推广 | P2 达标 | 目标缺口驱动的工作队列推广到其余线；外部系统 API/RPA；评测集 + 提示优化 | 按线估 | 逐线拍板保留动作清单 | 5 分钟口径 ≤20 h/周；无人工介入完成率不低于基线；每线每月因误操作回滚 ≤1 次 |

**Step 2 已交付物的处置**

| 处置 | 内容 |
|---|---|
| 保留并直接复用 | 台账与目标声明（现已带值）、hub 卡片接入、简报归档、审计留痕、WP1b 执行器（开关保持关闭） |
| 停 | G2 窗口与更多结构化字段（原截止 2027-01-26 作废，重启时重定） |
| 改用途 | App 首页从「业务线与目标展示」改为「例外队列 + 每日摘要 + 各线 run 结果」 |

**跨仓单写者**：P0 只动 pi-eink 的只读脚本；P1 的 loop 型 run 是 hub（agent-autoloop）的改动，策略文件在 pi-safety-gate，试点线的业务改动在各线仓库——每仓同一时间只由一个会话写；hub 的 rules 正由另一个会话在改，loop run 只加代码不动 rules。

**必须说清的不确定性**：会话活跃时长里有多少能被去掉是估计。方向性证据有（93% 的审批本就会被接受；一人软件工厂 5 个月 189 个合并 PR），但没有「减少 X%」的纵向数据；METR 的随机对照实验提醒监督成本会被低估（实际慢 19%，本人却觉得快 20%）。模型成本目前无法估算（hub 80/80 条 run 没有 cost 字段），P0 先补量。所以每周复测，连续 4 周不降就回退或重设计，而不是加更多功能。

## 7. 不做什么

多 Agent 团队与对等协作；让 Agent 改自己的门禁/评估器；通用浏览器 Agent 操作税务、网银后台；继续加面板与结构化字段；微调权重；A2A 类协议改造。

## 8. 需要 owner 拍板

| # | 事项 | 建议默认 | 可选项 | 影响 |
|---|---|---|---|---|
| 1 | 试点线 | ai-crm 问题反馈（已有端到端样本）+ ai-caiwu「本地做账 + 申报草稿」（全可逆） | 换成 ai-photo 设计需求（量最大）或 heiyunshan | 决定 P1 的金标样本从哪条线先建 |
| 2 | 保留动作清单与阈值 | §4.2 的清单原样；金额阈值先设单笔 ¥0（任何付款都人批），跑两周后再调 | 增删类别；给低金额开口子 | 决定哪些事永远到不了自动档 |
| 3 | 未批例外的处理 | 未批即拒绝，次日摘要再提一次 | 无（不提供过期自动同意） | 安全边界，不建议放宽 |
| 4 | 每日例外窗口 | 固定 30 分钟，时段由你定；推送只留不可逆与告警 | 每天两次短窗口 | 决定被打断的节奏 |
| 5 | 无人值守部署边界 | 仅 worktree 内写 + staging；生产部署仍由你在场确认 | 对白名单内的可逆部署开放夜间自动上线（需先过 kill switch 与恢复演练） | 决定夜间工作能否到「已上线」 |
| 6 | Agent 化率的标准工时 | 由你按每类任务抽样一次性冻结，写入 `agent-rate.md` | 委托 Agent 抽样拟稿、你审定 | 没有它 `agent-rate` 无法计算 |
| 7 | `tenants-live` 的「上线」定义 | 公开可达的租户店铺页（当前值 1） | 改为「有真实订单」（当前值需重核） | 影响该目标是否达成 |

## 9. 来源

长跑与编排
- GitHub Copilot coding agent 文档 — https://docs.github.com/en/copilot/concepts/agents/coding-agent/about-coding-agent（2026）
- Octoverse 2025（40% 的 PR 有 AI 参与）— https://thenextweb.com/news/github-universe-copilot-fusion-octoverse-agents（2025-10）
- Claude Code Routines — https://code.claude.com/docs/en/routines（2026-04-14，research preview）
- Effective harnesses for long-running agents — https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents（2025-11-26）
- Ralph 循环 — https://ghuntley.com/ralph/（2025-07-14）
- Durable execution — https://temporal.io/blog/the-durable-execution-behind-always-on-agents；https://www.inngest.com/docs/durable-execution/durable-agents（2026）
- Don't Build Multi-Agents — https://cognition.com/blog/dont-build-multi-agents（2025-06-12）；多 agent 研究系统 — https://www.anthropic.com/engineering/multi-agent-research-system（2025-06-13）
- Codex 长任务 — https://developers.openai.com/blog/run-long-horizon-tasks-with-codex（2026-03）
- METR 时间地平线 — https://metr.org/blog/2026-11-20-q4-2026-capability-update（2026-11-20）
- Replit 删库事件 — https://fortune.com/2025/07/23/ai-coding-tool-replit-wiped-database-called-it-a-catastrophic-failure（2025-07-23）

放权、例外与注意力
- Claude Code auto mode — https://www.anthropic.com/research/claude-code-auto-mode（2026-03-25）
- Shadow Mode Rollouts — https://brightlume.ai/blog/shadow-mode-rollouts-ai-agents-pilot-production（2026-04-17）
- Nightowl AI Software Factory — https://www.kirupa.com/ai_fundamentals/nightowl.htm（2026-11-14）
- AI Exception Management — https://xalios.com/blog/ai-exception-management-operations（2026-12-17）
- The Supervision Cost of AI Adoption — https://vijayantagupta.com/writing/the-supervision-cost-of-ai-adoption（2026-06）
- Least Privilege for AI Agents — https://www.microsoft.com/en-us/security/blog/2026/07/16/least-privilege-for-ai-agents-identity-access-and-tool-binding（2026-07-16）
- Copilot 代码评审 6000 万次 — https://blog.github.com/ai-and-ml/github-copilot/60-million-copilot-code-reviews-and-counting（2026-03-05）

评测与自进化
- Demystifying evals for AI agents — https://www.anthropic.com/research/demystifying-evals-for-ai-agents（2026-01-09）
- GEPA — https://arxiv.org/abs/2507.19457（ICLR 2026 oral）
- Darwin Gödel Machine — https://sakana.ai/dgm/（2025-05-30）
- Memento — https://arxiv.org/abs/2508.16153（2025-08）
- The Goodhart Mirage（评分器噪声）— https://arxiv.org/html/2612.39507v1（2026-12）

数字员工与外部系统
- OSWorld 2.0 排行榜 — https://leaderboard.steel.dev/leaderboards/osworld-2（2026-09-30）
- Fin / Sierra 对比 — https://www.myaskai.com/blog/intercom-fin-sierra-ai-comparison-2026（2026）
- 上海乐企联用指引 — https://shanghai.chinatax.gov.cn/xxgk/tzgg/202601/t479230.html（2026-01）
- 微信商户开户意愿确认 — https://pay.weixin.qq.com/static/help_guide/business_registration.shtml
- 德恒：智能体合规边界 — https://www.dehenglaw.com/cn/newscontent/0008/036755/2.aspx
- Amazon Agent Policy — https://www.digitalapplied.com/blog/amazon-ai-agent-policy-march-2026-automated-seller-rules（2026-03-04）
- 淘宝闪购 MCP — https://ebrun.com/20260809/693735.shtml（2026-08-09）

未查到可信来源、因此未写入结论的项：「人工介入减少 X%」的纵向对比、decision budget 的成形实践、A2A 生产采用率、DGM 式自改代码的真实业务部署。
