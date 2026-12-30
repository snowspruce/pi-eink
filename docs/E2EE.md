# pi-eink E2EE（/api/v1 端到端加密）契约 v1

> 状态：**契约（实现前先行）**。服务端 `viewer/e2ee.py` + `viewer/api.py`，客户端 `client/PiKit` + `client/Apps/Shared`。
> 威胁模型参考 Paseo：**中继不可信，密钥归用户**。公网隧道 / 反向代理 / VPS nginx 只能看到 IP、时间、大小与统一路径等元数据，不能读取或篡改 `/api/v1` 的请求/响应内容。
> 实际操作/排障手册见 `docs/PAIRING.md`（配对码生成、重连语义、远程拓扑、运维核对与常见错误）。

## 1. 目标与验收矩阵

| 目标 | 当前值 | 目标值 | 取数方式 | 判定 |
|---|---|---|---|---|
| 服务端静态身份 | 无 | viewer 持 X25519 静态密钥，`~/.pi/eink/daemon-keypair.json` 0600 | 文件 stat + 单测 | 权限 0600、原子写、重启不变 |
| 客户端 pin 公钥 | 无（仅 master/device token） | 配对码带外公钥；App 固定公钥，指纹可核对 | `viewer/pairing.py` + App 单测 | 中继替换公钥 → 握手失败，无明文回退 |
| 握手 | 无 | Noise NK 1-RTT（每条会话新临时密钥） | 官方向量 + 互通单测 | 官方向量比特一致；重放/篡改拒绝 |
| 数据面 | 明文 JSON（TLS 边缘终止可见） | ChaCha20-Poly1305 信封 + 帧流；统一 `POST /api/v1/e2ee/rpc` | Python/Swift 单测 + G1 | 中继只能见统一路径与密文；SSE/二进制/图片均可用 |
| 防重放 | 无 | 握手 rid/时间窗 + 每会话 rid 去重 + 非连续帧序号拒绝 | 单测 | 重放旧请求 400 `e2ee_replay`，旧握手拒绝 |
| 认证与能力 | Bearer 明文 | token 仅出现在密文内；caps/readonly 语义不变 | 单测 | 只读设备写操作仍 403；无 token 仍 401 |
| 兼容/降级 | 明文 Bearer | 新 App 强制 E2EE；服务端默认严格（明文 `/api/v1` 含 `/pair` → 426）；配对码仅含 15min 一次性配对令牌（不泄露 master token）；仅显式 `EINK_E2EE_LEGACY_PLAINTEXT=1` 保留旧端/测试兼容窗口 | 单测 + G4 实测 | 默认明文 `/api/v1` 426；旧端需升级；配对令牌一次即失效 |
| 依赖 | stdlib only | viewer 用 `cryptography`（安装在 `~/.pi/eink/pydeps`） | install/ci 脚本 | 缺库时 E2EE 不可用且 fail-closed；required 启动失败 |
| 密钥/日志 | token 脱敏 | 私钥/token/明文不落日志 | 单测 | 日志/错误只含错误码 |

**非目标**：e-ink 无 JS 页面与旧 Web 会话通道（仍靠边缘 TLS）；APNs 推送通道；对抗 viewer 主机被入侵；旧 App 的代码改动。

## 2. 密码学参数

- 协议：`Noise_NK_25519_ChaChaPoly_SHA256`（Noise Protocol Framework rev 34，NK pattern）。
- Prologue（Noise prologue bytes）：`pi-eink-e2ee/v1`（ASCII）。
- 握手消息模式：
  ```
  <- s
  ...
  -> e, es
  <- e, ee
  ```
  预消息 `s` 为 responder（viewer）静态公钥（X25519，32 字节 raw）；initiator（App）只 pin 该公钥，无客户端静态密钥。
