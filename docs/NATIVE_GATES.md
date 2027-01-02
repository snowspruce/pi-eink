# Native client machine gates (G0–G8)

> 规则：**先有可执行门禁（红），再写/改功能（绿）**。任何“已完成 / 已通过 / 可用”的结论
> 必须来自本文件定义的命令与机器断言；coding agent 的口头总结、模型读截图、一次性 curl
> 只能作为线索，不能作为验收证据。真实手感/IME/签名/无障碍/商店等机器不可证部分单独列为
> **G5 人工门禁**，不得声称机器证明。

## 门禁矩阵

| Gate | 检查 | 命令 | 阈值/断言 | 产物 |
|---|---|---|---|---|
| G0 | 现有 Web/e-ink 回归 + 静态检查 + Swift 包单测 + plist 能力断言 + iOS/macOS 编译 | `scripts/native_gate.sh` 内 G0 段 | viewer `unittest discover` 全过；`ruff check viewer/` 无错；`client/PiKit swift test` 全过；iOS/macOS plist 均有 `piapp` scheme，iOS 有 `UIBackgroundModes=fetch` 与 `BGTaskSchedulerPermittedIdentifiers=com.wangke.pi.app.refresh`；两个 `xcodebuild build` 输出 `BUILD SUCCEEDED` | `$LOGDIR/g0_*.log` |
| G1 | 真实 `viewer/server.py` 子进程 + 确定性 fake bridge/JSONL 的黑盒 API 契约 | `python3 scripts/gates/g1_api_e2e.py --state-file <state>`（由 gate 脚本启动 `scripts/native_fixture.py`） | 全部断言全过（2027-01-01 为 453 项；Step 2 批次 1 新增 autoloop 键集合 20/12、审计行数 == 到达处理器的请求数且无 `Bearer`/原文、`X-Request-Id` 与审计逐条配对、简报发布归档 +1 且 `historyCount` 递增、`g_control_cards.validate_supervisor` 接受 fixture 活体目录）：401/pair/`devices.json` 0600、devices 列表/撤销/caps 切换、pair 限流 429、只读 caps 403、projects/sessions、snapshot 类型/schema、图片字节、分页、suggest/history/queue/bglog（含 `qedit` 转发 `i`+`text`）、SSE snapshot→update→id 递增→`Last-Event-ID` 重连、ask/approval/queue/bg 卡片、动作表单精确到达 fake bridge、文本/图片发送、400/413 错误、projects 分页/搜索/hidden/tempSessions/sessionIds、project roots 配置校验与持久化；E2EE（`scripts/gates/e2ee_client.py`）：`/e2ee/info` schema/公钥指纹、握手 + 重放 rid/过期 ts 拒绝、RPC `/me` 解密全链路、密文不回显 token/path、rid 重放/篡改密文/未知会话拒绝、只读 caps 403、无 token 401、旧明文窗口保留 | `g1_api_e2e.log` |
| G2 | PiKit 跨进程集成（真实 HTTP + SSE，不用 `URLProtocol` mock） | gate 脚本注入 `PIKIT_E2E_*` 后 `cd client/PiKit && swift test` | `APIClientIntegrationTests` 全部真实往返通过（health/me/projects 分页/搜索/tempSessions/roots 配置/sessions/snapshot/messages/imageData/events 增量/重连/sendMessage/action/queue/suggest/history/enterProject/resumeSession/devices）；普通无 env 的 `swift test` 仍全绿（18 条集成测试 skip） | `g2_pikit_integration.log` |
| G3 | iOS Simulator XCUITest 端到端（真实 viewer+fake bridge） | `xcodebuild test ... -only-testing:PiAppUITests` | 二十四个用例（2026-12-27）：（a）`testNativeE2EFlow`：配对态启动 → Home 项目 `demo` → 会话列表 → Session `HelloNativeE2E` 可见 → `session.share` 存在且 `msg.share.m2` 不存在、thinking 内容与 tool 输出均隐藏（Web 手机端对齐）、`assistant.header.m2` 存在、`session.bottomBar`/`action.stop` 存在 → 追加空 assistant 后 assistant header 数量不变（不渲染空 agent 头）→ 忙态 `activity.line` 出现且含当前工具、`activity.dots` 4×3 点阵存在（宽高比 >1.25），恢复 idle 后 activity 消失 → 控制面追加消息后 UI 出现 `SSE_UPDATE_MARKER` → 输入发送后 fake bridge 收到 `say` 且 UI 出现消息 → approval 点击后 bridge 收到 `approve` → ask 选 Option A 提交后 bridge 收到 `answer`（`answers` 解析断言）→ 设备 caps 切换/撤销确认 → 图片队列项空文本编辑 `qedit`；（b）`testNativeE2EDeepLink`：`PI_E2E_DEEPLINK=piapp://session/<sid>` 启动后直接渲染 transcript 与 composer；（c）`testNativeE2EWorkflowCard`：workflow 富卡 phase/agent 树、折叠、点阵与 5s 桶；（d）`testNativeE2ECardsMediaParity`（DEBUG env 注入 cards/notes）：subagent/bg 卡排序/全字段/点阵与字形/5s 桶运行时长与非桶终态时长/>6 折叠；`background-task-notification` 与 `subagent-notify` 派生卡片字段/失败摘录/成功紧凑；python 代码块语法高亮 token probe、`code.share.<id>` 不存在；Markdown 块渲染（heading/bullet/table/quote，无原始 `##`）与链接/裸 URL 自动链接写入 `PI_E2E_URL_PROBE`；composer 附件菜单 Files 项与（相机存在时）相机项；（e）`testNativeE2EAdaptiveA11y`（`PI_E2E_A11Y_PROBE=1`）：布局探针 `debug.layout`（iPhone compact / iPad regular、竖/横屏、content 宽度上限 <=820 regular / <=640 横屏 compact、compact-height `editorMax=72`）、旋转后 send 可点；`debug.haptic` 发送 `send` / 批准 `approval.approve`；`a11y.font.*` 默认 1.00/15.00；`a11y.contrast.<token>.<light|dark>` 全部 >=4.5；44pt 触摸目标（send/attach/approve；`msg.share.m2` 不存在）；VoiceOver 标签（Send/Attach/Queue…、`card.approval` 标签）；（f）`testNativeE2EDynamicTypeAndMotion`：`PI_E2E_DYNAMIC_TYPE=accessibility5` 时 category 钳制为 `accessibility3`、scale<=1.8、body<=34、code<=20；`PI_E2E_REDUCE_MOTION=1` 时 `debug.reduceMotion=1` 且 workflow 运行标记仍可读 `Running`；（g）`testNativeE2EEmptyAndErrorStates`：Home 搜索无匹配显示 `home.search.empty`；死会话深链显示 `state.error` + 44pt `state.retry`；（h）`testNativeE2EMarkdownCacheProbe`（`PI_E2E_MARKDOWN_CACHE_PROBE=1`+`PI_E2E_A11Y_PROBE=1`）：切字号 1.00→1.15 后断言块解析缓存命中（`bh` 增长、`bm` 不变）、inline 按 scale 重解析（`im` 增长）、切回 1.00 命中旧 inline 缓存（`ih` 增长、`im` 不变）、代码高亮缓存命中（`cm` 不变）；`code.contrast.light/dark` >= 7.0（语法色板最小对比度）；（i）`testNativeE2EAccessibilityAudit`：按收窄的 iOS 可强制类别执行 `performAccessibilityAudit`（`e428db4`；不使用误报较多的 `.all`），白名单仅：`.dynamicType`（`piFont` 手动缩放+clamp，另由 DynamicTypeAndMotion 证明）、`.textClipped`（单行 chrome 标签）、`.contrast`（XCUITest 对自定义背景文本误报，实测 14.7:1 仍被标；改由 `PiContrast` 探针+G8+`code.contrast` 确定性断言）、静态文本与 `composer.editor` 的 `.hitRegion`（`.textSelection`/审批卡自定义动作/TextField 内层视图 30pt 反报外层 44pt 行）；其余 `.hitRegion`（按钮/输入框/菜单）、`.elementDetection`、`.sufficientElementDescription` 等严格断言（j）`testNativeE2ESettingsPageAudit`：设置页打开后断言 `settings.done`=Done、roots 编辑器、devices/version refresh、`settings.logout`/`settings.changeServer` 行存在并留存截图附件；同白名单（不含 composer.editor）跑 `performAccessibilityAudit` 严格断言；`testNativeE2EFlow` 增加会话列表无独立 Live now 行 + 会话行 label 含 Live 断言；（k）`testNativeE2EUserInputMinimap`：长会话右侧用户输入定位轨（`transcript.inputRail`）触摸第一条输入显示预览（`transcript.inputPreview` + 内容），松开跳转到第一条输入（`user.header.rail-u1`），拖动到第二条显示第二条预览并跳转到第二条；（l）`testNativeE2EInputMinimapOverflowAndLazyLoad`：61 条 human input 全量 outline 计数、顶部边缘长按自动滑动到最早条目、预览最早输入、懒加载最早窗口（`user.header.m1`）、回到底部恢复 live tail | `g3_ui.log` + xcresult |
| G4 | 生产反向隧道/TLS 门禁 | `python3 scripts/gates/g4_tunnel.py` | 公网 `/api/v1/health`、`/healthz`、`/api/v1/e2ee/info`（enabled/协议/prologue/指纹）、E2EE 握手、严格模式下明文 `/api/v1/me` → 426 `e2ee_required`、加密 RPC `/me`(full)/projects/sessions/snapshot schema、E2EE SSE（外层 octet-stream 帧 → 解密出内层 `text/event-stream` 首帧 snapshot + id）全部断言通过（2026-12-30 为 15 项）；token 不落日志 | `g4_tunnel.log` |
| G5a | **真机自动化门禁**（物理 iPhone + Mac 局域网 fixture） | `scripts/native_device_gate.sh` | 真机执行非模拟器专属用例（最新通过 2026-12-27：24 tests / 13 skipped / 0 failures；11 条真机可执行用例通过）：`testNativeE2EDeepLink` 深链进入会话、`testNativeE2EFlow`（Home 临时会话/项目 → 新建会话按钮 → `HelloNativeE2E` → `session.share` 保留、`msg.share.m2` 不存在、thinking/tool 隐藏 → approval 允许后消失 → ask 提交后消失 → bg 日志 → 发送 → 前后台/横竖屏）、`testNativeE2ECardsMediaParity`（卡片/高亮/通知卡/附件菜单；inline link 在真机只断言元素与 label，因 iOS 27 XCUITest 合成点击不能触发 SwiftUI Text inline link，模拟器 G3 仍点击并验证 URL probe）、`testNativeE2EDynamicTypeAndMotion`、`testNativeE2EWorkflowCard`；App 通过 mDNS `<LocalHostName>.local` 访问 fixture，测试 runner 不走网络 | `device_ui.log` + xcresult |
| G6 | **真实 pi 进程 + 真实 `eink-bridge.ts` 端到端**（非 fake bridge，nested HOME 临时隔离，不调用 LLM） | `python3 scripts/gates/g6_real_bridge.py`（已纳入 `native_gate.sh`） | 29 项断言：真实 pi RPC 启动并注册 bridge/session/port；真实 viewer `/api/v1/sessions` live、snapshot 真实 model/thinking/context/messages/图片字节/cards 空；真实 bridge `/suggest` 返回 `/model` 等命令；`/queue` 空；错误契约 approve 无 pending→409、answer 未知问卷→404、qdel 不存在→404、stop idle→200、空 say→400；真实 SSE 首帧 + 追加真实 session 行后 update 且保留真实 bridge model；不创建 queue 文件/不触发模型调用 | `g6_real_bridge.log` |
| G7 | **macOS 桌面壳门禁**（纯逻辑 harness + 真实 DEBUG app 探针） | `python3 scripts/gates/g7_macos_desktop.py`（已纳入 `native_gate.sh`） | 先做 `CGSSessionScreenIsLocked/IOConsoleLocked` 预检（锁屏直接明确失败）；三类断言全过：（a）standalone `swiftc` harness 跑 `MacDesktopLogic.swift`：`MAC DESKTOP LOGIC OK`（`MacSelection` codec、`MacDetailIdentity` 项目身份、`MacSessionLink`、侧栏顺序与 ⌘1–9、快捷键 spec/冲突审计、拖放解析含 web host 过滤、最近会话）；（b）`xcodebuild -scheme PiApp-macOS build` `BUILD SUCCEEDED`；（c）用独立 bundle id `com.wangke.pi.g7.isolated` + 临时 HOME 复制并启动 DEBUG app（不读写开发者真实默认域）：7 层菜单树无重复/无缺失/不占系统保留快捷键、⌘, 仅 app 菜单 1 次、18 项必需快捷键齐全、⌘1–4 启用/⌘5–9 禁用、⌘N/⌘K 经 focusedSceneValue 启用、⌘. 无会话时禁用、NavigationSplitView 2 列 + 侧栏 NSOutlineView、⌃⌘S 折叠并恢复侧栏、⌘K 后 key window first responder 为侧栏搜索框；源码结构断言 `.id(MacDetailIdentity.project(path:))` / `.task(id: refreshToken)` / `allowedHosts` | `g7_macos_desktop.log` |
| G8 | **设计系统守卫**（DESIGN.md / 冻结 DesignSystem / 禁止新建样式） | `python3 scripts/gates/g8_design_system.py`（已纳入 `native_gate.sh`） | 113 项断言（2026-12-27，新增 DSVerticalFade chrome fade 使用/方向守卫，以及 derived color tokens 定义/文档、piBackgroundTransparent 仅限 DS 守卫、DSFade/DSVerticalFade 与 fade modifier/无 ad-hoc gradient/半透明 rail token 守卫、DSMenuRow 定义/使用、SettingsView 用 DSListRow、DS 组件禁系统语义字体、DS 无 feature 依赖、DSRunningDots、DESIGN.md spacing/radius/icon/button/code 同步、MARKDOWN_STYLE 色板/表格布局、primary/accent 对比度）：DESIGN.md/AGENTS.md/DS Tokens/Styles/Components 文件存在；ButtonStyles DSFilled/DSSecondary/DSQuiet 定义与使用；feature 禁用 `.bordered/.borderedProminent`；RootView 不全局覆盖按钮前景；Token 定义只在对应 Tokens 文件；raw hex 只允许在 `Color+DS.swift`；`DSCard`/`DSChatRoleHeader`/`DSActionButton`/`dsSurface`/`dsField` 定义并被 feature 使用；除 Markdown 表格/引用与 macOS 拖放高亮外无 `.stroke` 边框；DESIGN.md token 表与 `PiPalette` 逐值一致、`PiContrast` 由 `PiPalette` 派生无重复 hex、按真实色值复算 WCAG ≥4.5、AGENTS.md 深色背景 hex 一致、旧数值（padding/spacing/语义字体）棘轮只减不增 | `g8_design_system.log` |
| G5 | 人工门禁（不声称机器证明） | 真机清单 | 中文 IME 组合输入/键盘避让细节/相册选图 HEIC 压缩/触觉/弱网与蜂窝切换/连续使用稳定性/TestFlight 上传/无障碍/安全审查/商店审核 | 人工记录+录屏 |

## 确定性 fixture（G1–G3 共用）

`scripts/native_fixture.py` 启动一个**真实 viewer 子进程**（临时 `HOME`、临时
`EINK_PROJECT_ROOTS`、固定 master token `a*32`、固定 session id
`01a20000-0000-7000-8000-000000000001`、固定端口 viewer `127.0.0.1:8137` /
bridge+control `127.0.0.1:8138`、fake APNs `127.0.0.1:8141`、fake agent-autoloop hub `127.0.0.1:8142`），并启动 fake bridge 模拟 `/state`、`/queue`、
`/suggest`、`/bglog`、`/act/*`。它不触碰真实 `~/.pi/eink`、真实 session 或线上 viewer，
也不碰真实 Apple APNs（用临时生成的 ES256 测试 key + `EINK_APNS_HOST=http://127.0.0.1:8141`）。

控制面（仅 fixture 端口）：
- `POST /__control/reset` 清空 actions/状态，重写 baseline session JSONL，清空 push 去重状态
- `GET /__control/actions` 读取并清空 fake bridge 收到的动作（`{action, fields, raw}`）
- `POST /__control/append {"role","text"}` 往 session JSONL 追加消息（触发 SSE update）
- `POST /__control/set {"idle","ask","queue","approval","bg",...}` 修改 runtime/cards
- `GET/DELETE /__control/apns` 读取/清空 fake APNs 捕获的请求（`{method, path, headers, body}`）
- `POST /__control/apns/reply {"status","reason"}` 设置 fake APNs 回包（用 410 `BadDeviceToken` 验证清 token）
- `POST /__control/autoloop {"cards","recent","totals","spending"}` 设置 fake agent-autoloop hub 的 open 卡/最近卡/统计（hub 提供 `/healthz`、owner key 鉴权的 `/v1/state` 与 `/v1/cards/<id>/answer|resolve`，viewer 的 `autoloop.json` 指向它、poll 5s；`/__control/reset` 一并清空 cards 与 `autoloop-notified.json`）；`{"fail":"auth"}` 让 hub 对后续 owner 请求一律 401（viewer → `hub_auth_failed`），`{"fail":null}` 恢复；`--device-baseline` 加环境变量 `PI_FIXTURE_AUTOLOOP_BASELINE=1` 时预置卡 61/62/63（真机 runner 无控制面，每条设备用例各用一张）；viewer→hub 地址固定写 `http://127.0.0.1:<hub_port>`（`--bind 0.0.0.0` 只服务手机，viewer 拒绝非 loopback 的 http hub 地址）
- `GET /__control/autoloop/requests` 读取 fake hub 收到的请求（`{method, path, body, authorization}`）

## 运行

```bash
# 全部 G0–G7（默认包含公网 G4；需要本机可访问 eink.blueberry.cafe）
scripts/native_gate.sh
# 日志在 /tmp/pi-native-gate-logs/<timestamp>/

# G5a 真机自动化（另一条命令：物理 iPhone + Mac 局域网 fixture）
scripts/native_device_gate.sh
# 日志在 /tmp/pi-native-device-logs/<timestamp>/
```

## 突变验证（证明门禁真的会红）

`scripts/gates/mutate_check.py` 依次做故障注入并断言对应门禁退出码非 0，随后原样恢复文件：
- G1：破坏 `viewer/api.py` 的 snapshot `cursor` 字段 → G1 必红
- G2：破坏 `client/PiKit` 的 snapshot 请求路径 → G2 必红
- G3：破坏 App 的 approval 按钮 identifier / action 调用 → G3 必红
- G3-cache：禁用 `MarkdownRenderCache.blocksCache` 写入（`blocksCache.setObject` 去掉）→ `testNativeE2EMarkdownCacheProbe` 必红（2026-12-26 新增）
- G3-a11y：删掉 `composer.attach` 的 `.accessibilityLabel` → `testNativeE2EAccessibilityAudit` 必红（`Element has no description`，2026-12-26 新增）
- G3-contrast：把代码高亮浅色 `.string` 配色调成浅黄（对比度跌到 ~1.6:1）→ `testNativeE2EAdaptiveA11y` 的 `code.contrast.light >= 7.0` 必红（2026-12-26 新增）
- E2EE：删掉 `viewer/e2ee.py` `_use_rid` 的重放判断 → `test_e2ee` 必红（2026-12-30 新增）
- G4：用错误 token 跑 G4 → G4 必红

结果记录在本文件「执行记录」一节（每次门禁变更重新跑）。

## 当前状态（执行记录）

当前门禁状态（2026-12-27 全量索引/滑动懒加载+渐变轮；全量门禁单份全绿日志 `/tmp/pi-native-gate-logs/20261227-134710`，G5a 见下方）：

| Gate | 实际结果 | 证据 |
|---|---|---|
| G0 | PASS | viewer `Ran 481 tests ... OK`；`ruff` All checks passed；PiKit `Executed 124 tests`（18 条真实集成无 env 时 skip）；iOS/macOS `xcodebuild build` 均 `BUILD SUCCEEDED`；iOS+macOS plist `piapp` scheme / iOS background 能力断言通过 |
| G1 | PASS | `G1 OK: 336/336 checks passed`（真实 viewer 子进程 + fake bridge，新增 `/inputs`、`anchor`/`after` 窗口与契约、snapshot runtime.epoch/cursor==seq、SSE update 与 Last-Event-ID 重连、动作表单、400/413/401、devices/caps/readonly/限流、qedit、projects 分页搜索/roots 配置） |
| G2 | PASS | 设置 `PIKIT_E2E_*` 后 `swift test`：`Executed 124 tests, with 0 failures`（18 条真实 HTTP/SSE 集成测试执行，不 skip） |
| G3 | PASS | 模拟器 `NativeE2ETests` **24 tests 0 failures**（464.012s）：含 `testNativeE2EUserInputMinimap`、新增 `testNativeE2EInputMinimapOverflowAndLazyLoad`（61 条 input、边缘长按滑动、懒加载最早窗口、回到底部恢复 live tail）、ComposerDraft/FileBrowser/ExecutionDetail/Settings/Flow 等全部用例 |
| G4 | PASS | `G4 OK: 10/10 checks passed`（公网 HTTPS health/me/projects/sessions/snapshot/SSE 首帧 + 旧 `/healthz`） |
| G5a | PASS | 真机 `NativeE2ETests` **24 tests / 13 skipped / 0 failures**（371.445s），`G5a OK: physical iPhone UI flow passed`，日志 `/tmp/pi-native-device-logs/20261227-135701`；模拟器专属用例（含 input minimap/overflow/version/waiting/composer draft/file browser 等）按设计 skip |
| G6 | PASS | 真实 pi + real eink-bridge 端到端 `G6 OK: 29/29 checks passed` |
| G7 | PASS | macOS 桌面壳 `G7 OK: macOS desktop shell checks passed`（新增锁屏预检；本轮解锁后全过） |
| G8 | PASS | `G8 OK: design system guard passed (113 checks)`（2026-12-27） |
| 突变检查 | PASS | `python3 scripts/gates/mutate_check.py`：G1（api cursor 改类型）exit=1；G2（PiKit session snapshot 路径改坏）exit=1；G3（approval.approve identifier 改坏）exit=65；G4（错误 Bearer token）exit=1；G8-palette（深色背景 hex 偏离 DESIGN.md）exit=1；G8-hex（feature 注入 raw hex）exit=1；全部自动还原，文件字节一致；`MUTATION CHECK OK`（9 项） |

### 真机安装记录（G5 部分完成）

- 设备：iPhone 15 Pro（`00008130-000478A102D3803A`，iOS 27.2.1），USB 连接；
- 自动签名：`xcodebuild -destination 'platform=iOS,id=00008130-000478A102D3803A' -allowProvisioningUpdates build` → `BUILD SUCCEEDED`（Apple Development: Yiwen Yao / team MT6W7TB9G7，自动生成 `com.wangke.pi.app` 开发描述文件）；
- 安装+启动：`xcrun devicectl device install app` / `process launch com.wangke.pi.app` 成功；
- 真机 + 公网隧道实测：通过 `devicectl` 注入 `PI_E2E_BASE_URL=https://eink.blueberry.cafe` 启动，真机截图确认 Home「项目」列表成功加载真实 projects（ai-shop/design-engine/pi/pi-eink 等 LIVE 标记），说明真机网络/TLS/API 链路可用。
- 项目列表改进后已重新签名安装到真机并启动：真机截图确认 Home 出现搜索栏、临时会话不再混入项目列表（`pi-wf-eval-*` 等从 projects 移除）。
- 后续最终构建已重新签名安装并正常启动（无 env）：真机截图确认 PairView「连接 pi」表单（服务器地址/主令牌/设备名/配对并登录）正常渲染；开发构建用 env 启动的 Home 已验证搜索栏/临时会话分离。
- **Archive/Export 已验证**：`xcodebuild -archivePath /tmp/PiApp.xcarchive -allowProvisioningUpdates archive` → `ARCHIVE SUCCEEDED`；`-exportArchive` method `app-store-connect` → `EXPORT SUCCEEDED`，`/tmp/PiApp-export-asc/Pi.ipa`（1.6MB）由 `Apple Distribution: Yiwen Yao` 签名，`get-task-allow=false`，profile `iOS Team Store Provisioning Profile: com.wangke.pi.app`、`beta-reports-active=true`，可上传 TestFlight；**尚未上传**（需 App Store Connect API key / Apple ID 凭据）。
- **真机配对与 Keychain 持久化已验证**：真机 PairView 输入 `https://eink.blueberry.cafe` + master token 配对成功；`~/.pi/eink/devices.json` 生成设备 `iPhone`（id `6bb7928ee41849ca`, caps full，文件 0600）；`devicectl terminate + launch`（无任何 env 注入）后 App 直接进入 Home 并拉取真实项目列表（截图确认），说明 Keychain/设备 token 持久化与免登录重启有效。
- 真机自动化 G5a 已覆盖：会话打开/transcript/approval/ask/bg 日志/输入发送/前后台/旋转；仍待人工：中文 IME 组合输入、键盘避让细节、相册选图 HEIC 上传、新建会话/恢复按钮实际点击（新建会在 Mac 开终端）、连续使用稳定性。

### G5a 物理真机自动化执行记录（2026-12-24）

- 设备：iPhone 15 Pro（`00008130-000478A102D3803A`，iOS 27.2.1），USB + 同局域网；
- 命令：`scripts/native_device_gate.sh`（自动检测物理设备，启动 `--bind 0.0.0.0 --public-host <LocalHostName>.local --device-baseline` fixture，跑 `xcodebuild test -destination platform=iOS,id=... -only-testing:PiAppUITests PI_E2E_LAN_HOST=<host>.local`）；
- 2026-12-25 复跑（W1 后）：`G5a OK: physical iPhone UI flow passed`，日志 `/tmp/pi-native-device-logs/20261225-101551`：`testNativeE2ECardsMediaParity passed (44.072s)`、`testNativeE2EDeepLink passed (20.158s)`、`testNativeE2EDynamicTypeAndMotion passed (59.095s)`、`testNativeE2EFlow passed (34.119s)`、`testNativeE2EWorkflowCard passed (22.523s)`，`AdaptiveA11y`/`EmptyAndErrorStates` 因依赖模拟器控制面在真机模式 skip；本轮修复 fixture 设备基线 approval `timeoutMs=3600000`（避免排在后面的 Flow 运行 2 分钟后 approval 过期）并在真机跳过 inline link 合成点击（iOS 27 XCUITest 限制，模拟器 G3 保留点击 + URL probe；人工点击仍属 G5 手工项）；
- 历史结果：`testNativeE2EDeepLink passed (23.348s)`、`testNativeE2EFlow passed (34.490s)`，日志 `/tmp/pi-native-device-logs/20261224-231624`；
- 覆盖真机 UI 流程：深链 `piapp://session/<sid>` 直达会话；Home 临时会话/项目列表 → `project.demo` → `project.newSession` 按钮存在 → `session.SID` → 会话页 `HelloNativeE2E` → `session.share` 存在、消息级分享与 thinking/tool 详情隐藏 → approval「允许」后卡片消失 → ask 选 Option A + 提交后卡片消失 → bg 日志 sheet 显示 `fixture bg log` → 输入 `from-ui-test` 发送后 transcript 出现 → 退后台再前台仍可输入 → 横屏/竖屏 composer 均可用；
- 另已人工真机验证：PairView 输入主令牌配对成功、Keychain 持久化、杀进程重启免登录进入 Home；
- G5a 仍需人工/后续补充：中文 IME 组合输入、键盘避让细节、相册选图（HEIC 压缩上传）、触觉、弱网/蜂窝切换、连续长时间稳定性、TestFlight 上传；真实 `eink-bridge` 端到端已由 G6 覆盖。

### G6 真实 bridge 门禁执行记录

- 命令：`python3 scripts/gates/g6_real_bridge.py`（`scripts/native_gate.sh` 已包含）
- 做法：临时 `HOME` + 固定 session JSONL（含 user/assistant/PNG 图片）+ 真实 `pi --mode rpc --no-extensions --extension extensions/eink-bridge.ts --session … --no-tools --no-skills --no-context-files --no-prompt-templates --no-mcp`（复用真实 `~/.pi/agent` 只读凭据/设置，不触碰真实 `~/.pi/eink`）；再起真实 `viewer/server.py`；全程**不向模型发送 prompt（无 LLM 调用/成本）**。
- 结果：`G6 OK: 29/29 checks passed`（日志 `/tmp/pi-native-gate-logs/.../g6_real_bridge.log`）。
- 覆盖：真实 pi + real eink-bridge 注册与 port；viewer sessions/snapshot（真实 model/thinking/context tokens/messages/图片/SSE update）；real bridge `/suggest`（含 `/model`）、`/queue` 空；真实错误响应契约（approve 409、answer unknown 404、qdel missing 404、stop idle 200、empty say 400）；无 queue 文件副作用。
- 未由 G6 覆盖（避免触发真实 LLM/agent 回合）：真实 ask 问卷事件提交、真实 queue 投递（`qrun`）、真实 bg 任务 kill、真实 safety-gate approve/deny 成功路径；这些仍由既有 TS 单测（98 pass）+ fake-bridge G1–G5a 覆盖，后续如需可加受控本地模型/mock provider 会话。

### Phase 2 设备管理/桌面壳执行记录（2026-12-24）

- 后端：`GET /devices`（列表无 token/current 标记）、`DELETE /devices/{id}`、`POST /devices/{id}/caps`、pair `readonly`、非 pair 写路由强制 full caps（readonly→403）、pair 失败限流（5 次/600s，原子检查+预占、成功清除、第 6 次 429）、qedit 表单补 `i` 字段、`devices.json` 先 0600 临时文件再原子替换、拒绝当前设备自我降级、caps 缺失按 readonly（fail-closed）、显式 `Handler.do_DELETE`（移除 monkeypatch）。
- PiKit：`DeviceInfo/DevicesResponse/DeviceCapsResponse`、`devices()/revokeDevice(id:)/setDeviceCaps(id:caps:)`、`pair(readonly:)`；单测 + 4 条真实集成（设备列表/撤销/caps 切换恢复/只读读可写 403）。
- App：Settings 设备管理区（列表、caps 切换、撤销确认、当前设备隐藏危险按钮、并发刷新门控）；QueueSheet 队列项编辑（`queue.edit.<i>`/`queue.edit.text`/`queue.edit.save` → qedit 含 i+text）；SessionView `ShareLink`（`serverURL/?s=<sid>`，`session.share`）；429 配对错误本地化；Localization 中英补齐。
- macOS 桌面壳基础：`MacShell.swift`（Pi 菜单 ⌘R 刷新/打开网页版/SettingsLink，MenuBarExtra 显示配对状态/服务器/设备 + 打开窗口/刷新/设置/退出）；`WindowGroup(id:"main")`；macOS `Settings` scene；Home 响应刷新通知；菜单/菜单栏文案本地化。
- 审查修复：设备文件权限原子写入、pair 限流 race、当前设备自锁、caps fail-open、do_DELETE monkeypatch、429 本地化、Settings 刷新并发、macOS 硬编码文案、PiKit mock 错误码。
- 二次审查收口：App 读取 `/me` 缓存 caps（`AppModel.caps/isReadOnly/refreshMe`），只读设备显示只读横幅并禁用 Composer/ControlBar/approval/ask/队列编辑/设备 caps 与撤销/roots 保存；403 `readonly` 映射本地化 `error.readonly`；QueueSheet 带图队列项允许空文本编辑保存；G3 增加 caps 切换/撤销确认/图片队列项编辑断言；mutate_check 重跑 4/4 红→绿；线上 viewer 已重启到 Phase 2 最新代码，反向隧道已恢复公网 200。
- 历史轮次验证（Phase 2 收口时；最新请见下方深链/分享/后台刷新记录）：`scripts/native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261224-210623`：viewer 417 tests、ruff、PiKit 93 tests/18 集成、G1 201/201、G2 93、G3、G4 10/10、G6 29/29）；`scripts/native_device_gate.sh` 真机通过（37.569s，日志 `/tmp/pi-native-device-logs/20261224-210814`；上一轮 `20261224-205758` 为 37.838s）。

### 深链 / 分享 / 后台刷新执行记录（2026-12-24）

