# App Store 元数据（pi work，iOS）

> 机器事实源：`docs/appstore/metadata.json`（zh-Hans / en-US 文案，长度见下）；App Store Connect App ID `6852346010`，Bundle ID `com.wangke.pi.app`，SKU `pi-work-ios`，主语言 `zh-Hans`。
> 当前 ASC 状态：TestFlight 最新 `0.1.12 (20)`（`VALID`，Delivery UUID `8e215cc8-f532-47bb-bcc7-11763c4bc9a3`，`usesNonExemptEncryption=false`，`minOsVersion 17.0`，内部组 `pi work test` internal `hasAccessToAllBuilds=true`）；App Store 版本仍为 **`0.1.11`**（`PREPARE_FOR_SUBMISSION`，id `fba72560-326c-41ce-900f-1a2337eb9848`，未提交 App Review；`0.1.12` 目前仅 TestFlight 测试，build 17/18/19 为历史构建，build 20（autoloop 深链修复 + 首页分区样式对齐）为当前）。

## 基本信息
| 字段 | zh-Hans | en-US |
|---|---|---|
| App 名称 | pi work | pi work |
| 副标题（≤30） | 远程看板与控制 pi 会话（13） | Second screen for pi sessions（29） |
| 推广文本（≤170） | 远程查看并控制你的 pi 会话：实时对话、审批、提问与队列。连接你自己运行的服务器，不收集数据。 | Follow and drive your pi sessions remotely: live transcript, approvals, questions and queue. Self-hosted; no data collected. |
| 关键词（≤100） | pi,编码代理,AI,远程,会话,看板,审批,终端,开发工具,工作流,agent,coding（47） | pi,coding agent,AI,remote,session,terminal,approval,workflow,developer tools（76） |
| 支持 URL | https://eink.blueberry.cafe/support.html | 同左 |
| 隐私政策 URL | https://eink.blueberry.cafe/privacy.html | 同左 |
| 营销 URL | https://github.com/snowspruce/pi-eink | 同左 |
| 版权 | 2026 Ke Wang | 2026 Ke Wang |

## 描述（zh-Hans）
pi work 是你自建 pi 编码代理的第二屏。

把正在运行的 pi 会话装进口袋：只读查看完整对话与执行细节，随时发送消息、图片、排队指令，审批危险命令，回答 agent 的提问。

主要功能
• 实时会话看板：通过 SSE 实时同步对话、运行阶段（思考/工具/压缩/重试）、上下文占用与分支/压缩摘要
• 远程控制：发送消息与图片、停止/继续、可编辑队列，忙时可选择“排队”或“插话”
• 审批与提问：在手机上允许或拒绝待执行命令，回答 ask 问卷；只读设备自动隐藏危险操作
• 执行详情：回合产物、工具调用概览与用户输入定位轨
• 原生体验：iOS/macOS 通用，支持深色模式、动态字体、VoiceOver 与降低动态效果

pi work 不提供账号或云端服务：需要先在电脑上安装 pi-eink（viewer 与 pi 扩展），再连接你自己运行的服务器即可使用。你的数据保存在你的设备与服务器上，开发者不收集任何数据。

## Description (en-US)
pi work is a second screen for your self-hosted pi coding-agent sessions.

Keep live pi sessions in your pocket: follow the full transcript and execution details, send messages or images, queue instructions, approve commands, and answer the agent's questions.

Features
• Live session dashboard: real-time SSE transcript, run phase (thinking, tool, compacting, retrying), context usage, branch and compaction summaries
• Remote control: send text and images, stop or continue, editable queue, and choose Queue vs Steer while the agent is busy
• Approvals & questions: approve or deny pending commands and answer ask questionnaires from your phone; read-only devices cannot perform dangerous actions
• Execution detail: turn artifacts, tool-call overview and an input minimap
• Native experience: universal iOS/macOS app with dark mode, Dynamic Type, VoiceOver and Reduce Motion support

pi work has no account or cloud service: install pi-eink (viewer + pi extension) on your own computer, then connect to the server you run. Your data stays on your device and your server; the developer collects no data.

## 版本更新说明（What's New）
- zh：首个公开版本：会话看板与控制、审批/提问应答、队列、执行详情、Context/分支摘要。
- en：First public release: live session dashboard and controls, approvals and questions, editable queue, execution detail, compaction/branch summaries.

