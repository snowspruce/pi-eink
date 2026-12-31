# pi Native API v1（MVP 实现契约）

> 状态：**已实现**（`viewer/api.py` + `viewer/server.py` dispatch + `viewer/push.py` APNs provider）；独立契约文件 `docs/api/native_api_v1.openapi.json`（OpenAPI 3.1）+ `docs/api/native_api_v1.schemas.json`（JSON Schema 2020-12），由 `viewer/test_contract.py`、`viewer/test_api.py`、`viewer/test_push.py`、G1（398 项黑盒断言，含 APNs 注册/触发/去重/410 清 token）验证。客户端只读由设备 `caps` 控制；旧 Web/e-ink 网络 PIN unlock 不在 `/api/v1` 暴露。

Base: `/api/v1`，JSON UTF-8。除 `/health`、`/pair`、`/e2ee/*` 外全部要求：
`Authorization: Bearer <deviceToken>`（也接受现有 `~/.pi/eink/token` 主 token）。

## 契约文件（机器可校验）

- `docs/api/native_api_v1.schemas.json`：JSON Schema 2020-12 `$defs`，覆盖 `HealthResponse`、`PairRequest/Response`、`MeResponse`、`Device*`、`PushPlatform`/`PushRegisterRequest`/`PushRegisterResponse`、`ProjectsResponse`、`SessionsResponse`、`Snapshot`（`SessionState`/`Runtime`/`Cards` 及各卡片）、`Message`/`MessageBlock`、`PostMessageRequest`、`ActionRequest`（`AnswerActionRequest`/`BgkillActionRequest`/`QAddActionRequest`/`QEditActionRequest`/`QMoveActionRequest`/`EmptyActionRequest`）、`ActionResponse`、`ErrorResponse`、`SseEvent`、E2EE（`E2eeInfoResponse`/`E2eeHandshakeRequest`/`E2eeHandshakeAck`/`E2eeEnvelope`/`E2eeFrame`）等。
- `docs/api/native_api_v1.openapi.json`：OpenAPI 3.1.0；`servers: [{"url":"/api/v1"}]`，全局 `bearerAuth`（仅 `/health`、`/pair` 显式 `security: []`），每条路由的请求/响应 `$ref` 指向上述 `$defs`；`/sessions/{sid}/events` 标注 `text/event-stream`，`/sessions/{sid}/images/...` 标注 `image/*` binary。
- 校验方式：`viewer/contract.py`（纯标准库 JSON Schema 子集校验器，含自身负例测试）在 `viewer/test_contract.py` 中对真实 viewer + fake bridge fixture 的 devices/projects/sessions/snapshot/actions/SSE 响应与动作请求体做 schema 校验；`scripts/gates/g1_api_e2e.py` 对 `scripts/native_fixture.py` 的实时响应追加同类契约断言。契约变更必须同步修改这两个文件 + `viewer/contract.py`（若用了新关键字）并跑门禁。
- 本地 CI：`scripts/ci_local.sh`（GitHub Actions 已停用删除）运行 viewer tests（含契约测试）、`ruff check viewer/`、G8 设计系统守卫、`npm test`（bridge 扩展）、`PiKit swift test`、`xcodegen generate` + iOS Simulator / macOS 无签名 build；`--gates` 追加 `scripts/native_gate.sh`（G0–G8）。

## 认证
- `POST /pair`（默认严格下只能经 `/api/v1/e2ee/rpc` 调用；明文 `/pair` 返回 426）body `{"token":"<一次性配对令牌或 master token>","name":"iPhone","readonly":true?}`：配对令牌由 `pi-eink-pair` 签发（60 分钟 TTL、单次消费、服务端只存 sha256 于 `~/.pi/eink/pair-tokens.json` 0600）；过期/已用/重放 403 `invalid_token`；master token 仅作离线恢复凭据。
  → 200 `{"deviceToken":"...","deviceId":"...","name":"...","caps":"full|readonly"}`（`readonly:true` 时 `caps="readonly"`，默认 `full`）；错误 403 `{"error":"invalid_token"}`。设备存 `~/.pi/eink/devices.json`（原子写，0600）。
  - 失败限速：按 `client_ip`（无则 `peer_ip`）记录失败时间戳，600s 窗口内失败 5 次后后续请求返回 429 `{"error":"too_many_attempts"}`；配对成功清空该 IP 记录。
- `GET /me` → `{"id":"...","name":"...","caps":"full|readonly","version":"1","pushEnabled":true|false}`：`pushEnabled` 仅当本机 viewer 配置了 APNs provider（`EINK_APNS_KEY_ID`/`EINK_APNS_TEAM_ID`/key 文件，均可读且有效）时为 `true`，自建默认安装没有 APNs key → `false`；旧 server 可缺省，客户端按 `false` 处理（不请求通知权限、隐藏通知设置）。
- 只读模型：原生 App 的只读态只看设备 `caps`（`/me` 的值；设备记录缺 `caps` 字段时 fail-closed 按 `readonly`）。旧 Web/e-ink 的「只读网络 + PIN unlock」**不在 `/api/v1` 暴露**：动作白名单不含 `unlock`/`readonly`，仍只属于 Web/e-ink。
- `GET /health` → `{"ok":true,"version":"1"}`（无需鉴权）

## E2EE（`/api/v1` 端到端加密，阶段 1 服务端）

完整协议契约见 **`docs/E2EE.md`（唯一事实源）**；本节只列接入点与错误码。实现：`viewer/e2ee.py`（Noise_NK_25519_ChaChaPoly_SHA256 状态机 + 会话/重放/限流 + 静态密钥 `~/.pi/eink/daemon-keypair.json` 0600），接入 `viewer/api.py` 的 `handle_get/handle_post/handle_delete`；配对码工具 `viewer/pairing.py`。

- `GET /api/v1/e2ee/info`（无鉴权，明文 JSON）→ `E2eeInfoResponse`：`{"version":1,"enabled":bool,"required":bool,"publicKey":"<标准 base64 44 字符>","fingerprint":"sha256:<64 hex>","protocol":"Noise_NK_25519_ChaChaPoly_SHA256","prologue":"pi-eink-e2ee/v1"}`；`cryptography` 不可用时 `enabled:false`（公钥/指纹为空串），客户端不得启用 E2EE。
- `POST /api/v1/e2ee/handshake`（无鉴权，明文 HTTP，`application/octet-stream`，body ≤ 1024 字节 = Noise NK 消息 1，payload `{"v":1,"ts":<unix 秒>,"rid":"<32 位小写 hex>"}`）→ 200 `application/octet-stream` + 响应头 `X-Pi-E2EE-Session: <32 位小写 hex>` + body = Noise NK 消息 2（payload `{"v":1,"ok":true}`）；错误：400 `e2ee_bad_handshake`（统一不区分原因）、429 `too_many_attempts`（按 IP 600s 内最多 60 次）、503 `e2ee_unavailable`（缺 `cryptography`）。时间窗 ±300s；握手 rid 全局去重（TTL 600s，上限 8192）；会话上限 256（逐出最旧）、空闲 2 小时过期、绝对 24 小时过期。
- `POST /api/v1/e2ee/rpc`（外层加密通道，`X-Pi-E2EE-Session: <sid>`，body = `nonce(12) || ChaCha20Poly1305(client→server, aad="pi-eink-e2ee/v1 request:<sid>")`）→ 200 `application/octet-stream` 加密帧流（`head` / `data` / `end`，`index` 从 0 严格连续，`aad="pi-eink-e2ee/v1 response:<sid>:<index>"`，单帧 ≤ 1 MiB、`data` 原始字节 ≤ 256 KiB；SSE 每个写出片段一帧，含心跳 `: ping`）；业务状态码在密文首帧 `head.status` 内。外层错误（明文 JSON，按校验顺序）：413 `e2ee_too_large`（body > 16 MiB）、401 `e2ee_session_expired`（未知/过期会话）、400 `e2ee_bad_envelope`（解密/解析/字段/path/header/body 非法）、400 `e2ee_stale`（ts 超 ±300s）、400 `e2ee_replay`（会话内 rid 重放）、503 `e2ee_unavailable`。
- 内层派发：解密信封后构造隔离包装 handler（只准白名单 headers：`Authorization`、`Accept-Language`、`X-Eink-Lang`、`Last-Event-ID`、`Content-Type`、`Accept`；未知 header 忽略；含 CR/LF 或非字符串或总长 > 8 KiB → 400 `e2ee_bad_envelope`）调用现有 `handle_get/handle_post/handle_delete`，因此 Bearer 鉴权、caps/readonly（只读写 403 `{"ok":false,"error":"readonly"}`）、`/pair`、所有既有路由与错误语义不变；内层 `path` 必须以 `/api/v1/` 开头且禁止 `/api/v1/e2ee*` 与 `..`/`.` 越界路径。
- **默认严格 E2EE**：任何明文 `/api/v1/*`（`health`、`e2ee/info`、`e2ee/handshake`、`e2ee/rpc` 例外）在鉴权前返回 `426 {"error":"e2ee_required"}`（含明文 `/pair`）；新 App 配对只在 `/api/v1/e2ee/rpc` 内调用 `/pair`；e-ink Web 通道（`/`、`/act/*`、`/data`）不受影响；启动时若 `cryptography` 不可用则 viewer 退出非零（fail-closed）。仅测试/临时兼容旧端时可显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1` 恢复明文旧窗口（`required=false`）。
- 依赖：`cryptography` 装在 `~/.pi/eink/pydeps`（`install.sh` / `scripts/ci_local.sh` 负责安装；`viewer/e2ee.py` 导入前自动把 `PI_EINK_PYDEPS` / `~/.pi/eink/pydeps` 加入 `sys.path`）；缺库时 `enabled:false`、握手/RPC 503 `e2ee_unavailable`，不静默降级。部署后核对：`curl -s http://127.0.0.1:8000/api/v1/e2ee/info`、`stat -f '%Lp' ~/.pi/eink/daemon-keypair.json` = 600、`python3 viewer/pairing.py --fingerprint`。

