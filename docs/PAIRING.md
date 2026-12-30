# pi work 配对实践（E2EE 配对操作手册）

> 配套契约：`docs/E2EE.md`（协议字段/错误码唯一事实源）；用户向说明：`docs/SUPPORT.md`（线上 `https://eink.blueberry.cafe/support.html`）。
> 本文总结当前实际运行做法：怎么生成配对码、App 怎么配对、会话/重连语义、远程拓扑与安全边界、排障与运维核对。

## 1. 结论先行

- **只保留一种配对方式**：电脑上运行 `pi-eink-pair` 生成 `piapp://pair#…` 配对码，App 配对页粘贴这一条（二维码/文本皆可）。手动「服务器地址 + 主令牌」入口与对应 AppModel 方法已移除。
- **配对码不含 master token**：每次生成签发一个 **60 分钟有效、一次性消费**的配对令牌；服务端只存 sha256（`~/.pi/eink/pair-tokens.json` 0600，最多 32 条），配对成功即删除。
- **公钥带外固定**：配对码的 URL fragment 携带 `server`、viewer 公钥 `pub` 与一次性令牌；fragment 不随 HTTP 发送给中继。App 首次从配对码 pin 公钥（Keychain `e2ee-pinned-key`，无 Keychain 时文件 fallback 0600），之后只信该公钥，无明文回退。
- **服务端默认严格 E2EE**：`/api/v1/e2ee/info` 返回 `required:true`；明文 `/api/v1/*`（含 `/pair`）在鉴权前返回 `426 {"error":"e2ee_required"}`。仅测试/临时兼容旧端显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1` 才恢复旧明文窗口（生产 launchd plist 不设置）。
- **中继不可信**：数据仍经过 VPS/隧道/Tailscale，但原生 App 的 `/api/v1` 内容（消息、图片、会话、SSE、审批、队列、token）在 App↔Mac viewer 之间 Noise NK 端到端加密；中继只看到 IP、时间、大小、域名/SNI、统一路径 `/api/v1/e2ee/rpc` 与随机 session id 等元数据，不能解密、篡改或冒充服务器。
- **边界**：E2EE 只覆盖原生 App 的 `/api/v1`；浏览器/墨水屏页面经公网 VPS 访问时 TLS 在 VPS 终止，VPS 能看到该页面内容与 token（不要把它当 E2EE 通道）。

## 2. 角色与密钥

| 角色 | 位置 | 说明 |
|---|---|---|
| viewer 静态密钥 | `~/.pi/eink/daemon-keypair.json` | v1，标准 base64 raw 32B X25519；0600 原子写（tmp 名含 pid+随机、fsync、`os.replace`）；不覆盖已有有效密钥；损坏告警重生成（所有已 pin 客户端需重新配对） |
| 公钥指纹 | `sha256:<64 hex>` | 对 32 字节 raw 公钥做 SHA-256；`pi-eink-pair --fingerprint` 与 `/api/v1/e2ee/info` 一致 |
| 配对令牌存储 | `~/.pi/eink/pair-tokens.json` | 0600；`{"v":1,"tokens":[{"sha256","expiresAt"}]}`，TTL **3600 秒**，最多 32 条；只存哈希，不存明文令牌 |
| App pin | Keychain `pi-eink` / account `e2ee-pinned-key`（文件 fallback：`Application Support/pi-native/e2ee-pin` 0600） | 配对成功才写入；logout/重新配对更新；pin 不匹配 → 握手失败，禁止回退明文 |
| 设备 token | App Keychain（`device-token`）；服务端 `~/.pi/eink/devices.json`（0600） | 配对成功后由 `/pair` 返回；长期有效，直到撤销/退出登录/服务端删除记录 |
| 主令牌 | `~/.pi/eink/token`（0600） | **不再进入配对码**；只在 `/pair`（经加密 RPC）作离线恢复凭据，以及旧 Web 页面使用 |

## 3. 生成配对码

```sh
pi-eink-pair                                  # 默认服务器地址（见优先级）+ 终端二维码（有 qrencode 且 TTY 时自动）
pi-eink-pair --server https://eink.blueberry.cafe   # 远程配对（当前生产入口）
pi-eink-pair --fingerprint                    # 只打印指纹，不签发配对令牌
pi-eink-pair --qr / --no-qr                   # 强制/关闭终端二维码
```

- 命令安装：`install.sh` 生成 `~/.local/bin/pi-eink-pair` 包装脚本（exec 当前 python3 + `viewer/pairing.py`）并写 `~/.pi/eink/pair-server`（默认局域网地址 `http://<LAN-IP>:8000`）；仓库内等价命令为 `python3 viewer/pairing.py`。
- server 优先级：`--server` > `EINK_PAIR_SERVER` > `~/.pi/eink/pair-server` > `http://127.0.0.1:8000`。同一 Wi-Fi 直接默认；远程必须用公网 HTTPS（App `ServerURLPolicy` 拒绝公网明文 HTTP）。
- 每次（非 `--fingerprint`）运行都会签发一个新的 60 分钟一次性配对令牌；重新生成会生成新令牌，旧的仍可用至过期/消费/超过 32 条淘汰。
- 配对码格式（全部在 fragment，HTTP 请求不携带）：
  ```
  piapp://pair#v=1&server=<urlencoded>&pub=<base64url 无 padding 32B 公钥>&token=<43 字符一次性配对令牌>
  ```

