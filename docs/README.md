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

# Ianus documentation

Choose a task below or return to the [project overview](../README.md).
The [glossary](reference/glossary.md) explains the different types of links,
identities, roles and servers.

## Use Ianus in SimpleX Chat

1. [Contact the bot and send your first request](user-guide/getting-started.md).
2. [Look up a command or check permissions](user-guide/chat-commands.md).
3. [Use native mentions and understand Latin replies](user-guide/personality.md).

## Operate a deployment

| Task | Guide |
|---|---|
| Build, install, initialize and start the service | [Installation](../INSTALL.md) and [platform examples](../contrib/README.md) |
| Configure admission, storage, relays, Tor and limits | [Configuration reference](administration/configuration.md), [template](../config/ianus.toml) and [dual-network example](../contrib/config/dual-via-tor.toml) |
| Configure a separate database server | [PostgreSQL setup and restore](administration/postgresql.md) |
| Inspect or change the running bot | [CLI, JSON and exit codes](reference/cli.md) and [manual page](../man/ianus.1) |
| Manage contacts, invitations, groups and channels | [Operations](administration/operations.md) and [profile ownership](administration/profile.md) |
| Monitor downloads, disk and memory | [Source transfers and cleanup](administration/source.md) |
| Recover from failures | [Troubleshooting](administration/troubleshooting.md) and [backup and recovery](administration/recovery.md) |

## Assess security and privacy

Read the [security model](security/security-model.md) for trust boundaries,
data retention and local privileges. Review [network policy](security/network-policy.md)
before choosing relays, enabling downloads or configuring Tor.
[Report vulnerabilities privately](../SECURITY.md). Repository maintainers
can review [GitHub security settings](security/github-security.md).

## Develop and maintain Ianus

- [Contribution guidelines](../CONTRIBUTING.md) and [change history](../CHANGELOG.md)
- [Daemon architecture and event flow](development/architecture.md)
- [Dependencies and daily CI](development/dependencies.md) and [patch maintenance](development/patch-maintenance.md)
- [Builds, testing and release qualification](development/testing.md)
- [Build inventory and advisory review](development/build-record.md)
- [Regression prevention](development/regression-prevention.md) and [performance measurements](development/performance.md)
