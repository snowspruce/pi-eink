<!-- 独立审查原文（kimi-k3.1-pro，2027-01-01，只读）。审查对象：CONTROL_PLANE_STEP2_SPEC.md v1 与研究记录 v1。逐条修法见 CONTROL_PLANE_STEP2_SPEC.md §15；基线数字以研究记录 v2 为准（本原文中的复算值已并入）。 -->

> 仓库登记（2027-01-01，非审查原文）：审查原文判定为「With fixes」，对应 adapt（采纳并按 spec §15 修订）。

**Verdict:** adapt

### Strengths

- **§1、§8：边界清楚。** 明确不重造 autoloop、不执行 `verify`/部署/回滚、不在 pi-eink 单方面实现 scoped token；S1 采用 timebox，未把跨仓库执行回执硬塞进 Step 2。
- **§2、研究记录 §2：部分基线可独立复现。** 根据 `/tmp/pi-step2-review/hub-state.json` 与 `/tmp/pi-step2-review/push-log-7d.jsonl`：
  - 近 20 卡确为 notice 12 / ask 8、`tags` 20/20 为空；
  - run 确为 done 70 / nothing 10，最近秩 p90≈0.283 分钟，四舍五入为 0.3 分钟，80/80 无 `usage.cost`；
  - `spending.week` 确为 136 轮、`missingCost=136`，全量累计 cost=$9.556516；
  - APNs 确为 ask 10、approval 2、intercom 32、bg 134，另有 133 次 `apns_rate_limited` 全在本地日期 2026-12-27。
- **§4.1、§4.3：声明与派生分离方向正确。** `goals[]` 是增量声明，派生状态只在 viewer 计算，符合“pi 语义别在客户端重造”；非法 goal 单线 fail-closed、不拖垮其它线，也是合理降级。
- **§4.2：人工放脚本、声明只存脚本名，值得保留。** 失败保留上一次成功值而非写入坏值的方向也对；但执行安全边界仍需按下文补齐。
- **§5、§6：readonly 基础强制点可复用。** 现有全局 POST 在分发前已拒绝非 full 设备（`viewer/api.py:4009-4017`）；`autoloop.overview()` 对 readonly 始终令 `cards/recent=[]`（`viewer/autoloop.py:306-317`），所以新增 `lineId/lineName` 不会经 autoloop 泄漏给 readonly。
- **§7、§9：归档失败不阻塞简报发布、WP0 先写回归测试，顺序合理。** 现有 `scripts/eval_supervisor.py` 也确实是确定性的 15 金标执行器，不依赖 LLM。
- **Step 1 源码引用大体准确。** 当前 `CARD_KEYS=17`、`RECENT_KEYS=9`（`viewer/autoloop.py:48-52`）；`decide(srv, card_id, action, body)` 尚无 `ident`（`viewer/autoloop.py:665`）；supervisor 发布点是 `viewer/supervisor.py:1059`；现有 `_log` 事件为 `autoloop_disabled/enabled/reconciled/answered/auth_failed`。`_portfolio` 与 Swift `PortfolioLine`/`PortfolioMetric`/`SupervisorBrief` 的字段引用也与 spec 所描述的 Step 1 基础一致。

### Issues

#### Critical

**C1 — §5/§6/§10/§14：最终 API 键数互相矛盾，且 D4 决策变更登记不完整。**

