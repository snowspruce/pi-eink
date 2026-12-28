# pi work — Privacy Policy / 隐私政策

Effective date / 生效日期：2026-12-28
Contact / 联系方式：branch.wang@gmail.com

## 中文

pi work（下称“本应用”）是连接你自己运行的 **pi** 编码代理会话的只读看板与控制客户端。本应用不提供账号系统，也没有由开发者运营的服务器：所有会话、消息、图片、设备与推送令牌都保存在**你配置的服务器**（你自己的 pi viewer / bridge）和你的设备上。

- **开发者不收集任何数据**：本应用不包含统计、广告、追踪或崩溃上报 SDK，不向开发者或第三方发送任何信息。App Store 隐私标签为「数据不被收集（Data Not Collected）」，隐私清单不声明任何收集的数据类型或追踪域。
- **你配置的服务器**：你在应用内填写的服务器地址与主令牌仅保存在设备钥匙串与本机设置中，用于与你的服务器配对；配对后设备名、设备 ID 与（可选）APNs 推送令牌保存在你的服务器上（`~/.pi/eink/devices.json`，权限 0600）。会话内容来自你服务器上的 pi 会话文件。
- **推送通知（可选）**：仅当你的服务器配置了 APNs 凭据（`/api/v1/me` 的 `pushEnabled=true`）时，应用才显示通知设置并请求通知权限；开启后设备 APNs 令牌发送到**你自己的服务器**，由它经 Apple 推送服务（APNs）发送审批、提问、后台任务或会话提醒。未配置 APNs 时应用不会请求通知权限、不会发送通知令牌；开发者不接触该令牌或通知内容。
- **权限**：相机/相册仅在你要给 pi 发送图片时使用，不会在后台访问；本地网络权限用于连接同一局域网内的 viewer 服务器；通知权限用于推送提醒。可随时在系统设置中关闭。
- **删除数据**：卸载应用或删除应用设置可清除本机数据（钥匙串中的配对令牌可在设置中撤销设备）；服务器端数据由你自行管理、删除。
- **儿童**：本应用不面向 13 岁以下儿童，也不收集儿童数据。
- **变更**：本政策更新会发布在本页面并更新生效日期。

## English

pi work ("the App") is a read-only dashboard and control client for a **pi** coding-agent session that you run yourself. It has no accounts and no developer-operated backend: sessions, messages, images, device records and push tokens live on **your own server** (your pi viewer / bridge) and on your device.

- **No data collected by the developer**: no analytics, advertising, tracking or crash-reporting SDKs are included, and nothing is sent to the developer or third parties. The App Store privacy label is "Data Not Collected"; the privacy manifest declares no collected data types and no tracking domains.
- **Your server**: the server URL and master token you enter are stored only on your device (Keychain + local settings) to pair with your server. After pairing, the device name, device ID and (optional) APNs push token are stored on your server (`~/.pi/eink/devices.json`, mode 0600). Session content is read from the pi session files on your server.
- **Notifications (optional)**: only when your server has APNs credentials configured (`pushEnabled=true` in `/api/v1/me`) does the App show notification settings and request permission. If enabled, your device APNs token is sent to your server, which uses Apple Push Notification service (APNs) to deliver approval, question, background-task or session alerts. Without APNs configured, the App does not request notification permission or send a notification token; the developer never sees the token or notification payloads.
- **Permissions**: camera/photos are used only when you choose an image to send to pi; local network access is used to reach a pi viewer server on your LAN; notifications are used for alerts only when your server has push enabled. All can be disabled in system settings.
- **Deleting data**: uninstalling the App or clearing its settings removes local data (device tokens can be revoked in Settings); server-side data is managed and deleted by you.
- **Children**: the App is not directed to children under 13 and does not collect children's data.
- **Changes**: updates to this policy will be posted on this page with a new effective date.