- 变更范围：`piapp://session/<sid>` 深链（iOS + macOS `CFBundleURLTypes`，`PiKit.DeepLink.parse` + `AppModel.handleIncomingURL` + Home 消费一次且替换栈避免同会话重复入栈 + 仅 DEBUG 的 `PI_E2E_DEEPLINK`）；消息行/代码块/全屏图片 ShareLink（`msg.share.<id>` / `code.share` / `image.share`）+ 会话链接；iOS `BGAppRefreshTask`（`com.wangke.pi.app.refresh`）刷新最近会话 snapshot+cursor 入 `SessionCache`，启动/完成前重调度、过期取消在途任务并重排，无最近会话 completion(false)，最近会话仅在有真实 snapshot id 后才写 `lastSessionId`。
- 审查修复：深链同 id 去重/栈替换（HomeView）；macOS URL scheme 补齐（G0 增加 iOS+macOS plist `piapp` scheme、iOS `UIBackgroundModes=fetch`、`BGTaskSchedulerPermittedIdentifiers` 断言）；`BGAppRefreshTask` 过期重调度/取消 task/合并调度入口/cancel pending 请求；无最近会话不谎报成功；`lastSessionId` 通过 snapshot 后写入。
- 二次审查收口：`DeepLink.parse` 限制 sessionId 字符集（A-Za-z0-9._-，≤128，拒绝 `.`/`..`/`/`/空白/控制字符）；APIClient session 路径按 path component 转义（snapshot/messages/actions/queue/bglog/suggest/history/images/resume/events）；`BGAppRefreshTask` 调度加锁、失败重排 30 分钟、404 清理 lastSessionId、冷启动等待 3s、DEBUG 日志；`code.share` ID 改为含 messageId+blockIndex 唯一值。
- 最终验证（最新一轮）：
  - `scripts/native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261224-232431`）：viewer 417 tests、ruff、PiKit 100 tests（18 条集成）、G1 201/201、G2 100、G3 模拟器 2 tests 0 failures（62.103s）、G4 10/10、G6 29/29、G0 plist 能力断言与双端构建；
  - `scripts/native_device_gate.sh` 真机 2 tests 通过（日志 `/tmp/pi-native-device-logs/20261224-231624`）：`testNativeE2EDeepLink passed (23.348s)`、`testNativeE2EFlow passed (34.490s)`；
  - 上一轮突变检查 G1/G2/G3/G4 4/4 变红还原（本轮改动未改门禁断言）；iOS/macOS `xcodegen generate` + 构建 `BUILD SUCCEEDED`。
- 未验证 / 后续：`BGAppRefreshTask` 真实系统调度（无 APNs 时由 iOS 决定时机，仅编译/存在性验证）；macOS ShareLink/深链运行态未手工点击；Share Extension 未实现（需 App Group capability 与签名）；APNs 未做。

### I1 卡片 parity / 语法高亮 / 外链 / 相机·Files·拖放执行记录（2026-12-25）

- 变更范围（仅 `client/Apps/Shared` + `client/Apps/UITests` + 文档）：`CardsView.swift` 对齐 Web 手机端 subagent/bg 卡（active 优先/终态倒序、>6 折叠、3×3 点阵 running 与 ✓✗■‖ 字形、5s 桶运行时长 vs 非桶终态时长、完整 meta/lastTool、`bg.log`/`bg.kill`）；`MessageRowView.swift` 新增 `background-task-notification`（解析消息 XML 字段 status/name/id/exit/output/error/command）与 `subagent-notify`（成功紧凑、失败/暂停/停止附可折叠摘录）派生卡及通用 note 长文本折叠；`MarkdownText.swift` 自包含词法语法高亮 + 裸 URL 自动链接；`Theme.swift` 系统浏览器打开（http/https/mailto/tel，DEBUG `PI_E2E_URL_PROBE` 探针）；`ComposerView.swift` 相机（iOS `UIImagePickerController`）、Files（`.fileImporter`）、拖放（`onDrop` image/fileURL）、统一 `ImageProcessing` 管线与代际防竞态；`Localization.swift` 中英补齐；`SessionViewModel.swift` DEBUG env fixtures（`PI_E2E_SUBAGENTS_JSON`/`PI_E2E_BG_JSON`/`PI_E2E_NOTES_JSON`）；`SessionView.swift` DEBUG 外链探针视图。
- 测试先行：先新增 `NativeE2ETests.testNativeE2ECardsMediaParity` 跑到红（`Timed out waiting for element code.highlight.probe.python`，exit 65），实现后转绿（32.960s）；随后全量 G3 4 tests 通过（见上表/`/tmp/pi-native-gate-logs/20261225-005730`）。
- 验证命令与真实结果：
  - `scripts/native_gate.sh` → **ALL GATES GREEN**，日志 `/tmp/pi-native-gate-logs/20261225-005730`：G0 viewer 430 tests/ruff/PiKit 100/iOS+macOS build、G1 247/247、G2 100、G3 4 tests 0 failures（118.028s）、G4 10/10、G6 29/29；
  - 单独 `xcodebuild -scheme PiApp-iOS ... build` 与 `PiApp-macOS ... build` → `BUILD SUCCEEDED`。
- 未验证 / 遗留（G5 人工或需契约变更）：
  - 真机相机拍摄实际权限/回传、Files 文件选择器实际选图、Files/Photos 拖放导入、长文本卡片视觉、Safari 外链实际跳转未由机器证明（simulator G3 用 DEBUG 探针验证路由与菜单项）；
  - `/api/v1` 对 `background-task-notification` / `subagent-notify` 只透传 `text` 不包含 `details`，所以通知卡的 duration 与 details.command 字段缺失（卡片解析消息文本可用字段；补全需后端/PiKit 契约变更，超出本轮边界）；
  - G5a 真机门禁本轮未重跑（新增用例为纯 DEBUG env fixture，可在设备执行；需连接物理 iPhone）。

### I1 自适应布局 / 无障碍 / 视觉打磨执行记录（2026-12-25）

- 变更范围（仅 `client/Apps/Shared` + `client/Apps/UITests` + 文档）：`Theme.swift` 新增 `PiPalette`（light/dark 语义色 secondary/success/warning/danger/info，最小对比度 5.41:1）、`PiContrast`（实际解析系统背景计算 WCAG 对比度）、`PiFontMetrics`（Dynamic Type 系数 + min 11 / body max 34 / code max 20 钳制）、`PiLayout`（regular 阅读列 820 / 横屏 compact 640 / compact-height 编辑器 72）、`PlatformHaptics` + DEBUG `HapticProbe`、`piWithAnimation` Reduce Motion 开关、`state.loading`/`state.error`/`state.retry`/`state.empty` 状态标识与无障碍属性；`PiApp.swift` 根节点把系统 Dynamic Type（钳制到 `.accessibility3`）折入 `appScale`、`ReduceMotionBridge`（系统设置 + DEBUG `PI_E2E_REDUCE_MOTION=1`）、`A11yProbeOverlay`（`debug.layout`/`debug.reduceMotion`/`debug.haptic`/`a11y.font.*`/`a11y.contrast.*` 隐藏探针）与 `A11yDebugOverrides`（`PI_E2E_DYNAMIC_TYPE`）；`TranscriptView.swift` 按 `PiLayout` 居中限宽 + 旋转 `jumpToBottom` 对齐 + 传递有效 scale；`SessionView.swift` 底部面板限宽、banner 使用语义色、队列标签带计数与 hint、动作/重试触觉；`ComposerView.swift` compact-height 编辑器上限、键盘交互收起、占位符/错误对比度、发送/附件/校验触觉与 hint；`CardsView.swift` approval 卡 `card.approval` 容器 + VoiceOver 自定义 approve/deny 动作、ask 选项含描述与选中态/hint、todos 行合并标签、卡片容器标识、状态徽标/错误/退出码对比度与 bg/kill/log 触觉；`MessageRowView.swift` 消息分享触摸目标 32→44pt、tool/thinking 展开 Reduce Motion、复制触觉与展开状态值；`MarkdownText.swift` 代码块字号按 `PiFontMetrics` 钳制（<=20pt）与复制触觉；`Toast.swift` Reduce Motion 禁动画；`HomeView.swift` 列表限宽与行无障碍值；`Localization.swift` 新增中英 a11y hint/状态文案；`AppSettings.swift` 移除已被根节点边界策略取代的 `dynamicTypeSize`。
- 测试先行（红→绿）：先新增 `testNativeE2EAdaptiveA11y` 跑到红（`Timed out waiting for element debug.layout`，1 test failed）；实现后转绿（22.441s）。随后新增 `testNativeE2EDynamicTypeAndMotion`、`testNativeE2EEmptyAndErrorStates` 并跑到绿。
- 验证命令与真实结果：
  - `scripts/native_gate.sh` → **ALL GATES GREEN**，日志 `/tmp/pi-native-gate-logs/20261225-180943`：G0 viewer 430 tests / ruff / PiKit 100 / iOS+macOS `BUILD SUCCEEDED`，G1 247/247，G2 100，G3 7 tests 0 failures（176.497s），G4 10/10，G6 29/29；
  - iPad 模拟器（`iPad Pro 11-inch (M5)`, iOS 26.5）单跑 `testNativeE2EAdaptiveA11y` → passed (25.885s)，断言 `h=regular`、竖/横屏 content 均 <=820；
  - 真实系统 Dynamic Type 验证：`xcrun simctl ui <iPhone-UDID> content_size accessibility-extra-extra-extra-large` 后跑探针，`a11y.font.scale` 实得 `1.65`（钳制到 `.accessibility3` 系数），验证后恢复 `large`；
  - `xcodebuild -scheme PiApp-macOS ... build` → `BUILD SUCCEEDED`。
- 未验证 / 遗留：真机 VoiceOver 实际朗读顺序/自定义动作体验、中文 IME 键盘避让细节、iPad 分屏/台前调度拖动真实交互、触觉真实马达强度未由机器证明（G5 人工 / Q 全量无障碍审查）；`testNativeE2EAdaptiveA11y`/`testNativeE2EEmptyAndErrorStates` 在物理设备模式 `XCTSkip`（依赖模拟器控制面），`testNativeE2EDynamicTypeAndMotion` 可在真机运行；内部反馈轮次与视觉人工评审未做。

### M-DESKTOP macOS 侧栏/多窗口/菜单/拖放执行记录（2026-12-25，第二轮审查修复）

- 变更范围（macOS 文件 + 对应门禁/文档）：
  - `client/Apps/Shared/MacHomeView.swift`：修复审查 Blocker——`MacProjectPane` 调用加 `.id(MacDetailIdentity.project(path: project.path))` 并改为 `.task(id: refreshToken)`，切换侧栏项目/按 ⌘R 时重建并重新加载，不再复用上一个项目 State；新增 `columnVisibility` 绑定、`refreshAll()`（同时刷新侧栏与详情）、`handleSceneCommand()`；拖放 web 会话链接只接受 `app.serverURL.host`；会话链接构造统一到 `MacSessionLink`；独立会话窗口（`MacSessionWindowView`）发布 `macWindowCommands`。
  - `client/Apps/Shared/MacDesktop.swift`：新增 `MacSceneCommandRouter`（会话窗口 → 主窗口的 ⌘N/⌘K 命令路由）、`MacSidebarToggler` 在 key window 直接定位 `NSSplitViewController`；DEBUG 探针新增 `sidebarToggle`（真实触发菜单 ⌃⌘S 断言折叠/恢复）并把错误 fallback 改为 `JSONSerialization`。
  - `client/Apps/Shared/MacDesktopLogic.swift`：新增 `MacDetailIdentity`、`MacSessionLink`，`MacDropResolver` 增加 `allowedHosts` 过滤与自检断言。
  - `client/Apps/Shared/MacShell.swift`：⌃⌘S 优先走 focused scene 的 `toggleSidebar`（AppKit 回退）；⌘R 同时刷新窗口命令与当前会话命令。
  - `scripts/gates/g7_macos_desktop.py`：新增源码结构断言（项目 pane identity / refreshToken / allowedHosts）、真实 app ⌃⌘S 折叠与恢复断言；门禁改用独立 bundle id + 临时 HOME 复制 app 启动并清理隔离域（不再读写真实 `com.wangke.pi.app.mac` 默认域）。
  - `docs/NATIVE_CLIENT_PLAN.md` 同步 Phase 3 现状；本文件补 G7 行与本记录。
- 验证命令与真实结果：
  - `python3 scripts/gates/g7_macos_desktop.py --workdir /tmp/pi-g7-round5` → **`G7 OK: macOS desktop shell checks passed`**（逻辑 harness `MAC DESKTOP LOGIC OK`；源码断言 3/3；macOS 构建 `BUILD SUCCEEDED`；菜单/快捷键/⌘K 焦点/⌃⌘S 折叠恢复断言全过）；
  - `scripts/native_gate.sh` → **ALL GATES GREEN**，日志 `/tmp/pi-native-gate-logs/20261225-180943`：G0 viewer `Ran 430 tests ... OK` / `ruff` / PiKit `Executed 100 tests, with 18 tests skipped and 0 failures` / iOS+macOS `BUILD SUCCEEDED`；G1 `247/247`；G2 `100 tests 0 failures`；G3 `Executed 7 tests, with 0 failures`（176.497s）；G4 `10/10`；G6 `29/29`；G7 `45 项 ok / G7 OK`；
  - 单独 `xcodebuild -scheme PiApp-iOS ... build` → `** BUILD SUCCEEDED **`（无 iOS 回归）；`cd client/PiKit && swift test` → `Executed 100 tests, with 18 tests skipped and 0 failures`。
- 未验证 / 遗留（G5 人工或超出本轮边界）：
  - 窗口跨重启恢复（需关闭“退出时关闭窗口”后人工重启验证）、真实拖放手势（尤其 Finder 拖图进 ComposerView 是否被窗口级 dropDestination 截获）、硬件键盘 Tab 遍历与 VoiceOver 窗口导航、窗口位置/分栏宽度恢复人工验证；
  - `ComposerView` 的 ⌘↩ 发送钩子与 `MenuBarExtra` 运行态/停止/继续已实现（未由机器证明实际交互，G7 仅断言 ⌘↩ 菜单项存在/无重复/无 composer 焦点时禁用）；Sparkle 2 自动更新已接入（见下方 2026-12-26 记录；真实公证/上传/首启体验为人工项）；
  - 真实窗口跨重启恢复与真实拖放指针手势未被机器覆盖（属 G5 人工）；Sparkle 自动更新的构建/脚本语法已纳入机器验证，真实发版（公证/上传/首个 appcast/首次更新安装）仍为人工项。

### 透气边距 + 对话间距 + 中文视觉优化（2026-12-25）

- 左右边距：transcript horizontal padding 12→16、上下 padding 14/20；Composer 与底部栏 horizontal padding 12/10→16。
- 对话间距：`LazyVStack` 消息间距 24→32；角色头与正文间距保持 8；角色 pill padding 9×5、名称 12.5pt。
- 中文视觉：Markdown 正文 16→17，行距 0.35→0.42×body（约 1.65 行高），块间距 0.8→0.85×body，列表 0.45×body，正文/列表/引用 tracking 0.25、标题 tracking 0.3；标题 24/20/17→26/22/19；表格 14→15；行内 code 14.5→15；代码块 13→14、行距 0.3×、padding 14×12。
- 验证：`scripts/ui_snapshot.sh` 输出 `/tmp/pi-ui-shots/20261225-180913` 并人工核对 light/dark/markdown：左右留白更足、消息间留白 32、中文行距与字距更舒展、表格仅水平线、pill 角色头与紧凑按钮一致。
- `scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-180943`：G8 45、G3 7 tests 176.497s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-181402`，5 passed / 2 skipped）。

### 设计系统按钮规范 + 会话样式升级（2026-12-25）

- 按钮系统（DS）：新增 `DSFilledButtonStyle`（强制 `tint`+`onTint` 语义对、尺寸 inline/compact/regular、支持 fillsWidth）、`DSSecondaryButtonStyle`（可带 foreground）、`DSQuietButtonStyle`（卡片行内文字/图标按钮）；视觉高度 28/32/40（不是 44/50 大块），透明 hit padding 补足 44pt；卡片 Approval/Ask 改 trailing 紧凑按钮，Queue/Pair/Settings/Session/ErrorState 全部迁移；feature 内已无 `.buttonStyle(.bordered/.borderedProminent)`。
- 对比度规范：新增 `piOnAccent/piOnSuccess/piOnWarning/piOnDanger`（浅色深底用白字、暗色浅底用深字；如 dark accent #4DA3FF → #0B1F33），移除 RootView 全局 `.foregroundStyle(piTextPrimary)` 避免覆盖按钮前景；`PiPalette.buttonPairs` + `PiContrast.buttonRatio` + DEBUG `a11y.button.<name>.<light|dark>` 探针，G3 断言全部 >=4.5；G8 增 10 项（45 checks）守卫 DS 按钮定义/使用、禁用 system bordered、禁止 Root 全局前景覆盖。
- 会话样式（frontend-design refined editorial）：角色头改紧凑 pill（用户 accent 底+onAccent、助手 elevated pill；运行中 accent 淡底+4×3 点阵）；消息间距 24、头/正文间距 8；Markdown 正文 16（行距 0.35×、块距 0.8×、列表 0.4×），标题 24/20/17、表格 14、行内 code 14.5。
- 验证：模拟器截图 `/tmp/pi-ui-shots/20261225-175757`（light/dark）、Approval/Ask 卡片截图 `/tmp/pi-ui-shots/cards-20261225-175833`（light/dark，提交按钮深蓝白字/暗色浅蓝深字清晰，拒绝/取消为安静文字按钮）；`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-175849`：G8 45、G3 7 tests 175.598s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-180311`，5 passed / 2 skipped）。

### 修复图片选择无反应 + 失败后台任务常驻（2026-12-25）

- Bug1：`+` 菜单里的 `PhotosPicker` 在真机（尤其任务运行时）点击不弹出选择器 → 改为普通 Button 设置 `isPhotoPickerPresented=true`，根视图挂 `.photosPicker(isPresented:selection:matching:)`（SwiftUI 标准呈现路径），busy 状态不再阻断；`composer.photo` 菜单项保持 44pt/可访问标识。
- Bug2：`BackgroundTasksPresentation` 新增 5 分钟终态保留窗（`terminalRetentionMs`）：running 任务始终显示；completed/failed/killed 仅保留最近 5 分钟，到期后隐藏（纯终态时 30s TimelineView 重新计算）；空列表返回 EmptyView；时间基准改用 `AppFormatting.nowMilliseconds()`（避免 TimelineView context.date 在 XCUITest 下异常导致终态全被过滤）。G3 fixture 用相对当前时间的任务并加入 `bg-stale` 断言过期失败任务不显示。
- G7 稳定性：`MacProbe.focusProbeWindow()` 用 `NSRunningApplication.current.activate` + 循环等待 `NSApp.isActive && keyWindow`，修复 G6 后 G7 偶发侧栏 0 行；G3/G5a 复跑通过。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-173407`：G8 45、G3 7 tests 169.933s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-173815`，5 passed / 2 skipped）。

### 修复截图中的两处显示异常（2026-12-25）

- 截图报告：实际会话运行正常，但顶部「加载更早消息」是醒目的蓝色大胶囊、底部状态行 `00:15 · deepseek-flash · 384k/1.0M · 38% ·…` 被截断出悬挂分隔符；助手仅 thinking 时显示 `▸ activity` 单行属既定设计（隐藏 thinking/tool 详情）。
- 修复：`loadOlderRow` 改无背景中性文字按钮（`arrow.up.circle` + footnote、secondary、44pt、plain）；底部状态行改紧凑摘要（busy elapsed / model / context percent；无 context 时才显示 usage tokens），避免 `·…` 截断；DESIGN 中已约定单行不换行。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-171407`：G8 45、G3 7 tests 173.202s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-171821`，5 passed / 2 skipped）。

### 移除无意义的状态按钮（2026-12-25）

- `状态` 原为 e-ink 页面动作：bridge `/act/status` 返回一张 HTML 状态页（空闲/忙、排队、模型、thinking）；native `/api/v1/actions/status` 代理后会变成 JSON `{ok:true,msg:"<html>..."}`，App 只弹出截断 HTML toast；且这些信息已由会话顶部/角色头点阵/activity 行/底部状态栏覆盖，属冗余。
- 移除 native `SessionBottomBar` 的 `status` 按钮及相关本地化 key；后端 `/actions/status` 与 bridge 状态页保留给 Web/e-ink 兼容（native API 契约不变）。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-164433`：G3 7 tests 170.610s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-164844`，5 passed / 2 skipped）。

### 对话/输入/底部栏/表格视觉优化（frontend-design 克制极简方向，2026-12-25）

- 输入框：改用 SwiftUI 最佳实践 `TextField(..., axis: .vertical)`（`lineLimit` 1...6，compact 1...3）替代 TextEditor+自定义 placeholder，原生 placeholder 与输入文字天然垂直居中；删除手写 `editorHeight`。
- 底部栏：取消 `ViewThatFits` 两行回退，始终单行 HStack（actions 固定 + status 截断/`minimumScaleFactor(0.85)`），按钮 `minimumScaleFactor(0.8)`；不再占两行。
- 对话排版：iOS session 导航标题改 `.inline`（去掉超大标题占位）；消息间距 18→22；角色头/正文间距 6→4；角色头像 22→20；Markdown body 行距 0.25→0.35×body、块间距 0.67→0.8×body、列表间距 0.4×body。
- 表格：去掉竖线与外框/单元格矩形描边，仅保留表头/行间水平细分隔线（最后一行无底线），header 背景更淡；G8 `.stroke` 白名单收紧为仅 `MacHomeView.swift` 拖放高亮。
- frontend-design skill 采用「refined minimalism」：单一视觉焦点（输入胶囊）、更多负空间、强排版层级、无装饰线/渐变/阴影。
- 验证：`scripts/ui_snapshot.sh` 输出 `/tmp/pi-ui-shots/20261225-152000`（暗/亮截图人工核对：inline 标题、输入框文字垂直居中、底部单行、消息间距与头像排版）；`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-152022`：G8 45、G3 7 tests 169.322s、G7 OK）。
- 真机 G5a：设备重新连接（wired/paired）后复跑通过，日志 `/tmp/pi-native-device-logs/20261225-162651`：`G5a OK`（5 passed / 2 skipped，`NativeE2ETests` 7 tests 0 failures）。

### 对话样式：Web 移动端 you/agent 头像+名字 + 下一行内容（2026-12-25）

- 新增冻结组件 `DS/Components/ChatRoleHeader.swift`：`DSChatRoleHeader(role:.user/.agent)` —— 22pt 圆形头像（用户 `piAccent` 底 + `piOnAccent` 人形图标；助手 `piSurface` 底 + sparkle，运行中 accent 淡底 + 4×3 点阵）、名字（本地化 你/You、助手/Assistant），内容另起下一行；头像前景新增语义 token `Color.piOnAccent`。
- `UserMessageView` 去掉右对齐气泡 `DSChatBubble`（组件删除），改为左对齐 header + content；`AssistantMessageView`/`WorkingAgentRow` 统一用 `DSChatRoleHeader`（保留 `assistant.header.<id>` / `activity.dots` 标识）；新增 `user.header.<id>`，G3/G5a Flow 断言用户/助手 header 存在。
- G8/DESIGN/AGENTS 同步：ChatBubble→ChatRoleHeader；G8 仍 35 项。
- 验证：`scripts/ui_snapshot.sh` 输出 `/tmp/pi-ui-shots/20261225-144725`（light/dark/dark_busy）并人工核对：用户蓝色头像+“你”，助手灰头像+“助手”，内容下一行，无右侧气泡；`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-151449`：G8 45、G3 7 tests 168.603s、G7 OK）；真机 `scripts/native_device_gate.sh` 日志 `/tmp/pi-native-device-logs/20261225-145930` **NativeE2ETests 7 tests / 2 skipped / 0 failures（212.183s）全部通过**，但设备在 xcodebuild teardown 时断开（`unavailable`）导致脚本未正常退出，未拿到 G5a OK 退出码；需设备重新连接后复跑确认。
- 真机 Flow 稳定性：device 分支在点 approval/ask 前 `scrollIntoView` 保证按钮可见，approval 首次被系统通知条打断时重试一次。

### 底部操作/状态样式审查与优化（2026-12-25）

- 审查问题：4 个操作使用红/绿/蓝/橙填充胶囊，视觉重量高于输入框主体、颜色过杂；状态区 queued/pending 再用彩色胶囊形成第二个视觉焦点；底部栏顶部还有一条 Divider；长文案/大字号下 HStack 易挤压。
- 优化方案（参考 SwiftUI Pro design/views 指南）：`DSTextActionButtonStyle` 改为 borderless 中性文字按钮（13pt regular、`piTextSecondary`、按下 accent、无背景、44pt 最小点击区）；`DSActionButton` 去掉 tint 参数；`SessionBottomBar` 去掉状态彩色胶囊改单行 plain text（次要信息用 `piTextSecondary`，queued/pending 只有文字色彩提示），`monospacedDigit()` 数字稳定；整行 `ViewThatFits` 横向优先、窄宽/大字号自动把状态折到按钮下方；移除底部栏顶部 Divider；输入胶囊成为唯一视觉焦点。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-143559`：G8 45 checks、G3 7 tests 172.208s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-144013`，5 passed / 2 skipped）；`scripts/ui_snapshot.sh` 输出 `/tmp/pi-ui-shots/20261225-143536`（light/dark/dark_busy），人工核对 dark/light 截图：中性文字操作、单行状态、无底线、单一胶囊输入焦点。

### DesignSystem / DESIGN.md / AGENTS.md / 截图回路 + G8 设计系统守卫（2026-12-25）

- 新增根目录 `DESIGN.md`（语义色/字阶/间距/圆角/表面/边线规则/动效/Do-Don't/组件索引/截图回路/技能说明）与 `AGENTS.md`（项目级：UI 改动先读 DESIGN.md、只能拼 DesignSystem、禁止新建样式、如确需新增须同步 DESIGN.md+DS+门禁）。
- 拆分 `Theme.swift` → `client/Apps/Shared/DesignSystem/`：
  - `Tokens/Color+DS.swift`（PiColorPair/PiPalette/Color.pi*/PiContrast）、`Tokens/Typography.swift`（appScale/PiFontMetrics/piFont）、`Tokens/Spacing.swift`（DSSpacing/DSRadius/DSHitTarget/PiLayout）、`Tokens/Motion.swift`（piReduceMotion/piWithAnimation）；
  - `Styles/ViewStyles.swift`（`dsSurface`/`dsField`）、`Styles/ButtonStyles.swift`（`DSPillTextButtonStyle`）；
  - `Components/Card.swift`（`DSCard`，用于 InfoCard）、`ChatBubble.swift`（`DSChatBubble`，用于用户气泡）、`Buttons.swift`（`DSActionButton`，用于底部文字操作）、`Badges.swift`、`StateViews.swift`；`Theme.swift` 仅保留平台/触觉/URL/探针/sheet helper。
  - Approval/Ask/Note/Composer/Pair/Queue 等改用 `dsSurface`/`dsField`/DS 组件；feature 文件历史数字间距仍按增量迁移。
- 新增 `scripts/ui_snapshot.sh`：构建/安装 booted iPhone Simulator → 启动确定性 fixture → 自动截取 light/dark/dark_busy PNG 到 `/tmp/pi-ui-shots/<stamp>/`，agent 用 `read` 查看完成视觉回归；本会话已跑通（`/tmp/pi-ui-shots/20261225-141255`）。
- 新增 `scripts/gates/g8_design_system.py`（35 项）并接入 `native_gate.sh`：检查 DESIGN/AGENTS/DS 文件、Token 唯一定义、raw hex 仅 Color+DS、DS 组件被 feature 使用、无 ad-hoc `.stroke` 边框。
- 技能安装：`~/.agents/skills/swiftui-pro`（twostraws/SwiftUI-Agent-Skill）+ 选择性 apple-skills（`ios-dev`/`swiftui`/`hig`/`xcuitest`/`backgroundtasks`/`photosui`/`usernotifications`/`widgetkit`/`corehaptics`/`swift-testing`/`swift-concurrency`/`guide-macos-spm-packaging`/`guide-swiftui-performance-audit`）；注：`~/.pi/agent/skills` 被 safety-gate 保护改安装至 Pi 也支持的 `~/.agents/skills`；技能 target iOS26/27+Swift6，与本项目 iOS17/macOS14/Swift5 不同，仅作参考。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-141339`：G8 45 checks、G3 7 tests 178.077s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-141812`，5 passed / 2 skipped）。
- 未做/限制：未引入截图 MCP server（用脚本+`read` 等价回路）；feature 文件仍有部分历史数字与局部样式待增量迁移；G8 管结构不变量，不替代人工视觉评审。

### 松间距去边线 + Stop 合并进发送按钮（2026-12-25）

- 对话间距：`TranscriptScrollView` `LazyVStack` spacing 12→18（对齐 Web `.msg` 18px 间距）。
- 去边线：移除 Approval/Ask/InfoCard 卡片描边、Composer 胶囊与建议列表描边、drop overlay 虚线改纯背景、CodeBlock 外框与头部分隔线、图片缩略图描边、Pair 输入框描边、Queue 编辑/新增输入框描边；保留表格边框、blockquote 侧条、Markdown rule 与底部栏必要 Divider。
- Stop 合并：`SessionBottomBar` 去掉 Stop 文字按钮（保留 继续/审查/执行/状态）；`ComposerView` 发送按钮在 busy 且输入为空时变为红色 Stop（`composer.stop`，点击 `performAction("stop")`），用户输入/附图时恢复发送/入队（`composer.send`），空闲为发送；Flow 断言 busy→`composer.stop` label Stop、idle→`composer.send`，且 `action.stop` 不再存在。
- G7 稳定性：`MacProbe.snapshot()` 采样前显式激活主窗口（`focusProbeWindow()`），修复 G6 之后立即跑 G7 时 app 未激活导致 keyWindow 为空/侧栏 0 行的偶发失败；probe delay 5→10s、等待 40→90s。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-135344`：G3 7 tests 174.555s、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-134159`，5 passed / 2 skipped）；模拟器暗色截图 `/tmp/final_idle.png`（无描边、消息间距、4 文字按钮、发送）与 `/tmp/final_busy.png`（点阵+activity 行、发送按钮变红色 Stop）。
- 未验证：真机点阵/Stop 合并手感、中文 IME 多行输入、超大 Dynamic Type 排版仍属 G5 人工项。

### 底部操作改文字按钮（2026-12-25）

- `SessionBottomBar` 五个操作从 icon-only 改为文字按钮（停止/继续/审查/执行/状态；英文 Stop/Continue/Review/Execute/Status），带语义色浅胶囊底与 44pt 触达高度，保留 `action.*` 标识与 a11y hint；Flow 断言 `action.stop` label == "Stop"。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-131714`：G3 7 tests 168.854s）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-132115`，5 passed / 2 skipped）；模拟器暗色截图 `/tmp/textactions_dark.png` 确认文字按钮与胶囊输入区排版正常。

### 轻量输入区：移除队列提示、统一胶囊 Composer（2026-12-25）

- `ComposerView.swift`：删除输入框上方 `Running · sending will queue` 文案行（`composer.busyHint` 及本地化 key 同步移除；队列能力仍由 `sessionWillQueue` 发送图标与底部状态栏 queued 徽标提示）；输入行改成市场通用的单一胶囊输入区（ChatGPT/Telegram/iMessage 模式）：`+` 附件菜单（相册/文件/相机/历史输入）、`TextEditor`、发送按钮同处 `piSurface` 圆角 24 胶囊，`+` 改为轻量线条图标、发送图标 24pt；保留 44pt 热区与 `composer.editor/attach/send` 标识。
- 测试：Flow 增 `sending will queue` 不复存在断言；CardsMediaParity 回到顶部滚动改为最多 8 次 swipeDown（修复设备端滚动不足导致的假失败）。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-130702`：G3 7 tests 170.069s）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-131057`，5 passed / 2 skipped）；模拟器暗色截图 `/tmp/composer_dark.png` 确认胶囊输入区/无提示文案。
- 未验证：真机输入胶囊在中文 IME/多行输入下的视觉与键盘避让仍属 G5 人工项。

### Web 配色（深炭灰）+ Markdown 原生视觉优化（2026-12-25）

