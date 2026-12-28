# Work Ledger + Supervisor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让「业务线」成为可执行的下一步/阻塞台账，并用 `heiyunshan` 里的只读主管会话定期采集真实项目状态、生成有证据的进展简报和下一步建议；Home 只保留一个安静入口，不重演业务线卡片占据首页。

**Architecture:** 沿用现有 `viewer`（stdlib HTTP 服务 + session/bridge/workbench/APNs watcher）、`portfolio.json` 与 `/api/v1/portfolio`，将其扩展为 Ledger（`next/blocker/reviewedAt` + 服务端推导的 live/busy/waiting/lastActivity/attentionReasons）；新增 `viewer/supervisor.py` 的确定性采集器 + 后台调度器，定时向 `cwd=heiyunshan` 的 live 主管会话通过现有 bridge `/act/say` 发送固定 prompt，主管只写结构化报告文件，不自动改代码/发消息；App 只在二级页展示台账和简报，Home 最多一行入口/一条聚合待办。

**Tech Stack:** Python stdlib viewer + unittest/ruff，SwiftUI Multiplatform（iOS 17+/macOS 14+/Swift 5），PiKit，JSON/OpenAPI schema，XCUITest G3，G1/G8/CI。

---

## 0. 已定决策与非目标

- **唯一事实源**：`~/.pi/eink/portfolio.json` 继续保存 `lines[]`（`id/name/dirs` + 人工 `next/blocker/reviewedAt`）。`summary/stage/metrics` 保留解析兼容但不进入主 UI（旧文件不迁移、不报错）。
- **派生状态服务端算**：`derived: {liveCount, busyCount, waitingCount, lastActivityAt, status, attentionReasons}` 由 viewer 根据 live bridge/workbench/session 数据生成；客户端不重复计算。
- **主管只读**：只读快照/台账/会话/文件/git 状态，输出报告；不写业务代码、不 `say`、不自动 `fork`、不修改 `portfolio.json`。建议由用户在 App/台账中采纳或编辑 next/blocker。
- **主管会话**：`cwd = ~/Documents/Program/heiyunshan`，pi session 历史自然归属该项目；配置 `~/.pi/eink/supervisor.json` 指定 `sessionId`、`enabled`、`intervalSeconds`、`quietHours`、`projectCwd`。不自动创建新 pi 进程；会话不在线时状态为 `unavailable` 并保留上次报告。
- **Home 不变量**：不渲染任何完整业务线卡片（包括异常）；只保留底部一行 `home.portfolioEntry`（标题 `业务线`，副标题 `N 条 · M 待处理`，有未读简报加小圆点/`未读`）；若 `需要你` 中需要聚合，最多一条紧凑行 `home.workLedgerAttention`（`业务线待处理 · M`），点击进入已过滤的二级页。
- **不做（本期）**：不做外部网页抓取/商业情报、不自动执行建议、不做多用户权限、不做独立数据库、不做业务线手动 stage/metrics 仪表盘、不做后台任务通知。
- **写权限**：只允许 `caps=full` 设备调用编辑/手动触发/标记已读；readonly 403；任何状态写文件用 `tmp 带 os.getpid()` + `flush/fsync` + `os.replace` + `chmod 0600`（沿用仓库原子写约定）。

## 1. Day-0 验收矩阵（先写测试/门禁再编码）

