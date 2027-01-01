# autoloop 卡片接入（v2）实施 spec

> 状态：已按 v1 双模型独立审查（kimi-k3.1-pro + deepseek-flash，2026-12-30）修订，待实施。
> 目标读者：实施 agent + 审查 agent。
> 依据：2026-12-28 pi 会话「自由探索」结论（App 成为一等公民卡片通道、统一拍板收件箱）。
> 取证日期：2026-12-30，所有「已核实」条目当日对照**运行中的 hub 副本**（`~/.agent-autoloop/app`，
> healthz commit `4ea688a4`）与 pi-eink HEAD 验证；本地 `~/Documents/Program/agent-autoloop` 检出较旧
> （`196259b`），引用行号以运行副本为准。

## 1. 目标与非目标

**一句话目标**：App 首页能看到本机 agent-autoloop hub 的 open 卡片并直接 answer，新卡到达推送 APNs——把「跑去钉钉/企微/网页链接拍板」变成「手机上按一下」。

**非目标（v1 明确不做）**：
- nac hub 接入（ai-crm/ops 告警链路，按 `~/Documents/Program/autoloop/AGENTS.md` 边界不动）
- 规则 pause/resume、runs/timers 明细页、App 端 resolve 入口（API 保留，UI 不做）
- 把 viewer 注册为 hub 通道（ref 记账 + answerers 模式，v2 再评估）
- 在 App 里重造任何调度/规则/队列逻辑
- ask 卡自由文本回答之外的高级编辑（选项区外的多行输入）

## 2. 已核实事实（v2 修正版）

| 事实 | 证据（2026-12-30 实测/源码） |
|---|---|
| hub 运行于 `127.0.0.1:3350`，`GET /healthz` 免鉴权 | 实测 `{"ok":true,"commit":"4ea688a4…"}` |
| 本人端点：`GET /v1/state`（Bearer owner key）。owner key 在 `~/.agent-autoloop/config.json` 的 `owner` 字段，43 字符，文件权限 `-rw-------`（0600，hub 写入时固定 `mode:0o600`） | 实测 + `~/.agent-autoloop/app/host/config.ts:49` |
| **answer/resolve 真实语义**：成功返回 HTTP 200 `{changed:true,state:"decided"\|"closed"}`（answer）/ `{changed:true}`（resolve），**不含 card**；已答/已结卡返回 **HTTP 200 `{changed:false,state}`**（不是 4xx）；4xx 另有含义：400=非法输入（含 resolve 空 reason）、401=密钥错、404=卡不存在/id 非法 | `~/.agent-autoloop/app/kernel/decide.ts:701,714,724-726`；`kernel/http.ts:193-215`；实测 404/400/401 响应体 |
| owner 回答写入的 `by` 是 **`"本人"`**；`choice` 是 **0-based** 下标；answer 后状态为 `decided`（agent 回执后才可能 `done`） | `kernel/http.ts:32,212,215`；`decide.ts:608-609`；`protocol/schema.json:631-634` |
| Card `kind` 枚举是 **`ask` / `notice`**；`fyi` 是 notice 的布尔属性且 fyi 卡创建即 `closed`（不会出现在 open cards）；open notice 的 `options` 恒为 `["已处理"]` | `kernel/decide.ts:196-228`；`kernel/query.ts:147-150`；`protocol/schema.json:606-607` |
| `/v1/state` 的 recentCards 字段全集（21 键，含 `closedAt`）：about, answer, by, choice, closedAt, createdAt, decidedAt, id, kind, lane, link, options, recommend, ref, result, rule, state, tags, text, title, version；`link` 对 owner 恒为 `null`；notice 结案只有 `closedAt` 无 `decidedAt` | 实测 recentCards[0] keys；`kernel/query.ts:147-171` |
| `spending.today` 结构 `{rounds,tokens,cached,cost,missingTokens,missingCost}`；实测 `today={rounds:7,cost:0,missingCost:7}`、`week={rounds:50,cost:0,missingCost:50}`——漏报占比高，**cost=0 是缺数据下界不是真 0**；单位 `$` | 实测；`host/state.ts:48-63`；`cli/spend.ts:6,19` |
| `totals.usage` 为全量累计（input 555,903,781 / cost $9.556516），**不是 7 天**；`totals.attention` == open 卡总数 | 实测；`host/state.ts:56-63,94,177-179` |
| `/v1/state` 没有 `updatedAt` 字段，只有 ISO `now` | 实测 |
| viewer 路由：`_handle_get` 从 `viewer/api.py:2907`、`_handle_post` 从 `:3813` 按 parts 分发；POST 在分发前统一 e2ee 检查（`:3887-3890`）、readonly 403（`:3904-3906`） | 已读源码 |
| readonly 现有策略：snapshot 对 caps != full 隐藏 approval/ask 卡 | `viewer/api.py:2258-2264` |
| APNs：`push.notify` 导出于 `viewer/push.py:725`，按 `kind:session:pending_id` 去重（24h）+ 分钟限速，显式 `skipped: no_devices` 不写 dedupe；**并发缺陷**：`_STATE_LOCK` 只锁片段，`notify` 内 `state=_load_dedupe` 读一次后各线程可互写覆盖 | 已读 `viewer/push.py:65,725-775` |
| viewer 启动点：`server.py:7288-7295` `main()` 里 `push.start_watcher` / `supervisor.start_watcher`（前后加 autoloop watcher） | 已读源码 |
| 首页数据流：iOS `HomeView` 用 **`WorkbenchViewModel`**（`HomeView.swift:23-25`），`.task` 每 2s `vm.load(silent:true)`（`:146-153`）；`WorkbenchViewModel`/`WorkbenchHomeView` 在 `WorkbenchView.swift:5,189`；`HomeViewModel` 在 iOS 只服务 ProjectsView，无周期刷新。macOS 周期轮询在 `MacWorkbenchDetail` 的 `workbenchVM`（`MacHomeView.swift:794-800`） | 已读源码 |
| 推送路由现状：`AppModel.handlePushOpen` 只认 `sessionId`（`AppModel.swift:751-757`）；`handleIncomingURL` switch 无 autoloop 分支（`AppModel.swift:320-329`，`@unknown default: break`）；`Push.swift` 无 autoloop kind/category，`PushAction.id` 只按字符串读（`Push.swift:129-137`）；`PushNotifications.swift:56-74` 注册三类 category | 已读源码 |
| 契约四件套：`docs/api/native_api_v1.openapi.json` + `schemas.json` + `docs/NATIVE_API_V1.md` + `viewer/test_contract.py`（`EXPECTED_OPERATIONS`/`EXPECTED_SCHEMAS` 硬编码，`:39-102`；OpenAPI 覆盖检查 `:253`） | 已读源码 |
| `scripts/ci_local.sh:63` 用 `unittest discover -p "test_*.py"`，新增 `viewer/test_autoloop.py` 自动纳入 | 已读 |
| `scripts/native_fixture.py` 只起 viewer + fake bridge + fake APNs，**没有 hub**；`ui_snapshot.sh` 依赖它 | 已读 |

