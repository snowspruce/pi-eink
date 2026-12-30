# pi work — Security & Privacy Review（上架前审计，2026-12-27）

Scope：iOS App（`client/Apps` + `PiKit`）、`viewer/api.py` 的 App 路由、`extensions/eink-bridge.ts` 的 HTTP/动作面、APNs 推送（`viewer/push.py`）、Sparkle/macOS 更新链路、发布凭据与日志。威胁模型：不可信模型输出/工具参数、网络中间人、设备丢失/被盗、恶意深链接、伪造/重放推送；不含越狱设备、Apple/OS 0-day、用户自建服务器自身被入侵。

## 结论
未发现 Blocker。共 2 项已修复（1 Medium URL 传输策略、1 Low 本地化隐私文案），其余为已核实的安全控制或需在提交前人工完成的部署项（App Review 演示凭据、ASC 隐私标签/分级问卷）。

## 审计项与证据

| 项目 | 状态 | 证据 / 说明 |
|---|---|---|
| ATS 传输安全 | 通过 | `client/Apps/iOS/Info.plist`、`client/Apps/macOS/Info.plist`：仅 `NSAllowsLocalNetworking=true`，无 `NSAllowsArbitraryLoads`；公网服务器必须 HTTPS；`ITSAppUsesNonExemptEncryption=false`。边缘 nginx 终止 TLS 并带 HSTS（`eink-edge.conf`）。 |
| 服务器地址校验 | **已修复（Medium）** | 原 `AppModel.normalizeServerURL` 接受任意 `http://` 公网地址（ATS 运行时会拦但报错不直观，且属于纵深防御缺口）。新增 `PiKit/ServerURLPolicy`：HTTPS 任意主机；HTTP 仅允许 loopback/`.local`/单标签主机名/私网 IPv4/IPv6 link-local；`AppModel` 接入；`ServerURLPolicyTests` 覆盖公网/私网/异常 scheme。 |
| 凭证存储 | 通过 | 设备 token 存 Keychain（`kSecClassGenericPassword`，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）；主令牌仅配对时经 HTTPS 发送一次，不落盘；`devices.json` 0600 原子写，列表/推送响应不回显 token（G1 365 断言）。发布凭据（ASC API key、APNs `.p8`、notary profile、Sparkle EdDSA key）均在仓库外（`~/.appstoreconnect/private_keys` / 登录钥匙串），不入库。 |
| 只读与权限边界 | 通过 | 身份（token/cookie/PIN）与能力（device `caps`）分离；`/api/v1` 统一在 `viewer/api.py` 对写路由校验 `caps == "full"`，只读 403 `readonly`；App 端按 caps 隐藏/禁用写操作；`approval`/`pending.json` 按 pid+port 归属，bridge 拒绝非本进程块（409）。G1/G3 覆盖。 |
| 配对与认证 | 通过 | Bearer-only `/api/v1`；配对失败按 IP 限流（600s 内 5 次后 429，成功清零；凭证校验先于锁定判定）；`/pair` 仅 master token 可成功；旧 Web PIN 逻辑不进入 App API。 |
| E2EE 传输（中继不可信） | 已接入（阶段 2b） | 威胁模型：中继/隧道/VPS 不可信，密钥归用户。viewer 静态 X25519 密钥 `~/.pi/eink/daemon-keypair.json` 0600 原子写（缺 `cryptography` 时 `enabled:false`/503 fail-closed）；配对码 `piapp://pair#v=1&server=…&pub=…&token=…` 公钥与**一次性配对令牌**（60 分钟 TTL、单次消费、仅存 sha256 于 `pair-tokens.json` 0600；master token 不再进入配对码）只在 URL fragment（不随 HTTP 发送），App 用 `ServerURLPolicy` 校验服务器。公钥带外 pin：只来自配对码（手动 URL+主令牌配对入口已移除）；pin 存 Keychain（`e2ee-pinned-key`，文件 fallback 0600），退出配对清除。已配对状态强制 `APIClient(..., e2ee: E2EEConfiguration(pinString:))`，除 `health`/`e2ee/info` 外所有业务请求只走 `POST /api/v1/e2ee/rpc`（Noise NK 握手 + ChaCha20-Poly1305 信封）；握手失败/公钥不匹配（`pin_mismatch`）/服务器未启用直接报错，无明文回退；旧配对缺 pin 标记需重新配对（`needsRepairForE2EE`）不回落明文。服务端默认严格 E2EE：明文 `/api/v1`（含 `/pair`）返回 426 e2ee_required；仅显式 `EINK_E2EE_LEGACY_PLAINTEXT=1` 时保留旧端/测试兼容窗口。协议/传输/配对码由 PiKit `E2EETests`/`NoiseNKTests`/`PairingCodeTests`/`DeepLinkTests` 覆盖；App 强制路径经双端无签名构建与 G8（仅设计系统）验证，App 无单测 target。 |
| 推送隐私 | 通过 | APNs provider JWT 用本地 `.p8` 通过 `openssl` 自签，token 经 stdin 传入不出现在 argv；`push.log` 只记 token sha256 前 8 位指纹，不记 token 正文；410/BadDeviceToken 清 token；测试覆盖日志无完整 token（viewer/test_push.py、G1）。不自动审批/回答（safety-gate 90s 超时拒绝）。 |
| 深链接与外部链接 | 通过 | `DeepLink.parse` 只接受 `piapp://session/<id>`（`SessionID.validated` 校验字符集/长度）与 `piapp://pair#...`（经 `PairingCode.parse`：仅 fragment、`ServerURLPolicy` 校验 server、32 字节公钥）；其它 URL 忽略；Markdown 外链只经系统浏览器打开（`OpenURLAction`，无内嵌 WebView/JS 执行），且仅 http/https 交给系统。 |
| 输入/输出注入面 | 通过 | 客户端无 WebView；Markdown 渲染为原生 Text/AttributedString；会话内容来自用户自己的 pi 会话文件；模型生成命令安全由 `pi-safety-gate`（pending/answer 握手）负责，App 只是审批代理，不能绕过。 |
| 文件/路径限制 | 通过 | viewer `/api/v1/files|file` 限定 `project_roots` 内且 `is_main_workdir`，拒绝 `..`/符号链接逃逸；bridge `/act/new|resume` 校验项目根与会话目录；上传图片 base64/mime/大小校验（413/400）。 |
| 日志与诊断 | 通过 | viewer/server/push 日志脱敏（token 仅指纹）；App 的 `print` 仅错误类型/状态码/本地化描述，不含 token；DEBUG 探针仅在 `#if DEBUG` 且需 `PI_E2E_*` 开关。 |
| 依赖供应链 | 通过 | iOS App 零第三方依赖（仅本地 `PiKit`）；macOS 仅 `Sparkle 2.11.1`（SPM 精确版本，EdDSA 公钥固定 `yKDDz8ETQoP8Fk705HOi0mgkmbW42aiM3yol0u3zVng=`，更新源 HTTPS+签名）；无分析/广告/崩溃 SDK。 |
| 权限文案与隐私清单 | **已修复（Low）+ 新增** | 原 `zh-Hans/InfoPlist.strings` 显示名仍为「派活」且相机/相册用途未本地化；已统一显示名 `pi work`，补齐 zh-Hans/en 的相机/相册/本地网络用途文案；`project.yml` 增加 `NSLocalNetworkUsageDescription`；新增 `PrivacyInfo.xcprivacy`（Tracking=false、无收集数据类型、Required Reason API 仅 UserDefaults `CA92.1`），iOS/macOS 两个 target 均打包（构建产物已核实）。 |
| 隐私政策/支持页 | 通过（已上线） | `https://eink.blueberry.cafe/privacy.html`、`/support.html` 静态页（不依赖隧道），与「Data Not Collected」一致；nginx 加入了精确 location 白名单（`privacy|support.html`）。 |
| ASC 元数据 | 已写入可写项 | appInfoLocalizations（zh-Hans/en-US subtitle+privacyPolicyUrl）、appStoreVersionLocalizations（description/keywords/marketingUrl/promotionalText/supportUrl）已通过 ASC API 写入并回读；`whatsNew` 被 ASC 以首版状态拒绝（留待网页/后续版本）。 |

