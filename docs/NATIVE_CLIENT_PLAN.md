# pi 原生客户端（iOS + macOS）方案与工期

> 状态：**实施中**（Phase 0–2 核心已完成并标注 ✅；Phase 3 仅 macOS 壳基础；Phase 4 部分启动：G5a 真机自动化与只读 caps/限流门禁已有，其余未开始）。
> 最近更新：2026-12-27（上架准备：`PrivacyInfo.xcprivacy`（Tracking=false、Data Not Collected、UserDefaults CA92.1）+ iOS/macOS 资源打包；`InfoPlist.strings` en/zh-Hans 补齐显示名/相机/相册/本地网络用途 + `NSLocalNetworkUsageDescription`；隐私政策/支持页 `https://eink.blueberry.cafe/{privacy,support}.html` 上线；ASC API 写入 appInfoLocalizations/versionLocalizations（zh/en 描述、关键词、支持/隐私/营销 URL、推广文本，`whatsNew` 被首版状态拒绝）；`docs/APP_STORE_METADATA.md`、`docs/appstore/metadata.json`、App Store 截图脚本 `scripts/appstore_screenshots.sh`（6.9" iPhone + 13" iPad，zh/en）；`docs/SECURITY_REVIEW.md` 审计 + 修复 `ServerURLPolicy` 公网明文 HTTP 校验（PiKit 131 tests）；G0 增加隐私清单/purpose strings/打包产物断言）。Pi 语义对齐 P0：`runPhase`（runPhase 状态机：idle/running/settling/compacting/retrying + stale-phase 兜底与 stop 复位）、`deliverAs=steer/followup`（bridge/viewer/PiKit/App Queue↔Steer 切换）、compaction/branch_summary 结构化卡片（tokensBefore/fromId + 可展开 Markdown 摘要 + 上下文 ≥85% warning）、session 树活动分支过滤（viewer/server 共用 `active_branch_rows`，branching 元数据 + 分支横幅 + 分支摘要分隔行，旧 v1 线性兼容）、`trusted`+`resources` 可见性（会话设置行 + 未信任横幅）、`/suggest` 分组（builtin/extension/prompt/skill/model + App 分组标题）；契约 schema/OpenAPI/NATIVE_API_V1/DESIGN 同步；G1/G3 断言扩充）。2026-12-26（版本更新 P0：bridge protocol/features、`GET /version`、批量重载空闲会话、Settings「版本与更新」；验收见 `docs/VERSION_UPDATE_P0.md`；App 端会话重载：`actions/reload` + Session 设置维护入口 + 模型弹窗旧 bridge 内联重载；通知/交互 P0：`ui_prompt_start/end` 统一等待横幅 `session.waitingForUser`、已知 customType 归一化；验收标准见 `docs/NOTIFICATION_INTERACTION_P0.md`；助手运行态 activity 条：阶段/工具 chip/脉冲点/本地 elapsed + API `activityKind`；新建会话 `forceNew` + spawn 兜底；ProjectSessions 顶栏直排修跳动；`/sessions?project=` 定向扫描与路径/摘要缓存优化载入；通知卡完成态紧凑内联/失败态卡片、子代理终态 5 分钟保留与本地化；模型弹窗 `/suggest` offset/limit 分页与“加载更多”；全页面亮暗截图审查）。
> 本文件保留原始方案、功能清单与工期估算；逐项落地状态见下方「实施状态」，机器证据见
> `docs/NATIVE_GATES.md`，接口契约见 `docs/NATIVE_API_V1.md`。
> 目标：SwiftUI Multiplatform 原生 iOS/macOS 客户端，覆盖现有移动端全部功能与体验清单；保留现有 Web 手机页与 Kindle 墨水屏端不变；保留反向隧道架构。

## 已完成项标记（2026-12-24）

