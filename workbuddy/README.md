# CodeBuddy Executor for WorkBuddy

WorkBuddy plugin that delegates well-scoped implementation, debugging, test-writing, and codebase-analysis subtasks to the local `codebuddy` CLI. The main agent keeps planning, context management, and final verification.

## Defaults

- Model: `hy4flash`
- Permissions: `--permission-mode bypassPermissions -y` with `CODEBUDDY_IS_SANDBOX=1`
- Streaming: `--output-format stream-json` with live stderr progress and a JSONL raw log in `/tmp/codebuddy-executor/`
- Timeout: 180s idle timeout (reset on every event), no hard wall-clock limit
- Recovery: on timeout (exit `124`) the wrapper still prints `session_id`, `last_tool`, `last_assistant_text`, and `resume_hint`
- Swarm: `--swarm` runs a native CodeBuddy Agent Team and verifies teammate completion and backend

## Install

Copy this directory into the WorkBuddy local plugin marketplace as `codebuddy-executor`, then register it:

```bash
mkdir -p ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local
cp -R workbuddy ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local/codebuddy-executor
python3 /Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/resources/plugins/workbuddy-builtin/skills/plugin-creator/scripts/register_plugin.py \
  ~/.workbuddy/plugins/marketplaces/workbuddy-plugins-local/codebuddy-executor
```

Then open the WorkBuddy plugin market, find **CodeBuddy 执行器** under the local marketplace (`workbuddy-plugins-local`), and install/enable it. Requirements: a signed-in `codebuddy` CLI (`codebuddy --version`), Git, Bash, and Python 3.8+ (`python3` on `PATH`).

## Contents

- `.codebuddy-plugin/plugin.json`: WorkBuddy plugin manifest (Agent Plugins 1.0.0 + `extensions["ai.workbuddy"]`)
- `ai.workbuddy/assets/icon.svg`: plugin icon
- `skills/codebuddy-executor/`: generated copy of `core/codebuddy-executor/` (run `./scripts/sync-skills.sh` from the repo root after editing core; `SKILL.md`, `scripts/run_codebuddy.sh`, `scripts/swarm.py` with stream-json monitoring, idle/total timeouts, heartbeats, session resume, git worktree isolation, and swarm verification)

## Environment overrides

- `CODEBUDDY_EXECUTOR_MODEL`: override the default model
- `CODEBUDDY_EXECUTOR_SANDBOX_PASS`: set to `0` to disable `CODEBUDDY_IS_SANDBOX=1`
- `CODEBUDDY_EXECUTOR_HEARTBEAT`: stderr heartbeat interval in seconds (default `30`; `0` disables)
