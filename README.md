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

Ianus is a self-hosted invitation bot for [SimpleX Chat](https://simplex.chat/).
It gives a group a stable way to share its current invitation link without
asking an administrator to retrieve it each time.

Ianus has its own persistent identity and contact address. By default it
accepts eligible group invitations. Once an owner promotes it to administrator,
Ianus can create a reusable link for an ordinary group and retrieve the same
link after a restart. Losing that role stops further exports. A channel can
share its existing Observer link.

## Try it in SimpleX Chat

Ask the operator for the bot's contact address or open a group it manages.
Send one new text message at a time.

| Send | Where | Result |
|---|---|---|
| `/help` | Direct chat or managed group | Commands for that conversation |
| `/link` | Group | The current Member link, if the audience can receive it |
| `/link observer` | Group or channel | A read-only link when that role matches |
| `/address` | Direct chat or eligible group | The bot's reusable contact address |
| `/invite` | Direct chat | A single-use invitation to contact Ianus |
| `/source` | Direct chat or ordinary group | A source archive from public `main` when downloads are enabled |

A role request never changes an existing link. If your client intercepts
slash commands, try `!help` or select the bot from the mention picker and
send `@Ianus link`. The [chat guide](docs/user-guide/getting-started.md)
covers QR codes, languages, permissions and optional Latin replies.

## Run your own bot

**Project status.** Version 0.1.0.0 is under development. The repository
provides source and deployment examples. Validate the build, private relay
connections and recovery procedure on your target platform before relying
on it.

1. Follow [installation](INSTALL.md) to build the Haskell executable and
   set up a dedicated service account. Choose SQLite with SQLCipher or a
   separate [PostgreSQL build](docs/administration/postgresql.md).
2. Replace the template fingerprints with verified server values. Group
   operation needs one SMP relay for messaging queues and one XFTP server
   for files. Configure SOCKS5 if you route traffic through Tor.
3. Validate the configuration, initialize a new identity once and start the
   service. For an existing installation, restore the complete identity
   before startup.
4. Run these commands as the service user in a private terminal.

```sh
ianus status
ianus health
ianus address
ianus group list
```

Share the contact address with the person who will invite the bot.
Use [the CLI](docs/reference/cli.md) for administration. Remote operator
access is optional and disabled by default.

## Privacy and maintenance

Treat links and QR codes as credentials. Everyone in the conversation can
copy a public reply. Requesting source contacts GitHub and may return code
different from the deployed version. Back up the Chat and messaging stores,
link registry and local markers together. Source preparation verifies the
exact revision pair, selects reviewed patches for the detected upstream API
generation and keeps a failed update from changing `simplex.lock`.

Read the [security policy](SECURITY.md) for private reporting and the
[documentation index](docs/README.md) for operations, security and development.
See [contributing](CONTRIBUTING.md) and the [changelog](CHANGELOG.md).

Ianus is licensed under the [GNU Affero General Public License, version 3 only](LICENSE)
(AGPL-3.0-only).