## 修复摘要
1. **Medium — 公网明文 HTTP 地址可在配对阶段通过**：`ServerURLPolicy` 限制 HTTP 仅限本地/私网主机；新增 4 组 PiKit 单测（PiKit 131 tests 全过）；`AppModel` 接入。
2. **Low — 权限用途文案与显示名本地化不一致**：补齐 `en.lproj/InfoPlist.strings`、更新 `zh-Hans.lproj/InfoPlist.strings`、Info.plist 增加 `NSLocalNetworkUsageDescription`；构建产物核实两 target 均含 `PrivacyInfo.xcprivacy` 与 `en/zh-Hans.lproj`。

## 需人工/提交前完成（不得声称机器证明）
- App Review 演示凭据：需要一台公网可达、仅含 demo/fixture 会话的演示 viewer 与只读主令牌（**不要用当前生产 viewer token**）；填入 `docs/APP_STORE_METADATA.md` 的评审备注。
- ASC 网页项：主要/次要分类、年龄分级问卷、App 隐私标签（Data Not Collected）、截图上传（A4 生成）、App Store 版本号与待提交 build 对齐、提交审核。
- App Store Server 隐私标签与 `PrivacyInfo.xcprivacy` 保持同一口径（无开发者收集；若未来加分析/崩溃 SDK 必须更新两处）。
- 生产 viewer 以 `EINK_NO_PIN=1` 运行（Bearer/cookie token 保护；无 PIN unlock），属既定部署；公网入口只暴露 viewer/auth/静态页。
- 出口合规（E2EE）：App 使用标准加密（Noise NK / X25519 / ChaCha20-Poly1305），当前 `ITSAppUsesNonExemptEncryption=false` 走标准加密豁免；提交 App Review 前需人工确认出口合规问卷口径（若未来改用非标准/自定义加密实现须重新评估，不得声称已机器证明）。
