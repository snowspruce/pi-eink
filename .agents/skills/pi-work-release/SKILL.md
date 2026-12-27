---
name: pi-work-release
description: >-
  pi work（iOS TestFlight/App Store + macOS 公证 DMG/Sparkle）发版与上架操作手册：
  版本号、archive/export/altool、ASC API 复核、TestFlight 内部组、headless 公证、
  appcast 上传核对、隐私/支持页、App Store 元数据与截图。Use when 发版、更新版本号、
  上传 TestFlight/App Store、发布 macOS DMG/appcast、准备上架素材或处理 ASC 状态。
---

# pi work 发版与上架手册

> 事实源：`docs/APP_STORE_METADATA.md`（当前 ASC 状态/剩余清单）、`docs/NATIVE_GATES.md`（每次发版记录与踩坑）、`scripts/mac_release.sh` 头注释。
> 先确认工作区状态与自己的改动，不要误提交并行会话的文件；命令里的 `<...>` 是占位符，凭据内容永不写入仓库/日志。

## 0. 发版前门禁

```sh
# 只改 ≤3 文件且无跨模块契约时可跳过，但发布前至少：
PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates   # 单份全绿日志：CI LOCAL OK + ALL GATES GREEN
```

- 必须拿到 `CI LOCAL OK` 与日志 `/tmp/pi-ci-local/<stamp>/`、`/tmp/pi-native-gate-logs/<stamp>/`（G1/G2/G3/G4/G6/G7/G8 数字记入 `docs/NATIVE_GATES.md`）。
- 端口 8137/8138 被占或另一会话在跑 UI 测试：换 `PI_GATE_SIM='iPhone 17'`，不要并行跑 G3/截图；G7 需要**屏幕解锁**（`CGSSessionScreenIsLocked` 时 focused-scene 会失败）。
- 记录版本/改动到 `CHANGELOG.md` 与 `docs/NATIVE_GATES.md`，`git commit` + `git push`，再同步 `pi-config/manifest.json` 的 `repos.pi-eink.commit`（完整 40 位 SHA；短 SHA 会让 doctor 告警不匹配）并跑 `pi-config/scripts/doctor.sh`。

## 1. iOS：TestFlight / App Store 上传

版本号必须同步两处（iOS Info.plist 的版本字段目前是字面量，不是变量；只改 `settings.base` 会让 IPA 仍是旧版本）：

- `client/project.yml` 顶层 `settings.base`：`MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`
- `PiApp-iOS` target 的 `info.properties`：`CFBundleShortVersionString`、`CFBundleVersion`

改完必须重新生成工程并核对生成的 Info.plist：

```sh
# 1) 改好上述四处后
cd client && xcodegen generate && cd ..
plutil -p client/Apps/iOS/Info.plist | grep -E 'CFBundleShortVersionString|CFBundleVersion'
# 2) Release archive（Manual + Store profile）
STAMP=$(date +%Y%m%d)
OUT="build/pi-ios-$STAMP"
xcodebuild -project client/PiApp.xcodeproj -scheme PiApp-iOS -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/PiApp.xcarchive" \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=MT6W7TB9G7 \
  CODE_SIGN_IDENTITY="Apple Distribution" \
  PROVISIONING_PROFILE_SPECIFIER="PiWork Prod Store" archive
# 3) ExportOptions.plist（与 archive 同目录）
cat > "$OUT/ExportOptions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>MT6W7TB9G7</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>destination</key><string>export</string>
  <key>provisioningProfiles</key><dict><key>com.wangke.pi.app</key><string>PiWork Prod Store</string></dict>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$OUT/PiApp.xcarchive" \
  -exportPath "$OUT/export" -exportOptionsPlist "$OUT/ExportOptions.plist"
```

导出后校验 IPA（版本、bundle、profile、entitlements）：

