#!/bin/sh
# 测试 scripts/skill-helper.sh 的安装、召回、打包与校验路径；只操作 mktemp 临时目录。
set -eu

HERE=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
HELPER="$HERE/skill-helper.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/skill-helper-test.XXXXXX")
trap 'rm -R "$TMP" 2>/dev/null || true' EXIT
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok %d - %s\n' "$pass" "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s: %s\n' "$1" "$2" >&2; }

run_with_code() {
  want=$1
  name=$2
  shift 2
  set +e
  out=$("$@" 2>&1)
  got=$?
  set -e
  if [ "$got" -eq "$want" ]; then
    ok "$name"
  else
    bad "$name" "期望 exit $want，实际 $got"
    printf '%s\n' "$out" >&2
  fi
}

SRC="$TMP/skills"
mkdir -p "$SRC/demo/scripts/__pycache__" "$SRC/broken" "$TMP/ws" "$TMP/global" "$TMP/share"

cat > "$SRC/demo/SKILL.md" <<'EOF'
---
name: demo
description: demo skill
---
# demo
EOF
printf 'echo hi\n' > "$SRC/demo/scripts/run.sh"
chmod +x "$SRC/demo/scripts/run.sh"
printf 'x\n' > "$SRC/demo/scripts/__pycache__/a.pyc"
printf 'x\n' > "$SRC/demo/.DS_Store"
cat > "$SRC/broken/SKILL.md" <<'EOF'
---
name: broken
description: missing closing delimiter
EOF

help_out=$(sh "$HELPER" --help)
case $help_out in
  *skill-helper.sh*) ok "帮助显示新名称" ;;
  *) bad "帮助显示新名称" "输出中没有 skill-helper.sh" ;;
esac
case $help_out in
  *sk-do.sh*) bad "帮助不再出现旧名" "仍出现 sk-do.sh" ;;
  *) ok "帮助不再出现旧名" ;;
esac

run_with_code 2 "拒绝 -backup 结尾的技能名" sh "$HELPER" demo-backup --global --global-dir "$TMP/global" --skills-dir "$SRC" --dry-run
run_with_code 4 "frontmatter 缺少结束分隔符时拒绝" sh "$HELPER" broken --workspace "$TMP/ws" --skills-dir "$SRC" --dry-run
run_with_code 3 "技能源目录不存在时退出 3" sh "$HELPER" demo --workspace "$TMP/ws" --skills-dir "$TMP/none" --dry-run

run_with_code 0 "安装预演成功" sh "$HELPER" demo --workspace "$TMP/ws" --skills-dir "$SRC" --dry-run
if [ ! -e "$TMP/ws/.agents/skills/demo" ]; then ok "预演不写入目标"; else bad "预演不写入目标" "目标已存在"; fi

run_with_code 0 "安装到工作区成功" sh "$HELPER" demo --workspace "$TMP/ws" --skills-dir "$SRC"
if [ -f "$TMP/ws/.agents/skills/demo/SKILL.md" ] && [ -x "$TMP/ws/.agents/skills/demo/scripts/run.sh" ]; then
  ok "安装后的文件与可执行位正确"
else
  bad "安装后的文件与可执行位正确" "目标文件缺失或权限不对"
fi

run_with_code 5 "目标已存在时默认拒绝覆盖" sh "$HELPER" demo --workspace "$TMP/ws" --skills-dir "$SRC"
run_with_code 0 "force 覆盖并备份" sh "$HELPER" demo --workspace "$TMP/ws" --skills-dir "$SRC" --force
if find "$TMP/ws/.agents/.skill-backups" -maxdepth 1 -type d -name 'demo-*' 2>/dev/null | grep -q .; then
  ok "覆盖时生成备份"
else
  bad "覆盖时生成备份" "备份目录为空"
fi

cp -R "$SRC/demo" "$TMP/global/demo"
run_with_code 0 "从全局召回到技能源目录" sh "$HELPER" demo --recall --global --global-dir "$TMP/global" --skills-dir "$SRC"
if [ -f "$SRC/demo-backup/SKILL.md" ] && [ -f "$SRC/demo/SKILL.md" ]; then
  ok "召回生成旧目录备份"
else
  bad "召回生成旧目录备份" "缺少 demo 或 demo-backup"
fi
printf '\nrecalled\n' >> "$TMP/global/demo/SKILL.md"
run_with_code 0 "重复召回替换旧备份" sh "$HELPER" demo --recall --global --global-dir "$TMP/global" --skills-dir "$SRC"
if grep -q recalled "$SRC/demo/SKILL.md" 2>/dev/null; then ok "召回更新了目标"; else bad "召回更新了目标" "目标未更新"; fi
if grep -q recalled "$SRC/demo-backup/SKILL.md" 2>/dev/null; then bad "旧备份被替换" "备份中出现了新内容"; else ok "旧备份被替换"; fi

run_with_code 0 "含排除文件的技能可以打包" sh "$HELPER" demo --zip --out "$TMP/share/demo.zip" --skills-dir "$SRC"
if [ -s "$TMP/share/demo.zip" ]; then ok "zip 归档已生成且非空"; else bad "zip 归档已生成且非空" "文件缺失或为空"; fi
if command -v unzip >/dev/null 2>&1; then
  if unzip -Z1 "$TMP/share/demo.zip" | grep -q '__pycache__'; then bad "zip 不含排除文件" "包含 __pycache__"; else ok "zip 不含排除文件"; fi
fi
run_with_code 5 "zip 归档已存在时默认拒绝覆盖" sh "$HELPER" demo --zip --out "$TMP/share/demo.zip" --skills-dir "$SRC"
run_with_code 0 "zip 加 force 可覆盖" sh "$HELPER" demo --zip --out "$TMP/share/demo.zip" --skills-dir "$SRC" --force

run_with_code 0 "含 .. 与 . 的输出路径可预演" sh "$HELPER" demo --zip --dry-run --out "$TMP/share/../share/./norm.zip" --skills-dir "$SRC"
norm_out=$(sh "$HELPER" demo --zip --dry-run --out "$TMP/share/../share/./norm.zip" --skills-dir "$SRC" 2>&1)
case $norm_out in
  *"$TMP/share/norm.zip"*) ok "输出路径已规范化" ;;
  *) bad "输出路径已规范化" "未找到 $TMP/share/norm.zip" ;;
esac

printf '\n%d 通过, %d 失败\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
