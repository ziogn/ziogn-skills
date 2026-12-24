#!/bin/sh
# skill-helper.sh — 安装本仓库技能到全局或指定工作区；把全局或指定工作区的技能召回到本仓库；打包成 zip 分享。
# 单文件，仅用 POSIX 命令；skills-ref 存在时调用，缺失则明确标注并降级为本地校验。
set -eu

REPO_ROOT=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)

skill=""
mode=""
ws_input=""
force=0
recall=0
dry=0
global_dir=""
backup_dir_opt=""
skills_dir_opt=""
out_path=""
no_opts=0
backup=""
target=""
stage=""
old_backup_tmp=""

say() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }

exists() { [ -e "$1" ] || [ -L "$1" ]; }

die() {
  code=$1
  shift
  err "错误: $*"
  err "结果: 失败 (exit $code)"
  exit "$code"
}

rollback() {
  if [ -n "$backup" ] && exists "$backup" && ! exists "$target"; then
    if mv "$backup" "$target"; then
      err "已回滚: 旧目录已恢复到 $target"
    else
      err "回滚失败，旧目录仍在: $backup"
    fi
  fi
}

cleanup() {
  rollback
  if [ -n "$old_backup_tmp" ] && exists "$old_backup_tmp"; then
    rm -R "$old_backup_tmp" 2>/dev/null || true
  fi
  if [ -n "$stage" ] && [ -d "$stage" ]; then
    rm -R "$stage" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

usage() {
cat <<'EOF'
skill-helper.sh — 安装本仓库技能、把外部技能召回到本仓库，或打包成 zip 分享
用法: scripts/skill-helper.sh <技能名> (--global | --workspace <路径> | --zip) [选项]
      scripts/skill-helper.sh <技能名> --recall (--global | --workspace <路径>) [选项]
选项: --skill <名> | --recall | --force | --dry-run | --out <文件> | --skills-dir <目录> | --global-dir <目录> | --backup-dir <目录> | --help

  scripts/skill-helper.sh build-goal-prompt --global                       # 全局安装
  scripts/skill-helper.sh build-goal-prompt --workspace ~/proj            # 装到工作区
  scripts/skill-helper.sh build-goal-prompt --global --force              # 覆盖，旧目录先备份
  scripts/skill-helper.sh build-goal-prompt --workspace ~/proj --dry-run  # 只预演
  scripts/skill-helper.sh build-goal-prompt --zip                         # 打包到 <repo>/dist/<名>.zip
  scripts/skill-helper.sh build-goal-prompt --zip --out ~/share/x.zip     # 指定归档路径

  scripts/skill-helper.sh some-skill --recall --global                    # 从全局召回到本仓库技能目录
  scripts/skill-helper.sh some-skill --recall --workspace ~/proj          # 从工作区召回
  scripts/skill-helper.sh some-skill --recall --global --dry-run          # 召回只预演

技能源目录（先命中先用）: --skills-dir > ${SKILL_HUB_SKILLS_DIR} > <repo>/skills/（存在时）> 仓库根（存在含 SKILL.md 的一级目录时）。
  技能名仅允许小写字母、数字、连字符，且不能以 -backup 结尾（该后缀保留给召回备份）。
全局目录（先命中先用）: --global-dir > ${SKILL_HUB_GLOBAL_DIR} > ${DSH_SKILLS_DIR} > ${DSH_HOME}/skills > ~/.dsh/skills > ~/.agents/skills；全不存在报错退出(8)。
工作区目录: ${SKILL_HUB_WORKSPACE_SKILLS_DIR} > <ws>/.agents/skills → <ws>/.dsh/skills → 创建 .agents/skills；全局覆盖用 --global-dir 或 SKILL_HUB_GLOBAL_DIR。
备份: 安装=<技能目录>/../.skill-backups/<名>-<时间戳>-<PID>（可用 --backup-dir 或 ${SKILL_HUB_BACKUP_DIR} 改备份根）；召回=技能源目录/<名>-backup（始终只保留一份，重复召回替换旧备份）；--zip 默认 <repo>/dist/<名>.zip，归档已存在需 --force。
方向: 不带 --recall 时 仓库 → 外部；带 --recall 时 外部 → 仓库，源仍是 --global 或 --workspace <路径>，不默认全局。
退出码: 0 成功 | 2 用法 | 3 技能源目录不存在 | 4 技能不存在或校验失败 | 5 目标/归档已存在 | 6 备份失败 | 7 复制/打包失败 | 8 落点未知
EOF
}

set_skill() {
  if [ -n "$skill" ] && [ "$skill" != "$1" ]; then
    die 2 "只能安装一个技能（已给 $skill，又给 $1）"
  fi
  skill=$1
}

abs_path() {
  p=$1
  case $p in
    /*) ;;
    *) p=$PWD/$p ;;
  esac
  tail=""
  while [ ! -d "$p" ]; do
    if [ "$p" = "/" ] || [ "$p" = "." ]; then break; fi
    b=${p##*/}
    if [ -z "$b" ]; then p=${p%/}; continue; fi
    tail=/$b$tail
    p=${p%/*}
    [ -n "$p" ] || p=/
  done
  base=$(CDPATH= cd -P "$p" 2>/dev/null && pwd -P) || base=$p
  old_ifs=$IFS
  set -f
  IFS=/
  for part in $tail; do
    case $part in
      ''|.) ;;
      ..) base=${base%/*}; [ -n "$base" ] || base=/ ;;
      *) base=${base%/}/$part ;;
    esac
  done
  IFS=$old_ifs
  set +f
  printf '%s\n' "$base"
}

# ---- 参数 ----
while [ "$#" -gt 0 ]; do
  if [ "$no_opts" -eq 1 ]; then
    set_skill "$1"
    shift
    continue
  fi
  case $1 in
    -h|--help) usage; exit 0 ;;
    --) no_opts=1 ;;
    -g|--global)
      [ -z "$mode" ] || [ "$mode" = global ] || die 2 "--global / --workspace / --zip 三者互斥"
      mode=global ;;
    -w|--workspace)
      [ "$#" -ge 2 ] || die 2 "--workspace 缺少路径参数"
      [ -z "$mode" ] || [ "$mode" = workspace ] || die 2 "--global / --workspace / --zip 三者互斥"
      mode=workspace
      ws_input=$2
      shift ;;
    --zip)
      [ -z "$mode" ] || [ "$mode" = zip ] || die 2 "--global / --workspace / --zip 三者互斥"
      mode=zip ;;
    --recall) recall=1 ;;
    --out)
      [ "$#" -ge 2 ] || die 2 "--out 缺少文件参数"
      out_path=$2
      shift ;;
    -f|--force) force=1 ;;
    -n|--dry-run) dry=1 ;;
    --skill)
      [ "$#" -ge 2 ] || die 2 "--skill 缺少技能名"
      set_skill "$2"
      shift ;;
    --global-dir)
      [ "$#" -ge 2 ] || die 2 "--global-dir 缺少目录参数"
      global_dir=$2
      shift ;;
    --skills-dir)
      [ "$#" -ge 2 ] || die 2 "--skills-dir 缺少目录参数"
      skills_dir_opt=$2
      shift ;;
    --backup-dir)
      [ "$#" -ge 2 ] || die 2 "--backup-dir 缺少目录参数"
      backup_dir_opt=$2
      shift ;;
    -*) die 2 "未知选项: $1（见 --help）" ;;
    *) set_skill "$1" ;;
  esac
  shift
done

[ -n "$skill" ] || die 2 "缺少技能名（位置参数或 --skill <名>）"
printf '%s' "$skill" | grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$' \
  || die 2 "技能名不合法: $skill（仅小写字母/数字/连字符）"
case $skill in
  *-backup) die 2 "技能名不能以 -backup 结尾（该后缀保留给召回备份）: $skill" ;;
esac
if [ "$recall" -eq 1 ]; then
  [ -n "$mode" ] || die 2 "召回必须指定源：--recall --global 或 --recall --workspace <路径>"
  [ "$mode" != zip ] || die 2 "--recall 不能与 --zip 一起用"
  [ -z "$backup_dir_opt" ] || die 2 "--backup-dir 不适用于 --recall（备份固定为技能源目录/<名>-backup）"
  [ "$force" -ne 1 ] || die 2 "--force 不适用于 --recall（同名技能总是先备份再覆盖）"
fi
[ -n "$mode" ] || die 2 "必须指定 --global、--workspace <路径> 或 --zip；本脚本不默认全局"
[ -z "$global_dir" ] || [ "$mode" = global ] || die 2 "--global-dir 只能与 --global 一起用"
[ -z "$out_path" ] || [ "$mode" = zip ] || die 2 "--out 只能与 --zip 一起用"
[ -z "$backup_dir_opt" ] || [ "$mode" != zip ] || die 2 "--backup-dir 不适用于 --zip"

WS_ROOT=""
if [ "$mode" = workspace ]; then
  [ -n "$ws_input" ] || die 2 "--workspace 路径为空"
  if WS_ROOT=$(CDPATH= cd "$ws_input" 2>/dev/null && pwd -P); then :; else
    die 2 "工作区不存在或不是目录: $ws_input"
  fi
fi

repo_has_direct_skill() {
  for d in "$REPO_ROOT"/*/; do
    [ -f "${d}SKILL.md" ] && return 0
  done
  return 1
}
if [ -n "$skills_dir_opt" ]; then
  SKILLS_SRC=$(abs_path "$skills_dir_opt"); SKILLS_RULE="flag:--skills-dir"
elif [ -n "${SKILL_HUB_SKILLS_DIR:-}" ]; then
  SKILLS_SRC=$(abs_path "$SKILL_HUB_SKILLS_DIR"); SKILLS_RULE="env:SKILL_HUB_SKILLS_DIR"
elif [ -d "$REPO_ROOT/skills" ]; then
  SKILLS_SRC="$REPO_ROOT/skills"; SKILLS_RULE="repo:skills/"
elif repo_has_direct_skill; then
  SKILLS_SRC="$REPO_ROOT"; SKILLS_RULE="repo:仓库根（技能位于仓库根）"
else
  SKILLS_SRC="$REPO_ROOT/skills"; SKILLS_RULE="repo:skills/（默认，未找到）"
fi
[ -d "$SKILLS_SRC" ] || die 3 "未确认: 技能源目录不存在: $SKILLS_SRC（规则: $SKILLS_RULE），无法安装或召回"
# ---- 校验 ----
# 列出目录下的技能名（跳过召回备份目录 <名>-backup）
list_skills() {
  for d in "$1"/*/; do
    [ -f "${d}SKILL.md" ] || continue
    n=${d%/}
    n=${n##*/}
    case $n in *-backup) continue ;; esac
    printf '%s ' "$n"
  done
}