```sh
IPA="$OUT/export/Pi.ipa"
unzip -p "$IPA" Payload/PiApp.app/Info.plist | plutil -p - | grep -E 'CFBundleShortVersionString|CFBundleVersion|CFBundleIdentifier'
rm -rf /tmp/ipa-check && mkdir /tmp/ipa-check && unzip -q "$IPA" -d /tmp/ipa-check
codesign -d --entitlements :- /tmp/ipa-check/Payload/PiApp.app 2>/dev/null | plutil -p - | grep -E 'aps-environment|get-task-allow|beta-reports-active|application-identifier'
unzip -p "$IPA" Payload/PiApp.app/embedded.mobileprovision > /tmp/ipa-profile.mobileprovision
security cms -D -i /tmp/ipa-profile.mobileprovision | plutil -p - | grep -E 'Name|application-identifier|beta-reports-active|aps-environment'
```

期望：`aps-environment=production`、`beta-reports-active=true`、`get-task-allow=false`、profile 名 `PiWork Prod Store`。然后上传（ASC API Key ID `3DWJDWULSK`，Issuer 用本机环境变量 `$ASC_ISSUER`，无需写进仓库）：

```sh
xcrun altool --upload-app -f "$IPA" -t ios --apiKey 3DWJDWULSK --apiIssuer "$ASC_ISSUER"
```

**必须 ASC API 回读复核**（`altool` 的 `UPLOAD SUCCEEDED` 不是结论）：用 JWT（`/tmp/asc.jwt` 或现生成）查询

```sh
curl -sS -H "Authorization: Bearer $JWT" \
  'https://api.appstoreconnect.apple.com/v1/builds?filter[app]=6852346010&limit=5&sort=-uploadedDate' \
  | jq -r '.data[] | [.attributes.version, .attributes.processingState, .attributes.usesNonExemptEncryption, .id] | @tsv'
```

等 `processingState` 从 `PROCESSING` 变 `VALID`、`usesNonExemptEncryption=false`；内部组 `pi work test`（`hasAccessToAllBuilds=true`）应自动含新 build。

TestFlight 踩坑速查：
- 内部测试员组成员关系 **ASC API 加不了**（`409 Tester(s) cannot be assigned`），只能网页 TestFlight → 内部测试 → 组 → 测试员。
- 测试信息为空会挡住邀请：先补齐 `betaAppLocalizations`（zh-Hans/en-US description+feedbackEmail）；`POST /v1/betaTesterInvitations` 需同时给 `betaTester` 和 `app` 两个 relationship。
- 真机最终常用 TestFlight 右上 ＋ → **兑换邀请码**；Debug 开发签名包与 TestFlight 包同 Bundle ID 会提示替换（配对 token 通常留在 Keychain）。
- 安装 TestFlight 包后允许通知 → 服务端 `devices.json` token 应从 sandbox 换为 production（`pushEnabled: true`）；生产 APNs 用 `EINK_APNS_ENV=production`（改 plist env 必须 bootout/bootstrap，见 `pi-work-ios-dev` 技能）。

## 2. macOS：公证 DMG + Sparkle appcast

```sh
# 先验证签名/工具/Info.plist/Sparkle.framework（不会签名/上传）：
scripts/mac_release.sh
# 正式发布（锁屏/无人值守用 headless 公证）：
PI_NOTARY_KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8" \
PI_NOTARY_KEY_ID=3DWJDWULSK PI_NOTARY_ISSUER="$ASC_ISSUER" \
scripts/mac_release.sh --release --upload --version X.Y.Z
```

- Build 号默认 `X*10000 + Y*100 + Z`（如 `0.1.1 → 101`）；`PI_BUILD_NUMBER` 可覆盖，必须单调递增。
- 期望输出 `RELEASE OK: X.Y.Z (build)`、`notarytool Accepted`、`stapler`/`spctl accepted / Notarized Developer ID`，产物 `build/mac-release/PiApp-X.Y.Z.dmg` + `updates/appcast.xml` 上传 VPS `/var/www/pi-work`。
- 上线核对（不要只看脚本退出码）：
  ```sh
  curl -fsS https://eink.blueberry.cafe/appcast.xml | grep -E '<title>|sparkle:version|PiApp-'
  curl -fsSI https://eink.blueberry.cafe/downloads/PiApp-X.Y.Z.dmg | head -1   # 200
  ```
