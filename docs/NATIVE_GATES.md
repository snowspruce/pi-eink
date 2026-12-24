# Native client machine gates (G0–G6)

> 规则：**先有可执行门禁（红），再写/改功能（绿）**。任何“已完成 / 已通过 / 可用”的结论
> 必须来自本文件定义的命令与机器断言；coding agent 的口头总结、模型读截图、一次性 curl
> 只能作为线索，不能作为验收证据。真实手感/IME/签名/无障碍/商店等机器不可证部分单独列为
> **G5 人工门禁**，不得声称机器证明。

## 门禁矩阵

| Gate | 检查 | 命令 | 阈值/断言 | 产物 |
|---|---|---|---|---|
| G0 | 现有 Web/e-ink 回归 + 静态检查 + Swift 包单测 + plist 能力断言 + iOS/macOS 编译 | `scripts/native_gate.sh` 内 G0 段 | viewer `unittest discover` 全过；`ruff check viewer/` 无错；`client/PiKit swift test` 全过；iOS/macOS plist 均有 `piapp` scheme，iOS 有 `UIBackgroundModes=fetch` 与 `BGTaskSchedulerPermittedIdentifiers=com.wangke.pi.app.refresh`；两个 `xcodebuild build` 输出 `BUILD SUCCEEDED` | `$LOGDIR/g0_*.log` |
| G1 | 真实 `viewer/server.py` 子进程 + 确定性 fake bridge/JSONL 的黑盒 API 契约 | `python3 scripts/gates/g1_api_e2e.py --state-file <state>`（由 gate 脚本启动 `scripts/native_fixture.py`） | 201 项断言全过：401/pair/`devices.json` 0600、devices 列表/撤销/caps 切换、pair 限流 429、只读 caps 403、projects/sessions、snapshot 类型/schema、图片字节、分页、suggest/history/queue/bglog（含 `qedit` 转发 `i`+`text`）、SSE snapshot→update→id 递增→`Last-Event-ID` 重连、ask/approval/queue/bg 卡片、动作表单精确到达 fake bridge、文本/图片发送、400/413 错误、projects 分页/搜索/hidden/tempSessions/sessionIds、project roots 配置校验与持久化 | `g1_api_e2e.log` |
| G2 | PiKit 跨进程集成（真实 HTTP + SSE，不用 `URLProtocol` mock） | gate 脚本注入 `PIKIT_E2E_*` 后 `cd client/PiKit && swift test` | `APIClientIntegrationTests` 全部真实往返通过（health/me/projects 分页/搜索/tempSessions/roots 配置/sessions/snapshot/messages/imageData/events 增量/重连/sendMessage/action/queue/suggest/history/enterProject/resumeSession/devices）；普通无 env 的 `swift test` 仍全绿（18 条集成测试 skip） | `g2_pikit_integration.log` |
| G3 | iOS Simulator XCUITest 端到端（真实 viewer+fake bridge） | `xcodebuild test ... -only-testing:PiAppUITests` | 两个用例：（a）`testNativeE2EFlow`：配对态启动 → Home 项目 `demo` → 会话列表 → Session `HelloNativeE2E` 可见 → `session.share` 与 `msg.share.m2` 存在 → 控制面追加消息后 UI 出现 `SSE_UPDATE_MARKER` → 输入发送后 fake bridge 收到 `say` 且 UI 出现消息 → approval 点击后 bridge 收到 `approve` → ask 选 Option A 提交后 bridge 收到 `answer`（`answers` 解析断言）→ 设备 caps 切换/撤销确认 → 图片队列项空文本编辑 `qedit`；（b）`testNativeE2EDeepLink`：`PI_E2E_DEEPLINK=piapp://session/<sid>` 启动后直接渲染 transcript 与 composer | `g3_ui.log` + xcresult |
| G4 | 生产反向隧道/TLS 门禁 | `python3 scripts/gates/g4_tunnel.py` | 公网 `/api/v1/health`、`/healthz`、`/api/v1/me`、projects、sessions、snapshot schema、SSE 首帧（Content-Type + snapshot + id）全部断言通过；token 不落日志 | `g4_tunnel.log` |
| G5a | **真机自动化门禁**（物理 iPhone + Mac 局域网 fixture） | `scripts/native_device_gate.sh` | 2 个 XCUITest 真机用例通过：（a）`testNativeE2EDeepLink` 深链直接进入会话；（b）`testNativeE2EFlow`：Home 临时会话/项目 → 新建会话按钮 → 会话 `HelloNativeE2E` → `session.share`/`msg.share.m2` 存在 → approval 允许后卡片消失 → ask 提交后卡片消失 → bg 日志 sheet → 输入发送后消息出现 → 后台/前台 → 横竖屏；App 通过 mDNS `<LocalHostName>.local` 访问 fixture，测试 runner 不走网络 | `device_ui.log` + xcresult |
| G6 | **真实 pi 进程 + 真实 `eink-bridge.ts` 端到端**（非 fake bridge，nested HOME 临时隔离，不调用 LLM） | `python3 scripts/gates/g6_real_bridge.py`（已纳入 `native_gate.sh`） | 29 项断言：真实 pi RPC 启动并注册 bridge/session/port；真实 viewer `/api/v1/sessions` live、snapshot 真实 model/thinking/context/messages/图片字节/cards 空；真实 bridge `/suggest` 返回 `/model` 等命令；`/queue` 空；错误契约 approve 无 pending→409、answer 未知问卷→404、qdel 不存在→404、stop idle→200、空 say→400；真实 SSE 首帧 + 追加真实 session 行后 update 且保留真实 bridge model；不创建 queue 文件/不触发模型调用 | `g6_real_bridge.log` |
| G5 | 人工门禁（不声称机器证明） | 真机清单 | 中文 IME 组合输入/键盘避让细节/相册选图 HEIC 压缩/触觉/弱网与蜂窝切换/连续使用稳定性/TestFlight 上传/无障碍/安全审查/商店审核 | 人工记录+录屏 |

