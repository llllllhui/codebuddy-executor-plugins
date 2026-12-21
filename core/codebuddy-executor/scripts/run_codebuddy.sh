#!/usr/bin/env bash
# Pass the supervisor on fd 3 so fd 0 can still carry the caller's prompt.
exec python3 -c 'import os; exec(compile(os.fdopen(3, "rb").read(), "<codebuddy-supervisor>", "exec"))' "$0" "$@" 3<<'PY'
import argparse
import contextlib
import datetime
import json
import math
import os
from pathlib import Path
import re
import selectors
import shlex
import signal
import stat
import subprocess
import sys
import time


DEFAULT_MODEL = "hy4flash"
DEFAULT_PERMISSION_MODE = os.environ.get("CODEBUDDY_EXECUTOR_PERMISSION_MODE") or "bypassPermissions"
GUARDRAILS = (
    "You are the execution subagent for the calling coordinator agent. "
    "Work only within the assigned scope. Do not run git commit or git push "
    "unless explicitly requested. End with the files changed, tests run and "
    "their results, and any unresolved issues."
)
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")


def seconds(value):
    try:
        number = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError("expected a nonnegative number of seconds")
    if not math.isfinite(number) or number < 0:
        raise argparse.ArgumentTypeError("expected a finite nonnegative number of seconds")
    return number


def parse_args():
    parser = argparse.ArgumentParser(
        prog="run_codebuddy.sh",
        description="Run CodeBuddy with JSONL logging and a compact final summary.",
    )
    parser.add_argument("--cwd", default=".", help="CodeBuddy launch directory")
    parser.add_argument("--model", default=os.environ.get("CODEBUDDY_EXECUTOR_MODEL") or DEFAULT_MODEL)
    parser.add_argument("--permission-mode", default=DEFAULT_PERMISSION_MODE, metavar="MODE")
    parser.add_argument("-r", "--resume", metavar="SESSION_ID")
    parser.add_argument("-w", "--worktree", nargs="?", const="", metavar="NAME")
    parser.add_argument("--worktree-branch", metavar="BRANCH")
    parser.add_argument("--add-dir", action="append", default=[], metavar="DIR")
    parser.add_argument("--prompt-file", type=Path, metavar="PATH")
    parser.add_argument("--append-system-prompt", action="append", default=[], metavar="TEXT")
    parser.add_argument("--no-default-guardrails", action="store_true")
    parser.add_argument("--no-sandbox-full-pass", action="store_true")
    parser.add_argument("--readonly", action="store_true")
    parser.add_argument("--swarm", action="store_true", help="Run and verify a native CodeBuddy Agent Team")
    parser.add_argument("--swarm-team", help="Team name (generated when omitted)")
    parser.add_argument("--teammate", action="append", default=[], metavar="NAME", help="Required teammate (repeatable)")
    parser.add_argument("--require-independent", action="store_true", help="Require every teammate to use a separate process")
    parser.add_argument("--raw-log", type=Path, metavar="PATH")
    parser.add_argument("--no-auto-log", action="store_true")
    parser.add_argument("--format", choices=("json", "text"), default="json")
    parser.add_argument("--idle-timeout", type=seconds,
                        default=os.environ.get("CODEBUDDY_EXECUTOR_IDLE_TIMEOUT", "180"), metavar="SEC")
    parser.add_argument("--timeout", type=seconds,
                        default=os.environ.get("CODEBUDDY_EXECUTOR_TIMEOUT", "0"), metavar="SEC")
    parser.add_argument("--heartbeat", type=seconds,
                        default=os.environ.get("CODEBUDDY_EXECUTOR_HEARTBEAT", "30"), metavar="SEC")
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument("prompt", nargs="*", help="prompt text, read from stdin when omitted")
    args = parser.parse_args(sys.argv[2:])
    if args.worktree_branch and args.worktree is None:
        parser.error("--worktree-branch requires --worktree")
    if args.prompt_file and args.prompt:
        parser.error("--prompt-file and a positional prompt are mutually exclusive")
    if not args.swarm and (args.swarm_team or args.teammate or args.require_independent):
        parser.error("Team options require --swarm")
    if args.swarm and args.resume and not args.swarm_team:
        parser.error("Resuming a swarm requires --swarm-team")
    return args