# 校验技能目录：SKILL.md / frontmatter name / 官方工具（存在时）。失败即 die 4，成功写 validator。
validate_skill() {
  v_dir=$1
  v_name=$2
  v_md="$v_dir/SKILL.md"
  [ -f "$v_md" ] || die 4 "技能目录缺少 SKILL.md: $v_dir"
  v_fm=$(awk '
  BEGIN { open = 0; finished = 0; name_found = 0; name_val = "" }
  NR == 1 {
    sub(/\r$/, "")
    if ($0 !~ /^---[[:space:]]*$/) { print "NOFM"; finished = 1; exit }
    open = 1
    next
  }
  {
    sub(/\r$/, "")
    if (!open) exit
    if ($0 ~ /^---[[:space:]]*$/) {
      finished = 1
      if (name_found) print "NAME=" name_val
      else print "NONAME"
      exit
    }
    if (!name_found) {
      key = $0
      sub(/:.*/, "", key)
      if (key == "name") {
        name_val = $0
        sub(/^name:[[:space:]]*/, "", name_val)
        name_found = 1
      }
    }
  }
  END {
    if (!finished && open) print "NOEND"
    if (!finished && !open) print "NOFM"
  }
' "$v_md")
  case $v_fm in
    NAME=*) v_fm_name=${v_fm#NAME=} ;;
    NOFM) die 4 "$v_dir/SKILL.md 第一行不是 YAML frontmatter 起始 '---'" ;;
    NOEND) die 4 "$v_dir/SKILL.md 的 frontmatter 缺少结束 '---'" ;;
    *) die 4 "$v_dir/SKILL.md 的 frontmatter 缺少 name 字段" ;;
  esac
  v_fm_name=$(printf '%s' "$v_fm_name" | sed -e 's/\r$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  case $v_fm_name in
    \"*) v_fm_name=${v_fm_name#\"}; v_fm_name=${v_fm_name%\"} ;;
    \'*) v_fm_name=${v_fm_name#\'}; v_fm_name=${v_fm_name%\'} ;;
    *) v_fm_name=$(printf '%s' "$v_fm_name" | sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//') ;;
  esac
  [ -n "$v_fm_name" ] || die 4 "$v_dir/SKILL.md 的 name 为空"
  [ "$v_fm_name" = "$v_name" ] || die 4 "frontmatter name ($v_fm_name) 与目录名 ($v_name) 不一致: $v_dir"
  printf '%s' "$v_fm_name" | grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$' || die 4 "frontmatter name 不合规: $v_fm_name"
  case $v_fm_name in *-backup) die 4 "frontmatter name 不能以 -backup 结尾（该后缀保留给召回备份）: $v_fm_name" ;; esac
  [ "${#v_fm_name}" -le 64 ] || die 4 "frontmatter name 超过 64 字符: $v_fm_name"

  if command -v skills-ref >/dev/null 2>&1; then
    if v_ref_out=$(skills-ref validate "$v_dir" 2>&1); then
      validator="skills-ref 校验通过"
    else
      err "$v_ref_out"
      die 4 "skills-ref validate 未通过: $v_dir"
    fi
  else
    validator="skills-ref 缺失（未确认官方合规，仅本地校验）"
  fi
}