- 钥匙串 `pi-eink-notary` profile 在锁屏会话不可读；headless 环境变量优先。Sparkle EdDSA 私钥在 login keychain（service `https://sparkle-project.org` account `ed25519`），不要导出到仓库。

## 3. App Store 上架素材与元数据

- **元数据**：`docs/appstore/metadata.json`（zh-Hans/en-US）是唯一文案源，长度校验后经 ASC API/网页写入 `appInfoLocalizations`（subtitle/privacyPolicyUrl）与 `appStoreVersionLocalizations`（description/keywords/marketingUrl/promotionalText/supportUrl），每次写入后回读。`whatsNew` 在首个版本可能被 ASC `409 STATE_ERROR: Attribute 'whatsNew' cannot be edited at this time` 拒绝，保留在 json 后续网页填。当前剩余人工项见 `docs/APP_STORE_METADATA.md` 的「提交前剩余清单」。
- **版本对齐**：ASC App Store 版本（当前 `1.0`）必须与待提交 build 的版本一致（`MARKETING_VERSION` 与 iOS `info.properties` 两处同步；建议发 `0.1.2` build 3 并新建/修改 versionString）。
- **隐私政策/支持页**：源 `docs/PRIVACY_POLICY.md`、`docs/SUPPORT.md` → 静态 `docs/appstore/{privacy,support}.html`；部署 `scp -P 2222 docs/appstore/{privacy,support}.html ubuntu@43.155.140.105:/var/www/pi-work/`；VPS nginx `/etc/nginx/sites-available/eink-edge.conf` 已有精确 `location ~ ^/(privacy|support)\.html$`；核对 `curl -fsSI https://eink.blueberry.cafe/privacy.html`、`/support.html` 均 200（改 nginx 前备份 `.bak-<ts>` 并 `nginx -t`）。
- **截图**：要求 8137/8138 空闲且模拟器已装 runtime（iPhone 17 Pro Max 6.9"、iPad Pro 13-inch (M5)）：
  ```sh
  scripts/appstore_screenshots.sh   # 输出 build/appstore/screenshots/{iphone69,ipad13}/{zh,en}/0X-*.png
  # 可覆盖：PI_APPSTORE_DD / PI_APPSTORE_IPHONE / PI_APPSTORE_IPAD / PI_APPSTORE_OUT
  ```
  核对尺寸 1320×2868（iPhone）与 2064×2752（iPad），视觉检查后由人工上传 ASC（脚本可重复运行；Session/Settings 用短对话+审批卡 fixture，Execution 用完整 fixture）。`scripts/native_fixture.py` 的 `replaceRows` 仅截图用，勿改默认行为。
- **提交前人工项**：App Review 演示服务器（公网、仅 fixture/demo 会话、只读主令牌，勿用生产 token）填 `{{DEMO_SERVER_URL}}`/`{{DEMO_TOKEN}}`；ASC 网页分类（Developer Tools / Productivity）、年龄分级（建议 4+，Messaging and Chat=Yes，Unrestricted Web Access=No）、App 隐私标签 Data Not Collected、截图上传、价格 Free/无 IAP；最后提交审核。

## 4. 隐私/安全检查清单（改客户端必确认）

- `client/Apps/Shared/PrivacyInfo.xcprivacy`：Tracking=false、空 CollectedDataTypes、Required Reason API 仅 UserDefaults `CA92.1`；随 `project.yml` 的 `sources: Apps/Shared` 打进 iOS/macOS 两 target（xcodegen 自动识别 `.xcprivacy`）；G0 `g0_privacy_manifest`/`g0_privacy_bundles`。
- `en.lproj`/`zh-Hans.lproj` `InfoPlist.strings` 含显示名与相机/相册/本地网络用途；新增权限 API 要同步 `project.yml` 的 `Info.plist properties` + 两份 strings。
- 公网明文 HTTP 会被 `ServerURLPolicy` 拒绝（仅 HTTPS 或 loopback/`.local`/单标签/link-local含 169.254/16/私网 IPv4/fe80 允许）；ATS 仅 `NSAllowsLocalNetworking`；token 在 Keychain、日志只打指纹；macOS 第三方依赖只有 Sparkle 2.11.1 固定公钥。
