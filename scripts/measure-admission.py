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
"""Measure a synthetic SQLite admission fixture without touching Ianus state."""

import sqlite3
from contextlib import closing
from statistics import median
from time import perf_counter_ns

# Keep these predicates aligned with Ianus.Contact. This in-memory fixture
# omits upstream indexes, migrations and SQLCipher overhead.
pending = """
 FROM contact_requests r JOIN user_contact_links u
 ON u.user_contact_link_id=r.user_contact_link_id
 WHERE u.user_id=r.user_id AND r.user_id=? AND u.local_display_name=''
 AND u.group_id IS NULL AND r.business_group_id IS NULL AND NOT EXISTS
 (SELECT 1 FROM connections c
 WHERE c.user_id=r.user_id AND c.contact_id=r.contact_id)
"""
capacity = """
 SELECT 1 FROM contacts ct WHERE ct.user_id=? AND ct.deleted=0
 AND EXISTS (SELECT 1 FROM connections c
 WHERE c.user_id=ct.user_id AND c.contact_id=ct.contact_id)
 UNION ALL SELECT 1 FROM connections WHERE user_id=? AND conn_type='contact'
 AND contact_id IS NULL AND conn_level=0 AND via_contact IS NULL
 AND contact_conn_initiated=1 AND conn_req_inv IS NOT NULL
 LIMIT 1 OFFSET ?
"""


def check(rows, expected):
    if rows != expected:
        raise ValueError("Unexpected synthetic admission result")


def sample(db, name, query, args, expected):
    plan = db.execute("EXPLAIN QUERY PLAN " + query, args).fetchall()
    print(name, [row[3] for row in plan])
    for _ in range(3):
        check(db.execute(query, args).fetchall(), expected)
    times = []
    for _ in range(101):
        start = perf_counter_ns()
        rows = db.execute(query, args).fetchall()
        times.append(perf_counter_ns() - start)
        check(rows, expected)
    print(
        name,
        "median_ns",
        median(times),
        "p95_ns",
        sorted(times)[95],
        "p99_ns",
        sorted(times)[99],
    )


def fixture(db, n):
    db.executescript("""
        PRAGMA temp_store=MEMORY;
        CREATE TABLE contacts(contact_id INTEGER PRIMARY KEY, user_id, deleted);
        CREATE TABLE connections(connection_id INTEGER PRIMARY KEY, user_id,
          contact_id, conn_type, conn_level, via_contact,
          contact_conn_initiated, conn_req_inv);
        CREATE TABLE user_contact_links(user_contact_link_id INTEGER PRIMARY KEY,
          user_id, local_display_name, group_id);
        CREATE TABLE contact_requests(contact_request_id INTEGER PRIMARY KEY,
          user_id, contact_id, user_contact_link_id, business_group_id);
        INSERT INTO user_contact_links VALUES(1,1,'',NULL);
    """)
    db.executemany(
        "INSERT INTO contacts VALUES(?,1,0)", ((i,) for i in range(1, n + 1))
    )
    db.executemany(
        "INSERT INTO contact_requests VALUES(?,1,?,1,NULL)",
        ((i, i) for i in range(1, n + 1)),
    )
    # For even n, odd contacts already have connections. Their request
    # rows remain visible to the join but must disappear from the pending
    # page. The final unattached invitation reserves one more contact slot.
    db.executemany(
        "INSERT INTO connections VALUES(?,1,?,'contact',0,NULL,0,NULL)",
        ((i, i) for i in range(1, n + 1, 2)),
    )
    db.execute("INSERT INTO connections VALUES(NULL,1,NULL,'contact',0,NULL,1,1)")
    db.commit()
    db.execute("PRAGMA query_only=ON")
    sample(db, "capacity", capacity, (1, 1, n // 2), [(1,)])
    sample(db, "below_limit", capacity, (1, 1, n // 2 + 1), [])
    sample(
        db,
        "boundary",
        "SELECT r.contact_request_id"
        + pending
        + " ORDER BY r.contact_request_id LIMIT 1 OFFSET ?",
        (1, n // 2 - 1),
        [(n,)],
    )
    sample(
        db,
        "last_page",
        "SELECT r.contact_request_id"
        + pending
        + " AND r.contact_request_id>? AND r.contact_request_id<=?"
        + " ORDER BY r.contact_request_id LIMIT 32",
        (1, n - 64, n),
        [(i,) for i in range(n - 62, n + 1, 2)],
    )


if __name__ == "__main__":
    print("sqlite", sqlite3.sqlite_version)
    for size in (128, 512, 2048):
        print("requests", size)
        with closing(sqlite3.connect(":memory:")) as connection:
            fixture(connection, size)