## 设备管理
- `GET /devices`（任意有效 Bearer 可读）→
  `{"devices":[{"id":"...","name":"...","caps":"full|readonly","createdAt":1700000000000,"current":false,"pushEnabled":false}]}`
  - `createdAt` 为 epoch 毫秒（`int(time.time()*1000)`）。
  - 绝不返回 `token` 字段，也绝不返回 APNs push token（只回 `pushEnabled: true|false`）；
  - `current=true` 当且仅当 `ident.id == device.id` 且 `ident.id != "master"`；
  - 稳定排序：按 `createdAt` 升序、再按 `id` 升序。
- `POST /devices/push` body `{"token":"<APNs device token>","platform":"ios|macos"?}`：登记**调用者自己**这台设备的 APNs token（full caps 必需；只读 403 `{"ok":false,"error":"readonly"}`）。
  - 校验：`token` 必须为 hex 字符串、32–200 字符（否则 400 `{"ok":false,"error":"invalid_token"}`）；`platform` 缺省 `ios`，仅接受 `ios|macos`（否则 400 `{"ok":false,"error":"invalid_platform"}`）；非法 JSON 400 `invalid json`。
  - master token 不是设备记录 → 404 `{"ok":false,"error":"not_found"}`；
  - 成功 200 `{"ok":true,"device":{...含 pushEnabled:true}}`，**不回显 token**；token 只存 `~/.pi/eink/devices.json`（原子写，0600，字段 `pushToken`/`pushPlatform`/`pushEnabled`）。
- `DELETE /devices/push`：注销调用者自己这台设备的 push token（full caps；只读 403 `readonly`；幂等；设备本身仍保持配对）→ 200 `{"ok":true,"device":{...pushEnabled:false}}`；master 404。
- `DELETE /devices/{id}`：仅 `caps="full"` 可调用；只读 403 `{"ok":false,"error":"readonly"}`；不存在 404 `{"ok":false,"error":"not_found"}`；成功删除并原子持久化 `devices.json`（0600）→ 200 `{"ok":true}`。
- `POST /devices/{id}/caps` body `{"caps":"full"|"readonly"}`：仅 `caps="full"` 可调用；只读 403 `{"ok":false,"error":"readonly"}`；非法 caps 400 `{"ok":false,"error":"invalid_caps"}`；当前设备把自己降级为 readonly 400 `{"ok":false,"error":"cannot_downgrade_current"}`；不存在 404 `{"ok":false,"error":"not_found"}`；成功持久化 → 200 `{"ok":true,"device":{"id","name","caps","createdAt","current"}}`。
- 只读 caps 强制：除 `/pair` 外所有 POST 路由（`projects/enter`、`projects/roots`、`sessions/{sid}/messages`、`sessions/{sid}/actions/*`、`sessions/{sid}/resume`、设备管理写操作）在 `ident.caps != "full"` 时返回 403 `{"ok":false,"error":"readonly"}`；GET/SSE/queue 读取仍允许。

## 项目 / 会话
- `GET /projects?limit=40&offset=0&q=` → 
  `{"projects":[{"path":"/abs","name":"demo","shortPath":"~/…","live":true,"running":false,"sessionId":"...","sessionIds":["..."]}],"total":N,"hidden":N,"hasMore":bool,"nextOffset":int|null,"roots":["/abs/root"],"tempSessions":[]}`
  - 项目来源：live bridge 的 cwd + `PROJECT_ROOTS` 下直接子目录；**只返回主工作目录**——临时目录（`/tmp`、`/private/tmp`、`/var/folders`、`/private/var/folders` 且不在项目根下）与 git worktree（`.git` 为指针文件、或目录名含 `worktree` / `-wt` / `_wt`）都不进 `projects`（例外：当前运行中的 viewer 自身 checkout 根目录在 worktree 环境开发/测试时仍视为主工作目录）；`tempSessions` 保留字段但恒为 `[]`（客户端不再显示临时会话）；
  - `/sessions` 只返回**主会话**：排除 `session_info` 带 name 的 workflow/subagent 子会话、`sessions` 根目录下的散落子会话文件、以及嵌套在会话目录下的 `run-*/session.jsonl` 等子会话；对应的项目路径为临时目录或 worktree 时返回空列表；
  - `limit` 默认 40、最大 200；`offset` 分页；`q` 对 name/path/shortPath 大小写不敏感子串搜索；`hidden = max(0, total - offset - len(projects))`，`hasMore = hidden > 0`；
  - 每个项目的 `sessionIds` 列出该 cwd 下全部 live session（按 updatedAt 倒序），`sessionId` 是第一个（兼容旧字段）。