## 3. 已定决策（不再讨论）

| # | 决策 | 理由 |
|---|---|---|
| D1 | viewer 持 owner key 轮询 `/v1/state`（20s），answer/resolve 走本人端点 | 不改 hub 配置、无 ref 记账；卡片量低；审计落 hub 事件日志 |
| D2 | v1 范围 = 卡片区 + answer（UI 只做 answer，resolve 仅保留 API）+ 轻量运行态一行 | resolve reason 必填且 UI 无自然入口；notice「已处理」走 answer choice:0 已覆盖结案 |
| D3 | 推送条件 = 新 open 卡且 `kind in ("ask","notice")` | open 卡只有这两类；fyi 创建即 closed 天然不推；不依赖不存在的 `kind!="fyi"` 判据 |
| D4 | hub 卡片 `link/ref/about/result/fyi` **不透出**到 `/api/v1`；CardView 键白名单固定 | link 是凭证；其余 App 用不到 |
| D5 | 密钥只写路径（`owner_key_path`），只取 `owner` 字段；日志永不含 key | 全局规则「凭据只写路径」 |
| D6 | 推送 alert 沿用现有 approval 先例：`title=等你拍板`、`subtitle=rule`、`body=卡片标题/正文摘要(160 字)` | 与现有 approval 推送一致；fyi 不推 |
| D7 | **readonly 设备看不到卡片**：GET 的 `cards=[]`、`recent=[]`（`status` 保留），写操作 403 全局拦截 | 沿用现有 readonly 隐藏 approval/ask 策略（`api.py:2258`） |
| D8 | 配置 `autoloop.json` **仅启动时读一次**（重启生效）；owner key 每次请求/轮询从 `owner_key_path` 现读（天然支持轮换） | 与 §10 回滚语义一致；key 轮换无感 |

## 4. 架构与数据流

```
agent-autoloop hub (127.0.0.1:3350, launchd)
   ▲  GET /v1/state (Bearer owner)                  POST /v1/cards/<id>/answer|resolve
   │       每 poll_secs（默认 20s，下限 5）                      ▲
┌──┴───────────────────────────────┐                           │
│ viewer/autoloop.py（新，daemon）  │───────────────────────────┘
│  配置(启动读) + owner key(现读)    │──新 open 卡（持久游标 diff）──▶ push.notify(
│  快照(generation) + 锁            │                          kind="autoloop", ...)
└──┬───────────────────────────────┘                              ▼
   ▼                                                 APNs → iPhone（PI_AUTOLOOP）
GET/POST /api/v1/autoloop*（继承 auth / E2EE / readonly-403 全局拦截）
   ▼
PiWork App：WorkbenchViewModel（2s 轮询自带）+ AutoloopSection
   推送/深链 → AppModel.pendingAutoloop → 回首页滚动到卡片区
```

### 信任边界（必须写进 README/注释，防误用）

- **viewer 进程 == hub owner 权限**：owner key 能 pause/resume 规则、cancel run、删 key；viewer 持有它意味着「viewer 被攻破 == owner key 被攻破」。缓解：viewer 只暴露 answer/resolve 两个写端点（无透传），配置 `url` 启动时校验**仅允许 `http://127.0.0.1|localhost|[::1]` 或 `https://`**，否则 disabled + 日志 `autoloop: disabled (invalid_url)`。
- **full 设备**：被委托以 owner 身份拍板（等价本人）；**readonly 设备**：看不到卡片（D7），只剩运行态数字。
- 密钥文件只读 `owner` 字段，不加载 worker/source/channel 密钥。