| # | 目标 | 当前值 | 取数方式 | 判定规则 |
|---|---|---|---|---|
| A1 | Home 不出现业务线卡片 | 当前 `home.portfolio.<id>` 异常卡仍在焦点后 | G3 Home/Workbench 快照 + accessibility 查询 | 断言 `home.portfolio.demo-line`/`alpha-line` 在 Home 都不存在；`home.portfolioEntry` 存在；焦点 `home.focus` 在无需滚动时 isHittable；`home.portfolio`/`home.portfolio.attention` section 不存在 |
| A2 | Ledger 编辑闭环 | 只能手改 JSON、无 reviewedAt | API 单测 + G3 编辑 sheet | `POST /api/v1/portfolio/lines/ai-crm` 保存 next/blocker 后重新 GET 返回新值；`reviewedAt` 为服务端当前毫秒；重启 viewer 后仍在；400 超长/未知 id，403 readonly |
| A3 | 自动状态不手填 | 只有 projects/liveSessionCount/attentionCount | viewer 单测 + fixture/g1 | 构造 busy/waiting/idle/无会话 4 组状态，`derived.status` 分别为 `busy/waiting/idle/no_sessions`（优先级 waiting > busy > live > idle > no_sessions）；`lastActivityAt` 取最后 session updatedAt；`attentionReasons` 包含 blocker/waiting/no_next/stale_review |
| A4 | 复盘过滤/排序 | 无 | G3 + 单测 | filter=需处理 包含 blocker/waiting/no_next/stale_review 任一条；排序优先级 waiting > blocker > no_next > stale；默认展示需处理，空状态文案明确 |
| A5 | 主管采集器 | 无 | `viewer/test_supervisor.py` mock git/session/time | snapshot 覆盖 watchlist 项目、git dirty/ahead/behind/最近 commit、live/busy/waiting、todos、ledger next/blocker/reviewedAt；不包含 token/环境变量；单测 20 项目 <2s（mock 文件系统） |
| A6 | 调度与幂等 | 无 | 单测假 bridge/clock + 手动触发 | disabled/quietHours/busy 不发送；同一窗口最多一次；发送失败或报告 invalid 不推进 lastReportAt；保留上一份有效报告；手动 `POST /api/v1/supervisor/run` 返回 202（成功入队）/409 busy/503 bridge down |
| A7 | 报告契约与证据 | 无 | 报告 schema 校验单测 + 金标 eval | 拒绝缺少 schemaVersion/generatedAt/projects/evidence 的报告；每个 suggestion 至少 1 条 evidence，引用 id/path 必须出现在 snapshot；无证据建议触发 schema fail；保留 last valid |
| A8 | App 提示与已读 | 无 | G1 + G3 | `GET /supervisor/brief` 首次无报告 `state=never`；生成后 `unread=true`；打开简报页后 `POST /supervisor/read` 清未读；Home 入口副标题含未读数；`unavailable/invalid` 显示明确状态且不影响 Workbench/其他页面 |
| A9 | 质量基线 | 无 | `scripts/eval_supervisor.py` 金标 15 条 | schema 通过率 100%；证据引用有效率 100%；rubric（进展/阻塞/下一步各 0-2 分，≥1 为合格）合格率 ≥90%；禁止出现未在 snapshot 的项目/会话/commit（0 容忍） |
| A10 | 可回滚/无噪音 | 无 | 配置/测试 | `enabled=false` 或 `intervalSeconds=0` 时 watcher 不发送；编辑 API 仅改目标 line 且未知 key 保留；关闭 supervisor 后 Home/台账仍正常；默认不发 APNs（推送另期开关） |

**非目标断言**：不把任何业务线卡片重新放回 Home 顶部；不自动发消息/改代码；不把主管会话变成第二个手工 dashboard。

**关键不变量（写成断言）**
- `INV1`: Home 的 `List` 中 business line 行数量必须为 0（只允许 1 行入口 + 最多 1 行聚合 attention）。
- `INV2`: `reviewedAt` 只能由服务端在成功写入时生成；客户端传值忽略；GET 不修改文件。
- `INV3`: 主管报告任何 suggestion 没有有效 evidence → 校验失败，不暴露为新 brief。
- `INV4`: watcher 发送 prompt 前检查 supervisor bridge `idle`；busy 跳过且不排队重复 prompt。
- `INV5`: Home 在 402pt 宽度下 `home.focus` 无需滚动即可点；业务线入口在列表底部可滚动到达。

## 2. 契约（先定契约，四处同步）

### 2.1 Ledger 文件与 API（沿用 `/api/v1/portfolio`）

`~/.pi/eink/portfolio.json`：

```json
{
  "lines": [
    {
      "id": "ai-crm",
      "name": "AI CRM",
      "next": "完成第二租户上线",
      "blocker": "",
      "reviewedAt": 1798461900000,
      "dirs": ["ai-crm"],
      "summary": "legacy ignored in UI",
      "stage": "legacy ignored in UI",
      "metrics": []
    }
  ]
}
```

`GET /api/v1/portfolio` 返回（新增字段全部 optional，旧客户端忽略）：