def make_command(args, launch_dir, team):
    if args.prompt_file:
        prompt = args.prompt_file.expanduser().read_text(encoding="utf-8")
    elif args.prompt:
        prompt = " ".join(args.prompt)
    else:
        prompt = "" if sys.stdin.isatty() else sys.stdin.read()
    if not prompt.strip():
        raise ValueError("Supply a nonempty prompt via arguments, --prompt-file, or stdin.")

    env = os.environ.copy()
    env.pop("CODEBUDDY_IS_SANDBOX", None)
    full_pass = (not args.readonly and not args.no_sandbox_full_pass
                 and env.get("CODEBUDDY_EXECUTOR_SANDBOX_PASS") != "0")
    if full_pass:
        env["CODEBUDDY_IS_SANDBOX"] = "1"
    mode = "plan" if args.readonly else args.permission_mode
    command = ["codebuddy", "-p", "--output-format", "stream-json", "--model", args.model,
               "--permission-mode", mode]
    if not args.readonly:
        command.append("-y")
    if args.resume:
        command.extend(("-r", args.resume))
    if args.worktree is not None:
        command.append("-w")
        if args.worktree:
            command.append(args.worktree)
    if args.worktree_branch:
        command.extend(("--worktree-branch", args.worktree_branch))
    for directory in args.add_dir:
        command.extend(("--add-dir", str(launch_dir / Path(directory).expanduser())))
    guardrails = [] if args.no_default_guardrails else [GUARDRAILS]
    system_prompt = "\n\n".join(guardrails + args.append_system_prompt)
    if system_prompt:
        command.extend(("--append-system-prompt", system_prompt))
    if team:
        team.prepare(command, env, prompt, mode, args.resume)
    else:
        command.extend(("--", prompt))
    return command, env, full_pass


def open_log(args, stack):
    if args.raw_log:
        path = args.raw_log.expanduser().absolute()
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW
    elif not args.no_auto_log:
        directory = Path("/tmp/codebuddy-executor")
        # 不用 exist_ok=True：部分 Python 构建（如 WorkBuddy 内置的 3.13）对已存在目录仍抛 FileExistsError
        try:
            directory.mkdir(mode=0o700)
        except FileExistsError:
            pass
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise OSError(f"Unsafe raw log directory: {directory}")
        timestamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        path = directory / f"run-{timestamp}-{os.getpid()}.jsonl"
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    else:
        return None, None
    fd = os.open(path, flags, 0o600)
    return str(path), stack.enter_context(os.fdopen(fd, "wb"))


def clip(value, limit):
    if len(value) <= limit:
        return value
    return value[:limit - 1] + "…"


def one_line(value, limit=220):
    clean = ANSI.sub("", str(value))
    clean = "".join(char if char.isprintable() or char.isspace() else " " for char in clean)
    return clip(" ".join(clean.split()), limit)


def progress(args, message):
    if not args.quiet:
        print(message, file=sys.stderr, flush=True)


def handle_event(event, summary, args):
    kind = event.get("type")
    if kind == "system" and event.get("subtype") == "init":
        for field in ("session_id", "model"):
            if event.get(field):
                summary[field] = event[field]
        if event.get("cwd"):
            summary["workdir"] = event["cwd"]
        progress(args, f"init session={summary['session_id']} model={summary['model']} "
                       f"log={summary['raw_log'] or '-'}")
    if kind not in ("assistant", "user"):
        return
    message = event.get("message") or {}
    for block in message.get("content") or []:
        if not isinstance(block, dict):
            continue
        block_type = block.get("type")
        if kind == "assistant" and block_type == "tool_use":
            inputs = block.get("input") or {}
            keys = ("command", "file_path", "pattern", "path", "query", "url")
            details = " ".join(f"{key}={one_line(inputs[key], 140)}"
                               for key in keys if key in inputs)
            name = one_line(block.get("name") or "unknown")
            summary["tool_calls"] += 1
            summary["last_tool"] = one_line(f"{name} {details}", 480)
            progress(args, f"tool start {summary['last_tool']}")
        elif kind == "assistant" and block_type == "text" and block.get("text"):
            summary["last_assistant_text"] = clip(block["text"], 600)
            progress(args, f"assistant {one_line(block['text'])}")
        elif kind == "user" and block_type == "tool_result":
            state = "error" if block.get("is_error") is True else "ok"
            tool_id = one_line(block.get("tool_use_id") or "-", 100)
            progress(args, f"tool end id={tool_id} status={state}")


def signal_group(pid, signum):
    try:
        os.killpg(pid, signum)
        return True
    except ProcessLookupError:
        return False


