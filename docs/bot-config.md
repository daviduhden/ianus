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

# Configuring chat interaction

Edit existing TOML sections in place. Check the configuration locally and
restart Ianus for policy changes. Profile updates leave command policy alone.

## Language and welcome text

If the optional `[bot]` table or its `language` key is absent, Ianus uses
US English. Set the default for groups and new private sessions with
`language = "en"` or another code below. Codes are case-sensitive.

| Reply language | Code | Other accepted tags | Private command |
|---|---|---|---|
| English (US) | `en` | `en-US` | `!language en` |
| Español (España) | `es` | `es-ES` | `!language es` |
| Русский | `ru` | `ru-RU` | `!language ru` |
| 简体中文 | `zh` | `zh-Hans`, `zh-CN` | `!language zh` |

Send `!language` to see your selection or `!help language` to list the
options. Personal choices apply to that direct connection until restart
or eviction. They never change group replies. Command names, permission
keys, profile data, messages and the local CLI keep their original text.

Set the site's direct address greeting separately in `[contact]`, for example
`welcome_message = "Bienvenido. Envía !help para ver los comandos."`
Use an empty string to disable it. The greeting is an address setting.
Reconnecting to an existing contact does not trigger a new greeting.
Group mode suppresses this greeting even with a nonempty setting.

## Group command policy

The following optional settings illustrate the defaults and a local
exception that hides the link command in one group.

```toml
[group.commands]
source = true
link = true

[group.commands.overrides.42]
link = false
```

Replace `42` with the local numeric group ID from `ianus group list`.
Use positive decimal IDs without leading zeros. Each override inherits
omitted keys from the shared policy. An override cannot select a group
excluded by `group.id` or activate groups when `group.enabled = false`.
Disabling a chat command leaves previously shared links and local CLI
operations intact. Use explicit link revocation when appropriate.

## Remote access and request budgets

The optional `[administration]` table defaults to `remote_enabled = false`.
Legacy `help` and `admin_requests` settings grant no group commands.
For compatibility `admin_requests = true` still requires remote opt-in.
Legacy `info` controls `source` when omitted in the same table. If both
keys are present their values must agree.

In `[limits]`, set `public_per_member_per_minute` to an integer from 1 to
10000. It defaults to 2. A group also shares the conversation budget
(`public_per_conversation_per_minute`, default 3). The global public
budget uses `connection_requests_per_minute` (default 30). Raising one
budget does not raise the others. Leave room for confirmations in the private chat budget.

## Start in a direct chat

Send one command per new plain text message. Try `/help` for a short
guide, `/help commands` for the menu or `/info` for the project and
license links. Select `/help language` to see the language choices.
Send `/language es` for Spanish and `/language en` to switch back.
The default language applies again after restart.

Private commands accept either `/` or `!`. For example, `/help invite`
and `!help invite` open the same invitation guide. Use the `!` form
if the app handles a slash command locally. Multi-word actions in the
menu use SimpleX command formatting. Type the displayed command without
the formatting quotes. Replace placeholders such as REF with the value
from your own list.

Short replies such as Pong quote the original command. Help, invitations,
addresses, QR codes and confirmations are standalone messages. Ianus
never quotes free-form command arguments or confirmation codes. The bot
ignores ordinary conversation, quotes, forwards, edits, attachments, live
messages and group threads. Command names are case-sensitive. Leading or
trailing whitespace, control characters and input above 4096 UTF-8 bytes
are ineligible. A client can interpret slash commands locally. Use `!link`
if `/link` never reaches the main group chat.

| Direct command | Result |
|---|---|
| `/source` or `!source` | Request the public source archive |
| `!about`, `!license`, `!privacy` | Site information and data handling |
| `!ping`, `!status` | Responsiveness and public status |
| `!address` | Current permanent address while enabled |
| `/link ID [member\|observer] [--qr]` | Group link for a verified participant in a private chat |
| `/channel link ID [observer] [--qr]` | Existing channel subscription link for a verified participant |
| `!invite` or `!invitation create` | A new single-use invitation |
| `!invite list` | Personal pending references, newest first |
| `!invite list --after REF` | Continue after a personal reference |
| `!invite status REF` | Check one pending reference |
| `!invite revoke REF` | Request revocation of that invitation |
| `!confirm CODE`, `!cancel` | Confirm a pending operation or clear it and the cursor |

