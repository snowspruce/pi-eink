# pi-eink

[English](README.md) · **简体中文**

![手握 Kindle，显示 pi-eink 页面](docs/hero.jpg)

把 Kindle，或者任何勉强能渲染 HTML 的浏览器，当作正在运行的 [pi](https://pi.dev) 会话的第二块屏。
页面显示实时对话，五个白名单按钮把动作送回 agent。

![真实 511×573 电子墨水屏上的页面](docs/kindle-page.png)

状态行里是花费与上下文占用，下面是对话，再往下是 停下 / 继续 / 审查 / 执行 / 状态 和一个输入框。
阅读不需要 JavaScript；轮询就地替换消息列表，屏幕不会整页闪烁。agent 干活时 1.2 秒轮询一次，
空闲时 3 秒。

![英文界面下的设备主页](docs/kindle-home-en.png)

界面文字是中英双语的：页脚的 `EN` 切换，默认中文；对话内容永远不翻译。主页是设备拿起就能用的
那一屏——列出全部项目，`live` 标出已经在跑 pi 的，点一行就进那个会话，没在跑就在 Mac 上开一个
新终端窗口。

agent 干活时你发的话不会掉进 pi 那个看不见的队列：它排在盒子自己的队列里，页脚多出
`排队中（3）` 链接，`/queue` 里列出每一条，可以 上移 / 下移 / 改 / 删（见[排队](#排队)）。

定位：个人自用，一个 viewer、几个会话、自己掌控的网络。它不是多用户服务，也不是沙箱：这个页面
能驱动一个带 shell 的 agent。

本文件与英文版 [README.md](README.md) 同步维护，两者不一致时以英文版为准。

---

## 安装

前置条件：

- pi 已装好可用（`pi --version`）
- Python 3，只用标准库（不需要 `pip install`，在 3.14 上测过）
- macOS（launchd）或 Linux（systemd）承载 viewer 服务。同一局域网里任何常开的机器都行，不必是跑
  pi 的那台
- 一台带浏览器的设备：页面是纯 HTML 加一小段内联样式
- 可选，[pi-safety-gate](https://github.com/snowspruce/pi-safety-gate) 扩展。它是独立仓库，装在
  同一个 pi 进程里，把危险命令停在 `~/.pi/eink/pending.json`，那是 允许/拒绝 块的唯一来源。不装
  也能用：危险命令只在本机终端确认，页面永远不出现待确认块。不要装两份
  （`~/.pi/agent/extensions/` 和 `pi install` 各一份），否则同一条命令会问两次

  ```sh
  git clone https://github.com/snowspruce/pi-safety-gate.git ~/.local/share/pi-safety-gate
  ln -sfn ~/.local/share/pi-safety-gate/extensions/safety-gate ~/.pi/agent/extensions/safety-gate
  ```

在将要提供页面服务的那台机器上：

```sh
git clone https://github.com/snowspruce/pi-eink ~/pi-eink
~/pi-eink/install.sh
```

它建 `~/.pi/eink`（权限 700），生成新的 `token` 与 `pin`、默认的 `uas` 与 `allow_ips`，并按当前
网络写一份 `trust.json`。它用 `pi install` 注册扩展，并禁用一个会重复加载的松散副本。它装好并启动服务单元（macOS 上
launchd，Linux 上 `systemd --user`），路径填成绝对路径，检查 viewer 是否有响应，最后打印两个只
开一次的 URL：电脑上 `?k=<token>`，Kindle 上 `?k=<pin>`。重跑是安全的：已有的 `token`/`pin` 不会重新生成，已有的
`EINK_UA_STRICT` 设置会保留。

| 参数 | 含义 |
|---|---|
| `--port N` | viewer 端口，默认 `8000` |
| `--label NAME` | 服务 label，默认 `com.$(whoami).pi-eink` |
| `--no-service` | 除服务单元之外全部执行 |
| `--no-pi` | 跳过 `pi install` |
| `--ua-strict` / `--no-ua-strict` | 强制打开或关闭 loopback 的 UA 门禁 |
| `--uninstall` | 停掉并删除单元、注销包，保留状态 |
| `--keep-pi` | 配合 `--uninstall`，保留 pi 包注册 |

然后在 pi 里 `/reload` 让 bridge 扩展加载，刷新 Kindle 页面。

### 验证

三项检查，按顺序做，各自证明一层：

```sh
pi list                                              # 包已注册
cat ~/.pi/eink/bridges.json                          # 本会话在里面，带着自己的端口
grep 'listening on' ~/.pi/eink/server.log | tail -1   # 服务在跑；rev 应是你的 HEAD
```

在电脑上打开 `http://<host>:8000/?k=<token>`：对话应能渲染，按钮应可用。Kindle 用
`http://<host>:8000/?k=<pin>`，设备与宿主必须在同一局域网（iPhone 热点要开"最大兼容性"，
Voyage 只支持 2.4 GHz）。

页面能开但少一个按钮，说明那个会话没有在提供 bridge，`~/.pi/eink/bridge.log` 会说原因。输入框
不见了，说明网络还没解锁，输一次 pin 即可。这两种都不是鉴权失败。

不用 `install.sh` 的手动装法见 [DEVELOPMENT.md](DEVELOPMENT.md)。

### 卸载

```sh
./install.sh --uninstall            # 停掉并删除单元、注销包
./install.sh --uninstall --keep-pi  # 同上，但保留 pi 包注册
```

它读 `~/.pi/eink/install-meta` 里记的 label 与端口，所以自定义过 `--label` 也不用重复；它还会把
安装器移走的松散 `eink-bridge.ts` 放回去。状态保留，`rm -rf ~/.pi/eink` 会删掉 token 与历史配置。

---

## 工作原理

| 部件 | 形态 | 为什么不是别的 |
|---|---|---|
| `extensions/eink-bridge.ts` | pi 扩展，加载在每个 pi 进程里 | 发提示词要用进程内 API（`pi.sendUserMessage()`、`ctx.abort()`），外部进程做不到 |
| `viewer/server.py` | 独立进程（launchd / systemd） | 它只读会话 `.jsonl` 快照，所以 pi 重启后仍在，继续显示最后状态 |
| `~/.pi/eink/` | 运行状态与密钥，永不入库 | `token`、`pin`、`allow_ips`、`uas`、`bridge.json`、`bridges.json`、`pending.json`、`answer.json`、`view.json`、`queue.json`、日志 |

每个 pi 进程绑自己的 bridge 端口（基数 `8010`，按会话 id 的哈希偏移，撞了往后走），并把自己注册
进 `~/.pi/eink/bridges.json`。所以一个 viewer 服务所有运行中的会话，把每个按钮代理到该会话自己的
端口。

```
Kindle ──HTTP──▶ viewer :8000 ──proxy──▶ bridge :8010+N ──pi.sendUserMessage()──▶ agent
                      │                        │
                      └──── ~/.pi/eink/*.json ─┘
```

允许/拒绝 块不在这里实现。它是与 `safety-gate` 的一份握手，走 `~/.pi/eink/` 里的两个文件：

| 文件 | 写入方 | 读取方 |
|---|---|---|
| `pending.json` | safety-gate 把危险工具调用停在这里，**带它的 `pid`** | viewer（渲染块）、bridge（回答它） |
| `answer.json` | bridge 写入裁决，**带同一个 `pid`** | safety-gate（放行调用，或阻断它） |

两侧都校验归属，两个检查都必须保留。viewer 只显示 `pid` 与当前渲染会话相符的块
（`pending_owned_by()`），所以页面永远不会引用别的项目的命令行；bridge 拒绝回答 `pid` 不是自己的
块（HTTP 409，`eink-bridge.ts:394`），因为 `pending.json` 被所有 pi 进程共享。

### 设备端：不用原厂浏览器

Kindle 那台（CracKDroid / Android 4.4.2）自带的 AOSP Browser 有两个和本项目冲突的行为：
折叠工具栏后会留一条 42 CSS px 的**黑带**，而且全屏窗口不会为软键盘重排（**输入框被盖住**）。
两个都是那个 App 自己的 UI，所以显示端换成 `device/kiosk` 里 120 行的 WebView 壳：

```sh
ANDROID_SDK=… JAVA_HOME=… device/kiosk/build.sh   # 12 KB 的 APK
adb install -r device/kiosk/out/kiosk.apk
eink-kiosk                                        # 走公网入口
eink-kiosk --lan                                  # 同一个 Wi-Fi 时走 LAN 直连
```

默认是公网入口，设备上也一样：只有 `⋮` → `局域网直连` 才会去搜局域网。记住的 LAN 地址只在它
还能答 `/whois` 时用，答不上就自动回公网——换网络不会变成打不开。

代价是顶部 44px 系统状态栏（全屏能省掉它，但键盘就会盖住输入框——Android 的固定行为）。
### 设备的主屏是 `/home`

logo + 项目列表：在跑的点开直接进会话，没跑的点开在那 个目录开新窗口。它是独立的最小文档
（无轮询、无状态行），因为挂在会话页那套壳里渲染时，轮询的"滚动到底"会把列表打开成滚到中间。

细节与实测数字见 `device/kiosk/README.md`。

### 继续一个已经退出的会话

电脑那头 pi 退出了，这个会话在 Kindle 上变成只读（底部"bridge 未激活"）。页面上有
`在新窗口继续`：viewer 把会话文件交给**任意一个还活着的** bridge，由它执行
`pi --session <文件>`，在会话头记录的那个目录里开一个新窗口，接着同一段对话 —— 不是开一个新的。
会话 id 不变，所以页面等它注册后就跳回去，输入框、按钮全都回来。

前提是这台机器上还有别的 pi 在跑（哪怕在别的项目里）：开窗口这件事只能由某个 pi 的扩展来做。
一个都没有时页面会说"先在电脑上开一个 pi"，不会给一个按不动的按钮。

`pi --session` 只认 `~/.pi/agent/sessions/` 下的文件（realpath 之后比对），拿别的路径一律 400。

### 开新会话

`＋新会话` 打开 `/new`，问的是**哪个目录**：`EINK_PROJECT_ROOTS`（默认 `~/Documents/Program`）
下面的一级子目录，加上已经在跑 pi 的目录，最近动过的排前面。点一个就会**开一个新的终端窗口**
（iTerm2），在那 个目录里起一个新的 `pi`，页面跟着跳过去。

必须是新进程：`ctx.newSession()` 会结束你正在读的这个会话，`switchSession` 则会把当前进程搬到
别的目录。pi 是全屏 TUI、没有 `--cwd`，所以做法就是往新窗口里敲 `cd <目录> && pi`。两个后果：
你正在读的会话不受影响（连跑着的时候都能开），窗口开在你的桌面上——所以第一次要给 iTerm 一次
自动化授权。

`EINK_TERMINAL` 换终端应用（默认 `iTerm`）；bridge 只接受根目录内的路径，免得写错的路径把 pi
停在 `/`。
### 排队

pi 自己的队列拿不到：扩展 API 只给了 `ExtensionContext.hasPendingMessages(): boolean`。背后那两个
数组与 `clearQueue()` 在 `AgentSession` 上，只绑给 RPC/JSON 客户端，`queue_update` 事件也只发给他们。
所以盒子自己持有一份队列（`~/.pi/eink/queue.json`，每个会话一条），pi 那个队列保持空：

- 页面在 agent 忙时发的一切（自由文本，以及 继续 / 审查 / 执行）都进这份队列，而不是交给 pi 当
  follow-up；
- 页脚一直有 `排队中（N）`（之前空队列且空闲时会自己藏起来——而那时正是读者想点进去看的时候），
  `/queue` 列出每条消息，带上移 / 下移 / 改 / 删，还有 加一条 与 清空。
  每行只给能作用于它的按钮：第一条没有 上移，最后一条没有 下移；
- 每轮运行结束时（`agent_settled`）投递一条，所以这是“跑完这轮再跑那条”的计划，不是运行中的打断；
  排队的 `/skill:` 或 prompt 模板会像直发一样展开；如果一个 hook 把消息吃了、根本没起运行，
  400ms 后投下一条，而不是把队列卡死（判断依据是 `agent_start` 事件，不是计时猜测）；
- 停下 会连同中止一起清空队列（TUI 里 Escape 就是这样），并说明丢了几条；
- 这个页面是快照，不是实时列表：它和“加一条”输入框在同一页，自动刷新会冲掉正在输入的东西。
  `刷新` 重读一次，每个按钮都会重渲染；
- 投递**需要上弦**：在这个进程里排过东西、或刚 `/reload`（人还在流程中）才算上弦；跟着“恢复会话”
  读回来的队列只列出来、不上弦——崩溃前排的三条不该一周后自己跑起来。`开始投递` 是唯一的出口。
  一周没人回来的队列条目会被清掉；
- 这个文件扛得住 `/reload` 与 pi 重启；viewer 重启无所谓，因为 viewer 本身不存队列。写法和
  `bridges.json` 一样是读-改-写，两个 pi 进程同一瞬间写可能丢一次。

诚实的边界：**在电脑终端里**运行中打的话在 pi 的队列里，本页面和原生 App 都列不出、改不了、也排不了序；
pi 报告自己有排队消息时（`session.pending == true`），原生 App 队列页会显示提示（`session.queued` 只代表 pi-eink bridge 队列）。
两套队列相互独立：pi 原生队列在当前任务结束后先执行，pi-eink 队列在每轮 `agent_settled` 后逐条投递。

---

## 配置

viewer 的变量写进服务单元。bridge 的变量必须在启动 `pi` 的那个环境里：bridge 是进程内扩展，看不到
单元的环境。

| 变量 | 进程 | 默认 | 含义 |
|---|---|---|---|
| `EINK_PORT` | 两者 | `8000` | viewer 端口；bridge 也用它重定向自己的 `/` |
| `EINK_BIND` | viewer | `0.0.0.0` | viewer 监听网卡；同时有 VPN 或 docker 网卡的机器要钉到局域网地址 |
| `EINK_BRIDGE_BIND` | bridge | `127.0.0.1` | bridge 监听网卡（默认仅本机回环；不受 `EINK_BIND` 影响） |
| `EINK_BRIDGE_PORT` | 两者 | 空 | 首选一个 bridge 端口，不用按会话哈希（被占用时仍向后找） |
| `EINK_ALLOW_IPS` | 两者 | 空 | `allow_ips` 缺失时的对端兜底白名单（逗号分隔，IP 或 CIDR） |
| `EINK_ALLOW_UA` | 两者 | `Kindle Build/` | User-Agent 兜底白名单 |
| `EINK_UA_STRICT` | viewer | 关 | `1` 时对 loopback 也执行 UA 检查 |
| `EINK_VIEWER_IPS` | bridge | 空 | viewer 跑在另一台机器时，允许它代理自由文本与审批的主机列表；空 = 仅 loopback |
| `EINK_ALLOW_SAME_SUBNET` | 两者 | 开 | 宿主自己 /24 内的对端放行；`0` 关掉，只认 `allow_ips` |
| `EINK_LOG_UA` | viewer | 关 | `1` 时把每个（对端，User-Agent）组合记一次到 `server.log`；`ua_seen.log` 只记被门禁拒绝的 UA |
| `PI_SESSION_FILE` | viewer | 空 | 最后兜底，只在没有活 bridge、也没有 `bridge.json` 指认会话时用 |
| `EINK_TRUST_HOURS` | viewer | `0` | `N` 表示网络确认在 N 小时后过期，`0` = 直到网络变化 |
| `EINK_TERMINAL` | bridge | `iTerm` | 开新窗口用哪个 macOS 应用（`iTerm`、`Terminal`…） |
| `EINK_PROJECT_ROOTS` | 两者 | `~/Documents/Program` | `＋新会话` 允许开在哪：列出的就是这些根目录的一级子目录（冒号分隔多个）；已经在跑 pi 的目录总是允许 |
| `EINK_LANG` | viewer | `zh` | 默认界面语言；`en` 让页面说英文，设备仍可在页脚或 `/lang?l=` 覆盖 |

`~/.pi/eink/` 下的状态文件，全部被 git 忽略：

| 文件 | 写入方 | 作用 |
|---|---|---|
| `token`、`pin`、`masked_secrets` | 你 | 凭据；作废的 token 会被掩码，不会漏进页面输出 |
| `allow_ips`、`uas` | 你 | 对端与浏览器白名单 |
| `trust.json` | viewer | 哪些网络可以打字（`confirmed` 宿主子网、`peers` 对端子网、`readonly` 全局开关）；用 pin 解锁网络时写入 |
| `fails.json` | viewer | 失败计数，所以重启或 `kickstart -k` 不会清掉锁定 |
| `install-meta` | `install.sh` | 已装单元的 label、端口、系统，`--uninstall` 读回 |
| `actions.log` | viewer | 每个动作一行：时间、对端 IP、权限、动作、结果 |
| `bridge.json` | bridge | 最近一次心跳，"有没有活着的 bridge" |
| `view.json` | viewer | 页面最后渲染的会话；没有自己 id 的新页面（书签、重启后第一次打开）落到它上面，之后每个页面都钉住自己解析出的会话 |
| `bridges.json` | bridge | 会话 id → `{port, pid, cwd, sessionFile, updatedAt}`，60 秒心跳，超过 10 分钟的条目不认 |
| `queue.json` | bridge | 会话 id → 该会话忙时盒子排下的消息；扛得住 `/reload`，队列空了就删掉这个键 |
| `pending.json`、`answer.json` | safety-gate 与 bridge | 停住等确认的危险命令，以及页面的裁决 |
| `bridge.log` | bridge | 某个会话为什么不提供页面，例如端口被占 |
| `diag.log`、`ua_seen.log` | viewer | 页面 beacon 与被拒的 UA；都在 256 KB 时轮转到 `.1` |
| `server.log` | 服务单元 | stdout 与 stderr，代码不轮转它，涨了就 `: > ~/.pi/eink/server.log` |

### 端点

viewer 在 `:8000`：`/` 页面骨架（首次访问没有 `?s=` 时会被重定向一次到 `/?s=<id>`，轮询因此停在你
打开的那个会话上）、`/data` JSON 片段、`/static` 无 JS 兜底（没有 JS 的浏览器表单 POST 落到这里）、
`/sessions` 选择器（顶部一个 `＋新会话` 入口，进去是 `/new` 选项目）、`/queue` 与 `/queue/edit`（排队，
见上）、`/theme?d=0|1` 昼夜 cookie、`/lang?l=zh|en`、`/diag`、`/glyphs`、`/favicon.png`、
`/done/<key>`（从 bridge 的确认页转来），以及代理到该会话 bridge 的 `POST /act/<action>`。三个动作
是 viewer 本地的：`/act/unlock` 输 pin 解锁当前网络，`/act/readonly` 退回只读，`/act/new` 在该会话
的 pi 进程里新建一个会话（建完直接跳到它，会话运行中则拒绝）。

bridge 在 `:8010`+ 或 `EINK_BRIDGE_PORT`：`GET /`、`/state`、`/queue`，以及
`POST /act/{stop,continue,review,execute,status,say,approve,deny,new,qadd,qedit,qdel,qmove,qclear,qrun}`。
非 loopback 对端只接受 `stop` 与 `status`；自由文本、审批、提示词、新建会话与队列必须走 viewer 的
代理。

### 界面语言

页面的外壳——六个按钮（五个走 bridge，一个是本机的只读开关）、提示、页脚、动作回执——有中英两套。对话本身永远不翻译。默认中文，英文按
设备选择开启，三种方式：点页脚的 `EN` / `中文` 链接，它种一个一年期的 `pielang` cookie；打开一次
`/lang?l=en`（同一件事，从书签进来更方便）；或在服务单元里设 `EINK_LANG=en`，把它变成所有设备的
默认。安装时不问。

```sh
EINK_LANG=en python3 ~/pi-eink/viewer/server.py    # 前台
# 或写进 launchd / systemd 单元：EnvironmentVariables -> EINK_LANG = en
```

按钮发给 agent 的提示词（`继续` / `对以上优化和修复做一个审查` / `根据建议执行`）故意保持中文。
它们是指令不是界面文字，措辞不与读者的语言绑定。

---

## 安全

两个问题分开答：你是谁，以及你在这里能做什么。

### 端到端加密（原生 App）

iOS / macOS App 不会把 `/api/v1` 内容明文交给服务器边缘。配对与所有 API 请求在 App 与你电脑上的 viewer 之间端到端加密（**Noise NK：X25519 + ChaCha20-Poly1305**，官方 Noise 测试向量校验）：

- **数据仍会经过中继 / VPS**（这是传输路径），但内容是密文。中继 / TLS 边缘只能看到元数据：IP、时间、大小、域名/SNI、统一路径 `/api/v1/e2ee/rpc` 与随机 session id；它不能解密、不能篡改（AEAD 校验失败）、不能冒充 viewer（公钥已在配对码里固定）。
- **配对信息不经过中继**：`pi-eink-pair` 在本机生成的 `piapp://pair#...` 把服务器地址、viewer 公钥与 **15 分钟一次性配对令牌**放在 URL fragment（不随 HTTP 发送）；令牌只在服务端存哈希、配对成功即消费，master token 不进入配对码。配对握手与 `/pair` 请求同样在加密通道内。
- **默认严格 E2EE**：明文 `/api/v1`（含 `/pair`）直接 `426 e2ee_required`，App 无明文回退；握手/会话/请求重放与帧乱序均被拒绝。
- **范围**：E2EE 覆盖原生 App 的 `/api/v1` 流量（消息、图片、会话、SSE、审批、队列）。浏览器 / 墨水屏页面经公网 VPS 访问时不在 E2EE 范围内——若把 TLS 边缘视为不可信，请只在可信局域网或 Tailscale 下使用该页面。

身份：

1. User-Agent 命中 `uas` 里的一条。可伪造，所以只是一道减速带
2. HttpOnly cookie `pieink`。`?k=<token>` 用 token 种它；`?k=<pin>` 用一个随机会话密钥种它，永远
   不是 token 本身，因为 token 同时能给 bridge 和 `install.sh` 认证，且改 pin 后仍然有效
3. cookie 存活 7 天，每次使用续期，所以塞在包里的 Kindle 会自己失效
4. 同一个 IP 错五次锁 10 分钟。锁定对 pin 与过期 cookie 同样生效，锁定期内只认完整 token，所以
   轮换过 token 一定能恢复。计数写在 `fails.json`，重启 viewer 不会清掉

权限分 `full` 与 `readonly`。对端地址分不清家和咖啡馆，两种情况都只是"这台笔记本所在的局域网"。
所以权限跟着**宿主**接入的网络走，每个网络用一次 pin 解锁。token 不解锁网络：cookie 的值就是
token，一旦接受它，嗅到 cookie 的人就能把陌生网络提升成 `full`。

| 情形 | 结果 |
|---|---|
| loopback，你在这台电脑上 | `full` |
| 已解锁的网络 | `full` |
| viewer 从未服务过的网络 | `readonly`，只能读，加 停下 与 状态 |
| 从未解锁的子网路由进来的对端 | `readonly` |
| 你点了 只读 | 除 loopback 外全部 `readonly`，直到输入 pin |

`readonly` 意味着没有自由文本、没有 继续/审查/执行、没有会话选择器（那个列表会暴露机器上每个
项目），`?s=` 被忽略，只能读默认会话；排队页仍然可读，但没有那些按钮（每个动作都只会 403）。
停掉失控的 agent 故意保留可用：那是唯一不需要密钥也安全的
动作。只读判定、pin 解锁与每个被代理的动作都写进 `actions.log`。

丢掉 `?s=` 不会让页面乱跳。viewer 把最后渲染的会话记在 `~/.pi/eink/view.json`，任何无法自己指认
会话的请求都按它重渲染，所以只读页面停在原地，而不是追着最后一个心跳跑。这个文件只由服务端写，
客户端不能用它去够网络没被展示过的会话。

只读仍然允许读**当前**对话。在你无法控制的网络上，这是真实暴露：把页面当成"假定旁边的人都能读"，
而不是"假定它是私密的"。

页面是纯 HTTP。在你无法控制的网络上，任何能抓包的人都能偷走 cookie，若那个网络已解锁就拿到
`full`，没解锁就拿到 `readonly`。Kindle 的浏览器太老，握手不了现代 TLS（TLS 1.2+ 配 AEAD 套件），
所以"加 TLS"基本等于"降级到 TLS 1.0/CBC"。咖啡馆场景优先用手机热点，那样暴露面就只剩你自己的
WPA2 网络。到达任何新网络时，不确定就先点 只读。

token 不要留在聊天记录与截图里，页面本身就是泄漏面。轮换只需写新的 `token` 或 `pin`，两者每次
请求都重新读取，不用重启。

---

## 排查

**点 `＋新会话` 或 排队 提示「bridge 是旧版」** viewer 已经换成新版，但那个 pi 进程还用着启动时加载的
扩展。在那个会话里 `/reload` 一次（或者用页面输入框发 `/reload`）；在那之前页面故意不显示排队链接，
而不是给一个只会回 "unknown action" 的入口。

**状态栏和页面之间有一条黑带** 那是浏览器，不是页面：quick-controls 隐藏地址栏时把工具栏容器
压成 0 高度，却没有把页面区上移，于是中间约 42 CSS px 露出窗口背景（黑），页面也少了同样的高度。
页面既看不到也画不到那里（`#wrap` 的内边距会随滚动走，文档顶部没有任何满宽黑块）。修法是**干净
重启**浏览器并保持 `enable_quick_controls=true`：设备上 `~/bin/eink-addr off` 就是这件事
（force-stop → 改 prefs → 重启）。用 `adb shell dumpsys activity top` 验证：`main_content`
必须从 `0,` 开始、`BrowserWebView` 必须是全高（这台设备是 `0,0-1072,1332`）；`main_content`
从 `0,89` 开始就是那个半应用状态。完整测量见 `DEVELOPMENT.md` §18。

**`/reload` 卡在 "Reloading keybindings, extensions, skills…"** pi 会 await `session_start`，
而 bridge 在那里绑端口。无上限的 `EADDRINUSE` 重试会把整个 reload 阻塞住，且任何地方都没有报错。
重试是有意设上限的，不要拆掉。

**页面是只读，输入框不见了** 那个网络还没解锁。在按钮下方的框里输一次 pin，`trust.json` 会同时
记住宿主子网与对端子网，分包间办公需要这个。点 只读 会故意退回只读；loopback 永远不受影响。

**从来不出现 允许/拒绝 块** 那个块由 `~/.pi/eink/pending.json` 喂，只有 `safety-gate` 会写它。
确认它在 `~/.pi/agent/extensions/safety-gate` 里被加载。装了门禁但没有危险调用待确认时，空块是
正确且静默的状态。`install.sh` 会打印它找到了什么。

**页面自己切到了别的对话** 那是个 bug，三层原因各修一次：没有 `?s=` 时页面每次轮询都重新
解析"最新的活会话"；会话 id 靠文件名尾部猜（写进已有文件的会话，文件名和 id 不一致），猜不中就被
当成"会话没了"再回退到最新；view.json 只有一份，任何设备都能改。现在：页面把自己解析出的 id 钉进
每次请求（轮询、按钮、页脚链接都是），首次访问一律 303 到 `/?s=<id>`，id 一律从会话文件的头行读
取，按钮按页面自己的 id 路由。

**某个对话没了，页面也这么说** URL 里的 `?s=` 解析不出来了：会话文件被删、被移走，或被 fork 成
新 id。页面退回当前会话，并说明它丢了哪个 id。

**页面能用但每个按钮都 403** bridge 没匹配上对端。它读的 `allow_ips` 和 viewer 是同一个文件，
先查文件，再看 `~/.pi/eink/bridge.log`。

**某个会话里一个按钮都没有，别的会话正常** 那个会话没有在提供 bridge。`bridge.log` 会说原因，
端口耗尽或绑定被拒。

**Kindle 页面批准了另一个 pi 会话在等的命令** 那就是 `pending.pid` 检查防的跨会话 bug。
`pending.json` 被所有 pi 进程共享，所以 bridge 必须拒绝别的 pid 停住的确认。这个检查永远不要删。

---

## 原生客户端（iOS / macOS）

`client/` 是用 SwiftUI Multiplatform 写的 iPhone/iPad 与 Mac 客户端，通过现有 viewer 的 Bearer 鉴权 JSON + SSE API 通信（契约见 `docs/NATIVE_API_V1.md`，方案与状态见 `docs/NATIVE_CLIENT_PLAN.md`）。Web 手机页与 Kindle 墨水屏端保持不变；反向隧道继续服务两端（VPS nginx 已为 `/api/` 增加 SSE 友好的缓冲/超时配置）。

- `client/PiKit`：无第三方依赖 Swift Package——模型/宽松解码、REST + SSE（游标/重连）、深链解析、Keychain/文件 token、`ServerConfigStore`、JSON 会话缓存、5s 档时长、图片迭代压缩、设备 API。测试：`cd client/PiKit && swift test`（135 tests；19 条跨进程集成测试需 `PIKIT_E2E_*` env 才执行）。
- `client/Apps/Shared`：共享 SwiftUI——配对登录、首页工作台（焦点/需要你/最近、会话重命名与固定）、项目/会话列表（搜索/分页/临时会话）、虚拟化 transcript + SSE 流式增量、Markdown/代码/工具/图片、运行态栏（5s ticker/点阵 busy）、approval/ask/queue/todos/bg/subagent/workflow 卡片、输入区（中文 IME/图片压缩/技能选择器与 chip/斜杠候选/历史 ↑）、设置（主题/中英/字号/thinking/项目根目录/设备管理/推送（无 APNs 凭据的服务器自动隐藏）/只读提示）、深链 `piapp://session/<sid>`、消息/代码/图片/会话链接分享、iOS `BGAppRefreshTask` 后台刷新与冷启动离线缓存。
- `client/project.yml`：XcodeGen 配置 `PiApp-iOS`（iOS 17+）与 `PiApp-macOS`（macOS 14+）；签名 team `MT6W7TB9G7`。
- 后端：`viewer/api.py`（`/api/v1/*`）+ `viewer/server.py` 分派；`viewer/test_api.py` 89 条（属于 510 条 viewer 套件）。

本地运行：

```bash
# 启动后端（重启 viewer 以加载 /api/v1；现有 Web/水墨屏不受影响）
# 编译并运行 iOS 模拟器
cd client && xcodegen generate
xcodebuild -project PiApp.xcodeproj -scheme PiApp-iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/pi-app-dd CODE_SIGNING_ALLOWED=NO build
```

App 配对：在电脑上运行 `pi-eink-pair`（远程配对加 `--server https://<服务器地址>`），把输出的 `piapp://pair#…` 粘贴到 App 配对页；配对码内含 15 分钟一次性令牌，配对握手与全部 `/api/v1` 流量（文本/图片/动作/SSE）都在 Noise NK 端到端加密通道内，公钥在配对时固定（详见[端到端加密](#端到端加密原生-app)）。App 将返回的设备 token 与 pin 存入 Keychain，列出项目/会话，通过 SSE 流式显示选中会话。设备 token 存 `~/.pi/eink/devices.json`，可在 Settings → 设备中查看/切换只读/撤销（或在文件里删除）。iOS 当前通过 TestFlight 内测分发（获取方式见 `docs/SUPPORT.md`），App Store 提交尚未完成。

已完成并有机器门禁（2026-12-28）：真机配对与 Keychain 免登录、项目/会话、首页工作台（焦点/需要你/最近、会话重命名与固定）、SSE transcript、输入/图片/斜杠/历史、队列编辑、ask/approval、APNs 推送（按服务端 `pushEnabled` 能力开关）、设备 caps 与只读 UI 门禁、深链 `piapp://session/<sid>`、消息/代码/图片/会话 ShareLink、后台刷新与离线缓存、macOS 菜单/MenuBarExtra/Settings 基础；macOS Sparkle 2 自动更新已接入（Info.plist `SUFeedURL`/`SUPublicEDKey` + app 菜单「检查更新…」，发版脚本 `scripts/mac_release.sh`：默认 Debug 校验，`--release` 归档/公证 DMG/生成 appcast，`--upload` 才上传 VPS；0.1.2/0.1.3 已实跑发版）。已发布：iOS 0.1.3 (4) TestFlight（内部组）、macOS 0.1.3 (103) 公证 DMG + appcast。门禁：viewer 510、PiKit 135（19 集成）、G1 365/365、G3 30 个 XCUITest、真机 G5a 24 tests（13 skipped）、G6 29/29、G8 113；详见 `docs/NATIVE_GATES.md`。

剩余工作分工（后端 / iOS UI 与 Web 对齐 / iOS 平台集成 / macOS / QA 发布）与并行波次/工期估算见 `docs/NATIVE_CLIENT_PLAN.md` §剩余工作分工与最优开发计划。

仍待完成：Live Activities/Widgets、Share Extension（从其他 App 分享进 pi）、macOS 通知与侧栏/多窗口/完整菜单快捷键/拖放、通知栏 APPROVE/DENY 真机点击、静默推送真机唤醒、无障碍全审、真机中文 IME/相册 HEIC/长会话压测/后台调度验证、Sparkle 旧版升级安装体验，以及 App Store 审核提交（0.1.3 已上 TestFlight，ASC 仍为 PREPARE_FOR_SUBMISSION）。运行中的 pi 会话需 `/reload` 或重启才能使用较新的 bridge 能力（ask/bg/图片/qedit）。

物理真机门禁：`scripts/native_device_gate.sh` 在已连接 iPhone 上通过 Mac 局域网跑同一套 XCUITest（需开发者模式 + 同一 Wi‑Fi；App 会处理 Local Network 权限弹窗；fixture 预置 approval/ask/bg 卡片）。

机器门禁：`scripts/native_gate.sh` 跑 G0（回归/静态/双端构建/plist 能力）、G1（真实 viewer + fake bridge 365 项契约）、G2（PiKit 跨进程 HTTP/SSE 集成）、G3（模拟器 XCUITest）、G4（生产反向隧道/TLS）、G6（真实 pi + 真实 `eink-bridge.ts`，不调用 LLM）；`scripts/gates/mutate_check.py` 证明各门禁在故障注入下会变红。

---

## 附注

开发、测试与手动安装：[DEVELOPMENT.md](DEVELOPMENT.md)（只有中文）。版本历史：
[CHANGELOG.md](CHANGELOG.md)，tag 从 `v1.0.0` 起跟它走。

MIT，见 [LICENSE](LICENSE)。
