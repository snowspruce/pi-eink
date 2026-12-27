---
name: pi-work-ios-dev
description: >-
  pi work 原生客户端（iOS 17+/macOS 14+/Swift 5）开发避坑手册：xcodegen/签名与 entitlement、
  DesignSystem/G8、契约同步（bridge/viewer/PiKit/App/schema）、G3/探针/无障碍审计、隐私清单、
  模拟器与 fixture 并发、本地 CI 与门禁口径。Use when 修改 client/ 下 Swift/SwiftUI 代码、
  新增界面或 API 字段、排查 iOS/macOS 构建或 UI 测试失败、准备门禁/发布验证。
---

# pi work 原生客户端开发避坑手册

> 先读：`AGENTS.md`（硬约束）、`DESIGN.md`（改 UI 必读）、`docs/NATIVE_CLIENT_PLAN.md`（当前状态/待办，勿凭记忆）、`docs/NATIVE_API_V1.md` + `docs/api/native_api_v1.schemas.json`（改接口必读）、`docs/NATIVE_GATES.md`（门禁口径与最新踩坑）。
> 本技能只放高频可复用清单；详细契约/设计规则不要在这里复制一份。

## 1. 工程与签名

- 工程由 `client/project.yml` 生成，**不要手改 `client/PiApp.xcodeproj/project.pbxproj`**；新增 Swift 文件/改 targets/Info.plist/entitlements 后执行：
  ```sh
  cd client && xcodegen generate && cd ..
  ```
- `aps-environment` 写在 `project.yml` 的 `entitlements.properties`（仓库值 `development`；xcodegen 重写 `PiApp.entitlements`），分发时由 `PiWork Prod Store` profile 注入 `production`——不要手改 `PiApp.entitlements`/`Info.plist`/`project.pbxproj`；Info.plist 由 `project.yml` properties 生成，改权限用途改 `project.yml` + `en.lproj`/`zh-Hans.lproj/InfoPlist.strings`，再 xcodegen 并解包 IPA 校验 `aps-environment=production`。
- Debug 真机签名：`CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER="pi work Dev Push"`（模拟器用 `CODE_SIGNING_ALLOWED=NO`）。Production profile `PiWork Prod Store` 含 `aps-environment=production`、`beta-reports-active=true`。
- 部署目标 **iOS 17+ / macOS 14+ / Swift 5 mode**；全局 `swiftui-pro`/`ios-dev`/`swiftui` 技能面向 iOS 26/27 + Swift 6，新 API 必须 `#available`，不要照搬其默认样式/架构建议覆盖本项目设计。
- macOS 仅链接 Sparkle 2.11.1（固定 EdDSA 公钥）；iOS 零第三方依赖。不引入新依赖解决本可手写的小问题。

## 2. UI / DesignSystem（G8 会拦）

- 只用 `client/Apps/Shared/DesignSystem/` 的 token 与组件；禁止在 feature 文件新增 raw hex、系统语义色/字体、新字号/圆角/边框/阴影、新的通用卡片/按钮/空态/加载/错误组件；禁止系统 `.buttonStyle(.bordered/.borderedProminent)`，实心按钮用 DS 按钮并显式传 `onTint`（`piOnAccent`/`piOnSuccess`/`piOnWarning`/`piOnDanger`）。
- 边缘渐隐只用 `DSVerticalFade` / `dsVerticalFadeMask`，不要自己写 `LinearGradient`；暗色背景必须 `Color.piBackground`（`#161616`，非纯黑）；底部保持轻量（紧凑操作/状态 + 统一胶囊 composer，Stop 与 Send 共用一个按钮）。
- 44pt 触摸目标、Dynamic Type（`piFont`/`PiFontMetrics`，组件都带 `appScale`）、Reduce Motion、zh/en 双语言（`Localization.swift`，新键两边齐）。
- 需要新 token/组件时：先更新 `DESIGN.md` → 加进 `DesignSystem/` 单实现 → 迁移调用点 → 跑 G8/截图；不要在 feature 文件里开小灶。
- `Localization.swift` 是 Swift 字典字面量：**重复 key 启动即 crash**（曾因 `common.expanded/collapsed` 重复崩），提交前全局搜 key 唯一。
- 改 UI 必看截图：`scripts/ui_snapshot.sh` → `read` 检查 `/tmp/pi-ui-shots/<stamp>/{light,dark,dark_busy,markdown_light,markdown_dark}.png`；G8 当前 113 checks（`python3 scripts/gates/g8_design_system.py`；`scripts/ci_local.sh --fast` 也会跑）。