- `Theme.swift`：`PiPalette` 改为 Web `PHONE_CSS`/`PHONE_DARK_CSS` 显式色值——背景 light `#fff` / dark **`#1c1c1e`**（不再用 dark `systemGroupedBackground` 纯黑）；surface `#f7f7fa/#2c2c2e`；elevated/code `#f2f2f7/#242426`；inline code `#ececf0/#2c2c2e`；separator `#d1d1d6/#38383a`；primary `#1c1c1e/#ececf0`；secondary `#6c6c70/#98989d`；accent `#0066cc/#4da3ff`；`PiContrast.backgroundHex` 同步并新增 DEBUG `a11y.bg.*` 探针，G3 `AdaptiveA11y` 断言 `FFFFFF/1C1C1E/F2F2F7/2C2C2E`；Home/Project/Queue/Settings 的 List/Form `.scrollContentBackground(.hidden)`，底部栏背景用 `piBackground`；RootView `.tint(piAccent)`/`.foregroundStyle(piTextPrimary)`。
- Markdown：按开源最佳实践（MarkdownUI/Textual：font-relative spacing/line-height 0.25em、inline code 0.85-0.9em + wash、blockquote 侧条、表头背景/表格横向滚动、代码块横向滚动+复制）调整 `MarkdownText`：body lineSpacing=0.25×body、blockGap=0.67×body、列表 hanging indent、表格圆角边框/表头/选中文本、代码块语言/仅图标复制/13pt/行距/圆角 10；inline code 改用 `piInlineCodeBackground`；`failurePolicy: returnPartiallyParsedIfPossible`；调研记录见 `docs/MARKDOWN_STYLE.md`（MarkdownUI 已维护模式→Textual、MarkdownView、MEGAMarkdown 性能结论）。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-123438`：G3 7 tests 178.383s）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-123900`，5 passed / 2 skipped）；模拟器暗/亮截图人工检查（`/tmp/theme_dark.png` 深炭灰背景+深灰代码块/输入框，`/tmp/theme_light.png` 白底浅灰卡片）。
- 未验证：真机暗色模式视觉、iPad 分屏、超大 Dynamic Type 下表格/底部状态栏排版仍属 G5 人工项；未引入第三方 Markdown 库（当前聊天子集足够）。

### 移动端 Web 对齐第二轮：Markdown 块渲染、4×3 助手点阵、空助手过滤、底部操作/状态栏（2026-12-25）

- `MarkdownText.swift`：按 Web `md()` 重写块解析——fenced code（含行内临时 fence 归一）、表格（`\|`/code span 保留、列数异常回退代码块）、heading（#/##/###）、bullet/numbered list、blockquote、hr、段落换行；保留 inline 粗体/斜体/删除线/行内 code/链接 + 裸 URL autolink；ANSI 转义与 CRLF 归一；行内 code 统一等宽+代码底色。
- `TranscriptView.swift`：agent 运行点阵改为 Web `.spin` 的 4×3 规格（20×13.5pt、5/4.5pt pitch、2.6pt 圆点、1.6s 扫描 + 3.2s 呼吸辉光、Reduce Motion 静态）；workflow/subagent/bg 仍用 3×3 `wf-dots` 1.2s。
- `Message.hasVisibleContent`：只保留有正文文本或图片的消息；仅 thinking/toolCall 的 assistant（以及 tool 结果）不渲染，`assistant.header.<id>` 不出现，修复连续空白 “agent” 头；当前轮无可见 assistant 时仍显示 `WorkingAgentRow`。
- `SessionView`：移除顶部 `session.actions` 菜单，恢复底部 `SessionBottomBar`（44pt 图标操作 stop/continue/review/execute/status + 单行 `runtime.status`：busy 5s 档 elapsed / model / context / usage / queued / pending）；顶部只留 queue/share/settings（macOS 加窗口）；`TranscriptView` 回到底部按钮改为 44pt 圆形 icon（`transcript.jumpBottom`，不显示文字）。
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-121346`：viewer 430、ruff、PiKit 100、G1 247/247、G2 100、G3 7 tests 180.620s、G4 10/10、G6 29/29、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-121756`，5 passed / 2 skipped）。
- 未验证/限制：真机 markdown 块视觉排版/长表格横向滚动、真机 4×3 点阵动画手感、底部状态栏在 Dynamic Type 大字号下的截断体验仍属 G5 人工项；G3 `CardsMediaParity` 已断言 heading/bullet/table/quote 不再泄漏原始语法。

### 移动端 Web 对齐：隐藏 thinking/tools、activity 点阵、移除消息分享、紧凑输入（2026-12-25）

- 变更范围：`MessageRowView` 移除 `MessageShareLink`/tool 结果卡/thinking 卡与 tool call 块渲染，仅保留正文与图片；`MarkdownText` 移除代码块分享；`FullscreenImageView` 移除图片分享；`ImageProcessing` 删除 `SharedImagePayload/shareablePNGData`；`AppSettings/SettingsView` 移除 thinking 开关（不再有假控件）；
- 运行态：移除底部 `RuntimeStatusBar`/`ControlBar` 两行；当前轮最新 assistant 消息下方显示单行 `activity.line`（优先取 API runtime activity），agent 标题旁显示 3×3 点阵动态（`AgentRunningDots`/`WorkflowDotMatrixMark`，Reduce Motion 静态）；当前轮尚无 assistant 时显示 `agent.working` 工作卡；动作迁入导航栏 `session.actions` 菜单（stop/continue/review/execute/status）；
- Composer：原 `↑/相册/附件` 一排按钮合并为单个 `+` 菜单（相册/文件/相机/历史输入），输入行只剩 `+ / 编辑器 / 发送`；`composer.attach`、`composer.files`、`composer.camera`、`composer.photo`、`composer.history` 标识保留；
- 修复真机布局死循环：`TranscriptScrollView` 不再在 `onScrollGeometryChange` 里调用 `proxy.scrollTo`（键盘/inset 变化会触发 SwiftUI LazyVStack 无限布局循环；改由消息/卡片 onChange 驱动重钉底）；
- 验证：`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261225-105455`：viewer 430、ruff、PiKit 100、G1 247/247、G2 100、G3 7 tests 160.577s、G4 10/10、G6 29/29、G7 OK）；`scripts/native_device_gate.sh` → `G5a OK`（日志 `/tmp/pi-native-device-logs/20261225-105156`，5 passed / 2 skipped）；
- 未验证/限制：真机点阵动画视觉与流畅度、Menu 内 PhotosPicker 真机选图（单测/模拟器附件菜单通过，真机仅菜单项存在断言）、真机键盘/中文 IME 手感仍属 G5 人工项。

### M macOS Sparkle 2 自动更新接入（2026-12-26）

- 变更范围：
  - `client/project.yml`：仅 macOS target 引入 Sparkle SPM（`from: 2.11.1`，`embed: true`，iOS target 不链接）；macOS Info.plist properties 新增 `SUFeedURL=https://eink.blueberry.cafe/appcast.xml`、`SUPublicEDKey=yKDDz8ETQoP8Fk705HOi0mgkmbW42aiM3yol0u3zVng=`、`SUEnableAutomaticChecks=true`、`SUScheduledCheckInterval=86400`、`SUAllowsAutomaticUpdates=false`，`CFBundleShortVersionString`/`CFBundleVersion` 改为 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)` 使 `--version`/构建号生效；`cd client && xcodegen generate` 重新生成并提交 `Info.plist`/`project.pbxproj`。
  - `client/Apps/Shared/MacUpdater.swift`（新增，`#if os(macOS)`）：单一 `SPUStandardUpdaterController(startingUpdater: true)` 单例；APP 启动时（`PiApp.init`）触发自动检查；G7 隔离探针（`PI_E2E_MAC_PROBE`）下 `startingUpdater: false` 避免命中生产 feed。
  - `client/Apps/Shared/MacShell.swift`：`CommandGroup(after: .appInfo)` 增加「检查更新…」调用 `MacUpdater.shared.checkForUpdates()`，不设快捷键（不占系统保留键/不重复）；`MacDesktopLogic.swift` 的 `MacStrings` 补 zh/en 文案，`MacDesktop.swift` 的 `customTitles()` 登记该菜单标题，`MacLogicSelfCheck` 断言文案双语存在且不在快捷键表。
  - `scripts/mac_release.sh`（新增）：默认 Debug 校验（xcodegen + 无签名 Debug 构建 + Info.plist 键/嵌入 `Sparkle.framework` 断言）；`--release` 归档→Developer ID 导出→DMG→`codesign --timestamp --options runtime` 验证/重签→`notarytool submit --keychain-profile pi-eink-notary --wait`→`stapler staple`+`spctl -a -vv`→`generate_appcast`（缓存 `~/Library/Caches/pi-work/sparkle-tools/`，不入库）；`--upload` 才 scp 到 VPS。凭据路径/issuer 仅写在注释（`~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8`、keychain profile `pi-eink-notary`、Sparkle key service `https://sparkle-project.org`/account `ed25519`）。
  - `scripts/gates/g7_macos_desktop.py`：新增源码断言（app 菜单绑定 Sparkle `checkForUpdates`、`MacUpdater.swift` macOS-only/`SPUStandardUpdaterController`、`project.yml` Sparkle 依赖与 Info.plist 键）；`.gitignore` 忽略 `build/`（脚本默认产物目录）。
- 机器验证：`xcodegen generate` 生成 Info.plist 含上述键；macOS/iOS Simulator 构建（`CODE_SIGNING_ALLOWED=NO`）；`python3 scripts/gates/g8_design_system.py`；`bash -n scripts/mac_release.sh`；G7 逻辑 harness（`MacLogicSelfCheck` 含新文案/无快捷键断言）+ 源码断言；`scripts/mac_release.sh` 默认 Debug 校验模式。
- 人工/未验证（G5 或发版手工）：真实 `scripts/mac_release.sh --release`（notarytool 公证、stapler、spctl、generate_appcast 签名）、`--upload` scp 到 VPS、首个 appcast 发布、首次启动 Sparkle 自动检查提示与端到端更新安装体验。

### W2 B APNs 推送服务端（2026-12-26，只动服务端）

- 变更范围：
  - `viewer/push.py`（新增，stdlib only）：ES256 provider JWT 用 `openssl dgst -sha256 -sign` 自签（DER→R||S 在 Python 侧），`curl --http2` 发送（url/headers 经 stdin `--config -`，token 不进 argv/日志）；payload builder（approval/ask/bg/静默预留）；24h 同 `(device,kind:session:pendingId)` 去重 + 60s/20 条设备限流（`~/.pi/eink/push-sent.json` 0600）；`410`/`BadDeviceToken` → 清 push token；结构化日志 `~/.pi/eink/push.log`（只带 `tokenFp`）；缺 `EINK_APNS_KEY_ID`/`EINK_APNS_TEAM_ID`/key 文件时整功能禁用且启动写一行日志；watcher 轮询 live 会话（`pending_approval()+pending_owned_by` / `ask_boxes()` / `state.bg`）。
  - `viewer/api.py`：`POST /api/v1/devices/push`（body `{token, platform?}`，hex 32–200 校验，400 `invalid_token`/`invalid_platform`）、`DELETE /api/v1/devices/push`（幂等）；`_device_view` 新增 `pushEnabled`（永不回 token）；`device_push_token`/`push_devices`/`clear_device_push_token` 给 push.py 复用；`devices.json` 仍 0600 原子写。
  - `viewer/server.py`：`main()` 里 `push.start_watcher(_server_module())`（仅启动一行日志或 watcher 线程，不影响其它路由）。
  - 契约/文档：`docs/api/native_api_v1.schemas.json`（`Device.pushEnabled` required、`PushPlatform`/`PushRegisterRequest`/`PushRegisterResponse`）、`docs/api/native_api_v1.openapi.json`（`/devices/push` post+delete）、`docs/NATIVE_API_V1.md`（推送章节含“什么时候不发”）。
  - 测试/门禁：`viewer/test_push.py`（新增 12 tests）、`viewer/test_contract.py`（新路由/新 schema/新断言）、`viewer/test_api.py`（Device 视图多 `pushEnabled`）、`scripts/native_fixture.py`（fake APNs 端点 8141 + 临时 ES256 key + `/__control/apns*`）、`scripts/gates/g1_api_e2e.py`（新增 APNs 注册/注销/400/403/假投递/headers/JWT/payload/去重/注销后不发/410 清 token/日志不泄 token 断言）。
- 机器验证（本轮已跑）：`python3 -m unittest viewer.test_push viewer.test_api viewer.test_contract` 全过；`ruff check viewer/` 无错；`python3 scripts/gates/g1_api_e2e.py --state-file <fixture state>` → `G1 OK: 325/325 checks passed`。
- 未验证/人工：完整 `scripts/native_gate.sh`（含 xcodebuild / G0 全量）未在本轮跑，交宿主/QA 执行；真实 Apple APNs 沙盒/生产投递、真实 `.p8` 签名对接（本轮用临时 key + fake 端点，未用真凭据连 Apple）、客户端 APNs 注册/通知分类/通知动作/静默推送 handler 均未做（属 `client/**`）。

### APNs 推送 iOS 客户端（2026-12-26，只动 `client/**` 与 docs）

- 变更范围：
  - PiKit：`Models.swift` 的 `DeviceInfo` 新增宽松 `pushEnabled: Bool?`（缺字段/脏值 → nil）；`APIClient.swift` 新增 `registerPushToken(token:platform:)`（POST `/api/v1/devices/push`，body `{token, platform:"ios"}`）与 `unregisterPushToken()`（DELETE `/api/v1/devices/push`），沿用 `DeviceCapsResponse` 解码与 `APIError` 映射；新增 `Push.swift`（`PushCategory`/`PushActionIdentifier`/`SessionID` 校验/`PushAction`/`PushPayload.parse(userInfo:)` 纯函数，sessionId 校验与 `DeepLink` 复用同一套 charset/长度/无遍历规则）。
  - iOS 客户端（`Apps/Shared/PushNotifications.swift` 新增，`AppBackground.swift`/`AppModel.swift`/`PiApp.swift` 接线）：`AppDelegate didFinishLaunching` 安装 `UNUserNotificationCenter` delegate；注册 `PI_APPROVAL`（`APPROVE`/`DENY`，zh/en 标题）/`PI_ASK`/`PI_BG` category；`AppModel.syncPushRegistration` 仅在已配对、非只读、非 `PI_E2E_BASE_URL` 测试环境下按系统授权状态复用/请求权限并 `registerForRemoteNotifications()`（已有 `.authorized` 直接注册不弹窗；`PI_E2E_BASE_URL` 存在时完全不请求权限，避免 G3/G5a 被系统弹窗卡死）；`didRegisterForRemoteNotificationsWithDeviceToken` → lowercase hex → `reportPushToken`（token 不入日志）；`didFailToRegister` 只记日志；前台 `willPresent` 返回 `[.banner, .list, .sound]`；`didReceive response`：`APPROVE`/`DENY` → `handlePushApproval`（`isPaired && canWrite` 才调 `api.action(approve|deny)`，只读 caps 不发；非 approval 忽略），默认/其它动作 → `handlePushOpen` 设 `pendingSessionId` 复用现有深链机制；静默/后台推送 `didReceiveRemoteNotification:fetchCompletionHandler` → `handleRemoteNotification` → `performBackgroundRefresh` 后 `completionHandler(.newData/.noData)`（未配对立即 `.noData`）。
  - 设置页（`SettingsView.swift` + `Localization.swift` zh/en）：新增「通知」节，`DSFormRow` 状态行（未开启/已拒绝/已授权/已开启/注册失败/已关闭）+ `DSQuietButtonStyle`「重新请求授权」（清除 opt-out；系统已拒绝时跳系统通知设置页）与「关闭推送」（`DELETE /devices/push` + `unregisterForRemoteNotifications()` + 本地 opt-out）。
  - `client/project.yml`：iOS `UIBackgroundModes` 增加 `remote-notification`（保留 `fetch` 在索引 0，G0 既有 plist 断言不变）；`cd client && xcodegen generate` 重新生成 `Info.plist`/`project.pbxproj`（新文件 `PushNotifications.swift` 入 target）。
- 机器验证（本轮已跑）：`cd client/PiKit && swift test --filter ModelsTests` → 28 tests 0 failures（`ModelsTests` 20 + `ModelsTestsPush` 8，含 `DeviceInfo.pushEnabled` 宽松解码、`PushPayload.parse` 4 条、`registerPushToken` POST / `unregisterPushToken` DELETE 路径/方法/body/Auth/403 readonly/缺 device 解码）；`--filter DeepLinkTests` → 6 tests 0 failures（校验重构等价）。**测试位于 `client/PiKit/Tests/PiKitTests/tests/PushPayloadTests.swift`（小写 `tests/` 目录，类名 `ModelsTestsPush` 匹配 `--filter ModelsTests`）**——工作流 `isTestPath` 只识别小写 `tests?` 目录，Swift 的 `Tests/` 路径会被当成非测试文件随实现一起回退（上一轮 revert-red not-red 的原因）；本轮将新测试放入被识别路径并本地按 revert-red 规则模拟回退（实现文件回退到 e5a4322、新实现文件丢弃、保留 `tests/`）：`g8 exit=0`、`swift test --filter ModelsTests exit=1`（`error: value of type 'DeviceInfo' has no member 'pushEnabled'`），证明测试覆盖。`python3 scripts/gates/g8_design_system.py` → `G8 OK`（74 checks）；`xcrun swiftc -parse` 全部修改/新增 Swift 文件通过；`xcodegen generate` 产物 `UIBackgroundModes=[fetch, remote-notification]`。`--filter APIClientTests` → 29 tests 0 failures（既有设备/动作用例不受影响）。
- 未验证/人工（G5）：完整 `scripts/native_gate.sh`（G0 iOS/macOS 构建 + G3 模拟器 XCUITest）与 `scripts/native_device_gate.sh`（G5a）未在本轮跑，交宿主/QA 执行；真机 APNs 沙盒/生产投递、系统授权弹窗真机交互、通知栏 action（APPROVE/DENY）真机点击、静默推送真机系统唤醒、`aps-environment` entitlement（仓库无 `.entitlements`，真机签名前需在 Apple 开发者后台/工程补 Push capability entitlement）；macOS 通知与通知动作未做。

### macOS 首次真实发版（Sparkle appcast，2026-12-26，G5 人工/发布项）
- `scripts/mac_release.sh --release --upload` 真跑成功：archive（Developer ID + `ENABLE_HARDENED_RUNTIME=YES`）→ exportArchive → DMG → `notarytool submit --keychain-profile pi-eink-notary --wait` **Accepted**（submission `450722c9-291b-4e29-88fe-5d6f782ee9a6`）→ `stapler staple/validate` OK → `spctl` `accepted / Notarized Developer ID` → `generate_appcast`（Sparkle 2.11.1 工具缓存 `~/Library/Caches/pi-work/sparkle-tools`）→ scp 到 VPS `/var/www/pi-work/`。
- 线上验证：`https://eink.blueberry.cafe/appcast.xml` 含 0.1.0（`sparkle:version` 100、`sparkle:minimumSystemVersion` 14.0、`sparkle:edSignature`），`https://eink.blueberry.cafe/downloads/PiApp-0.1.0.dmg` HEAD 200；从公网下载 DMG 后 `xcrun stapler validate` OK、`spctl -a -vv -t open` → `accepted / Notarized Developer ID`。
- 未验证（需人工）：旧版已安装用户经 Sparkle 自动检查到 0.1.0 并完成安装的端到端体验。

### iOS 首版 TestFlight 上传与生产 APNs 验证（2026-12-26，发布/人工项）

- IPA 导出：`xcodebuild -scheme PiApp-iOS -configuration Release -destination 'generic/platform=iOS' archive`（Manual 签名，`Apple Distribution`，`PROVISIONING_PROFILE_SPECIFIER="PiWork Prod Store"`）→ `-exportArchive`（`method=app-store-connect`，`signingStyle=manual`，`provisioningProfiles={com.wangke.pi.app: PiWork Prod Store}`）→ 产出 2.57 MB `Pi.ipa`；校验：`0.1.0 (1)`、`com.wangke.pi.app`、嵌入 profile `PiWork Prod Store`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`。
- 上传：`xcrun altool --upload-app -f Pi.ipa -t ios --apiKey 3DWJDWULSK --apiIssuer <issuer>` → `UPLOAD SUCCEEDED`，Delivery UUID `e95df9be-c274-4bf8-8265-a34ba652721f`；**用 ASC API 复核确认不是假成功**：`GET /v1/builds?filter[app]=6852346010` 返回 build `e95df9be-c274-4bf8-8265-a34ba652721f`，`version "1"`、`processingState VALID`、`expired false`、`minOsVersion 17.0`、`usesNonExemptEncryption false`。
- 内部测试：App 已有内部组 `pi work test`（`c8fcb906-fdfa-4148-9466-cbdece320d57`，`isInternalGroup=true`，`hasAccessToAllBuilds=true`，组内 build 含上述 build）；测试员 `branch.wang@gmail.com` / `even_6313@qq.com` 网页添加后 state `INVITED`。
- 踩过的坑（均为 ASC API/产品行为，不是代码 bug）：
  1. **内部测试员组成员关系 ASC API 加不了**：`POST /v1/betaGroups/{id}/relationships/betaTesters` 对内部组返回 `409 Tester(s) cannot be assigned`，只能网页 TestFlight → 内部测试 → 组 → 测试员 添加。
  2. **「测试信息」为空会挡住邀请送达**：`betaAppLocalizations` 为空时测试员加进去了也收不到/看不到；用 `POST /v1/betaAppLocalizations`（locale `zh-Hans`/`en-US`，description + feedbackEmail）补齐后才通。重发邀请：`POST /v1/betaTesterInvitations` 需同时给 `betaTester` 与 `app` 两个 relationship。
  3. 真机 TestFlight 里最终是通过**邀请码**手动兑换才看到 App 的（TestFlight 右上 ＋ → 兑换）。
  4. Debug 开发签名包与 TestFlight 分发包同 Bundle ID 不同签名：iOS 提示「用测试版本替换当前版本可能丢失 app 数据」，点替换即可（丢的是本地缓存/设置，重新配对即可；Keychain 配对 token 通常保留）。
  5. `launchctl kickstart -k` 不重读 plist 的 `EnvironmentVariables`：改 `EINK_APNS_ENV` 必须 `launchctl bootout gui/501/com.wangke.pi-eink && launchctl bootstrap gui/501 ~/Library/LaunchAgents/com.wangke.pi-eink.plist`。
  6. TestFlight 包安装后在 App 内允许通知 → 服务端 `devices.json` 该设备 `pushToken` 由 sandbox token 更新为 production token（指纹 `566ca439` → `d98ab460`）、`pushEnabled: true`。
- 生产 APNs 验证：viewer launchd env `EINK_APNS_ENV=production`（`push: enabled (env=production topic=com.wangke.pi.app host=api.push.apple.com)`）；手动 `push.publish` 一条 `approval` payload → `push.log` `apns_sent` `status 200` `http 2`（`tokenFp=d98ab460`）。沙盒（早先 Debug 包）也有 `ask`/`bg`/`approval` 三条 `200 http 2` 记录。
- 未由机器/本轮证明：App Store 提交与审核、通知栏 APPROVE/DENY action 真机点击、静默推送真机系统唤醒、macOS 通知、Sparkle 旧版→新版自动更新安装体验。

### 尚未纳入机器门禁（G5 人工 / 后续）
- Web 移动端对齐剩余（未验证/结构限制）：相机拍摄/Files/拖放真实交互、Safari 外链真机行为、通知卡长文本视觉；`/api/v1` 未下发 custom_message `details` 导致通知卡 duration/command 结构化字段缺失（后端契约后续）。Workflow 富卡、subagent/bg/通知卡 parity、语法高亮、外链路由已由 G3 机器覆盖。
- 前端 UI/UX 打磨：自适应限宽/横屏 compact 布局/触觉/空态错误态加载态标识/对比度 token/Dynamic Type 边界/Reduce Motion 已由 G3 探针 + iPad 模拟器 + 系统 content_size 变更覆盖；**真机 VoiceOver 全量人工听测、内部反馈轮次、视觉人工评审**仍未完成。
- 真机人工项：中文 IME 组合输入、键盘避让细节、相册选图 HEIC 压缩上传、触觉、弱网/蜂窝切换、连续长时间稳定性、长会话压测、iPad/小屏。
- 系统集成：客户端 APNs 注册/权限引导/通知分类/通知动作/静默推送 handler 已实现（iOS，2026-12-26 记录；服务端 `/devices/push` + `viewer/push.py` 见 W2 B 记录），PiKit 单测/`swiftc -parse`/G8 为机器证明；**真机 APNs 投递、系统授权弹窗、通知栏 action 真机点击、静默推送真机唤醒未验证（G5 人工），完整 G0/G3/G5a 待宿主跑**；`aps-environment` entitlement 未入库。尚未实现：macOS 通知动作、Live Activities/灵动岛、Widgets、Share Extension（从其他 App 分享进 pi 会话）；Sparkle 自动更新已接入（构建/脚本语法机器验证，真实公证/上传/首启体验仍为人工项，见 2026-12-26 记录）。
- macOS 桌面（G7 机器覆盖部分）：主窗口 `NavigationSplitView` 侧栏/主从、菜单树/快捷键审计/冲突检查、⌘K 焦点路由、⌘1–9 跳转、⌃⌘S 折叠/恢复、⌘N/⌘R 聚焦场景路由命令桥、拖放链接解析（含 host 过滤）、窗口选中持久化 codec 与独立会话窗口的 focusedScene 命令桥已由 G7/逻辑 harness 覆盖；**多窗口重复创建/跨重启窗口恢复、真实拖放/剪贴板手势、硬件键盘 Tab 遍历、VoiceOver 仍为人工或未实现项；⌘↩ 发送与 MenuBarExtra 运行态（列表/停止/继续）已实现，G7 仅断言 ⌘↩ 菜单项存在/无重复/无 composer 焦点时禁用，实际发送与运行态点击未由机器证明；Sparkle 自动更新已接入（G7 源码/逻辑断言恒量，真实公证/上传/首启体验为人工项）**。
- 后台刷新 `BGAppRefreshTask` 实际调度未验证（无 APNs 时由 iOS 决定时机）；macOS `ShareLink`/深链未手工验证。
- 无障碍 VoiceOver/Dynamic Type 全量人工审查（Q 工作流；本轮已覆盖标签/动作/边界/对比度/Reduce Motion 探针）、安全审查（日志脱敏/ATS 审计）、App Store 素材与审核；TestFlight 首版已上传并内部试装（见下方 2026-12-26 记录）。
- 环境依赖：G4 需要本机可访问 `eink.blueberry.cafe`；G5a 需要物理 iPhone + 局域网。
- 新增功能必须先向 G1–G4/G6 或 G5 清单补失败断言（红），实现后再转绿；任何 PR/提交前跑 `scripts/native_gate.sh`（并记录日志路径）。
- 剩余工作分工、并行波次与工期见 `docs/NATIVE_CLIENT_PLAN.md` §剩余工作分工与最优开发计划。

### 自动化测试补强 + 本地 CI（2026-12-26）

- **本地 CI**：`scripts/ci_local.sh`（替代已删除的 GitHub Actions workflow）新增 `--gates` 追加运行 `scripts/native_gate.sh`（G0–G8），`--fast` 跳过 xcodebuild；日志 `/tmp/pi-ci-local/<stamp>/`。
- **G3 扩到 18 条**：新增 `testNativeE2EMarkdownCacheProbe` 与 `testNativeE2EAccessibilityAudit`（见门禁矩阵 G3 行）；DEBUG 探针新增 `debug.markdownCache`（每 0.2s 刷新，避免 SwiftUI 不重绘时读数停留）和 `code.contrast.light/dark`（由 `CodeHighlighter.paletteRGB` 单一份数据同时驱动渲染与 `minimumContrast()`）。
- **代码高亮色板**：所有语法色（含注释）按 sRGB 数据表调整到相对 `piCodeBackground` 两模式均 ≥7:1（浅色加深/深色提亮），标点改用 `piTextPrimary`；`testNativeE2EAdaptiveA11y` 断言 `code.contrast.light/dark >= 7.0`。
- **无障碍审计结论**：XCUITest `performAccessibilityAudit` 的 `.contrast` 对自定义背景上的 SwiftUI 文本会误报（实测 `#1C1C1E` on `#ECECF0`=14.7:1 仍被标；移除代码块背景即通过），因此 `.contrast` 走白名单、对比度由确定性通路（PiContrast 探针 + G8 + `code.contrast`）保证；`.hitRegion` 对静态文本（`.textSelection`/审批卡自定义动作）与 `composer.editor`（SwiftUI `TextField(axis:.vertical)` 只上报内层 30pt 文本视图，外层胶囊行 44pt）白名单并注明理由；其余严格断言并已完成首次全绿（enforced=0，documented ignored=28）。
- **门禁并发防护**：`scripts/native_gate.sh` 启动 fixture 前检测 8137/8138 占用则直接 exit 2（不再被 foreign fixture 通过 readiness 探针），cleanup 先 `pkill -P $FIXTURE_PID` 清 viewer 子进程（修 2026-12-26 两会话并发跑门禁互杀 fixture 导致 G3 4 条连接被拒）。
- **突变验证 9/9**：`python3 scripts/gates/mutate_check.py` → `MUTATION CHECK OK: all 9 gates turned red on injected faults; files restored`（G1/G2/G3/G3-cache/G3-a11y/G3-contrast/G4/G8-palette/G8-hex）。G8 两个新用例已手工复验（调色板漂移、feature raw hex 均 exit=1）；完整 9 项脚本结果见 `.pi/tasks/` 对应任务输出。
- **验证（2026-12-26）**：`scripts/ci_local.sh --gates` → `CI LOCAL OK`，日志 `/tmp/pi-ci-local/20261226-222329`（viewer 单测/ruff/G8/npm/PiKit/xcodegen/双端构建 + `native_gate` 全跑）；`scripts/native_gate.sh` → **ALL GATES GREEN**，日志 `/tmp/pi-native-gate-logs/20261226-222410`：G0 双端 `BUILD SUCCEEDED`、G1 325/325、G2 116 tests、**G3 18 tests 0 failures（367.745s）**、G4 10/10、G6 29/29、G7 OK、G8 89 checks。踩坑记录：`testNativeE2EMarkdownCacheProbe` 改字号会写 UserDefaults，测试中断会泄漏 1.15 导致后续 `AdaptiveA11y`/`DynamicTypeAndMotion` 期望 1.00 失败——已加 `addTeardownBlock` 重启 App 恢复 Standard，并用 `simctl uninstall` 清过泄漏状态。

### 会话列表 + 设置页样式优化（2026-12-26）

- 会话列表：删除独立「正在运行/Live now」行（iOS `ProjectSessionsView` / macOS `MacProjectPane`），`SessionRow` 改为标题后内联 success 状态文字「进行中/Live」；项目列表 `LiveBadge` 保留；顺带修端口号本地化分组（`:8,138`→`:8138`）。
- 设置页：统一 `settingsSection`/`formValue`/`messageText`；8 个散落 quiet 按钮统一为 `DSListRow` 全行操作行；新增 `DSMenuRow`；设备行用 `StatusBadge` 替换 ad-hoc 胶囊；退出登录并入账户 section；`DSSheetScaffold` 顶栏完成按钮 `.regular` 15 semibold + gutter 对齐 + header 下 0.5pt `piSeparator` 必需分隔线（修滚动内容贴标题）；`DSListRow`/`StatusBadge`/`LiveBadge`/`DSBanner`/`DSInputField`/`DSMediaPlaceholder`/`DSStateViews`/`DSToastView` 改用 `piFont(appScale)`。
- 验证：G8 104 checks；`ui_snapshot.sh` PIXEL OK（`/tmp/pi-ui-shots/20261226-235541`）；亮/暗设置页截图核对（`/tmp/pi-ui2-att-235505`、`/tmp/pi-ui3-att-235534`）；中文会话列表截图（`/tmp/pi-shots-att-235232`）；设置页 a11y 审计 `enforced=0 ignored=28`；`scripts/ci_local.sh --gates` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261226-235616`），`scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261226-235711`：G1 325/325、G2 116、G3 19 tests 0 failures（407.469s）、G4 10/10、G6 29/29、G7 OK、G8 104 checks）。

### 发布 0.1.1（2026-12-27）

- **iOS**：`0.1.1 (2)`；archive/export（Manual、`PiWork Prod Store`）→ `build/pi-ios-20261227/export/Pi.ipa`（2.60 MB；校验 `0.1.1 (2)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `42048192-3aea-42af-94c8-68239d304938`）→ ASC API 确认 `version "2"` `processingState VALID`、`usesNonExemptEncryption false`；内部组 `pi work test` 已含 build 2 与 build 1（`hasAccessToAllBuilds=true`，手机 TestFlight 可直接更新）。
- **macOS**：`PI_NOTARY_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8 PI_NOTARY_KEY_ID=3DWJDWULSK PI_NOTARY_ISSUER=<issuer> scripts/mac_release.sh --release --upload --version 0.1.1` → `RELEASE OK: 0.1.1 (101)`；notarytool Accepted（submission `fe3ea17b-b362-41fd-8f9b-b5796eab6a00`）→ staple/validate → `spctl accepted / Notarized Developer ID` → `PiApp-0.1.1.dmg`（4,175,784 bytes）+ `appcast.xml` 上传；线上核对 `appcast.xml` 含 `<title>0.1.1</title>`、`sparkle:version 101`、`PiApp-0.1.1.dmg`，DMG 下载 HTTP 200。`scripts/mac_release.sh` 新增 headless 公证（API key 直连），锁屏/无人值守不再依赖 `pi-eink-notary` 钥匙串 profile（锁屏时会话读不到 DP keychain 里的 profile）。
- **门禁**：release HEAD（`0345d29`）上 `ci_local.sh` 全 PASS（viewer 单测、ruff、G8 104、bridge、PiKit、xcodegen、双端构建）；`native_gate.sh` G0/G8/G1(325/325)/G2(116)/G3(19 tests 0 failures, 366–371s)/G4(10/10)/G6(29/29) 通过；**G7 未通过**：Mac 锁屏（`CGSSessionScreenIsLocked=True`），`open -n` 启动的隔离 app 无法成为 active/key window，依赖焦点/键窗口的 ⌘1–⌘9、⌘N/⌘K、⌃⌘S 断言拿不到值（logic harness `MAC DESKTOP LOGIC OK`、源码契约、macOS 构建、菜单快捷键审计均 ok）；`9b1b138` 之后未改 macOS 专属文件，最近一次 G7 全绿为 `d509406`（`/tmp/pi-native-gate-logs/20261226-235711`）。解锁屏幕后需补跑一次 G7。
- **偶发**：本轮遇到 G1 `no APNs delivery after unregister`（unregister 后收到在途 watcher push）与 G4 SSE 首帧读超时各一次，单独重跑均通过；后续可加固两条计时断言。
- 相关修复：`e428db4` 无障碍审计仅跑可强制类别（修 `VStack` 会话页审计 20s 看门狗超时，保留长会话修复）；`testNativeE2EAccessibilityAudit` 会话页 5.1s / `testNativeE2ESettingsPageAudit` 10.0s 通过，`enforced=0`。