if [ "$recall" -eq 0 ]; then
  SRC="$SKILLS_SRC/$skill"
  [ -d "$SRC" ] || die 4 "技能不存在: $SRC（可用技能: $(list_skills "$SKILLS_SRC")）"
  validate_skill "$SRC" "$skill"
fi

# ---- 打包为 zip ----
count_zip_files() {
  find "$1" -type f ! -name '*.DS_Store' ! -name '*.pyc' ! -path '*__pycache__*' | wc -l | tr -d ' '
}

verify_copy() {
  vc_src=$1
  vc_dst=$2
  vc_src_files=$(find "$vc_src" -type f | wc -l | tr -d ' ')
  vc_dst_files=$(find "$vc_dst" -type f | wc -l | tr -d ' ')
  vc_src_exec=$(find "$vc_src" -type f -perm -u+x | wc -l | tr -d ' ')
  vc_dst_exec=$(find "$vc_dst" -type f -perm -u+x | wc -l | tr -d ' ')
  if [ "$vc_src_files" != "$vc_dst_files" ] || [ "$vc_src_exec" != "$vc_dst_exec" ] || [ ! -f "$vc_dst/SKILL.md" ]; then
    err "复制校验失败（文件 $vc_dst_files/$vc_src_files，可执行 $vc_dst_exec/$vc_src_exec）"
    return 1
  fi
  if ! diff -r "$vc_src" "$vc_dst" >/dev/null 2>&1; then
    err "复制内容校验失败: $vc_src → $vc_dst"
    return 1
  fi
  return 0
}

