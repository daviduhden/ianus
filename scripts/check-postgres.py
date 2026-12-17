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
"""Read-only, offline verification of a stopped Ianus PostgreSQL registry."""

import argparse
import fcntl
import os
import re
import subprocess
import sys
from pathlib import Path

from snapshot import private_file, require

# Search only the catalog. All application identifiers come from the
# validated binding. Check ownership and PK columns as well as payloads.
QUERY = """
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL search_path = pg_catalog;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '15min';
SELECT pg_try_advisory_xact_lock(1767992947, hashtext('PREFIX')) AS acquired
\\gset
\\if :acquired
WITH expected(tab, col, typ, generated) AS (
    VALUES ('links','uri','bytea',''), ('links','contact','boolean',''),
           ('links','digest','bytea','s'), ('registry','version','integer',''),
           ('registry','used_bytes','bigint','')
), owned AS (
    SELECT c.oid, c.relname::text AS tab
    FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='PREFIX_links_schema' AND c.relname IN ('links','registry')
      AND c.relkind='r' AND c.relpersistence='p' AND NOT c.relrowsecurity
      AND c.relowner=n.nspowner AND pg_get_userbyid(n.nspowner)=current_user
), cols AS (
    SELECT tab, a.attname::text, format_type(a.atttypid,a.atttypmod), a.attgenerated::text
    FROM owned o JOIN pg_attribute a ON a.attrelid=o.oid
    WHERE a.attnum>0 AND NOT a.attisdropped AND a.attnotnull
), keys AS (
    SELECT tab, a.attname::text AS col
    FROM owned o JOIN pg_index i ON i.indrelid=o.oid
      JOIN pg_attribute a ON a.attrelid=o.oid AND a.attnum=i.indkey[0]
    WHERE i.indisprimary AND i.indisvalid AND i.indnkeyatts=1
), totals AS (
    SELECT coalesce(sum(octet_length(uri)),0) AS bytes,
           count(*) FILTER (WHERE digest IS DISTINCT FROM sha256(uri)
                            OR octet_length(uri)=0) AS invalid
    FROM PREFIX_links_schema.links
)
SELECT NOT EXISTS(TABLE expected EXCEPT TABLE cols)
   AND (SELECT count(*) FROM owned o JOIN pg_attribute a ON a.attrelid=o.oid
        WHERE a.attnum>0 AND NOT a.attisdropped)=5
   AND (SELECT count(*) FROM keys WHERE (tab,col) IN
        (('links','digest'),('registry','version')))=2
   AND (SELECT count(*) FROM PREFIX_links_schema.registry)=1
   AND EXISTS(SELECT FROM PREFIX_links_schema.registry, totals
              WHERE version=1 AND used_bytes=bytes AND invalid=0);
\\endif
ROLLBACK;
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    root = parser.parse_args().directory
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        info = os.fstat(fd)
        require(info.st_uid == os.geteuid() and not info.st_mode & 0o077)
        token = private_file(root / "ianus.postgres", 32)
        require(re.fullmatch(rb"[0-9a-f]{32}", token))
        require(private_file(root / "ianus.established", 1) == b"")
        # Use the caller's trusted libpq service and pass no credentials on argv.
        sql = QUERY.replace("PREFIX", "ianus_" + token.decode("ascii"))
        result = subprocess.run(
            ["psql", "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1"],
            input=sql.encode("ascii"),
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=960,
        )
        require(result.returncode == 0 and result.stdout.strip() == b"t")
    finally:
        os.close(fd)
    print("Registry structure, digests and usage verified.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError):
        sys.exit("Registry verification failed or unavailable. Keep writers stopped.")
