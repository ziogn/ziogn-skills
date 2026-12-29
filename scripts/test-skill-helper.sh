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

real_mv=$(command -v mv)

have_pty=0
if command -v script >/dev/null 2>&1 && script -qec true /dev/null >/dev/null 2>&1; then
  have_pty=1
fi

panel_run() { # keys out home cwd script [env...]
  p_keys=$1
  p_out=$2
  p_home=$3
  p_cwd=$4
  p_script=$5
  shift 5
  set +e
  ( cd "$p_cwd" && printf '%b' "$p_keys" | env HOME="$p_home" "$@" script -qec "stty rows 24 cols 80; sh \"$p_script\" --panel" /dev/null ) > "$p_out" 2>&1
  set -e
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

# CLI 召回在落位失败时恢复旧目标，并保留之前的旧备份
RB="$TMP/rollback"
mkdir -p "$RB/repo/demo" "$RB/repo/demo-backup" "$RB/global/demo" "$RB/bin"
cat > "$RB/repo/demo/SKILL.md" <<'EOF'
---
name: demo
description: old-target
---
# old-target
EOF
cat > "$RB/repo/demo-backup/SKILL.md" <<'EOF'
---
name: demo
description: older-backup
---
# older-backup
EOF
cat > "$RB/global/demo/SKILL.md" <<'EOF'
---
name: demo
description: new
---
# new
EOF
cat > "$RB/bin/mv" <<EOF
#!/bin/sh
case \$1 in */.skill-helper-staging-demo-*/demo) case \$2 in */demo) echo 'simulated mv failure' >&2; exit 1 ;; esac ;; esac
exec "$real_mv" "\$@"
EOF
chmod +x "$RB/bin/mv"
run_with_code 7 "召回落位失败时退出 7" env PATH="$RB/bin:$PATH" sh "$HELPER" demo --recall --global --global-dir "$RB/global" --skills-dir "$RB/repo"
if grep -q 'old-target' "$RB/repo/demo/SKILL.md" && grep -q 'older-backup' "$RB/repo/demo-backup/SKILL.md" && ! find "$RB/repo" -maxdepth 1 -name '.skill-helper-*' | grep -q .; then
  ok "召回失败时恢复旧目标并保留旧备份"
else
  bad "召回失败时恢复旧目标并保留旧备份" "目标或备份内容不对，或残留临时目录"
fi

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

if [ "$have_pty" -eq 1 ]; then
  # 面板召回：备份写到仓库外 .skill-backups，不写仓库内 .backup；成功后提示保留
  PR="$TMP/panel-recall"
  mkdir -p "$PR/repo/scripts" "$PR/repo/demo" "$PR/home/.claude/skills/demo"
  cp "$HELPER" "$PR/repo/scripts/skill-helper.sh"
  cat > "$PR/repo/demo/SKILL.md" <<'EOF'
---
name: demo
description: repo
---
# repo
EOF
  cat > "$PR/home/.claude/skills/demo/SKILL.md" <<'EOF'
---
name: demo
description: external
---
# external
EOF
  panel_run 'R\r\r\033\033q' "$PR/out" "$PR/home" "$PR" "$PR/repo/scripts/skill-helper.sh" LC_ALL=C
  if grep -q 'description: external' "$PR/repo/demo/SKILL.md" && grep -q 'description: repo' "$PR/.skill-backups/demo/SKILL.md" && [ ! -e "$PR/repo/.backup" ]; then
    ok "面板召回备份到仓库外 .skill-backups，不写 .backup"
  else
    bad "面板召回备份到仓库外 .skill-backups，不写 .backup" "目标、备份或 .backup 状态不对"
  fi
  if grep -aq '已覆盖' "$PR/out"; then ok "面板召回成功提示保留"; else bad "面板召回成功提示保留" "输出中没有已覆盖提示"; fi

  # 面板导入校验失败：不落位、留在面板并显示校验错误
  PV="$TMP/panel-validate"
  mkdir -p "$PV/repo/scripts" "$PV/repo/other" "$PV/ext/badskill" "$PV/home/.claude"
  cp "$HELPER" "$PV/repo/scripts/skill-helper.sh"
  cat > "$PV/repo/other/SKILL.md" <<'EOF'
---
name: other
description: repo
---
# repo
EOF
  cat > "$PV/ext/badskill/SKILL.md" <<'EOF'
---
name: mismatch
description: bad
---
# bad
EOF
  panel_run 'I\rq' "$PV/out" "$PV/home" "$PV/ext" "$PV/repo/scripts/skill-helper.sh"
  if [ ! -e "$PV/repo/badskill" ] && grep -aq '校验失败' "$PV/out"; then
    ok "面板导入校验失败时拒绝落位并提示"
  else
    bad "面板导入校验失败时拒绝落位并提示" "目标被创建或没有校验失败提示"
  fi

  # 面板列表过滤不合规目录名与 -backup 备份
  PN="$TMP/panel-names"
  mkdir -p "$PN/repo/scripts" "$PN/repo/good" "$PN/repo/Bad_Name" "$PN/repo/bad--name" "$PN/repo/good-backup" "$PN/home/.claude"
  cp "$HELPER" "$PN/repo/scripts/skill-helper.sh"
  for n in good Bad_Name bad--name good-backup; do
    cat > "$PN/repo/$n/SKILL.md" <<EOF
---
name: $n
description: d
---
# x
EOF
  done
  panel_run 'q' "$PN/out" "$PN/home" "$PN" "$PN/repo/scripts/skill-helper.sh"
  if grep -aq 'good' "$PN/out" && ! grep -aq 'Bad_Name' "$PN/out" && ! grep -aq 'bad--name' "$PN/out" && ! grep -aq 'good-backup' "$PN/out"; then
    ok "面板隐藏不合规目录名和备份目录"
  else
    bad "面板隐藏不合规目录名和备份目录" "列表过滤结果不对"
  fi

  # 面板覆盖失败时恢复旧目标并清理临时目录
  PI="$TMP/panel-install-rollback"
  mkdir -p "$PI/repo/scripts" "$PI/repo/demo" "$PI/home/.claude/skills/demo" "$PI/bin"
  cp "$HELPER" "$PI/repo/scripts/skill-helper.sh"
  cat > "$PI/repo/demo/SKILL.md" <<'EOF'
---
name: demo
description: repo
---
# repo
EOF
  cat > "$PI/home/.claude/skills/demo/SKILL.md" <<'EOF'
---
name: demo
description: old
---
# old
EOF
  cat > "$PI/bin/mv" <<EOF
#!/bin/sh
case \$1 in */.skill-helper-panel-staging-demo-*/demo) case \$2 in */skills/demo) echo 'simulated panel mv failure' >&2; exit 1 ;; esac ;; esac
exec "$real_mv" "\$@"
EOF
  chmod +x "$PI/bin/mv"
  panel_run ' \r \rA\r\033\033q' "$PI/out" "$PI/home" "$PI" "$PI/repo/scripts/skill-helper.sh" LC_ALL=C.UTF-8 PATH="$PI/bin:$PATH"
  if grep -q 'description: old' "$PI/home/.claude/skills/demo/SKILL.md" && ! find "$PI/home/.claude/skills" -maxdepth 1 -name '.skill-helper-*' | grep -q . && grep -aq '落位失败' "$PI/out"; then
    ok "面板覆盖失败时恢复旧目标"
  else
    bad "面板覆盖失败时恢复旧目标" "旧目标未恢复、有残留或没有失败提示"
  fi
else
  printf 'skip - 未找到可用的 script 命令，跳过面板交互测试\n'
fi

printf '\n%d 通过, %d 失败\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
