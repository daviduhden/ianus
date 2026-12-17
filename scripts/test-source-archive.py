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
"""Offline regression fixtures for the public source response."""

import importlib.util
import os
import stat
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "archive", Path(__file__).with_name("source-archive.py")
)
archive = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archive)


class SourceTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        # Cleanup runs in reverse order. Leave the per-request directory
        # before removing it, including when a packaging assertion fails.
        self.addCleanup(scratch.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(scratch.name)

    @staticmethod
    def fixture(destination, _proxy, _isolate):
        with zipfile.ZipFile(destination, "w") as snapshot:
            for path in [
                "ianus.cabal",
                "src/Main.hs",
                "test/Main.hs",
                "LICENSE",
                ".github/workflows/test.yml",
                "docs/manual",
                "README.md",
                "src/.git/config",
                "src/AGENTS.md",
                "src/Main.hs.bak",
                "src/node_modules/dep",
                "files/disk.img",
                "tests/ignore",
            ]:
                snapshot.writestr("ianus-main/" + path, b"fixture")

    def test_package(self):
        # Replace only the network step. Real extraction and GNU tar must
        # keep test/ while excluding tests/ and nested repository metadata.
        with patch.object(archive, "download", self.fixture):
            archive.build("", False)
        with tarfile.open("ianus.tar.gz", "r:gz") as result:
            files = {item.name for item in result if item.isfile()}
            self.assertEqual(
                files, {"./ianus.cabal", "./src/Main.hs", "./test/Main.hs", "./LICENSE"}
            )
            for item in result.getmembers():
                self.assertEqual((item.uid, item.gid), (0, 0))
                self.assertFalse(item.uname or item.gname)
                self.assertFalse({"atime", "ctime"} & item.pax_headers.keys())
        self.assertEqual(list(Path.cwd().iterdir()), [Path.cwd() / "ianus.tar.gz"])

    def test_unsafe_members(self):
        for name in [
            "ianus-main/../escape",
            "/absolute",
            "wrong/src",
            "ianus-main/link",
        ]:
            with self.subTest(name=name):
                self.fixture("fixture.zip", "", False)
                with zipfile.ZipFile("fixture.zip", "a") as snapshot:
                    item = zipfile.ZipInfo(name)
                    if name.endswith("/link"):
                        item.external_attr = (stat.S_IFLNK | 0o777) << 16
                    snapshot.writestr(item, b"target")
                with (
                    tempfile.TemporaryDirectory(dir=".") as tree,
                    self.assertRaises(ValueError),
                ):
                    archive.unpack("fixture.zip", Path(tree))
                self.assertFalse(Path("escape").exists())

    def test_proxy_failure_does_not_retry_directly(self):
        with (
            patch.object(archive.subprocess, "run", side_effect=OSError) as execute,
            self.assertRaises(OSError),
        ):
            archive.download("fixture.zip", "127.0.0.1:9050", True)
        execute.assert_called_once()
        args = execute.call_args.args[0]
        self.assertEqual(args[args.index("--socks5-hostname") + 1], "127.0.0.1:9050")
        self.assertIn("--proxy-user", args)
        self.assertEqual(args[-1], archive.URL)


if __name__ == "__main__":
    unittest.main()