- 对称原语：HKDF-SHA256（Noise §4.3，两输出）、SHA256、ChaCha20-Poly1305（12 字节 nonce，16 字节 tag）。
- `split()` 后：initiator send key = `k1`（client→server），receive key = `k2`（server→client）；responder 相反（`c1` = client→server，`c2` = server→client）。
- 指纹：`sha256:<hex>`，对 32 字节 raw 公钥做 SHA-256，小写十六进制。
- 密钥编码：`daemon-keypair.json` 与 `/e2ee/info` 用标准 base64（带 `=`）；配对 URI 的 `pub` 用 base64url 无 padding。
- 传输层数据面 AEAD：noise `split()` 导出的方向密钥 + **每帧随机 12 字节 nonce**（`os.urandom`/SecRandomCopyBytes）+ 显式 AD（见 §4）。不重用 nonce；每会话密钥独立（每次握手新临时密钥）。
- 金标向量：`viewer/testdata/noise_nk_vector.json`（cacophony / noise-c 官方 `Noise_NK_25519_ChaChaPoly_SHA256` 向量：握手 2 条 + 传输 4 条）。Python 与 Swift 必须用同一向量验证。
  - 字段语义：`resp_static` = responder 静态**私钥**；`init_remote_static` = 由它导出的 responder 静态公钥；`init_ephemeral` / `resp_ephemeral` = 双方临时私钥；`messages[0..1]` = 握手密文；`messages[2..]` = split 后传输消息（initiator 发奇数、responder 发偶数，对应 k1/k2）。

## 3. 密钥生命周期与配对

### 3.1 服务端静态密钥

- 文件：`<state>/daemon-keypair.json`（与 `~/.pi/eink/token` 同目录；`state = Path(srv.TOKEN_FILE).parent`）。
- 内容：`{"v":1,"publicKeyB64":"...","secretKeyB64":"..."}`（标准 base64，raw 32 字节）。
- 创建：viewer 启动（或首次使用）时若文件不存在则生成；原子写（tmp 名含 pid + 随机、0600、fsync、`os.replace`），**不覆盖已有有效密钥**。
- 权限：文件必须 0600；发现过宽则 chmod 0600 并告警；私钥绝不写日志/响应。
- 损坏：记录告警并重新生成（所有已 pin 客户端需重新配对）。
- 缺失依赖：`cryptography` 不可导入时 E2EE 整体 `enabled:false`（不生成/不读取私钥用于握手）。

### 3.2 配对码（带外分发）

```
piapp://pair#v=1&server=<urlencoded 服务器基址>&pub=<base64url 无 padding 公钥>&token=<一次性配对令牌>
```

- 全部参数位于 **URL fragment**（`#` 之后）；fragment 不随 HTTP 请求发送，浏览器/中继/网页服务器都看不到。
- `token` 是 `pi-eink-pair` 每次生成配对码时签发的**一次性配对令牌**（60 分钟 TTL，43 字符 CSPRNG；服务端只在 `~/.pi/eink/pair-tokens.json` 0600 保存 sha256，配对成功即消费删除；过期/已用/重放 → 403 `invalid_token`）。**master token 不再进入配对码**；`/pair` 仍接受 master token 作为离线恢复凭据（仅经加密 RPC）。
- `server` 示例：`https://eink.blueberry.cafe`（解码后）；App 必须用 `ServerURLPolicy` 校验（公网仅 HTTPS）。
- `pub` 为 32 字节 raw 公钥的 base64url（43 字符）。
- 生成工具：`pi-eink-pair [--server URL] [--fingerprint] [--qr|--no-qr]`（`install.sh` 安装到 `~/.local/bin`，等价 `python3 viewer/pairing.py`）；每次运行签发一个新的 60 分钟一次性配对令牌（`~/.pi/eink/pair-tokens.json` 0600，最多保留 32 个，只存 sha256）。默认 server 优先级 `--server` > `EINK_PAIR_SERVER` > `~/.pi/eink/pair-server`（`install.sh` 写入局域网地址）> `http://127.0.0.1:8000`。默认输出 fingerprint 与配对码；交互终端有 `qrencode` 时自动显示二维码，`--qr`/`--no-qr` 可强制/关闭。
- App 解析配对码后显示/固定公钥；`pi-eink-pair --fingerprint` 仍可用于人工核对。
- App 配对页**只保留配对码入口**（手动 URL + master token 配对已移除）；配对的公钥只来自配对码（带外分发）。
- 公钥一经 pin 保存在客户端 Keychain（与本机设备 token 同级）；之后任何握手使用 pinned 公钥作为 Noise `rs`。公钥不匹配/握手失败 → 直接报错，**禁止回退明文**；重新配对才能换公钥。
- 解除配对时清除 pinned 公钥。