## 3. 契约同步与 pi 语义（禁止重造轮子）

- 改字段/接口时**五处一起核**：`viewer/api.py` ↔ `client/PiKit/Sources/PiKit/Models.swift` ↔ `docs/api/native_api_v1.schemas.json` ↔ `docs/NATIVE_API_V1.md` ↔ `client/Apps/Shared` 消费点；跨语言字段名（snake_case↔camelCase）逐一对照。改 schema 保持最小 diff，不要整文件重排。
- 已定语义以服务端单一实现为准：
  - **runPhase**：`agent_end` 只到 `settling`，只有 `agent_settled` 回 `idle`；`compacting/retrying` 在非运行中且 `ctx.isIdle()` 由 `/state` 兜底 `idle`；`stop` abort 复位 phase；`compactError` 记录失败。App 用 `SessionInfo.effectiveRunPhase`。
  - **Steer vs Queue**：忙态默认进 App 可编辑队列（follow-up）；显式 `deliverAs=steer` 才走 `pi.sendUserMessage(...,{deliverAs:"steer"})` 不入队；非法 deliverAs 服务端 400 且不触达 bridge；PiKit 仅在显式传参时发该字段。
  - **活动分支**：`viewer/server.py:active_branch_rows` 是唯一实现（`id/parentId` 回溯、无 id 行挂前一节点、无 parentId 旧 v1 线性、compaction-root 兜底）；`/api/v1`（messages/inputs/todos）与 Web/e-ink 共用；不要在 App/PiKit 再写一套过滤。
  - **Compaction/BranchSummary**：viewer 输出 `role=compaction` + `compaction{kind,tokensBefore?,firstKeptEntryId?,fromId?}`；App 用 `CompactionMessageView` 折叠/展开；`branch_summary` 在 e-ink/Web 是「分支摘要」分隔行。
  - **Trust/Resources/Suggest group**：`trusted=ctx.isProjectTrusted()`、`resources` 5s TTL 计数、`/suggest` item 带 `group`；App 横幅/设置行/分组标题直接用，不在客户端推断。
- 改桥/扩展后记得 `/reload`；viewer 部署后核对 `healthz=200` 与 `server.log` 的 `rev:` 等于 HEAD；launchd env 改动用 `bootout && bootstrap`（`kickstart -k` 不重读）。

## 4. 测试与探针（G3/本地 CI）

