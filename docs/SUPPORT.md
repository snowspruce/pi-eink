# pi work — Support / 支持

Contact / 联系方式：branch.wang@gmail.com

## 中文
- **本应用是什么**：iOS/macOS 上的 pi 会话第二屏客户端——只读查看、发送消息/图片、队列、审批与提问应答、APNs 推送；需要你自己运行 `pi`、`eink-bridge` 扩展与 viewer（见项目 `https://github.com/snowspruce/pi-eink`）。
- **首次配对**：在 Mac 上打开 pi 会话并确认 `~/.pi/eink/bridges.json` 有记录、viewer 健康检查返回 200；打开 App 输入服务器地址（如 `https://eink.blueberry.cafe` 或局域网地址）和主令牌（`cat ~/.pi/eink/token`）配对。
- **收不到通知**：确认系统设置里已允许通知，并在 App「设置 → 通知」查看推送状态；服务器需配置 APNs 凭据（`EINK_APNS_KEY_ID`/`TEAM_ID`/`KEY_PATH`）。
- **无法连接**：确认 viewer 正在运行（`curl http://127.0.0.1:8000/healthz`）、反向隧道/网络可达；只读设备无法发送消息或审批，可在服务器设置页切换权限。
- **版本与更新**：iOS 通过 TestFlight/App Store 更新；macOS 通过 Sparkle 自动检查更新。

## English
- **What it is**: a second-screen client for pi sessions on iOS/macOS — read-only transcript, send messages/images, queue, answer approvals/questions, APNs notifications. It requires your own `pi` process, the `eink-bridge` extension and viewer (project: `https://github.com/snowspruce/pi-eink`).
- **Pairing**: make sure a pi session is running on your Mac (`~/.pi/eink/bridges.json` has an entry, viewer health check returns 200); open the App, enter your server URL (e.g. `https://eink.blueberry.cafe` or a LAN address) and the master token (`cat ~/.pi/eink/token`).
- **No notifications**: allow notifications in system settings and check Settings → Notifications in the App; the server needs APNs credentials (`EINK_APNS_KEY_ID`/`TEAM_ID`/`KEY_PATH`).
- **Can't connect**: confirm the viewer is running (`curl http://127.0.0.1:8000/healthz`) and reachable; read-only devices cannot send or approve — switch caps in the server's device page.
- **Updates**: iOS via TestFlight/App Store; macOS via Sparkle's built-in updater.
