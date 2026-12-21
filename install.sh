#!/usr/bin/env bash
# install.sh — 安装/更新 cbe 统一命令、共享 skill 与各平台插件。
#
# 用法: ./install.sh [--force] [cbe] [workbuddy] [codex] [antigravity] [all]
#   不带参数时安装 cbe 命令（软链到 ~/.local/bin/cbe）与共享 skill（~/.agents/skills）。
set -e

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="${CBE_BIN_DIR:-$HOME/.local/bin}"
SHARED_SKILLS_DIR="${CBE_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"
FORCE=0
targets=()

usage() {
  cat <<'EOF'
用法: ./install.sh [--force] [目标...]

目标:
  cbe          安装统一命令 cbe（软链到 ~/.local/bin/cbe）与共享 skill
               （复制 core/codebuddy-executor 到 ~/.agents/skills，并链接到已存在的
               ~/.codex/skills、~/.workbuddy/skills、~/.gemini/config/skills）
  workbuddy    复制 workbuddy/ 到 WorkBuddy 本地插件市场并执行注册脚本
  codex        通过 codex CLI 添加本地仓库为插件市场并安装 codebuddy-executor
  antigravity  通过 agy CLI 安装 ./antigravity 插件
  all          以上全部（缺少对应 CLI 的平台会提示跳过）
  不带目标时默认只安装 cbe（含共享 skill）；各平台插件安装前会自动同步 skill 副本

选项:
  --force      覆盖已存在的非 cbe 文件（会先改名为 .bak.<时间戳>，不直接删除）
  -h, --help   显示本帮助

环境变量:
  CBE_BIN_DIR                   cbe 安装目录（默认 ~/.local/bin）
  CBE_AGENTS_SKILLS_DIR         共享 skill 目录（默认 ~/.agents/skills）
  WORKBUDDY_PLUGIN_MARKET       WorkBuddy 本地市场目录（默认 ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local）
  WORKBUDDY_REGISTER_SCRIPT     WorkBuddy 插件注册脚本路径（默认按安装包内置路径查找）
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      targets+=("$1")
      shift
      ;;
  esac
done

if [ ${#targets[@]} -eq 0 ]; then
  targets=(cbe)
fi

install_cbe() {
  local src="$ROOT/bin/cbe" link="$BIN_DIR/cbe" current backup
  chmod +x "$src" 2>/dev/null || true
  mkdir -p "$BIN_DIR"
  if [ -L "$link" ]; then
    current="$(readlink "$link")"
    if [ "$current" = "$src" ]; then
      echo "cbe 已是指向本仓库的链接: $link -> $src"
    elif [ "$FORCE" = 1 ]; then
      ln -sfn "$src" "$link"
      echo "已更新链接: $link -> $src（原指向 $current）"
    else
      echo "跳过 cbe: $link 已指向 $current，使用 --force 覆盖" >&2
      return 1
    fi
  elif [ -e "$link" ]; then
    if [ "$FORCE" = 1 ]; then
      backup="$link.bak.$(date +%Y%m%d-%H%M%S)"
      mv "$link" "$backup"
      ln -s "$src" "$link"
      echo "已将原文件改名为 $backup，并创建链接: $link -> $src"
    else
      echo "跳过 cbe: $link 已存在且不是符号链接，使用 --force 备份后覆盖" >&2
      return 1
    fi
  else
    ln -s "$src" "$link"
    echo "已安装 cbe: $link -> $src"
  fi
  case ":$PATH:" in
    *":$BIN_DIR:"*)
      ;;
    *)
      echo "提示: $BIN_DIR 不在 PATH 中，请加入 shell 配置：export PATH=\"$BIN_DIR:\$PATH\""
      ;;
  esac
  echo "验证: cbe version"
}

sync_platform_skills() {
  bash "$ROOT/scripts/sync-skills.sh"
}

link_skill_into() {
  local holder="$1" dest="$SHARED_SKILLS_DIR/codebuddy-executor" link backup
  [ -d "$holder" ] || return 0
  link="$holder/codebuddy-executor"
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$dest" ]; then
    echo "技能链接已存在: $link -> $dest"
    return 0
  fi
  if [ -e "$link" ] || [ -L "$link" ]; then
    if [ "$link" -ef "$dest" ]; then
      return 0
    fi
    backup="$link.bak.$(date +%Y%m%d-%H%M%S)"
    mv "$link" "$backup"
    echo "旧技能已备份到 $backup"
  fi
  ln -s "$dest" "$link"
  echo "已链接技能: $link -> $dest"
}

install_shared_skill() {
  local src="$ROOT/core/codebuddy-executor"
  local dest="$SHARED_SKILLS_DIR/codebuddy-executor" backup
  mkdir -p "$SHARED_SKILLS_DIR"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    backup="$dest.bak.$(date +%Y%m%d-%H%M%S)"
    mv "$dest" "$backup"
    echo "旧共享 skill 已备份到 $backup"
  fi
  cp -R "$src" "$dest"
  find "$dest" -type d -name __pycache__ -prune -exec rm -rf {} +
  chmod +x "$dest/scripts/run_codebuddy.sh"
  echo "已安装共享 skill: $dest"
  link_skill_into "$HOME/.codex/skills"
  link_skill_into "$HOME/.workbuddy/skills"
  link_skill_into "$HOME/.gemini/config/skills"
}

install_workbuddy() {
  local market="${WORKBUDDY_PLUGIN_MARKET:-$HOME/.workbuddy/plugins/marketplaces/workbuddy-plugins-local}"
  local dest="$market/codebuddy-executor"
  local stage="$market/.codebuddy-executor.stage.$$"
  local backup
  local reg="${WORKBUDDY_REGISTER_SCRIPT:-/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/resources/plugins/workbuddy-builtin/skills/plugin-creator/scripts/register_plugin.py}"

  mkdir -p "$market"
  cp -R "$ROOT/workbuddy" "$stage"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    backup="$market/codebuddy-executor.backup.$(date +%Y%m%d-%H%M%S)"
    mv "$dest" "$backup"
    echo "旧插件目录已备份到 $backup"
  fi
  mv "$stage" "$dest"
  echo "已复制 workbuddy 插件到 $dest"

  if [ -f "$reg" ]; then
    python3 "$reg" "$dest"
    echo "已执行 WorkBuddy 插件注册脚本"
  else
    echo "提示: 未找到注册脚本 $reg" >&2
    echo "请手动执行: python3 <WorkBuddy register_plugin.py> \"$dest\"" >&2
    return 1
  fi
}

install_codex() {
  local market="${CBE_CODEX_MARKETPLACE:-llllllhui/codebuddy-executor-plugins}"
  if ! command -v codex >/dev/null 2>&1; then
    echo "跳过 codex: 未找到 codex 命令" >&2
    return 1
  fi
  codex plugin marketplace add "$market" || \
    echo "提示: marketplace add 返回非零（可能已添加过），继续尝试安装插件" >&2
  codex plugin add codebuddy-executor@codebuddy-executor-codex
  echo "已安装 Codex 插件 codebuddy-executor"
}

install_antigravity() {
  if ! command -v agy >/dev/null 2>&1; then
    echo "跳过 antigravity: 未找到 agy 命令" >&2
    return 1
  fi
  agy plugin install "$ROOT/antigravity"
  echo "已安装 Antigravity 插件"
}

expanded=()
for t in "${targets[@]}"; do
  case "$t" in
    all)
      expanded+=(cbe workbuddy codex antigravity)
      ;;
    cbe|workbuddy|codex|antigravity)
      expanded+=("$t")
      ;;
    *)
      echo "install.sh: 未知目标 '$t'（可选 cbe、workbuddy、codex、antigravity、all）" >&2
      exit 2
      ;;
  esac
done

failed=0
for t in "${expanded[@]}"; do
  case "$t" in
    cbe)
      sync_platform_skills || failed=1
      install_cbe || failed=1
      install_shared_skill || failed=1
      ;;
    workbuddy)
      sync_platform_skills || failed=1
      install_workbuddy || failed=1
      ;;
    codex)
      sync_platform_skills || failed=1
      install_codex || failed=1
      ;;
    antigravity)
      sync_platform_skills || failed=1
      install_antigravity || failed=1
      ;;
  esac
done

if [ "$failed" -ne 0 ]; then
  echo "安装未全部成功，请查看上面的提示。" >&2
  exit 1
fi