```json
{
  "lines": [
    {
      "id": "ai-crm",
      "name": "AI CRM",
      "next": "完成第二租户上线",
      "blocker": "",
      "reviewedAt": 1798461900000,
      "derived": {
        "liveCount": 1,
        "busyCount": 0,
        "waitingCount": 0,
        "lastActivityAt": "2026-12-28T12:45:15Z",
        "status": "live",
        "attentionReasons": []
      },
      "projects": []
    }
  ],
  "meta": {
    "generatedAt": 1798461900000,
    "staleAfterDays": 7,
    "counts": {"total": 6, "attention": 1, "unreadBrief": false}
  }
}
```

- `POST /api/v1/portfolio/lines/{id}` body `{"next":"...","blocker":"..."}`（最长各 200 字符、trim、换行压成空格）；返回更新后的该 line。`reviewedAt = server now`。未知 id 404 `line_not_found`；超长 400 `invalid_line`；只读 403；文件损坏 500 `ledger_unreadable`（不覆盖原文件）。
- `POST /api/v1/supervisor/run` body `{}`（full caps）→ 202 `{accepted:true}`；supervisor 不 live 503 `supervisor_unavailable`；busy 409 `supervisor_busy`；disabled 409 `supervisor_disabled`。
- `GET /api/v1/supervisor/brief` → `{state:"never|ready|unavailable|invalid", generatedAt, read, report?, error?}`；报告 `report` 结构见 2.3。`POST /api/v1/supervisor/read` → 200 `{ok:true, readAt}`（full caps；只改 `state.json`）。
- **同步落点（必须同一提交/同 PR 检查）**：`viewer/work_ledger.py` ↔ `viewer/api.py` ↔ `docs/api/native_api_v1.schemas.json` ↔ `docs/api/native_api_v1.openapi.json` ↔ `docs/NATIVE_API_V1.md` ↔ `client/PiKit/Models.swift` + `APIClient.swift` ↔ fixture `scripts/native_fixture.py`/`scripts/gates/g1_api_e2e.py`。

### 2.2 Supervisor 文件/配置

- 配置 `~/.pi/eink/supervisor.json`（缺省 enabled=false；0600）：`{"enabled":false,"sessionId":"","projectCwd":"/Users/wangke/Documents/Program/heiyunshan","intervalSeconds":86400,"quietStart":23,"quietEnd":8,"maxReportBytes":200000}`。
- 状态目录 `~/.pi/eink/supervisor/`（0600）：`snapshot.json`、`brief.json`、`state.json`（`lastTriggerAt/lastSuccessAt/lastError/lastReportGeneratedAt/lastReadAt/lastPromptId`）。报告历史保留最近 30 份 `brief-<generatedAt>.json`；报告文件校验通过后才原子替换 `brief.json`。
- 主管会话：由 `sessionId` + `bridges.json` 定位 live bridge；session 文件在 pi 的 `heiyunshan` 项目历史中；不在线不 spawn，只记录 `unavailable`。

### 2.3 Supervisor 报告与 Prompt 契约

`schemaVersion: 1`：

```json
{
  "schemaVersion": 1,
  "generatedAt": 1798461900000,
  "windowStart": 1798375500000,
  "windowEnd": 1798461900000,
  "summary": "本周 3 个项目有推进；AI Shop 仍阻塞于盈利模式。",
  "projects": [
    {
      "lineId": "ai-shop",
      "name": "AI Shop",
      "status": "blocked",
      "progress": "…",
      "changes": [{"kind": "commit|session|file|test|git", "ref": "abc1234", "summary": "…"}],
      "risks": ["盈利模式未定"],
      "suggestions": [
        {"id": "s1", "title": "收敛盈利模式", "rationale": "…", "nextAction": "和创始人确认收费方式", "evidence": [{"kind": "ledger", "ref": "ai-shop", "quote": "盈利模式未定"}]}
      ]
    }
  ],
  "openLoops": []
}
```

- 证据 `kind ∈ ledger|session|commit|file|test|git`；`ref` 必须在 snapshot 的 allowlist 中出现（ledger id / session id / commit sha / 项目相对路径 / 测试名）；suggestion 至少 1 条 evidence；最多 20 项目、每项目 3 条建议、字符串上限 800 字。
- Prompt 固定模板版本 `supervisor_prompt_v1` 写入 `viewer/supervisor.py`（不进用户可编辑配置）：明确只读、基于 snapshot/ledger/上一份 brief、只输出 schema JSON 到指定路径 `~/.pi/eink/supervisor/incoming-<promptId>.json`、无法判断写 `risks` 并降级，不编造 ref。
- 采集器 snapshot allowlist/字段：`{generatedAt, windowStart, watchlist:[{lineId,name,dirs}], projects:[{path,git:{branch,dirty,ahead,behind,lastCommit:{sha,subject,at}},sessions:{live,busy,waiting,lastActivityAt,recent:[{id,title,updatedAt,todos?}]},ledger:{next,blocker,reviewedAt}}], previousBrief:{generatedAt,summary?}}`；不采集环境变量/token/完整 transcript/大文件内容。

