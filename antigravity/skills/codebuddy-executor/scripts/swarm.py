"""Track a native CodeBuddy team and its streaming JSON input."""
import json
import os
from pathlib import Path
import re
import uuid


TERMINAL = {"completed", "failed", "stopped", "killed", "cancelled", "canceled"}
INDEPENDENT = {"detached-process", "tmux"}
NAME = re.compile(r"[a-z][a-z0-9-]{0,47}")


class TeamRun:
    def __init__(self, team_name, expected, require_independent, resume=None):
        self.name = team_name or f"executor-{uuid.uuid4().hex[:12]}"
        if not all(NAME.fullmatch(name) for name in [self.name, *expected]):
            raise ValueError("Team and teammate names must start with a lowercase letter and use a-z, 0-9 or hyphens (max 48).")
        if len(set(expected)) != len(expected):
            raise ValueError("Each --teammate name must be unique.")
        if "team-lead" in expected:
            raise ValueError("The name 'team-lead' is reserved by CodeBuddy.")
        self.expected = tuple(expected)
        self.require_independent = require_independent
        self.session_id = resume
        self.tasks = {}
        self.members = {}
        self.input = memoryview(b"")
        self.closed = False
        config_dir = os.environ.get("CODEBUDDY_CONFIG_DIR") or os.environ.get("CODEBUDDY_HOME")
        config = Path(config_dir).expanduser() if config_dir else Path.home() / ".codebuddy"
        self.runtime = config / "teams" / self.name / "runtime.json"
        if self.runtime.parent.exists() and not (resume and self.read_runtime()):
            raise ValueError(f"CodeBuddy team {self.name!r} already exists. Choose a new name or resume its lead session.")

    def read_runtime(self):
        try:
            data = json.loads(self.runtime.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None
        if (isinstance(data, dict) and self.session_id
                and data.get("teamName") == self.name and data.get("leadSessionId") == self.session_id):
            return data
        return None

    def prepare(self, command, env, prompt, permission_mode, resume):
        action = "Reuse this team if it exists, otherwise create it with TeamCreate." if resume else "Create it with TeamCreate."
        roster = (f"Assign exactly one native Agent teammate to each of these names: {', '.join(self.expected)}."
                  if self.expected else "Assign at least two native Agent teammates, each with one distinct assignment.")
        instruction = (
            f"Use native CodeBuddy Agent Teams. Team name: {self.name}. {action} "
            f"{roster} Use name and run_in_background=true when dispatching Agent teammates. "
            "Follow TeamCreate's routing instructions for team_name. "
            "Give each teammate only its assigned scope and avoid concurrent writes to the same files. "
            "Wait for their completion and integrate the results. Keep the team record available for verification. "
            "Use team messages and task tools for progress rather than reading the wrapper's live event log. "
            "When resuming, inspect completed work before dispatching or repeating an assignment."
        )
        message = {"type": "user", "message": {"role": "user", "content": [
            {"type": "text", "text": f"{instruction}\n\nTask:\n{prompt}"}
        ]}}
        self.input = memoryview((json.dumps(message, ensure_ascii=False) + "\n").encode("utf-8"))
        env["CODEBUDDY_CODE_EXPERIMENTAL_AGENT_TEAMS"] = "1"
        env.pop("CODEBUDDY_CODE_DISABLE_BACKGROUND_TASKS", None)
        command.extend(("--input-format", "stream-json", "--agent", "cli", "--swarm",
                        "--subagent-permission-mode", permission_mode))

    def send(self, pipe):
        try:
            self.input = self.input[os.write(pipe.fileno(), self.input):]
        except BlockingIOError:
            return
        except BrokenPipeError:
            self.input = memoryview(b"")

    def observe(self, event):
        """Return a short progress line only for a new task transition."""
        if self.session_id is None and event.get("type") == "system" and event.get("subtype") == "init":
            self.session_id = event.get("session_id")
        if not self.is_lead(event) or event.get("type") != "system":
            return None
        subtype = event.get("subtype")
        task_id = event.get("task_id")
        if not task_id or subtype not in {"task_started", "task_updated", "task_notification"}:
            return None
        status = event.get("status") or (event.get("patch") or {}).get("status") or "running"
        previous = self.tasks.get(task_id)
        if previous in TERMINAL and subtype == "task_started":
            return None
        self.tasks[task_id] = status
        if subtype == "task_started" or (status in TERMINAL and previous != status):
            return f"team task={task_id} status={status}"
        return None

    def is_lead(self, event):
        return not event.get("parent_tool_use_id") and event.get("session_id") in (None, self.session_id)

    def refresh(self):
        data = self.read_runtime()
        if not data:
            return
        for member in data.get("members") or []:
            if not isinstance(member, dict) or not isinstance(member.get("name"), str):
                continue
            self.members[member["name"]] = {
                "name": member["name"],
                "task_id": member.get("taskId"),
                "resume_id": member.get("resumeSessionId"),
                "backend": member.get("backendType"),
                "status": member.get("status"),
            }

    def roster(self):
        self.refresh()
        members = []
        for member in self.members.values():
            status = self.tasks.get(member["task_id"])
            members.append({**member, "status": status if status in TERMINAL else member["status"]})
        return members

    def close_when_done(self, pipe, result):
        if self.closed or result is None:
            return False
        if any(status not in TERMINAL for status in self.tasks.values()):
            return False
        if any(member["status"] not in TERMINAL for member in self.roster()):
            return False
        pipe.close()
        self.closed = True
        return True

    def report(self):
        members = self.roster()
        names = {member["name"] for member in members}
        missing = [name for name in self.expected if name not in names]
        unexpected = sorted(names.difference(self.expected)) if self.expected else []
        incomplete = [member["name"] for member in members if member["status"] != "completed"]
        independent = bool(members) and all(member["backend"] in INDEPENDENT for member in members)
        report = {
            "team": self.name, "runtime": str(self.runtime), "members": members,
            "missing": missing, "unexpected": unexpected, "incomplete": incomplete,
            "independent_processes": independent,
        }
        if missing or unexpected or incomplete or (not self.expected and len(members) < 2):
            return report, "swarm_unverified"
        if self.require_independent and not independent:
            return report, "swarm_backend_mismatch"
        return report, None

    def resume_flags(self):
        flags = ["--swarm", "--swarm-team", self.name]
        for name in self.expected:
            flags.extend(("--teammate", name))
        if self.require_independent:
            flags.append("--require-independent")
        return flags