## 4. 配对流程（App ↔ viewer，经任意中继）

```
App 解析配对码（PairingCode.parse：允许整段两行输出/折行/零宽字符/前后噪声，提取 piapp:// 起 ASCII）
  → ServerURLPolicy 校验 server（公网仅 HTTPS；本地/私网 HTTP 允许）
  → 以 pub 作为 Noise NK remoteStatic，pin 公钥（仅配对成功落盘）
  → POST /api/v1/e2ee/handshake（body = Noise NK msg1，payload {v,ts,rid} 加密）
      ← 200 + X-Pi-E2EE-Session: <sid> + msg2（payload {v:1,ok:true} 加密）
  → POST /api/v1/e2ee/rpc（X-Pi-E2EE-Session + 加密信封 JSON {v,ts,rid,method,path,headers,body}）
      内层 method=POST path=/api/v1/pair，body.token = 一次性配对令牌（无 Authorization 头）
  → viewer 校验令牌：sha256 匹配且未过期 → 消费删除 → 创建设备 token（caps full/readonly）
  → App 保存 deviceToken（Keychain）+ pin + ServerConfig；isPaired 最后才置 true
```

- 失败回滚：pin 保存失败会删除刚保存的 deviceToken；ServerConfig 保存失败会删除 pin + token，不留下「有 token 无 pin」状态。
- 旧配对缺 pin（升级前留下 token）：`isPaired=false` + `needsRepairForE2EE=true`，配对页显示黄色提示要求重新配对，不回落明文。
- 手动配对（服务器地址 + 主令牌 + 获取/确认指纹）UI 与 `AppModel.fetchServerE2EEInfo` / `pair(serverInput:masterToken:deviceName:confirmedPublicKey:)` 已删除；App 配对页仅有配对码输入框。
- DEBUG fixture：`PI_E2E_*` 分支仅在设置 `PI_E2E_E2EE_PIN` 时用 E2EE；未设置时保留明文客户端供既有 UI 门禁；生产分支无明文回退。

## 5. 会话、过期与重连语义

| 项 | 当前值 | 位置 |
|---|---|---|
| 配对令牌 TTL | 60 分钟（单次消费） | `viewer/e2ee.py` `PAIR_TOKEN_TTL` |
| 配对令牌上限 | 32 条（文件 0600，超限淘汰最旧） | `PAIR_TOKEN_MAX` |
| Noise 握手消息上限 | body ≤ 1024 字节（msg1 = 32B e + AEAD payload） | `MAX_HANDSHAKE_BODY` |
| 握手时间窗 / 重放缓存 | ±300 秒 / 全局 rid 去重 TTL 600 秒、上限 8192 | `TIME_WINDOW` / `HANDSHAKE_REPLAY_*` |
| 握手限流 | 每 IP 600 秒最多 60 次（超限 429） | `HANDSHAKE_RATE_*` |
| E2EE 会话空闲/绝对过期 | 空闲 **2 小时** / 绝对 **24 小时** | `SESSION_IDLE` / `SESSION_ABSOLUTE` |
| 会话表上限 | 256（逐出最旧，对象自持密钥不影响在途流） | `SESSION_MAX` |
| 请求时间窗 / rid 去重 | ±300 秒；每会话 rid 缓存 TTL 600 秒、上限 4096 | `RID_TTL` / `RID_MAX` |
| RPC body 上限 | 16 MiB | `MAX_RPC_BODY` |
| 响应帧上限 | ≤1 MiB/帧；data 原始块 ≤256 KiB | `MAX_FRAME_LEN` / `MAX_DATA_CHUNK` |

- **App 何时重新连接**：
  - 加密会话过期（空闲 2h / 绝对 24h）、viewer 重启或会话表逐出 → 外层 `401 {"error":"e2ee_session_expired"}` → App 自动清会话、重新 Noise NK 握手、重试原请求一次（对用户透明，**不需要重新配对**）。
  - 网络断开/SSE 中断 → 按 `SSERetryPolicy` 退避重连，带 `Last-Event-ID`；重连走新的加密请求（必要时自动重握手）。
  - 设备 token/pin 长期有效；只有退出登录、撤销设备、删除/损坏 `daemon-keypair.json`（公钥变更）才需要重新配对。