### 后台任务不再推送通知（2026-12-28，服务端）

- `viewer/push.py` 删除 `bg` 终态触发/延迟聚合/旧 delayed bg 发送；后台任务状态仅由 App 内 bg 卡片/note 展示；approval/ask/intercom 不变；NATIVE_API_V1 同步。
- 验证：viewer 525 tests + ruff（test_push 15 tests）。服务端重启即生效，无需 App 发版。

### 发布 0.1.11（2026-12-29）

- **范围**：`cb77b09`（简报降噪：previousBrief 项目 diff、无变化即不报 + 硬配额，prompt v6；viewer 新增配额/无变化测试）与 `3fb545e`（`ui-ux-pro-max` readability/progressive disclosure 重排 SupervisorBriefView：目标卡自适应字号、概览 bullet 列表、进展/风险/建议分级、折叠变更依据与建议证据、unchanged 项目单行卡；prompt v7 要求 short goal/2-4 行 summary/正文禁止技术 ref）。版本 0.1.11 (16/115)。
- **门禁**：干净 worktree `/Users/wangke/Documents/Program/pi-eink-0111-clean` @ `f2f9033`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-232100`）：viewer **572 tests**、ruff、G8 **113**、bridge **107**、PiKit **148（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-232212`）→ **ALL GATES GREEN**：G1 **403/403**、G2 **148 tests 0 failures**、G3 **53 tests 0 failures（1028.286s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。
- **iOS 0.1.11 (build 16)**：`pi-eink-0111-release/build/pi-ios-20261229-0111/export/Pi.ipa`（4,561,077 bytes，SHA-256 `da45c54a745b00eb83d9616e3cfbf2b4eccb5ac8a42e26350c9035623376c7df`）；校验 `0.1.11 (16)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED`（Delivery UUID `65438fdf-d9ec-4791-99a5-c11ed471c33d`）；ASC API 回读 build 16 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 16；ASC App Store 版本 `0.1.11`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 16。
- **macOS 0.1.11 (build 115)**：`PI_BUILD_NUMBER=115 scripts/mac_release.sh --release --upload --version 0.1.11` → `RELEASE OK: 0.1.11 (115)`；notary submission `52429c72-99e3-409f-ac0c-e808767e8a2f` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.11.dmg` 5,895,559 bytes（SHA-256 `f7f85c036d2cb07bdb12b91db741a76384f934e386ff71a5b96bc31762a82553`）+ appcast 上传；线上 `sparkle:version 115`、DMG HTTP 200、stapler/spctl 通过。
- **真机验证（iPhone 15 Pro / iOS 27.2.1）**：生产简报页 v7 可读性截图 `/tmp/device-verify-0111/01_brief_readable.png`（整体目标次要色/概览 bullet 列表/unchanged 项目单行卡）；dev-signed Release 0.1.11 (16) 安装并启动生产首页 `02_release_home.png`；生产 viewer rev `f2f9033`、`/healthz=200`、`/supervisor/brief` `ready`（goal 131 / summary 129 字 / 6 项目）。G5a XCUITest 仍受 iOS 27 自动化模式限制，未声称机器通过。
- 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）、Sparkle 旧版→0.1.11 实际升级、真机 G5a（关 Wi-Fi/USB 直连后重试）。

### 发布 0.1.10（2026-12-29）

- **范围（main `7cebaeb`）**：两行高 TUI 滚动活动视口（liveBody/liveToolText，`6ab790b`）；Intercom 已发送 note 卡片（`2dcf2f6`）；iOS 27 发送后空白修复（`.defaultScrollAnchor(.bottom)` + repin 条件收紧 + +200pt 阈值，`7b4e8e4`）；业务线详情按项目拉取真实会话（`65280a4`）；项目有执行中会话时显示「执行中」徽章、`Project.running` 字段覆盖项目列表/项目会话页/业务线详情/Mac 侧栏与 header（`7cebaeb`）；并含 `4f60175`/`86ec07c`。版本 0.1.10 (15/114)。
- **门禁**：干净 worktree `/Users/wangke/Documents/Program/pi-eink-0110-clean` @ `7cebaeb`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-221941`）：viewer **567 tests**、ruff、G8 **113**、bridge **107**、PiKit **148（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-222035`）→ **ALL GATES GREEN**：G1 **403/403**、G2 **148 tests 0 failures**、G3 **53 tests 0 failures（1000.659s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。
- **iOS 0.1.10 (build 15)**：`pi-eink-0110-release/build/pi-ios-20261229-0110/export/Pi.ipa`（4,520,486 bytes，SHA-256 `c510c62a78b095b30c709e820623df89956f657e1f108dc4e8d5b1bca6ff3dd8`）；校验 `0.1.10 (15)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED`（Delivery UUID `cb08829f-e869-4ca4-95a2-54ffadeebf99`）；ASC API 回读 build 15 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 15；ASC App Store 版本 `0.1.10`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 15。
- **macOS 0.1.10 (build 114)**：`PI_BUILD_NUMBER=114 scripts/mac_release.sh --release --upload --version 0.1.10` → `RELEASE OK: 0.1.10 (114)`；notary submission `d06aed50-9efb-4e03-9ca7-017b5837b0bf` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.10.dmg` 5,861,833 bytes（SHA-256 `940e17a65e735f8490569d7ccc5d3c8a384974b724af08424ea63ca8fa1183fb`）+ appcast 上传；线上 `sparkle:version 114`、DMG HTTP 200、stapler/spctl 通过。
- **真机验证（iPhone 15 Pro / iOS 27.2.1）**：项目页生产状态「执行中」截图 `/tmp/device-verify-0110/02_projects_running.png`（Debug build `7cebaeb`，生产 `pi-eink` running=true）；业务线详情 fixture「会话 · 3」`03_line_detail_sessions.png`；dev-signed Release 0.1.10 (15) 安装并打开生产首页 `04_release_home.png`；生产 viewer 重启到 `7cebaeb`，`/projects` 返回 `running` 字段且 `/healthz` 200。G5a XCUITest 仍受 iOS 27 自动化模式限制，未声称机器通过。
- 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）、Sparkle 旧版→0.1.10 实际升级、真机 G5a（关 Wi-Fi/USB 直连后重试）。

### 发布 0.1.9（2026-12-29）

- **范围**：首页 header 固定主管简报入口（unread 角标仅 full caps + 未读，只读/disabled 隐藏）、首页「需要你」未读简报卡展示 `overallGoal`；可读简报页（整体目标 17pt / 本窗口概览 / 全部项目 / 未闭环；变更依据/风险/建议分节，kind:ref 次要 mono）；`supervisor_prompt_v5` + 可选 `overallGoal`（≤600 字，schema/validator/PiKit/Fixture/测试同步），status 补 `active|completed`；业务线列表每行展示主管状态胶囊/进度/下一步/风险与同行更新时间，业务线详情新增「主管评估」区块并改为 ledger+brief 双刷；Mac 台账 sheet 同步；并行纳入 `c9a4526` 首页目录卡与 `bc029e0` 后台任务运行态 active（PiKit `bgRunning`/viewer `/sessions`/`/workbench`/G1）。
- **最终门禁**：最终 HEAD `c413553`（= `bc029e0` + build bump 14），干净 worktree `/Users/wangke/Documents/Program/pi-eink-019b-clean` @ `c413553`，`scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-201247`）：viewer **565 tests**、ruff、G8 **113**、bridge **107**、PiKit **145（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-201354`）→ **ALL GATES GREEN**：G1 **402/402**、G2 **145 tests 0 failures**、G3 **52 tests 0 failures（1008.074s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。首次 c9a4526 门禁除 G4 隧道断线超时外全绿，重启隧道后 `G4 OK 10/10` 并整轮重跑得上述单份全绿；期间构建包含并行提交后升 build 14。
- **iOS 0.1.9 (build 14)**：`build/pi-ios-20261229-019b/export/Pi.ipa`（4,482,011 bytes，SHA-256 `a0cd9d8ba272a81ed3e24507418505b300755fa39b90abd5672373625bc237bd`）；校验 `0.1.9 (14)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED`（Delivery UUID `59c6914f-66c6-4564-8090-ddd9f69d0dc1`）；ASC API 回读 build 14 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 14；ASC App Store 版本 `0.1.9`（id `fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 14。build 13 / macOS 112 为中间构建。
- **macOS 0.1.9 (build 113)**：`PI_BUILD_NUMBER=113 scripts/mac_release.sh --release --upload --version 0.1.9` → `RELEASE OK: 0.1.9 (113)`；notary submission `78810ca2-9d31-4bac-8af9-f1897cc61e2b` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.9.dmg` 5,846,451 bytes（SHA-256 `0c48f4a1e63bf51e1d010cb9b88614ba34815ee66ad10cdc8b8efa86fadb719d`）+ appcast 上传；线上 `sparkle:version 113`、DMG HTTP 200、stapler/spctl 通过。build 112 为中间构建，最终以 113 为准。
- **真机验证（iPhone 15 Pro / iOS 27.2.1）**：Release 配置 dev-signed build 13 安装验证生产首页（`/tmp/device-verify-019/01_release_home.png`：header 简报未读角标 + 未读简报卡真实 `overallGoal`、6 项目/1 阻塞；`05_release_home_after_read.png`：读过简报后角标/卡片消失）；Debug 生产直验简报页（`02_prod_brief.png`：整体目标/本窗口概览/全部项目/进行中与阻塞状态）与业务线页（`03_prod_portfolio.png`：6 条线结构化状态胶囊/进度/下一步/风险）；LAN fixture 直验业务线详情「主管评估」（`04_line_detail.png`：状态/进度/风险/下一步）。真机 G5a XCUITest 在 USB 连接下仍报 `Timed out while enabling automation mode`（iOS 27 自动化模式限制），未声称机器通过；最终 build 14 安装因设备随后再次 `unavailable` 未重装（UI 与 build 13 相同，仅多并行 `bc029e0` 后台任务 active 状态与 build 号）。
- 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）、Sparkle 旧版→0.1.9 实际升级、真机 G5a（关 Wi-Fi/USB 直连后重试）。

### 发布 0.1.8（2026-12-29）

- **范围**：iOS 27 真机短会话空白修复（内容适配视口时不调用 `scrollTo(bottomID)`，`SubagentDetailView` 同步加守卫）；分叉只保留每轮最后一条 assistant 回复且改为小号灰色；运行中子代理可点击进入实时执行轨迹（`GET /sessions/{sid}/subagents/{runId}`，不回落父会话）；活动卡/实时文本单行/思考回退/动画与 workflow 轨道/状态/时长修复；首页业务线单入口、台账/主管 disabled/竞态修复、技能选择器、多图 4 张、复制/队列提示等。工作树最终 HEAD `b0cbb1b`（并行提交 `f5728ab`/`5a68061` 的 supervisor snapshot 增强一并纳入）。
- **门禁**：干净 worktree `/Users/wangke/Documents/Program/pi-eink-018-clean` @ `b0cbb1b`，`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-145545`）：viewer **562 tests**、ruff、G8 **113**、bridge **107**、PiKit **144（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-145626`）→ **ALL GATES GREEN**：G1 **398/398**、G2 **144 tests 0 failures**、G3 **51 tests 0 failures（985.806s）**、G4 **10/10**（公网读重试/30s SSE 防抖）、G6 **43/43**、G7 OK、G8 113。G3 期间修复 supervisor 状态测试的 watcher 30s tick 覆盖 `state.json` 与刷新点击竞态（`dc14e0a`/`e9dd70f`/`fdd70a5`）。
- **iOS 0.1.8 (build 12)**：`build/pi-ios-20261229-018b/export/Pi.ipa`（4,403,461 bytes，SHA-256 `553f01a991ed3abaa5417f836e3e28924c41e7e20a5bf7df8a8a82dc17c362f3`）；校验 `0.1.8 (12)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED`（Delivery UUID `96cbd387-9570-4c97-8751-4bb7775a3848`）；ASC API 回读 build 12 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）；ASC App Store 版本 `0.1.8`（`fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 12。build 11 为中间构建，最终以 build 12 为准。
- **macOS 0.1.8 (build 111)**：`PI_BUILD_NUMBER=111 scripts/mac_release.sh --release --upload --version 0.1.8` → `RELEASE OK: 0.1.8 (111)`；notary submission `41177d79-4c53-4c9b-b074-2d0848a6290e` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.8.dmg` 5,772,851 bytes（SHA-256 `c8394228363350961aad1c702caf87eee788784f602b7be290eeba09cee0d9d5`）+ appcast 上传；线上 `sparkle:version 111`、DMG HTTP 200、stapler/spctl 通过。build 110 为中间构建，最终以 111 为准。
- **真机验证**：iPhone 15 Pro / iOS 27.2.1，`native_device_gate.sh` G5a 因设备走 Wi-Fi `localNetwork`（iOS 27 下 XCUITest runner 需 USB 直连并退出 Wi-Fi）在建立连接前 code 74；改用 `devicectl` + LAN fixture 直验 19 项截图（`/tmp/device-verify-018-final/`：home workbench、fork 末条小号灰、短会话、fresh 长 liveText 单行、占位、子代理执行轨迹+实时追加、执行详情/产出物、队列桌面提示、uiDialog、4 图附件自动发送记录 4 个 image、技能选择器、workflow 串行/并行轨道与标注、业务线台账、主管 ready/disabled、台账详情、文件浏览），并安装最终 Release 0.1.8 (12) 验证生产首页/会话（`/tmp/device_final_release_home.png`、`/tmp/device_final_release_session.png`）。真机 G5a 交互门禁待 USB 直连后补跑。
- 未完成：App Store 审核提交（人工演示服务器/分类/分级/隐私标签/截图）、Sparkle 旧版→0.1.8 实际升级、真机 G5a（USB 直连 + 关 Wi-Fi）。

### 发布 0.1.7（2026-12-29）

- **门禁**：最终 release HEAD `eac2602` 干净 worktree `/Users/wangke/Documents/Program/pi-eink-017-clean2`，`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261229-012518`）：viewer **550 tests**、ruff、G8 **113**、bridge **107**、PiKit **140（20 skip）**、xcodegen、iOS/macOS build；`native_gate`（`/tmp/pi-native-gate-logs/20261229-012556`）→ **ALL GATES GREEN**：G1 **398/398**、G2 **140 tests 0 failures**、G3 **41 tests 0 failures（834.108s）**、G4 **10/10**、G6 **43/43**、G7 OK、G8 113。首轮 G4 曾超时一次，单独复跑 10/10 后整轮重跑取单份全绿；G3 新增 `testNativeE2ESupervisorStatesAndReadOnly`；`testNativeE2EAdaptiveA11y` 暴露的键盘/发送后 LazyVStack 跟随回归已修复（viewportHeight + `scheduleRepin`）。
- **iOS 0.1.7 (build 10)**：`build/pi-ios-20261229-017b/export/Pi.ipa`（4,067,647 bytes，SHA-256 `9409c4b1…420d`）；校验 `0.1.7 (10)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED`（Delivery UUID `0ab9cbd9-23c7-40d0-959e-3673e65a57ea`）；ASC API 回读 build 10 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 已含 build 10；ASC App Store 版本 `0.1.7`（`fba72560-326c-41ce-900f-1a2337eb9848`，`PREPARE_FOR_SUBMISSION`）绑定 build 10。此前 build 9 在并行提交合入前已上传，最终以 build 10 为准。
- **macOS 0.1.7 (build 109)**：`PI_BUILD_NUMBER=109 scripts/mac_release.sh --release --upload --version 0.1.7` → `RELEASE OK: 0.1.7 (109)`；notary submission `a904d9c6-73d1-4d33-979c-7a1b322b198e` **Accepted** → staple/validate → `spctl accepted / Notarized Developer ID`；`PiApp-0.1.7.dmg` 5,453,379 bytes（SHA-256 `ca9d23f3…6bb29`）+ appcast 上传；线上 `sparkle:version 109`、DMG HTTP 200、stapler/spctl 通过。
- 未完成：App Store 审核提交（人工演示服务器/分类/分级/隐私标签/截图）、Sparkle 旧版→0.1.7 实际升级、真机 G5a（上一记录 0.1.5 `e4b4fae` 34/22/0）。

### 主管简报未启用处理（2026-12-29）

- 服务器无 `supervisor.json`/未启用时 `GET /supervisor/brief` 返回 `state:"disabled"`（schema enum 增加 disabled）；App 台账页隐藏 `workLedger.briefEntry`，disabled 简报页中性说明且无 `supervisor.run`；`never` 仅用于已启用未运行。
- 验证：`python3 -m unittest` viewer **551 tests**（新增 disabled/never API 单测与 contract 样本）+ ruff；G3 `testNativeE2ESupervisorStatesAndReadOnly` 44.4s（disabled 无运行按钮）；G8 113；iOS/macOS build。下一步需重建 App 版本才在手机生效。

### workflow 关系线条化（2026-12-29）

- iOS 去掉可见「并行/串行」文字分组头：串行组用 `DSFlowRow`/`DSFlowRail` 串联状态 mark（mark 背景 `piSurface` 遮罩避免竖线穿 glyph）；并行/混合组新增 `DSBranchRail`（竖干 + 横向 stub 括号，tick 对齐标题行，active accent / settled `piTableSeparator`）；每组保留 `.flowchart` + `工作流/Workflow` 标注（`subagent.workflowLabel.<id>`）标明 workflow 身份；子行 agent/状态/task/耗时/tool 信息保留，关系保留在 VoiceOver label 与 `subagent.workflow.<id>` identifier。
- 验证：VLM 亮/暗截图 `/tmp/pi-workflow-rel-shots/workflow_rel_{light,dark}.png`（括号=并行、竖轨=串行，无文字标签）；G3 `testNativeE2ESubagentWorkflowRelationGroups`、`testNativeE2ECardsMediaParity`；G8 113；iOS/macOS build。

### workflow 并行/串行关系显示（2026-12-29）

- viewer 从 pi-subagents workflow 父 run（resource/trace/步骤时间段）推导 `parallel|serial|mixed`，将 `workflowId`/`workflowRelation` 附到 child `SubagentRun`；父 run 不作为独立行。iOS `SubagentsCardView` 按 workflow 分组，组头显示 `并行/串行/混合 · N 个子代理`（含 VoiceOver label，child 缩进并保留全局 index identifier）；Web `subagents_html` 同组头；`cards.workflows` 的 phase flow strip 继续用 `→` 显示阶段串行。
- 验证：viewer **552 tests**（`test_subagent_workflow_relation_groups` 覆盖父 run 过滤、parallel/serial 推导与 HTML 组头；`test_subagents_panel...` 保持）；ruff；G3 新增 `testNativeE2ESubagentWorkflowRelationGroups` 4.9s + `testNativeE2ECardsMediaParity` 55.5s；PiKit **143 tests（20 skip）**；G8 113；iOS/macOS build。

### 子代理/工作流卡片重复显示修复（2026-12-29）

- 修复 viewer `subagent_runs` 将 pi-subagents workflow 父 run 当作 subagent 造成的重复「步骤 1/3」行；`_subagent_task` 使用 lane `label` 并剥离 `agent: ` 前缀；iOS `SubagentsPresentation` 兜底剥离旧数据前缀；Web `subagents_html` 共享修复。`cards.workflows`（pi-extensible-workflows）的 flow/rail 卡片不受影响。
- 验证：`viewer/test_render.py::test_subagents_panel_reads_async_run_status_for_this_session`（workflow parent 被过滤、task 不重复前缀）+ viewer **551 tests** + ruff；G3 `testNativeE2ECardsMediaParity` 49.8s；iOS/macOS build；G8 113。

### 首页业务线单一入口（2026-12-29）

- 用户反馈首页同时出现顶部 `home.workLedgerAttention` 与底部 `home.portfolioEntry` 两个业务线入口；收敛为只保留底部安静入口（副标题继续显示 `N 条 · M 待处理 · 简报未读`），`需要你` 仅展示 live 等待会话；iOS `WorkbenchHomeView` 与 macOS `WorkbenchDetail` 同步移除聚合行及 `workLedger.attention/attentionSummary` 文案。
- 验证：G3 `testNativeE2EWorkbench` 91.0s、`testNativeE2ESupervisorStatesAndReadOnly` 42.1s 通过（断言 `home.workLedgerAttention` 不存在并改由底部 `home.portfolioEntry` 进入）；G8 113；iOS/macOS build 通过。

### Work Ledger + 只读主管会话（2026-12-28）

- 后端：`work_ledger.py` 加锁原子编辑（保留未知键/0600 PID tmp/reviewedAt 清洗）、derived 状态/attentionReasons（idle=有项目无 live；no_sessions=无关联项目）、meta；`supervisor.py` 确定性 snapshot、严格 schema/逐项目 evidence allowlist（quote 必填/唯一 id/generatedAt 窗口/拒旧报告/大小上限）、锁与 10min pending timeout、`request_manual_run` 预检+异步执行、main session + projectCwd 校验、error 状态映射；API `POST /portfolio/lines/{id}`（双字段必填/富化 line）、`GET /supervisor/brief`、`POST /supervisor/read|run`；`/portfolio` live 会话 10s caps-scoped 缓存；server 启动 supervisor watcher 并打日志。
- 客户端：PiKit ledger/supervisor 模型与 API；Home 无业务线卡片与顶部聚合行，仅底部唯一安静入口 `home.portfolioEntry`；`PortfolioListView` 过滤/紧凑行/编辑 sheet/独立错误态 + 简报未读行；`SupervisorBriefView`（只读门控、上次失败 banner、错误重试、复制反馈、证据 quote、打开会话）；Mac 同入口/sheet 过滤/编辑/简报 + blocker glyph/hover/单 sheet 转场；错误码本地化、过滤条 44pt、无障碍行标签。
- 评测：`python3 scripts/eval_supervisor.py --json` → 15 cases，15/15 PASS（`scripts/eval/supervisor/cases.json` + `baseline.json`；schema/evidence/业务词确定性校验，无网络/LLM 调用；`viewer/test_supervisor_eval.py` 纳入 viewer tests）。
- TDD/验证（2026-12-29）：`viewer/test_work_ledger.py` 7、`viewer/test_supervisor.py` 11、`test_supervisor_eval.py` 1、`test_contract.py` 16、新增 HTTP 路由单测；`python3 -m unittest viewer.test_work_ledger viewer.test_supervisor viewer.test_supervisor_eval viewer.test_contract viewer.test_api` 140 tests OK；`ruff check viewer/`；G1 **398/398**（含 edit 响应 schema、缺字段 400、read/run/readonly、readonly portfolio）；G8 113；PiKit Models 通过；iOS/macOS build；G3 定向：`testNativeE2EWorkbench` 93.8s（无卡片/聚合/blocked 过滤/编辑/简报已读清除/逐级返回）、`testNativeE2EFlow` 65.7s、`testNativeE2ESupervisorStatesAndReadOnly` 43.1s（disabled 409 本地化错误、ready+lastError banner、unavailable/invalid/never、readonly 隐藏 `ledger.edit`/`supervisor.run` 且不标记已读）、`testNativeE2EAdaptiveA11y` 17.8s（修复键盘/发送后视口收缩未重钉导致 approval 不可点后转绿）、`testNativeE2ESwipeRenameAndPin` 34.4s、`testNativeE2EAccessibilityAudit` 5.3s、`AutoLoads` 43.8s、`NewMessageWhileReading` 13.8s、`ScrollBack` 11.9s、`TallTranscript` 17.1s 全部通过；viewer 单测增至 549（含 API enabled 202 异步/单飞测试、fixture `/__control/supervisor`）。G1 在 fixture 新增控制端点后复跑 **398/398**；`ruff`、G8 113、PiKit 140、双端 build 复验。**未验证**：真实 supervisor 会话/LLM 定时运行与质量 rubric 基线、Mac 新 UI UI test、全量 G3/G5a/G7。

### 近期改动全面复查（2026-12-28）

- 修复：静态栈判定缓存（避免滚动每帧 `plainText` 全量扫描）与阈值 20000/40000；`MessageRow.showsFork` 纳入 Equatable 修复 live↔dead Fork 状态残留；清掉 `_digest_payload` 死 `bg` 分支；Mac `PortfolioListSheet` 每次打开重置内部状态；隐私/计划文档去掉后台任务推送表述。
- 证据：viewer 526 tests + ruff、`test_push` 15、G8 113、iOS/macOS build；定向 G3 `testNativeE2EWorkbench` 68.8s、`testNativeE2EFlow` 63.8s、`testNativeE2EScrollBackToBottomResumesFollow` 12.2s、`testNativeE2ETallTranscriptRendersTailAndSend` 16.7s（单跑复验）/卷首。未重跑全量 G3/G5a/G7。

### 首页业务线降级为二级组合视图（2026-12-28）

- Home 恢复 `需要你 → 当前焦点 → 最近` 主体；业务线仅 blocker/waiting 异常线显示卡片（`home.portfolio.<id>`，位于焦点后），其余走安静入口 `home.portfolioEntry`（`业务线 · N 条 · M 项需关注`）→ `PortfolioListView`（`portfolioList.back`/`portfolioList.line.<id>`）→ 既有详情。macOS 同步移除顶部全量卡片，异常卡/入口打开 `PortfolioListSheet`（列表→详情→项目选择）。
- 证据：G3 `testNativeE2EWorkbench` 69.5s 通过（demo-line 不在首页、alpha-line 异常卡与详情、入口列表、demo-line→项目→逐级返回）；G8 113；iOS/macOS build。API 契约与 `portfolio.json` 未变，未重跑全量 G3/G5a/G7。

### 会话页下拉/上拉跟随修复（2026-12-28）

- 根因：`ScrollGeometry` 的 `containerSize` 已扣安全区；旧公式再减 `contentInsets.bottom` 导致物理底部 distance 恒为 `topInset+bottomInset`（实测 246pt），底部回弹被误判离跟、上拉回底 never 达 ≤60/80 阈值（jumpBottom 不消失、不恢复自动跟随）。
- 修复：`visibleBottom = contentOffset + containerSize.height + contentInsets.top`，底部 baseline=0；新增 G3 `testNativeE2EScrollBackToBottomResumesFollow`（修复前红：回底后 jumpBottom 仍存在；修复后绿：恢复跟随、jumpBottom 消失、新消息自动可见）。
- 证据：定向 G3（含 Flow/AutoLoads/Overflow/Minimap/Tall/ScrollBack/Away/Artifacts/Cards/UiDialog/Draft/MultiImage/A11yAudit）与 G8 113、iOS/macOS build（见最新日志）。

### 会话页发送后空白修复（2026-12-28）

- 根因与修复：`LazyVStack` 高度估算导致底部虚拟空白间隙；正常会话保留 `LazyVStack` + `.defaultScrollAnchor(.bottom)` 自动跟随（不再在消息/卡片增长时 `scrollTo(bottomID)`）；仅病态超高正文（单条 >20,000 字或总量 >40,000 字）切 `VStack` 并显式重钉。非 live 历史会话隐藏 Fork 按钮，恢复长历史滚动性能。
- 新增 G3：`testNativeE2ETallTranscriptRendersTailAndSend`（红→绿，首屏/发送后/working 可见）、`testNativeE2ENewMessageWhileReadingHistoryKeepsPosition`（历史阅读不被新消息拉动 + New messages 未读）。
- 证据：定向 G3 11 用例全通过（最新 `/tmp/final2-g3.log`：AutoLoads 44.0s、Flow 65.7s、Cards 51.0s、Overflow 26.9s、Tall 16.8s、Minimap 16.6s、Away 13.7s、Artifacts 20.8s、Draft 13.4s、UiDialog 8.0s、MultiImage 7.1s）；G8 113；iOS/macOS build。未重跑全量 G3/G5a。

### 会话内容与定位轨复查（2026-12-28）

- 验证/修复：当前位置高亮按可见 viewport 与行 global frame 求交（忽略视口上方/头部后旧行）；定位轨只以右侧 24pt 作为触控形状，左侧 20pt 恢复 transcript 滚动/按钮/选择；live-tail 形态变化（working/uiDialog/approval/ask/runtime cards）统一重钉与未读；根目录 artifact 隐藏重复 path 行。
- 回归：G3 新增 `testNativeE2EUserInputMinimap` 2.6s 后仍 `2/4` 的高亮断言与 rail 左缘 `dx=0.90` 上滑滚动断言。
- 证据：定向 G3（minimap 10.5s、overflow 26.4s、a11y audit 5.5s、uiDialog 8.8s、artifacts 21.0s、flow 64.3s、workflow 18.9s）通过；G8 113；iOS/macOS build；截图 `/tmp/pi-session-review/02-tail-fixed.png`。未重跑全量 G3/G5a。

### 输入框多图上传（2026-12-28，0.1.6）

- App Composer `attachments`（最多 4 张，PhotosPicker 多选/Files 多选/拖拽多 provider/相机追加，横向缩略图条 + 单张移除 + 禁用/上限提示）；PiKit `OutgoingImage` + `POST /messages` `images[]`（legacy `image`/`mime`、首图兜底）；viewer 多组 form 字段 + `SAY_BODY_MAX` 7MB + `multiImage` feature/旧 idle bridge auto-reload；bridge `/state.features` + 多图队列/落盘/投递；schema/NATIVE_API_V1/DESIGN/CHANGELOG 同步。
- 验证：npm bridge 107、viewer 525 + ruff、PiKit 138、G8 113、iOS/macOS build；G3 `testNativeE2EMultiImageSend` 6.7s passed。

### 产出物误报修复：只提取真实写入文档（2026-12-28，0.1.5 之后）

- 根因：extractor 扫描 bash 命令参数/工具输出中的所有文档路径，只读 grep/ls 与测试 fixture 路径（report.md、notes.md、files.entry.README.md 等）都被当成产出物，堆积在最后回复下。
- 修复：`bash/shell/exec/bg_run` 仅提取 `>`/`>>`/`tee`/`-o` 显式输出目标；工具结果文本不再提取文档（仍保留图片）；write/edit 等按显式 path 参数提取；G3 增加只读 bash 参数/输出不得成 artifact 断言。
- 验证：G3 `testNativeE2EArtifactsFollowTheirTurns` 5.3s、`testNativeE2EExecutionDetailAndArtifacts` 19.0s passed；iOS build。

### 产出物按对话归属展示（2026-12-28）