## 4. 传输协议（`/api/v1/e2ee/*`）

所有 E2EE 端点位于 `/api/v1/e2ee/` 下。

### 4.1 `GET /api/v1/e2ee/info`（无需鉴权，明文 JSON）

```json
{
  "version": 1,
  "enabled": true,
  "required": true,
  "publicKey": "<标准 base64 44 字符>",
  "fingerprint": "sha256:<64 hex>",
  "protocol": "Noise_NK_25519_ChaChaPoly_SHA256",
  "prologue": "pi-eink-e2ee/v1"
}
```

- `enabled=false`：`cryptography` 不可用（`publicKey`/`fingerprint` 可为空串）；客户端不得启用 E2EE。
- `required=true`：默认值（严格模式）；仅当环境变量 `EINK_E2EE_LEGACY_PLAINTEXT` 为真值（`1/true/yes/on`，大小写不敏感，仅测试/临时兼容旧端）时为 `false`。
- 公钥/指纹是公开信息；**客户端 pin 只来自配对码或用户确认的指纹**，不能仅凭此端点首次信任。

### 4.2 `POST /api/v1/e2ee/handshake`（无需鉴权，明文 HTTP）

- 请求：`Content-Type: application/octet-stream`，body = Noise NK 消息 1（initiator `e, es`）。
  - 消息 1 payload（加密）JSON：`{"v":1,"ts":<unix 秒>,"rid":"<32 位小写 hex 随机>"}`。
- 服务端校验：body ≤ 1024 字节；Noise 解密成功；`v==1`；`ts` 距服务器时间 ≤ 300 秒；`rid` 未在全局握手重放缓存出现过（TTL 600 秒，上限 8192 条，逐出最旧）；按 IP 限流（600 秒内最多 60 次，超出 429）。
- 失败统一 `400 {"error":"e2ee_bad_handshake"}`（不区分原因）；依赖缺失 `503 {"error":"e2ee_unavailable"}`；限流 `429 {"error":"too_many_attempts"}`。
- 成功：`200`，`Content-Type: application/octet-stream`，`Cache-Control: no-store`，响应头 `X-Pi-E2EE-Session: <32 位小写 hex>`，body = Noise NK 消息 2（responder `e, ee`，payload JSON `{"v":1,"ok":true}`）。
- 服务端为该会话保存 `c1`（client→server 密钥）、`c2`（server→client 密钥）、创建/最近使用时间、本会话已用 `rid` 集合（TTL 600 秒）。
- 会话限制：空闲 2 小时过期、绝对 24 小时过期；会话表上限 256（逐出最旧）；`sid` 16 字节随机。
- 重放保护：每次握手双方都生成新的临时 X25519 密钥；旧握手消息重放因 `rid` 重复/`ts` 过期被拒；旧会话密钥不跨握手复用。

### 4.3 `POST /api/v1/e2ee/rpc`（统一加密通道）

所有原生客户端 `/api/v1` 业务请求（含配对、SSE、二进制图片/文件）都经此端点。

- 外层请求头：`X-Pi-E2EE-Session: <sid>`、`Content-Type: application/octet-stream`、`Accept: application/octet-stream`。
- 外层请求 body：`nonce(12) || ChaCha20Poly1305.encrypt(key=client→server, nonce, plaintext_json, aad)`，其中
  `aad = b"pi-eink-e2ee/v1 request:" + sid_ascii`。
