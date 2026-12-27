<!--
Copyright (c) 2026, David Uhden Collado <david@uhden.dev>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License
as published by the Free Software Foundation, version 3.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
See the GNU Affero General Public License for more details.

You should have received a copy of the
GNU Affero General Public License along with this program.
If not, see <https://www.gnu.org/licenses/>.
-->

# Measuring admission and queue costs

Use these probes in an isolated test environment. Keep the two identity stores
together. Never pass a production database, link or credential to a probe.

## SQL smoke measurement

Run the standalone Python 3 probe from the repository root.

    python3 scripts/measure-admission.py

It takes no database paths. It uses synthetic integers and an in-memory
SQLite database. Each query reports its plan and median, p95 and p99 in
nanoseconds across 101 observations after three warmups. Every result is
checked even with Python optimization enabled. Run several independent
processes on an idle host and compare the same SQLite version and host.
Tail estimates from this small sample are exploratory. The table subset
omits upstream secondary indexes, encryption, triggers and migrations.
Use the actual migrated schema before drawing production conclusions.

Check the predicates against `pendingFrom`, `activeFrom` and `issuedFrom`
in `src/Ianus/Contact/Admission.hs` and against `atContactLimit` and
`admissions` in `src/Ianus/Contact.hs` after a change.
The last-page cursor excludes its own row. Accepted requests remain in the
fixture and each outstanding invitation reserves one slot.

## Controller and administrative latency

Use disposable Ianus accounts with private loopback SMP and XFTP relays in
the [integration environment](testing.md). Record the commit, resolved
Chat/MQ revisions, SQLCipher version, migration level, page size, encryption
mode, CPU quota and memory limit. Keep raw SQL parameters and output private.

1. Repeat the plans inside an isolated fixture using its existing chat
   transaction and the linked SQLCipher library. Prefix the exact parameterized
   queries with `EXPLAIN QUERY PLAN`. Include `routeQuery` from
   `src/Ianus/GroupQueues.hs` and both variants of `currentRequestConnection`.
   Inspect full scans, correlated subqueries, temporary sorts and index
   lookups. Test an empty state, half capacity, full capacity and one extra
   row at the inspection boundary. Keep production migrations unchanged.
2. Collect a cold observation separately. For warm measurements discard
   ten warm-ups and collect at least 100 complete requests per scenario.
   Measure elapsed monotonic time through the entire socket reply, discarding
   payloads. Respect the control budget across all commands. Record successful
   latency, refusals and timeouts separately. Compare idle traffic with
   concurrent automatic admission, a saturated public queue, and group
   reconciliation. Capture resident memory and process CPU alongside timings.
3. During dispatch of a fresh command on connection A, vary subscription
   changes on B. Compare private `health` deltas for `public_expired` and
   `public_other_subscription`. The latter counts only queued, age-valid
   commands rejected at a boundary when the latest subscription event
   excluded their origin.
   Several intervening events can confound attribution. Repeat with A alone,
   with B alone and with neither changing. Changes on B alone should
   leave A eligible unless the timestamp table overflows. Check delayed
   delivery on A against its own subscription boundary.
4. Record sample counts, median, nearest-rank p95, maximum and five run-to-run
   comparisons on the same host. Investigate consistent changes larger than
   baseline variation. Check scope, ordering and results before comparing
   performance. Report any mismatch even if the new query is faster.

## PostgreSQL and file transfers

Repeat the query review on a disposable migrated PostgreSQL cluster using
`EXPLAIN (ANALYZE, BUFFERS)` only for the selected read queries. Keep
connection startup separate from transaction latency. Compare lock waits
and rows visited at equal fixture sizes. Avoid exporting plans containing
bound values or schema names.

For [source delivery](../administration/source.md), measure the daemon and helper together
at idle, during download, repacking, agent encryption and upload. Record the
service cgroup's memory and swap counters separately from filesystem bytes.
Repeat with a stalled transfer and after reconciliation. A retained input
can protect an active agent job. Check `ianus source status` before
attributing retained disk usage to the Haskell heap.