## 确定性 fixture（G1–G3 共用）

`scripts/native_fixture.py` 启动一个**真实 viewer 子进程**（临时 `HOME`、临时
`EINK_PROJECT_ROOTS`、固定 master token `a*32`、固定 session id
`01a20000-0000-7000-8000-000000000001`、固定端口 viewer `127.0.0.1:8137` /
bridge+control `127.0.0.1:8138`），并启动 fake bridge 模拟 `/state`、`/queue`、
`/suggest`、`/bglog`、`/act/*`。它不触碰真实 `~/.pi/eink`、真实 session 或线上 viewer。

控制面（仅 fixture 端口）：
- `POST /__control/reset` 清空 actions/状态，重写 baseline session JSONL
- `GET /__control/actions` 读取并清空 fake bridge 收到的动作（`{action, fields, raw}`）
- `POST /__control/append {"role","text"}` 往 session JSONL 追加消息（触发 SSE update）
- `POST /__control/set {"idle","ask","queue","approval","bg",...}` 修改 runtime/cards

## 运行

```bash
# 全部 G0–G6（默认包含公网 G4；需要本机可访问 eink.blueberry.cafe）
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
- G4：用错误 token 跑 G4 → G4 必红

结果记录在本文件「执行记录」一节（每次门禁变更重新跑）。

## 当前状态（执行记录）

当前门禁状态（最新一轮 2026-12-24，命令 `scripts/native_gate.sh`，日志 `/tmp/pi-native-gate-logs/20261224-232431`；下表单数字以最新一轮为准）：

| Gate | 实际结果 | 证据 |
|---|---|---|
| G0 | PASS | viewer `Ran 417 tests ... OK`；`ruff` All checks passed；PiKit `Executed 100 tests, 0 failures`（其中 18 条真实集成测试无 env 时 skip）；iOS/macOS `xcodebuild build` 均 `BUILD SUCCEEDED`；iOS+macOS plist `piapp` scheme / iOS background 能力断言通过 |
| G1 | PASS | `G1 OK: 201/201 checks passed`（真实 viewer 子进程 + fake bridge，含 SSE update 与 Last-Event-ID 重连、动作表单、400/413/401、devices/caps/readonly/限流、qedit、projects 分页搜索/roots 配置） |
| G2 | PASS | 设置 `PIKIT_E2E_*` 后 `swift test`：`Executed 100 tests, with 0 failures`（18 条真实 HTTP/SSE 集成测试执行，不 skip） |
| G3 | PASS | 模拟器 `NativeE2ETests` 2 tests 0 failures（62.103s）：`testNativeE2EFlow`（Home 临时会话/Settings roots+设备行/caps 切换/撤销确认 → 项目→会话→share 按钮→SSE 追加→发送→approval→ask→图片队列项编辑 `qedit`）+ `testNativeE2EDeepLink`（深链直达会话） |
| G4 | PASS | `G4 OK: 10/10 checks passed`（公网 HTTPS health/me/projects/sessions/snapshot/SSE 首帧 + 旧 `/healthz`） |
| G5a | PASS | 真机 2 tests 通过（日志 `/tmp/pi-native-device-logs/20261224-231624`）：`testNativeE2EDeepLink passed (23.348s)`、`testNativeE2EFlow passed (34.490s)` |
| G6 | PASS | 真实 pi + real eink-bridge 端到端 `G6 OK: 29/29 checks passed` |
| 突变检查 | PASS | `python3 scripts/gates/mutate_check.py`：G1（api cursor 改类型）exit=1；G2（PiKit session snapshot 路径改坏）exit=1；G3（approval.approve identifier 改坏）exit=65；G4（错误 Bearer token）exit=1；全部自动还原，文件字节一致；`MUTATION CHECK OK` |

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
- 最新结果：`testNativeE2EDeepLink passed (23.348s)`、`testNativeE2EFlow passed (34.490s)` / `** TEST SUCCEEDED **`，日志 `/tmp/pi-native-device-logs/20261224-231624`（历史单测试记录：37.569s，`20261224-210814`）；
- 覆盖真机 UI 流程：深链 `piapp://session/<sid>` 直达会话；Home 临时会话/项目列表 → `project.demo` → `project.newSession` 按钮存在 → `session.SID` → 会话页 `HelloNativeE2E` → `session.share`/`msg.share.m2` 存在 → approval「允许」后卡片消失 → ask 选 Option A + 提交后卡片消失 → bg 日志 sheet 显示 `fixture bg log` → 输入 `from-ui-test` 发送后 transcript 出现 → 退后台再前台仍可输入 → 横屏/竖屏 composer 均可用；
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