if [ "$mode" = zip ]; then
  if [ -n "$out_path" ]; then
    OUT=$(abs_path "$out_path"); OUT_RULE="flag:--out"
  else
    OUT="$REPO_ROOT/dist/$skill.zip"; OUT_RULE='default:<repo>/dist/<名>.zip'
  fi
  out_existed=0
  exists "$OUT" && out_existed=1 || true
  zip_src_files=$(count_zip_files "$SRC")

  if [ "$dry" -eq 1 ]; then
    say "打包预演 / dry-run: 未写入任何文件"
    say "  归档 archive: $OUT"
    say "    规则 rule : $OUT_RULE"
    say "  内容 files  : $zip_src_files 个文件（已排除 .DS_Store / __pycache__ / *.pyc）"
    say "  覆盖 force  : $([ "$out_existed" -eq 1 ] && echo '是（将替换旧 zip）' || echo '否，归档不存在')"
    say "  校验 check  : $validator"
    say "  状态 status : 预演（未写入，exit 0）"
    exit 0
  fi

  if [ "$out_existed" -eq 1 ] && [ "$force" -ne 1 ]; then
    err "错误: 归档已存在，默认拒绝覆盖: $OUT"
    err "提示: 确认覆盖请加 --force，或用 --out 换个路径。"
    err "结果: 失败 (exit 5)"
    exit 5
  fi

  command -v zip >/dev/null 2>&1 || die 7 "找不到 zip 命令，无法打包"
  out_dir=$(dirname "$OUT")
  mkdir -p "$out_dir" || die 7 "无法创建输出目录: $out_dir"
  tmp="$OUT.tmp.$$"
  if ! ( cd "$SKILLS_SRC" && zip -r -q "$tmp" "$skill" -x '*.DS_Store' -x '*__pycache__*' -x '*.pyc' ); then
    rm -f "$tmp"
    die 7 "打包失败（源未改动）: $SRC"
  fi
  if command -v unzip >/dev/null 2>&1; then
    if ! unzip -t -qq "$tmp" >/dev/null 2>&1; then
      rm -f "$tmp"
      die 7 "归档完整性校验失败: $tmp"
    fi
    zip_files=$(unzip -Z1 "$tmp" | grep -v '/$' | wc -l | tr -d ' ')
    if [ "$zip_files" != "$zip_src_files" ]; then
      rm -f "$tmp"
      die 7 "归档文件数不符: $zip_files/$zip_src_files"
    fi
    check="unzip -t 通过（$zip_files 个文件）；$validator"
  else
    check="unzip 缺失（未确认完整性，仅生成归档）；$validator"
  fi
  if ! mv "$tmp" "$OUT"; then
    rm -f "$tmp"
    die 7 "无法写入归档: $OUT"
  fi

  size=$(wc -c < "$OUT" | tr -d ' ')
  sha=""
  if command -v sha256sum >/dev/null 2>&1; then
    sha=$(sha256sum "$OUT" | sed 's/ .*//')
  fi
  say "结果 / result"
  say "  源 source   : $SRC"
  say "  归档 archive: $OUT"
  say "    规则 rule : $OUT_RULE"
  say "  大小 size   : $size 字节"
  say "  覆盖 force  : $([ "$out_existed" -eq 1 ] && echo '是' || echo '否，归档原不存在')"
  say "  校验 check  : $check"
  if [ -n "$sha" ]; then
    say "  SHA256      : $sha"
  fi
  say "  分享提示    : 对方解压后把 $skill/ 放进其 .agents/skills/ 即可"
  say "  状态 status : 已打包（exit 0）"
  exit 0
