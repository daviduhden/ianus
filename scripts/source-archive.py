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
"""Embedded in Ianus. Run inside a fresh, private per-request directory."""

import gzip
import os
import resource
import secrets
import stat
import struct
import subprocess
import sys
import tarfile
import zipfile
from fnmatch import fnmatchcase
from pathlib import Path

URL = "https://codeload.github.com/daviduhden/ianus/zip/refs/heads/main"
MAX_FILE = 8 * 1024 * 1024
MAX_TREE = 32 * 1024 * 1024
MAX_ENTRIES = 4096
MAX_DIRECTORY = 1024 * 1024
EXCLUDES = [
    "./.git",
    "./.github",
    "./.agents",
    "./.claude",
    "./.codex",
    "./.cursor",
    "./.vscode",
    "./.idea",
    "./.devcontainer",
    "./.zed",
    "./.gitignore",
    "./.gitmodules",
    "./.gitattributes",
    "./README.md",
    "./CODE_OF_CONDUCT.md",
    "./CODEOFCONDUCT.md",
    "./CONTRIBUTING.md",
    "./AGENTS.md",
    "./CLAUDE.md",
    "./GEMINI.md",
    "./copilot-instructions.md",
    "./.cursorrules",
    "./.windsurfrules",
    "./.aider.conf.yml",
    "./.editorconfig",
    "./.htmltest.yml",
    "./.perlcriticrc",
    "./.stylelintrc.json",
    "./dprint.json",
    "./Makefile",
    "./docs",
    "./t",
    "./tests",
    "./tmp",
    "./.cache",
    "./.pytest_cache",
    "./.ruff_cache",
    "./.mypy_cache",
    "./.htmltest",
    "./node_modules",
    "./__pycache__",
    "./build",
    "./dist",
    "*/AGENTS.md",
    "*/CLAUDE.md",
    "*/GEMINI.md",
    "*/copilot-instructions.md",
    "*/.git",
    "*/.github",
    "*/.agents",
    "*/.claude",
    "*/.codex",
    "*/.cursor",
    "*/.vscode",
    "*/.idea",
    "*/.devcontainer",
    "*/.zed",
    "*/.cache",
    "*/.pytest_cache",
    "*/.ruff_cache",
    "*/.mypy_cache",
    "*/.htmltest",
    "*/node_modules",
    "*/__pycache__",
    "*/.gitignore",
    "*/.gitmodules",
    "*/.gitattributes",
    "*/.editorconfig",
    "*/.htmltest.yml",
    "*/.perlcriticrc",
    "*/.stylelintrc.json",
    "*/dprint.json",
    "*/.DS_Store",
    "*.swp",
    "*.swo",
    "*~",
    "*.bak",
    "*.orig",
    "*.rej",
    "./scripts/openbsd-tools.txt",
    "./scripts/validate-agent-knowledge.pl",
    "./archive",
    "./files/*.img",
    "./tmp_archive",
]


def require(condition):
    if not condition:
        raise ValueError("Invalid source snapshot")


def download(destination, proxy, isolate):
    args = [
        "curl",
        "--disable",
        "--fail",
        "--silent",
        "--proto",
        "=https",
        "--connect-timeout",
        "6",
        "--max-time",
        "14",
        "--max-filesize",
        str(MAX_FILE),
        "--write-out",
        "%{stderr}%{http_code}",
    ]
    if proxy:
        args.extend(["--socks5-hostname", proxy])
        if isolate:
            args.extend(["--proxy-user", secrets.token_hex(16) + ":ianus"])
    # No --location. Reject every redirect, including a 3xx with a ZIP body.
    # curl inherits the already opened file so it never resolves its pathname.
    with Path(destination).open("xb") as body:
        result = subprocess.run(
            [*args, URL], check=True, timeout=16, stdout=body, stderr=subprocess.PIPE
        )
        require(result.stderr == b"200" and 0 < body.tell() <= MAX_FILE)