- **问题与证据：** §5 把 `CARD_KEYS/RECENT_KEYS` 改为 18/10；§6 又在最终 `cards[]/recent[]` 增 `lineId/lineName`，所以最终 API 必然是 **20/12**。§10.3 却仍要求 recent **==10 键**，无法同时满足。现有 schema 是 `additionalProperties:false`（`docs/api/native_api_v1.schemas.json:3410,3482`），现有测试还精确断言键集合并禁止 `result`（`viewer/test_autoloop.py:243-249,521-523`）。
- 同时，Step 1 的 D4 明确写着不透出 `result`（`docs/AUTOLOOP_SPEC.md:51,135,237,253`），§14 却没列 `AUTOLOOP_SPEC.md`；D1 的“审计落 hub 事件日志”也应补充 viewer 设备审计的新分工。
- **修法：** 明确区分“内部 whitelist 18/10”与“最终 API 20/12”，或统一最终模型为 20/12；将 §10.3 改为 12。登记 D1/D4 的有意修订，并同步 `AUTOLOOP_SPEC.md`、schema/OpenAPI、`test_autoloop.py`、G1、PiKit 模型注释、`NATIVE_API_V1.md`、`NATIVE_CLIENT_PLAN.md` 与 fixture。

**C2 — §4.2：当前“声明与可执行分离”不足以作为安全或可实施的“只读”执行边界。**

- **`lineId`/路径：** goal id 和 script 名有正则，但 `lineId` 没有；现有解析只把它当任意文本（`viewer/work_ledger.py:37-39,55-56`）。仅检查 realpath 位于总根目录，仍可能用 `../` 选择其它业务线脚本。必须同时校验 lineId、拒绝路径分隔符，并确保解析后的父目录恰好是该 line 的目录，而不只是总根目录之下。
- **符号链接/硬链接：** 若先 realpath 再检查 `is_symlink`，最终 symlink 已被消解，检查会失去意义。应对原始路径 `lstat`，再解析并做 `commonpath`/`relative_to` 校验，同时处理 TOCTOU。硬链接在“目录仅管理员可写”前提下不额外扩权；若 agent 也能写脚本目录，则整个边界失效，必须写明目录 owner/mode 与威胁模型。
- **环境/cwd：** “不继承 `EINK_*`/APNs”不是最小环境；`BASH_ENV` 可在非交互 bash 启动时执行文件。cwd 内同名程序是否被调用取决于 `PATH`，不能靠 cwd 本身保证。应使用绝对 `/bin/bash`、固定白名单环境和固定 `PATH`，显式剔除 `BASH_ENV/ENV/SHELLOPTS/BASHOPTS/CDPATH` 及动态加载变量。
- **脚本本身：** 人工放置的 shell 仍是任意代码，可联网、写文件、读取其它密钥；“只读环境”并未提供 OS 级只读沙箱。如果目标只是“portfolio 声明不能注入命令”，应准确命名；如果要求真正只读，需独立用户/容器或 OS sandbox。
- **资源与并发：** 未规定超时杀进程组、stdout/stderr 上限、重复执行互斥及执行期间锁边界。30 秒只杀直接 bash 会留下子进程；无限输出可在 JSON 解析前耗尽内存。应 `start_new_session` + kill 整个进程组、限制输出字节、单 worker/每 goal 去重，且不得持状态锁或 HTTP 请求锁等待子进程。
- **修法：** 把以上作为 WP0 的可执行安全契约和负例测试；另定义取数开关文件及默认值，建议默认 disabled，人工审核脚本后显式启用。

**C3 — §3 G3、§5、§10：现有 App 渲染逻辑不能达到“100% 已决卡结果可见”。**

- **证据：** recent 仅在没有可见 open 卡时显示，并且只渲染 `prefix(5)`（`client/Apps/Shared/AutoloopSection.swift:60-77`）。即使给 `recentRow` 加第二行，open 卡存在时结果仍完全消失，API recent 后五条也不会显示。
- **修法：** 先定义 G3 的分母是 API recent 10、UI 前 5，还是全部已决卡。若目标确为“App 可见”，应让 recent 独立于 open 卡渲染，并显示目标范围内的全部卡片；增加“有 open 卡时 recent 结果仍可见”的 XCUITest。若只想做轻量摘要，应收窄 G3，不得声称 100%。

**C4 — §2/§3 G5/§6/§10.5：映射基线与目标口径不一致，按当前数据 `unmapped=0` 不可达。**

