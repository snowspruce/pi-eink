# pi work — Support / 支持

pi work 是 iOS / macOS 上的 pi 会话第二屏客户端。它连接**你自己电脑上**运行的 pi-eink viewer，不需要开发者服务器。

## 中文

### 安全与端到端加密

- **中继不可信，内容端到端加密**：原生 App 与你电脑上的 viewer 之间使用 Noise NK（X25519 + ChaCha20-Poly1305）。数据仍会经过 VPS / 隧道 / 反向代理等中继，但中继只能看到 IP、时间、大小、域名与统一路径 `/api/v1/e2ee/rpc` 等元数据，看不到消息、图片、会话、审批内容与令牌，也不能篡改或冒充服务器（公钥在配对时固定）。
- **配对信息不经过中继**：`pi-eink-pair` 在本机生成配对码，`piapp://pair#…` 的服务器地址、公钥与 60 分钟一次性令牌都在 URL fragment（不发送给网页服务器）；令牌只存哈希、配对一次即失效；配对握手与 `/pair` 请求也在加密通道内。
- **默认严格 E2EE**：明文 `/api/v1`（含 `/pair`）一律返回 `426 e2ee_required`；App 没有明文回退；重放/乱序会被拒绝。
- **范围**：以上保护覆盖原生 App 的 `/api/v1` 流量（消息、图片、会话、SSE、审批、队列）。浏览器 / 墨水屏页面经公网 VPS 访问时不在此 E2EE 范围内；若把 VPS 视为不可信，请只在可信局域网或自有 VPN 下使用网页。
- **其它**：不要把 viewer 的 `8000` 端口直接暴露公网；公网入口请用 HTTPS，并在 viewer 服务环境设置 `EINK_NO_PIN=1`（只用令牌）。

### 获取测试版

pi work 尚未上架 App Store，iOS 测试版通过 **TestFlight** 分发：