- `GET /workbench[?focus=<sid>]` → `{"attention":[SessionSummary...],"focus":SessionSummary|null,"recent":[SessionSummary...]}`：原生首页工作台聚合。可选 `focus` 为手动固定的会话 id：**显式 pin 永远优先**（包括处于 attention 的等待会话）：先在当前 live/recent 行中匹配；若不在 12 条最近缓存中，则通过会话索引解析并校验 main session 与配置 roots 后作为 `focus`（找不到/已删除/不在 roots 内则回退自动选择）；pin 到等待会话时它仍会保留在 `attention` 数组里（保持「需要你」数据完整），原生客户端把该行从「需要你」卡片中剔除以避免与 focus hero 重复。`attention` 仅 live 且 `waiting ∈ approval|ask|ui`（approval > ask > ui，其次 `updatedAt` 解析为 epoch 倒序；只读 caps 按 `/sessions` 规则隐藏 approval/ask）。自动 `focus` 在存在 live 会话时只从 live 中选：优先 `busy` 或有 `bgRunning>0` 后台任务在跑（活跃）的非 attention live 会话，其次 `updatedAt` 最新的非 attention live 会话；若所有 live 都在 attention 中则为 `null`（不会落到无关历史会话），仅完全无 live 会话时回退最近非 attention 历史会话。`recent` 是排除 attention/focus 后按 `updatedAt` 倒序最多 5 条；每个 session 额外带 `projectName`（cwd 目录名）。**`updatedAt` 表示会话最近一次完成时间（最后一条 `stopReason` 非 `toolUse`/`pending` 的 assistant 消息时间戳），其次回退会话文件 mtime，最后回退 bridge 注册表时间，绝不是 bridge 每 60s 刷新的心跳或首页刷新时间**；live/dead 行统一按此时间展示“xx 时间前”并参与 focus/recent 排序。Live 会话每次实时读取（按活动时间倒序）；dead/recent 行使用 10s 服务端 TTL 缓存，缓存 key 为 `(SESSIONS, roots)` 且在锁内 single-flight 填充，切换 project roots（`POST /api/v1/projects/roots`）会调用 `clear_api_caches()` 清空。
- `GET /portfolio` → `{"lines":[...],"meta":{...}}`：可执行 work ledger + 声明业务线。声明来自 `~/.pi/eink/portfolio.json`（`PORTFOLIO_FILE`，缺失/非法 JSON/非对象 lines → `{"lines":[],"meta":...}` 200）：`lines[]` 最多 20 条，`name` 必填，`id` 缺省取 `name`（重复 id 只保留第一条），`next/blocker` 最长 200 字（POST 读写校验；预置超长值原样返回，`reviewedAt` 非有限值归 0），`reviewedAt` 为服务端写入的 epoch ms（`0` 表示未复盘），`metrics` 最多 6 条、`dirs` 最多 20 条（相对 project root 或绝对路径/`~`）；`summary/stage/metrics` 仅为旧文件兼容字段，UI 不再作为主信息。每条 line 返回 `dirs`、可见主项目 `projects`（同 `/projects` 规则，一个目录只归第一条声明线）以及服务端推导的 `derived:{liveCount,busyCount,waitingCount,lastActivityAt,status:"waiting|busy|live|idle|no_sessions",attentionReasons:[blocker|waiting|no_next|stale_review]}`（优先级 waiting > busy > live > idle > no_sessions；`idle`=有声明项目但无 live 会话，`no_sessions`=未关联任何项目；`stale_review` 默认 7 天；状态不接受客户端手填）。`meta:{generatedAt,staleAfterDays:7,counts:{total,attention,unreadBrief}}`（`unreadBrief` 来自 supervisor brief 未读状态）。GET 只读设备也可访问；`derived.waiting` 遵循 readonly 规则（approval/ask 仅 full caps 可见，readonly 仅 ui）。派生用 live 会话按 `(SESSIONS, roots, caps)` 缓存 10s（`clear_api_caches` 清除），避免首页 2s 轮询重复探测 bridge。
- `POST /portfolio/lines/{id}` JSON `{"next":"...","blocker":"..."}`（两个字段必填且均为字符串；full caps，只读 403）：缺失/空 body/非字符串/空白折叠后任意字段 >200 字 → 400 `{"ok":false,"error":"invalid_line"}`（不会静默清空另一字段）；未知 id 404 `line_not_found`；文件损坏 500 `ledger_unreadable`（不覆盖原文件）；成功原子写回 `portfolio.json`（进程内锁串行化、保留未知键/其他 line，tmp 以 0600 创建、tmp 名带 pid）并由服务端写入 `reviewedAt=now`，返回 `{"ok":true,"line":{...完整 PortfolioLine，含 derived/projects}}`（重启/下次 GET 仍生效）。
- `GET /supervisor/brief` → `{"state":"disabled|never|ready|unavailable|invalid","generatedAt":int|null,"read":bool,"report":SupervisorReport|null,"error":string|null}`（App 首页：header 固定显示简报入口，full caps 且 `state=ready && !read` 时入口带未读角标并在「需要你」顶部显示未读主管简报卡（显示 `overallGoal` 优先于 summary/项目与阻塞数/生成时间），点击打开简报并标记已读；只读 caps 不显示未读角标和该卡以避免无法清除的未读态；台账页同时刷新 ledger 与 brief，brief 概览卡与每行业务线展示主管状态/进度/下一步/风险，业务线详情增加「主管评估」区块）（无有效简报时：配置 `enabled=false` 或缺 `sessionId` → `disabled`；已启用但尚未运行 → `never`；上次失败 → `invalid`/`unavailable`；已有有效简报始终 `ready`）：只读主管简报。`report.schemaVersion=1`（必填）、`generatedAt`（必填整数 ms）、`overallGoal`（可选，≤600 字，跨项目整体目标）、`summary`、`projects[{lineId,name,status,progress,changes[{kind,ref,summary}],risks,suggestions[{id,title,rationale,nextAction,evidence[{kind,ref,quote}]}]}]`、`openLoops`；`additionalProperties:false`，`quote` 必填非空。`POST /supervisor/read`（full caps，body `{}`）→ 200 `{"ok":true,"readAt":int}` 清未读（服务端未读比较接收时间 `lastSuccessAt`，mark_read 取 `max(now,lastSuccessAt)`，模型时间戳不会造成永久未读）；`POST /supervisor/run`（full caps）→ 立即 202 `{"ok":true,"accepted":true}`（同步仅做 enabled/session/bridge/idle 预检，snapshot/git/send 在后台单飞线程执行；重复点击/已有 pending 报告返回 409 `supervisor_busy`），disabled → 409 `supervisor_disabled`，会话/bridge 不可用 → 503 `supervisor_unavailable`；只读设备 POST 403。`error` 映射：`report_invalid:*` → `invalid`；`supervisor_unavailable`/`bridge_error`/`report_timeout`/`watcher_error` → `unavailable`。
- Supervisor 运行态：配置 `~/.pi/eink/supervisor.json`（0600；`enabled=false` 默认，`sessionId`，`projectCwd` 默认 `~/Documents/Program/heiyunshan`，`intervalSeconds` 默认 86400，`quietStart=23`/`quietEnd=8`，`maxReportBytes`，`model` 可选：非空时每次触发先向主管会话发 `/model <model>`（失败则中止并记 `supervisor_unavailable`），推荐 `sushi/qwen4` 本地模型做长分析）；状态与报告在 `~/.pi/eink/supervisor/`（`snapshot.json`、`brief.json`、`state.json`、`incoming-<id>.json`，目录 0700、文件 0600 原子写；仅保留当前 brief，不保留历史副本）。viewer 后台 watcher 轮询（30s tick，禁用/静默/间隔/主管 busy/已有手动队列不触发），通过 live supervisor bridge `/act/say` 发送固定 prompt（`supervisor_prompt_v7`：无变化即不报——相对 `previousBrief` 无新提交/新会话/新失败且 status、ledger blocker/next 未变的项目，status=`unchanged`、progress 一行 ≤40 字、changes/risks/suggestions 留空；硬配额：overallGoal 一句 ≤80 中文字（不逐项目罗列）、summary ≤300 字（2-4 行 `- ` 简短要点，先写 ≤3 条必看），正文不得写 session id/commit sha/路径/工具名（仅 evidence/change ref/quote 保留技术引用）、progress ≤120 字、rationale ≤80 字、evidence quote ≤60 字、每项目 ≤2 条建议 × 每条 ≤2 条证据、openLoops ≤6 条 × 每条 ≤160 字；projects 必须覆盖快照全部项目（≤20），status 限定 `unchanged|live|active|busy|waiting|blocked|idle|done|completed|failed|paused`；`previousBrief` 快照附带上次每项目 status/progress/changeRefs/riskCount/suggestionTitles 供做 diff）；发送前校验目标为 bridgeless 生产路径下的 main session 且 `cwd == projectCwd`；supervisor 报告校验严格：必填字段/类型/无额外键/非空 quote/唯一 lineId 与 suggestion id/openLoops 字符串数组/证据 ref 必须在对应项目 snapshot allowlist 内/`generatedAt` 在 snapshot ±24h 且不晚于当前时间/不覆盖更旧 brief/超过 `maxReportBytes` 拒绝；失败保留上一份有效简报并记录 `lastError`。主管只读项目/session/ledger/git 快照（todos/tests 仅当快照行提供时可用），并为每个项目附带只读 `zcode` 字段读取 zcode harness（`~/.zcode/cli`，可用 `EINK_ZCODE_DIR` 覆盖）：`zcode.sessions` 从 `db/db.sqlite` 只读查询该项目目录的 zcode 主会话（排除 `subagent_child`/`workflow_child`/`selection_side_chat`，避免子任务噪声；`childCount` 记录被排除数）：最多 5 条 recent（`id/title/updatedAt/outcome/progress`，progress 是最后一条 assistant 文本片段 ≤300 字）+ 最多 12 条 24h 内 `windowSessions`（`id/title/updatedAt/outcome`）+ `total/windowCount/lastActivityAt`，`zcode.memories` 从 `memories/projects/<name>-<hash>/memory/*.md` 取最多 8 条（`name/description/type/updated/excerpt`）；DB 缺失/异常只降级为空不阻塞快照。证据/变更 kind 新增 `memory`（ref = 该项目的 memory name），`session` kind 同时允许 pi 与 zcode 的 session id（按项目 allowlist 隔离），只向 incoming 文件写报告；不自动改代码/队列/分叉/ledger。incoming 等待超时 10min 写 `report_timeout`；状态与触发用进程内锁串行化。`GET /sessions/{sid}/snapshot` 等既有接口不变。
- `POST /projects/roots` body `{"roots":["/abs/dir", ...]}` → 200 `{"ok":true,"roots":[...]}`；校验绝对路径/存在且为目录/最多 20 个/至少一个，写入 `~/.pi/eink/project-roots.json`（0600），覆盖 `EINK_PROJECT_ROOTS` 默认值；错误 `{"ok":false,"error":"..."}` 400，只读 caps 403。
- `GET /version` → `{"apiVersion":"1","viewerRev":"<git rev>","bridgeProtocol":2,"minAppVersion":"0.1.0","sessions":[{"id","title","cwd","live":true,"busy":false,"protocol":2|null,"features":[...],"legacy":false,"canReload":true}]}`：列出运行中的主会话 bridge 协议/能力；旧 bridge 无 `protocol/features` 时 `legacy=true`；`canReload` 仅在非 busy 且支持 reload 时为 true。
- `POST /maintenance/reload-sessions`（full caps；body `{}` 或 `{"ids":[...]}`）→ `{"ok":true,"reloaded":[ids],"skipped":[{"id","reason":"busy|unsupported|offline"}],"failed":[{"id","msg"}]}`；默认只重载 `legacy && !busy` 的主会话，逐个转发 bridge `/act/say` `text=/reload`；busy 不调用 bridge。
- `GET /files?project=/abs&path=<相对路径>` → `{"root":"...","path":"src","parent":"","entries":[{"name","path","kind":"dir|file","size":int,"mtime":"..."}],"truncated":bool}`：列项目内目录（目录优先、名称升序、跳过 `.git`、上限 1000 条；`project` 必须在 `project_roots()` 之下且通过 `is_main_workdir`，否则 404 `project_not_found`）。`path` 相对 project，`..` / 符号链接逃逸 → 400 `outside_project`，目录按文件读 → 400 `is_a_directory`。
- `GET /file?project=/abs&path=<相对路径>[&raw=1]` →
  - 文本：200 `{"kind":"text","path","size":int,"truncated":bool,"language":"python|...","content":"..."}`（最多 512 KiB，超出 truncated=true）
  - 图片（png/jpg/jpeg/gif/webp）：无 `raw=1` 返回 `{"kind":"image","path","size":int,"mime":"image/png"}`；`&raw=1` 直接返回图片字节 + `Content-Type: image/*`（>512 KiB → 413 `too_large`）
  - 其它二进制：`{"kind":"binary","path","size":int,"mime":"application/octet-stream"}`（不含内容）