- **证据：** 基线用 `tags` 为空解释 0/20，实际映射却改为 `rule`。`/tmp/pi-step2-review/hub-state.json` 中 14/20 有 rule、6/20 的 rule 为 null（卡 28、27、24、20、18、17）。这些系统卡无法通过“规则名精确匹配”映射。
- “未映射显示未分类不丢失”与验收 `unmapped=0` 也相互冲突；冲突时“第一条生效”仍会显示一个确定但可能错误的业务线，不符合“唯一业务线”语义。
- 此外，`recentCards` 只有 20 条，不能据此证明“近 30 天”覆盖率。
- **修法：** 将指标拆成 `rule-bearing cards mapped` 与 `system/unclassified cards`，明确 null-rule 不进入前一分母；定义未分类是否允许及目标值。冲突卡应 `lineId="" + mappingError=conflict`，同时门禁红，而非错误归因。提供覆盖整个 30 天窗口的卡片导出/分页取数方法。

**C5 — §4.2/§4.3：数值与状态文件缺少防污染契约，可能破坏整个 portfolio 解码或错误复用旧值。**

- **证据：** 现有请求解析直接使用 Python `json.loads`（`viewer/api.py:157-175`），其可接受 `NaN/Infinity` 及溢出为 inf 的数字；spec 只写 `<number>`，没有明确有限数、bool、上下界。若随后原样序列化，会产生严格 JSON/Swift 无法接受的值。
- `goals-state.json` 仅说“0600、原子写”，未定义 schemaVersion、损坏恢复、未来 `checkedAt`、并发 read-modify-write，也未定义同一 goal id 改 `method/unit/script` 后是否复用旧 current。
- **修法：**
  - 对 target/current 统一拒绝 bool、NaN、Inf；负数是否允许按指标语义决定，不应一刀切；定义最大有限值/精度范围。
  - `checkedAt` 由 server 写入，拒绝异常未来时间；手写 current 后清理旧 error。
  - 复用现有原子写模式的 tmp+pid/fsync/os.replace/dir-fsync（`viewer/work_ledger.py:116-135`），增加状态版本、损坏时 fail-closed 和 `stateError`，不得把损坏文件静默当空后覆盖。
  - 状态键加入声明指纹，或明确规定改变 method/unit/script 必须作废旧 current。

**C6 — §7：归档文件名可能相撞并覆盖成功历史。**

- **证据：** 文件名仅含日期与 `generatedAt`；现有发布逻辑只拒绝“更旧”的 `generatedAt`，相等仍可接受（`viewer/supervisor.py:1046-1059`）。因此两次成功发布可写同一路径，违反“每次成功发布自动归档”。
- **修法：** 使用 server 接收时间及唯一 `promptId`/run id，采用禁止覆盖的创建方式；写后 fsync 文件和目录。保留清理不得误删刚写入的文件，`historyCount` 应按实际成功归档文件计算。

#### Important

**I1 — §2、研究记录 §2：hub `result` 基线数字错误。**

- **证据：** `/tmp/pi-step2-review/hub-state.json` 中仅 **16/20** 的 `result` 非空，不是 18/20；缺失 id 为 28、27、13、10。分项为 ask 6/8、notice 10/12。
- **修法：** 将 spec 与研究记录改为 16/20，并说明两张 decided ask 卡 13、10 尚无 result。Step 2 只能提高“已有 result 的可见率”，不能据此声称所有决定均已产生执行结果。

**I2 — §2 G7、研究记录 §2/§4 检查 A：延迟样本口径和“证伪”结论过强。**

- **证据：** 按 `createdAt→decidedAt` 只有 **n=7**，p50=0.84865 分钟；对无 decidedAt 的 notice 卡 9 使用 closedAt 才得到 n=8、p50=0.84874 分钟。按同一回退口径是 **6 张 ≤1.6 分钟**，不是 7 张；另有 17.863 与 197.434 分钟两条尾部样本。
- p50≈0.8 分钟本身成立，但小样本、单一近期窗口和显著长尾不能证伪“审批延迟是主要痛点”，更不能测出跨入口切换成本。
- **修法：** 固定 G7 是否允许 closedAt 回退，分别报告 decided-only 与 fallback；把结论改为“本样本不支持把降低中位延迟作为首要目标”，保留长尾与统一入口价值为观察项。