- [ ] **控制平面后续（owner 2027-01-02 暂停 Step 2 其余工作）**：方向与路线见 `docs/research/2027-01-02-autonomous-execution.md`（长跑闭环 / 信任拨盘 / 评审前置 / 例外驿站 + 每日批处理 / 自动度量；待 owner 拍板 7 项后再开 spec）。生产台账 11/12 目标值已按证据填入（`agent-rate` 缺逐任务工时记账未填）。
- [ ] **控制平面 Step 2 批次 4（WP1b + Spike S1）：脚本取数执行器（默认关闭）+ 桌面 run 回执结论（2027-01-02）**：`method.type=script` 的 goal 只在 `~/.pi/eink/goals.json` 为 `{"scriptEvaluation":true,"watcher":…}` 时由 viewer 求值（开关逐次读取——关掉无需重启；文件缺失/损坏一律按关闭）；触发 = supervisor 触发前 + 常驻线程 `eink-goals-watcher`（15 分钟一轮，两个开关同开才求值）。执行契约（spec §4.2）：`goals-scripts/<lineId>/<script>` 原始路径 `lstat` 拒符号链接、`realpath` 后父目录恰为本线目录、`fstat` 比 inode、总目录 0700；`/bin/bash --noprofile --norc`；环境白名单；独立进程组 + 30 s 杀整组；stdout/stderr 各 ≤64KB；首行 JSON。失败保留旧值并带错误码（13 个），从未成功则 `unknown`/`error`；失败退避 15 分钟。**App 零改动**（接口形状不变，无需发版）。Spike S1：现有 send/watch 是位置配对，给不出逐次回执（全库 ≈6.5% 轮次不以 `stop` 收尾）；一一对应的钥匙在 ZCode DB `session_input → turn_usage`，发送端缺 input id → 判定 G8 保持观察指标、Step 3 不设回执率目标（spec §8）。生产：无脚本、开关文件不存在 = 关闭。门禁：viewer 737→756（`test_control_cards` 29→48）、G1 482→488、mutate 15/15 全红（新增 `WP1b-boundary`，并修复两处早已失配的旧靶点与 G3 用例超时，这套检查首次完整跑到结论）；`native_gate.sh` ALL GATES GREEN、`ci_local.sh` CI LOCAL OK。
- [ ] **控制平面 Step 2 批次 3（WP3）：卡片 ↔ 业务线映射 + 每日快照 + App 业务线入口（2027-01-02）**：`GET /autoloop` 的 `cards[]`/`recent[]` 按台账 `autoloopRules` 精确匹配填 `lineId/lineName`，冲突（一条规则被多条线声明）全部留空 + 顶层 `mappingErrors`（readonly 也带；同线重复折叠）。每日快照：卡片 `~/.pi/eink/autoloop-history.jsonl`（卡行在前、日标记收尾，含 `createdAt/decidedAt`、不含正文/回答/结果，90 天）与 goal `~/.pi/eink/goals-daily/<date>.json`（0700/0600，90 天）。校验器 `--daily [--slo]` / `--cards`（冷启动判红）接入 `ci_local.sh`。App：已归属卡头部业务线胶囊 + 已归属 recent 行整行入口 → 业务线详情（iOS push / macOS `PortfolioListSheet`）；冲突警告横幅。门禁：G1 482/482、G3 62 tests、viewer 737、mutate `G1-mapping`；独立审查 With fixes → 2 Important（快照 `createdAt` 恒空、同线重复规则口径分裂）已修。已随 iOS 0.1.12 (23) / macOS 0.1.12 (121) 发布；生产台账已写入 4 条线的映射，首个线上日快照（2027-01-02）`mapped=6 ruleBearing=6 conflicts=0`、`latency.decided` n=3。剩余：G5 近 30 天口径与 G7 n≥20 要等日快照积累；`ai-crm 自动修复` 规则按 owner 决定不映射（它的卡再出现时会显示 `mapped < ruleBearing`）；WP1b 已于批次 4 实现（默认关闭）；2027-01-02 真机定向已核对卡片业务线胶囊与 recent 行（`testNativeE2EDeviceAutoloopLineNames`），仍未验证：VoiceOver 焦点实际朗读、特大字号、G5a 全量。
- [ ] **控制平面 Step 2 批次 2（WP1a）：目标声明 + 手工当前值 + 状态派生 + App「目标」区块（2027-01-01）**：`portfolio.json` 每线可声明 `goals`（10 字段，任一非法 → 整线 `goals=[]` + `goalsError`）与 `autoloopRules`；状态文件 `~/.pi/eink/goals-state.json`（0600、原子写、指纹随声明变更作废旧值、损坏另存 `.corrupt-<ts>`、不可读原地保留）；`trackStatus`（met/unmet/unknown）与 `freshness`（fresh/stale/error/none）独立派生，`goal_unmet/goal_stale/goal_error` 进 `attentionReasons`。API：`GET /portfolio` 增 `goals/goalsError/autoloopRules/goalsStateError`；新增 `POST /portfolio/lines/{id}/goals/{goalId}/current`（manual 专用）。App：业务线详情「目标 · N」区块（iOS 分区 + macOS 内联面板共用 `PortfolioGoalRow`；manual goal 在可写设备上打开填值 sheet）。门禁：G1 477/477、viewer 711、PiKit 197、`g_control_cards.py --portfolio/--state` 金标 13/13 接入 `ci_local.sh`、mutate「trackStatus 阈值改严格 → G1 红」；独立审查 Approve（Important：读异常曾被当损坏隔离 → 已修）。试点 goal 清单经 owner 对话框审核（ai-caiwu 2 / ai-crm 3）并写入生产台账。门禁 `/tmp/pi-native-gate-logs/20270101-210629` ALL GATES GREEN + `CI LOCAL OK`（`/tmp/pi-ci-local/20270101-212744`）；发布 iOS 0.1.12 (22) TestFlight VALID + macOS 0.1.12 (120) Sparkle（release worktree `wt-release-0112-22` @ `7845e5e`）；viewer `rev: 01f0c17`。**未做**：WP1b（脚本取数，默认关）、WP3（卡片↔线映射、每日快照、`autoloopRules` 实际生效）、真机全量 G5a（目标区块与 manual 填值已于 2027-01-02 真机定向核对：`testNativeE2EDevicePortfolioGoalsManualValue`）、其余 4 条线的 goal（G1 目标 6/6 待 owner 补）。
- [ ] **控制平面 Step 2 批次 1：决定 → 结果闭环与审计 + 简报归档（2027-01-01）**：`AutoloopCard` 20 键 / `AutoloopRecentCard` 12 键（`result` ≤160 字、`lineId/lineName` 占位恒 `""`）、open `text` ≤2000、≤50 卡、响应 ≤256KB；审计 `~/.pi/eink/audit.log`（每请求一行、`X-Request-Id`、只存 sha256 + 字节数、0600 + 轮转、失败重放）；简报发布归档 + `historyCount`。App：「最近决策」独立成区（有 open 卡也显示），行带 `rule` 与结果行（`DSListRow.detail`），默认 5 条 +「更多」；简报页显示归档数。门禁：G1 453/453（新增 4 组断言 + 校验器）、G3 61 tests（新增「有 open 卡时 recent 结果可见」）、mutate 两例、`g_control_cards.py --supervisor` 金标接入 `ci_local.sh`。四项拍板已定（spec §12），`docs/GOALS.md` + `docs/PRINCIPLES.md` 落档；独立审查 With fixes → Important 已修（孤立代理字符 400 + 照常审计）。`/tmp/pi-native-gate-logs/20270101-180415`（G0 viewer 686 / ruff / PiKit 196 / 双端构建、G1 453/453、G2 196、G3 61 tests 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113 → ALL GATES GREEN）；发布 iOS 0.1.12 (21) TestFlight VALID + macOS 0.1.12 (119) Sparkle（release worktree `wt-release-0112-21` @ `115b87e`）。真机定向 5/5 通过（autoloop 四条 + 动态字体回归），真机全量 G5a 未跑；批次 2/3（WP1a/WP1b/WP3）待开工。
- [x] **agent-autoloop 拍板卡片（2027-01-01）**：`viewer/autoloop.py` daemon watcher 用 hub owner key（`~/.pi/eink/autoloop.json` 仅启动读一次、url 仅 loopback/HTTPS、key 每次现读且只取 `owner` 字段）每 20s 轮询本机 agent-autoloop hub `GET /v1/state`，内存快照 + generation 单飞；`GET /api/v1/autoloop`（17 键 CardView 白名单，不透出 link/ref/about/result/fyi；readonly 仅 status）、`POST /api/v1/autoloop/cards/{id}/answer|resolve`（严格校验，changed:true→200 / changed:false→409 already_answered / 404 card_not_found / 400 / 401→502 hub_auth_failed / 超时 GET 对账）；推送游标 `~/.pi/eink/autoloop-notified.json`（seen/pending/lastOkAt：首启基线不推、重启按 createdAt>lastOkAt 补推、未投递 pending 重试）；`viewer/push.py` 新增 `_NOTIFY_LOCK`（串行化 notify 防 dedupe 互写）+ `autoloop_payload`（`PI_AUTOLOOP`、cardId/action.id 字符串）；App：`WorkbenchViewModel.autoloop`（404 隐藏）、`AutoloopSection`（banner / readonly status / 卡片选项+recommend 高亮 / 文字回答 / status+recent prefix 5 / 乐观已决与 409 重拉）、`piapp://autoloop` 深链与 `PI_AUTOLOOP` 推送点击回首页滚动卡片区、zh/en 本地化；契约四件套、viewer `test_autoloop.py` + `test_e2ee`、PiKit `AutoloopTests`、fixture fake hub + `/__control/autoloop*`、G1 断言同步。
- [ ] **autoloop 前端用例 + 深链修复 + 真机验证（2027-01-01）**：修复 `piapp://autoloop`（推送点开的同一路由）冷启动后不滚到卡片区块；新增 6 条 XCUITest（G3 60）；真机（iPhone 15 Pro）autoloop 四条 4/4 通过并留截图，现有回归四条通过。修复已随 iOS 0.1.12 (20) 发到 TestFlight（ASC 回读 `VALID`）；真机全量 G5a、真实 hub 上的作答、G5 人工项仍待做。
- [ ] **autoloop 首页分区对齐设计系统（2027-01-01）**：分区拆成常规 List 行（标题 + 等宽计数、11pt 等宽状态行、`DSListRow` 最近决策 + 分隔线），卡片内边距与选项按钮按 DESIGN.md（自适应宽度，不再整宽），`ui_snapshot.sh` 补首页 autoloop 四态截图，`DESIGN.md` 登记该分区。已随 iOS 0.1.12 (20) 发到 TestFlight，macOS 0.1.12 (118) 同步发布；这次样式改动未跑真机（手机上是 TestFlight 包，真机门禁会换成开发签名包），真机作答用例按惰性行改写后尚未在真机运行。
- [x] **App 技能选择器与 Skill Chip（2026-12-29）**：Composer `+` 菜单「技能…」→ 可搜索技能 sheet（分页 `/suggest?q=/skill:`、本地名称/描述过滤、最近使用、未信任/空态/错误状态）→ 输入 pill 顶部可移除 chip；发送 `/skill:<name> <task>`（空任务裸命令）；技能与图片互斥；原始 `/skill:` 斜杠输入保留；`DESIGN.md`/CHANGELOG/本地化/fixture/G3 同步。
- [x] **App 回复 ctx.ui 阻塞对话框（2026-12-28）**：bridge 拦截共享 `ExtensionUIContext` 的 `confirm/select/input`（新 feature `uiAnswer`、`/state.uiDialog`、`/act/uianswer`，12s 无回复/无活跃轮询回退桌面 TUI；`editor`/`custom` 仍 observe-only）；viewer snapshot `session.uiDialog`（full caps）+ `actions/uianswer`；PiKit `UiDialog`/`ActionPayload.uiAnswer`；App `UiDialogCardView`（确认/选项/输入）并在有 `uiDialog` 时隐藏桌面等待横幅；契约/文档/fixture/G1/XCUITest 同步。
- [x] **主管简报未启用处理（2026-12-29）**：`GET /supervisor/brief` 新增 `disabled`（无有效简报且 enabled=false/缺 sessionId）；台账页隐藏未启用入口；简报页 disabled 中性说明、不显示运行按钮；`never` 仅表示已启用未运行。G3 SupervisorStatesAndReadOnly 覆盖 disabled；viewer 551 tests；需下次 App 构建生效。
- [x] **Work Ledger + 只读主管会话（2026-12-28/29）**：`portfolio.json` 扩展 `reviewedAt/derived`，`POST /portfolio/lines/{id}` 可编辑 next/blocker（双字段必填、返回富化 line）；Home 只留底部安静入口 `home.portfolioEntry`（业务线不在首页重复出现）；二级页 `PortfolioListView` 过滤/紧凑行/编辑 sheet + `SupervisorBriefView`（未读/已读清除、错误态/上次失败 banner、只读门控、复制/打开会话）；`viewer/work_ledger.py` + `viewer/supervisor.py`（确定性 snapshot/严格 schema+逐项目 evidence 校验/定时 watcher/手动 run 202 异步/锁/heiyunshan 会话 cwd 校验/10min pending timeout）；`scripts/eval_supervisor.py` + 15 金标 15/15；API 文档/schema/OpenAPI/fixture 相对时间/G1 **398**/G3 Workbench 93.8s 同步；独立三路审查 P1/P2 修复。G3 新增 `testNativeE2ESupervisorStatesAndReadOnly`（ready 错误 banner/disabled 409 本地化/unavailable/invalid/never、只读设备隐藏编辑与运行且不标记已读）；AdaptiveA11y 暴露的键盘/发送后 LazyVStack 跟随回归已修复（视口高度变化与消息追加在布局外重钉，滚动定向回归全过）。仍遗留：真实 supervisor 会话定时跑与 LLM 基线未在 CI 执行；Mac 新 UI 无 UI test。
- [x] **首页业务线降级为二级组合视图（2026-12-28，2026-12-29 收敛为单一入口）**：Home 不渲染任何业务线卡/顶部聚合行，只在底部保留唯一安静入口 `home.portfolioEntry`（副标题显示条数/待处理数/简报未读）→ `PortfolioListView`（`portfolioList.line.<id>`）→ `PortfolioLineDetailView`；macOS Workbench 同步仅保留底部入口打开 `PortfolioListSheet`（列表→线详情→项目选择）。`PortfolioLine.needsAttention(in:)` 判定待处理计数；G3 Workbench 与 SupervisorStatesAndReadOnly 断言首页不再出现 `home.workLedgerAttention`。
- [x] **首页业务线组合视图（2026-12-28）**：`GET /api/v1/portfolio`（声明源 `~/.pi/eink/portfolio.json`：`lines[]` 的 id/name/summary/stage/next/blocker/metrics/dirs；缺失或非法文件返回空 lines；dirs 相对 project root 或绝对路径，按 `/projects` 可见性规则挂接主项目、一个目录只归第一条声明它的业务线）；PiKit `PortfolioLine/Metric/Response` + `APIClient.portfolio()`；iOS 首页新增「业务线」section（卡片 + 推入 `PortfolioLineDetailView`：声明信息、项目行→ProjectSessions、该业务线会话行→Session）；macOS `MacWorkbenchDetail` 同样卡片 + `PortfolioLineSheet`（选项目→侧栏选中）；契约/文档（schemas/openapi/NATIVE_API_V1.md/DESIGN.md）、fixture（demo-line/alpha-line）、G1 断言、viewer 单测、PiKit 单测、G3 XCUITest（打开业务线→项目→返回）同步。
- [x] 后端 `/api/v1`：配对/设备管理/revoke/caps/只读强制/pair 限流/projects 分页搜索/临时会话/roots/sessions/messages/images/SSE/suggest/history/queue/bglog/enter/resume/动作/qedit i+text（G1 201/201、viewer 417 tests、ruff）。
- [x] PiKit：模型/宽松解码、REST+SSE、Keychain/缓存、图片迭代压缩、设备 API、深链解析、路径转义（100 tests，18 条真实集成）。
- [x] iOS/macOS App：配对/Keychain（真机重启免登录）、项目/会话/会话导航、流式 transcript/Markdown/工具/图片、运行态 5s 档、approval/ask/队列编辑/todos/bg/subagents/workflow 卡片、输入区/图片压缩/斜杠/历史、设置/设备管理/roots/只读 UI 门禁、macOS 菜单/MenuBarExtra/Settings 壳。
- [x] 深链 `piapp://session/<sid>`：iOS+macOS scheme 注册、解析校验（字符集/长度/拒绝路径穿越）、路径段转义、Home 替换栈消费；G3/G5a 深链测试通过。
- [x] 分享：仅保留会话链接（`session.share`）；消息级/代码块/图片分享已按 2026-12-25 反馈移除（对齐 Web 手机端）。
- [x] 后台刷新：iOS `BGAppRefreshTask` 刷新最近会话 snapshot+cursor 入 `SessionCache`、失败重排/过期取消/404 清理/冷启动离线缓存；真实系统调度仍未验证。
- [x] 门禁：`scripts/native_gate.sh` G0–G4/G6/G7 全绿（最新日志 `/tmp/pi-native-gate-logs/20261225-152022`，G7 45 项断言 + G8 35 项设计系统守卫）、真机 G5a 已复跑通过（日志 `/tmp/pi-native-device-logs/20261225-162651`，5 passed / 2 skipped）、突变检查 4/4 变红还原（上一轮运行，本轮小改动未改门禁断言）。
- [x] macOS Sparkle 2 自动更新 + 公证 DMG 打包脚本：Sparkle SPM（仅 macOS target，from 2.11.1）+ macOS Info.plist `SUFeedURL`/`SUPublicEDKey`/`SUEnableAutomaticChecks`/`SUScheduledCheckInterval`/`SUAllowsAutomaticUpdates`，`MacUpdater.swift`（`SPUStandardUpdaterController(startingUpdater: true)`）与 app 菜单「检查更新…」，`scripts/mac_release.sh`（默认 Debug 校验；`--release` 归档/Developer ID 导出/DMG/公证/staple/spctl/appcast；`--upload` 才 scp 到 VPS）。机器证明：xcodegen 生成的 Info.plist 键、macOS/iOS 构建、G8、`bash -n scripts/mac_release.sh`、G7 逻辑/源码断言；人工：真实公证/上传/首个 appcast 发布与首次启动更新体验。
- [x] **0.1.12 (18) TestFlight 重新构建（2026-12-30）**：基线 `4fbbf36`（含 `ca0e440` workbench 性能优化 / `2aeda69` E2EE pairing 生命周期），版本保持 0.1.12；iOS `0.1.12 (18)` TestFlight `VALID`（Delivery UUID `7228637b-050a-4ba1-9b50-64dfd37a9a9d`，`usesNonExemptEncryption=false`，内部组已含 build 18，App Store 版本仍 0.1.11）；macOS `0.1.12 (116)` 公证 DMG + appcast 上线（notary `71d249b0-e0b2-4fe2-a348-b11282448ca6` Accepted，DMG 6,139,337 bytes，`sparkle:version 116`）；门禁 CI LOCAL PASS + ALL GATES GREEN（G3 54 tests 1047.7s、G1 423/423、G2 186、G4 15/15、G6 43/43、viewer 622、PiKit 186）；期间落地 SevenLocks L1/L3/L7 并清理 19 个旧 Documents worktree（回收约 3.4GB），worktree 根移至 `~/.cache/pi-eink-worktrees`（`4fbbf36`）。
- [x] **0.1.12 (19) iOS TestFlight / macOS 0.1.12 (117) 上线（2027-01-01）**：agent-autoloop 拍板卡片接入（`8fbc865`）+ 取消的请求不算加载修复（`ac408d0`）；viewer 已上线（`rev: 4e42e84`，`~/.pi/eink/autoloop.json` 启用，首轮连上真实 hub）；macOS `0.1.12 (117)` 公证 DMG + appcast 上线（notary `11c92ebd-f262-4faa-9b98-1828f3f2d26d` Accepted，DMG 6,239,880 bytes，`sparkle:version 117`，线上 200）；iOS `0.1.12 (19)` TestFlight `VALID`（Delivery UUID `bf204dc9-82da-4db0-89cf-d964f8b4312a`，`usesNonExemptEncryption=false`，内部组已含 build 19，App Store 版本仍 0.1.11）；门禁 ALL GATES GREEN（`/tmp/pi-native-gate-logs/20270101-022232`：G3 54 tests 1045.3s、G1 435/435、G2 195、G4 15/15、G6 43/43）+ CI LOCAL OK（viewer 657、bridge 107、PiKit 195）；G5 真机项仍待人工。
- [x] **0.1.11 发布（2026-12-29）**：iOS `0.1.11 (16)` TestFlight `VALID`（Delivery UUID `65438fdf-d9ec-4791-99a5-c11ed471c33d`，内部组 `pi work test` 含 build 16；ASC 版本 `0.1.11` 绑定 build 16，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.11 (115)` 公证 DMG + appcast 上线（notary `52429c72-99e3-409f-ac0c-e808767e8a2f` Accepted，DMG 5,895,559 bytes，`sparkle:version 115`）。含 `cb77b09` 简报降噪/无变化即不报 + 硬配额（prompt v6）与 `3fb545e` 可读性强化（ui-ux-pro-max 重排简报页 + prompt v7）；最终门禁 CI LOCAL OK + ALL GATES GREEN（G3 53 tests 1028.3s、G1 403/403、G2 148、G4 10/10、G6 43/43、viewer 572、PiKit 148）；真机生产简报页可读性截图 + Release 0.1.11 (16) 首页验证；G5a 仍受 iOS 27 自动化模式限制，App Store 提交/Sparkle 实际升级待人工。
- [x] **0.1.10 发布（2026-12-29）**：iOS `0.1.10 (15)` TestFlight `VALID`（Delivery UUID `cb08829f-e869-4ca4-95a2-54ffadeebf99`，内部组 `pi work test` 含 build 15；ASC 版本 `0.1.10` 绑定 build 15，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.10 (114)` 公证 DMG + appcast 上线（notary `d06aed50-9efb-4e03-9ca7-017b5837b0bf` Accepted，DMG 5,861,833 bytes，`sparkle:version 114`）。含两行滚动活动视口 `liveBody/liveToolText`、Intercom 已发送卡片、iOS 27 发送后空白修复、业务线详情项目会话拉取、项目执行中状态（`Project.running` 覆盖列表/详情/Mac）；最终门禁 CI LOCAL OK + ALL GATES GREEN（G3 53 tests 1000.7s、G1 403/403、G2 148、G4 10/10、G6 43/43、viewer 567、PiKit 148）；真机生产项目页「执行中」、业务线详情会话 3 条、Release 0.1.10 (15) 首页验证通过；G5a 仍受 iOS 27 自动化模式限制，App Store 提交/Sparkle 实际升级待人工。
- [x] **0.1.9 发布（2026-12-29）**：iOS `0.1.9 (14)` 上传 TestFlight `VALID`（Delivery UUID `59c6914f-66c6-4564-8090-ddd9f69d0dc1`，内部组 `pi work test` 含 build 14；ASC 版本 `0.1.9` 绑定 build 14，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.9 (113)` 公证 DMG + appcast 上线（notary `78810ca2-9d31-4bac-8af9-f1897cc61e2b` Accepted，DMG 5,846,451 bytes，`sparkle:version 113`）。含首页 header 简报入口未读角标、「需要你」简报卡与可读简报页（整体目标/本窗口概览/全部项目/未闭环）、`supervisor_prompt_v5` + `overallGoal`、业务线列表结构化状态/进度/下一步/风险与详情「主管评估」区块、Mac 台账同步、并行提交 `c9a4526` 首页目录卡与 `bc029e0` 后台任务运行态 active；最终门禁 CI LOCAL OK + ALL GATES GREEN（G3 52 tests 1008.1s、G1 402/402、G2 145、G4 10/10、G6 43/43、viewer 565）。真机以 dev-signed Release + Debug 生产/LAN fixture 截图验证 redesign；G5a XCUITest 仍受 iOS 27 自动化模式限制；App Store 审核提交/Sparkle 实际升级仍待人工。
- [x] **0.1.8 发布（2026-12-29）**：iOS `0.1.8 (12)` TestFlight `VALID`（Delivery UUID `96cbd387-9570-4c97-8751-4bb7775a3848`，内部组 `pi work test` 含 build 12；ASC 版本 `0.1.8` 绑定 build 12，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.8 (111)` 公证 DMG + appcast 上线（submission `41177d79-4c53-4c9b-b074-2d0848a6290e` Accepted，DMG 5,772,851 bytes，`sparkle:version 111`）。含 iOS 27 真机短会话空白修复、分叉仅末条回复且小号灰、运行中子代理实时执行轨迹、活动卡/实时文本与 workflow 轨道修复、首页业务线单入口、台账/主管 disabled/竞态修复、技能选择器/多图/复制/队列提示等；最终门禁 CI LOCAL OK + ALL GATES GREEN（G3 51 tests 985.8s、G1 398/398、G2 144、G4 10/10、G6 43/43、viewer 562）。真机以 `devicectl` + LAN fixture 19 项截图 + Release 0.1.8 (12) 安装验证；G5a XCUITest 受 iOS 27 Wi-Fi localNetwork 限制待 USB 直连补跑；App Store 审核提交/Sparkle 实际升级仍待人工。
- [x] **0.1.7 发布（2026-12-29）**：iOS `0.1.7 (10)` TestFlight `VALID`（Delivery UUID `0ab9cbd9-23c7-40d0-959e-3673e65a57ea`，内部组 `pi work test` 含 build 10；ASC 版本 `0.1.7` 绑定 build 10，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.7 (109)` 公证 DMG + appcast 上线（submission `a904d9c6-73d1-4d33-979c-7a1b322b198e` Accepted，DMG 5,453,379 bytes，`sparkle:version 109`）。含工作台账/只读主管简报、三路审查修复、键盘/视口 LazyVStack 跟随修复，以及并行提交的实时助手文本/复制/队列提示/Pair 帮助修复；最终 HEAD 门禁 CI LOCAL OK + ALL GATES GREEN（G3 41 tests 834.1s、G1 398/398、G2 140、G6 43/43）；App Store 审核提交/Sparkle 实际升级/真机 G5a 仍待人工。
- [x] **0.1.6 发布（2026-12-28）**：iOS `0.1.6 (8)` TestFlight `VALID`（Delivery UUID `031f6cdc-0031-47f2-87f2-7baf9eb45327`，内部组含 build 8；ASC 版本 `0.1.6` 绑定 build 8）；macOS `0.1.6 (107)` 公证 DMG + appcast 上线（submission `f3a9be77-f920-475f-9fd9-271b41ef828c` Accepted，DMG 5,099,654 bytes，`sparkle:version 107`）。含 4 图上传、产出物误报修复、idle bridge uiAnswer 自动补齐；门禁 ALL GATES GREEN（G3 35 tests、G1 381/381、G6 34/34），G5a 最近为 0.1.5；App Store 审核提交仍待人工。
- [x] **0.1.5 发布（2026-12-28）**：iOS `0.1.5 (7)` 上传 TestFlight `VALID`（Delivery UUID `1eb06527-6400-4bea-96ed-56ca2a156aaf`，内部组含 build 7；ASC 版本 `0.1.5` 绑定 build 7，`PREPARE_FOR_SUBMISSION`）；macOS `0.1.5 (106)` 公证 DMG + appcast 上线（submission `d0c28095-ed6c-4e8e-8e2c-bf2c4256527c` Accepted，`PiApp-0.1.5.dmg` 5,078,878 bytes，`sparkle:version 106`）。含 macOS 安静控制台全面优化、产出物按对话归属、会话名解析修复、定位轨两模式/镜头/当前位置、任务真实耗时、草稿即时保存、portfolio 与 uiDialog。门禁 CI LOCAL OK + ALL GATES GREEN（G3 34 tests，G1 381/381），真机 G5a 34/22/0（434.9s）；App Store 审核提交/Sparkle 旧版升级仍待人工；早前 build 6/105 已废弃。
- [x] **0.1.4 发布（2026-12-28）**：iOS `0.1.4 (5)` 已上传 TestFlight 并 `VALID`（内部组 `pi work test` 含 build 5；Delivery UUID `a52ce11e-56dd-44d2-88db-3dd5b2d2117d`）；ASC App Store 版本已对齐 `0.1.4` 并绑定 build 5（`PREPARE_FOR_SUBMISSION`，未提交审核）；macOS `0.1.4 (104)` 公证 DMG + appcast 上线（submission `8cb3b794-f79b-424f-a4c7-533c4d2bb9f2` Accepted，`PiApp-0.1.4.dmg` 4,871,074 bytes）。含待办当前批次过滤、会话完成时间、滑动重命名/置顶、macOS 桌面端极简界面全面优化、自托管 onboarding/push capability 等。门禁 CI LOCAL OK + ALL GATES GREEN（G3 31 tests 0 failures）；G5a 最近 `f51e58f` 31/19/0；App Store 提交/Sparkle 旧版升级仍待人工。
- [x] **0.1.3 发布（2026-12-28）**：iOS `0.1.3 (4)` 已上传 TestFlight 并 `VALID`（内部组 `pi work test` 含 build 4；Delivery UUID `67710368-5095-4476-b193-044e759232a4`）；ASC App Store 版本已对齐 `0.1.3` 并绑定 build 4（`PREPARE_FOR_SUBMISSION`，未提交审核）；macOS `0.1.3 (103)` 公证 DMG + appcast 上线（submission `e81a94ee-839f-426b-8567-166bcc8689a2` Accepted，`PiApp-0.1.3.dmg` 4,829,213 bytes）。含焦点逻辑审查修复（live updatedAt 活动时间/busy 偏好/pin 优先/去重/ghost registry key/compare-and-clear）与首页样式二次优化（28pt 标题/section 计数/pin 标记）。门禁 G0–G6/G8 全绿 + G7 解锁后单跑通过；G5a/Sparkle 旧版升级/App Store 审核仍待人工。
- [x] **0.1.2 发布（2026-12-28）**：iOS `0.1.2 (3)` 已上传 TestFlight 并 `VALID`（内部组 `pi work test` 已含 build 3；交付 UUID `c6207658-00de-4511-8c85-b906bc0c9560`）；ASC App Store 版本已对齐 `0.1.2` 并绑定 build 3（`PREPARE_FOR_SUBMISSION`，未提交审核）；macOS `0.1.2 (102)` 公证 DMG + Sparkle appcast 已上线（submission `53337fec-485e-4c7d-94f0-bafc2ca0db8e` Accepted，`PiApp-0.1.2.dmg` 4,818,286 bytes）；`ci_local.sh --gates` / `native_gate.sh` 全绿（G3 30 tests 0 failures）。含首页工作台视觉深度优化与独立审查修复、focus 固定/Mac 工作台、隐藏尾部回填、重命名内联错误/产出物打开、后端工作台缓存修复、Intercom 回复状态等。G5a/Sparkle 端到端旧版升级/App Store 审核提交仍待人工。
- [x] **0.1.1 发布（2026-12-27）**：iOS `0.1.1 (2)` 已上传 TestFlight 并 `VALID`（内部组 `pi work test` 可直接更新）；macOS `0.1.1 (101)` 公证 DMG + Sparkle appcast 已上线（`fe3ea17b-b362-41fd-8f9b-b5796eab6a00` Accepted）；含对端 Intercom 卡片/长会话修复、设计系统与设置页/会话列表优化、性能优化批次与队列重试修复；`scripts/mac_release.sh` 支持 API key headless 公证。G7 待解锁屏幕后补跑（锁屏导致 focused-scene 断言不可用）。
- [x] **v0.1.0 首版可用里程碑（2026-12-26）**：iOS 首版已上传 TestFlight（`0.1.0 (1)`，`VALID`）并完成内部试装；APNs 推送沙盒与**生产**投递均真机验证（`apns_sent status 200 http 2`）；macOS 首个公证 DMG + Sparkle appcast 已发布到 VPS；G0–G8 机器门禁全绿。
- [ ] v0.1.0 之后的 backlog（非首版可用阻塞）：~~App Store 素材~~（2026-12-27 已完成 PrivacyInfo.xcprivacy、InfoPlist 本地化/本地网络用途、隐私政策+支持页上线、ASC 元数据与隐私/支持 URL、截图脚本、安全审查 `docs/SECURITY_REVIEW.md`；剩余人工：App Review 演示凭据、ASC 分级/分类/隐私标签网页填写、截图上传、版本对齐与提交）、安全审查（日志脱敏/ATS/证书审计）、无障碍人工听测（VoiceOver 真机；机器侧已加 `performAccessibilityAudit` + 对比度/点击区/动态字体探针）、真机矩阵（中文 IME/键盘避让/HEIC/触觉/弱网/长会话压测/iPad/小屏）、静默推送服务端触发接线、macOS 通知与通知动作、Sparkle 端到端自动更新安装体验（旧版→新版）、质量债（TOTP、SSE ring buffer、Idempotency-Key、FaceID/TouchID、SQLite/图片磁盘缓存、诊断页、压测）、通知栏 APPROVE/DENY 真机点击验证。
- 非目标（2026-12-26）：Share Extension / App Intents、Live Activities、Widgets、App Group capability。

## 实施状态（2026-12-24，依据 `docs/NATIVE_GATES.md` 与工作区实现）

状态图例：✅ 已实现并有对应机器断言/测试；⚠️ 部分实现（范围有缩减或缺少机器证据）；❌ 未实现。

### v0.1.0 首版可用（2026-12-26 收尾）

判定口径：iOS/macOS 客户端可以日常使用（配对、项目/会话、SSE transcript、输入/图片/队列、approval/ask、APNs 推送、深链、macOS 菜单与 Sparkle 自动更新、TestFlight 内测安装），且 G0–G8 机器门禁全绿。

- 机器门禁：`scripts/native_gate.sh` 全绿（最新记录见 `docs/NATIVE_GATES.md` 与 `CHANGELOG.md`；本轮 703943f 实测 G0 双端 build + viewer 454 + ruff + PiKit、G1 325/325、G2 112、G3 16 tests、G4 10/10、G6 29/29、G7 OK、G8 74；之后对方提交的 G8 89 / viewer 455 亦全绿，日志 `/tmp/pi-native-gate-logs/20261226-184548`）。
- APNs：沙盒（Debug 真机包）与生产（TestFlight 包）均真机投递成功（`push.log` `apns_sent status 200 http 2`，生产 host `api.push.apple.com`）。
- 发版：macOS 首个公证 DMG + Sparkle appcast 上线（`https://eink.blueberry.cafe/appcast.xml`，0.1.0 build 100）；iOS `0.1.0 (1)` 上传 TestFlight 并处理 `VALID`。
- 首版之外的 backlog 见文首「未完成」列表（上架素材/安全审查/无障碍/真机矩阵/静默推送/macOS 通知/质量债）。