1. 在 iPhone 上安装 [TestFlight](https://apps.apple.com/app/testflight/id899247664)（App Store 免费）。
2. 将你的 Apple ID 邮箱发送给开发者（见页脚联系方式）申请加入内部测试组，或使用开发者提供的邀请 / 兑换码。
3. 在 TestFlight 中接受邀请（或点右上角 ＋ → 兑换邀请码），安装 **pi work**；后续有新测试版时在 TestFlight 更新。

macOS 版本也尚未上架 Mac App Store，目前以公证 DMG 分发并支持 Sparkle 自动更新；需要安装包请联系开发者。

### 开始使用

1. **在电脑上安装**：运行 `git clone https://github.com/snowspruce/pi-eink && cd pi-eink && ./install.sh`（macOS / Linux，需要 `pi` 与 `python3`）。安装完成后在 pi 中执行 `/reload`，并保持至少一个会话运行。
2. **配对 App**：在电脑上运行 `pi-eink-pair`，把输出的 `piapp://pair#…` 粘贴到 App 配对页（装有 `qrencode` 时终端会直接显示二维码）。配对码含一次性令牌，60 分钟内有效且只能使用一次。
   - 同一 Wi-Fi：直接使用默认的局域网地址。
   - 远程配对：`pi-eink-pair --server https://<你的服务器地址>`。
   - App 仅支持端到端加密（E2EE）配对；旧版 App 需升级，缺少公钥的旧配对会提示重新配对。

### 远程访问

默认配对码使用局域网地址。不在同一网络时，选一种方式让电脑的 viewer 可达，再用对应地址生成配对码：

- **自有 HTTPS 入口（推荐）**：已有 VPS / 域名或 HTTPS 反向代理时，把 `https://<你的域名>` 反代到本机 viewer（VPS 上可反代到 SSH 反向隧道 `127.0.0.1:9443`），并对 `/api/` 关闭 SSE 缓冲（nginx：`proxy_buffering off`、较长 `proxy_read_timeout`）；然后运行 `pi-eink-pair --server https://<你的域名>`。
- **Cloudflare Tunnel（无需 VPS）**：Mac 运行 `cloudflared tunnel --url http://127.0.0.1:8000`（临时）或配置长期 tunnel + 域名，用输出的 `https://…` 地址运行 `pi-eink-pair --server https://<地址>`。

**安全**：不要把 viewer 的 `8000` 端口直接暴露公网；公网入口请用 HTTPS，并在 viewer 服务环境设置 `EINK_NO_PIN=1`（只用令牌）。配对与 `/api/v1` 通信全程端到端加密，中继 / TLS 边缘只能看到 IP、时间、大小等连接元数据，看不到会话内容与令牌。

<details>
<summary>其它远程方式与命令</summary>

- **Cloudflare Tunnel（长期）**：`cloudflared tunnel login` → `cloudflared tunnel create pi-work` → `cloudflared tunnel route dns pi-work pi.example.com`；ingress 配 `{hostname: pi.example.com, service: http://127.0.0.1:8000}`，运行 `cloudflared tunnel run pi-work`。
- **自有 VPS + SSH 反向隧道**：电脑执行 `ssh -N -R 9443:127.0.0.1:8000 user@your-vps`（可配 autossh / launchd 保活）；VPS 上用 nginx / Caddy 为域名提供 HTTPS 并反代到 `http://127.0.0.1:9443`，关闭 SSE 缓冲；用 `https://pi.example.com` 生成配对码。
- **已有 HTTPS 反代**：把 `https://pi.example.com` 反代到 `http://<电脑局域网IP>:8000`（或上述隧道），保持 SSE 不缓冲。
- **Tailscale（可选）**：若手机能安装 Tailscale，可与电脑登录同一账号并执行 `sudo tailscale serve --bg --https=443 http://127.0.0.1:8000`，用 `https://<电脑名>.<tailnet>.ts.net` 生成配对码；国内手机无法安装时忽略此项即可。

</details>

### 使用说明

- **队列**：电脑终端里的排队进入 pi 原生队列（App 只显示「电脑端另有排队」，无法查看或编辑具体消息）；App / 网页输入的排队进入 pi-eink 队列，可查看、编辑、重排、删除。pi 原生队列在当前任务结束后先执行，pi-eink 队列在每轮 `agent_settled` 后逐条投递。
- **通知**：推送是可选能力；只有服务器配置了 APNs 凭据且 `/api/v1/me` 返回 `pushEnabled=true` 时，App 才显示通知设置并请求权限。标准自建安装默认不启用推送，也不会请求通知权限。
- **更新**：iOS 通过 App Store 更新；macOS 通过 Sparkle 自动检查更新。

### 排查

- **连不上**：确认 viewer 正在运行（`curl http://127.0.0.1:8000/healthz` 返回 `ok`），且手机能访问配对码里的服务器地址。
- **配对码无效 / 已失效**：配对码 60 分钟过期且只能使用一次；在电脑上重新运行 `pi-eink-pair` 生成新的配对码。
- **不能发送或审批**：该设备可能是只读权限；在 App 设置 → 设备中切换权限。

## English

### Security & end-to-end encryption

- **Untrusted relay, encrypted content**: the native app and the viewer on your computer use Noise NK (X25519 + ChaCha20-Poly1305). Traffic still traverses your VPS / tunnel / reverse-proxy relay, but the relay only sees metadata such as IP, timing, sizes, domain and the uniform `/api/v1/e2ee/rpc` path — never messages, images, sessions, approvals or tokens, and it cannot modify traffic or impersonate the server (the public key is pinned at pairing).
- **Pairing stays out of band**: `pi-eink-pair` generates the code locally; the server URL, public key and 60-minute single-use token live in the URL fragment of `piapp://pair#…` (never sent to the web server). The token is stored hash-only and consumed on first pair; the handshake and `/pair` request also run inside the encrypted channel.
- **Strict E2EE by default**: plaintext `/api/v1` (including `/pair`) returns `426 e2ee_required`; the app has no plaintext fallback; replays and reordering are rejected.
- **Scope**: this protection covers the native app's `/api/v1` traffic (messages, images, sessions, SSE, approvals, queues). Browser / e-ink pages reached through a public VPS tunnel are outside E2EE — if the VPS is untrusted, use those pages only over a trusted LAN or your own VPN.
- **Other**: never expose viewer port `8000` directly to the Internet; use HTTPS for public entry and set `EINK_NO_PIN=1` in the viewer service environment (token only).

### Get the beta

pi work is not on the App Store yet; iOS beta builds are distributed through **TestFlight**:

1. Install [TestFlight](https://apps.apple.com/app/testflight/id899247664) from the App Store (free).
2. Email your Apple ID address to the developer (see footer) to be added to the internal test group, or use the invite / redeem code provided by the developer.
3. Accept the invite in TestFlight (or tap ＋ → Redeem Invite Code), install **pi work**, and update through TestFlight when a new beta arrives.

The macOS version is not on the Mac App Store either; it ships as a notarized DMG with Sparkle auto-updates — contact the developer for the installer.

### Getting started

1. **Install on your computer**: run `git clone https://github.com/snowspruce/pi-eink && cd pi-eink && ./install.sh` (macOS / Linux; requires `pi` and `python3`). Then run `/reload` in pi and keep at least one session running.
2. **Pair the App**: on the computer run `pi-eink-pair` and paste the printed `piapp://pair#…` code into the App's pairing page (an interactive terminal with `qrencode` also renders a QR code). The code carries a single-use token valid for 60 minutes.
   - Same Wi-Fi: use the default LAN address.
   - Remote pairing: `pi-eink-pair --server https://<your-server>`.
   - The App only supports end-to-end encrypted (E2EE) pairing; older App builds must upgrade, and existing pairings without a pinned key ask to pair again.

### Remote access

The default pairing code uses a LAN address. When you are away, expose the viewer through one of these and generate the code with that address:

- **Your own HTTPS edge (recommended)**: if you already have a VPS / domain or HTTPS reverse proxy, proxy `https://<your-domain>` to the viewer on your computer (on the VPS, proxy to the SSH reverse tunnel `127.0.0.1:9443`) and disable SSE buffering for `/api/` (nginx: `proxy_buffering off`, longer `proxy_read_timeout`); then run `pi-eink-pair --server https://<your-domain>`.
- **Cloudflare Tunnel (no VPS needed)**: on the Mac run `cloudflared tunnel --url http://127.0.0.1:8000` (temporary) or set up a named tunnel + domain, then run `pi-eink-pair --server https://<printed-address>`.

**Security**: never expose viewer port `8000` directly to the Internet; use HTTPS for public entry and set `EINK_NO_PIN=1` in the viewer service environment (token only). Pairing and `/api/v1` traffic are end-to-end encrypted — the relay / TLS edge only sees connection metadata (IP, timing, sizes), never session content or tokens.

<details>
<summary>More remote options and commands</summary>

- **Cloudflare Tunnel (permanent)**: `cloudflared tunnel login` → `cloudflared tunnel create pi-work` → `cloudflared tunnel route dns pi-work pi.example.com`; ingress `{hostname: pi.example.com, service: http://127.0.0.1:8000}`; run `cloudflared tunnel run pi-work`.
- **Your own VPS + SSH reverse tunnel**: on the computer run `ssh -N -R 9443:127.0.0.1:8000 user@your-vps` (autossh / launchd for keepalive); on the VPS terminate HTTPS with nginx / Caddy for your domain and proxy to `http://127.0.0.1:9443`, with SSE buffering off; use `https://pi.example.com` to generate the pairing code.
- **Existing HTTPS reverse proxy**: proxy `https://pi.example.com` to `http://<computer-lan-ip>:8000` (or the tunnel above) with SSE buffering disabled.
- **Tailscale (optional)**: if your phone can install Tailscale, sign both devices in to the same account and run `sudo tailscale serve --bg --https=443 http://127.0.0.1:8000`; generate the code with `https://<node>.<tailnet>.ts.net`. Skip this if Tailscale is unavailable in your region.

</details>

### Using the app

- **Queues**: messages typed in the terminal during a run go to pi's native queue (the App only shows a waiting notice and cannot view or edit them); messages queued from the App / web go to the pi-eink queue (viewable, editable, reorderable, removable). pi's native queue runs first after the current turn; the pi-eink queue delivers one item per `agent_settled`.
- **Notifications**: push is optional; the App shows notification settings and requests authorization only when your server has APNs credentials configured and `/api/v1/me` returns `pushEnabled=true`. A standard self-hosted install has push off by default and does not request notification permission.
- **Updates**: iOS via the App Store; macOS via Sparkle's built-in updater.

### Troubleshooting

- **Can't connect**: confirm the viewer is running (`curl http://127.0.0.1:8000/healthz` returns `ok`) and your phone can reach the server address in the pairing code.
- **Pairing code invalid / expired**: codes expire after 60 minutes and work once; run `pi-eink-pair` again on the computer to generate a new one.
- **Cannot send or approve**: the device may be read-only; switch its capabilities in App Settings → Devices.