- **常见拒绝码**：`400 e2ee_bad_handshake`（握手/时间窗/重放/错误公钥）、`400 e2ee_bad_envelope`（解密/字段/path/header 非法）、`400 e2ee_stale`（ts 超 ±300s）、`400 e2ee_replay`（rid 重复）、`401 e2ee_session_expired`、`413 e2ee_too_large`、`426 e2ee_required`（明文被严格模式挡）、`429 too_many_attempts`。
- App 端错误文案：配对码无效/过期/已用 → 重新 `pi-eink-pair`；`pin_mismatch` → 服务器公钥与配对码不一致（可能被中间人替换/服务端密钥已更换），拒绝连接，需重新生成配对码；`not_enabled` → 服务器未启用 E2EE（缺 cryptography 或旧服务端）。

## 6. 远程访问拓扑与边缘（不用 Tailscale）

当前生产拓扑：

```
App/浏览器 → HTTPS 443 → VPS nginx (127.0.0.1:8446 TLS) → HTTP 127.0.0.1:9443
          → SSH -R 隧道（Mac: com.wangke.pi-eink-tunnel）→ Mac viewer 127.0.0.1:8000（严格 E2EE）
```

- VPS 配置文件已脱敏记录在 `docs/EDGE_NGINX.md`（`eink-edge.conf`、`eink-api-limits.conf`、`api-proxy` snippet）。
- 路由级限制（2026-12-30）：`= /api/v1/e2ee/handshake` 4k body / 2r/s burst 10；`= /api/v1/e2ee/rpc` 16m / 5r/s burst 20；`/api/` 2m / 20r/s burst 80；共享 `limit_conn 12`；`access_log off`（避免 `?k=` 落盘）。SSE 不缓冲（`proxy_buffering off`、read timeout 1800–3600s）。
- 静态 `privacy.html`/`support.html`/`appcast.xml`/`downloads/` 由 VPS 本地 `/var/www/pi-work` 提供，不依赖隧道。
- 本机旧公网组件已停用并备份：`com.wangke.pi-eink-tls` / `acme` / `renew` → `~/Library/LaunchAgents/disabled-pi-eink-legacy-20261230/`；旧证书目录 → `~/Library/Application Support/pi-eink-tls.disabled-20261230`。只保留 `pi-eink-tunnel`（9443→8000）、viewer、`eink-link`、`eink-heal`。
- 远程配对命令：`pi-eink-pair --server https://eink.blueberry.cafe`；同 Wi-Fi 用默认 `~/.pi/eink/pair-server`（`http://<LAN-IP>:8000`）。
- Tailscale 为可选（国内手机不可安装时忽略）；其他方案见 `docs/SUPPORT.md` / `docs/EDGE_NGINX.md`。
- VPS 证书由 VPS 自身 `certbot.timer` 续期（当前 `eink.blueberry.cafe` 到 2027-03-01），不依赖 Mac 上旧 renew。

## 7. 安全边界与运维操作

**安全边界（必须如实告知用户）**
- 中继/VPS 能看到：IP、连接时间、TLS SNI/域名、密文大小、统一路径（`/e2ee/handshake`、`/e2ee/rpc`）、`X-Pi-E2EE-Session` 随机 sid、状态码；能阻断/限速（可用性），不能解密、篡改（AEAD 失败）、冒充服务器（公钥 pin）。
- 配对码/QR 本体是带外秘密：任何拿到的人在 **60 分钟**内且未被消费前都可完成配对（一次性验证码模型）；不要截图/发群；配对成功后旧码立即失效。
- master token 不再出现在配对码；但一旦泄露等价完整控制（可经加密 RPC `/pair` 恢复配对），需轮换 `~/.pi/eink/token`。
- Web/墨水屏页面经公网 VPS 访问不在 E2EE 内（VPS 可见页面内容与 `?k=` token）；如把 VPS 视为不可信，只在可信局域网或自有 VPN 使用 Web，或后续限制公网 Web（届时需把 `~/bin/eink-link` 探测路径改为 `/healthz` 或 `/api/v1/e2ee/info`）。
- 静态服务器密钥轮换：删除/移走 `~/.pi/eink/daemon-keypair.json` 并重启 viewer（启动自动生成新密钥，日志只含告警不含私钥）→ 所有已 pin 客户端握手 `pin_mismatch`，需重新 `pi-eink-pair` 配对；指纹随之变化。
- 设备撤销：App `设置 → 设备` 切换权限/删除，或服务端 `DELETE /api/v1/devices/{id}`（full caps）；被撤销设备 token 立即 401；其 pin 仍保留但无有效 token。
- 退出登录：App 删除 deviceToken + pin + ServerConfig；服务端设备记录仍在，建议同时在设置里删除设备。
- `ITSAppUsesNonExemptEncryption=false` 出口合规口径仍需人工确认；E2EE 依赖 `cryptography`（`~/.pi/eink/pydeps`，缺失时 `/e2ee/info` `enabled:false`、`/e2ee/*` 503、严格模式 viewer 启动退出非零）。

