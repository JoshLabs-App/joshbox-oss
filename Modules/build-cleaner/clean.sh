#!/bin/bash
set -euo pipefail

ROOT="${JOSHBOX_FIELD_ROOT:-$HOME/Desktop/APP}"
STALE_DAYS="${JOSHBOX_FIELD_STALE_DAYS:-3}"
MODE="preview" # preview | trash | real

IMMEDIATE_PKG_EXT=(apk aab ipa)
IMMEDIATE_NAMES=(__pycache__)
BUILD_NAMES=(dist build .next target DerivedData)
CACHE_NAMES=(node_modules .venv venv Pods)
EXCLUDE_PATHS=(
  "/01榴莲英语/content/build"
)

for arg in "$@"; do
  case "$arg" in
    --trash) MODE="trash" ;;
    --real) MODE="real" ;;
    --preview) MODE="preview" ;;
    --stale-days=*) STALE_DAYS="${arg#*=}" ;;
    --root=*) ROOT="${arg#*=}" ;;
  esac
done

# 沉寂天数最小为 1：0 会让刚改过的活跃项目也被判为沉寂，等于全清
if ! [[ "$STALE_DAYS" =~ ^[0-9]+$ ]] || [ "$STALE_DAYS" -lt 1 ]; then
  echo "错误：沉寂天数必须是不小于 1 的整数（当前值：$STALE_DAYS）" >&2
  exit 1
fi

if [ ! -d "$ROOT" ]; then
  echo "错误：目录不存在 -> $ROOT" >&2
  exit 1
fi

REAL_ROOT="$(cd "$ROOT" && pwd -P)"
REAL_HOME="$(cd "$HOME" && pwd -P)"

# 路径安全红线护栏：严禁对系统根目录或用户家目录顶层直接执行批量清理
case "$REAL_ROOT" in
  "/"|"/System"|"/System/"*|"/Library"|"/Library/"*|"/Applications"|"/Applications/"*|"/Users"|"/Volumes"|"$REAL_HOME"|"$REAL_HOME/Library"|"$REAL_HOME/Documents")
    echo "安全拦截：禁止将系统目录或家目录顶层 ($REAL_ROOT) 设为批量构建清理根目录，请选择具体的开发工作区目录（例如 $HOME/Desktop/APP）。" >&2
    exit 3
    ;;
esac

log() { echo "[$(date '+%H:%M:%S')] $*"; }

excluded() {
  local d="$1" p
  for p in "${EXCLUDE_PATHS[@]}"; do
    case "$d" in *"$p"*) return 0 ;; esac
  done
  return 1
}

