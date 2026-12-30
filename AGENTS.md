# pi-eink project rules

Global `~/.pi/agent/AGENTS.md` still applies. This file adds repo map, commands, and the
native-client UI contract.

## 多会话并行：编码一律会话 worktree 起步，主 checkout 只作 hub

- 本仓库由多个并行 AI 会话共同开发。**任何编码前先 `./scripts/session-wt.sh start <name>`**，
  在 `~/.cache/pi-eink-worktrees/wt-<name>` + 分支 `wt/<name>` 里干活；主 checkout 只作 hub（持 `main`），
  **绝不直接编辑/提交**。此规则由 `scripts/hooks/pre-commit` 硬拦（在 hub 提交直接失败）；
  确认本机已装：`./scripts/install-git-hooks.sh`（重复执行即更新）。
- 提交一律 pathspec：`git commit -m "msg" -- <paths>`，永远不用 `git add -A` / `git add .`。
- 开工先看谁在同改同一文件：`./scripts/session-wt.sh conflicts <name>`（只读冲突雷达）。
- 推送：`./scripts/session-wt.sh push <name>`（自动 rebase 后推到 `origin/main`）；
  单提交重放用 `./scripts/push-mine.sh`。本仓库当前不设 dev/main 双分支镜像
  （`SL_MIRROR_BRANCH=""`，`SL_DEV_BRANCH="main"`），**绝不 force push / `--no-verify` /
  `SKIP_PREPUSH_CHECK=1`**（git hooks 会拦）。
- 发布/门禁的干净 worktree 也一律用 `session-wt start <release-name>`（位于 `~/.cache/pi-eink-worktrees/wt-<name>`）；
  `build/` 与 `client/PiKit/.build` 留在 `/tmp` 的 worktree 内，发布/上传完成后
  `session-wt clean <release-name>` 回收，禁止在 `Documents/Program` 下长期堆积 worktree。
- 会话收尾：`./scripts/session-wt.sh clean <name>`（有未推/脏改动会拒绝并披露）；
  `/tmp` 残留体检：`./scripts/session-wt.sh audit`；worktree 不放 `/tmp`（viewer 测试把 `/tmp` 当临时目录过滤，且 macOS /tmp 3 天清空）；`~/.cache/pi-eink-worktrees`
  由 `session-wt` 审计/清理，在制品仍须及时 commit/push。
- 现场混着别人的改动：不提交、不全量 `git stash -u`、不 `git checkout --`/`git restore`；
  用 `./scripts/session-wt.sh adopt <name> -- <你的路径…>` 把指定路径改动复制进 worktree，
  再提交推送，主 checkout 原样保留。hub 落后/脏文件用 `./scripts/hub-doctor.sh check|repair`。

## 编辑时拦截（增强层）与 pi 说明

- `.claude/settings.json` / `.zcode/config.json` 挂 `PreToolUse` → `scripts/agent-guard.py`：
  改 hub 文件、hub 提交/整树覆盖 git、`--no-verify`、`SKIP_PREPUSH_CHECK=1` 等在工具调用前被拒
  （Claude Code / ZCode 生效；逃生舱 `SL_ALLOW_*` 见 AGENTS-conventions）。
- **pi 会话当前不读取这两个 hooks 文件**；底线由 git hooks（`pre-commit`/`pre-merge-commit`/
  `pre-push`，对所有 agent 生效）+ 本规约 + `hub-doctor.sh` 兜底。若需 pi 编辑前拦截，
  后续可补一个 pi 扩展调用 `scripts/agent-guard.py`（尚未安装）。
- 本仓库沿用现有发布/部署链路（`scripts/ci_local.sh`、`scripts/native_gate.sh`、
  `scripts/mac_release.sh`、launchd viewer）；不引入 SevenLocks 的 `deploy.sh`/GitHub Actions
  CI 层（pi-eink 无 GitHub Actions 与独立 staging 部署树）。

## 项目是什么

把 Kindle（或任何渲染能力很弱的浏览器）当作运行中 pi 会话的第二屏：只读看板 + 5 个动作按钮
（停下/继续/审查/执行/状态）+ 输入框 + 队列；另有一套原生客户端（iOS/macOS）。