### 2.4 App UI 契约（不新增 feature-local 样式；复用 DS 或先入 DesignSystem）

- Home（iOS/macOS）：不渲染 `home.portfolio.<id>` 完整卡片；底部保留一行 `home.portfolioEntry`（`DSListRow`，副标题 `N 条 · M 待处理`，未读简报显示 `未读`）；`需要你` 区最多一条 `home.workLedgerAttention` 聚合行（当 `meta.counts.attention > 0`，点击 route 到 ledger 的 `需处理` 过滤且带 badge，不重复列出各业务线卡片）。
- 二级页 `WorkLedgerView`（替代现有 `PortfolioListView`，保留 `portfolioList.back` 兼容/或新增 `workLedger.back` 并同步测试）：顶部过滤条（`全部 / 需处理 / 有阻塞 / 无下一步 / 长期未更新`，默认需处理；若新增 `DSFilterBar` 入 DesignSystem + DESIGN.md + G8）；紧凑 `DSListRow` 行：line name、单行 next 或 `未填写下一步`、blocker `LiveBadge(.piWarning)`、derived status、相对 reviewedAt；空状态 `没有需要处理的业务线` / `无匹配业务线`。
- 行点击进入 detail（既有 `PortfolioLineDetailView` 演进）：只读展示 next/blocker/reviewedAt + derived 状态；主操作 `编辑下一步/阻塞` 打开 `WorkLedgerEditSheet`（`DSInputField` next 单行、blocker 选填、`保存` 行内 spinner/错误，保存成功刷新并更新 `reviewedAt`；readonly 隐藏/禁用）；项目/会话区保留但不再把 stage/metrics 当主信息。
- `SupervisorBriefView`（二级页内入口 tab 或同页顶部按钮，不单独占 Home section）：`state=never/unavailable/invalid` 明确状态与重试；`ready` 显示 summary + 项目卡（changes/risks/suggestions + evidence）+ `已读`；suggestion 操作为 `打开对应会话`（若 ref session id 可解析）/`复制建议`，不自动执行；进入页面调用 read 接口并刷新 Home badge；打开简报不阻塞台账加载。
- Mac：`MacWorkbenchDetail` 顶部仅保留聚合待办行（最多一行）+ 底部 `home.portfolioEntry` 打开同一 `WorkLedgerSheet`/`SupervisorBriefSheet`（或 `PortfolioListSheet` 演进），不再渲染业务线卡片；`portfolioList.line.<id>`/`portfolio.done`/`portfolio.back` 标识保持或迁移记录到 docs/DESIGN。

## 3. 金标样本与评测（M0 先建，再改模型/提示）

- 目录 `scripts/eval/supervisor/`：`cases/*.json`（15 条）+ `rubric.md` + `run.py`（或 `scripts/eval_supervisor.py`）。
- 15 条必须覆盖：1 静默期/disabled、1 无变化、1 单项目推进、1 阻塞（AI Shop）、1 多项目并发（3 项目 8 sessions）、1 session waiting、1 busy/idle 混合、1 无下一步/长期未复盘、1 git dirty/ahead/behind、1 证据不足应拒绝/降级、1 多建议排序、1 主管 unavailable、1 报告 schema invalid、1 旧 portfolio 字段兼容、1 中文/英文 mixed。
- 评分：schema 100%、evidence valid 100%、forbidden entities 0、rubric 三档（进展/阻塞/下一步各 0-2）合格 ≥90%、单次输出 ≤ 20k 字符；runner 输出 JSON 结果与 exit 0/1；`--update-baseline` 只允许显式参数。
- 触发时机：改 collector/prompt/report schema/模型时必跑；CI 跑确定性 schema 测试，真实 LLM eval 本地/手动（避免 API 依赖）；结果写 `docs/NATIVE_GATES.md`。