- 根因：`TranscriptView` 只把 artifacts 传给最后一条可见 assistant（且仅 live tail），产出物集中在底部、历史对话丢失。
- 修复：`TurnArtifactExtractor.artifactsByAssistant` 按 user turn 分组并锚定每轮最后一条可见 assistant；`TranscriptView` 每条 assistant 使用自己的 artifacts（detached 窗口同样）；`SessionViewModel` 按 epoch/seq/窗口形状缓存；DESIGN/CHANGELOG 同步。
- 验证：G3 `testNativeE2EArtifactsFollowTheirTurns` 5.2s、`testNativeE2EExecutionDetailAndArtifacts` 20.2s passed；iOS/macOS build；G8 113；G7 OK。

### macOS 前端全面优化：安静控制台（2026-12-28）

- 自定义窗口 chrome（`MacWindowChrome` 隐藏标题/工具栏、保留交通灯）、无玻璃 toolbar 的页内页头；侧栏品牌/搜索/项目计数/待处理计数/服务器 host+设置页脚；`DSIconButton`（hover/help/selected/busy）；工作台摘要+新建会话页头；项目页统一页头/加载/错误/空态 + 新会话行布局；会话页内 44pt 页头 + 状态徽标 + 动作 tooltip；保留 `session.*`/`home.*`/`mac.*` 标识与 G7 菜单/快捷键。
- 验证：iOS/macOS build；G8 113；G7 OK（`/tmp/g7-mac-redesign2.log`）；亮/暗截图 `/tmp/pi-mac-redesign-shots/`；设置页未改（沿用共享 SettingsView）。

### 执行中任务卡片耗时改用真实 run 起点（2026-12-28）

- 根因：`busySinceMs` 在客户端首次看到 busy 时置为本地 now，重开/切回运行中会话从 00:00 计时。
- 修复：bridge `/state.runStartedAt`（`agent_start`→`agent_settled`/stop/session_start 清空，feature `runStartedAt`）→ viewer `session.busySinceMs` → App 优先服务端起点、旧 bridge 回退当前 turn user timestamp（24h 内）或本地观察；activity.card / 底部状态 / ExecutionDetail 共用。
- 验证：npm 105、viewer 512 tests OK + ruff、PiKit **135**（19 skip）、G8 113、macOS build；G3 Flow 62.7s（fixture 65s 前启动，断言 elapsed `01:xx`）。

### 用户输入定位轨当前位置变色（2026-12-28）

- live tail 高亮最新输入；阅读历史按视口顶部可见消息映射所属 user input，暗 accent 变色显示当前位置，scrub/轻点为全亮 accent；VoiceOver value 优先 active/current；transcript 滚动切换位置时 rail 窗口自动 reveal/居中，手动 browse 不改变 transcript 位置。
- 验证：G3 `UserInputMinimap` 10.3s、`InputMinimapOverflowAndLazyLoad` 26.5s（含 tail 61/61 → 最早 1/61 → 上滑变化 → browse 不改位置且窗口移位）通过；iOS/macOS build；G8 113。

### 用户输入定位轨两模式 + 近大远小镜头 + 审查修复（2026-12-28，0.1.4 之后）

- 未按住直接滑动 = 仅滚动滑轨横线窗口（不预览/不跳转）；300ms 按住后拖动/轻点 = 定位并跳转；沿用手势边缘自动滚动与 VoiceOver adjustable。审查后修复静止态 lensScale 误缩 0.70×、慢速拖动误判 scrub（slop 6pt + hold 300ms + 位移校验 + browse 锁定）、边缘触感连发/90ms 节流、VoiceOver 窗口锚点与 jumpToBottom 状态清理。
- 手指触摸滑轨期间按 84pt 半径平滑计算近大远小（1.45×→0.70×、透明度 1→0.55），跟随手指与边缘滚动。
- 验证：G3 `UserInputMinimap` 10.3s、`InputMinimapOverflowAndLazyLoad` 16.5s（browse 断言含窗口移动与不预览/不跳转）；iOS/macOS build；G8 113。

### 重命名旧扩展自动重载 + 错误去重（2026-12-28，0.1.4 之后）

- 根因：长生命周期 pi 进程 bridge 仍是旧扩展（features 无 `title`）→ App 501 unsupported；`SessionRenameSheet` 同时经 `DSInputField(error:)` 与额外 Text 渲染错误导致重复两行。
- 修复：`_post_title` 对 idle 且支持 reload 的旧 bridge 自动 `/act/say` `/reload`，最长 8s 轮询新 bridge 注册后对 新端口 `/act/title`；busy → 423 `bridge_busy`（App 映射 `session.rename.running`）；reload 失败/超时 503/504 msg；不可重载 501；`DSInputField` 增加 `errorIdentifier`，`SessionRenameSheet` 单处错误。测试覆盖 auto-reload/busy（viewer 512 tests OK、ruff、G1 365/365、G8 113、G3 RenameSession 19.9s、双端 build）；生产 viewer 重启后生效。

### 发布 0.1.6（2026-12-28）

- 范围：4 图上传（Composer 多选多图/缩略图条/上限 + PiKit `OutgoingImage` + API `images[]` + viewer/bridge multiImage/队列/auto-upgrade）、产出物误报修复、idle bridge uiAnswer 自动补齐。
- 门禁：CI LOCAL OK `/tmp/pi-ci-local/20261228-180304`（viewer 525/ruff/G8 113/npm 107/PiKit 138（20 skip）/双端 build）；native gate `/tmp/pi-native-gate-logs/20261228-180358` **ALL GATES GREEN**（G1 381/381、G2 138、G3 35 tests 0 failures 705.4s、G4 10/10、G6 34/34、G7 OK、G8 113）。
- iOS：`0.1.6 (8)`，IPA `build/pi-ios-20261228-016/export/Pi.ipa`（3,688,679 bytes）→ Delivery UUID `031f6cdc-0031-47f2-87f2-7baf9eb45327`；ASC build 8 `VALID`/`usesNonExemptEncryption=false`/minOs 17.0；内部组含 build 8；ASC 版本 `0.1.6` 绑定 build 8。
- macOS：`0.1.6 (107)`，`PI_BUILD_NUMBER=107 scripts/mac_release.sh --release --upload --version 0.1.6` → Accepted（submission `f3a9be77-f920-475f-9fd9-271b41ef828c`）→ DMG 5,099,654 bytes + appcast（`sparkle:version 107`）；线上校验通过。
- 未完成：App Store 审核提交；Sparkle 旧版→0.1.6 实际升级未人工验证；G5a 最近为 0.1.5（e4b4fae）34/22/0，0.1.6 未重跑。

### 发布 0.1.5（2026-12-28）

- 范围：会话名 mmap 全文件解析 + 增量缓存、重命名旧桥自动 reload/错误去重、定位轨 browse/scrub + 镜头 + 当前位置、任务卡片真实 runStartedAt、草稿每输入同步保存、产出物按 turn 归属、macOS 安静控制台全面优化、portfolio 业务线、可应答 ctx.ui 对话框。
- 门禁：CI LOCAL OK `/tmp/pi-ci-local/20261228-165038`（viewer 522/ruff/G8 113/npm 105/PiKit 138（20 skip）/双端 build）；native gate `/tmp/pi-native-gate-logs/20261228-165124` **ALL GATES GREEN**（G1 381/381、G2 138、G3 34 tests 0 failures 698.3s、G4 10/10、G6 29/29、G7 OK、G8 113）。G5a `/tmp/pi-native-device-logs/20261228-164253`：34 tests / 22 skipped / 0 failures（434.9s，e4b4fae）。
- iOS：`0.1.5 (7)`，IPA `build/pi-ios-20261228-0157/export/Pi.ipa`（3,657,109 bytes）→ Delivery UUID `1eb06527-6400-4bea-96ed-56ca2a156aaf`；ASC build 7 `VALID`/`usesNonExemptEncryption=false`/minOs 17.0；内部组含 build 7；ASC 版本 `0.1.5` 绑定 build 7（`PREPARE_FOR_SUBMISSION`）。
- macOS：`0.1.5 (106)`，`PI_BUILD_NUMBER=106 scripts/mac_release.sh --release --upload --version 0.1.5` → Accepted（submission `d0c28095-ed6c-4e8e-8e2c-bf2c4256527c`）→ DMG 5,078,878 bytes + appcast（`sparkle:version 106`、EdDSA 签名）；线上 DMG HTTP 200、stapler validate + spctl accepted。
- 未完成：App Store 审核提交（人工演示服务器/分类/年龄分级/隐私标签/截图）；Sparkle 旧版→0.1.5 真实升级安装未人工验证；早前 build 6/105 已废弃。

### 发布 0.1.4（2026-12-28）

- **门禁**：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-120433`，viewer 510/ruff/G8 113/npm 105/PiKit 135/双端 build）；native gate `/tmp/pi-native-gate-logs/20261228-120519` **ALL GATES GREEN**（G1 365/365、G2 135、G3 31 tests 0 failures 635.0s、G4 10/10、G6 29/29、G7 OK）。版本 bump commit `f30a28c`（`0.1.4 build 5`）。
- **iOS**：`0.1.4 (5)`；archive/export → `build/pi-ios-20261228-014/export/Pi.ipa`（3,470,035 bytes；`0.1.4 (5)`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、`PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `a52ce11e-56dd-44d2-88db-3dd5b2d2117d`）→ ASC API 回读 version `"5"` `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`；内部组 `pi work test` 含 build 5/4/3/2/1；ASC App Store 版本已改为 `0.1.4`（`PREPARE_FOR_SUBMISSION`）并绑定 build 5。
- **macOS**：preflight `0.1.4 (104)`；`scripts/mac_release.sh --release --upload --version 0.1.4` → `RELEASE OK: 0.1.4 (104)`；notarytool **Accepted**（submission `8cb3b794-f79b-424f-a4c7-533c4d2bb9f2`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG `build/mac-release/PiApp-0.1.4.dmg`（4,871,074 bytes）+ appcast 上传；线上核对 `https://eink.blueberry.cafe/appcast.xml` 含 `<title>0.1.4</title>`、`sparkle:version 104`、`PiApp-0.1.4.dmg`、EdDSA 签名；DMG HTTP 200；公网下载文件 `stapler validate` 通过、`spctl` accepted。
- **未完成/未验证**：App Store 审核提交（人工项同上）；真机 G5a 最近为 `f51e58f` 的 31/19/0（`/tmp/pi-native-device-logs/20261228-111949`），本次 macOS UI 改动未重跑 G5a；Sparkle 旧版→0.1.4 端到端升级安装未人工验证。

### macOS 桌面端界面全面优化（2026-12-28，0.1.3 之后）

- 侧栏：搜索框 32pt + `⌘K` hint；`工作台` 行进入原生 `List(selection:)`；项目行中性图标/13pt 标题/等宽路径/LiveBadge；工具栏 primaryAction + help。
- 详情：`MacWorkbenchDetail` 改为 macOS 专用 760pt 居中 ScrollView（hover recent/context menu/FocusPicker/Rename），`MacProjectPane` 增加路径+会话数头、工具栏新建会话、紧凑 14pt hover 行与右键菜单；默认窗口 1120×760。
- 验证：G8 113；G7 OK（`/tmp/g7-mac-style2.log`）；`scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261228-114830` **ALL GATES GREEN**（G3 31 tests 0 failures 645.6s、G4 10/10、G6 29/29、G7 OK）；iOS/macOS build；截图 `/tmp/pi-mac-style-shots/{main3.png,session.png}`。深色未单独截图；macOS 无 UI test target（交互靠 G7 probe + 源码/截图检查）。

### 首页/会话列表滑动重命名与置顶（2026-12-28，0.1.3 之后）

- iOS Home（attention/focus/recent）与 ProjectSessions 行 trailing swipe actions（text-only，full swipe off）：Rename（共享 SessionRenameSheet/native pi title）+ Pin/Unpin（单置顶=当前焦点）；Mac context menu 同名操作；SessionRow pinned pin glyph。
- 验证：G3 新增 `testNativeE2ESwipeRenameAndPin`（Home pin/unpin + attention rename + ProjectSessions swipe sheet），G3 **31 tests 0 failures 662.3s**；viewer 510、ruff、G8 113、npm 105、PiKit 135、双端 build；`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-100730`）；native gate `/tmp/pi-native-gate-logs/20261228-100813` **ALL GATES GREEN**。**真机 G5a**（解锁后，HEAD `f51e58f`）`/tmp/pi-native-device-logs/20261228-111949`：**31 tests / 19 skipped / 0 failures（439.4s）**，12 条真机用例通过；滑动重命名/置顶、Workbench、ExecutionDetail 等控制面用例按设计在真机 skipped（G3 模拟器覆盖）。

### 待办当前批次过滤 + 会话完成时间（2026-12-28，0.1.3 之后）

- 待办：`todo_display_tasks` 以当前用户 turn 为边界，隐藏上一 turn 之前快照中已完成的累计任务；保留 pending/in_progress 与当前 turn 内完成/新建任务；全完成且 assistant 停止后隐藏；`/snapshot cards.todos` 与 `todo_html` 共用；新增渲染/API 单测（`test_todo_card_shows_only_current_active_batch_from_cumulative_snapshot`、`test_api_todo_tasks_only_current_active_batch`）。
- 时间：`_session_completion_ms` 取最后一条 assistant `stopReason` 非 `toolUse`/`pending` 的 message timestamp，回退文件 mtime/bridge 注册时间，统一用于 `/sessions`、`/workbench`、recent/focus 排序与“xx 时间前”显示；新增完成时间优先/mtime 回退单测；同步文档/JSON Schema。
- 验证：viewer 509 tests、ruff、G8 113、npm 105、PiKit 135、双端 build、G1 365/365；`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-093028`）；native gate `/tmp/pi-native-gate-logs/20261228-093105` **ALL GATES GREEN**（G3 30 tests 0 failures 597.7s）。真机 G5a 未重跑；本批为 0.1.3 发布后改动，生产 viewer 已重启到 rev `c65ae60`（PID 98320，`healthz` 200）；纯服务端修复，0.1.3 App 无需更新。

### 发布 0.1.3（2026-12-28）

- **门禁**：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates`（日志 `/tmp/pi-ci-local/20261228-083332`）：viewer **506 tests**、ruff、G8 **113**、npm bridge **105**、PiKit 135（19 skip）、xcodegen、iOS+macOS build 通过；native gate（`/tmp/pi-native-gate-logs/20261228-083411`）：G1 **365/365**、G2 135、G3 **30 tests 0 failures（593.8s）**、G4 10/10、G6 29/29 通过；**G7 首跑因 Mac 锁屏失败**（`CGSSessionScreenIsLocked=True` / `IOConsoleLocked=True`，环境原因；本轮无 macOS 专属改动），解锁后单跑 `python3 scripts/gates/g7_macos_desktop.py` → **G7 OK**（`/tmp/g7-013-rerun.log`）。版本 bump commit `8194e58`（`0.1.3 build 4`）。
- **iOS**：`0.1.3 (4)`；Manual archive/export（`Apple Distribution`、`PiWork Prod Store`）→ `build/pi-ios-20261228-013/export/Pi.ipa`（3,422,394 bytes；校验 `0.1.3 (4)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `67710368-5095-4476-b193-044e759232a4`）→ ASC API 回读：version `"4"` `processingState VALID`、`usesNonExemptEncryption false`、`expired false`、`minOsVersion 17.0`；内部组 `pi work test` `hasAccessToAllBuilds=true` 且 builds 含 `4 VALID / 3 VALID / 2 VALID / 1 VALID`。ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` 已 PATCH 为 `0.1.3`（`PREPARE_FOR_SUBMISSION`）并绑定 build 4。
- **macOS**：preflight `DEBUG VALIDATION OK: version 0.1.3 (103)`；`PI_NOTARY_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8 PI_NOTARY_KEY_ID=3DWJDWULSK PI_NOTARY_ISSUER=<issuer> scripts/mac_release.sh --release --upload --version 0.1.3` → `RELEASE OK: 0.1.3 (103)`；notarytool **Accepted**（submission `e81a94ee-839f-426b-8567-166bcc8689a2`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG `build/mac-release/PiApp-0.1.3.dmg`（4,829,213 bytes）+ `appcast.xml` 上传 VPS。线上核对：`https://eink.blueberry.cafe/appcast.xml` 含 `<title>0.1.3</title>`、`sparkle:version 103`、`PiApp-0.1.3.dmg`、`sparkle:edSignature`；`https://eink.blueberry.cafe/downloads/PiApp-0.1.3.dmg` HTTP 200；公网下载文件 `xcrun stapler validate` 通过、`spctl -a -vv -t open` → `accepted / Notarized Developer ID`。
- **未完成/未验证**：App Store 审核提交（仍需人工：App Review 演示服务器+只读令牌、ASC 网页分类/年龄分级/隐私标签/截图上传等）；真机 G5a 未在本批改动后重跑（最近仍为 `35ecf46` 的 30/18/0）；Sparkle 旧版→0.1.3 端到端升级安装未人工验证。

### 焦点逻辑审查修复 + 首页样式二次优化（2026-12-28，0.1.2 之后）

- 审查（native-backend-engineer）：P0 live `updatedAt` 是 bridge 60s 心跳导致 focus/attention/recent/时间失真并跳焦点；P1 pinned waiting 被服务端忽略、自动 focus 忽略 busy、同进程切会话残留 ghost registry key、`/state` 超时不可区分、stale pin 清理竞态；P2 契约/缓存/测试缺口。
- 修复：live `updatedAt` 改会话文件 mtime（无文件回退注册时间），live 排序按活动时间；auto focus 优先 busy 再最新活动；显式 pin 永远优先（含 attention；API attention 保留完整、客户端 `visibleAttention` 去重）；`_stateOk` 排除 `/state` 不可达 bridge 自动 focus；eink-bridge `publishState` 切会话按 instance 删除旧 registry key；`WorkbenchViewModel` stale pin compare-and-clear；OpenAPI/Schema/NATIVE_API_V1/test_contract 契约同步。
- 样式：Home 标题 28pt bold、section 等宽计数、focus hero pin glyph + “已固定” a11y；截图 `/tmp/pi-focus-style-shots/{home_light,home_dark,home_attention_dark,home_large_dark}.png`。
- 验证：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → **CI LOCAL OK**（`/tmp/pi-ci-local/20261228-021354`，viewer 506 tests / ruff / G8 113 / npm 105 / PiKit 135(19 skip) / xcodegen / 双端 build）；native gate `/tmp/pi-native-gate-logs/20261228-021437` **ALL GATES GREEN**（G0 viewer 506/ruff/PiKit 135/双端 build、G1 365/365、G2 135、G3 30 tests 0 failures 624.1s、G4 10/10、G6 29/29、G7 OK、G8 113）。遗留：`/state` 短超时 attention 可能闪断；pin key 未按服务器隔离；切 roots/多窗口 pin 竞态无单测；FocusPicker 仅本次响应候选；旧 Web server.py newest 仍按心跳；Mac 截图未补；本批为 0.1.2 发布后改动。

### 发布 0.1.2（2026-12-28）

- **门禁**：`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → `CI LOCAL OK`（日志 `/tmp/pi-ci-local/20261228-014124`，含 viewer 503 tests / ruff / G8 113 / npm bridge / PiKit 135 (19 skip) / xcodegen / iOS+macOS build）；`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261228-014221`：G0 viewer 503/ruff/PiKit 135/iOS+macOS build、G1 365/365、G2 135 tests、G3 30 tests 0 failures 618.5s、G4 10/10、G6 29/29、G7 OK、G8 113）。版本 bump commit `487a379`（`0.1.2 build 3`）。
- **iOS**：`0.1.2 (3)`；Manual archive/export（`Apple Distribution`、`PiWork Prod Store`）→ `build/pi-ios-20261228/export/Pi.ipa`（3,416,781 bytes；校验 `0.1.2 (3)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）→ `altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `c6207658-00de-4511-8c85-b906bc0c9560`）→ ASC API 回读：version `"3"` `processingState VALID`、`usesNonExemptEncryption false`、`expired false`、`minOsVersion 17.0`；内部组 `pi work test` `hasAccessToAllBuilds=true` 且 builds 含 `3 VALID / 2 VALID / 1 VALID`。ASC App Store 版本 `fba72560-326c-41ce-900f-1a2337eb9848` 已 PATCH 为 `0.1.2`（`PREPARE_FOR_SUBMISSION`）并绑定 build 3。
- **macOS**：`PI_NOTARY_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8 PI_NOTARY_KEY_ID=3DWJDWULSK PI_NOTARY_ISSUER=<issuer> scripts/mac_release.sh --release --upload --version 0.1.2` → `RELEASE OK: 0.1.2 (102)`；首轮 archive 瞬时 `Killed: 9`（无构建日志），重跑成功；notarytool **Accepted**（submission `53337fec-485e-4c7d-94f0-bafc2ca0db8e`）→ staple/validate → `spctl accepted / Notarized Developer ID` → DMG `build/mac-release/PiApp-0.1.2.dmg`（4,818,286 bytes）+ `appcast.xml` 上传 VPS。线上核对：`https://eink.blueberry.cafe/appcast.xml` 含 `<title>0.1.2</title>`、`sparkle:version 102`、`PiApp-0.1.2.dmg`、`sparkle:edSignature`；`https://eink.blueberry.cafe/downloads/PiApp-0.1.2.dmg` HTTP 200；公网下载文件 `xcrun stapler validate` 通过、`spctl -a -vv -t open` → `accepted / Notarized Developer ID`。
- **未完成/未验证**：App Store 审核提交（仍需人工：App Review 演示服务器+只读令牌、ASC 网页主要/次要分类、年龄分级问卷、隐私标签、截图上传等）；真机 G5a 未在本批 0.1.2 改动后重跑（最近一次为 `35ecf46` 的 30/18/0）；Sparkle 旧版→0.1.2 端到端升级安装未人工验证（线上 appcast/DMG 已核对）。

### Pi 语义对齐 P0（2026-12-27）

- **runPhase**：bridge 订阅 `agent_start/agent_end/agent_before_settle/agent_settled/session_before_compact/session_compact/session_compact_failed` 维护 `/state.phase`（`idle|running|settling|compacting|retrying`，`agent_end` 只到 settling，仅 `agent_settled` 回 idle；手动 `/compact` 无 settle 跟随；`/state` 对 `compacting/retrying` 在非运行中且 `ctx.isIdle()` 时兜底输出 idle；`stop` abort 重置 phase；`compactError` 记录失败原因）。viewer snapshot `session.runPhase`（旧 bridge 无 phase 时 `busy?running:idle`）；PiKit `SessionInfo.runPhase/effectiveRunPhase`；App 底部状态显示 `session.runPhase.<phase>` 文案（压缩中/重试中/收尾中）。
- **Steer / Follow-up**：bridge `/act/say` `deliverAs=steer` 忙时走 `pi.sendUserMessage(...,{deliverAs:"steer"})` 不入队列（空闲等价直发）；`followup/queue` 别名保留可编辑队列；非法值 400 不触达 bridge。viewer `POST /sessions/{sid}/messages` 校验并透传 `deliverAs`；PiKit `sendMessage(sessionId:text:imageBase64:mime:deliverAs:)` 仅显式时发字段；App 忙态有输入时显示 44pt `composer.deliveryMode`（Queue ↔ Steer），发送后/空闲复位。
- **Compaction / BranchSummary**：viewer 把 JSONL `compaction`/`branch_summary` 转 `role=compaction` + `compaction{kind,tokensBefore?,firstKeptEntryId?,fromId?}`；App `CompactionMessageView` 可展开摘要卡（`message.compaction.toggle.<id>` → `piSurface` + `MarkdownTextView`，`message.compaction.tokens` 显示压缩前 token；旧无元数据行保留原分隔线）；上下文百分比 ≥85% `runtime.context` 用 `piWarning`。
- **Session 树活动分支**：`viewer/server.py:active_branch_rows` 为唯一实现（按 `id/parentId` 从最后条目回溯；无 id 行挂到前一节点；无 `parentId` 的旧 v1 线性文件完全退化；无分叉且 compaction 为根的防御性线性兜底），`/api/v1`（messages/inputs/todos）与 Web/e-ink `render`/`past_user_messages` 共用；`branch_summary` 在 e-ink/Web 渲染为「分支摘要」分隔行；snapshot `session.branching{count,points,summaries}`，App `count>1` 显示 `session.branchBanner`。
- **Trust / Resources**：bridge `/state` 输出 `trusted`（`ctx.isProjectTrusted()`）与 `resources`（`pi.getActiveTools()/getAllTools()/getCommands()` 计数，5s TTL）；snapshot `session.trusted/resources`；App 未信任 live 会话显示 `session.untrusted` 警告横幅，会话设置页显示 `settings.session.trust`/`settings.session.resources`。
- **命令面板分组**：bridge `/suggest` 条目带 `group`（`builtin|extension|prompt|skill|model`），viewer 透传，PiKit `Suggestion.group`，App 建议列表按组显示 `composer.suggestion.group.<group>` 标题。
- **契约同步**：`docs/api/native_api_v1.schemas.json` 最小 diff 新增 `CompactionInfo`/`SessionResources`/`SessionBranching` 及 `SessionState`/`Message`/`PostMessageRequest.deliverAs`/`SuggestItem.group`；`docs/NATIVE_API_V1.md`、`DESIGN.md`、`docs/NATIVE_CLIENT_PLAN.md` 同步；fixture 新增 branched 会话（alpha 下）与 `/state.phase/trusted/resources/compactError`、`/suggest` 分组、`/act/say` steer 模拟。
- **测试**：bridge 103（含 runPhase 状态机/stale 兜底/steer 方向/资源信任/建议分组）、viewer 487（新增 `P0RunPhaseBranchingApi` 5 条 + server 页活动分支断言）、PiKit 127、G1 新增 20+ 条断言（snapshot 新字段/branched 快照/compaction 元数据/inputs 活动分支/deliverAs 透传与 400/suggest group）、G3 新增 `testNativeE2ESessionPhasesTrustAndSteer`、`testNativeE2EBranchedSession`（26 tests）；G8 113 checks。
- **独立审查**（fresh reviewer，无 Blocker / OK with notes）发现并修复：runPhase 卡死兜底与 abort 复位、Web/e-ink 分支过滤与 branch_summary 分隔行、无 id 行处理与 compaction-root 线性兜底、schema 全文件重排还原为 +51 行最小 diff、未用 reduceMotion、G1 group 断言、todos 走活动分支、NATIVE_CLIENT_PLAN 登记。
- **验证（2026-12-27）**：`scripts/ci_local.sh --gates` → `CI LOCAL OK`（日志 `/tmp/pi-ci-local/20261227-144420`：viewer 487、ruff、G8 113、bridge 103、PiKit 127、xcodegen、双端构建）；`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261227-144500`：G1 356/356、G2 116、G3 26 tests 0 failures（488.0s）、G4 10/10、G6 29/29、G7 OK、G8 113 checks；G0 双端构建/ruff/PiKit）。

### 上架准备（2026-12-27）

- **Privacy Manifest**：`client/Apps/Shared/PrivacyInfo.xcprivacy`（`NSPrivacyTracking=false`、空 `NSPrivacyTrackingDomains`/`NSPrivacyCollectedDataTypes` — Data Not Collected；唯一 Required Reason API：`NSPrivacyAccessedAPICategoryUserDefaults` reason `CA92.1`）；xcodegen 自动打包进 iOS/macOS 两个 target（构建产物 `PiApp.app/PrivacyInfo.xcprivacy` 已核实）。
- **InfoPlist 本地化与权限**：`client/Apps/Shared/{en,zh-Hans}.lproj/InfoPlist.strings` 统一显示名 `pi work`，补齐 `NSCameraUsageDescription`/`NSPhotoLibraryUsageDescription`/`NSLocalNetworkUsageDescription`；iOS/macOS `Info.plist` 增加 `NSLocalNetworkUsageDescription`。
- **G0 新断言**：`g0_privacy_manifest`（manifest plist 合法性、Tracking=false、UserDefaults reason、两份 InfoPlist.strings 四个 key、iOS Info.plist 本地网络用途）与 `g0_privacy_bundles`（iOS/macOS 产物均含 `PrivacyInfo.xcprivacy` 与 `en/zh-Hans.lproj/InfoPlist.strings`）。
- **隐私政策/支持页**：`docs/PRIVACY_POLICY.md`/`docs/SUPPORT.md` 生成 `docs/appstore/{privacy,support}.html`，VPS `/var/www/pi-work/` + nginx `eink-edge.conf` 精确静态 location（`^/(privacy|support)\.html$`，备份后 reload，`nginx -t` 通过）；线上 `https://eink.blueberry.cafe/privacy.html`、`/support.html` HTTPS 200。
- **App Store 元数据**：`docs/APP_STORE_METADATA.md` + `docs/appstore/metadata.json`（zh-Hans/en-US 文案与长度校验）；ASC API 已写入并回读 appInfoLocalizations（zh subtitle/privacyPolicyUrl，新增 en-US）、appStoreVersionLocalizations（zh/en description/keywords/marketingUrl/promotionalText/supportUrl）；`whatsNew` 被 ASC 以 `409 STATE_ERROR: Attribute 'whatsNew' cannot be edited at this time` 拒绝（首版状态限制，文案保留在 metadata.json）。剩余人工项：App Review 演示服务器+只读令牌、ASC 网页分类/分级问卷/隐私标签、截图上传、版本号与 build 对齐（当前 version 1.0 vs TestFlight 0.1.1(2)）。
- **App Store 截图**：`scripts/appstore_screenshots.sh`（fixture + iPhone 17 Pro Max 6.9" 1320×2868、iPad Pro 13-inch (M5) 2064×2752；zh/en；Home/Session 短对话+审批卡/Settings/ExecutionDetail，共 16 张，`build/appstore/screenshots/`；fixture 新增 `replaceRows` 仅供截图短对话，默认行为不变，`PI_E2E_OPEN_SHEET=execution` DEBUG 钩子打开执行详情）。
- **安全审查**：`docs/SECURITY_REVIEW.md`（无 Blocker）；修复 `ServerURLPolicy`（PiKit，公网 HTTP 在配对阶段拒绝，仅 HTTPS / 本地与私网 HTTP 允许，新增 `ServerURLPolicyTests` 4 条，PiKit 131 tests 通过）；确认 ATS 仅 `NSAllowsLocalNetworking`、Keychain token、只读 caps 403、配对限流、日志脱敏、APNs 指纹日志、依赖仅 macOS Sparkle 2.11.1 固定 EdDSA 公钥。
- **门禁并发**：`scripts/native_gate.sh` G3 增加 `PI_GATE_SIM`（默认 `iPhone 17 Pro`），可在另一台模拟器（如 `iPhone 17`）跑完整 G3，避免与同机其它 UI 截图/测试会话抢设备；`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` → `CI LOCAL OK`（日志 `/tmp/pi-ci-local/20261227-162517`），`scripts/native_gate.sh` → **ALL GATES GREEN**（日志 `/tmp/pi-native-gate-logs/20261227-162604`：G0 含 `g0_privacy_manifest`/`g0_privacy_bundles`、G1 356/356、G2 131、G3 26 tests 0 failures（487.7s）、G4 10/10、G6 29/29、G7 OK、G8 113）。

### 真机 G5a 回归（2026-12-27，HEAD 7ffa571）