### 已定决策

- **App 端只读使用 device caps**：`GET /api/v1/me` 返回 `caps`（`full|readonly`，设备记录缺字段时 fail-closed 按 readonly），App 依它显示只读横幅并禁用写操作；`403 readonly` 映射为本地化错误。
- **旧 Web/e-ink 的「只读网络 + PIN unlock」不迁移到原生 App**，继续只服务 Web 手机页与墨水屏端（原生 App 没有网络信任/PIN unlock 流程，`/api/v1` 动作白名单也不含 `unlock`/`readonly`）。
- **非目标（2026-12-26 决定）**：Widgets、Live Activities / 灵动岛、Share Extension / App Intents、App Group capability —— App Group identifier 无法用 ASC API 创建（`/v1/appGroups` 404，只能网页建）且工作量最大收益最低，与上述四项一并移出未完成清单，需要时再立项。App Store Connect 上 `com.wangke.pi.app` 目前只开了 `IN_APP_PURCHASE` + `PUSH_NOTIFICATIONS` 两个 capability。

### Phase 0 — 服务端协议与推送基础

| 任务 | 状态 | 现状 / 缺口 |
|---|---|---|
| 协议定义 + JSON Schema/fixture/契约测试 | ✅ | 契约 `docs/NATIVE_API_V1.md` + `docs/api/native_api_v1.openapi.json` / `native_api_v1.schemas.json`（459e7cc）；`viewer/contract.py` stdlib 校验器 + `viewer/test_contract.py` 13 tests；fixture `scripts/native_fixture.py` + G1 251 项黑盒断言（含 schema 校验） |
| 设备配对/token/TOTP/caps/限流/安全 | ⚠️ | 配对/token/设备 caps/pair 失败限流（5 次/600s，第 6 次 429）已实现并被 G1 断言；TOTP 未做 |
| 项目/会话/结构化消息分页 API | ✅ | `/projects`（limit/offset/q/roots/tempSessions/sessionIds）、`/sessions`、`/messages?before=`、`/images`；G1/G2 覆盖 |
| SSE 实时流 + seq/游标/重放/snapshot + bridge 结构化状态扩展 | ⚠️ | snapshot/update + `seq`/`Last-Event-ID` floor + 15s 心跳已实现并被 G1/G6 断言；**无 ring buffer 事件重放**（重连一律重发完整 snapshot 替代）；runtime/cards 结构化状态已实现 |
| 动作 API + 错误码/幂等 | ⚠️ | stop/continue/review/execute/status/approve/deny/answer/bgkill/q* 与错误码已实现并被 G1/G6 断言；`Idempotency-Key` 未做 |
| 图片上传/媒体访问/缓存 | ✅ | 消息接口支持 base64 图片（上限 1_300_000 超限 413）+ `/images` 原始字节；客户端侧压缩到 base64 ≤ 1_250_000 |
| APNs 设备注册/推送发送/去重/触发 | ⚠️ | **服务端已实现（W2 B，2026-12-26）**：`POST/DELETE /api/v1/devices/push`（`pushToken`/`pushPlatform`/`pushEnabled`，0600 原子写，token 不回显/不入日志）、`viewer/push.py`（ES256 JWT 用 `openssl` 自签 + `curl --http2` 发送，payload builder：approval/ask/静默预留（后台任务只显示 App 内状态，不发 APNs），24h 同 pending 去重 + 60s/20 条设备限流，`410`/`BadDeviceToken` 清 token，缺凭据时启动一行日志即禁用，`EINK_APNS_HOST` 可指向测试端点）；触发用 `server.py` 启动的 watcher 轮询 live 会话（`pending_approval()`+`pending_owned_by` / `ask_boxes()`；`state.bg` 不触发推送）。机器证明：`viewer/test_push.py` 15 tests + `viewer/test_contract.py` + G1（`/devices/push` 注册/注销/只读 403/参数 400、假 APNs 收到请求、headers/JWT/payload 字段、去重、注销后不再发、410 清 token、日志无 token）；**客户端已实现（iOS，2026-12-26）**：`DeviceInfo.pushEnabled: Bool?` 宽松解码、`APIClient.registerPushToken(token:platform:)`/`unregisterPushToken()`（POST/DELETE `/api/v1/devices/push`）、`PushPayload.parse(userInfo:)` 纯函数 + `SessionID` 校验（`DeepLink` 复用同一校验）、`PushNotifications`（已配对且非 `PI_E2E_BASE_URL` 时按系统授权状态复用/请求权限并 `registerForRemoteNotifications()`，G3/G5a 不弹系统授权弹窗；APNs token→hex→PiKit 上报、失败不崩溃且不把 token 写日志；`UNNotificationCategory` `PI_APPROVAL`(APPROVE/DENY)/`PI_ASK`/`PI_BG`、前台 `willPresent` banner/list/sound、approval 动作直发 `approve`/`deny`（只读 caps 不发）、默认点击走 `pendingSessionId` 深链、静默/后台推送走 `didReceiveRemoteNotification:fetchCompletionHandler`→`performBackgroundRefresh`；设置页通知状态行 + 重新请求授权/关闭推送 zh/en；`UIBackgroundModes` 加 `remote-notification`）。机器证明：PiKit 单测 `ModelsTests`/`ModelsTestsPush`（`client/PiKit/Tests/PiKitTests/PushPayloadTests.swift`：`DeviceInfo.pushEnabled`、`PushPayload.parse`、`/devices/push` POST/DELETE/错误映射；revert-red 回退实现后编译失败 exit=1）、`xcrun swiftc -parse`、G8、`xcodegen generate`（G0 iOS/macOS 构建与 G3 模拟器 XCUITest 由宿主/QA 跑）；`aps-environment` entitlement 已入库（`project.yml` 的 `entitlements.properties` → 生成的 `client/Apps/iOS/PiApp.entitlements`，`development`；真机签名需用带 push 的 dev profile 如 `pi work Dev Push`）。**已人工验证（2026-12-26）**：真机 iPhone 授权后完成注册（`devices.json` `pushEnabled: true`），服务端 APNs 沙盒投递成功（历史 `push.log` 的 `ask`/`bg`/`approval` 均 `apns_sent` `status 200 http 2`；2026-12-28 起 `bg` 不再推送）；**生产 APNs 已人工验证（2026-12-26）**：viewer `EINK_APNS_ENV=production`（`host=api.push.apple.com`，改 plist env 需 bootout+bootstrap），TestFlight 包授权后注册 production token（`devices.json` 指纹 `d98ab460`），手动触发 `apns_sent status 200 http 2`；**未证明/人工**：通知栏 APPROVE/DENY action 真机点击、静默推送真机系统唤醒、macOS 通知 |
| 反向隧道 nginx SSE/上传配置 + 健康检查 | ⚠️ | `/api/` SSE 配置已上线，G4 10/10 通过，另有免鉴权 `/healthz`；配置快照不在仓库（存 `~/Library/Application Support/pi-eink-tls/`，见 CHANGELOG） |
| 服务端测试/压测/文档/Web 回归 | ⚠️ | viewer 417 tests + ruff + G1/G2/G6；压测未做 |