fi

# ---- 落点解析 ----
GLOBAL_BASE=""
GLOBAL_RULE=""
global_ok=0
if [ -n "$global_dir" ]; then
  GLOBAL_BASE=$(abs_path "$global_dir"); GLOBAL_RULE="flag:--global-dir"
elif [ -n "${SKILL_HUB_GLOBAL_DIR:-}" ]; then
  GLOBAL_BASE=$(abs_path "${SKILL_HUB_GLOBAL_DIR}"); GLOBAL_RULE="env:SKILL_HUB_GLOBAL_DIR"
elif [ -n "${DSH_SKILLS_DIR:-}" ] && [ -d "$DSH_SKILLS_DIR" ]; then
  GLOBAL_BASE=$(abs_path "$DSH_SKILLS_DIR"); GLOBAL_RULE="env:DSH_SKILLS_DIR"
elif [ -n "${DSH_HOME:-}" ] && [ -d "$DSH_HOME/skills" ]; then
  GLOBAL_BASE="$DSH_HOME/skills"; GLOBAL_RULE='dsh-home:$DSH_HOME/skills'
elif [ -d "$HOME/.dsh/skills" ]; then
  GLOBAL_BASE="$HOME/.dsh/skills"; GLOBAL_RULE='home:~/.dsh/skills'
