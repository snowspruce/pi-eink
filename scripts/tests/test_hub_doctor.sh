#!/usr/bin/env bash
# hub-doctor 行为回归（2026-12-09）。
#
# 背景：hub 落后 + 3 个脏文件把 `git merge --ff-only` 堵死，而旧流程只报「在制品挡路」，
# 无安全清理路径。这里用临时裸仓/克隆真跑：
#   1) 分类：本地改动撞上游 / 未跟踪同名文件 / 未跟踪同名目录 → 阻塞；上游未改的本地
#      改动 → 保留；与目标内容完全一致的暂存项 → 可安全丢弃
#   2) repair：先隔离备份（原文件 + local.patch）再清碰撞，ff 成功；保留 LOCAL_ONLY
#   3) hub 领先时拒绝 repair（ff 不可能），不改工作区
#   4) 干净落后时 check=0、repair 快进
# 不依赖网络，不碰真实仓库。
#
# 跑法：bash scripts/tests/test_hub_doctor.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# 同目录上层优先：安装后的项目与模板仓都是 scripts/{hub-doctor.sh,tests/}；
# ai-crm 镜像的 docs/sevenlocks-template/ 是扁平布局，同样命中。
if [ -f "$HERE/../hub-doctor.sh" ]; then
    DOCTOR="$HERE/../hub-doctor.sh"
else
    DOCTOR="$REPO_ROOT/scripts/hub-doctor.sh"
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
G() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@"; }

# ---------- 案例 1：三类碰撞 + 两类保留 + 一致暂存项 ----------
ORIGIN="$TMP/origin.git"
G init -q --bare "$ORIGIN"
G clone -q "$ORIGIN" "$TMP/up" 2>/dev/null
(
    cd "$TMP/up" &&
    echo base > keep.txt && echo base > collide.txt && echo base > same.txt &&
    G add . && G commit -qm base && G push -q origin main
) || { echo "setup failed"; exit 1; }
G clone -q "$ORIGIN" "$TMP/hub" 2>/dev/null
(
    cd "$TMP/up" &&
    echo upstream > collide.txt &&
    echo up > added.txt &&
    mkdir -p newdir && echo up > newdir/file.txt &&
    echo upstream > staged.txt &&
    G add . && G commit -qm upstream && G push -q origin main
) || { echo "upstream commit failed"; exit 1; }
(
    cd "$TMP/hub" &&
    echo local > collide.txt &&
    echo local-keep >> keep.txt &&
    echo local > added.txt &&
    mkdir -p newdir && echo local > newdir/local.txt &&
    G fetch -q origin &&
    G show origin/main:staged.txt > staged.txt && G add staged.txt
) || { echo "hub dirty setup failed"; exit 1; }

set +e
OUT=$( cd "$TMP/hub" && bash "$DOCTOR" check --ref origin/main 2>&1 ); RC=$?
set -e
[ "$RC" = "1" ] && ok "check 发现阻塞（rc=1）" || bad "check 期望 rc=1，实际 $RC: $OUT"
for k in collide.txt added.txt newdir; do
    printf '%s' "$OUT" | grep -q "$k" && ok "check 列出 $k" || bad "check 未列出 $k"
done
printf '%s' "$OUT" | grep -q "keep.txt" && ok "check 把 keep.txt 归为保留项" || bad "check 未列出 keep.txt"

set +e
OUT=$( cd "$TMP/hub" && bash "$DOCTOR" repair --ref origin/main --yes 2>&1 ); RC=$?
set -e
[ "$RC" = "0" ] && ok "repair 成功（rc=0）" || bad "repair 期望 rc=0，实际 $RC: $OUT"
[ "$(git -C "$TMP/hub" rev-parse HEAD)" = "$(git -C "$TMP/up" rev-parse HEAD)" ] \
    && ok "repair 后 HEAD 已 ff 到上游" || bad "repair 后 HEAD 未追平上游"
[ "$(cat "$TMP/hub/collide.txt")" = "upstream" ] && ok "碰撞文件被上游版本替换" || bad "collide.txt 内容不对"
[ "$(cat "$TMP/hub/added.txt")" = "up" ] && ok "未跟踪同名文件被上游版本替换" || bad "added.txt 内容不对"
[ "$(cat "$TMP/hub/newdir/file.txt" 2>/dev/null)" = "up" ] && ok "未跟踪同名目录被上游版本替换" || bad "newdir 内容不对"
[ -f "$TMP/hub/staged.txt" ] && ok "与目标一致的暂存项不残留冲突" || bad "staged.txt 缺失"
grep -q "local-keep" "$TMP/hub/keep.txt" && ok "上游未改的本地改动被保留" || bad "keep.txt 本地改动被误删"
[ -e "$TMP/hub/newdir/local.txt" ] && ok "碰撞目录内无关本地文件被保留（只清同名子路径）" || bad "碰撞目录内无关文件被误删"