### Phase 1 — 客户端 Core + MVP 可用

| 任务 | 状态 | 现状 / 缺口 |
|---|---|---|
| 工程结构/CI/签名/TestFlight 通道 | ✅ | XcodeGen 工程、真机自动签名、archive/app-store-connect 导出 IPA 已验证；CI 改为**本地跑**（`scripts/ci_local.sh`，支持 `--fast`/`--gates`；原 `.github/workflows/native.yml` 已删除——GitHub hosted runner 反复排队失败/慢机 flaky，2026-12-26 用户决定）；ASC App 记录 `pi work`（SKU `pi-work-ios`，Apple ID `6852346010`）；**TestFlight 首版已上传并处理完成**（`0.1.0 (1)`，build id `e95df9be-c274-4bf8-8265-a34ba652721f`，`VALID`，`aps-environment=production`，`beta-reports-active=true`，Delivery UUID 同 build id），内部测试组 `pi work test`（`c8fcb906-fdfa-4148-9466-cbdece320d57`）已加入 `branch.wang@gmail.com` 并用邀请码在真机 TestFlight 安装成功 |
| 网络层（REST + SSE + 游标重连 + 幂等 + 场景切换） | ⚠️ | REST+SSE+指数退避重连已实现，G2 真实 HTTP/SSE 集成断言；幂等键未做 |
| 认证/Keychain/配对/生物解锁 | ⚠️ | 配对 + Keychain 持久化（真机重启免登录）已验证；FaceID/TouchID 未做 |
| 数据模型 + 事件 reducer | ✅ | `PiKit.Models`/`Cards` + `SessionViewModel`；PiKit 100 tests |
| SQLite 缓存 + 图片缓存 | ⚠️ | 磁盘 JSON `SessionCache`（非 SQLite）+ 图片内存缓存（`NSCache`，上限 120）；图片磁盘缓存未做 |
| Markdown/代码高亮/基础组件 | ✅ | Web `md()` 对齐块渲染 + 原生视觉优化（font-relative spacing、表格圆角滚动、代码块图标复制、inline code wash；调研见 `docs/MARKDOWN_STYLE.md`）+ inline 格式 + 裸 URL；围栏代码块等宽横向滚动 + 复制；自包含词法语法高亮（浅/深色自适应，不改变复制原文）；裸 URL 自动链接 + Markdown 链接统一交给系统浏览器打开；thinking/tool 详情按 Web 手机端默认隐藏，仅显示当前轮单行 activity 与 3×3 点阵。G3 `testNativeE2ECardsMediaParity` 用 `code.highlight.probe.python` 断言 token 分类、`code.share` 不存在、裸 URL 可点击；真机外链跳转 Safari 未手工点验（simulator 用 DEBUG probe 断言路由） |
| 设计系统/主题/语言/无障碍基础 | ✅ | `Theme.swift` 语义色/深浅色/字号倍率 + 对比度审计语义色 `PiPalette`（`PiContrast` 解析系统背景验证 >=4.5:1）；zh/en 本地化；`PiApp.swift` 将系统 Dynamic Type（铛制到 `.accessibility3`）折入 `appScale`，`PiFontMetrics` 限制 11pt 下限 / 34pt 正文与 20pt 代码上限；`ReduceMotionBridge` 覆盖点阵/折叠/Toast 动画；`PlatformHaptics` 发送/批准/校验/复制/后台任务等触觉；G3 `testNativeE2EAdaptiveA11y`/`testNativeE2EDynamicTypeAndMotion` 探针断言。**真机 VoiceOver 人工听测未做** |
| 首页/项目/会话列表/新建/恢复/切换 | ✅ | Home 搜索/分页（临时会话与 workflow 子会话已按「只保留主工作目录与主会话」移除，`temp.session.*` 不存在）、`ProjectSessionsView`（自定义顶栏 VStack 直排，无推入跳动）、新建（`/projects/enter` 支持 `forceNew:true`，已有 live 目录也强制开新窗口；bridge spawn 失败 Terminal 兜底）与恢复（`/sessions/{sid}/resume`）；fixture `/act/new` + `testNativeE2ENewSessionCreatesFreshSession`；G1/G2/G3/G5a 覆盖 |
| Transcript 虚拟列表 + 流式增量 + 分页 | ✅ | `TranscriptView` + SSE 增量 + 向上分页；G3/G5a 断言 |
| 消息/工具/图片渲染集成 | ✅ | user/assistant/tool/note/system/image；G3/G5a + 真机截图确认 |
| 输入区/IME/键盘/旋转/发送/图片选择上传 | ⚠️ | 输入/发送/PhotosPicker 压缩（PiKit `ImageCompression` 单测）/旋转（G5a）已实现；新增相机拍摄（`UIImagePickerController`）、Files 选择（`.fileImporter`）与拖放导入（`onDrop` image/fileURL，代际防竞态，统一走 `ImageProcessing` 20MB/1280/压缩管线）；composer/reading column 按 `PiLayout` 限宽（regular 820 / 横屏 compact 640），compact-height 编辑器高度上限 72pt，`scrollDismissesKeyboard(.interactively)`，G3 断言旋转后发送仍可点。中文 IME 组合输入、键盘避让细节、相册 HEIC、真机相机拍摄/Files/拖放未由机器证明 |
| 斜杠候选 + 历史 ↑ | ✅ | `/suggest`（`offset`/`limit` 分页 + `total`/`hasMore`；`ModelPickerSheet` 顶部固定搜索（防抖服务端过滤）、已加载/总数计数、触底自动分页 + 显式加载更多/重试、旧 bridge 提示与搜索兜底；25 模型 fixture 覆盖）/history；G1/G2/G3 `testNativeE2EModelPickerLoadsMore` 断言分页与搜索 |
| 控制动作（stop/continue/review/execute/status/approve/deny） | ✅ | G3/G5a 断言 approval/ask 提交与动作表单到达 bridge |
| 状态/activity/foot/连接态 + 基础设置 | ✅ | 当前轮 assistant 下方单行 activity + Web `.spin` 4×3 点阵（1.6s 扫描/3.2s 辉光）；底部 `SessionBottomBar` 文字操作（停止/继续/审查/执行/状态） stop/continue/review/execute/status + 单行 runtime status（elapsed/model/context/usage/queued/pending）；顶部仅 queue/share/settings；空 assistant 不渲染；回到底部 icon-only；设置页（主题/语言/字号/roots/设备） |
| 基础单测/模拟 SSE/UI smoke | ✅ | PiKit 100 tests（含 18 条真实集成，无 env 时 skip）+ G3 XCUITest（7 tests：主链路/深链/Workflow 富卡/卡片+语法高亮+外链+附件菜单 parity/自适应+无障碍探针/Dynamic Type 边界+Reduce Motion/空态+错误态） |

### Phase 2 — 功能全量对齐

| 任务 | 状态 | 现状 / 缺口 |
|---|---|---|
| 队列完整功能（增删改排序清空投递/只读/带图） | ✅ | QueueSheet 增/改（`qedit` 转发 `i`+`text`）/删/移/清空/投递；只读 caps 禁用写操作；带图项允许空文本保存 |
| ask 问卷（多并行/单选多选/自定义/取消/校验） | ✅ | G3/G5a 断言提交后卡片消失；G1 断言 `answers` 解析 |
| todos 卡（校验/生命周期/折叠/依赖） | ✅ | `TodosCardView`（复用服务端快照校验） |
| bg 任务面板 + 日志 + 停止 + 通知卡 | ✅ | 通知卡完成态改紧凑内联（仅失败/停止/暂停显示 surface 卡片与错误/命令），runtime 卡片保留 5min 终态； 对齐 Web `bg_html`/`custom_message_html` 手机端：运行中在前、终态按 end/start 倒序、>6 折叠 `… N more`；运行标记原生 3×3 点阵（Reduce Motion 静态）/终态 ✓✗■?；名称 `(id)`、5s 桶运行时长 / 非桶终态时长、退出码/错误/输出路径、`bg.log.<id>` 日志 sheet 与 `bg.kill.<id>`（仅 full 且运行中）；`background-task-notification` 卡优先消费 `/api/v1` 结构化 `details`（`BackgroundTaskDetails`：status/name/id/exitCode/startTime/endTime/durationMs/outputPath/command/error，白名单不透传未声明字段；服务端由 `endTime-startTime` 派生 `durationMs`），缺失字段回退解析消息文本里的 `<background-task-notification>` XML（历史 session 行无 details 时仍可用），按状态着色并在 meta 行显示时长。G3 断言排序/字段/折叠/kill；G1 黑盒断言 note `details`（status/exitCode/durationMs/command + 白名单）；PiKit `ModelsTests` 覆盖 details 宽松解码；**真机长文本视觉仍未人工确认** |
| subagent 面板 + notify 卡 | ✅ | 终态保留与 bg 统一 5 分钟并 30s 过期刷新、状态徽章本地化，成功 note 紧凑内联、失败 note 卡片摘录；2026-12-29：排除 pi-subagents workflow 父 run 重复行、task 用 lane label/去除 `agent: ` 前缀；child 带 `workflowId`/`workflowRelation`（parallel/serial/mixed），iOS 用线条表达关系（串行组内按 startTime 升序/未启动最后排序后用 DSFlowRail 轨道串 mark、并行/混合 DSBranchRail 括号、未知关系无轨道，无文字标签；关系保留在 VoiceOver label），Web 保留分组头，对齐 Web `subagents_html`/`subagent_notify_html` 手机端：active/queued/blocked 在前（点阵 + 5s 桶时长）、终态倒序（✓✗■‖·）、agent/state/task(80 字截断)/step(仅 stepCount>1)/tokens/cost/时长/turns/tools/最近工具 `↳`、>6 折叠；`subagent-notify` 卡优先消费 `/api/v1` 结构化 `details.runs`（`SubagentNotifyDetails`：`[{agent,status,durationMs?}]`，白名单只放这三个字段，不透传 `sessionValue`/`childRuns`/`runId`），显示 agent/状态/时长（`MM:SS`），摘录仍取消息正文；无 details 或 runs 为空时回退解析 `Background task(s) ...: **agent**` 头部与正文（成功保持紧凑、失败/暂停/停止附摘录，>200 字可展开/收起）。G3 断言完整字段/排序/5s 桶与非桶/折叠/摘录折叠；G1 黑盒断言 `runs[0].agent/status/durationMs` + 白名单；PiKit `ModelsTests` 覆盖 runs 宽松解码；**真机长文本视觉仍未人工确认** |
| workflow phase 树卡（点阵原生动画/5s 档） | ✅ | `WorkflowsCardView`/`WorkflowTree`（`CardsView.swift`）对齐 Web 移动端 `_wf_rich`：head 行（状态/名称/done-total/tokens·成本/时长）+ 按 `phaseHistory.after` 切片的完整 phase 行（状态 running>failed>completed>pending，phase 聚合 tokens/成本/done-total）+ 当前/运行中 phase 展开最近 4 个 agent（模型/tokens/成本/时长、树形 ├─/╰─/└─ 前缀）+ 其它 phase 折叠为汇总行 + `… 另 N 个 agent` 更多计数；head 时长使用 API `usage.durationMs` 原值对齐 Web `_wf_elapsed`（running 也不二次取桶）；仅 running agent 行按 5s 桶取整（`_WF_TICK_MS`，后端 `_wf_agents` 已桶，客户端兜底）；agent 活跃态 `waiting_for_child`/`retrying` 归 running、workflow/agent 的 `paused`/`pausing` 用 warning 暂停标记、`awaiting_input` 用 warning 待确认标记（不再显示为待运行）；多轮 6+ phase 的 `DSPhaseFlowStrip` 自动换行不截断；运行标记为原生 Canvas 3×3 点阵 1.2s 闭环亮列扫描（整卡共用一个 20fps TimelineView，随 appScale 缩放），Reduce Motion 静态帧；G3 `testNativeE2EWorkflowCard` 断言 head/phase/agent 标识、折叠隐藏、非末位 running phase 展开、更多计数精确文本、head 原始时长 vs running agent 5s 桶、paused/awaiting_input 状态与点阵/字形标记（模拟器通过；Reduce Motion 静态帧与真机视觉未由机器证明） |
| 只读网络/unlock PIN/readonly/resume 流程 | ⚠️ | 只读改由设备 caps 实现（决定不迁移 PIN unlock）；resume 已实现并被 G2/G3 断言 |
| 设置完整（设备管理/主题字号/显示开关/诊断） | ⚠️ | 设备列表/caps 切换/撤销、主题/语言/字号/thinking/项目根目录已做；**诊断页未做** |
| 错误态/重试/权限/非法数据防御完善 | ✅ | `Errors.swift` 错误分类 + 403 readonly 本地化 + 容错解码（PiKit `JSONSupport`，ModelsTests 覆盖）；`LoadingStateView`/`ErrorStateView`/`EmptyStateView` 补 `state.loading`/`state.error`/`state.retry`/`state.empty` 标识、VoiceOver 合并标签与 44pt 重试按钮，G3 断言搜索空态与死会话错误态 |
| 通知注册/权限引导/深链路由/前台通知 | ⚠️ | **深链路由 `piapp://session/<sid>` ✅ 已完成**（iOS+macOS scheme、`DeepLink` 校验/路径转义、`AppModel.handleIncomingURL`→`pendingSessionId`→Home 替换栈消费、G3/G5a 测试）；**服务端 APNs 注册接口 ✅（W2 B：`POST/DELETE /api/v1/devices/push`）**；**客户端 ✅（iOS，2026-12-26）**：`PushNotifications` 在已配对且非 `PI_E2E_BASE_URL` 测试环境时按系统授权状态复用/请求权限并 `registerForRemoteNotifications()`（G3/G5a 下不弹系统弹窗）、`didRegisterForRemoteNotificationsWithDeviceToken`→hex→`POST /devices/push`（失败只记日志/状态，不落 token）、`didFailToRegisterForRemoteNotificationsWithError` 只记日志、`UNNotificationCategory` `PI_APPROVAL`(APPROVE/DENY)/`PI_ASK`/`PI_BG` zh/en 标题、前台 `willPresent` 返回 banner/list/sound、设置页「通知」授权/拒绝状态行 + 重新请求授权/关闭推送（`DELETE /devices/push` + `unregisterForRemoteNotifications`）。机器证明：PiKit 单测 + `swiftc -parse` + G8（G0 构建/G3 宿主跑）；**真机 APNs 投递/系统授权弹窗/通知栏展示未验证** |
| 后台唤醒同步 + 冷启动离线恢复 | ⚠️ | `BGAppRefreshTask`（`com.wangke.pi.app.refresh`）✅ 已实现：刷新最近会话 snapshot+cursor 入 `SessionCache`、失败 30min 重排/过期取消/404 清理/冷启动先读缓存；**真实系统调度未验证；静默推送**：客户端已接 `aps.content-available=1`（`PushPayload.isSilent`）→ `didReceiveRemoteNotification:fetchCompletionHandler` → `AppModel.performBackgroundRefresh` 后 `completionHandler(.newData/.noData)`，服务端 `push.silent_payload` 仍为预留未触发；**静默推送真机系统唤醒未验证** |
| 分享消息/代码/图片 + Share Sheet | ⚠️ | ⚠️ 消息/代码/图片分享已按反馈移除，仅保留会话链接 `session.share`（`ShareLink`）；**Share Extension（从别的 App 分享进来）❌ 未做** |
| 测试补充（各卡片/动作/同步一致性） | ⚠️ | PiKit 单测/集成（100 tests / 18 真实集成）+ G1–G6；卡片级 UI 断言只在 G3/G5a 主链路 |
| 原型打磨与内部反馈修复 | ⚠️ | 仅真机自测与审查修复，无正式内测反馈轮次 |

