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

# Ianus

Ianus is a self-hosted SimpleX Chat gateway written in Haskell. By default
it accepts eligible group invitations. When it becomes a group administrator
or owner, it maintains a reusable invitation link using the configured SMP
relay. Group mode requires one pinned SMP relay and one pinned XFTP server.
It uses the Haskell chat controller and messaging agent in the same process.
The initial source has been reviewed statically. It has no published release
or production verification. Builds use the SimpleX Chat and SimpleXMQ
commits in [simplex.lock](simplex.lock). The [daily workflow](.github/workflows/update-simplex.yml)
tests both upstream `master` tips together on SQLite with SQLCipher and
PostgreSQL. Both jobs must confirm the selected commits and produce matching
source manifests before the updater can change that file.
Retain `vendor/current/sources.lock` with the build.
See the [daily checks](docs/dependencies.md#daily-updates) and
[Chat patch maintenance guide](docs/chat-patches.md).

SQLite with SQLCipher is the default identity backend. An optional
[PostgreSQL build](docs/postgresql.md) stores the Ianus link registry, SimpleX Chat
and the SimpleXMQ client in three schemas in one database.

[Report security vulnerabilities privately](SECURITY.md#report-a-vulnerability).
Keep sensitive details out of public issues.

## Operate

See [INSTALL.md](INSTALL.md) for private relay configuration, credentials and
service setup. The template intentionally contains invalid fingerprints.
Generate it with `ianus config generate`; supply actual SMP and XFTP URIs
from the chosen servers. The default configuration is /etc/ianus/ianus.toml.
On a fresh identity, give the inviter the personal address from `ianus address`.
See the [group setup instructions](docs/administration.md#group-invitation-links).
SQLite allows first-run initialization by default. Set
`storage.require_existing_identity = true` to refuse a fresh directory
during `run`. PostgreSQL always requires explicit initialization.
`ianus init` initializes a new deployment and exits. Run init as the
service user, with the same credentials and with the service stopped.

Run these examples as the service user in a private directory. Substitute
the group ID from the listing. The shell sets permissions on redirected
files and refuses to overwrite an existing regular file.

    ianus status
    ianus --json health
    ianus --json diagnostics
    ianus storage status
    ianus limits status
    ianus address
    ianus group invitations
    ianus group list
    ianus group status 42
    ianus group link-info 42
    (umask 077; set -C; ianus group link 42 --qr > group-invitation.pbm)

In a private chat, send `/help` to get started, `/help commands` for
the command list or `/info` to learn about Ianus. The `!` prefix still
works. Replies default to US English. In a direct
chat, use `!language es` for Spanish (Spain), `!language ru` for Russian,
`!language zh` for Simplified Chinese or `!language en` for US English.
Use `!address` for the permanent address and `!invite list`
for your pending invitations. Run `ianus help chat` for the operator catalog.
See [chat commands and permissions](docs/bot-config.md).

Send `/source` in a private chat or managed group for `ianus.tar.gz`
from the public GitHub main branch. This uses HTTPS and XFTP. Review the
[source download policy](docs/bot-config.md#source-archives) before
deployment or set `source_enabled = false` in `[bot]` to disable it.

Anyone admitted as a contact can send `!invite` in a direct SimpleX chat.
Ianus replies in that conversation with a separate, single-use invitation to
contact the bot. In a managed group, an active member can send `/link`
for a reusable Member invitation, or `/link observer` for read-only access.
Channels default to Observer. A channel reader can send `/channel link 42`
privately using Ianus's local ID. SimpleX cannot guarantee a Contributor
link. See [invitation roles](docs/administration.md#invitation-roles)
before changing the role of a distributed link. The group
description can be empty. Group replies are limited to that group's
link or QR and the source archive. See the [private address policy](docs/bot-config.md#group-conversations)
for groups that restrict direct messages. Remote administration is disabled by default.
Operators are granted locally for the running process only.

Ianus records the reusable contact address and generated links in a private
SQLite database at `/var/lib/ianus/links.sqlite3` by default. See the
[registry settings](docs/administration.md#link-registry) for optional SQLCipher encryption,
limits and backup. Choose encryption before creating the registry.

For a separate direct-contact identity, set `group.enabled = false` before
first start. Only direct mode allows `invitation create` through the CLI.
Run each command deliberately. Inspect pending invitations before retrying
if creation or export fails.

    ianus address
    (umask 077; set -C; ianus address --qr > ianus-address.pbm)
    ianus invitation create
    ianus contacts list
    ianus invitation list

Run administrative commands as the service account, for example with `sudo -u ianus ianus status`.
Only publish the address deliberately. Revocation prevents new connections via
the previous address. Previously accepted contacts have their own queues.
Regeneration returns a new address. A revocation marker records operator intent
across a restart or failure during rotation. A status response indicates local
readiness; remote delivery depends on the relay and peer.

Set `contact.auto_accept = false` to queue bounded requests without automatically
accepting them. Changing it back to true lets the admission worker reconcile
pending requests. Set a welcome message or leave it empty. The direct-contact
protocol cannot reliably identify a peer's incognito identity. The CLI
explains the unsupported direct-contact block and unblock operations.
Removing a connection cannot prevent a person from reapplying with a new identity.

For profile customization, manual admissions, per-contact messages and JSON automation, see the [administration guide](docs/administration.md) and [profile field reference](docs/profile.md).

For a one-time invitation reachable through both clearnet and Tor, configure
`network.invitation_hosts = "dual"` and supply both aliases for the same SMP
relay. The [invitation guide](docs/administration.md#one-time-invitations-and-relay-addresses)
also covers clearnet-only and onion-only servers.

## Operations guide

- [Compare manual builds](docs/build-record.md#compare-manual-checks) and
  [qualify a platform](docs/validation.md#release-qualification).
- [Review command access](docs/administration.md#private-inspection) and
  [chat permissions](docs/bot-config.md#operator-commands).
- [Protect a SQLite recovery set](docs/recovery.md) or
  [verify a PostgreSQL backup](docs/postgresql.md#backup-and-recovery).

## Architecture

| Files | Responsibility |
|---|---|
| src/Ianus/Config.hs, Network.hs | Strict TOML, typed server URIs, transport policy, retry settings |
| src/Ianus/Simplex.hs, Simplex/Command.hs | Own both stores and the in-process controller, start and stop workers |
| src/Ianus/Group.hs, GroupQueues.hs | Membership, local link issuance, route inventory and checks of invitation listeners |
| src/Ianus/LinkRegistry.hs | URI deduplication, persistence and page budget |
| src/Ianus/Profile.hs, Contact.hs | Persistent profile, reusable address, official admission and deletion commands |
| src/Ianus/Storage.hs, Security.hs | Exclusive locks, durable revocation, credential and path checks |
| src/Ianus/RateLimit.hs, Logging.hs | Monotonic admission window and fixed lifecycle events |
| src/Ianus/CLI.hs, Protocol.hs, Control.hs, Daemon.hs | Local commands, bounded Unix socket protocol, signals and service readiness |
| patches/, scripts/prepare-sources.sh | Upstream source selection, recorded revisions and local compatibility changes |
| test/, config/, contrib/, man/ | Verification sources, operator template, service and confinement policies, manual |

Set `group.enabled = false` to use only the direct-contact gateway. Chat relays are group members used
by the group admission protocol. The gateway rejects a nonempty chat-relay
list. Exporting a link lets its recipient request admission independently. Mobile push registration is
outside this daemon's role. Both modes require exactly one SMP identity.
Multiple aliases identify the same queues and provide no replication.
Peers may use different relays even with `strict_servers` enabled. Control
outbound traffic independently at the host and proxy.

See the [architecture decisions](docs/consolidation.md), [build instructions](INSTALL.md)
and [contributor guide](CONTRIBUTING.md).

The supervisor-facing security and validation limits are in
[SECURITY.md](SECURITY.md) and [docs/validation.md](docs/validation.md).

For release qualification see the [build inventory](docs/build-record.md),
[offline recovery procedure](docs/recovery.md) and
[performance measurements](docs/performance.md).

## License

Ianus is licensed under the GNU Affero General Public License, version 3 only
(AGPL-3.0-only). See [LICENSE](LICENSE).