## 5. viewer 侧实现

### 5.1 `viewer/autoloop.py`（新）

**配置** `~/.pi/eink/autoloop.json`（0600，启动读一次）：
```json
{ "enabled": true, "url": "http://127.0.0.1:3350",
  "owner_key_path": "/Users/wangke/.agent-autoloop/config.json", "poll_secs": 20 }
```
缺文件 / `enabled!=true` → disabled（GET 形状见 §5.2）。

**状态机**（单一事实，两处不再各写各的）：
| 状态 | `enabled` | `ok` | `error` | 行为 |
|---|---|---|---|---|
| disabled（未配置/开关关） | false | false | `"disabled"` | 不起线程；POST→404 |
| invalid_url | false | false | `"invalid_url"` | 同上，启动日志一行 |
| 首轮未完成 | true | **null** | null | `cards/recent/status` 空；App 不显示任何东西（不闪 banner） |
| owner key 缺失/坏 | true | false | `"owner_key_missing"` | 每轮重读 key，自动恢复 |
| hub 401 | true | false | `"hub_auth_failed"` | 同上，重置成重读 key |
| hub 不可达/超时 | true | false | `"hub_unreachable"` | 下轮重试 |
| hub 非 200 / JSON 坏 | true | false | `"hub_bad_response"` | 下轮重试 |
| 正常 | true | true | null | 快照更新 |

**后台线程**：`start_watcher(srv)` 被 `server.main()` 在 `supervisor.start_watcher` 之后调用（参照 `server.py:7295`）；daemon，启动立即拉一次；循环「拉取 → 提交 → 推送 diff → sleep(poll_secs)」（按完成后再 sleep，周期不被推送耗时叠加）。`state_sync` 用模块级 `_LOCK = threading.Lock()` + generation 计数器：POST 触发的 `refresh_now()` 与轮询并发时只允许更高代际提交快照（single-flight）。

**owner key**：每次请求前 `json.load(owner_key_path)["owner"]`（只取此字段）；异常 → `owner_key_missing`。

**推送游标持久化** `~/.pi/eink/autoloop-notified.json`（0600，原子写：tmp 带 `os.getpid()` + fsync + `os.replace`）：
```json
{ "seen": [56, 57], "lastOkAt": "2026-12-30T06:00:00Z" }
```
- 文件**不存在**（功能首次启用）：本轮成功拉取只写基线（open 卡 id 入 seen + lastOkAt），**不推**。
- 文件**存在**（重启/重连）：对本次 open 卡中 `id ∉ seen` 且 `createdAt > lastOkAt` 且 `now - createdAt ≤ 24h` 的卡补推；`seen` 上限 200 条 FIFO 裁剪。
- 正常轮次：新 open 卡（id ∉ seen）→ 调 `push.notify`；**仅当返回 `sent>0` 或 `dropped>0` 才把 id 记入 seen**（`no_devices`/`error` 不记、下轮重试，靠 notify 内部 24h dedupe 防重）。
- 每次成功拉取后更新 `lastOkAt`。
- 推送 payload：`autoloop_payload(card)`，`push.notify(srv, "autoloop", "autoloop", "al-%d" % id, payload)`。

**push.py 并发修复**：新增模块级 `_NOTIFY_LOCK = threading.Lock()`，`notify()` 入口整体持锁（覆盖 load→check→mark→save 全段）——修复 autoloop 线程成为第二调用方后 dedupe state 互写覆盖；APNs 串行耗时使轮询线程最多多等一个 notify 周期（写进注释）。

### 5.2 `viewer/api.py` 新端点

**GET `/api/v1/autoloop`**（任何已鉴权设备；readonly 见 D7）：
```json
{
  "enabled": true,
  "ok": true,                 // true | false | null
  "error": null,              // 见 §5.1 状态表
  "cards": [CardView],        // readonly: []
  "recent": [RecentCardView], // hub recentCards 前 10；readonly: []
  "status": { "running": 0, "queued": 0, "doneToday": 1, "openCards": 0,
              "costToday": null, "costMissing": 7, "updatedAt": 1798600000 }
}
```
- 所有状态形状稳定：`cards`/`recent` 恒为数组（disabled/首轮也为 `[]`），`status` 可为 null。
- `CardView`（17 键**白名单**，多余键不透出）：`id`(int) `version`(int) `kind` `state` `title` `text` `options`([String]) `recommend`(int|null) `rule`(String) `lane`(String) `tags`([String]) `createdAt`(ISO String) `decidedAt`(ISO|null) `closedAt`(ISO|null) `choice`(int|null) `answer`(String|null) `by`(String|null)。**不含** `link/ref/about/result/fyi`。
- `RecentCardView`（9 键）：`id` `kind` `state` `title` `rule` `by` `choice` `decidedAt` `closedAt`。
- `status`：`running/queued/attention 不用`→`running=totals.running`、`queued=totals.queued`、`doneToday=totals.doneToday`、`openCards=len(全量 open cards)`（占位用 `totals.attention`）、`costToday = spending.today.cost` 仅当 `missingCost==0` 否则 `null`（币种 `$`）、`costMissing = spending.today.missingCost`、`updatedAt = fetched_at`(epoch 秒，viewer 时钟)。
- `captured` 更新：POST 成功后 `refresh_now()` 同步拉一次并提交快照再返回。