- 先跑快检再全量：`scripts/ci_local.sh --fast` → `PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates`。结论只认日志里的 `CI LOCAL OK` / `ALL GATES GREEN`；不要凭单测通过声称门禁通过；G7 需要解锁屏幕，G5 人工项（中文 IME、HEIC、VoiceOver 听测、通知 action 真机点击、静默推送、Sparkle 实装升级、App Store 审核）不能声称机器证明。
- 端口 8137/8138 被占或另一会话跑 UI 测试：`native_gate.sh` 会 exit 2；换 `PI_GATE_SIM='iPhone 17'`（默认 `iPhone 17 Pro`）。截图/截图脚本也必须等端口空闲。其它会话占用模拟器/测试进程会导致 XCUITest 等待 App idle 极久（曾 38 分钟 → fixture 5 分钟终态窗过期导致 `testNativeE2ECardsMediaParity` 失败）；单跑该用例通过后重跑整套取单份全绿日志。
- XCUITest 通过**可访问性标识符**断言（不要依赖本地化文案/坐标）；现行 DEBUG 钩子用 `grep -n 'PI_E2E_' client/Apps/UITests/NativeE2ETests.swift` 查（如 `PI_E2E_BASE_URL/TOKEN/DEEPLINK`、`PI_E2E_OPEN_SHEET=execution|settings|...`、`PI_E2E_MARKDOWN_CACHE_PROBE=1`、`PI_E2E_A11Y_PROBE=1`、`PI_E2E_DYNAMIC_TYPE`、`PI_E2E_REDUCE_MOTION`）。DEBUG 钩子不得改变非 DEBUG 行为。
- 无障碍审计：`performAccessibilityAudit` 只跑可强制类别（hitRegion/elementDetection/sufficientElementDescription/trait/action/parentChild）；`.contrast` 对自定义背景 SwiftUI 文本是 XCUITest 误报，改由 `PiContrast` 探针 + G8 + `code.contrast.light/dark >= 7.0` 确定性保证；StaticText 与 `composer.editor` 的 `.hitRegion` 有理由白名单；不要为了过审计删真实可点击区/标签。长会话基线是 `TranscriptScrollView` 的 `LazyVStack + .defaultScrollAnchor(.bottom)` + 初始 tail id 跳过 `scrollTo`（见 `docs/LOADING_PERF_BASELINE.md`；改滚动/布局前同时看首屏空白与 `onScrollGeometryChange` 布局死循环记录），跑 `testNativeE2EAutoLoadsOlderHistoryAtTop` 与长会话截图验证。
- 测试隔离：改字号/设置会写 UserDefaults，用例必须 `addTeardownBlock` 恢复标准值；残留可 `xcrun simctl uninstall <sim> com.wangke.pi.app` 清掉；测试前确保 app/runner 已终止。fixture 状态文件用 `--state-file` 独立；`replaceRows` 仅 App Store 截图用，不改默认。
- 断言失败先看门禁日志（`/tmp/pi-native-gate-logs/<stamp>/`）与 `g3_ui.log` 的 `error:`/事件循环提示；UI 改标识符/行为要同步改测试，别删断言；新增门禁逻辑后跑 `python3 scripts/gates/mutate_check.py`（注入故障必须变红）。

## 5. 隐私/安全清单（改客户端必查）

- `client/Apps/Shared/PrivacyInfo.xcprivacy` 保持 Tracking=false、空 CollectedDataTypes、Required Reason 仅 UserDefaults `CA92.1`；G0 `g0_privacy_manifest`/`g0_privacy_bundles` 会验证 manifest、两份 InfoPlist.strings 与 iOS/macOS 产物打包。新增权限/用途改 `project.yml` properties + 两份 strings。
- ATS 只允许 `NSAllowsLocalNetworking`，不要开 `NSAllowsArbitraryLoads`；`ServerURLPolicy` 允许 HTTPS 任意主机与 loopback/`.local`/单标签/link-local(fe80、169.254/16)/私网 IPv4(10/8、172.16/12、192.168/16) 的 HTTP，公网明文 HTTP 配对拒绝（改规则必须同步 `ServerURLPolicyTests`）。
- token 存 Keychain；日志只打设备 token 指纹；app 只读用 `GET /api/v1/me` 的 `caps`（缺字段 fail-closed readonly），不恢复 Web/e-ink 的「只读网络 + PIN unlock」模型。凭据/`.p8`/密钥/`~/.pi/eink` 永不入库或进日志。

## 6. 多会话并行卫生

- 共享仓库里多个 agent 同时改文件：动手前 `git status --short`、避开 `docs/NATIVE_CLIENT_PLAN.md` 里的单写者文件边界；提交只用 `git add <自己的文件清单>`，禁止 `git add -A`/`git commit -a`（对端曾误把我们未提交文件一起 stage；提交前 `git diff --cached --name-only` 核对）。
- `.pi/` 已被 `.gitignore` 忽略（运行时/任务输出）；项目技能与共享文档放 `.agents/skills/`/`docs/`，不要放 `.pi/skills` 当配置源。
- 完成改动：跑门禁 → 更新 `docs/NATIVE_GATES.md` 与 `CHANGELOG.md` → `commit + push` → 同步 `pi-config/manifest.json`（完整 SHA）并跑 `pi-config/scripts/doctor.sh`；工作树有对端未提交改动时 doctor 的 dirty 失败要说明归属，不要替对端提交。