## 4. 实施任务（TDD，按里程碑拆分；每个任务独立可验、独立 commit）

### Task 1（M0）：契约与冻结 schema / 金标骨架

**Files:** `viewer/test_work_ledger.py`(新), `viewer/test_supervisor.py`(新), `scripts/eval/supervisor/cases/`(新), `docs/api/native_api_v1.schemas.json`, `docs/NATIVE_API_V1.md`

- [x] 写失败测试：`test_work_ledger.py::test_ledger_contract_fields` 断言 GET 返回 line 含 `next/blocker/reviewedAt/derived` 且 malformed 文件返回空 lines；`test_supervisor.py::test_report_schema_rejects_missing_evidence` 断言无 evidence suggestion 拒绝。
- [x] 运行 `python3 -m unittest viewer.test_work_ledger viewer.test_supervisor`，预期 FAIL（模块/字段缺失）。
- [x] 在 `docs/api/native_api_v1.schemas.json` 增 `PortfolioLine.reviewedAt/derived`、`WorkLedgerMeta`、`SupervisorBrief`/`Report` schema；`docs/NATIVE_API_V1.md` 加 2.1–2.3 契约；`scripts/eval/supervisor/cases/` 先放 3 条最小 case（healthy/blocked/invalid-evidence）。
- [x] 运行 `python3 -m unittest viewer.test_contract` 确认 schema 校验入口通过；commit `docs(ledger): freeze work ledger and supervisor contracts`。

### Task 2（M1）：Ledger 解析/写回/派生状态 backend

**Files:** 新建 `viewer/work_ledger.py`；修改 `viewer/api.py`（`_portfolio_lines`/`_portfolio`/route `/portfolio` + `POST /lines/{id}`）、`viewer/server.py`（`PORTFOLIO_FILE`/常量，如有需要暴露 `STALE_REVIEW_DAYS`）、`viewer/test_work_ledger.py`

- [x] 写失败测试 `test_derived_state_priority`、`test_update_line_preserves_unknown_keys_and_sets_reviewed_at`、`test_update_line_rejects_long_and_unknown`、`test_atomic_write_uses_pid_tmp`（patch `os.replace`/检查 tmp 名含 pid）。
- [x] 运行 `python3 -m unittest viewer.test_work_ledger` 预期 FAIL。
- [x] 在 `viewer/work_ledger.py` 实现 `load_lines(path)`、`save_line(path,id,next,blocker,now_ms)`、`derived_line_state(srv,line,projects,attention,sessions,now_ms,stale_days=7)`；所有写走 `_atomic_write_json(path, data)`（`tmp = f"{path}.{os.getpid()}.tmp"`, `os.chmod(0o600)`, `os.replace`）；未知 key 保留；`summary/stage/metrics` 原样返回但不影响 derived。
- [x] `viewer/api.py` GET `/portfolio` 用 `work_ledger` 组装并返回 `meta`；新增 `POST /api/v1/portfolio/lines/{id}`：`_read_json_body` + caps check（full 否则 403）+ 长度/字符校验 + 404/400/500 映射 + 返回 `{line: ...}`；不破坏旧 `readonly GET` 200。
- [x] 运行 `python3 -m unittest viewer.test_work_ledger viewer.test_api`、`ruff check viewer/` 预期 PASS；commit `feat(ledger): expose editable next/blocker with derived state`。

### Task 3（M1）：Ledger PiKit/API/G1/App 二级页与 Home 入口

**Files:** `client/PiKit/Sources/PiKit/Models.swift`, `client/PiKit/Sources/PiKit/APIClient.swift`, `client/PiKit/Tests/PiKitTests/APIClientTests.swift`, `scripts/native_fixture.py`, `scripts/gates/g1_api_e2e.py`, `client/Apps/Shared/PortfolioView.swift`, `client/Apps/Shared/WorkbenchView.swift`, `client/Apps/Shared/HomeView.swift`, `client/Apps/Shared/MacHomeView.swift`, `client/Apps/Shared/Localization.swift`, `client/Apps/UITests/NativeE2ETests.swift`, `DESIGN.md`

