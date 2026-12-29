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
panel=0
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
  if [ "${PANEL_ACTIVE:-0}" = 1 ]; then
    stty "${PANEL_STTY:-}" 2>/dev/null || true
    printf '\033[?25h\033[0m\n'
    PANEL_ACTIVE=0
  fi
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
      scripts/skill-helper.sh --panel                               # 进入终端交互面板
选项: --skill <名> | --recall | --force | --dry-run | --out <文件> | --skills-dir <目录> | --global-dir <目录> | --backup-dir <目录> | --help | --panel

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
    --panel) panel=1 ;;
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

# ---- 终端面板（--panel） ----
p_nl='
'
P_APPS_RAW='claude code|/home/ziogn/.claude
deepseek harness|/home/ziogn/.dsh
workbuddy|/home/ziogn/.workbuddy
codex|/home/ziogn/.codex
gemini|/home/ziogn/.gemini
grok|/home/ziogn/.grok
openCode|/home/ziogn/.config/opencode
openClaw|/home/ziogn/.openclaw
hermes|/home/ziogn/.hermes
pi|/home/ziogn/.pi/agent
minimax code|/home/ziogn/.minimax
kimi code|/home/ziogn/.kimi-code
oh my pi|/home/ziogn/.omp/agent
copilot|/home/ziogn/.copilot
codebuddy|/home/ziogn/.codebuddy
zcode|/home/ziogn/.zcode
qoder-cn|/home/ziogn/.qoder-cn
share-agent|/home/ziogn/.agents'

