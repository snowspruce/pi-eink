# pi Native API v1（MVP 实现契约）

> 状态：**已实现**（`viewer/api.py` + `viewer/server.py` dispatch）；契约由 `viewer/test_api.py`、G1（201 项黑盒断言）、G2（18 条真实 HTTP/SSE 集成）、G6（真实 `pi` + `eink-bridge.ts` 29 项）验证（2026-12-24）。客户端只读由设备 `caps` 控制；旧 Web/e-ink 网络 PIN unlock 不在 `/api/v1` 暴露。

Base: `/api/v1`，JSON UTF-8。除 `/health`、`/pair` 外全部要求：
`Authorization: Bearer <deviceToken>`（也接受现有 `~/.pi/eink/token` 主 token）。

## 认证
- `POST /pair` body `{"token":"<viewer master token>","name":"iPhone","readonly":true?}`
  → 200 `{"deviceToken":"...","deviceId":"...","name":"...","caps":"full|readonly"}`（`readonly:true` 时 `caps="readonly"`，默认 `full`）；错误 403 `{"error":"invalid_token"}`。设备存 `~/.pi/eink/devices.json`（原子写，0600）。
  - 失败限速：按 `client_ip`（无则 `peer_ip`）记录失败时间戳，600s 窗口内失败 5 次后后续请求返回 429 `{"error":"too_many_attempts"}`；配对成功清空该 IP 记录。
- `GET /me` → `{"id":"...","name":"...","caps":"full|readonly","version":"1"}`
- 只读模型：原生 App 的只读态只看设备 `caps`（`/me` 的值；设备记录缺 `caps` 字段时 fail-closed 按 `readonly`）。旧 Web/e-ink 的「只读网络 + PIN unlock」**不在 `/api/v1` 暴露**：动作白名单不含 `unlock`/`readonly`，仍只属于 Web/e-ink。
- `GET /health` → `{"ok":true,"version":"1"}`（无需鉴权）

## 设备管理
- `GET /devices`（任意有效 Bearer 可读）→
  `{"devices":[{"id":"...","name":"...","caps":"full|readonly","createdAt":1700000000000,"current":false}]}`
  - `createdAt` 为 epoch 毫秒（`int(time.time()*1000)`）。
  - 绝不返回 `token` 字段；
  - `current=true` 当且仅当 `ident.id == device.id` 且 `ident.id != "master"`；
  - 稳定排序：按 `createdAt` 升序、再按 `id` 升序。
- `DELETE /devices/{id}`：仅 `caps="full"` 可调用；只读 403 `{"ok":false,"error":"readonly"}`；不存在 404 `{"ok":false,"error":"not_found"}`；成功删除并原子持久化 `devices.json`（0600）→ 200 `{"ok":true}`。
- `POST /devices/{id}/caps` body `{"caps":"full"|"readonly"}`：仅 `caps="full"` 可调用；只读 403 `{"ok":false,"error":"readonly"}`；非法 caps 400 `{"ok":false,"error":"invalid_caps"}`；当前设备把自己降级为 readonly 400 `{"ok":false,"error":"cannot_downgrade_current"}`；不存在 404 `{"ok":false,"error":"not_found"}`；成功持久化 → 200 `{"ok":true,"device":{"id","name","caps","createdAt","current"}}`。
- 只读 caps 强制：除 `/pair` 外所有 POST 路由（`projects/enter`、`projects/roots`、`sessions/{sid}/messages`、`sessions/{sid}/actions/*`、`sessions/{sid}/resume`、设备管理写操作）在 `ident.caps != "full"` 时返回 403 `{"ok":false,"error":"readonly"}`；GET/SSE/queue 读取仍允许。

## 项目 / 会话
- `GET /projects?limit=40&offset=0&q=` → 
  `{"projects":[{"path":"/abs","name":"demo","shortPath":"~/…","live":true,"sessionId":"...","sessionIds":["..."]}],"total":N,"hidden":N,"hasMore":bool,"nextOffset":int|null,"roots":["/abs/root"],"tempSessions":[{"id":"...","cwd":"/tmp/…","project":"/tmp/…","shortPath":"/tmp/…","title":"..."}]}`
  - 项目来源：live bridge 的 cwd + `PROJECT_ROOTS` 下直接子目录；临时目录（`/tmp`、`/private/tmp`、`/var/folders`、`/private/var/folders` 且不在项目根下）的 live 会话归入 `tempSessions`，不进 `projects`；
  - `limit` 默认 40、最大 200；`offset` 分页；`q` 对 name/path/shortPath 大小写不敏感子串搜索；`hidden = max(0, total - offset - len(projects))`，`hasMore = hidden > 0`；
  - 每个项目的 `sessionIds` 列出该 cwd 下全部 live session（按 updatedAt 倒序），`sessionId` 是第一个（兼容旧字段）。
