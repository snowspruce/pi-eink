# 通知与交互 P0 验收标准（2026-12-26）

> 目标：让 App 对任何使用 Pi 原生 `ctx.ui` 阻塞对话框的插件都能显示「等待电脑端交互」状态，并把已出现过的插件 `custom_message` 通知类型归一化为可读的标题/图标/语义；不伪造不可回答的交互按钮。

## 范围（本轮）

- **P0-1 统一等待态**：`eink-bridge` 监听 Pi 原生 `ui_prompt_start` / `ui_prompt_end`，在 `/state` 暴露 `uiPrompt`；viewer `/api/v1/sessions/{sid}/snapshot` 输出 `session.waitingForUser`；App 在会话顶部显示 observe-only 等待横幅，事件结束自动消失。
- **P0-2 已知通知类型归一化**：`NoteMessageView` 对已出现过的 `customType` 给本地化标题/图标/严重级别：`workflow`、`intercom_message`、`scheduled_prompt`、`proposed-plan`、`web-search-content-ready`、`subagent-incremental-child-notify`、`subagent_steering_notice`、`subagent_control_notice`；未知类型保持 `通知 · <type>` 通用兜底。
- **配套契约**：schema / PiKit `SessionInfo.waitingForUser` / fixture 控制面 / viewer 单测 / bridge 单测 / G1 / G3 覆盖。

## 非目标（本轮不做）

- 不能从 App 回答 `ctx.ui.select/confirm/input/editor/custom` 原生终端对话框（只提示等待电脑端处理；`actionable=false`）。
- 不迁移 RPC 宿主；不实现 plan-mode / workflow checkpoint / schedule-prompt / intercom / subagent 的实际响应操作（P1）。
- 不改变 Web / 墨水屏端页面布局；不新增 raw RPC 直连。
- 不把 `ctx.ui.notify/setStatus/setWidget` 等瞬时 UI 事件强行持久化（Pi 未提供跨扩展事件）。

## 需求-验收矩阵

| ID | 目标 | 当前（改前） | 取数方式 | 判定规则 |
|---|---|---|---|---|
| A1 | bridge 暴露当前阻塞 UI 提示 | bridge 无 `ui_prompt_*` 监听，`/state` 无 `uiPrompt` | `npm test`（eink-bridge.test.mjs 新增用例）；读 `/state` | 触发 `ui_prompt_start(select, title)` 后 `/state.uiPrompt == {active:true,kind:"select",title,at}`；`ui_prompt_end` 后为 `null`；kind 非白名单回落 `custom`；`agent_settled`/`session_shutdown` 清理 |
| A2 | API 快照统一输出等待态 | `session` 无 `waitingForUser` | `viewer` unittest + G1 black-box + schema 校验 | 有 `uiPrompt` 时 `session.waitingForUser.active=true` 且 kind/title 匹配；无提示/无 bridge 时为 `null`；对象只含 `active/kind/title/at`，不含任何写操作接口 |
| A3 | App 显示等待横幅且不可误操作 | App 无任何等待提示 | G3 模拟器 `testNativeE2EWaitingForUI`；fixture `/__control/set` | 设置 `uiPrompt` 后 `session.waiting` 出现且 label 含本地化等待文案 + 标题；清除后 10s 内消失；横幅内无按钮、无动作请求 |
| A4 | 已知 customType 归一化 | 全部显示 `通知 · customType` + 统一 bell | G3 `testNativeE2ECardsMediaParity` 新增 fixture notes；代码审查 | `workflow`→"Workflow"、`intercom_message`→"Intercom message"、`scheduled_prompt`→"Scheduled prompt"、`subagent_control_notice`→"Subagent attention"（warning 样式）；`other-note` 仍为 `Note · other-note` 通用兜底；所有消息仍可见 |
| A5 | 既有交互不回归 | ask/approval/bg/queue 可用 | `native_gate.sh` G3 Flow + G1 + G6 | 现有 ask/approval/background 卡片与动作全绿；G3 16 tests（历史 P0 时 13 tests；后续 reload/version 更新增至 16 tests，device 16 tests / 7 skipped） |
| A6 | 静态与契约门禁 | — | `ruff check viewer/`、`npm test`、`swift test`、`native_gate.sh` | 全绿；G8 design guard ≥74 checks；viewer tests ≥437；PiKit ≥102 |
| A7 | 文档/契约同步 | — | diff 检查 | `docs/NATIVE_API_V1.md`、`schemas.json`、`CHANGELOG.md`、`DESIGN.md` 更新；PiKit `waitingForUser` 宽松解码（旧 server 无字段不失败） |