- `GET /sessions?project=/abs` → `{"sessions":[{"id","project","cwd","title","live":bool,"port":int|null,"busy":bool,"waiting":"approval|ask|ui|","bgRunning":int,"updatedAt":"...","messageCount":int}]}`（live 优先，最近 50；`busy` 仅 live 会话可能为 true，来自 bridge `/state` 的 `idle is False`，非 live 恒 false；`bgRunning` 来自 bridge `/state.bg` 中 `status == "running"` 的任务数，非 live/旧 bridge 恒 0，后台任务运行中时列表按活跃/执行中状态展示；`waiting` 仅 live 会话可能非空，按优先级 `approval`（`pending.json` 且归属该 bridge 端口）> `ask`（`/state.ask` 且有有效问卷）> `ui`（`/state.uiPrompt` 活跃），其余为 `""`；只读 caps 只报 `ui`（只读设备看不到审批/问卷卡片）；`updatedAt` 为会话最近一次完成时间（最后 assistant stop 时间戳，回退文件 mtime / bridge 注册时间），排序与首页 focus/recent 均据此而非 60s 心跳）
- `GET /sessions/{sid}/snapshot?limit=50` →
```json
{
  "session": {"id":"...","cwd":"...","project":"...","title":"...","live":true,"port":8012,
    "busy":false,"activity":"","activityKind":"","runPhase":"idle","busySinceMs":null,
    "model":"provider/id","thinking":"medium",
    "context":{"tokens":1,"window":100,"percent":1},"queued":0,"pending":false,
    "waitingForUser": null,
    "uiDialog": null,
    "trusted": true, "resources": {"tools":3,"toolsAvailable":4,"commands":6,"skills":1,"prompts":2},
    "branching": {"count":1,"points":[],"summaries":0},
    "caps":"full","usage":{"input":0,"output":0}},
  "messages": [Message],
  "runtime": {"seq":12,"busy":false,"activity":"","activityKind":"","usage":{"input":0,"output":0},"epoch":"<viewer process epoch>"},
  "cards": {"ask":[],"approval":null,"queue":[],"todos":[],"bg":[],"workflows":[],"subagents":[]},
  "cursor": "12"
}
```
- `queued` / `pending`：`queued` 是 pi-eink bridge 自有可编辑队列条数（`GET /sessions/{sid}/queue`、App 队列页）；`pending` 是 pi 原生队列是否非空的布尔值（extension 只能读 `hasPendingMessages()`，无法列出条目）。两者独立：pi 原生队列先执行，bridge 队列在每轮 `agent_settled` 后逐条投递；App 只在 `pending=true` 时显示「电脑端另有 pi 原生排队消息」提示。
`cards.subagents` 每项可带 `id`（pi-subagents run id，用于点击进入详情）、可选 `workflowId`（所属 pi-subagents workflow run）与 `workflowRelation`（`parallel|serial|mixed`，由父 run 的 resource/trace/步骤时间推导）；父 workflow run 自身不作为 subagent 行返回，客户端按 `workflowId` 聚合为一个分组头显示并行/串行关系。`cards.todos` 只返回当前活跃批次（pending/in_progress + 当前用户 turn 内完成的任务），不返回之前 turn 已完成的历史累计任务；全部完成且 assistant 已结束时返回 `[]`。
- `waitingForUser`：可选对象 `{active:true, kind:"select|confirm|input|editor|custom", title:"...", at?:ms}`，来自 bridge `/state.uiPrompt`（Pi 原生 `ui_prompt_start/ui_prompt_end` 生命周期的 observe-only 状态）；没有阻塞式 `ctx.ui` 对话框或旧 bridge 时为 `null`。**不可操作**：API 不提供该对象的 respond 路由，App 只显示「等待电脑端完成交互」横幅，不会伪造按钮。
- `uiDialog`：可选对象 `{id, kind:"select|confirm|input", title, message, options:[string], placeholder, at:int, timeoutMs:int}`，来自 bridge `/state.uiDialog`（bridge 拦截共享 `ExtensionUIContext` 的 `confirm/select/input`，先给 App 回复窗口，超时或无 App 活跃轮询时回退桌面 TUI；`editor`/`custom` 不拦截仍走 `waitingForUser` 横幅）；无对话框、只读 caps 或旧 bridge（`/state.features` 缺 `uiAnswer`）时为 `null`。App 渲染可回复卡片并通过 `actions/uianswer` 回复；超时后同一对话框回退桌面，桥端旧 id 返回 409。**双通道并行**：bridge 拦截后桌面 TUI 对话框照常立即弹出，同时该对话框持续以 `uiDialog` 暴露给 App（不再依赖最近是否有 App 轮询，也没有 app-first 超时回退）；任一方先回答即生效，App 回答会通过 `AbortSignal` 自动关闭桌面弹窗，桌面回答则清除 `uiDialog`。`uiDialog.timeoutMs` 仅在调用方传了 `opts.timeout` 时非 0。存在 `uiDialog` 时 `/sessions` 的 `waiting` 报 `ui`（进入首页「需要你」attention，打开会话即可看到回复卡片）。**旧空闲 bridge 自动升级**：打开会话（snapshot）或首页/列表轮询（`/sessions`）时若 live bridge 为 protocol≥2、带 `reload` 但 `features` 缺回填能力（`uiAnswer`/`uiAnswerLive`/`multiImage`）且 `idle=true`，viewer 后台向该 bridge 转发 `/act/say text=/reload`（30s 冷却、每个会话最多 3 次，能力齐全后清除记录），下一次轮询即拿到可回复能力；busy 会话跳过（被 `ctx.ui` 阻塞的会话无法处理 `/reload`，需先在桌面应答）。
- `liveText` / `liveTextPlaceholder` / `liveBody` / `liveToolText`：忙碌时活动卡片内的实时内容。`liveText` 是兼容旧版的单行文本（viewer 裁剪为约 36 个半角宽度、超出加 `…`）；`liveBody` 是流式 assistant **普通 `text`** 的多行尾部（保留换行，最多约 1200 字符尾部、丢弃半行开头），供 App 卡片内固定两行滚动视口使用；`liveToolText` 是当前工具流式输出（bridge `/state.toolText`，来自 `tool_execution_update.partialResult` 的 text 内容）的多行尾部，供 bash/工具执行时同样的两行滚动视口使用。**只显示 text，不显示 thinking**：bridge `/state.liveText` 只在 assistant `text` block 存在时下发内容（仅 thinking 时 `liveText` 为空、`liveTextKind=thinking` 仅表示阶段）；viewer 忽略 `liveTextKind=thinking` 的文本且不再从持久 thinking 行生成回退；无 text 时 viewer 从 5 条固定占位文案（按 `X-Eink-Lang`/`Accept-Language` 选 zh/en 池）中按 `(sessionId, runStartedAt/最后用户时间)` 稳定选一条并置 `liveTextPlaceholder=true`（App 使用本地化占位文案）；`busy=false` 时这些字段均省略。App 在固定高度卡片内只滚动两行文字（新内容从底部进入、旧内容向上滚出，卡片本身不移动；Reduce Motion 直接切换），并在运行开始或阶段切换时让活动卡片从下方 14pt 弹簧上移至原位。
- `runPhase`：`idle|running|settling|compacting|retrying`，来自 bridge `/state.phase`（pi 生命周期事件：`agent_end` 只是 settling，只有 `agent_settled` 回到 idle；自动/手动压缩期间 `compacting`，overflow 压缩重试 `retrying`）。旧 bridge 缺该字段时 viewer 按 `busy ? "running" : "idle"` 兜底；App 用它区分「压缩中/重试中/收尾中」，不再把 settling 误判为空闲。
- `busySinceMs`：`int|null`，当前 agent run 的实际开始时间（epoch 毫秒），来自 bridge `/state.runStartedAt`（`agent_start` 时写入、`agent_settled`/stop/新 session 清空）；仅 `busy=true` 时非空。App 用它渲染 `activity.card`、底部状态与执行详情右上角 elapsed，重开/切回运行中会话不会从 00:00 重新计时，也不会因客户端轮询延迟漂移；旧 bridge 缺该字段时为 `null`，App 回退到当前 turn 最后一条 user 消息时间戳（仅合理时间窗内）或本地观察时间。
- `trusted`：`bool|null`，来自 bridge `/state.trusted`（`ctx.isProjectTrusted()`）；旧 bridge 或无法判定时为 `null`。App 在会话页对 `false` 显示未信任警告横幅，会话设置页展示该行。
- `resources`：`{tools?, toolsAvailable?, commands?, skills?, prompts?}`（可选，整对象为 `null` 时省略语义）；bridge 用 `pi.getActiveTools()/getAllTools()/getCommands()` 统计（5s TTL 缓存），App 在会话设置页展示「已加载资源」。
- `branching`：`{count, points, summaries}`；viewer 按 JSONL v2/v3 的 `id/parentId` 从叶子（最后追加条目）回溯活动分支：`points` 是活动分支上的分叉条目 id（>1 子节点），`summaries` 是活动分支上的 `branch_summary` 条数，`count` 是叶子数（线性/旧 v1 文件无 `parentId` 时恒为 `{count:1,points:[],summaries:0}` 且不过滤）。`messages`/`inputs` 仅包含活动分支条目；被放弃分支不会串入时间线或 minimap。`count > 1` 时 App 显示会话分支提示横幅。
- `activity` / `activityKind`：`activity` 保持 Web 端原有 `▸ ...` 单行文本；`activityKind` 为 `tool`（当前有未返回的 toolCall，`activity` 为工具名+参数摘要）、`thinking`（最新 thinking）、`text`（最新 assistant 文本）或 `""`（本轮尚未产出/空闲）。模型仍在流式但尚无持久 assistant 行时，viewer 用 bridge `/state.liveTextKind` 补齐阶段：有流式普通 text 时优先 `activityKind=text`（即使此前持久行是 thinking）；仅占位无文本时按 `thinking` 处理，并给 `activity` 一个 `▸ …` 占位，避免旧 0.1.7 在 `activity` 为空时固定显示「等待模型响应…」；新 App 卡片头部用它渲染阶段文案（正在执行工具/正在思考/正在回复/正在准备）与本地 elapsed，下方固定两行滚动视口显示 `liveBody`（text）或 `liveToolText`（tool，缺省回退工具名+参数）或无文本时的固定占位文案，不再从字符串猜阶段。
- `GET /sessions/{sid}/messages?limit=50&before=<messageId>` →
  `{"messages":[Message],"nextBefore":"<id or null>","nextAfter":"<id or null>","total":N}`（无 before 取尾部）
  `anchor=<messageId>` 取目标附近的有限窗口（目标在前约 1/4 处，返回 `nextBefore`/`nextAfter`）；`after=<messageId>` 追加更新窗口，用于历史窗口懒加载而不一次拉全会话。同时传多个游标时优先级为 `anchor > after > before`；`nextAfter` 对旧 server 可缺省（客户端按 nil 兼容）。
