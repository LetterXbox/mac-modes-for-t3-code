import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "push-modes.py"
spec = importlib.util.spec_from_file_location("push_modes", SCRIPT)
push_modes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(push_modes)
EXAMPLES = ROOT / "examples" / "modes.json"
CASES = json.loads((ROOT / "Tests" / "Fixtures" / "modes-cases.json").read_text(encoding="utf8"))


class PushModesTests(unittest.TestCase):
    def check(self, *arguments):
        return subprocess.run([sys.executable, SCRIPT, *arguments], capture_output=True, text=True)

    def test_shared_cases(self):
        for name, settings in CASES["valid"].items():
            with self.subTest(name):
                push_modes.validate(settings)
        for name, settings in CASES["invalid"].items():
            with self.subTest(name), self.assertRaises(ValueError):
                push_modes.validate(settings)

    def test_duplicate_keys(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "modes.json"
            path.write_text('{"home":"on","home":"on","stablePlace":"on","onTheGo":"off"}', encoding="utf8")
            with self.assertRaises(ValueError):
                push_modes.load(path)

    def test_offline_check(self):
        with mock.patch.object(sys, "argv", [str(SCRIPT), "--check"]), \
                mock.patch.object(push_modes.subprocess, "run") as run, mock.patch("builtins.print"):
            push_modes.main()
        run.assert_not_called()
        self.assertEqual(self.check("--check").returncode, 0)
        self.assertEqual(self.check("--check", str(ROOT / "missing.json")).returncode, 2)
        self.assertEqual(self.check("--check", str(EXAMPLES.parent / "clashmac.json")).returncode, 0)
        self.assertEqual(self.check().returncode, 2)
        self.assertEqual(self.check("mac", "--check").returncode, 2)

    def test_push_needs_an_explicit_file(self):
        with mock.patch.object(push_modes, "push") as push, mock.patch("sys.stderr"):
            with mock.patch.object(sys, "argv", [str(SCRIPT), "mac"]), self.assertRaises(SystemExit):
                push_modes.main()
            push.assert_not_called()
            with mock.patch.object(sys, "argv", [str(SCRIPT), "mac", str(EXAMPLES)]):
                push_modes.main()
            push.assert_called_once_with("mac", *push_modes.load(EXAMPLES))

    def test_defaults_leave_clashmac_out(self):
        settings, _ = push_modes.load(push_modes.DEFAULT_FILE)
        for profile in settings["profiles"]:
            self.assertTrue(push_modes.CLASHMAC_KEYS.isdisjoint(profile))

    def test_shared_switch_cases(self):
        cases = json.loads((ROOT / "Tests" / "Fixtures" / "switch-cases.json").read_text(encoding="utf8"))
        for name, definition in cases["valid"].items():
            with self.subTest(name):
                push_modes.validate_switch(definition)
        for name, definition in cases["invalid"].items():
            with self.subTest(name), self.assertRaises(ValueError):
                push_modes.validate_switch(definition)

    def test_examples_cover_every_mechanism(self):
        _, switches = push_modes.load(EXAMPLES)
        self.assertEqual({json.loads(data)["type"] for data in switches.values()}, set(push_modes.SWITCH_KEYS))
        self.assertEqual(self.check("--check", str(EXAMPLES)).returncode, 0)

    def test_referenced_switches_are_checked(self):
        with tempfile.TemporaryDirectory() as folder:
            modes = Path(folder) / "modes.json"
            shutil.copy(EXAMPLES, modes)
            shutil.copytree(EXAMPLES.parent / "switches", modes.parent / "switches")
            music = modes.parent / "switches" / "music.json"
            original = music.read_bytes()
            broken = [b"{", b'{"name":"A","name":"B","type":"app","bundleID":"com.example.A"}',
                      original + b" " * push_modes.MAX_SWITCH_BYTES]
            for data in broken:
                music.write_bytes(data)
                with self.assertRaises(ValueError):
                    push_modes.load(modes)
            music.unlink()
            with self.assertRaises(ValueError):
                push_modes.load(modes)
            music.symlink_to(EXAMPLES.parent / "switches" / "music.json")
            with self.assertRaises(ValueError):
                push_modes.load(modes)
            music.unlink()
            music.write_bytes(original)
            (modes.parent / "switches" / "unused.json").write_text("{}", encoding="utf8")
            push_modes.load(modes)
            self.assertEqual(self.check("--check", str(modes)).returncode, 2)

    def push_locally(self, home, settings, switches, cut=None):
        run = subprocess.run

        def local_ssh(command, *, input, **options):
            self.assertEqual(command[-2], "mac")
            return run(["sh", "-c", command[-1]], input=input[:cut], env={**os.environ, "HOME": home},
                       stderr=subprocess.DEVNULL, **options)

        with mock.patch.object(push_modes.subprocess, "run", side_effect=local_ssh), mock.patch("builtins.print"):
            push_modes.push("mac", settings, switches)

    def test_push_installs_files_and_leaves_approvals_alone(self):
        settings, switches = push_modes.load(EXAMPLES)
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home) / "Library" / "Application Support" / "MacModes"
            folder.mkdir(parents=True)
            (folder / "switch-trust.json").write_text("approvals", encoding="utf8")
            self.push_locally(home, settings, switches)
            self.assertEqual(json.loads((folder / "modes.json").read_text(encoding="utf8")), settings)
            for name, data in switches.items():
                self.assertEqual((folder / "switches" / f"{name}.json").read_bytes(), data)
            self.assertEqual((folder / "switch-trust.json").read_text(encoding="utf8"), "approvals")
            self.assertEqual({item.name for item in folder.iterdir()}, {"modes.json", "switches", "switch-trust.json"})

            plain, none = push_modes.load(push_modes.DEFAULT_FILE)
            self.push_locally(home, plain, none)
            self.assertEqual(json.loads((folder / "modes.json").read_text(encoding="utf8")), plain)

    def test_interrupted_or_unverified_push_fails(self):
        settings, switches = push_modes.load(EXAMPLES)
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home) / "Library" / "Application Support" / "MacModes"
            (folder / "switches").mkdir(parents=True)
            (folder / "modes.json").write_text("old", encoding="utf8")
            for cut in (0, 700, 3000):
                with self.assertRaises(subprocess.CalledProcessError):
                    self.push_locally(home, settings, switches, cut=cut)
                self.assertEqual((folder / "modes.json").read_text(encoding="utf8"), "old")
                self.assertEqual(list((folder / "switches").iterdir()), [])
                self.assertEqual({item.name for item in folder.iterdir()}, {"modes.json", "switches"})
        with mock.patch.object(push_modes.subprocess, "run", return_value=mock.Mock(stdout=b"")), \
                self.assertRaises(SystemExit):
            push_modes.push("mac", settings, switches)


    def test_order_warnings_warn_without_failing_check(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "modes.json"
            settings = {
                "profiles": [
                    {
                        "id": "home",
                        "name": "Home",
                        "symbol": "house.fill",
                        "tailscale": "on",
                        "requiresAC": True,
                        "notify": "resume",
                        "order": ["notify", "tailscale"],
                    },
                    {
                        "id": "onTheGo",
                        "name": "On the Go",
                        "symbol": "figure.walk",
                        "tailscale": "off",
                        "systemProxy": "on",
                        "enhancedMode": "off",
                        "requiresAC": False,
                        "notify": "pause",
                        "order": ["tailscale", "notify", "clashMac"],
                    },
                ]
            }
            path.write_text(json.dumps(settings), encoding="utf8")
            result = self.check("--check", str(path))
            self.assertEqual(result.returncode, 0)
            self.assertIn("Resume runs before Tailscale connects", result.stderr)
            self.assertIn("Pause runs after Tailscale disconnects", result.stderr)

            safe_result = self.check("--check", str(EXAMPLES.parent / "clashmac.json"))
            self.assertEqual(safe_result.returncode, 0)
            self.assertEqual(safe_result.stderr, "")


if __name__ == "__main__":
    unittest.main()