**POST `/api/v1/autoloop/cards/<id>/answer`**（body `{"choice": <int>}` 或 `{"text": "<str>"}`，**XOR**）
**POST `/api/v1/autoloop/cards/<id>/resolve`**（body `{"reason": "<str>"}`，trim 后 1..1000 字）

viewer 入口先校验（不合法不转发 hub，直接 400 `{"ok":false,"error":"invalid_request"}`）：
- `<id>` 必须 `^[1-9][0-9]{0,18}$`（否则 400）；`choice` 为 int（非 bool）且 ≥0；`text` 非空 ≤500；`choice`/`text` 恰好其一；`resolve.reason` trim 非空 ≤1000。

**hub 响应映射（写死，两端一致）**：

| hub 响应 | viewer 返回 |
|---|---|
| 200 `changed:true` | 200 `{"ok":true,"changed":true,"state":<body.state\|null>}` + 即时刷新快照 |
| 200 `changed:false`（已答/已结） | 409 `{"ok":false,"error":"already_answered"}` |
| 404 | 404 `{"ok":false,"error":"card_not_found"}` |
| 400 | 400 `{"ok":false,"error":"invalid_request"}` |
| 401 | 502 `{"ok":false,"error":"hub_auth_failed"}` + 日志一行（无 key）；下轮重读 owner key |
| 超时/连接失败（5s） | **对账**：GET state 3s——若拉到且该卡缺失或 `state != "open"` → 200 `{"ok":true,"changed":true,"state":null}`（视为已生效）；否则 502 `{"ok":false,"error":"hub_unreachable"}` |
| 其他/解析失败 | 502 `{"ok":false,"error":"hub_bad_response"}` |
| disabled（未配置） | 404 `{"ok":false,"error":"not_found"}`（注：readonly 设备在此前已被全局 403 拦掉） |

- 错误响应体统一 `{"ok":false,"error":"<code>"}`；成功体（answer/resolve 同一形状）`AutoloopActionResponse`：`{ok, changed?, state?, error?}`。
- 不返回 Card（hub 不返回；App 靠 `refresh_now` 后的 2s 快照刷新/乐观更新收敛）。

### 5.3 `viewer/push.py`

- `CATEGORY_AUTOLOOP = "PI_AUTOLOOP"`（对齐 `CATEGORY_APPROVAL` `push.py:62`）。
- `autoloop_payload(card)`：
```python
{
  "aps": { "alert": {"title": "等你拍板",
                      "subtitle": _clip(card.get("rule") or "", 60),
                      "body": _clip(card.get("title") or card.get("text") or "", 160)},
           "sound": "default", "category": CATEGORY_AUTOLOOP, "thread-id": "pi-autoloop" },
  "kind": "autoloop",
  "cardId": str(card["id"]),           # 字符串（对齐 PushAction.id 解析）
  "rule": _clip(card.get("rule") or "", 80),
  "action": { "type": "autoloop", "id": str(card["id"]) }
}
```

## 6. App 侧实现

### 6.1 PiKit

- **Models.swift**（新类型，全部 `Codable`；数组逐项 `try?` 解码丢弃坏项——不整数组失败）：
  - `AutoloopOverview { enabled: Bool, ok: Bool?, error: String?, cards: [AutoloopCard] = [], recent: [AutoloopRecentCard] = [], status: AutoloopStatus? }`
  - `AutoloopCard`：17 字段（类型对齐 §5.2：id/version Int、choice/recommend Int?、时间 ISO String?）。
  - `AutoloopRecentCard`：9 字段。`AutoloopStatus`：7 字段（updatedAt Int64 epoch 秒、costToday Double?、costMissing Int）。
  - `AutoloopActionResponse { ok: Bool, changed: Bool?, state: String?, error: String? }`
- **APIClient.swift**（对齐 `supervisorBrief()` 风格 `:299`）：
  - `autoloopOverview() async throws -> AutoloopOverview`
  - `autoloopAnswer(cardId: Int, choice: Int?, text: String?) async throws -> AutoloopActionResponse`
  - `autoloopResolve(cardId: Int, reason: String) async throws -> AutoloopActionResponse`（API 保留，UI v1 不调用）
  - 旧 server（404）通过既有 `APIError.statusCode == 404` 判定（`APIClient.swift:14,986-1015` 已具备），调用方置 `autoloopUnavailable = true`。
- **DeepLink.swift**：`case autoloop`，解析 `piapp://autoloop`（带 query 忽略，v1 只定位区块）。
- **Push.swift**：`PushCategory.autoloop = "PI_AUTOLOOP"`；`PushPayload.Kind.autoloop = "autoloop"`；解析顶层 `cardId`（String 或 Int 都接受，统一成 String）；`PushAction.id` 解析兼容 Int/String → String。

### 6.2 Shared 路由与首页