- `GET /sessions/{sid}/inputs` →
  `{"inputs":[{"id":"...","preview":"<=280 chars","hasImage":false,"truncated":false}],"total":N}`（全会话 human input 轻量索引，不含图片/助手正文；客户端输入定位轨用它显示所有条目，跳转时只懒加载目标窗口）
- Message:
```json
{"id":"...","role":"user|assistant|tool|system|note|compaction","timestamp":123,
 "name":"bash","isError":false,
 "blocks":[{"type":"text","text":"markdown raw"},{"type":"thinking","text":"..."},
   {"type":"tool_call","name":"bash","arguments":"{\"command\":\"ls\"}"},
   {"type":"image","mime":"image/jpeg","url":"/api/v1/sessions/<sid>/images/<messageId>/<blockIndex>"}]}
```
   `role=note` 附带 `customType` 与 `text`（如 `subagent-notify`、`background-task-notification`、其它可见 custom_message）。
   `role=compaction` 用于压缩与分支摘要条目：附带可选 `compaction` 元数据对象 `{kind:"compaction|branchSummary", tokensBefore?:int, firstKeptEntryId?:string, fromId?:string}`（旧 server 无该字段，`blocks` 内仍是摘要文本）；JSONL `type="branch_summary"` 条目同样转为 `role="compaction"` + `kind:"branchSummary"` 并带 `fromId`，只出现在活动分支上。
   `role=assistant` 附带 `stopReason`（`stop|toolUse|error|aborted|length`，取 jsonl 的 `message.stopReason`）；干净结束（`stopReason=stop`）的那条 assistant 消息额外附带 `elapsedMs`（= 该轮首条 user 消息 timestamp 到本条 timestamp 的毫秒差，轮内工具调用时间计入；`error/aborted/length` 或缺失 timestamp 不下发）。
   `background-task-notification`、`subagent-notify` 与 `intercom_message` 还可附带结构化 `details`（白名单字段，未知/空/非法值省略；其它 customType 不下发 `details`；老会话可能缺失，客户端必须容忍缺字段）。`intercom_message` 的 `IntercomMessageDetails` 字段：`fromName` / `fromCwd` / `messageId` / `bodyText`（取自 `details.bodyText`，缺省回退 `message.content.text`）/ `replyCommand` / `expectsReply`（布尔）/ `replied`（布尔，可选；同会话后续存在 `custom(customType="intercom_sent")` 且 `data.message.replyTo == messageId` 的回复时为 `true`，缺省视为未回复，App 据此隐藏「等待回复」徽标；旧无 details 行不回填）；App 用它渲染发送者、完整 Markdown 正文（含结构化问卷选项）与「等待回复」徽标，不再使用 280 字纯文本预览：