elif [ -d "$HOME/.agents/skills" ]; then
  GLOBAL_BASE="$HOME/.agents/skills"; GLOBAL_RULE='home:~/.agents/skills'
fi
[ -n "$GLOBAL_BASE" ] && global_ok=1

WS_BASE=""
WS_RULE=""
if [ "$mode" = workspace ]; then
  if [ -n "${SKILL_HUB_WORKSPACE_SKILLS_DIR:-}" ]; then
    WS_BASE=$(abs_path "$SKILL_HUB_WORKSPACE_SKILLS_DIR"); WS_RULE="env:SKILL_HUB_WORKSPACE_SKILLS_DIR"
  elif [ -d "$WS_ROOT/.agents/skills" ]; then
    WS_BASE="$WS_ROOT/.agents/skills"; WS_RULE="workspace:.agents/skills（已存在）"
  elif [ -d "$WS_ROOT/.dsh/skills" ]; then
    WS_BASE="$WS_ROOT/.dsh/skills"; WS_RULE="workspace:.dsh/skills（已存在）"
  else
    WS_BASE="$WS_ROOT/.agents/skills"; WS_RULE="workspace:.agents/skills（默认，将创建）"
  fi
fi

say "落点解析 / resolution"
say "  仓库根 repo : $REPO_ROOT"
say "  技能源 skills: $SKILLS_SRC"
say "    规则 rule : $SKILLS_RULE"
if [ "$recall" -eq 1 ]; then
  say "  方向 dir    : 召回（外部技能 → 本仓库技能目录）"
else
  say "  源 source   : $SRC"
fi
if [ "$global_ok" -eq 1 ]; then
  say "  全局 global : $GLOBAL_BASE"
  say "    规则 rule : $GLOBAL_RULE"
else
  say "  全局 global : <未解析>"
  say "    规则 rule : 候选全部不存在（--global-dir / \$SKILL_HUB_GLOBAL_DIR / \$DSH_SKILLS_DIR / \$DSH_HOME/skills / ~/.dsh/skills / ~/.agents/skills）"
fi
if [ "$mode" = workspace ]; then
  say "  工作区 ws   : $WS_BASE"
  say "    规则 rule : $WS_RULE"
else
  say "  工作区 ws   : <未指定 --workspace；给出后才解析>"
  say "    规则 rule : <ws>/.agents/skills（优先）→ <ws>/.dsh/skills → 创建 <ws>/.agents/skills"
fi

