#!/usr/bin/env bash
# 从唯一实现 core/codebuddy-executor 同步生成的 skill 副本到各平台插件目录。
# 平台目录里的 skills/codebuddy-executor 都是生成物，不要手工修改。
set -euo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/core/codebuddy-executor"

if [ ! -f "$SRC/SKILL.md" ] || [ ! -f "$SRC/scripts/run_codebuddy.sh" ] || [ ! -f "$SRC/scripts/swarm.py" ]; then
  echo "sync-skills: 核心实现不完整: $SRC" >&2
  exit 1
fi

for host in codex antigravity workbuddy; do
  dest="$ROOT/$host/skills/codebuddy-executor"
  rm -rf "$dest"
  mkdir -p "$(dirname "$dest")"
  cp -R "$SRC" "$dest"
  find "$dest" -type d -name __pycache__ -prune -exec rm -rf {} +
  chmod +x "$dest/scripts/run_codebuddy.sh"
  echo "已同步 $host/skills/codebuddy-executor <- core/codebuddy-executor"
done