# 受保护路径：位于 REAL_ROOT 之下，且沿途任一级目录叫 00（凭据库）或 TEMP，
# 或任一级目录里放了 .no-clean 标记。立即清理类（安装包、__pycache__）和项目清理共用这一道检查。
is_protected() {
  local d="$1" rel cur
  rel="${d#"$REAL_ROOT"/}"
  case "/$rel/" in */00/*|*/TEMP/*) return 0 ;; esac
  cur="$(dirname "$d")"
  while [ "$cur" != "$REAL_ROOT" ] && [ "$cur" != "/" ] && [ "$cur" != "." ]; do
    [ -e "$cur/.no-clean" ] && return 0
    cur="$(dirname "$cur")"
  done
  return 1
}

remove_path() {
  local d="$1" size
  [ -e "$d" ] || return 0
  if is_protected "$d"; then
    log "  [跳过·受保护] $d"
    return 0
  fi
  if excluded "$d"; then
    log "  [跳过·白名单] $d"
    return 0
  fi
  # 二次边界校验：待删路径必须严格位于 REAL_ROOT 之下
  case "$d" in
    "$REAL_ROOT/"*) ;;
    *)
      log "  [安全拦截·越界路径] $d"
      return 0
      ;;
  esac

  size=$(du -sh "$d" 2>/dev/null | cut -f1 || echo "?")
  case "$MODE" in
    preview)
      log "  [预览] 可回收 $d ($size)"
      ;;
    trash)
      if [ -x /usr/bin/trash ]; then
        log "  [移入废纸篓] $d ($size)"
        /usr/bin/trash "$d"
      else
        echo "错误：当前系统未找到 /usr/bin/trash，无法执行废纸篓回收。" >&2
        exit 4
      fi
      ;;
    real)
      log "  [彻底清理] $d ($size)"
      rm -rf "$d"
      ;;
  esac
}

case "$MODE" in
  preview) MODE_LABEL="预览模式（不修改任何文件）" ;;
  trash)   MODE_LABEL="安全回收模式（移入系统废纸篓，可随时恢复）" ;;
  real)    MODE_LABEL="彻底清理模式（直接删除释放磁盘）" ;;
esac

log "==== 开始扫描 $REAL_ROOT | 沉寂阈值=${STALE_DAYS}天 | ${MODE_LABEL} ===="

if [ -z "$(find "$REAL_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)" ]; then
  log "中止：无法读取 $REAL_ROOT 下的子目录（可能为空或未授予磁盘访问权限）。"
  exit 2
fi

BEFORE_KB=0
if [ "$MODE" != "preview" ]; then
  BEFORE_KB=$(du -sk "$REAL_ROOT" 2>/dev/null | cut -f1 || echo 0)
fi

for name in "${IMMEDIATE_NAMES[@]}"; do
  while IFS= read -r d; do
    [ -n "$d" ] && remove_path "$d"
  done < <(find "$REAL_ROOT" -maxdepth 8 -type d -name "$name" -not -path "*/node_modules/*" 2>/dev/null || true)
done

for ext in "${IMMEDIATE_PKG_EXT[@]}"; do
  while IFS= read -r f; do
    [ -n "$f" ] && remove_path "$f"
  done < <(find "$REAL_ROOT" -maxdepth 10 -type f -name "*.$ext" -not -path "*/node_modules/*" 2>/dev/null || true)
done

# 项目识别（2026-12-11）：APP 已按「商用软件 / 圣经项目 / 英语学习」分类建文件夹，
# 只看一级会把整个分类当成一个项目（任一子项目在动就全部不清）。没有项目标记的一级目录按分类处理，
# 往下一层逐个判断；隐藏目录、凭据库 00 和 TEMP（各任务临时 worktree / 编译目录，由 ~/bin/clean_build_artifacts.sh 单独处理）不扫。
is_project() {
  local d="$1" m
  for m in .git package.json Package.swift Cargo.toml pyproject.toml requirements.txt pubspec.yaml build.gradle project.yml .no-clean; do
    [ -e "$d/$m" ] && return 0
  done
  [ -n "$(find "$d" -mindepth 1 -maxdepth 1 -name '*.xcodeproj' -print -quit 2>/dev/null)" ]
}

list_projects() {
  local d c found
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    case "$(basename "$d")" in TEMP|00) continue ;; esac  # 00 是凭据库，一律不碰
    if is_project "$d"; then
      echo "$d"
      continue
    fi
    found=0
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      echo "$c"
      found=1
    done < <(find "$d" -mindepth 1 -maxdepth 1 -type d ! -name '.*' 2>/dev/null | sort)
    [ "$found" = "1" ] || echo "$d"
  done < <(find "$REAL_ROOT" -mindepth 1 -maxdepth 1 -type d ! -name '.*' 2>/dev/null | sort)
}

while IFS= read -r project; do
  [ -n "$project" ] || continue
  if [ -e "$project/.no-clean" ]; then
    log "[跳过·.no-clean] ${project#$REAL_ROOT/}"
    continue
  fi

  recent=$(find "$project" \
    \( -name node_modules -o -name .venv -o -name venv -o -name Pods \
       -o -name dist -o -name build -o -name .next -o -name target \
       -o -name DerivedData -o -name .git -o -name __pycache__ \) -prune \
    -o -type f -mtime "-${STALE_DAYS}" -print -quit 2>/dev/null || true)

  if [ -n "$recent" ]; then
    log "[活跃项目·保留] ${project#$REAL_ROOT/}"
    continue
  fi

  log "[沉寂项目] ${project#$REAL_ROOT/}"
  for name in "${BUILD_NAMES[@]}" "${CACHE_NAMES[@]}"; do
    while IFS= read -r d; do
      [ -n "$d" ] && remove_path "$d"
    done < <(find "$project" -maxdepth 4 -type d -name "$name" -not -path "*/node_modules/*" 2>/dev/null || true)
  done
done < <(list_projects)

if [ "$MODE" != "preview" ]; then
  AFTER_KB=$(du -sk "$REAL_ROOT" 2>/dev/null | cut -f1 || echo 0)
  FREED_KB=$((BEFORE_KB - AFTER_KB))
  if [ "$FREED_KB" -lt 0 ]; then FREED_KB=0; fi
  FREED_MB=$(awk "BEGIN {printf \"%.1f\", $FREED_KB / 1024}")
  log "==== 处理完成，工作区减少占用约 ${FREED_MB} MB ===="
else
  log "==== 预览完成（未改动任何文件）===="
fi