# ---- 召回：外部技能 → 本仓库技能目录 ----
if [ "$recall" -eq 1 ]; then
  if [ "$mode" = global ]; then
    [ "$global_ok" -eq 1 ] || die 8 "无法判定全局技能目录：没有任何候选存在。请用 --global-dir 或 SKILL_HUB_GLOBAL_DIR 指定。"
    RECALL_BASE=$GLOBAL_BASE
    RECALL_RULE=$GLOBAL_RULE
  else
    RECALL_BASE=$WS_BASE
    RECALL_RULE=$WS_RULE
  fi
  [ -d "$RECALL_BASE" ] || die 4 "召回源目录不存在: $RECALL_BASE（规则: $RECALL_RULE）"
  SRC="$RECALL_BASE/$skill"
  DEST="$SKILLS_SRC/$skill"

  [ -d "$SRC" ] || die 4 "源技能不存在: $SRC（该目录下可用技能: $(list_skills "$RECALL_BASE")）"
  s_real=$(CDPATH= cd -P "$SRC" && pwd)
  d_real=$(CDPATH= cd -P "$SKILLS_SRC" && pwd)
  d_real="$d_real/$skill"
  [ "$s_real" = "$d_real" ] && die 2 "源与目标是同一目录，拒绝召回: $SRC"
  validate_skill "$SRC" "$skill"

  BACKUP="$SKILLS_SRC/$skill-backup"
  existed=0
  exists "$DEST" && existed=1 || true
  stale_backup=0
  exists "$BACKUP" && stale_backup=1 || true

  if [ "$dry" -eq 1 ]; then
    say "召回预演 / dry-run: 未写入任何文件"
    say "  源 source   : $SRC"
    say "    规则 rule : $RECALL_RULE"
    say "  目标 target : $DEST"
    if [ "$existed" -eq 1 ]; then
      say "  备份 backup : $BACKUP"
      if [ "$stale_backup" -eq 1 ]; then
        say "    旧备份    : 已存在，本次将被替换（始终只保留一份）"
      fi
    else
      say "  备份 backup : 无（目标不存在）"
    fi
    say "  校验 check  : $validator"
    say "  状态 status : 预演（未写入，exit 0）"
    exit 0
  fi

  mkdir -p "$SKILLS_SRC" || die 7 "无法创建本仓库技能目录: $SKILLS_SRC"

  if [ "$existed" -eq 1 ]; then
    if [ "$stale_backup" -eq 1 ]; then
      old_backup_tmp="$SKILLS_SRC/.skill-helper-oldbackup-$skill-$$"
      mv "$BACKUP" "$old_backup_tmp" || die 6 "无法挪走旧备份（目标未改动）: $BACKUP"
    fi
    target=$DEST
    backup=$BACKUP
    if ! mv "$DEST" "$BACKUP"; then
      if [ -n "$old_backup_tmp" ]; then mv "$old_backup_tmp" "$BACKUP"; fi
      backup=""
      die 6 "备份失败，目标未改动: $DEST"
    fi
    if [ -n "$old_backup_tmp" ]; then
      rm -R "$old_backup_tmp" || err "警告: 旧备份残留: $old_backup_tmp"
      old_backup_tmp=""
    fi
  fi

  stage="$SKILLS_SRC/.skill-helper-staging-$skill-$$"
  mkdir -p "$stage" || { rollback; die 7 "无法创建暂存目录: $stage"; }

  if ! cp -R -p "$SRC" "$stage/$skill"; then
    rm -R "$stage" 2>/dev/null || true
    rollback
    die 7 "复制失败（源未改动）: $SRC"
  fi

  if ! verify_copy "$SRC" "$stage/$skill"; then
    rm -R "$stage" 2>/dev/null || true
    rollback
    die 7 "复制校验失败: $SRC"
  fi

  if ! mv "$stage/$skill" "$DEST"; then
    rm -R "$stage" 2>/dev/null || true
    rollback
    die 7 "落位失败: $DEST"
  fi
  rmdir "$stage" 2>/dev/null || true

  say "结果 / result"
  say "  源 source   : $SRC"
  say "    规则 rule : $RECALL_RULE"
  say "  目标 target : $DEST"
  say "  备份 backup : $([ "$existed" -eq 1 ] && echo "$BACKUP" || echo '无，目标原不存在')"
  say "  校验 check  : $validator"
  say "  提示 note   : 备份目录在技能源目录内（$SKILLS_SRC/<名>-backup），name 与目录名不一致，不可再被安装或召回；下次召回同名技能会替换它"
  say "  状态 status : 已召回（exit 0）"
  exit 0
fi

