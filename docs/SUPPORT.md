# pi work — Support / 支持

Contact / 联系方式：branch.wang@gmail.com

## 中文
- **本应用是什么**：iOS/macOS 上的 pi 会话第二屏客户端——只读查看、发送消息/图片、队列、审批与提问应答。需要你在自己的电脑上安装 `pi`、`eink-bridge` 扩展与 viewer（项目 `https://github.com/snowspruce/pi-eink`）。
- **安装到自己的电脑**：`git clone https://github.com/snowspruce/pi-eink && cd pi-eink && ./install.sh`（macOS/Linux；需要 `pi` 与 `python3`）。脚本会生成 `~/.pi/eink/token`、安装 viewer 服务并注册 pi 扩展，最后打印 App 配对用的 `server`/`token`；随后在 pi 中执行 `/reload` 并保持至少一个 pi 会话运行。
- **首次配对**：确认 viewer 正常（`curl http://127.0.0.1:8000/healthz` 返回 `ok`）；打开 App 输入你电脑的服务器地址和主令牌（`cat ~/.pi/eink/token`）。同一 Wi-Fi 用 `http://<电脑局域网IP>:8000`；远程请用 Tailscale、SSH 反向隧道或 HTTPS 反向代理（App 拒绝公网明文 HTTP）。
- **远程访问安全**：不要把 viewer 的 `8000` 端口直接暴露公网；默认的 6 位 PIN 与 `0.0.0.0` 绑定是局域网便利，不是公网安全边界。公网入口请使用 HTTPS + `EINK_NO_PIN=1`（只用 32 字符主 token）或更安全的隧道。
- **异地访问（选一种，均不需要开发者服务器）**：
  1. **Tailscale（最省事，推荐）**：电脑和 iPhone 安装 Tailscale 并登录同一账号；电脑执行 `sudo tailscale serve --bg --https=443 http://127.0.0.1:8000`（首次会提示开启 HTTPS 证书）；App 填 `https://<电脑名>.<tailnet>.ts.net` + 主令牌。只在 tailnet 内可见，不需要域名/公网端口；不要填 `http://100.x.x.x:8000`（App 只允许本地/私网 HTTP 或 HTTPS）。
  2. **Cloudflare Tunnel**：临时用 `cloudflared tunnel --url http://127.0.0.1:8000`，App 填输出的 `https://…trycloudflare.com`（重启会换地址）；长期用 `cloudflared tunnel login` → `cloudflared tunnel create pi-work` → `cloudflared tunnel route dns pi-work pi.example.com`，配置 `ingress: [{hostname: pi.example.com, service: http://127.0.0.1:8000}]` 后 `cloudflared tunnel run pi-work`。
  3. **自有 VPS + SSH 反向隧道**：电脑执行 `ssh -N -R 9443:127.0.0.1:8000 user@your-vps`（可配 autossh/launchd 保活）；VPS 上用已有域名配 HTTPS 反代（nginx/Caddy）到 `http://127.0.0.1:9443`，nginx 需设 `proxy_buffering off`、较长 `proxy_read_timeout` 以支持 SSE；App 填 `https://pi.example.com` + 主令牌。
  4. **已有 HTTPS 反代**：把 `https://pi.example.com` 反代到 `http://<电脑局域网IP>:8000`（或上述隧道），保持 SSE 不缓冲。公网入口记得在 viewer 服务环境设 `EINK_NO_PIN=1`（只用 token），不要把 8000 直接暴露公网。
- **电脑端排队与 App 排队**：两套独立队列。电脑终端运行中输入的排队在 pi 原生队列（App 只能看到「等待中 / 电脑端另有排队」提示，无法查看或编辑具体消息）；App/网页输入的排队在 pi-eink 队列（可查看、编辑、重排、删除）。pi 原生队列在当前任务结束后先执行，pi-eink 队列在每轮 `agent_settled` 后逐条投递。
- **通知**：推送是可选能力；只有服务器配置了 APNs 凭据且 `/api/v1/me` 返回 `pushEnabled=true` 时 App 才显示通知设置并请求权限。标准自建安装没有 APNs 凭据，默认不启用推送、不会请求通知权限。
- **无法连接**：确认 viewer 正在运行（`curl http://127.0.0.1:8000/healthz`）、手机与电脑网络可达；只读设备无法发送消息或审批，可在服务器设置页切换权限。
- **版本与更新**：iOS 通过 App Store 更新；macOS 通过 Sparkle 自动检查更新。