- [x] 写失败 PiKit 测试：decode `PortfolioLine.reviewedAt/derived`，`APIClient.updatePortfolioLine` 发 `POST /portfolio/lines/ai-crm` body `{"next":"...","blocker":"..."}`；写失败 G1 断言（GET portfolio 含 reviewedAt/derived；POST 200/400/403；readonly GET 200）。
- [x] 写失败 G3：Workbench Home 不含 `home.portfolio.<id>`，`home.portfolioEntry` 副标题计数正确；进入二级页默认「需处理」，过滤「有阻塞」见 alpha-line；点行→>`WorkLedgerEditSheet` 改 next/blocker 保存→行内显示新 next 且 reviewedAt 刷新；`home.workLedgerAttention` 仅一条聚合行（waiting 时）。
- [x] 运行 G3 预期 FAIL（UI 标识/旧 PortfolioListView 结构缺失）。
- [x] 实现 PiKit 模型/API；fixture 的 `portfolio.json` 加 `reviewedAt` 与可编辑接口响应；App 改造：`PortfolioListView`→`WorkLedgerView` 过滤+紧凑行+编辑 sheet；`WorkbenchHomeView` 删除业务线异常卡片，Home 只保留入口 + 最多一条聚合行；Mac 同规则收敛到 `WorkLedgerSheet`；新增 zh/en 文案；DESIGN 记录 Home 不变量与新过滤/编辑规则；G8 通过（新增控件先入 DS，不在 feature 写 raw 样式）。
- [x] 运行 `xcodegen generate`（若 project.yml/新文件）、PiKit tests、`xcodebuild build` iOS/macOS、G1 定向、G3 `testNativeE2EWorkbench` 预期 PASS；commit `feat(ledger): edit next/blocker from compact work ledger`。

### Task 4（M2）：Supervisor collector/snapshot

**Files:** 新建 `viewer/supervisor.py`, `viewer/test_supervisor.py`, `viewer/server.py`（常量/测试注入）

- [x] 写失败测试：`collect_snapshot` 对 3 个 mock 项目（含 git dirty/commit、live busy/waiting session、todos、ledger next/blocker）输出完整 snapshot；不包含 secret/env/完整消息正文；20 项目耗时上限由 mock 时钟验证；无 git 二进制时不抛异常（`git` 字段 marked unavailable）。
- [x] 在 `viewer/supervisor.py` 实现只读 collector：watchlist 来自 ledger dirs + live/recent sessions；`git -C <root> status --porcelain=v2 --branch`/`log -1 --format=...` 使用绝对路径 `/usr/bin/git` 或 `shutil.which`，2s timeout，输出截断；session 摘要取 `workbench`/rows 的 live/busy/waiting/lastActivityAt/todos，不读完整 transcript；写 `~/.pi/eink/supervisor/snapshot.json` 0600 原子写。
- [x] 运行 `python3 -m unittest viewer.test_supervisor`、`ruff check viewer/` PASS；commit `feat(supervisor): collect deterministic project snapshot`。

### Task 5（M2）：Supervisor watcher/session trigger/report validation

**Files:** `viewer/supervisor.py`, `viewer/api.py`（`/supervisor/brief`/`read`/`run`）、`viewer/server.py`（`start_supervisor_watcher` 与 push 同启动点）、`viewer/test_supervisor.py`, `viewer/test_api.py`

- [x] 写失败测试（mock clock/bridge/HTTP）：disabled/quietHours/busy 不发送；report invalid 不替换 last valid；valid 报告替换 `brief.json` 并 unread；手动 run 202/409/503；`GET brief` never/ready/unavailable/invalid + read 幂等；prompt 包含 `supervisor_prompt_v1`/snapshot 路径/incoming 路径，不包含用户秘密。
- [x] 实现 `supervisor_prompt_v1` 模板 + `validate_report(report, snapshot)`（schemaVersion/projects/suggestion evidence allowlist/长度上限）；`start_supervisor_watcher(server_module)` daemon 轮询（默认 30s tick，interval 满足且未 busy/quiet/已触发才发送）；通过 bridge `/act/say` 发送固定 prompt；发送后轮询 incoming 文件（最大 10min），校验成功原子更新 brief/state，失败记录 lastError；`server.py` `main()` 在 push watcher 旁启动（功能 disabled 时一行日志）。
- [x] API 实现；只读 caps 可 GET brief，POST run/read 要 full caps（403）；未在线 supervisor 返回 `unavailable` 不报错。
- [x] 运行 `python3 -m unittest viewer.test_supervisor viewer.test_api viewer.test_contract`、`ruff` PASS；commit `feat(supervisor): schedule read-only supervisor briefs`。

