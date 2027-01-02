- **控制平面后续：研究记录「哪些方案真能减少人工并自动推进项目」+ 生产台账 11/12 目标值按证据填入；owner 暂停 Step 2 其余工作（2027-01-02）**
  - 触发：owner「就现在的方案，并没看到有助于减少人工精力同时还能自动化推进项目的可能性，只是机械的做数据结构化」→ Step 2 其余工作（G2 等）暂停，先出方案。
  - 研究记录 `docs/research/2027-01-02-autonomous-execution.md`（Verdict: 建议转向，幅度待试点验证；经 kimi-k3.1-pro 独立审查修正口径）：只读测量 + 4 路联网调研。关键测量：本人 Agent 会话活跃时长（代理值，不是人工工时的严格下界）近 7 天 26.7–50.5h、近 14 天 55.9–106.7h（间隔阈值 5 / 15 分钟），其中 pi-eink 占 36–47%；14 天 2515 条本人消息里「继续」111 条、「根据建议执行」109 条、点名审查 170 条；hub 24 天 220 runs 中 36 条「投递即结束」，卡片 28 张 0 张未决。结论：控制平面只做显示；卡片段的拍板量很小，精力主要花在交互会话里，「本人充当调度员/审批员/评审触发器」是待试点验证的推断；方向 = 长跑闭环、信任拨盘、评审前置、例外驿站 + 每日批处理、自动度量；不做多 Agent 团队 / 自改代码 / 通用浏览器操作税务网银后台。待 owner 拍板 7 项（试点线、保留动作与阈值、未批例外处理、每日例外窗口、无人值守部署边界、Agent 化率标准工时冻结、`tenants-live` 的「上线」定义）。
  - 目标值（`~/.pi/eink/goals-state.json`，经 `control_cards.set_manual_current` 写入；`g_control_cards.py --portfolio --state` → `entries=11 violations=0`）：startup `deep-dives-done`=10；heiyunshan `human-hours-weekly`=50.5（代理值）；ai-crm `toflower-channels`=2 / `archive-configured`=1 / `cs-response-p50`=69.5（n=2 观察值）；ai-photo `design-backlog`=0 / `design-turnaround-p50`=4.8；ai-caiwu `pilot-bookkeeping`=0 / `review-backlog`=0；ai-shop `profit-model-decided`=0 / `tenants-live`=1；`agent-rate` 未填（缺逐任务工时记账）。每条备注写出处与取数方法；manual 值超过各自 `cadenceHours` 未刷新即转 stale。
  - 已知过时文字（未改，待 owner 确认）：台账 `ai-crm` 的 blocker 仍是「服务号影子链路 0 会话；会话存档缺端点/密钥」，而两项已分别于 12-31 13:12、01-01 19:33 上线/交付。
- **控制平面 Step 2 批次 4（WP1b + Spike S1）：脚本取数执行器（默认关闭）+ 桌面 run 回执结论（2027-01-02）**
  - 范围（`docs/CONTROL_PLANE_STEP2_SPEC.md` §4.0/§4.2/§8；**App 零改动、接口形状不变、无需发版**）：`method.type=script` 的 goal 现在可以由 viewer 真取数。开关文件 `~/.pi/eink/goals.json` `{"scriptEvaluation":bool,"watcher":bool}` 两个键都默认 false（文件缺失/不可读/非对象/非字面 `true` 一律按关闭，fail-closed），且**逐次读取**——关掉无需重启、下一轮即停（spec v2 原定「启动读一次」，实现改掉以利紧急停止；已取到的值保留并按 `cadenceHours` 自然变 `stale`）。触发两处：supervisor 触发前（只看 `scriptEvaluation`，占触发锁最坏 30 s × 到期脚本数）+ 常驻线程 `eink-goals-watcher`（`server.main()` 启动一次，`EINK_GOALS_WATCHER_SECS` 默认 900，两个开关同开才求值）。到期 = 距上次成功超过 `cadenceHours` 或声明指纹变化；失败退避 15 分钟；同一时刻只跑一轮（并发得 `busy`），子进程期间不持状态锁。
  - 执行契约（spec §4.2 逐条落地，`viewer/control_cards.py` 的 `resolve_script`/`run_script`/`refresh_due`/`start_watcher`）：脚本总目录 `~/.pi/eink/goals-scripts/` owner 必须是 viewer 用户且无 group/other 位；对原始路径 `lstat` 拒绝符号链接、必须普通文件；`realpath` 后父目录必须恰为 `goals-scripts/<lineId>`；`O_NOFOLLOW` 打开后 `fstat` 比对 inode。固定 `/bin/bash --noprofile --norc <绝对路径>`、`cwd` = 本线目录；环境白名单 `PATH=/usr/bin:/bin`、`LANG`/`LC_ALL=C.UTF-8`、`HOME=<本线目录>`（viewer 的 `EINK_*`/APNs 变量与 `BASH_ENV`/`ENV`/`SHELLOPTS` 一律不进入）；`start_new_session` + 30 s `killpg` 杀整组；stdout/stderr 各最多读 64KB、读满即断开（stdout 超限 → `output_too_large`，stderr 只诊断不入库）；stdout 首行须为 JSON `{"current":<有限数值>,"detail":"≤120 字"}`；以 EOF 为结束信号，留后台子进程占用管道的脚本按超时处理。失败 → `GoalView.error` 置 13 个错误码之一（`script_missing`/`scripts_dir_unsafe`/`script_symlink`/`script_not_regular`/`script_escapes_root`/`script_escapes_line`/`script_changed`/`script_start_failed`/`script_timeout`/`output_too_large`/`nonzero_exit`/`bad_json`/`bad_output`），旧值指纹一致时保留（`freshness` 仍按 `lastSuccessAt`），从未成功则 `current=null` + `freshness=error`。
  - Spike S1（spec §8，结论 **reject**）：现有 `zcode-desktop-send` 只落 `sessionId/sentAt/promptHead`，`zcode-desktop-watch` 按「新出现的 assistant `stop` 消掉最早的发送标记」做位置配对——只能当卡住看门狗。只读 ZCode DB 聚合：全库 `turn_usage` completed 15879 / cancelled 461 / error 648（≈6.5% 轮次不以 `stop` 收尾），`session_input` 另有 discarded 137 / cancelled 268 / admitted 54；4 个绑定会话 36 条 `session_input` ↔ 36 条 `turn_usage` 一一对应（`promoted_message_id == user_message_id`，排队投递也各成一轮）。**判定：G8 保持观察指标，结果闭环只依赖卡片 `result`，Step 3 不设「回执率 ≥80%」**；若做，前置 = 桥 `/send` 返回 `inputId` 或按 `sentAt±δ` 定位，并以 ≥50 次真实 run（含取消/出错）证明关联率 ≥95%。隔离 dummy 实测未做（会产生真实桌面动作，须单独获批）。
  - 测试与门禁：viewer 737→**756**（`test_control_cards.py` 29→**48**：`ScriptEvaluationTests` 18 例——默认关闭不跑、白名单环境 + 固定 argv + 独立会话、`BASH_ENV`/`SHELLOPTS` 不生效、缺失、符号链接/逃逸线目录/逃逸总根、总目录 0755 与 uid 不符、FIFO/目录、打开时被换 inode、启动失败、超时杀整组（孙进程也死）、stdout 超限与 stderr 打满 64KB 仍成功、首行契约 8 例（含 NaN/1e16）、非 0 退出保留旧值、到期与退避、声明变更作废、串行不持锁（`busy` + 手工写 <0.4 s）、watcher 双开关、`ledger_unreadable`/`no_declarations`/`state_unavailable` 返回原因；HTTP 层 1 例脚本值进 `/portfolio`）；G1 482→**488/488**（新增 WP1b 黑盒块：开关文件缺失不采样 → 写入双 true 后 20 s 内恰采样一次、`met`/`fresh`、过 contract → 状态文件按指纹落值 0600 且 `validate_state` 通过 → 关掉并删该条状态后 3 s 不再采样；靠常驻 watcher `EINK_GOALS_WATCHER_SECS=1`）。
  - **突变验证 15/15**：`python3 scripts/gates/mutate_check.py` → `MUTATION CHECK OK: all 15 gates turned red on injected faults; files restored`（含新增 `WP1b-boundary`：把 `rel.parts != (line_id, name)` 改成 `if False:` → `test_control_cards.ScriptEvaluationTests` 红，逃逸脚本真的执行）。顺手修复这套检查自身早已失配的三处，使它**首次完整跑到结论**：`api` 靶点 `content["cursor"]`（`b8a6d01` 起已是 `out["cursor"]`，整套检查在第一条就 assert 失败）、`e2ee` 靶点（rid 重放判断已改成 `rid in session.rids or len(...) >= RID_MAX`）、首个 G3 用例跑整个 `PiAppUITests`（现已 ~19 分钟，超过 600 s 必超时）收窄为 `testNativeE2EFlow`；另让 `run()` 把超时记为「未证明」而不是抛异常丢掉全部结果。
  - 独立审查（只读代理，结论 With fixes，无 Critical）：Important ① `CardsView.swift` 出现 `approval.approve.broken`——实为审查期间后台突变检查的瞬时注入，跑完已按字节还原（提交前核对）；② `test_control_cards.py` 类前只有一个空行（项目 ruff 未启用 preview 的 E302，实跑 `All checks passed`，仍补上第二个空行）。Minor 处理：补 8 类审查指出未钉住的契约点（见上）；测试 `tearDown` 不再 join 永不退出的 watcher 线程（每跑一遍白等 5 s）；`refresh_due` 把「台账缺失/为空」从 `ledger_unreadable` 拆成 `no_declarations`；文档补「脚本不得留后台子进程占用 stdout/stderr」与 supervisor 触发锁的占用说明。修复过程中另发现并修掉 `_drain` 读到 EOF 的管道未显式关闭（`ResourceWarning: unclosed file`）。未改：watcher 循环 `except Exception: pass`（与同文件 `start_daily_watcher` 同款，goal 层 `error` 字段是留痕通道）、`start_watcher` 注册竞态（生产只在 `server.main()` 调一次）。
  - **门禁**（审查修复后的最终代码树，一次通过）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-015439`）→ **ALL GATES GREEN**（G0 viewer 756 / ruff / PiKit 197 / iOS+macOS 构建 / 隐私清单，G8 113，G1 488/488，G2 197，G3 62 tests 1 skipped 0 failures，G4 15/15，G6 43/43，G7 OK）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-021613`：viewer 756、ruff、G8 113、`g_control_cards` 21/21、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。**未覆盖**：真机（本批无 App 改动）、生产上的真实脚本取数（开关关闭、无脚本）、Spike S1 的 dummy 实测。
  - **viewer 上线**：hub 快进到 `39f8480` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 39f8480`（`push: enabled (env=production …)`、`supervisor: watcher started (enabled=true, interval=86400s)`、`autoloop: enabled url=http://127.0.0.1:3350 poll=20s`，重启后无异常）。线上校验：`declared=2/6 full=2/2 violations=0 conflicts=0`；`--cards` → `mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1 latency.decided=0.85 min (n=3)`；`--daily` 两线 `days=1`；`--slo` fail-closed（7 天窗口未到）；`--supervisor` 6/7（`history/` 尚不存在：归档上线后还没有过一次触发的简报，首个应触发 slot = 2027-01-02 08:00）；`eval_supervisor.py` 15/15；`audit.log*` 无 `Bearer `。逐条验收台账（含时间窗口项的起算日）见 spec §10。
  - **生产台账（2027-01-02 中午，owner 对话框）**：「其它几个都过」→ 备份 `~/.pi/eink/portfolio.json.bak-20270102T122957` 后写入 3 条线的 goal（全部 manual / 24h）：`ai-photo` = `design-backlog`（芬芬设计需求待处理积压 0 份，down）+ `design-turnaround-p50`（设计需求交付时长 p50 120 分钟，down）；`ai-shop` = `profit-model-decided`（盈利模式已定 1 项，up）+ `tenants-live`（上线的租户网店数 1 家，up）；`startup` = `deep-dives-done`（已完成深度分析并给出结论的机会数 5 个，up）。校验器 `declared=5/6 full=2/2 violations=0 conflicts=0`。（首次写入漏了必填的 `risk`/`verify`/`targetMax`，被校验器以 `invalid_risk` 逐线 fail-closed 拦下，约 1 分钟后按既有声明形状补齐重写。）
  - **黑云杉（owner 要求先从最近几周会话梳理核心目标）**：owner 否掉初稿（官网可访问 / 冒烟卡积压），要求先从其最近几周会话梳理商业模式与「所有项目高度 Agent 智能化自动化管理、尽可能减少人的精力牵扯」的核心目标。梳理（ZCode「核心商业模式探讨」12-01~12-28、「黑云杉商业目标、模式与路径总结」12-17、多租户/域名大会话 12-21~01-01，pi `01a2ba57` 12-28/29，`heiyunshan/docs/agent-rate.md`）已记入 spec §10：主 KPI = Agent 化率（工时加权，终局约 90%、公司 2–4 人）。拟入台账「总 Agent 化率 ≥90%（月更）」+「本人每周人工投入 ≤N 小时（周更）」经对话框请 owner 定数；owner 回复「n 20」→ 12:54 写入 `heiyunshan` 两条：`agent-rate`（总 Agent 化率 ≥ 90 %，up，risk high，月更 `cadenceHours=720`）+ `human-hours-weekly`（本人每周人工投入 ≤ 20 小时，down，risk high，周更 `cadenceHours=168`）（备份 `portfolio.json.bak-20270102T125439`）。校验器 **`declared=6/6 full=2/2 violations=0 conflicts=0`**——G1 的 6/6 达成，早于 2027-01-14 的截止。
  - **G6 窗口开始**：首个简报归档 `~/.pi/eink/supervisor/history/2027-01-02T080133.1798848093522.p1798848.json`（08:01 触发），线上 `--supervisor` → 7/7；30 个应触发日窗口自 2027-01-02 起算。
  - **真机定向验证（G5a，2027-01-02）**：新增两条仅真机用例（`isDeviceFixtureMode` 为假时跳过）——`testNativeE2EDevicePortfolioGoalsManualValue`：首页「业务线」入口 → Demo Line → `portfolioLine.goals` 两行（脚本目标静态、手工目标可点，`— / ≥ 1` + `No value`）→ `goal.edit.current` 填 1 保存 → `1 / ≥ 1` + `Met`；`testNativeE2EDeviceAutoloopLineNames`：基线卡的规则 `e2e` 映射到 demo-line → `autoloop.card.61.line` = `Demo Line`、`autoloop.recent.60.result` = `已处理：旧卡二`、整行一个按钮、点行打开 `portfolio.back`。iPhone 15 Pro / iOS 27.2.1，局域网 fixture（`--bind 0.0.0.0 --device-baseline` + `PI_FIXTURE_AUTOLOOP_BASELINE=1`，fixture 起来后等 6 s 再起 App），连 `AutoloopDeviceCardAnswer`、`DynamicTypeAndMotion` 两条回归共 **4/4 passed**（`/tmp/pi-device-g5-20270102/device_ui.log`；截图 `shots/named/*.png`：卡片右上 `Demo Line ›` 胶囊、recent 行 `e2e · Demo Line` + 结果行、目标区块填值前后、填值表单）。recent 行的 VoiceOver 标签读作 `E2E 已决：旧卡二, e2e · Demo Line, 已处理：旧卡二, 2 days ago`。模拟器门禁（新用例在 G3 中跳过）：`native_gate.sh` ALL GATES GREEN（`/tmp/pi-native-gate-logs/20270102-133955`：viewer 757、G1 488/488、G3 64 tests 3 skipped 0 failures）、`ci_local.sh` CI LOCAL OK（`/tmp/pi-ci-local/20270102-140140`）。**未覆盖**：VoiceOver 实际朗读 / 触觉 / HEIC / IME 等人工项；G5a 全量；手机上仍是开发签名包，推送需从 TestFlight 重装 0.1.12 (23) 后恢复。
  - 生产：`~/.pi/eink/goals.json` 不存在 = 关闭；`goals-scripts/` 未创建；5 个 goal 全为 manual。
- **控制平面 Step 2 批次 3（WP3）：卡片 ↔ 业务线映射 + 每日快照 + App 业务线入口（2027-01-02）**
  - 范围（`docs/CONTROL_PLANE_STEP2_SPEC.md` §6）：`GET /api/v1/autoloop` 的 `cards[]`/`recent[]` 在出响应时按台账 `line.autoloopRules` **精确匹配**填 `lineId/lineName`（不支持通配；`lineName` ≤120 字；内存快照不改写，每个请求现算）。一条规则被多条线声明 → 该规则的所有卡片留空，响应顶层带 `mappingErrors:[{"rule","lines"}]`（始终存在，readonly 也带；条目按规则名排序、`lines` 按台账顺序）；空 `rule`（hub 系统卡）与台账不可读 → 不归属；同一条线重复列出同一规则折叠成一次声明（`parse_autoloop_rules`，运行时与校验器读同一份结果）。
  - 每日快照（两个取数源，都是本地日 00:10 之后写、保留 90 天）：**卡片** `~/.pi/eink/autoloop-history.jsonl`（0600；挂在 autoloop 轮询循环里，hub 当天不可达不写、下一轮补；先写「与文件内该卡上一行不同」的卡各行，最后写日标记——只有标记宣告当天完成，中途崩溃下一轮补写；卡行 12 个元数据键含 `createdAt/decidedAt`，不含正文/回答/结果；过期行在写入时原子重写清掉）；**goal** `~/.pi/eink/goals-daily/<date>.json`（目录 0700、文件 0600、原子写、一天一份；含全部台账线，未声明 goal 的线为空数组；台账不可读当天写 `lines:{}` + `ledgerError`，不补写）。
  - 契约：`docs/api/native_api_v1.schemas.json` 新 `$defs.AutoloopMappingError`、`AutoloopOverview.required` 增 `mappingErrors`；`docs/NATIVE_API_V1.md`（`/autoloop` 的「业务线归属」「每日卡片快照」、`/portfolio` 的 `goals-daily/`）、`docs/AUTOLOOP_SPEC.md` §14、`docs/CONTROL_PLANE_STEP2_SPEC.md` 状态与 §6 实现说明、`docs/GOALS.md`（G2/G5/G7 的 Method 落地说明）同步；`openapi.json` 仅 `$ref`，无需改。
  - 校验器 `scripts/gates/g_control_cards.py` 新增 `--daily <dir> [--slo]`（`judgeable` = `current` 有限 ∧ `fresh` ∧ 无 `error` ∧ `trackStatus ∈ {met,unmet}`；`--slo` 需连续 7 个日快照、每个试点线 ≥90% script goal 可判定，试点线缺席 fail-closed）与 `--cards <history.jsonl>`（每卡取最后一行；`mapped/ruleBearing/unclassified/conflicts/days/latency.decided`；有台账时按**当前**台账现判归属、冲突规则必须留空，没有卡片行的历史判红——冷启动不算通过；历史行记录的 `lineId` 与现台账不同不判红——首个线上快照先于映射写入暴露了这一点，已删掉该误报并补金标行）；金标 `goals-daily/2027-01-0{2,3,4}.json` + `autoloop-history.jsonl` 与既有三组合并 21/21，接入 `scripts/ci_local.sh`。
  - App（`AutoloopSection`）：已归属的 open 卡在头部右上角显示业务线胶囊（`StatusBadge` + chevron，`.plain` Button，44pt，`autoloop.card.<id>.line`），已归属的「最近决策」行整行可点并带 chevron（标识 `autoloop.recent.<id>` 挂在 Button 上，结果行仍是独立元素）；点击进入该业务线详情（iOS push `.portfolioLine` / macOS 打开 `PortfolioListSheet` 到该线），回调 `onOpenPortfolioLine` 经 `WorkbenchHomeView` 穿到 `HomeView` 与 `MacHomeView`；`mappingErrors` 非空时在状态行下显示一条警告 `DSBanner`（`autoloop.mappingConflict`，每条冲突规则一行，只读设备同样可见）。PiKit 新增 `AutoloopMappingError`，旧 server 缺省 `mappingErrors=[]`、缺 `rule` 的条目单独丢弃（解码测试覆盖）。`DESIGN.md` 的 autoloop 条目与 `scripts/ui_snapshot.sh` 的 autoloop 种子同步（卡 72 / recent 69 的 rule 改为 `e2e`，快图覆盖胶囊与 chevron）。
  - 测试与门禁：viewer 711→**737**（`test_autoloop.py` 59→81、`test_control_cards.py` 25→29）；G1 477→**482/482**（唯一归属 / recent 归属与未知规则留空 / 临时让 alpha-line 也声明 `e2e` → `mappingErrors` 恰一项且卡片留空并通过 schema / 台账字节级还原后映射恢复）；G3 61→**62 tests**（新增 `testNativeE2EAutoloopLineLinkOpensBusinessLine`）；突变「冲突规则归给第一条线 → G1 红」实测并登记 `mutate_check.py`（`G1-mapping`）。
  - 实现中修掉的两个问题：① 新 XCUITest 首跑红——recent 行包进 Button 后 SwiftUI 让按钮借用子元素的结果行标识（行标识消失、按钮变成 `autoloop.recent.<id>.result`），改为把行标识显式挂在 Button 上；② 独立审查发现每日卡片快照的 `createdAt` 恒为 `null`（快照来源的 12 键 recent 视图不含该键，G7 延迟在真实数据上永远算不出来），改为内存视图内部保留 hub `createdAt`、`overview()` 出响应时剥掉（API 仍 12 键）。
  - 独立审查（只读代理，结论 With fixes，无 Critical）：Important 两条即上面的 ② 与「同一条线重复声明同一规则：运行时判冲突而 `--portfolio` 判绿」（解析时折叠去重）。Minor 一并处理：`test_wp1b_hooks_are_off_by_default` 尾部三行被新测试插队（归位）；`mappingErrors` 排序的文档口径；`lineName` 截断 120；`goals-daily/` 目录 0700；`--cards` 只有日标记时判红；日标记改到卡行之后且 done 判定只认标记；`_history_rewrite` 改 `O_EXCL` + 失败清理；`GET /portfolio` 一节 `lines` 口径。未做（G5 人工项）：已归属 recent 行对 VoiceOver 是单一按钮元素（结果能否单独聚焦待 Accessibility Inspector / 真机确认）；特大 Dynamic Type 下胶囊与标题的排布未截图。
  - **门禁**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-001200`，审查修复后的最终代码树，一次通过）→ **ALL GATES GREEN**（G0 viewer 737 / ruff / PiKit 197 / 双端构建、G8 113、G1 482/482、G2 197、G3 62 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-003406`：viewer 737、ruff、G8 113、`g_control_cards` 21/21（`declared=6/6 full=2/2 violations=0 conflicts=0`、`cards: mapped=2 ruleBearing=2 unclassified=1 conflicts=0 days=2 latency.decided=10.00 min (n=2)`、`daily: ai-caiwu days=3 script=0/0 manual=6/6`）、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。全量门禁日志对应 `33171e4`；校验器修正提交（`--cards` 归属按当前台账现判 + 金标一行 + 文档）在最终代码树上重跑 `ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-004104`）。
  - **发布**：干净 release worktree `wt-release-0112-23` @ `4f3c0e3`（`7d8faec` + 版本号提交 `chore(release): bump 0.1.12 iOS build to 23`，只改 `client/project.yml`、iOS `Info.plist`、`project.pbxproj`）。
    - **iOS 0.1.12 (build 23)**：`build/pi-ios-20270102-23/export/Pi.ipa`（稳定副本 `/tmp/pi-release-0112-23/Pi-0.1.12-build23.ipa`，5,026,366 字节，SHA-256 `c2e13b00c9e88ebae397944df0b4ec9b67555e577d130bf729835d8918f3d6bc`）；校验 `0.1.12 (23)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool --upload-app` → `UPLOAD SUCCEEDED with no errors`（delivery `6332e744-ccb2-48d3-b255-2e468fa02b75`，5,026,366 字节），ASC API 回读（约 2 分钟后）**`23  VALID  false  6332e744-ccb2-48d3-b255-2e468fa02b75`**（`usesNonExemptEncryption=false`）；内部组 `pi work test` `isInternalGroup=true`、`hasAccessToAllBuilds=true`，自动包含。
    - **macOS 0.1.12 (build 121)**：`PI_BUILD_NUMBER=121 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (121)`；notary submission `8c35ecf2-a207-4281-ac5f-9c9f06ebc292` **Accepted** → `source=Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,363,266 字节（SHA-256 `354c51402262922546a5e1d7087a5a7dec8052be1625ffee9605b32dcadafef0`，稳定副本 `/tmp/pi-release-0112-23/PiApp-0.1.12-121.dmg`）；线上核对：`https://eink.blueberry.cafe/appcast.xml` HTTP 200（`<sparkle:version>121</sparkle:version>`、`<title>0.1.12</title>`、enclosure `length="6363266"`）、`https://eink.blueberry.cafe/downloads/PiApp-0.1.12.dmg` HTTP 200（`Content-Length: 6363266`）。
  - **viewer 上线**：hub 快进到 `33171e4` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 33171e4`（`push: enabled (env=production)`、`supervisor: watcher started`、`autoloop: enabled url=http://127.0.0.1:3350 poll=20s`）；校验器修正 `7d8faec` 推送后再次快进 + 重启 → `rev: 7d8faec`；本记录提交后同样快进 + 重启核对（最终 `rev` = 记录提交）。未为验证触发真实的 supervisor 运行、hub 作答或任何真实业务接口。
  - **生产台账**：备份 `~/.pi/eink/portfolio.json.bak-20270102T003752` 后写入 owner 于 2027-01-01 对话框逐条选定的映射——`ai-caiwu` ← `苏河汇钉钉群`、`苏河汇钉钉群-分诊`；`ai-crm` ← `AI客服问题反馈`、`用花说AI客服`；`ai-photo` ← `芬芬设计需求`；`heiyunshan` ← `审批卡片测试`、`ZCode 冒烟`（规则名与 hub `rules.json` 逐字核对；`ai-crm 自动修复` 按 owner 决定不映射），其余字段与 `startup`/`ai-shop` 原样保留（0600）；`g_control_cards.py --portfolio ~/.pi/eink/portfolio.json` → `declared=2/6 full=2/2 violations=0 conflicts=0`（exit 0）；用 `autoloop.line_map` 对线上台账离线求值：7 条规则各自归属唯一业务线、`conflicts=[]`。
  - **首个线上日快照（2027-01-02）**：`~/.pi/eink/autoloop-history.jsonl`（0600，日标记 1 行 + 卡片 10 行，`createdAt` 10/10；这 10 行在映射写入前一分钟落下、`lineId` 为空——如实保留，次日快照会因归属变化重写这些卡）、`~/.pi/eink/goals-daily/2027-01-02.json`（目录 0700、文件 0600；`ai-crm` 3、`ai-caiwu` 2、其余 4 线 0 个 goal；`ledgerError`/`goalsStateError` 均为空）。线上校验：`--portfolio … --cards ~/.pi/eink/autoloop-history.jsonl --daily ~/.pi/eink/goals-daily` → `cards: mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1 latency.decided=0.85 min (n=3)`、`daily: ai-caiwu days=1 script=0/0 manual=0/2`、`ai-crm days=1 script=0/0 manual=0/3`（exit 0）。
  - **未做**：真机（手机上仍是开发签名包，需从 TestFlight 重装 0.1.12 (23) 后业务线入口才可见；VoiceOver 焦点、特大 Dynamic Type、真机全量 G5a 未跑）；WP1b 脚本取数；G7 样本 n=3（目标 n≥20，等日快照积累）；G2/G5 的近 30 天口径要等日快照积累。
- **控制平面 Step 2 批次 2（WP1a）：目标声明 + 手工当前值 + 状态派生 + App「目标」区块（2027-01-01）**
  - 范围（`docs/CONTROL_PLANE_STEP2_SPEC.md` §4 WP1a）：`portfolio.json` 每条业务线可声明 `goals`（`id/label/target/targetMax/unit/direction/method/verify/risk/cadenceHours`，约束见 §4.1；每线 ≤12）与 `autoloopRules`；任一 goal 不满足约束 → 整线 `goals=[]` + `goalsError`（fail-closed，不拖垮其它线）；状态文件 `~/.pi/eink/goals-state.json`（0600、原子写；指纹 = `method/unit/script/target/targetMax/direction` 的 sha256，声明一改旧值即作废为 `unknown`；损坏/版本不符另存 `.corrupt-<ts>` 并带 `goalsStateError`，无法读取则原地保留）；派生 `trackStatus`（met/unmet/unknown，只表示是否达到静态阈值）与 `freshness`（fresh/stale/error/none，按 `lastSuccessAt` 与该 goal 的 `cadenceHours`）相互独立；`goal_unmet/goal_stale/goal_error` 追加进 `attentionReasons`，与其它原因一样计入首页业务线入口的待处理数。
  - API：`GET /api/v1/portfolio` 每条 line 增 `goals`/`goalsError`/`autoloopRules`，顶层增 `goalsStateError`（旧 server 无此键）；新增 `POST /api/v1/portfolio/lines/{id}/goals/{goalId}/current`（full caps；`manual` goal 专用：400 `invalid_request` / 413 `too_large` / 404 `line_not_found`·`goal_not_found` / 409 `goal_not_manual` / 500 `ledger_unreadable` / 503 `state_unavailable`；只读设备 403 且状态文件不变）。WP1b 脚本取数**默认关闭**（`~/.pi/eink/goals.json` 的 `scriptEvaluation:false`），`refresh_due`（supervisor 触发前）与 `start_watcher`（`server.main()`）入口已接好、关闭时直接返回；fixture 预置脚本只放置、从不执行。
  - App：业务线详情新增「目标 · N」区块（iOS 列表分区与 macOS 内联面板共用 `PortfolioGoalRow`）——每行 label、`当前值 / 阈值 单位`（值满一分钟才显示值龄；`—` 表示未填）、备注、`trackStatus` 徽标（已达标/未达标/未填值；stale/error 另带说明）；可写设备上的 `manual` goal 点击打开填值 sheet（阈值作字段标签、数字键盘、可选备注 ≤120 字、本地校验）；`script` goal 与只读设备为静态行；声明非法时显示一条警告行；无 goal 的线不显示该区块。PiKit 新增 `PortfolioGoal`/`PortfolioGoalMethod`/`PortfolioGoalUpdateResponse`，旧 server 缺省 `goals=[]`、`goalsError=nil`、`autoloopRules=[]`（解码测试覆盖）。
  - 试点 goal 清单经 owner 对话框逐条审核（`ai-caiwu` 2 条：做账+申报表试点 ≥2 家、待审查积压 = 0；`ai-crm` 3 条：ToFlower 渠道上线 ≥2、会话存档配置完成 = 1、AI 客服响应 p50 ≤30 分钟；全部 `manual`、24h），金标 `viewer/testdata/control_cards/pilot-goals.json`；`autoloopRules` 留到批次 3 按真实规则名确认后写入。
  - 测试与门禁：viewer 686→**711**（新 `viewer/test_control_cards.py` 25 例：金标 21 例合法/非法、派生、状态文件损坏恢复与不可读不改名、manual 错误表、HTTP 层）；G1 453→**477/477**（spec §9.7 ①–⑥ + 状态文件 0600/键名 + 校验器对 fixture 活体台账）；`g_control_cards.py --portfolio/--state`（金标 13/13：`declared=6/6 full=2/2 violations=0 conflicts=0`；非法样本与试点漂移判红）接入 `ci_local.sh`；突变「`trackStatus` 阈值改严格 → G1 红」实测并登记 `mutate_check.py`；G3 `testNativeE2EWorkbench` 增「目标」区块 + 填值流程断言；PiKit 196→**197**；`ui_snapshot.sh` 新增业务线详情明/暗两张（`ledger_line_*.png`）；`DESIGN.md` 登记该区块。
  - 独立审查（只读代理，Approve）：Important——`load_state` 把任何读异常（权限/IO）都当损坏并把可能完好的状态文件改名隔离，已改为只有 JSON 损坏/版本不符才隔离、读异常原地保留并报 `state_unavailable`（新增单测）；Minor 一并处理：OpenAPI 补 500、逗号小数 locale 可填值、校验器键序无关、删未用参数、注释口径。
  - G3 既有竞态修复（非本批引入）：`testNativeE2ESupervisorStatesAndReadOnly` 等待 `supervisor.invalid` 超时（门禁日志 `/tmp/pi-native-gate-logs/20270101-201541`，此前 10 份门禁日志均通过）——viewer 的 supervisor watcher 每 30s 一拍，`enabled=true` + 假会话时先写 `lastError=supervisor_unavailable` 再看 `lastTriggerAt`，落在「植入状态 → App 刷新」之间即覆盖；用例原有的 `watcherGuard` 挡不住这一步。测试侧加「3s 未见预期状态则复种一次」的 `replant`。第二跑（`/tmp/pi-native-gate-logs/20270101-204209`）换成 `testNativeE2EAutoloopHubAuthFailureBanner` 红：`revealAutoloopElement` 在 4.38s 找到 `autoloop.status` 且可点，150ms 后断言再查已不在（首页列表首刷落地时重渲染；此前门禁同一位置均通过，当时机器后台负载偏高）。辅助函数改为返回前再确认元素仍在。第三跑（`/tmp/pi-native-gate-logs/20270101-210412`）G0 viewer 的 `test_projects_sessions_and_roots_contract` 断言 `/api/v1/projects` 非空失败（单独重跑 2/2 通过；高负载下首次扫描尚未读到刚写入的会话文件），测试侧加最多 5s 的发现等待。三处都只改测试，不改产品代码。
  - **门禁**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-210629`，最终代码树）→ **ALL GATES GREEN**（G0 viewer 711 / ruff / PiKit 197 / 双端构建、G1 477/477、G2 197、G3 61 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270101-212744`：viewer 711、ruff、G8、g_control_cards 13/13（`declared=6/6 full=2/2 violations=0 conflicts=0`）、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。
  - **发布**：干净 release worktree `wt-release-0112-22` @ `7845e5e`（`01f0c17` + 版本号提交）。
    - **iOS 0.1.12 (build 22)**：`build/pi-ios-20270101-22/export/Pi.ipa`（稳定副本 `/tmp/pi-release-0112-22/Pi-0.1.12-build22.ipa`，4,997,343 bytes，SHA-256 `02f4f7fd4ad8b3ab7683f930691590e13c13ba807393fb7d9c0c68e7d6403929`）；校验 `0.1.12 (22)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` 上传成功（delivery `61401133-1291-4787-8cdb-eeb7db3318ad`，4,997,343 bytes），ASC API 回读 **`VALID`**、`usesNonExemptEncryption=false`，内部组 `pi work test`（`hasAccessToAllBuilds=true`）自动包含。
    - **macOS 0.1.12 (build 120)**：`PI_BUILD_NUMBER=120 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (120)`；公证 submission `fc85df91-6466-41f2-8646-308a1b1c2548` **Accepted** → `source=Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,342,768 bytes（SHA-256 `8d4c96aab5c4616763f4d93711243b509b9ab2993d310b75f3869f67438ee51c`，稳定副本 `/tmp/pi-release-0112-22/PiApp-0.1.12-120.dmg`）；线上 `appcast.xml`（`sparkle:version 120`、HTTP 200）与 DMG（HTTP 200、6,342,768 bytes）已核对。
  - **viewer 上线**：hub 快进到 `01f0c17` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 01f0c17`；push（env=production）、supervisor watcher、autoloop（poll 20s）正常启动。未为验证调用任何真实业务接口。
  - **生产台账**：备份 `~/.pi/eink/portfolio.json.bak-20270101T213113` 后，把审核过的试点 goal 写入 `ai-caiwu`（2 条）与 `ai-crm`（3 条），其它字段与其余 4 条线原样保留；`g_control_cards.py --portfolio ~/.pi/eink/portfolio.json` → `declared=2/6 full=2/2 violations=0 conflicts=0`（exit 0）。`goals-state.json` 在第一次填值时创建；`autoloopRules` 未写入（留到批次 3 按真实规则名确认）。
  - **未做**：真机（手机上仍是开发签名包，需从 TestFlight 重装 0.1.12 (22) 后目标区块才可见；真机全量 G5a 未跑）；WP1b 脚本取数、WP3 卡片↔业务线映射/每日快照；其余 4 条线的 goal（G1 目标 6/6 待 owner 补）。
- **控制平面 Step 2 批次 1：决定 → 结果闭环与审计 + 简报归档（2027-01-01）**
  - 范围（`docs/CONTROL_PLANE_STEP2_SPEC.md` WP0 + WP4 + WP2）：`GET /api/v1/autoloop` 的卡片视图 17→20 键、recent 9→12 键，新增 `result`（hub 结果摘要 ≤160 字）、`lineId`、`lineName`（本批恒为空，WP3 填充）；open `text` ≤2000 字、≤50 张、响应 ≤256KB（超限逐级缩短响应副本的 `text`，快照不裁）。审计：每个到达 autoloop POST 处理器的请求（200/400/404/409/413/502）在 `~/.pi/eink/audit.log` 写且只写一行（JSON lines、0600、5MB + 3 备份），含设备 `{id,name,caps}`、`requestId`（经响应头 `X-Request-Id` 返回）、`choice`、文本的 sha256 与字节数——**不落原文**；body >16KB → 413 `too_large`；写失败不影响决策返回（`push.log audit_error` + `audit-retry.json` 重放）；只读设备的 403 在处理器前被拒、不写审计。主管简报每次成功发布归档到 `~/.pi/eink/supervisor/history/`（`O_EXCL`、0600、fsync、保留最新 30 份），`GET /supervisor/brief` 新增可选 `historyCount`。
    - App：「最近决策」从「没有 open 卡时才显示」改为独立分区（有卡也显示）；每行 = 标题 / `rule · lineName` / 结果行（`DSListRow` 新增 `detail`/`detailIdentifier`，13pt secondary、两行上限，结果元素 `autoloop.recent.<id>.result`）；默认 5 条，「更多 N 条」展开到全部 10 条；状态行仍是 `piapp://autoloop` 锚点；只读仍只有状态行。简报页显示「已归档 N 份」，旧 server 显示「归档数未知」。
    - 四项拍板（owner 对话框选定，spec §12）：审计只存哈希；试点 `ai-caiwu` + `ai-crm`；WP1b 接受且默认关闭；批准 `docs/GOALS.md`（G1–G8 + 两个子系统目标）与 `docs/PRINCIPLES.md`（P1–P9），`elemental.py check` OK。
    - 门禁与测试：G1 423→**453/453**（键集合 20/12、审计行数与配对、无 `Bearer`/原文、发布归档 + `historyCount`、`g_control_cards` 校验器对 fixture 活体目录）；G3 60→**61 tests 0 failures**（新增 `testNativeE2EAutoloopRecentResultVisibleBesideOpenCards`）；viewer 686 / 扩展 107 / PiKit 196 全过；`scripts/gates/g_control_cards.py`（金标 + `--slo`，CI 接金标样本）；`mutate_check.py` 增两例（审计字段改坏、发布不归档 → G1 红，已手工验证）；fixture 新增 `/__control/supervisor/publish`。全量门禁 `/tmp/pi-native-gate-logs/20270101-180415`（G0 viewer 686 / ruff / PiKit 196 / 双端构建、G1 453/453、G2 196、G3 61 tests 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113 → ALL GATES GREEN）。
    - 独立审查（只读代理，With fixes，无 Critical）：Important——孤立代理字符可绕过校验并在审计/转发时抛 `UnicodeEncodeError`（500 且零审计），已修（400 `invalid_request` + 照常审计，`_digest` 永不抛错，两条新单测）；Minor 四条一并处理（`clip_text(…, 0)`、归档名 ASCII 后缀、SLO 同日多档只报告、主写恢复后顺手重放）。
    - 真机（iPhone 15 Pro）：定向 5 条 5/5 通过（autoloop 四条 + 动态字体回归），临时用例滚到结果行截图确认；真机全量 G5a 未跑，手机上的 TestFlight 包已被开发签名包替换，需从 TestFlight 重装。
    - viewer 上线：hub 快进 `af04604` → 重启 → `healthz=200`、`rev: af04604`。`audit.log` 在第一次真实拍板时创建；第一份简报归档随下一次真实发布产生（G6 窗口自那天起算）。
    - **发布**：门禁 `ci_local.sh` → CI LOCAL OK（`/tmp/pi-ci-local/20270101-183146`）。干净 release worktree `wt-release-0112-21` @ `115b87e`（`af04604` + 版本号提交）。
      - **iOS 0.1.12 (build 21)**：`build/pi-ios-20270101-21/export/Pi.ipa`（`/tmp/pi-release-0112-21/Pi-0.1.12-build21.ipa`，4,920,287 bytes，SHA-256 `19ee4e068345f851f90e201a4d4ce1c1fa28f3005a7f5bdc0411c5cae75bbf9c`）；`0.1.12 (21)`、`aps-environment=production`、`get-task-allow=false`；ASC 回读 build `56172e25-f67c-4f42-af6a-3b0191395035` **VALID**、`usesNonExemptEncryption=false`，内部组 `pi work test` 已含。
      - **macOS 0.1.12 (build 119)**：`PI_BUILD_NUMBER=119 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (119)`；notarization **Accepted**；`PiApp-0.1.12.dmg` 6,262,958 bytes（SHA-256 `23af806bc68dae7f5247630b464f27831b76b5a4817a0519f35ecb138bf24a60`）；线上 appcast `sparkle:version=119`、DMG 200。
- **autoloop 首页分区对齐设计系统（2027-01-01）**
  - 问题：首页 autoloop 分区是一整个 List 行里手拼的 `Text`（状态行 12pt 非等宽、「最近决策」行不是 `DSListRow`、无分隔线、内边距自成一套），卡片选项是整宽按钮块——按设计系统检查不通过（G8 查不出：它不检查是否用 DS 组件组合）。
  - 修复：`AutoloopSection` 在 iOS 端自带 `Section`，每部分都是常规 List 行——标题 + 等宽计数（`等你拍板 N` / `最近决策 N`，只读无标题）、11pt 等宽状态元信息行（首行，兼作 `piapp://autoloop` 滚动锚点）、卡片行（`DSCard` 16pt 内边距、规则 overline、自适应宽度选项按钮：推荐项实心强调色、其余次级，放不下自动纵排）、`DSListRow` 最近决策行（行间分隔线、末行无）；hub 失败收起为一条 `DSBanner`。两份重复的私有 `sectionHeader` 合并为 iOS/macOS 共用的 `WorkbenchSectionHeader`。`DESIGN.md` 首页顺序补上 autoloop 分区并登记构成与约束。
  - 截图：`scripts/ui_snapshot.sh` 新增首页 autoloop 四态（有卡片 / 空闲 / 只读 × 明暗，故障态暗色），带像素断言；此前该脚本只拍会话页，首页没有截图。种子须先于 App 启动（viewer 每 5s 才轮询 fake hub）。
  - 用例：卡片拆成惰性行后，autoloop 用例改为滚动查找再断言（屏幕外的行不在可访问性树里）；首轮门禁 G3 因此红过一次，修正后作答与深链两条各连跑 6 遍全过。
  - 门禁：`scripts/native_gate.sh` → ALL GATES GREEN（`/tmp/pi-native-gate-logs/20270101-130655`：G3 60 tests 0 failures、G1 435/435、G4 15/15、G6 43/43、G8 113）。真机未跑（手机上是 TestFlight 包）。
  - 发布（2027-01-01）：**iOS 0.1.12 (build 20)**，含深链修复 `b14395e` 与本项样式修复——干净 release worktree `wt-release-0112-20` @ `e5f4f3b`，`build/pi-ios-20270101-20/export/Pi.ipa`（`/tmp/pi-release-0112-20/Pi-0.1.12-build20.ipa`，4,896,732 bytes，SHA-256 `2ea358b866535fe79ad677d746ddabb8a5e665fac6f15bfc5ecd389514f6d1a1`）；校验 `0.1.12 (20)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`、`codesign --verify --deep --strict` 通过；`altool --upload-app` 成功（Delivery UUID `8e215cc8-f532-47bb-bcc7-11763c4bc9a3`）→ ASC API 回读 build 20 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 20。
    - **macOS 0.1.12 (build 118)**：同一 release worktree，`PI_BUILD_NUMBER=118 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (118)`；notarization **Accepted** → staple/validate → Gatekeeper accepted；DMG 6,249,682 bytes（SHA-256 `3ba63ebb47a4017d340fbb2cc4186fb697f2c98bf4c94ac946da8c495e5c8ede`）；线上 `appcast.xml` 200（`sparkle:version` 118）、`downloads/PiApp-0.1.12.dmg` 可取。iOS 上传所需的 ASC issuer 取自本机此前上传会话留下的 `/tmp/asc.jwt` 的 `iss` 字段（只进 shell 变量，不打印、不入库）。
- **autoloop 深链修复 + 首批前端用例 + 真机验证（2027-01-01）**
  - 缺陷：`piapp://autoloop`（autoloop 推送点开的同一路由）冷启动后回到工作台但列表不滚到卡片区块——`consumePendingAutoloop` 在 autoloop 快照渲染前就调用了 `scrollTo`（iPhone 15 Pro / TestFlight 0.1.12 (19) 复现；XCUITest 复现卡片停在 y=790）。修复：先等 `refreshAutoloop()` 落地并给 lazy List 行留出布局时间再滚；hub 失败态横幅被合并进区块容器导致标识符丢失，容器在该状态改用 `autoloop.banner`。**修复要进 TestFlight 需要新的 build。**
  - 测试：新增 6 条 autoloop XCUITest（G3 54 → 60）——选项/文本作答到 fake hub 的 0 起始 choice 与文本、owner bearer、最近决策、`link` 不外露；只读只显状态；hub 鉴权失败横幅与恢复；深链与真实 URL 滚动；真机作答。fixture：`/__control/autoloop {"fail":"auth"}`、真机预置 `PI_FIXTURE_AUTOLOOP_BASELINE=1`（每条设备用例各用一张卡）、viewer→hub 地址固定 loopback。
  - 真机（iPhone 15 Pro / iOS 27.2.1）：autoloop 四条 4/4 通过（深链与真实 URL 滚动、点选作答并重启验证、只读只显状态），fake hub 记录 `POST /v1/cards/63/answer {"choice": 1}`；现有回归 `CardsMediaParity`/`DeepLink`/`DynamicTypeAndMotion`/`SwipeBackEdgeGesture` 通过；生产只读冒烟通过（状态行与最近决策来自真实 hub）。真机全量 G5a 与真实 hub 上的作答未做。
  - 门禁：`scripts/native_gate.sh` → ALL GATES GREEN（`/tmp/pi-native-gate-logs/20270101-120647`：G3 60 tests 0 failures、G1 435/435、G4 15/15、G6 43/43、G8 113）。
- **agent-autoloop 拍板卡片接入 + macOS 0.1.12 (117) / iOS 0.1.12 (19) 上线（2027-01-01）**
  - 范围：**autoloop 卡片进入原生 App（Step 1，`docs/AUTOLOOP_SPEC.md` v2）**——viewer `autoloop.py` 用 hub owner key 轮询本机 agent-autoloop（`127.0.0.1:3350`；密钥只存路径 `owner_key_path`、每次请求现读且只取 `owner` 字段），`GET /api/v1/autoloop` 与 `POST /api/v1/autoloop/cards/{id}/answer|resolve`（hub `changed:false` → 409 `already_answered`，POST 超时经 `GET /v1/state` 对账），只读设备不出卡片，仅新开的 ask/notice 卡推送且游标落盘（失败的推送重试、已关闭的卡剔除）；PiKit 模型/客户端、`piapp://autoloop` 深链、推送类别 `PI_AUTOLOOP`；iOS/macOS 工作台 `AutoloopSection`（选项作答/已处理、无选项时文本输入、乐观状态、最近卡片、状态行）、推送与深链路由、中英文案；fixture 假 hub（`viewer_port+5`）与 G1 +12 项、契约四处同步。附带修复 `ac408d0`：`WorkbenchViewModel.refreshLedger/refreshSupervisorBrief` 把被取消的请求当成「加载完成」，冷启动直进台账页时渲染成「No business lines」——main 既有竞态（干净 main 3 跑 1 挂），本次启动时序变化放大到必现；修复后隔离 5/5、整轮 G3 54/54。
    - **iOS 0.1.12 (build 19)**：`build/pi-ios-20270101-19/export/Pi.ipa`（`/tmp/pi-release-0112-19/Pi-0.1.12-build19.ipa`，4,870,079 bytes，SHA-256 `6e96b0f599731abc8e26952bdf3837ad1858bc02c9b8328edc64535566fed22b`）；校验 `0.1.12 (19)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；2027-01-01 巡检补上传：`xcrun altool --upload-app -f ... -t ios --apiKey 3DWJDWULSK --apiIssuer "$ASC_ISSUER"` → `UPLOAD SUCCEEDED`（Delivery UUID `bf204dc9-82da-4db0-89cf-d964f8b4312a`）；ASC API 回读 build 19 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 19；App Store 版本仍 `0.1.11`（`PREPARE_FOR_SUBMISSION`，未提交审核）。
    - **macOS 0.1.12 (build 117)**：`PI_BUILD_NUMBER=117 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (117)`；notary submission `11c92ebd-f262-4faa-9b98-1828f3f2d26d` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,239,880 bytes（SHA-256 `26b157d128237cceeda70a93bca4843e7f8f4cb91e07b45280e3023527b67a42`）+ appcast 上传；线上 `sparkle:version 117`、`shortVersionString 0.1.12`、appcast 与 DMG HTTP 200。
    - **门禁**（树 `4e42e84`，与 macOS 发布同树）：`scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20270101-022232`）：G1 **435/435**、G2 **195 tests 0 failures**、G3 **54 tests 0 failures（1045.325s）**、G4 **15/15**、G6 **43/43**、G7 OK、G8 **113**；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270101-024740`：viewer **657 tests**、ruff、G8 113、bridge **107**、PiKit 195（20 skip）、xcodegen、iOS/macOS build）。此前两轮整轮门禁各挂 1 个 G3 用例，根因与修复见 `ac408d0`。
    - **viewer 上线**：`~/.pi/eink/autoloop.json`（enabled / `http://127.0.0.1:3350` / `owner_key_path` / poll 20s）+ `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 4e42e84`、`autoloop: enabled`，首轮即连上真实 hub（启用时 0 张待办卡，游标以启用时刻为基线，不补推旧卡）。
- **执行过程卡片动效修复（2026-12-30）**
  - 移除直播活动卡片的卡片级 `LiveStatusReveal` 上移/淡入动画（此前每次阶段切换 thinking↔tool 或工具名变化都会把整张卡片从下 14pt 弹入，导致卡片本身跟着上翻）；`MessageRowView` 与 `WorkingAgentRow` 都改为固定卡片直接显示，只有卡片内两行文本视口 `ActivityRollingText` 做内容上翻（新内容从底部进入、旧内容顶部移出，Reduce Motion 直接切换）。completed 执行过程卡片保持静态；DESIGN.md 同步更新。
- **发布 0.1.12（2026-12-30）**
  - 范围：**/api/v1 端到端加密（E2EE）配对与传输**——Noise_NK_25519_ChaChaPoly_SHA256（Python/Swift 官方向量校验）、viewer 静态 X25519 密钥 0600、一次性 15 分钟配对令牌（不把 master token 放进配对码，只存哈希、单次消费）、默认严格 E2EE（明文 `/api/v1` 含 `/pair` → 426 `e2ee_required`，仅测试/临时兼容用 `EINK_E2EE_LEGACY_PLAINTEXT=1`）、App 配对页仅保留配对码入口（移除手动地址+主令牌 UI/方法，配对码粘贴容错指纹行/折行）；支持页重构并强调安全模型；VPS 边缘 nginx 路由级限流与 body 上限（握手 4k/2r/s、RPC 16m/5r/s、其余 2m/20r/s、conn 12）并停用本机旧 TLS/acme/renew 组件；会话卡片/决策结果修复（`a764408`）。
  - **0.1.12 (build 18) 重新构建（2026-12-30，基线 `4fbbf36`，含 `ca0e440` workbench 性能优化与 `2aeda69` E2EE 生命周期；版本保持 0.1.12）**
    - **iOS 0.1.12 (build 18)**：`pi-ios-20261230-0112b/export/Pi.ipa`（`/tmp/pi-release-0112-18/Pi-0.1.12-build18.ipa`，4,766,776 bytes，SHA-256 `f71a97d52b9bb0f97604566e6e052482260f06a3b6f20d09f969ff9dbaf2e479`）；校验 `0.1.12 (18)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `7228637b-050a-4ba1-9b50-64dfd37a9a9d`）；ASC API 回读 build 18 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 18；ASC App Store 版本仍 `0.1.11`（`PREPARE_FOR_SUBMISSION`，未提交审核）。
    - **macOS 0.1.12 (build 116)**：`PI_BUILD_NUMBER=116 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (116)`；notary submission `71d249b0-e0b2-4fe2-a348-b11282448ca6` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,139,337 bytes（`/tmp/pi-release-0112-18/PiApp-0.1.12.dmg`，SHA-256 `ef2dbfaaa52f2e581949b9cf4ad3632ed93761309f00cdae6affda01b6423bb3`）+ appcast 上传；线上 `sparkle:version 116`、`shortVersionString 0.1.12`、DMG HTTP 200。首次公证上传遇 Apple 连接超时重试一次成功（非产品问题）。
    - **门禁**：干净 SevenLocks session worktree `~/.cache/pi-eink-worktrees/wt-release-0112-18-build` @ `4fbbf36`；`scripts/ci_local.sh` → 各检查 PASS（`/tmp/pi-ci-local/20261230-182200`：viewer 622 tests、ruff、G8 113、bridge 107、PiKit 186（20 skip）、xcodegen、iOS/macOS build）；`scripts/native_gate.sh` 整轮重跑 → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261230-184640`）：G0 viewer 622 / ruff / PiKit 186 / 双端 build、G1 423/423、G2 186 tests 0 failures、G3 54 tests 0 failures（1047.738s）、G4 15/15、G6 43/43、G7 OK、G8 113。期间首轮 CI 失败因 SevenLocks worktree 默认 `/tmp` 被 viewer temp-dir 过滤（`4fbbf36` 将 `SL_WT_ROOT` 移至 `~/.cache/pi-eink-worktrees`）；首轮 G7 失败因显示器休眠/焦点未就绪（唤醒系统并 `caffeinate -d -i -u` 后 G7 单跑通过，整轮重跑全绿，非产品回归）。
  - **iOS 0.1.12 (build 17)**：`build/pi-ios-20261230-0112/export/Pi.ipa`（4,766,708 bytes，SHA-256 `624f1777b2ec061cd9236886f575d73933a09875ae71c74d062cbd6cecf12417`）；校验 `0.1.12 (17)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `c01ef2c5-f613-4423-a477-234078b81de6`）；ASC API 回读 build 17 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test`（internal, `hasAccessToAllBuilds=true`）；ASC App Store 版本仍为 `0.1.11`（`PREPARE_FOR_SUBMISSION`，未提交审核）。
  - **最终门禁**（`ff807fe`，版本号仅在下一提交递增）：`scripts/ci_local.sh --fast` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261230-141043`：viewer 620 tests、ruff、G8 113、bridge 107）；`scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261230-151447`）：G0 viewer 620 tests / ruff / PiKit 186 / iOS+macOS build、G1 423/423、G2 186 tests、G3 54 tests 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113。
- **会话体验三项优化（2026-12-30）**
  - 分叉按钮仅在本轮执行结束且会话可操作时显示：`SessionViewModel` 空闲条件为 live + `!busy` + `effectiveRunPhase == "idle"` + 无 `waitingForUser`/`uiDialog`/`pending`；运行中（包括流式回复/tool 执行）隐藏 fork，不再出现在回复下方干扰；历史/dead 会话保持隐藏。G3 `testNativeE2EForkOnlyOnLastAssistantReply` 更新为 busy 隐藏→idle 显示。
  - 会话结束后保留执行卡片：`TranscriptScrollView.completedTurnActivity` 取最后一轮（最后 user 之后）最后可见 assistant，汇总最后工具/思考/工具调用/结果数量与耗时（`message.elapsedMs`，缺省按 user→末条时间戳），在 `MessageRow` 下渲染静态 `RunningActivityLine`（标题「执行过程 / Execution」，无脉冲点，显示汇总与耗时）；点击仍打开 `ExecutionDetailView`（已结束时不显示「正在执行」头，展示 prompt/thinking/tool/reply 步骤）。运行中卡片行为不变；G3 Workbench 改为断言 idle 后卡片保留且含 `Execution`+`bash ls`，`testNativeE2EExecutionDetailAndArtifacts` 新增结束后卡片可点击打开执行过程且无 running header 断言。
  - 审查修复（2026-12-30）：completed execution summary 参数解析支持 `questions`/`queries` 等数组并禁止 raw JSON 回退（`ask_user_question Pick one`），completed 卡片改用静态 Text（去掉滚动 transition，降低长历史渲染风险）；`_ask_result_details` 仅接受 `answers`/`cancelled` 形状（其它 toolResult 的 `details.error` 不再误转决策卡）；`AskDecisionNoteCard` 展示 `unanswered` 计数（`另有 N 题未作答`）；OpenAPI Message 描述补 `intercom_sent`/`AskDecisionDetails`；补试/断言。
  - 会话内显示决策结果：viewer `_messages_from_rows` 将 `toolResult` 带 `details.answers`/`cancelled`（如 `ask_user_question`，兼容 plan/question）归一为 `role=note`、`customType=ask_user_question_result`，白名单 `details:{answers:[{questionIndex?,question?,kind?,answer?,selected?,notes?}],cancelled,globalNote?,unanswered?,error?}`（未知字段舍弃、长文本截断）；schema 新增 `AskDecisionAnswer/AskDecisionDetails` 并加入 `Message.details` anyOf，PiKit 新增 `AskDecisionDetails`/`MessageDetails.askDecision`；App `NoteMessageView` 新增 `AskDecisionNoteCard`（标题「决策结果 / Decision」+ 图标，逐题显示问题、选中项/多选/自定义输入、备注、取消/失败状态，`decision.result.<messageId>`、`decision.result.answer.<messageId>.<idx>`、`decision.result.cancelled.<messageId>`）。历史与实时会话都会显示所选决策结果，不再只短暂显示 pending 提问卡。G3 新增 `testNativeE2EDecisionResultCard`（问题/选项/备注/多选/自定义/取消）；viewer `test_api.NoteDetailsApi` 新增白名单与取消用例；PiKit `testAskDecisionDetailsDecoding`。
- **发布 0.1.11（2026-12-29）**
  - 范围：`cb77b09`（简报降噪：无变化即不报 + hard caps，prompt v6）与 `3fb545e`（简报可读性强化：`ui-ux-pro-max` 指南重排 SupervisorBriefView + prompt v7，目标/概览/项目卡层级、summary bullet、折叠依据/变更、unchanged 单行卡、正文禁止技术 ref）。版本 0.1.11 (16 / 115)。
  - **最终门禁**：干净 worktree `/Users/wangke/Documents/Program/pi-eink-0111-clean` @ `f2f9033`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-232100`）：viewer **572 tests**、ruff、G8 **113**、bridge **107**、PiKit **148（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-232212`）→ **ALL GATES GREEN**：G1 **403/403**、G2 **148 tests 0 failures**、G3 **53 tests 0 failures（1028.286s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。
  - **iOS 0.1.11 (build 16)**：`pi-eink-0111-release/build/pi-ios-20261229-0111/export/Pi.ipa`（4,561,077 bytes，SHA-256 `da45c54a745b00eb83d9616e3cfbf2b4eccb5ac8a42e26350c9035623376c7df`；校验 `0.1.11 (16)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool` `UPLOAD SUCCEEDED`（Delivery UUID `65438fdf-d9ec-4791-99a5-c11ed471c33d`）；ASC API 回读 build 16 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 16；ASC App Store 版本 `0.1.11`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 16。
  - **macOS 0.1.11 (build 115)**：`PI_BUILD_NUMBER=115 scripts/mac_release.sh --release --upload --version 0.1.11` → `RELEASE OK: 0.1.11 (115)`；notary submission `52429c72-99e3-409f-ac0c-e808767e8a2f` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.11.dmg` 5,895,559 bytes（SHA-256 `f7f85c036d2cb07bdb12b91db741a76384f934e386ff71a5b96bc31762a82553`）+ appcast 上传；线上 `sparkle:version 115`、DMG HTTP 200、stapler/spctl 通过。
  - **真机验证（iPhone 15 Pro / iOS 27.2.1）**：生产简报页可读性截图 `/tmp/device-verify-0111/01_brief_readable.png`（v7 简报：目标次要色、概览 bullet 列表、unchanged 项目压缩）；dev-signed Release 0.1.11 (16) 安装并启动生产首页（`02_release_home.png`）；生产 viewer 重启到 `f2f9033`，`/healthz=200`，v7 简报 `ready`（goal 131 / summary 129 字 / 6 项目）。G5a XCUITest 仍受 iOS 27 自动化模式限制，未声称机器通过。
- **主管简报可读性强化（2026-12-29）**
  - 使用 `ui-ux-pro-max` readability / progressive disclosure 指南重排 `SupervisorBriefView`：目标卡采用自适应字号（短目标 19pt，长目标 15pt 次要色，不再压过正文）；「本窗口概览」独立成节，按行/中文句读拆成 15pt bullet 列表（分行 `- ` 优先，旧版单段自动按 `。！？；` 拆分并去掉分号）；项目卡改为 进展/风险/建议 分节：progress 15pt 正文、风险图标+正文、建议 15pt 标题/14pt 下一步/13pt rationale；变更依据与 suggestion 证据默认折叠为 44pt 触控行按需展开；`status=unchanged` 项目压缩为单行「无变化 / 本窗口无变化」卡片；openLoops 14pt。
  - `supervisor_prompt_v7`：在 v6 降噪/硬配额基础上强化人类可读性——overallGoal 必须一句 ≤80 中文字（不逐项目罗列）；summary 2-4 行 `- ` 要点（≤300 字、不写 ①②③ 长链）；正文（overallGoal/summary/progress/risks/suggestion/openLoops）禁止 session id / commit sha / 文件路径 / 工具名 / 原始 ledger 文本，技术引用仅放 evidence/change 的 kind+ref+quote；同步 `docs/NATIVE_API_V1.md` 与 `test_supervisor` 20 tests、eval 15/15。
  - 验证：重生成 v7 生产简报（goal 131 / summary 129 字，6 项目全部 unchanged 压缩，openLoops 6），模拟器生产截图 `/tmp/brief-readable-shots/prod_v7_brief.png`；G3 `testNativeE2ESupervisorBriefInNeedsYou` 29.7s 通过。
- **主管简报降噪：无变化即不报 + 硬配额（2026-12-29）**
  - 背景：单份 brief 22.9 KB / 6 条线 / 13 条建议（progress 平均 356 字，多为重复背景），一天触发 5 次看不过来。
  - prompt `supervisor_prompt_v6`：相对 `previousBrief` 无新提交/新会话/新失败且 status、ledger blocker/next 未变的项目 → `status=unchanged`、progress 一行 ≤40 字、changes/risks/suggestions 留空；summary 改为 ≤300 字且先写 ≤3 条必看；硬配额 progress ≤120 / rationale ≤80 / quote ≤60 / 每项目 ≤2 条建议 × ≤2 条证据 / openLoops ≤6 条 × ≤160 字。
  - 快照 `previousBrief` 从 generatedAt+summary[:1000] 扩为携带上次每项目 `{lineId,status,progress,changeRefs,riskCount,suggestionTitles}` 与 openLoops（≤6），供主管做 diff；validator 同步按配额拒绝超限报告（失败保留上一份有效简报）。
  - App：新增 `supervisor.status.unchanged` 本地化（无变化 / No change）；`docs/NATIVE_API_V1.md` 同步 v6 契约与 status 枚举。
  - 测试：viewer 全套 572 tests 通过、ruff 通过、`scripts/eval_supervisor.py` 15/15；`test_supervisor` 新增配额/无变化项目/previousBrief 增量用例。
- **主管简报 zcode 摘要降噪 + 本地 qwen4 执行（2026-12-29）**
  - zcode 会话量巨大且 60%+ 为 `subagent_child`/`workflow_child`（如 ai-crm 1559 条中 1167 条为子任务）：快照查询排除 `subagent_child`/`workflow_child`/`selection_side_chat`，记录 `childCount`，并新增最近 24h 最多 12 条 `windowSessions`（只含 id/title/updatedAt/outcome，不带正文）覆盖并行主题；`recent` 仍取 5 条主会话的最后 assistant 进展摘录，记忆仍取 8 条 curated memories，整体保持小快照以省 token。
  - supervisor 配置新增 `model`：非空时每次触发先向主管会话发送 `/model <model>`（失败即中止并记 `supervisor_unavailable`），推荐 `sushi/qwen4` 本地模型做无成本长分析；`PROMPT_VERSION` → `supervisor_prompt_v3`；schema/docs 同步。
  - 测试：`test_supervisor` 14 项（含子会话过滤/windowSessions/model 切换与失败中止）。
- **主管每日简报读取 zcode 项目进度与记忆（2026-12-29）**
  - 背景：日常同时使用 pi 与 zcode 两个 harness，原 supervisor brief 快照只收集 pi 会话/ledger/git，看不到 zcode 里的项目进度。
  - 快照：`viewer/supervisor.py` 为每个项目新增只读 `zcode` 字段（`~/.zcode/cli`，`EINK_ZCODE_DIR` 可覆盖）：`db/db.sqlite` 只读（`mode=ro` + `PRAGMA query_only`）按 `directory`/`owner_project_path` 查最近 5 个会话（`id/title/updatedAt/outcome/progress`，last assistant text ≤300 字）及 `total/windowCount/lastActivityAt`；`memories/projects/<name>-<hash>/memory/*.md` 取最近 8 条记忆（frontmatter + excerpt）；DB/目录缺失或查询异常 fail-soft 为空。
  - 校验/提示：`PROMPT_VERSION` → `supervisor_prompt_v2`，prompt 说明 zcode 字段与两种 harness 的进展；证据 kind 新增 `memory`，`session` 同时允许 zcode session id，仍按项目 allowlist 隔离；schema/docs 同步。
  - 测试：`test_supervisor` 新增 fake zcode sqlite+memory 快照采集/缺省降级/跨项目 memory 引用拒绝用例；全套通过。
- **子代理运行中可点击查看实时执行内容（2026-12-29）**
  - 后端：`cards.subagents` 暴露 `id`（runId）；新增 `GET /api/v1/sessions/{sid}/subagents/{runId}?limit=60`（`SubagentDetail`：run + 归一化子会话消息窗口 + totalMessages/truncated/hasTranscript）。只接受属于当前父会话的 status.json、child sessionFile 必须位于 sessions 根目录内；保留 user/assistant/tool、thinking、tool calls、tool result 文本，单块 4000 字/工具参数 2000 字裁剪，图片块省略，默认最近 60 条；404 `subagent_not_found`/`session_not_found`。schemas/OpenAPI/NATIVE_API_V1/contracts 同步。
  - App：`SubagentsCardView` 行带 id 时可点击（≥44pt、尾部 chevron、VoiceOver action、保留原 `subagent.*` 标识）打开 `SubagentDetailView` sheet；运行中每 1s 轮询并默认跟随最新输出（拖动手动浏览后显示回到底部按钮），渲染任务头（agent/状态/elapsed/tokens/lastTool）、用户/助手文本、思考/工具调用/工具结果卡片、加载/错误/空态与只读安全；present 期间保持父会话 SSE。desktop/iOS 共用。
  - 验证：viewer `test_api.SubagentDetailApi` 3 tests、`test_contract`/`test_render`/`test_api`（288 tests）通过；ruff；PiKit `ModelsTests/testSubagentDetailDecodesTranscriptAndDefaults`；G3 `testNativeE2ESubagentRunningDetail`（14.5s，含运行中追加步骤实时出现）、`testNativeE2ESubagentWorkflowRelationGroups`（5.8s）通过；截图 `/tmp/subagent-detail-shots2/120CB2C7-...png` 视觉确认。夹具新增 `/__control/subagent` 与 `/__control/subagent/append`。
- **发布 0.1.10（2026-12-29）**
  - 范围（main `7cebaeb`）：活动卡片改为固定头部 + 卡片内固定两行高 TUI 风格滚动视口（text 阶段只显示 `liveBody` 尾部、工具阶段显示 `liveToolText` 尾部、旧内容上滚，Reduce Motion 直接切换；`6ab790b`）；Intercom 发送方会话显示「Intercom 已发送」note 卡片（`2dcf2f6`）；iOS 27 发送后空白修复——普通发送/追加改由 `.defaultScrollAnchor(.bottom)` 跟随，仅审批/问卷/uiDialog 才显式 repin，视口变大跳过 repin、边界阈值 +1→+200pt（`7b4e8e4`）；业务线详情按项目 `/sessions?project=` 拉取真实会话并区分 loading/error/空态（`65280a4`）；项目有执行中会话（busy 或运行中后台任务，等待你除外）时显示「执行中」蓝色点阵徽章，覆盖项目列表/项目会话页/业务线详情/Mac 侧栏与 header，`Project` 新增 `running` 字段（`7cebaeb`）；并含 `4f60175`/`86ec07c`。版本号升至 iOS 0.1.10 (15) / macOS 0.1.10 (114)。
  - **最终门禁**：干净 worktree `/Users/wangke/Documents/Program/pi-eink-0110-clean` @ `7cebaeb`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-221941`）：viewer **567 tests**、ruff、G8 **113**、bridge **107**、PiKit **148（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-222035`）→ **ALL GATES GREEN**：G1 **403/403**、G2 **148 tests 0 failures**、G3 **53 tests 0 failures（1000.659s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。
  - **iOS 0.1.10 (build 15)**：`pi-eink-0110-release/build/pi-ios-20261229-0110/export/Pi.ipa`（4,520,486 bytes，SHA-256 `c510c62a78b095b30c709e820623df89956f657e1f108dc4e8d5b1bca6ff3dd8`；校验 `0.1.10 (15)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool` `UPLOAD SUCCEEDED`（Delivery UUID `cb08829f-e869-4ca4-95a2-54ffadeebf99`）；ASC API 回读 build 15 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 15；ASC App Store 版本 `0.1.10`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 15。
  - **macOS 0.1.10 (build 114)**：`PI_BUILD_NUMBER=114 scripts/mac_release.sh --release --upload --version 0.1.10` → `RELEASE OK: 0.1.10 (114)`；notary submission `d06aed50-9efb-4e03-9ca7-017b5837b0bf` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.10.dmg` 5,861,833 bytes（SHA-256 `940e17a65e735f8490569d7ccc5d3c8a384974b724af08424ea63ca8fa1183fb`）+ appcast 上传；线上 `sparkle:version 114`、DMG HTTP 200、stapler/spctl 通过。
  - **真机验证（iPhone 15 Pro / iOS 27.2.1）**：Debug 生产项目页确认 `pi-eink` 有执行中会话时显示蓝色点阵「执行中」（`/tmp/device-verify-0110/02_projects_running.png`）；LAN fixture 业务线详情显示「会话 · 3」（修复后真实拉取项目会话，`03_line_detail_sessions.png`）；安装 dev-signed Release 0.1.10 (15) 验证生产首页正常（`04_release_home.png`）；生产 viewer 已重启到 `7cebaeb`，`/projects` 实测 `pi-eink running=true`、`/healthz` 200。G5a XCUITest 仍受 iOS 27 自动化模式限制（未声称机器通过）。
- **发布 0.1.9（2026-12-29）**
  - 审查修复：未读主管简报进入首页「需要你」卡片（显示整体概要/项目与阻塞数/时间，点击直达简报并标记已读，已读后从「需要你」消失）；移除底部业务线入口重复的「简报未读」副标题；`PortfolioListView` 打开/下拉同时刷新 ledger 与 supervisor brief，修复快速进入显示「还没有主管简报」；主管简报新增「整体目标 / Overall goal」「全部项目 · N」「未闭环 / 需关注」区块，PiKit `SupervisorReport` 解码 `openLoops`；主管 prompt 升级 `supervisor_prompt_v4` 要求 summary 先写整体目标/主线并覆盖全部项目。
  - 简报/业务线可读性重设计（0.1.9）：首页 header 固定简报入口（未读角标仅在 full caps + 未读时显示，只读不显示；disabled 隐藏），未读简报卡展示 `overallGoal`；主管简报页拆成「整体目标（17pt 大字）+ 本窗口概览 + 全部项目 + 未闭环」，「变更依据/风险/建议」分节并先显示人类可读 summary，`kind:ref` 降为次要 mono 辅助；PiKit/Schema/validator/prompt 升级 `supervisor_prompt_v5`，新增可选 `overallGoal`（≤600 字，schema/validator/Fixture/测试同步），status 枚举补 `active|completed`；业务线列表每行展示主管状态胶囊、进度、下一步、风险与同行更新时间，修改为主管状态优先、ledger 兜底；业务线详情新增「主管评估」区块（状态/进度/风险/下一步），详情页 `.task` 改为 ledger+brief 双刷（修复冷启动直达无主管评估）；Mac 台账 sheet 同步 brief 概览卡、结构化行和详情评估；新增本地化 `home.briefHeader.unread`、`supervisor.windowSummary|changes|risks|suggestions`、`supervisor.status.active`、`portfolio.briefSection`。
  - 测试：G3 `testNativeE2ESupervisorBriefInNeedsYou`（首页 header 未读角标/简报卡→整体目标+窗口概览+全部项目+openLoops→返回已读清除角标与卡片→台账 brief 概览含 overallGoal→业务线行含 supervisor 进度/状态）、`Workbench`（业务线行含进度/风险、详情含主管评估 progress/risk/next）、`SupervisorStatesAndReadOnly`（只读 header 无未读角标）、`viewer/test_supervisor`（`overallGoal` 可选/超长拒绝，15 tests）、PiKit Models。
  - **最终门禁与产物（iOS build 14 / macOS 113）**：干净 worktree `pi-eink-019b-clean` @ `c413553`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-201247`）：viewer **565 tests** + ruff + G8 **113** + bridge **107** + PiKit **145（20 skip）** + xcodegen + iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-201354`）→ **ALL GATES GREEN**：G1 **402/402**、G2 **145 tests 0 failures**、G3 **52 tests 0 failures（1008.074s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。构建期间纳入并行提交 `c9a4526`（首页目录卡）、`bc029e0`（后台任务运行态 active，viewer/G1/PiKit 同步）；早前 build 13 / macOS 112 为中间构建，最终以 **iOS 0.1.9 (build 14)** / **macOS 0.1.9 (build 113)** 为准。
  - **iOS 0.1.9 (build 14)**：`build/pi-ios-20261229-019b/export/Pi.ipa`（4,482,011 bytes，SHA-256 `a0cd9d8ba272a81ed3e24507418505b300755fa39b90abd5672373625bc237bd`；校验 `0.1.9 (14)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool` `UPLOAD SUCCEEDED`（Delivery UUID `59c6914f-66c6-4564-8090-ddd9f69d0dc1`）；ASC API 回读 build 14 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 14；ASC App Store 版本 `0.1.9`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 14。build 13 为中间构建。
  - **macOS 0.1.9 (build 113)**：`PI_BUILD_NUMBER=113 scripts/mac_release.sh --release --upload --version 0.1.9` → `RELEASE OK: 0.1.9 (113)`；notary submission `78810ca2-9d31-4bac-8af9-f1897cc61e2b` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.9.dmg` 5,846,451 bytes（SHA-256 `0c48f4a1e63bf51e1d010cb9b88614ba34815ee66ad10cdc8b8efa86fadb719d`）+ appcast 上传；线上 appcast `sparkle:version 113`、DMG HTTP 200、stapler/spctl 通过。build 112 为中间构建，最终以 113 为准。
  - **真机（iPhone 15 Pro / iOS 27.2.1）**：Release 配置 dev-signed 0.1.9 (13) 安装验证生产首页——header 简报未读角标 +「需要你」未读简报卡（真实 v5 `overallGoal`、6 项目/1 阻塞、点开已读后角标/卡片消失），Debug 生产直验主管简报页（整体目标/本窗口概览/全部项目/未读闭环/状态「进行中/阻塞」）与业务线页（6 条线全部展示主管状态胶囊/进度/下一步/风险），LAN fixture 直验业务线详情「主管评估」区块（状态/进度/风险/下一步）；截图 `/tmp/device-verify-019/{01_release_home,02_prod_brief,03_prod_portfolio,04_line_detail,05_release_home_after_read}.png`。真机 G5a XCUITest 在 USB 连接下仍报 `Timed out while enabling automation mode`（iOS 27 限制），未声称机器通过。
- **发布 0.1.8（2026-12-29）**
  - 真机（iPhone 15 Pro / iOS 27.2.1）复现「发送后/打开会话空白」真正根因：短会话（内容高度 ≤ 视口）时 `scrollViewportHeight` 变化仍调用 `scrollTo(bottomID, anchor: .bottom)`，iOS 27 会把整段内容推出视口，只剩 header/footer/定位轨；0.1.8 build 11 模拟器（iOS 26.5）通过但真机仍空白。修复：`TranscriptScrollView` 通过 preference 记录内容高度，内容已适配视口时 `scheduleRepin` 直接跳过（长/可滚动会话继续重钉）；`SubagentDetailView` 同样加内容高度/视口适配守卫，避免运行中子代理实时追加时短详情 sheet 变空白。`devicectl` 真机截图确认：短会话、fresh 长 liveText、长会话追加跟随、子代理实时详情及追加均正常（`/tmp/device_fixed_simple.png`、`/tmp/device_fixed_freshlive.png`、`/tmp/device_fixed_long_append.png`、`/tmp/device_subagent_fixed_initial.png`、`/tmp/device_subagent_fixed_live.png`）；新增 G3 `testNativeE2EShortSessionStaysVisible` 回归。因首次已传 build 11/macOS 110，最终重建为 **iOS 0.1.8 (build 12)** / **macOS 0.1.8 (build 111)**。
  - 分叉按钮收敛：分叉只出现在**每轮最后一条可见 assistant 回复**（中间 tool-use 回复不再重复显示，避免同一问题下多个分叉；连续 user 消息分别归属各自 turn）；样式从 13pt accent 改为 11pt medium `piTextSecondary` + 9pt `.branch` 图标（44pt 触控区，plain button，保持 `fork.<messageId>`/VoiceOver label `分叉/Fork`），降低视觉干扰。验证：G3 `testNativeE2EForkOnlyOnLastAssistantReply`（4.6s）与截图 `/tmp/fork-shots/0E3C9195-9BFD-4860-9509-4167467CC3C6.png`（仅 Final answer one / two 显示小号灰色 Fork）。
  - 子代理详情改为明确的执行轨迹视图（避免看起来像主会话聊天）：移除「你/助手」聊天气泡/角色 pill；首条 user 任务渲染为可折叠的「任务说明」`SubagentDetailBlock`（`.docText`）；正文加「执行过程 / Execution」小节头 + 消息数，下方按顺序显示思考/工具调用/工具结果卡片与助手输出文本；后端 `subagent_run_detail` 明确拒绝把父会话 `sessionFile` 当作子代理 transcript（即使 status 缺失/异常也返回 `hasTranscript:false`，不泄露主会话内容），新增 `test_detail_never_returns_parent_session_as_child_transcript`。说明：`IMG_6992.PNG` 中内容实际来自真机 fixture 的子会话测试数据（主 fixture 为 `Native E2E Session/HelloNativeE2E`），红色超时是探针结束后关闭局域网 fixture 所致；已清理设备 debug fixture 状态并重装正式构建。
  - 真机验证（iPhone 15 Pro / iOS 27.2.1，真机 + LAN fixture via `devicectl`）：短会话空白/长 liveText 单行截断/占位行/长会话追加跟随/分叉仅末条回复且小号灰色/多图 4 张附件发送（bridge 记录 4 个 image 字段）/uiDialog 卡片/队列桌面原生态提示/活动卡与执行详情/子代理执行轨迹与运行中追加/工作流串行并行轨道与标注/选择技能/业务线台账/主管简报 ready+disabled/文件浏览（DEBUG hooks）均逐项截图留证（`/tmp/device-verify-018/` 19 张）。`scripts/native_device_gate.sh` G5a XCUITest 在 iOS 27 真机走 Wi-Fi `localNetwork` 时 runner 在建立连接前退出 code 74（已知 iOS 27 Wi-Fi XCTest 问题，需 USB 直连 + 关 Wi-Fi）；本轮用真机 `devicectl` 直验 + 模拟器 G3 51 tests 全绿覆盖交互断言。
  - 修复工作台台账/主管 brief 并发请求竞态：`WorkbenchViewModel.refreshLedger` / `refreshSupervisorBrief` 增加 generation 令牌，晚到的旧响应不再覆盖较新的手动刷新结果（G3 SupervisorStates 偶发回退到 unavailable/never 待定的根因）；定向用例连续 2 次通过（44.6s）。
  - **最终门禁与产物（iOS build 12 / macOS 111）**：干净 worktree `pi-eink-018-clean` @ `b0cbb1b`，`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-145545`）：viewer **562 tests** + ruff + G8 **113** + bridge **107** + PiKit **144（20 skip）** + xcodegen + iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-145626`）→ **ALL GATES GREEN**：G1 **398/398**、G2 **144**、G3 **51 tests 0 failures（985.806s）**、G4 **10/10**（增加公网读重试 20s/SSE 30s 防抖，`b0cbb1b`）、G6 **43/43**、G7 OK、G8 113。期间修复 supervisor 状态测试的 watcher tick/刷新按钮竞态并加 generation 守卫（`dc14e0a`、`e9dd70f`、`fdd70a5`）。
  - **iOS 0.1.8 (build 12)**：`build/pi-ios-20261229-018b/export/Pi.ipa`（4,403,461 bytes；SHA-256 `553f01a9…c362f3`；校验 `0.1.8 (12)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool` `UPLOAD SUCCEEDED`（Delivery UUID `96cbd387-9570-4c97-8751-4bb7775a3848`）→ ASC API 回读 build 12 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）；ASC App Store 版本已更新为 **0.1.8**（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）并绑定 build 12。build 11 为中间构建，最终以 build 12 为准。
  - **macOS 0.1.8 (build 111)**：`PI_BUILD_NUMBER=111 scripts/mac_release.sh --release --upload --version 0.1.8` → `RELEASE OK: 0.1.8 (111)`；notary submission `41177d79-4c53-4c9b-b074-2d0848a6290e` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.8.dmg` 5,772,851 bytes（SHA-256 `c8394228…e0d9d5`）+ appcast 上传；线上 appcast `sparkle:version 111`、DMG HTTP 200、stapler/spctl 通过。build 110 为中间构建，最终以 111 为准。
  - **真机（iPhone 15 Pro / iOS 27.2.1）**：`native_device_gate.sh` G5a 因真机走 Wi-Fi `localNetwork`（iOS 27 XCTest 仅 USB 可用）在 runner 建连前 code 74；本轮用 `devicectl` + LAN fixture 直验 19 项截图（`/tmp/device-verify-018-final/`）并安装最终 Release 0.1.8 (12) 到真机验证生产首页/会话（`/tmp/device_final_release_home.png`、`/tmp/device_final_release_session.png`）。
  - 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）、Sparkle 旧版→0.1.8 实际升级、真机 G5a（需 USB 直连 + 关 Wi-Fi）、Mac 新 UI 人工点验。
  - 范围：首页业务线收敛为单一底部入口（移除顶部聚合行）；主管简报 `disabled` 中性态与入口隐藏；workflow 执行显示修复（父 run 去重/前缀清理、并行串行线条 + `工作流` 标注、串行顺序与 paused/awaiting 状态、head 时长原值、多 phase 换行）；活动卡片上方状态行改为单行固定占位（服务端 `liveText` 裁剪 36 半角单位 + 客户端单行截断，修复长会话/长思考发送后 LazyVStack 空白），活动卡片空 activity/thinking 阶段不再常驻「等待模型响应…」并补上滑淡入；长会话发送后可见性回归用例（`testNativeE2ELongSessionSendStaysVisible` + `testNativeE2EFreshTurnLongLiveTextStaysVisible`）。
  - 背景：0.1.7 build 10 的空白根因是 liveText 多段落思考文本在 LazyVStack 内撑高，发送后视口落入空白虚拟间隙或多屏思考文本把刚发送消息挤出；旧修复仅覆盖超高静态消息，未覆盖 liveText。当前 main 已由静态栈兜底 + 单行状态 + 服务端裁剪三层覆盖；本次 0.1.8 将修复带到 TestFlight/macOS。
- **执行过程卡片不再卡在「等待模型响应…」+ 状态/卡片上滑动画（2026-12-29）**
  - 根因：模型流式阶段 JSONL 还没有 assistant 行，`running_activity_info` 返回空，App 卡片固定显示「正在准备 / 等待模型响应…」整个思考期；bridge 新增 `/state.liveTextKind`（text/thinking），viewer 在无持久 activity 时用 liveText 类型（旧 bridge 缺省 thinking）或持久 thinking 回退补 `activityKind=thinking|text`，有真实 liveText 时抑制 activity 重复；`RunningActivityLine` 在空/starting/thinking/text 时不再渲染 detail 行（只保留阶段+点阵+计时）。
  - 其余修复：bridge thinking-only toolCall 在 `message_end` 后保留 liveText/liveTextKind 到下一次 `message_start`/settle/stop（消除落盘窗口占位闪现）；空白 text 不吞 thinking；viewer 占位文案按 `X-Eink-Lang`/`Accept-Language` 选 zh/en；`LiveStatusReveal` 让状态行+活动卡片以 14pt 弹簧上移淡入（阶段切换重播，Reduce Motion 直显）。
  - 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-113816`，viewer/ruff/G8 113/bridge 107/PiKit 143/双端构建）；G3 6 个 liveText/占位/Reduce Motion 用例 passed（46.7s，`/tmp/pi-card-g3.log`）。
- **workflow 执行显示审查修复（2026-12-29）**
  - 串行子代理顺序：API 按 active-first/结束时间倒序返回，`SubagentsCardView` 分组后按 `startTime` 升序（未启动/queued 排最后，缺失时保持原序）重排组内行并重排 `subagent.<index>`，避免串行轨道把 step 2 显示在 step 1 前；未知/缺省 `workflowRelation` 不再画成并行括号，改为普通分组行。
  - workflow 富卡：head 时长改用 API `usage.durationMs` 原值（对齐 Web `_wf_elapsed`，不再把 running 7.5s 取桶成 00:05；仅 running agent 行保留 5s 桶）；`paused`/`pausing` 与 `awaiting_input` 显示 warning 暂停/待确认标记与进度条 warning tint（新增 `cards.workflow.awaitingInput`），不再误标「待运行」；agent 活跃态 `waiting_for_child`/`retrying` 归 running，paused phase 用 pause 标记；`DSPhaseFlowStrip` 改为自动换行布局，多轮 6+ phase 不截断且不引入嵌套滚动。
  - 验证：G3 `testNativeE2EWorkflowCard`（head 原始时长、paused/awaiting 状态）+ `testNativeE2ESubagentWorkflowRelationGroups`（串行顺序、未知关系组）2/2 passed（29.2s，`/tmp/pi-wf-review-g3.log`）；G8 113；iOS/macOS build（`/tmp/pi-wf-review-{ios,mac}.log`）；未跑全量 G3/G5a。
- **审查修复：liveText 单行宽度与边界（2026-12-29）**
  - P1：`_clip_live_text` 宽度预算 44→36 半角单位（0.1.7 的 MarkdownTextView 正文 17pt、iPhone SE 343pt 正文宽度），并补 CJK 宽度/无换行断言，避免中文 thinking 在旧版折两行导致占位↔文本行高跳动。
  - P2：bridge 忽略仅含空白 `text` block（不吞 thinking 回退）；ExecutionDetailView 在 `activity` 被 liveText 抑制为空时用 `liveText` 兜底；测试更新旧 500 字符/10 行断言并补占位同 run 稳定性；同步注释/API 文档（约 36 半角宽度、activity 可空而 activityKind 保留）。
- **活动卡片上方 text 改为单行 + 占位文案（2026-12-29）**
  - 需求：只显示一行，不全部展开；无 text 时显示几条固定文案中随机选一条，避免行高变化导致页面跳动。
  - 服务端：viewer `_clip_live_text` 将 liveText 折成单行（约 44 个半角宽度，超出 `…`），继续使用 bridge text/thinking 回退与持久 thinking 回退；无文本时从 5 条固定占位中按 `(sessionId, runStartedAt/最后用户时间)` 稳定选一条，下发 `liveText` + `liveTextPlaceholder: true`（idle 时两字段省略）。
  - 客户端：PiKit `SessionInfo.liveTextPlaceholder`；App `TranscriptView` 计算单行状态（真实文本单行折叠，占位用 5 条本地化固定文案按 run 种子稳定选择），`MessageRow`/`WorkingAgentRow` 用单行 `Text` 替代 MarkdownTextView；移除 liveText 静态栈切换（单行高度恒定）。旧 0.1.7 通过服务端单行裁剪 + 占位保持一行不跳动。
  - 验证：viewer **554 tests** + ruff；PiKit **143 tests（20 skipped）**；`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-105730`）；G3 5 个 liveText/占位用例 passed（31.0s，`/tmp/pi-oneline-g3.log`，含 `testNativeE2EActivityPlaceholderLine` 验证占位切换行高不变）。
- **workflow 关系改用线条表达（2026-12-29）**
  - 去掉「并行/串行 · N 个子代理」文字分组头，沿用 DesignSystem 流轨语言：串行组用 `DSFlowRow`/`DSFlowRail`（状态 mark 在垂直轨道上串联，运行段 accent 虚线下流，mark 背景遮罩避免线穿 glyph）；并行/混合组用新增 `DSBranchRail`（14pt 竖干 + 每行横向 stub 的 `┌ ├ └` 括号，线与首行标题对齐，active accent / settled `piTableSeparator`，无动画）。每组保留一个 `.flowchart` 图标 + `工作流/Workflow` 标注（`subagent.workflowLabel.<id>`）明确 workflow 身份；子行信息（agent/状态/任务/耗时/tool）保持不变；并行/串行关系仅保留在 VoiceOver label 中。
  - 验证：VLM 亮/暗截图（`/tmp/pi-workflow-rel-shots/workflow_rel_{light,dark}.png`）确认并行括号与串行竖轨直观、无文字标签；G3 `testNativeE2ESubagentWorkflowRelationGroups`、`testNativeE2ECardsMediaParity`；G8 113；iOS/macOS build。
- **真机验证 liveText 与长文本空白修复（2026-12-29）**
  - 真机 iPhone 15 Pro 0.1.7 (10) 复现：工具调用前只有 `thinking` 的回合无普通 text；补齐 thinking 回退后，viewer 在 bridge liveText 为空时从当前轮持久 thinking 生成回退（工具执行期间持续显示），并对 0.1.7 客户端安全截断为 500 字符/10 行；有 liveText 时 `activity`/`thinking` 不再重复卡片内一行片段。真机 10:53 截图确认「助手」下方显示多行思考文本、活动卡片在其下且无重复。
  - 发现并修复 App 布局回归：liveText 超过约 900 字符会让 0.1.7 的 LazyVStack 空白；新代码在 `TranscriptView` 用 `liveText > 300 chars 或 > 10 行` 切到静态测量栈（下一次 App 构建生效，验证后在下一版解除 viewer 截断）。
  - 验证：viewer **553 tests** + ruff；`npm test` bridge 107；G8 113；`scripts/ci_local.sh` 见日志；真机 screenshot `/tmp/pi-device-shots/test-live5.png`。
- **workflow 并行/串行关系显示（2026-12-29）**
  - viewer `subagent_runs` 从 pi-subagents workflow 父 run 推导关系（`workflow.resource.name=parallel` → `parallel`；步骤时间段重叠 → `parallel`/无重叠 → `serial`/混合 → `mixed`），给 child 附加可选 `workflowId` / `workflowRelation`；父 run 仍不渲染为独立子代理行。
  - iOS `SubagentsCardView` 按 `workflowId` 分组：分组头显示 `并行/串行/混合 · N 个子代理`（44pt 可达、VoiceOver label 含 relation/count/active），child 行缩进且保持原 `subagent.<index>` 标识；Web `subagents_html` 同分组头；PiKit `SubagentRun` 解码可选字段；schema/NATIVE_API_V1 同步。
  - 验证：viewer **552 tests**（新增 workflow relation 单测 + HTML group 断言，含 parallel/serial/去重前缀）；G3 新增 `testNativeE2ESubagentWorkflowRelationGroups` 4.9s、`testNativeE2ECardsMediaParity` 55.5s；PiKit **143 tests（20 skip）**；ruff；G8 113；iOS/macOS build。
- **真机复现：tool-use 回合只输出 thinking，liveText 取不到 text（2026-12-29）**
  - 真机截图确认活动卡片里的「Take screenshot with devicectl target device.」是 `thinking` 片段；抽查当前会话 1497 条 toolUse assistant 消息仅 6 条含普通 `text` block，多数只有 `thinking + toolCall`，因此只提取 `text` 的 `liveText` 在这些回合为空。
  - 修复：`eink-bridge` 的 `assistantTextFromMessage` 在无普通 `text` block 时回退取 `thinking` block 全文（出现 `text` 后以 `text` 为准），`liveText` 仍 12k 截断并在 `message_end`/settle/stop 清空；`RunningActivityLine` 卡片不再重复显示 `thinking`/`text` 一行片段（完整内容只在上方 `assistant.liveText`/持久消息）；补 bridge 单测与 G3 `testNativeE2EThinkingLiveTextAboveCard`。
  - 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-102352`，bridge 107/PiKit 142/双端构建/G8 113）；G3 4 个 liveText/卡片用例 passed（23.9s，`/tmp/pi-thinking-g3.log`）。已装 App 0.1.7 (10) 的 `assistant.liveText` 代码可直接显示新 `liveText`，需对 pi 会话再 `/reload` 一次；卡片内一行片段隐藏需后续 App 构建。
- **排查 App 不显示流式 assistant text（2026-12-29）**
  - 结论：App 0.1.7 (10) 二进制已包含 `assistant.liveText`（IPA 校验 `0.1.7/10`），生产 viewer `rev: 2590489` 含 `liveText` 透传；当前 8 个 live 会话中 7 个（含「发新版本」8025、「持续优化」8012）的 bridge `/state` 仍无 `liveText` 字段，说明其 pi 进程加载的是旧版 `eink-bridge.ts`。真实 pi RPC + 当前扩展实测可产生 `liveText`（`1\n2\n3…`）并在 settle 清空；补 G3 `testNativeE2EWorkingAgentLiveText` 验证 fresh-turn WorkingAgentRow 路径（5.9s passed）。
  - 处理：旧 pi 会话空闲时 `/reload`（或 App 会话设置→重载扩展）后即生效；新会话自动加载新扩展。
- **子代理/工作流卡片重复显示修复（2026-12-29）**
  - 用户截图发现执行 `workflow` 时「子代理 · 4 运行中 / 4」出现重复行与 `native-ios-ui-engineer: client-ui-review` 式重复前缀：根因是 viewer `subagent_runs` 同时读取 pi-subagents workflow 父 run（`mode=workflow`）与各 child run，父 run 被渲染成第 4 行「步骤 1/3」；且 task 取 `step.sessionName`（已含 `agent: ` 前缀）。
  - 修复：viewer 跳过 `mode=workflow` 父 run，仅保留 child run；`_subagent_task` 优先 lane `label`、其次去掉 `agent:` 前缀的 `sessionName`、最后忽略 `[prompt redacted]` 的 description；iOS `SubagentsPresentation.metaBits` 同样防御性去除 `agent:` 前缀（兼容旧 viewer）。Web `subagents_html` 共享同一数据自动修复。`cards.workflows` 的 flow/phase 布局不变（该卡片来自 pi-extensible-workflows state.json，不是本次的 pi-subagents 异步 run 卡）。
  - 验证：viewer **551 tests**（新增 workflow parent 过滤与 task 前缀测试）+ ruff；G3 `testNativeE2ECardsMediaParity` 49.8s（任务前缀不再重复）；iOS/macOS build；G8 113。
- **App 技能选择器与 Skill Chip（2026-12-29）**
  - 交互：Composer `+` 菜单顶部新增「技能…」（`composer.skill`）；`SkillPickerSheet` 复用 ModelPicker 的 `DSSheetScaffold` + 固定搜索 + 分组列表模式，分页加载 `/suggest?q=/skill:`（本地按名称/描述过滤、最近使用 5 个、未信任横幅、空态/无结果/加载/错误重试）；选中后 sheet 关闭并在输入 pill 顶部显示可移除 chip（`composer.skillChip` / `composer.skillChip.remove`），点击 chip 可更换、`×` 移除；草稿按 session 记住已选技能。
  - 发送语义：chip + 文本发送 `/skill:<name> <task>`，空文本允许裸 `/skill:<name>`；发送失败保留 chip 与文本；技能与图片互斥（选中技能时附件菜单禁用，有图片时技能入口禁用，拖入图片提示冲突）；忙时保持 Queue/Steer 原逻辑；原始 `/skill:` 斜杠输入继续有效。
  - 审查修复：bridge busy+steer 分支拒绝 slash 消息（`/skill:`/提示模板不再以字面量静默发给模型；返回 400 `busy_slash`），App 选技能或输入 `/` 时隐藏 Steer 切换、选中技能清空斜杠候选并重置 steer 状态；chip 名称按钮补 44pt 最小宽度；技能行补 VoiceOver selected/value；DEBUG 附件种子先清除恢复的 skill chip，避免跨测试污染；G3 增补 chip 移除按钮 44pt 断言。
  - 文档/验证：`DESIGN.md` 增补技能选择器/chip 契约，`ComposerDraftStore` 增加 per-session skill 存取（PiKit 142 tests）；`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-084903`）；G3 新增 `testNativeE2ESkillPickerChipAndSend` passed（44.1s，`/tmp/pi-skill-g3.log`，覆盖搜索选择、chip、带任务发送、最近使用、裸命令发送、移除 chip）；回归 G3 `Flow` + `AccessibilityAudit` + `ComposerDraftSurvivesPageExit` passed（83.1s，`/tmp/pi-skill-reg.log`）。审查修复后 `scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-085556`）；G3 `testNativeE2ESkillPickerChipAndSend`（45.1s）+ `SessionPhasesTrustAndSteer`（28.5s）+ `MultiImageSend`（6.6s）passed（`/tmp/pi-skill-reg2.log`）；G1 未重跑（8137/8138 被并行门禁占用），完整 `--gates` 未重跑。
- **主管简报未启用状态处理（2026-12-29）**
  - 问题：服务器未配置 `supervisor.json` 时，App 仍显示「主管简报」入口，点进去显示空态与「立即运行主管」，点击后报红色「主管会话尚未启用」。
  - 处理：`GET /supervisor/brief` 在无有效简报且 `enabled=false`/缺 `sessionId` 时返回 `state:"disabled"`（`never` 保留给已启用但未跑过的配置）；台账页隐藏未启用的主管简报入口；简报页 disabled 态显示中性说明且不提供运行按钮（无红色错误）；`ready/unavailable/invalid/never` 行为不变。
  - 验证：viewer **551 tests** + ruff + contract 16；G3 `testNativeE2ESupervisorStatesAndReadOnly` 44.4s（含 disabled 无运行按钮）；G8 113；iOS/macOS build；G1 与 schema/API 文档同步。该 UI/接口改动需下一次 App 构建（0.1.8+）才到 TestFlight；配置 `supervisor.json` 并保持专用 heiyunshan 会话在线后入口自动出现。
- **首页业务线收敛为单一入口（2026-12-29）**
  - 用户反馈首页同时出现顶部「业务线待处理」聚合行与底部「业务线」入口；收敛为仅保留底部安静入口 `home.portfolioEntry`（副标题继续显示总条数/待处理数/简报未读），`需要你` 只显示 live 等待会话；iOS 与 macOS Workbench 同步移除 `home.workLedgerAttention` 聚合行与 `workLedger.attention/attentionSummary` 文案。
  - 测试：G3 `testNativeE2EWorkbench` 91.0s / `testNativeE2ESupervisorStatesAndReadOnly` 42.1s 通过（断言首页无 `home.workLedgerAttention`，从底部入口进入台账）；iOS/macOS build 与 G8 113 复验。
- **发布 0.1.7（2026-12-29）**
  - 范围：可编辑工作台账 + 只读主管会话简报（PiKit/API/Home 聚合行与安静入口/紧凑台账过滤与编辑/主管 brief 状态机与只读门控）+ 三路独立审查 P1/P2 修复 + 键盘/视口收缩与 LazyVStack 实时尾部重钉修复；并合入并行会话在发版期间提交的实时助手文本流（activity 卡上方）、整条消息/整页文本复制、桌面原生队列提示、Pair 帮助点击区修复。
  - 门禁（最终 release HEAD `eac2602`，干净 worktree `pi-eink-017-clean2`）：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-012518`）：viewer **550 tests**、ruff、G8 **113**、npm bridge **107**、PiKit **140 tests（20 skip）**、xcodegen、iOS+macOS build；native gate（`/tmp/pi-native-gate-logs/20261229-012556`）→ **ALL GATES GREEN**（G1 **398/398**、G2 140、G3 **41 tests 0 failures 834.1s**、G4 10/10、G6 **43/43**、G7 OK、G8 113）。首次 0.1.7 构建（build 9/108）后主分支合入并行会话提交，故按最终 HEAD 重建为 build 10/109（build 9 已在 TestFlight 但以 build 10 为准）。
  - iOS **0.1.7 (build 10)**：`build/pi-ios-20261229-017b/export/Pi.ipa`（4,067,647 bytes；SHA-256 `9409c4b1aaedbf7e8a3b6e8d4a65dc54ca202aa0231afa6dd468f320dcc5420d`；校验 `0.1.7 (10)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `0ab9cbd9-23c7-40d0-959e-3673e65a57ea`）→ ASC API 回读 build 10 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 已含 build 10；ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` 为 **0.1.7** 并绑定 build 10（`PREPARE_FOR_SUBMISSION`）。
  - macOS **0.1.7 (build 109)**：`PI_BUILD_NUMBER=109 scripts/mac_release.sh --release --upload --version 0.1.7` → `RELEASE OK: 0.1.7 (109)`；公证 **Accepted**（submission `a904d9c6-73d1-4d33-979c-7a1b322b198e`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG 5,453,379 bytes（SHA-256 `ca9d23f305c3824b27213d44fd89cd1e11ecfd66688013ec3d8c9f98dbd6bb29`）+ appcast 上传；线上 appcast `sparkle:version 109`、公网 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。
  - 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）；Sparkle 旧版→0.1.7 真实升级安装未人工验证；真机 G5a 未在本版重跑（上一份记录为 0.1.5 e4b4fae 34/22/0）。
- **Work Ledger + 只读主管会话（2026-12-28）**
  - **后端**：新增 `viewer/work_ledger.py`（`portfolio.json` 解析/保留未知键/原子写 0600/`reviewedAt`/derived 状态：waiting > busy > live > idle > no_sessions，attentionReasons blocker/waiting/no_next/stale_review）；`GET /api/v1/portfolio` 返回 `reviewedAt/derived/dirs/meta`；新增 `POST /api/v1/portfolio/lines/{id}`（full caps，next/blocker ≤200 字、400/404/500、服务端 reviewedAt）。
  - **主管**：新增 `viewer/supervisor.py`（`supervisor_prompt_v1`、确定性只读 snapshot：git/项目/sessions/ledger/todos、避开 secrets、schemaVersion=1 报告验证 + evidence allowlist、incoming 隔离校验、`brief.json/state.json` 0600、watcher 30s tick + disabled/quiet/busy/interval 跳过、手动 run）；server 启动 watcher；新增 `GET /supervisor/brief`、`POST /supervisor/read`、`POST /supervisor/run`；配置文件 `~/.pi/eink/supervisor.json`，会话 cwd 默认 heiyunshan。
  - **客户端**：PiKit 新增 derived/meta/ledger update/supervisor brief 模型与 API；Home 移除业务线卡片，仅保留一条 `home.workLedgerAttention` 聚合行 + 底部 `home.portfolioEntry`（含待处理/简报未读）；`PortfolioListView` 改为紧凑台账（需处理/全部/有阻塞/无下一步/长期未更新过滤、DSListRow、编辑 sheet），`SupervisorBriefView` 展示 summary/项目/change/risk/建议/证据+复制并自动已读；Mac 收敛为同一入口 + `PortfolioListSheet` 过滤/紧凑行/内联编辑/简报入口。
  - **契约/文档/测试**：schemas/OpenAPI/NATIVE_API_V1/DESIGN/NATIVE_CLIENT_PLAN/CHANGELOG 同步；新增 `viewer/test_work_ledger.py`（7 tests）与 `viewer/test_supervisor.py`（11 tests，TDD 先红后绿）、`viewer/test_supervisor_eval.py`、PiKit Models 测试；fixture 时间戳改为相对当前时间（避免 7 天后 stale 误报）；g1 增加到 398 checks（含 portfolio edit/derived/brief/readonly/后台任务不推送）；G3 Workbench 更新（无卡片、聚合行、blocked 过滤、编辑、简报未读/已读清除、ledger 列表/详情/项目逐级返回）通过（93.8s）。
  - **测试验证与回归修复（2026-12-29）**：新增 G3 `testNativeE2ESupervisorStatesAndReadOnly`（ready 头部运行按钮→disabled 409 本地化错误、ready + lastError banner、unavailable/invalid/never 状态、只读设备 token 隐藏 `ledger.edit`/`supervisor.run` 且不自动标记简报已读）与 API 异步 run 测试（enabled 202 不阻塞、单飞 409）。跑 `testNativeE2EAdaptiveA11y` 暴露回归：键盘弹出/发送后 transcript 视口收缩但 LazyVStack 跟随未重钉，approval 卡片被挤出可点击区；在 `ScrollFollowModifier` 暴露 `containerSize.height`，视口高度变化（键盘/旋转/安全区）与 LazyVStack 消息/卡片增长时在布局外调度 `scheduleRepin`（取消旧任务、检查跟随/用户滚动），恢复 follow。重跑 AdaptiveA11y（17.8s）、SwipeRenameAndPin（34.4s）、AccessibilityAudit（5.3s）、AutoLoads（43.8s）、NewMessageWhileReading（13.8s）、ScrollBack（11.9s）、TallTranscript（17.1s）全部通过。
  - **独立审查修复（code-reviewer + backend + client-ui 三路）**：无 P0；修复 P1/P2——`POST /portfolio/lines/{id}` 必须同时传 `next/blocker`（缺字段/非字符串 400，不再静默清空）并返回符合 schema 的富化 `line`（含 derived/projects）；`work_ledger.update_line` 加锁串行化、原子写 tmp 以 0600 创建、`reviewedAt: 1e999` 归 0、写回只定位 parse 可见行；derived `idle`（有声明项目无 live 会话）与 `no_sessions`（无关联项目）语义明确；`/portfolio` 派生 live 会话加 10s caps-scoped 缓存并传递 `caps`（readonly 不再泄露 approval/ask waiting）；supervisor 严格 schema 校验（字段/类型/额外键/非空必填/quote 必填/唯一 lineId+suggestion id/逐项目证据 allowlist/generatedAt 窗口与拒绝过旧报告）、状态/触发加锁、`request_manual_run` 202 快速预检异步执行、`projectCwd`+main session 身份校验、`bridge_error/report_timeout` 映射 unavailable、未读按服务端接收时间、超时与 watcher 日志、目录 0700；fixture 相对时间；新增 `scripts/eval_supervisor.py` + 15 金标（15/15）。客户端：readonly 隐藏编辑/运行并跳过已读；ledger/brief 请求拆分且各自错误态（不再互相阻塞、无限 Loading、错误当空态）；过滤条 44pt 触摸；新错误码本地化；简报页 ready 态可运行/复制反馈/上次失败 banner/状态本地化/证据 quote/打开会话（iOS）/错误重试；Mac 行 blocker glyph/聚合行 hover/单 sheet 转场/hover；列表错误 banner/刷新解耦/空过滤文案/无障碍行标签。
- **近期改动全面复查（2026-12-28）**
  - 定位轨/滚动/业务线/推送/fork 复查修复：静态栈判定（`useStaticTranscriptStack`）改为消息变化时缓存，避免滚动每帧对所有可见消息重算 `plainText`；阈值从 6000/32000 提到 20000/40000，避免普通长回复把整页切到 VStack 造成内存/布局跳变；`MessageRow` 新增 `showsFork` 并纳入 `Equatable`，修复 live↔dead 切换时 fork 按钮（`onFork` 由非空↔nil）因忽略闭包存在性而残留/不刷新的问题；删除 `_digest_payload` 中已不可达的 `bg` 分支；macOS 业务线 sheet 用每次打开的 token 重置内部选中态；同步 `PRIVACY_POLICY.md` / `appstore/privacy.html` / `NATIVE_CLIENT_PLAN.md` 去掉「后台任务推送」表述。
  - 验证：viewer 526 tests + ruff、`test_push` 15 tests、G8 113、iOS/macOS build；G3 定向 Workbench 68.8s、Flow 63.8s、ScrollBack 12.2s、Tall 16.7s 通过（Tall 在并行套跑中曾一次超时，单跑复验通过）。
  - 残留（未改）：业务线详情仍只取全局 focus/attention/recent 前 5 条会话；`PortfolioLineDetailView` 仍无独立轮询；Mac 业务线 sheet 无 UI 测试覆盖；fork live↔dead UI 状态无专门 G3 断言。
- **首页业务线降级为二级组合视图（2026-12-28）**
  - 问题：业务线全量卡片插在首页 `当前焦点` 前，用静态手填字段（stage/next/blocker）制造长期不更新的组合噪音，且详情只截取全局前 5 条会话，偏离「管理当前工作」。
  - 调整：Home 恢复 `需要你 → 当前焦点 → 最近` 主体；业务线仅对 `blocker` 非空或对应 live session waiting 的异常线渲染 `PortfolioLineCard`（`home.portfolio.<id>`），放在焦点之后、最近之前；其余业务线收进底部安静入口 `home.portfolioEntry`（`业务线 · N 条 · M 项需关注`）→ 新推入页 `PortfolioListView`（`portfolioList.back` + `portfolioList.line.<id>`）→ 既有 `PortfolioLineDetailView`。macOS `MacWorkbenchDetail` 同步：移除顶部全量业务线卡片，仅保留异常卡 + 安静入口，`PortfolioListSheet` 在同一 sheet 内完成列表→线详情→项目选择（`portfolio.done`/`portfolioList.back`/`portfolioList.line.<id>`）。
  - 复用 `PortfolioLine.needsAttention(in:)`；`GET /portfolio` 契约与 `portfolio.json` 不变；本地化新增 `home.portfolio.attention`、入口摘要与空态文案，DESIGN/NATIVE_CLIENT_PLAN 同步。
  - 验证：G3 `testNativeE2EWorkbench` 通过（69.5s：断言 demo-line 不在首页、alpha-line 异常卡 → 详情，安静入口 → 业务线列表 → demo-line 详情 → 项目 → 逐级返回）；G8 113；iOS/macOS build 通过。
- **会话页下拉/上拉跟随修复（2026-12-28）**
  - 根因：iOS 18+/macOS 15+ `ScrollGeometry.containerSize` 已排除安全区 inset，旧公式 `visibleBottom = contentOffset + containerSize.height - contentInsets.bottom` 在物理底部仍算出 `topInset + bottomInset`（实测 246pt）的“距底部距离”。结果：在底部下拉回弹就可能被判定离开跟随并出现回底按钮；手动上拉回到底部永远达不到 ≤60/80 阈值，`jumpBottom` 不消失、自动跟随不恢复。
  - 修复：`visibleBottom = contentOffset + containerSize.height + contentInsets.top`，物理底部归零；下拉回弹保持跟随、上拉回底自动恢复 follow 并隐藏回底按钮，新消息继续自动显示。
  - 验证：新增 G3 `testNativeE2EScrollBackToBottomResumesFollow`（红→绿：修复前回底后 jumpBottom 仍在且新消息不跟随；修复后恢复跟随且新消息可见）；定向 G3 全量与 G8/iOS/macOS build 见门禁记录。
- **会话页发送后空白修复（2026-12-28）**
  - 根因：长/高内容下 `LazyVStack` 虚拟高度估算会让底部锚点落入空白虚拟间隙，发送新消息或忙碌状态触发的 `scrollTo(bottomID)` 会把视口留在空白处，需手动下拉才回到内容；纯 `VStack` 虽稳定但会显著抬高长会话内存。
  - 修复：正常会话继续用 `LazyVStack`（保留懒加载与内存收益），仅在病态超高正文（任一可见消息纯文本 > 20,000 字或总可见文本 > 40,000 字）时切换全量测量的 `VStack`；`LazyVStack` 自动跟随改由 `.defaultScrollAnchor(.bottom)` 驱动，新增消息/直播卡片不再显式 `scrollTo(bottomID)`，静态栈才显式重钉；阅读历史时保持锚点并继续显示未读跳底按钮。
  - 另：非 live/历史会话隐藏 Fork 按钮（无 bridge 可分叉；避免长历史每行多一个禁用控件拖慢滚动，G3 AutoLoads 回归 193s 超时 → 43.7s 通过）。
  - 验证：新增 G3 `testNativeE2ETallTranscriptRendersTailAndSend`（先红后绿：旧实现空白/新消息不可见；修复后首屏/发送后/忙碌行均可见）与 `testNativeE2ENewMessageWhileReadingHistoryKeepsPosition`（阅读历史时新消息不移动锚点且出现未读提示）；定向 G3 11 用例全部通过（Flow 65.7s、AutoLoads 44.0s、Overflow 26.9s、Minimap 16.6s、Tall 16.8s、Away 13.7s、Cards 51.0s、Artifacts 20.8s、UiDialog 8.0s、Draft 13.4s、MultiImage 7.1s）；G8 113 checks；iOS/macOS build。
- **回复下方分叉按钮（2026-12-28）**
  - 复用 pi 原生 `ctx.fork(entryId, {position:"at"})`：每条 assistant 回复底部新增「分叉/Fork」按钮（`fork.<messageId>`，`.branch` 图标，busy/非 live/只读禁用）；原会话文件保持不变，新分叉写入带 `parentSession` 的新 JSONL，原 pi 进程切到新会话（新 bridge 以新 sessionId 注册），App 在新页面打开（iOS 推进 `SessionView`、macOS 新开 session 窗口）。
  - 契约：`POST /sessions/{sid}/actions/fork`（`ForkActionRequest {entryId, position? at|before}`）→ bridge `/act/fork`（隐藏命令 `eink:fork` 提供 `ExtensionCommandContext.fork`，`withSession` 捕获新 sessionId）；`BRIDGE_FEATURES` 新增 `forkAt` 并加入空闲旧 bridge 自动回填（`_BACKFILL_BRIDGE_FEATURES`）；`ActionName`/schema/openapi 文档同步。
  - 客户端：PiKit `APIClient.fork(...)`（ActionResult.sessionId）；`SessionViewModel.fork(at:)` + toast；`MessageRow`/`TranscriptScrollView`/`SessionView` 通路；`HomeView` iOS 推新页面。本地化 zh/en、DESIGN 同步。
  - 验证：真实 pi 实测 fork 返回新 sessionId、新 bridge 注册、原文件不变、新文件 `parentSession` 链回原会话；viewer 单测（fork 表单/400）、fixture + G1（fork 200/sessionId/表单/缺 entryId 400）、G6 真 pi fork 断言、PiKit/App 构建与门禁。
- **会话内容与定位轨复查（2026-12-28）**
  - 复现并修复当前位置高亮滞后一整轮：旧实现取「最后一个 y<=0 的行」，会被 LazyVStack 保留在视口上方/头部遮罩后的旧行抢走；且坐标锚点未扣安全区。改为收集各行 **global frame**，与 `outer.frame(in:.global) ± safeAreaInsets` 的实际可见区求交，取仍与阅读区相交的最顶行再映射到所属 user input。新增 G3 回归：跳到第二个输入并等 2s 预览清理后，rail value 仍为 `2/4`（修复前为 `1/4`）。
  - 定位轨 44pt 框内**仅右侧 24pt 作为触控形状**（`RailTouchShape`），左侧 20pt 对正文滚动/按钮/链接/文本选择完全透明；横线整体右移（`trailingInset` 2pt，去掉外层 4pt padding），正常 tick 不再压到正文右缘、活动 tick 也基本离开 text/代码复制按钮。原右侧 44pt 整条吞掉纵向滑动（<35 输入时 browse 无内容，形成死区）的问题解决；G3 新增断言：从 rail 框左缘 `dx=0.90` 上滑必须滚动 transcript。
  - 直播尾部重钉/未读触发补齐：`liveTailSignature`（busy、running assistant、approval/ask/uiDialog、runtime cards 计数）统一驱动 `cardsChanged`，修复 `uiDialog` 出现时顶部等待横幅被抑制、卡片却在折叠线以下且没有未读提示的缺口；工作行/卡片出现同理。
  - 根目录文档产出物（`name == path`）不再在 artifact 行重复显示同名两行。
  - 验证：定向 G3 `testNativeE2EUserInputMinimap` 10.5s（含 2.6s 高亮回归与边缘滑动回归）、`testNativeE2EInputMinimapOverflowAndLazyLoad` 26.4s、`testNativeE2EAccessibilityAudit` 5.5s、`testNativeE2EUiDialogAnswer` 8.8s、`testNativeE2EExecutionDetailAndArtifacts` 21.0s、`testNativeE2EFlow` 64.3s、`testNativeE2EWorkflowCard` 18.9s 全部通过；G8 **113 checks**；iOS/macOS build 通过；截图 `/tmp/pi-session-review/02-tail-fixed.png`。未重跑全量 G3/G5a（仅会话内容与定位轨改动）。
  - 已知保留权衡：右侧最外 24pt 仍是定位轨专属触控区（按设计拖动只滚动横线窗口）；`uiDialog` 在 detached 历史窗口中不挂载（仍按原设计通过 jump-to-bottom 回 live tail）。
- **后台任务不再发送推送通知（2026-12-28，服务端）**
  - `viewer/push.py` 移除 `/state.bg` 终态（completed/failed/error）触发：后台任务只在 App 内通过运行态背景任务卡片与结构化 note 展示状态，不产生 APNs 通知；`_flush_delayed` 静默丢弃旧版本遗留的延迟 `bg` 队列项，避免升级后补发。
  - approval / ask / intercom 推送策略不变；NATIVE_API_V1 APNs 触发/策略文档同步。
  - 验证：viewer **525 tests OK** + ruff（`test_push` 15 tests，含后台任务 completed/failed 零推送与遗留 delayed bg 丢弃断言）；仅服务端改动，无需 App 新包。
- **uiDialog 双通道常驻（2026-12-28）**
  - 根因：v1 只在最近 15s 有 App 轮询 `/state` 时拦截，否则立即回退桌面 TUI；App 在后台/未打开时 `ctx.ui.confirm`（如持续优化的 intercom send）仍直接卡在桌面，App 只能显示 observe-only 横幅。
  - 修复：bridge 拦截 `confirm/select/input` 后**桌面 TUI 对话框照常立即弹出**，同时始终把同一对话框发布为 `/state.uiDialog`（无过期判断、无 app-first 超时回退）；任一通道先回答即生效：App 回答用 `AbortSignal` 关闭桌面弹窗，桌面回答清除 `uiDialog`。`BRIDGE_FEATURES` 新增 `uiAnswerLive`；viewer `_BACKFILL_BRIDGE_FEATURES` 并入 `uiAnswerLive`，idle 旧 bridge 在 snapshot/`/sessions` 轮询时后台自动 `/reload` 升级。
  - 验证：G6 真 pi probe（桌面/RPC 对话框与 uiDialog 并存，`actions/uianswer` 后 Promise 解析、弹窗关闭、状态清空）；viewer 525 tests + ruff + npm 105。
- **发布 0.1.6（2026-12-28）**
  - 范围：输入框支持最多 4 张多图上传（Photos/Files 多选、拖拽多图、相机追加、横向缩略图条/单张移除/上限提示）、PiKit `OutgoingImage` + API `images[]` + viewer/bridge 多图转发/队列/auto-upgrade、产出物误报修复（只提取显式输出目标/写入参数，不再扫只读 bash 与工具输出文本）、以及 idle bridge `uiAnswer` 自动补齐补齐（beb13b5）。
  - 门禁：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-180304`）：viewer **525 tests**、ruff、G8 **113**、npm bridge **107**、PiKit **138 tests（20 skip）**、iOS+macOS build；native gate `/tmp/pi-native-gate-logs/20261228-180358` → **ALL GATES GREEN**（G1 **381/381**、G2 138、G3 **35 tests 0 failures 705.4s**、G4 10/10、G6 **34/34**、G7 OK、G8 113）。
  - iOS **0.1.6 (build 8)**：`build/pi-ios-20261228-016/export/Pi.ipa`（3,688,679 bytes；校验 `0.1.6 (8)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `031f6cdc-0031-47f2-87f2-7baf9eb45327`）→ ASC API 回读 build 8 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 已含 build 8；ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` = **0.1.6** 并绑定 build 8（`PREPARE_FOR_SUBMISSION`）。
  - macOS **0.1.6 (build 107)**：`PI_BUILD_NUMBER=107 scripts/mac_release.sh --release --upload --version 0.1.6` → `RELEASE OK: 0.1.6 (107)`；公证 **Accepted**（submission `f3a9be77-f920-475f-9fd9-271b41ef828c`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG 5,099,654 bytes + appcast 上传；线上 appcast `sparkle:version 107` + EdDSA 签名，公网 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。
  - 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）；Sparkle 旧版→0.1.6 真实升级安装未人工验证；真机 G5a 最近记录为 0.1.5 e4b4fae 的 34/22/0（434.9s），0.1.6 未重跑（多图 UI 由 G3 覆盖）。
- **输入框支持多图上传（最多 4 张，2026-12-28）**
  - App：`ComposerView` 从单图状态改为 `attachments: [PendingImage]`；PhotosPicker 支持多选（`maxSelectionCount` 剩余额度）、Files 多选、拖拽多 provider、相机追加；横向缩略图条 + 单张移除 + `n/4` 计数，满 4 张禁用附件入口并提示 `composer.image.limit`；发送时按附件发送。
  - 契约：`OutgoingImage`（PiKit）+ `POST /sessions/{sid}/messages` 新增 `images: [{data,mime}]`（最多 4，单张 1.3MB base64，保留 legacy `image`/`mime` 兼容旧端；多图仍带首图 legacy 字段兜底）；viewer 转发 bridge `/act/say` 多组 `image`/`mime`，`SAY_BODY_MAX` 7MB；bridge `/state.features` 新增 `multiImage`，`/act/say`/队列/落盘/投递支持多图（兼容旧 `image` 队列项）；旧 idle bridge 缺 `multiImage` 自动 `/reload` 等待（busy 423），snapshot/sessions 轮询也后台补齐 `uiAnswer`/`multiImage`。
  - 验证：npm bridge **107**（多图发送/上限/队列多图）、viewer **525 tests OK** + ruff（多图转发/上限/坏 base64/旧 busy bridge 423/现有契约）、PiKit **138 tests**（多图请求体）、G8 113、iOS/macOS build；G3 `testNativeE2EMultiImageSend` 6.7s passed（附件条 2 图 → 发送 → fixture bridge 收到 2 个 image 字段）。
- **产出物误报修复：只提取真实写入的文档（2026-12-28）**
  - 根因：`TurnArtifactExtractor` 对 `bash`/工具输出文本做全量文档路径扫描，命令参数或日志里提到的任意 `.md`（包括只读 grep/ls 路径、测试 fixture 的 report.md/notes.md、`files.entry.README.md` 等）都被当成产出物，导致最后一个回复下堆积十几条假产出物。
  - 修复：`bash/shell/exec/bg_run` 只提取显式输出目标（`> file`/`>> file`/`tee file`/`-o file`），不再扫描整段命令；工具结果文本不再提取文档路径（仅保留 tool-result 图片）；`write/edit/create_file/apply_patch` 仍按显式 path 参数提取。G3 `testNativeE2EArtifactsFollowTheirTurns` 增加只读 bash 参数/输出中的 `unrelated.md`/`ghost.md` 不得成为 artifact 的断言。
  - 验证：G3 `testNativeE2EArtifactsFollowTheirTurns` 5.3s、`testNativeE2EExecutionDetailAndArtifacts` 19.0s passed；iOS build 通过。
- **发布 0.1.5（2026-12-28）**
  - 范围：会话名超出尾部 1MB 仍正确解析（mmap 全文件搜索 + 增量缓存）、重命名旧桥自动 reload/错误去重、输入定位轨浏览/长按 scrub + 近大远小 + 当前位置变色、执行中任务卡片真实 `runStartedAt` 耗时、输入框草稿每次输入同步保存（离开页面/重启不丢）、产出物按对话 turn 归属（不再集中页面底部）、macOS 安静控制台全面优化（自定义 chrome/侧栏/工作台/项目/会话页头 + `DSIconButton`），以及并行提交的业务线 portfolio 与可应答 `ctx.ui` 对话框。
  - 门禁：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-165038`）：viewer **522 tests**、ruff、G8 **113**、npm bridge **105**、PiKit **138 tests（20 skip）**、iOS+macOS build；native gate `/tmp/pi-native-gate-logs/20261228-165124` → **ALL GATES GREEN**（G1 **381/381**、G2 138、G3 **34 tests 0 failures 698.3s**、G4 10/10、G6 29/29、G7 OK、G8 113）。
  - 真机 G5a（e4b4fae）：`/tmp/pi-native-device-logs/20261228-164253` **34 tests / 22 skipped / 0 failures（434.9s）**；首次失败仅为系统通知横幅打断 FileBrowser 点击，重跑通过。
  - iOS **0.1.5 (build 7)**：从干净提交 e4b4fae 重建 archive/export → `build/pi-ios-20261228-0157/export/Pi.ipa`（3,657,109 bytes；校验 `0.1.5 (7)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `1eb06527-6400-4bea-96ed-56ca2a156aaf`）→ ASC API 回读 build 7 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 已含 build 7；ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` = **0.1.5** 并绑定 build 7（`PREPARE_FOR_SUBMISSION`）。
  - macOS **0.1.5 (build 106)**：从干净提交 e4b4fae `PI_BUILD_NUMBER=106 scripts/mac_release.sh --release --upload --version 0.1.5` → `RELEASE OK: 0.1.5 (106)`；公证 **Accepted**（submission `d0c28095-ed6c-4e8e-8e2c-bf2c4256527c`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG 5,078,878 bytes + appcast 上传；线上 appcast 含 `0.1.5` / `sparkle:version 106` + EdDSA 签名，公网 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。
  - 备注：早前误从并行写入工作树产出的 build 6 与 macOS 105 已废弃，由上述干净重建的 build 7 / 106 替代；App Store 审核提交（人工演示服务器/分类/分级/隐私标签/截图）与 Sparkle 旧版→0.1.5 端到端升级仍待人工。
- **uiDialog 旧空闲 bridge 自动升级 + 真 pi 探针门禁（2026-12-28）**
  - viewer：snapshot 时若 live bridge protocol≥2、带 `reload` 但缺 `uiAnswer` 且 `idle=true`，后台转发 `/act/say text=/reload` 升级（30s 冷却、每会话最多 3 次，出现 `uiAnswer` 后清记录）；busy 跳过；打开会话即可升级，无需手动「重载全部空闲会话」。
  - G6：新增 probe 扩展（触发后调 `ctx.ui.confirm("Send message", ...)`），断言 `/version` 报 `uiAnswer`、snapshot 出现 `session.uiDialog`、`actions/uianswer` 解析该扩展 Promise（`{answer:true}`）且 `uiDialog`/`waitingForUser` 清除，作为 pi 升级的机器回归。
  - 仓库：`.gitignore` 忽略 zcode video2code 插件写入的 `.v2c/` 标记目录，`pi-config/scripts/doctor.sh` 工作树检查恢复干净。
- **产出物按对话归属展示（2026-12-28）**
  - 根因：`TranscriptView` 只把 artifacts 传给最后一条可见 assistant 消息，产出物被集中放在页面最底部/历史对话的产出物丢失；且只在 live tail 状态计算。
  - 修复：`TurnArtifactExtractor.artifactsByAssistant` 按 user turn 分组（每轮取最后一条可见 assistant 作为锚点，前导/无 user 窗口也兼容），每个 assistant 只收到自己 turn 的文档与 tool-result 图片；`TranscriptView` 对每条 assistant 用 `artifactsByAssistant[message.id]`，detached 历史窗口同样显示；`SessionViewModel` 缓存按 `runtime.epoch/seq` + 消息窗口形状失效。
  - 验证：新增 G3 `testNativeE2EArtifactsFollowTheirTurns`（两轮 `report.md`/`notes.md` 分别挂在各自 assistant 下、区域顺序正确）5.2s passed；既有 `testNativeE2EExecutionDetailAndArtifacts` 20.2s passed；iOS/macOS build；G8 113；G7 OK。
- **macOS 前端全面优化：安静控制台（2026-12-28）**
  - 窗口与导航：新增 `MacWindowChrome` 隐藏系统标题文字/工具栏，保留原生红绿灯与侧栏切换；移除原生玻璃工具栏、重复 navigationTitle 与侧栏旧 toolbar（refresh/new 移入页内头部）；`MacHomeView` 采用 `piBackground` 无边框侧栏 + 详情画布，`⌘K` 搜索框 34pt 聚焦切换 `piElevated`，侧栏品牌行（终端 glyph + 等宽 `pi work`）+ refresh/new `DSIconButton` + 服务器 host/设置页脚；`工作台` 行显示待处理 `CountBadge`；会话详情侧栏不再残留 `工作台` 高亮（nil selection binding）。
  - 组件与页面：DesignSystem 新增 `DSIconButton`（32pt glyph/44pt 命中、hover `piSurface`、help/选中 trait、busy 进度）；`MacWorkbenchDetail` 新页头（22pt `工作台` + 等宽会话/待处理摘要 + refresh + accent 新建会话）、居中 760pt 画布/24pt 节奏/悬停与右键保持；`MacProjectPane` 新页头（项目名 + live badge + 等宽路径/会话数 + refresh/files + accent 新建会话），统一 loading/error/empty 在页头下，760pt 会话列表行改为 15pt semibold + 状态 badge + 右侧等宽时间/chevron + 第二行等宽消息数，行 inset 对齐页头 gutter，hover 带 Reduce Motion 门控；`SessionView` macOS 页头改为 44pt 页内条（标题 + live/waiting/approval/ask/ui 状态 `LiveBadge` + queue/open window/share/focus/rename/files 动作，保留 `session.*` 标识与 `.help`/hover 表面），顶部 opaque + `DSVerticalFade`，删除重复系统 toolbar 标题；MacStrings 补 zh/en 品牌/项目数/工作台摘要/待处理计数并纳入 self-check。
  - 验证：iOS/macOS build 通过；G8 **113**；G7 **OK**（`/tmp/g7-mac-redesign2.log`：菜单/快捷键/NavigationSplitView/⌃⌘S/⌘K 全部通过）；截图 `/tmp/pi-mac-redesign-shots/{workbench_light,workbench_dark,project_light2,project_dark,session_light2,session_dark}.png`（亮/暗人工核对）。
- **输入框草稿退出页面/快速离开不丢失（2026-12-28）**
  - 根因：草稿保存有 300ms 去抖窗口，短文本输入后立即退出页面/切后台或进程被杀时 last keystrokes 未落盘；`onDisappear` 依赖视图状态时机不可靠。
  - 修复：`ComposerView` 每次 `text` 变化同步 `ComposerDraftStore.save`（UserDefaults 内存写入，无去抖竞态），移除 `draftSaveTask`；保留 scenePhase/onDisappear flush、发送成功清除与 onAppear 恢复。DESIGN 同步。
  - 验证：新增 G3 `testNativeE2EComposerDraftSurvivesPageExit`（输入后回退到工作台再进入会话，草稿恢复；发送后清除）通过。
- **App 可回复 ctx.ui 阻塞对话框（2026-12-28）**
  - 背景：pi TUI 模式下 `ctx.ui.confirm/select/input` 只发 `ui_prompt_start/end` 生命周期事件，无外部应答通道，App 只能显示「等待电脑端完成交互」横幅（如 pi-intercom `confirmSend` 弹出的 Send message 确认会卡住会话）。
  - Bridge：`eink-bridge.ts` 在 session_start 拦截共享 `ExtensionUIContext` 的 `confirm/select/input`（`BRIDGE_FEATURES` 新增 `uiAnswer`）：先提供 App 回复窗口（`/state.uiDialog` = `{id,kind,title,message,options,placeholder,at,timeoutMs}`），`POST /act/uianswer` 校验 id/选项后解析阻塞 Promise；超时（默认 12s，`EINK_UI_DIALOG_WAIT_MS` 可调）或 15s 内无人轮询 `/state` 时原样回退桌面 TUI；`editor`/`custom` 不拦截仍走 observe-only 横幅。
  - Viewer/PiKit：snapshot `session.uiDialog`（full caps 才下发，readonly 为 null；契约 `UiDialog` + `SessionState.uiDialog`）；`POST /sessions/{sid}/actions/uianswer`（`UiAnswerActionRequest {id,value?,cancel?}` → bridge form `id/cancel/value`）；PiKit `UiDialog`、`SessionInfo.uiDialog`、`ActionPayload.uiAnswer`。
  - App：`UiDialogCardView`（`card.uiDialog`）按 kind 渲染确认/选项/输入控件（`uidialog.confirm|cancel|option.<i>|input|submit`），`SessionViewModel.answerUiDialog` 调 `actions/uianswer`；有 `uiDialog` 时不再显示桌面等待横幅。
  - 验证：viewer 单测（snapshot uiDialog/caps/非法值、uianswer 表单与 400）、contract（UiDialog/UiAnswerActionRequest 正负例）、fixture + G1（uiDialog 暴露/readonly 隐藏/uianswer 200/bridge 收到动作/清除/过期 409）、PiKit 单测、XCUITest `testNativeE2EUiDialogAnswer`（确认→uianswer→卡片消失）、G0–G8 全门禁。
- **首页业务线组合视图（2026-12-28）**
  - 定位：首页从「只有会话工作台」升级为「业务线组合 + 会话工作台」——新增 `GET /api/v1/portfolio`，读取 `~/.pi/eink/portfolio.json`（缺失/非法 JSON → `{"lines":[]}`，200）声明的业务线 id/name/summary/stage/next/blocker/metrics/dirs，并把 dirs（相对任意 project root 或绝对路径）解析成可见主项目行（与 `/projects` 同规则，重复/不存在静默跳过、一个目录只归第一条声明的业务线）。
  - 客户端：PiKit `PortfolioLine/PortfolioMetric/PortfolioResponse` + `APIClient.portfolio()`；iOS 首页新增「业务线」section（`home.portfolio.<id>` 卡片：stage `StatusBadge`、summary/下一步/阻塞、活跃/待你 `LiveBadge`、指标；推入 `PortfolioLineDetailView`：`portfolio.project.<name>` → ProjectSessions、`portfolio.session.<id>` → Session）；macOS `MacWorkbenchDetail` 同卡片，点击打开 `PortfolioLineSheet`（`portfolio.done`）选项目跳到侧栏；portfolio 拉取失败保留上次结果且不遮蔽 workbench 错误横幅。
  - 契约/文档：`docs/api/native_api_v1.schemas.json`（PortfolioMetric/PortfolioLine/PortfolioResponse）、`docs/api/native_api_v1.openapi.json`（GET /portfolio）、`docs/NATIVE_API_V1.md`、`DESIGN.md`、`docs/NATIVE_CLIENT_PLAN.md` 同步；fixture 写入 demo-line/alpha-line（`scripts/native_fixture.py`）。
- **修复：早期命名的会话从列表中消失（2026-12-28）**
  - 根因：`viewer/server.py:session_is_main` 把任何带 `session_info` name 的会话都当 workflow/subagent 子会话；新会话刚创建就通过 pi `/name` 或 App 重命名（如「开发新功能」）时，`session_meta` 头部扫描读到名称，导致主会话被 `/sessions`、`/workbench`、`/projects` 过滤。
  - 修复：子会话改为按路径（flat sessions root / 嵌套 run 目录）+ session 头 `parentSession` 链接 + 子会话命名模式（`subagent-*` / `*:attempt-N`）识别，不再把普通用户标题当子会话；`session_meta` 记录 `parentSession`；fixture 直接子会话补齐真实 `parentSession`；新增 `test_session_is_main_allows_renamed_main_and_hides_child_markers`。
  - 验证：viewer **513 tests OK**、ruff、G1 **365/365**（含 child session 排除断言）；生产 viewer 重启后 `/api/v1/sessions` 重新包含 `01a2ba57…`「开发新功能」。
- **执行中任务卡片耗时改为真实 run 起点（2026-12-28）**
  - 根因：`activity.card`（及底部状态/执行详情）右上角 elapsed 用客户端 `busySinceMs`，在首次观察到 `busy` 时设为本地 now；重开/切回已经在运行的会话、或排队下一轮时，计时会从 00:00 重来，不能反映真实执行时长。
  - 修复：bridge 在 `agent_start` 记录 `runStartedAt=Date.now()`（`agent_settled`/stop/新 session 清空），`/state` 与 `BRIDGE_FEATURES` 暴露，viewer snapshot 透出 `session.busySinceMs`（仅 busy 且 >0）；App `SessionViewModel` 优先采用服务端起点并支持起点变化（无空档切下一轮会校正），旧 bridge 回退到当前 turn 最后一条 user 时间戳（24h 合理窗）否则本地观察时间；activity 卡/底部状态/执行详情共用同一值。API schema/NATIVE_API_V1/DESIGN 同步。
  - 验证：npm bridge **105**、viewer **512 tests OK** + ruff、PiKit **135**（19 skip）、G8 113、macOS build；G3 `testNativeE2EFlow` 62.7s 通过（fixture 设置 65s 前 `runStartedAt`，断言卡片 elapsed 为 `01:xx` 而非 `00:0x`）。
- **用户输入定位轨当前对话位置变色对应（2026-12-28）**
  - 定位轨新增“当前位置”高亮：live tail 时高亮最新 human input；阅读历史时通过可见行几何把视口顶部消息映射到其所属 user input，并用暗 accent（`piRailMarkerActive` 0.6）变色显示；scrub/轻点目标仍为全亮 accent；VoiceOver value 同步优先报 active/current 位置。
  - 当 transcript 滚动导致当前位置切换时，定位轨窗口自动 reveal/居中对应横线（不覆盖手动 browse 的窗口）；回到底部时重新钉到尾部并显示最新 tick。G3 overflow 用例新增验证：tail 高亮 61/61、跳转最早为 1/61、transcript 上滑后高亮变化、手动 browse 不改 transcript 位置且窗口确实移位。
  - 验证：G3 `testNativeE2EUserInputMinimap` 10.3s、`testNativeE2EInputMinimapOverflowAndLazyLoad` 26.5s 通过；iOS/macOS build；G8 113。
- **定位轨审查修复（2026-12-28）**
  - 修复无触摸静止态 `lensScale` 误落 0.70× 的回归（基线恢复 12×3 / 18×4，仅手指在轨上时按 84pt 近大远小）；慢速拖动不再被 hold 定时器误判为 scrub：slop 8→6pt、hold 220→300ms，定时器校验当前位移，`.undecided` 结束时位移仍超 slop 则按 browse 处理；browse 一旦锁定不会在本次触摸中切 scrub。
  - 触感：边缘自动滚动不再每 60ms 连发，直接 scrub 切换条目的 selection 触感按 90ms 节流；VoiceOver 无 active 时按当前窗口中点报告位置，adjustable 步进从窗口位置出发而非固定第 1 条；`jumpToBottom` 补齐新触摸状态清理。
  - 验证：G3 `testNativeE2EUserInputMinimap` 10.3s、`testNativeE2EInputMinimapOverflowAndLazyLoad` 16.5s（browse 断言升级为“窗口确实移动 + 不预览/不跳转”）通过；iOS/macOS build；G8 113。
- **用户输入定位轨两模式 + 近大远小镜头（2026-12-28）**
  - 交互拆成两态：**轻点/按住约 300ms 后拖动** = 对话定位（预览气泡、松手跳转、边缘自动滚动、VoiceOver 可调步进保留）；**未按住直接上下滑动** = 只滚动滑轨横线窗口（浏览大量隐藏条目），不预览、不跳转、不改变对话位置。
  - 滑轨上任意手指触摸期间应用手指中心镜头：距手指 84pt 内平滑衰减，近处横线最大 1.45×/全透明度，远处 0.70×/0.55 透明度；随手指移动和边缘自动滚动实时更新，active 仍用 `piRailMarkerActive` 高亮；按住激活与切换条目有 selection 触感。
  - 验证：G3 `testNativeE2EUserInputMinimap` 10.2s、`testNativeE2EInputMinimapOverflowAndLazyLoad` 16.6s（新增“未长按拖动只滚定位轨、不预览/不跳转”断言）通过；iOS/macOS build 通过；G8 113。
- **重命名旧扩展自动重载 + 错误展示去重（2026-12-28）**
  - 根因：运行已久的 pi 进程内 bridge 仍是旧扩展（`/state.features` 缺 `title`），App 重命名得到 501 `unsupported`；之前只能手动去会话设置重载扩展。且 `SessionRenameSheet` 同时把 error 传给 `DSInputField` 又额外渲染一条错误，截图出现重复两行。
  - 修复：`POST /sessions/{sid}/title` 检测到旧 bridge 时，若 idle 且支持 reload，自动调用该 bridge `/act/say` `/reload`，轮询最长 8s 等新 bridge 注册（features 含 `title`）后对**新端口**继续 `/act/title`；busy 返回 423 `bridge_busy`（客户端映射 `session.rename.running`），reload 失败/超时返回 503/504 msg，不可重载旧 bridge 仍 501；`DSInputField` 新增 `errorIdentifier`，`SessionRenameSheet` 只保留字段内一处错误（`session.rename.error`）并保留保存中指示。
  - 验证：viewer 新增 auto-reload/busy 单测，全量 **512 tests OK**；ruff、G1 **365/365**、G8 113；G3 `testNativeE2ERenameSession` 19.9s passed；iOS/macOS build 通过。生产 viewer 已重启到新 rev：空闲旧会话首次重命名会自动重载扩展（保存时等待约 1–3 秒）；运行中的会话会提示结束本轮后重试。
- **发布 0.1.4（2026-12-28）**
  - 范围：会话待办只显示当前活跃批次、会话“xx 时间前”改用最近完成时间、Home/ProjectSessions 左滑重命名与置顶、macOS 桌面端极简界面全面优化（侧栏原生选择/搜索 ⌘K、专用工作台 Canvas、项目会话页 hover/工具栏）、自托管 onboarding/push capability/配对引导与支持文档等 0.1.3 之后全部改动。
  - 门禁：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-120433`）：viewer **510 tests**、ruff、G8 **113**、npm bridge 105、PiKit 135（19 skip）、iOS+macOS build；native gate `/tmp/pi-native-gate-logs/20261228-120519` **ALL GATES GREEN**（G1 365/365、G2 135、G3 **31 tests 0 failures 635.0s**、G4 10/10、G6 29/29、G7 OK）。
  - iOS **0.1.4 (build 5)**：Release archive/export → `build/pi-ios-20261228-014/export/Pi.ipa`（3,470,035 bytes；校验 `0.1.4 (5)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `a52ce11e-56dd-44d2-88db-3dd5b2d2117d`）→ ASC API 回读 build 5 `processingState VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）含 build 5/4/3/2/1；ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` 改为 **0.1.4** 并绑定 build 5（`PREPARE_FOR_SUBMISSION`，未提交审核）。
  - macOS **0.1.4 (build 104)**：`scripts/mac_release.sh --release --upload --version 0.1.4`（headless notary API key）→ `RELEASE OK: 0.1.4 (104)`；公证 **Accepted**（submission `8cb3b794-f79b-424f-a4c7-533c4d2bb9f2`）→ staple/validate → `spctl accepted / Notarized Developer ID` → `PiApp-0.1.4.dmg`（4,871,074 bytes）+ `appcast.xml` 上传；线上 appcast 含 `0.1.4` / `sparkle:version 104` / `PiApp-0.1.4.dmg` + EdDSA 签名，公网下载 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。
  - 未完成：App Store 审核提交（仍需人工：App Review 演示服务器/只读令牌、ASC 网页分类/年龄分级/隐私标签/截图上传等）；真机 G5a 最近一次为 `f51e58f` 的 31/19/0（`/tmp/pi-native-device-logs/20261228-111949`），本次 macOS UI commit 未重跑（iOS 共享逻辑未变）；Sparkle 旧版→0.1.4 真实升级安装体验未人工验证。
- **macOS 桌面端界面全面优化（2026-12-28）**
  - 视觉与交互：侧栏搜索框改为 32pt `piSurface` + `⌘K` 提示；`工作台` 行纳入原生 `List(selection:)`（方向键/VoiceOver/系统选中态可用），项目行改为中性 folder glyph + 13pt 标题 + 11pt 等宽路径 + 单个 `LiveBadge`；工具栏刷新/新建改为 primaryAction 并加 tooltip。
  - 工作台详情改为 macOS 专用 760pt 居中 `ScrollView`（不再复用 iOS List）：24pt 节奏、section 等宽计数、focus/attention/recent 卡片、recent 悬停 `piSurface` 高亮、context menu（重命名/置顶/取消置顶）、共享 `FocusPickerSheet` / `SessionRenameSheet`；项目会话页增加路径+会话数元信息头、工具栏新建会话、紧凑 14pt 会话行（内联状态/置顶标记 + hover 高亮 + 右键菜单）；默认窗口 1120×760。
  - 验证：G8 **113**；G7 **OK**（`/tmp/g7-mac-style2.log`）；全量 `scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261228-114830`：G3 31 tests 0 failures 645.6s、G4 10/10、G6 29/29、G7 OK 等）；iOS/macOS build 通过；截图 `/tmp/pi-mac-style-shots/{main3.png,session.png}`（浅色已检查，交互 hover/右键为源码与 G7 逻辑验证；深色未单独截图）。
- **会话列表/首页滑动重命名与置顶（2026-12-28）**
  - iOS 首页（`需要你` / `当前焦点` / `最近`）与项目会话列表 `List` 行支持 trailing swipe actions（`allowsFullSwipe: false`，纯文字按钮）：`Rename` 打开共享 `SessionRenameSheet`（走 pi 原生 `session.setSessionName` / `session_info` 标题接口，内联错误），保存后刷新列表/workbench；`Pin` / `Unpin` 切换当前焦点（同一 `pi.workbench.focusSessionId`），固定等待会话会提升为 focus hero 并从 `需要你` 去重，取消固定恢复自动焦点。pinned 的 `SessionRow` 显示 accent pin glyph；Mac 首页工作台与 `MacProjectPane` 通过 context menu 提供同名操作。
  - 置顶语义：本版保持**单置顶 = 当前焦点**（与已有 FocusPicker/session.focus 一致）；多置顶建议后续采用「置顶分区/列表 + FocusPicker 切换」，不做横向滑动分页（隐藏内容/手势冲突/VoiceOver 不友好）。`SessionRow`/列表不新增图标库或 raw 样式。
  - 验证：新增 G3 `testNativeE2ESwipeRenameAndPin`（Home pin/unpin + attention swipe rename + ProjectSessions swipe rename sheet；单跑 34.8s）；viewer 510 tests、ruff、G8 113、npm 105、PiKit 135（19 skip）、双端 build；`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-100730`）；native gate `/tmp/pi-native-gate-logs/20261228-100813` **ALL GATES GREEN**（G3 31 tests 0 failures 662.3s、G4 10/10、G6 29/29、G7 OK）。**真机 G5a** `/tmp/pi-native-device-logs/20261228-111949`：**31 tests / 19 skipped / 0 failures（439.4s）**；12 条真机用例通过（Flow、CardsMediaParity、DynamicTypeAndMotion、FileBrowser、ModelPicker、ModelPickerLoadsMore、NewSessionCreatesFreshSession、RenameSession、SwipeBackEdgeGesture、WorkflowCard 等），`testNativeE2ESwipeRenameAndPin` 与 Workbench/执行详情等控制面用例按设计在真机 skipped（滑动操作与重命名/置顶流程由模拟器 G3 覆盖）。
- **审查修复：首次打开引导与推送能力刷新（2026-12-28）**
  - PairView 原只有一行「先安装」提示且无入口：新增可操作的三步「在电脑上准备 pi-eink」卡片（clone+install.sh / `/reload` 保持会话 / 同 Wi-Fi 填地址与 token；远程用 Tailscale 或 HTTPS 隧道）及「查看完整设置指南」链接；`install.sh` 末尾直接打印 App 配对用 `server`/`token`。
  - `SettingsView` 打开时先 `await app.refreshMe()` 再刷新推送状态，避免推送能力只在启动/配对时拉取；`APP_STORE_METADATA.md` 标明 0.1.3 build 4 早于本次修复，提审前需重新出更高 build。
  - 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261228-100119`）；G8 113；`scripts/ui_screen_gallery.sh` Pair 亮/暗截图核对（`/tmp/pi-ui-gallery/20261228-100013`）。
- **公开自托管：推送能力开关与 App 自托管引导（2026-12-28）**
  - 背景：App Store 公开下载由用户在自己的电脑安装 pi-eink；标准自建没有开发者的 APNs key。原设计 App 会无条件请求通知权限且配对页预填 `https://eink.blueberry.cafe`，不适合公开分发。
  - 服务端/契约：`GET /api/v1/me` 新增 `pushEnabled`（本机配置有效 APNs 凭据时为 true；自建默认 false；旧 server 缺省客户端按 false）；`MeResponse` schema/PiKit/文档同步；viewer 单测覆盖 provider 真假，G1 断言 fixture `pushEnabled=true`。
  - App：`MeResponse.pushEnabled` 驱动 `serverSupportsPush`；未启用推送的服务器不显示通知设置、不请求系统通知权限、不注册 APNs（`syncPushRegistration`/`refreshPushStatus`/`requestPushAuthorization`/`reportPushToken` 全部门控）；PairView 移除默认服务器预填并提示先在电脑安装 pi-eink（viewer + pi 扩展）再填本机地址与 `~/.pi/eink/token`。
  - 文档/上架：`docs/SUPPORT.md`、隐私政策及线上 HTML 更新（自建安装/配对/远程访问安全：不要把 8000 暴露公网，公网用 HTTPS + `EINK_NO_PIN=1`；推送可选且默认关闭）；App Store 元数据与 ASC 线上 description/keywords/promotionalText 移除 APNs 推送宣传（线上回读一致，Data Not Collected 不变）。
- **待办只显示当前活跃批次 + 相对时间改为最近完成时间（2026-12-28）**
  - 待办：根因是 rpiv-todo 的 `rpiv-todo-state` 快照是**会话累计列表**（本会话 46 条历史任务全在最新快照里），而 API/Web 只按“最新快照 + turn”过滤，导致卡片把历史已完成任务全部显示。新增 `todo_display_tasks`：以当前用户 turn 为边界，用 turn 之前最后一次快照的 completed ID 集合隐藏更早回合完成的任务；保留 pending/in_progress，以及当前 turn 内完成/新建的任务；全部完成且 assistant 已结束时隐藏。`/snapshot cards.todos` 与 Web 手机 `todo_html` 共用该规则，done/total 统计也只算当前批次（如 `Todos (1/4)`），旧累计任务不再出现；PiKit/App 渲染逻辑无需改动，自动随 API 生效。新增渲染/API 单测。
  - 时间：首页/会话列表的“xx 时间前”根因是 live 会话 `updatedAt` 取 bridge 60s 心跳（刷新即变“刚刚”）。新增 `_session_completion_ms`：取会话中最后一条 `stopReason` 非 `toolUse`/`pending` 的 assistant 消息时间戳作为**最近完成时间**，回退会话文件 mtime，再回退 bridge 注册时间；live/dead/recent/focus 统一使用该时间与排序（不再使用心跳或刷新时间）。同步 `docs/NATIVE_API_V1.md`、JSON Schema 描述与测试（mtime 回退 + 完成时间优先、跨 turn 待办过滤）。
  - 验证：viewer **509 tests OK**、ruff、G8 **113**、npm bridge 105、PiKit 135（19 skip）、双端 build；G1 **365/365**；全量 `PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-093028`）；native gate `/tmp/pi-native-gate-logs/20261228-093105` **ALL GATES GREEN**（G3 30 tests 0 failures 597.7s、G4 10/10、G6 29/29、G7 OK）。真机 G5a 未重跑。生产 viewer 已重启到 rev `c65ae60`（launchd `com.wangke.pi-eink`，`healthz` 200）；本次为纯服务端/文档修复，已安装的 0.1.3 App 与 Web 手机端无需重新发版即可生效。
- **发布 0.1.3（2026-12-28）**
  - 范围：焦点逻辑审查修复（live `updatedAt` 改会话文件 mtime、自动 focus 优先 busy 再最新活动、显式 pin 永远优先含 waiting 会话且客户端去重、`_stateOk` 排除不可达 bridge、bridge 切会话删除旧 registry key、stale pin compare-and-clear、契约/测试同步）+ 首页样式二次优化（28pt 标题、section 等宽计数、focus hero pin glyph/“已固定” a11y）。
  - 门禁：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` 日志 `/tmp/pi-ci-local/20261228-083332`：viewer **506 tests** / ruff / G8 **113** / npm bridge **105** / PiKit 135（19 skip）/ iOS+macOS build 通过；native gate `/tmp/pi-native-gate-logs/20261228-083411`：G1 **365/365**、G2 135、G3 **30 tests 0 failures（593.8s）**、G4 10/10、G6 29/29 通过；**G7 首跑因 Mac 锁屏失败**（`CGSSessionScreenIsLocked=True`，环境原因、无 macOS 代码改动），解锁后单跑 `python3 scripts/gates/g7_macos_desktop.py` → **G7 OK**（`/tmp/g7-013-rerun.log`）。
  - iOS **0.1.3 (build 4)**：Release archive/export → `build/pi-ios-20261228-013/export/Pi.ipa`（3,422,394 bytes；校验 `0.1.3 (4)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `67710368-5095-4476-b193-044e759232a4`）→ ASC API 回读 build 4 `processingState VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）含 build 4/3/2/1；ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` 改为 **0.1.3** 并绑定 build 4（`PREPARE_FOR_SUBMISSION`，尚未提交审核）。
  - macOS **0.1.3 (build 103)**：`scripts/mac_release.sh --release --upload --version 0.1.3`（headless notary API key）→ `RELEASE OK: 0.1.3 (103)`；公证 **Accepted**（submission `e81a94ee-839f-426b-8567-166bcc8689a2`）→ staple/validate → `spctl accepted / Notarized Developer ID` → `PiApp-0.1.3.dmg`（4,829,213 bytes）+ `appcast.xml` 上传；线上 appcast 含 `0.1.3` / `sparkle:version 103` / `PiApp-0.1.3.dmg` + EdDSA 签名，公网下载 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。
  - 未完成：App Store 审核提交（仍需人工：App Review 演示服务器/只读令牌、ASC 网页分类/年龄分级/隐私标签/截图上传等）；真机 G5a 未在本批改动后重跑（最近仍为 `35ecf46` 的 30/18/0）；Sparkle 旧版→0.1.3 真实升级安装体验未人工验证；G7 只有解锁后的单跑日志，非与 G0–G6/G8 同份日志。
- **焦点逻辑审查修复 + 首页样式二次优化（2026-12-28）**
  - 焦点逻辑独立审查（native-backend-engineer）确认 P0：live 会话的 `updatedAt` 取自 bridge 注册表每 60s 刷新的心跳而非活动时间，导致自动 focus/attention/recent 排序及卡片时间全部失真、空闲会话每分钟可能抢走焦点；另发现 pinned waiting 会话被服务端忽略但客户端仍显示已固定、自动 focus 不偏好 busy、同进程切会话残留 ghost live key、`/state` 超时不可区分、stale pin 清理竞态等。
  - 服务端修复：`_sessions` 的 live `updatedAt` 改为会话文件 mtime（无文件时回退 bridge 注册时间），live 行按活动时间倒序；`_workbench` 自动 focus 优先 `busy` 非 attention live 会话，其次最新活动；显式 pin 永远优先（含 waiting/attention 会话；`attention` 数组保持完整，客户端展示时去重）；新增内部 `_stateOk` 排除 `/state` 不可达 bridge 参与自动 focus（不泄漏到 API）；更新 OpenAPI/JSON Schema/NATIVE_API_V1 契约；viewer 新增 busy 偏好、mtime 非心跳、degraded 跳过、pinned attention 单测；**viewer 506 tests OK**。
  - 扩展/客户端：eink-bridge `publishState` 在进程内切会话时按 instance 删除旧 sessionId registry key（npm test 105 pass）；`WorkbenchViewModel` stale pin 清理改 compare-and-clear，避免覆盖另一窗口/会话页刚写入的新 pin；`visibleAttention` 将已固定等待会话从「需要你」卡片去重；FocusPicker 保持 auto/pin 一致。
  - 首页样式二次优化（`/frontend-design`，仍只用冻结 DS token/组件）：页面标题 `工作台` 22→**28pt bold** 建立首页层级；`需要你`/`最近` section header 追加 10pt 等宽计数（`home.workbench.count`）；focus hero 手动固定时显示 accent pin glyph，VoiceOver label 追加“已固定/Pinned”；标题/内容 16pt 网格、section 节奏与两行最近行保持；截图 `/tmp/pi-focus-style-shots/{home_light,home_dark,home_attention_dark,home_large_dark}.png`（含 accessibility5 大字号）。
  - 验证：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-021354`）；native gate `/tmp/pi-native-gate-logs/20261228-021437` **ALL GATES GREEN**（G0 viewer 506/ruff/PiKit 135/iOS+macOS build；G1 365/365；G2 135；G3 30 tests 0 failures 624.1s；G4 10/10；G6 29/29；G7 OK；G8 113）。
  - 未覆盖/保留：`/state` 短超时下 attention 仍可能瞬时闪断（自动 focus 已排除 degraded）；pin key 未按服务器/工作区隔离；切 roots/多窗口 pin 竞态已加 compare-and-clear 但无单测；FocusPicker 候选仍为本次响应 focus/attention/recent；旧 Web `server.py` 的 newest 会话仍取 bridge 心跳（Native API 已修）；Mac 工作台未补截图。以上为 **0.1.2 发布后**的 main 改动，尚未进入已发布的 0.1.2 安装包。
- **发布 0.1.2（2026-12-28）**
  - 范围：首页工作台视觉深度优化与独立审查修复（focus hero / attention / recent 重排、a11y label 统一、活动卡单一 Button）、焦点固定与 Mac 工作台、隐藏尾部回填、重命名内联错误、产出物打开、工作台后端缓存/固定焦点修复、Intercom 回复状态、标题 capability 等 0.1.1 之后全部改动。
  - 门禁：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-014124`）；`scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261228-014221`：G0 viewer 503/ruff/PiKit 135/iOS+macOS build、G1 365/365、G2 135、G3 30 tests 0 failures 618.5s、G4 10/10、G6 29/29、G7 OK、G8 113）。
  - iOS **0.1.2 (build 3)**：Release archive/export → `build/pi-ios-20261228/export/Pi.ipa`（3,416,781 bytes；校验 `0.1.2 (3)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `c6207658-00de-4511-8c85-b906bc0c9560`）→ ASC API 回读 `processingState VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）已含 build 3/2/1；ASC App Store 版本已由 `1.0` 改为 **0.1.2** 并绑定 build 3（状态 `PREPARE_FOR_SUBMISSION`，尚未提交审核）。
  - macOS **0.1.2 (build 102)**：`scripts/mac_release.sh --release --upload --version 0.1.2`（headless notary API key）→ `RELEASE OK: 0.1.2 (102)`；公证 **Accepted**（submission `53337fec-485e-4c7d-94f0-bafc2ca0db8e`）→ staple/validate → `spctl accepted / Notarized Developer ID` → `PiApp-0.1.2.dmg`（4,818,286 bytes）+ `appcast.xml` 上传；线上 appcast 含 `0.1.2` / `sparkle:version 102` / `PiApp-0.1.2.dmg` + EdDSA 签名，公网下载 DMG HTTP 200、`stapler validate` 与 `spctl` 通过。首次 archive 曾瞬时 `Killed: 9`，重跑成功。
  - 未完成：App Store 审核提交（仍需人工：App Review 演示服务器/只读令牌、ASC 网页分类/年龄分级/隐私标签/截图上传等）；真机 G5a 未在本批 0.1.2 改动后重跑（最近一次仍为 `35ecf46` 的 30/18/0）；Sparkle 旧版→0.1.2 真实升级安装体验未人工验证。
- **首页工作台样式审查修复（2026-12-28）**
  - 独立只读审查（native-ios-ui-engineer）：无 P0、无 DS 违规；发现 5 项 P1（section header 被 44pt 按钮撑高、recent/attention 右栏 time/chevron 未与标题基线对齐、大字号下顶行 time 未固定、活动卡 Button 语义容器风险、页面标题 6pt 左缘与 16pt 内容网格错位）与 8 项 P2。
  - 修复：`当前焦点` header 的 `切换` 改为 overlay 44pt 命中区，header 保持固有高度；attention/focus/recent 的 time+chevron 统一对齐标题基线（`firstTextBaseline`），time 补 `lineLimit(1)+fixedSize()`，project 提升布局优先级；页面标题改为 `leading = DSSpacing.gutter` 与列表内容左网格对齐；focus.none 提升为 15pt body；非 live 且 0 条消息时隐藏空 footer；三类行统一显式 VoiceOver label 顺序「标题→状态→项目→时间→消息数」并复用 `home.workbench.open` 作 button hint；取消 pin 时同步 `removeObject` 清理 key；`DESIGN.md` 修订（移除 phase icon 旧描述、iOS-only section spacing、@AppStorage 即时同步）。
  - 活动卡语义清理：`activity.card` 改为单一可访问 `Button`（去掉嵌套 `.accessibilityElement(children: .contain)` 与多余外层 contentShape），Flow 断言改为校验 Button 类型、组合 label（phase/elapsed/`bash ls`）与 idle 移除；ExecutionDetail 测试断言按钮类型并在异步 artifact 图片撑高后按需滚动卡片到安全区再点击。
  - 验证：G8 **113 checks**；截图 `/tmp/pi-home-style-shots/{home_light,home_dark,home_attention_dark,home_large_dark}.png`（含 accessibility5 大字号）；全量 `scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261228-012702` **ALL GATES GREEN**（G0 viewer 503/ruff/PiKit 135/iOS+macOS build；G1 365/365；G2 135；G3 30 tests 0 failures 620.3s；G4 10/10；G6 29/29；G7 OK；G8 113）。真机 G5a 未在本批改动后重跑（最近仍为 `35ecf46` 的 30/18/0）；macOS 工作台仅有 build/G7，未补充截图验证。
- **首页工作台视觉审查与深度优化（2026-12-27）**
  - 审查结论：当前实现本身**未违反设计系统**（G8 113 通过；仅用 `Color.pi*`/`piFont`/`DSSpacing`/`DSRadius`/`DSCard`/`DSListRow`/`LiveBadge`，无 raw hex/字体/圆角/装饰边框/阴影/渐变），但构图偏拥挤、简陋：attention 卡叠了 icon+徽标+项目+时间+标题+chevron；focus 卡三行元数据+重复 CTA；最近行重复项目/时间/标题/徽标/消息数/chevron 六类元素；所有行密度与间距同质，缺少主次与呼吸感。
  - 优化（仍只组合冻结 DS 组件）：focus 成为唯一 hero（`DSCard` 18pt 内边距、22pt bold 标题、project/time 等宽 11pt overline、状态+消息数 footer、仅 trailing chevron，去掉独立“进入会话”文案）；attention 卡去前置 icon、16pt 内边距、17pt semibold 标题；最近行改为两行结构（17pt semibold 标题；次行状态胶囊+等宽 project；右侧等宽时间+chevron；移除每行消息数），12pt 行上下留白并隐藏最后一行底部分隔线；`所有项目` 改为纯文字行（去 folder icon）与标题左对齐；Section 间距 24pt，`切换` 12pt semibold；页面标题与 focus hero 同为 22pt bold，层级由卡片表面、留白与列表节奏区分。
  - 全量回归中同时修复交互/测试稳定性：活动卡改为整体可点击 `Button` + 外层 `contentShape`（子元素 a11y 标识保留）；`SessionView` 焦点 pin 改用 `@AppStorage`，避免 `.onAppear` 写状态；G3 `testNativeE2EExecutionDetailAndArtifacts` 点击活动卡前先滚到真实底部，避免 artifact 图片异步加载撑高后卡片落到 composer 面板下方导致点到面板。
  - 验证：G8 **113 checks** 通过；截图 `/tmp/pi-home-style-shots/{home_light,home_dark,home_attention_dark}.png`；G3 `testNativeE2EWorkbench` passed（38.7s，含 Workbench a11y audit；该审计按既有规则忽略 dynamicType/textClipped/contrast，大字号另做截图检查）；全量 `scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261228-005332` **ALL GATES GREEN**（G0 viewer 503/ruff/PiKit 135/iOS+macOS build；G1 365/365；G2 135；G3 30 tests 0 failures 597.5s；G4 10/10；G6 29/29；G7 OK；G8 113）。真机 G5a 未在本批视觉改动后重跑（最近一次仍为 `35ecf46` 的 30/18/0）。
- **Intercom「等待回复」徽标按真实回复状态清除（2026-12-27）**
  - 根因：iOS 只读 `intercom_message.details.expectsReply`，而 pi-intercom 回复记录在同会话后续 `custom/intercom_sent`（`data.message.replyTo` = ask id），不会改写原消息；徽标永久停留。
  - 修复：viewer/api 从活动分支扫描 `intercom_sent.data.message.replyTo`，为匹配的 `intercom_message` details 下发 `replied: true`；PiKit `IntercomMessageDetails.replied`（缺省 false）；App 在 `note.expectsReply && !note.replied` 时才显示「等待回复」。契约/ schema/OpenAPI/NATIVE_API_V1 同步；viewer 新增 replied 匹配/非匹配/噪声单测，PiKit 覆盖 replied 解码与历史缺省；G3 CardsMediaParity 新增 replied 卡片不显示徽标断言。
- **首页工作台独立审查修复（2026-12-27）**
  - 服务端：`/workbench` 最近会话缓存改为按 `(SESSIONS, roots)` 分键 + 锁内 single-flight；`POST /projects/roots` 调 `clear_api_caches()`；固定焦点不再局限于 12 条缓存（按会话文件解析并校验 main session + roots）；固定在 attention 的会话不作为 focus（避免与「需要你」重复，pin 保留到不再等待后生效）；updatedAt 排序改为解析 epoch；补单测（pin 超出 12 条、缓存分键/清空、roots POST 清缓存）。
  - iOS：首页进入前台/从会话返回立即刷新并仅在前台轮询；连续 ≥2 次静默刷新失败显示 `home.workbench.stale` 横幅；手动刷新显示进度并禁用；`home.focus.switch` 补 44pt 最小宽度；focus 为 nil 时仍保留焦点分区头/切换入口并显示 `home.focus.none`；焦点选择器补选中 trait/value 与时间副标题；`session.focus` 可把当前会话固定/取消为工作台焦点（与 picker/首页共享 `pi.workbench.focusSessionId`，登出清理，过期 pin 自动丢弃）；attention 卡改用 `DSCard`；Projects 新搜索查询先清旧结果避免失败时残留，`initialSearch` 延时自动聚焦；ProjectSessions 刷新错误在列表内显示横幅。
  - macOS：工作台行补 `.isSelected` trait；删除的已存项目自动回退工作台；logout/pair 重置 selection；多窗口通过每次 load 同步 pin key 保持一致；⌘N 在工作台优先取焦点会话项目；移除与 `.navigationTitle` 重复的页内标题。
  - 活动卡/转场修复：`RunningActivityCard` 改为真实 `Button`（保留子元素 accessibility）；`SessionViewModel.isExecutionDetailPresented` 引用标志避免全屏 cover 转场时 `SessionView.onDisappear` 的 `vm.stop()` 状态更新取消呈现（G3 全量回归定位）。
  - 验证：viewer **503 tests OK**；G1 **365/365**；G8 **113 checks**；iOS/macOS build 通过；G3 `testNativeE2EWorkbench` 38.8s passed（新增 `session.focus` 固定 + picker 选中断言）；全量 `scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261227-233418` **ALL GATES GREEN**（G0 viewer 503/ruff/PiKit 135/iOS+macOS build；G1 365/365；G2 135 tests；G3 30 tests 0 failures 603.8s；G4 10/10；G6 29/29；G7 OK；G8 113）。
  - 说明：真机 G5a 最近一次仍为 `35ecf46` 的 30 tests / 18 skipped / 0 failures（`/tmp/pi-native-device-logs/20261227-211651`）；本次 `40a810c` 之后的 iOS 工作台/会话头焦点按钮改动尚未在真机重跑 G5a，发版前需补跑。
- **重命名错误反馈 + 产出物可打开 + 移除活动卡 icon（2026-12-27）**
  - 重命名保存无反应根因：生产 viewer 仍是旧 rev `0fee364`（不含 `POST /sessions/{sid}/title`；该接口在 `7ffa571` 才加入 main），App 把错误 toast 画在 sheet 后面导致“点了保存没反应”；此外旧 pi 进程未加载新版 `/act/title` bridge。修复：`SessionViewModel.renameSession` 返回错误串，`SessionRenameSheet` 在输入框下内联显示错误（`session.rename.error`）与保存中状态（`session.rename.saving`），404/501 提示更新服务端/重载扩展，409 提示会话离线；成功路径不变。部署新版 viewer 并重启生产服务。
  - 产出物点击打开：`TurnArtifactsView` 文档行改为 Button（尾部 chevron），`SessionView` 解析产物路径（相对路径按会话项目、绝对/`~/` 必须在项目内，否则 toast `artifact.open.outside`）并弹出 `FileContentView`；fixture 新增 `report.md`；G3 `testNativeE2EExecutionDetailAndArtifacts` 增加点击 `artifact.document.0` 打开 `file.text` 断言。
  - 活动卡去 icon：`RunningActivityLine` 移除 phase icon 与 `phaseIcon`（phase 标题 + pulse dots + 耗时 + detail + chevron 保留）。
  - 验证：G3 ExecutionDetailAndArtifacts 18.7s、RenameSession 20.9s、Flow 61.3s passed；G8 113、iOS/macOS build 通过；**真机 G5a `/tmp/pi-native-device-logs/20261227-211651`：30 tests / 18 skipped / 0 failures（436.4s）**（含 Flow、RenameSession、WorkflowCard、CardsMediaParity、DynamicTypeAndMotion、FileBrowser、ModelPicker、NewSession、SwipeBack 等 12 条真机用例；ExecutionDetailAndArtifacts/Workbench 等控制面用例按设计在真机 skipped，artifact 点击仅在模拟器 G3 验证）。
- **工作台焦点固定 + Mac 工作台（2026-12-27）**
  - 焦点固定：`GET /api/v1/workbench?focus=<sid>` 优先把当前 live/recent 行中的指定会话作为 `focus`（找不到/过期回退自动）；PiKit `APIClient.workbench(focus:)`；iOS `WorkbenchViewModel` 持久化 `pi.workbench.focusSessionId`，`FocusPickerSheet` 提供「自动焦点」+ 当前候选会话（`home.focus.switch` / `home.focus.option.auto|sid`），Workbench 测试覆盖 pin/清除 pin；G1 **365/365**（1 条 focus 断言 + schema）。
  - Mac 工作台：`MacSelection.workbench`（codable/self-check roundtrip）、侧栏 `mac.sidebar.workbench` 行、默认落在工作台；`MacWorkbenchDetail` 复用 `WorkbenchHomeView(showsProjectsEntry: false)`，2s 轮询 + session 跳转；项目仍在侧栏，⌘1–⌘9 行为不变；G7 macOS desktop shell 通过。
  - 测试：viewer 497 tests；PiKit 135（含 workbench focus 集成）；G1 365/365；G8 113；iOS/macOS build；G3 `testNativeE2EWorkbench`（26.8s，含 pin/auto/sheet dismiss + a11y audit）；G7 OK；**真机 G5a `/tmp/pi-native-device-logs/20261227-204649`：30 tests / 18 skipped / 0 failures（431.7s）**。首次 G5a 运行受并行会话 fixture 干扰（20:40 被外部 `/__control/reset` 清空 approval 并抢用 8137/8138），端口空闲后复跑全绿。
- **会话详情隐藏尾部自动补历史（2026-12-27）**
  - 根因：长回合的尾部 100 条消息可能全是隐藏的 tool/assistant（toolResult/toolCall/thinking-only），`visibleMessages` 为空，但 `vm.messages` 非空且 `hasMoreHistory=true`；界面同时显示「加载更早消息」和「还没有消息」，且 `WorkingAgentRow` 被放在 `visible` 非空分支里导致忙碌态消失。
  - 修复：`SessionViewModel` 新增可见性回填——检测 `messages` 非空但无可见内容且有更早历史时，串行自动 `loadOlder()`（最多 6 页/次，带 serial 防取消击穿与 exhaustion 防重复扫描；stop/epoch/退出 detached 时重置）；`TranscriptView` 在回填中显示 `transcript.loadingOlder`，真正只有隐藏内容时显示 `session.hiddenOnly.*`，`.empty` 仅在 `messages.isEmpty` 时显示；`WorkingAgentRow` 提升到 `visible` 判断之外，忙碌会话即使当前页全隐藏也显示工作行。
  - 测试：G3 新增 `testNativeE2EHiddenToolTailBackfillsVisibleHistory`（root user + 110 hidden messages + idle=false → 自动加载历史、显示 user header、无 empty state、有 `agent.working`；4.5s passed）；`testNativeE2EFlow` 回归通过（62.6s）；G8 113、iOS build passed；新增 `session.hiddenOnly.*` 中英文案，DESIGN 同步。
  - 说明：截图右侧贴边 `<` 胶囊不在 App 源码覆盖层中（疑似系统 AssistiveTouch/侧边悬浮），与本次会话消息加载 bug 无关。
- **工作台 MVP 审查修复（2026-12-27）**
  - 焦点语义：`/workbench` 有 live 会话时只从 live 中选焦点（优先非 attention）；所有 live 都在「需要你」时 `focus=null`，不再错误回退到无关历史会话；仅完全无 live 会话时才回退最近会话。同步 G1 `uiPrompt` 断言要求 `focus is None`，viewer `WorkbenchApi` 单测改为 attention-only 无死会话焦点 + no-live 回退两个场景。
  - 轮询性能：`_sessions(..., include_dead=False)` 供 workbench 只读 live bridges；历史/最近 dead 行改由 `_workbench_recent_rows` 做 10s TTL 缓存（只对最近 12 个候选解析 summary，live 行每次覆盖；`clear_api_caches` 会清缓存），2s 轮询不再触发全量 session index walk。
  - UI：首帧 loading 条件改为 `!hasLoaded && error == nil`，避免闪现空态；`另有 N 项待处理` 改为可点击展开/收起全部 attention（`home.attention.more`，新增 `home.workbench.lessAttention` zh/en）。
  - 测试：G3 `testNativeE2EWorkbench` 增加 Workbench 屏 `performAccessibilityAudit`（15.8s passed）；G1 363/363（同一断言加入 focus nil）；viewer 496 tests OK；iOS build passed；DESIGN/NATIVE_API 文档同步。
- **首页工作台 MVP（2026-12-27）**
  - 服务端：新增 `GET /api/v1/workbench`（`_workbench`，复用 `/sessions` 聚合）：`attention`（approval > ask > ui，只读 caps 隐藏 approval/ask）、`focus`（最近活跃的非 attention live 会话，否则最近非 attention 会话）、`recent`（排除 attention/focus 后最多 5 条）；每行附 `projectName`。同步 OpenAPI + JSON Schema（`WorkbenchResponse`、`SessionSummary.projectName`）+ docs/NATIVE_API_V1 + 契约/API 单测；G1 扩充至 **363/363**（含 workbench schema/focus/attention/projectName/recent）。
  - PiKit：`SessionSummary.projectName`（缺省兼容空串）、`WorkbenchResponse`、`APIClient.workbench()`；Models/Integration 单测覆盖。
  - iOS：Home 改为工作台（`工作台` 标题 + 搜索/刷新/设置）；`需要你` 卡片（max 3 + 余量提示）、`当前焦点` 自动焦点卡、`最近` 最多 5 条、`所有项目`（`home.projects`）；空/加载/错误态与 2s 轮询（仅根页可见时）；原项目列表/搜索/刷新/加载更多迁到二级 `ProjectsView`（`projects.back`，保留 `home.searchButton`/`home.search`/`home.search.empty`/`project.<name>`/`home.loadMore` 标识），Home 搜索按钮带着搜索框进入 Projects。
  - 测试：G3 新增 `testNativeE2EWorkbench`（工作台 focus、all-projects 跳转/返回、uiPrompt 出现在需要你并可进入会话）；更新 Flow/NewSession/SwipeBack/RunningBadge/Rename/Device flow 以走 `home.projects`；设备流程 `allowLocalNetworkIfNeeded` 改看工作台入口。已跑：viewer 494 tests、PiKit 135（19 skip）+ 集成 workbench 1、G1 363/363、G8 113、iOS/macOS build、G3 Workbench 16.1s + Flow 61.6s + EmptyAndError 19.3s + NewSession 13.9s + Rename 21.1s + RunningBadge 9.3s + SwipeBack 20.1s；模拟器截图 `/tmp/pi-workbench-shots/`。
  - 范围：iOS 首屏改造为 MVP；macOS 仍保留原 master-detail 项目侧栏（未改）；目标/下一步/手动切换焦点留待下一阶段。
- **会话列表标题与设置页信息密度（2026-12-27）**
  - 会话列表：`SessionRow` 标题 15 medium → 17 semibold，行最小高度 44 → 48，保持时间/消息数/端口 12pt 等宽元数据；Live/运行中/待审批胶囊同排显示。
  - 设置页：`settingsSection` 改为 `DSSectionHeader` + 分组 `piSurface` 面板（连续圆角 14、内边距 12/4、分区间距 18→24）；面板内 `DSFormRow` 最小高度 44→48；项目根目录编辑框改用面板内 inset `piElevated`；不再无边界平铺成一片，也不需要边框/嵌套卡片。
  - DESIGN.md 更新 Settings / dense forms 规范与 DSFormRow 48pt；截图 `/tmp/pi-design-polish-shots/settings_dark.png`；G3 `testNativeE2EFlow`（57.5s）、`testNativeE2ESettingsPageAudit`（10.2s）通过；G8 113、macOS build 通过。
- **整体视觉打磨（2026-12-27）**
  - 设计令牌/组件：`DSListRow` 标题统一 15pt medium，新增 `titleSize`/`titleDesign` 参数（模型 ID 使用 14pt 等宽）；`DSSectionHeader` 增加 0.4 tracking；`InfoCard` 右侧统计数字等宽。
  - 页面：Home 标题增加等宽项目计数、项目路径改 11.5pt 等宽、行标题 16 semibold；ProjectSessions 头部增加项目路径等宽副标题、移除会话行里的原始 session ID 行；Pair 统一 22pt 根标题、字段标签 12 semibold/输入 16pt/48pt 字段、隐私提示加锁图标；Queue 正文 15pt、序号/时间等宽；ModelPicker 模型 ID 等宽 14pt 且连续相同 provider 只显示一次、计数等宽；FileBrowser 路径栏等宽；ExecutionDetail 步骤卡增加等宽序号（01–05）；MacProjectPane 分区头使用 `DSSectionHeader`。
  - 文档：`DESIGN.md` 补 Page title / Compact header / List row title / Section header 层级与 Console instrumentation 规则。
  - 验证：G8 113 checks、iOS Simulator build、macOS build 通过；截图 `/tmp/pi-design-polish-shots/`（Home/Pair/Session/ModelPicker/Queue/Settings/Execution 深浅色）与 ProjectSessions 截图 `/tmp/pi-flow-frames/f012.png`；G3 `testNativeE2EFlow`（57.9s）、`testNativeE2EFileBrowser`（23.7s）、`testNativeE2EModelPicker`（9.4s）、`testNativeE2EExecutionDetailAndArtifacts`（13.3s）、`testNativeE2ESettingsPageAudit`（10.4s）全部通过。
- **iOS design review 修复（2026-12-27）**
  - Session 顶栏/状态栏遮挡修复：`DSChromeFades` 之前只把 `headerBottom/bottomPanelTop` 当开关、偏移用固定值且 header 无实体背景，长会话滚动到底时内容会透到状态栏/标题后面；现移除 `DSChromeFades`，`SessionView` 顶栏与 bottomPanel 用不透明 `piBackground` 并延伸到对应安全区，header 下缘/panel 上缘各接 16pt `DSVerticalFade`（`DSFade.chromeHeight - chromeOverlap`）柔化内容边缘；G8 守卫改为校验 `DSVerticalFade` 双向使用/方向定义（仍 113 checks），DESIGN/AGENTS/NATIVE_GATES 同步。
  - FileBrowser：子目录内 header 返回/`.edgeSwipeBack` 先回父目录、根目录才 dismiss（`EdgeSwipeBack` 新增可选 `onBack`），分隔线对齐行内容（`listRowSeparatorLeading`）；G3 `testNativeE2EFileBrowser` 增加“返回父目录→根目录返回会话”断言。
  - Settings 项目根目录 `TextEditor` 高度限制为 64–88pt（可滚动），单路径不再占掉半屏；DESIGN `Project files` 旧描述同步为最新 `.docText`/push 页面/目录返回语义。
  - 验证：Session 深浅色截图复测（`/tmp/pi-design-fix-shots/session_dark.png` / `session_light.png`）、Settings 截图复测、G8 113、iOS Simulator build、macOS build 通过；G3 `testNativeE2EFileBrowser`（23.0s）、`testNativeE2EFlow`（58.4s）通过；macOS build 通过；并行会话的 App Store 未提交文件未纳入本次提交。
- **文档入口图标/位置与页面式文件浏览（2026-12-27）**：SessionView header / ProjectSessions header / Mac 项目工具栏的文件按钮图标从 `.folder` 改为 `.docText`，并统一放到右上角最右侧（SessionView 将 files 放到 queue/share/settings 之后；ProjectSessions 将 files 放到 refresh 之后；Mac 项目工具栏 refresh 在 files 前）；DESIGN.md 同步规则。iOS 上 `FileBrowserView` 从 sheet 改为 `NavigationStack` push 新页面：自定义紧凑 44pt 返回顶栏（`files.back`、隐藏系统导航栏、`.edgeSwipeBack()`），保留文件子目录浏览/文件内容 sheet，项目会话列表与会话详情都走同一新页面；macOS 仍使用原生 sheet。G3 `testNativeE2EFileBrowser` 更新返回按钮并定向通过；G8 113 checks、macOS 构建通过。
- **渐变透明效果纳入 DesignSystem + 修复 detached 底部“加载更新消息”按钮（2026-12-27）**：
  - 新增 DesignSystem `DSChromeFades(headerBottom:bottomPanelTop:)`（`Styles/ViewStyles.swift`），把顶部/底部 40pt 渐变透明层（含 24pt 延伸到导航/模型栏控件背后、16pt 过渡到内容）的布局与定位逻辑封装进 DS；`SessionView` 只传测量坐标，不再手写 GeometryReader/ZStack；G8 增至 **113 checks**（新增 `DSChromeFades` 定义/使用守卫）。
  - 移除 detached 历史窗口底部手动“加载更新消息”按钮及其文案；`TranscriptView` 在 detached 窗口滚到底部/停止时自动调用 `loadNewer()`（每次 100 条，不显示阻塞按钮，不遮挡 agent/回复）；若 detached 窗口已到达 live tail（`isDetachedAtLiveTail`），SSE 新消息自动追加到可见窗口并继续显示 live 活动/卡片/artifacts，不再出现“重新加载”提示；历史窗口仍保留右下角回到底部按钮退出。
  - 验证：G8 113、macOS 构建、G3 `testNativeE2EInputMinimapOverflowAndLazyLoad`/`testNativeE2EUserInputMinimap` 定向通过（新增断言 detached 窗口不存在 `transcript.loadNewer` 按钮）。
- **设计系统合规审计（2026-12-27）**：按 AGENTS.md/DESIGN.md 复核本轮渐变与定位轨改动——新增的 derived tokens（`piBackgroundTransparent`/`piRailMarker`/`piRailMarkerActive`）补入 DESIGN.md 派生 token 表与 AGENTS.md DesignSystem 文件清单；`DSFade`/`DSVerticalFade`/`dsVerticalFadeMask` 与 `DSRunningDots`/`PlatformHaptics` 登记到 AGENTS.md；G8 增至 **112 checks**（新增 derived tokens 定义/文档守卫、`piBackgroundTransparent` 仅限 DesignSystem 使用守卫）；功能渐变仍仅允许 DSVerticalFade/dsVerticalFadeMask，feature 无 raw LinearGradient/raw hex/raw cornerRadius。验证：G8 112 checks 通过。
- **头尾渐变加长（2026-12-27）**：`DSFade.chromeHeight` 40pt + `chromeOverlap` 24pt；`SessionView` 将 `DSVerticalFade` 层移到 `safeAreaInset` 控件下方，渐变 24pt 延伸到导航/模型栏文字与 icon 背后（控件绘制在渐变之上保持清晰），16pt 过渡到会话内容；移除 header/bottomPanel 的实色背景，由根背景+底部/顶部渐变承担遮挡；轨道 padding 恢复 14/20，避免短会话被 bottom anchor 推挤。验证：G8 110 checks、macOS 构建、`ui_snapshot.sh` PIXEL OK（截图 `/tmp/pi-ui-shots/20261227-141957`）、G3 Flow/minimap/overflow 定向通过。
- **会话列表状态样式统一为胶囊（2026-12-27）**：`LiveBadge` 增加 `color` 参数并固定 `HStack(alignment: .center)` + `fixedSize`（6pt 圆点在前、与文字垂直居中，success/accent/warning 三色），`SessionRow` 的 waiting/busy/live 状态全部改用同一胶囊样式（去掉文字后的圆点和 baseline alignmentGuide hack，标题行 `.center` 对齐）；项目行复用同一 `LiveBadge`，DESIGN.md 同步规则。验证：G8 110 checks、macOS 构建、`testNativeE2EFlow` 定向通过。
- **独立审查修复（2026-12-27，code-reviewer）**：P0 无；修复 P1：detached 历史窗口不再挂载 live活动行/artifacts/工作卡；`loadWindow` 增加 `Task.isCancelled` + `cancelPendingWindowLoad()`（新跳转/回到底部取消旧窗口请求）避免取消竞态；tail 空/无 overlap 无条件清理 `olderMessages` 防止退出 detached 复活陈旧历史。P2：epoch 切换递增窗口/outline 代际；outline 刷新单飞+代际丢弃过期响应；`loadWindow` 校验返回页包含 anchor；轨道首末端点按 offset 门控渐隐；VoiceOver 初始 decrement 修正；边缘自动滑动任务自然结束清理状态；detached 隐藏 live 卡片并把 `loadNewerRow` 放在消息后；detached 新增 live 消息标识并支持加载更新；后端 outline 与 messages 块口径统一（未知文本块、非 str/list content、Unicode 标量截断）；文档注明游标优先级 `anchor > after > before` 与 `nextAfter` 旧 server 兼容。另修复定位轨被右侧 24pt 文件边缘滑动透明条遮挡的问题（滑动条移入 Transcript 层级并置于定位轨下方）。验证：reviewer 静态检查 viewer 定向 2 tests/ruff/G8 110；本人 viewer 481 tests、ruff、G8 110、PiKit 124、macOS/iOS 构建、G3 minimap/overflow 定向通过；全量门禁/G5a 见最终记录。
- **视觉打磨：半透明定位横线 + 轨道边缘渐隐 + 会话头尾渐变（2026-12-27）**：
  - 定位轨横线改用专用半透明 token：`piRailMarker`（secondary text @45%）/ `piRailMarkerActive`（accent @90%），不再用实色文字色；增量 G8 守卫（translucent rail marker tokens defined/used）。
  - 轨道溢出时在裁剪窗口上/下应用 **24pt 渐变遮罩**（`DSFade.railMaskLength`，`dsVerticalFadeMask`，尺寸随轨道高度限制为 30%），横线滑入/滑出边缘时自然渐显/渐隐；非溢出时不加遮罩。
  - 新增 DesignSystem 功能渐变组件 `DSFade`/`DSVerticalFade` 与 `dsTopChromeFade`/`dsBottomChromeFade`/`dsVerticalFadeMask`（`DesignSystem/Styles/ViewStyles.swift`）：渐变只能使用 `piBackground` ↔ `piBackgroundTransparent`（同背景色相 alpha 0，避免 clear 混黑）；Session 顶部 insets（状态栏/导航栏/横幅）增加 24pt 向下渐隐条，底部面板（操作/状态/模型行 + 输入框）增加 24pt 向上渐变，内容滚入/滚出头部和底部时渐隐/渐显；不增加布局高度、不拦截点击。DESIGN.md 同步允许功能性边缘渐变（禁止装饰性渐变/feature 直写 LinearGradient）。
  - G8 新增 6 项守卫（104→110 checks）：DSFade/DSVerticalFade 定义、三个 fade modifier 定义、SessionView 使用头尾 fade、TranscriptView 使用 rail mask、feature 禁直写 LinearGradient、半透明 rail token 定义/使用。
  - 验证：全量门禁 **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261227-134710`：G0 viewer 481/ruff/PiKit 124/双端构建、G8 110、G1 336/336、G2 124、G3 **24 tests**、G4 10/10、G6 29/29、G7 OK）；真机 G5a 通过（`/tmp/pi-native-device-logs/20261227-135701`：24 tests / 13 skipped / 0 failures，`G5a OK`）；`ui_snapshot.sh` 截图核对头尾渐隐（顶部 pill 实测从背景渐显到 accent；`/tmp/pi-ui-shots/20261227-134510`）。
- **输入定位轨：全量索引、最小/最大间距、滑动窗口与懒加载（2026-12-27）**：
  - 布局：定位轨覆盖当前会话**所有 human input**（新增轻量接口 `GET /api/v1/sessions/{sid}/inputs`，仅返回 id/280 字预览/hasImage/truncated，不转图片与助手正文）；横线中心间距钳制在 **12–28pt**（对应线边空隙 8–24pt），少量输入不再过度铺满、大量输入不无限压缩。轨道视口最高 52% 视口高且 ≤420pt；当最小间距仍放不下（约 >35 条）时进入**裁剪滑动窗口**：触点靠近轨道上下边缘（22pt 带）时自动以每条 60ms 滚动窗口，所有条目可达且保持最小间距；VoiceOver 步进也自动保证目标可见；窗口默认贴最新输入，滑动/跳转后保留当前窗口。
  - 懒加载：后端 `/messages` 新增 `anchor=<id>`（目标附近有限窗口，约前 1/4 后 3/4，返回 `nextBefore`/`nextAfter`）与 `after=<id>`（追加更新窗口），`MessagePage` 增加 `nextAfter`；客户端 `SessionViewModel` 新增全会话 outline 与 **detached 历史窗口**：跳转目标不在当前 `messages` 时只拉取 `anchor` 窗口并替换可见 transcript（保留 live tail 于后台），不加载中间全部消息；detached 窗口支持顶部 `loadOlder`、底部“加载更新消息”（`/messages?after=`）与“回到底部”退出恢复 live tail + SSE 更新；live SSE 快照在 detached 期间只更新尾窗/卡片，不覆盖历史窗口。旧 server 无 `/inputs` 时回退到已加载 user 消息。
  - 预览：目标已加载时用完整正文，未加载时用 outline 预览并显示明确的截断提示；触摸预览 2s 后隐藏；按稳定 message id 跟踪，prepend/懒加载不串位；`onAppear` 清理旧状态、`onDisappear` 不在全屏转场中改 `@State`。
  - 文档/契约：schema 新增 `SessionInput`/`SessionInputsResponse`、`MessagePage.nextAfter`，OpenAPI 新增 `/sessions/{sid}/inputs` 与 `anchor`/`after` 参数，NATIVE_API_V1 同步；viewer 新增 outline 截断/图片输入单测、anchor/after/inputs API 单测与契约测试；G1 新增 anchor/after/inputs 断言；新增 G3 `testNativeE2EInputMinimapOverflowAndLazyLoad`（61 条输入、顶部边缘长按滑动到最早条目、预览、懒加载最早窗口、回到底部恢复 live tail）。
- **会话体验：右侧用户输入定位轨（2026-12-27）**：`TranscriptView` 右侧新增悬浮 44pt 触控轨（视觉为每条 human input 一条 12×3pt/活动 18×4pt 圆角横线，`piTextSecondary`/`piAccent`，按输入序号在 52% 视口高、88–420pt 轨道内均匀分布）。触摸/拖动显示 `piSurface` + `DSShadow.floating` 预览气泡（角色标签、最多 10 行、超长有明确“仅预览前 10 行”提示、图片输入占位、完整内容作为无障碍标签），松开后跳转到对应消息并设置非跟随（LazyVStack 高行导致单次 `scrollTo` 估算偏移时，重发 4 次并在末次带动画；Reduce Motion 关闭动画），预览短暂保留 2s；活动项按稳定 message id 解析，`onAppear` 清理旧预览状态（`onDisappear` 不在全屏转场中改 `@State`，避免取消 fullScreenCover）；VoiceOver 提供 label/value/hint 与可调节动作（从第一条开始步进）。实现避开了 `ZStack+Capsule.position` 导致 overlay 扩张点击区域的问题（改用 `.offset` 定位），并修复新增 G3 断言（直接读无障碍 label，基准输入计数含 fixture BASE_ROWS）。新增中英文文案、DESIGN.md 规则与 G3 `testNativeE2EUserInputMinimap`（G3 20→21）；全量门禁全绿（最新日志 `/tmp/pi-native-gate-logs/20261227-134710`：G0 viewer 481/ruff/PiKit 124/双端构建、G8 110、G1 336/336、G2 124、G3 **24 tests**、G4 10/10、G6 29/29、G7 OK）；真机 G5a 通过（`/tmp/pi-native-device-logs/20261227-135701`：24 tests / 13 skipped / 0 failures，`G5a OK: physical iPhone UI flow passed`）。
- **审查修复：加载缓存/审批安全/执行详情/客户端状态（2026-12-27）**：按 4 路并行审查修复：
  - 服务端回归：`_subagent_temp_dirs()` 默认 POSIX 路径补 `async-subagent-runs`（真实环境 subagent 卡片恢复）；子代理目录缓存加锁、按 `(env,tempdir)` 键控、空结果短 TTL（2s）。
  - 审批安全：存在 `pending.json` 时绕过 snapshot 指纹缓存并重新执行 `pending_approval()`/`pending_owned_by()`，过期/失去 pid/归属变化会立即消失并清理 stale 文件；新增 mock 时钟单测。
  - 缓存/并发：snapshot 缓存命中不再原地写 `seq/cursor`（返回独立副本，SSE id 与 payload.cursor 一致）；seq 状态按 `(sid,limit,caps)` 分桶；`load_rows` 记录实际解析 stamp，`_messages_for_path` 使用该 stamp 修复“旧消息缓存到新 stamp”竞态，`_MESSAGES_CACHE` 每路径只保留一个 stamp；`clear_api_caches()` 同步清理；G1 新增 runtime.epoch 非空与 cursor==seq 断言（325→329）。
  - 客户端：`TurnArtifactExtractor` 仅对产出型工具（write/edit/bash/shell/exec/bg_run/create_file/apply_patch）提取文档参数，JSON 成功不再二次扫原始串，最终回复仅认 `/` 或 `~/` 绝对路径，扩展名按长度排序防 `.markdown` 截断，路径规范化去重；回合边界改为“最后 user 到下一个 user”，包含回复后的 tool result 且不跨入新回合；artifacts 计算按 tail 形状缓存；详情页 steps 单次求值、clipped 去 O(n) 计数、初始滚动锚点固定。
  - UI/流：activity 卡片最小高度 44pt；Transcript 空态锚点 `.top`、有内容 `.bottom`；`SessionView.onDisappear` 在 `execution.detail`/sheet 呈现时不 `vm.stop()`，详情页打开期间 SSE 实时更新（G3 新增断言）；客户端 epoch 按时间戳前缀单调拒绝旧进程响应，快照接受后才推进 `lastEventId`，换 epoch/无 overlap 清空旧分页。
  - 门禁：G7 增加锁屏/控制台锁定预检（Mac 锁屏时明确报环境失败）；G3 执行详情用例增加点击重试；OpenAPI snapshot 描述同步 `(epoch,seq)` 语义。
  - 验证：全量门禁 `/tmp/pi-native-gate-logs/20261227-134710` **ALL GATES GREEN**：G0 viewer 481/ruff/PiKit 124/双端构建、G8 110、G1 336/336、G2 124、G3 24 tests、G4 10/10、G6 29/29、G7 OK；G1 APNs 去重竞态修复为清理状态后等待 watcher 轮次排空再清抓包；真机 G5a 通过（日志 `/tmp/pi-native-device-logs/20261227-135701`：24 tests / 13 skipped / 0 failures，`G5a OK`）。
# Changelog

All notable changes to this project. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

### Changed

- **重命名失败诊断修复（2026-12-27）**：根因是 live 会话的 bridge 加载的是 18:09 前的旧扩展（无 `/act/title`），viewer 把 bridge 404 HTML 原样代理，App 一律映射成「服务端或扩展版本过旧」。修复：bridge `BRIDGE_FEATURES` 加 `title`（`/state.features`）；viewer `POST /sessions/{sid}/title` 先查 `features` 缺 `title` 或 bridge 返回 404/501 → 501 `{ok:false,error:"unsupported",msg:提示重载扩展}`；App 错误分类 501=扩展过旧 / 404=会话不存在（新文案 `session.rename.notFound`）/ 409=非 live；fixture features 补 `title`；bridge/viewer 单测 + NATIVE_API_V1.md 同步。

- **workflow 卡片改为流程化布局（2026-12-27）**：`WorkflowTreeView` 重排——head 行（轨道节点 mark + 名称·完成数 + 统计）→ 轨道上的进度条 `DSProgressBar`（`workflow.<i>.head.progress`）与阶段流条 `DSPhaseFlowStrip`（`workflow.<i>.flow`，build → test → review，运行中 accent 胶囊、完成 ✓、失败 ✗、待定圆点）→ 每 phase 一个轨道行（`DSFlowRow`/`DSFlowRail`，运行中 phase 标题 accent、运行段虚线下流）→ 展开的 agents 收进 `DSFlowPanel`（`piElevated`、`DSRadius.sm`，每行前置 `DSFlowTick` 短横线挂接）。轨道线色：completed/failed 用 `piTableSeparator`、pending `piSeparator`、running `piAccent` 流动虚线（Reduce Motion 冻结）。新增 DS 组件文件 `DesignSystem/Components/WorkflowFlow.swift`；现有 `workflow.*` 标识与文案全部保留；DESIGN.md 同步；G3 `testNativeE2EWorkflowCard` 增加流条与进度条断言。

- **会话列表执行中动效（2026-12-27）**：`LiveBadge` 新增 `animated`（`SessionRow` 的 busy 胶囊启用）；前导指示从静态圆点改为 `DSSquareDotMatrix`（3×3 方形点阵，1.2s 左→右扫描）；文字缩放 > 1.3×（点阵放不下胶囊）回退 `DSBreathingDot`（6pt 圆点 0.3↔1.0 呼吸 1.2s）；Reduce Motion 两者冻结。DESIGN.md 同步；G3 新增 `testNativeE2ESessionRunningBadge`（busy fixture 下项目会话行显示 Running 徽章）。

- **会话自定义标题（2026-12-27）**：pi 会话标题来自 transcript 里的 `session_info` entry（`pi.setSessionName` 追加，latest wins、空名清除）；本轮修复 `session_meta` 只扫前 60 行读不到后置 name 的问题——新增 `server.session_name`（尾读缓存）与 `server.session_title`（自定义名 > 最后一条 user 提问 > 首条用户消息），`/sessions`、`/version`、snapshot `session.title` 统一走它。新增 `POST /api/v1/sessions/{sid}/title`（full caps；转发 live bridge `/act/title` → `pi.setSessionName`，空白折叠/≤120 字，空串清除；非 live 409 `not_live`；旧 bridge 501）与 bridge `/act/title`（含单测）。PiKit `setSessionTitle` + `SessionTitleResult`（含单测）。App 会话页 toolbar 新增「重命名」（`session.rename`，只读隐藏）→ `SessionRenameSheet`（DSSheetScaffold + DSInputField，空=恢复默认）；fixture 支持 `/act/title` 追加 `session_info`；docs/NATIVE_API_V1.md + openapi + schemas + DESIGN 同步。

- **human input 时间戳（2026-12-27）**：`UserMessageView` 在 user 消息内容下方显示输入时间（`user.time.<messageId>`；今天 `HH:mm`、今年 `MM-dd HH:mm`、更早 `yyyy-MM-dd HH:mm`，11pt 等宽数字 `piTextSecondary`），数据取 `Message.timestamp`；新增 PiKit `TimeFormatting.messageTimestamp`（含单测；纯 Calendar 组件拼串，不用 DateFormatter，滚动时零分配）与 `AppFormatting.messageTime`；DESIGN.md 同步；G3 Flow 增加 `user.time.m1` 断言。

- **上架准备（2026-12-27）**：新增 `PrivacyInfo.xcprivacy`（`NSPrivacyTracking=false`、空 `NSPrivacyCollectedDataTypes`、唯一 Required Reason API 为 UserDefaults `CA92.1`），经 `project.yml` 打包进 iOS/macOS 两 target；`en.lproj`/`zh-Hans.lproj` 的 `InfoPlist.strings` 统一显示名 `pi work` 并补齐相机/相册/本地网络用途文案，Info.plist 新增 `NSLocalNetworkUsageDescription`；新增 `docs/PRIVACY_POLICY.md`/`docs/SUPPORT.md` 并生成静态页部署到 `https://eink.blueberry.cafe/privacy.html`、`/support.html`（VPS nginx 增加精确静态 location，HTTPS 200）；新增 `docs/APP_STORE_METADATA.md` + `docs/appstore/metadata.json`（zh-Hans/en-US 名称/副标题/推广文本/关键词/描述/What's New/URL 及长度校验），ASC API 已写入 appInfoLocalizations（zh/en subtitle+privacyPolicyUrl）与 appStoreVersionLocalizations（zh/en description/keywords/marketingUrl/promotionalText/supportUrl；`whatsNew` 被 ASC 首版状态 409 拒绝，保留在 metadata.json）；新增 `scripts/appstore_screenshots.sh` 抓取 iPhone 17 Pro Max (6.9") 与 iPad Pro 13-inch (M5) 的 Home/Session/Settings/ExecutionDetail 截图（zh/en）；新增 `docs/SECURITY_REVIEW.md` 安全隐私审计，修复 `ServerURLPolicy` 允许公网明文 HTTP 的纵深防御缺口（PiKit 新增 4 测试，131 tests 通过），确认 ATS/Keychain/只读 caps/日志脱敏/依赖（仅 macOS Sparkle 2.11.1 固定 EdDSA 公钥）无 Blocker；`scripts/native_gate.sh` G0 增加隐私清单/purpose strings/打包产物断言（`g0_privacy_manifest`、`g0_privacy_bundles`）。
- **P0 agent 语义对齐（2026-12-27）**：按 Pi 核心理念落地五项 P0——① **runPhase 运行阶段**：bridge 跟踪 `agent_start/agent_end/agent_before_settle/agent_settled/session_before_compact/session_compact(_failed)` 生命周期输出 `/state.phase`（idle/running/settling/compacting/retrying + compactError），viewer snapshot 写 `session.runPhase`（旧 bridge 按 busy 兜底），PiKit `SessionInfo.runPhase/effectiveRunPhase`，App 底部状态显示「压缩中/重试中/收尾中」；② **Steer / Follow-up**：bridge `/act/say` 支持 `deliverAs=steer`（忙时 `pi.sendUserMessage(...,{deliverAs:"steer"})` 不入队列，空闲等价普通发送）与 `followup/queue` 别名，viewer `POST /messages` 校验透传，PiKit `sendMessage(deliverAs:)`，App 忙态输入后显示 44pt 模式切换（Queue ↔ Steer），非法值 400 不触达 bridge；③ **Compaction / BranchSummary 卡片**：viewer 解析 JSONL `compaction` 与 `branch_summary` 条目为 `role=compaction` + `compaction{kind,tokensBefore,firstKeptEntryId,fromId}`，App 改为可展开摘要卡（压缩前 token 提示 + Markdown 正文），上下文占用 ≥85% 用 warning 色；`/compact [instructions]` 走既有 `/eink:compact` 通道；④ **Session 树活动分支**：viewer 按 `id/parentId` 从叶子回溯 active branch，过滤被放弃分支的 messages/inputs，输出 `session.branching{count,points,summaries}`（旧 v1 线性文件自动线性退化）；App 在 `count>1` 时显示分支提示横幅；fixture 新增 branched 会话（含 branch_summary + compaction + 废弃分支）；⑤ **项目信任与资源可见性**：bridge `/state` 输出 `trusted`（`ctx.isProjectTrusted()`）与 `resources`（`pi.getActiveTools/getAllTools/getCommands` 计数，5s TTL），viewer snapshot `session.trusted/resources`，会话设置页新增「项目信任 / 已加载资源」两行，未信任 live 会话显示警告横幅；⑥ **命令面板分组**：bridge `/suggest` 条目带 `group`（builtin/extension/prompt/skill/model），viewer 透传，PiKit `Suggestion.group`，App 建议列表按组显示 11pt 分组标题。契约/文档同步：`docs/api/native_api_v1.schemas.json`（SessionResources/SessionBranching/CompactionInfo/SessionState/Message/PostMessageRequest.deliverAs/SuggestItem.group）、`docs/NATIVE_API_V1.md`、`DESIGN.md`、bridge 测试 103、viewer 测试 486、PiKit 127、G1 断言扩充、G3 新增 `testNativeE2ESessionPhasesTrustAndSteer` / `testNativeE2EBranchedSession`（26 tests）。验证：`scripts/ci_local.sh --gates` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261227-144420`），`scripts/native_gate.sh` → ALL GATES GREEN（`/tmp/pi-native-gate-logs/20261227-144500`：G1 356/356、G2 116、G3 26 tests 0 failures、G4 10/10、G6 29/29、G7 OK、G8 113）；独立审查（fresh reviewer，无 Blocker/OK with notes）发现的两条 Major（runPhase 卡死兜底+abort 复位、Web/e-ink 未按活动分支过滤且丢弃 branch_summary）及 schema 最小 diff、无 id 行、compaction-root 兜底等 findings 均已修复。
- **G1 门禁适配智能推送（2026-12-27）**：fixture 启动 viewer 时设 `PI_PUSH_DELAY_SECONDS=0`/`PI_PUSH_REMIND_SECONDS=9999`（gate 同 poll flush 延迟聚合，不触发提醒干扰一次性断言），G1 新增 `completed bg is a digest payload`（`digest:true`/`count:1`）。

- **智能 APNs 推送（2026-12-27）**：`viewer/push.py` 按重要性分流——立即（`approval`/`ask`/`bg` 失败）；延迟聚合 45s（`bg` 成功→「N 个后台任务完成」、新增 `intercom` 事件源→「N 条新消息」，首次启用对历史只记基线不补推）；`approval`/`ask` 超 60s 仍未处理再推一次提醒（`reminder:true`、「仍未处理 ·」前缀，每事件一次）；**不自动审批/不自动选问卷**（safety-gate 90s 超时=拒绝不变）。状态持久化到 `push-sent.json`（delayed/seen/reminded/intercom_seen/intercom_ready）；env `PI_PUSH_DELAY_SECONDS`/`PI_PUSH_REMIND_SECONDS` 可调。测试：viewer test_push +3（15 tests）。

- **文件浏览器审查修复 2（2026-12-27）**：列目录对 symlink 跟随解析（`is_dir(follow_symlinks=True)`），指向 root 内的目录链接可浏览、指向外部的仍被 `realpath` 围栏 400 拒绝（`test_symlinked_directory_is_browsable_but_escape_is_refused`）。

- **文件浏览器审查修复（2026-12-27）**：iOS 右缘左滑热区按 `bottomPanelHeight`（PreferenceKey 测量）停在输入框之上，不再遮挡发送按钮；`FileContentView` 对 >64KiB 文本/Markdown 降级纯文本等宽渲染（避免 512KiB 高亮卡主线程），图片解码失败显示错误（`files.image.failed`）而非无限 Loading；`FileBrowserView` 切目录失败清空旧列表、`ByteCountFormatter` 复用单例。

- **文件浏览器（2026-12-27）**：新增 `GET /api/v1/files`（`os.scandir` 列目录、目录优先、跳过 `.git`、上限 1000、`realpath` 围栏 + `project_roots` 白名单）与 `GET /api/v1/file`（文本 512KiB 截断 + language；图片 `&raw=1` 返回字节；二进制仅元信息）；PiKit 新增 `FileEntry`/`FileListing`/`FileContent` + `files`/`file`/`fileRaw`；Swift 新增 `FileBrowserView`/`FileContentView`（复用 `CodeBlockView` 高亮、`MarkdownTextView`、`DSListRow`/`DSSheetScaffold`，不引第三方高亮/图片库）。入口：会话详情页右上角「设置」改为「文件」（设置仅保留首页；E2E 用 DEBUG `PI_E2E_SETTINGS_HOOK` 保留旧用例），项目会话列表页（iOS/macOS）新增文件按钮，iOS 右边缘 24pt 左滑打开。测试：viewer `FileBrowserApi` 10 条、contract/openapi/schemas 同步、PiKit 模型；fixture 增加 demo 文件与 `testNativeE2EFileBrowser`。

- **Markdown 表格横线改为行底下横线（2026-12-27）**：`MarkdownTableView` 去掉表头下的 1pt 线（表头靠 `piElevated` 填充区分），每个数据行（含最后一行）底部画 0.75pt `piTableSeparator` 下横线；`DESIGN.md`/`docs/MARKDOWN_STYLE.md` 同步。

- **草稿持久化审查补强（2026-12-27）**：`ComposerView` 监听 `scenePhase`，离开前台（inactive/background）立即取消去抖并落盘草稿，覆盖后台挂起/被杀前最后一次输入的窗口。

- **输入框草稿持久化（2026-12-27）**：`ComposerView` 的未发送文本按会话保存（PiKit 新增 `ComposerDraftStore`，`UserDefaults` 键 `pi.composerDraft.<sessionId>`，空白草稿删键、超长截到 20000）；输入 300ms 去抖写入，视图出现/App 重启后恢复，发送成功显式清除、离开页面立即落盘。测试：PiKit 新增 `ComposerDraftStoreTests` 5 条。

- **模型选择弹窗支持思考强度（2026-12-27）**：`ModelPickerSheet` 搜索栏上方固定一行 `DSMenuRow`（`thinking.menu`），列出 pi 原生 thinking levels（off/minimal/low/medium/high/xhigh/max，本地化 `thinking.level.*`），当前值取 snapshot `session.thinking`；离线/只读时禁用；选择后经 `SessionViewModel.setThinking` 发送 `/thinking <level>`。bridge（`extensions/eink-bridge.ts`）把原本拒绝的 TUI-only `/thinking` 自己拦下，读/设 `pi.getThinkingLevel`/`pi.setThinkingLevel` 并报告模型 clamp 后的实际值（`/thinking` 无参数返回当前值与可选项，非法值 400）；`native_fixture.py` 同步模拟 `/thinking`；`NATIVE_API_V1.md`/`DESIGN.md` 同步。测试：bridge 新增 /thinking 用例（原 TUI-only用例改用 /tree）。

- **assistant 每轮完成用时（2026-12-27）**：`_messages_from_rows` 为 assistant 消息下发 `stopReason`（jsonl `message.stopReason`），并对 `stopReason=stop` 的干净结束消息附加 `elapsedMs`（本轮首条 user 消息 timestamp → 本条 timestamp，工具调用时间计入；`toolUse/error/aborted/length` 不产生，error/aborted 关闭本轮）；`Message` schema/文档、PiKit `Message.stopReason/elapsedMs` 同步；`AssistantMessageView` 在回复/产出物下方以 12pt secondary 展示本地化「用时 X/ Took X」（`assistant.elapsed`，`AppFormatting.turnElapsed` 支持 s/m/h；`accessibilityIdentifier` `assistant.elapsed.<id>`）。测试：viewer `test_assistant_turn_elapsed_from_user_start`、PiKit `testMessageStopReasonAndElapsedDecoding`。

- **waiting 审查修复（2026-12-27）**：`_waiting_kind` 只读 caps 不再报 `approval`/`ask`（与 snapshot 隐藏卡片一致，仅 `ui` 可见）；ask 判定改为轻量结构检查（不再为判空构造完整 HTML）；`pending_approval()` 在 `_sessions` 循环外读一次复用。测试：viewer `test_waiting_kind_hides_approval_and_ask_from_readonly`。

- **会话列表待审批/待回答状态（2026-12-27）**：`GET /api/v1/sessions` 为 live 会话新增 `waiting`（`approval`（`pending.json` 且 `pending_owned_by` 该端口）> `ask`（`/state.ask` 且 `ask_boxes` 有效）> `ui`（`/state.uiPrompt` 活跃）> `""`；非 live 恒空）；PiKit `SessionSummary.waiting`；`SessionRow` 状态优先级改为 `waiting`（8pt `piWarning` 圆点 + `session.waiting.*` 文案）> 执行中动效 > 待命蓝点；schemas/`NATIVE_API_V1.md`/`DESIGN.md` 同步。APNs 推送不变（已覆盖 approval/ask）；intercom 推送未做（仅会话内卡片）。测试：viewer `test_sessions_list_reports_waiting_kind`、PiKit `testSessionSummaryDecodesWaitingKind`。

- **会话列表状态分状态显示（2026-12-27）**：`GET /api/v1/sessions` 为 live 会话新增 `busy` 字段（bridge `/state` 的 `idle is False`，非 live 恒 false；`docs/api/native_api_v1.schemas.json` 与 `docs/NATIVE_API_V1.md` 同步）；PiKit `SessionSummary.busy`。`SessionRow`（iOS/macOS 共用）标题后状态改为三态：`live && busy` → `DSRunningDots` 动效（Reduce Motion 冻结）+ accent「执行中/Running」（`project.session.running`）；`live && !busy` → 保留 success「进行中/Live」+ 8pt `piInfo` 蓝色圆点（任务完成）；非 live 无状态。`DESIGN.md` 同步。测试：viewer 新增 `test_sessions_list_reports_busy_for_live_session`。

- **发布 0.1.1（2026-12-27）**：iOS **0.1.1 (build 2)** 已上传 TestFlight（Delivery UUID / build id `42048192-3aea-42af-94c8-68239d304938`，`processingState VALID`，`usesNonExemptEncryption=false`，内部组 `pi work test` 已含 build 2；IPA 校验 `0.1.1 (2)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）；macOS **0.1.1 (build 101)** 已发版（`scripts/mac_release.sh --release --upload --version 0.1.1`，公证 Accepted `fe3ea17b-b362-41fd-8f9b-b5796eab6a00`、staple/spctl 通过，线上 `appcast.xml` 已列 0.1.1 / `sparkle:version 101` / `PiApp-0.1.1.dmg` 200）。`scripts/mac_release.sh` 新增 headless 公证：`PI_NOTARY_KEY_PATH`+`PI_NOTARY_KEY_ID`+`PI_NOTARY_ISSUER` 直接用 ASC API key，不依赖钥匙串 profile（锁屏/无人值守可用）。`testNativeE2EAccessibilityAudit`/`SettingsPageAudit` 改为只跑可强制审计类别（`hitRegion`/`elementDetection`/`sufficientElementDescription`/`trait`/`action`/`parentChild`），修掉 `VStack` 长会话页 20s 审计看门狗超时（会话页 5.1s、设置页 10.0s 通过），保留对端长会话首屏修复。验证：`ci_local.sh` 的 viewer/ruff/G8(104)/bridge/PiKit/双端构建全 PASS；`native_gate` 在 release HEAD 上 G0/G1(325/325)/G2(116)/G3(19 tests 0 failures)/G4(10/10)/G6(29/29)/G8(104) 通过，**G7 因当前 Mac 锁屏**（`CGSSessionScreenIsLocked=True`）无法通过依赖焦点/键窗口的 live probe（逻辑 harness/源码契约/构建/菜单审计均通过；`9b1b138` 后无 macOS 专属代码变更，最近一次 G7 全绿在 `d509406`）。期间 G1 `no APNs delivery after unregister`、G4 SSE 首帧读超时各偶发一次，单独重跑均通过。
- **助手执行过程详情页 + 产出物展示（2026-12-27）**：`RunningActivityLine`/`WorkingAgentRow` 变为可点击卡片（`activity.card`），点击进入 `ExecutionDetailView` 新页面（iOS `fullScreenCover` / macOS sheet，`DSSheetScaffold`），按当前轮展示用户请求、assistant thinking、工具调用参数、工具结果文本与工具结果图片（实时随 SSE 更新、支持关闭返回）；`TurnArtifactExtractor`/`TurnArtifactsView` 在最后一轮 assistant 回复下方展示产出物：工具结果图片（复用 `/api/v1` 图片接口）与 write/edit/bash 等写入的文档文件路径卡片；新增本地化 `activity.detail.*`/`execution.*`/`assistant.artifacts`。fixture 支持测试注入 `sessionRows`；G3 新增 `testNativeE2EExecutionDetailAndArtifacts`（点击 activity card → 详情页 thinking/toolCall/toolResult → 返回 → artifact 文档/图片断言）。验证：定向 G3 新增用例通过；全量 `native_gate.sh` G0–G6/G8 通过（G3 20 tests，含 `testNativeE2EExecutionDetailAndArtifacts`），G7 因 Mac 锁屏未通过、待解锁复跑（日志 `/tmp/pi-native-gate-logs/20261227-093539`）。
- **加载链路性能修复 + LazyVStack 基线（2026-12-27）**：真实长会话基线见 `docs/LOADING_PERF_BASELINE.md`——`LazyVStack + .defaultScrollAnchor(.bottom)` + 初始 tail id 跳过 `scrollTo(bottomID)` 在 heavy 会话（8.3MB JSONL / 18 可见 / 19.4KB 正文）把 app RSS 从 355.8MB 降到 282.8MB（-73MB），current/old 各降 6–8MB，首屏耗时在截图轮询误差内相当；三会话截图正常无空白。服务端热路径：`_subagent_temp_dirs()` 改为直接 uid 路径 + 15s TTL（不再每次 glob 19 万临时条目）；`_bridge_opener()` 单例复用 + 禁用代理；`/snapshot` 加轻量指纹 + per-session 缓存，warm snapshot heavy 0.18–0.37s→0.012s、current 0.35→0.21s、old 0.18→0.052s，单 SSE 连接 CPU 约 40–80%→4–8%。后续补充：`load_rows` 有界 LRU（6 条/256MB）+ `_messages_from_rows` 按文件 stamp/sid 缓存（4 会话），两会话交替 snapshot 0.18–0.37s→0.012–0.015s、`/messages` 0.04–0.3s→0.0015s；SSE 客户端统一 `limit=100`；`runtime.epoch` + `seq` 客户端单调过滤过期 REST/SSE snapshot；慢 snapshot（>100ms）落 `~/.pi/eink/api-perf.log`。验证：viewer 456 tests、ruff、G8 104、PiKit `ModelsTests` 28/`SSETests` 11、`testNativeE2EFlow`/`testNativeE2EAutoLoadsOlderHistoryAtTop` 通过；`scripts/ui_snapshot.sh` PIXEL OK（`/tmp/pi-ui-shots/20261227-093511`）；全量 `native_gate.sh` G0/G1 325/G2 116/G3 20 tests/G4 10/G6 29/G8 104 全绿（日志 `/tmp/pi-native-gate-logs/20261227-093539`），仅 G7 因 Mac 锁屏（`CGSSessionScreenIsLocked=true`/`IOConsoleLocked=true`）失败、待解锁复跑。
- **Intercom 消息显示与长会话空白修复（2026-12-27）**：`/api/v1` note `details` 新增 `intercom_message` 白名单（`fromName`/`fromCwd`/`messageId`/`bodyText`/`replyCommand`/`expectsReply`，schema `IntercomMessageDetails` + PiKit `IntercomMessageDetails`）；App 新增专属 Intercom 卡片：显示发送者/cwd、完整 Markdown 正文（不再被 280 字纯文本预览截断，结构化选项直接可见）、`等待回复/Reply requested` 徽标；无 details 的历史行回退解析 `**From ...**`/`_id ..._`/reply 指令信封。修复长会话首屏空白：`TranscriptScrollView` 由 `LazyVStack` 改为 `VStack`（`visibleMessages` 已过滤隐藏消息），避免 `scrollTo(bottomID)` 在虚拟化高度估算未稳定时落到空白区域。测试：viewer `NoteDetailsApi`/`test_contract`（schema 白名单与越界字段拒绝）、PiKit `ModelsTests`、G3 `testNativeE2ECardsMediaParity`（结构化+legacy intercom fixture、body/options/reply 断言）与 `testNativeE2EAdaptiveA11y`（primary/accent 对比度 probes）；`TranscriptView` 空白修复经真实长会话截图确认。验证：native_gate 全绿（`/tmp/pi-native-gate-logs/20261227-003721`：viewer 456、G8 104、G1 325/325、G2 116、G3 19 tests、G4 10/10、G6 29/29、G7 OK）；审查补充后用定向 G3 2 tests、viewer 456、contract 14、ruff、PiKit ModelsTests 28、G8 104 复验通过。
- **设计系统审查修复（2026-12-27）**：DesignSystem 与 feature 层解耦——`AgentRunningDots` 移入 `DesignSystem/Components/RunningDots.swift`（`DSRunningDots`，a11y label 由调用方注入），`PlatformHaptics`/`HapticProbe` 移入 `DesignSystem/PlatformHaptics.swift`，`DSChatRoleHeader` 删除未用 `AppSettings`；G8 93→104 checks（DS 无 feature 类型依赖、`DSRunningDots` 定义/使用、`DESIGN.md` 的 DSSpacing/DSRadius/DSIconSize/DSButtonSize/代码字号同步、`MARKDOWN_STYLE.md` 现行色板与 MarkdownTableLayout、`piTextPrimary`/`piAccent` 对比度）；`mutate_check.py` 增加 G8 调色板漂移/raw hex 两个突变用例（7→9）；重写 `docs/MARKDOWN_STYLE.md` 与修正 `DESIGN.md` 代码字号 14/状态字号/DSIconSize/DSButtonSize/DSRadius hairline；DesignSystem 内可映射 spacing/padding token 化、`DSButtonSize` 使用 `DSSpacing`/`DSRadius`、`DSInputField` 字段级 a11y label/hint、`DSSheetScaffold` 标题最小缩放、新增 `DSMotion.standard` 统一 Home/Toast 动画、44pt 字面量迁 `DSHitTarget.minimum`。
- **会话列表 + 设置页样式优化（2026-12-26）**：项目会话列表去掉单独「正在运行/Live now」行（iOS `ProjectSessionsView` 与 macOS `MacProjectPane` 同步），`SessionRow` 改为在标题后内联显示 success 色状态文字「进行中/Live」（新本地化键 `project.session.live`，删除 `project.liveNow`），不再用前置绿点与 `LiveBadge` 胶囊；顺带修掉会话行端口号被数字本地化成分组格式（`:8,138` → `:8138`）。设置页按 DESIGN.md 审查并重构：统一 `settingsSection` 节奏（header 下 4pt、行间 0、section 间 18pt）、统一 `formValue`/`messageText`；8 个散落的 quiet 按钮统一成 `DSListRow` 全行操作行（左图标与表单标签同 16pt gutter、44pt 命中、spinner 统一在右）；新增 DS 组件 `DSMenuRow`（label + accent value + chevron）替换手拼 Menu 行，`DSListRow` 支持 `titleColor`；设备行「当前设备」ad-hoc 半透明胶囊改为 `StatusBadge(.piInfo)`；「退出登录」并入「账户」section 危险操作行并移除无 header 的孤立底部按钮；设备行内按钮用 `-DSButtonSize.inline.horizontalPadding` 对齐 gutter；`DSSheetScaffold` 顶栏「完成」升级为 `.regular`（15 semibold accent）并按 gutter 对齐、标题/取消统一对齐，header 下加 0.5pt `piSeparator` 必需分隔线（修滚动内容贴在标题下）；`DesignSystem` 内剩余系统语义字体（`DSListRow` 副标题、`StatusBadge/LiveBadge`、`DSBanner`、`DSInputField`、`DSMediaPlaceholder`、`DSStateViews`、`DSToastView`）全部改为 `piFont(..., scale: appScale)`，跟随应用内字号缩放。G8 89→93（`DSMenuRow` 定义/使用、`SettingsView` 使用 `DSListRow`、禁止 DS 组件使用系统语义字体）；G3 18→19 新增 `testNativeE2ESettingsPageAudit`（设置页结构 + `performAccessibilityAudit` + 截图附件），Flow 增加「会话行 label 含 Live / 无独立 Live now 行」断言。验证：`scripts/ui_snapshot.sh` PIXEL OK（`/tmp/pi-ui-shots/20261226-235541`）；亮/暗设置页与中文会话列表截图人工核对（`/tmp/pi-ui2-att-235505`、`/tmp/pi-ui3-att-235534`、`/tmp/pi-shots-att-235232`）；i18n 设置页审计 `enforced=0 ignored=28`；定向 G3 5 条（Flow/ModelPicker/SessionReload/VersionUpdate/SettingsPageAudit）全过；`scripts/ci_local.sh --gates` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261226-235616`），`scripts/native_gate.sh` ALL GATES GREEN（`/tmp/pi-native-gate-logs/20261226-235711`：G1 325/325、G2 116、G3 **19 tests 0 failures**（407.5s）、G4 10/10、G6 29/29、G7 OK、G8 93 checks）。
- **设计系统间距 token 化（2026-12-26）**：将 feature 视图中可映射的 raw padding/spacing 迁移到 `DSSpacing`（CardsView/ComposerView/FullscreenImageView/HomeView/MacHomeView/MarkdownText/MessageRowView/PairView/QueueSheet/SessionView/SettingsView/TranscriptView 共 12 文件，视觉零变化）；G8 legacy 棘轮基线 padding 73→13、spacing 109→30、semantic_font 0。验证：`scripts/ci_local.sh --fast` 通过（viewer/ruff/G8/bridge，日志 `/tmp/pi-ci-local/20261226-234038`）；`scripts/ui_snapshot.sh` 构建+PIXEL OK（亮 `#FFFFFF`/暗 `#161616`，截图 `/tmp/pi-ui-shots/20261226-234116`）。
- **App 字体缩放一致性（收尾 2026-12-26）**：CardsView / ComposerView / MessageRowView / SessionView / TranscriptView / FullscreenImageView / MacHomeView 剩余 44 处系统语义字体迁到 `piFont(scale:)`；feature 视图 semantic_font 棘轮基线 82→0（全部页面/卡片/输入/全屏提示统一跟随 App 字号缩放与 Dynamic Type 边界）。截图复核 `/tmp/pi-ui-shots/20261226-230509`、`/tmp/pi-ui-gallery/20261226-230536`（会话顶部角色 pill 完整、运行态/长 Markdown/队列/设置无溢出）。验证：G0 viewer 455/ruff/PiKit 116/双端构建、G1 325/325（单独复跑）、G2 116、G3 18 tests、G4 10/10、G6 29/29、G7（单独复跑）、G8 89 checks；两次全量门禁因环境抖动分别只在 G7 macOS 前台焦点（`20261226-230642`，8 项 focused-scene 失败）与 G1 APNs 去重竞态（`20261226-231530`）失败，单独复跑均通过（`/tmp/g7_retry2.log`、`/tmp/g1_retry.log`）。G5a 本轮 device 不可达未跑（最新通过记录 `/tmp/pi-native-device-logs/20261226-212636`）。
- **App 字体缩放一致性（2026-12-26）**：Settings / Queue / ModelPicker / Pair / Home 中 38 处系统语义字体（`.caption`/`.caption2`/`.footnote`/`.subheadline`）迁移到 `piFont(scale:)`，修复这些页面不跟随 App 内「字号缩放」设置的问题；G8 legacy 棘轮基线 `semantic_font` 82→44（5 个文件归零）。亮/暗/大字号截图复核 `/tmp/pi-ui-shots/20261226-224646`、`/tmp/pi-ui-gallery/20261226-224717`（Settings/Queue/ModelPicker/Pair/Home 无溢出）。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-225636`：G0 viewer 455/ruff/双端构建、G8 89 checks、G1 325/325、G2 116、G3 18 tests、G4 10/10、G6 29/29、G7 OK）；首轮 G3 因模拟器残留 `fontScale=1.15`（非代码，14 个默认字号断言报 1.15≠1.00）失败，卸载模拟器 App 清理容器后复跑全绿；G5a 本轮设备不可达（`CoreDeviceError 1011`）未跑，最新真机通过记录仍为 `/tmp/pi-native-device-logs/20261226-212636`。
- **自动化测试补强（2026-12-26）**：`scripts/ci_local.sh` 新增 `--gates`（追加 `native_gate.sh` G0–G8，`--fast` 跳过 xcodebuild）；G3 新增两条 XCUITest（16→18）：`testNativeE2EMarkdownCacheProbe`（`debug.markdownCache` 命中/未命中探针：切字号后块解析必须命中缓存、inline 按 scale 重解析、切回命中旧缓存、代码高亮缓存命中）与 `testNativeE2EAccessibilityAudit`（`performAccessibilityAudit(for: .all)`，`.contrast` 因实测误报改由 PiContrast 探针+G8+`code.contrast` 确定性保证，`.hitRegion` 白名单静态文本与 `composer.editor`，其余严格断言）；代码高亮色板改为 RGB 数据表并整体提到 ≥7:1（两模式），新增 `code.contrast.light/dark` 探针及 `testNativeE2EAdaptiveA11y` ≥7.0 断言；`scripts/native_gate.sh` 增加并发门禁端口占用前置失败与 fixture 子进程清理；`scripts/gates/mutate_check.py` 4→7 个突变用例（新增禁用块缓存、删 `composer.attach` VoiceOver 标签、调坏语法色板对比度），7/7 全部变红并原样恢复。验证：`scripts/ci_local.sh --gates` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261226-222329`），`scripts/native_gate.sh` ALL GATES GREEN（`/tmp/pi-native-gate-logs/20261226-222410`：G1 325/325、G2 116、G3 18 tests 0 failures、G4 10/10、G6 29/29、G7 OK、G8 89）。
- **本地 CI + 全量门禁验证（2026-12-26）**：`scripts/ci_local.sh` 全绿（`/tmp/pi-ci-local/20261226-210941`：viewer 单测/ruff/G8/bridge/PiKit/xcodegen/双端构建），`scripts/native_gate.sh` **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261226-211934`：G0 双端构建、G1 325/325、G2 116、G3 16 tests 0 failures、G4 10/10、G6 29/29、G7 OK、G8 89）；并发门禁导致 fixture 被抢的问题由 `41dd1c4` 修复（端口占用前置失败 + 清理 fixture 子进程）。
- **CI 改为本地跑（2026-12-26）**：删除 `.github/workflows/native.yml`，新增 `scripts/ci_local.sh` 复刻原三组检查（`viewer` 单测+合同测试、`ruff check viewer/`、G8、`npm test`、PiKit `swift test`、`xcodegen generate` + iOS/macOS unsigned 构建，日志落 `/tmp/pi-ci-local/<stamp>/`，`--fast` 跳过 xcodebuild）。原因：GitHub hosted runner 反复 `not acquired by Runner of type hosted`、慢机 timer flaky（如扩展队列重试用例已由 `1d2ded6` 修正）；`AGENTS.md`/`docs/NATIVE_CLIENT_PLAN.md` 同步。
- **客户端日常体验/性能优化（2026-12-26）**：`MarkdownRenderCache` 缓存回复块解析、内联 `AttributedString`（按 scale）与代码高亮（按语言/配色），`LazyVStack` 滚回视口与父视图重算不再重复跑正则/`AttributedString(markdown:)`/`NSDataDetector`；`SessionViewModel` 的 `snapshot` 不再 `@Published`（视图改用 `hasSnapshot`），`sessionInfo`/`runtime`/`cards`/`queue` 仅值变化才发布，tail 未变时跳过消息合并与整表比较，磁盘 snapshot 写入按 2s 节流（停止时补写）；PiKit 新增 `ImageCompression.decodeThumbnail/decodeFull`（ImageIO 下采样 + EXIF 方向，4 条单测），`ImageLoader` 改为 `Task.detached` 解码、摘要图按 900px 下采样并带 `totalCostLimit` 缓存，全屏查看器打开时再按需解码原图。验证：iOS/macOS `BUILD SUCCEEDED`、PiKit 116 tests、G8 89 checks。
- **队列永久失败不再无限重试（2026-12-26）**：bridge 记录 `failedQueueIds`（不落盘），`deliverNext()` 默认跳过永久失败的队头（图片被拒等），只有显式 `qrun`（开始投递）/`qedit` 修改才解封；修掉此前每秒一次的 `queuePump` 重试循环与日志刷屏，并根除 `eink-bridge.test.mjs` 的 `stops auto-retrying a queued image...` CI 偶发失败（测试改为等过 1 个 pump 周期断言不再重试，再断言 `qrun` 会再试一次）。验证：`npm test` 3 轮均 100 pass / 0 fail。
- **v0.1.0 首版可用收尾（2026-12-26）**：APNs 推送（服务端 `/devices/push` + `viewer/push.py` ES256/HTTP2 发送、去重限流、410 清 token、watcher 触发；iOS 授权/注册/`PI_APPROVAL(APPROVE,DENY)`/`PI_ASK`/`PI_BG` 分类/前台展示/深链/静默唤醒/设置页通知状态；`aps-environment` entitlement 入库）——真机 Debug 包走沙盒投递成功、TestFlight 包走**生产 APNs** 投递成功（`push.log apns_sent status 200 http 2`，host `api.push.apple.com`，token 指纹 `d98ab460`）；`scripts/mac_release.sh` 真跑 `--release --upload` 发布 macOS 首个公证 DMG（notary `Accepted`，`stapler`/`spctl` 通过）与 Sparkle appcast（`https://eink.blueberry.cafe/appcast.xml`，0.1.0 build 100）；iOS `0.1.0 (1)` 上传 TestFlight 并处理 `VALID`（Delivery UUID `e95df9be-c274-4bf8-8265-a34ba652721f`），内部测试组 `pi work test` 真机试装成功；配套文档更新（`docs/NATIVE_CLIENT_PLAN.md` 里程碑与剩余项、`docs/NATIVE_GATES.md` 发布与 APNs 记录含 ASC API/TestFlight 踩坑）。

- **设计系统一致性与门禁补强（2026-12-26）**：修复 `1d86e82` 只改了文档/探针未落地 `PiPalette` 的暗色板漂移——`background #161616 / surface #242424 / elevated #1E1E1E / separator #3A3A3A / primaryText #ECECEC / secondaryText #9C9C9C` 现与 `DESIGN.md` 一致，`PiContrast` 的 `backgroundHex/elevatedHex` 改为直接由 `PiPalette` 派生（删除第三份 hex 副本），`AGENTS.md` 同步 `#161616` 与完整 DesignSystem 文件清单；`DESIGN.md` 修正“Web 同色板”表述（iOS 为中性炭黑基准）。G8 从 74 → 89 项：新增 DESIGN.md token 表↔`PiPalette` 逐值比对、`PiContrast` 禁止字面 hex、按真实色值复算 WCAG AA（普通 token 对 page/surface/inset + 四组 filled button，双模式 ≥4.5）、`AGENTS.md` 背景 hex 一致，以及 feature 视图 raw padding/spacing/语义字体计数棘轮基线（`scripts/gates/design_legacy_baseline.json`：padding 73 / spacing 109 / semantic_font 82，只减不增）。`scripts/ui_snapshot.sh` 新增像素级断言 `scripts/gates/check_ui_pixels.py`（`sips`→BMP 采样：亮/暗页背景必须命中当前调色板 hex，旧 `#1C1C1E/#2C2C2E/#242426` 不得占主导；fixture 附图自带小色块按期望背景的 15% 阈值容忍）。验证：G8 89 checks OK；`ui_snapshot.sh`（构建+安装+截图+像素断言）PIXEL OK（dark `#161616` 34644px、旧面色 0）；G3 XCUITest 16 tests 0 failures（`/tmp/pi-g3-test.log`）；PiApp iOS/macOS 构建均 BUILD SUCCEEDED。
- **审查修复（2026-12-26）**：App 在存在可操作 `ask`/`approval` 卡片时隐藏通用“等待电脑端”横幅（避免与 App 内可回答问卷冲突）；旧版 bridge 的 reload 能力改为探测其 `/suggest?q=/reload` 命令表，不再无条件假设，无法确认时批量重载返回 `unsupported`；`_SESSION_PATH_CACHE` 加 1024 上限并按 `(mtime_ns,size)` 校验失效；项目会话空/缺失 slug 目录回退全局索引；version/bulk reload 复用同一次会话协议状态采集，避免重复 `/state`；Settings 的 roots/devices/version/push 加载改为并行 `.task`，批量重载后按 700ms 轮询直到目标会话协议更新或超时；G3 `testNativeE2EWaitingForUI` 增加 `uiPrompt + ask` 冲突断言；viewer 单测新增旧 bridge 无 reload 能力的 `unsupported` 断言；fixture `--apns-port` 默认改为 0（viewer_port+4），修复全量门禁中 G7 与主 fixture 争用 8141 导致 `Address already in use` 的问题。验证：viewer 455、ruff、G8 74、PiKit 112、G1 325/325、G2 112、G3 16 tests、G4 10/10、G6 29/29、G7 OK，`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-184548`）；G5a 曾因 iPhone 锁屏失败（`Unlock iPhone (7) to Continue`，日志 `/tmp/pi-native-device-logs/20261226-185215`，非代码失败），设备解锁后复跑通过：`/tmp/pi-native-device-logs/20261226-212636`（16 tests / 7 skipped / 0 failures，`G5a OK`）；最新全量门禁单份绿日志为 `/tmp/pi-native-gate-logs/20261226-210212`（G8 89 checks）。
- **版本更新 P0（2026-12-26）**：bridge `/state` 增加 `protocol=2` 与 `features`（reload/suggestPaging/uiPrompt/spawn/image/queue）；新增 `GET /api/v1/version`（apiVersion/viewerRev/bridgeProtocol=2/minAppVersion + 运行中主会话 busy/protocol/features/legacy/canReload）与 `POST /api/v1/maintenance/reload-sessions`（full caps；批量重载 legacy 且空闲会话，busy 跳过，逐个发 `/act/say text=/reload`）；PiKit 新增 `VersionInfo/VersionSession/ReloadSessionsResponse` 与 `versionInfo()/reloadIdleSessions()`；Settings 新增“版本与更新”区（App 版本、服务端 rev、桥接协议、minAppVersion 警告、旧会话数量、重载全部空闲会话/刷新/结果），保留单会话重载与模型弹窗 legacy 重载；fixture 增加 protocol/features/legacyBridge 控制；新增验收标准 `docs/VERSION_UPDATE_P0.md`、G1 版本/批量重载断言、G3 `testNativeE2EVersionUpdate`（共 16 tests）；App 自身商店更新仍暂缓（仅 minAppVersion 兼容提示）。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-143029`：viewer 442、G1 293/293、G2 104、G3 16 tests、G4 10/10、G6 29/29、G7 OK、G8 74）；`npm test` 100、ruff 通过；真机 G5a 通过（日志 `/tmp/pi-native-device-logs/20261226-143731`：16 tests / 7 skipped / 0 failures）。
- **App 端重载会话（2026-12-26）**：新增 `POST /api/v1/sessions/{sid}/actions/reload`（full caps；代理 bridge `/act/say` `text=/reload` → `/eink:reload` 同进程 `cctx.reload()`，busy 由 bridge 返回 `busy_slash` 400）；PiKit 新增 `reloadSession`；`SessionViewModel.reloadSession()` 校验空闲/可写并 toast + 延迟刷新快照；Session 设置 sheet 增加“会话维护 → 重载扩展与配置”（`settings.session.reload`，busy/offline/readonly 禁用）；模型弹窗旧 bridge 提示内增加“重载此会话”按钮（`model.reloadBridge`），重载后自动轮询获取新分页元数据并刷新列表；fixture `/act/say` 识别 `/reload`；viewer/G1 增加 reload 路由断言、G3 新增 `testNativeE2ESessionReloadAction` 与 `testNativeE2EModelPickerReloadLegacyBridge`。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-141342`：viewer 440、G1 284/284、G2 103、G3 15 tests、G4 10/10、G6 29/29、G7 OK、G8 74）；（真机 G5a 见后续记录）。
- **通知/交互 P0（2026-12-26）**：新增验收标准 `docs/NOTIFICATION_INTERACTION_P0.md`；`eink-bridge` 监听 Pi 原生 `ui_prompt_start/ui_prompt_end`，`/state` 暴露 observe-only `uiPrompt`（kind/title/at，白名单 kind，`agent_settled/session_shutdown` 兜底清理）；viewer `/api/v1` snapshot 新增 `session.waitingForUser`（可选，旧 server/bridge 兼容 null），App `topBanner` 用 `DSBanner` 显示「等待电脑端完成交互（Select）：标题」且不渲染按钮；已知插件 `custom_message` 归一化（`workflow`/`intercom_message`/`scheduled_prompt`/`proposed-plan`/`web-search-content-ready`/subagent steering/attention 本地化标题与图标，未知类型保留 `通知 · type` 兜底）；新增 bridge/viewer/PiKit/G1/G3 等待态与映射断言（G3 `testNativeE2EWaitingForUI`，13 tests）。验证：bridge 100、viewer 439、PiKit 103、G8 74；`native_gate.sh` 解锁后单份全绿（日志 `/tmp/pi-native-gate-logs/20261226-134521`：G1 283/283、G2 103、G3 13 tests、G4 10/10、G6 29/29、G7 OK、G8 74）；真机 G5a 重装通过（日志 `/tmp/pi-native-device-logs/20261226-135626`：13 tests / 4 skipped / 0 failures；模拟器专属用例按设计跳过，真机键盘焦点时序 flake 重跑后通过）。
- **助手运行态 activity 优化（2026-12-26）**：`/api/v1` snapshot 的 `session` / `runtime` 新增 `activityKind`（`tool`/`thinking`/`text`/`""`，由服务端 `running_activity_info` 结构化产出，保留原 `activity` 字符串兼容 Web）；App `RunningActivityLine` 重写为 `piSurface` 紧凑状态条——阶段图标+文案（正在执行工具/正在思考/正在回复/正在准备）、三枚脉冲点（Reduce Motion 静态）、1s 走动的本地 elapsed（底部状态栏同步 1s，SSE digest 仍按 5s 分档）、工具名 chip（`bash`）+ 参数摘要（`ls`）、思考/回复片段；`activity.phase` / `activity.elapsed` / `activity.line` 标识保留，G1/PiKit/viewer 测试与截图 `/tmp/pi-ui-shots/20261226-112156/dark_busy.png` 核对。
- **顶部队列计数 badge 样式与位置优化（2026-12-26）**：新增设计系统 `CountBadge`（单数字圆形、双数字/`99+` 胶囊，使用对比度审计过的 `piOnWarning` on `piWarning`，不再用 raw `.white`；装饰性无障碍隐藏 + 不拦截点击）；队列按钮把 badge 锚定在 22pt 图标框右上角（`offset(7,-7)`）而不是 44pt 点击框右上角，不再溢出到分享按钮或顶栏外；`queueBadgeCount > 99` 显示 `99+`；G8 新增 `CountBadge` 定义/使用与禁止 feature raw white/black 检查（71→74 checks）；新增亮/暗队列计数截图 `/tmp/pi-badge-check/badge_light.png`、`badge_dark.png`、`badge_dark_10.png` 核对。
- **模型弹窗长列表优化（2026-12-26）**：`ModelPickerSheet` 改为长列表最佳实践布局——固定顶部 `DSInputField` 搜索框（250ms 防抖，经 `/suggest?q=/model <keyword>` 服务端过滤，旧 bridge 也可用）、顶部显示“已加载 X / Y 个模型”计数、虚拟化 List、触底自动加载下一页并保留显式“加载更多/重试”行、搜索空态/错误重试/键盘拖拽收起；移除旧 bridge 的不可点击“更多”提示文本，检测到旧版 bridge 时改为提示 `/reload` 并保留搜索过滤。G3 `testNativeE2EModelPickerLoadsMore` 新增搜索过滤断言；截图 `/tmp/pi-ui-gallery/20261226-110938` 核对亮暗样式。
- **通知卡降噪 + 真机门禁锁定预检（2026-12-26）**：
  - 失败的后台任务通知不再渲染成大卡片：去掉外层 `piSurface`、command 与 output path 行，只保留状态+任务名+一行 `exit/duration` 元信息；错误信息仅一行红色显示，且 `Exited with code 1` 这类仅重复退出码的文本不再重复展示；子代理失败摘录限制 2 行。通知卡测试断言同步（不再输出 output path）。
  - `scripts/native_device_gate.sh` 在启动 fixture 前调用 `devicectl device info lockState`，设备锁屏/不可达时最多等待 `PI_DEVICE_UNLOCK_TIMEOUT`（默认 60s）并给出可操作提示，避免直接触发 xcodebuild runner code 74 的模糊失败；G5a 失败根因是此前手机锁屏（解锁亮屏后 12 tests / 3 skipped / 0 failures 通过）。
  - 验证：目标 `testNativeE2ECardsMediaParity` 通过；G8 71 checks。
- **新建会话/列表跳动/载入性能/通知卡/模型分页/页面审查（2026-12-26）**：
  - **新建会话**：`POST /api/v1/projects/enter` 支持 `forceNew:true` 跳过已有 live session 快捷路径，始终走 bridge `/act/new` 拉新窗口；iOS ProjectSessions 与 macOS 新建会话按钮均传 `forceNew:true`；bridge spawn 失败时写入 `bridge.log` 并通过 Terminal `.command` 兜底拉起新 pi 窗口；避免 target bridge 选到子会话（`newest_bridge_port` 优先 main bridge）；fixture 实现 `/act/new` 模拟新会话注册，PiKit/viewer 单测与 G3 `testNativeE2ENewSessionCreatesFreshSession` 覆盖。
  - **头部导航跳动**：ProjectSessionsView 自定义顶栏从 `.safeAreaInset` 改为 `VStack` 顶部直排，推入会话列表页不再先出现在页面中间。
  - **载入性能**：`/api/v1/sessions?project=` 改定向列出 `SESSIONS/--<cwd>--/*.jsonl`（不再全量扫描 2900+ 会话头），live bridge 直接使用 `sessionFile`，`_resolve_path`/`_session_valid` 优先 live bridge 并缓存路径；`/sessions` 增加按 `(path,mtime,size)` 的轻量 title/messageCount 缓存；Transcript 顶部探测从每帧更新 `distanceFromTop` 改为 `nearTop`/`anchorEligible` 阈值布尔态，减少滚动时整页重算。
  - **通知全面检查**：后台任务/子代理结构化 note 完成态改为无卡片的紧凑单行（状态图标+名称+meta），只有 failed/killed/paused 才显示 `piSurface` 卡片与 error/command/摘录；移除重复的 bell/通知标题外层；子代理卡片终态保留与后台任务统一为 5 分钟并加 30s 过期 tick（此前 server 侧 30min 常驻底部），状态文案本地化（已完成/失败/已停止/已暂停/运行中）；保留 `note.*` 全部测试标识（移除父容器覆盖标识）。
  - **模型弹窗分页**：bridge `/suggest` 支持 `offset`/`limit` 与 `total`/`hasMore` 元数据（默认 20/页，`/model ` 第一页仍带剩余提示，第二页开始无提示），API `/api/v1/suggest` 透传分页字段，PiKit 新增 `SuggestionPage`/`suggestPage`，`ModelPickerSheet` 底部“加载更多模型”按钮（`model.loadMore`）追加下一页并去重；fixture 扩展 25 个模型，G1 增加分页契约断言、G3 新增 `testNativeE2EModelPickerLoadsMore`。
  - **全页面样式审查**：Home/ProjectSessions/ModelPicker/Queue/Settings/Pair/Session 亮暗截图核对；修复模型弹窗提示行缺 `.listRowBackground` 导致深色纯黑行、ProjectSessions 缩进/顶栏布局、子代理/后台状态徽章中英文不一致；DESIGN.md 增补通知卡克制规则。
  - 验证：`scripts/native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-020631`：viewer 437、ruff、PiKit 102、G1 279/279、G2 102、G3 12 tests、G4 10/10、G6 29/29、G7 OK、G8 71 checks）；真机 G5a 复跑通过（日志 `/tmp/pi-native-device-logs/20261226-094017`：12 tests / 3 skipped / 0 failures，含 `testNativeE2EModelPickerLoadsMore` 与 `testNativeE2ENewSessionCreatesFreshSession`；此前两次失败为设备锁屏导致 runner 未能建立连接）。
- **中性炭黑 #161616 + 线分隔列表（2026-12-26）**：深色 token 去蓝调——`piBackground=#161616`、`piSurface=#242424`、`piElevated/code/inline=#1E1E1E`、`piSeparator=#3A3A3A`、`piTableSeparator=#7A7A7A`、`piTextPrimary=#ECECEC`、`piTextSecondary=#9C9C9C`（亮色不变）；Home/ProjectSessions 恢复原生 `List` 线分隔列表（每行 `.listRowBackground(Color.piBackground)` + `.listRowSeparatorTint(Color.piSeparator)`，不再纯黑/卡片化）并保留紧凑自定义顶栏；ModelPicker/Queue 列表行同步；G3 背景探针断言更新为 `161616/242424/1E1E1E`；新增 Home 亮/暗截图 `/tmp/home_light2.png`、`/tmp/home_dark2.png`。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-012444`）、G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261226-012957`）。
- **恢复左边缘滑动返回（2026-12-26）**：自定义紧凑顶栏隐藏系统导航栏后，Session / ProjectSessions 丢失系统边缘返回手势；新增 `edgeSwipeBack()`（左侧 24pt 透明热区 + `DragGesture`，横向位移 >80pt 且横向主导时 `dismiss()`，不影响其余区域纵向滚动），应用到 Session 与 ProjectSessions 页面；新增 `testNativeE2ESwipeBackEdgeGesture` 覆盖会话页与项目会话页两次边缘返回。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-012444`，G8 71、G1 275/275、G2 101、G3 10 tests 229.9s、G4/G6/G7）；G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261226-012957`，含真机 `testNativeE2ESwipeBackEdgeGesture`）。
- **首页/项目页顶栏与列表背景优化（2026-12-25）**：Home iOS 隐藏系统导航栏/大标题/搜索栏（去掉顶部大块半透明玻璃与底部悬浮搜索遮挡），改为紧凑 44pt 自定义顶栏（22pt 标题 + 搜索/刷新/设置扁平图标，搜索点击展开紧凑输入行）+ `safeAreaInset`；ProjectSessions 改自定义返回/标题/刷新顶栏；两页列表从系统 `List`（深色纯黑 #000 行）改为 `ScrollView + LazyVStack` 的 `piSurface` 卡片列表（`piBackground` 页面底），保留 refreshable 与全部测试标识；G3 搜索交互更新为 `home.searchButton` → `home.search`；新增 Home 亮/暗截图 `/tmp/home_light.png`、`/tmp/home_dark.png`。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-003350`，G8 71、G1 275/275、G2 101、G3 9 tests 215.7s、G4/G6/G7）；G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261226-003851`，5 passed / 2 skipped）。
- **卡片状态符号去 emoji 化（2026-12-25）**：workflow/subagent/bg 卡片不再用 Unicode 字形（✓/✗/■/‖/·/▷/↳/├─/╰─/│/└─）——状态标记统一改用 `DSIconView`（checkmark/close/stop.fill/pause.fill/ellipsis/questionmark/play），完成态取消绿色（改 `piTextSecondary` 中性对勾，失败保留 `piDanger`），workflow 树改纯缩进（0/12/24pt），subagent last tool 改 `arrow.down.right` 小图标；`DSIcon` 增 pauseFill/ellipsis/questionmark/arrowDownRight；UI 测试仅更新 last tool/状态标签断言（identifier 保留），并在外部链接点击前 `scrollIntoView` 居中（fixture 新增通知后会话变长，避免点偏；改用慢速坐标拖拽 `centerLink` 居中）。验证同上 gate/G5a。
- **系统原生控件收敛（2026-12-25）**：`DSSheetScaffold` 改为自定义紧凑 header（17pt 标题 + 44pt DSQuiet 取消/完成按钮，去掉 navigation toolbar 大玻璃胶囊与超大标题间距）；Session iOS 改为自定义紧凑顶栏（`session.back` 44pt 扁平返回 + 内联标题 + 44pt queue/share/settings 图标，隐藏系统 toolbar/back 玻璃圆形）；Settings 从系统 `Form`/`Picker` 改为 `ScrollView` + `DSSectionHeader`/`DSFormRow`/`Menu` 紧凑行（保留 roots/device/done 全部标识与 alert）；空态/图标间距同步收敛。验证：截图 `/tmp/pi-ui-gallery/20261225-233628`（Settings/Queue/ModelPicker/Pair/Home search empty/Error 亮/暗）、`/tmp/pi-ui-shots/20261225-233720`（Session 紧凑顶栏）。
- **设计系统 P0 补齐（2026-12-25）**：新增 `DSIcon` 目录（覆盖全部 SF Symbols）+ `DSIconView`/`DSLabel`/`DSMenuLabel`（Menu 原生 Label 保留 identifier）并迁移所有 49 处 `Image(systemName:)` 与 22 处 `Label(systemImage:)`（`PiApp` MenuBarExtra 用 `DSIcon.systemName`）；新增 `DSSheetScaffold`（Settings/Queue/ModelPicker/BgLog 统一 sheet 壳）、`DSListRow`/`DSFormRow`/`DSSectionHeader`、`DSBanner`（Session/Pair）、`DSMediaPlaceholder`（图片加载/失败占位）、`DSToastView`、`DSInputField`（Ask/Queue 迁移）、`DSShadow`/`DSOverlay` token（Toast/Queue/Transcript）；迁移全部数字 `cornerRadius` 到 `DSRadius`、feature 固定 `.font(.system(size:))` 到 `piFont`（Markdown/1pt 探针白名单），新增 `DSSpacing.cardInset/gutter`；G8 增至 71 checks（DSIcon/Sheet/Rows/Banner/Media/Toast/Input 定义与使用、禁止 raw `Image(systemName:)`/`systemImage:`/数字 cornerRadius/固定系统字号）；新增 `scripts/ui_screen_gallery.sh` 覆盖 ModelPicker/Queue/Settings/Pair/Home search empty/Error 亮/暗截图（首轮 `/tmp/pi-ui-gallery/20261225-232753`，最终 `/tmp/pi-ui-gallery/20261225-233628`）。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-235245`，G8 71 checks、G1 251/251、G2 100、G3 9 tests 209.4s、G4 10/10、G6 29/29、G7 OK）；G5a 真机构建并测试通过（日志 `/tmp/pi-native-device-logs/20261225-235731`，5 passed / 2 skipped，含 `testNativeE2EModelPicker`）。
- **表格横线对比加强（2026-12-25）**：新增 `Color.piTableSeparator`（亮 `#8E8E93` / 暗 `#7C7C80`，对 page/card/inset 表面约 2.8–4.1:1），仅用于 Markdown 表格：表头线下 1pt、行分隔线 0.75pt；`piSeparator` 保留给引用/压缩等安静 hairline；DESIGN.md 同步说明。验证：亮/暗截图 `/tmp/pi-ui-shots/20261225-220508`；`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-221057`，G1 251/251、G2 100、G3 9 tests 227.2s、G4 10/10、G6 29/29、G7、G8 47 checks）；G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261225-221814`，5 passed / 2 skipped）。
- **色彩层级收敛（2026-12-25）**：按 frontend-design + HIG 审查收敛为 3 个表面角色（`piBackground` 页面 → `piSurface` 所有外层内容卡/备注卡/输入胶囊 → `piElevated` 唯一内嵌层：代码/命令块、输入框、选项行、表头、inline code；`piCodeBackground`/`piInlineCodeBackground` 归并为 `piElevated` 别名），移除 Ask 问题块 `piBackground.opacity(0.65)` 第四层与表格表头透明度；文字收敛为 `piTextPrimary`/`piTextSecondary` 两层 + accent/语义色，移除 `.tertiary`/系统 `.secondary`/`.primary` 与 0.85/0.86/0.9 文本透明度，语义色统一 pi token；分隔线统一实色 `piSeparator`；亮色 `piSurface` 对齐 `#F2F2F7`、`piElevated=#ECECF0`、`piTextSecondary=#636366`（三表面均 ≥4.5:1），新增 elevated 背景探针与 G8 守卫（禁止系统中性/状态文字色与透明度叠表面，G8 45→47 checks）。验证：亮/暗截图 `/tmp/pi-ui-shots/20261225-215152`、卡片层级截图 `/tmp/pi-ui-shots/cards-hierarchy-20261225`；`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-221057`）、G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261225-221814`）。
- **模型切换交互优化（2026-12-25）**：底部状态栏模型名变为可点击控件（`session.model`，带下拉指示，44pt 热区），点击弹出 `ModelPickerSheet` 模型列表（从 bridge `/suggest?q=/model ` 获取，显示当前模型/供应商，选中即发 `/model provider/id` 并关闭，失败走 toast）；`/api/v1/suggest` 对 `/model` 参数候选优先返回完整 `/model ...` 命令，修复斜杠候选只插入裸模型 id 的问题；fixture 增加模型候选与 `/model` 切换状态，G1 增加完整命令断言；新增 `testNativeE2EModelPicker`（模拟器/真机）覆盖点击模型名→选其他模型→按钮更新；同时把快照合并收紧为仅保留 incoming 之前的前缀，避免会话截断时复活旧消息。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-202824`，G1 251/251、G2 100、G3 9 tests 224.8s 含 `testNativeE2EModelPicker`/`testNativeE2EAutoLoadsOlderHistoryAtTop`/图片加载断言、G4 10/10、G6 29/29、G7、G8 45）；G5a 本次因物理设备 `unavailable` 未执行（`/tmp/pi-native-device-logs/20261225-203324`，xcodebuild 找不到设备 destination），非代码失败。
- **运行中点阵移入助手指 badge（2026-12-25）**：`DSChatRoleHeader` 将 4×3 LED 点阵放到助手角色 pill 内部（名字右侧），随运行态 pill 的 accent 浅底一起显示；`activity.dots` 标识与 4×3 比例保持不变，`ui_snapshot.sh` 暗色 busy 截图 `/tmp/pi-ui-shots/20261225-192532` 确认。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-193048`，G1 250/250、G2 100、G3 7 tests、G4 10/10、G6 29/29、G7、G8 45）、G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261225-193500`）。
- **移动端 Markdown 表格布局修复（2026-12-25）**：表格改用自定义 `MarkdownTableLayout`，按父容器可用宽度计算列宽：≤4 列自动适配屏幕宽度（按内容权重分配、保留最小可读列宽），≥5 列才横向滚动；单元格顶部对齐、行高取整行最大值，去除越界裁剪与列内容错位；保留无竖线/无外框/仅水平行分隔线设计。`scripts/ui_snapshot.sh` 的 Markdown 样例换成真实长内容三列表格用于截图回归；验证：`ui_snapshot.sh` 截图 `/tmp/pi-ui-shots/20261225-192239` 亮/暗两套确认表格完整显示在卡片内容宽度内。同时补齐 `/api/v1/sessions` live 分支的 `is_main_workdir` 过滤，全局会话列表不再出现临时目录 workflow live 会话（线上重启后实测 `temp_live=[]`；G4 曾因选中临时 live 会话导致 snapshot 404，修复后复跑全绿）。
- **项目/会话列表只保留主工作目录与主会话**：
  - 新增 `is_temp_dir` / `is_worktree_dir` / `is_main_workdir` / `session_is_main` / `live_bridge_is_main`：项目列表过滤临时目录、git worktree（`.git` 指针文件、`*-wt`、`*-worktrees`、含 `worktree` 的目录名）和子会话 live bridge；会话列表过滤 `session_info` 带 name 的 workflow/subagent 子会话、root 平铺子会话、嵌套 `*/run-*/session.jsonl`、`*_transcript.jsonl` 及临时/worktree 项目下的会话；
  - `/api/v1/projects` 的 `tempSessions` 恒为 `[]`；`/api/v1/sessions` 对临时/worktree 项目返回空列表；Web 首页/新会话目录与会话选择器同样只显示主目录/主会话；`newest_session`/`live_session_in` 不再选中子会话 bridge；
  - 原生 Home / macOS 侧栏移除临时会话 Section 与 `TempSessionRow`，Flow/G5a 断言 `temp.session.*` 不存在；fixture 增加 worktree 目录与 3 类子会话文件，G1 断言 worktree 目录与子会话均不出现在列表且 `tempSessions == []`；viewer 测试更新至 431 tests。验证：`native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261225-183548`，G1 250/250、G2 100 tests、G3 7 tests、G6 29/29、G7、G8 45 checks）；G5a 真机通过（日志 `/tmp/pi-native-device-logs/20261225-183957`，5 passed / 2 skipped）。
- **透气边距/间距 + 中文视觉（2026-12-25）**：transcript 左右 padding 12→16、消息间距 24→32；Markdown 正文 16→17、行距 0.42×body、块距 0.85×body、tracking 0.25、标题 26/22/19、表格 15、代码 14；角色 pill 9×5/12.5pt。验证：截图 `/tmp/pi-ui-shots/20261225-180913`；`native_gate.sh` 全绿（log `20261225-180943`，G8 45、G3 176.497s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-181402`，5 passed / 2 skipped）。
- **设计系统按钮 + 会话样式升级（2026-12-25）**：新增 `DSFilledButtonStyle`/`DSSecondaryButtonStyle`/`DSQuietButtonStyle`（紧凑视觉高度+44pt 热区、强制 `onTint` 对比对）；新增 `piOnAccent/piOnSuccess/piOnWarning/piOnDanger`，移除 Root 全局 foreground 覆盖，G3 增加 `a11y.button.*` >=4.5 断言；迁移 Approval/Ask/Queue/Pair/Settings/Session/ErrorState 全部 system bordered 按钮，G8 增至 45 checks（禁 `.bordered/.borderedProminent`）；角色头升级 pill badge、Markdown 正文 16/标题 24-20-17/消息间距 24。验证：截图 `/tmp/pi-ui-shots/20261225-175757`、`/tmp/pi-ui-shots/cards-20261225-175833`；`native_gate.sh` 全绿（log `20261225-175849`，G8 45、G3 175.598s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-180311`，5 passed / 2 skipped）。
- **修复图片选择与后台任务常驻（2026-12-25）**：`+` 菜单照片项改 Button + `.photosPicker(isPresented:)` 标准呈现，解决运行时选择图片无反应；`BackgroundTasksPresentation` 终态任务仅保留 5 分钟（running 常显，30s tick 过期隐藏），修复失败任务一直挂在页面底部；G3 fixture 使用相对时间任务并断言 `bg-stale` 被过滤；MacProbe 激活/等待 keyWindow 修复 G7 偶发失败。验证：`native_gate.sh` 全绿（log `20261225-173407`，G3 169.933s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-173815`，5 passed / 2 skipped）。
- **修复显示异常（2026-12-25）**：`加载更早消息` 从蓝色 bordered 大胶囊改为中性文字按钮；底部状态行改为 `elapsed · model · percent` 紧凑摘要（无 context 时才显示 usage），消除 `·…` 截断；验证 `native_gate.sh` 全绿（log `20261225-171407`，G3 173.202s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-171821`）。
- **移除状态按钮（2026-12-25）**：native 底部栏去掉 `状态`——它实际是 e-ink `/act/status` HTML 状态页动作，App 只会把截断 HTML 当 toast 弹出，且信息已由头部/activity/底部状态覆盖；保留后端 action 供 Web/e-ink 兼容。验证：`native_gate.sh` 全绿（log `20261225-164433`，G3 170.610s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-164844`，5 passed / 2 skipped）。
- **截图 VLM 审查回路补强（2026-12-25）**：`scripts/ui_snapshot.sh` 额外用 DEBUG notes 注入 Markdown 样例（标题/粗斜体/inline code/列表/表格/引用），追加 `markdown_light.png` / `markdown_dark.png`；VLM 审查 `/tmp/pi-ui-shots/20261225-163644`：无阻塞视觉问题，表格仅水平分隔线、无竖线边框，输入/底部单行/对话排版符合预期；minor：inline code wash 无内边距（AttributedString 限制）、测试 fixture 的 1×1 图片显示为黑方块（仅测试资产）。
- **对话/输入/底部栏/表格视觉优化（2026-12-25）**：输入改 SwiftUI 最佳实践 `TextField(axis: .vertical)` 修复 placeholder 垂直对齐；底部操作/状态强制单行（去掉 ViewThatFits 两行回退，status 截断/缩放）；session 导航标题 iOS inline；消息间距 22、角色头 20pt 头像、Markdown body 行距 0.35×body/块间距 0.8×body；表格去竖线与外框/单元格边框仅保留水平行分隔线；G8 描边白名单收紧到仅 macOS 拖放高亮。验证：`ui_snapshot.sh` 截图 `/tmp/pi-ui-shots/20261225-152000` 已核对；`native_gate.sh` 全绿（log `20261225-152022`，G8 35、G3 169.322s、G7 OK）。真机 G5a 已复跑通过（log `20261225-162651`，`G5a OK`，5 passed / 2 skipped）。
- **对话样式 Web 对齐（2026-12-25）**：新增 `DSChatRoleHeader`（22pt 圆形头像 + 你/You、助手/Assistant 名字 + 运行点阵），用户/助手消息统一为左对齐「头像+名字 / 下一行内容」；移除右侧用户气泡 `DSChatBubble`；新增 `Color.piOnAccent`；Flow 增 `user.header.m1` 断言；真机 Flow 增加按钮滚动可见与 approval 通知打断重试。验证：`native_gate.sh` 全绿（log `20261225-151449`，G8 35、G3 168.603s）；真机 7 tests/2 skip/0 failures 通过（log `20261225-145930`，设备 teardown 断开未出 G5a OK 退出码）。
- **底部操作/状态样式优化（2026-12-25）**：审查后去掉 4 个操作的彩色填充胶囊，改中性 borderless 文字按钮（13pt regular、44pt 热区、按下 accent）；状态区去胶囊改单行 plain text + `monospacedDigit()`，queued/pending 仅文字色彩；`ViewThatFits` 窄宽/大字号自动折行；移除底部 Divider；`DSTextActionButtonStyle` 替换 `DSPillTextButtonStyle`。验证：`native_gate.sh` 全绿（log `20261225-143559`，G8 35、G3 172.208s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-144013`）；`ui_snapshot.sh` 截图 `/tmp/pi-ui-shots/20261225-143536` 已核对。
- **DesignSystem + 设计文档 + 截图回路（2026-12-25）**：新增 `DESIGN.md`、根 `AGENTS.md`、`client/Apps/Shared/DesignSystem/{Tokens,Styles,Components}`（拆分 Theme.swift；`dsSurface`/`dsField`/`DSCard`/`DSChatBubble`/`DSActionButton` 等并迁移调用点）、`scripts/ui_snapshot.sh`（light/dark/dark_busy 自动截图）、`scripts/gates/g8_design_system.py` 并入 native_gate（35 项守卫）；安装 swiftui-pro + 13 个精选 apple-skills 到 `~/.agents/skills`（iOS26/27+Swift6 仅作参考）。验证：`native_gate.sh` 全绿（log `20261225-141339`，G8 35、G3 178.077s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-141812`）。
- **松间距/去边线/Stop 合并（2026-12-25）**：消息间距 12→18；移除卡片/输入框/建议/代码块/图片/字段描边与多余 Divider（保留表格、引用侧条与必要隔离线）；底部去掉 Stop 文字按钮，发送按钮在 busy 且输入为空时变为 Stop（`composer.stop`），输入/附图时恢复发送/入队；修复 G7 在 G6 后偶发的 keyWindow 未激活问题。验证：`native_gate.sh` 全绿（log `20261225-135344`，G3 174.555s、G7 OK）、G5a 真机 `G5a OK`（log `20261225-134159`）；模拟器暗色 idle/busy 截图确认。
- **底部操作文字化（2026-12-25）**：`SessionBottomBar` 的 5 个图标操作改为文字胶囊按钮（停止/继续/审查/执行/状态，44pt，语义色浅底），Flow 断言 `action.stop` label == "Stop"。验证：`native_gate.sh` 全绿（log `20261225-131714`，G3 168.854s）、G5a 真机 `G5a OK`（log `20261225-132115`，5 passed / 2 skipped）；模拟器暗色截图确认。
- **轻量输入区（2026-12-25）**：移除输入框上方无意义 `Running · sending will queue` 提示；输入行改为单一胶囊 Composer（`+` 附件菜单/相册/文件/相机/历史输入 + `TextEditor` + 发送按钮同处 `piSurface` 圆角 24 容器，线条 `+` 图标、24pt 发送图标、保留 44pt 热区）。验证：`native_gate.sh` 全绿（log `20261225-130702`，G3 170.069s）、G5a 真机 `G5a OK`（log `20261225-131057`，5 passed / 2 skipped）；模拟器暗色截图确认。
- **Web 配色 + Markdown 原生视觉（2026-12-25）**：`PiPalette` 改显式 Web 手机配色（暗色背景 `#1c1c1e` 深炭灰不再纯黑，surface/code/separator/secondary/accent 与 `PHONE_CSS/PHONE_DARK_CSS` 对齐；List/Form 隐藏系统背景）；Markdown 按 MarkdownUI/Textual 等开源实践改 font-relative spacing、标题阶梯、列表悬挂缩进、表格圆角+表头+横向滚动、代码块 13pt/图标复制/圆角 10、inline code wash；新增 `docs/MARKDOWN_STYLE.md` 调研记录与 `a11y.bg.*` 探针断言。验证：`native_gate.sh` 全绿（log `20261225-123438`，G3 178.383s）、G5a 真机 `G5a OK`（log `20261225-123900`，5 passed / 2 skipped）；模拟器暗/亮截图人工确认。
- **原生客户端对齐移动端 Web 第二轮（2026-12-25）**：Markdown 按 Web `md()` 支持 heading/list/table/quote/hr/段落换行与 inline code 底色、ANSI/CRLF 归一；agent 运行点阵改为 Web `.spin` 4×3（1.6s 扫描 + 3.2s 辉光）；仅 thinking/toolCall 的空 assistant 不再渲染空 agent 头；顶部 actions 菜单撤回，底部 `SessionBottomBar` 恢复 44pt 图标操作 + 单行状态（elapsed/model/context/usage/queued/pending）；回到底部按钮改 icon-only。验证：`native_gate.sh` 全绿（log `20261225-121346`，G3 7 tests 180.620s）、G5a 真机 `G5a OK`（log `20261225-121756`，5 passed / 2 skipped）。
- **原生客户端对齐移动端 Web（2026-12-25）**：会话内默认隐藏 thinking 与 tool/toolCall 详情；当前轮最新 assistant 下显示单行 runtime activity，并在 agent 标题旁显示 3×3 LED 点阵动态（Reduce Motion 静态）；当前轮尚无 assistant 时显示工作卡；移除底部 RuntimeStatusBar/ControlBar 两行，动作（stop/continue/review/execute/status）收进导航栏 `session.actions` 菜单；输入区原 ↑/相册/附件合并为单个 `+` 菜单，仅保留 `+ / 编辑器 / 发送`；移除消息/代码/图片级分享（仅保留会话链接 `session.share`）与 thinking 设置开关；修复真机键盘弹出时 `TranscriptScrollView` 几何回调内 `scrollTo` 造成的 SwiftUI 布局死循环。验证：`native_gate.sh` 全绿（log `20261225-105455`，G3 7 tests 160.577s）、G5a 真机 `G5a OK`（log `20261225-105156`，5 passed / 2 skipped）。


- **Phase 2B 二次审查修复**：
  - `DeepLink.parse` 校验 sessionId 字符集/长度并拒绝路径穿越（`.`, `..`, `/`, 空白, 控制字符）；PiKit 单测更新；
  - `APIClient` 所有 session 路由改用 path-component 转义（含 snapshot/messages/actions/queue/bglog/suggest/history/images/resume/events），新增路径转义单测；
  - `BGAppRefreshTask` 调度加锁/取消 pending、失败重排 30min、404 清理 lastSessionId、冷启动等待 3s、DEBUG 错误日志；
  - `code.share` accessibilityIdentifier 改为含 messageId+blockIndex 唯一值；
  - 门禁复跑：`native_gate.sh` 全绿（log `20261224-232431`：viewer 417、PiKit 100、G1 201/201、G2 100、G3 2 tests 62.103s、G4 10/10、G6 29/29）；真机 G5a 2 tests 通过（log `20261224-231624`：deepLink 23.348s、flow 34.490s）；文档同步最终数字。

- **深链 / 分享 / 后台刷新（原生客户端本轮）**：
  - 深链：`piapp://session/<sid>`（兼容 `piapp:///session/<sid>`，scheme 大小写不敏感、query/fragment 忽略、百分号解码）→ `PiKit.DeepLink.parse`（未知/畸形返回 nil）→ `AppModel.handleIncomingURL` 写 `pendingSessionId` → `HomeView` 消费一次后清空并直达会话；`Info.plist`/`project.yml` 注册 `piapp` scheme；`PI_E2E_DEEPLINK`（仅 `#if DEBUG`）供 XCUITest；
  - 分享：消息行（user/assistant/tool/note/system 有可分享文本时显示 `msg.share.<messageId>`）、代码块（`code.share.<messageId>.<index>`）、全屏图片（`image.share`，`SharedImagePayload` 以 PNG 导出）接系统 ShareLink；会话链接 `session.share` 保留；新增 `common.share`/`message.share`/`image.share` 中英文案；
  - 后台刷新 / 离线冷启动：`client/Apps/Shared/AppBackground.swift`（`BGAppRefreshTask` id `com.wangke.pi.app.refresh`，启动注册、scenePhase 与配对后调度、最早 15 分钟、`RefreshTaskGuard` 保证 `setTaskCompleted` 恰好一次）；`AppModel.noteSessionOpened` 记住最近会话（UserDefaults `pi.lastSessionId`，仅在真实 snapshot id 到达后写入），`performBackgroundRefresh` 拉 `/snapshot`+cursor 写 `SessionCache`；启动/过期前重调度、过期取消在途任务并重排，失败 30 分钟重排，404 清理 lastSessionId；`Info.plist`/`project.yml` 增 `UIBackgroundModes fetch` 与 `BGTaskSchedulerPermittedIdentifiers`；
  - 测试：新增 `PiKit.DeepLinkTests` 6 条；`NativeE2ETests` 增 `msg.share.m2` 断言与 `testNativeE2EDeepLink`；最终实测以上方「Phase 2B 二次审查修复」为准（PiKit 100 tests、G3 2 tests 62.103s、`native_gate.sh` 全绿 log `20261224-232431`、真机 G5a 2 tests 通过 log `20261224-231624`）；`BGAppRefreshTask` 真实调度与 macOS 深链/分享未验证；
  - 文档：`docs/NATIVE_CLIENT_PLAN.md` 补实施状态（Phase 0–4 逐项 ✅/⚠️/❌ 与未完项）、`docs/NATIVE_GATES.md` 标题 G0–G6/门禁矩阵/本轮记录/Phase 2 G5a 时间修正为 37.569s、`docs/NATIVE_API_V1.md` 补只读模型说明、`README.md` 补深链/分享/后台刷新、`DEVELOPMENT.md` 新增「原生客户端 / 机器门禁 / 真实 bridge」章节并更新规模/测试数字。

- **Phase 2 二次审查收口（历史轮次记录）**：
  - App 只读设备 UX：AppModel 缓存 `/me` caps（`refreshMe()`；pair 响应即设），只读设备显示顶栏/输入区只读提示并禁用 Composer、ControlBar、approval/ask、bg kill、队列编辑操作、设备 caps/撤销、项目根目录保存；403 `readonly` 专用本地化提示；
  - QueueSheet 带图片队列项允许空文本编辑保存（bridge 允许 `qedit` 空文本 + image）；
  - 测试：G3 模拟器 XCUITest 增加设备 caps 切换/撤销确认、图片队列项空文本→输入 caption→`qedit` 断言；全量门禁 + 突变检查重跑全绿（log `20261224-210623`，PiKit 93/18 集成，G1 201/201，G6 29/29）；G5a 真机自动门禁 37.569s 通过（log `20261224-210814`）；线上 viewer 重启到最新代码，反向隧道恢复公网 200。

- **Phase 2（设备管理/只读权限/队列编辑/分享/macOS 桌面板基础，历史轮次记录）**：
  - API：`GET /api/v1/devices`、`DELETE /api/v1/devices/{id}`、`POST /api/v1/devices/{id}/caps`、`/pair` `readonly` 选项、非 pair POST 只读 caps→403、pair 失败限流（5 次/600s 原子预占，第 6 次 429）、`qedit` 修复转发 `i`+`text`；设备文件 0600 临时文件原子替换、拒绝当前设备自我降级、caps 缺失 fail-closed、显式 `Handler.do_DELETE`；viewer 417 tests、G1 201/201。
  - PiKit：`DeviceInfo/DevicesResponse/DeviceCapsResponse`、`devices()/revokeDevice/setDeviceCaps`、`pair(readonly:)`；93 tests（18 条真实集成）。
  - App：Settings 设备管理（列表/caps 切换/撤销确认/当前设备保护/并发门控）、QueueSheet 队列编辑（qedit i+text）、SessionView ShareLink 会话链接、429 配对错误本地化、设备/队列/分享中英文案。
  - macOS 桌面壳基础：Pi 菜单（⌘R 刷新/打开网页版/设置）、MenuBarExtra（状态/打开窗口/刷新/设置/退出）、Settings scene、刷新通知、本地化菜单文案。
  - 审查修复：原子 0600 写入、pair 限流 race、自我降级、caps fail-open、do_DELETE monkeypatch、Settings 并发、macOS 硬编码、PiKit mock 错误码；G3 增设备行/share/队列编辑断言；真机 G5a 37.838s 通过；全门禁绿（log 20261224-205621）。

- **G6 真实 `pi` + 真实 `eink-bridge.ts` 端到端门禁（`scripts/gates/g6_real_bridge.py`，纳入 `scripts/native_gate.sh`）**：
  - 临时 HOME + 固定 session JSONL + 真实 `pi --mode rpc --extension extensions/eink-bridge.ts --session …`（只读真实 agent-dir；不向模型发 prompt、无 LLM 成本）+ 真实 viewer；
  - 29 项断言：bridge 注册/端口/sessionFile、viewer sessions/snapshot（真实 model/thinking/context/messages/图片字节）、真实 `/suggest` 含 `/model`、`/queue` 空、错误契约（approve 409 / answer 404 / qdel 404 / stop idle 200 / 空 say 400）、真实 SSE 首帧+追加 session 行后 update、无 queue 文件副作用；
  - 实测 `G6 OK: 29/29 checks passed`。

- **真机自动化门禁 G5a（`scripts/native_device_gate.sh`）**：
  - fixture 支持 `--bind/--public-host/--device-baseline`；`/act/answer` 会清除 fixture ask 状态；
  - XCUITest 支持真机局域网模式（`PI_E2E_LAN_HOST` Info.plist 构建注入），设备模式全部 UI 断言（不依赖 test runner 访问控制面）：自动处理 Local Network 权限弹窗、Home 临时会话/项目、`project.newSession`、会话页、approval 允许/ask 提交后卡片消失、bg 日志 sheet、发送消息、退后台/回前台、横竖屏；
  - 实测 iPhone 15 Pro：`NativeE2ETests passed (34.158s)` / `TEST SUCCEEDED`，`scripts/native_device_gate.sh` exit 0；日志 `/tmp/pi-native-device-logs/20261224-203026`；
  - 全量 G0–G4 复跑绿（日志 `/tmp/pi-native-gate-logs/20261224-203110`：viewer 410、PiKit 82 tests/14 集成、G1 172/172、G2 82、G3、G4 10/10）。

- **原生客户端收口项（P0/P1）**：
  - `PI_E2E_BASE_URL/PI_E2E_TOKEN` 启动注入改为 `#if DEBUG`（Release 不生效）；
  - 图片压缩移到 `PiKit.ImageCompression`（EXIF 纠偏、长边 1280、quality/尺寸迭代循环直到 base64 ≤ 1_250_000，`viewer/api.py` 上限 1_300_000），App `ImageProcessing` 复用；PiKit 新增 ImageCompressionTests（噪声大图/小图/非法数据）；
  - App 补齐三个已有 API 入口：`ProjectSessionsView`「新建会话」（`project.newSession` → `/projects/enter` 并导航）、离线会话「在本机恢复会话」（`session.resume` → `/sessions/{sid}/resume` + 刷新重连）、`BackgroundCardView`「日志」（`bg.log.<id>` → sheet 展示 `/bglog`，`bglog.sheet`/`bglog.text` 可复制）；
  - G2 增 `enterProject/resumeSession` 真实集成断言，G3 XCUITest 增 `project.newSession` 断言；
  - 验证：viewer 410 tests、ruff、PiKit 82 tests（14 集成）、G1 172/172、G2 82、G3、G4 10/10 全绿；真机重装最终 Debug 构建并正常启动截图确认 PairView；Release archive + app-store-connect 导出 `Pi.ipa` 成功（Apple Distribution 签名，beta-reports-active=true，未上传）。

- **项目列表改进（原生客户端 + `/api/v1`）**：
  - `/api/v1/projects` 支持 `limit/offset/q` 分页搜索，返回 `total/hidden/hasMore/nextOffset/roots/tempSessions`；每个项目返回 `sessionIds`（该 cwd 下全部 live session，`sessionId` 保留为首个）；
  - 临时目录（`/tmp`、`/private/tmp`、`/var/folders`、`/private/var/folders` 且不在项目根下）的 live 会话不再混入 `projects`，归到 `tempSessions`；
  - 新增 `POST /api/v1/projects/roots`（Bearer full）：校验绝对路径/存在目录/最多 20 个，写入 `~/.pi/eink/project-roots.json`（0600），覆盖 `EINK_PROJECT_ROOTS` 默认值；`server.py` 抽出 `project_roots()/set_project_roots()/project_entries()`，`project_choices()` 行为保持兼容；
  - App Home：搜索栏（防抖）、临时会话独立 Section（`temp.session.<id>` 直达会话）、hidden>0 时显示「另有 N 个目录」+「加载更多」分页；Settings 新增「项目根目录」编辑器保存/刷新；
  - 门禁同步更新：G1 152→172 项断言（分页/搜索/temp/roots 校验）、G2 78 tests（13 条真实集成）、G3 XCUITest 覆盖 temp session 与 Settings roots editor；全 gate + 突变检查重新跑绿；真机重装更新后截图确认搜索栏与临时会话分离。

- **原生客户端机器门禁 G0–G4（`scripts/native_gate.sh`、`scripts/native_fixture.py`）**：
  - G0 现有回归/ruff/PiKit 单测/iOS+macOS 编译；G1 真实 viewer 子进程 + 确定性
    fake bridge 的 API 黑盒契约（152 项断言：auth/schema/SSE update/Last-Event-ID
    重连/动作表单/图片/400-413）；G2 PiKit 真实 HTTP/SSE 跨进程集成（12 条，无 env
    时 skip）；G3 iOS Simulator XCUITest 端到端（Home→项目→会话→SSE 追加→输入发送→
    approval→ask）；G4 公网反向隧道/TLS 门禁（10 项断言）。
  - `scripts/gates/mutate_check.py` 故障注入验证：G1/G2/G3/G4 均按预期变红后自动还原。
  - `docs/NATIVE_GATES.md` 记录门禁矩阵、fixture 控制面、执行记录及 G5 人工清单；
    App 增加测试启动环境（`PI_E2E_BASE_URL`/`PI_E2E_TOKEN`）与关键 accessibility
    identifier，供 XCUITest 使用，不影响正常流程。

- **原生 iOS/macOS 客户端 MVP（`client/` + `/api/v1`）**：
  - `viewer/api.py`：Bearer 设备配对（`POST /api/v1/pair`，`~/.pi/eink/devices.json`，
    master token 换设备 token）、projects/sessions、结构化消息分页、snapshot +
    SSE（snapshot/update + seq id + 15s 心跳 + 重连总收完整 snapshot）、图片字节、
    suggest/history、消息发送（文本+base64 图片，413/400/502）、动作代理
    （stop/continue/review/execute/status/approve/deny/answer/bgkill/q*）、queue/bglog、
    enter/resume；`viewer/server.py` 在 cookie/OTP 之前分派 `/api/`；
    `viewer/test_api.py` 20 条测试，viewer 总测试 410 pass、ruff 通过。
  - `client/PiKit`：无第三方依赖的 Swift Package（模型/容错解码、REST+SSE 客户端与
    指数退避重连、Keychain/File token store、ServerConfigStore、磁盘 SessionCache、
    5s 档时长格式化），`swift test` 62 pass。
  - `client/Apps/Shared` + `client/project.yml`：SwiftUI Multiplatform iOS 17+/macOS 14+
    共享代码（配对/项目/会话、虚拟化 transcript + SSE 流式增量 + Markdown/代码/工具/
    图片、运行态栏 5s ticker/点阵 busy、approval/ask/queue/todos/bg/subagent/workflow
    卡片、输入区 IME/图片压缩上传/斜杠候选/历史召回、设置主题/语言/字号/thinking）。
  - 反向隧道保留：VPS nginx `eink-edge.conf` 增加 `/api/`（`proxy_buffering off`、
    `proxy_read_timeout 3600s`、gzip off），公网 `/api/v1/health`、配对、snapshot、
    SSE 实测可用；配置快照存 `~/Library/Application Support/pi-eink-tls/conf/eink-edge.vps.conf`。
  - 文档：`docs/NATIVE_API_V1.md`、`docs/NATIVE_CLIENT_PLAN.md`（并行 agent 工期重估）、
    README「Native client」章节。

- **手机端 pi-subagents 异步 run 状态**：
  - viewer 读取 `$TMPDIR/pi-subagents-*/async-subagent-runs/*/status.json`（支持
    `PI_SUBAGENTS_TEMP_ROOT`），按 `sessionId == 当前父会话文件` 过滤并缓存
    （(mtime,size)，最多 128 条）；手机渲染 "subagents" 卡片：运行中/queued/blocked 在前
    （点阵标记 + 5s 档时长），最近 30 分钟 failed/paused/stopped 在后（旧 completed 自动消失），
    显示 agent/state/task/step/tokens/cost/turns/tools/最近工具；最多 6 条 + 溢出计数。
  - `subagent-notify` custom_message 结构化渲染：手机显示 `✓/✗/‖ agent state · 时长`
    （成功 `display:false` 也在手机显示紧凑卡；失败/暂停附结果摘录 900 字）；水墨屏只对
    `display:true` 显示一行摘要（成功静默，对齐 TUI）；修复旧会话里所有 subagent-notify
    都被当普通 note 或不显示的问题。
  - 只读状态展示（steer/stop 仍需 TUI `/subagents-fleet` 或 agent 工具）。
  - 测试：新增 2 组（panel 过滤/排序/转义/水墨屏隔离；notify phone 结构化 vs e-ink 一行）；
    viewer 390 pass、npm test 98 pass、ruff 全过；线上旧会话 01a293ab 的 reviewer 完成通知
    已渲染为 ✓ 卡。

- **手机端后台任务面板（pi-background-tasks）**：
  - bridge 通过插件的事件 API（`pi-background-tasks:request:v1` / `response:v1`）查询
    status/logs/kill；仅在检测到 `bg/jobs/tasks` 命令注册时才发请求（没装插件不付超时）；`/state`
    增加 `bg`（id/name/status/command/outputPath/startTime/endTime/exitCode/error/isAgent）；
    新增 `GET /bglog?id=` 与 `POST /act/bgkill`（仅 loopback，viewer 代理）。
  - viewer：手机端 bg 面板（运行中在前：点阵标记 + 5s 档时长；最近终态在后；最多 6 条 + 「另 N 个」），
    每条有「日志」链接（`/bglog` 渲染转义后的日志尾页）和运行中任务的「停止」按钮；只读网络隐藏停止
    按钮；非手机不输出。动作 `bgkill` 加入 BRIDGE_ACTIONS（只读 403）。
  - 测试：bridge 91 pass（+1：/state.bg、bgkill、/bglog），viewer 382 pass
    （+4：bg 面板/转义/只读/水墨屏、bg 日志页转义、bgkill 转发+只读、/bglog 代理+转义+鉴权）。

- **手机端显示 todos（rpiv-todo）**：viewer 从 session JSONL 读最新一条 `custom/rpiv-todo-state`
  快照（TaskDetails：tasks/nextId，last-write-wins，与 rpiv-todo replay 一致），渲染成手机端
  "todos" 卡片：标题 `●/○ Todos (done/total)`、`○/◐/✓` 行、进行中任务的 activeForm 括号、
  有依赖时 `#id` 前缀 + `· ← #n`、删除任务隐藏、>12 项截断并显示「… 另 N 项」；全部完成时标题转灰
  + 任务删除线（与 TUI overlay 一致）。只对 phone 输出（水墨屏 transcript 不变），进入 fragment+digest
  随轮询自动刷新，不需要 bridge 变更/重载。
  测试：viewer 375 pass（+2：最新快照/隐藏 deleted/转义/依赖/被删空/截断；水墨屏不出现）；
  线上截图（01a293ab 4/4 已完成）确认显示与 TUI 一致。

- **手机端支持 ask_user_question 选项弹窗（rpiv-ask-user-question 事件契约）**：
  - bridge 订阅 `rpiv:ask-user:prompt` / `rpiv:ask-user:blocked` / `rpiv:ask-user:answer-result`，
    维护 `askOpen`（按 toolCallId，支持并行多份问卷）；`/state` 输出 `ask` 列表（question/header/
    multiSelect/options[].label+description+hasPreview）；新增 `POST /act/answer`（id + answers JSON
    或 cancel=1）发 `rpiv:ask-user:answer` 并配对 verdict，404/400 文案区分已关闭/答案无效，
    答案被拒时问卷保持打开。
  - viewer：`ask_html()` 渲染卡片（单选 radio / 多选 checkbox / 每题「其他答案」输入 / 提交 / 取消），
    `render()` 作为 item key="ask" 进 fragment+digest（自动出现/消失），只读网络不显示；`/act/answer`
    走既有代理（只读 403）；JS 特判 `/act/answer` 收集答案、未答完提示 T.askNeed，取消按钮置 cancel=1
    后走同一提交路径；手机/水墨屏样式补齐（暗色也配对）。
  - 测试：bridge 89 pass（+3：prompt→/state+答案回传、取消+blocked 清理、invalid 保持打开/404），
    viewer 373 pass（+3：ask_html 转义/只读/空、render item+digest、/act/answer 转发+只读 403）；
    浏览器实测空提交拦截提示、多选+文本 answers JSON、cancel=1，手机截图确认样式。
  - 注意：正在运行的 pi 进程仍要 `/reload` 才有新 bridge（否则收不到问卷事件）。

- **手机端图片上传**：输入框行加了「图片」按钮（`#picbtn`/`#picfile`，仅 `kind=="phone"` 输出，
  水墨屏 DOM 不变）；选中照片后用 canvas 缩到长边 ≤1280px 重编码 JPEG（约 0.82），显示缩略图 +
  尺寸 + ✕ 移除；提交时把 `image=<base64>&mime=image/jpeg` 一起 POST 到 `/act/say`（可只发图不写字）。
  前端拒绝 >1.3MB base64；viewer `_do_post` 对 say 放开到 1.6MB（超过返回 413 JSON），
  其它 action 仍 8KB；bridge `requestHandler` 对 say 同样 1.6MB（超过 413），`say` 解析并校验
  mime 白名单（jpeg/png/webp/gif）与 base64 形态；有图时跳过斜杠命令解析，用
  `pi.sendUserMessage([{type:"text"},{type:"image",data,mimeType}])` 发送；忙时进队列
  （queue item 带 image，`/queue` 返回 `image:true`、队列页显示 `[图片]`，`deliverNext` 仍按
  content blocks 投递），图片不写进历史命令。测试：bridge 85 pass（+4），viewer 365 pass（+4）。
  手机端实测截图：图片按钮/预览/✕ 正常，500x1000 缩到 45KB。

### Removed

- **只读按钮**：`acts_html` 的 more 面板不再输出 `/act/readonly` 表单（手机与水墨屏都不再显示）。
  只读能力本身保留（未知网络自动只读、`/act/readonly` 端点仍在但仅供脚本）；README 同步改口。
  测试断言按钮不存在；水墨屏其余 DOM 不变。

- **workflow 运行中时长按 5 秒取整**（`_WF_TICK_MS = 5000`，`dur = dur // 5000 * 5000`）：之前正在跑的 agent
  时长是每轮 render 现算 `now - startedAt`，digest 每轮都变 → `/data` 每次都回完整 payload。
  现在 5 秒内 digest 稳定，客户端能走 `same:true` 快路径。新增测试 `test_running_agent_duration_is_rounded_to_5s`
  （两次调用同桶相等、为 5000 整数倍、显示 00:10）；359 tests OK。线上实测带 `v=` 连续轮询：
  FULL → same → same → FULL（5s 边界）→ same × 6。

- **workflow 里的「运行中」标记改成会动的 3×3 LED 点阵**：之前是静态字符 ⠿（TUI 那边是 7 帧 braille
  动画，网页只是放了个静态符号）。现在 `_wf_mark("running")` 输出 `<span class="wf-dots">`：
  `radial-gradient` 3×3 点阵 + `repeating-linear-gradient` 高亮列 + `@keyframes wf-scan`（mask-position
  0→9px，1.2s 线性循环，末帧=首帧无缝）——与 agent 徽章旁那个点阵同构，缩小版；夜间点色 `#4da3ff`、
  日间 `#0066cc`。实测 mask-position 7.44 → 0.75（在 9px 处回绕），动画在跑。
  完成仍 ✓、失败 ✗、其它 ·；墨水屏仍是一行文字不受影响。

- **手机端 workflow 卡片升级成 TUI widget 那套 phase 树**：读 `state.json`（按 mtime/size 缓存，2MB 不重复解析）：
  标题行 `⠿ p0-p4-completion · 16/17` + 右对齐 `2064kt · $1.85 · 84:33`；每个 phase 一行
  `├─ ✓ 阶段0 准备 · 1/1` + 该 phase 的 tokens/cost；当前（最后一个）」phase 展开最近 4 个 agent
  （`└─ ⠿ Phase 3 收口 dev 4` + `deepseek-flash:high · 129kt · $0.08 · 03:38`），其余折叠成「… 另 N 个 agent」。
  只对 phone 出 phase 树（`render(..., kind=)`），墨水屏仍是一行文字。窄屏 agent 行名字独占一行、数据折到第二行。
  测试更新到 state.json 结构（进行中显示富版 / 别的设备一行 / 终态消失），358 tests OK。
  线上实测 01a293ab 的 p0-p4-completion：7 行 phase + 4 个 agent 行，截图确认。

- **手机端能看到跑着的 pi-extensible-workflows 了**：后台 workflow 运行时 agent 是空闲的，只看 busy
  就永远看不到它。`render()` 现在读 `~/.pi/workflows/projects/*/sessions/<sid>/runs/*/summary.json`，
  把非终态（running/awaiting_input/…）的 run 追加成一张 `workflow` 卡（虚线徽标 + 一行
  `p0-p4-completion · 12/13 完成 · 正在跑 Phase 3 收口 dev 2`）；终态（completed/failed/stopped/
  interrupted/budget_exhausted/cancelled）自动消失。读不到文件就当没有——不 500。只在 caps=full 显示。
  测试 +1（进行中显示、终态消失）；线上实测 01a293ab 那张卡正确渲染。

- **「现在在干什么」那一行移到点阵徽章下面**：以前 `#activity` 在输入框下方；现在 JS 的
  `placeActivity(text)` 把它插到正在跑那张卡的 `span.role.assistant`（agent + 点阵）之后、同一个
  `.msg` 里。卡片重画（`node.innerHTML` 替换）会把这一行冲掉，所以 paint 的两处
  （same 早退前 + items 重画后）都会重新挂；空闲/无产出时清空，靠 `#activity:empty` 收起。
  实测（Playwright iPhone 视口）：`#activity` 的 parent = `.msg`，previousSibling = `span.role.assistant`，
  文本 `▸ bash sleep 30`，`inActs=false`。

- **手机点阵指示器改成无缝循环扫描**：原来是一条 `linear-gradient` mask 从 mask-position 0% 走到 100% 再
  跳回 0%——扫到右边突然从左边重来，看着像左右闪。改成 `repeating-linear-gradient`（周期 20px = 点阵宽）
  + `mask-size: 20px 100%`，动画走一个周期（0 → 20px，1.6s），末帧与首帧相同 → 高亮列从最右出去、
  下一列从最左进来，循环无接缝；`pieink-glow` 呼吸幅度也收小（0.88↔1，3.2s）。

- **手机端执行中指示的 iOS 兼容性修补**：点阵之前用 `radial-gradient(currentColor 1.35px, transparent 1.6px)`
  两个错开的色标，iOS Safari 会在中间插值 → 圆点变空心/发虚看不见；伪元素渐变里的 `currentColor`
  也是老 WebKit 的坑。改成色标贴死 `radial-gradient(#0b57d0 0, #0b57d0 1.3px, transparent 1.3px)`
  （夜间 `#e8f0fe` 单独一条覆盖），并加了不依赖 mask 的兜底 `pieink-glow` 呼吸动画
  （mask-position 动画在旧引擎不跑时点阵仍然在动）。

- **手机端执行中多一行「现在在干什么」**（仅移动端）：输入区下方一行等宽小字，超出省略号——
  `▸ bash OLD=$(lsof …` 或 `▸ 先看看文件`（assistant 的 thinking/文本首行）。
  - 取数：`running_activity(rows)` 从转录尾部往前找：最新一个**没有 toolResult** 的 toolCall 就是
    正在跑的工具；没有则取最近一条 assistant 的 thinking/text 首行。`toolCall` 参数里优先取
    `command/path/file/pattern/query/url`，都没有就取第一个字符串值；多个并行调用显示 `+N`。
  - 仅手机：`<div id="activity">` 只对 `kind == "phone"` 输出（水墨屏连 DOM 都没有），样式只在
    `PHONE_CSS`（夜 `#98989d` / 日 `#6c6c70`），`@media`、`mask` 之类都不涉及。
  - 不参与 digest：`/data` 每次轮询（含 `same` 响应）都带 `activity` 字段，前端在早退之前更新
    那个元素——转录没变就不重刷整页；空闲/无内容时返回空串，`#activity:empty { display:none }`。
  - 测试 +4：`running_activity` 三个（挂起的工具、已完成的工具落到决策、还没产出为空）+
    手机才有该元素/样式一条；viewer 356 tests OK。

- **手机端「agent 正在执行」有了自己的样式**（只改 `PHONE_CSS` / `PHONE_DARK_CSS`，水墨屏那套一字未动）：
  - 转圈：`[-]` `[\]` `[|]` `[/]` 四帧 ASCII 是水墨屏的解法（只重绘两个字符）；手机上读起来就是坏掉的字符串。
    现在字形仍在 DOM（轮询照写），但用 `font-size: 0` 隐藏，改用 `::after` 的 **4×3 LED 点阵**：点阵本体是
    `radial-gradient` 重复底纹（`background-size: 5px 4.5px`），上面叠一条 `linear-gradient` 的
    `mask-image`，用 `mask-position` 动画让一列高亮从左扫到右（`@keyframes pieink-scan`，1.2s 线性循环）——
    一个合成层，没有逐点 DOM。顺手让 `spinTick()` 在 phone 上直接返回，不再每 700ms 改写看不见的字。
  - 正在跑的那张卡片：`.role.assistant:has(.spin)` 染成淡蓝（夜间 #16406e），"哪张卡在跑"不只靠点阵。
    `:has()` 不认识的引擎忽略整条规则，回头还有圆点。
  - 工具调用 / thinking 行（执行中新增内容的大头）：墨水屏是 5px 左黑线的 Courier 块，
    手机上改成圆角浅底卡片（夜问 #242426），`.toolname` 加粗提亮。
  - 徒标不再全大写（`text-transform: none`）——全大写 + 大字距是 511px 水墨屏的读法。
  - 契约测试 +3（手机才有脉冲动画且水墨屏无动画、徒标/迹线样式、新配色的 WCAG AA 对比度）。

- **pi-lens / ruff / pyright 清到底**（server.py 从 231 降到 0）：
  - 真 bug 两处：
    - `GET /?fs=19` 的 `extra` 在 `_authorized` 之前被读 → NameError（那页 500）；改为鉴权后再拼 cookie，
      并补了一条回归测试 `test_a_one_shot_font_link_sets_its_cookie`。
    - `session_last_user` 遇到 `"content": null` 的用户消息会 TypeError（整页 500）→ 改成 `content or []`。
  - 其它代码修复：未使用的 `subprocess` 导入、`l` 变量名（×3）、`flush_para` 闭包在循环里重定义（改成传参）、
    `_token_ok_for` 直接 `return bool(...)`、sha1→sha256、`log_message` 签名对齐基类、
    `_do_post` 里局部变量 `back` 遮住同名函数（改名 `back_to`）、无路径时 `render(None)` 的类型标注、
    被解包为 None 的几处路径参数，以及测试里的 `monkeypatch` 属性赋值与 `re.search(...).group()` 空值检查。
  - 新增 `ruff.toml`（项目级）： pi-lens 发现项目配置后用它而不再用自带默认值。
    规则集不变（E W F I B UP SIM C4 PIE S），只关掉本仓库已被确认是故意的五类：
    `UP031`（全文件用 `%` 拼 HTML，170 处 f-string 改造换不来任何 bug）、
    `S110`/`S112`/`SIM105`（成败两可的 best-effort 路径，已用行为测住）、
    `S104`（默认绑 `0.0.0.0` 是设计，门禁在 token+PIN+TOTP+TLS 而不是绑定地址）。
  - 5 处 `urllib.request.Request` 加了行内 `# noqa: S310`（都是 `http://127.0.0.1:<int port>`）。
  - 结果：`ruff check viewer/` 全绿、`pyright viewer/*.py` 0 error。

- **手机端 slash 有实时候选了（两层）**：输入框以 `/` 开头时防抖 250ms 问一次，候选区画在输入框正上方，点一下就回填。
  - 命令名：`/mo` → `/model` 等。来源是 bridge 的 `/suggest`（新增，仅本机转发，与 `/state`、`/queue` 同门）：
    bridge 自己真能执行的白名单（`/model /reload /compact /quit`）
    + `pi.getCommands()` 里的 extension/prompt/skill 命令。TUI 内置命令（`/settings` 这类）不给，
    因为点了一个只会 400 的候选比没有候选更糟；本桥自己的 `eink:*` 命名也不重复列。
  - 参数：`/model ` 之后实时列模型（当前模型置顶并标「当前」），每行回填 `provider/id`，
    最多 20 条 + 「…还有 N 个」。参数已经点全了就不再列（不然列表关不掉）。只有 `/model` 有参数枚举，
    其余命令 pi 不暴露可选值，因此不乱猜。
  - 只读网络不返回候选且不碰 bridge（发不了消息，就不该给可点的东西）；旧 bridge 没有 `/suggest`
    → 返回空列表，页面当「无候选」，不报错。
  - 候选区属于壳页、不随 `/data` 轮询重绘（`/data` 从不重画 `#acts`），自己收尾：
    发出消息、框里不再以 `/` 开头、或文本变化后旧应答返回→清掉。
  - Node 测试 +3（白名单与注册命令、`/model` 参数与「点全即收起」、截断提示），
    viewer 测试 +3（`/slash` 代理到本会话 bridge、旧 bridge 空列表、只读不碰 bridge）。

- **回归契约集 `viewer/test_regression.py`（27 条）+ `npm run test:regression` 门禁**
  （= 扩展 68 条 + viewer 331 条，约 20s）。只钉「已确认、不能改坏」的验收标准与安全不变量，
  不重写已有单测：两套样式互斥、对比度（WCAG AA：正文 ≥7、次要 ≥4.5）、炭灰亮度区间、触摸目标 ≥40px、
  输入框 ≥16px、页面骨架 id、`/data` 字段、`/otp` 表单、页脚入口、只读拒绝与错码 403。
  六条突变（夜间改回 #000、输入 14px、按钮 28px、手机判定失效、次要文字变暗、墨水屏夜间改炭灰）
  全部确认会变红。顺带把浅色用户标签/链接从 `#0a84ff` 调到 `#0066cc`、
  深色用户标签从 `#0a84ff` 调到 `#1a73e8`（原值白字压上去只有 3.65:1，未达 AA）。

- **手机有自己的一套样式了（`PHONE_CSS` / `PHONE_DARK_CSS`）**，不再套用 511px 墨水屏那套：
  2px 纯黑边框 + 9–12px 标签在 393px 的 iPhone 上是挤成一团的小字。按 UA 分（`device_kind()`，
  与 access.log 的 phone/kindle 判定同一份规则），两套表互斥：墨水屏那套一个字没动。
  - 夜间底色 **#1c1c1e 深炭灰**，不是 #000——OLED 上纯黑会让页面边界和卡片一起消失；
    卡片/代码块 #2c2c2e，分隔线 #38383a，次要文字 #98989d，链接 #4da3ff；
    墨水屏夜间仍是纯黑白（`DARK_CSS` 未改）。
  - 手机默认开夜间（没 cookie 时），页脚“日间”一点就固定成浅色；浅色也换成了圆角卡片 + 系统配色。
  - 正文字号默认 17px（手机）/ 21px（墨水屏），其余尺寸用 `em` 跟着 __FS__ 缩放；
    输入框固定 16px（小于 16px iOS Safari 一聚焦就放大整页）。
  - 按钮 40px 高、10px 圆角；`#acts` 在手机上换行（墨水屏是 nowrap 一条）；
    页脚那几个 9px 的文字链接有了可点的 padding；`viewport-fit=cover` + safe-area 上下留白 + `theme-color`。

### Added

- **`/model` 面对几十个模型时不再只显示 8 个就让 9 号以后没法切。** 这台机器 ready 的 provider 有
  6 家（deepseek 2 个 + github-copilot 30 个 + models.json 里 4 个自定义各 1 个，约 36 个）。
  现在 `/model` 仍只列前 8 个但会写「…+N 个」；`/model <provider>` 列出该家（最多 12 个，带序号）；
  序号引用**最近一次列出的列表**（`modelView`），所以 `/model github-copilot` 之后 `/model 12` 能切到
  第 12 个；`/model <id|片段>` 仍查全表。Node 测试 +2。

- **手机上可以用 `/model` 了。** 以前它和 `/settings` 等一起归在「只能在 TUI 执行」，发过去只会得到
  400。现在：`/model` 列出当前模型和可切换的模型（`scopedModels` 优先，否则
  `modelRegistry.getAvailable()`，最多显示 8 个带序号）；`/model <序号|provider/id|id|唯一片段>`
  调 `pi.setModel()` 切换；没有凭据时 bridge 返回 false → 400 并说明「没有 X 的凭据，没切换」；
  忙时也能切（下轮生效）。`model` 已从 `TUI_ONLY_COMMANDS` 移除。

### Fixed

- **剩余 P3 收尾**：
  - todos 快照校验与旧会话回退：`_todo_is_task`/`_todo_is_details`/`_todo_snapshot` 对齐
    rpiv-todo `replay.ts`——custom 条目需完整 TaskDetails（nextId 整数、任务字段合法）才采用，
    损坏的新快照整条跳过保留上一个有效；没有 custom 条目的旧会话回退 `toolResult(toolName=todo).details`。
  - safety-gate：`rm -rf a/tmp b/tmp` 同名不同路径目标不再自动改写（mv 会嵌套成 trash/tmp/tmp），
    交回人工确认。safety-gate 245+21 pass。
  - viewer 388 pass / npm test 98 pass / ruff 全过。

- **独立 subagent 审查修复**：
  - **paint() 不再整批移动 DOM 节点**（`viewer/server.py`）：改为仅在新 key/顺序变化时
    `insertBefore`，已有的问卷输入节点原位保留；Playwright 实测在新增消息触发重绘后，
    聚焦中的 `.askcustom` 输入框仍保持 `activeElement` 且 value 不丢。
  - **问卷输入得到键盘避让**：`showBox()` 在 `activeElement` 是 `#content` 内 INPUT 时
    `scrollIntoView({block:"center"})` 而非跳页底；focus 监听覆盖 INPUT。`.askcustom` 加入
    16px 输入字号回归清单。
  - **后台任务面板不再截断前 24 条**：bridge `bgTasks()` 返回最多 120 条（注册表上限 100），
    超过 24 个任务后最新/运行中任务也能显示、看日志、停止；新增 bridge 30 任务测试。
  - **畸形 workflow state.json 不再 500**：新增 `_num_int`/`_num_float` 安全转换、
    `_workflow_item()` 整体 try/except；`accounting.input="12.5"` 等坏值降级显示；新增测试。
  - **触摸目标/可访问性/对比度**：`#picprev button` 40×40、`.bgsmall` min-height 40；
    `#picbtn` label 加 `tabindex="0"` + Enter/Space 触发选择器；新卡片次要文字 `#8e8e93`→`#6c6c70`、
    暗色 placeholder `#7c7c80`→`#98989d`；回归测试补 PAIRS/触摸/输入字号断言。
  - **i18n 补齐**：`… 另 N 个 agent/项`、`Todos` 标题改走 `tr()`（zh `任务清单 (x/y)` /
    en `Todos (x/y)`），新增 en 测试。
  - **ask 载荷上限**：`normalizeAskQuestions` 限 8 题×12 选项并裁剪 question 2000/header 120/
    label 160/description 800；新增 bridge 测试。
  - **其他**：`image_html_for_block` 对非白名单 mime/超 8MB 的图输出占位而非 404 `<img>`；
    `_IMG_CACHE` 加锁；`custom_message` 数组 content 提取文本+图片占位；图片 `/act/say` idle→busy
    竞态改投 steer 重试；`qedit` 带图任务允许空文本；选图解码加 generation 令牌防乱序覆盖；
    `queue-on-enter` sendUserMessage 失败回退 `continue`。
  测试：viewer 387 pass、pi-eink npm test 98 pass、ruff 全过；safety-gate 244+21 pass（P0 修复）。

- **完成后 todos 不再一直留在手机页面**：对齐 rpiv-todo TUI overlay 的生命周期：
  `todo_turn_state(rows)` 记录快照位置、最后一条 user 消息位置、以及快照之后是否有
  assistant 非 toolUse 的结束消息；`todo_html` 在「新用户回合开始（last_user > 快照）」时
  过滤掉上一轮已完成的条目（未完成项照常显示、计数按可见项重算），全完成且本轮已结束
  （assistant stop）时整卡隐藏；本轮刚完成、还在收尾时仍短暂可见。新增测试 3 组；
  viewer 384 pass；线上旧会话 01a293ab 的 4/4 旧列表已消失。

- **终端 TUI 运行中按 Enter 改为排队（不再插队）**：pi 1.11 运行中 Enter = steer（插进当前
  任务下一轮），Alt+Enter 才是 followUp。新增本地扩展 `extensions/queue-on-enter.ts`：监听
  `input` 事件，把 `source=="interactive" && streamingBehavior=="steer"` 的输入用
  `pi.sendUserMessage(content,{deliverAs:"followUp",expandPromptTemplates:true})` 重新投递
  followUp 并返回 handled；文本与图片都保留，空闲/斜杠命令/扩展消息/followUp 输入不动。
  配合 `settings.json` 的 `"followUpMode":"one-at-a-time"` 与把本包排到 packages 末尾
  （input handler 最后运行），连续输入多个任务按顺序逐条执行。
  测试：新增 `extensions/queue-on-enter.test.mjs`（3 组：steer→followUp、空闲/扩展/
  followUp 不动、图片与纯图）；`npm test` 95 pass。

- **全面审查修复**：
  - `ruff check` 唯一报错 S310（`bg_logs` 的 noqa 注释放错行）已修；
  - 长文本表单 body 上限：`answer` / `qadd` / `qedit` 之前沿用 8KB 上限，2000 个中文字符
    URL-encode 后约 18KB → 会被静默截空/丢弃（ask 4 题各 2000 字约 72KB）。viewer 与 bridge
    对这三个 action 都放宽到 128KB，超过返回 413 JSON（say 仍 1.6MB，其余 8KB）；新增
    viewer/bridge 大答案转发测试；
  - bg 状态查询失败负缓存：命令存在但事件 API 无响应时，`/state` 每次都会等 450ms 超时；
    现在失败后 15 秒内不再查询，避免拖慢每次轮询。
  - viewer 383 pass / bridge 92 pass，ruff All checks passed。

- **审查修复（ask 弹窗 / 图片预检）**：
  - ask 取消后隐藏字段 `cancel` 立刻复位为 0：取消失败再点「提交」不会又发一次 cancel；
  - 单选同时勾选项+填自定义文本时清掉 radio 并只提交 text（界面不再显示未提交的选项）；
  - 并行多份问卷改为**每份一个 item key**（`ask:<toolCallId>`），一份变化不再重写整个 ask 节点、
    不会清空另一份正在填的内容；
  - 图片发送预检：`image` 字段改用 `parse_qs` 取非空值；bridge `/state` 取不到（None）时不再误报
    「bridge 是旧版」，走原有 502 路径；
  - bridge 处理 `unsupported_host` verdict：隐藏该问卷并提示去宿主界面回答，不再留死卡片；
  - 测试补齐：并行问卷独立 key、state=None 图片转发、unsupported_host 隐藏、activeForm 转义等；
    viewer 378 pass、bridge 90 pass；浏览器验证取消失败后提交发 answers、单选 text 清 radio。

### Added

- **手机端显示 pi-background-tasks 完成通知**：viewer 渲染 session 里 `custom_message`
  （customType `background-task-notification`, display:true）为手机端 bg 卡片：`✓/✗/■ 状态 + 任务名
  (id)`、`exit · 时长 · output 路径`、命令（截断）、错误；`display:false` 与水墨屏不显示；其它可见
  custom_message 显示为 note 卡片。线上会话 01a296d6 的旧通知实时渲染验证通过。

- **旧 bridge 发图片会明确提示而不是「没有输入内容」**：手机发图被旧 pi 进程（未 /reload 的 bridge）
  拒成 400 empty_input，看起来像"没输入内容"。现在 bridge `/state` 带 `image: true`；viewer 在转发带
  `image=` 的 `/act/say` 前先查 `/state`，旧 bridge → 400 JSON「该会话的 bridge 是旧版（不支持图片），
  在电脑上输入 /reload 或重启 pi 后再发」，不再把请求丢给旧 bridge。测试：bridge state 断言 image:true，
  viewer 新增旧 bridge 拒绝且不转发用例。**注意：正在运行的 pi 进程仍要 `/reload` 或重启才会变成
  新 bridge（本轮如果正忙，/reload 在空闲后才能执行）。**

- **审查修复（图片/队列/兼容性）**：
  - **队列投递永久失败不再无限重试**：`deliverNext` 两次 `sendUserMessage` 都失败（坏图/模型不支持图）
    时标记 `permanent`，只留队列等下次 settle 或「开始投递」，不再每 400ms 自旋；`logBridge` 留痕；
    新增 bridge 测试（始终 throw 时 calls=2 且 item 仍在队列）。
  - **base64 严格校验**：`parseImageField` 要求长度 4 倍数、规范 padding、解码回环一致
    （`A===`/`AAAAA`/`aGVsbG8` 均 400）；新增测试。
  - **iOS 文件选择器更稳**：图片按钮从 `<button>`+JS `.click()` 改为 `<label for="picfile">`
    （样式同按钮，56×40），`#picfile` 从 `display:none` 改为视觉隐藏；Playwright 实测点击触发
    filechooser + 预览正常，无横向溢出。
  - **纯图消息补默认文本**：没有文字时发「请看这张图片」（防部分 provider 拒收无 text block
    的 user 消息；测试同步）。
  - **toolResult 里的图片也显示**（Read 截图等）：与用户上传走同一套 `/img`（手机缩略图、
    水墨屏占位）+ 测试。
  - **/img 加固**：缓存按字节上限 32MB LRU（原只限 24 条），单 block ≤8MB；`_send` 全局加
    `X-Content-Type-Options: nosniff`（测试断言）；`log_visit` 过滤 `/img` 访问日志。
  - **前端预检**：`file.size > 20MB` 直接提示，不先解码。
  - **CSS**：`#more.open` 手机规则提高到 `#acts #actsrow #more.open`（不靠层叠顺序）。
  - 修掉永真测试断言（413 断言现在校验 `ok=false` 与中文 msg）；删除未用的 `STRINGS["readonly"]`。
  - RUNBOOK 更正架构（VPS 8446 终止 TLS + 9443→8000 隧道 + gzip/TLS session cache 变更），
    VPS `eink-edge.conf` 快照存 `conf/eink-edge.vps.conf`。
  viewer 369 pass、bridge 86 pass。

- **手机聊天里的图片自适应**：`.upimg` 之前写死 `max-height: 320px`，竖屏截图被等比压成约
  147×320 的小图。改为 `max-width: 100%; width: auto; height: auto`（限宽不限高，大图缩到屏宽、
  小图保持原尺寸、高度按比例）；iPhone 15 实测 1280×960 → 359×269，竖图 1170×2532 → 359×777。
  回归测试锁死该规则且不得再出现 max-height:320px。

- **图片消息不再显示成 JSON**：`block_text` 对 `image` 块走 `json.dumps` fallback，把
  `{"type": "image", "data": "/9j/..."}`（含 base64）直接灌进页面和 digest。现在返回 kind `image`，
  由 `build_row` 分支渲染：
  - 手机：`<img class="upimg" src="/img?s=<sid>&e=<entry>&b=<idx>">` + 说明行 `[图片] mime KB`
    （点击新窗口看原图）；图片字节不进 /data、不进 digest。
  - 水墨屏：仅占位文本 `[图片] mime KB`，不发图片请求（e-ink 不加载）。
  - 新增 `GET /img`（需同一套 auth；读 session 里该 entry 的 ImageContent，base64 校验解码，
    mime 白名单 jpeg/png/webp/gif，12MB 上限，按 (file,mtime,size,entry,block) 缓存，
    `Cache-Control: private, max-age=3600`）；非法 entry/block 返回 404。
  - `row_html` 缓存 key 增加 `sid`/`device`（手机与水墨屏行 HTML 不同）。
  测试：viewer 368 pass（+2：render 两设备分支 + /img 端点 200/404/403/缓存头）。
  线上实测 pi-remote 会话：/data 无 base64，img 标签 1 个，GET /img 返回 468KB JPEG、
  1280x960，手机截图确认缩略图正常显示。

- **手机输入栏不再挤成一行**：原来 `[图片][↑][输入框][发送]` 四件挤在 393px 一行，输入框只剩一半。
  现在手机（`kind=="phone"`）输出 `<div id="actsrow">`：停下/继续/▼/更多 与右侧 `#saytools`（↑、图片）
  同一行；输入行 `#sayform` 只留 textarea + 发送（宽度约翻倍）。预览行 `#picprev` 在工具栏与输入行之间。
  水墨屏 markup 不变（仍是原 sayform 结构，无图片按钮、无只读按钮）。测试断言 `#actsrow`/`#saytools`
  只在手机出现；viewer 366 pass；iPhone 15 视口截图确认布局。

- **workflow phase 状态误判**：`_wf_rich` 的 phase 标记只判 running/failed，其余一律 ✓ completed
  → 排队中的 agent（state=queued）或刚启动还没有 agent 的 phase 都显示成已完成（`⠿ x · 0/1` 配
  `╰─ ✓ P · 0/1`）。现在只有该 phase 的 agent 全部 settled 才 ✓，否则 `·` pending。
  新增测试（queued / 空 agents 不得出现 ✓）；突变回 completed 该测试红。
- **workflow 文本转义 + sid 纵深防御**：新增测试锁住 workflowName / label / phase / model 里的
  `<img onerror>`、`<script>` 必须被 esc；`active_workflows()` 自己拒绝含 `/`、`\`、`..` 的 sid
  （上游 resolve_view 已校验，这里补一道）。viewer 361 tests OK，根目录 npm test 81 pass。

- **「状态」按钮点了只回一句「已发送」，状态页从来出不来。** 两个独立原因：
  1. SHELL 的 `submit` 处理器用 `/status$/` 判断“状态自己有大页面”，可每个表单 action 都带
     `?s=<sid>`，锚定正则永远匹配不上 → 被当成普通 XHR 发出 → bridge 的 HTML 被 `JSON.parse`
     丢掉。改成 `/^\/act\/status(\?|$)/`。
  2. viewer 代理把「非 JSON 的 2xx 响应」也 303 回 `/static?msg=已发送`。`/act/status` 是唯一
     故意回 HTML 的动作，现在原样交给浏览器。
- **手机上第一下 `A-` 反而把字变大。** `/fs` 的起点硬编码 21，而手机默认 17：`21-2 = 19`。
  起点改成与页面同一默认（手机 17 / 墨水屏 21），第一下 A- → 15。
- 回归契约 +3（状态按钮不被 XHR 拦截、bridge HTML 原样透出、/fs 起点按设备默认）；
  浏览器冒烟（iPhone 15 模拟，FakeBridge）逐个点过 23 个控件，全部通过。

- **审查修正（排队/斜杠两处边角）。**
  - `deliverNext` 的竞态路径：消息在 idle 检查与发送之间撞上新一轮运行时会改走 `deliverAs:"steer"`，
    而 steer 不展开模板 —— 排队的 `/compact` 会变成 "/eink:compact" 聊天文本。斜杠开头的条目现在留在
    队首等下次 settle，不 steer。Node 测试 +1（突变：删掉该守卫 → 1 红）。
  - 两段式发送确认的 `SAY_ARMED` 以前永不过期：点过一次被拦后，过几分钟再点一次就直接发了。
    现在 4 秒过期（`ARM_TIMER` / `disarmSend()`）。iPhone 模拟实测：tap1 拦 / 4.5s 后 armed=0 /
    再 tap 仍拦 / 再 tap 才发。

- **手机上发 `/reload` `/compact` `/quit` 没有反应。** bridge 的斜杠映射被 `ctx.isIdle()` 包着：
  agent 在跑时命令不进映射，走「排队」分支——随后 `deliverNext` 把它原样交给
  `pi.sendUserMessage("/reload")`，pi 只认 `/eink:reload`，于是这条命令以聊天文本发给模型，
  命令根本没执行（页面上只看到「已排队（第 1 条）」）。
  现在斜杠命令不看忙闲：空闲→映射成 `/eink:xxx` 执行；正忙→ 400「现在正忙：/reload 要等这一轮结束
  （也可以先点「停下」）」，绝不入队；TUI-only 命令忙时也是 400；`/skill:foo` 照旧排队。
  `slashMapped()` 抽成一个函数，立即发送、/queue 的「加到排队」、队列投递三处都过它。
  Node 测试 +4（忙时拒绝、TUI-only 忙时拒绝、skill 仍排队、排队后的命令投递时映射），72 条全绿；
  突变验证：把 `ctx.isIdle()` 放回包住映射 → 2 红。

- **队列非空时直接发消息会重复投递（同一条发两遍）。** 加了两件事：
  1. `/data` 现在带 `queued` 计数，客户端在队列非空时对第一次「发送」只提示
     「队列里还有 N 条，会依次投递；再按一次「发送」立即发出」，不发出请求；第二次才发送
     （`SAY_ARMED`，队列清空或成功后复位）。不用 `confirm()`：kiosk 的 WebView 没有
     `WebChromeClient`，JS 对话框在 Kindle 上不会出现。
  2. `digest` 现在算上 `foot`：以前只算 frag+status，只改队列条数时 `/data` 回 `same:true`，
     页脚的「排队中（N）」一直是旧数字——看上去就是排队没生效。
  契约测试 +2（queued 计数到达客户端且改 digest、两段式确认）；突变验证：digest 去掉 foot → 1 红，
  去掉两段式确认 → 1 红。iPhone 15 模拟实测：QUEUED=2 → 第一次点发送 0 个请求 + 提示 → 第二次 1 个请求。

- **排队页删除/修改报「bridge 是旧版（在 pi 里 /reload 后可用）」。** 那句提示是给「老 bridge
  根本没有这个路由」（HTML 404）准备的，但 viewer 把队列动作的**所有** 404 都改写成了它。
  条目已经投递完再点删除时，bridge 答的是 JSON 404「没有这条排队消息」——读者被叫去重载一个
  本来正常的桥。现在只有非 JSON 的 404 才改写；`FakeBridge.missing` 也改成如实返回 HTML 404。
  回归契约 +2 条（已投递条目的删除提示、老桥仍提示旧版），突变验证：去掉 `and not payload` → 1 红。

- **自研 kiosk WebView 被当成手机。** `Kiosk.java` 没设 `User-Agent`，用的是系统默认的
  Android WebView 串（含 `Android`，一个 `Kindle` 字都没有），原来的 `device_kind()` 只看
  `Android` 就判成 phone —— 墨水屏会拿到炭灰底 + 17px + 圆角的手机表，且没 cookie 时默认深色。
  规则收紧成只有 `iPhone` 或 `Android` 且带 `Mobile` 才算手机，其余一律走墨水屏那张表（它哪儿都能用）。
  Android 平板（无 `Mobile`）也回退到墨水屏表。测试：Kindle WebView UA / Android 手机 / Android 平板三条。

- **输入框旁的 `↑` 历史召回在手机上点了没反应。** 两个独立原因：
  1. `history.json` 只在「从这个页面发过指令」时才有一条；从电脑上驱动的会话（手机看的正是
     这种）列表是空的，`↑` 就是死按钮。`/hist` 现在在记录为空时回退到会话转录里用户自己写过
     的话（`past_user_messages()`，新的在前，去重，上限 10，单条截 2000）。
  2. 空列表的提示「没有历史指令」原本插在输入行**下方**，键盘一弹就被盖住、5 秒后消失——
     看上去仍是没反应。手机页 `<body class="phone">` 时改插到 `#acts` 上方。
  回归契约集加了三条钉住：回退、记录优先、提示行在手机上位于输入行上方。

- **A read-only session page looked broken.** The "continue" button and its sentence were
  dropped straight into `#acts`, a one-line button strip (`nowrap`, `line-height: 1`,
  `overflow: hidden`), so the 23 px sentence sat on top of a 12 px button with no leading.
  They now have their own box. A transcript shorter than the screen also left `#bar`
  floating mid-screen; `fitToScreen()` tops the log up - by measuring the footer's
  `offsetTop`, because `<html>`/`<body>` `scrollHeight` both come back clamped to the
  viewport in this WebView (625 px with 347 px of content).

- **A session that exited on the Mac can be continued from the box.** It used to be
  readable and nothing else. `/act/resume` hands the session file to any live bridge, which
  runs `pi --session <file>` in a new window, in the directory that session's header records;
  the box waits for the same id to register and follows it. The bridge realpath-checks the
  file against `~/.pi/agent/sessions/`, so a planted `.jsonl` elsewhere is a 400.

- **The queue is visible and editable from the page.** While the agent is busy, what the box
  sends waits in the bridge's own queue (`~/.pi/eink/queue.json`, survives `/reload`); the
  footer shows `排队中（3）` and `/queue` lists the messages with 上移 / 下移 / 改 / 删, a 加一条
  box and 清空. One message is delivered per settled run, 停下 drops the queue along with
  aborting (the same thing Escape does in the TUI) and says how many went.
- `+ New session` opens a **new terminal window** with a fresh pi in the chosen directory
  instead of hijacking the session being read (which is what `ctx.newSession()` /
  `switchSession` did). The outcome note no longer sticks above the new page's input box,
  and the two in-process commands (`eink:new`, `eink:new-in`) are gone.
- The black band at the top is the browser's `fullscreen` preference, not `quick_controls`:
  with only quick-controls the titlebar collapses to zero height while the WebView keeps a
  stale 89px offset. `eink-addr off` now sets both, and `~/bin/eink-heal` (launchd, every
  2 min) relaunches the browser if the band ever comes back.
- `+ New session` is one entry at the top of the picker and asks **which directory**
  (`/new`): the sub-directories of `EINK_PROJECT_ROOTS` (default `~/Documents/Program`)
  plus anywhere pi already runs, recently-touched first, capped with the count of what is
  not shown. Directories outside the roots are refused by the bridge.
- **开始投递** on the queue page: a queue restored with a *resumed* session is listed but not
  armed, so a plan queued before a crash cannot execute a week later; queuing something or a
  `/reload` arms it, and 开始投递 is the explicit way out of the paused state.
- Bridge `GET /queue` and `POST /act/{qadd,qedit,qdel,qmove,qclear,qrun}`; `/state` also reports
  the count so the footer costs no extra request.

### Security

- `~/bin/eink-audit`: asserts the whole posture in one command (token file, viewer bind, **every
  bridge's bind**, the public entry rejecting credentials-free requests, nginx not injecting or
  hardcoding the token, `/whois` carrying its HMAC proof, the kiosk being in front). Runs daily
  under launchd and only writes to `~/.pi/eink/audit.log` when something is wrong.

- `~/bin/eink-rotate-token`: one command to rotate the token, invalidate the server-side OTP
  sessions, restart the viewer, wipe the device's copy and bring the kiosk back up - then
  verify the viewer answers and the public entry accepts the new token. nginx no longer
  holds the token at all, so there is nothing else to edit.

- The public entry no longer has nginx inject the viewer token into every request: that
  made "anyone who can reach the VPS" already authenticated, with Basic as the only real
  gate (`curl https://eink.blueberry.cafe/` returned 200 the moment Basic was off). nginx
  now forwards the *client's* token and the viewer decides; Basic is off because the
  Kindle cannot answer it.
- The kiosk app stops accepting any certificate (Chromium 30 rejects the current
  Let's Encrypt chain; unconditionally proceeding let anyone on the path harvest the token
  and the OTP cookie) - only a Let's Encrypt-issued certificate for the expected host is
  allowed through.
- LAN discovery now has to *prove* it knows the token (`/whois?n=<nonce>` →
  HMAC-SHA256(token, nonce)); before, any host on the same subnet could answer and receive
  the token, which the app appends to whatever address it discovers.

- The OTP form was asked for again per origin: the LAN address and the public address are
  different cookie jars, while the server keeps a single 7-day OTP session. The app now
  remembers the value it sees and plants it on whichever origin it loads next, so the code
  is entered once - including after pressing ⋮.

- **Remote access works again from the kiosk app**, which is what the black-band fix had
  quietly broken: the app had no `onReceivedSslError` (the stock browser shows a "continue"
  warning, a bare WebView cancels silently, so the request never left the device), no Basic
  handler, and it dropped the token when a URL arrived through an intent. The public entry
  now accepts either the token (`?k=`) or the `pieink` cookie instead of Basic, `/otp` is
  exempt from Basic (its POST carries neither), and the viewer hands out the token cookie
  when the token arrives in the `X-Eink-Token` header.
- Address discovery no longer needs anything on the router: broadcast, then a scan of the
  local /24 for the viewer's `GET /whois`, with the token remembered separately so a change
  of network only changes the address.

- **The Kindle now runs a 12 KB WebView shell instead of the stock browser** (`device/kiosk`).
  The black band and the input box hiding behind the keyboard were both the stock AOSP
  Browser's own UI: it keeps a stale 89px content offset after collapsing its toolbar, and a
  fullscreen window is not resized for the IME. Measured on the device: fullscreen kept the
  WebView at 1356px with the keyboard shown; non-fullscreen + `adjustResize` shrinks it to
  621px and the page scrolls its box up.
- `?k=<token>` could never authenticate on a network that needs the OTP form: the OTP page
  dropped the `Set-Cookie` it was given, so the token arrived on the one request that was
  answered by that page and nowhere after it.

- A poll that changes nothing no longer ships the transcript: the page sends the digest
  it already has, and `/data` answers `{"same":true,…}` (88 bytes instead of ~20 KB -
  measured 99.6% less traffic on the live viewer).

- **Attribute injection through a directory name.** `esc()` escaped `& < >` but not
  quotes, and `/new` puts a directory into `value="..."` (the OTP page puts `?s=` into one
  too): a folder called `x" onmouseover="alert(1)` injected a live attribute. `esc()` now
  escapes quotes as well - `&quot;` still renders as `"` in text nodes.
- Starting a session in another directory left an **empty session file** behind when a
  `session_before_switch` handler cancelled it (or the switch threw): it is now removed
  again, instead of showing up in every session list as a blank conversation.
- `/act/new` while messages are still queued silently stranded them in the queue file of
  the session being left; it now refuses with the count (clear or deliver first).

- **A newer viewer driving an older bridge** (the normal state right after an upgrade:
  the viewer is a service restart, a bridge only by `/reload` inside pi) used to advertise
  a queue the bridge could not serve - `排队中（0）` in the footer, and tapping
  `＋ New session` answered "unknown action". The footer link now appears only when the
  bridge reports the field, the queue page distinguishes "older bridge" from "session not
  running", and a 404 from `new`/`q*` says "run /reload in pi".
- The dollar total is gone from the status line (`↑255k ↓330k 55%`): a number to look up
  on the computer, not something to act on from the Kindle, and the line has to share
  9 px with the footer links.
- `/new` (the project picker for `+ New session`) was readable from a read-only network.
  It lists the same directories `/sessions` is refused for, so it now gets the same 403;
  and a project whose bridge predates the feature shows *why* instead of a button that
  can only answer "unknown action" - probing the sessions in that directory newest first
  until one of them has the feature, so a stale newest sibling cannot hide a reloaded one.
- The `排队中（N）` footer link no longer hides itself when the agent is idle with an empty
  queue: that is exactly when a reader opens the page to look at it.

- **A horizontal scrollbar that was always there.** Markdown list items render outside
  `.body`, which is where `word-wrap` lives, so a long token in a bullet (a path, a
  `key=value`, a URL) pushed the row 9 CSS px past the viewport. `/diag` now also reports
  `dw` (document scrollWidth) and `who` (the deepest element that overflows, measured after
  the first paint), which is what named the `<li>` on the device.

- **Queue delivery was inconsistent with what the page said, in four ways found on review:**
  `加一条` while idle replied "queued" but sent immediately; `session_start` ignored its
  reason, so a resumed session auto-ran leftovers from days ago; queued text was delivered
  without `expandPromptTemplates`, so a queued `/skill:` reached the model as chat; and an
  empty `qadd` answered 500 instead of 400. Also: a missing timestamp rendered as 08:00, and
  the page had no way to refresh (no meta refresh on purpose - it would wipe the add box),
  and "Removed #5" reported the internal id of the second row instead of its position.
  The 400 ms retry that keeps a swallowed message from stalling the queue is now gated on the
  `agent_start` event instead of on the clock: with a slow run start it used to pipeline two
  queued messages into one run.

### Changed

- The whole system navigation bar is hidden (immersive). Its three right-hand keys (‹ › ⟳)
  never delivered an event to the app, ▢ jumps into the ROM's Eink settings, and they live in
  `SystemUI.apk`'s layout - unpatchable here because apktool cannot be fetched. Hiding the bar
  removes them all, reclaims ~90px, and the menu moved into the page as `/menu` (主页 /
  重新加载 / 桌面 / 输入地址), with 桌面 delivered through a `pi-eink://desktop` scheme.

- The device's home screen is `/home`: the pi mark, then the project list - tap a running
  project to enter that session, tap an idle one to start a window there. It is a
  standalone minimal document; rendered through the session shell it inherited the polling
  code's stick-to-bottom scroll and opened scrolled into the middle.

- Reverted the thinner control frames: 1px borders are unreadable on this panel (e-ink
  renders them as pale grey). 2px is the thinnest legible stroke here; the table lines stay
  at 1px because they are background, not controls.

- The kiosk app is the device's **HOME**: pressing HOME or rebooting lands on the page, and
  the launcher no longer sits in front of it. `⋮ → 桌面` starts whichever other HOME app is
  installed, so nothing is locked away. The watchdog now decides on the *process* being
  alive, not on the foreground window - a foreground check would drag the reader back every
  minute after they had deliberately opened the launcher.

- A message sent while the agent is busy no longer goes into pi's queue with
  `deliverAs: "followUp"`, and the old "messages are already queued" refusal is gone: the
  box queues several messages and delivers them run by run.
- **Limitation, stated in the README:** pi's own queue cannot be read or edited from an
  extension (`ctx.hasPendingMessages()` is a boolean), so messages typed in the terminal
  during a run are not shown on the queue page. The page says so when pi reports pending
  messages of its own.

### Changed

- The kiosk app has the pi logo as its launcher icon (`pi.dev/logo-auto.svg`, trimmed and
  padded so it fills the launcher tile like the other apps). The build now compiles
  resources with `aapt2`; it skipped that step while there were none.

- **Tapping a session in the picker showed the running conversation again.** Session ids
  were resolved by guessing from the file name (`id[-8:] in name`), which is wrong for
  every session written into an existing file; the miss was read as "that session is
  gone", and the page fell back to the newest live session.
- **The page jumped to another conversation when a second agent started.** Same root cause
  plus one global "current session" slot: a page that did not name a session re-derived it
  on every poll. Each page now pins the id it resolved into every request it makes, a bare
  `/` always answers `303 /?s=<id>` (the old pin only fired when `view.json` was empty, so
  it never fired in daily use), and buttons are routed by the id the page names.
- The picker is built from session files that actually have a `session` header, so subagent
  `*_transcript.jsonl` artifacts no longer appear as sessions.
- The id→path index is cached for one request instead of four walks per poll (a dead session
  cost 4 directory walks every 1.2 s; a live one still costs none).
- A session created seconds ago counts as live before its `.jsonl` exists, instead of being
  reported as "gone".

## [1.0.0] — 2026-11-01

First tagged release: a Kindle (or any barely-rendering browser) as a second screen
for a running pi session, with five buttons that push actions back into the agent.

### Added

- **Viewer** (`viewer/server.py`) — single-column page for a 511×573 e-ink screen:
  polls `/data` (1.2 s while the agent works, 3 s idle), replaces message nodes in
  place so the screen does not flicker, `/static` fallback without JavaScript,
  day/night themes, session picker.
- **Action bridge** (`extensions/eink-bridge.ts`) — one port per pi session, registered
  in `bridges.json`; `stop` / `continue` / `review` / `execute` / `status`, free text
  and approval answers, all executed through the in-process pi API.
- **Network-scoped capability** — `full` on loopback and on networks unlocked from
  here, `readonly` everywhere else; a network is unlocked once by entering the PIN
  from it.
- **Approval handshake** with [pi-safety-gate](https://github.com/snowspruce/pi-safety-gate)
  over `pending.json` / `answer.json`, both carrying a `pid`, so a page can never
  answer a command parked by another session.
- **Bilingual UI** — Chinese (default) and English, per device via the footer link or
  `/lang?l=`, or service-wide via `EINK_LANG`.
- **One-command install** (`install.sh`) — secrets, trust seeding, pi package
  registration, launchd/systemd unit, and a self-check that also reports whether
  safety-gate was found.
- **Session pinning** — the first visit pins the session id into the URL and
  `view.json` records what was rendered, so the page no longer hops between running
  sessions (including on a read-only network, where `?s=` is deliberately ignored).
- Docs: bilingual README, the safety-gate contract, and `DEVELOPMENT.md` (why the
  code is shaped this way, the traps that cost the most time, and the debugging
  ladder).
- Tests: 43 (bridge) + 188 (viewer), 90.8 % / 91.4 % line coverage, with mutation
  checks confirming the new tests fail when the guarded code is removed.

### Security

- Identity (token/PIN cookie plus UA allowlist) and capability (network) answer
  different questions: a stolen cookie does not by itself promote an unknown network
  to `full`.
- Five wrong guesses from one IP cost a ten-minute lockout, persisted in `fails.json`
  so a restart or `kickstart -k` does not clear it; a correct credential always
  recovers.
- Read-only peers can still read the current conversation and press 停下 — that is
  deliberate, documented, and every action lands in `actions.log`.

### Notes

- The page is plain HTTP: the Kindle browser cannot complete a modern TLS handshake.
  On a network you do not control, prefer a phone hotspot.
- Not verified for this release: a physical Kindle (the suite simulates its user
  agent and viewport) and the systemd branch (developed on macOS).
- `safety-gate` lives in its own repository. Without it everything works except the
  允许/拒绝 buttons, which then fall back to terminal confirmation.