### 尚未纳入机器门禁（G5 人工 / 后续）
- Web 移动端对齐剩余（尚未实现/未验证）：Workflow 富卡（完整 phase 树/每 agent 详情/3×3 点阵原生动画/5s 档/折叠）、subagent/bg/通知卡 parity 核对与补齐、代码块语法高亮、外部链接在浏览器打开/相机/Files/拖放。
- 前端 UI/UX 打磨：iPad/小屏/横屏/分栏自适应、触觉反馈、空态/错误态/视觉细节、内部反馈轮次；Light/Dark/Dynamic Type 已有基础但完整无障碍审查未做。
- 真机人工项：中文 IME 组合输入、键盘避让细节、相册选图 HEIC 压缩上传、触觉、弱网/蜂窝切换、连续长时间稳定性、长会话压测、iPad/小屏。
- 系统集成（功能尚未实现）：APNs 推送/通知动作/静默推送唤醒、Live Activities/灵动岛、Widgets、Share Extension（从其他 App 分享进 pi 会话）、Sparkle 自动更新/公证 DMG、macOS 侧栏/多窗口/窗口恢复/完整菜单快捷键。
- 后台刷新 `BGAppRefreshTask` 实际调度未验证（无 APNs 时由 iOS 决定时机）；macOS `ShareLink`/深链未手工验证。
- 无障碍 VoiceOver/Dynamic Type 全量审查、安全审查（日志脱敏/ATS 审计）、App Store 素材与审核、TestFlight 上传（IPA 已导出，暂缓）。
- 环境依赖：G4 需要本机可访问 `eink.blueberry.cafe`；G5a 需要物理 iPhone + 局域网。
- 新增功能必须先向 G1–G4/G6 或 G5 清单补失败断言（红），实现后再转绿；任何 PR/提交前跑 `scripts/native_gate.sh`（并记录日志路径）。
- 剩余工作分工、并行波次与工期见 `docs/NATIVE_CLIENT_PLAN.md` §剩余工作分工与最优开发计划。