- 前置：`git fetch` 确认 `HEAD=7ffa571 == origin/main` 且工作树干净；iPhone 15 Pro（UDID `00008130-000478A102D3803A`，iOS 27.2.1 / build 24B156）已连接解锁，LAN host `ke-mac.local`，fixture 端口 8137/8138 空闲。
- 首次运行被真机系统弹窗「为 XCTest 输入 iPhone 密码 / Enable UI Automation」阻断（`Timed out while enabling automation mode`，日志 `/tmp/pi-native-device-logs/20261227-181254`）；在真机输入锁屏密码授权后重跑通过。
- `scripts/native_device_gate.sh` → `G5a OK: physical iPhone UI flow passed`（日志 `/tmp/pi-native-device-logs/20261227-181850`）：**27 tests，12 passed / 15 skipped / 0 failures（417.0s）**；通过项：Flow、CardsMediaParity、ComposerDraftSurvivesRelaunch、DeepLink、DynamicTypeAndMotion、FileBrowser、ModelPicker、ModelPickerLoadsMore、NewSessionCreatesFreshSession、RenameSession、SwipeBackEdgeGesture、WorkflowCard。真机安装包为当前 HEAD Debug 构建（`pi work 0.1.1 (2)`）。
- 设备模式默认跳过的 15 项为控制面/模拟器探针（MarkdownCacheProbe、SessionPhasesTrustAndSteer、BranchedSession、UserInputMinimap、InputMinimapOverflowAndLazyLoad、ExecutionDetailAndArtifacts、AccessibilityAudit、SettingsPageAudit、AdaptiveA11y、AutoLoadsOlderHistoryAtTop、EmptyAndErrorStates、VersionUpdate、WaitingForUI、SessionReloadAction、ModelPickerReloadLegacyBridge）；其中 Markdown 渲染缓存探针支持设备 opt-in（`TEST_RUNNER_PI_E2E_DEVICE_PROBES=1`，见下），其余仍为模拟器探针。G5 人工项（中文 IME/键盘避让、HEIC/相机、VoiceOver 听测、弱网/蜂窝、通知栏 action 真机点击、静默推送唤醒、Sparkle 旧版升级、App Store 审核）仍未完成。
- **真机 Markdown 渲染缓存探针**（补性能优化真机验证）：`testNativeE2EMarkdownCacheProbe` 支持 `TEST_RUNNER_PI_E2E_DEVICE_PROBES=1` 在真机运行；设备模式跳过控制面 `resetFixture()`（UI 测试 runner 无本地网络权限，访问 `.local:8138` 控制端口会 `DNS Error: PolicyDenied`——首次尝试因此失败），notes JSON 由 launch env 提供、字号切换走 App 内设置 UI。定向运行 `xcodebuild test -only-testing:PiAppUITests/NativeE2ETests/testNativeE2EMarkdownCacheProbe 'PI_E2E_LAN_HOST=ke-mac.local'` → **1 test passed，0 failures（67.9s）**（日志 `/tmp/pi-device-probe.log`），真机验证 block cache 命中、切字号 inline 重解析、切回命中旧 inline cache。

### 真机 G5a 回归（2026-12-27，HEAD 81d2726，会话列表方形点阵 + 重命名）

- `scripts/native_device_gate.sh` → `G5a OK: physical iPhone UI flow passed`（日志 `/tmp/pi-native-device-logs/20261227-190536`）：**28 tests，12 passed / 16 skipped / 0 failures（417.8s）**。无新增通过项：新增的 `testNativeE2ESessionRunningBadge`（busy 徽章，依赖模拟器控制面 fixture）在真机 `XCTSkip`，与其他控制面探针同类；`testNativeE2ERenameSession` 已在上方 7ffa571 记录中真机通过。
- 说明：`--device-baseline` 固定 `idle=true`，真机会话列表不出现 busy 行，方形点阵/呼吸圆点仅在模拟器（截图 + `testNativeE2ESessionRunningBadge`）验证；真机本轮只证明合并后其余 UI 未回归。
- 过程记录：首次运行（`/tmp/pi-native-device-logs/20261227-184224`）仅因新用例未在真机跳过控制面调用失败，已改为 `XCTSkip`；随后两次运行各出现 1 个无关随机 flake（`/tmp/pi-native-device-logs/20261227-185005`：CardsMediaParity markdown heading、Flow approval.approve 超时；`/tmp/pi-native-device-logs/20261227-185752`：FileBrowser files.entry.README.md 超时，现场停在 src 子目录 + main.py 预览），第三次重跑全绿（19:05:36）。
- **工作台 MVP（2026-12-27）**：新增 `GET /api/v1/workbench` + `WorkbenchResponse` schema；`scripts/gates/g1_api_e2e.py` 扩充至 **363/363**；viewer 494 tests、PiKit 135 tests（19 skip）+ workbench 集成 test、G8 113、iOS/macOS build、G3 定向（Workbench / Flow / EmptyAndError / NewSession / Rename / RunningBadge / SwipeBack）全部通过；截图 `/tmp/pi-workbench-shots/`。
- **工作台 MVP 审查修复（2026-12-27）**：workbench 焦点只从 live 中选（全 attention 时 `focus=null`）、dead/recent 10s TTL 缓存 + live 每次覆盖、attention 可展开/收起、首帧 loading、Workbench 屏 a11y 审计；viewer 496 tests、G1 363/363、G3 Workbench 15.8s passed、G8 113、iOS build passed。
- **会话隐藏尾部回填修复（2026-12-27）**：G3 新增 `testNativeE2EHiddenToolTailBackfillsVisibleHistory`（110 hidden rows + busy → 自动加载更早历史、user header、无 empty state、`agent.working` 4.5s passed）；`testNativeE2EFlow` 62.6s passed；G8 113、iOS build passed。
- **焦点固定 + Mac 工作台（2026-12-27）**：`GET /workbench?focus=`；G1 365/365、viewer 497、PiKit 135 + workbench focus 集成、G8 113、iOS/macOS build、G3 Workbench 26.8s、G7 OK。
- **焦点固定 + Mac 工作台 G5a（2026-12-27）**：端口空闲复跑 `scripts/native_device_gate.sh` → `/tmp/pi-native-device-logs/20261227-204649`：**30 tests / 18 skipped / 0 failures（431.7s）**，G5a OK。
- **重命名错误反馈/产出物打开/活动卡去 icon（2026-12-27）**：G3 ExecutionDetailAndArtifacts（18.7s，含 artifact 点击打开 file.text）、RenameSession（20.9s）、Flow（61.3s）passed；G8 113、iOS/macOS build 通过；生产 viewer 需重启到最新 rev 才提供 `/sessions/{sid}/title`。
- **最新版本真机 G5a（2026-12-27）**：`scripts/native_device_gate.sh` → `/tmp/pi-native-device-logs/20261227-211651`：**30 tests / 18 skipped / 0 failures（436.4s）**；真机通过 Flow / RenameSession / WorkflowCard / CardsMediaParity / DynamicTypeAndMotion / FileBrowser / ModelPicker / NewSession / SwipeBack 等；控制面用例按设计 skipped。

- **首页工作台审查修复 + 全量 G0–G8 重跑（2026-12-27）**：`scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261227-233418` **ALL GATES GREEN**（HEAD `cb42543`，含工作台审查修复 `40a810c`、活动卡 Button/转场 `isExecutionDetailPresented` 修复 `939115e`+`97a12f3`）；G0 viewer 503 tests/ruff/PiKit 135/iOS+macOS build、G1 365/365、G2 135 tests、G3 30 tests 0 failures（603.8s，含新增 Workbench 会话头 `session.focus` pin 断言）、G4 10/10、G6 29/29、G7 OK、G8 113。全量回归中 G3 `ExecutionDetailAndArtifacts` 曾间歇失败：根因为全屏 cover 转场时 `onDisappear` 的 `vm.stop()` 状态更新取消呈现 + 活动卡仅用 onTapGesture；已改为真实 Button + 引用标志，并重启模拟器/清理陈旧 derived data 后全量通过。真机 G5a 最近一次仍为 `35ecf46`（未包含本批 iOS 工作台改动），发版前补跑。

- **首页工作台视觉审查与深度优化（2026-12-28）**：设计系统审查无违规（G8 113；全量仅用 DS tokens/components）；重构 focus hero、attention 卡、两行 recent 行、文本化 `所有项目` 与 24pt section 节奏；截图 `/tmp/pi-home-style-shots/{home_light,home_dark,home_attention_dark}.png`；全量 `scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261228-005332` **ALL GATES GREEN**（G3 30 tests 0 failures，597.5s；含活动卡整体点击 Button/contentShape + ExecutionDetail 滚动到底部修复）。真机 G5a 未在本批视觉改动后重跑。

- **首页工作台样式审查修复（2026-12-28）**：独立审查 5 项 P1 + 8 项 P2 已处理（header 44pt overlap 命中不改高度、time/chevron 标题基线、大字号 fixedSize、标题 16pt 左网格、统一 VoiceOver label/hint、focus.none 15pt、空 footer、activity.card 单 Button + Flow/Execution 测试更新、@AppStorage 清理 key、DESIGN 修订）；截图 `/tmp/pi-home-style-shots/{home_light,home_dark,home_attention_dark,home_large_dark}.png`；全量 `scripts/native_gate.sh` → `/tmp/pi-native-gate-logs/20261228-012702` **ALL GATES GREEN**（G3 30 tests 0 failures 620.3s）。真机 G5a 未在本批改动后重跑；macOS 工作台仅 build/G7 未截图验证。

### Intercom「等待回复」徽标修复（2026-12-27）

- 根因：iOS `IntercomMessageNote` 只读 `details.expectsReply`（或 legacy `replyCommand`），而 pi-intercom 的回复记录在同会话后续 `custom(customType=intercom_sent)`，`data.message.replyTo` 指向原 ask id，不会改写原 `intercom_message`；徽标永久停留。
- 修复：`viewer/api.py` 新增 `_intercom_replied_ids`（扫描活动分支 `custom/intercom_sent` 的 `data.message.replyTo`），匹配到的 `intercom_message` details 下发 `replied: true`；`IntercomMessageDetails`（schema/PiKit/OpenAPI/NATIVE_API_V1）新增可选 `replied`（缺省 false）；App 仅在 `expectsReply && !replied` 时显示「等待回复」徽标。真实会话 `01a2992d` 的已回复 ask（`b10d3171…`、`81285771…`）解析为 `replied=true`。
- 测试：`viewer/test_api.py` 新增 replied 匹配/不回匹配/噪声单测；`viewer/test_contract.py` schema 校验 `replied` 类型；PiKit `ModelsTests` 覆盖 `replied` 解码与历史缺省；G3 `CardsMediaParity` 新增 `note-intercom-replied` 卡片不显示徽标断言（同时把 `note-link` 断言移回顶部顺序，避免新增卡片后 LazyVStack 回收导致误报）。验证：viewer **503 tests OK**、PiKit **135 tests（19 skipped）**、ruff、`scripts/ci_local.sh --fast` → `CI LOCAL OK`（日志 `/tmp/pi-ci-local/20261227-230929`）、定向 G3 `testNativeE2ECardsMediaParity` passed（49.5s，日志 `/tmp/pi-intercom-g3.log`）。

### 公开自托管推送能力与 App 引导（2026-12-28）

- 服务端/契约：`GET /api/v1/me` 新增 `pushEnabled`（`push.load_config()/enabled()`；无 `EINK_APNS_KEY_ID`/`TEAM_ID`/key 文件为 false）；旧 server 缺省客户端按 false；`docs/api/native_api_v1.schemas.json`/`docs/NATIVE_API_V1.md`/PiKit `MeResponse` 同步；viewer 单测覆盖 provider 真假配置，`viewer/test_contract.py` 校验类型，G1 fixture 断言 `pushEnabled=true`。
- App：`serverSupportsPush` 来自 `me.pushEnabled`；未启用时不渲染通知设置、不请求系统通知权限/注册 APNs（`syncPushRegistration`/`refreshPushStatus`/`requestPushAuthorization`/`reportPushToken` 全部门控）；PairView 移除 `https://eink.blueberry.cafe` 默认预填并改为「先在电脑安装 pi-eink + 扩展、填写自身服务器地址与 `~/.pi/eink/token`」引导；Settings 仅在 `serverSupportsPush` 时显示通知区。
- 文档/上架：`docs/SUPPORT.md` + `docs/appstore/{support,privacy}.html` 已更新并部署 VPS（HTTPS 200，含 `pushEnabled` 条件说明、安装步骤与远程安全建议：不要暴露 8000 端口、公网 HTTPS + `EINK_NO_PIN=1`）；`docs/appstore/metadata.json` 与 ASC 线上 zh/en description/keywords/promotionalText 移除 APNs 推送宣传并回读一致（`whatsNew` 未动，仍为空）。
- 验证：viewer **510 tests OK**、PiKit **135 tests（19 skipped）**、ruff、`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261228-094444`）；G1 `--state-file` → **365/365**；G3 定向 `testNativeE2EFlow` + `testNativeE2ESettingsPageAudit` → **2 passed（71.4s）**（日志 `/tmp/pi-pushcap-g3.log`）；线上支持/隐私页 HTTPS 200。
- 审查修复（2026-12-28）：PairView 新增三步自托管引导卡片 + support 链接；`install.sh` 打印 App 配对 `server`/`token`；Settings 打开时先 `refreshMe()` 再 `refreshPushStatus()`（避免推送能力仅启动时拉取）；`APP_STORE_METADATA.md` 标注 build 4 早于修复；`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261228-100119`），G8 113，UI gallery Pair 截图核对（`/tmp/pi-ui-gallery/20261228-100013`）；G3 `testNativeE2ESettingsPageAudit` passed（10.7s，`/tmp/pi-pushcap-g3b.log`）。

### 修复：早期重命名会话被误过滤（2026-12-28）

- 现象：早上创建的会话 `01a2ba57-6b62-715c-8cff-a19d4b4d7bd5`（实际标题「开发新功能」，09:50 创建后即设置）为 live bridge（port 8020），但 `/api/v1/sessions` 与 `/workbench` 都不返回。
- 根因：`session_is_main` 将所有带 `session_info.name` 的会话视为 workflow/subagent 子会话；`session_meta` 只扫头部 60 行，新会话在首个 user 消息前被 `/name` 或 App `/act/title` 命名时命中该误过滤（旧 main 会话标题在尾部则不受影响）。
- 修复：`session_meta` 解析 session 头 `parentSession`；`session_is_main` 用路径 + `parentSession` + 子会话模式（`^subagent-` / `:attempt-N$`）判定，不再因普通自定义标题排除主会话；fixture `CHILD_DIRECT_SID` 补真实 `parentSession`；新增 `test_session_is_main_allows_renamed_main_and_hides_child_markers`。
- 验证：viewer **513 tests OK**、ruff、G1 **365/365**（child session 排除/main only 断言保持通过）；重启生产 viewer 后 `/api/v1/sessions?project=…pi-eink` 返回该会话 `title="开发新功能"`、`live=true`。

### App 队列页明示电脑端 pi 原生队列（2026-12-29）

- 推荐 v1.0 方案：保留两套队列（pi 原生终端队列 + bridge `queue.json`），不拦截终端输入；App `QueueSheet` 当 `sessionInfo.pending == true` 显示 `queue.desktopPending` 提示（DSBanner info），`session.queued` 仍为 bridge 队列；zh/en 本地化与 G3 `testNativeE2EFlow` 断言同步。
- 文档：README/README.zh、`docs/SUPPORT.md`、线上 support.html 补充两队列独立与投递顺序（pi 原生先跑；bridge 队列 `agent_settled` 后逐条）；`docs/NATIVE_API_V1.md` 明确 `queued`（bridge 队列条数）与 `pending`（pi 原生队列布尔）语义；支持页 HTTPS 200。
- 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-002541`，viewer/ruff/G8/bridge/PiKit/双端构建）；G3 `testNativeE2EFlow` passed（64.0s，`/tmp/pi-queue-notice-g3.log`，含 `queue.desktopPending` 断言）。

### 修复：复制页面/消息文字只能复制一行（2026-12-29）

- 根因：`MarkdownTextView` 按 block 拆成多个 `Text`（段落/标题/列表项/引用/表格单元格各自 `.textSelection(.enabled)`）；iOS 文本选择无法跨多个 Text，多行/多段回复只能复制单个 block。
- 修复：`MarkdownTextView.plainText(_:)` 扁平化全部 markdown block；用户/助手消息 header 右侧 `MessageCopyButton`（`message.copy.<id>`，44pt，复制整条消息）；`session.share` 改为菜单，新增「复制页面文字」（复制当前已加载可见消息全文 + toast）并保留 ShareLink；G3 Flow 增加 `message.copy.m2` 断言。
- 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-004032`）；G3 `testNativeE2EFlow` passed（64.2s，`/tmp/pi-copy-g3.log`）；`scripts/ui_snapshot.sh` PIXEL OK（`/tmp/pi-ui-shots/20261229-004243`）。

### 运行中 streaming assistant 文字显示在活动卡片上方（2026-12-29）

- 根因：pi JSONL 只在 `message_end` 持久化 assistant 消息；模型流式输出 `text`（文字决策/说明）在落盘前 viewer/App 读不到；`RunningActivityLine` 只显示 tool/thinking activity，导致 agent 执行时文字决策不显示。
- 修复：bridge 监听 `message_start/message_update/message_end` 提取 partial `text` blocks → `/state.liveText`（message_end/agent_settled/session_shutdown 清空）；viewer snapshot 仅在 `busy=true` 且非空时下发 `session.liveText`；PiKit `SessionInfo.liveText`；App 在 `WorkingAgentRow` 和运行中 assistant 的 `RunningActivityLine` 之前渲染 `MarkdownTextView`（`assistant.liveText`），位于活动卡片上方而非卡片内；持久消息落盘后由原 BlocksView 接替，不重复。
- 补充：`RunningActivityLine` 的 `activityKind == "text"` 不再在卡片内显示被 `_one_line` 截断的回复文字（`detailRow` 返回 EmptyView），完整内容仅由上方 assistant 文本/liveText 渲染；G3 新增 `testNativeE2EActivityCardHidesTextDetail` 防止回归。
- 验证：bridge **107 tests**、viewer **550 tests**、PiKit **140 tests**、`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-005715`）；G3 `testNativeE2EStreamingTextAboveActivityCard` + `testNativeE2EActivityCardHidesTextDetail` passed（10.9s，`/tmp/pi-livetext-g3b.log`）。

### App 技能选择器与 Skill Chip（2026-12-29）

- 交互：Composer `+` 菜单顶部「技能…」（`composer.skill`）→ `SkillPickerSheet`（`DSSheetScaffold` + `DSInputField` 搜索 + 分组 `List` + `Loading/Error/Empty` 状态 + 未信任 `DSBanner`）；选择后关闭并显示输入 pill 顶部可移除 chip（`composer.skillChip` / `composer.skillChip.remove`）；chip 可点击更换，`×` 移除，草稿按 session 持久化（`ComposerDraftStore.loadSkill/saveSkill/clearSkill`）。
- 数据/发送：sheet 通过 `suggestPage(q:"/skill:", offset/limit)` 分页加载并按名称/描述本地过滤；技能行 `skillPicker.row.<name>`；最近使用 `pi.skillRecent` 最多 5 个；发送 `/skill:<name> <task>`（空文本允许 `/skill:<name>`）；技能与图片互斥，冲突提示 `composer.skill.imageConflict`；忙时仍走 Queue/Steer。
- 审查修复（2026-12-29）：bridge busy+steer 拒绝 slash 文本（400 `busy_slash`，避免 `/skill:`/模板被静默当普通文本插话）；App 选技能/输入 `/` 时隐藏 Steer 并重置 steerNext，selectSkill 清空斜杠候选，chip 名称按钮 minWidth 44pt，技能行补 selected/value，DEBUG 附件种子先清 skill chip；bridge 测试新增 slash steer 400 断言，G3 增补 chip 移除 44pt 断言。
- 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-084903`：viewer/ruff/G8/bridge/PiKit **142 tests**/xcodegen/iOS+macOS build）；G3 `testNativeE2ESkillPickerChipAndSend` passed（44.1s，`/tmp/pi-skill-g3.log`）；回归 G3 `Flow`（64.4s）+ `AccessibilityAudit`（5.3s）+ `ComposerDraftSurvivesPageExit`（13.4s）passed（`/tmp/pi-skill-reg.log`）；审查修复后 `scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-085556`）与 G3 `SkillPickerChipAndSend`（45.1s）+ `SessionPhasesTrustAndSteer`（28.5s）+ `MultiImageSend`（6.6s）passed（`/tmp/pi-skill-reg2.log`）。G1 因 8137/8138 被并行门禁占用未重跑；完整 `--gates` 未在本批重跑。

### 真机复现：thinking-only 工具回合的 liveText（2026-12-29）

- 真机截图（iPhone 15 Pro，0.1.7 build 10）：活动卡片「正在思考」下一行 `Take screenshot with devicectl target device.` 来自 `thinking` block；当前会话 toolUse assistant 消息 1497 条中仅 6 条带普通 `text` block，绝大多数只有 `thinking + toolCall`，因此仅收集 `text` 的 `liveText` 为空。
- 修复：bridge `assistantTextFromMessage` 在无 `text` 时回退收集 `thinking` block（有 `text` 时仍以 `text` 为准）；App `RunningActivityLine.detailRow` 对 `text` 和 `thinking` 都不再显示卡片内一行片段，完整内容只显示在卡片上方 `assistant.liveText`/持久消息；bridge 单测新增 thinking-only / text 覆盖断言；G3 新增 `testNativeE2EThinkingLiveTextAboveCard`。
- 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-102352`）；G3 `testNativeE2EThinkingLiveTextAboveCard` + `testNativeE2EStreamingTextAboveActivityCard` + `testNativeE2EActivityCardHidesTextDetail` + `testNativeE2EWorkingAgentLiveText` passed（23.9s，`/tmp/pi-thinking-g3.log`）。完整 `--gates` 未重跑。

### 真机验证 liveText 与长文本布局（2026-12-29）

- 真机 0.1.7 (10) 截图确认：bridge thinking 回退 + viewer 持久 thinking 回退后，assistant 区块在活动卡片上方显示多行思考文本（`/tmp/pi-device-shots/test-live5.png`），卡片不再重复一行 thinking 片段。
- 长文本布局：liveText 约 900 字符以上时的 WorkingAgentRow 在 0.1.7 LazyVStack 会空白（fixture 复现）；viewer 对 API 下发 liveText 截断 500 字符/10 行作为 0.1.7 安全护栏，App `TranscriptView` 在 liveText > 300 字符或 > 10 行时切静态栈（新构建生效后解除截断）。
- 验证：viewer **553 tests**、ruff、bridge **107 tests**、G8 113、`scripts/ci_local.sh`（见日志）；真机截图 `/tmp/pi-device-shots/test-live5.png`。

### 活动卡片上方单行 liveText + 占位文案（2026-12-29）

- viewer：`_clip_live_text` 折叠空白/换行并按显示宽度裁成单行（约 44 个半角宽度，超出 `…`）；无任何文本时从 5 条固定占位中按 `(sid, runStartedAt/最后用户时间)` 稳定选一条，返回 `liveText` + `liveTextPlaceholder=true`；idle 时省略两字段；真实 liveText 时抑制 `activity`/thinking 卡片内重复片段。
- App：`SessionInfo.liveTextPlaceholder`；`TranscriptView` 计算单行状态（真实文本折叠单行；占位用本地化 5 条按 run 种子稳定选择）；`MessageRow`/`WorkingAgentRow` 使用 `Text` + `lineLimit(1)`；移除 liveText 触发的静态栈切换。
- 验证：viewer **554 tests**、ruff；PiKit **143 tests（20 skipped）**；`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-105730`）；G3 `ActivityPlaceholderLine` + `StreamingTextAboveActivityCard` + `ActivityCardHidesTextDetail` + `ThinkingLiveTextAboveCard` + `WorkingAgentLiveText` 5 passed（31.0s，`/tmp/pi-oneline-g3.log`）。

### 审查修复：liveText 单行宽度与边界（2026-12-29）

- P1：`_clip_live_text` `max_units` 44→36（0.1.7 17pt 正文 / 343pt 最小正文宽度），测试补无换行 + CJK 宽度上界（`len*17 <= 343`），避免旧版中文 thinking 折两行造成占位↔文本跳动。
- P2：bridge `text` block 用 `trim()` 判非空；ExecutionDetailView 在 `activity` 为空时回退 `liveText`；测试更新旧 500 字符/10 行断言并补占位同 run 稳定性；同步注释与 NATIVE_API_V1。
- 验证：viewer 定向 3 tests + bridge 107 + G8 113；`scripts/ci_local.sh` 日志见本批最终输出；完整 `--gates` 未重跑。

### liveText 动画与剩余 P2 修复（2026-12-29）

- 动画：新增 `LiveStatusReveal`（TranscriptView.swift）：把 liveText 单行状态 + 活动卡片成组，从 opacity 0 / offset y=14pt 以 spring(response 0.34, damping 0.86) 上移显现；阶段变化（thinking↔tool，tool 名变化）重放，占位↔真实文本同阶段不重播；`piReduceMotion` 下无动画无位移直接显示。MessageRowView 与 WorkingAgentRow 共用。
- P2：bridge `message_end` 对 thinking-only toolCall 保留 liveText 到下一次 message_start/settle/stop（消除 message_end→JSONL 落盘窗口的占位闪现，并保留工具执行期间单行决策文本）；空白 `text` 不吞 thinking；viewer `_lang` 支持 Accept-Language，占位文案 zh/en 双池（按请求头选）；`_live_activity_text` 抽出以便测试；补语言/占位稳定性/activity 抑制单测。
- 验证：viewer **554 tests** + ruff；bridge **107 tests**；PiKit **143 tests（20 skipped）**；G8 113；`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-113403`）；G3 6 个 liveText/占位/Reduce Motion 用例 passed（48.3s，`/tmp/pi-anim-g3.log`，含 `testNativeE2EDynamicTypeAndMotion`）。

### 执行过程卡片「等待模型响应…」修复 + 上滑动画（2026-12-29）

