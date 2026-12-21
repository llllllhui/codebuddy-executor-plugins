"""Layout tests: single core implementation, generated platform copies, install wiring."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
CORE = REPO / "core" / "codebuddy-executor"
HOSTS = ("codex", "antigravity", "workbuddy")


def snapshot(directory):
    """Return {relative_path: (bytes, is_executable)} ignoring __pycache__."""
    files = {}
    for path in sorted(directory.rglob("*")):
        if "__pycache__" in path.parts or path.is_dir():
            continue
        relative = path.relative_to(directory).as_posix()
        files[relative] = (path.read_bytes(), os.access(path, os.X_OK))
    return files


class LayoutTests(unittest.TestCase):
    def test_platform_skill_copies_match_core(self):
        expected = snapshot(CORE)
        self.assertIn("SKILL.md", expected)
        self.assertIn("scripts/run_codebuddy.sh", expected)
        self.assertIn("scripts/swarm.py", expected)
        self.assertFalse(any("__pycache__" in part for part in expected))
        for host in HOSTS:
            with self.subTest(host=host):
                self.assertEqual(snapshot(REPO / host / "skills" / "codebuddy-executor"), expected)

    def test_cbe_targets_core_not_per_host_scripts(self):
        text = (REPO / "bin" / "cbe").read_text(encoding="utf-8")
        self.assertIn('SCRIPT="$ROOT/core/codebuddy-executor/scripts/run_codebuddy.sh"', text)
        self.assertNotIn('$ROOT/$ENGINE/skills/', text)

    def test_install_cbe_installs_shared_skill_and_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            (home / ".workbuddy" / "skills").mkdir(parents=True)
            (home / ".codex" / "skills").mkdir(parents=True)
            env = dict(os.environ, HOME=str(home),
                       CBE_BIN_DIR=str(home / "bin"),
                       CBE_AGENTS_SKILLS_DIR=str(home / ".agents" / "skills"))
            result = subprocess.run(["bash", str(REPO / "install.sh"), "cbe"],
                                    env=env, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

            cbe_link = home / "bin" / "cbe"
            self.assertTrue(cbe_link.is_symlink())
            self.assertEqual(cbe_link.resolve(), (REPO / "bin" / "cbe").resolve())

            shared = home / ".agents" / "skills" / "codebuddy-executor"
            self.assertEqual(snapshot(shared), snapshot(CORE))
            self.assertTrue(os.access(shared / "scripts" / "run_codebuddy.sh", os.X_OK))

            for holder in (home / ".workbuddy" / "skills", home / ".codex" / "skills"):
                link = holder / "codebuddy-executor"
                self.assertTrue(link.is_symlink(), link)
                self.assertEqual(link.resolve(), shared.resolve())

            self.assertEqual(snapshot(shared), snapshot(CORE))


if __name__ == "__main__":
    unittest.main()
