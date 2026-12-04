#!/usr/bin/env bash
set -euo pipefail

# Wrapper for invoking local CodeBuddy CLI as an execution subagent.
# Defaults:
#   - model: deepseek-v4.1-flash
#   - permissions: bypassPermissions + -y + CODEBUDDY_IS_SANDBOX=1
#   - streaming: --output-format stream-json with live stderr heartbeats & JSONL log
#   - timeout: idle-timeout=180s (resets on every stream event), total timeout=0 (unlimited)
#   - recovery: preserves session_id, last_tool, and last_assistant_text even on timeout (exit 124)

DEFAULT_MODEL="${CODEBUDDY_EXECUTOR_MODEL:-deepseek-v4.1-flash}"
DEFAULT_PERMISSION_MODE="${CODEBUDDY_EXECUTOR_PERMISSION_MODE:-bypassPermissions}"
DEFAULT_IDLE_TIMEOUT="${CODEBUDDY_EXECUTOR_IDLE_TIMEOUT:-180}"
DEFAULT_TOTAL_TIMEOUT="${CODEBUDDY_EXECUTOR_TIMEOUT:-0}"
DEFAULT_HEARTBEAT="${CODEBUDDY_EXECUTOR_HEARTBEAT:-30}"
DEFAULT_GUARDRAIL_PROMPT="You are acting as an execution subagent delegated by a coordinator agent. Stay strictly within the requested scope. Do NOT run git commit or git push unless explicitly instructed in the task. End your response with a concise summary listing: (1) files changed, (2) commands/tests run and their results, and (3) any remaining issues or blockers."

MODEL="$DEFAULT_MODEL"
PERMISSION_MODE="$DEFAULT_PERMISSION_MODE"
SKIP_PERMISSIONS=1
SANDBOX_FULL_PASS="${CODEBUDDY_EXECUTOR_SANDBOX_PASS:-1}"
READONLY_MODE=0
SWARM=0
SWARM_TEAM=""
REQUIRE_INDEPENDENT=0
TEAMMATES=()
WORKDIR="$(pwd)"
RESUME_ID=""
WORKTREE_SET=0
WORKTREE_NAME=""
WORKTREE_BRANCH=""
FORMAT="json" # json (compact summary) | text
RAW_LOG=""
NO_AUTO_LOG=0
TIMEOUT_SEC="$DEFAULT_TOTAL_TIMEOUT"
IDLE_TIMEOUT_SEC="$DEFAULT_IDLE_TIMEOUT"
HEARTBEAT_SEC="$DEFAULT_HEARTBEAT"
QUIET=0
PROMPT_FILE=""
NO_DEFAULT_GUARDRAILS=0
APPEND_SYSTEM_PROMPTS=()
ADD_DIRS=()
EXTRA_ARGS=()
POSITIONAL=()