- **AppModel.swift**：
  - `handleIncomingURL` switch 加 `.autoloop` → `pendingAutoloop = true`（并置回根导航状态，对齐既有 pendingSessionId 用法）。
  - `handlePushOpen`：**先判 `kind == .autoloop`** → `pendingAutoloop = true`（不要求 sessionId）；其余走原逻辑。
  - 新增 `@Published var pendingAutoloop: Bool`。
- **PushNotifications.swift**：`registerCategories` 加 `PI_AUTOLOOP`（无内联动作，点开进 App）。
- **WorkbenchView.swift**（**不是 HomeViewModel**）：
  - `WorkbenchViewModel` 新增 `@Published var autoloop: AutoloopOverview?`、`@Published var autoloopUnavailable = false`；`load(silent:)` 用 `async let` 与现有请求并行拉 `autoloopOverview()`，**独立 catch**（404 → unavailable；其他错误保留上次值），绝不拖垮 workbench/ledger/brief 主链。
  - `WorkbenchHomeView`：在现有 attention/recent 之后、projects section（`WorkbenchView.swift:540` 附近）之前插入 `AutoloopSection(model:)`，外层 `ScrollViewReader` + `.id("autoloop")`；消费 `pendingAutoloop` → 回根 + `scrollTo("autoloop")`。
- **MacHomeView.swift**：`MacWorkbenchDetail`（`MacHomeView.swift:794-800` 的 workbenchVM 处）同法插入 `AutoloopSection` 并消费 `pendingAutoloop`（`selection = .workbench`）。
- **AutoloopSection.swift（新，Shared，只用 DS 组件）渲染优先级（写死）**：
  1. `autoloopUnavailable || overview == nil` → 不渲染（旧 server / 未加载）
  2. `!overview.enabled` → 不渲染
  3. `overview.ok == nil` → 不渲染（首轮，防闪）
  4. `overview.ok == false` → 只渲染一条 `DSBanner`（error 文案映射：hub_unreachable / owner_key_missing / hub_auth_failed / hub_bad_response）
  5. readonly 设备（`caps != full`，从 `me()` 既有能力取）→ 只渲染 status 行（无卡片/无 recent/无按钮）
  6. full 且有 `cards` → `DSSectionHeader("等你拍板")` + 每卡一张 `DSCard`：
     - `title` + `rule`（小字）；`text`（`MarkdownText`，折叠 4 行）
     - `options` 非空 → 按钮列：第 `recommend` 项 `DSFilledButtonStyle`（`onTint` 显式），其余 `DSSecondaryButtonStyle`；点第 i 项 → `autoloopAnswer(cardId:, choice: i)`（**0-based 原样传**）；notice 卡天然显示单个「已处理」按钮走 `choice: 0`
     - `options` 为空 → 单行 `DSInputField` + 发送（`text` 回答）
     - in-flight：整卡按钮禁用防双点；乐观置灰该卡；**失败处理**：409 → 丢弃乐观态重拉 `vm.load(silent:)`；400/502 → 回滚乐观态 + 重拉 + 轻量 `DSBanner`
  7. `cards` 为空且 `ok == true` → status 行 + `recent`（`prefix(5)`，`title` + `by` + `decidedAt ?? closedAt` 相对时间；无交互）
     - 有卡时同样在区底渲染紧凑 status 行：`running/queued/doneToday/openCards` + 费用（`costToday==nil` 显示「费用不完整」带 `costMissing`，否则 `$x.xx`）
- **Localization.swift**：新增 zh/en key：`autoloop.section.title`、`autoloop.banner.hub_unreachable|owner_key_missing|hub_auth_failed|hub_bad_response`、`autoloop.status.line`、`autoloop.cost.incomplete`、`autoloop.recent.title`、`autoloop.card.resolve` 等。
- 新增 Shared 文件后必须 `cd client && xcodegen generate` 并提交 `PiApp.xcodeproj/project.pbxproj`。

## 7. 契约同步（四件套 + 测试，缺一不算完成）

| 落点 | 改动 |
|---|---|
| `docs/api/native_api_v1.openapi.json` | 3 新端点 |
| `docs/api/native_api_v1.schemas.json` | AutoloopOverview/AutoloopCard/AutoloopRecentCard/AutoloopStatus/AutoloopActionResponse |
| `docs/NATIVE_API_V1.md` | 新端点 + 状态码 + D7 readonly 说明 |
| `viewer/test_contract.py` | `EXPECTED_OPERATIONS` / `EXPECTED_SCHEMAS` 登记 |

## 8. 测试计划（行为矩阵）