**I3 — §2 G8、研究记录 §2/§4 检查 B：run 基线把不同 agent 混为一谈。**

- **证据：**
  - 导出的是 id 222–143 的最新 80 条，时间仅覆盖 2026-12-30 09:29 至 12-31 09:36 UTC，`hasMore=true`，不能称为完整“近 7 天 80 个”。
  - 只有 **29/80** 的 summary 是“已发送到已有会话”，不是 done 70 全部如此。
  - **30/80 有 token usage**（input/output/cached），只是 80/80 都没有 cost；因此“usage 全为空”错误，“成本上报 0/80”成立。
  - 29 个桌面派单 run 来自 `zcode-desktop*`；其它 run 包括 triage 和 `zcode-group`，语义不同。
- **修法：** 改为“最新 80 条样本”；G8 分开统计固定桌面 command run 的首轮回复/usage 回执率与其它 agent。结论“固定桌面 command 投递即结束”成立，但不能推广成整个 hub 都没有执行回执。

**I4 — §8 S1：spike 检查了错误的适配器，且已有更直接的完成信号可复用。**

- **证据：** 出问题的桌面 agents 在 `/Users/wangke/.agent-autoloop/rules.json:94-151` 使用 `use:"command"`；实际 `/Users/wangke/.local/bin/zcode-desktop-send:190-206` 只 POST `/send`、打印“已发送”并退出。`plugins/zcode/agent.ts:83-100` 是另一条 headless CLI 适配器，已经会读取 response/session/usage。
- 现有 `/Users/wangke/.local/bin/zcode-desktop-watch:208-291` 已只读桌面 DB，识别 assistant stop 与 token 字段并消费发送标记，这是比真实业务规则试跑更直接的调查入口。
- **修法：** S1 改查 `plugins/command/agent.ts`、桌面发送脚本、桌面桥及 watcher 的 stop/usage 语义，明确多消息排队时 send↔stop 如何关联。先用静态代码和隔离 dummy profile/session；不得用真实生产群规则做试跑，任何会产生真实动作的测试须单独获批。

**I5 — §2、研究记录 §2：supervisor 时间与“最近一次触发失败”表述不准确。**

- **证据：** `/tmp/pi-step2-review/supervisor-state.json` 的 `lastSuccessAt=1798675254117`，转换为 **2026-12-31T00:00:54Z，本地 08:00:54**，不是研究记录的 11:47。目录确无 history。
- 当前 `lastError=supervisor_unavailable / bridge offline` 存在，但不能证明“最近一次触发失败”：bridge preflight 在 interval 判断之前（`viewer/supervisor.py:893-912`），后续 watcher poll 也会写入该错误，而不产生新触发。
- **修法：** 改为“最近成功 08:00:54；快照时 lastError 为 bridge offline”，不要从该 state 推断失败触发次序。G6 应基于带时间戳的触发与归档记录计算。

**I6 — §3 G2：连续 7 天判定不可执行，且 freshness/error 规则可掩盖失败。**

- `goals-state.json` 只有最新值，没有每日历史，无法在事后证明“连续 7 天”。
- `2×cadenceHours` 允许 cadence=24 时旧值近 48 小时仍算可判定；cadence 最大 720 时更甚。脚本已经失败但旧 current 尚未 stale 时，按 G2 定义仍算成功。
- 试点若共 4 个 goal，90% 实际意味着 4/4；按两线分别还是合并计算未定义。冷启动与 manual 自报也可制造表面通过率。
- **修法：** 试点固定 cadence=24h；每日追加快照，记录分母、每 goal 的 `lastAttemptAt/lastSuccessAt/error/checkedAt`。`judgeable` 至少要求 current 有限、fresh、最近一次取数成功；两线分别达标。连续窗口从首次完整成功后开始，空历史 fail-closed；script/manual 分开报告。