p_repo_has_direct_skill() {
  for p_rh_d in "$REPO_ROOT"/*/; do
    [ -f "${p_rh_d}SKILL.md" ] && return 0
  done
  return 1
}

p_color_init() {
  if [ -n "${NO_COLOR:-}" ] || [ -z "${TERM:-}" ] || [ "$TERM" = dumb ]; then
    P_COLOR=0
  else
    P_COLOR=1
  fi
  P_S_RESET=''
  P_S_TITLE=''
  P_S_SEL=''
  P_S_OK=''
  P_S_DIM=''
  P_S_MSG=''
  P_S_FOOT=''
  if [ "$P_COLOR" -eq 1 ]; then
    P_S_RESET=$(printf '\033[0m')
    P_S_TITLE=$(printf '\033[1;36m')
    P_S_SEL=$(printf '\033[1;37;44m')
    P_S_OK=$(printf '\033[32m')
    P_S_DIM=$(printf '\033[2m')
    P_S_MSG=$(printf '\033[1;33m')
    P_S_FOOT=$(printf '\033[7m')
  fi
}

p_fit() {
  p_ft_s=$1
  p_ft_w=$2
  case $p_ft_w in ''|*[!0-9]*) p_ft_w=80 ;; esac
  printf '%s\n' "$p_ft_s" | awk -v max="$p_ft_w" '
    function cw(c) { return (c ~ /[　-鿿＀-￯]/) ? 2 : 1 }
    {
      s = $0; out = ""; cur = 0; trunc = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1); w = cw(c)
        if (cur + w > max) { trunc = 1; break }
        out = out c; cur += w
      }
      if (trunc && max >= 1) {
        while (cur > max - 1 && length(out) > 0) {
          last = substr(out, length(out), 1)
          cur -= cw(last)
          out = substr(out, 1, length(out) - 1)
        }
        out = out "…"; cur += 1
      }
      while (cur < max) { out = out " "; cur += 1 }
      print out
    }'
}

p_title_bar() {
  printf '%s\n' "$1" | awk -v cols="$P_COLS" '
    function cw(c) { return (c ~ /[　-鿿＀-￯]/) ? 2 : 1 }
    function clip(s, max,   out, cur, i, c, w, trunc, last) {
      out = ""; cur = 0; trunc = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1); w = cw(c)
        if (cur + w > max) { trunc = 1; break }
        out = out c; cur += w
      }
      if (trunc && max >= 1) {
        while (cur > max - 1 && length(out) > 0) {
          last = substr(out, length(out), 1)
          cur -= cw(last)
          out = substr(out, 1, length(out) - 1)
        }
        out = out "…"
      }
      return out
    }
    {
      t = clip($0, cols - 4); tw = 0
      for (i = 1; i <= length(t); i++) tw += cw(substr(t, i, 1))
      fill = cols - 3 - tw; if (fill < 0) fill = 0
      line = "❯ " t " "
      for (i = 0; i < fill; i++) line = line "─"
      print line
    }'
}

p_row() {
  p_rw=$(p_fit "  $1" "$P_COLS")
  p_buf_add "$p_rw"
}

p_row_sel() {
  p_rw=$(p_fit "▸ $1" "$P_COLS")
  p_buf_add "$P_S_SEL$p_rw"
}

p_row_ok() {
  p_rw=$(p_fit "  $1" "$P_COLS")
  p_buf_add "$P_S_OK$p_rw"
}

p_row_dim() {
  p_rw=$(p_fit "  $1" "$P_COLS")
  p_buf_add "$P_S_DIM$p_rw"
}

p_row_empty() {
  p_rw=$(p_fit "  $1" "$P_COLS")
  p_buf_add "$P_S_DIM$p_rw"
}

p_buf_add() {
  P_BUF="${P_BUF}$1$p_nl"
  P_BUF_N=$((P_BUF_N + 1))
}

p_clear() { printf '\033[H\033[2J'; }

p_frame_begin() {
  p_fb_size=$(stty size 2>/dev/null || printf '24 80')
  p_fb_rows=${p_fb_size%% *}
  p_fb_cols=${p_fb_size#* }
  case $p_fb_rows in ''|*[!0-9]*) p_fb_rows=24 ;; esac
  case $p_fb_cols in ''|*[!0-9]*) p_fb_cols=80 ;; esac
  [ "$p_fb_rows" -ge 6 ] || p_fb_rows=6
  [ "$p_fb_cols" -ge 24 ] || p_fb_cols=24
  P_ROWS=$p_fb_rows
  P_COLS=$p_fb_cols
  P_AVAIL=$((P_ROWS - 3))
  [ "$P_AVAIL" -ge 1 ] || P_AVAIL=1
  p_fb_new=0
  if [ "${P_PREV_ROWS:-}" != "$P_ROWS" ] || [ "${P_PREV_COLS:-}" != "$P_COLS" ]; then
    p_fb_new=1
  fi
  P_PREV_ROWS=$P_ROWS
  P_PREV_COLS=$P_COLS
  if [ "$p_fb_new" -eq 1 ]; then
    p_clear
    P_REDRAW=1
  fi
  printf '\033[?25l'
  P_BUF=""
  P_BUF_N=0
  p_fb_title=$(p_title_bar "$1")
  p_buf_add "$P_S_TITLE$p_fb_title"
}

p_frame_end() {
  while [ "$P_BUF_N" -lt "$((P_ROWS - 2))" ]; do
    p_buf_add ""
  done
  if [ -n "$P_MSG" ]; then
    p_fe_msg=$(p_fit "● $P_MSG" "$P_COLS")
    p_buf_add "$P_S_MSG$p_fe_msg"
  else
    p_buf_add ""
  fi
  p_fe_keys=$(p_fit " $1" "$P_COLS")
  p_buf_add "$P_S_FOOT$p_fe_keys"
  p_ff_left=$P_BUF
  p_ff_i=0
  while [ "$p_ff_i" -lt "$P_ROWS" ]; do
    p_ff_i=$((p_ff_i + 1))
    p_ff_line=${p_ff_left%%"$p_nl"*}
    case $p_ff_left in
      *"$p_nl"*) p_ff_left=${p_ff_left#*"$p_nl"} ;;
      *) p_ff_left="" ;;
    esac
    p_ff_prev=$(printf '%s\n' "$P_PREV" | sed -n "${p_ff_i}p")
    if [ "$P_REDRAW" -eq 1 ] || [ "$p_ff_line" != "$p_ff_prev" ]; then
      printf '\033[%d;1H\033[K%s\033[0m' "$p_ff_i" "$p_ff_line"
    fi
  done
  P_PREV=$P_BUF
  P_REDRAW=0
  printf '\033[%d;1H' "$P_ROWS"
}

p_line() { printf '%s\n' "$1" | sed -n "${2}p"; }

p_count_lines() { printf '%s\n' "$1" | grep -c . || true; }

p_window() {
  p_w_cnt=$1
  p_w_cur=$2
  p_w_av=$3
  p_w_ws=0
  if [ "$p_w_cnt" -gt "$p_w_av" ]; then
    p_w_ws=$((p_w_cur - p_w_av + 1))
    [ "$p_w_ws" -lt 0 ] && p_w_ws=0
    p_w_mx=$((p_w_cnt - p_w_av))
    [ "$p_w_ws" -gt "$p_w_mx" ] && p_w_ws=$p_w_mx
  fi
  P_WSTART=$p_w_ws
}

p_read_key() {
  p_rk_c=$(dd bs=1 count=1 2>/dev/null; printf '\037')
  p_rk_c=${p_rk_c%?}
  if [ -z "$p_rk_c" ]; then PKEY=EOF; return; fi
  case $p_rk_c in
    "$p_nl"|"$(printf '\r')") PKEY=ENTER; return ;;
    "$(printf '\033')")
      stty min 0 time 1 2>/dev/null || true
      p_rk_c2=$(dd bs=1 count=1 2>/dev/null; printf '\037')
      p_rk_c2=${p_rk_c2%?}
      stty min 1 time 0 2>/dev/null || true
      if [ "$p_rk_c2" = "[" ]; then
        p_rk_c3=$(dd bs=1 count=1 2>/dev/null; printf '\037')
        p_rk_c3=${p_rk_c3%?}
        case $p_rk_c3 in
          A) PKEY=UP ;;
          B) PKEY=DOWN ;;
          *) PKEY=OTHER ;;
        esac
      else
        PKEY=ESC
      fi
      return ;;
  esac
  case $p_rk_c in
    a|b|c|d|e|f|g|h|i|j|k|l|m|n|o|p|q|r|s|t|u|v|w|x|y|z)
      PKEY=$(printf '%s' "$p_rk_c" | tr 'a-z' 'A-Z') ;;
    *) PKEY=$p_rk_c ;;
  esac
}

p_prompt_path() {
  stty "$PANEL_STTY" 2>/dev/null || true
  printf '\033[%d;1H\033[K%s跳转到路径: %s\033[?25h' "$((P_ROWS - 1))" "$P_S_MSG" "$P_S_RESET"
  p_pp_in=""
  IFS= read -r p_pp_in || p_pp_in=""
  stty -echo -icanon min 1 time 0 2>/dev/null || true
  printf '\033[?25l'
  P_REDRAW=1
  P_PATH_INPUT=$p_pp_in
}

p_list_skill_dirs() {
  for p_ls_d in "$1"/*/; do
    [ -d "$p_ls_d" ] || continue
    [ -f "${p_ls_d}SKILL.md" ] || continue
    p_ls_n=${p_ls_d%/}
    p_ls_n=${p_ls_n##*/}
    case $p_ls_n in *-backup) continue ;; esac
    printf '%s\n' "$p_ls_n"
  done | sort
}