- `viewer/server.py`（7000+ 行）：独立进程（launchd/systemd），只读会话 `.jsonl`、渲染 e-ink HTML、
  HTTP 强制点与动作代理。`viewer/api.py`（3000+ 行）是 `/api/v1/*` 给原生客户端的 JSON API。
- `extensions/eink-bridge.ts`（2200+ 行）：pi 扩展，**在每个 pi 进程内**执行动作
  （`pi.sendUserMessage` / `abort` / `/new` / 队列 / 审批应答 / ask 应答），每会话一个端口（8010+hash），
  注册到 `~/.pi/eink/bridges.json`。`extensions/queue-on-enter.ts` 是排队快捷键扩展。
- `client/PiKit`：Swift Package（Models/APIClient/Auth/SSE/SessionCache/ImageCompression/DeepLink）。
  `client/Apps/Shared`：iOS/macOS 共用 SwiftUI 代码；`client/Apps/{iOS,macOS,UITests}` 壳与用例。
- `device/kiosk`、`device/screensaver`：Kindle 端 Android WebView 壳。
- `scripts/`：`native_gate.sh`（G0–G8 机门口禁）、`native_device_gate.sh`（真机 G5a）、
  `native_fixture.py`（确定性 fixture：真 viewer + fake bridge）、`gates/g1..g8 + mutate_check.py`。
- 运行时状态全在 `~/.pi/eink/`（token/pin/allow_ips/trust.json/bridges.json/queue.json/pending.json/
  answer.json/server.log/bridge.log），**永不入库**。

架构图、为什么这样分层、以及真正花时间的坑，先读 `DEVELOPMENT.md`；门禁矩阵与断言清单读
`docs/NATIVE_GATES.md`；API 契约读 `docs/NATIVE_API_V1.md` 与 `docs/api/native_api_v1.openapi.json`。

## 命令（改完/推送前必跑对应层）

```sh
scripts/ci_local.sh          # 本地 CI（GitHub Actions 已停用删除）：viewer+ruff+G8 + npm test + PiKit + 双端 unsigned 构建；--fast 跳 xcodebuild，--gates 追加 native_gate.sh（G0–G8）
npm test                      # 扩展测试（node --test，桩化 pi API + 临时 HOME）
npm run test:viewer           # viewer 单元 + HTTP 级强制点（约 25s）
npm run test:regression       # = 上面两个，回归门禁
ruff check viewer/            # Python 静态检查（规则见 ruff.toml，勿在源码里 ad hoc 关规则）
cd client/PiKit && swift test # PiKit（无 PIKIT_E2E_* env 时 19 条集成 skip）
scripts/native_gate.sh        # G0–G8 机门，含 G4 公网隧道（需能访问 eink.blueberry.cafe）
scripts/native_device_gate.sh # G5a 真机自动化（物理 iPhone + 局域网 fixture）
scripts/ui_snapshot.sh        # 截图到 /tmp/pi-ui-shots/<stamp>/
python3 scripts/gates/mutate_check.py  # 突变验证：改坏必须变红
```

## 不变量（改代码前先确认不会碰坏）

- **桥必须在 pi 进程内，viewer 必须是独立进程**：外部进程无法调 `pi.sendUserMessage`/`abort`；
  viewer 只读 `.jsonl`，所以 pi 崩溃时页面仍能显示最后状态。
- **身份与能力分开**：cookie/token/pin 回答「你是谁」，网络回答「你在这能干什么」
  （`full`/`readonly`）。只读网络下 `/act/say` 必须 403，且 bridge 一次都不能被调用。
- **每个会话一个端口 + `bridges.json` 注册表**：不能多会话共用一个端口。原子写 tmp 名必须带
  `os.getpid()`，写后 `fsync` 再 `os.replace`（同进程线程 id 也会撞）。
- **`pending.json`/`answer.json` 是 safety-gate 的握手协议**：viewer 只渲染 pid 归属当前会话的块，
  bridge 拒绝应答非自己 pid 的块（409）。两边检查都必须在。