Q=$(ls -d "$TMP/hub/.git/hub-quarantine"/* 2>/dev/null | head -1)
[ -n "$Q" ] && ok "隔离区已创建" || bad "隔离区缺失"
[ -f "$Q/files/collide.txt" ] && ok "隔离区保留原文件" || bad "隔离区缺 collide.txt"
grep -q "collide.txt" "$Q/local.patch" 2>/dev/null && ok "local.patch 可还原已跟踪改动" || bad "local.patch 内容缺失"
grep -q "COLLIDE" "$Q/manifest.txt" 2>/dev/null && ok "manifest 记录分类" || bad "manifest 分类缺失"

REM=$(git -C "$TMP/hub" status --porcelain | sed 's/^ *//' | LC_ALL=C sort | tr '\n' '|')
EXP=$(printf 'M keep.txt\n?? newdir/local.txt\n' | LC_ALL=C sort | tr '\n' '|')
[ "$REM" = "$EXP" ] && ok "修复后只剩 LOCAL_ONLY 改动与保留的未跟踪目录（git status 精确）" || bad "修复后工作区不符: $REM"
set +e
( cd "$TMP/hub" && bash "$DOCTOR" check --ref origin/main --quiet >/dev/null 2>&1 ); RC=$?
set -e
[ "$RC" = "0" ] && ok "修复后 check --quiet 通过" || bad "修复后 check 仍报阻塞（rc=$RC）"

# ---------- 案例 2：hub 领先 → 拒绝 repair ----------
G init -q --bare "$TMP/o2.git"
G clone -q "$TMP/o2.git" "$TMP/up2" 2>/dev/null
( cd "$TMP/up2" && echo a > a.txt && G add . && G commit -qm base && G push -q origin main ) >/dev/null 2>&1
G clone -q "$TMP/o2.git" "$TMP/hub2" 2>/dev/null
( cd "$TMP/hub2" && echo mine > mine.txt && G add . && G commit -qm mine ) >/dev/null 2>&1
( cd "$TMP/up2" && echo b > b.txt && G add . && G commit -qm upstream && G push -q origin main ) >/dev/null 2>&1
( cd "$TMP/hub2" && G fetch -q origin ) >/dev/null 2>&1
BEFORE=$(git -C "$TMP/hub2" rev-parse HEAD)
set +e
OUT=$( cd "$TMP/hub2" && bash "$DOCTOR" repair --ref origin/main --yes 2>&1 ); RC=$?
set -e
[ "$RC" != "0" ] && ok "hub 领先时 repair 拒绝" || bad "hub 领先时 repair 未拒绝: $OUT"
printf '%s' "$OUT" | grep -q "领先" && ok "拒绝原因指明领先分叉" || bad "拒绝原因不清晰: $OUT"
[ "$(git -C "$TMP/hub2" rev-parse HEAD)" = "$BEFORE" ] && ok "拒绝时未改动工作区" || bad "拒绝时 HEAD 被改动"

# ---------- 案例 3：干净落后 → check 0 + 快进 ----------
( cd "$TMP/up2" && echo c > c.txt && G add . && G commit -qm upstream2 && G push -q origin main ) >/dev/null 2>&1
( cd "$TMP/hub2" && G reset -q --hard HEAD~1 && G fetch -q origin ) >/dev/null 2>&1
set +e
( cd "$TMP/hub2" && bash "$DOCTOR" check --ref origin/main --quiet >/dev/null 2>&1 ); RC=$?
set -e
[ "$RC" = "0" ] && ok "干净落后时 check 通过" || bad "干净落后时 check 报错（rc=$RC）"
set +e
OUT=$( cd "$TMP/hub2" && bash "$DOCTOR" repair --ref origin/main --yes 2>&1 ); RC=$?
set -e
[ "$RC" = "0" ] && ok "干净落后时 repair 快进成功" || bad "干净落后 repair 失败: $OUT"
[ "$(git -C "$TMP/hub2" rev-parse HEAD)" = "$(git -C "$TMP/up2" rev-parse HEAD)" ] \
    && ok "快进后 HEAD 追平" || bad "快进后 HEAD 未追平"

# ---------- 案例 4：worktree 内 check 不动、repair 拒绝 ----------
G -C "$TMP/hub" worktree add -q "$TMP/wt" -b wt-test >/dev/null 2>&1
set +e
OUT=$( cd "$TMP/wt" && bash "$DOCTOR" check --ref origin/main 2>&1 ); RC=$?
set -e
[ "$RC" = "0" ] && printf '%s' "$OUT" | grep -q "worktree" && ok "worktree 内 check 提示非 hub 并放行" \
    || bad "worktree 内 check 行为不符（rc=$RC: $OUT）"
set +e
OUT=$( cd "$TMP/wt" && bash "$DOCTOR" repair --ref origin/main --yes 2>&1 ); RC=$?
set -e
[ "$RC" = "2" ] && printf '%s' "$OUT" | grep -q "SL_HUB_ROOT" && ok "worktree 内 repair 拒绝并指路" \
    || bad "worktree 内 repair 行为不符（rc=$RC: $OUT）"

echo ""
echo "结果: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