### Phase 3 — macOS 桌面原生与系统集成

| 任务 | 状态 | 现状 / 缺口 |
|---|---|---|
| macOS 侧栏/多窗口/窗口恢复/工具栏 | ⚠️ | `MacHomeView.swift`（macOS 分支）：`NavigationSplitView(columnVisibility:)` 两列主从（侧栏 = 项目 + 临时会话 + 搜索，详情 = 项目会话或会话 transcript）、`MacProjectPane`、侧栏工具栏（刷新/新建会话）、详情 `SessionView` 工具栏新增「在新窗口打开」(`session.openWindow`)；多窗口：`WindowGroup(id:"session", for: String.self)` + `openWindow(id:value:)`（`MacSessionWindowView`），菜单/上下文/工具栏均可开独立窗口；窗口恢复：`@SceneStorage("mac.home.selection")` + `MacSelection` JSON codec（项目路径/会话 id+标题），会话窗口依赖 SwiftUI value-based scene restoration。`MacProjectPane` 经 `.id(MacDetailIdentity.project(path:))` 按项目路径重建（修复切换项目复用 State 导致显示上一个项目会话的 Blocker），⌘R/工具栏刷新通过 `refreshToken` 重跑 `.task(id: refreshToken)` 同时刷新侧栏与详情；G7 已断言真实 app 运行时 NSSplitView 2 列 + 侧栏 NSOutlineView、⌘1–9 启用数量与侧栏行一致、⌃⌘S 经 focusedSceneValue 折叠/恢复 key window 侧栏、G7 使用独立 bundle id + 临时 HOME 隔离默认域；**跨重启窗口/选中恢复与工具栏人工点击未验证** |
| 菜单 Commands + 快捷键 + 设置窗口 + MenuBarExtra | ⚠️ | `MacCommands` 完整菜单：文件（新建会话 ⌘N / 新建窗口 ⇧⌘N / 打开网页版 ⇧⌘O）、显示（显示/隐藏侧栏 ⌃⌘S / 刷新 ⌘R / 聚焦搜索 ⌘K）、会话（停止 ⌘. / 继续 / 队列 / 复制会话链接 ⌥⌘C / 在新窗口打开 ⌥⌘O / 会话 1–9 ⌘1–⌘9）、帮助（打开 pi 网页版）+ 系统 编辑/窗口 菜单；快捷键常量集中在 `MacMenuSpec`，命令经 `focusedSceneValue`（`macWindowCommands`/`macSessionCommands`）只作用于 key window；`⌘,` 仅由系统 `Settings` scene 提供（无自定义重复）；`Settings` scene 与 `MenuBarExtra`（配对状态/设备/服务器/运行中会话（停止/继续/点击打开窗口）/最近会话可分窗打开/打开主窗口/刷新/设置/退出）。G7 断言真实 NSMenu 树：7 个顶级菜单、无重复快捷键、必需快捷键齐全、自定义菜单不占用系统保留键、⌘, 恰好 1 次且在 app 菜单、⌘K 触发后 key window first responder 落到侧栏搜索框。独立会话窗口也发布 `macWindowCommands`，⌘N/⌘K 经 `MacSceneCommandRouter` 唤起主窗口并路由（不再恒禁用）。**已实现：⌘↩ 发送（`ComposerView` 经 `macComposerCommands` focusedSceneValue 发布 `canSend`+`send()`，Session 菜单「发送 ⌘↩」取自 `MacMenuSpec.send`/`required`，只读/发送中/无 composer 焦点禁用，不改 `stopMode`）；MenuBarExtra 运行态（`SessionView` 向 `AppModel.runningSessions` 按窗口 token 登记去重，列表显示运行中会话，停止/继续复用 `vm.performAction`，只读 caps 或无 live 禁用，点击打开会话窗口）。未由机器证明：⌘↩ 有 composer 焦点时的实际发送/排队行为、MenuBarExtra 运行态列表与停止/继续的 GUI 点击（G7 仅断言 ⌘↩ 菜单项存在于真实 NSMenu、无重复且无 composer 焦点时禁用）** |
| 拖放/剪贴板/硬件键盘/焦点/窗口状态 | ⚠️ | 窗口级 `.dropDestination(URL/String)` 解析 `piapp://session/<id>` 与 `<server>/?s=<id>`（`MacDropResolver`，字符集/长度/穿路径校验通过且 web 链接 host 必须等于当前 `app.serverURL.host`，其余忽略）+ 拖入高亮 `mac.drop.target`；侧栏临时会话行 `.draggable` 会话链接；右键菜单与菜单栏 ⌥⌘C 复制会话链接到 NSPasteboard（`PlatformPasteboard`）；⌘K 聚焦侧栏搜索（`@FocusState`）、⌘1–9 按 `MacSidebarOrder`（live 优先 → 名称/路径 → 临时会话）跳转、侧栏上下键依赖系统 `List(selection:)`；⌃⌘S 经 `focusedSceneValue` 切换 `columnVisibility`（`MacSidebarToggler` 保留 AppKit 回退）。G7 断言逻辑 harness（codec/顺序/快捷键审计/拖放解析含 host 过滤/最近会话/⌘K 焦点路由/项目 pane 身份）+ 真 app ⌃⌘S 折叠与恢复。**未做/未验证：真实拖放指针手势（外层 dropDestination 是否影响 ComposerView 图片 onDrop 需人工验证）、剪贴板图片粘贴（ComposerView 边界外）、硬件键盘 Tab 遍历与 VoiceOver 窗口导航、窗口位置/分栏宽度恢复由系统 autosave 未断言** |
| Sparkle 2 自动更新 + 公证 DMG + 首启 | ⚠️ 已实现（机器验证构建/脚本语法；真实发版人工） | 机器证明：`client/project.yml` 仅 macOS target 引入 Sparkle SPM（from 2.11.1，iOS 不链接）、macOS Info.plist 生成 `SUFeedURL=https://eink.blueberry.cafe/appcast.xml`、`SUPublicEDKey=yKDDz8ETQoP8Fk705HOi0mgkmbW42aiM3yol0u3zVng=`、`SUEnableAutomaticChecks=true`、`SUScheduledCheckInterval=86400`、`SUAllowsAutomaticUpdates=false`，版本键走 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)`；`MacUpdater.swift`（`#if os(macOS)`，单一 `SPUStandardUpdaterController(startingUpdater: true)`，G7 的 `PI_E2E_MAC_PROBE` 隔离探针下不启动）与 app 菜单「检查更新…」（`CommandGroup(after: .appInfo)`，不设快捷键、不占系统保留键，`MacStrings` zh/en），G7 逻辑 harness + 源码断言覆盖；`scripts/mac_release.sh` 通过 `bash -n`，默认模式做 xcodegen + 无签名 Debug 构建 + 校验 Info.plist 键与嵌入的 `Sparkle.framework`（不签名/不公证/不上传），`--release` 归档→Developer ID 导出→DMG（含 Applications 链接）→`codesign --timestamp --options runtime` 验证/重签→`notarytool submit --keychain-profile pi-eink-notary --wait`→`stapler staple`+`spctl`→`generate_appcast`（缓存 Sparkle 2.11.1 工具到 `~/Library/Caches/pi-work/sparkle-tools/`，不入库），`--upload` 才 scp；`xcodegen generate` + macOS/iOS Simulator 构建 + G8。**已人工验证（2026-12-26）**：`scripts/mac_release.sh --release --upload` 真跑通过 —— `PiApp-0.1.0.dmg` 公证 `status: Accepted`（submission `450722c9-291b-4e29-88fe-5d6f782ee9a6`）、`stapler staple+validate` OK、`spctl` 报 `accepted / Notarized Developer ID`、`generate_appcast` 写出带 `sparkle:edSignature` 的 `appcast.xml` 并 scp 上线；线上 `https://eink.blueberry.cafe/appcast.xml` 已含 0.1.0（build 100）条目，公网下载的 DMG 复验 `stapler validate` OK + `spctl accepted`。未做/人工：首次启动 Sparkle 提示与端到端自动更新安装体验（需旧版已安装用户收到 0.1.0 更新）。 |
| Live Activities / 灵动岛（iOS） | ➖ 非目标 | 2026-12-26 移出未完成清单（需 App Group capability） |
| Widgets（WidgetKit + App Group） | ➖ 非目标 | 2026-12-26 移出未完成清单（需 App Group capability） |
| Share Extension / App Intents / 主屏快捷操作 | ➖ 非目标 | 2026-12-26 移出未完成清单（需 App Group capability；现有 ShareLink 保留） |
| macOS/iOS 通知动作（通知栏直接 approve/deny/stop） | 🚧 | 凭据就位（APNs key `GQ34W52455`、Push capability、含 `aps-environment=production` 的 profile）；服务端 `/devices/push` + `viewer/push.py` 已就位（payload 带 `sessionId`/`pendingId`/`action{approve,deny}` 与 `aps.category=PI_APPROVAL|PI_ASK`）；**客户端已实现（iOS，2026-12-26）**：`UNNotificationCategory` `PI_APPROVAL` 注册 `APPROVE`/`DENY` 动作、`didReceive response` 在 `isPaired && canWrite` 下对 `sessionId` 调 `actions/approve|deny`（只读 caps 不发），默认点击/其它动作走 `pendingSessionId` 打开会话；macOS 通知动作未做；**真机 APNs 投递与通知栏 action 真机点击未验证（人工 G5）** |

### Phase 4 — QA、无障碍、性能与上架

| 任务 | 状态 | 现状 / 缺口 |
|---|---|---|
| 真机矩阵回归（IME、键盘、旋转、iPad、小屏、长会话压测） | ⚠️ | 单台 iPhone 15 Pro 真机自动化 G5a 覆盖旋转/前后台/发送/approval/ask/bg 日志；中文 IME、键盘避让、HEIC 相册选图、触觉、弱网/蜂窝、长会话压测、iPad/小屏均未做 |
| VoiceOver / Dynamic Type / 对比度 / Reduce Motion 审查 | ❌ | 有基础支持（Dynamic Type/Reduce Motion），未做无障碍全量审查 |
| 安全审查（token/越权/只读/日志脱敏/推送/ATS） | ⚠️ | 只读 caps 强制/限流/设备文件权限有门禁断言；日志脱敏、ATS/证书审计未做 |
| 崩溃/日志/诊断/Privacy Manifest/隐私政策/商店素材 | ❌ | 未做 |
| TestFlight 内测两轮 + 修复缓冲 | ⚠️ | 首版 `0.1.0 (1)` 已上传（`VALID`）并完成内部试装（2026-12-26）；正式两轮内测反馈收集与修复缓冲未做（仅本人试装）；App Store 提交未开始 |
| App Store 提交/审核问题响应 | ❌ | 未开始 |

### 尚未完成项（汇总，含 Web 移动端对齐与 UI 打磨）

- **Web 移动端功能对齐剩余项**：
  - ✅ 已完成（2026-12-25，I1）：Subagent / bg / 通知卡 parity 核对与补齐（排序/全字段/点阵/5s 档/>6 折叠/note 派生卡片）；代码块语法高亮；任意 URL/外部链接交系统浏览器；相机拍摄 + Files + 拖放导入（PhotosPicker 既有）。
  - 真机未验证（G5 人工）：相机实际拍摄权限/回传、Files 文件选择器交互、Files/Photos 拖放导入、通知卡与后台卡长文本视觉、Safari 外链跳转真机行为。
  - ✅ 已补（2026-12-26）：`/api/v1` 对 `background-task-notification` / `subagent-notify` 额外下发白名单结构化 `details`（`BackgroundTaskDetails` / `SubagentNotifyDetails` + `SubagentNotifyRunDetails`，契约同步 `native_api_v1.schemas.json` / `native_api_v1.openapi.json` / `NATIVE_API_V1.md`），通知卡优先消费 `durationMs`/`command`/`exitCode`/`status`/`runs`，字段缺失或历史行回退 XML/文本解析；机器断言见 `scripts/gates/g1_api_e2e.py` 与 PiKit `ModelsTests` 解码单测。仍未由机器证明/人工确认：真机通知卡与后台卡长文本视觉（G5 人工项）。
  - Legacy 只读网络 PIN unlock：已决定不迁移到 App（保留 Web/e-ink，App 用 device caps），在 parity checklist 中标记为“有意不迁”。
- **前端 UI/UX 打磨**：
  - ✅ 已完成（2026-12-25，I1-ADAPTIVE-A11Y）：iPad/小屏/横屏/分栏自适应限宽（regular 820 / 横屏 compact 640 / 底部面板与转录列限宽居中）；Dynamic Type 边界（系统系数铛制 `.accessibility3`、11/34/20pt 字号上下限）；对比度语义色（`PiPalette` 最小 5.41:1，light/dark 验证）；Reduce Motion（点阵静态帧/折叠无动画/Toast 无动画）；触觉反馈（发送/批准/问卷/动作/复制/附件/后台日志与 kill，HapticProbe 断言）；VoiceOver 标签/hint/自定义动作（approval approve/deny、ask 选项描述+选中态、todos 行、卡片容器、队列计数、44pt 消息分享按钮）；空态/错误态/加载态标识与重试钮；G3 新增 3 个用例、iPad 模拟器验证 regular 布局、`simctl content_size` 验证真实系统 Dynamic Type。
  - 未验证/后续：真机 VoiceOver 全量人工听测（Q 工作流）、中文 IME/键盘避让细节、iPad 台前调度/真分屏体验、内部反馈轮次与视觉人工评审。