### Task 6（M2）：Supervisor G1 fixture + App brief 页面/提示

**Files:** `scripts/native_fixture.py`, `scripts/gates/g1_api_e2e.py`, `client/PiKit/Sources/PiKit/Models.swift`, `client/PiKit/Sources/PiKit/APIClient.swift`, `client/Apps/Shared/PortfolioView.swift`（或新 `SupervisorView.swift`）, `WorkbenchView.swift`, `HomeView.swift`, `Localization.swift`, `client/Apps/UITests/NativeE2ETests.swift`, `docs/api/native_api_v1.schemas.json`, `docs/NATIVE_API_V1.md`, `DESIGN.md`

- [x] fixture 写 `~/.pi/eink/supervisor/brief.json` 的 ready case 及 `supervisor.json` 配置（测试隔离 HOME）；G1 断言 `GET /supervisor/brief` schema、read 后 unread=false、run readonly 403；G3 断言 Home 入口显示未读、点入口→简报页显示项目/evidence/建议、点已读后 Home 未读消失；never/unavailable/invalid 状态分别可测。
- [x] 写失败测试后实现 PiKit 模型/API（`SupervisorBrief`、`SupervisorReport`、`updatePortfolioLine`、`supervisorBrief/read/run`），App `SupervisorBriefView` 复用 DS 组件；入口放在 WorkLedger 二级页顶部/同一入口，不在 Home 加第二张卡；suggestion 只有 `打开会话`/`复制`，不自动执行。
- [x] 运行 PiKit tests、`xcodebuild build` 双端、G1/G3 定向、G8 113+、截图核对（亮/暗）PASS；commit `feat(supervisor): surface unread brief in work ledger`。

### Task 7（M3）：评测、硬化和发布门禁

**Files:** `scripts/eval_supervisor.py`/`scripts/eval/supervisor/*`, `docs/NATIVE_GATES.md`, `docs/LOADING_PERF_BASELINE.md`(如需), `scripts/ci_local.sh`/`scripts/native_gate.sh`（仅接确定性测试；真实 LLM eval 走手动）, `docs/PRIVACY_POLICY.md`（若报告文件含项目信息）

- [x] 写 `scripts/eval_supervisor.py`：读取 15 cases + 固定 fixture snapshot，对 mock/真实 LLM 输出跑 schema/evidence/rubric，输出 JSON 并 exit 0/1；实现 `--json`、`--update-baseline`；单测 `test_eval_supervisor.py` 用固定输出验证通过/失败分支。
- [ ] 对 `supervisor_prompt_v1` 在 15 金标上跑基线，记录通过率与成本；任何 prompt/collector/schema 改动重跑；把结果写 `docs/NATIVE_GATES.md`。
- [ ] 硬化：watchdog 不重入、报告文件超大拒绝、watchlist 上限 20 项目、时间/超时、日志只记 id/耗时/错误不记 token/完整报告；默认 APNs 不推送主管简报（留 `brief` push kind 未来 opt-in，开启需独立变更/验收）。
- [ ] 全量门禁：`scripts/ci_local.sh --gates` + 真机 G5a（若需）；更新 manifest/CHANGELOG/NATIVE_CLIENT_PLAN；单份全绿日志后提交/发布；失败时保留旧报告/旧 UI 可回滚（关闭 supervisor 配置即停）。

## 4.1 实施记录（2026-12-28/29，as-built）

