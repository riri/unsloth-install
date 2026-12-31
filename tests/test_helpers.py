"""Exercise generated helpers without packages, accounts, or system writes."""

import json
import os
from pathlib import Path
import pwd
import shlex
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "install-unsloth.sh"


class HelpersTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="unsloth-test-", dir="/tmp/opencode")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / 'service home "quoted"'
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.home.mkdir()
        self.venv = self.home / "studio/unsloth_studio/bin"
        self.venv.mkdir(parents=True)
        (self.venv / "activate").write_text("")
        (self.home / ".unsloth-pass").write_text("test-password\n")
        self.record = self.root / "record.json"
        self.env = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin", RECORD=str(self.record))
        for name in ("HF_TOKEN", "UNSLOTH_STUDIO_PASSWORD", "BIND_ADDRESS", "PORT",
                     "UNSLOTH_WORKSPACE"):
            self.env.pop(name, None)
        self.recorder(self.venv / "unsloth")

    def recorder(self, path):
        path.write_text(
            f"#!{sys.executable}\n"
            "import json, os, sys\n"
            "with open(os.environ['RECORD'], 'w') as f:\n"
            "    json.dump({'args': sys.argv[1:], 'env': dict(os.environ)}, f)\n"
        )
        path.chmod(0o755)

    def generate(self, dinit=True, user=None, reject=False):
        etc = self.root / "etc/dinit.d"
        if dinit:
            etc.mkdir(parents=True, exist_ok=True)
        source = SCRIPT.read_text().split(
            "# Check every generated file before redirecting into it.\n", 1
        )[1]
        source = source.replace("/etc/dinit.d", str(etc))
        source = source.replace("/var/log/dinit", str(self.root / "log/dinit"))
        source = source.replace("install -d -o root -g root", "install -d")
        values = {
            "UNSLOTH_DIR": str(self.home), "MODELS_DIR": str(self.root / "models cache"),
            "UNSLOTH_USER": user or pwd.getpwuid(os.getuid()).pw_name,
            "BIND_ADDRESS": "127.0.0.2", "PORT": "8123",
            "WORKSPACE_RELATIVE": "custom workspace",
        }
        prefix = "set -Eeuo pipefail\numask 022\n"
        prefix += "chown() { :; }\nprogress() { :; }\ndie() { echo \"$*\" >&2; exit 1; }\n"
        prefix += f"confirm() {{ {'exit 9' if reject else ':'}; }}\n"
        prefix += "\n".join(f"{k}={shlex.quote(v)}" for k, v in values.items()) + "\n"
        return subprocess.run(["bash", "-c", prefix + source], env=self.env,
                              text=True, capture_output=True)

    def launch(self, env=None):
        return subprocess.run([str(self.home / "start-server.sh"), "--extra", "two words"],
                              env=env or self.env, text=True, capture_output=True)

    def test_generation_and_launch_without_token_or_appimage(self):
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        service = (self.root / "etc/dinit.d/unsloth-studio").read_text()
        self.assertIn(f"run-as     = {pwd.getpwuid(os.getuid()).pw_name}", service)
        self.assertIn('\\"quoted\\"', service)
        self.assertTrue((self.root / "log/dinit").is_dir())
        for helper in ("start-server.sh", "unsloth-studio-dinit"):
            self.assertEqual((self.home / helper).stat().st_mode & 0o777, 0o755)
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        record = json.loads(self.record.read_text())
        self.assertEqual(record["args"], ["studio", "-H", "127.0.0.2", "-p", "8123",
                                          "--no-cloudflare", "--extra", "two words"])
        self.assertEqual(record["env"]["UNSLOTH_STUDIO_PASSWORD"], "test-password")
        self.assertNotIn("HF_TOKEN", record["env"])

    def test_token_auth_and_launch_overrides(self):
        self.assertEqual(self.generate(dinit=False).returncode, 0)
        (self.home / ".hf_token").write_text("file-token\n")
        auth = self.home / "studio/auth"
        auth.mkdir()
        (auth / "auth.db").touch()
        env = dict(self.env, BIND_ADDRESS="localhost", PORT="9000", HF_TOKEN="inherited")
        self.assertEqual(self.launch(env).returncode, 0)
        record = json.loads(self.record.read_text())
        self.assertEqual(record["env"]["HF_TOKEN"], "file-token")
        self.assertNotIn("UNSLOTH_STUDIO_PASSWORD", record["env"])
        self.assertEqual(record["args"][1:5], ["-H", "localhost", "-p", "9000"])
        (self.home / ".hf_token").unlink()
        self.assertEqual(self.launch(env).returncode, 0)
        self.assertEqual(json.loads(self.record.read_text())["env"]["HF_TOKEN"], "inherited")

    def test_wrong_service_user(self):
        self.assertEqual(self.generate(user="not-the-current-user").returncode, 0)
        self.assertNotEqual(self.launch().returncode, 0)
        self.assertFalse(self.record.exists())

    def test_desktop_workspace_and_failure(self):
        self.recorder(self.bin / "Unsloth-Desktop-Linux.AppImage")
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        wrapper = self.bin / "unsloth-desktop"
        self.assertEqual(wrapper.stat().st_mode & 0o777, 0o755)
        env = dict(self.env, HOME=str(self.root / "user"))
        result = subprocess.run([str(wrapper), "two words"], env=env, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        record = json.loads(self.record.read_text())
        self.assertEqual(record["args"], ["two words"])
        self.assertEqual(record["env"]["UNSLOTH_WORKSPACE"], str(self.root / "user/custom workspace"))
        self.assertTrue(Path(record["env"]["HF_HOME"]).is_dir())
        blocker = self.root / "not-a-directory"
        blocker.touch()
        self.record.unlink()
        env["UNSLOTH_WORKSPACE"] = str(blocker / "child")
        result = subprocess.run([str(wrapper)], env=env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.record.exists())

    def test_dinit_actions(self):
        self.assertEqual(self.generate().returncode, 0)
        ctl = self.bin / "dinitctl"
        ctl.write_text('#!/bin/sh\ncase "$1" in\n'
                       'is-started) test -f "$STATE" ;;\n'
                       'start) echo start >> "$ACTIONS"; touch "$STATE" ;;\n'
                       'stop) echo stop >> "$ACTIONS"; rm "$STATE" ;;\nesac\n')
        ctl.chmod(0o755)
        env = dict(self.env, STATE=str(self.root / "state"), ACTIONS=str(self.root / "actions"))
        helper = str(self.home / "unsloth-studio-dinit")
        for action in ("stop", "restart", "start", "restart", "stop", "stop"):
            result = subprocess.run([helper, action], env=env, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "actions").read_text().splitlines(),
                         ["start", "stop", "start", "stop"])
        for args in ([], ["invalid"]):
            self.assertNotEqual(subprocess.run([helper, *args], env=env,
                                               capture_output=True).returncode, 0)

    def test_output_protection(self):
        target = self.root / "untouched"
        target.write_text("original")
        for output in (self.home / "start-server.sh", self.home / "unsloth-studio-dinit",
                       self.root / "etc/dinit.d/unsloth-studio", self.bin / "unsloth-desktop"):
            with self.subTest(output=output):
                self.recorder(self.bin / "Unsloth-Desktop-Linux.AppImage")
                output.parent.mkdir(parents=True, exist_ok=True)
                if output.exists():
                    output.unlink()
                output.symlink_to(target)
                self.assertNotEqual(self.generate().returncode, 0)
                self.assertEqual(target.read_text(), "original")
                output.unlink()
        output = self.home / "start-server.sh"
        output.write_text("preserved")
        self.assertEqual(self.generate(reject=True).returncode, 9)
        self.assertEqual(output.read_text(), "preserved")


if __name__ == "__main__":
    unittest.main()