- **系统集成剩余项**：
  - APNs 推送：**服务端 ✅（W2 B）** — `/devices/push` 注册/注销 + `viewer/push.py` 签名发送/payload/去重/限流/410 清 token/watcher 触发，机器断言在 `viewer/test_push.py` 与 G1（假 APNs 端点，无真实 APNs 网络）；环境变量 `EINK_APNS_KEY_ID`/`EINK_APNS_TEAM_ID`/`EINK_APNS_KEY_PATH`/`EINK_APNS_ENV` 需在 viewer 运行环境里注入（缺失即禁用）。**客户端 ✅（2026-12-26，iOS）** — `DeviceInfo.pushEnabled`、`APIClient.registerPushToken/unregisterPushToken`、`PushPayload.parse`（PiKit 纯函数 + `SessionID` 校验）、授权/注册（已配对+非测试环境、已有授权直接 register、G3/G5a 不弹窗）、通知分类/前台展示/approval 动作/打开会话/静默+后台推送 handler、设置页通知状态与开关（zh/en）；机器证明：PiKit 单测 `ModelsTests`/`ModelsTestsPush`（`client/PiKit/Tests/PiKitTests/PushPayloadTests.swift`，revert-red 回退实现后 exit=1）+ `xcrun swiftc -parse` + G8 + `xcodegen generate` + 完整 `native_gate.sh` 全绿（G0–G8）；`aps-environment` entitlement 已入库（`project.yml` 的 `entitlements.properties` → `client/Apps/iOS/PiApp.entitlements`，真机 dev 签名用 `pi work Dev Push` profile）；**已人工验证**：真机 iPhone 授权后注册成功（`devices.json pushEnabled: true`）且 APNs 沙盒投递成功（`push.log` 的 `ask`/`bg`/`approval` 均 `apns_sent status 200 http 2`）；**未证明/人工**：生产 APNs 投递（`EINK_APNS_ENV=production`）、通知栏 APPROVE/DENY action 真机点击、静默推送真机系统唤醒；macOS 通知未做；
  - Share Extension / App Intents / 主屏快捷操作；
  - Live Activities / 灵动岛 / Widgets（需 App Group）；
  - `BGAppRefreshTask` 真机/系统调度验证（当前仅编译/存在性证明）与弱网/蜂窝切换、长会话压测；
  - macOS：侧栏/多窗口/窗口恢复/工具栏/完整菜单快捷键/拖放/剪贴板/焦点路由（M-DESKTOP 已完成并纳入 G7）；⌘↩ 发送与 MenuBarExtra 运行态（列表/停止/继续）已实现但未由机器证明实际交互；Sparkle 2 自动更新已接入（`scripts/mac_release.sh` 发版/公证/appcast 脚本，见 Phase 3 表）；剩余跨重启窗口恢复人工验证、真实公证/上传/首启体验。
- **QA/发布剩余项**：
  - 真机中文 IME 组合输入、键盘避让细节、相册 HEIC 压缩上传、触觉、弱网、长时间稳定性、iPad/小屏；
  - 安全审查（日志脱敏/ATS 审计）、崩溃/诊断/Privacy Manifest/商店素材；
  - TestFlight 首版已上传并内部试装（2026-12-26）；正式两轮内测与 App Store 提交（素材/隐私/截图/审核）未开始。
- **质量债/可选**：压测、本地 CI 默认不含 G1/G3/G4/G6/G7（`scripts/ci_local.sh --gates` 可追加 `native_gate.sh` 全跑）、SSE ring buffer/幂等键、诊断页、SQLite/图片磁盘缓存、FaceID/TouchID。

## 剩余工作分工与最优开发计划（2026-12-24）

> 口径：只统计尚未完成项；1 pd = 1 名熟练开发 1 天，coding agent 已计入提效；不含 App Store 审核排队时间；上架相关标为“需凭据/暂缓”。并行开发用 worktree/按模块文件边界，避免同时改 `project.yml`/`Info.plist`/共享模型。

### 分工（5 条工作流）

| 工作流 | 负责人/角色 | 任务 | 估算 pd | 依赖/前置 |
|---|---|---|---:|---|
| **B 后端/协议** | 后端工程师（可 + workflow agent） | APNs 设备注册/发送/去重/静默推送（4–5）；OpenAPI/JSON Schema（2）；SSE ring buffer + Idempotency-Key（3）；CI 脚本（1）；诊断/日志脱敏配合（1） | **11–12** | APNs 需 `.p8` + Push capability；ring buffer/幂等为质量债可后置 |
| **I1 iOS UI/功能对齐** | SwiftUI 工程师 + 设计/QA 评审 | Workflow 富卡/phase 树/点阵动画/5s（2）；subagent/bg/通知卡 parity 核对与补齐（1–2）；语法高亮（1–2）；外部链接/Files/相机/拖放（1–2）；iPad/小屏/横屏自适应（3）；视觉/空态/触觉打磨（2）；内部反馈轮次（2） | **12–15** | 无硬阻塞；与 I2 不同文件，`Localization.swift`/`CardsView.swift` 需串行合并 |
| **I2 iOS 系统集成** | iOS 平台工程师 | APNs 客户端注册/权限/通知分类/静默唤醒（3）；通知动作 approve/deny/stop（2，与 B 配合）；Share Extension + App Group 接线（3）；Live Activities（3）；Widgets（2）；App Intents/主屏快捷（1–2）；BGTask 真机调度验证（1–2） | **15–17** | **需 App Group capability**（Share Extension/Widgets）、APNs Push capability；Widgets/Live Activities 可先用固定 fixture 联调 |
| **M macOS 桌面** | macOS/SwiftUI 工程师 | NavigationSplitView 侧栏/会话导航/window restore/工具栏（4–5）；多窗口/多会话分窗（2–3）；完整菜单/快捷键/焦点/硬件键盘/拖放（2–3）；Sparkle 2 + 公证 DMG + 首启（3）；macOS 运行态/UI gate（1–2） | **13–16** | Sparkle 需 appcast 托管与 EdDSA 签名；Xcode/签名账号已具备 |
| **Q QA/发布/无障碍** | QA + 安全/无障碍评审（可共用 agent） | 真机矩阵（中文 IME/键盘/HEIC/触觉/弱网/长会话/iPad，3–4）；VoiceOver/Dynamic Type/对比度/Reduce Motion 全审（3）；安全审查（2）；崩溃/诊断/Privacy Manifest/商店素材（2）；TestFlight 内测两轮（4，**需上传凭据，暂缓**）；App Store 提交（2，暂缓）；G0–G7/G5a 门禁与突变脚本更新（2） | **12–15（暂缓上架则为 6–9）** | 真机/凭据；与 I1/I2/B 联调验收 |

### 最优执行波次

| 波次 | 并行内容 | 出口条件 |
|---|---|---|
| **W0（前置决策，0.5–1 周）** | ~~用户/负责人确认：APNs `.p8` + Push capability；TestFlight/App Store 凭据；Sparkle EdDSA key~~ **已完成 2026-12-26**：ASC App 记录 `pi work`（SKU `pi-work-ios`，Apple ID `6852346010`，zh-Hans）已建；APNs key `GQ34W52455`（`~/.appstoreconnect/private_keys/AuthKey_GQ34W52455.p8`，Team `MT6W7TB9G7`）已建；`com.wangke.pi.app`（`BNCUWL3389`）已开 `PUSH_NOTIFICATIONS` capability；新 Store profile `PiWork Prod Store`（`66200eeb-a3fc-4ed3-b1bd-a8b34dec5377`，含 `aps-environment=production`）已装；notary keychain profile `pi-eink-notary` 已存并验证；Sparkle EdDSA 公钥 `yKDDz8ETQoP8Fk705HOi0mgkmbW42aiM3yol0u3zVng=` 已入 keychain（服务 `https://sparkle-project.org`）。仍待：appcast 托管位置；App Group capability（与 Share Extension/Widgets/Live Activities 一并待定） | 凭据/能力到位或明确砍掉对应项；API/能力契约冻结 |
| **W1（2–3 周并行，无外部阻塞）** | I1 UI 对齐+润色（Workflow 富卡/语法高亮/自适应/触觉）；M macOS 侧栏+多窗口+菜单+拖放；B 先做 OpenAPI/CI/非 APNs 后端 + 设计 `/devices/push` 契约；I2 做 Share Extension/App Intents 骨架（App Group 到位后接线）；Q 同步补 G3/G5a parity/无障碍门禁 | Workflow 富卡/自适应/侧栏多窗口可演示；G3 新增断言转绿 |
| **W2（2–3 周并行，系统集成）** | B+I2：APNs 服务端/客户端/通知动作/静默推送；I2：Live Activities/Widgets；M：Sparkle 公证 DMG + macOS 运行态 gate；Q：真机 IME/HEIC/弱网/长会话测试矩阵；I1：内测反馈修复 | 真机推送/通知动作可验证；Widgets/Live Activities 上机；macOS 自动更新链路通 |
| **W3（1–2 周 + 暂缓项）** | Q：无障碍全审/安全审查/商店素材；TestFlight 上传与两轮内测（需凭据）；App Store 提交（需凭据）；B 质量债（ring buffer/幂等）视优先级 | 全门禁绿 + 真机验收通过；无 P0/P1；上架材料齐备 |

### 工期汇总

- **不含 TestFlight/App Store 与质量债（纯工程能力+Web 对齐+UI 打磨+macOS）**：约 **40–50 pd**；2 人并行 + agent 约 **5–7 周**，1 人 + agent 约 **8–11 周**。
- **含完整上架（TestFlight/App Store）**：约 **55–70 pd**；2 人并行约 **7–9 周**，1 人 + agent 约 **11–14 周**（凭据/能力到位是前提）。
- **只补 Web 对齐 + UI 打磨（不含 APNs/Share Extension/Sparkle/上架）**：约 **12–15 pd**（I1）→ 1 人 + agent **2–3 周**。

### 执行流水线（已落地）

- **Workflow 函数**：`nativePipelineFlow`（`~/Documents/Program/pi-expert-workflows` v0.9.0，需 `/reload` 在当前 pi 会话注册）。
  - 输入：`wave`（w1/w2/w3/all）、`workstream`（B/I1/I2/M/Q/all）、`capabilities`（apns/app-group/testflight）、`maxRounds`、`verifyCommand`、`finalVerifyCommand`、`dryRun`、自定义 `task`；
  - 每任务：专业 agent bot 实现 → `qa` 验证 → 确定性门禁 → `code-reviewer` 审查（blocker 路径核对）→ 失败回退重做；
  - 内置任务目录覆盖 B/I1/I2/M/Q 的 W1–W3 任务；缺能力的任务记入 `blocked`（非 dryRun 时 `ok:false`）；`dryRun` 可先看计划。
- **专业 agent bots**（源码 `~/Documents/Program/pi-expert-workflows/agents/`，已安装到 `~/.pi/agent/agents/`）：
  `native-backend-engineer`（B）、`native-ios-ui-engineer`（I1）、`native-ios-platform-engineer`（I2）、`native-macos-engineer`（M）、`native-qa-release`（Q）；验证/审查复用 `qa`/`code-reviewer`。
- **推荐执行顺序**：
  1. `/reload` 加载新 workflow 与 bots；
  2. `dryRun:true` 查看 W1 计划；
  3. 先跑无阻塞的 W1（B + I1 + I2 骨架/M 可分 worktree 并行），`finalVerifyCommand: "scripts/native_gate.sh"`；
  4. 具备 `apns`/`app-group` 凭据后跑 W2；`testflight` 就绪后跑 W3。
- **测试**：`pi-expert-workflows` 44 条单测通过（含 nativePipelineFlow dryRun/成功/回退/门禁失败/final gate/blocked/bot 绑定）。

### 文件/合并边界（防冲突）
- `client/PiKit/**`：B（仅协议类型/接口）与 I2（平台调用）需先定接口再并行；`Models.swift`/`APIClient.swift` 单写者。
- `client/Apps/Shared/CardsView.swift`、`MessageRowView.swift`、`MarkdownText.swift`、`Localization.swift`：I1 主写；I2 新文件优先（MacShell/AppBackground/ShareExtension/Widgets）。
- `client/project.yml`、`Info.plist`、`PiApp.xcodeproj`：单写者（建议 I2 统一改并 `xcodegen generate`），其他流提交代码后由 I2 合并。
- `viewer/api.py`、`extensions/**`：B 主写；G1/G6 门禁同步由 Q 提交。
- `scripts/native_gate.sh`/`scripts/native_device_gate.sh`：Q 主写，各流只加自己模块断言。

## 一、前置结论与边界

- **技术栈**：一个 Xcode 工程，共享 Swift Package + SwiftUI Multiplatform 两个 thin target（iOS 17+ / macOS 14+）；不使用 Mac Catalyst、不使用 WebView。
- **共享率**：协议/网络/状态/缓存/大部分视图共享约 75–85%；Mac 平台壳（侧栏、菜单、多窗口、MenuBarExtra）与 iOS 平台集成（推送、Live Activities、Widgets、Share）分别写。
- **保留反向隧道**：现有 `VPS nginx(8446/TLS) → 反向隧道(9443) → 本机 viewer(8000)` 架构不动；新增 API 走同一域名/443，隧道仍只出站连接；nginx 仅为 `/api/` 增加 SSE/长连接配置。Web 版手机页与 Kindle 墨水屏 **完全保留、零回归**。
- **后端新增**：在 pi-eink 仓库加 `/api/v1/*`（结构化 JSON + SSE），扩展 `eink-bridge.ts` 暴露结构化运行态；现有 `/data`、`/act/*`、`/img`、HTML 模板不删不改。
- **不在本期**：Android/Windows 客户端、水墨屏改造、Web 版样式重做、e-ink 专用功能（`/glyphs`、`/diag`、`pi-eink://desktop`、两步发送确认）。

## 二、全部开发功能清单

### A. 平台与基础架构
- SwiftUI Multiplatform 工程：`PiKit` Swift Package + iOS/macOS app target + 扩展 target（Widgets/Live Activity/Share/Notification）。
- CI（xcodebuild test/build）、签名、TestFlight、macOS Developer ID 公证 DMG。
- 设计系统：语义色（浅/深色）、字体阶（Dynamic Type + 应用字号倍率）、等宽代码字体、间距、44pt 触摸目标、动效规范。
- 本地化 zh/en（String Catalog）；主题 跟随系统/浅/深；Reduce Motion/透明度。
- 日志与诊断：连接状态、重连次数、版本/设备/服务端 healthz、日志脱敏（token/图片/命令内容）、崩溃采集（可选、默认不上传）。

### B. 认证与安全
- 设备配对：一次性配对码/QR（macOS 或 Web 展示）→ 换取长期设备 token；服务端记录设备名/权限/最后在线；可吊销。
- Keychain 存储；可选 FaceID/TouchID 解锁；iOS 锁屏后重开校验策略。
- 保留现有能力模型：full / read-only 网络；`unlock(PIN)`、`readonly`、`stop/status` 只读也允许；越权动作 403。
- TOTP/OTP 作为配对第二因子或回退登录；限流/失败锁定；HTTPS 强制（ATS）、可选证书/公钥 pinning。
- 审批（safety-gate）动作：approve/deny 冲突处理（409 已答/别的会话/过期）、幂等键防重复点击。
- 日志/剪贴板/通知/图片缓存隐私：不把 token/命令/图片写明文日志。

### C. 项目 / 会话导航
- 首页项目列表：运行中/空闲分组、最近使用、路径显示、搜索；点击运行中项目直接进入其会话，空闲目录拉起新会话（保留 spawn 终端窗口语义；不可 spawn 时明确提示）。
- 项目内会话列表（按新到旧、当前 live 标记、最近用户消息摘要）、全局会话列表、切换会话。
- 新建会话（在指定目录）、重新进入、切换。
- 已结束/无 bridge 会话：只读历史 transcript + 「在本机恢复会话（resume，开终端）」；resume 后自动跳转。
- 会话状态：live / 离线 / 已结束 / 只读；等待新会话出现（spawn 后 30s 轮询/事件）。
- 冷启动恢复上次会话、多设备当前选中独立处理。
- 「在浏览器打开网页版」作为设置里的可选回退（非核心）。

