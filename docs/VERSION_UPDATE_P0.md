# 版本更新 P0 验收标准（2026-12-26）

> 目标：把「会话 bridge 热重载」升级为 App 端可见、可诊断、可批量执行的版本更新入口；区分 App/服务端/桥接协议三层版本，不伪装 App 自身商店更新。

## 范围

- **V1 bridge 协议声明**：bridge `/state` 输出 `protocol`（当前 2）与 `features`（`reload`/`suggestPaging`/`uiPrompt`/`spawn`/`image`/`queue`）；旧 bridge 缺字段。
- **V2 服务端版本总览**：`GET /api/v1/version` 返回 `apiVersion/viewerRev/bridgeProtocol/minAppVersion` 与每个运行中主会话的 `busy/protocol/features/legacy/canReload`。
- **V3 批量重载空闲会话**：`POST /api/v1/maintenance/reload-sessions`（full caps）重载所有 `legacy && !busy` 主会话（或显式 `ids`）；busy 返回 `skipped reason=busy` 且不调用 bridge；readonly 403。
- **V4 App 版本与更新入口**：Settings「版本与更新」显示 App 版本、服务端 rev、桥接协议、最低 App 版本警告（App 低于 `minAppVersion` 时 DSBanner）；旧会话数量与“重载全部空闲会话”按钮；重载结果/刷新状态；`sessionMaintenance` 保留单会话重载；模型弹窗旧 bridge 保留“重载此会话”。
- **V5 测试/文档**：schema/OpenAPI/NATIVE_API_V1/CHANGELOG/DESIGN；bridge/viewer/PiKit/G1/G3 断言。

## 非目标

- 不做 App 自动更新（iOS 仍需 App Store/TestFlight；macOS Sparkle 后续）；不自动 git pull / 更新 Mac 上的 pi-eink 源码（需部署脚本）；不整体切 RPC。
- 不打断运行中会话（busy 跳过并说明）；不自动 reload 所有会话（必须显式触发）。
- 不改变 `/api/v1/health` 旧字段（保持 `{ok,version}` 契约）。

## 验收矩阵

| ID | 目标 | 取数方式 | 判定规则 |
|---|---|---|---|
| V1 | bridge 声明协议/能力 | `npm test`、/state | `/state.protocol==2`，features 包含 reload/suggestPaging/uiPrompt；旧 bridge 无字段 |
| V2 | version 接口 | viewer unittest、G1、schema | 返回 apiVersion/viewerRev/bridgeProtocol=2/minAppVersion/sessions[]；新 bridge legacy=false，旧 bridge legacy=true 且 canReload 按 busy 变化 |
| V3 | 批量重载 | viewer unittest、G1 | stale idle → reloaded 包含 id 且 bridge 收到 `/act/say text=/reload`；busy → skipped reason=busy 且无 `/act/` 调用；重载后 legacy=false |
| V4 | App 版本入口 | G3 `testNativeE2EVersionUpdate` + 目标编译 | 设置页显示版本矩阵；legacy 会话当前 fixture 2 个；点“重载全部空闲会话”发出 /reload 并刷新为 sessionsOk；App<minAppVersion 显示警告；readonly 禁用 |
| V5 | 回归 | `native_gate.sh` | G0/G8/G1/G2/G3/G4/G6/G7 全绿；G3 16 tests；PiKit/viewer/npm 全绿 |

## 不变量

1. 批量重载仅作用于主工作目录、主会话的 live bridge；busy 绝不发送 reload。
2. 写操作受 full caps 限制；旧 bridge 兼容判定 `legacy=true` 时允许用户显式 reload（依赖 `/reload` slash 映射）。
3. 无源码自动更新、无假按钮：App 低于最低版本只显示警告；服务端 404/过旧显示提示。
4. 单会话 reload 仍保留在 Session 设置与模型弹窗 legacy 提示。

## 执行记录（2026-12-26）

- `native_gate.sh` 全绿（日志 `/tmp/pi-native-gate-logs/20261226-143029`：viewer 442、G1 **293/293**、G2 **104**、G3 **16 tests**、G4 10/10、G6 29/29、G7 OK、G8 74）。
- 真机 G5a 通过（日志 `/tmp/pi-native-device-logs/20261226-143731`：**16 tests / 7 skipped / 0 failures**；simulator-only 用例按设计跳过）。
- 提交 `b232321` 已推送 main；生产 viewer 重启到该 rev，`/api/v1/version` 返回 `bridgeProtocol=2`。旧运行中会话在 App「设置 → 版本与更新」一键重载全部空闲会话；App 自身商店更新暂缓（仅 `minAppVersion` 兼容提示）。