## 关键不变量（可执行）

1. **observe-only**：`waitingForUser` 不增加任何 `/actions` 或响应路由；App 横幅没有可点击控件；`actionable` 语义通过 UI 不渲染输入/按钮保证。
2. **向后兼容**：`waitingForUser` 为可选字段；旧 bridge 不返回 `uiPrompt` 时 API 输出 `null`，旧 server 不返回字段时 PiKit 解码为 `nil`。
3. **清理**：`ui_prompt_end`、`agent_settled`、`session_shutdown` 必须清空 `uiPrompt`；陈旧提示不得残留。
4. **通知不丢**：未知 `customType` 继续渲染通用 note；`display:false` 行为不变（bg/subagent 特例除外）。
5. **样式守门**：使用 DS token/组件，无 raw white/black、无新字号/圆角/固定字体；G8 守卫保持通过。

## 样本与回归

- fixture 状态样本：`uiPrompt = {"kind":"select","title":"Allow dangerous command?","at":1700000000000}` 与 `null`。
- 已知 customType 样本：`workflow` / `intercom_message` / `subagent_control_notice` + 未知 `other-note`。
- 回归 runner：`scripts/native_gate.sh`（G0/G8/G1/G2/G3/G4/G6/G7）、`npm test`、`cd viewer && python3 -m unittest discover -p 'test_*.py'`、`cd client/PiKit && swift test`。
- 回滚：全部为新增可选字段与 UI 分支，单 commit 可 revert；无 schema 破坏性迁移、无运行时持久格式变更。

## 后续（P1，另立验收）

workflow checkpoint / plan-mode / schedule-prompt / intercom / subagent 控制等真实交互适配；视需要再评估 RPC 宿主适配层。

## 执行记录（2026-12-26）

- 单元/契约：bridge `npm test` **100/100**（新增 ui_prompt 用例）；viewer **439 tests**、ruff 通过；PiKit **103 tests**；G8 **74 checks**。
- 首轮 `native_gate.sh`（日志 `/tmp/pi-native-gate-logs/20261226-124744`）：G0/G8/G1 **283/283**/G2 103/G4/G6/**G7 通过**；G3 因 Xcode 增量测试发现缓存只跑了 12 项，随后移走 derived data。
- 干净全量（日志 `/tmp/pi-native-gate-logs/20261226-125337`）：G0/G8/G1 **283/283**/G2 103/**G3 13 tests 全部通过**（含 `testNativeE2EWaitingForUI` + 已知 customType 映射断言）/G4 10/10/G6 29/29；G7 当时因宿主机 macOS 锁屏失败（`CGSSessionScreenIsLocked=true`，probe `isActive=false`、`keyWindow` 为空），**解锁后全量复跑通过**（日志 `/tmp/pi-native-gate-logs/20261226-134521`：G0/G8/G1 283/283/G2 103/G3 13 tests/G4 10/10/G6 29/29/G7 OK，**ALL GATES GREEN**）。
- 真机 G5a：解锁后重装复测通过（日志 `/tmp/pi-native-device-logs/20261226-135626`：**13 tests / 4 skipped / 0 failures**；Simulator-only 的 `testNativeE2EWaitingForUI`/`testNativeE2EAutoLoadsA11y` 等按设计跳过；首次复跑在关闭 bglog sheet 后点 composer 出现一次真机键盘焦点时序 flake，重跑通过）。
- 部署注意：`ui_prompt_start/end` 监听在 eink-bridge 中，**运行中的 pi 会话需 `/reload` 或重启**才会开始上报 `uiPrompt`；viewer 重启后即可读取。
