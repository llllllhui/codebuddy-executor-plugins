"""Test the packaged launchers against a controlled CodeBuddy JSONL session."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
WRAPPERS = [
    REPO / "core/codebuddy-executor/scripts/run_codebuddy.sh",
    *[
        REPO / host / "skills/codebuddy-executor/scripts/run_codebuddy.sh"
        for host in ("codex", "antigravity", "workbuddy")
    ],
]

FAKE = r"""
import json
import os
from pathlib import Path
import select
import sys


def emit(event_type, **fields):
    print(json.dumps({"type": event_type, "session_id": "lead-123", **fields}), flush=True)


emit("system", subtype="init", model="fake")
if "--swarm" not in sys.argv:
    if "--input-format" in sys.argv:
        sys.exit("unexpected native team options for single execution")
    emit("result", subtype="success", is_error=False, result="single")
    sys.exit(0)

assert "--input-format" in sys.argv
assert "CODEBUDDY_CODE_DISABLE_BACKGROUND_TASKS" not in os.environ
user = json.loads(sys.stdin.readline())["message"]["content"][0]["text"]
assert "run_in_background=true" in user
assert "Team name: test-team." in user
assert "alpha, beta" in user
assert "开始" in user

case = os.environ["EXECUTOR_TEST_CASE"]
members = []
for name in ("alpha", "beta"):
    if case == "missing" and name == "beta":
        continue
    backend = "detached-process" if case == "detached" else "in-process"
    members.append({"name": name, "taskId": "task-" + name, "backendType": backend,
                    "status": "running", "resumeSessionId": "session-" + name})
    emit("system", subtype="init", session_id="session-" + name)
    emit("system", subtype="task_started", task_id="task-" + name, task_type="Agent")

runtime = Path(os.environ["CODEBUDDY_CONFIG_DIR"]) / "teams/test-team/runtime.json"
runtime.parent.mkdir(parents=True)
runtime.write_text(json.dumps({"teamName": "test-team", "leadSessionId": "lead-123", "members": members}))
emit("result", session_id="session-alpha", subtype="success", is_error=False, result="nested")
emit("result", subtype="success", is_error=False, result="lead")
if select.select([sys.stdin], [], [], 0.20)[0]:
    sys.exit("stdin closed before workers completed")
if case == "timeout":
    sys.stdin.read()
    sys.exit(0)
for member in members:
    status = "failed" if case == "failed" and member["name"] == "beta" else "completed"
    emit("system", subtype="task_updated", task_id=member["taskId"], patch={"status": status})
assert sys.stdin.read() == ""
"""


class ExecutorTests(unittest.TestCase):
    def run_wrapper(self, wrapper, case, *options):
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            fake = directory / "codebuddy"
            fake.write_text(f"#!{sys.executable}\n{FAKE}", encoding="utf-8")
            fake.chmod(0o700)
            env = dict(os.environ, PATH=os.pathsep.join((work, str(Path(sys.executable).parent), os.environ["PATH"])),
                       CODEBUDDY_CONFIG_DIR=str(directory / "config"), EXECUTOR_TEST_CASE=case,
                       CODEBUDDY_CODE_DISABLE_BACKGROUND_TASKS="1")
            command = [str(wrapper), "--cwd", work, "--quiet", "--no-auto-log", "--timeout", "8"]
            if case != "single":
                command.extend(("--swarm", "--swarm-team", "test-team", "--teammate", "alpha", "--teammate", "beta"))
            result = subprocess.run([*command, *options, "开始"], env=env, capture_output=True, text=True, timeout=12)
        self.assertTrue(result.stdout, result.stderr)
        return result.returncode, json.loads(result.stdout)

    def test_normal_execution(self):
        for wrapper in WRAPPERS:
            with self.subTest(wrapper=wrapper):
                status, data = self.run_wrapper(wrapper, "single")
                self.assertEqual(status, 0)
                self.assertEqual(data["result"], "single")
                self.assertNotIn("swarm", data)

    def test_waits_for_workers_and_keeps_lead_session(self):
        for wrapper in WRAPPERS:
            with self.subTest(wrapper=wrapper):
                status, data = self.run_wrapper(wrapper, "success")
                self.assertEqual(status, 0, data)
                self.assertEqual(data["session_id"], "lead-123")
                self.assertEqual(data["result"], "lead")
                self.assertEqual([m["status"] for m in data["swarm"]["members"]], ["completed", "completed"])
                self.assertFalse(data["swarm"]["independent_processes"])

    def test_missing_or_failed_worker_prevents_success(self):
        for wrapper in WRAPPERS:
            for case, field in (("missing", "missing"), ("failed", "incomplete")):
                with self.subTest(wrapper=wrapper, case=case):
                    status, data = self.run_wrapper(wrapper, case)
                    self.assertNotEqual(status, 0)
                    self.assertEqual(data["subtype"], "swarm_unverified")
                    self.assertEqual(data["swarm"][field], ["beta"])
                    self.assertIn("--swarm-team test-team", data["resume_hint"])

    def test_strict_mode_reports_backend_mismatch(self):
        for wrapper in WRAPPERS:
            with self.subTest(wrapper=wrapper):
                status, data = self.run_wrapper(wrapper, "success", "--require-independent")
                self.assertNotEqual(status, 0)
                self.assertEqual(data["subtype"], "swarm_backend_mismatch")
                self.assertIsNone(data["resume_hint"])

    def test_strict_mode_accepts_reported_detached_processes(self):
        for wrapper in WRAPPERS:
            with self.subTest(wrapper=wrapper):
                status, data = self.run_wrapper(wrapper, "detached", "--require-independent")
                self.assertEqual(status, 0, data)
                self.assertTrue(data["swarm"]["independent_processes"])

    def test_active_worker_timeout_preserves_resume(self):
        for wrapper in WRAPPERS:
            with self.subTest(wrapper=wrapper):
                status, data = self.run_wrapper(wrapper, "timeout", "--idle-timeout", "0.8")
                self.assertEqual(status, 124, data)
                self.assertEqual(data["session_id"], "lead-123")
                self.assertEqual(data["swarm"]["incomplete"], ["alpha", "beta"])
                self.assertIn("--swarm-team test-team", data["resume_hint"])