- **凭证校验先于锁定判定**（正确凭证清掉该 IP 计数），同一 stale cookie 每分钟最多计一次。
- **e-ink 页面仍是纯黑白 + 无 JS 可读**：1.2s（忙）/3s（空闲）轮询原地替换；不能破坏
  `#wrap/#content/#acts/#bar/#status/#foottxt` 与 `/data` 字段 `v/html/status/foot/items/busy/spin`。
  老引擎并排布局 `-webkit-box` 与 `flex` 双写、不用 `gap`、`box-sizing` 双写。
- **`viewer/test_regression.py` 是契约集**：变红 = 契约被改，先确认是有意的，别顺手改绿。
- 排查第一步永远是确认跑的是不是新代码：
  `grep 'listening on' ~/.pi/eink/server.log | tail -1`（看 `rev:` 是否为 HEAD）；
  扩展要 `/reload`，viewer 要 `launchctl kickstart -k`。

## 版本与发布同步

- 代码交付：对应仓库 `commit + push` 后，更新 `~/Documents/Program/pi-config/manifest.json` 的 `repos.<name>.commit`，并运行 `pi-config/scripts/doctor.sh`（只接受已知 warning；工作树必须干净）。
- 版本事实源：pi / Node / bridgeProtocol / 第三方插件精确版本 / 四仓库 commit 都看 `pi-config/manifest.json`；插件禁止 `@latest` 或范围版本。
- viewer 部署：重启后必须确认 `healthz=200` 且 `grep 'listening on' ~/.pi/eink/server.log | tail -1` 的 `rev:` 等于 HEAD；App/扩展改动需在 App「设置 → 版本与更新」或单会话重载空闲会话后生效。
- 门禁证据：G0–G8 看 `scripts/native_gate.sh` 日志，G5a 看 `scripts/native_device_gate.sh` 日志；真机锁屏/不可达导致的失败不得声称通过。已知环境问题（如 fixture 端口冲突）修复后必须重跑取单份全绿日志。
- 配置/插件/pi 升级/新机安装规则见全局 `AGENTS.md` 的「仓库与 pi 环境版本管理」与 `pi-config/README.md`；凭据、sessions、`~/.pi/eink`、APNs 私钥永不入库。

## 硬约束（踩坑固化）

- **launchd env 不重读**：`launchctl kickstart -k` 不会重读 plist 的 `EnvironmentVariables`；改 `EINK_APNS_ENV` 等必须 `launchctl bootout gui/501/com.wangke.pi-eink && launchctl bootstrap gui/501 ~/Library/LaunchAgents/com.wangke.pi-eink.plist`，重启后核对 `rev:` 等于 HEAD 与 `server.log` 的 `push: enabled (env=…)`。
- **entitlements/Info.plist 由 `client/project.yml` 生成**：`aps-environment` 写在 `entitlements.properties`（仓库值为 `development`），分发时由 `PiWork Prod Store` profile 注入 `production`——以解包 IPA 校验为准；改 `project.yml` 或新增文件后必须 `cd client && xcodegen generate`，不要手改 `PiApp.entitlements`/`project.pbxproj`。
- **发布以服务端回读为准**：iOS 上传后必须用 ASC API 回读 `processingState VALID`、版本/build、`usesNonExemptEncryption=false`，`altool` 的 `UPLOAD SUCCEEDED` 只是起点；macOS 公证/Sparkle 以 `scripts/mac_release.sh` 输出 `RELEASE OK` + 线上 appcast/DMG 200 为准。发布步骤见 `.agents/skills/pi-work-release/SKILL.md`。
- **凭据只写路径/Key ID**，永不入库/进日志；锁屏/无人值守公证用 `PI_NOTARY_KEY_PATH`/`PI_NOTARY_KEY_ID`/`PI_NOTARY_ISSUER`（钥匙串 profile `pi-eink-notary` 在锁屏会话不可读）。公网明文 HTTP 配对会被 `ServerURLPolicy` 拒绝（仅 HTTPS 或本地/私网 HTTP 允许）。
- **并行会话只提交自己的文件**：多会话共享工作区时用 `git add <自己的路径>`，禁止 `git add -A`/`git commit -a`；并发跑 UI 门禁/截图会抢 8137/8138 与模拟器，用 `PI_GATE_SIM='iPhone 17'` 换模拟器（端口占用 `native_gate.sh` 直接 exit 2），结论必须来自单份全绿日志。
- **pi 语义已定，别在客户端重造**：`runPhase`（`agent_end`≠settle，只有 `agent_settled` 回 idle）、`deliverAs=steer` vs 排队、`active_branch_rows` 会话树活动分支、compaction/branch_summary、`trusted`/`resources` 都以 `viewer/server.py` + `docs/NATIVE_API_V1.md` + schema 为准；改语义前先读 `docs/NATIVE_GATES.md` 的「Pi 语义对齐 P0」并同步 bridge/viewer/PiKit/App/schema。
- **开发避坑清单与发版手册**：`.agents/skills/pi-work-ios-dev/SKILL.md`、`.agents/skills/pi-work-release/SKILL.md`（按需读，不要凭记忆重复踩坑）。

