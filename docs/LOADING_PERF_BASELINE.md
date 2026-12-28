# 会话加载耗时/内存基线（2026-12-27）

目的：在真实长会话上比较 `TranscriptView` 的 `VStack` 与
`LazyVStack + .defaultScrollAnchor(.bottom)` 两种实现，确认长会话空白修复不以
明显内存/首屏回退为代价。

## 环境与方法

- 模拟器：iPhone 17 Pro, OS 26.5（`B45A8E37-5931-4134-BB6E-AB634EFFB7D5`），暗色外观。
- App：同一工作树构建的 Debug 包（`/tmp/pi-perf-*-dd`），`PI_E2E_*` 直连本机隔离
  viewer `127.0.0.1:8001`（避免生产 viewer 的公网 SSE 连接干扰）。
- 真实会话（本机 `~/.pi/agent/sessions`）：
  - heavy：`01a2a6d9-5ff4-70f9-9cdb-0bc97c7b6ee4`，8.3MB JSONL，snapshot 取最后
    100 条中 18 条可见，正文约 19.4KB（当前本机可见消息最多、最长样本）。
  - current：`01a2992d-e442-7535-aed6-46b4d9ce50b0`，约 7.5k 行、当前运行会话。
  - old：`01a2ad9a-917a-770c-8f2c-110ef5bcc3f7`，约 1.5k 行，含结构化/legacy
    intercom 与长 assistant 消息。
- 内存：启动并稳定 5s 后读取模拟器 `PiApp` 进程 RSS（`ps -o rss`）。
- 首屏可见耗时：从 `simctl launch` 起轮询截图，连续两帧文件 >300KB 视为首屏内容
  已出现；每次截图/编码有额外开销，**该数值只能做同环境相对比较，不是精确渲染计时**。
- Home（未进入会话）RSS 基线：264.9MB。

## 结果

| 会话 | 实现 | 首屏可见耗时* | RSS |
|---|---|---:|---:|
| heavy（18 可见 / 19.4KB） | VStack | 2.18s | 355.8MB |
| heavy | LazyVStack + bottom anchor | 2.19s | **282.8MB（-73.0MB）** |
| current | VStack | 2.61s | 335.3MB |
| current | LazyVStack + bottom anchor | 3.10s | **329.1MB（-6.2MB）** |
| old | VStack | — | 291.2MB |
| old | LazyVStack + bottom anchor | — | **283.0MB（-8.2MB）** |

\* 截图轮询含模拟器截图/PNG 编码开销，且受系统调度抖动影响；首屏耗时差异在噪声
范围内，不作为性能胜负依据。内存差异是稳定、可直接归因于全量布局 vs 虚拟化的收益。

服务端基线（隔离 viewer，同一代码路径；修复前 → 修复后）：
- `snapshot?limit=100`（warm）：heavy 0.18–0.37s → **0.012s**；current 0.35s →
  **0.21s**；old 0.18s → **0.052s**。
- 旧会话首次解析路径（`session_index` 扫描 1325 个会话文件）：约 1.8s → **1.0s**
  （仍未去掉全目录扫描，热点在冷路径；随后走 `_SESSION_PATH_CACHE`）。
- 修复内容：`_subagent_temp_dirs()` 直接解析 `pi-subagents-uid-<uid>` 并做 15s TTL
  缓存（不再每次 glob 19 万条 temp 条目）；`_bridge_opener()` 单例复用并显式
  `ProxyHandler({})`；`/snapshot` 增加按 session/limit/caps 的轻量指纹缓存
  （文件 stat + pending + bridge state/queue + workflow/subagent 输出），SSE
  每 0.5s 轮询命中缓存时不再重建消息/摘要。
- 后续补充：`load_rows` 改为有界 LRU（6 条 / 256MB 源文件预算），`_messages_from_rows`
  按 `(path,mtime_ns/size,sid)` 缓存（4 会话），两会话交替 snapshot 从 0.18–0.37s
  降到 **0.012–0.015s**；`/messages?limit=100` 从 0.04–0.3s 降到 **0.0015s**；
  SSE 客户端统一传 `limit=100`；`runtime.epoch` + `seq` 供客户端丢弃过期响应；
  慢 snapshot（>100ms）写 `~/.pi/eink/api-perf.log`。
- 单条公网/本地 SSE 连接的 viewer CPU 从约 40–80% 降到约 **4–8%**（隔离 8002/8003 实测）。
- LRU 补测：两会话交替 snapshot 0.18–0.37s → **0.012–0.015s**；`/messages?limit=100` 0.04–0.3s → **0.0015s**；慢 snapshot 日志写入 `~/.pi/eink/api-perf.log`。

## 结论与实现

- **保留 `LazyVStack`，不使用 `VStack`**：真实 heavy 会话上 RSS 降低约 73MB，
  其余会话降低 6–8MB。
- **稳定 bottom anchor**：
  1. `ScrollView.defaultScrollAnchor(.bottom)` 负责初始底部对齐；
  2. `TranscriptView.onAppear` 记录当前 `lastSeenTailId`；
  3. `.onChange(of: vm.messages.last)` 首次变化时只记录 tail id，不调用
     `scrollTo(bottomID)`（LazyVStack 高度估算未稳定时初始 `scrollTo` 会落到空白
     虚拟区，这是之前的空白根因）；后续新增消息在 `isFollowing && !userScrolling`
     时才 `scrollTo(bottomID, anchor: .bottom)`。
- 三个真实会话最终截图均显示正常内容、底部对齐、无空白；模拟器 `testNativeE2EFlow`
  与 `testNativeE2EAutoLoadsOlderHistoryAtTop` 通过。
- 后续若需要更精确的渲染耗时，应使用 Xcode Instruments/`xctrace` Time Profiler 或
  在 DEBUG 探针里记录 SwiftUI body 完成时间；截图轮询只适合做基线对比。


## 后续修订（2026-12-28，发送后空白修复）

- 常规会话仍使用 `LazyVStack`（保留上述内存收益）；仅当任一可见消息纯文本 >20,000 字或可见正文总量 >40,000 字时，切到全量测量的 `VStack`，避免 `LazyVStack` 虚拟高度估算把底部锚点留在空白虚拟间隙。
- 自动跟随改由 `.defaultScrollAnchor(.bottom)` 承担，消息/卡片增长时不再对 `LazyVStack` 调用 `scrollTo(bottomID)`；静态栈才显式重钉。阅读历史时锚点保持不动，新消息只触发未读提示。
- 验证：G3 `testNativeE2ETallTranscriptRendersTailAndSend`（修复前首屏空白失败、修复后首屏/发送后/working 行可见）、`testNativeE2ENewMessageWhileReadingHistoryKeepsPosition`、AutoLoads/Flow/Overflow 等 11 个定向用例通过；G8 113；双端 build。
