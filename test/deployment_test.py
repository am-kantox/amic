"""Exercise the real deployment script with isolated files and mocked services."""

import fcntl
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "ops/scripts/deploy-release.sh"


class DeploymentTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="amic-deployment-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "incoming").mkdir()
        (self.root / "releases").mkdir()
        self.commands = self.root / "commands"
        self.commands.mkdir()
        self.env = dict(os.environ, PATH=f"{self.commands}:{os.environ['PATH']}")
        self.env["TEST_ROOT"] = str(self.root)
        self.command("systemctl", "exit 0")
        self.command("sleep", "exit 0")
        self.command(
            "sudo",
            """printf '%s\\n' "$*" >> "$TEST_ROOT/service-commands"
if [ -e "$TEST_ROOT/restart-failure" ]; then
  rm "$TEST_ROOT/restart-failure"
  exit 1
fi
exit 0""",
        )
        self.command(
            "curl",
            """if [ -e "$TEST_ROOT/unhealthy" ]; then
  case "$(readlink "$TEST_ROOT/current")" in
    */old) exit 0 ;;
    *) exit 22 ;;
  esac
fi
exit 0""",
        )

    def command(self, name, body):
        path = self.commands / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def release(self, name):
        staging = self.root / "incoming" / name
        staging.mkdir()
        payload = self.root / "payload" / name / "bin"
        payload.mkdir(parents=True)
        for executable in ("amic", "migrate", "server"):
            path = payload / executable
            path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o755)
        with tarfile.open(staging / "amic-release.tar.gz", "w:gz") as archive:
            archive.add(payload, arcname="bin")
        (staging / "deploy-release.sh").write_text("uploaded script")

    def previous(self):
        old = self.root / "releases" / "old"
        old.mkdir()
        (self.root / "current").symlink_to(old)
        return old

    def deploy(self, name):
        return subprocess.run(
            ["sh", str(SCRIPT), name, str(self.root)],
            env=self.env, capture_output=True, text=True, timeout=10,
        )

    def test_success_and_duplicate_release_refusal(self):
        self.release("new")
        result = self.deploy("new")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "current").resolve(), self.root / "releases/new")
        self.assertFalse((self.root / "incoming/new").exists())
        self.assertNotEqual(self.deploy("new").returncode, 0)

    def test_health_failure_restores_previous_code(self):
        old = self.previous()
        self.release("new")
        (self.root / "unhealthy").touch()
        result = self.deploy("new")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.root / "current").resolve(), old)
        self.assertIn("Previous release restored", result.stdout)
        self.assertTrue((self.root / "incoming/new").exists())

    def test_restart_failure_restores_previous_code(self):
        old = self.previous()
        self.release("new")
        (self.root / "restart-failure").touch()
        self.assertNotEqual(self.deploy("new").returncode, 0)
        self.assertEqual((self.root / "current").resolve(), old)

    def test_first_failed_release_is_stopped(self):
        self.release("new")
        (self.root / "unhealthy").touch()
        result = self.deploy("new")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("stop amic", (self.root / "service-commands").read_text())

    def test_invalid_id_cannot_escape_root(self):
        self.assertEqual(self.deploy("../escape").returncode, 2)
        self.assertFalse((self.root / "service-commands").exists())

    def test_deployment_lock_prevents_concurrent_activation(self):
        self.release("new")
        with (self.root / ".deploy.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.deploy("new")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "current").exists())

    def test_pruning_preserves_previous_target_even_when_old(self):
        old = self.previous()
        os.utime(old, (1, 1))
        for number in range(8):
            path = self.root / "releases" / f"historical-{number}"
            path.mkdir()
            os.utime(path, (number + 2, number + 2))
        self.release("new")
        result = self.deploy("new")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(old.is_dir())
        self.assertEqual(len(list((self.root / "releases").iterdir())), 6)


if __name__ == "__main__":
    unittest.main()