- `plaintext_json`（UTF-8）：

```json
{
  "v": 1,
  "ts": 1700000000,
  "rid": "<32 位小写 hex 随机>",
  "method": "GET|POST|DELETE",
  "path": "/api/v1/sessions?project=...",
  "headers": {
    "Authorization": "Bearer <deviceToken 或 master token>",
    "Accept-Language": "zh",
    "X-Eink-Lang": "zh",
    "Last-Event-ID": "123"
  },
  "body": "<base64 原始请求体，可为空串>"
}
```

- 服务端校验（按序，失败直接返回明文 HTTP 错误 JSON，不执行内部路由）：
  1. 外层 body ≤ 16 MiB（`413 {"error":"e2ee_too_large"}`）。
  2. 会话存在且未过期（`401 {"error":"e2ee_session_expired"}`；客户端可自动重新握手并重试一次）。
  3. 解密/解析成功、`v==1`、字段类型合法（`400 {"error":"e2ee_bad_envelope"}`）。
  4. `ts` 距服务器时间 ≤ 300 秒、`rid` 为 32 位小写 hex 且未在该会话用过（`400 {"error":"e2ee_stale"}` / `400 {"error":"e2ee_replay"}`）；**在执行业务前原子登记 rid**。
  5. `method` ∈ `GET/POST/DELETE`；`path` 以 `/api/v1/` 开头且不是 `/api/v1/e2ee` 前缀（`400 {"error":"e2ee_bad_envelope"}`）。
  6. `body` 严格 base64 解码；`headers` 仅接受白名单：`Authorization`、`Accept-Language`、`X-Eink-Lang`、`Last-Event-ID`、`Content-Type`、`Accept`（其它忽略；值必须是字符串且不含 CR/LF；总长 ≤ 8 KiB）。内部请求 `Content-Length` 由服务端按解码后 body 长度设置。
- 内部派发：构造隔离的包装 handler（`command`/`path`/白名单 headers/rfile/client_address 继承外层连接地址，并带上外层受信任的 `X-Real-IP` 供限流日志），标记 `_e2ee_inner=True` 后调用现有 `api.handle_get/handle_post/handle_delete`，因此 **认证（Bearer）、caps/readonly、配对、所有现有路由与错误语义完全不变**。包装 handler 不得把内层 headers 透传到真实响应。
- 会话更新：成功解密并完成派发后刷新 `last_used`。

### 4.4 RPC 响应（加密帧流）

- 外层响应：`200`，`Content-Type: application/octet-stream`，`Cache-Control: no-store`，`X-Accel-Buffering: no`，`Connection: close`，无 `Content-Length`。业务状态码在密文首帧内。
- 帧格式（按序，index 从 0 严格连续）：
  `u32be(len) || nonce(12) || ciphertext`，`len = 12 + len(ciphertext+tag)`（≤ 1 MiB/帧）；
  加密 key = server→client；`aad = b"pi-eink-e2ee/v1 response:" + sid_ascii + b":" + str(index).encode("ascii")`。
- 帧明文 JSON：
  - 首帧：`{"v":1,"kind":"head","status":<int>,"headers":{"Content-Type":"..."}}`
  - 数据帧：`{"v":1,"kind":"data","b64":"<base64 原始响应字节，单帧原始字节 ≤ 256 KiB>"}`
  - 结束帧：`{"v":1,"kind":"end"}`
