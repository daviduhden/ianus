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

# Changelog

## 0.1.0.0 (unreleased)

Updated to SimpleX Chat release 7.1.7 and SimpleXMQ 7.2.0.0, including
the MQ revisions of sqlcipher-simple, wide-word and libsecp256k1.

Public chat commands now support scoped group link replies and one-time
private invitations with per-conversation and global rate limits. The
protected CLI reports registry usage and limits, and can revoke the bot's
own group link. The plaintext, size-limited SQLite archive contains URI
values only. New command and crash-recovery fixtures await execution.

Initial local source delivery of the SimpleX contact gateway, Unix administration
interface, pinned client integration, and deployment policies. Dynamic validation
and any distribution require a separate authorization.

Added declarative and live profile management, bounded avatar decoding, manual
admissions, per-contact text submission and history, cursor pagination and
JSON output. Added versioned request frames, published-address recovery,
SQLCipher provider checks, retry timer changes and offline migration guidance.

Updated the pinned SimpleX Chat and SimpleXMQ packages to 7.1.6.0 and
7.1.1.1, including the native libbbs revision selected by MQ. Added
AGPL-3.0-only notices to Ianus sources and distribution files.

Added one-time contact invitation creation, listing and revocation, with
clearnet, onion and dual-address SMP relay policies.


Hardened directory locking, restored-address checks, group-account preflight
and mutation submission on busy control sockets. Added Tor v3 address
checksum validation and dependency bounds fixes for JSON conversions.

Added group invitation link export for a dedicated group owner with one
pinned SMP relay and one pinned XFTP server. Updated the default profile
description and cleaned the bundled Janus avatar with mat2.

Group operation now defaults to accepting eligible invitations and maintaining
reusable links for administrator or owner memberships. Set `group.enabled = false`
to retain direct-contact-only operation.

Added group lifecycle inspection, manual invitation decisions, explicit leave
and recovery, live verification of known SMP queues and separate group limits.
Group link issuance now records durable intent before contacting the agent.
Both peers of the Unix administration socket verify the kernel-reported UID.
