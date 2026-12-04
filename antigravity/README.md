# CodeBuddy Executor Plugin

Antigravity plugin for delegating self-contained implementation, debugging, and analysis subtasks to the local `codebuddy` CLI as an execution subagent.

## Install

Run `agy plugin install ./antigravity` from the repository root. If you downloaded the Antigravity ZIP from GitHub Releases, extract it and pass the directory containing `plugin.json` to `agy plugin install`. The wrapper requires Bash, Python 3.8 or later, and a signed-in CodeBuddy CLI.

## Defaults
- **Model**: `deepseek-v4.1-flash`
- **Permission mode**: `bypassPermissions` + `-y` + `CODEBUDDY_IS_SANDBOX=1` (full access without interactive prompts; pass `--no-sandbox-full-pass` or `--readonly` to restrict)
- **Streaming & Heartbeats**: Uses `--output-format stream-json`, writes raw JSONL events in real time to `/tmp/codebuddy-executor/` (or `--raw-log`), and prints live tool progress & liveness heartbeats on `stderr`
- **Timeout & Recovery**: Default `--idle-timeout 180` (resets on every event) and `--timeout 0` (no hard wall-clock kill); on timeout (exit `124`), still outputs compact JSON with `session_id`, `last_tool`, and `resume_hint` so work can resume immediately via `-r <session_id>`

## Contents
- `plugin.json`: Plugin metadata, logo reference, and starter prompts
- `assets/logo.svg`: Vector plugin icon
- `rules/AGENTS.md`: Active delegation policy while the plugin is enabled
- `skills/codebuddy-executor/SKILL.md`: Operating guide for the agent
- `skills/codebuddy-executor/scripts/run_codebuddy.sh`: CLI wrapper script with stream-json monitoring, idle/total timeouts, live heartbeats, session resume, and git worktree isolation

## Environment Overrides
- `CODEBUDDY_EXECUTOR_MODEL`: Override default model (default: `deepseek-v4.1-flash`)
- `CODEBUDDY_EXECUTOR_PERMISSION_MODE`: Override default permission mode (default: `bypassPermissions`)
- `CODEBUDDY_EXECUTOR_SANDBOX_PASS`: Set to `0` to disable `CODEBUDDY_IS_SANDBOX=1` by default (default: `1`)
- `CODEBUDDY_EXECUTOR_IDLE_TIMEOUT`: Default idle timeout in seconds (default: `180`; `0` disables)
- `CODEBUDDY_EXECUTOR_TIMEOUT`: Default hard total timeout in seconds (default: `0` = unlimited)
- `CODEBUDDY_EXECUTOR_HEARTBEAT`: Default `stderr` heartbeat interval in seconds (default: `30`; `0` disables)