**I7 — §3 G6、§13：30 天成功率公式会漏算中断，工期与窗口也未衔接。**

- “成功=距上次成功≤26h”只评价已有成功之间的 gap，长时间中断后的多个缺失日不会逐日计入；无成功记录时还可能 vacuous pass。手动重复跑也不能等价于每日调度成功。
- 若按约 7 天实施完成后才开始归档，到 2027-02-01 没有完整 30 天窗口。
- **修法：** 按本地日期的应触发 slot 计算 `successDays/eligibleDays`，每天最多一条，缺档即失败；26h 仅作为独立 liveness guard，冷启动无数据不得通过。WP4 独立且应第一天先上线积累窗口，否则顺延截止日。§13 所谓“G6 没有 G1 无从度量”不成立。

**I8 — §3 G7：Step 2 末 n≥20 缺少可行取数路径。**

- **证据：** 当前 `recentCards` 总共只有 20 张，其中 ask 仅 8 张；继续用同一端点无法得到 20 个人答样本。按现有速率，在实施约 7 天内新增到 20 也缺乏依据。
- **修法：** 使用获授权的 hub 历史只读导出，或从 Step 2 起持久化决策并延长观察到 n=20；不得为凑样本混入 notice 的 closedAt 或自动关闭卡。

**I9 — §3 G4、§5、§10：审计“完整率”与追溯/不可抵赖能力均未形成闭环。**

- 单测“有一行且字段正确”不能证明 100%；需要请求数与审计数可关联。API 在 JSON 解析/413 阶段提前返回的路径（`viewer/api.py:3884-3893`）也不会进入 `decide()` 的审计事件。
- sha256 前 12 位+长度只能用于候选文本 corroboration，不能恢复原文；短文本可被字典猜测，48 位前缀也不足以支持强抗抵赖。普通可删除、可轮转的本地文件不具备防篡改性。
- 审计字段中的 `result` 实际是 HTTP 状态，不是后来的业务执行结果，容易制造“结果闭环已完成”的误读。
- 未定义磁盘满/轮转失败时决策已成功但审计缺失的行为，也未定义 hash 对原文还是 trim 后文本、长度按字符还是 UTF-8 字节。
- **修法：** 增加 requestId，明确完整率分母及所有提前返回路径；将 HTTP 字段改名 `httpStatus`。固定 canonical UTF-8 文本和长度口径；若只需设备归因，明确“不声称不可抵赖”，若需强审计则另设防篡改/签名与原文保留方案。定义审计写失败的响应、告警和补记机制。

**I10 — §4、§7、§12：契约仍有多处设计决策，兼容策略需逐字段写死。**

- `PortfolioGoal` 未明确 range 是否闭区间、up/down 时 targetMax 是否必须 null、cadence 是否整数、manual 是否禁止 script、每线 goal/rule 上限、未知键处理。
- `goalsError` 同时像 line 级和 goal 级错误；§4.2 脚本错误实际应落到 GoalView.error，需要统一。
- manual endpoint 缺少 `invalid_current`、非 manual goal、line 不存在、state 写失败、413/400/403 等错误契约。
- 新 App×旧 server 的缺省表未给出：`goals=[]`、`goalsError=nil`、`autoloopRules=[]`、`result=nil`、`lineId/lineName=""` 都应明确并测试。
- **`historyCount`：** 仅把 schema `required` 增加不会自动破坏 Swift，因为当前是自定义 decoder（`Models.swift:592-600`）；但若新增非可选 Int 且未提供缺省，旧 server 解码会失败，缺省 0 又会把“旧 server 不支持”误报成“0 份归档”。
- **修法：** 给出完整 JSON Schema/API 示例与错误表；`historyCount` 建议 `Int?`、不列 required，旧 server 显示“未知/不显示”而非 0。readonly 下明确 `GET /portfolio` 的 goals/detail 是否可见，并验证 POST 403 且状态不变。

