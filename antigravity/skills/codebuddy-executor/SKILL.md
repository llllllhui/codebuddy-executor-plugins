---
name: codebuddy-executor
description: Delegate tasks to the local CodeBuddy CLI, run native multi-agent swarms, or resume a CodeBuddy session. Supports streaming progress, idle timeouts, and Git worktrees.
---

# CodeBuddy Executor

Delegate well-scoped execution tasks to the local `codebuddy` CLI while keeping planning, context management, and final verification in the main agent.

## Wrapper Script

Always invoke CodeBuddy via the bundled wrapper script instead of running raw `codebuddy -p --output-format json` directly:

```bash
SCRIPT="$HOME/.gemini/config/plugins/codebuddy-executor/skills/codebuddy-executor/scripts/run_codebuddy.sh"
```

### Default Configuration
- **Model**: `deepseek-v4.1-flash`
- **Permission mode**: `--permission-mode bypassPermissions -y` with `CODEBUDDY_IS_SANDBOX=1` enabled by default (unrestricted full-access execution without interactive prompts)
- **Streaming & Logging**: Uses `--output-format stream-json`, streams raw JSONL events in real time to `/tmp/codebuddy-executor/run-*.jsonl` (or `--raw-log <path>`), and prints compact live progress + liveness heartbeats to `stderr`.
- **Timeout strategy**:
  - `--idle-timeout 180` (default): only aborts if **no new stream event** arrives for 180s (resets on every tool call/output so active long tasks are not killed prematurely).
  - `--timeout 0` (default): no hard wall-clock kill unless explicitly requested; combine with Antigravity `run_command`'s `NotificationTimeoutSeconds` (soft reminder) for long tasks.
  - `--heartbeat 30` (default): prints an `alive` status line on `stderr` every 30s while waiting on a long tool call or model turn.
- **Output**: Compact JSON on `stdout` containing `ok`, `timed_out`, `timeout_reason`, `model`, `session_id`, `duration_ms`, `num_turns`, `tool_calls`, `last_tool`, `usage`, `permission_denials`, `raw_log`, `resume_hint`, and `result`.
- **Built-in guardrails**: Automatically appends a subagent instruction reminding CodeBuddy to stay in scope, avoid `git commit`/`git push` unless asked, and report changed files + test results.

## Usage Patterns

### 1. Standard Subtask (via stdin heredoc — preferred for multi-line prompts)

```bash
"$HOME/.gemini/config/plugins/codebuddy-executor/skills/codebuddy-executor/scripts/run_codebuddy.sh" \
  --cwd "/path/to/repo" <<'EOF'
Goal: <clear objective>
Target files:
- path/to/file_a.py
- path/to/file_b.py
Constraints:
- Use the project .venv interpreter (.venv/bin/python)
- Do not modify unrelated files or commit changes
Verification:
- Run: .venv/bin/pytest tests/test_foo.py -q
EOF
```

### 2. Long-Running Tasks & Timeout Recovery (`-r <session_id>`)

1. Launch via `run_command` with `NotificationTimeoutSeconds` (e.g., `180`) instead of a short hard `--timeout`.
2. When notified that the background task is still running, check `manage_task(status)`: the live `stderr` heartbeat shows the exact `session_id`, tool calls (`tool#N ...`), and idle duration. If it is actively making progress, let it continue.
3. If the wrapper exits with code `124` (`timed_out: true`), its JSON includes `session_id`, `last_tool`, `last_assistant_text`, `raw_log`, and `resume_hint`. Use `resume_hint` to retain the original permission settings. If you construct the command yourself, repeat the original permission flags and resume in the same working directory:

```bash
"$HOME/.gemini/config/plugins/codebuddy-executor/skills/codebuddy-executor/scripts/run_codebuddy.sh" \
  --cwd "/path/to/repo" \
  -r "<session_id>" \
  "Previous run timed out. Inspect current workspace state, finish the remaining steps, and run the verification command."
```

- **Recovery policy**: If a task times out after making real progress (`tool_calls > 0` or files changed), resume once via `-r <session_id>`. If it stalls again on the same step, inspect `raw_log` / `git diff` and either split the task into smaller pieces or take over in the main agent.

### 3. Parallel / Isolated Execution (`--worktree`)

When running multiple CodeBuddy subtasks that edit code in the same Git repo simultaneously, isolate each worker in its own git worktree:

```bash
"$HOME/.gemini/config/plugins/codebuddy-executor/skills/codebuddy-executor/scripts/run_codebuddy.sh" \
  --cwd "/path/to/repo" \
  -w "cb-task-a" \
  --prompt-file "/tmp/task_a.md"
```

### 4. Read-Only Analysis (`--readonly`)

For pure investigation, log analysis, or code review without risking edits:

```bash
"$HOME/.gemini/config/plugins/codebuddy-executor/skills/codebuddy-executor/scripts/run_codebuddy.sh" \
  --cwd "/path/to/repo" \
  --readonly \
  "Trace where config overrides are merged and list file:line references."
```

### 5. Permission Downgrade (`--no-sandbox-full-pass`)

`CODEBUDDY_IS_SANDBOX=1` is enabled by default for full-access execution. If you want CodeBuddy to still block `HIGH/CRITICAL` commands for a cautious task, pass `--no-sandbox-full-pass` (or `--readonly` for pure read-only inspection).

## Delegation Best Practices

For a requested native swarm, run `"$SCRIPT" --cwd "$repo" --swarm --teammate methods --teammate evaluation --prompt-file "$task_file" --timeout 900`. Map each teammate to a distinct assignment and output path in the brief, and let the lead integrate the results. If no `--teammate` names are supplied, the wrapper requires at least two completed native teammates.

Check `swarm.members` for completion and the actual backend. Add `--require-independent` when separate OS processes are required. CodeBuddy 2.188.1 registered teammates as `in-process` during local testing. For recovery, use `resume_hint`, which preserves the original team, roster and lead session ID.

1. **Self-contained briefs**: CodeBuddy does not share this conversation's history. Always include exact file paths, environment/venv paths, constraints, and the minimal verification command to run (avoid triggering full slow test suites unless required).
2. **Right-sized scope**: Break large multi-phase work into 2–5 minute verifiable subtasks so each run finishes cleanly.
3. **Mandatory verification**: After CodeBuddy returns:
   - Check `ok`, `timed_out`, and `permission_denials` in the returned JSON.
   - Inspect `git status` and `git diff` in the workspace before trusting claimed changes.
   - Re-run or independently verify critical tests if the change is non-trivial.