## 改动的常见落点错配

- 改字段/接口时两端一起搜：`viewer/api.py`（Python/serde 名）↔ `client/PiKit/Sources/PiKit/Models.swift`
  ↔ `docs/api/native_api_v1.schemas.json` ↔ `docs/NATIVE_API_V1.md`。
- 前端依赖的 DOM id 与 `/data` 字段在 `viewer/server.py` 的单文件 HTML/JS 里；只有 Python 侧，
  没有打包步骤。
- 两个样式必须互斥：手机 UA 与墨水屏 UA 各拿各的，互相污染会被契约测试抓住。
- 新增可配置项要确认读取路径存在（写了不生效、无日志无报错 = 假控件）。

## 原生客户端开发（iOS/macOS，0.1.3 已发 TestFlight/DMG）

- **状态与待办只看 `docs/NATIVE_CLIENT_PLAN.md`**：实施状态表（✅/⚠️/❌ 逐项）、尚未完成项、B/I1/I2/M/Q 五条工作流的剩余任务与波次、文件/合并边界都在那里；机器证据清单在 `docs/NATIVE_GATES.md`。别凭记忆判断某个功能是否已完成。
- **`client/PiApp.xcodeproj` 是 `client/project.yml` 的生成物**：新增文件/改 targets/Info.plist 后必须 `cd client && xcodegen generate`（门禁与 `ui_snapshot.sh` 也会跑）。
- **并行开发遵守单写者边界**：`client/PiKit/.../Models.swift`、`APIClient.swift`、`CardsView.swift`、`MessageRowView.swift`、`MarkdownText.swift`、`Localization.swift`、`client/project.yml`、`viewer/api.py`、`extensions/**`、`scripts/native_gate.sh` —— 见 PLAN 的「文件/合并边界（防冲突）」，多流并行时不要同时改同一批文件。
- **流程编排**：原生客户端批量任务走 `nativePipelineFlow`（`~/Documents/Program/pi-expert-workflows`，需 `/reload` 才在当前 pi 会话注册；`dryRun:true` 先看计划，`finalVerifyCommand: "scripts/native_gate.sh"`）。
- **验收口径**：任何「已完成/已通过」的结论必须来自门禁命令输出（G0–G8 由 `scripts/native_gate.sh`，G5a 由 `scripts/native_device_gate.sh`）；G5 人工门禁（真机 IME/HEIC/触觉/VoiceOver/上架）不得声称机器证明。
- **已定决策别推翻**：App 只读用 device caps（`GET /api/v1/me` 的 `caps`，缺字段 fail-closed 为 readonly）；推送是同一接口的能力开关（`pushEnabled`，旧 server 缺省 false，自建无 APNs 凭据即无推送——未启用的服务器不得显示通知设置/请求通知权限/注册 APNs）；旧 Web/e-ink 的「只读网络 + PIN unlock」不迁移到 App。
- **部署目标**：iOS 17+ / macOS 14+ / Swift 5 mode（`SWIFT_VERSION: "5.0"`），新 API 必须 `#available`。

