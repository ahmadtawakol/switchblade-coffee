"""Offline installer integration tests. No helper, Switchblade, or launchctl is executed."""

import contextlib
import http.client
import io
import os
from pathlib import Path
import plistlib
import socket
import stat
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import patch


HERE = Path(__file__).resolve().parent
INSTALLER = HERE.parent / "scripts" / "install.py"
KEY_SLOT = b"COFFEE_LOCAL_KEY_" + b"X" * 47
ORIGIN = b"127.0.0.1:56631"
PORT = 61234
SCHEDULE = b'{"days":{"Mon":{"from":540,"to":1020,"paused":false}},"flags":"di"}\n'
# A version-1 Wasm header and a custom section containing two fixed-width slots.
PAYLOAD = b"\x06coffee" + KEY_SLOT + b"http://" + ORIGIN + b"/"
WASM = b"\0asm\1\0\0\0\0" + bytes([len(PAYLOAD)]) + PAYLOAD
MANIFEST = b'''schema = 2
abi = 1
slug = "coffee"
title = "Coffee"
version = "1.6.1+off"
icon = "mug"
wasm = "plugin.wasm"

[capabilities]
http = ["http://127.0.0.1:56631"]

[[commands]]
name = "status"
title = "Coffee"
mode = "view"
'''