| 层 | 行为 → 期望 | 依据 |
|---|---|---|
| viewer 状态机（`test_autoloop.py`，stub hub=本地 http server） | 无 autoloop.json → `enabled:false,error:disabled,cards:[],recent:[],status:null`；首轮前 GET → `ok:null`；owner key 文件缺失 → `enabled:true,ok:false,error:owner_key_missing`；url 非 loopback http → `error:invalid_url` | §5.1/5.2 |
| viewer 映射（单测） | CardView 17 键白名单（递归键集合断言，无 link/ref/about/result/fyi）；choice 0-based 原样；recent 截 10 + 9 键；`costToday` missingCost>0 → null；notice closedAt 保留、decidedAt null 原样 | §5.2 |
| viewer HTTP（`test_api.py` 增补，stub hub 记录请求） | readonly GET → cards==[]/recent==[]/status 有；readonly POST → 403 且 stub 请求计数==0；answer 成功（stub 200 changed:true）→ 200 `{ok:true,changed:true,state:"decided"}` 且快照刷新；stub 200 changed:false → 409 already_answered；stub 404/400/401 → 404 card_not_found/400 invalid_request/502 hub_auth_failed；POST 超时对账：卡已非 open → 200、仍 open → 502；id=`abc`/`0`/`-1` → 400；choice+text 同给/都不给 → 400；choice 非 int → 400；resolve 空 reason/1001 字 → 400；disabled POST → 404；E2EE rpc 包络可读可写 1 条 | §5.2 表 |
| 推送（mock `push.notify`/publish） | 首次启用（无状态文件）→ 建基线不推；有状态文件且 `createdAt>lastOkAt` 新 open 卡 → 推 1 次；同 id 下轮不重推；notify 返回 `no_devices` → 不记 seen、下轮再试；notify `sent>0` → 记 seen 并原子写文件；fyi/非 open 卡不推 | §5.1 |
| 并发 | poll 线程与 POST refresh_now 并发：generation 只允许高代际提交（单测）；`push.notify` 双线程互斥（`_NOTIFY_LOCK` 存在且被获取） | §5.1 |
| 契约 | openapi/schemas/文档/`EXPECTED_OPERATIONS` 四件套一致（test_contract.py + G1） | §7 |
| PiKit | Models decode fixture（含 disabled 形状、坏卡丢弃）；APIClient 3 方法路径/方法/body 断言；404 → unavailable；`PushPayload` 解析 autoloop kind + 字符串/数字 cardId + action.id；`DeepLink.parse("piapp://autoloop") == .autoloop`；`AutoloopActionResponse` 各状态 | §6.1 |
| 路由 | `handlePushOpen(autoloop payload)` → `pendingAutoloop==true`；`handleIncomingURL(piapp://autoloop)` 同 | §6.2 |
| UI | `ui_snapshot.sh` 新增卡片区 light/dark 截图核；`native_fixture.py` 加 **fake hub**（独立临时 owner key + 写入临时 HOME 的 autoloop.json，不碰真实 hub/真实 key）；G8 | §6.2 |

## 9. 验收标准（全部可机器判定）

1. `native_fixture.py` fake hub 出 1 张 open ask 卡 → 首页在 2 个 2s 轮询周期内（≤5s）可见该卡，`recommend` 选项高亮（E2E/快照断言）。
2. 点选项 → fake hub 收到 `POST /v1/cards/<id>/answer` 且 `choice` 为 0-based 整数；hub 状态机（conformance 式单测）断言 `state=decided`、`by="本人"`；同卡第二次 answer 得 `{changed:false}` → viewer 返回 409 `already_answered`。
3. 推送 payload/category/action：fake APNs 断言 `category=PI_AUTOLOOP`、`kind=autoloop`、`cardId`/`action.id` 为字符串；单测 `handlePushOpen` → `pendingAutoloop==true`；`piapp://autoloop` 深链解析与路由断言。（真机 APNs 到达与点通知体验列为 G5 人工项，不声称机器证明。）
4. readonly 设备：GET `cards==[]`、`recent==[]`、`status` 非空；POST answer → 403 且 stub hub 请求计数为 0。
5. hub 不可达（测试用 autoloop.json `url` 指死端口，**不用 `launchctl stop`**——plist `KeepAlive=true` 会秒拉回）：GET 200 `ok:false,error:hub_unreachable`；App 显示 banner 且首页其余区块正常；恢复指向 stub hub（重启 viewer）后一个轮询周期内 `ok:true`。
6. 对 GET `/api/v1/autoloop` 响应做递归 JSON 键集合断言：每张卡 keys == 17 键白名单（无 `link/ref/about/result/fyi`）。
7. 重启补推：状态文件 `lastOkAt=T1` + stub hub 有一张 `createdAt>T1` 未在 seen 的 open 卡 → `start_watcher` 第一轮调用 notify（未在启动时被基线吞掉）。
8. 兼容：新 App × 旧 server（404）→ 区块隐藏且无 banner（单测）；旧 App × 新 server → 不崩溃、通知可见、点击仅上前台（说明性，真机 G5 人工）。
9. `scripts/ci_local.sh` 全绿 + `scripts/native_gate.sh` G0–G8 单份全绿日志；契约四件套同步完成。

## 10. 回滚

- **运行时**：删 `~/.pi/eink/autoloop.json` 或 `enabled:false` → 重启 viewer 后 disabled（端点返回稳定形状、无线程、无推送）；`autoloop-notified.json` 删除即重置游标；无数据库、无迁移。
- **代码**：revert 提交即可；hub 侧零改动（未动 config.json/rules.json），钉钉/企微通道全程不受影响。
- **App**：区块为增量 Section，`unavailable`/`enabled:false` 双重隐藏天然向后兼容。

## 11. 工作量估算（v2）