- `POST /projects/roots` body `{"roots":["/abs/dir", ...]}` → 200 `{"ok":true,"roots":[...]}`；校验绝对路径/存在且为目录/最多 20 个/至少一个，写入 `~/.pi/eink/project-roots.json`（0600），覆盖 `EINK_PROJECT_ROOTS` 默认值；错误 `{"ok":false,"error":"..."}` 400，只读 caps 403。
- `GET /sessions?project=/abs` → `{"sessions":[{"id","project","cwd","title","live":bool,"port":int|null,"updatedAt":"...","messageCount":int}]}`（live 优先，最近 50）
- `GET /sessions/{sid}/snapshot?limit=50` →
```json
{
  "session": {"id":"...","cwd":"...","project":"...","title":"...","live":true,"port":8012,
    "busy":false,"activity":"","model":"provider/id","thinking":"medium",
    "context":{"tokens":1,"window":100,"percent":1},"queued":0,"pending":false,
    "caps":"full","usage":{"input":0,"output":0}},
  "messages": [Message],
  "runtime": {"seq":12,"busy":false,"activity":"","usage":{"input":0,"output":0}},
  "cards": {"ask":[],"approval":null,"queue":[],"todos":[],"bg":[],"workflows":[],"subagents":[]},
  "cursor": "12"
}
```
- `GET /sessions/{sid}/messages?limit=50&before=<messageId>` →
  `{"messages":[Message],"nextBefore":"<id or null>","total":N}`（无 before 取尾部）
- Message:
```json
{"id":"...","role":"user|assistant|tool|system|note|compaction","timestamp":123,
 "name":"bash","isError":false,
 "blocks":[{"type":"text","text":"markdown raw"},{"type":"thinking","text":"..."},
   {"type":"tool_call","name":"bash","arguments":"{\"command\":\"ls\"}"},
   {"type":"image","mime":"image/jpeg","url":"/api/v1/sessions/<sid>/images/<messageId>/<blockIndex>"}]}
```
   `role=note` 附带 `customType` 与 `text`（如 `subagent-notify`、`background-task-notification`、其它可见 custom_message）。
- `GET /sessions/{sid}/images/{entryId}/{blockIndex}` → 原始图片字节 + 正确 `Content-Type`（鉴权 Bearer）。
- `GET /sessions/{sid}/suggest?q=/mo` → `{"items":[{"text":"/model","desc":"...","current":false}]}`（透传 bridge `/suggest`）。
- `GET /sessions/{sid}/history` → `{"items":["..."]}`（history_list / past_user_messages 合并）。

## 实时事件（SSE）
- `GET /sessions/{sid}/events`，`Accept: text/event-stream`，可选 `Last-Event-ID`。
  连接立即发 `event: snapshot`（同 `/snapshot` 的 payload，`id: <seq>`）。
  之后轮询（≤1s 检测变化）只在内容 digest 变化时发 `event: update`（payload 同 snapshot），`id: <seq>` 递增。
  每 15s 发 `: ping\n\n`；断开退出线程。
  payload 内 `cursor` 与事件 `id` 一致；重连总是先收到当前完整 snapshot，因此天然可恢复/去重。实现见 `viewer/api.py`（`Last-Event-ID` 仅用于抬高 seq floor，不做事件 ring buffer 重放）。

## 动作
- `POST /sessions/{sid}/messages` JSON `{"text":"...","image":"<base64>?","mime":"image/jpeg?"}` →
  转发 bridge `/act/say`（form `text`,`image`,`mime`），返回 bridge JSON `{ok,msg,...}` 同状态码。
  图片超限返回 413 JSON `{ok:false,msg:"..."}`。
- `POST /sessions/{sid}/actions/{action}` JSON：
  `action ∈ stop|continue|review|execute|status|approve|deny|bgkill|answer|qadd|qedit|qdel|qmove|qclear|qrun`
  - `answer`: `{"toolCallId":"...","cancel":false,"answers":[{"questionIndex":0,"optionIndexes":[0],"text":""}]}`
    → 转发 bridge form `id=<toolCallId>&cancel=0|1&answers=<json array>`（bridge 契约见 `eink-bridge.ts`）
  - `bgkill`: `{"id":"..."}` → form `id=`
  - 队列：`qadd` `{text}`（只转发 `text`）；`qedit` `{i,text}`（同时转发 `i` 与 `text`）；`qdel/qmove/qclear/qrun` `{i,d}`
  - 其余无 body → 转发 bridge `/act/<action>`
  返回 `{ok:bool,msg:string,...}`（bridge 原始 JSON，状态码一致）。
- 队列/日志：
  - `GET /sessions/{sid}/queue` → bridge `/queue` JSON（`{items:[{i,text,at,image?}],pending,armed}`）
  - `GET /sessions/{sid}/bglog?id=<id>&max=8000` → bridge `/bglog` JSON
- `POST /projects/enter` `{"path":"/abs"}`：运行中目录直接返回 `{"ok":true,"sessionId":"..."}`；空闲目录走 bridge `/act/new` spawn 并等待新会话注册（失败 502 `{ok:false,msg}`）。
- `POST /sessions/{sid}/resume` → 通过任意 live bridge `/act/resume`（form `file=<session path>`）恢复同一会话；成功 `{"ok":true,"sessionId":"..."}`。

## 服务端实现约束
- 新增 `viewer/api.py`，所有逻辑复用 `viewer/server.py` 现成函数（通过 `sys.modules[__name__]` 传入模块对象），不复制解析/鉴权细节、不破坏现有 `/data`、`/act/*`、`/img`、现有 viewer 回归套件（当前 417 tests）。
- 在 `server.py` 的 `_do_get`/`_do_post` 顶部把 `/api/` 交给 `api.handle_get/handle_post`；API 自己校验 Bearer token，不依赖 viewer cookie/OTP。
- 所有字符串字段防御未知类型；图片 base64 只接受 jpeg/png/webp/gif。