- M0–M2 已实现：`viewer/work_ledger.py`、`viewer/supervisor.py`、`viewer/api.py`/`server.py`、PiKit `Models/APIClient`、`WorkbenchView`/`PortfolioView`/`SupervisorBriefView`/`MacHomeView`/`HomeView`、fixture/G1/G3/PiKit tests、schemas/OpenAPI/文档。
- 与计划的差异：金标用例集中在 `scripts/eval/supervisor/cases.json`（15 条）+ `baseline.json`，由 `scripts/eval_supervisor.py` 执行（确定性 schema/evidence/业务词；真实 LLM 基线仍为人工/后续项）；runner 单测文件名为 `viewer/test_supervisor_eval.py`；snapshot 的 `todos`/`tests` 字段仅在行数据提供时出现（v1 collector 未主动读取 session transcript todo）；报告未保留历史副本（仅当前 brief）。
- 审查闭环：code-reviewer + backend + client-ui 三路只读审查（无 P0）发现的 P1/P2 已修：双字段必填+富化 edit 响应、写锁/读改写锁、严格 schema（quote 必填/额外键/唯一 id/逐项目证据/generatedAt 窗口与拒旧）、202 异步手动 run、main session+projectCwd 校验、readonly portfolio caps、10s 缓存、fixture 相对时间、错误码与状态映射；客户端只读门控/独立错误态/44pt 过滤/文案本地化/简报错误与运行/复制反馈/证据 quote/无障碍/ Mac hover 与单 sheet 转场。
- 测试验证补齐（2026-12-29）：fixture 新增 `/__control/supervisor`；G3 `testNativeE2ESupervisorStatesAndReadOnly` 覆盖 ready 错误 banner、disabled 本地化错误、unavailable/invalid/never、readonly 隐藏编辑/运行且不标记已读；API 单测覆盖 enabled 202 异步单飞；`testNativeE2EAdaptiveA11y` 暴露键盘/发送后 LazyVStack 未重钉（approval 不可点），修复 `ScrollFollowModifier` viewportHeight + `scheduleRepin` 后转绿，滚动定向回归全过。
- 未完成/未验证：Task 7 的真实 LLM 金标 rubric 基线、APNs opt-in brief kind、全量 `ci_local.sh --gates`/G5a；Mac 新 UI 无 UI test；全量 G3 未重跑。

## 5. 实施顺序与验收命令

1. `M0`（Task 1）：契约/schema/金标骨架先红；验收 `python3 -m unittest viewer.test_contract viewer.test_work_ledger viewer.test_supervisor`。
2. `M1`（Task 2–3）：台账先上线，Home 无业务线卡片且可编辑；验收 `python3 -m unittest viewer.test_work_ledger viewer.test_api`、`npm run test:viewer`、`ruff check viewer/`、`xcodegen generate`、iOS/macOS build、G1 portfolio 断言、G3 Workbench/Ledger、G8。
3. `M2`（Task 4–6）：采集器/调度/简报 App；验收 `python3 -m unittest viewer.test_supervisor viewer.test_api`、`scripts/gates/g1_api_e2e.py` 定向、`xcodebuild test ... testNativeE2EWorkbench`、`python3 scripts/gates/g8_design_system.py`；真实主管会话在 heiyunshan 手动触发一次核对报告（不进 CI）。
4. `M3`（Task 7）：金标 eval + 硬化 + 全量门禁；验收 `python3 scripts/eval_supervisor.py --baseline`（exit 0，schema/evidence 100%，rubric ≥90%）、`PI_GATE_SIM='iPhone 17' scripts/ci_local.sh --gates` 全绿日志、必要时真机 G5a。

## 6. 风险与回退

- **主管幻觉/空话**：采集器给 allowlist + schema/evidence 校验 + 金标 rubric；不合法报告拒绝并保留 last valid；不自动执行建议。
- **调度噪音/成本**：disabled 默认、quietHours、busy 跳过、无变化短报告、interval 可由配置关闭；只在有新内容时更新 unread。
- **launchd 环境**：viewer 线程内调度不额外依赖 plist；`git` 使用绝对路径/超时，避免 PATH/网络阻塞；任何异常只写 `lastError`，不影响 viewer HTTP/SSE。
- **上下文膨胀**：主管会话放 heiyunshan 且周/月轮换；prompt 只带 snapshot 路径 + last valid 摘要路径，不让 LLM 读取全部历史 JSONL。
- **文件损坏/并发**：所有写原子替换 + 0600 + 进程 pid 临时名；GET 只读不落盘；ledger 编辑只改允许字段并保留未知 key；supervisor 输出隔离 incoming 文件，校验后替换。
- **前端回归**：Home 卡片数量/焦点可见性作为 G3 硬断言；新增 filter 控件必须入 DesignSystem + DESIGN + G8；详情/编辑页不引入 raw 样式。
- **回退**：`supervisor.json enabled=false`/`intervalSeconds=0` 停调度；删除 incoming/保留旧 `brief.json` 即回滚报告；Ledger 文件修改前由测试/备份恢复，API 只增量字段；App 可回退读取无 derived 的旧 `/portfolio` 响应（字段 optional）。
