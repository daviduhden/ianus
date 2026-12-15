#!/usr/bin/env python3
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
"""Seal or verify a clean offline Ianus state directory with an external key."""

import argparse
import fcntl
import hashlib
import hmac
import json
import os
import stat
import sys
from pathlib import Path


def require(condition):
    if not condition:
        raise ValueError("Invalid snapshot, private file or authentication tag")


def private_file(path, limit):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1)
        require(info.st_uid == os.geteuid() and not info.st_mode & 0o077)
        content = stream.read(limit)
        require(not stream.read(1))
        return content


def inventory(root, registry_format):
    entries = {}
    # This format covers a stopped SQLite deployment. A PostgreSQL state
    # directory contains a binding and cannot stand in for its schemas.
    stores = ("ianus_chat.db", "ianus_agent.db", "links.sqlite3")

    def visit(path):
        before = path.lstat()
        require(before.st_uid == os.geteuid() and not before.st_mode & 0o077)
        name = path.relative_to(root).as_posix()
        mode = stat.S_IMODE(before.st_mode)
        if stat.S_ISDIR(before.st_mode):
            entries[name] = ["directory", mode]
            for child in path.iterdir():
                visit(child)
        else:
            require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1)
            digest = hashlib.sha256()
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as stream:
                require(os.path.samestat(before, os.fstat(fd)))
                if name == "links.sqlite3" and registry_format:
                    header = stream.read(20)
                    require(len(header) == 20)
                    # Bytes 18 and 19 carry the SQLite write/read versions.
                    # Reject WAL headers in plaintext. An opaque header alone
                    # cannot establish that SQLCipher can open the registry.
                    plain = header.startswith(b"SQLite format 3\0")
                    require(plain == (registry_format == "plaintext"))
                    if plain:
                        require(header[18:20] == b"\x01\x01")
                    digest.update(header)
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            entries[name] = ["file", mode, before.st_size, digest.hexdigest()]
        after = path.lstat()
        require(
            os.path.samestat(before, after) and before.st_ctime_ns == after.st_ctime_ns
        )

    visit(root)
    for name in stores:
        require(name in entries and entries[name][0] == "file" and entries[name][2] > 0)
        require(
            all(name + suffix not in entries for suffix in ("-wal", "-shm", "-journal"))
        )
    for name in ("ianus.established", "links.sqlite3.established"):
        require(
            name in entries and entries[name][0] == "file" and entries[name][2] == 0
        )
    return entries


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("seal", "verify"))
    parser.add_argument("directory", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--key", required=True, type=Path)
    parser.add_argument("--build-record", required=True, type=Path)
    parser.add_argument(
        "--registry-format",
        choices=("plaintext", "encrypted"),
        help="Check the expected registry header without opening the database",
    )
    args = parser.parse_args()
    require(not args.directory.is_symlink())
    root = args.directory.resolve(strict=True)
    external = [p.resolve() for p in (args.manifest, args.key, args.build_record)]
    require(
        len(set(external)) == 3
        and all(root != p and root not in p.parents for p in external)
    )
    key = private_file(args.key, 32)
    require(len(key) == 32)
    build = hashlib.sha256(args.build_record.read_bytes()).hexdigest()
    directory = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        # Match Ianus.Storage.withDirectoryLock for the entire scan and
        # manifest operation. Other writers can ignore this advisory lock.
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        entries = inventory(root, args.registry_format)
        # Format 1 authenticates the exact JSON encoding and build digest.
        # Ownership is checked locally so a restore can remap the service UID.
        payload = json.dumps(
            {"format": 1, "build": build, "entries": entries},
            sort_keys=True,
            separators=(",", ":"),
        ).encode("ascii")
        tag = (
            hmac.digest(key, b"Ianus snapshot v1\0" + payload, "sha256").hex().encode()
        )
        record = tag + b"\n" + payload + b"\n"
        if args.action == "seal":
            fd = os.open(args.manifest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as stream:
                stream.write(record)
                stream.flush()
                os.fsync(stream.fileno())
        else:
            # Compare the complete canonical record. Never interpret paths
            # supplied by a manifest or write to the snapshot itself.
            require(
                hmac.compare_digest(record, private_file(args.manifest, len(record)))
            )
    finally:
        os.close(directory)
    print(
        "Offline snapshot sealed."
        if args.action == "seal"
        else "Offline snapshot matches."
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RecursionError):
        sys.exit(
            "Snapshot check failed. Verify the offline copy, permissions, build record and key."
        )