## 分类 / 分级 / 合规
- 主要分类：Developer Tools（开发者工具）；次要分类：Productivity（效率）。
- 年龄分级：App Store 问卷建议 4+（无广告、无赌博、无成人内容、无 UGC 社交；含“消息与聊天”功能=是；Unrestricted Web Access=否——外链由系统浏览器打开）。
- 出口合规：`ITSAppUsesNonExemptEncryption = false`（仅标准 HTTPS/系统加密）。
- App 隐私标签：**Data Not Collected**（开发者无服务器/无 SDK/无追踪；数据仅在设备与用户自建服务器之间传输，与 `PrivacyInfo.xcprivacy` 一致：`NSPrivacyTracking=false`、空 `NSPrivacyCollectedDataTypes`、唯一 Required Reason API 为 UserDefaults `CA92.1`）。
- 定价：免费，无 App 内购买。

## 截图与预览（提交前在 ASC 上传）
- iPhone 6.9"（必需）：`build/appstore/screenshots/iphone69/{zh,en}/…`（A4 脚本生成；浅色+深色：Home/会话列表/会话实时对话（含审批卡）/会话设置（信任与资源）/执行详情或 minimap）。
- iPad 13"（如保留 `TARGETED_DEVICE_FAMILY=1,2`）：`build/appstore/screenshots/ipad13/…`；如暂不做 iPad 截图，可把 family 收窄为 iPhone-only 再提交（需评估）。
- 截图规格：PNG/JPEG；iPhone 6.9" 1320×2868 或 1290×2796；iPad 13" 2064×2752 或 2048×2732。

## App Review 备注（提交时粘贴）
pi work 是自建 pi 编码代理的客户端，没有账号系统，也不连接开发者服务器。App Review 需要一个可访问的 pi viewer 服务器才能完整体验：请使用演示服务器 `{{DEMO_SERVER_URL}}` 与主令牌 `{{DEMO_TOKEN}}`（配对后打开 demo 会话；通知权限可选）。如果演示服务器不可用，可用任意自建 `pi` + eink-bridge + viewer（https://github.com/snowspruce/pi-eink）通过 App 内配对流程连接；App「设置 → 版本与更新」会显示服务端版本。
- **待人工补**：`DEMO_SERVER_URL` / `DEMO_TOKEN`（需要一台只含 fixture/demo 会话、可公网访问的独立 viewer；不能用当前生产 viewer 主令牌）。
- 隐私政策：https://eink.blueberry.cafe/privacy.html；支持页：https://eink.blueberry.cafe/support.html。
- 无登录/无内购/无广告/无追踪；仅使用标准 HTTPS、APNs。

## ASC API 已写入字段（2026-12-27，均已回读确认）
- `appInfoLocalizations`：
  - zh-Hans（id `26b2ef98-4fc5-4bd1-9139-f8ee7bf3f01d`）：`subtitle="远程看板与控制 pi 会话"`、`privacyPolicyUrl=https://eink.blueberry.cafe/privacy.html`
  - en-US（新建 id `60a1e511-590c-48e1-a015-80dd050ffdda`）：`name="pi work"`、`subtitle="Second screen for pi sessions"`、`privacyPolicyUrl` 同上
- `appStoreVersionLocalizations`（版本 `0.1.4` id `fba72560-326c-41ce-900f-1a2337eb9848`）：
  - zh-Hans（`cac2ec92-…`）与 en-US（`02a0ad04-…`，预存在）已写入 `description` / `keywords` / `marketingUrl` / `promotionalText` / `supportUrl`。
  - `whatsNew` 被 ASC API 以 `409 STATE_ERROR: Attribute 'whatsNew' cannot be edited at this time` 拒绝（首个版本/当前状态限制）；首版可不填或后续在网页填写，文案已在 `docs/appstore/metadata.json` 备好。
