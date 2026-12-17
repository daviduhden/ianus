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

import os
import resource
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

URL = "https://codeload.github.com/daviduhden/ianus/zip/refs/heads/main"
MAX_FILE = 8 * 1024 * 1024
MAX_TREE = 32 * 1024 * 1024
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
        "--output",
        str(destination),
    ]
    if proxy:
        args.extend(["--socks5-hostname", proxy])
        if isolate:
            args.extend(["--proxy-user", secrets.token_hex(16) + ":ianus"])
    subprocess.run([*args, URL], check=True, timeout=16)


def unpack(snapshot, root):
    # Never extract links, devices, duplicate paths or archive permissions.
    remaining = MAX_TREE
    with zipfile.ZipFile(snapshot) as archive:
        require(0 < len(archive.infolist()) <= 4096)
        for item in archive.infolist():
            parts = item.filename.removesuffix("/").split("/")
            require(parts[0] == "ianus-main" and len(parts) <= 32)
            require(all(p not in ("", ".", "..") for p in parts))
            if item.is_dir():
                continue
            mode = item.external_attr >> 16
            require(len(parts) > 1 and stat.S_IFMT(mode) in (0, stat.S_IFREG))
            require(item.file_size <= min(remaining, MAX_FILE))
            remaining -= item.file_size
            path = root.joinpath(*parts[1:])
            path.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as src, path.open("xb") as dst:
                shutil.copyfileobj(src, dst, 65536)
                require(dst.tell() == item.file_size)
            if mode & 0o111:
                path.chmod(0o700)
    require((root / "ianus.cabal").is_file() and (root / "src").is_dir())


def build(proxy, isolate):
    tar = shutil.which("gtar") or "tar"
    version = subprocess.check_output([tar, "--version"], timeout=2)
    require(b"GNU tar" in version)
    with tempfile.TemporaryDirectory(dir=".") as scratch:
        snapshot = Path(scratch) / "main.zip"
        tree = Path(scratch) / "tree"
        download(snapshot, proxy, isolate)
        unpack(snapshot, tree)
        archive = Path.cwd() / "ianus.tar.gz"
        subprocess.run(
            [
                tar,
                "--format=pax",
                "--numeric-owner",
                "--owner=0",
                "--group=0",
                "--pax-option=delete=atime,delete=ctime,exthdr.name=%d/PaxHeaders/%f",
                *("--exclude=" + pattern for pattern in EXCLUDES),
                "--use-compress-program=gzip -9",
                "-cf",
                str(archive),
                ".",
            ],
            cwd=tree,
            check=True,
            timeout=6,
        )
        require(0 < archive.stat().st_size <= MAX_FILE)


if __name__ == "__main__":
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_FSIZE, (MAX_FILE, MAX_FILE))
    resource.setrlimit(resource.RLIMIT_CPU, (6, 8))
    build(sys.argv[1], sys.argv[2] == "isolate")
