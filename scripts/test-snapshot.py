# Copyright (c) 2026, David Uhden Collado <david@uhden.dev>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License
# as published by the Free Software Foundation, version 3.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU Affero General Public License for more details.
#
# You should have received a copy of the
# GNU Affero General Public License along with this program.
# If not, see <https://www.gnu.org/licenses/>.
"""Offline fixtures for publication and PostgreSQL backup binding."""

import errno
import hashlib
import hmac
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import snapshot


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.target = self.root / "manifest"

    def test_existing(self):
        snapshot.publish(self.target, b"old")
        with self.assertRaises(FileExistsError):
            snapshot.publish(self.target, b"new")
        self.assertEqual(self.target.read_bytes(), b"old")
        self.assertEqual(self.target.stat().st_nlink, 1)

    def test_interruption(self):
        for operation, error in (("fsync", errno.ENOSPC), ("link", errno.EINTR)):
            failure = patch.object(
                snapshot.os, operation, side_effect=OSError(error, "fixture")
            )
            with failure, self.assertRaises(OSError):
                snapshot.publish(self.target, b"data")
            self.assertFalse(list(self.root.iterdir()))

    def test_sqlite_v1(self):
        state = self.root / "state"
        state.mkdir(mode=0o700)
        key = b"k" * 32
        for path, data in [
            (state / "ianus_chat.db", b"chat"),
            (state / "ianus_agent.db", b"agent"),
            (state / "links.sqlite3", b"links"),
            (state / "ianus.established", b""),
            (state / "links.sqlite3.established", b""),
            (self.root / "key", key),
            (self.root / "build", b"record"),
        ]:
            path.write_bytes(data)
            path.chmod(0o600)
        legacy = {
            "format": 1,
            "build": hashlib.sha256(b"record").hexdigest(),
            "entries": snapshot.inventory(state, None),
        }
        payload = json.dumps(legacy, sort_keys=True, separators=(",", ":")).encode()
        tag = (
            hmac.digest(key, b"Ianus snapshot v1\0" + payload, "sha256").hex().encode()
        )
        self.target.write_bytes(tag + b"\n" + payload + b"\n")
        self.target.chmod(0o600)
        args = [
            "snapshot.py",
            "verify",
            str(state),
            str(self.target),
            "--key",
            str(self.root / "key"),
            "--build-record",
            str(self.root / "build"),
        ]
        with patch.object(sys, "argv", args):
            snapshot.main()
            (state / "ianus_chat.db").write_bytes(b"other")
            with self.assertRaises(ValueError):
                snapshot.main()

    def test_postgres(self):
        state = self.root / "state"
        state.mkdir(mode=0o700)
        token = "b" * 32
        for path, data in [
            (state / "ianus.postgres", token.encode()),
            (state / "ianus.established", b""),
            (self.root / "dump", b"PGDMPpayload"),
            (self.root / "key", b"a" * 32),
            (self.root / "build", b"record"),
        ]:
            path.write_bytes(data)
            path.chmod(0o600)
        args = [
            "snapshot.py",
            "seal",
            str(state),
            str(self.target),
            "--key",
            str(self.root / "key"),
            "--build-record",
            str(self.root / "build"),
            "--postgres-dump",
            str(self.root / "dump"),
        ]
        rows = [
            f"1; 0 1 TABLE DATA ianus_{token}_{store}_schema {table} owner"
            for store in ("chat", "agent", "links")
            for table in (
                ("links", "registry")
                if store == "links"
                else ("users", "connections", "migrations")
            )
        ]
        with (
            patch.object(sys, "argv", args),
            patch.object(subprocess, "run") as restore,
        ):
            restore.return_value.returncode = 0
            restore.return_value.stdout = "\n".join(rows[:-1]).encode()
            with self.assertRaises(ValueError):
                snapshot.main()
            restore.return_value.stdout = "\n".join(rows).encode()
            snapshot.main()
            args[1] = "verify"
            restore.reset_mock()
            snapshot.main()
            (self.root / "dump").write_bytes(b"PGDMPchanged")
            with self.assertRaises(ValueError):
                snapshot.main()
            restore.assert_not_called()


if __name__ == "__main__":
    unittest.main()
