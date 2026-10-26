"""Run on a POSIX host: python3 test/signage_reset_socket_test.py."""

import base64
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest


@unittest.skipUnless(os.name == "posix", "Requires POSIX shell and Unix sockets")
class SignageResetSocketTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="signage-reset-test-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        encoded = os.environ.get("SIGNAGE_RESET_HELPER_SOURCE_BASE64")
        source = (
            base64.b64decode(encoded).decode("utf-8")
            if encoded
            else (Path(__file__).resolve().parents[1]
                  / "deploy/web-admin-ssh/signage-reset-socket").read_text()
        )
        # Isolate filesystem operations while executing the deployed helper code.
        self.script = source.replace("/run/signage/", str(self.root) + "/")

    def run_command(self, command):
        return subprocess.run(
            ["sh", "-c", self.script],
            env={**os.environ, "SSH_ORIGINAL_COMMAND": command},
            capture_output=True,
            timeout=5,
        )

    def test_removes_only_the_named_socket(self):
        first, second = socket.socket(socket.AF_UNIX), socket.socket(socket.AF_UNIX)
        self.addCleanup(first.close)
        self.addCleanup(second.close)
        first.bind(str(self.root / "church-lobby.sock"))
        second.bind(str(self.root / "other.sock"))
        result = self.run_command("signage-reset-socket church-lobby")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / "church-lobby.sock").exists())
        self.assertTrue((self.root / "other.sock").exists())

    def test_missing_socket_and_valid_ids_succeed(self):
        for identifier in ["a", "7", "church-lobby-2", "a" * 63]:
            with self.subTest(identifier=identifier):
                result = self.run_command("signage-reset-socket " + identifier)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_other_commands_and_invalid_ids(self):
        for command in [
            "", "sh", "id", "signage-reset-socket", "signage-reset-socket ",
            "signage-reset-socket ../other", "signage-reset-socket -church",
            "signage-reset-socket church-", "signage-reset-socket CHURCH",
            "signage-reset-socket church_lobby", "signage-reset-socket a b",
            "signage-reset-socket a;id", "signage-reset-socket a\nid",
            "signage-reset-socket " + "a" * 64,
        ]:
            with self.subTest(command=command):
                self.assertNotEqual(self.run_command(command).returncode, 0)

    def test_preserves_regular_files_and_symlinks(self):
        regular = self.root / "regular.sock"
        regular.write_text("keep")
        link = self.root / "link.sock"
        link.symlink_to(regular)
        dangling = self.root / "dangling.sock"
        dangling.symlink_to(self.root / "missing")
        for identifier in ["regular", "link", "dangling"]:
            with self.subTest(identifier=identifier):
                result = self.run_command("signage-reset-socket " + identifier)
                self.assertNotEqual(result.returncode, 0)
        self.assertEqual(regular.read_text(), "keep")
        self.assertTrue(link.is_symlink())
        self.assertTrue(dangling.is_symlink())


if __name__ == "__main__":
    unittest.main()