p_list_dirs() {
  for p_ld_d in "$1"/*/ "$1"/.[!.]*/ "$1"/..?*/; do
    [ -d "$p_ld_d" ] || continue
    p_ld_n=${p_ld_d%/}
    p_ld_n=${p_ld_n##*/}
    printf '%s\n' "$p_ld_n"
  done | sort
}

p_apps_build() {
  p_ab_inst=""
  p_ab_uninst=""
  p_ab_rest="${P_APPS_RAW}${p_nl}"
  while [ -n "$p_ab_rest" ]; do
    p_ab_line=${p_ab_rest%%"$p_nl"*}
    p_ab_rest=${p_ab_rest#*"$p_nl"}
    p_ab_path=${p_ab_line#*|}
    if [ -d "$p_ab_path" ]; then
      p_ab_inst="${p_ab_inst}${p_ab_line}${p_nl}"
    else
      p_ab_uninst="${p_ab_uninst}${p_ab_line}${p_nl}"
    fi
  done
  P_APPS_LIST="${p_ab_inst}${p_ab_uninst}"
}

p_skill_mark() {
  if ! exists "$P_SKILLS/$1"; then
    printf 'new'
    return
  fi
  if diff -r "$2" "$P_SKILLS/$1" >/dev/null 2>&1; then
    printf ''
  else
    printf 'modify'
  fi
}

p_skill_kind() {
  if [ -L "$1" ]; then
    printf '软链'
  else
    printf '文件'
  fi
}

p_link_in_repo() {
  [ -L "$1" ] || return 1
  p_lr_real=$(CDPATH= cd -P "$1" 2>/dev/null && pwd -P) || p_lr_real=""
  if [ -z "$p_lr_real" ]; then
    p_lr_real=$(readlink -f "$1" 2>/dev/null || true)
  fi
  [ -n "$p_lr_real" ] || return 1
  p_lr_repo=$(CDPATH= cd -P "${P_REPO:-$REPO_ROOT}" 2>/dev/null && pwd -P) || p_lr_repo=${P_REPO:-$REPO_ROOT}
  [ "$p_lr_real" = "$p_lr_repo" ] && return 0
  case $p_lr_real in "$p_lr_repo"/*) return 0 ;; esac
  return 1
}

p_import_new() {
  p_in_src=$1
  p_in_name=$2
  p_in_dst="$P_SKILLS/$p_in_name"
  if exists "$p_in_dst"; then
    P_MSG="仓库已存在同名 skill，拒绝导入: $p_in_name"
    return 0
  fi
  if ! mkdir -p "$P_SKILLS" 2>/dev/null; then
    P_MSG="无法创建技能目录: $P_SKILLS"
    return 0
  fi
  p_in_stage="$P_SKILLS/.skill-helper-panel-staging-$p_in_name-$$"
  rm -R "$p_in_stage" 2>/dev/null || true
  if ! mkdir -p "$p_in_stage"; then
    P_MSG="无法创建暂存目录: $p_in_stage"
    return 0
  fi
  if ! cp -R -p "$p_in_src" "$p_in_stage/$p_in_name"; then
    rm -R "$p_in_stage" 2>/dev/null || true
    P_MSG="复制失败: $p_in_src"
    return 0
  fi
  if ! mv "$p_in_stage/$p_in_name" "$p_in_dst"; then
    rm -R "$p_in_stage" 2>/dev/null || true
    P_MSG="落位失败: $p_in_dst"
    return 0
  fi
  rmdir "$p_in_stage" 2>/dev/null || true
  P_MSG="已导入: $p_in_name -> $p_in_dst"
}

p_import_modify() {
  p_im_src=$1
  p_im_name=$2
  p_im_dst="$P_SKILLS/$p_im_name"
  p_im_bak="$P_BACKUP_DIR/$p_im_name"
  if ! mkdir -p "$P_BACKUP_DIR" 2>/dev/null; then
    P_MSG="无法创建备份目录: $P_BACKUP_DIR"
    return 0
  fi
  p_im_stage="$P_SKILLS/.skill-helper-panel-staging-$p_im_name-$$"
  rm -R "$p_im_stage" 2>/dev/null || true
  if ! mkdir -p "$p_im_stage"; then
    P_MSG="无法创建暂存目录: $p_im_stage"
    return 0
  fi
  if ! cp -R -p "$p_im_src" "$p_im_stage/$p_im_name"; then
    rm -R "$p_im_stage" 2>/dev/null || true
    P_MSG="复制失败: $p_im_src"
    return 0
  fi
  if exists "$p_im_bak" && ! rm -R "$p_im_bak"; then
    rm -R "$p_im_stage" 2>/dev/null || true
    P_MSG="无法替换旧备份: $p_im_bak"
    return 0
  fi
  if ! mv "$p_im_dst" "$p_im_bak"; then
    rm -R "$p_im_stage" 2>/dev/null || true
    P_MSG="备份失败，目标未改动: $p_im_dst"
    return 0
  fi
  if ! mv "$p_im_stage/$p_im_name" "$p_im_dst"; then
    mv "$p_im_bak" "$p_im_dst" 2>/dev/null || true
    rm -R "$p_im_stage" 2>/dev/null || true
    P_MSG="落位失败，已恢复原目录: $p_im_dst"
    return 0
  fi
  rmdir "$p_im_stage" 2>/dev/null || true
  P_MSG="已覆盖: $p_im_name（旧目录备份到 $p_im_bak）"
}

p_do_recall() {
  p_dr_src=$1
  p_dr_name=$2
  if exists "$P_SKILLS/$p_dr_name"; then
    p_import_modify "$p_dr_src" "$p_dr_name"
  else
    p_import_new "$p_dr_src" "$p_dr_name"
  fi
}

p_trash_one() {
  p_tn_name=$1
  if ! mkdir -p "$P_TRASH" 2>/dev/null; then
    P_MSG="无法创建回收站: $P_TRASH"
    return 0
  fi
  if exists "$P_TRASH/$p_tn_name" && ! rm -R "$P_TRASH/$p_tn_name"; then
    P_MSG="无法替换回收站里的旧同名目录: $p_tn_name"
    return 0
  fi
  if mv "$P_SKILLS/$p_tn_name" "$P_TRASH/$p_tn_name"; then
    P_MSG="已移动到回收站: $p_tn_name -> $P_TRASH/$p_tn_name"
  else
    P_MSG="移动失败: $p_tn_name"
  fi
}

p_restore_one() {
  p_rs_name=$1
  if exists "$P_SKILLS/$p_rs_name"; then
    P_MSG="仓库已存在同名 skill，拒绝移回: $p_rs_name"
    return 0
  fi
  if ! mkdir -p "$P_SKILLS" 2>/dev/null; then
    P_MSG="无法创建技能目录: $P_SKILLS"
    return 0
  fi
  if mv "$P_TRASH/$p_rs_name" "$P_SKILLS/$p_rs_name"; then
    P_MSG="已移回仓库: $p_rs_name"
  else
    P_MSG="移回失败: $p_rs_name"
  fi
}

p_delete_trash_one() {
  p_dt_name=$1
  if rm -R "$P_TRASH/$p_dt_name"; then
    P_MSG="已从回收站删除: $p_dt_name"
  else
    P_MSG="删除失败: $P_TRASH/$p_dt_name"
  fi
}

p_clear_trash() {
  if [ ! -d "$P_TRASH" ]; then
    P_MSG="回收站为空"
    return 0
  fi
  p_ct_cnt=$(p_list_dirs "$P_TRASH" | grep -c . || true)
  if [ "$p_ct_cnt" -eq 0 ]; then
    P_MSG="回收站为空"
    return 0
  fi
  if rm -R "$P_TRASH"; then
    P_MSG="回收站已清空（删除 $p_ct_cnt 项）"
  else
    P_MSG="清空失败: $P_TRASH"
  fi
}

p_view_files() {
  p_vf_dir=$(pwd -P 2>/dev/null || pwd)
  p_vf_start=$p_vf_dir
  p_vf_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_vf_list=$(p_list_dirs "$p_vf_dir")
    p_vf_cnt=$(p_count_lines "$p_vf_list")
    if [ "$p_vf_cnt" -eq 0 ]; then
      p_vf_cur=0
    elif [ "$p_vf_cur" -ge "$p_vf_cnt" ]; then
      p_vf_cur=$((p_vf_cnt - 1))
    fi
    p_frame_begin "导入 — 浏览目录（回车进入目录；含 SKILL.md 的目录回车导入）: $p_vf_dir"
    if [ "$p_vf_cnt" -eq 0 ]; then
      p_row_empty "（没有子目录）"
    else
      p_window "$p_vf_cnt" "$p_vf_cur" "$P_AVAIL"
      p_vf_i=$P_WSTART
      p_vf_stop=$((P_WSTART + P_AVAIL))
      [ "$p_vf_stop" -gt "$p_vf_cnt" ] && p_vf_stop=$p_vf_cnt
      while [ "$p_vf_i" -lt "$p_vf_stop" ]; do
        p_vf_nm=$(p_line "$p_vf_list" "$((p_vf_i + 1))")
        if [ "$p_vf_i" -eq "$p_vf_cur" ]; then
          p_row_sel "$p_vf_nm/"
        else
          p_row "$p_vf_nm/"
        fi
        p_vf_i=$((p_vf_i + 1))
      done
    fi
    p_frame_end "(Enter)进入/导入  (J)跳转路径  (Esc)上一层  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_vf_cur" -gt 0 ] && p_vf_cur=$((p_vf_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_vf_cur" -lt $((p_vf_cnt - 1)) ] && p_vf_cur=$((p_vf_cur + 1)) ;;
      ENTER)
        if [ "$p_vf_cnt" -gt 0 ]; then
          p_vf_nm=$(p_line "$p_vf_list" "$((p_vf_cur + 1))")
          p_vf_full="$p_vf_dir/$p_vf_nm"
          if [ -f "$p_vf_full/SKILL.md" ]; then
            P_MSG=""
            p_import_new "$p_vf_full" "$p_vf_nm"
          elif [ -d "$p_vf_full" ]; then
            p_vf_dir=$p_vf_full
            p_vf_cur=0
            P_MSG=""
          else
            P_MSG="目录不存在: $p_vf_full"
          fi
        fi ;;
      J)
        p_prompt_path
        p_vf_in=$P_PATH_INPUT
        if [ -z "$p_vf_in" ]; then
          P_MSG="路径为空，已取消"
        else
          case $p_vf_in in
            "~") p_vf_cand="$HOME" ;;
            "~/"*) p_vf_rest=${p_vf_in#\~}; p_vf_cand="$HOME/${p_vf_rest#/}" ;;
            /*) p_vf_cand="$p_vf_in" ;;
            *) p_vf_cand="$p_vf_dir/$p_vf_in" ;;
          esac
          p_vf_cand=$(abs_path "$p_vf_cand")
          if [ -d "$p_vf_cand" ]; then
            p_vf_dir=$p_vf_cand
            p_vf_cur=0
            P_MSG="已跳转到: $p_vf_dir"
          else
            P_MSG="目录不存在: $p_vf_cand"
          fi
        fi ;;
      ESC)
        if [ "$p_vf_dir" = "$p_vf_start" ]; then
          P_MSG=""
          return
        fi
        p_vf_parent=$(dirname "$p_vf_dir")
        [ -d "$p_vf_parent" ] || p_vf_parent="$p_vf_start"
        p_vf_dir=$p_vf_parent
        p_vf_cur=0
        P_MSG="" ;;
      Q|EOF)
        P_QUIT=1; return ;;
    esac
  done
}

p_view_trash() {
  p_vt_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_vt_list=$(p_list_dirs "$P_TRASH")
    p_vt_cnt=$(p_count_lines "$p_vt_list")
    if [ "$p_vt_cnt" -eq 0 ]; then
      p_vt_cur=0
    elif [ "$p_vt_cur" -ge "$p_vt_cnt" ]; then
      p_vt_cur=$((p_vt_cnt - 1))
    fi
    p_frame_begin "回收站: $P_TRASH"
    if [ "$p_vt_cnt" -eq 0 ]; then
      p_row_empty "（回收站为空）"
    else
      p_window "$p_vt_cnt" "$p_vt_cur" "$P_AVAIL"
      p_vt_i=$P_WSTART
      p_vt_stop=$((P_WSTART + P_AVAIL))
      [ "$p_vt_stop" -gt "$p_vt_cnt" ] && p_vt_stop=$p_vt_cnt
      while [ "$p_vt_i" -lt "$p_vt_stop" ]; do
        p_vt_nm=$(p_line "$p_vt_list" "$((p_vt_i + 1))")
        if [ "$p_vt_i" -eq "$p_vt_cur" ]; then
          p_row_sel "$p_vt_nm"
        else
          p_row "$p_vt_nm"
        fi
        p_vt_i=$((p_vt_i + 1))
      done
    fi
    p_frame_end "(Enter)移回仓库  (D)删除  (C)清空  (Esc)返回  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_vt_cur" -gt 0 ] && p_vt_cur=$((p_vt_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_vt_cur" -lt $((p_vt_cnt - 1)) ] && p_vt_cur=$((p_vt_cur + 1)) ;;
      ENTER)
        if [ "$p_vt_cnt" -gt 0 ]; then
          p_vt_nm=$(p_line "$p_vt_list" "$((p_vt_cur + 1))")
          p_restore_one "$p_vt_nm"
        fi ;;
      D)
        if [ "$p_vt_cnt" -gt 0 ]; then
          p_vt_nm=$(p_line "$p_vt_list" "$((p_vt_cur + 1))")
          p_delete_trash_one "$p_vt_nm"
        else
          P_MSG="回收站为空"
        fi ;;
      C) p_clear_trash ;;
      ESC) P_MSG=""; return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_view_agent_skills() {
  p_vs_app_name=$1
  p_vs_app_path=$2
  p_vs_dir="$p_vs_app_path/skills"
  p_vs_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_vs_list=$(p_list_skill_dirs "$p_vs_dir")
    p_vs_cnt=$(p_count_lines "$p_vs_list")
    if [ "$p_vs_cnt" -eq 0 ]; then
      p_vs_cur=0
    elif [ "$p_vs_cur" -ge "$p_vs_cnt" ]; then
      p_vs_cur=$((p_vs_cnt - 1))
    fi
    p_frame_begin "召回 — $p_vs_app_name: $p_vs_dir"
    if [ "$p_vs_cnt" -eq 0 ]; then
      p_row_empty "（没有可召回的 skill；目录: $p_vs_dir）"
    else
      p_window "$p_vs_cnt" "$p_vs_cur" "$P_AVAIL"
      p_vs_i=$P_WSTART
      p_vs_stop=$((P_WSTART + P_AVAIL))
      [ "$p_vs_stop" -gt "$p_vs_cnt" ] && p_vs_stop=$p_vs_cnt
      while [ "$p_vs_i" -lt "$p_vs_stop" ]; do
        p_vs_nm=$(p_line "$p_vs_list" "$((p_vs_i + 1))")
        p_vs_mark=$(p_skill_mark "$p_vs_nm" "$p_vs_dir/$p_vs_nm")
        p_vs_kind=$(p_skill_kind "$p_vs_dir/$p_vs_nm")
        if [ -n "$p_vs_mark" ]; then
          p_vs_show="$p_vs_nm  [$p_vs_mark] [$p_vs_kind]"
        else
          p_vs_show="$p_vs_nm  [$p_vs_kind]"
        fi
        if [ "$p_vs_i" -eq "$p_vs_cur" ]; then
          p_row_sel "$p_vs_show"
        elif [ -n "$p_vs_mark" ]; then
          p_row_ok "$p_vs_show"
        else
          p_row "$p_vs_show"
        fi
        p_vs_i=$((p_vs_i + 1))
      done
    fi
    p_frame_end "(Enter)导入 new / 覆盖 modify  (Esc)返回  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_vs_cur" -gt 0 ] && p_vs_cur=$((p_vs_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_vs_cur" -lt $((p_vs_cnt - 1)) ] && p_vs_cur=$((p_vs_cur + 1)) ;;
      ENTER)
        if [ "$p_vs_cnt" -gt 0 ]; then
          p_vs_nm=$(p_line "$p_vs_list" "$((p_vs_cur + 1))")
          if p_link_in_repo "$p_vs_dir/$p_vs_nm"; then
            P_MSG="已跳过: $p_vs_nm 的软链指向当前仓库，不召回"
          else
            p_do_recall "$p_vs_dir/$p_vs_nm" "$p_vs_nm"
            case $P_MSG in
              已导入:*|已覆盖:*) return ;;
            esac
          fi
        fi ;;
      ESC) P_MSG=""; return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_view_apps() {
  p_va_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_apps_build
    p_va_list=$P_APPS_LIST
    p_va_cnt=$(p_count_lines "$p_va_list")
    if [ "$p_va_cnt" -eq 0 ]; then
      p_va_cur=0
    elif [ "$p_va_cur" -ge "$p_va_cnt" ]; then
      p_va_cur=$((p_va_cnt - 1))
    fi
    p_frame_begin "召回 — 选择 agent 应用（已安装在上，未安装在下）"
    if [ "$p_va_cnt" -eq 0 ]; then
      p_row_empty "（应用清单为空）"
    else
      p_window "$p_va_cnt" "$p_va_cur" "$P_AVAIL"
      p_va_i=$P_WSTART
      p_va_stop=$((P_WSTART + P_AVAIL))
      [ "$p_va_stop" -gt "$p_va_cnt" ] && p_va_stop=$p_va_cnt
      while [ "$p_va_i" -lt "$p_va_stop" ]; do
        p_va_row=$(p_line "$p_va_list" "$((p_va_i + 1))")
        p_va_nm=${p_va_row%%|*}
        p_va_path=${p_va_row#*|}
        if [ -d "$p_va_path" ]; then
          p_va_flag='已安装'
        else
          p_va_flag='未安装'
        fi
        p_va_show="[$p_va_flag] $p_va_nm  $p_va_path"
        if [ "$p_va_i" -eq "$p_va_cur" ]; then
          p_row_sel "$p_va_show"
        elif [ -d "$p_va_path" ]; then
          p_row "$p_va_show"
        else
          p_row_dim "$p_va_show"
        fi
        p_va_i=$((p_va_i + 1))
      done
    fi
    p_frame_end "(Enter)查看该应用的 skill  (Esc)返回  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_va_cur" -gt 0 ] && p_va_cur=$((p_va_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_va_cur" -lt $((p_va_cnt - 1)) ] && p_va_cur=$((p_va_cur + 1)) ;;
      ENTER)
        if [ "$p_va_cnt" -gt 0 ]; then
          p_va_row=$(p_line "$p_va_list" "$((p_va_cur + 1))")
          p_va_nm=${p_va_row%%|*}
          p_va_path=${p_va_row#*|}
          P_MSG=""
          p_view_agent_skills "$p_va_nm" "$p_va_path"
          P_MSG=""
        fi ;;
      ESC) P_MSG=""; return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_sel_has() {
  printf '%s\n' "$P_SEL" | grep -Fx "$1" >/dev/null 2>&1
}

p_sel_count() {
  printf '%s\n' "$P_SEL" | grep -c . || true
}

p_sel_toggle() {
  if p_sel_has "$1"; then
    P_SEL=$(printf '%s\n' "$P_SEL" | grep -Fxv "$1" || true)
  else
    P_SEL="${P_SEL:+$P_SEL$p_nl}$1"
  fi
}

p_sk_has() {
  printf '%s\n' "$P_SEL_SKILL" | grep -Fx "$1" >/dev/null 2>&1
}

p_sk_count() {
  printf '%s\n' "$P_SEL_SKILL" | grep -c . || true
}

p_sk_toggle() {
  if p_sk_has "$1"; then
    P_SEL_SKILL=$(printf '%s\n' "$P_SEL_SKILL" | grep -Fxv "$1" || true)
  else
    P_SEL_SKILL="${P_SEL_SKILL:+$P_SEL_SKILL$p_nl}$1"
  fi
}

p_sk_prune() {
  p_sp_keep=""
  p_sp_rest="${P_SEL_SKILL}${p_nl}"
  while [ -n "$p_sp_rest" ]; do
    p_sp_nm=${p_sp_rest%%"$p_nl"*}
    p_sp_rest=${p_sp_rest#*"$p_nl"}
    [ -n "$p_sp_nm" ] || continue
    if printf '%s\n' "$1" | grep -Fx "$p_sp_nm" >/dev/null 2>&1; then
      p_sp_keep="${p_sp_keep:+$p_sp_keep$p_nl}$p_sp_nm"
    fi
  done
  P_SEL_SKILL=$p_sp_keep
}

p_result_add() {
  P_RESULT="${P_RESULT:+$P_RESULT$p_nl}$1"
}

p_lookup_app_path() {
  p_la_nm=$1
  p_apps_build
  p_la_rest="${P_APPS_LIST}${p_nl}"
  while [ -n "$p_la_rest" ]; do
    p_la_line=${p_la_rest%%"$p_nl"*}
    p_la_rest=${p_la_rest#*"$p_nl"}
    if [ "${p_la_line%%|*}" = "$p_la_nm" ]; then
      printf '%s\n' "${p_la_line#*|}"
      return 0
    fi
  done
  return 1
}

p_install_one() {
  p_io_skill=$1
  p_io_app=$2
  p_io_root=$3
  p_io_how=$4
  p_io_src="$P_SKILLS/$p_io_skill"
  p_io_dir="$p_io_root/skills"
  p_io_dst="$p_io_dir/$p_io_skill"
  if [ ! -d "$p_io_src" ] || [ ! -f "$p_io_src/SKILL.md" ]; then
    p_result_add "$p_io_skill -> $p_io_app: 失败，仓库技能目录不存在或缺少 SKILL.md: $p_io_src"
    return 0
  fi
  p_io_real=$(CDPATH= cd -P "$p_io_src" && pwd) || {
    p_result_add "$p_io_skill -> $p_io_app: 失败，无法解析技能目录: $p_io_src"
    return 0
  }
  p_io_over=0
  if exists "$p_io_dst"; then
    p_io_over=1
  fi
  if ! mkdir -p "$p_io_dir" 2>/dev/null; then
    p_result_add "$p_io_skill -> $p_io_app: 失败，无法创建目录: $p_io_dir"
    return 0
  fi
  if [ "$p_io_how" = symlink ]; then
    if [ "$p_io_over" -eq 1 ]; then
      if [ -L "$p_io_dst" ]; then
        rm -f "$p_io_dst" 2>/dev/null || true
      else
        rm -R "$p_io_dst" 2>/dev/null || true
      fi
      if exists "$p_io_dst"; then
        p_result_add "$p_io_skill -> $p_io_app: 失败，无法删除旧目标: $p_io_dst"
        return 0
      fi
    fi
    if ln -s "$p_io_real" "$p_io_dst" 2>/dev/null; then
      if [ "$p_io_over" -eq 1 ]; then
        p_result_add "$p_io_skill -> $p_io_app: 已覆盖并软链 $p_io_dst -> $p_io_real"
      else
        p_result_add "$p_io_skill -> $p_io_app: 已软链 $p_io_dst -> $p_io_real"
      fi
    else
      p_result_add "$p_io_skill -> $p_io_app: 失败，创建软链失败: $p_io_dst"
    fi
    return 0
  fi
  p_io_stage="$p_io_dir/.skill-helper-panel-staging-$p_io_skill-$$"
  rm -R "$p_io_stage" 2>/dev/null || true
  if ! mkdir -p "$p_io_stage" 2>/dev/null; then
    p_result_add "$p_io_skill -> $p_io_app: 失败，无法创建暂存目录: $p_io_stage"
    return 0
  fi
  if ! cp -R -p "$p_io_src" "$p_io_stage/$p_io_skill"; then
    rm -R "$p_io_stage" 2>/dev/null || true
    p_result_add "$p_io_skill -> $p_io_app: 失败，复制失败: $p_io_src"
    return 0
  fi
  if exists "$p_io_dst"; then
    if [ -L "$p_io_dst" ]; then
      rm -f "$p_io_dst" 2>/dev/null || true
    else
      rm -R "$p_io_dst" 2>/dev/null || true
    fi
    if exists "$p_io_dst"; then
      rm -R "$p_io_stage" 2>/dev/null || true
      p_result_add "$p_io_skill -> $p_io_app: 失败，无法删除旧目标: $p_io_dst"
      return 0
    fi
  fi
  if ! mv "$p_io_stage/$p_io_skill" "$p_io_dst"; then
    rm -R "$p_io_stage" 2>/dev/null || true
    p_result_add "$p_io_skill -> $p_io_app: 失败，落位失败: $p_io_dst"
    return 0
  fi
  rmdir "$p_io_stage" 2>/dev/null || true
  if [ "$p_io_over" -eq 1 ]; then
    p_result_add "$p_io_skill -> $p_io_app: 已覆盖并复制到 $p_io_dst"
  else
    p_result_add "$p_io_skill -> $p_io_app: 已复制到 $p_io_dst"
  fi
}

p_do_install_all() {
  p_di_how=$1
  P_RESULT=""
  p_di_skrest="${P_INSTALL_SKILLS}${p_nl}"
  while [ -n "$p_di_skrest" ]; do
    p_di_skill=${p_di_skrest%%"$p_nl"*}
    p_di_skrest=${p_di_skrest#*"$p_nl"}
    [ -n "$p_di_skill" ] || continue
    p_di_rest="${P_SEL}${p_nl}"
    while [ -n "$p_di_rest" ]; do
      p_di_nm=${p_di_rest%%"$p_nl"*}
      p_di_rest=${p_di_rest#*"$p_nl"}
      [ -n "$p_di_nm" ] || continue
      if p_di_root=$(p_lookup_app_path "$p_di_nm"); then
        p_install_one "$p_di_skill" "$p_di_nm" "$p_di_root" "$p_di_how"
      else
        p_result_add "$p_di_skill -> $p_di_nm: 失败，未找到应用路径"
      fi
    done
  done
}

p_view_result() {
  p_vr_title=$1
  p_vr_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_vr_cnt=$(p_count_lines "$P_RESULT")
    if [ "$p_vr_cnt" -eq 0 ]; then
      p_vr_cur=0
    elif [ "$p_vr_cur" -ge "$p_vr_cnt" ]; then
      p_vr_cur=$((p_vr_cnt - 1))
    fi
    p_frame_begin "$p_vr_title"
    if [ "$p_vr_cnt" -eq 0 ]; then
      p_row_empty "（没有结果）"
    else
      p_window "$p_vr_cnt" "$p_vr_cur" "$P_AVAIL"
      p_vr_i=$P_WSTART
      p_vr_stop=$((P_WSTART + P_AVAIL))
      [ "$p_vr_stop" -gt "$p_vr_cnt" ] && p_vr_stop=$p_vr_cnt
      while [ "$p_vr_i" -lt "$p_vr_stop" ]; do
        p_vr_line=$(p_line "$P_RESULT" "$((p_vr_i + 1))")
        if [ "$p_vr_i" -eq "$p_vr_cur" ]; then
          p_row_sel "$p_vr_line"
        else
          p_row "$p_vr_line"
        fi
        p_vr_i=$((p_vr_i + 1))
      done
    fi
    P_MSG=""
    p_frame_end "(Enter)返回应用列表  (Up/Down)翻看  (Q)退出"
    p_read_key
    case $PKEY in
      UP) [ "$p_vr_cur" -gt 0 ] && p_vr_cur=$((p_vr_cur - 1)) ;;
      DOWN) [ "$p_vr_cur" -lt $((p_vr_cnt - 1)) ] && p_vr_cur=$((p_vr_cur + 1)) ;;
      ENTER|ESC) return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_view_install_mode() {
  while [ "$P_QUIT" -eq 0 ]; do
    p_frame_begin "安装方式 — 已选 $(p_sk_count) 个技能 × $(p_sel_count) 个应用"
    p_row "A) 复制: 把技能目录复制到目标应用的 skills 目录"
    p_row "B) 软链: 在目标应用 skills 目录建指向仓库技能目录的软链"
    P_MSG=""
    p_frame_end "(A)复制  (B)软链  (Esc)返回  (Q)退出"
    p_read_key
    case $PKEY in
      A) p_do_install_all copy; p_view_result "安装结果 — $(p_sk_count) 个技能 × $(p_sel_count) 个应用（复制）"; P_INSTALL_DONE=1; return ;;
      B) p_do_install_all symlink; p_view_result "安装结果 — $(p_sk_count) 个技能 × $(p_sel_count) 个应用（软链）"; P_INSTALL_DONE=1; return ;;
      ESC) P_MSG=""; return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_view_apps_install() {
  p_ai_cur=0
  P_SEL=""
  if [ "$(p_sk_count)" -eq 1 ]; then
    p_ai_label="技能: $P_SEL_SKILL"
  else
    p_ai_label="已选 $(p_sk_count) 个技能"
  fi
  while [ "$P_QUIT" -eq 0 ]; do
    p_apps_build
    p_ai_list=$P_APPS_LIST
    p_ai_cnt=$(p_count_lines "$p_ai_list")
    if [ "$p_ai_cnt" -eq 0 ]; then
      p_ai_cur=0
    elif [ "$p_ai_cur" -ge "$p_ai_cnt" ]; then
      p_ai_cur=$((p_ai_cnt - 1))
    fi
    p_frame_begin "安装 — $p_ai_label（已安装在上，未安装在下）"
    if [ "$p_ai_cnt" -eq 0 ]; then
      p_row_empty "（应用清单为空）"
    else
      p_window "$p_ai_cnt" "$p_ai_cur" "$P_AVAIL"
      p_ai_i=$P_WSTART
      p_ai_stop=$((P_WSTART + P_AVAIL))
      [ "$p_ai_stop" -gt "$p_ai_cnt" ] && p_ai_stop=$p_ai_cnt
      while [ "$p_ai_i" -lt "$p_ai_stop" ]; do
        p_ai_row=$(p_line "$p_ai_list" "$((p_ai_i + 1))")
        p_ai_nm=${p_ai_row%%|*}
        p_ai_path=${p_ai_row#*|}
        if [ -d "$p_ai_path" ]; then
          p_ai_flag='已安装'
        else
          p_ai_flag='未安装'
        fi
        if p_sel_has "$p_ai_nm"; then
          p_ai_mark='[✓]'
        else
          p_ai_mark='[ ]'
        fi
        p_ai_show="$p_ai_mark [$p_ai_flag] $p_ai_nm  $p_ai_path"
        if [ "$p_ai_i" -eq "$p_ai_cur" ]; then
          p_row_sel "$p_ai_show"
        elif p_sel_has "$p_ai_nm"; then
          p_row_ok "$p_ai_show"
        elif [ -d "$p_ai_path" ]; then
          p_row "$p_ai_show"
        else
          p_row_dim "$p_ai_show"
        fi
        p_ai_i=$((p_ai_i + 1))
      done
    fi
    p_frame_end "(Space)勾选/取消  (Enter)选择安装方式  (Esc)返回  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_ai_cur" -gt 0 ] && p_ai_cur=$((p_ai_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_ai_cur" -lt $((p_ai_cnt - 1)) ] && p_ai_cur=$((p_ai_cur + 1)) ;;
      " ")
        if [ "$p_ai_cnt" -gt 0 ]; then
          p_ai_row=$(p_line "$p_ai_list" "$((p_ai_cur + 1))")
          p_ai_nm=${p_ai_row%%|*}
          p_ai_path=${p_ai_row#*|}
          if [ -d "$p_ai_path" ]; then
            p_sel_toggle "$p_ai_nm"
            P_MSG=""
          else
            P_MSG="未安装应用不能选择: $p_ai_nm"
          fi
        fi ;;
      ENTER)
        if [ "$(p_sel_count)" -eq 0 ]; then
          P_MSG="请先用空格至少勾选一个应用"
        else
          P_MSG=""
          p_view_install_mode
          P_MSG=""
        fi ;;
      ESC) P_MSG=""; return ;;
      Q|EOF) P_QUIT=1; return ;;
    esac
  done
}

p_view_main() {
  p_vm_cur=0
  while [ "$P_QUIT" -eq 0 ]; do
    p_vm_list=$(p_list_skill_dirs "$P_SKILLS")
    p_sk_prune "$p_vm_list"
    p_vm_cnt=$(p_count_lines "$p_vm_list")
    if [ "$p_vm_cnt" -eq 0 ]; then
      p_vm_cur=0
    elif [ "$p_vm_cur" -ge "$p_vm_cnt" ]; then
      p_vm_cur=$((p_vm_cnt - 1))
    fi
    p_frame_begin "技能管理面板 — 仓库: $P_REPO"
    if [ "$p_vm_cnt" -eq 0 ]; then
      p_row_empty "（当前仓库暂无技能）"
    else
      p_window "$p_vm_cnt" "$p_vm_cur" "$P_AVAIL"
      p_vm_i=$P_WSTART
      p_vm_stop=$((P_WSTART + P_AVAIL))
      [ "$p_vm_stop" -gt "$p_vm_cnt" ] && p_vm_stop=$p_vm_cnt
      while [ "$p_vm_i" -lt "$p_vm_stop" ]; do
        p_vm_nm=$(p_line "$p_vm_list" "$((p_vm_i + 1))")
        if p_sk_has "$p_vm_nm"; then
          p_vm_mark='[✓]'
        else
          p_vm_mark='[ ]'
        fi
        p_vm_show="$p_vm_mark $p_vm_nm"
        if [ "$p_vm_i" -eq "$p_vm_cur" ]; then
          p_row_sel "$p_vm_show"
        elif p_sk_has "$p_vm_nm"; then
          p_row_ok "$p_vm_show"
        else
          p_row "$p_vm_show"
        fi
        p_vm_i=$((p_vm_i + 1))
      done
    fi
    p_frame_end "(Space)勾选/取消  (Enter)安装  (I)导入  (D)移动到回收站  (R)召回  (T)回收站  (Q)退出"
    p_read_key
    case $PKEY in
      UP) P_MSG=""; [ "$p_vm_cur" -gt 0 ] && p_vm_cur=$((p_vm_cur - 1)) ;;
      DOWN) P_MSG=""; [ "$p_vm_cur" -lt $((p_vm_cnt - 1)) ] && p_vm_cur=$((p_vm_cur + 1)) ;;
      " ")
        if [ "$p_vm_cnt" -gt 0 ]; then
          p_vm_nm=$(p_line "$p_vm_list" "$((p_vm_cur + 1))")
          p_sk_toggle "$p_vm_nm"
          P_MSG=""
        fi ;;
      ENTER)
        if [ "$(p_sk_count)" -eq 0 ]; then
          P_MSG="请先用空格至少勾选一个技能"
        else
          P_MSG=""
          P_INSTALL_SKILLS=$P_SEL_SKILL
          P_INSTALL_DONE=0
          p_view_apps_install
          P_MSG=""
          if [ "$P_INSTALL_DONE" -eq 1 ]; then
            P_SEL_SKILL=""
          fi
        fi ;;
      D)
        if [ "$p_vm_cnt" -gt 0 ]; then
          p_vm_nm=$(p_line "$p_vm_list" "$((p_vm_cur + 1))")
          p_trash_one "$p_vm_nm"
        else
          P_MSG="没有可移动的 skill"
        fi ;;
      I) P_MSG=""; p_view_files ;;
      R) P_MSG=""; p_view_apps ;;
      T) P_MSG=""; p_view_trash ;;
      Q|EOF) P_QUIT=1 ;;
    esac
  done
}

run_panel() {
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    die 2 "--panel 需要在交互式终端中运行（stdin 和 stdout 都必须是终端）"
  fi
  command -v stty >/dev/null 2>&1 || die 2 "缺少 stty 命令，无法运行 --panel"
  if [ -d "$REPO_ROOT/skills" ]; then
    P_SKILLS="$REPO_ROOT/skills"
  elif p_repo_has_direct_skill; then
    P_SKILLS="$REPO_ROOT"
  else
    P_SKILLS="$REPO_ROOT/skills"
  fi
  P_REPO="$REPO_ROOT"
  P_TRASH="$(dirname "$REPO_ROOT")/.trash"
  P_BACKUP_DIR="$REPO_ROOT/.backup"
  P_MSG=""
  P_QUIT=0
  PKEY=""
  P_SEL_SKILL=""
  P_INSTALL_SKILLS=""
  P_INSTALL_DONE=0
  P_PREV=""
  P_PREV_ROWS=""
  P_PREV_COLS=""
  P_BUF=""
  P_BUF_N=0
  P_REDRAW=1
  P_COLOR=0
  p_color_init
  PANEL_STTY=$(stty -g 2>/dev/null) || die 2 "无法保存终端状态"
  stty -echo -icanon min 1 time 0 2>/dev/null || die 2 "无法切换终端到交互模式"
  PANEL_ACTIVE=1
  p_view_main
  stty "$PANEL_STTY" 2>/dev/null || true
  PANEL_ACTIVE=0
  printf '\033[?25h\033[0m\033[2J\033[H'
}


if [ "$panel" -eq 1 ]; then
  if [ -n "$skill" ] || [ -n "$mode" ] || [ "$recall" -eq 1 ] || [ "$dry" -eq 1 ] || [ "$force" -eq 1 ] || [ -n "$out_path" ] || [ -n "$backup_dir_opt" ] || [ -n "$global_dir" ] || [ -n "$skills_dir_opt" ]; then
    die 2 "--panel 不能与技能名或其他选项一起使用（见 --help）"
  fi
  run_panel
  exit 0
fi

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