class InstallerTests(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        tmp = Path(stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.home = tmp / "Fixture Home"
        self.home.mkdir()
        self.package = tmp / "Package"
        (self.package / "plugin").mkdir(parents=True)
        self.source_wasm = self.package / "plugin/plugin.wasm"
        self.source_toml = self.package / "plugin/switchblade.toml"
        self.source_wasm.write_bytes(WASM)
        self.source_toml.write_bytes(MANIFEST)
        self.helper = self.package / "CoffeeHelper"
        self.helper.write_bytes(b"inert helper fixture")
        self.validator = tmp / "fake-switchblade"
        self.validator.touch()
        stack.enter_context(patch.dict(os.environ, {"HOME": str(self.home), "TMPDIR": str(tmp)}))
        stack.enter_context(patch.object(tempfile, "tempdir", str(tmp)))
        stack.callback(os.umask, os.umask(0o077))
        self.output = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.launched = False
        self.events = []
        self.validated = []
        self.reject_validation = False
        self.status = dict(title="Coffee Off", managed="off", summary="Decaffeinated",
                           keepAwake="off", error="")
        # Block unmocked process creation and network use even if implementation changes.
        stack.enter_context(patch.object(subprocess, "Popen", side_effect=AssertionError("unexpected subprocess")))
        stack.enter_context(patch.object(os, "system", side_effect=AssertionError("unexpected shell")))
        stack.enter_context(patch.object(subprocess, "run", side_effect=self.run_fake))
        stack.enter_context(patch.object(http.client, "HTTPConnection", side_effect=AssertionError("unexpected HTTP")))
        sock = stack.enter_context(patch.object(socket, "socket", autospec=True))
        sock.return_value.__enter__.return_value = sock.return_value
        sock.return_value.getsockname.return_value = ("127.0.0.1", PORT)
        # Load a fresh installer next to fake artifacts; never import a live user configuration.
        mod = types.ModuleType("_coffee_installer_test")
        mod.__file__ = str(self.package / "scripts" / "install.py")
        stack.enter_context(patch.dict(sys.modules, {mod.__name__: mod}))
        exec(compile(INSTALLER.read_bytes(), str(INSTALLER), "exec"), vars(mod))
        self.installer = mod
        self.assertEqual(mod.root, self.package)
        mod.switchblade = self.validator
        stack.enter_context(patch.object(mod, "build_helper", side_effect=self.helper.read_bytes))
        self.folder = mod.folder
        self.target = mod.target
        self.agent = mod.agent
        for p in (self.folder, self.target, self.agent):
            self.assertTrue(p.resolve().is_relative_to(self.home), "installer destination outside test home")
        self.status_call = stack.enter_context(patch.object(mod, "call", side_effect=self.fake_status))

    def fake_status(self, op="status", arg="", key=None):
        self.assertEqual(op, "status")
        self.assertEqual(arg, "")
        self.assertTrue(self.launched, "queried before fake bootstrap")
        return self.status.copy()

    def run_fake(self, command, **kwargs):
        args = [str(a) for a in command]
        if args[0] == str(self.validator):
            self.assertEqual(args[1:3], ["ext", "validate"])
            stage = Path(args[3])
            self.assertTrue(stage.resolve().is_relative_to(self.home.parent))
            self.assertNotEqual(stage, self.target)
            self.validated.append(((stage / "plugin.wasm").read_bytes(),
                                   (stage / "switchblade.toml").read_bytes()))
            self.events.append("validate")
            rc = int(self.reject_validation)
        else:
            self.assertEqual(Path(args[0]).name, "launchctl")
            op = args[1]
            self.events.append(op)
            rc = 0
            if op == "print":
                self.assertTrue(args[2].endswith("/" + self.installer.label))
                rc = 0 if self.launched else 113
            elif op == "bootstrap":
                self.assertEqual(Path(args[3]), self.agent)
                self.assertTrue(self.agent.is_file())
                self.assertFalse(self.launched, "previous helper not unloaded")
                self.launched = True
            elif op == "bootout":
                self.assertTrue(self.launched)
                self.launched = False
            else:
                self.fail("unexpected launchctl operation " + op)
        result = subprocess.CompletedProcess(args, rc, stdout=b"", stderr=b"")
        if kwargs.get("check"):
            result.check_returncode()
        return result

    def snapshot(self):
        return {p.relative_to(self.home): (stat.S_IMODE(p.stat().st_mode), p.read_bytes())
                for p in self.home.rglob("*") if p.is_file()}

    def check_install(self):
        key = (self.folder / "local.key").read_bytes()
        port = (self.folder / "port").read_bytes()
        self.assertEqual(port, str(PORT).encode())
        self.assertRegex(key, rb"^[0-9a-f]{64}$")
        address = b"127.0.0.1:" + port
        installed = (self.target / "plugin.wasm").read_bytes()
        manifest = (self.target / "switchblade.toml").read_bytes()
        self.assertEqual(installed, WASM.replace(KEY_SLOT, key).replace(ORIGIN, address))
        self.assertEqual(len(installed), len(WASM))
        self.assertEqual(manifest, MANIFEST.replace(ORIGIN, address))
        self.assertEqual(self.validated[-1], (installed, manifest))
        self.assertEqual(self.source_wasm.read_bytes(), WASM)
        self.assertEqual(self.source_toml.read_bytes(), MANIFEST)
        self.assertNotIn(key.decode(), self.output.getvalue())
        for relative, (_, data) in self.snapshot().items():
            if self.home / relative not in (self.target / "plugin.wasm", self.folder / "local.key"):
                self.assertNotIn(key, data)
        self.assertEqual((self.folder / "CoffeeHelper").read_bytes(), self.helper.read_bytes())
        for p in (self.folder, self.target):
            self.assertEqual((p / ".switchblade-coffee").read_text(), self.installer.label)
        plist = plistlib.loads(self.agent.read_bytes())
        self.assertEqual(plist["Label"], self.installer.label)
        self.assertEqual(plist["ProgramArguments"], [str(self.folder / "CoffeeHelper")])
        self.assertEqual(plist["Umask"], 0o077)
        self.assertTrue(plist["RunAtLoad"] and plist["KeepAlive"])
        for p in (self.folder, self.target, self.folder / "CoffeeHelper"):
            self.assertEqual(stat.S_IMODE(p.stat().st_mode), 0o700, str(p))
        for p in (self.agent, self.target / "plugin.wasm", self.target / "switchblade.toml",
                  self.folder / "local.key", self.folder / "port",
                  self.folder / ".switchblade-coffee", self.target / ".switchblade-coffee"):
            self.assertEqual(stat.S_IMODE(p.stat().st_mode), 0o600, str(p))
        self.assertTrue(self.launched)
        return key, port

    def test_install_personalizes_validated_copy_and_sets_private_permissions(self):
        self.installer.install()
        self.check_install()
        self.assertLess(self.events.index("validate"), self.events.index("bootstrap"))
        self.status_call.assert_called()

    def test_upgrade_preserves_credentials_and_schedule(self):
        self.installer.install()
        before = self.check_install()
        schedule = self.folder / "schedule.json"
        schedule.write_bytes(SCHEDULE)
        self.helper.write_bytes(b"new inert helper")
        self.events.clear()
        self.installer.install()
        self.assertEqual(self.check_install(), before)
        self.assertEqual(schedule.read_bytes(), SCHEDULE)
        self.assertLess(self.events.index("validate"), self.events.index("bootout"))
        self.assertLess(self.events.index("bootout"), self.events.index("bootstrap"))

    def test_active_upgrade_does_not_stop_the_helper_or_overwrite_files(self):
        self.installer.install()
        self.status.update(title="Coffee On", managed="on", summary="Active")
        self.helper.write_bytes(b"different helper")
        self.events.clear()
        original = self.snapshot()
        with self.assertRaises(SystemExit):
            self.installer.install()
        self.assertEqual(self.snapshot(), original)
        self.assertTrue(self.launched)
        self.assertFalse({"bootout", "bootstrap"}.intersection(self.events))

    def test_rejected_validation_leaves_old_installation_running(self):
        self.installer.install()
        self.reject_validation = True
        self.helper.write_bytes(b"unvalidated helper")
        self.events.clear()
        original = self.snapshot()
        with self.assertRaises((subprocess.CalledProcessError, SystemExit)):
            self.installer.install()
        self.assertIn("validate", self.events)
        self.assertFalse({"bootout", "bootstrap"}.intersection(self.events))
        self.assertEqual(self.snapshot(), original)
        self.assertTrue(self.launched)

    def test_unmarked_and_wrongly_marked_folders_are_never_claimed(self):
        for p in (self.folder, self.target):
            p.mkdir(parents=True, exist_ok=True)
            foreign = p / "unrelated"
            foreign.write_bytes(b"preserve")
            for label in (None, "different.owner"):
                marker = p / ".switchblade-coffee"
                if label:
                    marker.write_text(label)
                original = self.snapshot()
                for operation in [self.installer.install, self.installer.uninstall]:
                    with self.subTest(path=p.name, owner=label, op=operation.__name__):
                        with self.assertRaises(SystemExit):
                            operation()
                        self.assertEqual(self.snapshot(), original)
                        self.assertFalse(self.events)
                marker.unlink(missing_ok=True)
            foreign.unlink()
            p.rmdir()

    def test_foreign_agent_is_preserved(self):
        self.agent.parent.mkdir(parents=True)
        self.agent.write_bytes(plistlib.dumps(dict(Label=self.installer.label, Umask=0o077,
                                                  ProgramArguments=["/foreign/helper"])))
        original = self.snapshot()
        for operation in (self.installer.install, self.installer.uninstall):
            with self.assertRaises(SystemExit):
                operation()
            self.assertEqual(self.snapshot(), original)
            self.assertFalse(self.events)

    def test_remove_preserves_schedule_and_allows_reinstall(self):
        self.installer.install()
        schedule = self.folder / "schedule.json"
        schedule.write_bytes(SCHEDULE)
        self.installer.uninstall()
        self.assertFalse(self.launched)
        self.assertFalse(self.agent.exists())
        self.assertFalse(self.target.exists())
        self.assertEqual(schedule.read_bytes(), SCHEDULE)
        for name in ("CoffeeHelper", "port", "local.key"):
            self.assertFalse((self.folder / name).exists())
        self.installer.uninstall()
        self.assertEqual(schedule.read_bytes(), SCHEDULE)
        self.installer.install()
        self.check_install()
        self.assertEqual(schedule.read_bytes(), SCHEDULE)



    def test_unresponsive_helper_prevents_upgrade(self):
        self.installer.install()
        original = self.snapshot()
        self.status_call.side_effect = TimeoutError()
        self.events.clear()
        with self.assertRaises(SystemExit):
            self.installer.install()
        self.assertTrue(self.launched)
        self.assertNotIn("bootout", self.events)
        self.assertEqual(original, self.snapshot())

    def test_corrupted_templates_never_reach_launchctl_bootstrap(self):
        for data in [WASM[:-3], WASM.replace(KEY_SLOT, b"z" * 64), WASM + KEY_SLOT]:
            with self.subTest(length=len(data)):
                self.source_wasm.write_bytes(data)
                with self.assertRaises(SystemExit):
                    self.installer.install()
        self.source_wasm.write_bytes(WASM)
        self.source_toml.write_bytes(MANIFEST.replace(ORIGIN, b"localhost"))
        with self.assertRaises(SystemExit):
            self.installer.install()
        self.assertFalse(self.target.exists())
        self.assertFalse(self.folder.exists())
        self.assertNotIn("bootstrap", self.events)

    def test_failed_upgrade_restores_previous_helper_and_files(self):
        self.installer.install()
        (self.folder / "schedule.json").write_bytes(SCHEDULE)
        original = self.snapshot()
        self.helper.write_bytes(b"replacement")
        before = self.installer.start
        attempts = []
        def fail_once():
            attempts.append(True)
            status = before()
            if len(attempts) == 1:
                raise SystemExit("simulated failure")
            return status
        with patch.object(self.installer, "start", side_effect=fail_once):
            with self.assertRaisesRegex(SystemExit, "simulated failure"):
                self.installer.install()
        self.assertEqual(len(attempts), 2)
        self.assertTrue(self.launched)
        self.assertEqual(original, self.snapshot())

    def test_foreign_symlink_is_untouched(self):
        self.installer.install()
        external = self.home / "external"
        external.write_bytes(b"keep")
        link = self.folder / "helper.log"
        link.symlink_to(external)
        with self.assertRaises(SystemExit):
            self.installer.install()
        self.assertTrue(link.is_symlink())
        self.assertEqual(external.read_bytes(), b"keep")

    def test_fresh_install_rolls_back_on_failure(self):
        with patch.object(self.installer, "start", side_effect=SystemExit("simulated failure")):
            with self.assertRaisesRegex(SystemExit, "simulated failure"):
                self.installer.install()
        self.assertFalse(self.agent.exists())
        self.assertFalse(self.folder.exists())
        self.assertFalse(self.target.exists())

    def test_malformed_key_and_port_are_rejected_even_with_optimization(self):
        self.installer.install()
        for name, data in (("local.key", b"z"*64), ("port", b"99999")):
            path = self.folder / name
            prior = path.read_bytes()
            path.write_bytes(data)
            self.events.clear()
            with self.assertRaises(SystemExit):
                self.installer.install()
            self.assertNotIn("bootout", self.events)
            self.assertTrue(self.launched)
            path.write_bytes(prior)


if __name__ == "__main__":
    unittest.main()