usage() {
  cat <<'EOF'
Usage: run_codebuddy.sh [options] [prompt]

Options:
  --cwd <dir>                     Working directory for CodeBuddy (default: current directory)
  --model <id>                    Model ID (default: deepseek-v4.1-flash)
  --permission-mode <mode>        Permission mode (default: bypassPermissions)
  --readonly                      Safe read-only mode (plan mode, no -y, no CODEBUDDY_IS_SANDBOX)
  --swarm                         Run and verify a native CodeBuddy Agent Team
  --swarm-team <name>             Team name (generated when omitted)
  --teammate <name>               Required teammate (repeatable)
  --require-independent           Require every teammate to use a separate process
  --sandbox-full-pass             Set CODEBUDDY_IS_SANDBOX=1 to bypass HIGH/CRITICAL prompts (default: enabled)
  --no-sandbox-full-pass          Disable CODEBUDDY_IS_SANDBOX=1 (keep HIGH/CRITICAL permission checks)
  -r, --resume <session_id>       Resume a previous CodeBuddy session
  -w, --worktree [name]           Run inside an isolated git worktree (optional name)
  --worktree-branch <branch>      Base branch for --worktree
  --add-dir <dir>                 Extra directory accessible to tools (repeatable)
  --append-system-prompt <text>   Append extra system instructions (repeatable)
  --no-default-guardrails         Disable built-in subagent guardrail system prompt
  --prompt-file <path>            Read task prompt from file
  --format <json|text>            Final stdout format (default: json)
  --raw-log <path>                Stream raw JSONL events to this path (default: auto temp log under /tmp/codebuddy-executor/)
  --no-auto-log                   Do not keep an automatic JSONL log file unless --raw-log is given
  --idle-timeout <seconds>        Abort if no stream event arrives for N seconds (default: 180; 0 = disabled)
  --timeout <seconds>             Hard total timeout in seconds (default: 0 = unlimited)
  --heartbeat <seconds>           Periodic liveness heartbeat interval on stderr when waiting (default: 30; 0 = disabled)
  --quiet                         Suppress live progress & heartbeat lines on stderr
  --                              Pass remaining arguments directly to codebuddy
  -h, --help                      Show this help

Prompt input priority:
  1. --prompt-file <path>
  2. Positional prompt argument(s)
  3. Standard input (stdin)

Exit codes:
  0    Success (ok=true)
  124  Timed out (idle_timeout or total_timeout); stdout still contains compact JSON with session_id for -r resume
  1    Execution error or model error
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cwd)
      WORKDIR="$2"
      shift 2
      ;;
    --model)
      MODEL="$2"
      shift 2
      ;;
    --permission-mode)
      PERMISSION_MODE="$2"
      shift 2
      ;;
    --readonly)
      READONLY_MODE=1
      SKIP_PERMISSIONS=0
      SANDBOX_FULL_PASS=0
      shift
      ;;
    --swarm)
      SWARM=1
      shift
      ;;
    --swarm-team)
      SWARM_TEAM="$2"
      shift 2
      ;;
    --teammate)
      TEAMMATES+=("$2")
      shift 2
      ;;
    --require-independent)
      REQUIRE_INDEPENDENT=1
      shift
      ;;
    --sandbox-full-pass)
      SANDBOX_FULL_PASS=1
      shift
      ;;
    --no-sandbox-full-pass)
      SANDBOX_FULL_PASS=0
      shift
      ;;
    -r|--resume)
      RESUME_ID="$2"
      shift 2
      ;;
    -w|--worktree)
      WORKTREE_SET=1
      if [[ $# -ge 2 && "$2" != -* ]]; then
        WORKTREE_NAME="$2"
        shift 2
      else
        shift
      fi
      ;;
    --worktree-branch)
      WORKTREE_BRANCH="$2"
      shift 2
      ;;
    --add-dir)
      ADD_DIRS+=("$2")
      shift 2
      ;;
    --append-system-prompt)
      APPEND_SYSTEM_PROMPTS+=("$2")
      shift 2
      ;;
    --no-default-guardrails)
      NO_DEFAULT_GUARDRAILS=1
      shift
      ;;
    --prompt-file)
      PROMPT_FILE="$2"
      shift 2
      ;;
    --format)
      FORMAT="$2"
      shift 2
      ;;
    --raw-log)
      RAW_LOG="$2"
      shift 2
      ;;
    --no-auto-log)
      NO_AUTO_LOG=1
      shift
      ;;
    --idle-timeout)
      IDLE_TIMEOUT_SEC="$2"
      shift 2
      ;;
    --timeout)
      TIMEOUT_SEC="$2"
      shift 2
      ;;
    --heartbeat)
      HEARTBEAT_SEC="$2"
      shift 2
      ;;
    --quiet)
      QUIET=1
      shift
      ;;
    --)
      shift
      EXTRA_ARGS+=("$@")
      break
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

if ! command -v codebuddy >/dev/null 2>&1; then
  echo "Error: 'codebuddy' CLI not found in PATH." >&2
  exit 127
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: 'python3' is required for stream-json monitoring and timeout control." >&2
  exit 127
fi

if [[ "$FORMAT" != "json" && "$FORMAT" != "text" ]]; then
  echo "Error: --format must be 'json' or 'text', got '$FORMAT'." >&2
  exit 2
fi

