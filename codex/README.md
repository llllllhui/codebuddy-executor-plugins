# CodeBuddy Executor for Codex

Codex plugin that delegates well-scoped implementation, debugging, test-writing, and codebase-analysis subtasks to the local `codebuddy` CLI.

## Defaults

- Model: `hy4flash`
- Permissions: `--permission-mode bypassPermissions -y` with `CODEBUDDY_IS_SANDBOX=1`
- Streaming: `--output-format stream-json` with live stderr progress and a JSONL raw log in `/tmp/codebuddy-executor/`
- Timeout: 180s idle timeout (reset on every event), no hard wall-clock limit
- Recovery: on timeout (exit `124`) the wrapper still prints `session_id`, `last_tool`, `last_assistant_text`, and `resume_hint`

## Install

From this repository's root marketplace:

```bash
codex plugin marketplace add llllllhui/codebuddy-executor-plugins
codex plugin add codebuddy-executor@codebuddy-executor-codex
```

Or from a local checkout:

```bash
codex plugin marketplace add /path/to/codebuddy-executor-plugins
codex plugin add codebuddy-executor@codebuddy-executor-codex
```

## Contents

- `.codex-plugin/plugin.json`: Codex plugin metadata
- `assets/logo.svg`: plugin icon
- `skills/codebuddy-executor/`: generated copy of `core/codebuddy-executor/` (run `./scripts/sync-skills.sh` from the repo root after editing core; `SKILL.md`, `scripts/run_codebuddy.sh`, `scripts/swarm.py`)

## Environment overrides

- `CODEBUDDY_EXECUTOR_MODEL`: override the default model
- `CODEBUDDY_EXECUTOR_SANDBOX_PASS`: set to `0` to disable `CODEBUDDY_IS_SANDBOX=1`
- `CODEBUDDY_EXECUTOR_HEARTBEAT`: stderr heartbeat interval in seconds (default `30`; `0` disables)