def monitor(proc, args, summary, log, started, team):
    last_event = last_heartbeat = started
    hard_deadline = started + args.timeout if args.timeout else math.inf
    next_check = 0.2
    kill_deadline = None
    shutdown_deadline = math.inf
    result = None
    buffers = {"events": bytearray(), "stderr": bytearray()}

    def handle_line(channel, line):
        nonlocal last_event, result
        if channel == "stderr":
            if line.strip():
                progress(args, f"codebuddy {one_line(line.decode('utf-8', errors='replace'))}")
            return
        if log:
            log.write(line)
            log.flush()
        try:
            event = json.loads(line)
        except (ValueError, UnicodeError):
            return
        if not isinstance(event, dict):
            return
        last_event = time.monotonic()
        if team:
            update = team.observe(event)
            if update:
                progress(args, update)
            if not team.is_lead(event):
                return
        handle_event(event, summary, args)
        if event.get("type") == "result":
            result = event

    with selectors.DefaultSelector() as selector:
        selector.register(proc.stdout, selectors.EVENT_READ, "events")
        selector.register(proc.stderr, selectors.EVENT_READ, "stderr")
        if team:
            os.set_blocking(proc.stdin.fileno(), False)
            selector.register(proc.stdin, selectors.EVENT_WRITE, "input")
        while True:
            now = time.monotonic()
            if proc.poll() is not None and not selector.get_map():
                if kill_deadline is None or not signal_group(proc.pid, 0):
                    break
            idle_deadline = last_event + args.idle_timeout if args.idle_timeout else math.inf
            deadlines = {"hard_timeout": hard_deadline, "idle_timeout": idle_deadline,
                         "shutdown_timeout": shutdown_deadline}
            reason = min(deadlines, key=deadlines.get)
            if kill_deadline is None and now >= deadlines[reason]:
                summary.update(timed_out=True, timeout_reason=reason)
                progress(args, f"timeout reason={reason} session={summary['session_id'] or '-'} "
                               f"idle={now - last_event:.1f}s pgid={proc.pid}")
                signal_group(proc.pid, signal.SIGTERM)
                kill_deadline = time.monotonic() + 3
            heartbeat_due = last_heartbeat + args.heartbeat if args.heartbeat else math.inf
            if kill_deadline is not None:
                if now >= kill_deadline:
                    signal_group(proc.pid, signal.SIGKILL)
                    break
                deadline = kill_deadline
            else:
                if now >= heartbeat_due:
                    last_heartbeat = now
                    heartbeat_due = now + args.heartbeat
                    last = summary["last_tool"] or summary["last_assistant_text"] or "-"
                    progress(args, f"alive session={summary['session_id'] or '-'} "
                                   f"idle={int(now - last_event)}s tools={summary['tool_calls']} "
                                   f"last={one_line(last)}")
                deadline = min(deadlines[reason], heartbeat_due)

            wait = min(next_check, max(0, deadline - time.monotonic()))
            for key, _ in selector.select(wait):
                if key.data == "input":
                    team.send(proc.stdin)
                    if not team.input:
                        selector.unregister(key.fileobj)
                    continue
                chunk = os.read(key.fd, 32768)
                buffer = buffers[key.data]
                if not chunk:
                    selector.unregister(key.fileobj)
                    if buffer:
                        handle_line(key.data, bytes(buffer))
                        buffer.clear()
                    continue
                buffer.extend(chunk)
                lines = buffer.split(b"\n")
                buffers[key.data] = lines.pop()
                for line in lines:
                    handle_line(key.data, line + b"\n")
                if key.data == "stderr" and len(buffers["stderr"]) > 32768:
                    handle_line("stderr", bytes(buffers["stderr"][:32768]))
                    buffers["stderr"].clear()
            if team and not team.input and team.close_when_done(proc.stdin, result):
                shutdown_deadline = time.monotonic() + 10

    if summary["timed_out"]:
        for channel, buffer in buffers.items():
            if buffer:
                handle_line(channel, bytes(buffer))
    proc.wait()
    return result


