# CodeBuddy Executor Plugins

把 Codex / Antigravity 中边界清晰的编码、调试、测试和分析子任务，委派给本机已登录的 [CodeBuddy CLI](https://cnb.cool/codebuddy/codebuddy-code) 执行。主 Agent 保留规划、上下文管理和最终验收。

## 特性

- **流式进度**：`--output-format stream-json`，实时输出工具调用与心跳
- **空闲超时**：默认 180 秒无新事件才中止，避免长任务被误杀
- **会话恢复**：超时后仍返回 `session_id` 与 `resume_hint`，可用 `-r` 续跑
- **隔离执行**：支持独立 git worktree（`-w`）和只读分析（`--readonly`）
- **完整日志**：原始 JSONL 默认写入 `/tmp/codebuddy-executor/`

## 仓库结构

```
.
├── .agents/plugins/marketplace.json   # Codex 插件市场清单
├── codex/                             # Codex 插件（.codex-plugin/plugin.json）
│   ├── .codex-plugin/plugin.json
│   ├── assets/logo.svg
│   └── skills/codebuddy-executor/
└── antigravity/                       # Antigravity 插件（plugin.json）
    ├── plugin.json
    ├── assets/logo.svg
    ├── rules/AGENTS.md
    └── skills/codebuddy-executor/
```

## 前置要求

- 已安装并登录 CodeBuddy CLI：`codebuddy --version`
- 已安装 Git
- 两版脚本均需要 Bash 和 Python 3.8+（`python3` 在 `PATH` 中）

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

## 版本包

两个插件的版本包均可从 [GitHub Releases](https://github.com/llllllhui/codebuddy-executor-plugins/releases) 下载。解压后，Codex 版可将解压目录作为 `codex plugin marketplace add` 的参数，再执行上面的 `codex plugin add` 命令。Antigravity 版可将解压目录作为 `agy plugin install` 的参数。

## 默认行为

| 项 | 默认值 |
| --- | --- |
| 模型 | `deepseek-v4.1-flash` |
| 权限 | `bypassPermissions -y` + `CODEBUDDY_IS_SANDBOX=1` |
| 空闲超时 | 180 秒（收到新事件即重置） |
| 总超时 | 0（不限制） |
| 心跳 | 30 秒 |

## 环境变量

| 变量 | 说明 |
| --- | --- |
| `CODEBUDDY_EXECUTOR_MODEL` | 覆盖默认模型 |
| `CODEBUDDY_EXECUTOR_SANDBOX_PASS` | 设为 `0` 关闭默认的 `CODEBUDDY_IS_SANDBOX=1` |
| `CODEBUDDY_EXECUTOR_IDLE_TIMEOUT` | 空闲超时秒数（仅 Antigravity 版，`0` 关闭） |
| `CODEBUDDY_EXECUTOR_TIMEOUT` | 总超时秒数（仅 Antigravity 版，`0` 不限制） |
| `CODEBUDDY_EXECUTOR_PERMISSION_MODE` | 覆盖默认权限模式（仅 Antigravity 版） |
| `CODEBUDDY_EXECUTOR_HEARTBEAT` | 心跳间隔秒数（`0` 关闭） |

## 安全说明

插件默认以完全放行模式运行 CodeBuddy，便于无人值守执行。请只在可信仓库中使用，并注意：

- 用 `--readonly` 做只读分析，或加 `--no-sandbox-full-pass` 保留高危命令拦截
- 委派前在任务单中限定允许修改的目录与验收命令
- 子 Agent 返回后必须由主 Agent 检查 `git status` / `git diff` 并复核测试

## License

MIT