```json
{"id":"n1","role":"note","timestamp":1700000004000,
 "customType":"background-task-notification","text":"completed download pkg",
 "blocks":[{"type":"text","text":"completed download pkg"}],
 "details":{"status":"completed","name":"download pkg","id":"b1ce4c57e",
   "exitCode":0,"startTime":1700000000000,"endTime":1700000007000,
   "durationMs":7000,"outputPath":".pi/tasks/x.output","command":"npm run build"}}
```
   - `details`（background）：`status`/`name`/`id`/`outputPath`/`command`/`error`（非空字符串）、`exitCode`（整数，`0` 合法）、`startTime`/`endTime`（毫秒时间戳，正数才下发）、`durationMs`（≥0；源 details 无该字段时由 `endTime-startTime` 派生，负值/缺失省略）。
   - `details`（subagent）：`runs: [{agent, status, durationMs?}]`；`agent` 缺省 `"subagent"`、`status` 缺省 `"completed"`，`durationMs` 为 ≥0 时下发；`runId`/`sessionValue`/`childRuns` 等未声明字段不会透传。
   - `details`（intercom）：`fromName`/`fromCwd`/`messageId`/`bodyText`/`replyCommand` 为非空字符串，`expectsReply`/`replied` 为布尔（`replied` 仅在匹配到回复时为 `true`，否则省略）；`from`/`message` 内 pid/model/attachments 等会话内部字段不会透传。
   - 发送记录：session 里的 `custom(customType="intercom_sent")` 条目（`data.to`/`data.message.text`/`data.messageId`）转成 `role=note`、`customType=intercom_sent` 的消息下发，`details:{toName,bodyText,messageId?}`（白名单）；App 用专属 Intercom 已发送卡片显示「发送给 <target>」+ 正文。
   - 决策结果：session 中 `toolResult` 携带 `details.answers`/`cancelled`（如 `ask_user_question`，兼容 plan/question）时归一为 `role=note`、`customType=ask_user_question_result`，`details:{answers:[{questionIndex?,question?,kind?,answer?,selected?,notes?}], cancelled, globalNote?, unanswered?, error?}`（白名单，长文本截断）；App 用决策结果卡片显示问题、所选选项/多选、自定义输入、备注、取消/失败状态，覆盖历史与实时会话。
```json
{"id":"n2","role":"note","timestamp":1700000005000,
 "customType":"subagent-notify","text":"Background task completed: **reviewer**",
 "blocks":[{"type":"text","text":"Background task completed: **reviewer**"}],
 "details":{"runs":[{"agent":"reviewer","status":"completed","durationMs":7300}]}}
```
   字段 schema 见 `docs/api/native_api_v1.schemas.json` 的 `BackgroundTaskDetails` / `SubagentNotifyDetails` / `SubagentNotifyRunDetails` / `IntercomMessageDetails`。
- `GET /sessions/{sid}/images/{entryId}/{blockIndex}` → 原始图片字节 + 正确 `Content-Type`（鉴权 Bearer）。
- `GET /sessions/{sid}/suggest?q=/mo&offset=0&limit=20` → `{"items":[{"text":"/model","desc":"...","current":false,"group":"builtin"}],"total":25,"offset":0,"limit":20,"hasMore":true}`（透传 bridge `/suggest` 分页字段；`group` 可选：`builtin|extension|prompt|skill|model`，bridge 按命令来源标注，旧 bridge 缺省时客户端不分组；旧 bridge 只有 `items` 时 `hasMore` 省略/视为 false）；`offset` 默认 0，`limit` 1–50 默认 20；带参数的候选优先返回可执行完整命令（如 `/model provider/id`），供客户端直接插入/切换模型；`/model ` 候选超过一页时客户端用 `offset` 继续加载（模型弹窗“加载更多”）。
- `GET /sessions/{sid}/history` → `{"items":["..."]}`（history_list / past_user_messages 合并）。

## agent-autoloop 卡片（`/autoloop`）
- `GET /autoloop`（鉴权后任意设备；readonly 只见 status）→ `{"enabled":bool,"ok":bool|null,"error":string|null,"cards":[AutoloopCard],"recent":[AutoloopRecentCard],"status":AutoloopStatus|null}`。viewer 后台 watcher 用 hub 本人密钥（owner key，仅从 `owner_key_path` 现读 `owner` 字段，永不入日志/响应）每 `poll_secs`（默认 20s，下限 5s）轮询本机 agent-autoloop hub `GET /v1/state`，快照存内存。配置 `~/.pi/eink/autoloop.json`（0600，仅启动时读取一次，重启生效）：`{"enabled":true,"url":"http://127.0.0.1:3350","owner_key_path":"~/.agent-autoloop/config.json","poll_secs":20}`；`url` 仅允许 loopback HTTP 或 HTTPS，否则 disabled（`error:"invalid_url"`）。
  - `error` 取值：`disabled`（未配置/开关关，`enabled:false`）/`invalid_url`/`owner_key_missing`/`hub_auth_failed`/`hub_unreachable`/`hub_bad_response`；首轮轮询完成前 `ok:null`。所有状态下 `cards`/`recent` 恒为数组、`status` 可为 null。
  - `AutoloopCard`（17 键白名单，`additionalProperties:false`）：`id,version,kind,state,title,text,options,recommend,rule,lane,tags,createdAt,decidedAt,closedAt,choice,answer,by`；不透出 hub 的 `link/ref/about/result/fyi`。`choice` 为 0-based 下标；answer 后状态为 `decided`，notice 结案为 `closed`（`decidedAt` 可空、`closedAt` 有值）。`recent` 为 hub recentCards 前 10 条摘要（9 键：`id,kind,state,title,rule,by,choice,decidedAt,closedAt`）。
  - `AutoloopStatus`：`running,queued,doneToday,openCards`（open 卡总数）、`costToday`（`spending.today.cost`，仅当 `missingCost==0` 时给数值，否则 `null`）、`costMissing`、`updatedAt`（viewer 快照时刻 epoch 秒）。币种 `$`。
  - readonly caps：`cards:[]`、`recent:[]`，仅保留 `status`（与既有 readonly 隐藏 approval/ask 卡策略一致）。
- `POST /autoloop/cards/{id}/answer`（full caps；body `{"choice":<int ≥0>}` 或 `{"text":"<1..500 字>"}`，**恰好其一**，否则 400 `invalid_request`，不转发 hub）→ 200 `{"ok":true,"changed":true,"state":"decided|closed"}` 并即时刷新快照；hub 已答/已结（200 `changed:false`）→ 409 `already_answered`；hub 404 → 404 `card_not_found`；hub 400 → 400 `invalid_request`；hub 401 → 502 `hub_auth_failed`；超时/连接失败 → 先对账 `GET /v1/state`（卡已不在 open 列表即视为生效 → 200 `{"ok":true,"changed":true,"state":null}`，否则 502 `hub_unreachable`）；其余 → 502 `hub_bad_response`。disabled → 404 `not_found`。只读设备 POST 403 `readonly`（全局拦截，hub 零请求）。`{id}` 必须为 `^[1-9][0-9]{0,18}$`，否则 400。
- `POST /autoloop/cards/{id}/resolve`（full caps；body `{"reason":"<trim 非空 ≤1000 字>"}`）→ 同映射；成功体 `{"ok":true,"changed":true,"state":null}`。App UI v1 不调用此端点（notice 的「已处理」走 answer `choice:0`）。
- 推送：watcher 对新出现且 `createdAt > lastOkAt` 的 open 卡（kind `ask|notice`，24h 内）经 `push.notify` 发 `kind=autoloop`（`aps.category="PI_AUTOLOOP"`、`cardId`/`action.id` 为字符串、`body` 为卡片标题/正文摘要 ≤160 字、`subtitle=rule`）。推送游标持久化在 `~/.pi/eink/autoloop-notified.json`（0600，原子写）：`{"seen":[id…≤200],"pending":[id…],"lastOkAt":"<ISO>"}`；首次启用只记基线不推；重启/断线重连后按 `createdAt > lastOkAt` 补推；未成功投递（`no_devices`/错误）进 `pending` 下轮重试；`push.notify` 由 `_NOTIFY_LOCK` 串行化（与 approval/ask watcher 共用 dedupe 状态）。

