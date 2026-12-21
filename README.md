# CodeBuddy Executor Plugins

把 Codex / Antigravity / WorkBuddy 中边界清晰的编码、调试、测试和分析子任务，委派给本机已登录的 [CodeBuddy CLI](https://cnb.cool/codebuddy/codebuddy-code) 执行。主 Agent 保留规划、上下文管理和最终验收。

## 特性

- **流式进度**：`--output-format stream-json`，实时输出工具调用与心跳
- **空闲超时**：默认 180 秒无新事件才中止，避免长任务被误杀
- **会话恢复**：超时后仍返回 `session_id` 与 `resume_hint`，可用 `-r` 续跑
- **原生蜂群**：通过流式长连接等待具名队员结束，输出任务状态和实际后端
- **隔离执行**：支持独立 git worktree（`-w`）和只读分析（`--readonly`）
- **完整日志**：原始 JSONL 默认写入 `/tmp/codebuddy-executor/`

## 仓库结构

```
.
├── bin/cbe                            # 统一命令入口（软链到 PATH 即可，所有平台共用 core）
├── install.sh                         # 安装/更新 cbe、共享 skill 与各平台插件
├── core/codebuddy-executor/           # 唯一实现：SKILL.md + scripts/run_codebuddy.sh + swarm.py
├── scripts/sync-skills.sh             # 从 core 生成各平台插件内的 skills 副本
├── .agents/plugins/marketplace.json   # Codex 插件市场清单
├── codex/                             # Codex 插件（.codex-plugin/plugin.json）
│   ├── .codex-plugin/plugin.json
│   ├── assets/logo.svg
│   └── skills/codebuddy-executor/     # 生成物（来自 core，勿手改）
├── antigravity/                       # Antigravity 插件（plugin.json）
│   ├── plugin.json
│   ├── assets/logo.svg
│   ├── rules/AGENTS.md
│   └── skills/codebuddy-executor/     # 生成物（来自 core，勿手改）
└── workbuddy/                         # WorkBuddy 插件（.codebuddy-plugin/plugin.json）
    ├── .codebuddy-plugin/plugin.json
    ├── README.md
    ├── ai.workbuddy/assets/icon.svg
    └── skills/codebuddy-executor/     # 生成物（来自 core，勿手改）
```

核心实现只有 `core/codebuddy-executor/` 一份；改动后执行 `./scripts/sync-skills.sh`（或直接跑 `./install.sh`）刷新三个平台的副本。`tests/test_layout.py` 会校验三份副本与 core 完全一致。

## 前置要求

- 已安装并登录 CodeBuddy CLI：`codebuddy --version`
- 已安装 Git
- 执行脚本需要 Bash 和 Python 3.8+（`python3` 在 `PATH` 中）

## 统一命令（cbe）与共享 skill

`./install.sh` 默认做两件事：

1. 把 `bin/cbe` 软链到 `~/.local/bin/cbe`（不在 `PATH` 时会提示加入）；
2. 把 `core/codebuddy-executor` 复制到 `~/.agents/skills/codebuddy-executor`，并软链到本机已存在的 `~/.codex/skills`、`~/.workbuddy/skills`、`~/.gemini/config/skills`（Antigravity 的 `config/skills` 通常本来就指向 `~/.agents/skills`，会自动跳过）。

之后任何 Agent 都能直接按 skill 触发委派，并在任意目录调用：

```bash
cbe --cwd "$repo" "修复 auth 模块的测试"
cbe readonly --cwd "$repo" "梳理项目入口与测试覆盖"
cbe resume "$session_id" --cwd "$repo" "从上次进度继续"
cbe swarm --cwd "$repo" --teammate methods --prompt-file task.md --timeout 900
```

`cbe` 只负责子命令封装（`run`、`readonly`、`swarm`、`resume`、`version`、`help`），所有参数原样透传给 `core/codebuddy-executor/scripts/run_codebuddy.sh`；`cbe help` 查看完整说明。也可以不安装，直接运行 `./bin/cbe`。旧的 `--engine workbuddy|codex|antigravity` 与 `CBE_ENGINE` 仅为兼容保留，会被忽略——所有平台现在共用同一份实现。

`./install.sh` 还可安装或更新各平台插件（安装前会自动同步 skill 副本）：

```bash
./install.sh cbe          # 默认，仅安装统一命令与共享 skill
./install.sh workbuddy    # 复制到 WorkBuddy 本地市场并注册（旧目录自动备份为 codebuddy-executor.backup.<时间戳>）
./install.sh codex        # codex plugin marketplace add + plugin add
./install.sh antigravity  # agy plugin install ./antigravity
./install.sh all          # 以上全部
```

缺少对应 CLI 的平台会提示跳过；`--force` 可覆盖已存在的非软链 `cbe` 文件（先改名为 `.bak.<时间戳>`，不直接删除）。

## Codex 安装

```bash
codex plugin marketplace add llllllhui/codebuddy-executor-plugins
codex plugin add codebuddy-executor@codebuddy-executor-codex
```

安装后在 Codex 中使用，例如：

> 把实现这个功能的子任务交给 CodeBuddy，然后审查它的 diff 并跑测试。

## Antigravity 安装

```bash
git clone https://github.com/llllllhui/codebuddy-executor-plugins.git
cd codebuddy-executor-plugins
agy plugin install ./antigravity
```

## WorkBuddy 安装

WorkBuddy 从本机插件市场 `workbuddy-plugins-local` 加载本地插件。克隆仓库后，把 `workbuddy/` 复制为该市场下的 `codebuddy-executor`，再用 WorkBuddy 自带的插件注册脚本登记：

```bash
git clone https://github.com/llllllhui/codebuddy-executor-plugins.git
cd codebuddy-executor-plugins
mkdir -p ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local
cp -R workbuddy ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local/codebuddy-executor
python3 /Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/resources/plugins/workbuddy-builtin/skills/plugin-creator/scripts/register_plugin.py \
  ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local/codebuddy-executor
```

然后在 WorkBuddy 的插件市场里找到本地市场（`workbuddy-plugins-local`）中的 **CodeBuddy 执行器**，安装并启用即可。插件只包含一个技能，不需要连接器授权；依赖本机已登录的 `codebuddy` CLI、Bash 和 Python 3.8+。更新插件时，重新复制目录并再次执行注册脚本（`plugin.json` 中的 `version` 变化才会触发更新）。

## 版本包

三个插件的版本包均可从 [GitHub Releases](https://github.com/llllllhui/codebuddy-executor-plugins/releases) 下载。解压后，Codex 版可将解压目录作为 `codex plugin marketplace add` 的参数，再执行上面的 `codex plugin add` 命令。Antigravity 版可将解压目录作为 `agy plugin install` 的参数。WorkBuddy 版按上面步骤复制到本地市场并注册。

## 蜂群执行

```bash
./core/codebuddy-executor/scripts/run_codebuddy.sh \
  --cwd "/path/to/workspace" \
  --swarm --teammate methods --teammate evaluation \
  --prompt-file "/path/to/brief.md" --timeout 900
# 等价写法：cbe swarm --cwd "/path/to/workspace" --teammate methods --teammate evaluation \
#   --prompt-file "/path/to/brief.md" --timeout 900
```

任务单指定每位队员的章节或文件，由负责人汇总。未提供队员名时，至少需要两个队员完成任务。摘要里 `swarm.members` 列出各队员状态和运行后端，`swarm_unverified` 表示名单或完成状态未通过核验。

`--require-independent` 要求每位队员均由独立进程运行，实际后端不满足时执行结果为 `swarm_backend_mismatch`。本机 CodeBuddy 2.188.1 的原生团队实测采用 `in-process`。超时后使用 `resume_hint`，它保留原团队名、队员名单和负责人会话。

## 默认行为

| 项 | 默认值 |
| --- | --- |
| 模型 | `hy4flash` |
| 权限 | `bypassPermissions -y` + `CODEBUDDY_IS_SANDBOX=1` |
| 空闲超时 | 180 秒（收到新事件即重置） |
| 总超时 | 0（不限制） |
| 心跳 | 30 秒 |

## 环境变量

| 变量 | 说明 |
| --- | --- |
| `CODEBUDDY_EXECUTOR_MODEL` | 覆盖默认模型 |
| `CODEBUDDY_EXECUTOR_SANDBOX_PASS` | 设为 `0` 关闭默认的 `CODEBUDDY_IS_SANDBOX=1` |
| `CODEBUDDY_EXECUTOR_IDLE_TIMEOUT` | 空闲超时秒数（`0` 关闭） |
| `CODEBUDDY_EXECUTOR_TIMEOUT` | 总超时秒数（`0` 不限制） |
| `CODEBUDDY_EXECUTOR_PERMISSION_MODE` | 覆盖默认权限模式（`--readonly` 时仍固定为 `plan`） |
| `CODEBUDDY_EXECUTOR_HEARTBEAT` | 心跳间隔秒数（`0` 关闭） |

## 安全说明

插件默认以完全放行模式运行 CodeBuddy，便于无人值守执行。请只在可信仓库中使用，并注意：

- 用 `--readonly` 做只读分析，或加 `--no-sandbox-full-pass` 保留高危命令拦截
- 委派前在任务单中限定允许修改的目录与验收命令
- 子 Agent 返回后必须由主 Agent 检查 `git status` / `git diff` 并复核测试

## License

MIT