def resume_command(args, summary, launch_dir, full_pass, team):
    script = str(Path(sys.argv[1]).resolve())
    command = [script, "--cwd", summary["workdir"], "--model", summary["model"]]
    if args.readonly:
        command.append("--readonly")
    else:
        if args.permission_mode != DEFAULT_PERMISSION_MODE:
            command.extend(("--permission-mode", args.permission_mode))
        if not full_pass:
            command.append("--no-sandbox-full-pass")
    if args.no_default_guardrails:
        command.append("--no-default-guardrails")
    for prompt in args.append_system_prompt:
        command.extend(("--append-system-prompt", prompt))
    for directory in args.add_dir:
        command.extend(("--add-dir", str(launch_dir / Path(directory).expanduser())))
    if args.no_auto_log:
        command.append("--no-auto-log")
    if team:
        command.extend(team.resume_flags())
    command.extend(("-r", summary["session_id"]))
    return shlex.join(command)


def interrupt(signum, _frame):
    raise InterruptedError(signum)


def main():
    args = parse_args()
    launch_dir = Path(args.cwd).expanduser().resolve()
    summary = dict(ok=False, timed_out=False, timeout_reason=None, subtype=None,
                   model=args.model, workdir=str(launch_dir), session_id=args.resume,
                   duration_ms=None, num_turns=None, tool_calls=0, last_tool=None,
                   last_assistant_text=None, usage=None, permission_denials=[],
                   raw_log=None, resume_hint=None, result=None)
    started = time.monotonic()
    full_pass = False
    exit_code = 1
    proc = None
    team = None
    try:
        if args.swarm:
            sys.path.insert(0, str(Path(sys.argv[1]).resolve().parent))
            from swarm import TeamRun
            team = TeamRun(args.swarm_team, args.teammate, args.require_independent, args.resume)
        command, env, full_pass = make_command(args, launch_dir, team)
        with contextlib.ExitStack() as stack:
            summary["raw_log"], log = open_log(args, stack)
            signal.signal(signal.SIGINT, interrupt)
            signal.signal(signal.SIGTERM, interrupt)
            started = time.monotonic()
            proc = subprocess.Popen(command, cwd=launch_dir, env=env,
                                    stdin=subprocess.PIPE if team else subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    start_new_session=True, bufsize=0)
            with proc.stdout, proc.stderr, proc.stdin if team else contextlib.nullcontext():
                result = monitor(proc, args, summary, log, started, team)
            if result is not None:
                for field in ("subtype", "session_id", "duration_ms", "num_turns",
                              "usage", "permission_denials", "result"):
                    if result.get(field) is not None:
                        summary[field] = result[field]
            if summary["timed_out"]:
                exit_code = 124
                if result is None:
                    summary["subtype"] = "timeout"
                    summary["result"] = "CodeBuddy was stopped after the timeout."
            elif result is None:
                summary.update(subtype="missing_result",
                               result=f"CodeBuddy exited with status {proc.returncode} without a result event.")
            else:
                summary["ok"] = result.get("is_error") is False and proc.returncode == 0
                exit_code = 0 if summary["ok"] else 1
            if team:
                summary["swarm"], issue = team.report()
                if summary["ok"] and issue:
                    summary.update(ok=False, subtype=issue)
                    exit_code = 1
    except (OSError, ValueError) as error:
        if proc is not None:
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            if signal_group(proc.pid, signal.SIGTERM):
                end = time.monotonic() + 3
                while time.monotonic() < end and signal_group(proc.pid, 0):
                    proc.poll()
                    time.sleep(0.05)
                signal_group(proc.pid, signal.SIGKILL)
            proc.wait()
        if isinstance(error, InterruptedError):
            exit_code = 128 + error.args[0]
            summary.update(subtype="interrupted", result=f"Interrupted by signal {error.args[0]}.")
        else:
            summary.update(subtype="executor_error", result=str(error))

    if summary["duration_ms"] is None:
        summary["duration_ms"] = round((time.monotonic() - started) * 1000)
    if team and "swarm" not in summary:
        summary["swarm"], _ = team.report()
    if summary["session_id"] and not summary["ok"] and summary["subtype"] != "swarm_backend_mismatch":
        summary["resume_hint"] = resume_command(args, summary, launch_dir, full_pass, team)
    if summary["result"] is not None:
        value = summary["result"]
        rendered = value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)
        if len(rendered) > 6000:
            summary["result"] = clip(rendered, 6000)
    if args.format == "json":
        print(json.dumps(summary, ensure_ascii=False, separators=(",", ":")))
    else:
        if summary["result"] is not None:
            print(summary["result"])
        if team and not summary["ok"]:
            print(f"Swarm status: {summary['subtype']}")
        if summary["resume_hint"]:
            print(f"Resume: {summary['resume_hint']}")
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
PY