| 部分 | 估算 |
|---|---|
| viewer/autoloop.py（状态机 + 游标持久化 + generation/锁）+ api 端点 + push payload/`_NOTIFY_LOCK` + server 启动 | ~0.75 天 |
| viewer 测试（test_autoloop.py + test_api.py 行为矩阵） | ~0.5 天 |
| PiKit（Models/APIClient/DeepLink/Push + 测试） | ~0.25 天 |
| Shared UI（AutoloopSection + WorkbenchView/MacHomeView 接线 + AppModel 路由 + PushNotifications + 本地化） | ~0.75 天 |
| 契约四件套 + native_fixture fake hub + 门禁/截图 | ~0.75 天 |
| **合计** | **~3 天** |

## 12. 文件清单

| 文件 | 改动 |
|---|---|
| `viewer/autoloop.py`（新） | 配置/线程/轮询/generation/游标/推送 diff/answer·resolve 转发 |
| `viewer/api.py` | 3 端点接入 `_handle_get/_handle_post` |
| `viewer/push.py` | `CATEGORY_AUTOLOOP` + `autoloop_payload` + `_NOTIFY_LOCK` 串行化 `notify` |
| `viewer/server.py` | `import autoloop` + `main()` 中 `autoloop.start_watcher(_server_module())` |
| `viewer/test_autoloop.py`（新） | §8 viewer/推送/并发部分 |
| `viewer/test_api.py` | HTTP 行为矩阵增补 |
| `viewer/test_contract.py` | `EXPECTED_OPERATIONS`/`EXPECTED_SCHEMAS` 登记 |
| `client/PiKit/Sources/PiKit/Models.swift` | Autoloop* 模型 + `AutoloopActionResponse` |
| `client/PiKit/Sources/PiKit/APIClient.swift` | 3 方法 |
| `client/PiKit/Sources/PiKit/DeepLink.swift` | `case autoloop` |
| `client/PiKit/Sources/PiKit/Push.swift` | autoloop kind/category、cardId/action.id 类型兼容 |
| `client/PiKit/Tests/PiKitTests/*` | 对应 decode/API/push/deeplink 测试 |
| `client/Apps/Shared/AutoloopSection.swift`（新） | 卡片区 subview（渲染优先级 §6.2） |
| `client/Apps/Shared/WorkbenchView.swift` | WorkbenchViewModel autoloop 字段 + WorkbenchHomeView 插入 |
| `client/Apps/Shared/MacHomeView.swift` | MacWorkbenchDetail 插入 |
| `client/Apps/Shared/AppModel.swift` | `pendingAutoloop` + `handleIncomingURL` + `handlePushOpen` 分支 |
| `client/Apps/Shared/PushNotifications.swift` | 注册 `PI_AUTOLOOP` |
| `client/Apps/Shared/Localization.swift` | zh/en 文案 |
| `client/PiApp.xcodeproj/project.pbxproj` | `xcodegen generate` 后提交 |
| `docs/api/native_api_v1.openapi.json` + `native_api_v1.schemas.json` | 契约 |
| `docs/NATIVE_API_V1.md` | 契约文档 |
| `docs/NATIVE_GATES.md` / `docs/NATIVE_CLIENT_PLAN.md` | 新断言登记 + 实施状态 |
| `scripts/native_fixture.py` | fake hub（临时 owner key + 临时 HOME autoloop.json） |
| `scripts/gates/g1_api_e2e.py` | 如 schema 校验需扩展 |
| `scripts/ui_snapshot.sh` | 如截图清单需加卡片区 |

## 13. v1 → v2 审查修正记录（对应双模型审查发现）

| 审查发现 | v2 修正 |
|---|---|
| Critical：hub answer/resolve 语义写反（200 changed:false / decided / 本人 / 0-based / 无 card） | §2 实测重写、§5.2 映射表、§6.1 `AutoloopActionResponse`、§9#2 |
| Critical：通知→首页路由整段缺失（Push.swift/AppModel/DeepLink/PushNotifications） | §6.1/6.2 全链接线、§12 文件清单、§9#3 |
| Critical：「首拉基线」吞停机期间新卡 | §5.1 持久游标 `autoloop-notified.json` + `createdAt>lastOkAt` 补推 + 失败不记 seen、§9#7 |
| Critical：首页挂错 ViewModel（HomeViewModel→WorkbenchViewModel） | §6.2、§12（补 `WorkbenchView.swift`） |
| Critical：`cards.isEmpty` 整节隐藏吞 banner/status/recent | §6.2 渲染优先级 1–7 |
| Important：owner key 信任边界 + url 安全约束 | §4 信任边界 + §5.1 `invalid_url` |
| Important：readonly 可见性打破现有策略 | D7（readonly 看不到卡，残留 status） |
| Important：owner key 缺失两处矛盾 + 配置读取时机 | §5.1 状态表统一（`owner_key_missing`）+ D8 |
| Important：失败语义漏（401/首轮前/id 校验/choice+text/超时对账/并发） | §5.1/§5.2 全表 + generation + §9 |
| Important：D3 kind 模型错（notice/fyi）、open notice options=["已处理"]、resolve reason 必填 | D3、§6.2 按钮规则、§5.2 校验 |
| Important：closedAt 缺、costToday 下界、totals.usage 非 7 天、updatedAt 不存在 | §2 修正 + §5.2 字段定义（`decidedAt ?? closedAt`、`costToday=null` 条件、`updatedAt=fetched_at`） |
| Important：`notify` 并发互写 dedupe + 同步 curl 拖周期 | §5.1 `_NOTIFY_LOCK` + 完成后再 sleep |
| Important：文件清单漏 server.py/AppModel/Push.swift/openapi/test_contract/fixture/gates | §12 补全 |
| Important：验收 #5 `launchctl stop` 不可靠、#6 grep 误命中、#3 真机属人工 | §9#5/#6/#3 改写 |
| Important：recent 20 vs UI 5 | API 裁 10 + 9 键摘要、UI `prefix(5)` |
| Minor：行号偏差、协议副本过期、估算偏低 | §2 全部对照运行副本修正、§11 估 ~3 天 |