## APNs 推送（服务端，W2 B）
- 实现：`viewer/push.py`（纯标准库；ES256 provider JWT 用 `openssl dgst -sha256 -sign` 自签，DER→R||S 转换在 Python 侧；HTTP/2 发送用 `curl --http2` 子进程，token 经 stdin 配置传入，不出现在 argv 或日志）。
- 环境变量（缺 `EINK_APNS_KEY_ID` / `EINK_APNS_TEAM_ID` / key 文件时整个推送禁用，启动时写一行日志，其它功能不受影响）：
  - `EINK_APNS_KEY_PATH`（默认 `~/.appstoreconnect/private_keys/AuthKey_GQ34W52455.p8`）、`EINK_APNS_KEY_ID`、`EINK_APNS_TEAM_ID`、`EINK_APNS_ENV`（`sandbox`|`production`，默认 `sandbox`）、可选 `EINK_APNS_HOST`（测试用，覆盖 `api.push.apple.com`/`api.sandbox.push.apple.com`）、`EINK_APNS_TOPIC`（默认 `com.wangke.pi.app`）、`EINK_APNS_POLL_INTERVAL`（watcher 轮询秒，默认 2.0）。
- 触发：`server.py` 启动时启 daemon watcher（`push.start_watcher`），每 `EINK_APNS_POLL_INTERVAL` 秒扫一遍 `bridges.json` 里的 live 会话，用现成的 `pending_approval()` + `pending_owned_by(port, data)` 判定审批归属、用 `ask_boxes()` 判定 ask 归属：
  - pending approval → `kind=approval`（payload 含 `sessionId`/`pendingId`/`action:{type:"approval",id,approve:"approve",deny:"deny"}`、`aps.category="PI_APPROVAL"`）；
  - pending ask（每个 `toolCallId`）→ `kind=ask`（`pendingId=toolCallId`、`action:{type:"ask",id}`、`aps.category="PI_ASK"`）；
  - **后台任务不发 APNs**：bridge `/state.bg` 的 completed/failed 只作为 App 内状态卡片/记录展示，不产生推送；旧延迟队列里的 `bg` 项也会被静默丢弃；
  - intercom 消息（session jsonl 尾部 `custom_message[intercom_message]`）→ `kind=intercom`（`pendingId=<note id>`、`action:{type:"intercom",id}`，body `发送者: 摘要`）；首次启用对每个会话现存消息只记基线不补推；
  - 静默推送（`aps:{"content-available":1}`、`apns-push-type=background`、`apns-priority=5`）已实现 `silent_payload()` 预留，**服务端尚未触发**；iOS 客户端已接 `didReceiveRemoteNotification:fetchCompletionHandler` → `performBackgroundRefresh`（2026-12-26）。
- 智能推送策略（2026-12-27）：按重要性三类，**永不自动审批/自动回答**（approval 仍由 safety-gate 90s 超时拒绝）：
  - 立即：`approval` / `ask`；
  - 延迟聚合（默认 45s，`PI_PUSH_DELAY_SECONDS`）：`intercom` → 「N 条新消息」；后台任务不推送（仅显示状态）；
  - 提醒（默认 60s，`PI_PUSH_REMIND_SECONDS`）：`approval`/`ask` 仍未处理 → 每事件再推一次（`reminder:true`、`aps.alert.title` 前缀「仍未处理 ·」，去重键 `<pendingId>:remind`）；事件解决后 `seen`/`reminded` 按 24h TTL 过期；
  - 延迟队列与提醒状态持久化在 `~/.pi/eink/push-sent.json`（`delayed`/`seen`/`reminded`/`intercom_seen`/`intercom_ready`，0600）；同一 `(kind,sid,pendingId)` 24h 去重规则不变。
- 什么时候不发：① 推送禁用（缺凭据）；② 没有任何设备 `pushEnabled` 且有 token；③ 会话没有 live bridge 或 `/state` 无应答；④ pending 过期/pid 不存活/不属于该 port；⑤ `toolCallId` 不在该 bridge 开放问卷里；⑥ 同一 `(device, kind:sessionId:pendingId)` 24 小时内已发（`~/.pi/eink/push-sent.json`，0600）；⑦ 该设备 60 秒内已达 20 条上限（限流）。
- 失败处理：发送全程 best-effort，异常不拖垮 watcher/调用方；APNs `410` 或 `BadDeviceToken`/`Unregistered`/`DeviceTokenNotForTopic`/`ExpiredToken` → 清掉该设备 `pushToken`/`pushPlatform` 并置 `pushEnabled=false`（设备仍配对，客户端可重新注册）。结构化日志写 `~/.pi/eink/push.log`（一行一条 JSON：`apns_sent`/`apns_http1_ok`/`apns_failed`/`apns_token_cleared`/`apns_rate_limited`/`push_enabled`/`push_disabled`，只带 token 的 8 位 sha256 指纹 `tokenFp`，**不含 token 正文**）；HTTP/1.1 成功响应单独记 `apns_http1_ok`（说明没走上 HTTP/2，线上应当视为异常）。

## 实时事件（SSE）
- `GET /sessions/{sid}/events?limit=100`，`Accept: text/event-stream`，可选 `Last-Event-ID`；`limit` 缺省 50（1–200），客户端统一传 100 与 `/snapshot?limit=100` 对齐。
  连接立即发 `event: snapshot`（同 `/snapshot` 的 payload，`id: <seq>`）。
  之后轮询（≤1s 检测变化）只在内容 digest 变化时发 `event: update`（payload 同 snapshot），`id: <seq>` 递增；服务端按 session 指纹缓存未变化的 snapshot，避免每 0.5s 重建消息/摘要。
  每 15s 发 `: ping\n\n`；断开退出线程。
  payload 内 `cursor` 与事件 `id` 一致；重连总是先收到当前完整 snapshot，因此天然可恢复/去重。实现见 `viewer/api.py`（`Last-Event-ID` 仅用于抬高 seq floor，不做事件 ring buffer 重放）。
  `runtime.epoch` 是 viewer 进程重启会变化的 epoch，客户端必须按 `(epoch, seq)` 单调判断丢弃过期的 REST/SSE snapshot；旧 server 缺 `epoch` 时保持兼容不丢弃。慢 snapshot（>100ms）写入 `~/.pi/eink/api-perf.log`（`sid/ms/cache/limit/msgs`，有界轮转）。

## 动作
- `POST /sessions/{sid}/messages` JSON `{"text":"...","images?":[{"data":"<base64>","mime":"image/jpeg"}...],"image":"<base64>?","mime":"image/jpeg?","deliverAs?":"steer|followup|follow-up|queue"}` →
  转发 bridge `/act/say`（form `text` + 每张图一组 `image`/`mime` + `deliverAs?`），返回 bridge JSON `{ok,msg,...}` 同状态码。多图最多 **4** 张，每张最多 1.3MB base64（jpeg/png/webp/gif）；`images[]` 存在时优先于 legacy `image`/`mime`；超过 4 张 400 `photo_limit`，格式/base64 错误 400 `photo_bad`，单张过大 413 `photo_big`。目标 bridge protocol≥2 缺 `multiImage` feature 时（旧扩展）viewer 对 idle bridge 自动 `/reload` 并等待新 bridge（最长 8s，busy 返回 423 `bridge_busy`，重载失败 503，超时 504，不支持 501）；snapshot/sessions 轮询也会后台补齐 idle bridge 的 `uiAnswer`/`multiImage`。`deliverAs` 缺省/`queue`/`followup` 保持原语义（空闲直发；忙时进入 App 可编辑的队列，等 run settle 后投递）；`deliverAs:"steer"` 在忙碌时由 bridge 调 `pi.sendUserMessage(..., {deliverAs:"steer"})`，在当前 assistant 回合结束后、下一次模型调用前送达（不进队列；空闲时等价普通发送）。非法 `deliverAs` 400 `{"ok":false,"error":"invalid deliverAs"}`，不触达 bridge。
  图片超限返回 413 JSON `{ok:false,msg:"..."}`。
  slash 命令由 bridge 自己拦截：`/model <provider/id>` 切换模型；`/compact [instructions]` 映射 `/eink:compact` 手动压缩上下文（busy 时 400 `busy_slash`）；`/reload` 重载扩展/配置；`/thinking <off|minimal|low|medium|high|xhigh|max>` 设置思考强度（pi 的 `/thinking` 是 TUI-only，但 bridge 调 `pi.setThinkingLevel` 实现，不支持的值被模型 clamp 后会在 `msg` 里报出实际生效值；无参数返回当前强度与可选列表；非法值 400）。思考强度也可从 snapshot `session.thinking` 读到当前值。
