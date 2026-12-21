---
name: codebuddy-executor
description: 用户要求让本机 CodeBuddy CLI 执行、检查或恢复委派任务时使用，例如“交给 CodeBuddy 做”“让 CodeBuddy 开蜂群/团队”“在独立工作树里让 CodeBuddy 修测试”“继续上次 CodeBuddy 的任务”。支持原生蜂群多子代理、流式进度、独立 Git 工作树、只读计划和超时续跑。
---

# CodeBuddy Executor

本 Skill 只包含说明与脚本，依赖本机已登录的 `codebuddy` CLI、Bash 和 Python 3.8+（`python3` 在 `PATH` 中），无需连接器授权。

主 Agent 负责规划、拆分和注入任务上下文。CodeBuddy 负责按任务单执行。涉及代码修改时，主 Agent 必须在实际工作目录独立检查 `git status --short`、`git diff`（包括 staged diff 和新增文件），并运行或复核对应测试，完成验收后再汇报。禁止跳过 diff 或测试验收。禁止裸跑 `codebuddy --output-format json`。通过 PATH 中的 `cbe` 或本 SKILL.md 同目录的 `scripts/run_codebuddy.sh` 调用（两者是同一实现），优先只读取一行摘要，必要时按事件类型检索 `raw_log`。

默认模型为 `hy4flash`。默认执行同时设置 `--permission-mode bypassPermissions -y` 和子进程环境 `CODEBUDDY_IS_SANDBOX=1`。环境变量开启的是 CodeBuddy 的权限放行，执行范围由任务单限定。主 Agent 仅在用户授权的范围内委派。若本机没有已登录的 `codebuddy`，停止委派并告知用户需要先安装并登录 CodeBuddy CLI。

## 标准任务单

把 `executor` 设为本次加载的 `SKILL.md` 同目录下 `scripts/run_codebuddy.sh` 的绝对路径；如果 `cbe` 已在 `PATH` 中，下文所有 `"$executor"` 都可以直接替换为 `cbe`。把 `repo` 设为目标目录的绝对路径。用支持长时间等待的 Bash 工具运行。

```bash
"$executor" --cwd "$repo" <<'TASK'
目标
- 描述要完成的修改和可验证的结果。

上下文与范围
- 列出相关文件、入口、项目既有约定和允许修改的目录。
- 列出必须保持的行为。未经明确要求不要提交或推送。

验收
- 列出可运行的具体测试命令和预期结果。
- 结尾汇报改动文件、实际测试结果和遗留问题。
TASK
```

## 统一命令 cbe

`cbe` 是 `scripts/run_codebuddy.sh` 的便捷入口（`install.sh` 会软链到 `~/.local/bin/cbe`），其余参数与脚本完全一致：

```bash
cbe --cwd "$repo" "修复 auth 模块的测试"
cbe readonly --cwd "$repo" "梳理项目入口与测试覆盖"
cbe resume "$session_id" --cwd "$repo" "从上次进度继续"
cbe swarm --cwd "$repo" --teammate methods --prompt-file task.md --timeout 900
```

## 并行工作树

将不同任务交给独立命令会话，每个任务使用唯一工作树名和明确的基线分支。使用摘要里的 `workdir` 做独立 diff 和测试验收。主 Agent 负责后续整合。

```bash
"$executor" --cwd "$repo" -w task-a --worktree-branch main --prompt-file "$task_a"
"$executor" --cwd "$repo" -w task-b --worktree-branch main --prompt-file "$task_b"
```

`-w` 无名称时建议通过 heredoc 或 `--prompt-file` 传入任务，位置参数也可以写成 `-w -- '任务'`。如需额外目录，重复传入 `--add-dir`。相对目录按启动目录 `--cwd` 解析。

## 原生蜂群

用户要求蜂群、团队或每个子代理负责一个章节时，使用 `--swarm`。在任务单中明确队员与交付文件，每人只写自己的文件，由 CodeBuddy 主会话汇总，调用方验收。

```bash
"$executor" --cwd "$repo" --swarm --teammate methods --teammate evaluation \
  --prompt-file "$task_file" --timeout 900
```

每个 `--teammate` 指定一个必须完成的队员。省略全部名字时，至少需要两个完成的原生队员。包装器通过流式长连接等待主会话和后台任务完成，然后核对团队记录。在摘要中查看 `swarm.members` 的状态、恢复标识和实际后端。只有队员运行后端均为独立进程时，`swarm.independent_processes` 才为真。如果任务明确要求独立进程，追加 `--require-independent`，后端不合适时返回 `swarm_backend_mismatch`。CodeBuddy 2.188.1 本机实测会把该路径的队员登记为 `in-process`。

超时或队员漏派时，优先检查现有交付物和摘要中的 `swarm`，然后使用 `resume_hint`。续跑保留原团队名、队员名单和主会话 ID。不要把队员的会话 ID 用作团队负责人的恢复 ID。

## 只读检查

```bash
"$executor" --cwd "$repo" --readonly <<'TASK'
检查项目入口及测试覆盖，给出具体文件和改动方案。仅做只读分析，不要更改文件。
TASK
```

`--readonly` 使用 CodeBuddy 的 `plan` 模式，并移除 `-y` 与子进程的 `CODEBUDDY_IS_SANDBOX`。如仅需关闭沙箱权限放行，使用 `--no-sandbox-full-pass` 或设置 `CODEBUDDY_EXECUTOR_SANDBOX_PASS=0`。两者都保留 `bypassPermissions -y`。使用 `--no-default-guardrails` 可关闭默认追加的护栏。

## 超时后续跑

默认空闲超时 180 秒，收到新 JSON 事件即重新计时。使用 `--idle-timeout 0` 关闭空闲超时，使用 `--timeout` 设置总时限。心跳默认 30 秒，可用 `--heartbeat` 或 `CODEBUDDY_EXECUTOR_HEARTBEAT` 调整。进度和心跳写入 stderr，`--quiet` 关闭进度。原始 JSONL 默认写入 `/tmp/codebuddy-executor/`，可用 `--raw-log` 指定文件，或用 `--no-auto-log` 关闭自动日志。

退出码是 `124` 且本次已有进展时，先检查工作目录和摘要中的 `session_id`、`last_tool` 与 `last_assistant_text`，优先在同一工作目录用 `-r` 续跑一次。可复制摘要中的 `resume_hint` 后补上续跑任务单。工作树已创建时，使用已有工作树的路径。

```bash
"$executor" --cwd "$previous_workdir" -r "$session_id" <<'TASK'
从上次进度继续。先检查已有改动及测试现场，再完成剩余验收。避免重复执行已经生效的操作。
TASK
```

若没有可恢复的会话或续跑仍然失败，先验收现有改动和日志，再根据剩余任务决定如何继续。