- 非流式响应：`head` + 0..n 个 `data` + `end`，然后关闭连接。
- SSE / 流式响应：`head`（`Content-Type: text/event-stream; charset=utf-8`）+ 每个服务端写出片段一个 `data` 帧（内容为原始 SSE 字节，保持现有 `event:/id:/data:`  framing 与心跳 `: ping` 不变）；连接关闭即流结束（`end` 可省略）。
- 客户端必须校验帧 `index` 连续；解密/认证/序号任一失败即终止请求（不得把部分数据当完整结果）。SSE 重连沿用现有 `Last-Event-ID`（放在下一条加密请求内）。
- 图片/文件二进制（如 `/sessions/{sid}/images/...`、`/file?raw=1`）同样作为 `head`+`data` 原样返回，不改变内部 Content-Type。

## 5. 兼容、降级与失败策略

- **默认严格 E2EE**：任何明文 `/api/v1/*`（除 `health`、`e2ee/info`、`e2ee/handshake`、`e2ee/rpc` 这四个端点）在鉴权前返回 `426 {"error":"e2ee_required"}`（含明文 `/pair`）。新 App 配对只走 `/api/v1/e2ee/rpc` 内的 `/pair`。启动时若 `cryptography` 不可用则 viewer 退出非零（fail-closed）。
- **旧端兼容逃生门（仅测试/临时）**：显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1` 时恢复旧明文 Bearer `/api/v1` 窗口（`required=false`）；测试 fixture/G1 使用该开关覆盖旧契约，生产默认不设置。
- **新 App**：所有业务请求只走 `/e2ee/rpc`；配对必须 pin 公钥（配对码或展示指纹确认）。握手失败/公钥不匹配/服务器 `enabled:false` → 报错，不回退明文。每次请求 `rid`/nonce 随机；`e2ee_session_expired` 自动重新握手并重试一次（仅此一种自动重试，且请求未被执行）；其它错误不自动重试。
- **v1 限制**：e-ink 无 JS 页面与浏览器 Web 会话通道不在 E2EE 范围（仍依赖边缘 TLS）；APNs 通知通道不在本范围。

## 6. 依赖与部署

- Python：`cryptography`（PEP 668 环境不系统安装）。`install.sh` 将依赖装到 `~/.pi/eink/pydeps`（`python3 -m pip install --quiet --target "$STATE/pydeps" cryptography`，失败仅告警）；`viewer/e2ee.py` 在导入 cryptography 前把 `EINK_PYDEPS` 或 `~/.pi/eink/pydeps`（存在时）加入 `sys.path`。
- `scripts/ci_local.sh` 在跑 viewer 测试前确保 `cryptography` 可导入（缺失时安装到 `~/.pi/eink/pydeps`）。
- 缺 `cryptography`：`/e2ee/info` → `enabled:false`；`/e2ee/handshake`、`/e2ee/rpc` → 503 `e2ee_unavailable`；默认明文旧路径不受影响。
- 部署后核对：`curl -s http://127.0.0.1:8000/api/v1/e2ee/info`、`stat -f '%Lp' ~/.pi/eink/daemon-keypair.json` = `600`、`pi-eink-pair --fingerprint`。

## 7. 测试与门禁

- `viewer/test_e2ee.py`：
  - Noise NK 官方向量逐字节比对（msg1/msg2 + split 后 4 条传输消息）。
  - 握手 + RPC 全链路（GET/POST/DELETE、JSON/二进制图片、SSE 帧流、配对 `/pair` 经 RPC、readonly 写 403、无 token 401）。
  - 篡改密文/错误会话/过期会话/重放 rid/过期 ts/重复握手 rid/非法 path/递归 `e2ee` path/超限 body/非白名单 header 均按契约拒绝。
  - 默认严格：明文 `/api/v1` 426（`/health`、`/e2ee/info` 除外），`/pair` 明文也 426；`EINK_E2EE_LEGACY_PLAINTEXT=1` 时恢复旧窗口；缺库时 enabled=false/503。
  - 密钥文件 0600、原子写、重启不覆盖、日志与响应不含私钥/token。
  - 一次性配对令牌：CLI 签发的配对码不含 master token、文件只存 sha256 且 0600、单次消费后重放/过期 403、经 E2EE RPC `/pair` 换设备 token。
