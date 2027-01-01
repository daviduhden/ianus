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

# Source downloads and XFTP storage

Send `/source` or `!source` in the intended chat. The compatibility spellings
`/socurce` and `!socurce` use the same path and limits. A native mention of
the bot followed by `source` or `/source` also works in a group. Everyone
in the main group conversation may receive the attachment. Use an admitted
private chat for an individual copy. See [chat policy](configuration.md#source-archives)
and [operator commands](../reference/cli.md#source-and-personality).

## Download policy

The daemon checks the original incoming item, sender and conversation before
starting a download, after packaging and under the destination lock. Group
requests also require an ordinary managed group and file permission. A disabled or ineligible group request
receives no file. A private request can receive the repository link instead.

The worker downloads the public `main` ZIP from `codeload.github.com` over
HTTPS. The endpoint and output names are fixed. curl checks certificates,
reads no user configuration, follows no redirects and must report HTTP 200.
Proxy mode uses SOCKS hostname resolution and the configured isolation
policy. The child receives a fixed search path and no daemon credentials.

The helper needs Python 3.9 or later with zlib and curl 7.63 or later with
HTTPS support and a trusted CA bundle. It streams regular files directly
from the ZIP into a gzip-compressed PAX archive. The helper does not execute
the downloaded code. It rejects links, duplicates, unsupported compression,
path traversal and malformed or oversized central directories. It strips
owner names, numeric ownership and timestamps. Executable files retain
owner execute permission. See the [complete exclusion list](../../scripts/source-archive.py).

| Resource | Limit |
|---|---|
| Input ZIP and output archive | 8 MiB each |
| Central directory | 1 MiB and 4,096 entries |
| Logical content including excluded files | 32 MiB total and 8 MiB per file |
| curl connection and transfer | 6 seconds and 14 seconds |
| Helper and complete submission job | 26 seconds and 40 seconds |
| Admissions | One per five minutes globally and one per 30 minutes per direct contact or group |
| Concurrency | One worker, one waiting slot, one retained archive awaiting agent release |

Attempts consume the download budget even on failure. All members of a
group share its allowance. Reconnecting does not reset a contact's budget.
Restarting the process resets the in-memory limits. XFTP runs asynchronously
after submission and can outlast the job timeout.

## Recovery and cleanup

Each download gets a unique private directory under `ianus.source-tmp` and
an ownership marker for the local agent user. The helper opens both archives
exclusively and releases the ZIP after packaging. Session-level exclusion
serializes preparation, submission, automatic cleanup and manual inspection.
The gateway mutex is released during download and compression.

IANUS reconciles jobs on startup, before and after downloads, approximately
every idle minute and during orderly shutdown. It looks up the active user's
exact archive path in the agent store. The pinned SimpleXMQ implementation
records the path before encryption and can resume work after a restart.
A submission response alone is insufficient to delete the file. IANUS
retains nonterminal work and fails closed on unknown status or ambiguous
ownership. Completed and failed sends release the input. A cancellation that could
overlap encryption retains the input until MQ removes its record. Marked jobs
without an agent row can be reclaimed after an interruption or expiration.
The pinned agent has a one-day send lifetime and removes expired work on its
own cleanup schedule. An offline, stalled or unavailable agent can extend
local retention. IANUS does not delete a live file solely because it is old.

Use `ianus source status` and `ianus source cleanup --dry-run` to inspect counts.
A busy report can return zero file counts while a job owns the slot.
`ianus source cleanup --yes` rechecks eligibility through the private socket.
Unrecognized entries, unsafe permissions, links and old unmarked jobs with
no agent record need offline review. Preserve both stores, `ianus.source-tmp`
and `ianus.xftp-tmp` together during recovery. Never manually remove the
agent's encrypted chunks as a way to cancel a transfer.

## Memory and swap

IANUS creates ordinary files, including its ZIP and submission archive.
SimpleXMQ manages separate encrypted chunks in `ianus.xftp-tmp`. The two
archive files together require up to 16 MiB plus filesystem overhead.
Allow additional space for XFTP, database growth and backups. Enforce a
filesystem quota on the entire service state directory.

IANUS creates no private swap file. Disk files, filesystem cache, resident
memory and swapped anonymous pages are distinct. A large virtual address
space alone does not establish swap activity. On Linux, compare
`systemctl show ianus.service -p MemoryCurrent -p MemoryPeak -p MemorySwapCurrent`
before, during and after a disposable transfer. Availability depends on
systemd and the cgroup controller. The supplied unit sets `MemorySwapMax=0`.
Check that the host enforces that limit. Inspect the daemon and helper as
one service. See [troubleshooting](troubleshooting.md#source-does-not-arrive)
for a stalled transfer. IANUS neither changes host swap settings nor forces collection.

## Corresponding source

The filtered moving snapshot can differ from the installed executable.
Preserve the deployed revision, local changes, build instructions, patches
and dependency inventory. Offer the exact corresponding source separately
from a stable public location in the profile. See [AGPL section 13](../../LICENSE).
An exact-commit download would need trustworthy build provenance and a
strategy for modified and uncommitted builds. The current bot accepts no
chat-provided revision, URL or archive options.
