# 架构与性能评审（2026-12-27）

只做测量与方案，未改任何功能代码。测量环境：本机，Python 3.15.2，真实 session 文件（4462 个）。

## 一、分层（已确认）

```
pi 进程（每会话一个）
  └─ extensions/eink-bridge.ts   桥：执行动作（sendUserMessage/abort/queue/审批应答），端口 8010+hash，注册 ~/.pi/eink/bridges.json
viewer 进程（独立，launchd/systemd）
  └─ viewer/server.py   e-ink/Web 页面（纯 HTML 轮询 /data，1.2s 忙 / 3s 空闲）+ 动作代理到桥
       └─ viewer/api.py  /api/v1/*（原生客户端：Bearer 鉴权、SSE 0.5s 轮询、快照 digest）
           共享 server 模块的 SESSIONS 路径、ROWS_CACHE、bridge 注册表、auth 状态
数据：~/.pi/agent/sessions/**/*.jsonl（只读）、~/.pi/eink/*（状态）、$TMPDIR/pi-subagents-uid-N/async-subagent-runs（展示）
```

两个轮询驱动的渲染层（e-ink 页面 + 原生 SSE）共用 `_snapshot_payload` / `subagent_runs` / `active_workflows`，热点同时影响两边。

## 二、实测数据

| 项 | 实测 |
|---|---|
| `import server` | 0.066s |
| `load_rows` 8.3MB / 26.5MB / 59.1MB / 89.7MB | 0.048s / 0.070s / 0.263s / 0.435s（2.6–4.8 ms/MB，全量重解析） |
| `_snapshot_payload` 冷（59MB session，limit=200） | 0.345s，JSON 705 KB |
| `_snapshot_payload` 热（无变化，命中 `_SNAPSHOT_CACHE`） | **0.198s/次** |
| 追加 1 行后重建（仅 touch mtime 模拟） | 0.339s |
| 热快照拆分 | `subagent_runs` **0.13–0.30s**、`active_workflows` 0.012s、`agent_state` 0.008s、`bridge_queue` 0.004s |
| `_subagent_temp_dirs()` | **0.20s**：对 `$TMPDIR` 做 `glob("pi-subagents-*")`，该目录有 **192,325** 个条目 |
| `subagent_runs` 返回条数 | 0（66 个 run 目录，都不属于该 session） |
| `active_workflows` 遍历 | 1620 个 project 目录 → 0.0124s；改用 `*/sessions/<sid>/runs` glob 为 0.0031s |

结论：稳态下每次 SSE 轮询（0.5s 周期/每客户端）白付 ~0.2s CPU，占周期 40%，且随 `$TMPDIR` 条目数线性恶化（长期运行机器会越来越慢）；session 一变化（流式输出时每 0.5s 都可能）再加 0.26–0.44s 全量重解析。GIL 下这些计算会拖慢 `/act/*` 动作代理与其它客户端。

## 三、优化方案（按收益/成本排序）

### P0 去掉 $TMPDIR 全目录扫描

`viewer/server.py:_subagent_temp_dirs()` 每次调用都在 19 万条目里 glob。pi-subagents 的目录名是确定的：
`$TMPDIR/pi-subagents-<scope>/async-subagent-runs`，scope 优先 `uid-<getuid()>`（`pi-subagents/bundle/chunk-HKXOT7CK.js:62-89`）。

改法：直接拼 `Path(tempfile.gettempdir()) / f"pi-subagents-uid-{os.getuid()}" / "async-subagent-runs"`（存在才用）；`PI_SUBAGENTS_TEMP_ROOT` 与环境变量路径保留；glob 仅作兜底并加 TTL 缓存（60s）。预计 0.2s → ~0.001s，热快照 0.198s → ~0.01–0.02s。

### P1 快照取数与变化检测分离

`_snapshot_payload` 每次轮询都要先跑 `subagent_runs` / `active_workflows` / `agent_state` 才做 fingerprint。改为：这些聚合按 (sid) 做进程内 TTL 缓存（0.5–1s），或把文件 stamp 检查提前，未变则直接返回上次 digest。多客户端（1–3 设备）共享同一份结果。

### P1 session 增量解析

`load_rows` 按 `(path, mtime, size)` 全量重读，且 `ROWS_CACHE` 是**单槽**（切会话即失效）。文件是 append-only：

- ROWS_CACHE 改为按 path 的 LRU（N=8），记录已解析字节偏移与行数组；size 增长且前缀未变时只解析新增字节。
- 收益：append 后 0.26–0.44s（59–90MB 会话）→ 与新增行成正比（毫秒级）；切会话不再重解析。

### P2 小项

- `active_workflows`：`WORKFLOWS_DIR.glob("*/sessions/<sid>/runs")` 替代 1620 次 `iterdir + is_dir`（实测 4x）。彻底方案是维护 `sid → project` 索引。
- `_snapshot_content` 冷构建时 `json.dumps(parts, sort_keys=True)` + sha256 每轮都算；fingerprint 只需覆盖小型元数据，可省掉 ensure_ascii/default 序列化开销。

## 四、不建议做的事

- **换 TS**：实测瓶颈是 `$TMPDIR` 扫描与全量 JSONL 重解析，都是算法/I/O 问题；换语言只改变单次解析常数（2–5x，绝对值几十 ms），不改这两处量级。代价是重写 8700+ 行 Python + 417 条测试 + 门禁脚本。
- 加轮询间隔（0.5s→1s）：只是把浪费减半，且伤流式输出体验；先修 P0/P1。

## 五、复现命令

```sh
cd <worktree> && python3 - <<'EOF'
import sys, time, tempfile
from pathlib import Path
sys.path.insert(0,'viewer'); import server as srv, api
print('tmp entries', len(list(Path(tempfile.gettempdir()).iterdir())))
s=time.time(); srv._subagent_temp_dirs(); print('temp_dirs %.3fs'%(time.time()-s))
p=Path('~/.pi/agent/sessions/.../xxx.jsonl').expanduser()
s=time.time(); srv.load_rows(p); print('load_rows %.3fs'%(time.time()-s))
sid=p.stem.split('_')[-1]
s=time.time(); api._snapshot_payload(srv, sid, 200, 'full'); print('cold %.3fs'%(time.time()-s))
s=time.time(); api._snapshot_payload(srv, sid, 200, 'full'); print('warm %.3fs'%(time.time()-s))
EOF
```