**I11 — §4.3/§4.5：freshness 与业务状态混在一个枚举，会在数据失效时清除注意力。**

- 当旧 current 原本是 at-risk，超过阈值后 status 变为 stale，`goal_at_risk` 反而消失；脚本持续失败最终会使首页不再提醒，恰与“极少精力但不漏异常”相反。
- **修法：** 拆成 `trackStatus=on-track|at-risk|unknown` 与 `freshness=fresh|stale|error`，或至少让 stale/unknown/error 也产生 `goal_stale/goal_error` attention；增加对应首页与只读测试。

**I12 — §6、§14：App 接线引用和文件清单不准确。**

- macOS 的 `PortfolioLineSheet` 类型不存在，实际是 `PortfolioListSheet`（`PortfolioView.swift:964`、`MacHomeView.swift:778-794`）。
- iOS 的 `HomeRoute.portfolioLine` 和 macOS `portfolioInitialLineId` 确实存在，但 `AutoloopSection` 当前没有导航回调；需要穿过 `WorkbenchHomeView`/macOS detail，而 §14 漏了 **`WorkbenchView.swift`**。
- `updateGoalCurrent` 还需要 WorkbenchViewModel 更新缓存/刷新，亦在被遗漏的文件中。
- recentRow 当前连 rule 都不显示（`AutoloopSection.swift:229-244`），若真机要求 recent 显示业务线名，需明确写出，而不能只改 open card header。
- **修法：** 更正类型名，补齐 Workbench/ViewModel 接线文件和回调签名，分别描述 open/recent 的 lineName 与点击行为。

**I13 — §9/§10：测试与门禁尚不能按描述自动执行。**

- 新 viewer 测试会被 unittest discover 自动发现，但 `g_control_cards.py` 和 `eval_supervisor.py` 不会因新增文件自动进入 `scripts/ci_local.sh`；当前 CI 只显式执行 viewer/ruff/G8/npm/PiKit/build（`scripts/ci_local.sh:57-77`）。
- `--state`、`--cards` 的实际命令都还需要 portfolio 路径，spec 的 CLI 形状不完整。
- fixture 虽计划加入 script goal，却没有列出 fixture 专用脚本/状态/config；也没有预置带 result 的 recent 卡及映射。现有 fake hub recent 默认为空（`scripts/native_fixture.py:391-392`）。
- “改坏 status → G1 红”要求 G1 先有覆盖该语义的 fixture 和断言；目前仅写“G1 增 10 条”无法证明。
- **修法：** 明确 CI 使用 golden fixture，真实 7/30 天 SLO 使用独立 scheduled runner；把校验器显式接入 CI/门禁。补齐安全负例、fixture 脚本、recent result、旧 server 解码和 mutation anchor，并逐条列出 14 个 goal 样本及 G1 新断言。

**I14 — §14：触及多个单写者文件，却未指定写者/串行边界。**

- **证据：** `Models.swift`、`APIClient.swift`、`Localization.swift`、`viewer/api.py` 均在单写者清单中（`AGENTS.md:126`；`docs/NATIVE_CLIENT_PLAN.md:204-208`）。
- **修法：** 指定 B/I1/Q 的文件归属与合并顺序；Step 1 与 Step 2 对这些文件应在同一 worktree 串行，或先提交 Step 1 再 rebase。开工前运行冲突雷达，不得让 WP2/WP3 并行修改同一模型/API 文件。

**I15 — §5 判定、§13：范围与顺序论证有部分逻辑跳跃，也存在更便宜的分阶段方案。**

