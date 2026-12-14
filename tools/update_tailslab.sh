#!/usr/bin/env bash
# 更新 TailsLab（tools/tailslab 的 submodule）并重放本地补丁。
#
# 为什么要这个脚本：
#   TailsLab 是 submodule，代码原样跟着上游走，我们**不改它的源码**。
#   但上游有 10 处 Python 2 的 `except A, B:` 语法残留（Python 3 直接语法错误，
#   连 import 都过不去）。这个修改以**补丁文件**的形式留在本仓库
#   （tools/tailslab_patches/），更新之后重放一遍。
#
#   子模块干净 → 直接拉最新 + 打补丁；
#   子模块有**别的**改动 → 直接停下，不动它（宁可报错也不吞掉别人的活）。
#
# 用法:
#   make update_tailslab              # 更新到上游最新
#   tools/update_tailslab.sh --check  # 只检查能不能更新，不动工作区
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUB="$ROOT/tools/tailslab"
PATCH_DIR="$ROOT/tools/tailslab_patches"
CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

say() { printf '%s\n' "$*"; }
die() { printf '✗ %s\n' "$*" >&2; exit 1; }

# ── 0. 前置检查 ───────────────────────────────────────────────
[ -d "$SUB/.git" ] || [ -f "$SUB/.git" ] || die "tools/tailslab 不是 submodule（.git 缺失）"
command -v git >/dev/null || die "找不到 git"

PATCHES=("$PATCH_DIR"/*.patch)
[ -e "${PATCHES[0]}" ] || die "补丁目录是空的：$PATCH_DIR"

# 补丁涉及的文件（用来判断子模块里的改动是不是「只有我们的补丁」）
#
# 从 `diff --git a/X b/X` 头里取 b 那一侧的路径：
#   - 改过的文件：`diff --git a/config.py b/config.py`
#   - 新建的文件（空文件没有 +++ 行）：`diff --git a/.gdignore b/.gdignore`
# grep 匹配不到时返回 1，必须 || true —— set -e 会被它直接干掉整个脚本。
patch_files() {
	for p in "${PATCHES[@]}"; do
		grep '^diff --git a/' "$p" | sed 's|^diff --git a/[^ ]* b/||' || true
	done
	return 0
}

# ── 1. 检查子模块的本地改动 ───────────────────────────────────
local_changed="$(git -C "$SUB" status --porcelain | awk '{print $2}' | sort -u || true)"
expected_changed="$(patch_files | sort -u)"

if [ -n "$local_changed" ]; then
	# 子模块里有改动。允许的情况：**改动文件集合 == 补丁涉及的文件集合**（那是我们上次打的补丁）。
	# 不允许的情况：多了别的文件（可能是用户自己改的）→ 停下，不动。
	extra="$(comm -23 <(echo "$local_changed") <(echo "$expected_changed") || true)"
	if [ -n "$extra" ]; then
		die "tools/tailslab 里有补丁之外的改动，先处理掉再更新：
$(echo "$extra" | sed 's/^/    /')
（提交 / stash / 丢弃都行；更新脚本不会替你决定）"
	fi
	say "── 子模块里只有本地补丁，更新时会重放 ──"
fi

# ── 2. 只检查模式 ────────────────────────────────────────────
if [ "$CHECK_ONLY" = 1 ]; then
	say "── 检查上游更新 ──"
	git -C "$SUB" fetch --quiet origin
	cur="$(git -C "$SUB" rev-parse HEAD)"
	up="$(git -C "$SUB" rev-parse origin/main)"
	if [ "$cur" = "$up" ]; then
		say "✓ 已是最新（${cur:0:8}）"
	else
		say "有更新：${cur:0:8} → ${up:0:8}"
	fi
	exit 0
fi

# ── 3. 更新到上游最新 ─────────────────────────────────────────
say "── 更新子模块 ──"
git -C "$SUB" fetch --quiet origin
before="$(git -C "$SUB" rev-parse --short HEAD)"

# 丢掉上次打的补丁（只动补丁涉及的文件，不碰别的）
#
# 两类要分开处理：
#   补丁改过的已跟踪文件 → git checkout -- 还原
#   补丁新建的未跟踪文件 → 直接删（重放时再建）；git checkout 对未跟踪文件无效，
#                         不删的话补丁会因为「文件已存在」打不上
if [ -n "$local_changed" ]; then
	for f in $expected_changed; do
		if git -C "$SUB" ls-files --error-unmatch "$f" >/dev/null 2>&1; then
			git -C "$SUB" checkout -- "$f" 2>/dev/null || true
		else
			rm -f "$SUB/$f"
		fi
	done
fi

git -C "$SUB" checkout --quiet -B main origin/main
after="$(git -C "$SUB" rev-parse --short HEAD)"

# ── 4. 重放补丁 ───────────────────────────────────────────────
say "── 重放本地补丁 ──"
failed=0
for p in "${PATCHES[@]}"; do
	name="$(basename "$p")"
	if git -C "$SUB" apply --check "$p" 2>/dev/null; then
		git -C "$SUB" apply "$p"
		say "  ✓ $name"
	else
		say "  ✗ $name —— 打不上（上游改了对应的代码）"
		failed=1
	fi
done

# ── 5. 校验：所有 .py 能解析 ─────────────────────────────────
say "── 语法校验 ──"
PY="$(command -v python3.13 || command -v python3 || true)"
[ -n "$PY" ] || die "找不到 python3"
bad=0
while IFS= read -r f; do
	if ! "$PY" -c "import ast,sys; ast.parse(open(sys.argv[1],encoding='utf-8',errors='ignore').read())" "$f" 2>/dev/null; then
		say "  ✗ $f"
		bad=$((bad + 1))
	fi
done < <(find "$SUB" -name '*.py' -not -path '*/.git/*' -not -path '*/node_modules/*')
if [ "$bad" -gt 0 ]; then
	die "$bad 个文件有语法错误 —— 补丁没打全，先别用"
fi
say "  ✓ 全部通过"

say ""
if [ "$before" = "$after" ]; then
	say "✓ 已是最新（${after}）"
else
	say "✓ TailsLab 已更新：$before → $after"
fi
[ "$failed" = 0 ] || say "⚠ 有补丁没打上，看上面哪一条"
say ""
say "下一步：重新导出赛道（示例）："
say "  python3 -m venv tools/tailslab_venv && tools/tailslab_venv/bin/pip install numpy pillow tqdm"
say "  (cd tools/tailslab && ../tailslab_venv/bin/python run.py convert test/golden_corpus/NFS4_GT1.FRD --out /tmp/nfs_out/nfs4)"
say "  python3 tools/import_nfs_track.py --export /tmp/nfs_out/nfs4/NFS4_GT1.FRD \\"
say "      --out assets/nfs/nfs4_alpine --name nfs4_alpine --start 300 --slices 240"
exit 0
