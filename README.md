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
or production verification.

## Operate

See [INSTALL.md](INSTALL.md) for private relay configuration, credentials and
service setup. The template intentionally contains invalid fingerprints.
Generate it with `ianus config generate`; supply actual SMP and XFTP URIs
from the chosen servers. The default configuration is /etc/ianus/ianus.toml.
On a fresh identity, give the inviter the personal address from `ianus address`.
See the [group setup instructions](docs/administration.md#group-invitation-links).
In direct mode, the first `ianus run` initializes both stores and creates the address.
An optional `ianus init` does the same setup and exits. Run init as the
service user, with the same credentials and with the service stopped.

    ianus status
    ianus storage status
    ianus limits status
    ianus address
    ianus group invitations
    ianus group list
    ianus group status 42
    ianus group link 42 --qr > group-invitation.pbm

Anyone admitted as a contact can send `!invite` in a direct SimpleX chat.
Ianus replies in that conversation with a separate, single-use invitation to
contact the bot. In a managed group, an active member can send `/link`
as a text message to request the group's reusable invitation there. The group
description can be empty. The Unix socket
remains the operator interface for changing settings and revoking links.

Ianus records the reusable contact address and generated links in a private
SQLite database at `/var/lib/ianus/links.sqlite3` by default. See the
[registry settings](docs/administration.md#link-registry) for limits and backup.

Direct-contact operations:

    ianus address
    ianus address --qr > ianus-address.pbm
    ianus invitation create
    ianus contacts list
    ianus contacts remove 42 --yes
    ianus address revoke --yes
    ianus address regenerate --yes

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
`network.invitation_hosts = "dual"` and supply both aliases in each SMP
relay URI. The [invitation guide](docs/administration.md#one-time-invitations-and-relay-addresses)
also covers clearnet-only and onion-only servers.

## Architecture

| Files | Responsibility |
|---|---|
| src/Ianus/Config.hs, Network.hs | Strict TOML, typed server URIs, transport policy, retry settings |
| src/Ianus/Simplex.hs, Simplex/Command.hs | Own both stores and the in-process controller, start and stop workers |
| src/Ianus/Group.hs, GroupQueues.hs | Effective group state, local link issuance, checks of the local member and link queues |
| src/Ianus/Profile.hs, Contact.hs | Persistent profile, reusable address, official admission and deletion commands |
| src/Ianus/Storage.hs, Security.hs | Exclusive locks, durable revocation, credential and path checks |
| src/Ianus/RateLimit.hs, Logging.hs | Monotonic admission window and fixed lifecycle events |
| src/Ianus/CLI.hs, Protocol.hs, Control.hs, Daemon.hs | Local commands, bounded Unix socket protocol, signals and service readiness |
| patches/, scripts/prepare-sources.sh | Pinned transport allowlist patch and checked dependency preparation |
| test/, config/, contrib/, man/ | Verification sources, operator template, service and confinement policies, manual |

Set `group.enabled = false` to use only the direct-contact gateway. Chat relays are group members used
by the group admission protocol. The gateway rejects a nonempty chat-relay
list. Exporting a link lets its recipient request admission independently. Mobile push registration is
outside this daemon's role. Server selection uses the official agent across
the configured list. Multiple entries support alternative servers for new
queues; they do not replicate existing queues or move a published address
when its relay disappears.

The [first-build handoff](docs/consolidation.md) records the current static findings and the commands reserved for an authorized build.

The supervisor-facing security and validation limits are in
[SECURITY.md](SECURITY.md) and [docs/validation.md](docs/validation.md).

## License

Ianus is licensed under the GNU Affero General Public License, version 3 only
(AGPL-3.0-only). See [LICENSE](LICENSE).