## 14. Step 2 修订（`docs/CONTROL_PLANE_STEP2_SPEC.md` 批次 1，2027-01-01）

批次 1 = WP0（门禁先行）+ WP4（简报归档）+ WP2（决定 → 结果闭环与审计）。下表逐条覆盖前文口径；未列出的条目不变。

| 项 | Step 1 口径 | Step 2 批次 1 起 |
|---|---|---|
| D1 审计 | 「审计落 hub 事件日志」 | viewer 补 `~/.pi/eink/audit.log`（JSON lines，0600，5MB + 3 备份）：每个到达处理器（含 400/404/409/413/502）写一行，字段 `ts,event,requestId,device,card,action,choice,textSha256|reasonSha256,textBytes|reasonBytes,httpStatus`；**不落原文**，只做设备归因与请求对账；写失败记 `push.log audit_error` 并经 `audit-retry.json` 由 watcher 重放（主写恢复后下一次成功写入也会顺手重放）；无法 UTF-8 编码的文本（孤立代理字符）400 拒绝并照常审计 |
| D4 透出 | `link/ref/about/result/fyi` 不透出；CardView 17 键 | `link/ref/about/fyi` 仍不透出；**`result` 以 ≤160 字摘要透出**（超出截断加 `…`）；CardView **20 键**（+`result,lineId,lineName`）、RecentCardView **12 键**（+同三项） |
| `lineId/lineName` | — | 批次 1 起键已占位；Step 2 批次 3（WP3）起出响应时按台账 `autoloopRules` 精确匹配填充（未映射/冲突/系统卡恒 `""`） |
| `mappingErrors` | — | 批次 3 起顶层恒在（`[{"rule","lines"}]`，条目按规则名排序、`lines` 按台账顺序；无冲突 `[]`）：一条规则被多条线声明时其卡片全部不归属并列在这里，G1 与 `g_control_cards.py --cards/--portfolio` 判红；App 在状态行下显示警告横幅 |
| 每日快照 | — | 批次 3 起 viewer 每本地日 00:10 后首轮轮询把 hub `recentCards` 追加到 `~/.pi/eink/autoloop-history.jsonl`（0600、90 天、状态有变化的卡各一行 + 日标记收尾、不含正文/回答/结果；`--cards` 对没有卡片行的历史判红）；同日 goal 快照 `~/.pi/eink/goals-daily/<date>.json` |
| 负载上限 | — | open 卡 ≤50、open `text` ≤2000 字、`GET /autoloop` 响应 ≤256KB（超限按 2000/1000/500/250/125/0 逐级缩短响应副本的 `text`，快照不裁） |
| 请求标识 | — | 每个请求一个 UUID `requestId`，写审计并经响应头 `X-Request-Id` 返回；body >16KB → 413 `too_large`；只读 403 在处理器前被拒、不写审计 |
| §6.2 recent 展示 | recent 只在没有 open 卡时显示，`prefix(5)` | recent **独立于** open 卡：iOS 为「等你拍板 N」（status + 卡片）与「最近决策 N」（recent 行）两个 List 分区，状态行始终领跑第一个分区并保持 `piapp://autoloop` 锚点；默认 5 条，「更多 N 条」展开到全部 10 条；每行 = 标题 / `rule · lineName` / 结果行（13pt secondary，`lineLimit(2)`），identifier `autoloop.recent.<id>` / `autoloop.recent.<id>.result`；readonly 仍只显示状态行 |
| §8 测试计划 #1 / §9 验收 #6 | 递归键集合 == 17 键（无 `link/ref/about/result/fyi`） | 键集合 == 20 / 12（无 `link/ref/about/fyi`）；`viewer/test_autoloop.py` 逐条对账审计行数、`requestId`、无 `Bearer`/原文/owner key、最大负载 ≤256KB |
| 门禁 | Step 1：单测 + G1 基本映射 + XCUITest 作答 | G1 增 ⑦ 键集合 20/12、⑧ 审计行数 == 到达处理器的请求数且无 `Bearer`/原文、⑨ `X-Request-Id` 与审计一致、⑩ 简报发布后归档 +1 且 `historyCount` 递增（fixture `/__control/supervisor/publish` 植入）；XCUITest 增「有 open 卡时 recent 结果仍可见」；`mutate_check.py` 增「审计字段改坏 → G1 红」「发布不归档 → G1 红」 |