**运维核对命令**

```sh
# 服务端状态与严格模式
curl -fsS http://127.0.0.1:8000/api/v1/e2ee/info        # enabled:true, required:true
curl -fsS https://eink.blueberry.cafe/api/v1/e2ee/info   # 公网入口同样 required:true
stat -f '%Lp' ~/.pi/eink/daemon-keypair.json             # 600
stat -f '%Lp' ~/.pi/eink/pair-tokens.json                # 600（存在时）
pi-eink-pair --fingerprint                               # 与 info.fingerprint 一致
pgrep -fl "nginx: master|ssh -N .*-R 127.0.0.1:9443"     # 仅 tunnel 需要；本机不应再有 pi-eink-tls nginx
launchctl list | grep -E "pi-eink|eink-link"             # 仅 pi-eink / pi-eink-tunnel / eink-link 等
# 门禁与单测（配对改动后）
cd viewer && python3 -m unittest test_e2ee               # 45 tests（含官方向量、重放、令牌、RPC/SSE）
cd .. && scripts/ci_local.sh --fast                      # viewer 620 / ruff / G8 / bridge
python3 scripts/gates/g4_tunnel.py                       # 15/15：严格 426 + 握手 + 加密 RPC/SSE
scripts/native_gate.sh                                   # G0–G8（含 G4 公网门禁，需可访问 eink.blueberry.cafe）
```

- 测试 fixture 说明：`viewer/test_server.py`、`scripts/native_fixture.py`（G1/G7）、`scripts/gates/g6_real_bridge.py` 为覆盖旧明文契约显式设置 `EINK_E2EE_LEGACY_PLAINTEXT=1`；生产 launchd plist 不得设置该变量。
- 门禁证据与历史：`docs/NATIVE_GATES.md`；0.1.12 (17)/(18) 发布记录含 build/VALID 回读。

## 8. 排障速查

| 现象 | 原因 | 处理 |
|---|---|---|
| App 配对页显示「配对码无效」 | 粘贴内容缺 `piapp://` / 只复制了指纹行 / 版本过旧（旧包无配对码流程） | 复制完整 `piapp://pair#…`（或两行一起，新 App 已容错）；更新到 0.1.12+ |
| `403 invalid_token` | 配对令牌过期（>60 分钟）/ 已使用 / 输错 / 被消费后重放 | 重新运行 `pi-eink-pair --server <地址>` |
| `pin_mismatch` / 握手失败 | 服务端 `daemon-keypair.json` 已更换或损坏重生成；或中继替换公钥 | 不要绕过 pin；重新在电脑运行 `pi-eink-pair` 配对；确认电脑上 `--fingerprint` 与 App 连接目标一致 |
| `e2ee_required` / 426 | 客户端太旧或走错端点；服务端严格模式拒绝明文 | 使用新版 App（只走 `/api/v1/e2ee/rpc`）；勿在生产设 `EINK_E2EE_LEGACY_PLAINTEXT` |
| `e2ee_session_expired` 反复 | viewer 频繁重启 / 系统时间偏差 >300s / 会话表被大量新会话逐出 | 检查电脑时钟；确认 viewer 稳定；App 会自动重新握手一次 |
| 429 | 握手按 IP 限流（60/600s）或 VPS 边缘路由限流（handshake 2r/s、rpc 5r/s、/api/ 20r/s） | 稍后重试；多设备同 NAT 可适当放宽 `docs/EDGE_NGINX.md` 中限流值 |
| 远程完全不可达（502） | SSH 隧道/本机 viewer 断开 | `curl http://127.0.0.1:8000/healthz`；`launchctl kickstart -k gui/501/com.wangke.pi-eink`；查看 `~/Library/Logs/pi-eink-tunnel.log`；`~/bin/eink-link` 看门狗状态 |
| 旧配对升级后回到配对页并提示需修复 | 旧 token 存在但无 E2EE pin（`needsRepairForE2EE`） | 用新配对码重新配对（会覆盖旧 token 并写入 pin） |