- 0/6 目标声明及桌面回执缺口足以支持“暂缓自动修复”；但低审批量不能证明统一 attention 价值低，外部雷达后置也只是合理范围选择，并非被基线验证。
- WP1 的完整脚本执行器不是最小可行必需：可先做声明+manual current 的两线试点，验证指标是否稳定，再决定是否承担脚本安全成本。
- 若日级 cadence 足够，可在 supervisor snapshot 阶段调用**同一个安全 runner**，延后独立 15 分钟 watcher；这减少调度复杂度，但不会免除执行安全要求。让 supervisor 模型自行取数则是非确定性的，不应替代硬门禁取数。
- **修法：** WP4 提前积累归档；WP1 拆成 1a 声明/manual 与 1b 安全脚本执行；WP2/WP3 在不冲突的文件边界下独立推进。研究结论改为“基于范围与前置依赖的排序”，不要包装成所有后置项均被数据证明。

**I16 — §12：把删除 audit/history 当回滚，破坏审计与历史证据。**

- **修法：** 回滚只停止新增写入并保留只读历史；需要隔离时 rename/quarantine，而非默认删除。另补 `goals-state.json` 的版本迁移与损坏恢复，不应只靠 revert 代码。

**I17 — §3 G1/G5、§4.1：覆盖率与唯一映射可被无意义配置“做绿”。**

- 每线填一个无业务意义的 goal、或把全部 rule 随意映射到某条线，都能满足形式覆盖；manual current 还可直接填成 target。
- `on-track` 当前只表示达到静态阈值，goal 又没有 targetDate，不能表示按时间“在轨道上”。
- **修法：** 把 G1 名称收窄为“schema 声明覆盖率”；试点使用 owner 审核的 goal 清单/金标，至少核对目标语义、单位、方向、取数来源和复查日期。G2 分开报告机器取数与人工自报，不能把算术派生等同于事实已验证。

#### Minor

**M1 — §4.4/§14：模块名不一致。** 新文件叫 `control_cards.py`，启动却写 `goals.start_watcher(srv)`。统一为 `control_cards.start_watcher`，并写清启动一次、默认开关及配置读取时机。

**M2 — §5/§10：审计轮转与 shell 判定有歧义。** “5MB×3”需说明是当前文件+3 个备份还是总共 3 个；`grep -c "Bearer "` 在 0 匹配时退出 1，不能直接放进 `set -e` 门禁。改用结构化禁止字段检查及 `! grep -q`，并覆盖轮转后所有文件。

**M3 — §3 G3：160 字 result 不能单独保证响应 ≤64KB。** open card 的 text 未截断且数量未设上限（`viewer/autoloop.py:235-253`）。应规定分页/数量与字段上限，并用合成最大负载测试；否则把 64KB 改为样本观察值而非不变量。

**M4 — §7：归档日期时区和计数口径未定义。** 明确文件名日期使用 UTC 还是本地日期、相同 generatedAt 的处理、historyCount 是全部成功文件还是仅当前保留的最多 30 份。

**M5 — §5：`_clip` 不在 autoloop 模块。** 现有实现位于 `viewer/push.py:203-205`。复用时明确共享一个 helper，不要在两处写出不同截断语义。

### Declined to judge

- 试点业务线及具体业务 target 是否合适：属于 §11 的业务拍板，未替用户决定。
- 导出快照之后的实时 hub/viewer 状态：按调整后的要求未再探测，结论仅覆盖 `/tmp/pi-step2-review/README.md` 所载 2027-01-01T01:06:31+0800 快照。
- 卡片 `result` 文本是否真实完成业务动作：它是 hub/agent 回执，未做独立生产验证。
- 真机 UI、IME、VoiceOver 及 `scripts/native_gate.sh` 全部机门是否通过：本次全程只读，未运行测试或门禁。
- 桌面上完成信号在复杂排队/崩溃场景下能否可靠一一对应：静态证明 watcher 有 stop 信号，但关联正确率需 S1 的隔离实验验证。

### Assessment

**Ready to implement? With fixes.** 方向、分层和增量契约思路成立，但当前草案存在最终键数矛盾、结果可见性/映射目标不可达、脚本执行安全边界不足及归档覆盖风险，不能直接进入实施。先关闭全部 Critical，并补齐 G2/G6 的可执行判定、兼容契约与 CI 接线后，才适合作为实施 spec。