Send `!invite list` to find the random reference for a pending invitation.
References are scoped to this contact and agent connection. They never
substitute for a link. The bounded owner index exists only in memory.
After restart or eviction use an operator to inspect outstanding reservations.
An unanswered invitation request may already have reserved a slot. Check
the list before asking again.

Append `--qr` to an address, invitation creation or group link request.
The response uses Unicode blocks. It needs a fixed-width display without
line wrapping and suitable contrast. When the QR cannot fit in one message,
Ianus sends the same URI as text. No external service or file transfer is
involved. Scanning is client-dependent. The CLI still supports PBM export.

## Source archives

Send `/source` or `!source` without arguments. Ianus downloads the current
public `main` branch of daviduhden/ianus from GitHub and sends
`ianus.tar.gz` by XFTP in the same conversation. **Every member of the
requesting group can receive the file.** Group requests require `source`
access, a managed group and permission for Ianus to post files. Use
`/info` privately for the repository link without a download.

The setting `source_enabled` in `[bot]` defaults to true, including when
omitted on upgrade. Set it to false and restart to return a link in private chats and remain silent in groups.
The normal public request budgets apply. A separate worker accepts at
most one attempt every five minutes across the bot and one every thirty
minutes per contact or group. Attempts count even on download failure.
Changing group member or reconnecting does not renew the budget. These
timers reset on daemon restart. An outstanding agent upload prevents
preparing another archive until it finishes or fails.

The snapshot is independent of the installed binary and local checkout.
GNU tar uses PAX and gzip level 9. Entries use numeric owner and group
zero. Access and change timestamps are removed. Modification times can vary.
For a modified deployment, retain the exact source, patches, build scripts
and dependency inventory for each deployed version. Provide a prominent
link to the corresponding source in the public profile and verify access
from a clean client. The moving main archive alone cannot identify a
deployed revision. See [the license](../LICENSE), section 13.