if [ "$mode" = global ]; then
  [ "$global_ok" -eq 1 ] || die 8 "无法判定全局技能目录：没有任何候选存在。请用 --global-dir 或 SKILL_HUB_GLOBAL_DIR 指定。"
  ACTIVE_BASE=$GLOBAL_BASE
  ACTIVE_RULE=$GLOBAL_RULE
  ACTIVE_MODE=global
else
  ACTIVE_BASE=$WS_BASE
  ACTIVE_RULE=$WS_RULE
  ACTIVE_MODE=workspace
fi
target="$ACTIVE_BASE/$skill"

if [ -d "$target" ]; then
  t_real=$(CDPATH= cd -P "$target" && pwd)
  s_real=$(CDPATH= cd -P "$SRC" && pwd)
  [ "$t_real" = "$s_real" ] && die 2 "目标与源是同一目录，拒绝操作: $target"
fi

existed=0
exists "$target" && existed=1 || true

if [ "$existed" -eq 1 ] && [ "$force" -ne 1 ]; then
  err "错误: 目标已存在，默认拒绝覆盖: $target"
  err "提示: 确认覆盖请加 --force；旧目录会先备份再替换，不会直接删除。"
  err "结果: 失败 (exit 5)"
  exit 5
fi

backup_root=${backup_dir_opt:-${SKILL_HUB_BACKUP_DIR:-}}
[ -n "$backup_root" ] || backup_root="$(dirname "$ACTIVE_BASE")/.skill-backups"
backup_root=$(abs_path "$backup_root")
stamp=$(date +%Y%m%d-%H%M%S)
backup="$backup_root/$skill-$stamp-$$"

if [ "$dry" -eq 1 ]; then
  say "预演 / dry-run: 未写入任何文件"
  if [ "$existed" -eq 1 ]; then
    say "  将备份 backup: $backup"
  fi
  say "结果 / result"
  say "  目标 target : $target"
  say "  模式 mode   : $ACTIVE_MODE（$ACTIVE_RULE）"
  say "  覆盖 force  : $([ "$existed" -eq 1 ] && echo '是（先备份）' || echo '否，目标不存在')"
  say "  备份 backup : $([ "$existed" -eq 1 ] && echo "$backup" || echo '无')"
  say "  校验 check  : $validator"
  say "  状态 status : 预演（未写入，exit 0）"
  exit 0
fi

mkdir -p "$ACTIVE_BASE" || die 7 "无法创建目标技能目录: $ACTIVE_BASE"

if [ "$existed" -eq 1 ]; then
  mkdir -p "$backup_root" || die 6 "无法创建备份目录: $backup_root"
  if ! mv "$target" "$backup"; then
    die 6 "备份失败，目标未改动: $target"
  fi
fi

stage="$ACTIVE_BASE/.skill-helper-staging-$skill-$$"
mkdir -p "$stage" || { rollback; die 7 "无法创建暂存目录: $stage"; }

if ! cp -R -p "$SRC" "$stage/$skill"; then
  rm -R "$stage" 2>/dev/null || true
  rollback
  die 7 "复制失败（源未改动）: $SRC"
fi

if ! verify_copy "$SRC" "$stage/$skill"; then
  rm -R "$stage" 2>/dev/null || true
  rollback
  die 7 "复制校验失败: $SRC"
fi

if ! mv "$stage/$skill" "$target"; then
  rm -R "$stage" 2>/dev/null || true
  rollback
  die 7 "落位失败: $target"
fi
rmdir "$stage" 2>/dev/null || true

say "结果 / result"
say "  源 source   : $SRC"
say "  目标 target : $target"
say "  模式 mode   : $ACTIVE_MODE（$ACTIVE_RULE）"
say "  覆盖 force  : $([ "$existed" -eq 1 ] && echo '是' || echo '否，目标原不存在')"
say "  备份 backup : $([ -n "$backup" ] && exists "$backup" && echo "$backup" || echo '无')"
say "  校验 check  : $validator"
say "  状态 status : 已安装（exit 0）"
exit 0