- `viewer/test_contract.py` + `docs/api/*.json` + `docs/NATIVE_API_V1.md` 同步更新。
- Swift（阶段 2）：`PiKitTests` 用同一官方向量、握手/帧/SSE/pin 不匹配/无明文回退/配对码解析测试；`xcodegen generate` 后跑 `swift test` 与双端构建。
- G1/G4 门禁（阶段 3 整合）：G1 加 E2EE 流程断言；G4 加 `/e2ee/info` 断言；`mutate_check.py` 加改坏 E2EE 校验必须变红的突变。

## 8. 客户端实现状态（阶段 2b）

- **PiKit**（已提交）：`E2EE.swift`（`E2EEConfiguration`/`E2EEChannel`/Noise NK 握手 + 帧流）、`PairingCode.swift`（配对码解析/指纹）、`E2EEPinStore.swift`（`KeychainPinStore`/`MemoryPinStore`）、`APIClient` 的 `e2ee:` 初始化器（除 `health()`/`e2eeInfo()` 外全部业务请求强制走 `/api/v1/e2ee/rpc`，无明文回退）、`DeepLink.parse` 新增 `.pair(PairingPayload)`。
- **App**（`client/Apps/Shared`）：
  - 配对入口（`PairView`）：**仅保留配对码** `piapp://pair#…`（`AppModel.pair(pairingCode:)`，公钥直接来自配对码，`/pair` 即走加密 RPC）；手动服务器地址/主令牌配对 UI 与对应 AppModel 方法已移除。深链接 `piapp://pair#…` 预填配对码。
  - 强制 E2EE：`isPaired` 仅在设备 token 与有效 pin（32 字节标准 base64 公钥）同时存在时为 true；已配对 `api` 必为带 `e2ee:` 的 `APIClient`；旧版升级（token 在但缺 pin/无效）→ `isPaired=false` + `needsRepairForE2EE` 提示重新配对，不回落明文；未配对/退出登录的 `api` 为无 token 客户端（仅未配对 UI 使用）。
  - pin 存储：`ResilientPinStore`（Keychain `pi-eink`/`e2ee-pinned-key` + `PiPaths.defaultDirectory()/e2ee-pin` 0600 文件 fallback）；pin 保存失败清理刚保存的 device token 并报 `storage`；`logout()` 同时删除 pin。
  - 错误映射（`describePairError`）：`enabled:false`/404/503 →「服务器未启用端到端加密，请先升级 pi-eink」；`pin_mismatch` →「服务器公钥与配对码不一致（可能被中间人替换），已拒绝连接」；`handshake_failed`/`transport` → 网络/握手失败；`e2ee_required`/426 → 需要新配对码；`too_many_attempts`/`invalid_token` 保持原映射。
  - DEBUG fixture：仅 `PI_E2E_*` 分支在未设 `PI_E2E_E2EE_PIN` 时保留明文供 UI/门禁使用；设 `PI_E2E_E2EE_PIN` 则走 E2EE；生产分支无回退。
- **门禁（阶段 3，已补齐）**：`scripts/gates/e2ee_client.py` + G1 新增 E2EE 断言（info 契约/公钥指纹、握手、重放 rid、过期 ts、RPC `/me`、密文不回显 token/path、rid 重放/tamper/未知会话拒绝、只读 caps 403、无 token 401、旧明文窗口保留；G1 423/423）；G4 新增公网 `/e2ee/info`、指纹、握手与加密 `/me`（G4 14/14）；`mutate_check.py` 新增 E2EE 突变（禁用 rid 重放检查 → `test_e2ee` 必红）。
- **剩余**：App 单元测试 target（AppModel/PairView 目前仅双端构建 + G8 验证，无 App 单测）；App Store 出口合规问卷口径需人工确认（见 `docs/SECURITY_REVIEW.md`）；完整 `native_gate.sh` 需待 G3 执行卡片回归修复后重跑取单份全绿日志。