- `POST /sessions/{sid}/title` JSON `{"title":"..."}` → 设置/清除会话自定义标题：转发 live bridge `/act/title`（`pi.setSessionName`，pi 在 transcript 追加 `session_info` entry，latest wins、空名清除）。`title` 空白折叠为单空格、最长 120 字符；空串清除自定义名，恢复默认标题（最后一条用户提问）。需要目标 bridge 的 `/state.features` 含 `title`（`/version` 的 `sessions[].features` 透出）。**旧 bridge 自动升级**：若 `/state.features` 缺 `title` 但该 bridge protocol≥2 支持 `reload`（或 legacy 探测支持 reload）且当前 idle，viewer 先转发 `/act/say` 文本 `/reload`，轮询最长 8s 等待该会话出现含 `title` 的新 bridge 注册项，再向其 `/act/title` 提交重命名（成功返回 200；重载请求失败 503 `reload_failed`、超时 504 `reload_timeout`，均带可展示 msg）；若旧 bridge 正在运行则返回 **423** `{"ok":false,"error":"bridge_busy","msg":"会话正在运行..."}`（客户端提示结束当前回复后再试）；真正不支持 reload/无能力（如 protocol 1 且探测失败）仍返回 501 `{"ok":false,"error":"unsupported","msg":"该会话扩展版本过旧，请在会话设置里重载扩展后重试"}`。成功 200 `{"ok":true,"title":"<改后选择器显示的标题>","name":"<存下的自定义名，空=清除>"}`；非 live 会话 409 `{"ok":false,"error":"not_live","msg":"..."}`；非法/超长 400；只读 caps 403。标题读取统一走 `server.session_title`（自定义名 > `session_last_user` > 首条用户消息），`/sessions`、`/version`、snapshot `session.title` 同源。
- `POST /sessions/{sid}/actions/{action}` JSON：
  `action ∈ stop|continue|review|execute|status|approve|deny|bgkill|answer|uianswer|fork|qadd|qedit|qdel|qmove|qclear|qrun|reload`
  - `answer`: `{"toolCallId":"...","cancel":false,"answers":[{"questionIndex":0,"optionIndexes":[0],"text":""}]}`
    → 转发 bridge form `id=<toolCallId>&cancel=0|1&answers=<json array>`（bridge 契约见 `eink-bridge.ts`）
  - `uianswer`: `{"id":"uid-...","value":"...|true","cancel":false}`（只读 403）→ 转发 bridge form `id=&cancel=0|1&value=`；`confirm` 的 value 为布尔或 `"1"`/`"0"`（viewer 将其归一为 `1/0`），`select`/`input` 为字符串。bridge 仅在 active `uiDialog.id` 匹配时接收（否则 409，如已超时回退桌面或已回复）；只读设备看不到 `uiDialog` 也发不了该动作。
  - `fork`: `{"entryId":"<消息 id>","position":"at|before"}`（只读 403；position 缺省 `at`）→ 转发 bridge `/act/fork`（form `entryId`/`position`）。`entryId` 即 snapshot 消息的 `id`（会话 JSONL 条目 id）：`at` 以该条目为叶子复制活动路径（回复下方分叉按钮使用），`before` 从该用户消息之前分叉。仅空闲 live 会话可执行：bridge busy 或已有分叉进行中 409、`entryId` 非法/不存在 400、分叉被扩展取消 409；旧 bridge（`features` 缺 `forkAt`）不支持（空闲旧 bridge 会由 snapshot/`/sessions` 轮询后台自动 `/reload` 回填 `forkAt`）。成功 `200 {"ok":true,"msg":"...","sessionId":"<新会话 id>","sessionFile":"<新分叉 JSONL 路径>"}`：**原会话文件保持不变**，新分叉写入新 JSONL（header `parentSession` 指向原文件）并替换原 pi 进程当前会话（新 bridge 以新 sessionId 注册，原会话转为 dead 但历史仍在）；viewer 用 `sessionFile` 立即标记新会话路径（避免 App 紧接着请求 snapshot 时因 1s live-bridge 缓存抖动 404），App 用 `sessionId` 在新页面打开。`sessionFile` 仅供 viewer 预热路径缓存，客户端可忽略。
  - `bgkill`: `{"id":"..."}` → form `id=`
  - 队列：`qadd` `{text}`（只转发 `text`）；`qedit` `{i,text}`（同时转发 `i` 与 `text`）；`qdel/qmove/qclear/qrun` `{i,d}`
  - `reload`：无 body → 转发 bridge `/act/say` `text=/reload`（bridge 映射为 `/eink:reload` 并在同一 pi 进程内 `cctx.reload()`；会话 busy 时 bridge 返回 400 `busy_slash`，App 按钮按 busy 禁用）
  - 其余无 body → 转发 bridge `/act/<action>`
  返回 `{ok:bool,msg:string,...}`（bridge 原始 JSON，状态码一致）。
- 队列/日志：
  - `GET /sessions/{sid}/queue` → bridge `/queue` JSON（`{items:[{i,text,at,image?}],pending,armed}`）
  - `GET /sessions/{sid}/bglog?id=<id>&max=8000` → bridge `/bglog` JSON
- 子代理详情：`GET /sessions/{sid}/subagents/{runId}?limit=60` → `SubagentDetail` JSON `{run, messages, totalMessages, truncated, hasTranscript}`。`run` 是当前 `SubagentRun`（含 `id`、实时 state/elapsed/tokens/lastTool）；viewer 只在该 run 的 status.json `sessionId` 指向当前父会话时返回，否则 404 `subagent_not_found`；`messages` 从当前 step 的 child `sessionFile`（必须位于 sessions 根目录内）读取活动分支并归一为 `Message` 窗口（默认最近 60 条，范围 1..200）：保留 user/assistant/tool 行及其 `thinking` / `tool_call` / tool result 文本，单块文本最多 4000 字符、tool 参数最多 2000 字符（超长加 `…` 并置 `truncated=true`），图片块省略；子代理尚未落盘时返回空 `messages` + `hasTranscript=false`（200），运行中客户端可 1s 轮询获取新步骤。只读/full caps 均可读，不触发写操作。
- `POST /projects/enter` `{"path":"/abs"}`：运行中目录直接返回 `{"ok":true,"sessionId":"..."}`；空闲目录走 bridge `/act/new` spawn 并等待新会话注册（失败 502 `{ok:false,msg}`）。可选 `"forceNew": true` 跳过运行中会话快捷路径、始终开新窗口（客户端“新建会话”按钮使用；即使该目录已有 live session 也会返回新 `sessionId`）。
- `POST /sessions/{sid}/resume` → 通过任意 live bridge `/act/resume`（form `file=<session path>`）恢复同一会话；成功 `{"ok":true,"sessionId":"..."}`。

## 服务端实现约束
- 新增 `viewer/api.py`，所有逻辑复用 `viewer/server.py` 现成函数（通过 `sys.modules[__name__]` 传入模块对象），不复制解析/鉴权细节、不破坏现有 `/data`、`/act/*`、`/img`、现有 viewer 回归套件（`npm run test:viewer`，含 `viewer/test_contract.py` 契约测试）。
- 在 `server.py` 的 `_do_get`/`_do_post` 顶部把 `/api/` 交给 `api.handle_get/handle_post`；API 自己校验 Bearer token，不依赖 viewer cookie/OTP。
- 所有字符串字段防御未知类型；图片 base64 只接受 jpeg/png/webp/gif。