- 其余（主要/次要分类、年龄分级问卷、App 隐私标签、截图上传、App Review 演示凭据、提交审核）需在 ASC 网页或后续提交步骤完成。版本号/绑定 build 已完成：`0.1.2` + build 3（2026-12-28）。
## 提交前剩余清单（2026-12-27 状态）
- [x] `PrivacyInfo.xcprivacy`（Data Not Collected / Tracking=false / UserDefaults CA92.1）已打包 iOS+macOS（G0 `g0_privacy_manifest`/`g0_privacy_bundles`）
- [x] `InfoPlist.strings` en/zh-Hans（显示名 pi work、相机/相册/本地网络用途）+ `NSLocalNetworkUsageDescription`
- [x] 隐私政策 https://eink.blueberry.cafe/privacy.html / 支持页 https://eink.blueberry.cafe/support.html 已上线 HTTPS 200
- [x] ASC API：appInfo localizations（zh/en subtitle + privacyPolicyUrl）、version localizations（zh/en description/keywords/marketingUrl/promotionalText/supportUrl）；`whatsNew` 待网页/后续版本（API 409）
- [x] 安全审查文档 `docs/SECURITY_REVIEW.md`；公网明文 HTTP 校验修复（`ServerURLPolicy`，PiKit 131 tests）
- [x] App Store 截图脚本 `scripts/appstore_screenshots.sh`（iPhone 17 Pro Max 6.9" ↔ 1320×2868；iPad Pro 13-inch (M5) ↔ 2064×2752；zh/en；Home/Session/Settings/ExecutionDetail）；产物已生成并核对尺寸/画面：`build/appstore/screenshots/{iphone69,ipad13}/{zh,en}/{01-home,02-session,03-settings,04-execution}.png`（共 16 张；Session/Settings 用短对话 fixture + 审批卡，Execution 用完整 fixture）
- [ ] **App Review 演示服务器**：公网可达、只含 fixture/demo 会话的 viewer + 只读主令牌，填入上方评审备注（不要用生产 token）——需人工部署/提供
- **推送能力口径（2026-12-28）**：App Store 对外元数据不宣传 APNs 推送；viewer `/api/v1/me` 返回 `pushEnabled`（仅服务器配置 APNs key 时为 true），App 未收到 true 时不显示通知设置、不请求通知权限、不注册 APNs token；标准自建安装默认无 APNs 凭据 → 推送可选且默认关闭，保持 Data Not Collected。
- [ ] ASC 网页：主要分类 Developer Tools / 次要 Productivity；年龄分级问卷（建议 4+，Messaging and Chat=Yes，Unrestricted Web Access=No）；App 隐私标签「Data Not Collected」；价格 Free、无 IAP；可用地区；发布方式（手动/自动）
- [ ] ASC 截图上传：`build/appstore/screenshots/iphone69/{zh,en}`（≥3 张，1320×2868）+ `ipad13/{zh,en}`（≥3 张，2064×2752）
- [x] 版本对齐（2026-12-29）：ASC App Store 版本已改为 `0.1.11`（`PREPARE_FOR_SUBMISSION`）并绑定 `0.1.11 (16)` `VALID` build（Delivery UUID `65438fdf-d9ec-4791-99a5-c11ed471c33d`）；此前 0.1.10 (15) 为上一版
- [x] TestFlight 重新构建（2026-12-30）：`0.1.12 (18)` `VALID`（Delivery UUID `7228637b-050a-4ba1-9b50-64dfd37a9a9d`，`usesNonExemptEncryption=false`，`minOsVersion 17.0`，内部组 `pi work test` 含 build 18）；版本号保持 0.1.12；build 17 为中间构建；App Store 版本仍 0.1.11
- [x] TestFlight build 19（2027-01-01，autoloop 拍板卡片）：IPA `/tmp/pi-release-0112-19/Pi-0.1.12-build19.ipa`（4,870,079 bytes，SHA-256 `6e96b0f599731abc8e26952bdf3837ad1858bc02c9b8328edc64535566fed22b`，`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`）；`altool` 上传成功（Delivery UUID `bf204dc9-82da-4db0-89cf-d964f8b4312a`）；ASC API 回读 build 19 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 19
- [x] TestFlight build 20（2027-01-01，autoloop 深链修复 `b14395e` + 首页分区样式对齐 `0e18456`）：干净 release worktree `wt-release-0112-20` @ `e5f4f3b`；IPA `/tmp/pi-release-0112-20/Pi-0.1.12-build20.ipa`（4,896,732 bytes，SHA-256 `2ea358b866535fe79ad677d746ddabb8a5e665fac6f15bfc5ecd389514f6d1a1`，`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile `PiWork Prod Store`、`codesign --verify --deep --strict` 通过）；`altool --upload-app` 成功（Delivery UUID `8e215cc8-f532-47bb-bcc7-11763c4bc9a3`）；ASC API 回读 build 20 `VALID`、`usesNonExemptEncryption=false`、`minOsVersion 17.0`、`expired=false`；内部组 `pi work test` 含 build 20
- [ ] 提交审核（App Review 备注粘贴上方文案）