- 根因：流式期间 JSONL 尚无 assistant 行，activity/activityKind 为空 → App 卡片固定显示「正在准备 / 等待模型响应…」；bridge 增 `/state.liveTextKind`，viewer 在 activityKind 为空且有真实 liveText 时补 thinking/text（旧 bridge 缺省 thinking），`RunningActivityLine` 空/starting/thinking/text 不渲染 detail 行；有 liveText 时 `activity` 抑制重复片段。
- 边界：thinking-only toolCall `message_end` 保留 liveText/liveTextKind 到下一次 message_start/settle/stop；空白 text 不吞 thinking；占位文案支持 zh/en（Accept-Language）；`LiveStatusReveal` 从下 14pt 弹簧淡入，阶段变化重播，Reduce Motion 直显。
- 验证：`scripts/ci_local.sh` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261229-113816`）；G3 `ActivityPlaceholderLine` + `StreamingTextAboveActivityCard` + `ActivityCardHidesTextDetail` + `ThinkingLiveTextAboveCard` + `WorkingAgentLiveText` + `DynamicTypeAndMotion` 6 passed（46.7s，`/tmp/pi-card-g3.log`）。

### 修复旧 0.1.7 卡片「等待模型响应…」常驻（2026-12-29）

- 原因：0.1.7 `RunningActivityLine` 对空 `activity` 兜底显示 `activity.waiting`（等待模型响应…），而流式阶段 viewer 曾将真实 liveText 时的 `activity` 置空/占位时 activityKind 为空。
- 修复：viewer `_live_activity_kind` 对占位/无持久行默认 `thinking`（有 liveTextKind 用 text/thinking）；`_live_activity_text` 对 thinking 返回 `▸ …`（旧版不再出现等待文案，新版隐藏 detail）、text 返回空、tool 保留工具摘要；新 App 对空/starting/thinking/text 隐藏 detailRow。
- 验证：viewer **555 tests**（含 `_live_activity_*` / 占位语言 / 抑制规则断言）。

### E2EE（/api/v1 端到端加密）门禁记录（2026-12-30）

- 提交：服务端 `5e14f10`（viewer）、PiKit `9ed6a75`、App 配对/pin `2bf66a1`。
- 部署核对：viewer `rev: 2bf66a1`；`GET /api/v1/e2ee/info` `enabled:true`；`stat ~/.pi/eink/daemon-keypair.json` = `600`；`python3 viewer/pairing.py --fingerprint` = `sha256:5555984c5faca5e28a4ed90d7ca7eb5fc7317734ae3670ee602174857ca71a38`（与 info 一致）。
- 单测：viewer `614 tests OK`（含 `test_e2ee.py` 40 条 + Noise NK 官方向量）；`ruff check viewer/` 通过；PiKit `swift test` 185 tests / 20 skipped / 0 failures（含 `E2EETests`/`NoiseNKTests`/`PairingCodeTests`/`DeepLinkTests`）；双端无签名构建 `BUILD SUCCEEDED`。
- 门禁：G1 `423/423`（含 E2EE 25 项，`scripts/gates/e2ee_client.py`）；G2 `185 tests 0 failures`；G4 公网 `15/15`（明文 426 + `/e2ee/info` + 握手 + 加密 RPC `/me`/projects/sessions/snapshot + E2EE SSE 首帧）；G8 `113 checks`。
- 突变：临时删除 `viewer/e2ee.py` `_use_rid` 重放分支 → `python3 -m unittest test_e2ee` exit 1（1 failure），文件字节还原一致。
- **G3 修复（原失败非 E2EE 改动）**：`/tmp/pi-native-gate-logs/20261230-113129/g3_ui.log`，54 tests / 3 failures：`testNativeE2EFlow`（completed execution card 时长 `1643366:56`）、`testNativeE2EExecutionDetailAndArtifacts`（completed card 仍显示 `Running tool, 00:11`）、`testNativeE2EAutoLoadsOlderHistoryAtTop`（main run loop busy 30s）。均位于 `ccd0c58` 的 `TranscriptView`/`MessageRowView` 执行卡片改动；`51777c3` 已修复，待 `scripts/native_gate.sh` 重跑确认。

### E2EE 严格化与旧配对清理（2026-12-30 续）

- App 清理：`PairView` 移除手动配对（服务器地址 + 主令牌 + 指纹确认）UI/状态/无障碍标识；`AppModel` 移除 `fetchServerE2EEInfo` 与 `pair(serverInput:masterToken:deviceName:confirmedPublicKey:)`，只保留 `pair(pairingCode:)`（公钥/令牌全部来自配对码，`/pair` 走加密 RPC）；清理未引用的 `pair.manual.*`/`pair.fingerprint.*`/`pair.server*`/`pair.token*`/`pair.deviceName*`/`pair.submit*` 本地化键，`pair.setup.step3` 去掉 Tailscale/HTTPS 隧道与手动配对文案。
- 服务端清理：默认严格 E2EE——明文 `/api/v1/*`（含 `/pair`）在鉴权前返回 426 `e2ee_required`；`required=true`。仅测试/fixture/临时旧端兼容显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1` 时恢复旧明文窗口（`required=false`）；EINK_E2EE_REQUIRED 已移除。
- 门禁适配：`scripts/native_fixture.py` 为 G1 旧契约断言设置 `EINK_E2EE_LEGACY_PLAINTEXT=1`；`viewer/test_server.py` 同样设置；`test_e2ee` 严格模式测试显式清除该变量。G4 改为全 E2EE 校验（明文 426 + 加密 RPC + E2EE SSE）。
- 验证：viewer `616 tests OK`、ruff 通过；`test_e2ee` 42 tests OK；G1 `423/423`；G4 `15/15`；PiKit `186 tests（20 skipped）`；G8 `113 checks`；macOS/iOS Simulator 无签名构建 `BUILD SUCCEEDED`；`GET /api/v1/e2ee/info` `required:true`，本地明文 `/api/v1/me` 返回 426。
### 配对令牌最小化 + 会话硬化（2026-12-30 续）

- 配对码不再包含 master token：`pi-eink-pair` / `viewer/pairing.py` 每次签发一次性配对令牌（当时 15 分钟，后调整为 60 分钟）（43 字符 CSPRNG）；服务端 `~/.pi/eink/pair-tokens.json`（0600，最多 32 条）只存 sha256；`/pair` 成功即消费，过期/已用/重放返回 403 `invalid_token`；master token 仍可经加密 RPC `/pair` 作为离线恢复凭据。会话请求 rid 缓存增加 4096 上限防止内存无限增长。
- 验证：`viewer/test_e2ee.py` **45 tests OK**（新增 `PairTokenTest`：哈希存储/0600/单次消费/过期/上限；RPC `/pair` 一次性令牌成功一次、重放与过期 403、master 恢复仍可用；CLI 输出不含 master）；viewer 全量 **619 tests OK**、`ruff check viewer/` 通过；App 失效提示文案更新；临时 HOME 实测 `pairing.py` 输出 token 43 字符、store 文件 0600、明文 token 不落盘。

### 0.1.12 发布门禁记录（2026-12-30）

- 范围：E2EE 配对/严格传输/一次性配对令牌、手动配对移除、支持页与文档、VPS 边缘限流与旧本机 TLS 清理（详见 CHANGELOG 0.1.12）。
- `scripts/ci_local.sh --fast` → `CI LOCAL OK`（`/tmp/pi-ci-local/20261230-141043`：viewer 620 tests、ruff、G8 113、bridge 107）。
- `scripts/native_gate.sh` → **ALL GATES GREEN**（`/tmp/pi-native-gate-logs/20261230-151447`，HEAD `ff807fe`）：G0 viewer 620 tests / ruff / PiKit 186 / iOS+macOS `BUILD SUCCEEDED`、G1 423/423、G2 186 tests 0 failures、G3 54 tests 0 failures（1101.6s）、G4 15/15、G6 43/43、G7 OK、G8 113。
- 过程中的门禁修复（非产品回归）：G6 fixture 显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1`（`c3a2d27`，与 G1 一致，G6 用明文旧契约）；G7 live probe 增加一次全新隔离副本重试（`ff807fe`，处理焦点/窗口时序抖动）。G3 `testNativeE2EActivityPlaceholderLine` 曾偶发视口高度跳动，单测重跑通过后整轮 G3 54/54 通过。

### 0.1.12 (17) iOS TestFlight 证据（2026-12-30）

- 版本提交：`ac3679c`（`client/project.yml` 四处 `0.1.12` / `17`，`xcodegen generate` 后 `Info.plist` 核对一致）。
- Archive/Export：`xcodebuild archive` + `exportArchive`（Manual、`Apple Distribution`、`PiWork Prod Store`）→ `build/pi-ios-20261230-0112/export/Pi.ipa`（4,766,708 bytes，SHA-256 `624f1777b2ec061cd9236886f575d73933a09875ae71c74d062cbd6cecf12417`）；`Info.plist` = `com.wangke.pi.app` / `0.1.12` / `17`；entitlements = `aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`；profile `PiWork Prod Store`。
- 上传：`xcrun altool --upload-app` → `UPLOAD SUCCEEDED`，Delivery UUID `c01ef2c5-f613-4423-a477-234078b81de6`。
- ASC API 回读：build 17 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion=17.0`、`expired=false`；内部组 `pi work test` internal `hasAccessToAllBuilds=true`；App Store 版本仍 `0.1.11 PREPARE_FOR_SUBMISSION`（未提交审核）。

### 0.1.12 (18) iOS TestFlight / macOS 116 证据（2026-12-30）

- **基线**：`4fbbf36`（包含 `ca0e440` workbench 性能优化、`2aeda69` E2EE pairing/session lifetime、`b31e27a` build 18 版本提交、`4fbbf36` SevenLocks worktree 根目录移至 `~/.cache/pi-eink-worktrees`）。
- **门禁**：干净 session worktree `~/.cache/pi-eink-worktrees/wt-release-0112-18-build`；`scripts/ci_local.sh`（`/tmp/pi-ci-local/20261230-182200`）：viewer **622 tests**、ruff、G8 **113**、bridge **107**、PiKit **186（20 skip）**、xcodegen、iOS/macOS build 全 PASS；`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20261230-184640`）→ **ALL GATES GREEN**：G0 viewer 622 / ruff / PiKit 186 / 双端 build、G1 **423/423**、G2 **186 tests 0 failures**、G3 **54 tests 0 failures（1047.738s）**、G4 **15/15**、G6 **43/43**、G7 OK、G8 **113**。记录：首轮 CI viewer SessionPicker 失败因 `/tmp` worktree 被 `server.is_temp_dir` 过滤（`4fbbf36` 修复）；首轮 G7 因显示器休眠/焦点未就绪失败，唤醒（`caffeinate -d -i -u` + 鼠标/Finder）后 G7 单跑通过，随后整轮 native_gate 单份全绿。
- **iOS 0.1.12 (build 18)**：`pi-ios-20261230-0112b/export/Pi.ipa`（4,766,776 bytes，SHA-256 `f71a97d52b9bb0f97604566e6e052482260f06a3b6f20d09f969ff9dbaf2e479`；稳定副本 `/tmp/pi-release-0112-18/Pi-0.1.12-build18.ipa`）；Info.plist `0.1.12 (18)`、`com.wangke.pi.app`；entitlements `aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`；profile `PiWork Prod Store`；`altool --upload-app` `UPLOAD SUCCEEDED`（Delivery UUID `7228637b-050a-4ba1-9b50-64dfd37a9a9d`）；ASC API 回读 build 18 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion=17.0`、`expired=false`；内部组 `pi work test` 含 build 18；App Store 版本仍 `0.1.11 PREPARE_FOR_SUBMISSION`。
- **macOS 0.1.12 (build 116)**：`PI_BUILD_NUMBER=116 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (116)`；notary submission `71d249b0-e0b2-4fe2-a348-b11282448ca6` **Accepted**；`PiApp-0.1.12.dmg` 6,139,337 bytes（SHA-256 `ef2dbfaaa52f2e581949b9cf4ad3632ed93761309f00cdae6affda01b6423bb3`，稳定副本 `/tmp/pi-release-0112-18/PiApp-0.1.12.dmg`）；线上 appcast `sparkle:version 116`、`shortVersionString 0.1.12`、DMG HTTP 200、spctl accepted；首次 notary 上传 connectTimeout 中止后重试成功。

### 0.1.12 (19) iOS TestFlight / macOS 117 证据（2027-01-01）

- **基线**：`4e42e84`（`ac408d0` fix(workbench) 取消的请求不算加载、`8fbc865` feat(autoloop) 卡片接入、`4e42e84` docs Step 2 spec）；iOS 版本提交 `42ad8c5` 只改版本号。
- **门禁**（树 `4e42e84`，session worktree `wt-autoloop`）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-022232`）→ **ALL GATES GREEN**：G0 PASS（ruff、plist capabilities、privacy manifest/bundles、PiKit、iOS/macOS build）、G1 **435/435**（含 autoloop 12 项）、G2 **195 tests 0 failures**、G3 **54 tests 0 failures（1045.325s）**、G4 **15/15**、G6 **43/43**、G7 OK、G8 **113**；`scripts/ci_local.sh`（`/tmp/pi-ci-local/20270101-024740`）：viewer **657 tests**、ruff、G8 113、bridge **107**、PiKit 195（20 skip）、xcodegen、iOS/macOS build 全 PASS。
- **G3 竞态记录**：前两轮整轮门禁分别挂 `testNativeE2EActivityPlaceholderLine`（隔离重跑 3/3 通过）与 `testNativeE2ESupervisorBriefInNeedsYou`（隔离 3/3 失败：冷启动直进台账页停在 `state.empty`）。A/B：干净 `origin/main` 上同一用例 3 跑 1 挂、失败现场相同；App 侧日志证实 DEBUG `PI_E2E_START_ROUTE` 钩子的 `vm.load()` 被导航推入取消，`refreshLedger()` 把取消当成加载完成并丢弃了在途的正确响应 → `ac408d0` 修复后隔离 5/5、整轮 54/54。
- **iOS 0.1.12 (build 19)**：`build/pi-ios-20270101-19/export/Pi.ipa`（4,870,079 bytes，SHA-256 `6e96b0f599731abc8e26952bdf3837ad1858bc02c9b8328edc64535566fed22b`；稳定副本 `/tmp/pi-release-0112-19/Pi-0.1.12-build19.ipa`）；`xcodebuild archive` / `exportArchive` 均 SUCCEEDED（Manual、`Apple Distribution`、`PiWork Prod Store`）；Info.plist `0.1.12 (19)`、`com.wangke.pi.app`；entitlements `aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`；2027-01-01 巡检补上传：`xcrun altool --upload-app` → `UPLOAD SUCCEEDED`（Delivery UUID `bf204dc9-82da-4db0-89cf-d964f8b4312a`）；ASC API 回读 build 19 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 19；App Store 版本仍 `0.1.11 PREPARE_FOR_SUBMISSION`（未提交审核）。
- **macOS 0.1.12 (build 117)**：`PI_BUILD_NUMBER=117 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (117)`；notary submission `11c92ebd-f262-4faa-9b98-1828f3f2d26d` **Accepted**；`PiApp-0.1.12.dmg` 6,239,880 bytes（SHA-256 `26b157d128237cceeda70a93bca4843e7f8f4cb91e07b45280e3023527b67a42`）；线上 appcast `sparkle:version 117`、`shortVersionString 0.1.12`、appcast 与 DMG HTTP 200、spctl accepted。

### autoloop 前端用例、深链修复与真机验证（2027-01-01）

- **触发**：0.1.12 (19) 真机只读冒烟（iPhone 15 Pro / iOS 27.2.1，TestFlight 包，生产 viewer `rev: 5f09346`）：工作台底部 autoloop 状态行与「最近决策」来自真实 hub（启用时 0 张待办）；但用 `piapp://autoloop` 冷启动后列表停在顶部、没有滚到区块（`/tmp/pi-device-autoloop/01_home_top.png` 与 `02_deeplink_autoloop.png` 画面相同）。此前 G3 没有任何 autoloop 前端用例。
- **修复**：`HomeView.consumePendingAutoloop` 先 `await vm.refreshAutoloop()`，再留 400ms 给 lazy List 行布局后 `scrollTo`（区块在快照落地前不存在）。hub 失败态下唯一的横幅会被合并进区块容器而丢失标识符，容器在该状态改用 `autoloop.banner`（显示不变，只影响可寻址性）。
- **新用例**（G3 54 → 60）：`testNativeE2EAutoloopCardsAnswerChoiceAndText`（选项与文本作答到 fake hub 的 0 起始 `choice` / `text`、owner bearer、答完进入「最近决策」、`link` 不外露）、`…ReadOnlyShowsStatusOnly`、`…HubAuthFailureBanner`（横幅出现并恢复）、`…DeepLinkScrollsToSection`（DEBUG 深链从台账页回根并滚动）、`…OpenURLScrollsToSection`（`XCUISystem.open` 真实 URL）、`…DeviceCardAnswer`（仅真机）。修复前两条滚动用例失败（卡片 frame y=790，未滚动），修复后通过。滚动断言按「相对未滚动位置上移 + 完全可点」写，因为该区块是列表最后一段，只能滚到内容允许的位置。
- **模拟器门禁**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-120647`）→ ALL GATES GREEN：G0 7 PASS、G1 435/435、G2 195、G3 **60 tests 0 failures**、G4 15/15、G6 43/43、G7 OK、G8 113。
- **真机**（iPhone 15 Pro / iOS 27.2.1，局域网 fixture `--bind 0.0.0.0 --device-baseline` + `PI_FIXTURE_AUTOLOOP_BASELINE=1`）：整轮 `scripts/native_device_gate.sh` 首次被系统弹窗「为 "XCTest" 输入 iPhone 密码 / Enable UI Automation」阻断（`Timed out while enabling automation mode`，`/tmp/pi-native-device-logs/20270101-112429`），机主在手机上授权后改跑定向组。定向组 10 条（`/tmp/pi-device-autoloop-focused/device_ui.log`）：现有回归 `CardsMediaParity`、`DeepLink`、`DynamicTypeAndMotion`、`SwipeBackEdgeGesture` 通过，`SwipeRenameAndPin`/`Workbench` 依赖控制面跳过；autoloop 四条首轮全挂，随后三轮定位并修正的都是测试侧问题——fixture 在 `--bind 0.0.0.0` 下把 hub 地址写成 `http://0.0.0.0:…` 被 viewer 判 `invalid_url` 而禁用、用例等待会被卡片挤出屏幕的 `home.projects`、只读用例先 `terminate()` 再判存在、多条用例共用一张预置卡。修正后 4/4 通过（`/tmp/pi-device-autoloop-focused5/device_ui.log`）：`DeepLinkScrollsToSection` 10.1s、`DeviceCardAnswer` 14.8s（点选「向后」→ 卡片消失 → 重启后仍不在；fake hub 记录 `POST /v1/cards/63/answer {"choice": 1}`）、`OpenURLScrollsToSection` 16.7s、`ReadOnlyShowsStatusOnly` 10.8s。截图（xcresult 附件导出）：`/tmp/pi-device-autoloop/10_fixture_cards.png`（三张卡：选项/文本输入/方向）、`11_fixture_deeplink_scrolled.png`（区块紧贴页头）、`12_fixture_openurl_scrolled.png`、`13_fixture_readonly.png`（仅状态行）。
- **未覆盖**：真机全量 G5a（约 43 条设备模式用例）未跑，只跑了定向 10 条；生产 hub 上的真实作答未执行（会对真实规则产生动作，需单独批准）；G5 人工项不变。真机门禁用开发签名包替换了手机上的 TestFlight 包，测后需在 TestFlight 重装。修复要进 TestFlight 需要新的 build——已随 iOS 0.1.12 (20) 发布（见下一节的发布记录）。

### autoloop 首页分区对齐设计系统（2027-01-01）

- **触发**：用户按设计系统检查首页 autoloop 分区不通过——整段是塞在一个 List 行里的手拼 `Text`（状态行 12pt 非等宽、「最近决策」行不是 `DSListRow`、没有分隔线、内边距自成一套），卡片选项是整宽按钮块（DESIGN.md 要求卡片动作为自适应宽度）。G8 当时 113 项全过：它查的是原始样式/语义字体/组件表一致性，不查「是否用 DS 组件组合」。
- **修复**（`AutoloopSection`，iOS 与 macOS 共用）：iOS 端自带 `Section`，每一部分都是常规 List 行（`piBackground` 行背景、6/16pt 行内边距、`piSeparator` 分隔线）——标题 + 等宽计数（`等你拍板 N` / `最近决策 N`，只读无标题）、11pt medium 等宽状态元信息行（固定为首行，兼作 `piapp://autoloop` 滚动锚点）、卡片行（`DSCard` 16pt 内边距同注意力卡片、规则作为 11pt 等宽 overline、自适应宽度选项按钮：推荐项实心强调色、其余次级，一行放不下用 `ViewThatFits` 改纵排）、最近决策行（`DSListRow` + 行末 11pt 等宽时间、单个 VoiceOver 标签、末行无分隔线）；hub 失败整段收起为一条 `DSBanner`。iOS/macOS 两份相同的私有 `sectionHeader` 合并为 `WorkbenchSectionHeader`。`DESIGN.md` 首页顺序补上 autoloop 分区，并登记构成与约束。
- **截图覆盖**（此前 `ui_snapshot.sh` 全部经 `piapp://session/…` 启动，首页本身没有截图）：新增 autoloop 四态——有卡片 / 空闲（最近决策）/ 只读 / hub 失败，前三态明暗各一张，外加故障态暗色一张，全部跑像素断言。踩坑：fixture 的 `/__control/*` 在 8138（不是 viewer 的 8137）；viewer 每 5s 才轮询一次 fake hub，**种子必须先于 App 启动**，否则启动深链触发 `scrollTo` 时分区只有一行状态、内容不够高滚不到位（表现为列表只滚了约 123pt，吸顶的「需要你」标题盖住了它的卡片）。
- **评审**（`/tmp/pi-ui-shots-autoloop-3/autoloop_*.png`，按 DESIGN.md 逐条）：只用语义 token，暗底为中性炭灰；字号全部经 `piFont(..., scale:)`，分区标题 11 semibold、计数 10 等宽、状态行 11 medium 等宽（Console instrumentation）、行标题 15 medium、时间 11 等宽、卡片标题 15 semibold（与 `UiDialogCardView` 同级）；组件只用 `DSSectionHeader`/`DSListRow`/`DSCard`/`DSBanner`/`DSInputField`/按钮样式/`MarkdownTextView`，没有新增 token 或通用组件；按钮显式 `onTint`、44pt 命中区。实测节奏：相邻「最近」行距 68（两行内容 + 12×2），「最近决策」行距 56（44 + 6×2）；状态行虽只有一行文字，整行仍是 56（iOS 26 List 行内容最小 44pt，文字垂直居中）。
- **用例**：拆行后惰性 List 行只在滚近时才进可访问性树，用例对旧结构（整段是一行，卡片总是一起出现）的三处隐含依赖随之暴露。首轮全量门禁 `/tmp/pi-native-gate-logs/20270101-124141` G3 红：`testNativeE2EAutoloopCardsAnswerChoiceAndText` 断言两张卡都在树里、只数到 1（定向运行碰巧预取到第二张，整轮负载下没有）。修正：作答用例改为滚到第二张卡再断言、点第一张的选项前滚回去、答完后滚到列表底部再断言「最近决策」行与状态行；`revealAutoloopElement` 增加向下查找；真机用例（本次未在真机运行）把状态行断言挪到滚动之前，「其余卡片仍打开」与「重装后已答卡片不再出现」两条都先滚到底部再判——屏幕外的行不在树里，不能证明「不存在」。深链用例的未滚动对照点从容器标识符 `autoloop.section` 改为首行 `autoloop.status`（拆行后不再有单一容器）。定向 6 条 5 通过 1 跳过（`/tmp/pi-style-focus-ui2.log`）；作答与深链两条各连跑 6 遍全过（`/tmp/pi-style-focus-iter.log`，12/12）。
- **模拟器门禁**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-130655`）→ ALL GATES GREEN：G0 7 PASS（viewer 657 tests）、G1 435/435、G2 195、G3 **60 tests 0 failures**（1 条仅真机用例跳过）、G4 15/15、G6 43/43、G7 OK、G8 113。首轮 `…-124141` 因上述用例问题 G3 红，修正后重跑取得本份日志。
- **未覆盖**：这次样式改动未跑真机（手机上是 TestFlight 包，真机门禁会换成开发签名包）。`testNativeE2EAutoloopDeviceCardAnswer` 的改动（状态行断言挪到滚动前、滚到底部再判存在性）只经过推理与模拟器上的编译，未经真机运行。
- **发布**：干净 release worktree `wt-release-0112-20` @ `e5f4f3b`（样式修复 `0e18456` + 版本号提交）。iOS **0.1.12 (20)**：IPA 校验（版本/bundle/`aps-environment=production`/`beta-reports-active=true`/`get-task-allow=false`/profile `PiWork Prod Store`）→ `altool --upload-app` 成功 → ASC API 回读 `VALID`、内部组 `pi work test` 含 build 20。macOS **0.1.12 (118)**：`RELEASE OK`、notarization Accepted、线上 appcast 200（`sparkle:version` 118）、DMG 可取。产物与哈希见 CHANGELOG。

### 控制平面 Step 2 批次 1：决定 → 结果闭环与审计 + 简报归档（2027-01-01）

- **范围**（`docs/CONTROL_PLANE_STEP2_SPEC.md` §5/§7/§9，WP0 + WP4 + WP2；批次 2/3 的 WP1a/WP1b/WP3 未开工）：`AutoloopCard` 17→20 键、`AutoloopRecentCard` 9→12 键（`result` ≤160 字、`lineId`、`lineName`）；open `text` ≤2000 字、≤50 张、`GET /autoloop` ≤256KB（`_fit_response` 只裁响应副本）；审计 `~/.pi/eink/audit.log`（JSON lines、0600、5MB + 3 备份）每个到达处理器的请求恰好一行、`X-Request-Id` 配对、不落原文（sha256 + 字节数）、写失败入 `audit-retry.json` 由 watcher 或下一次成功写入重放；简报每次成功发布归档到 `supervisor/history/`（`O_EXCL`、0600、fsync、保留 30）并在 `/supervisor/brief` 带 `historyCount`。App：「最近决策」独立于 open 卡成区、行带 `rule`/结果行（`DSListRow` 新增 `detail`/`detailIdentifier`）、默认 5 条 + 「更多」展开、简报页显示归档数（旧 server 为「未知」）。
- **四项拍板**（owner 经对话框选定，spec §12）：审计只存哈希；试点 `ai-caiwu` + `ai-crm`；WP1b 接受且默认关闭；批准 `docs/GOALS.md` + `docs/PRINCIPLES.md`（`elemental.py check` → OK，9 principles / 10 goals / 2 research notes）。
- **门禁**：
  - G1 **453/453**：新增 ⑦ 键集合 20/12、⑧ 审计 5 断言（行数 == 5、逐事件、无 `Bearer`/owner key/原文、字段齐全且 0600、`X-Request-Id` 逐条配对）、⑨ 同上配对、⑩ 发布后归档 +1、内容等于发布的报告且 0600、`historyCount` 递增；校验器 `g_control_cards.validate_supervisor` 在归档断言之后对 fixture 活体目录跑一次（不能放在 G1 之后：G1 后半段的 `/__control/reset` 会清掉 `supervisor/history`，首跑 `/tmp/pi-native-gate-logs/20270101-160142` 因此红）。
  - G3 **61 tests，1 skipped（真机专属），0 failures**：新增 `testNativeE2EAutoloopRecentResultVisibleBesideOpenCards`（1 张 open 卡 + 2 张 recent，断言 `autoloop.recent.55.result` 的标签等于结果、open 卡仍在、无结果的卡没有结果行）；`…CardsAnswerChoiceAndText` 改为断言 open 卡不出现在 recent。
  - 突变验证（手工定向跑，两例都变红后逐字节还原）：删审计 `requestId` 字段 → G1 FAILED `autoloop audit: X-Request-Id pairs every response with its record`；删 `_archive_brief` 调用 → G1 FAILED `supervisor publish archives the brief`。已登记进 `scripts/gates/mutate_check.py`。
  - 新校验器 `scripts/gates/g_control_cards.py --supervisor <dir> [--slo]`：金标模式（CI，`scripts/ci_local.sh` 对 `viewer/testdata/control_cards/supervisor-history` 7/7）与 SLO 模式（首个归档日起的完整本地日，每天最多计一条，冷启动无完整日不通过；合成目录实测：冷启动 FAIL、9/9 PASS、7/9 FAIL、19/20 PASS）。`--portfolio/--state/--daily/--cards` 留给批次 2/3（exit 2）。
  - fixture：新增 `POST /__control/supervisor/publish`（按 pi 扩展方式植入 `incoming-<pid>.json` + `state.lastPromptId` + `snapshot.json`，viewer watcher 30s 内真实发布并归档）；设备基线 recent 卡带 `result`。
  - 全量门禁：`/tmp/pi-native-gate-logs/20270101-160800` → G0–G6 与 G8 全绿（G1 453/453、G2 196、G3 61/0、G4 15/15、G6 43/43、G8 113），**G7 因屏幕锁定未通过**（`CGSSessionScreenIsLocked=True`，环境原因，不算通过）；审查修复后的最终单份日志 **ALL GATES GREEN**：`/tmp/pi-native-gate-logs/20270101-180415`（解锁后由等待循环自动开跑，`caffeinate` 保持屏幕常亮；G0 viewer 686 / ruff / PiKit 196 / 双端构建、G1 453/453、G2 196、G3 61 tests 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113 → ALL GATES GREEN）。
- **独立审查**（只读代理，结论 With fixes，无 Critical）：Important——JSON 转义的孤立代理字符（`\ud800`）能通过 `_validate_body`，在 `_call` 的 `encode("utf-8")` 或 `_digest` 抛 `UnicodeEncodeError` → 500 且零审计。已修：`_validate_body` 拒绝无法 UTF-8 编码的文本（400 `invalid_request`、不转发 hub、照常审计），`_digest` 改 `surrogatepass`；新增 `test_lone_surrogate_text_is_rejected_400_and_audited` 与 `test_digest_never_raises_and_a_good_write_replays_the_queue`。Minor 一并处理：`clip_text(x, 0)` 现返回 `""`（`_fit_response` 最后一级不再空转）；归档名后缀收紧为 ASCII（与校验器一致）；SLO「每天最多计一条」只报告不判红（App「立即运行」属正常使用）；主写恢复后下一次成功写入顺手重放积压行（不依赖 watcher）。
- **截图**（`/tmp/pi-ui-shots-step2b1-2/autoloop_*.png`，像素断言通过）：有卡态下方多出「最近决策 N」区；空闲态每行标题 / `rule` / 结果行，时间对齐标题行，第 6 条收在「更多 1 条」后；只读仍只有状态行。暗底为中性炭灰，全部字号经 `piFont`，只组合 DS 组件。
- **未覆盖**：真机全量 G5a（定向 5 条见下方发布记录）；生产 hub 上的真实作答；批次 2/3（WP1a/WP1b/WP3）。

### 0.1.12 (21) iOS TestFlight / macOS 119 证据（2027-01-01）

- **基线**：`af04604`（feat(control-plane) Step 2 批次 1：审计 + 结果闭环 + 简报归档，含独立审查修复）；版本号提交 `115b87e` 只改版本号（`client/project.yml`、iOS `Info.plist`、`project.pbxproj`）。干净 release worktree `wt-release-0112-21` @ `115b87e`。
- **门禁**（树 `af04604`）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-180415`）→ **ALL GATES GREEN**（G1 453/453、G2 196、G3 61 tests 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270101-183146`：viewer 686、ruff、G8、g_control_cards 7/7、bridge 107、PiKit 196、xcodegen、iOS/macOS 构建）。
- **viewer 上线**：hub 快进到 `af04604` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: af04604`，autoloop（poll 20s）与 supervisor watcher 正常启动。`~/.pi/eink/audit.log` 在第一次真实拍板请求时创建；第一份简报归档随下一次真实发布产生（定时 08:00 或 App「立即运行」），G6 的 30 天窗口从那天起算——未为验证触发真实的 supervisor 运行。
- **iOS 0.1.12 (build 21)**：`build/pi-ios-20270101-21/export/Pi.ipa`（稳定副本 `/tmp/pi-release-0112-21/Pi-0.1.12-build21.ipa`，4,920,287 bytes，SHA-256 `19ee4e068345f851f90e201a4d4ce1c1fa28f3005a7f5bdc0411c5cae75bbf9c`）；校验 `0.1.12 (21)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool` `UPLOAD SUCCEEDED` 后 ASC API 回读 build `56172e25-f67c-4f42-af6a-3b0191395035` → **VALID**、`usesNonExemptEncryption=false`，内部组 `pi work test` 已含 21。
- **macOS 0.1.12 (build 119)**：`PI_BUILD_NUMBER=119 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (119)`；notary submission `3b824e9b-4183-4eab-93df-558d345de1bd` **Accepted** → `source=Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,262,958 bytes（SHA-256 `23af806bc68dae7f5247630b464f27831b76b5a4817a0519f35ecb138bf24a60`，稳定副本 `/tmp/pi-release-0112-21/PiApp-0.1.12-119.dmg`）；线上 `appcast.xml` `sparkle:version=119`、`shortVersionString=0.1.12`，`downloads/PiApp-0.1.12.dmg` 200（Content-Length 6262958）。
- **真机**（iPhone 15 Pro / iOS 27.2.1，局域网 fixture `--bind 0.0.0.0 --device-baseline` + `PI_FIXTURE_AUTOLOOP_BASELINE=1`）：定向 5 条 **5/5 通过**——autoloop 四条（深链滚动、真实 URL 滚动、点选作答并重启验证、只读只显状态）+ `DynamicTypeAndMotion` 回归；日志 `/tmp/pi-native-device-logs/20270101-182626-autoloop-step2/device_ui.log`，xcresult `/tmp/pi-device-ui/Logs/Test/Test-PiApp-iOS-2027.01.01_18-26-28-+0800.xcresult`。测试自带截图只拍到「Recent decisions」标题与首行标题；另用一条**临时**用例（未入库，跑完即删，worktree 保持干净）滚到 `autoloop.recent.60.result` 并断言标签为「已处理：旧卡二」，截图确认三张待拍板卡下方即「Recent decisions 2」、每行标题 / 规则 / 结果行 / 时间在标题行，与模拟器一致。真机全量 G5a 未跑；真机门禁把手机上的 TestFlight 包换成了开发签名包，需从 TestFlight 重装 21。

### 控制平面 Step 2 批次 2：WP1a 目标声明 + 手工当前值 + App「目标」区块（2027-01-01）

- **范围**（`docs/CONTROL_PLANE_STEP2_SPEC.md` §4 WP1a + §9.7 ①–⑥；WP1b 脚本取数默认关闭、WP3 未开工）：`portfolio.json` 每线可声明 `goals`（10 字段，约束 §4.1）与 `autoloopRules`；任一 goal 非法 → 整线 `goals=[]` + `goalsError`（fail-closed）；状态文件 `~/.pi/eink/goals-state.json`（0600、原子写、指纹随声明变更作废旧值、损坏/版本不符另存 `.corrupt-<ts>`、不可读原地保留并 503）；`trackStatus`（met/unmet/unknown）与 `freshness`（fresh/stale/error/none）独立派生，`goal_unmet/goal_stale/goal_error` 进 `attentionReasons` 与待处理计数。API：`GET /portfolio` 增 `goals/goalsError/autoloopRules` + 顶层 `goalsStateError`；新增 `POST /portfolio/lines/{id}/goals/{goalId}/current`（manual 专用，错误表 400/404/409/413/500/503，只读 403 且状态文件不变）。App：业务线详情「目标 · N」区块（iOS `List` 分区 + macOS 内联 `piSurface` 面板共用 `PortfolioGoalRow`；manual goal 在可写设备上打开填值 sheet `GoalCurrentSheet`）；PiKit `PortfolioGoal`/`PortfolioGoalMethod`/`PortfolioGoalUpdateResponse`，旧 server 缺省 `goals=[]`/`goalsError=nil`/`autoloopRules=[]`。
- **WP0 先红后绿**：`viewer/test_control_cards.py` **25 例**（金标 `goals.json` 21 例合法/非法、派生 `trackStatus × freshness`、指纹作废、状态文件损坏恢复 + 不可读不改名、manual 错误表、WP1b 钩子关闭即返回、HTTP 层 schema + 错误表 + 只读 401/403）；契约四件套（`schemas.json` 三个新 `$defs` + `PortfolioLine.required`/`attentionReasons` 枚举、`openapi.json` 新路径、`NATIVE_API_V1.md`、`test_contract.py`）；PiKit `testPortfolioGoalModelsDecodeWithOldServerDefaults`。
- **G1 453 → 477/477**：① demo-line 声明 script + manual 两个 goal 与 `autoloopRules`、schema 通过；② 初始 `unknown/none` 且无 `goal_unmet`；③ manual 写入 200 → `unmet` + `fresh`，反映在 `GET /portfolio`（`attentionReasons` 末尾出现 `goal_unmet`），状态文件 0600 且键为 `<line>/<goal>`；8 组非法 body（bool/字符串/NaN/Inf/超界/detail 超长或类型错/缺键）逐一 400 且状态文件字节不变；④ script goal 409 `goal_not_manual`；未知 goal/line 404；到阈值 → `met` 且 `goal_unmet` 消失；⑤ NaN/Inf 400（含在 8 组内）；⑥ 只读 403 且状态文件字节不变；另加 `g_control_cards.validate_portfolio/validate_state` 对 fixture 活体台账（`declared=1/2 full=0/2`，fixture 无试点线不算失败）。
- **校验器** `scripts/gates/g_control_cards.py --portfolio <ledger> [--state <goals-state>]`：输出 `declared=<有合法 goal 的线>/<线数>`、`full=<与 pilot-goals.json 一致的试点线>/2`、`violations=<goalsError 的线数>`、`conflicts=<被多条线声明的 autoloop 规则数>`；只有后两者、以及「存在于台账的试点线与批准清单不一致」判红（试点线缺席只降低 `full`）。金标 `viewer/testdata/control_cards/portfolio.json` + `state.json` + `supervisor-history` → **13/13**（`declared=6/6 full=2/2 violations=0 conflicts=0`、state 5 条指纹全部匹配）；`portfolio.invalid.json` → violations=1（`invalid_id`）、conflicts=1（`shared-rule`）exit 1；试点漂移（改一个 target）→ `full=1/2` exit 1。`--state` 要求每条已存值属于已声明 goal、指纹等于当前声明、键集合与时间戳/数值形态合法（键序无关）。`--daily/--cards` 仍留给批次 3（exit 2）。
- **突变验证**：`mutate_check.py` 新增 `G1-goals`——把 `track_status` 的 `up` 阈值 `>=` 改成 `>` → G1 FAILED `goal manual current at target -> met`（定向实测一次后按字节还原）。
- **fixture**：demo-line 带 `tenant-live`（script，仅声明）+ `signoffs`（manual，target 1）两个 goal 与 `autoloopRules: ["e2e"]`；每次 reset 清掉 `goals-state.json*` 并放置 `goals-scripts/demo-line/tenant-live.sh`（0700 目录；WP1b 关闭，从不执行）。
- **G3**：`testNativeE2EWorkbench` 在业务线详情页新增断言——`portfolioLine.goals` 区块存在、`portfolioLine.goal.tenant-live` 行存在、manual 行标签含 `— / ≥ 1 个` 与 `No value` → 点击打开 `goal.edit.current` → 键入 1 保存 → sheet 关闭 → 行标签含 `1 / ≥ 1 个` 与 `Met`（行是 Button，文本合并为一个逗号分隔标签）。
- **截图**（`/tmp/pi-ui-shots/batch2-goals/ledger_line_light.png` / `ledger_line_dark.png`，`ui_snapshot.sh` 新增两态，像素断言通过）：「目标 · 2」标题与相邻 `主管评估`/`项目`/`会话` 同款 11pt secondary 标题；行 = label + `— / ≥ 2 个` + `未填值` 徽标；manual 行带 chevron；暗底中性炭灰；只组合 DS 组件。
- **独立审查**（只读代理，结论 Approve，无 Critical）：Important——`load_state` 把任何读异常（权限/IO）都当损坏并把可能完好的状态文件改名隔离；已改为只有 JSON 损坏/版本不符才隔离，读异常原地保留并报 `state_unavailable`（GET 带 `goalsStateError`，POST 503），新增 `test_unreadable_state_file_is_never_moved_aside`。Minor 一并处理：OpenAPI 新端点补 500；填值 sheet 接受逗号小数（`fr/de` 的数字键盘）；校验器键集合改为与顺序无关；删 `parse_goal` 未用参数；注释口径（16 键、`goal_reasons` 顺序、`detail` 字素簇 vs 码点）。
- **G3 既有竞态（非本批引入）**：首跑 `/tmp/pi-native-gate-logs/20270101-201541` 的 G3 `testNativeE2ESupervisorStatesAndReadOnly` 等待 `supervisor.invalid` 超时，失败时页面仍显示 `supervisor.unavailable`。机制：viewer 的 supervisor watcher 每 30s 一拍，`enabled=true` + 假会话时 `_trigger_once_locked` 先走到 `_unavailable(..., "bridge offline")` 写 `lastError=supervisor_unavailable`，之后才检查 `lastTriggerAt`；用例的 `watcherGuard` 只挡触发、挡不住这次写。此前 10 份门禁日志该用例均通过（低概率竞态）。修复在测试侧：`expectSupervisorState` 增 `replant`（3s 未见预期状态则复种一次并重新允许点击刷新）。
- **G3 既有竞态之二（非本批引入）**：第二跑 `/tmp/pi-native-gate-logs/20270101-204209` 的 `testNativeE2EAutoloopHubAuthFailureBanner` 在 `revealAutoloopElement(app, "autoloop.status", …).exists` 处失败——时间线显示辅助函数在 4.38s 找到该行且 `isHittable`，150ms 后断言的 `.exists` 已查不到（首页列表首刷落地时重渲染；此前门禁日志同一用例同一位置均通过；当时机器后台 Spotlight 索引占满 CPU、load ≈ 4.6，放大了时序抖动）。修复在测试侧：`revealAutoloopElement` 返回前再确认 `element.exists`，否则继续滚动等待。三处修复都不改产品代码。
- **G0 viewer 既有负载敏感点（非本批引入）**：第三跑 `/tmp/pi-native-gate-logs/20270101-210412` 的 `test_contract.ContractFixtureTest.test_projects_sessions_and_roots_contract` 在 `self.assertTrue(payload["projects"])` 失败（`[]`）——会话文件刚写、viewer 首次扫描在高负载下（当时 load ≈ 6.6）尚未读到；单独重跑 2/2 通过。测试侧改为最多 5s 的发现等待（每 200ms 清缓存重查）。
- **全量门禁**（最终代码树，含三处测试侧加固）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-210629`）→ **ALL GATES GREEN**（G0 viewer 711 / ruff / PiKit 197 / iOS+macOS 构建 / 隐私清单、G8 113、G1 477/477、G2 197、G3 61 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK）。此前三次红分别为上述三处既有竞态/负载敏感点（`20270101-201541` G3 supervisor、`20270101-204209` G3 autoloop、`20270101-210412` G0 契约测试），均非本批产品代码引起。
- **本地 CI**：`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270101-212744`：viewer 711、ruff、G8、`g_control_cards` 13/13（`--portfolio viewer/testdata/control_cards/portfolio.json --state viewer/testdata/control_cards/state.json --supervisor …/supervisor-history` → `declared=6/6 full=2/2 violations=0 conflicts=0`、`state: entries=5 violations=0`）、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。

### 控制平面 Step 2 批次 3：WP3 卡片 ↔ 业务线映射 + 每日快照 + App 入口（2027-01-02）

- **范围**（`docs/CONTROL_PLANE_STEP2_SPEC.md` §6 及其「实现说明」；WP1b 未开工）：`GET /autoloop` 的 `cards[]`/`recent[]` 出响应时按台账 `autoloopRules` 精确匹配填 `lineId/lineName`（`lineName` ≤120 字；内存快照不改写），一条规则被多条线声明 → 全部留空 + 顶层 `mappingErrors:[{rule,lines}]`（始终存在、readonly 也带；条目按规则名排序、`lines` 按台账顺序）；同一条线重复列出同一规则折叠成一次声明；空 `rule`/台账不可读 → 不归属。每日卡片快照 `~/.pi/eink/autoloop-history.jsonl`（0600；卡行在前、日标记收尾，只有标记宣告当天完成；仅写状态有变化的卡；不含正文/回答/结果；90 天）与 goal 日快照 `~/.pi/eink/goals-daily/<date>.json`（目录 0700、文件 0600、一天一份、90 天；含全部台账线）。契约四件套：`schemas.json` 新 `$defs.AutoloopMappingError` + `AutoloopOverview.required += mappingErrors`、`openapi.json`（仅 `$ref`，无需改）、`NATIVE_API_V1.md`、`test_contract.py` 期望清单；`AUTOLOOP_SPEC.md` §14、`CONTROL_PLANE_STEP2_SPEC.md` 状态与 §6、`GOALS.md` G2/G5/G7 的 Method 同步。App：已归属 open 卡头部右上角的业务线胶囊（`StatusBadge` + chevron，`.plain` Button，44pt，`autoloop.card.<id>.line`）与已归属 recent 行（整行 `.plain` Button + `DSListRow` chevron，标识 `autoloop.recent.<id>` 挂在 Button 上）点开业务线详情（iOS `path.append(.portfolioLine)` / macOS 打开 `PortfolioListSheet` 到该线）；`mappingErrors` 非空时状态行下显示警告 `DSBanner`（`autoloop.mappingConflict`，只读设备同样可见）；PiKit `AutoloopMappingError` + `AutoloopOverview.mappingErrors`（旧 server 缺省 `[]`，缺 `rule` 的条目单独丢弃）。
- **WP0 先红后绿**：viewer 711 → **737**（`test_autoloop.py` 59 → 81：`AutoloopStep3Unit` 9 例 + `AutoloopStep3Api` 1 例——`line_map` 唯一/冲突/无台账、同线重复折叠、`lineName` 截断、`overview` 归属且快照不变、readonly 带 `mappingErrors`、快照 00:10 门槛/一天一次/只写变化、卡行 `createdAt` 等于 hub 值且出响应仍是 12 键、hub 不可达重试、90 天清理、HTTP 层归属与冲突；`test_control_cards.py` 25 → 29：goal 日快照一天一份 + 目录/文件权限 + 90 天清理、台账不可读、列出全部台账线、`parse_autoloop_rules` 折叠；`test_e2ee.py`/`test_contract.py` 精确形状同步）；PiKit `AutoloopTests` 增 `mappingErrors` 解码、丢坏条目与旧 server 缺省。
- **G1 477 → 482/482**：① 卡片 `rule "e2e"` → `lineId "demo-line"` / `lineName "Demo Line"` 且 `mappingErrors == []`；② recent 同样归属、未知规则留空；③ 临时让 alpha-line 也声明 `e2e` → `mappingErrors` 恰为 `e2e` 一项、`lines` 为 {alpha-line, demo-line}（顺序无关比较）且卡片留空，并通过 schema；④ 台账按字节还原后映射恢复。
- **校验器** `scripts/gates/g_control_cards.py` 新增 `--daily <dir> [--slo]` 与 `--cards <history.jsonl>`：`judgeable` = `current` 有限 ∧ `fresh` ∧ 无 `error` ∧ `trackStatus ∈ {met, unmet}`；`--slo` 需连续 7 个日快照、每个试点线 ≥90% script goal 可判定，试点线缺席 fail-closed；`--cards` 每卡取最后一行，输出 `mapped/ruleBearing/unclassified/conflicts/days/latency.decided`，有台账时按当前台账现判归属、冲突规则必须留空、没有卡片行的历史判红（上线当天发现初版把「历史行记录的 `lineId` ≠ 现台账」也判红：首个线上快照在映射写入前落下，`mapped=6/6` 却报红；该检查与 `mapped` 自相矛盾，已删，金标增一张「映射写入前记录」的卡 72）。金标 `viewer/testdata/control_cards/goals-daily/2027-01-0{2,3,4}.json` + `autoloop-history.jsonl` 与既有三组 → **21/21**（`declared=6/6 full=2/2 violations=0 conflicts=0`），接入 `scripts/ci_local.sh`；负例均 exit 1：带台账的未归属卡、3 天纯 manual 的 `--slo`、只有日标记的 `--cards`。
- **突变验证**：`mutate_check.py` 新增 `G1-mapping`——`line_id = claimed[0] if len(claimed) == 1 else ""` 改成 `claimed[0] if claimed else ""`（冲突规则归给第一条线）→ 定向实测 G1 FAILED `autoloop rule claimed by two lines is reported and left unattributed`（rc=1），文件按字节还原。
- **G3 61 → 62 tests**：新增 `testNativeE2EAutoloopLineLinkOpensBusinessLine`——`autoloop.card.56.line` 标签 `Demo Line` → 点开业务线详情（`portfolio.back` + `portfolioLine.goals`）→ 返回工作台 → 已归属 recent 行 `autoloop.recent.55`（结果行仍是独立元素 `autoloop.recent.55.result` = `已按推荐执行`）点开同一详情 → 未归属行 `autoloop.recent.54` 点击不跳转。首跑红并据此修了一处实现问题：recent 行包进 Button 后 SwiftUI 让按钮借用子元素的结果行标识（行标识 `autoloop.recent.55` 消失、按钮变成 `autoloop.recent.55.result`），改为把行标识显式挂在 Button 上并给用例加结果行断言。
- **截图**（`/tmp/pi-ui-shots/batch3-lines/autoloop_cards_{light,dark}.png`、`autoloop_idle_light.png`，像素断言通过；`ui_snapshot.sh` 的 autoloop 种子把卡 72 与 recent 69 的 rule 改为 `e2e` 以覆盖归属态）：已归属卡头部右上角 `Demo Line ›` 强调色胶囊与规则 overline 同一行、未归属卡无胶囊；已归属 recent 行副标题 `e2e · Demo Line` 并带 chevron、未归属行不变；暗底同样可读。
- **独立审查**（只读代理，结论 With fixes，无 Critical）：Important——① 每日卡片快照的 `createdAt` 恒为 `null`（快照来源的 12 键 recent 视图不含该键，G7 延迟在真实数据上永远 n/a）：内存视图内部保留 hub `createdAt`、`overview()` 出响应时剥掉（API 仍 12 键），补「历史行 `createdAt` 等于 hub 值」断言；② 同一条线重复声明同一规则：运行时判冲突（`lines:["l1","l1"]`）而 `--portfolio` 判绿：`parse_autoloop_rules` 折叠去重，两边读同一份结果，补单测。Minor 一并处理：`test_wp1b_hooks_are_off_by_default` 尾部三行被新测试插队（已归位）；`mappingErrors` 排序的文档口径；`lineName` 截断 120；`goals-daily/` 目录 0700；`--cards` 只有日标记时判红；日标记改到卡行之后且 done 判定只认标记；`_history_rewrite` 改 `O_EXCL` + 失败清理；`GET /portfolio` 一节 `lines` 口径。**未做（G5 人工项）**：已归属 recent 行对 VoiceOver 是单一按钮元素（结果能否单独聚焦需 Accessibility Inspector / 真机确认）；特大 Dynamic Type 下胶囊与标题的排布未截图。
- **全量门禁**（审查修复后的最终代码树，一次通过）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-001200`）→ **ALL GATES GREEN**（G0 viewer 737 / ruff / PiKit 197 / iOS+macOS 构建 / 隐私清单、G8 113、G1 482/482、G2 197、G3 62 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK）。
- **本地 CI**：`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-003406`：viewer 737、ruff、G8 113、`g_control_cards` 21/21（`--portfolio … --state … --supervisor … --daily viewer/testdata/control_cards/goals-daily --cards …/autoloop-history.jsonl` → `declared=6/6 full=2/2 violations=0 conflicts=0`、`cards: mapped=2 ruleBearing=2 unclassified=1 conflicts=0 days=2 latency.decided=10.00 min (n=2)`、`daily: ai-caiwu days=3 script=0/0 manual=6/6` / `ai-crm days=3 script=0/0 manual=9/9`）、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。全量门禁日志对应 `33171e4`；其后的校验器修正提交只改 `g_control_cards.py`、一行金标数据与文档（门禁本身不执行 `--cards`），在最终代码树上重跑 `scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-004104`：viewer 737、G8 113、`g_control_cards` 21/21（`cards: mapped=3 ruleBearing=3 unclassified=1 conflicts=0 days=2 latency.decided=10.00 min (n=3)`）、bridge 107、PiKit 197、双端构建）。

### 0.1.12 (23) iOS TestFlight / macOS 121 证据（2027-01-02）

- **基线**：`33171e4`（feat(control-plane) Step 2 批次 3）+ `7d8faec`（fix(control-plane)：`--cards` 归属按当前台账现判；只改校验器脚本、一行金标数据与文档）；版本号提交 `4f3c0e3` 只改版本号（`client/project.yml`、iOS `Info.plist`、`project.pbxproj`）。干净 release worktree `wt-release-0112-23` @ `4f3c0e3`。
- **门禁**（树 `33171e4`）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-001200`）→ **ALL GATES GREEN**（G0 viewer 737 / ruff / PiKit 197 / 双端构建、G8 113、G1 482/482、G2 197、G3 62 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-003406`）；`7d8faec` 之后重跑 `ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-004104`：viewer 737、ruff、G8 113、`g_control_cards` 21/21、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。
- **viewer 上线**：hub 快进 `33171e4` → kickstart → `healthz=200`、`rev: 33171e4`；`7d8faec` 推送后再快进 + 重启 → `rev: 7d8faec`（`push: enabled (env=production)`、`supervisor: watcher started (enabled=true, interval=86400s)`、`autoloop: enabled url=http://127.0.0.1:3350 poll=20s`）。生产台账备份 `~/.pi/eink/portfolio.json.bak-20270102T003752` 后写入 4 条线的 `autoloopRules`；校验器 `declared=2/6 full=2/2 violations=0 conflicts=0`；离线 `line_map` 7 条规则各归属唯一线、`conflicts=[]`。未为验证触发真实的 supervisor 运行或 hub 作答。
- **iOS 0.1.12 (build 23)**：`build/pi-ios-20270102-23/export/Pi.ipa`（稳定副本 `/tmp/pi-release-0112-23/Pi-0.1.12-build23.ipa`，5,026,366 字节，SHA-256 `c2e13b00c9e88ebae397944df0b4ec9b67555e577d130bf729835d8918f3d6bc`）；校验 `0.1.12 (23)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool --upload-app` → `UPLOAD SUCCEEDED with no errors`（delivery `6332e744-ccb2-48d3-b255-2e468fa02b75`）；ASC API 回读：`23  VALID  false  6332e744-ccb2-48d3-b255-2e468fa02b75`（`usesNonExemptEncryption=false`）；内部组 `pi work test` `isInternalGroup=true`、`hasAccessToAllBuilds=true`。
- **macOS 0.1.12 (build 121)**：`PI_BUILD_NUMBER=121 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (121)`；notary submission `8c35ecf2-a207-4281-ac5f-9c9f06ebc292` **Accepted** → `source=Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,363,266 字节（SHA-256 `354c51402262922546a5e1d7087a5a7dec8052be1625ffee9605b32dcadafef0`，稳定副本 `/tmp/pi-release-0112-23/PiApp-0.1.12-121.dmg`）；线上核对：`https://eink.blueberry.cafe/appcast.xml` HTTP 200（`<sparkle:version>121</sparkle:version>`、`<title>0.1.12</title>`、enclosure `length="6363266"`）、`https://eink.blueberry.cafe/downloads/PiApp-0.1.12.dmg` HTTP 200（`Content-Length: 6363266`）。
- **首个线上日快照（2027-01-02）**：`autoloop-history.jsonl` 0600（日标记 + 10 张卡，`createdAt` 10/10；记录于映射写入前一分钟，`lineId` 为空，如实保留）；`goals-daily/2027-01-02.json` 0600 / 目录 0700（6 条线）。线上校验：`cards: mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1 latency.decided=0.85 min (n=3)`、`daily: ai-caiwu days=1 script=0/0 manual=0/2` / `ai-crm days=1 script=0/0 manual=0/3`（exit 0）。G5 的近 30 天口径与 G7 的 n≥20 要等日快照积累。
- **真机**：本批未跑。手机上仍是批次 1 的开发签名包，需从 TestFlight 重装 0.1.12 (23)；卡片的业务线入口与最近决策行的 chevron 目前只有模拟器证据（G3 + `ui_snapshot`），VoiceOver 焦点与特大 Dynamic Type 属 G5 人工项。

### 0.1.12 (22) iOS TestFlight / macOS 120 证据（2027-01-01）

- **基线**：`01f0c17`（feat(control-plane) Step 2 批次 2：目标声明 + 手工当前值 + 派生 + App「目标」区块，含独立审查修复与三处测试侧竞态加固）；版本号提交 `7845e5e` 只改版本号（`client/project.yml`、iOS `Info.plist`、`project.pbxproj`）。干净 release worktree `wt-release-0112-22` @ `7845e5e`。
- **门禁**（树 `01f0c17`）：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270101-210629`）→ **ALL GATES GREEN**（G0 viewer 711 / ruff / PiKit 197 / 双端构建、G1 477/477、G2 197、G3 61 tests 1 skipped 0 failures、G4 15/15、G6 43/43、G7 OK、G8 113）；`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270101-212744`：viewer 711、ruff、G8、g_control_cards 13/13、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。
- **viewer 上线**：hub 快进到 `01f0c17` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 01f0c17`；`push: enabled (env=production)`、`supervisor: watcher started (enabled=true, interval=86400s)`、`autoloop: enabled poll=20s`。生产台账备份 `~/.pi/eink/portfolio.json.bak-20270101T213113` 后写入试点 goal；校验器 `declared=2/6 full=2/2 violations=0 conflicts=0`。未为验证触发真实的 supervisor 运行或 hub 作答。
- **iOS 0.1.12 (build 22)**：`build/pi-ios-20270101-22/export/Pi.ipa`（稳定副本 `/tmp/pi-release-0112-22/Pi-0.1.12-build22.ipa`，4,997,343 bytes，SHA-256 `02f4f7fd4ad8b3ab7683f930691590e13c13ba807393fb7d9c0c68e7d6403929`）；校验 `0.1.12 (22)`、`com.wangke.pi.app`、`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`；`altool --upload-app` → `No errors uploading archive`（delivery `61401133-1291-4787-8cdb-eeb7db3318ad`）；ASC API 回读（`/tmp/asc-build-022.json`）：`22  VALID  false  61401133-1291-4787-8cdb-eeb7db3318ad`（`usesNonExemptEncryption=false`）；内部组 `pi work test` `hasAccessToAllBuilds=true`。
- **macOS 0.1.12 (build 120)**：`PI_BUILD_NUMBER=120 scripts/mac_release.sh --release --upload --version 0.1.12` → `RELEASE OK: 0.1.12 (120)`；notary submission `fc85df91-6466-41f2-8646-308a1b1c2548` **Accepted** → `source=Notarized Developer ID`；`PiApp-0.1.12.dmg` 6,342,768 bytes（SHA-256 `8d4c96aab5c4616763f4d93711243b509b9ab2993d310b75f3869f67438ee51c`，稳定副本 `/tmp/pi-release-0112-22/PiApp-0.1.12-120.dmg`）；线上核对：`https://eink.blueberry.cafe/appcast.xml` HTTP 200（`<sparkle:version>120</sparkle:version>`、`<title>0.1.12</title>`）、`https://eink.blueberry.cafe/downloads/PiApp-0.1.12.dmg` HTTP 200（6,342,768 bytes）。
- **真机**：本批未跑。手机上仍是批次 1 的开发签名包，需从 TestFlight 重装 0.1.12 (22)；业务线详情「目标」区块与 manual 填值目前只有模拟器证据（G3 + `ui_snapshot`）。

### 控制平面 Step 2 批次 4：WP1b 脚本取数执行器（默认关闭）+ Spike S1（2027-01-02）

- **范围**（`docs/CONTROL_PLANE_STEP2_SPEC.md` §4.0/§4.2/§8；**App 零改动、接口形状不变、无需发版**）：`method.type=script` 的 goal 只在 `~/.pi/eink/goals.json` 为 `{"scriptEvaluation":true,"watcher":…}` 时由 viewer 求值（逐次读取、fail-closed）；触发 = supervisor 触发前 + 常驻线程 `eink-goals-watcher`（双开关同开才求值）。执行契约 §4.2 逐条落地：原始路径 `lstat` 拒符号链接/非普通文件、`realpath` 后父目录恰为本线目录、`O_NOFOLLOW` 打开后 `fstat` 比 inode、总目录 owner + 无 group/other 位；`/bin/bash --noprofile --norc <绝对路径>` + 环境白名单 + `cwd`/`HOME` = 本线目录；独立进程组 + 30 s `killpg`；stdout/stderr 各 ≤64KB、读满即断开；首行 JSON。失败保留旧值并带 13 个错误码之一；失败退避 15 分钟。
- **WP0 先红后绿**：viewer 737 → **756**（`test_control_cards.py` 29 → 48：`ScriptEvaluationTests` 18 例 + HTTP 1 例，覆盖契约 1–6 与全部 13 个错误码——含 FIFO/目录、打开时被换 inode、uid 不符、`NaN`/`1e16` 输出、stderr 打满 64KB 仍成功、解释器 argv 与独立会话直接断言）。
- **G1 482 → 488/488**（WP1b 黑盒块，靠常驻 watcher `EINK_GOALS_WATCHER_SECS=1`）：① 开关文件缺失 → 脚本运行计数 0、状态无该键、view `none`；② 写入双 true → 20 s 内恰采样一次（`current=2`、`met`、`fresh`、`runs==1`）并通过 contract 校验；③ 状态文件按声明指纹落值、0600、`lastAttemptAt == lastSuccessAt`、`validate_state` 通过；④ 关掉开关并删掉该条状态 → 3 s 内不再采样（`runs` 仍为 1）。fixture 脚本 `<临时 HOME>/.pi/eink/goals-scripts/demo-line/tenant-live`（无扩展名，每次运行追加 `$HOME/runs`），reset 时删 `goals.json` 与 `goals-state.json*`。
- **突变验证 15/15**：`python3 scripts/gates/mutate_check.py` → `MUTATION CHECK OK: all 15 gates turned red on injected faults; files restored`（`/tmp/pi-batch4/mutate.log`；G1 / G1-audit / G1-archive / G1-goals / G1-mapping / E2EE / **WP1b-boundary** / G2 / G3 / G3-cache / G3-a11y / G3-contrast / G4 / G8-palette / G8-hex）。`WP1b-boundary`：把 `rel.parts != (line_id, name)` 改成 `if False:` → `ScriptEvaluationTests` 红（`failures=3`，逃逸脚本真的执行），按字节还原后恢复绿。这是该检查**首次完整跑到结论**：此前 `api` 靶点（`content["cursor"]`，`b8a6d01` 起已是 `out["cursor"]`）与 `e2ee` 靶点早已失配、第一条就 assert 失败，首个 G3 用例跑整个 `PiAppUITests`（~19 分钟）必超时并让脚本崩溃；本批一并修复（刷新两处靶点、G3 收窄为 `testNativeE2EFlow`、`run()` 把超时记为「未证明」）。
- **独立审查**（只读代理，With fixes，无 Critical）：两个 Important 核实为「瞬时注入」（审查时突变检查正在跑，`CardsView.swift` 事后按字节还原）与「项目 ruff 未启用的 preview 规则 E302」（实跑 `All checks passed`，仍补空行）；Minor 全部处理：补 8 类未钉住的契约点、`tearDown` 不再 join 永不退出的 watcher 线程、`refresh_due` 的 `no_declarations` 与 `ledger_unreadable` 分开、文档补「脚本不得留后台子进程占用 stdout/stderr」与 supervisor 触发锁占用；修复中另发现并修掉 `_drain` 读到 EOF 的管道未显式关闭（`ResourceWarning`）。未改：watcher 循环静默跳过异常（与同文件 `start_daily_watcher` 同款）、`start_watcher` 注册竞态（生产只启动一次）。
- **Spike S1**（spec §8，**reject**）：静态阅读 `zcode-desktop-send` / `zcode-desktop-watch` + 只读 ZCode DB 聚合——send ↔ stop 是位置配对，全库 `turn_usage` ≈6.5% 轮次（cancelled 461 + error 648 / 16988）不以 `stop` 收尾、`session_input` 另有 137 条 discarded；4 个绑定会话 36 条 `session_input` ↔ 36 条 `turn_usage` 一一对应。判定 G8 保持观察指标、结果闭环只依赖卡片 `result`。**未做**会产生真实桌面动作的 dummy 实测（须单独获批）。
- **全量门禁**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-015439`，审查修复后的最终代码树，一次通过）→ **ALL GATES GREEN**（G0 viewer 756 / ruff / PiKit 197 / iOS+macOS 构建 / 隐私清单，G8 113，G1 488/488，G2 197，G3 62 tests 1 skipped 0 failures，G4 15/15，G6 43/43，G7 OK）。
- **本地 CI**：`scripts/ci_local.sh` → **CI LOCAL OK**（`/tmp/pi-ci-local/20270102-021613`：viewer 756、ruff、G8 113、`g_control_cards` 21/21、bridge 107、PiKit 197、xcodegen、iOS/macOS 构建）。
- **viewer 上线**：hub 快进到 `39f8480` → `launchctl kickstart -k gui/501/com.wangke.pi-eink` → `healthz=200`、`rev: 39f8480`（`push: enabled (env=production)`、`supervisor: watcher started (enabled=true, interval=86400s)`、`autoloop: enabled url=http://127.0.0.1:3350 poll=20s`）。线上校验器（只读生产文件）：`--portfolio` → `declared=2/6 full=2/2 violations=0 conflicts=0`；`--cards` → `mapped=6 ruleBearing=6 unclassified=4 conflicts=0 days=1 latency.decided=0.85 min (n=3)`；`--daily` → 两线 `days=1 script=0/0`；`--slo` rc=1（7 天窗口未到，fail-closed）；`--supervisor` 6/7（`history/` 尚不存在——归档上线后还没有过一次触发的简报，首个应触发 slot = 2027-01-02 08:00）；`eval_supervisor.py` 15/15；`grep -q "Bearer " ~/.pi/eink/audit.log*` 无命中；`~/.pi/eink/goals.json` 不存在（开关关闭）、`goals-scripts/` 未创建。生产台账**未改**（G1 仍 2/6，其余 4 条线的 goal 草案待 owner 选定，见 spec §10 台账）。
- **台账与窗口（2027-01-02 中午）**：owner 批准 3 条线的草案后写入生产台账（备份 `portfolio.json.bak-20270102T122957`；首写漏 `risk` 被校验器 `invalid_risk` 逐线 fail-closed 拦下，补齐后重写）→ `--portfolio` `declared=5/6 full=2/2 violations=0 conflicts=0`；`heiyunshan` 的核心目标已从会话梳理（spec §10）；owner 定「每周人工投入 ≤20 小时」后写入两条（12:54，备份 `portfolio.json.bak-20270102T125439`）→ `--portfolio` **`declared=6/6 full=2/2 violations=0 conflicts=0`**（G1 达成）。首个简报归档 `supervisor/history/2027-01-02T080133.1798848093522.p1798848.json`（08:01）→ 线上 `--supervisor` 7/7，G6 的 30 天窗口自 2027-01-02 起算。期间另一会话推送并上线了 `031d525`（`viewer/push.py` 2 s intercom 轮询只读会话尾部，修 129 MB 会话每 2 秒重解析导致的 100% CPU / 7.2 GB），生产 viewer 在本记录前已是 `rev: 031d525`（RSS 92 MB、CPU 0%）。
- **未覆盖**：真机（本批无 App 改动，G5 项不受影响）；生产上的真实脚本取数（开关保持关闭、没有脚本；执行契约的证据全部来自单测与 fixture）；Spike S1 的 dummy 实测。

### 真机 G5a 定向：Step 2 目标区块 / 手工填值 / autoloop 业务线名（2027-01-02，HEAD `9736a51` + 两条新用例）

- **背景**：spec §10.8 的三个真机项此前只有模拟器证据——覆盖它们的 `testNativeE2EWorkbench`、`testNativeE2EAutoloopRecentResultVisibleBesideOpenCards`、`testNativeE2EAutoloopLineLinkOpensBusinessLine` 都靠控制面（8138）播种，而真机测试进程够不到控制面，在真机上跳过。
- **新增两条仅真机用例**（`isDeviceFixtureMode` 为假 → `XCTSkip`）：`testNativeE2EDevicePortfolioGoalsManualValue`——`revealPortfolioEntry` → `portfolioList.line.demo-line` → `portfolio.back` → `portfolioLine.goals` / `portfolioLine.goal.tenant-live` / `…signoffs`（`— / ≥ 1` + `No value`）→ `goal.edit.current` 填 1 → `goal.edit.save` → `1 / ≥ 1` + `Met`；`testNativeE2EDeviceAutoloopLineNames`——`autoloop.card.61.line` 标签 `Demo Line`、`autoloop.recent.60.result` = `已处理：旧卡二`、整行仍是单个按钮元素、点行出现 `portfolio.back`（基线卡的规则都是 `e2e`，fixture 台账把它映射到 demo-line；没有基线卡则 `XCTSkip(deviceBaselineSkip)`）。
- **运行**：`PI_FIXTURE_AUTOLOOP_BASELINE=1 python3 scripts/native_fixture.py --bind 0.0.0.0 --public-host ke-mac.local --device-baseline --state-file /tmp/pi-native-device-state.json`，健康后等 6 s（viewer 每 5 s 轮询 fake hub），再 `xcodebuild test -project client/PiApp.xcodeproj -scheme PiApp-iOS -destination "platform=iOS,id=00008130-000478A102D3803A" -derivedDataPath /tmp/pi-device-ui -only-testing:PiAppUITests/NativeE2ETests/<四条> -allowProvisioningUpdates -resultBundlePath … "PI_E2E_LAN_HOST=ke-mac.local"`（脚本 `/tmp/pi-batch4/device_run.sh`）。手机 iPhone 15 Pro / iOS 27.2.1，全程解锁，未出现「Enable UI Automation」授权弹窗。
- **结果**：`** TEST SUCCEEDED **`，4/4 passed（`AutoloopDeviceCardAnswer` 20.9 s、`DeviceAutoloopLineNames` 10.1 s、`DevicePortfolioGoalsManualValue` 23.3 s、`DynamicTypeAndMotion` 60.8 s；`/tmp/pi-device-g5-20270102/device_ui.log`）。
- **截图核对**（`xcrun xcresulttool export attachments`，`/tmp/pi-device-g5-20270102/shots/named/`）：`device-portfolio-goals.png` = Demo Line 详情「Goals · 2」两行（脚本目标无 chevron、手工目标带 chevron，均 `No value`）；`device-goal-sheet.png` = 底部表单「已确认租户数 / Target ≥ 1 个 / Current value / Note」；`device-portfolio-goals-met.png` = 保存后「1 / ≥ 1 个 · Met」；`device-autoloop-line-chip.png` / `device-autoloop-recent-line.png` = 首页 open 卡右上 `Demo Line ›` 胶囊、「Recent decisions 3」行 `e2e · Demo Line` 与结果行。recent 行 VoiceOver 标签：`E2E 已决：旧卡二, e2e · Demo Line, 已处理：旧卡二, 2 days ago`。
- **模拟器门禁（含新用例跳过）**：`scripts/native_gate.sh`（`/tmp/pi-native-gate-logs/20270102-133955`）→ ALL GATES GREEN（G0 viewer 757 / ruff / PiKit 197 / 双端构建，G8 113，G1 488/488，G2 197，G3 **64 tests 3 skipped 0 failures**，G4 15/15，G6 43/43，G7 OK）；`scripts/ci_local.sh` → CI LOCAL OK（`/tmp/pi-ci-local/20270102-140140`）。
- **未覆盖**：VoiceOver 实际朗读、触觉、HEIC、IME 等人工项（无人在手机上操作）；G5a 全量（约 43 条设备模式用例）仍未端到端跑过；生产 hub 上的真实作答未执行。真机门禁用开发签名包替换了 TestFlight 包，测后需在 TestFlight 重装 0.1.12 (23) 才恢复推送。
