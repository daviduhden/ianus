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
import re
import stat
import subprocess
import sys
import tempfile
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


def inventory(root, registry_format, postgres=False):
    entries = {}
    sqlite = ("ianus_chat.db", "ianus_agent.db", "links.sqlite3")
    stores = ("ianus.postgres",) if postgres else sqlite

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
    if postgres:
        require(not any(name.startswith(sqlite) for name in entries))
        require(
            re.fullmatch(rb"[a-f0-9]{32}", private_file(root / "ianus.postgres", 32))
        )
    else:
        require("ianus.postgres" not in entries)
    markers = ["ianus.established"]
    if not postgres:
        markers.append("links.sqlite3.established")
    for name in markers:
        require(
            name in entries and entries[name][0] == "file" and entries[name][2] == 0
        )
    return entries


def publish(path, record):
    # Link only a complete file. An existing destination always wins.
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".ianus-manifest-")
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(record)
                stream.flush()
                os.fsync(stream.fileno())
            os.link(tmp, path)
        finally:
            os.unlink(tmp)
        os.fsync(directory)
    finally:
        os.close(directory)


def dump_digest(path, root, seal):
    # Only parse trusted, freshly created dumps at seal time. Verification
    # hashes opaque bytes before any pg_restore invocation by the operator.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        before = os.fstat(fd)
        require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1)
        require(before.st_uid == os.geteuid() and not before.st_mode & 0o077)
        require(stream.read(5) == b"PGDMP")
        if seal:
            token = private_file(root / "ianus.postgres", 32).decode("ascii")
            result = subprocess.run(
                ["pg_restore", "--list", str(path.resolve())],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            require(result.returncode == 0)
            rows = [
                line.split()
                for line in result.stdout.splitlines()
                if line and not line.startswith(b";")
            ]
            for store in ("chat", "agent", "links"):
                schema = f"ianus_{token}_{store}_schema".encode()
                tables = (
                    ("registry", "links")
                    if store == "links"
                    else ("users", "connections", "migrations")
                )
                for table in tables:
                    require(
                        any(
                            row[3:7] == [b"TABLE", b"DATA", schema, table.encode()]
                            for row in rows
                        )
                    )
        stream.seek(0)
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        after = path.lstat()
        require(
            os.path.samestat(before, after) and before.st_ctime_ns == after.st_ctime_ns
        )
        return digest.hexdigest()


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
    parser.add_argument(
        "--postgres-dump",
        type=Path,
        help="Stopped PostgreSQL deployment, custom-format dump of all three schemas",
    )
    args = parser.parse_args()
    require(not (args.postgres_dump and args.registry_format))
    require(not args.directory.is_symlink())
    root = args.directory.resolve(strict=True)
    external = [p.resolve() for p in (args.manifest, args.key, args.build_record)]
    if args.postgres_dump:
        external.append(args.postgres_dump.resolve(strict=True))
    require(
        len(set(external)) == len(external)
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
        entries = inventory(root, args.registry_format, bool(args.postgres_dump))
        fields = {"format": 1, "build": build, "entries": entries}
        domain = b"Ianus snapshot v1\0"
        if args.postgres_dump:
            fields["format"] = 2
            fields["postgres_dump"] = dump_digest(
                args.postgres_dump, root, args.action == "seal"
            )
            domain = b"Ianus PostgreSQL snapshot v2\0"
        # Format 1 authenticates the exact JSON encoding and build digest.
        # Ownership is checked locally so a restore can remap the service UID.
        payload = json.dumps(
            fields,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("ascii")
        tag = hmac.digest(key, domain + payload, "sha256").hex().encode()
        record = tag + b"\n" + payload + b"\n"
        if args.action == "seal":
            publish(args.manifest, record)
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
