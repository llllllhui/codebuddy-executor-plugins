"""Test the unified cbe command entry and install script wiring."""
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
CBE = REPO / "bin" / "cbe"

FAKE_CODEBUDDY = """#!/usr/bin/env python3
import json, os, sys
log = os.environ.get("FAKE_CODEBUDDY_ARGV_LOG")
if log:
    with open(log, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({
            "argv": sys.argv[1:],
            "sandbox": os.environ.get("CODEBUDDY_IS_SANDBOX"),
        }) + "\\n")
print(json.dumps({"type": "system", "subtype": "init", "session_id": "s1", "model": "fake"}), flush=True)
print(json.dumps({"type": "result", "subtype": "success", "is_error": False,
                  "session_id": "s1", "result": "done"}), flush=True)
"""


class CbeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.fakebin = self.dir / "fakebin"
        self.fakebin.mkdir()
        fake = self.fakebin / "codebuddy"
        fake.write_text(FAKE_CODEBUDDY, encoding="utf-8")
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        self.log = self.dir / "argv.log"
        self.env = os.environ.copy()
        self.env["PATH"] = f"{self.fakebin}{os.pathsep}{os.environ.get('PATH', '')}"
        self.env["FAKE_CODEBUDDY_ARGV_LOG"] = str(self.log)

    def tearDown(self):
        self.tmp.cleanup()

    def run_cbe(self, *args, cbe=CBE):
        return subprocess.run([str(cbe), *args], capture_output=True, text=True,
                              env=self.env, timeout=60)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines()]

    def test_version_and_help(self):
        result = self.run_cbe("version")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("cbe ", result.stdout)
        self.assertIn(str(REPO), result.stdout)
        self.assertIn("core/codebuddy-executor/scripts/run_codebuddy.sh", result.stdout)
        self.assertNotIn("default engine", result.stdout)
        self.assertEqual(self.run_cbe("help").returncode, 0)

    def test_resume_requires_session_id(self):
        result = self.run_cbe("resume")
        self.assertEqual(result.returncode, 2)
        self.assertIn("session_id", result.stderr)

    def test_run_forwards_prompt_and_defaults(self):
        result = self.run_cbe("--cwd", str(self.dir), "--no-auto-log", "--quiet", "hello world")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["ok"])
        call = self.calls()[0]
        self.assertEqual(call["sandbox"], "1")
        self.assertEqual(call["argv"][-2:], ["--", "hello world"])
        self.assertIn("bypassPermissions", call["argv"])
        self.assertIn("-y", call["argv"])

    def test_readonly_and_ignored_engine_alias(self):
        result = self.run_cbe("--engine", "codex", "readonly", "--cwd", str(self.dir),
                              "--no-auto-log", "--quiet", "look only")
        self.assertEqual(result.returncode, 0, result.stderr)
        call = self.calls()[0]
        self.assertIsNone(call["sandbox"])
        self.assertIn("plan", call["argv"])
        self.assertNotIn("-y", call["argv"])
        self.assertTrue(any("coordinator agent" in item for item in call["argv"]))

    def test_engine_flag_does_not_switch_implementation(self):
        base = self.run_cbe("--cwd", str(self.dir), "--no-auto-log", "--quiet", "same task")
        self.assertEqual(base.returncode, 0, base.stderr)
        for engine in ("workbuddy", "codex", "antigravity"):
            with self.subTest(engine=engine):
                result = self.run_cbe("--engine", engine, "--cwd", str(self.dir),
                                      "--no-auto-log", "--quiet", "same task")
                self.assertEqual(result.returncode, 0, result.stderr)
        base_summary = json.loads(base.stdout)
        base_summary.pop("duration_ms")
        engine_summary = json.loads(result.stdout)
        engine_summary.pop("duration_ms")
        self.assertEqual(engine_summary, base_summary)
        argv_by_engine = [call["argv"] for call in self.calls()[1:]]
        self.assertEqual(len(argv_by_engine), 3)
        self.assertEqual(argv_by_engine[0], argv_by_engine[1])
        self.assertEqual(argv_by_engine[1], argv_by_engine[2])
        unknown = self.run_cbe("--engine", "nope", "--cwd", str(self.dir), "x")
        self.assertEqual(unknown.returncode, 2)

    def test_resume_injects_session_id(self):
        result = self.run_cbe("resume", "abc123", "--cwd", str(self.dir),
                              "--no-auto-log", "--quiet", "continue")
        self.assertEqual(result.returncode, 0, result.stderr)
        argv = self.calls()[0]["argv"]
        self.assertEqual(argv[argv.index("-r") + 1], "abc123")

    def test_default_auto_log_when_log_dir_already_exists(self):
        # 回归：部分 Python 构建对已存在的 /tmp/codebuddy-executor 调用
        # Path.mkdir(exist_ok=True) 仍抛 EEXIST，脚本必须在目录已存在时正常跑通。
        log_dir = Path("/tmp/codebuddy-executor")
        os.makedirs(log_dir, mode=0o700, exist_ok=True)
        result = self.run_cbe("--cwd", str(self.dir), "--quiet", "hello")
        self.assertEqual(result.returncode, 0, result.stderr)
        summary = json.loads(result.stdout)
        self.assertTrue(summary["ok"], summary)
        raw_log = Path(summary["raw_log"])
        self.addCleanup(lambda: raw_log.exists() and raw_log.unlink())
        self.assertEqual(raw_log.parent, log_dir)
        self.assertTrue(raw_log.is_file())

    def test_symlink_dispatch_keeps_script_dir(self):
        link = self.dir / "cbe"
        link.symlink_to(CBE)
        result = self.run_cbe("--cwd", str(self.dir), "--no-auto-log", "--quiet", "hi", cbe=link)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["ok"])


if __name__ == "__main__":
    unittest.main()
