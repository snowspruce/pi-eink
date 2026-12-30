#!/usr/bin/env bash
# hub-doctor —— 主 checkout(hub) 漂移诊断与安全修复（2026-12-09）
#
# 背景（实录事故）：hub 落后 origin 65 个提交，同时残留 3 个 ops 告警文件的旧迭代
# （1 个已跟踪改动 + 2 个未跟踪同名文件）——`git merge --ff-only` 被堵死，而现有
# `session-wt.sh start` 只会说「在制品挡路」，不给任何安全清理路径。根因不是某个
# 文件，而是「hub 允许被写 + 没有修复通道」：写屏障只在提交时（git 钩子）和
# Claude Code 编辑时（agent-guard）存在，ZCode/Qoder/终端写 hub 全都放行。
#
# 本工具把「hub 同步」变成幂等、可回滚的一步：
#   check   只读分类：哪些脏路径会挡 ff（本地改动撞上游 / 未跟踪但与上游同名）、
#           哪些是上游没动过的本地在制品（保留不动）。
#   repair  先隔离备份（原文件 + 本地 patch），再清 index/工作区碰撞项，最后 ff-only。
#           只处理「可证明会挡合并」的路径；上游没动过的本地改动原样保留。
#
# 用法：
#   ./scripts/hub-doctor.sh                    # = check
#   ./scripts/hub-doctor.sh check [--ref origin/main] [--quiet]
#   ./scripts/hub-doctor.sh repair [--ref origin/main] [--yes] [--no-fetch]
#
# 从 worktree 修复 hub：SL_HUB_ROOT=<hub 路径> ./scripts/hub-doctor.sh repair --yes
# 退出码：check 0=无阻塞 / 1=有阻塞 / 2=用法或环境错误；repair 0=成功或无需修复 / 1=失败
set -euo pipefail

DEV_BRANCH="${SL_DEV_BRANCH:-main}"
REF="origin/${DEV_BRANCH}"
QUIET=0
DO_FETCH=0
ASSUME_YES=0

usage() {
    sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'
}

die() { echo "hub-doctor: $*" >&2; exit 2; }

cmd="${1:-check}"
case "$cmd" in
    check|repair) shift || true ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知命令：${cmd}（check / repair）" ;;
esac

while [ $# -gt 0 ]; do
    case "$1" in
        --ref) [ $# -ge 2 ] || die "--ref 需要值"; REF="$2"; shift 2 ;;
        --quiet) QUIET=1; shift ;;
        --fetch) DO_FETCH=1; shift ;;
        --no-fetch) DO_FETCH=0; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

HUB_ROOT="${SL_HUB_ROOT:-$PWD}"
gitr() { git -C "$HUB_ROOT" "$@"; }