def check_directory(snapshot):
    # ZipFile materializes a ZipInfo for each central directory record. Count
    # actual records before constructing it. Reject multi-disk and ZIP64 input.
    size = snapshot.stat().st_size
    require(22 <= size <= MAX_FILE)
    with snapshot.open("rb") as src:
        src.seek(max(0, size - 65557))
        tail = src.read()
        end = tail.rfind(b"PK\x05\x06")
        require(0 <= end <= len(tail) - 22)
        disk, start, here, total, length, offset, comment = struct.unpack_from(
            "<4H2LH", tail, end + 4
        )
        require(disk == start == 0 and 0 < here == total <= MAX_ENTRIES)
        require(length <= MAX_DIRECTORY and end + 22 + comment == len(tail))
        require(offset + length + 22 + comment == size)
        if offset + length >= 20:
            src.seek(offset + length - 20)
            require(src.read(4) != b"PK\x06\x07")
        src.seek(offset)
        for _ in range(total):
            header = src.read(46)
            require(len(header) == 46 and header[:4] == b"PK\x01\x02")
            src.seek(sum(struct.unpack_from("<3H", header, 28)), os.SEEK_CUR)
        require(src.tell() == offset + length)


def pack(snapshot, target):
    # No extraction tree or shell. Expand only one bounded chunk at a time
    # into the tar writer and retain the same exclusions for every ancestor.
    check_directory(snapshot)
    remaining = MAX_TREE
    seen = set()
    required = set()
    with (
        zipfile.ZipFile(snapshot) as archive,
        tarfile.open(fileobj=target, mode="w|", format=tarfile.PAX_FORMAT) as output,
    ):
        require(0 < len(archive.infolist()) <= MAX_ENTRIES)
        regular = {i.filename for i in archive.infolist() if not i.is_dir()}
        for item in archive.infolist():
            parts = item.filename.removesuffix("/").split("/")
            require(item.orig_filename == item.filename and len(item.filename) <= 1024)
            require(item.filename.isprintable())
            require(parts[0] == "ianus-main" and len(parts) <= 32)
            require(all(p not in ("", ".", "..") and "\\" not in p for p in parts))
            name = "./" + "/".join(parts[1:])
            require(name not in seen)
            seen.add(name)
            require(
                all("/".join(parts[:i]) not in regular for i in range(2, len(parts)))
            )
            mode = item.external_attr >> 16
            if item.is_dir():
                require(stat.S_IFMT(mode) in (0, stat.S_IFDIR))
                continue
            require(len(parts) > 1 and stat.S_IFMT(mode) in (0, stat.S_IFREG))
            require(item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED))
            require(item.file_size <= min(remaining, MAX_FILE))
            remaining -= item.file_size
            if any(
                fnmatchcase(component, pattern)
                for component in (
                    "./" + "/".join(parts[1:i]) for i in range(2, len(parts) + 1)
                )
                for pattern in EXCLUDES
            ):
                continue
            if name == "./ianus.cabal" or name.startswith("./src/"):
                required.add(parts[1])
            entry = tarfile.TarInfo(name)
            entry.mode = 0o700 if mode & 0o111 else 0o600
            entry.size = item.file_size
            with archive.open(item) as src:
                output.addfile(entry, src)
                require(not src.read(1))
    require(required == {"ianus.cabal", "src"})


def build(proxy, isolate):
    snapshot = Path("main.zip")
    archive = Path("ianus.tar.gz")
    # The daemon reserves the job directory exclusively. On abrupt shutdown
    # it recognizes these exact names and reconciles them against the agent.
    require(not snapshot.exists() and not snapshot.is_symlink())
    try:
        download(snapshot, proxy, isolate)
        with archive.open("xb") as dst:
            try:
                with gzip.GzipFile(
                    filename="", fileobj=dst, mode="wb", compresslevel=6, mtime=0
                ) as compressed:
                    pack(snapshot, compressed)
                dst.flush()
                require(0 < dst.tell() <= MAX_FILE)
            except BaseException:
                archive.unlink(missing_ok=True)
                raise
    finally:
        snapshot.unlink(missing_ok=True)


if __name__ == "__main__":
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_FSIZE, (MAX_FILE, MAX_FILE))
    resource.setrlimit(resource.RLIMIT_CPU, (6, 8))
    build(sys.argv[1], sys.argv[2] == "isolate")