### D. 会话转录与流式渲染
- 结构化消息模型：user / assistant / system / note / toolCall / toolResult / thinking / custom_message / image。
- Markdown 渲染：标题、列表、引用、表格、链接、行内代码、代码块语法高亮、复制代码/消息。
- thinking / tools 显示开关；tool 参数/结果折叠展开；长结果截断 + 展开；耗时。
- 图片：内联缩略图、点击全屏查看/缩放/保存/分享；加载占位、失败态、非法/超限占位。
- 流式/增量更新：**虚拟化列表 + 单 cell 更新**，不整页重刷；长会话分页（每页 50 条，向上懒加载）、底部跟随与「有新消息」提示、滚动位置保持。
- 卡片：
  - **approval**：待审批命令、approve/deny、已答/过期/其他会话状态。
  - **ask 问卷**：多份并行、单选/多选/自定义文本、提交/取消、只读隐藏、本地校验与提交中态。
  - **todos**：done/total、○/◐/✓、activeForm、`#id`/`← #n`、隐藏 deleted、>12 折叠、回合生命周期隐藏规则、损坏快照跳过/旧会话回退。
  - **background tasks**：运行中/完成/失败、5s 档时长、名称(id)、exit、输出路径、日志查看、仅 full 可停止、>6 折叠、失败负缓存。
  - **subagents**：运行中/queued/blocked 在前（原生活动指示、5s 档时长）、近 30min failed/paused/stopped、agent/state/task/step/tokens/cost/turns/tools/最近工具、>6 折叠、旧完成过期；`subagent-notify` 结构化卡（成功紧凑、失败/暂停附摘录）。
  - **workflow**：phase 树、agents/模型、tokens/cost、运行中 3×3 点阵等价原生动画、5s 档时长、queued/pending/settled 状态、完成/失败标记、>N 折叠。
  - **background-task-notification / 普通 custom_message**：note 卡。
- 运行态区：busy 动画（Reduce Motion 静态化）、activity 行（当前工具/决策）、status/foot（model、context、tokens、cost、时长、queued/pending 数）、连接/只读/等待提示。
- 流式时 **5 秒档时间/聚合节流**，避免每秒重绘；仅可见活动行动画。

### E. 输入、上传、队列
- 原生多行输入框：中文 IME 组合输入保护、发送不抢输入法、多行/粘贴、最大长度、随键盘避让、旋转/分屏适配、安全区。
- 发送逻辑：空闲直接发送；忙时入队列并提示；steer 失败回退；斜杠命令不被当作队列文本；幂等键防重复发送。
- 斜杠实时候选：`/` 触发，查询 bridge 的命令/模型/技能/扩展（`/model` 等）；键盘上下选择；中文输入法下不误触发。
- 历史指令 ↑ 召回：本地历史 + 会话过去 user 消息合并去重。
- 图片/文件：PhotosPicker、相机、Files、iPad/Mac 拖放；客户端 HEIC→JPEG、长边≤1280、质量 0.82、20MB 预检、进度/取消/重试；单条文本+图；旧 bridge 不支持图片的明确错误；选图竞态代际保护。
- 队列：列表（文本+图片标记+创建时间）、添加、上移/下移、编辑（带图允许空文本）、删除、清空、开始投递（qrun）、只读网络只读展示、最大条数/超限/外部队列（TUI 队列）提示。
- 发送结果提示/错误分类：超限 413、网络超时、只读、旧 bridge、并发冲突。

### F. 会话控制动作
- 停止（stop）、继续（continue）、审查（review）、执行（execute）、状态（status）。
- 审批 approve / deny；问卷 answer / cancel。
- 解锁 PIN（unlock）、切换只读（readonly）。
- 恢复会话 resume、新建/进入会话 new/enter。
- bgkill（仅 full 权限）。
- 动作按钮的加载/防连点/失败回滚/结果 toast；系统通知上的快捷动作（approve/deny/stop，按阶段实现）。

### G. 系统集成（原生体验核心）
- **通知**：APNs 设备注册；事件触发（审批待处理、ask 问卷、后台任务/子代理/workflow 完成或失败、长任务完成）；通知分类/动作、前台展示、角标、静默推送触发同步；去重/限流/免打扰；macOS 本地通知。
- **Live Activities / 灵动岛**：运行中 agent 的 phase/activity/已用时间/当前工具（ActivityKit，低频刷新预算内，5s 档）。
- **Widgets**：正在运行的会话/最近会话/快捷新建（WidgetKit，App Group 共享快照）。
- **Share Extension / Share Sheet**：分享消息/代码/图片；后续可把网页/文件发进当前会话。
- **Deep Link / Universal Link**：通知、Widget、外部链接直达会话/审批/ask。
- **后台恢复**：挂起后被推送唤醒增量同步；冷启动先显缓存再同步；断线指数退避重连。
- **触觉反馈**、**主屏快捷操作**（新建、打开最近会话）、**App Intents/Shortcuts**（可选）。
- **macOS 桌面**：`NavigationSplitView` 侧栏、多窗口（每会话独立窗口 + 窗口恢复）、完整菜单栏（File/Edit/View/Session/Window/Help）与快捷键（⌘N/⌘K/⌘↩/⌘./⌘1-9/⌘R/⌘,）、工具栏、设置窗口、`MenuBarExtra`（运行状态/停止/继续/最近会话）、Dock 角标、拖放、系统分享/服务。
- **自动更新**：Sparkle 2（EdDSA 签名 appcast + 公证 DMG）；iOS 走 TestFlight/App Store 分阶段发布。

### H. 设置与无障碍
- 语言（跟随/中/英）、主题（跟随/浅/深）、字号（Dynamic Type + 应用倍率）、显示 thinking/tools、默认图片压缩质量、通知开关/类型、Live Activities 开关。
- 设备管理：当前设备/退出/吊销其他设备；服务端地址配置（默认反向隧道 HTTPS 域名）。
- 无障碍：VoiceOver 标签、卡片/按钮 accessibility actions（approve/deny 等）、Dynamic Type 支持、对比度、Reduce Motion、键盘导航（macOS/iPad 硬件键盘）、图片 alt 文本。
- 字体缩放/clamp 策略：正文支持 Dynamic Type，代码块横向滚动、最小可读字号。

### I. 后端 / 协议 / 反向隧道（pi-eink 仓库内新增）
- 协议：`/api/v1` REST + SSE，JSON Schema/OpenAPI + 共享 fixture/contract tests；Bearer 设备 token。
- 会话 API：projects/sessions/live/dead、结构化消息分页、runtime snapshot、操作动作、队列 CRUD、suggest/history、图片上传与媒体读取、bg 日志、ask/todos/subagents/workflow 状态。
- 实时通道：SSE（`Last-Event-ID` + 单调 `seq` + ring buffer 重放 + 过期自动 snapshot 重同步）；心跳 15–25s；动作请求走 REST 幂等键。
- 数据源：解析 session JSONL（增量读取缓存）+ 汇总 bridge 运行态 + 现有 `$TMPDIR/pi-subagents-*`、workflow `state.json`、todos 快照、bg 任务接口。
- 推送服务：APNs HTTP/2 提供方（p8 key）、设备表、事件触发/去重/合并、静默同步推送。
- 反向隧道适配：现有 VPS nginx `eink-edge.conf` 增加 `/api/` SSE 配置（`proxy_buffering off`、`proxy_read_timeout`、HTTP/1.1 keepalive、关闭 SSE gzip）、图片上传体积；保留健康检查与旧路由兼容；配置快照进仓库/文档。
- 安全与测试：鉴权/越权/只读网络/限流/SSE 断线重放/contract tests/对 Web viewer 回归（`npm run test:regression` 必须全绿，具体条数以命令输出为准）。

## 三、体验清单逐项落地方式

| 体验项 | 原生实现 |
|---|---|
| 流式渲染不整页刷新、长会话分页懒加载 | SwiftUI 虚拟列表（稳定 ID + 单行 `@Observable`）+ SSE 增量 `message.upsert`；每页 50 条向上游标加载；仅变更消息重渲染 Markdown；图片异步解码缩略图 + 磁盘缓存；底部跟随开关与「新消息」提示 |
| 输入法/键盘/旋转/安全区/手势 | 原生 `TextEditor/TextField` + markedText 组合输入保护；keyboard safe-area inset、interactive dismiss；iPad 分栏/旋转；边缘返回手势不断流；硬件键盘快捷键 |
| 后台重连、缓存、增量同步 | SSE `Last-Event-ID` + `seq` 游标；服务端 ring buffer 重放，缺口即 snapshot；SQLite 缓存消息/运行态/游标；冷启动先读缓存；指数退避抖动重连；scenePhase/NWPathMonitor；动作幂等键 |
| 系统通知/分享/文件选择/图片上传 | APNs + UNNotificationCategory（approve/deny 动作、深链）；静默推送唤醒同步；PhotosPicker/相机/Files/拖放；客户端 ImageIO 压缩转 JPEG；Share Sheet + Share Extension；Live Activities/Widgets |
| 桌面标准行为 | NavigationSplitView、多窗口、菜单 Commands + 快捷键、Settings scene、MenuBarExtra、窗口恢复、拖放、Sparkle 自动更新 + 公证 |
| 深浅色 + 无障碍 + 字体缩放 | 语义 Asset Colors 自动切换；Dynamic Type + 应用字号倍率；VoiceOver 标签/动作；Reduce Motion 静态化动画；对比度审计；代码块等宽字体 |
| 轮询/动画稳定 | SSE 推送替代 250ms 轮询；高频事件 100ms 合并；时间/时长 5s 桶（`TimelineView(.periodic(by: 5))`）；仅可见行动画；`Equatable` 行视图避免无谓 diff |

## 四、后端 API 草案（v1）

- `POST /api/v1/pair`：配对码 + 设备名 → 设备 token（Bearer）
- `GET /api/v1/me`：设备信息/能力（full/readonly）/服务端版本
- `GET /api/v1/projects`、`GET /api/v1/sessions?project=...`
- `POST /api/v1/projects/{dir}/enter`、`POST /api/v1/sessions/{sid}/resume`
- `GET /api/v1/sessions/{sid}/snapshot`：运行态 + 尾部消息 + `seq`
- `GET /api/v1/sessions/{sid}/messages?before=<cursor>&limit=50`
- `GET /api/v1/sessions/{sid}/events`：SSE（`Last-Event-ID`/`seq`；`snapshot`、`message.upsert`、`runtime`、`queue`、`ask`、`todos`、`bg`、`subagents`、`workflow`、`approval`、`note`）
- `POST /api/v1/sessions/{sid}/messages`：文本/图片（multipart 或 base64，`Idempotency-Key`）→ sent / queued
- `POST /api/v1/sessions/{sid}/actions/{stop|continue|review|execute|status|approve|deny|answer|bgkill|unlock|readonly}`
- 队列：`GET/POST /api/v1/sessions/{sid}/queue`、`DELETE/PATCH/POST .../queue/{id|move|clear|run}`
- `GET /api/v1/sessions/{sid}/suggest?q=`、`GET .../history`
- `GET /api/v1/media/{...}`（鉴权图片/日志）
- `POST /api/v1/devices/push`（APNs token 注册）、`DELETE /api/v1/devices/{id}`

## 五、分阶段计划与工期（WBS）

> 估算前提：**1 名 SwiftUI/Swift 开发 + 1 名后端（Python/TS）开发**，重度使用 coding agent（估算已含 20–30% 提效折扣）；1 pd = 6 小时有效工作；不含 Android/Windows、不含视觉重设计、不含 App Store 审核排队等待。

### Phase 0 — 服务端协议与推送基础（后端，34 pd）

| 任务 | pd |
|---|---:|
| 协议定义 + JSON Schema/fixture/契约测试 | 3 |
| 设备配对/token/TOTP/caps/限流/安全 | 3 |
| 项目/会话/结构化消息分页 API | 6 |
| SSE 实时流 + seq/游标/重放/snapshot + bridge 结构化状态扩展 | 7 |
| 动作 API + 错误码/幂等 | 4 |
| 图片上传/媒体访问/缓存 | 2 |
| APNs 设备注册/推送发送/去重/触发 | 4 |
| 反向隧道 nginx SSE/上传配置 + 健康检查 | 2 |
| 服务端测试/压测/文档/Web 回归 | 3 |
| **合计** | **34** |

### Phase 1 — 客户端 Core + MVP 可用（46 pd 客户端）

目标：配对登录 → 项目/会话列表 → 打开运行中会话 → 实时增量 transcript → 发送文本+图片 → 忙时入队 → 停止/继续/审批 → 断线重连 + 离线缓存 + 5s 档时长。macOS 同步可跑基础窗口。

| 任务 | pd |
|---|---:|
| 工程结构/CI/签名/TestFlight 通道 | 2 |
| 网络层（REST + SSE + 游标重连 + 幂等 + 场景切换） | 5 |
| 认证/Keychain/配对/生物解锁 | 3 |
| 数据模型 + 事件 reducer | 3 |
| SQLite 缓存 + 图片缓存 | 2 |
| Markdown/代码高亮/基础组件 | 3 |
| 设计系统/主题/语言/无障碍基础 | 2 |
| 首页/项目/会话列表/新建/恢复/切换 | 4 |
| Transcript 虚拟列表 + 流式增量 + 分页 | 4 |
| 消息/工具/图片渲染集成 | 3 |
| 输入区/IME/键盘/旋转/发送/图片选择上传 | 6 |
| 斜杠候选 + 历史 ↑ | 2 |
| 控制动作（stop/continue/review/execute/status/approve/deny） | 2 |
| 状态/activity/foot/连接态 + 基础设置 | 3 |
| 基础单测/模拟 SSE/UI smoke | 2 |
| **合计** | **46** |

### Phase 2 — 功能全量对齐（37–42 pd）

| 任务 | pd |
|---|---:|
| 队列完整功能（增删改排序清空投递/只读/带图） | 3 |
| ask 问卷（多并行/单选多选/自定义/取消/校验） | 2 |
| todos 卡（校验/生命周期/折叠/依赖） | 2 |
| bg 任务面板 + 日志 + 停止 + 通知卡 | 2 |
| subagent 面板 + notify 卡 | 2 |
| workflow phase 树卡（点阵原生动画/5s 档） | 3 |
| 只读网络/unlock PIN/readonly/resume 流程 | 2 |
| 设置完整（设备管理/主题字号/显示开关/诊断） | 2 |
| 错误态/重试/权限/非法数据防御完善 | 3 |
| 通知注册/权限引导/深链路由/前台通知 | 3 |
| 后台唤醒同步 + 冷启动离线恢复 | 2 |
| 分享消息/代码/图片 + Share Sheet | 2 |
| 测试补充（各卡片/动作/同步一致性） | 4 |
| 原型打磨与内部反馈修复 | 5 |
| **合计** | **37–42** |

### Phase 3 — macOS 桌面原生与系统集成（23 pd）

| 任务 | pd |
|---|---:|
| macOS 侧栏/多窗口/窗口恢复/工具栏 | 4 |
| 菜单 Commands + 快捷键 + 设置窗口 + MenuBarExtra | 4 |
| 拖放/剪贴板/硬件键盘/焦点/窗口状态 | 2 |
| Sparkle 2 自动更新 + 公证 DMG + 首启 | 3 |
| Live Activities / 灵动岛（iOS） | 3 |
| Widgets（WidgetKit + App Group） | 2 |
| Share Extension / App Intents / 主屏快捷操作 | 3 |
| macOS/iOS 通知动作（通知栏直接 approve/deny/stop） | 2 |
| **合计** | **23** |