The [exclusion list](../scripts/source-archive.py)
omits documentation, repository metadata, editor files and build caches.
It excludes `tests/` and `t/` but keeps the Ianus `test/` directory.
The archive is a filtered snapshot. For the full project and build
history use [the repository](https://github.com/daviduhden/ianus).

## Group conversations

Ianus only replies in the main group chat with the current group's
reusable link (`/link`, `!link` or `!group link`, optionally followed by a role and `--qr`)
or the source archive (`/source` or `!source`). Commands cannot select
another group. Errors, help, status, administration and confirmations
stay silent, even for owners. A group request never triggers a private
reply. The one-time `/invite` connects to Ianus personally. SimpleX does
not provide a separate expiring group URL through this controller.

Use `/help link` privately for examples. The `link` command switch and its
per-chat overrides also apply to participant requests in private chats.
Ordinary groups default to Member and also allow Observer. Channels default
to Observer. Contributor cannot be guaranteed by the relay API. See
[invitation roles](administration.md#invitation-roles) for the required
membership binding, mixed audiences and administrative changes.

In an existing private chat, Ianus checks every shared group linked by
SimpleX to that contact before returning its address or a personal
invitation. Where ordinary members cannot message each other, only a
moderator, administrator or owner qualifies. In open groups the sender's
own role must permit DMs. Blocked members are excluded. The most
restrictive result applies across groups. Independent private contacts
remain eligible. These checks do not confer operator permissions.

## Authorize a remote operator

Remote administration is experimental. Validate the selected upstream
commits on disposable accounts and private relays before enabling it.
Review the contact and verify its identity independently. Neither a
display name nor a group role identifies a global operator.

Set `administration.remote_enabled = true` in the local TOML and restart
the service. Use the local CLI under the existing service account. Replace
42 with the verified local ID. Each add replaces the complete grant.

    ianus contacts show 42
    ianus operators add 42 --role observer --yes
    ianus operators show 42
    ianus operators list
    ianus operators audit
    ianus operators remove 42 --yes

Grants require exactly one eligible active direct connection. Up to 32
operators can be registered for this process. A changed connection loses
access. Remove obsolete entries locally. Revocation clears pending
confirmations, notification preferences and navigation for that contact.
A restart clears every grant. Profile reload cannot enable administration.
An already executing operation may finish before a revocation takes effect.

Use a role or an explicit comma-separated grant such as
`status.read,groups.read`. Never send credentials to the bot.

| Role | Permissions |
|---|---|
| `observer` | `status.read`, `contacts.read`, `groups.read`, `profile.read` |
| `moderator` | Observer permissions plus `contacts.manage`, `groups.manage`, `invitations.create`, `invitations.manage` |
| `administrator` | Moderator permissions plus `address.manage` and `profile.manage` |

Grant `messages.read` or `messages.send` separately. Reading a private
conversation exposes its contents to another account. Sending speaks as
the bot. The bot refuses remote reading, sending and contact removal
against registered operators. The group-mode restrictions of the CLI
also apply to mailbox commands and `!admin invitation create`. The
participant command `!invite` remains available to admitted direct contacts.

## Operator commands

Run `ianus help chat` locally for the complete catalog. In a private chat,
`!admin`, `!admin permissions` and `!help admin` describe the current grant.
Use the same numeric IDs as the local CLI. Read only the messages from
the bot itself. Treat names, biographies and message history as untrusted.

| Permission | Operations |
|---|---|
| `status.read` | `!admin status`, `!health` return service status only |
| `contacts.read` | `!contacts list`, `!contacts pending`, `!contacts show ID` |
| `contacts.manage` | `!contacts accept ID`, `!contacts reject ID`, `!contacts remove ID` |
| `groups.read` | `!groups`, `!group list`, `!group invitations`, `!group status ID`, `!group link-info ID` |
| `groups.manage` | `!group link ID [ROLE] [--qr]`, `!group set-link-role ID ROLE`, `!group accept ID`, `!group reject ID`, `!group revoke-link ID`, `!group reconcile ID`, `!group leave ID` |
| `invitations.create` | `!admin invitation create` |
| `invitations.manage` | `!invitation list`, `!invitation revoke ID` |
| `address.manage` | `!address revoke`, `!address regenerate` |
| `profile.read` | `!profile`, `!profile show` |
| `profile.manage` | `!profile update` reloads the locally configured profile. Set name, full-name, description or biography with `!profile set-name TEXT` and corresponding setters. Clear optional fields with `!profile remove-biography` and corresponding removers, including `remove-image`. |
| `messages.read` | `!message recent ID` |
| `messages.send` | `!message send ID TEXT` |

List operations accept `--after ID`. Use `!next`, `!previous` and
`!cancel` for navigation. Each page is read again. Lists can change
between requests. Chat pages show at most 12 rows and 80 characters per
row. Long history and profile results are abbreviated. Use the CLI for
full output, JSON, files and avatar uploads. Server control, credential
management, diagnostics and registry capacity remain local.

A destructive change, acceptance, profile edit or outbound message
requires a new `!confirm CODE` within 60 seconds. Check the original
request before confirming. A new challenge replaces the old one.
An incorrect attempt consumes the current challenge. Both messages must
remain fresh and eligible, so the effective window can be shorter.
The chat parser rejects local confirmation flags and file arguments.
Never retry an uncertain mutation automatically. Check the resulting
state with a read command or the CLI.

Use `!notifications enable contacts` or `!notifications enable groups`
with the corresponding read grant. Replace `enable` with `disable` to
unsubscribe. `!notifications` lists subscriptions. Each digest indicates
recent activity, which may have already been handled automatically.
Digests are best effort and coalesced once per minute. They contain no
contact names, links or request bodies. Session audit totals record
completed and unconfirmed dispatches by permission. They do not prove
delivery or identify individual operators.
