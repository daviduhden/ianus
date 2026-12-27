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

Added optional existing-identity enforcement, private link inspection and
queue diagnostics. Confirmation checks now follow the socket handshake.
Personal invitation lists use bounded batches. PostgreSQL deployments can
stage a matching service unit and authenticate a stopped backup together
with its local binding. Manual checks compare generated and installed templates.

Added rate-limited `/source` and `!source` archive delivery in private
chats and managed groups. Review the new default GitHub endpoint and
runtime requirements in [the installation guide](INSTALL.md) before upgrading.

Private chat now accepts slash commands alongside the existing exclamation
mark syntax. The new guide, command menu and project information use
SimpleX formatting. Short replies can quote the original command.

Added an optional PostgreSQL build for both SimpleX identity stores and
the link registry. SQLite remains the default.
The version command identifies the compiled backend.

A daily workflow tests current SimpleX Chat and SimpleXMQ master commits
on both backends before updating `simplex.lock`. Source preparation uses
that pair and records it alongside native MQ gitlinks, fixed archive digests
and patch hashes in `vendor/current/sources.lock`.

Relay policy distinguishes locally issued invitation listeners from
peer-selected transport. Check host and proxy egress rules independently.
The manual deployment checklist covers staged packaging, Linux amd64 and
arm64, and OpenBSD verification.

Public chat commands now support scoped group link replies and one-time
private invitations with per-conversation and global rate limits. The
protected CLI reports registry usage and limits, and can revoke the bot's
own group link. The size-limited SQLite archive contains URI
values only. The integration suite covers command routing and crash recovery.

The CLI adds private health counters, service-context configuration checks
and more precise uncertain outcomes. Pending invitation notes are local
to a process. Group rejection checks membership inside the controller
lock. Revocation checks the local listener separately from issuance.
Automatic contact decisions have a supervised timeout. Manual tools
cover build inventories, staged installation and offline snapshot checks.
New registries support opt-in SQLCipher with a separate links-key.
Existing registries keep their original format. A standalone admission
probe reports synthetic query plans and latency percentiles.

The bot adds contextual help, replies in US English (default), Spanish
from Spain, Russian and Simplified Chinese, personal
invitation references, text QR output, scoped group commands, optional
session operators, confirmation codes, private activity digests and
aggregate auditing. Remote administration defaults to disabled. Group
replies include public help, optional Latin phrases and the contact address
when direct messages are open to every reader. Native mentions use the bot's
member ID. The CLI reports effective group policy, transfer counts and
personality settings. Source packaging streams the archive and retains
pending XFTP inputs across restarts. Startup
unpublishes profile contact links and domains. Private address and
invitation replies check shared group permissions. End-to-end delivery still needs private relay verification.

### Earlier development milestones

An earlier snapshot selected SimpleX Chat release 7.1.7 and SimpleXMQ
7.2.0.0, including MQ revisions of sqlcipher-simple, wide-word and libsecp256k1.

The first development version included the SimpleX contact gateway, Unix
administration interface, pinned client integration and deployment policies.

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