### Phase 4 — QA、无障碍、性能与上架（18 pd）

| 任务 | pd |
|---|---:|
| 真机矩阵回归（IME、键盘、旋转、iPad、小屏、长会话压测） | 4 |
| VoiceOver / Dynamic Type / 对比度 / Reduce Motion 审查 | 3 |
| 安全审查（token/越权/只读/日志脱敏/推送/ATS） | 2 |
| 崩溃/日志/诊断/Privacy Manifest/隐私政策/商店素材 | 2 |
| TestFlight 内测两轮 + 修复缓冲 | 5 |
| App Store 提交/审核问题响应 | 2 |
| **合计** | **18** |

## 六、时间总评

| 范围 | 人日（pd） | 2 人并行（后端+Swift） | 单人全栈 |
|---|---:|---:|---:|
| Phase 0 后端协议 | 34 | 与客户端并行，约第 1–7 周完成 | 约 7 周 |
| Phase 1 MVP | 46 客户端 + 后端 MVP 子集 | **第 7–8 周可内测** | 第 12–14 周 |
| Phase 2 功能对齐 | 37–42 | 第 9–13 周 | 第 16–22 周 |
| Phase 3 macOS + 原生集成 | 23 | 第 14–17 周 | 第 23–28 周 |
| Phase 4 QA/上架 | 18 | 第 18–21 周 | 第 29–34 周 |
| **总计** | **约 144 pd** | **19–22 周（4.5–5 个月）** | **32–36 周（7.5–8.5 个月）** |

- **MVP 可用**：2 人 **6–8 周**（内测）；单人 **12–14 周**。
- **功能完整 + macOS 桌面 + 上架版**：2 人 **19–22 周**（对外承诺建议加 15% 缓冲 → 22–24 周）；单人 **32–36 周**。
- 以上含 coding agent 提效；若后端不能并行，按单人列估。

## 七、从 Day 1 开始的 MVP 执行排期

### MVP 验收定义（做到这些即可日常真机使用；TestFlight 内测，不上架）
1. 配对登录成功，Keychain 持久化，重启 App 无需重登。
2. 反向隧道 HTTPS 下能看到项目/会话列表并打开运行中会话。
3. 实时增量 transcript：Markdown/代码块/工具调用折叠/图片；长会话分页懒加载、断线重连后不丢消息。
4. 发送文字+图片；忙时入队并有提示；斜杠候选与历史召回可用。
5. 常用动作：stop/continue/review/execute/status/approve/deny；**ask 问卷可作答**（否则 agent 提问会卡死）。
6. 冷启动显示缓存，回前台自动同步；运行中时长 5s 档、动画稳定不频繁重绘。
7. 浅/深/跟随系统 + zh/en + 基本动态字体；中文输入法不丢字、不误发。
8. 真机（至少 1 台 iPhone）连续使用 1 天无崩溃、无卡死；现有 Web viewer/水墨屏测试仍全绿。

### 明确排除在 MVP 之外（Phase 2+）
macOS 桌面壳打磨、APNs 推送与 Live Activities/Widgets、todos/bg/subagent/workflow 完整卡片、队列完整编辑（上移/下移/编辑/清空/投递）、分享扩展、只读网络 unlock/readonly 完整流程、resume/spawn 新建全流程、无障碍全量审查、App Store 提交。

> 说明：MVP 阶段保留后台基本 SSE 重连，但没有 APNs 时 App 被系统挂起期间不会收到通知；回到前台自动补同步。

### 排期（2 人：1 后端 + 1 Swift，含 coding agent，单位：工作日）

| 时间 | 后端（B） | 客户端（C） | 里程碑 |
|---|---|---|---|
| D1–D5（W1） | 协议 v1 + JSON Schema/fixture + 契约测试骨架；`/api/v1` 路由骨架；配对 token/TOTP 入库 | Xcode 工程/`PiKit` 骨架 + CI；设计系统 token；API/SSE 客户端对 mock 开发 | 协议冻结，双方可并行 |
| D6–D10（W2） | 设备配对/me/caps；projects/sessions；结构化消息分页（复用现有解析器）；图片上传与媒体接口 | REST 客户端 + Keychain/配对页；SQLite 缓存/模型；SSE 客户端重连/快照 resync | 真机完成配对并列出会话 |
| D11–D15（W3） | SSE `/events` + seq/ring buffer + bridge runtime/activity/queue 扩展；动作 API（say/stop/continue/review/execute/status/approve/deny/answer） | 事件 reducer；虚拟列表 + 流式增量 + Markdown/代码/工具/图片 cell；5s 档时长 | 打开真实会话看到实时 transcript |
| D16–D20（W4） | 隧道 nginx `/api/` SSE 配置 + 联调（缓冲/超时/keepalive）；历史/斜杠/ask 接口；幂等/错误码完善 | 项目/会话首页、进入/切换；输入区（IME/键盘/旋转/发送）；图片选择压缩上传；斜杠/历史；ask 表单 | 反向隧道端到端可发文字+图片 |
| D21–D25（W5） | 回归现有 Web 测试（`npm run test:regression` 全绿）；契约测试；联调 bug 修复；真机网络弱网测试支持 | 动作按钮/审批卡；忙时入队提示；基础设置（主题/语言）；错误态/重试/只读提示；缓存冷启动 | 常用动作全通，可连续使用 |
| D26–D30（W6） | 监控/日志脱敏；API 文档；准备内测环境（稳定隧道、healthz） | 真机修 bug（中文 IME、键盘、滚动、长会话）；TestFlight 打包/签名/内测分发 | **Day 30 前后首个内测包** |
| D31–D40（W7–W8） | 后端缺陷修复支持 | TestFlight 真实使用反馈修复、稳定性/性能、崩溃修复 | **MVP 可用（Day 38–40，约 8 周）** |

### 从 Day 1 起的 MVP 可用时间（结论）

| 场景 | 首个内测包 | MVP 可用（可日常用） | 相对 Day 1 |
|---|---:|---:|---|
| **2 人并行（推荐）** | Day 30–35 | **Day 38–40** | **约 7.5–8 周（55 个自然日）** |
| 2 人 + 砍到最小（去掉图片/斜杠/历史/ask 以外打磨，仅文字+审批） | Day 22–25 | Day 28–30 | 约 6 周 |
| 单人全栈 | Day 45–50 | **Day 60–70** | 约 12–14 周 |

### 关键路径与风险
- **关键路径**：协议冻结（D1–D5）→ 消息/SSE API（D6–D15）→ 客户端流式渲染 + 输入区（D11–D20）→ 反向隧道 SSE 配置联调（D16–D20）→ 真机修复（D26–D40）。后端 34 pd 中有约 14 pd（推送/通知动作/完整卡片接口）不属于 MVP 关键路径，可后置到 Phase 2。
- **TestFlight 内部测试员**无需外部审核，打包分发 1–2 天可用；若走外部测试需预留 1–3 天 Beta App Review。
- **最大不确定性**：① 反向隧道长时间 SSE 稳定性（nginx/隧道断连、手机网络切换）；② 中文 IME/键盘/滚动真机问题；③ ask/approval 等实时交互联调；各自预留 2–3 天缓冲（已含在 W7–W8）。
- **可压缩项**（如需 6 周内可用）：MVP 不做图片上传、斜杠/历史、完整会话切换（固定最近 live 会话），仅保留文字发送、审批、ask、实时 transcript；省约 8–10 pd。
- **明确不做**：Store 上架、推送、macOS 桌面打磨、Android/Windows、现有 Web/e-ink 改版；这些不影响 MVP 可用时间。

## 八、开工顺序（第一周）

1. **D1–D3**：协议 v1（端点/事件/错误码/JSON Schema/fixture）+ SSE 语义（`Last-Event-ID`、`seq`、ring buffer、snapshot）；确认反向隧道 nginx 配置方案。
2. **D3–D5**：`/api/v1` 骨架 + 配对 + 会话列表 + 消息分页 + `/events` 最小流 + 契约测试。
3. **D1–D5**：Swift 工程骨架 + `PiKit` API/SSE 客户端（mock）+ Design System；CI 出第一个可安装包（空壳）。
4. **W2 末**：真机跑通「配对 → 列出会话 → 打开会话 → SSE 实时消息」最小闭环；之后按 MVP 清单逐项叠加，每项带 fixture/测试 + 真机验收。

## 九、并行 coding agent（workflow + worktree）模式重估

> 第六、七节是“2 人串行 + 20–30% agent 提效”的保守基线，仍适用于没有成熟 web 参照、没有并行 agent 编排的情况。实际已有完整 Web 移动端实现 + viewer 回归契约（当时基线 390 条，现以 `npm run test:viewer` 输出为准）+ 工作台并行开发，工期应按下表重估。

### 为什么可以显著缩短
- **行为参照已存在**：当前 Web 移动端已把所有交互/边界（忙时入队、ask 多问卷、批准/拒绝、5s 档时长、图片压缩与 `/img`、SSE/轮询语义、只读权限等）跑通；原生端不需要重新定义需求，只需按黄金参照对齐，省掉需求澄清与设计返工。
- **测试可转契约**：现有 `test_render.py` / `test_http.py` / `test_regression.py`（当时 390 条，当前 viewer 417 条）可直接翻译成 API fixture 与 contract tests；后端 Python 的解析/渲染/判定逻辑可复用重构成结构化 API，而不是从零写。
- **任务可切成独立 worktree**：新增文件为主（`viewer/api/*.py`、`extensions/api-*`、`PiKit/*`、各 SwiftUI feature 模块），避免多人改同一文件；每个 agent 负责一个清晰边界的模块 + 自带测试。
- **并行波次**：契约冻结后，后端、桥接、客户端 core、UI 各线并行；集成与真机验证由人把关。

### 并行工作流划分（减少合并冲突）
| 轨道 | 负责内容 | 目录/文件边界 |
|---|---|---|
| T0 人（契约 owner + 集成/审查/真机 QA） | 协议冻结、安全审查、merge/集成、TestFlight、真机体验验收、VPS 变更 | `protocol/*.json`、合并提交、发布 |
| T1 后端核心 | 配对/token/caps、projects/sessions、结构化消息分页、图片上传/媒体、契约测试 | `viewer/api/auth.py` `sessions.py` `messages.py` `media.py` |
| T2 后端实时 | SSE/seq/ring buffer/snapshot、动作 API、queue、ask/history/suggest、桥接 runtime 扩展 | `viewer/api/events.py` `actions.py`、`extensions/eink-bridge-api.*` |
| T3 客户端 Core | `PiKit`：REST/SSE、游标重连、Keychain/配对、SQLite 缓存、模型/reducer、设计系统、Markdown/代码组件 | `Packages/PiKit/**` |
| T4 客户端 UI-A | 首页/项目/会话、虚拟列表、消息/工具/图片 cell、状态/activity | `Apps/.../Features/Home|Transcript` |
| T5 客户端 UI-B | 输入区（IME/键盘/旋转）、图片选择压缩、斜杠/历史、动作/审批/ask、队列基础、设置 | `Apps/.../Features/Composer|Actions|Settings` |
| T6 测试/工程 | fixture 翻译、mock SSE server、CI、UI smoke、契约回归 | `protocol/fixtures`、CI、tests |
| T7 推送/扩展（后置可并行） | APNs 服务端 + 客户端注册、通知动作、Live Activities/Widgets、macOS 壳、Sparkle | Phase 2/3 独立 worktree |

### 波次排期（1 人编排 + 4–6 个并行 agent，工作日）
| 时间 | 并行内容 | 出口标准 |
|---|---|---|
| D1–D3 | T0+T6：协议 v1/JSON Schema/fixture 冻结；拉出全部 worktree；CI 可编译空壳 | 契约冻结，所有轨道可 mock 开发 |
| D3–D8（波次 1） | T1 后端认证/会话/消息；T2 SSE/动作/桥接；T3 客户端 core；T4/T5 mock UI；T6 fixture/CI；T0 隧道 nginx 配置 | 真机跑通「配对 → 会话列表 → 打开会话 → SSE 消息」 |
| D6–D12（波次 2） | T4 transcript 虚拟列表/Markdown/工具/图片；T5 输入区/IME/图片上传/斜杠历史/审批/ask；T1/T2 联调修复 | **D10–D12 首个内测包（TestFlight 内部）** |
| D12–D18（波次 3） | 端到端联调、忙时入队、基础设置/错误态/冷启动缓存；真机 IME/键盘/滚动修复；隧道弱网/断线重连压测 | 日常主流程跑通 |
| D15–D22 | 真机连续使用反馈修复、稳定性/性能、崩溃修复、内测分发 | **MVP 可用：D18–D22（约 3–4 周，缓冲到 D25）** |
| W4–W8 | 波次 4–5：队列完整编辑、todos/bg/subagent/workflow 卡片、只读/unlock/resume、推送、Live Activities/Widgets、Share、macOS 桌面、Sparkle、无障碍 | 功能全量对齐 + macOS 桌面可用 |
| W9–W10 | 真机矩阵、无障碍/安全审查、商店素材、TestFlight 外测、App Store 提交（+审核等待） | **完整可上架：Day 45–60（约 9–12 周）** |

### 重估结论
| 里程碑 | 2 人保守基线（§六/§七） | 并行 agent 模式（本方案） |
|---|---:|---:|
| 首个内测包 | Day 30–35 | **Day 10–12** |
| MVP 可用（真机日常用） | Day 38–40（约 8 周） | **Day 18–22（约 3–4 周；缓冲 D25）** |
| 功能全量 + macOS + 原生集成 | 第 14–17 周 | **约第 5–7 周** |
| 可上架完整版 | 19–22 周 | **约 9–12 周（含审核与缓冲）** |
| 极限单人真机可用（砍图片/斜杠/历史，仅文字+流式+审批+ask+重连） | — | **Day 10–15** |

### 不能线性压缩的部分（决定下限）
1. **协议与安全设计**（D1–D3）：设备配对/token 权限/只读模型/SSE 游标语义必须先人工定稿，agent 不能替代决策。
2. **集成与契约漂移**：并行波次后需要人审 diff、跑契约测试、处理跨模块不一致；多 agent 产出量越大，review/merge 成为新的瓶颈（预留 20–30% 时间）。
3. **真机体验验证**：中文 IME/键盘/滚动/触觉/大小屏/弱网/蜂窝切换/反向隧道长连接，只能真机人测；agent 无法验证手感。
4. **签名/TestFlight/公证/商店审核**：Apple 证书/描述文件、内部/外部 Beta 审核、App Store 审核时间不可压缩。
5. **已有 Web 端兼容**：新增 API 不得破坏现有 viewer/水墨屏，现有 viewer 回归套件须全绿（`npm run test:regression`），这部分回归必须真实跑。
6. **Agent 成本与上下文**：长任务拆得越细，契约/接口说明成本越高；若接口边界不清晰会出现重复实现与合并冲突，实际可能退回 4–6 周。建议每波次结束做一次全量构建+真机冒烟再进入下一波。