## English
- **What it is**: a second-screen client for pi sessions on iOS/macOS — read-only transcript, send messages/images, queue, answer approvals/questions. It requires `pi`, the `eink-bridge` extension and viewer installed on your own computer (project: `https://github.com/snowspruce/pi-eink`).
- **Install on your computer**: `git clone https://github.com/snowspruce/pi-eink && cd pi-eink && ./install.sh` (macOS/Linux; needs `pi` and `python3`). It creates `~/.pi/eink/token`, installs the viewer service, registers the pi extension and prints the App pairing `server`/`token`; then run `/reload` in pi and keep at least one pi session running.
- **Pairing**: make sure the viewer is healthy (`curl http://127.0.0.1:8000/healthz` returns `ok`); open the App and enter your computer's server URL and master token (`cat ~/.pi/eink/token`). On the same Wi-Fi use `http://<computer-lan-ip>:8000`; for remote access use Tailscale, an SSH reverse tunnel or an HTTPS reverse proxy (the App rejects public cleartext HTTP).
- **Remote access security**: do not expose viewer port `8000` directly to the Internet. The default 6-digit PIN and `0.0.0.0` bind are LAN conveniences, not an Internet security boundary. Put HTTPS + `EINK_NO_PIN=1` (token-only) or a secure tunnel in front for public entry.
- **Remote access (pick one; no developer server involved)**:
  1. **Tailscale (easiest, recommended)**: install Tailscale on the computer and iPhone, sign in to the same account; on the computer run `sudo tailscale serve --bg --https=443 http://127.0.0.1:8000` (first run will offer to enable HTTPS certificates); in the App enter `https://<node>.<tailnet>.ts.net` + master token. It is visible only inside your tailnet and needs no domain or public port. Do not use `http://100.x.x.x:8000` (the App only permits HTTPS or local/private HTTP).
  2. **Cloudflare Tunnel**: temporary: `cloudflared tunnel --url http://127.0.0.1:8000`, then enter the printed `https://…trycloudflare.com` in the App (URL changes on restart). Permanent: `cloudflared tunnel login` → `cloudflared tunnel create pi-work` → `cloudflared tunnel route dns pi-work pi.example.com`, configure ingress `{hostname: pi.example.com, service: http://127.0.0.1:8000}`, then `cloudflared tunnel run pi-work`.
  3. **Your own VPS + SSH reverse tunnel**: on the computer run `ssh -N -R 9443:127.0.0.1:8000 user@your-vps` (use autossh/launchd for keepalive); on the VPS put HTTPS reverse proxy (nginx/Caddy) for your domain in front of `http://127.0.0.1:9443`; set `proxy_buffering off` and a long `proxy_read_timeout` for SSE; enter `https://pi.example.com` + master token in the App.
  4. **Existing HTTPS reverse proxy**: proxy `https://pi.example.com` to `http://<computer-lan-ip>:8000` (or the tunnel above) with SSE buffering disabled. For public entry set `EINK_NO_PIN=1` in the viewer service environment (token-only) and never expose port 8000 directly.
- **Desktop vs App queue**: two independent queues. Messages typed in the terminal during a run sit in pi's native queue (the App only shows a waiting notice and cannot view or edit them); messages queued from the App/web live in the pi-eink queue (viewable, editable, reorderable, removable). pi's native queue runs first after the current turn; the pi-eink queue delivers one item per `agent_settled`.
- **Notifications**: push is optional; the App shows notification settings and requests authorization only when the server has APNs credentials configured and `/api/v1/me` returns `pushEnabled=true`. A standard self-hosted install has no APNs credentials, so push is off by default and notification permission is not requested.
- **Can't connect**: confirm the viewer is running (`curl http://127.0.0.1:8000/healthz`) and reachable from your phone; read-only devices cannot send or approve — switch caps in the server's device page.
- **Updates**: iOS via the App Store; macOS via Sparkle's built-in updater.