## Native client (iOS / macOS) UI work — read before editing `client/Apps/Shared`

- **Read `DESIGN.md` first.** It is the design contract: semantic colors, typography, spacing/radii, surfaces/borders, motion, Do/Don't, and the component index.
- **Use the frozen DesignSystem only**: `client/Apps/Shared/DesignSystem/`
  - `Tokens/`: `Color+DS.swift` (the single source of truth for palette hex, derived fade/rail tokens `piBackgroundTransparent`/`piRailMarker`/`piRailMarkerActive`, and `PiContrast`), `Typography.swift`, `Spacing.swift`, `Elevation.swift`, `Motion.swift`
  - `Styles/`: `ViewStyles.swift` (`dsSurface`, `dsField`, `DSFade`/`DSVerticalFade`/`dsVerticalFadeMask` functional edge fades), `ButtonStyles.swift` (`DSTextActionButtonStyle`, `DSFilledButtonStyle`, `DSSecondaryButtonStyle`, `DSQuietButtonStyle`)
  - `Components/`: `Card.swift` (`DSCard`), `ChatRoleHeader.swift` (`DSChatRoleHeader`), `Buttons.swift` (`DSActionButton`), `Badges.swift` (`StatusBadge`/`LiveBadge`/`CountBadge`), `StateViews.swift`, `Icon.swift` (`DSIcon`/`DSIconView`/`DSLabel`), `SheetScaffold.swift` (`DSSheetScaffold`), `Rows.swift` (`DSListRow`/`DSFormRow`/`DSSectionHeader`), `Banner.swift` (`DSBanner`), `InputField.swift` (`DSInputField`), `MediaPlaceholder.swift` (`DSMediaPlaceholder`), `ToastView.swift` (`DSToastView`), `RunningDots.swift` (`DSRunningDots`), and `PlatformHaptics.swift`
- **禁止新建样式**: do not add raw hex colors, `UIColor`/system surface colors, new font sizes, new corner radii, new borders/strokes/shadows, or new generic button/card/bubble/empty/loading/error components in feature files. Compose existing DS tokens/components only. Never use system `.buttonStyle(.bordered/.borderedProminent)` or rely on inherited `.foregroundStyle` for filled button labels; pass explicit `onTint` (`piOnAccent`/`piOnSuccess`/`piOnWarning`/`piOnDanger`).
- If a genuinely new token or component is required: update `DESIGN.md`, add it to `DesignSystem/` (single implementation), migrate the call site, and run the gates. Feature-specific layout in feature files is allowed only when it composes DS tokens/components.
- Functional edge gradients are frozen in DS too: use `DSVerticalFade` / `dsVerticalFadeMask` only (never write `LinearGradient` or opacity-derived background surfaces in feature files).
- Style rules currently enforced by convention + G8 (`scripts/gates/g8_design_system.py`, if present): no decorative strokes except Markdown tables/blockquote/rules/required hairlines; dark background must be `Color.piBackground` (`#161616`, neutral charcoal, never pure black); bottom area stays lightweight (compact actions/status + unified pill composer; Stop and Send share one button).
- Keep 44pt touch targets, Dynamic Type (`piFont`/`PiFontMetrics`), Reduce Motion, and zh/en localization (`Localization.swift`).
- Verify UI changes with:
  - `scripts/ui_snapshot.sh` → inspect `/tmp/pi-ui-shots/<stamp>/{light,dark,dark_busy,markdown_light,markdown_dark}.png` with the `read` tool;
  - `scripts/native_gate.sh` and `scripts/native_device_gate.sh`; update tests when identifiers/behavior change.
- Markdown rendering style is documented in `docs/MARKDOWN_STYLE.md`; do not fork a second renderer.
- Installed SwiftUI/Apple reference skills (`~/.agents/skills/swiftui-pro`, `ios-dev`, `swiftui`, `hig`, `xcuitest`, …) target iOS 26/27 + Swift 6; this app targets iOS 17+/macOS 14+/Swift 5 mode — check deployment targets and use `#available` before adopting newer APIs; do not overwrite the project's web-parity palette/design with skill defaults.