if [[ "$SWARM" -eq 0 && ( -n "$SWARM_TEAM" || "$REQUIRE_INDEPENDENT" -eq 1 || ${#TEAMMATES[@]} -gt 0 ) ]]; then
  echo "Error: team options require --swarm." >&2
  exit 2
fi
if [[ "$SWARM" -eq 1 && -n "$RESUME_ID" && -z "$SWARM_TEAM" ]]; then
  echo "Error: resuming a swarm requires --swarm-team." >&2
  exit 2
fi

if [[ ! -d "$WORKDIR" ]]; then
  echo "Error: working directory does not exist: $WORKDIR" >&2
  exit 2
fi

PROMPT=""
if [[ -n "$PROMPT_FILE" ]]; then
  if [[ ! -f "$PROMPT_FILE" ]]; then
    echo "Error: prompt file not found: $PROMPT_FILE" >&2
    exit 2
  fi
  PROMPT="$(cat "$PROMPT_FILE")"
elif [[ ${#POSITIONAL[@]} -gt 0 ]]; then
  PROMPT="${POSITIONAL[*]}"
elif [[ ! -t 0 ]]; then
  PROMPT="$(cat)"
else
  echo "Error: no prompt provided. Pass positional text, --prompt-file, or stdin." >&2
  usage >&2
  exit 2
fi

if [[ -z "${PROMPT//[[:space:]]/}" ]]; then
  echo "Error: prompt is empty." >&2
  exit 2
fi

if [[ -z "$RAW_LOG" && "$NO_AUTO_LOG" -eq 0 ]]; then
  AUTO_LOG_DIR="/tmp/codebuddy-executor"
  mkdir -p "$AUTO_LOG_DIR"
  RAW_LOG="${AUTO_LOG_DIR}/run-$(date +%Y%m%d-%H%M%S)-$$.jsonl"
fi

if [[ "$READONLY_MODE" -eq 1 ]]; then
  PERMISSION_MODE="plan"
fi
CMD=(codebuddy -p --model "$MODEL" --permission-mode "$PERMISSION_MODE" --output-format stream-json)

if [[ "$SKIP_PERMISSIONS" -eq 1 && "$READONLY_MODE" -eq 0 ]]; then
  CMD+=(-y)
fi

if [[ -n "$RESUME_ID" ]]; then
  CMD+=(-r "$RESUME_ID")
fi

if [[ "$WORKTREE_SET" -eq 1 ]]; then
  if [[ -n "$WORKTREE_NAME" ]]; then
    CMD+=(-w "$WORKTREE_NAME")
  else
    CMD+=(-w)
  fi
  if [[ -n "$WORKTREE_BRANCH" ]]; then
    CMD+=(--worktree-branch "$WORKTREE_BRANCH")
  fi
fi

if [[ ${#ADD_DIRS[@]} -gt 0 ]]; then
  for d in "${ADD_DIRS[@]}"; do
    CMD+=(--add-dir "$d")
  done
fi

COMBINED_SYS_PROMPT=""
if [[ "$NO_DEFAULT_GUARDRAILS" -eq 0 ]]; then
  COMBINED_SYS_PROMPT="$DEFAULT_GUARDRAIL_PROMPT"
fi
if [[ ${#APPEND_SYSTEM_PROMPTS[@]} -gt 0 ]]; then
  for s in "${APPEND_SYSTEM_PROMPTS[@]}"; do
    if [[ -n "$COMBINED_SYS_PROMPT" ]]; then
      COMBINED_SYS_PROMPT+=$'\n\n'"$s"
    else
      COMBINED_SYS_PROMPT="$s"
    fi
  done
fi
if [[ -n "$COMBINED_SYS_PROMPT" ]]; then
  CMD+=(--append-system-prompt "$COMBINED_SYS_PROMPT")
fi

if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
  CMD+=("${EXTRA_ARGS[@]}")
fi

CMD+=("$PROMPT")

SCRIPT_PATH="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

exec python3 - \
  "$WORKDIR" \
  "$MODEL" \
  "$SANDBOX_FULL_PASS" \
  "$READONLY_MODE" \
  "$IDLE_TIMEOUT_SEC" \
  "$TIMEOUT_SEC" \
  "$HEARTBEAT_SEC" \
  "$QUIET" \
  "$FORMAT" \
  "$RAW_LOG" \
  "$SCRIPT_PATH" \
  "$SWARM" "$SWARM_TEAM" "$REQUIRE_INDEPENDENT" "$RESUME_ID" "${#TEAMMATES[@]}" ${TEAMMATES[@]+"${TEAMMATES[@]}"} \
  "${CMD[@]}" <<'PY'
import json
import os
from pathlib import Path
import select
import shlex
import signal
import subprocess
import sys
import time

(
    workdir,
    requested_model,
    sandbox_pass,
    readonly_mode,
    idle_timeout_s,
    total_timeout_s,
    heartbeat_s,
    quiet_s,
    out_format,
    raw_log_path,
    script_path,
) = sys.argv[1:12]
swarm, swarm_team, require_independent, resume, teammate_count = sys.argv[12:17]
command_start = 17 + int(teammate_count)
cmd = sys.argv[command_start:]

idle_timeout = float(idle_timeout_s)
total_timeout = float(total_timeout_s)
heartbeat_interval = float(heartbeat_s)
quiet = quiet_s == "1"

env = os.environ.copy()
env.pop("CODEBUDDY_IS_SANDBOX", None)
if sandbox_pass == "1" and readonly_mode == "0":
    env["CODEBUDDY_IS_SANDBOX"] = "1"

team = None
if swarm == "1":
    sys.path.insert(0, str(Path(script_path).resolve().parent))
    from swarm import TeamRun
    try:
        team = TeamRun(swarm_team, sys.argv[17:command_start], require_independent == "1", resume or None)
        team.prepare(cmd, env, cmd.pop(), cmd[cmd.index("--permission-mode") + 1], resume)
    except ValueError as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(2)

start_ts = time.monotonic()
last_activity_ts = start_ts
last_heartbeat_ts = start_ts


def fmt_elapsed(now=None):
    if now is None:
        now = time.monotonic()
    sec = max(0, int(now - start_ts))
    m, s = divmod(sec, 60)
    return f"{m:02d}:{s:02d}"


def log_progress(msg):
    if not quiet:
        sys.stderr.write(f"[codebuddy {fmt_elapsed()}] {msg}\n")
        sys.stderr.flush()


def truncate(text, limit=120):
    text = " ".join(str(text).split())
    if len(text) <= limit:
        return text
    return text[: limit - 1] + "…"


def summarize_tool(name, inp):
    if not isinstance(inp, dict):
        return name
    for key in ("command", "file_path", "path", "pattern", "query", "url", "description", "prompt"):
        val = inp.get(key)
        if val:
            return f"{name}: {truncate(val, 90)}"
    return name


raw_log_fp = None
if raw_log_path:
    parent = os.path.dirname(raw_log_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    log_fd = os.open(raw_log_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    raw_log_fp = os.fdopen(log_fd, "w", encoding="utf-8", buffering=1)

proc = subprocess.Popen(
    cmd,
    cwd=workdir,
    env=env,
    stdin=subprocess.PIPE if team else subprocess.DEVNULL,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    start_new_session=True,
)


def terminate_process_group():
    if proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.1)
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


state = {
    "session_id": team.session_id if team else None,
    "model": requested_model,
    "events": 0,
    "tool_calls": 0,
    "assistant_messages": 0,
    "last_tool": None,
    "last_assistant_text": "",
    "result_event": None,
    "stderr_lines": [],
    "timed_out": False,
    "timeout_reason": None,
}

stdout_buf = bytearray()
stderr_buf = bytearray()
stdout_fd = proc.stdout.fileno()
stderr_fd = proc.stderr.fileno()
os.set_blocking(stdout_fd, False)
os.set_blocking(stderr_fd, False)
open_fds = {stdout_fd, stderr_fd}
if team:
    os.set_blocking(proc.stdin.fileno(), False)


def handle_stdout_line(line_str):
    global last_activity_ts, last_heartbeat_ts
    line_str = line_str.strip()
    if not line_str:
        return
    if raw_log_fp is not None:
        raw_log_fp.write(line_str + "\n")
        raw_log_fp.flush()

    now = time.monotonic()
    last_activity_ts = now
    state["events"] += 1

    try:
        evt = json.loads(line_str)
    except json.JSONDecodeError:
        return

    if not isinstance(evt, dict):
        return

    if team:
        update = team.observe(evt)
        if update:
            log_progress(update)
        if not team.is_lead(evt):
            return
    sid = evt.get("session_id")
    if sid and not state["session_id"]:
        state["session_id"] = sid

    etype = evt.get("type")
    subtype = evt.get("subtype")

    if etype == "system" and subtype == "init":
        if evt.get("model"):
            state["model"] = evt["model"]
        log_progress(
            f"init session={state['session_id'] or 'unknown'} model={state['model']}"
            + (f" log={raw_log_path}" if raw_log_path else "")
        )
        last_heartbeat_ts = now
    elif etype == "assistant":
        state["assistant_messages"] += 1
        msg = evt.get("message") or {}
        if msg.get("model"):
            state["model"] = msg["model"]
        contents = msg.get("content") or []
        texts = []
        for item in contents:
            if not isinstance(item, dict):
                continue
            ctype = item.get("type")
            if ctype == "tool_use":
                state["tool_calls"] += 1
                summary = summarize_tool(item.get("name", "Tool"), item.get("input"))
                state["last_tool"] = summary
                log_progress(f"tool#{state['tool_calls']} {summary}")
                last_heartbeat_ts = now
            elif ctype == "text" and item.get("text"):
                texts.append(item["text"])
        if texts:
            joined = "".join(texts).strip()
            if joined:
                state["last_assistant_text"] = joined
                log_progress(f"msg#{state['assistant_messages']}: {truncate(joined, 100)}")
                last_heartbeat_ts = now
    elif etype == "user":
        msg = evt.get("message") or {}
        contents = msg.get("content") or []
        for item in contents:
            if isinstance(item, dict) and item.get("type") == "tool_result":
                err_tag = " (error)" if item.get("is_error") else ""
                log_progress(f"tool#{state['tool_calls']} done{err_tag}")
                last_heartbeat_ts = now
    elif etype == "result":
        state["result_event"] = evt
        if evt.get("session_id"):
            state["session_id"] = evt["session_id"]


def drain_fd(fd):
    chunks = []
    while True:
        try:
            data = os.read(fd, 65536)
        except BlockingIOError:
            break
        if not data:
            return b"".join(chunks), True
        chunks.append(data)
    return b"".join(chunks), False


shutdown_deadline = None
interrupted = None


def interrupt(signum, _frame):
    raise InterruptedError(signum)


if team:
    signal.signal(signal.SIGINT, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
try:
    while open_fds:
        now = time.monotonic()
        if shutdown_deadline is not None and now >= shutdown_deadline:
            state.update(timed_out=True, timeout_reason="shutdown_timeout")
            terminate_process_group()
            break

        if total_timeout > 0 and (now - start_ts) >= total_timeout:
            state["timed_out"] = True
            state["timeout_reason"] = f"total_timeout({int(total_timeout)}s)"
            log_progress(
                f"TIMEOUT {state['timeout_reason']} session={state['session_id'] or 'unknown'} "
                f"last_tool={state['last_tool'] or 'none'}"
            )
            terminate_process_group()
            break

        if idle_timeout > 0 and (now - last_activity_ts) >= idle_timeout:
            state["timed_out"] = True
            state["timeout_reason"] = f"idle_timeout({int(idle_timeout)}s)"
            log_progress(
                f"TIMEOUT {state['timeout_reason']} session={state['session_id'] or 'unknown'} "
                f"last_tool={state['last_tool'] or 'none'}"
            )
            terminate_process_group()
            break

        if heartbeat_interval > 0 and (now - last_heartbeat_ts) >= heartbeat_interval:
            idle_for = int(now - last_activity_ts)
            log_progress(
                f"alive session={state['session_id'] or 'starting'} "
                f"idle={idle_for}s tools={state['tool_calls']} "
                f"last={state['last_tool'] or 'thinking'}"
            )
            last_heartbeat_ts = now

        write_fds = [proc.stdin.fileno()] if team and team.input else []
        ready, writable, _ = select.select(list(open_fds), write_fds, [], 0.5)
        if writable:
            team.send(proc.stdin)
        for fd in ready:
            data, eof = drain_fd(fd)
            if fd == stdout_fd:
                if data:
                    stdout_buf.extend(data)
                    while True:
                        idx = stdout_buf.find(b"\n")
                        if idx == -1:
                            break
                        raw_line = bytes(stdout_buf[:idx])
                        del stdout_buf[: idx + 1]
                        handle_stdout_line(raw_line.decode("utf-8", errors="replace"))
                if eof:
                    if stdout_buf:
                        handle_stdout_line(bytes(stdout_buf).decode("utf-8", errors="replace"))
                        stdout_buf.clear()
                    open_fds.discard(fd)
            elif fd == stderr_fd:
                if data:
                    stderr_buf.extend(data)
                    while True:
                        idx = stderr_buf.find(b"\n")
                        if idx == -1:
                            break
                        err_line = bytes(stderr_buf[:idx]).decode("utf-8", errors="replace").strip()
                        del stderr_buf[: idx + 1]
                        if err_line:
                            state["stderr_lines"].append(err_line)
                if eof:
                    if stderr_buf:
                        err_line = bytes(stderr_buf).decode("utf-8", errors="replace").strip()
                        if err_line:
                            state["stderr_lines"].append(err_line)
                        stderr_buf.clear()
                    open_fds.discard(fd)

        if team and not team.input and team.close_when_done(proc.stdin, state["result_event"]):
            shutdown_deadline = time.monotonic() + 10
        if proc.poll() is not None and not ready:
            # Final non-blocking drain after process exit
            for fd in list(open_fds):
                data, eof = drain_fd(fd)
                if fd == stdout_fd and data:
                    stdout_buf.extend(data)
                    while True:
                        idx = stdout_buf.find(b"\n")
                        if idx == -1:
                            break
                        raw_line = bytes(stdout_buf[:idx])
                        del stdout_buf[: idx + 1]
                        handle_stdout_line(raw_line.decode("utf-8", errors="replace"))
                elif fd == stderr_fd and data:
                    stderr_buf.extend(data)
                if eof or not data:
                    if fd == stdout_fd and stdout_buf:
                        handle_stdout_line(bytes(stdout_buf).decode("utf-8", errors="replace"))
                        stdout_buf.clear()
                    elif fd == stderr_fd and stderr_buf:
                        err_line = bytes(stderr_buf).decode("utf-8", errors="replace").strip()
                        if err_line:
                            state["stderr_lines"].append(err_line)
                        stderr_buf.clear()
                    open_fds.discard(fd)
except InterruptedError as error:
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    interrupted = error.args[0]
    terminate_process_group()
finally:
    if team:
        proc.stdin.close()
    if raw_log_fp is not None:
        raw_log_fp.close()

returncode = proc.wait()
elapsed_ms = int((time.monotonic() - start_ts) * 1000)
res = state["result_event"]

if interrupted:
    ok = False
    subtype = "interrupted"
    result_text = f"Interrupted by signal {interrupted}."
    exit_code = 128 + interrupted
elif state["timed_out"]:
    ok = False
    subtype = "timeout"
    result_text = ""
    exit_code = 124
elif res is not None:
    ok = res.get("is_error") is False and returncode == 0
    subtype = res.get("subtype") or ("success" if ok else "error")
    result_text = res.get("result") or ""
    exit_code = 0 if ok else (returncode if returncode != 0 else 1)
else:
    ok = False
    subtype = "no_result"
    result_text = state["last_assistant_text"]
    exit_code = returncode if returncode != 0 else 1

if team:
    swarm_report, issue = team.report()
    if ok and issue:
        ok, subtype, exit_code = False, issue, 1

resume_hint = None
if state["session_id"]:
    resume_args = [script_path, "--cwd", workdir, "--model", requested_model]
    if readonly_mode == "1":
        resume_args.append("--readonly")
    else:
        resume_args.extend(("--permission-mode", cmd[cmd.index("--permission-mode") + 1]))
        if sandbox_pass != "1":
            resume_args.append("--no-sandbox-full-pass")
    if team:
        resume_args.extend(team.resume_flags())
    resume_args.extend((
        "-r", state["session_id"],
        "Continue from where you left off, inspect current workspace state, and finish the remaining steps.",
    ))
    resume_hint = shlex.join(resume_args)

summary = {
    "ok": ok,
    "timed_out": state["timed_out"],
    "timeout_reason": state["timeout_reason"],
    "subtype": subtype,
    "model": state["model"],
    "workdir": workdir,
    "session_id": state["session_id"],
    "duration_ms": (res.get("duration_ms") if isinstance(res, dict) and res.get("duration_ms") is not None else elapsed_ms),
    "num_turns": (res.get("num_turns") if isinstance(res, dict) else None),
    "tool_calls": state["tool_calls"],
    "last_tool": state["last_tool"],
    "last_assistant_text": truncate(state["last_assistant_text"], 500) if state["timed_out"] or not ok else None,
    "usage": (res.get("usage") if isinstance(res, dict) else None),
    "permission_denials": (res.get("permission_denials") if isinstance(res, dict) and res.get("permission_denials") is not None else []),
    "raw_log": raw_log_path or None,
    "resume_hint": resume_hint if not ok and subtype != "swarm_backend_mismatch" else None,
    "result": result_text,
}
if team:
    summary["swarm"] = swarm_report

if not ok and state["stderr_lines"]:
    summary["stderr_tail"] = state["stderr_lines"][-10:]

log_progress(
    f"finished ok={str(ok).lower()} timed_out={str(state['timed_out']).lower()} "
    f"tools={state['tool_calls']} session={state['session_id'] or 'none'}"
)

if out_format == "text":
    if result_text:
        sys.stdout.write(result_text + ("\n" if not result_text.endswith("\n") else ""))
    elif state["timed_out"]:
        sys.stdout.write(
            f"[TIMEOUT: {state['timeout_reason']}] session_id={state['session_id']} "
            f"last_tool={state['last_tool']}\n"
        )
    if team and not ok:
        print(f"Swarm status: {subtype}")
else:
    sys.stdout.write(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
sys.stdout.flush()
sys.exit(exit_code)
PY