ROOT=$(gitr rev-parse --show-toplevel 2>/dev/null) || die "不在 git 仓库内：$HUB_ROOT"
GIT_DIR=$(gitr rev-parse --path-format=absolute --git-dir 2>/dev/null || true)
COMMON_DIR=$(gitr rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
[ -n "$GIT_DIR" ] && [ -n "$COMMON_DIR" ] || die "无法解析 git 目录（git 版本过旧？）"
if [ "$GIT_DIR" != "$COMMON_DIR" ]; then
    if [ "$cmd" = "repair" ]; then
        die "当前不是主 checkout（这是 worktree）：${ROOT}。修复 hub 请用 SL_HUB_ROOT=<hub> $0 repair"
    fi
    [ "$QUIET" = "1" ] || echo "hub-doctor: 当前是 worktree，非主 checkout——无需检查"
    exit 0
fi

if [ "$DO_FETCH" = "1" ]; then
    case "$REF" in
        origin/*) gitr fetch origin "${REF#origin/}" --quiet 2>/dev/null || echo "hub-doctor: WARN fetch 失败，用本地 $REF" >&2 ;;
    esac
fi

gitr rev-parse --verify -q "$REF^{commit}" >/dev/null 2>&1 || die "找不到 ${REF}（先 git fetch？）"
MB=$(gitr merge-base HEAD "$REF" 2>/dev/null) || die "HEAD 与 $REF 无共同祖先"
STATS=$(gitr rev-list --count --left-right "HEAD...$REF" 2>/dev/null || echo "0	0")
AHEAD=$(printf '%s' "$STATS" | awk '{print $1}')
BEHIND=$(printf '%s' "$STATS" | awk '{print $2}')
AHEAD=${AHEAD:-0}; BEHIND=${BEHIND:-0}

CLASSIFY=$(mktemp "${TMPDIR:-/tmp}/hub-doctor.XXXXXX")
trap 'rm -f "$CLASSIFY"' EXIT

path_in_head() { gitr cat-file -e "HEAD:$1" 2>/dev/null; }
ref_hash() { gitr rev-parse --verify -q "$REF:$1" 2>/dev/null || true; }
local_hash() {
    if [ -f "$ROOT/$1" ]; then gitr hash-object -- "$ROOT/$1" 2>/dev/null || true; fi
}

# 上游相对 merge-base 是否改过该路径（改过 + 本地也改 = 挡 ff）
upstream_changed() { ! gitr diff --quiet "$MB" "$REF" -- "$1" 2>/dev/null; }

classify_untracked() {  # $1=path
    local p="${1%/}" t
    t=$(gitr cat-file -t "$REF:$p" 2>/dev/null || true)
    case "$t" in
        blob) echo "COLLIDE_FILE"; return ;;
        tree) echo "COLLIDE_DIR"; return ;;
    esac
    if [ -n "$(gitr ls-tree -r --name-only "$REF" -- "$p" 2>/dev/null | head -1)" ]; then
        echo "COLLIDE_DIR"; return
    fi
    echo "LOCAL_ONLY"
}

classify_tracked() {  # $1=path  $2=xy
    local p="$1" lh rh
    lh=$(local_hash "$p")
    rh=$(ref_hash "$p")
    if [ -n "$rh" ] && [ "$lh" = "$rh" ]; then echo "DISCARD"; return; fi
    if upstream_changed "$p"; then echo "COLLIDE"; return; fi
    echo "LOCAL_ONLY"
}

while IFS= read -r -d '' rec; do
    xy=${rec:0:2}
    path=${rec:3}
    case "$xy" in
        R*|C*)
            # 重命名/复制在 -z 里多一个字段；归属不明，不自动处理（仍会被 merge 拒绝）
            IFS= read -r -d '' _old || true
            printf 'SKIP\t%s\n' "$path" >> "$CLASSIFY"
            continue ;;
        '??') printf '%s\t%s\n' "$(classify_untracked "$path")" "$path" >> "$CLASSIFY" ;;
        *)    printf '%s\t%s\n' "$(classify_tracked "$path" "$xy")" "$path" >> "$CLASSIFY" ;;
    esac
done < <(gitr status --porcelain=v1 -z 2>/dev/null)

BLOCKERS=$(awk -F'\t' '$1=="COLLIDE"||$1=="COLLIDE_FILE"||$1=="COLLIDE_DIR"{c++} END{print c+0}' "$CLASSIFY")
LOCAL_ONLY=$(awk -F'\t' '$1=="LOCAL_ONLY"{c++} END{print c+0}' "$CLASSIFY")
SKIPPED=$(awk -F'\t' '$1=="SKIP"{c++} END{print c+0}' "$CLASSIFY")

print_report() {
    echo "hub: $ROOT"
    echo "     HEAD=$(gitr rev-parse --short HEAD 2>/dev/null || echo '?')  ref=$REF  落后 ${BEHIND} / 领先 ${AHEAD}"
    if [ "$BLOCKERS" -gt 0 ]; then
        echo "阻塞 ${BLOCKERS} 项（会导致 git merge --ff-only / pull 失败）："
        awk -F'\t' '$1 ~ /^COLLIDE/{printf "  %-13s %s\n", $1, $2}' "$CLASSIFY"
    else
        echo "阻塞 0 项"
    fi
    if [ "$LOCAL_ONLY" -gt 0 ]; then
        echo "保留 ${LOCAL_ONLY} 项（上游未改过，不挡合并；repair 不动它们）："
        awk -F'\t' '$1=="LOCAL_ONLY"{printf "  LOCAL_ONLY    %s\n", $2}' "$CLASSIFY"
    fi
    [ "$SKIPPED" -gt 0 ] && echo "跳过 ${SKIPPED} 项（重命名/复制，归属不明，请人工确认）"
}

if [ "$cmd" = "check" ]; then
    [ "$QUIET" = "1" ] && [ "$BLOCKERS" -eq 0 ] && exit 0
    print_report
    [ "$AHEAD" -gt 0 ] && echo "注意: hub 领先 $REF ${AHEAD} 个提交——ff 不可能，先处理本地分叉"
    if [ "$BLOCKERS" -gt 0 ] || [ "$AHEAD" -gt 0 ]; then
        echo ""
        echo "修复（自动隔离备份 + 清碰撞 + ff）：$0 repair --yes${SL_HUB_ROOT:+  （SL_HUB_ROOT=${SL_HUB_ROOT}）}"
        exit 1
    fi
    [ "$BEHIND" -gt 0 ] && echo "可直接快进：$0 repair --yes"
    exit 0
fi

# ---------- repair ----------
if [ "$AHEAD" -gt 0 ]; then
    echo "✗ hub 领先 $REF ${AHEAD} 个提交：ff-only 不可能。先处理本地分叉（rebase/收口），本工具不动。" >&2
    exit 1
fi
if [ "$BLOCKERS" -eq 0 ] && [ "$BEHIND" -eq 0 ]; then
    [ "$QUIET" = "1" ] || echo "OK: hub 无需修复（无阻塞、已是最新）"
    exit 0
fi

if [ "$ASSUME_YES" != "1" ]; then
    print_report
    if [ -t 0 ]; then
        printf "确认隔离以上阻塞项并快进到 %s？[y/N] " "$REF"
        read -r ans || ans=""
        case "$ans" in y|Y|yes|YES) ;; *) echo "已取消"; exit 1 ;; esac
    else
        echo "非交互环境需显式 --yes（repair 会移动工作区文件，虽已隔离备份）" >&2
        exit 1
    fi
fi

TS=$(date -u +%Y%m%dT%H%M%SZ)
QDIR="$COMMON_DIR/hub-quarantine/$TS"
mkdir -p "$QDIR/files"
: > "$QDIR/local.patch"
{
    echo "time=$TS"
    echo "hub=$ROOT"
    echo "head=$(gitr rev-parse HEAD)"
    echo "ref=$REF"
    echo "behind=$BEHIND ahead=$AHEAD"
    echo "--- classified ---"
    sed 's/^/  /' "$CLASSIFY"
} > "$QDIR/manifest.txt"

backup_path() {  # $1=相对路径
    local p="$1" dst="$QDIR/files/$1"
    mkdir -p "$(dirname "$dst")"
    if [ -d "$ROOT/$p" ]; then
        [ -e "$dst" ] || cp -a "$ROOT/$p" "$dst"
    elif [ -e "$ROOT/$p" ]; then
        [ -e "$dst" ] || cp -p "$ROOT/$p" "$dst"
    fi
}

# 1) 备份：碰撞项全量备份；已跟踪项另存相对 HEAD 的 patch（可 git apply 还原）
while IFS=$'\t' read -r cls path; do
    case "$cls" in
        COLLIDE|COLLIDE_FILE|COLLIDE_DIR|DISCARD) backup_path "$path" ;;
        *) continue ;;
    esac
done < "$CLASSIFY"
awk -F'\t' '$1=="COLLIDE"||$1=="DISCARD"{print $2}' "$CLASSIFY" > "$QDIR/tracked-paths.txt"
if [ -s "$QDIR/tracked-paths.txt" ]; then
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        gitr diff HEAD --binary -- "$p" >> "$QDIR/local.patch" 2>/dev/null || true
    done < "$QDIR/tracked-paths.txt"
fi

# 2) 清碰撞：已跟踪项恢复 HEAD 版本；未跟踪同名文件移出（备份已在隔离区）
while IFS=$'\t' read -r cls path; do
    case "$cls" in
        COLLIDE|DISCARD)
            gitr reset -q -- "$path" 2>/dev/null || true
            if path_in_head "$path"; then
                gitr checkout HEAD -- "$path" 2>/dev/null || true
            else
                rm -f -- "$ROOT/$path"
            fi ;;
        COLLIDE_FILE)
            rm -f -- "$ROOT/$path" ;;
        COLLIDE_DIR)
            # 只清与上游同名的子路径：证书/状态目录里常混着本地文件（.zcode/plans 等），
            # 整目录删除会误伤（备份虽可恢复，但没必要）。父目录本身保留。
            while IFS= read -r rp; do
                [ -n "$rp" ] || continue
                [ -e "$ROOT/$rp" ] || continue
                if [ -d "$ROOT/$rp" ]; then rm -rf -- "$ROOT/$rp"; else rm -f -- "$ROOT/$rp"; fi
            done < <(gitr ls-tree -r --name-only "$REF" -- "$path" 2>/dev/null) ;;
    esac
done < "$CLASSIFY"

# 3) ff-only
if ! gitr merge --ff-only "$REF" > "$QDIR/merge.log" 2>&1; then
    echo "✗ ff 失败（备份与日志在 ${QDIR}）——请人工查看，勿强推" >&2
    sed 's/^/  /' "$QDIR/merge.log" >&2 || true
    exit 1
fi

echo "OK: hub 已快进到 $REF ($(gitr rev-parse --short HEAD))"
echo "    隔离备份: ${QDIR}（files/ 原文件 + local.patch 可还原的本地改动 + manifest.txt）"
REMAIN=$(gitr status --porcelain 2>/dev/null | grep -c . || true)
echo "    工作区剩余 ${REMAIN:-0} 项本地改动（上游未改过，已保留）"
exit 0
