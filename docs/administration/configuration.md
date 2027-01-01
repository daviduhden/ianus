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

# Configuration reference

Start with `ianus config generate` from the installed binary. The
[repository template](../../config/ianus.toml) targets SQLite. The
PostgreSQL binary generates its own storage settings. Replace both server
placeholders before use. Merge changes into the existing tables. The
[decoder](../../src/Ianus/Config.hs) accepts UTF-8 TOML up to 128 KiB and
rejects unknown keys, duplicate assignments and mismatched types.

The examples below use the default paths. Run checks as the service user
with the same credentials and confinement as the daemon.

```sh
ianus --config /etc/ianus/ianus.toml config validate
ianus --json config show
ianus config check --deployment
```

Validation resolves server credential references, checks the profile
including its image, and checks state and runtime path separation.
`config show` reads selected policy fields from disk. It omits paths,
public profile data, IDs, secrets and endpoints. The deployment check
also requires both private directories and the backend credentials.
These checks cannot confirm live relay access, the key to an existing
store or PostgreSQL connectivity.

Restart the service after changing policy. Only the [public profile](profile.md)
has an explicit reload operation. Compare the running values with
`ianus limits status`, `ianus group permissions ID`, `ianus personality status`
and `ianus source status`. See [troubleshooting](troubleshooting.md) for
an unexpected result.

## Service environment

| Variable | Set by | Use |
|---|---|---|
| `CREDENTIALS_DIRECTORY` | systemd or the service launcher | Absolute path to a protected directory. Required when reading database keys, the PostgreSQL connection string or server credentials. |
| `NOTIFY_SOCKET` | Service manager | Optional Unix datagram address starting with `/` or `@`. IANUS sends `READY=1` when ready. |

Use [the installation procedure](../../INSTALL.md) to stage files. The
environment contains the directory name. Keep secret values in separate
credential files. The final file cannot be a symbolic link. Choose
`db-key` for encrypted identity stores, `links-key` for the separate
encrypted registry or `postgres-dsn` for the PostgreSQL build. A readiness
notification confirms local startup. Check actual messaging separately.

## Identity and contact settings

Values marked **required** must appear even if they match the template.
The required tables are `profile`, `contact`, `network`, `servers`, `proxy`,
`storage`, `limits` and `logging`. Other tables may be omitted. See
[profile field limits](profile.md) for the name, text, image and legacy
biography mapping. The optional [personality settings](#configure-the-personality)
include separate user, group and global limits.

| Table and key | Template | Accepted values and effect |
|---|---|---|
| `contact.permanent_address` | `true` | Required and fixed. Use explicit revocation to suspend the address. |
| `contact.auto_accept` | `true` | Required Boolean. Set false for manual review of contact requests. |
| `contact.allow_incognito` | `true` | Required and fixed. A remote incognito profile cannot be identified reliably. |
| `contact.welcome_message` | Site greeting | Required string up to 1,024 characters. LF is allowed. Use `""` for silence. |
| `group.enabled` | `true` | Boolean. A direct-only deployment needs an identity without active group state. |
| `group.auto_accept` | `true` | Boolean. Set false for manual group joins. Contact admission is independent. |
| `group.id` | Omitted | Positive signed 64-bit local group ID. Requires group mode and limits joins and link management. |

## Servers and routing

| Table and key | Template | Accepted values and effect |
|---|---|---|
| `servers.smp` | Placeholder | Required array of URI strings or credential references. Exactly one SMP identity. Default port 5223. |
| `servers.xftp` | Placeholder | Required nonempty array. One identity in group mode, one or more in direct mode. Default port 443. |
| `servers.chat_relays`, `servers.notifications` | `[]` | Both must be empty. Only `notifications` may be omitted. |
| `network.strict_servers` | `true` | Required Boolean. Must be true in group mode. Rejects known preset infrastructure and constrains local invitations. |
| `network.invitation_hosts` | `"auto"` | `"auto"`, `"clearnet"`, `"onion"` or `"dual"`. See [alias policy](operations.md#one-time-invitations-and-relay-addresses). |
| `network.connect_timeout` | 30 | Required integer, 1–300 seconds. |
| `network.retry_initial`, `network.retry_max` | 2, 180 | Integers, 1–1,800 seconds each. Initial delay cannot exceed the maximum. |
| `network.reconnect`, `network.ipv4`, `network.ipv6` | `true` | All three required and fixed. Apply IP family restrictions on the host. |
| `proxy.enabled` | `false` | Required Boolean. Enable for any onion-only relay. |
| `proxy.address`, `proxy.port` | `"127.0.0.1"`, 9050 | Required numeric IPv4 listener string and integer port 1–65,535, even when disabled. |
| `proxy.remote_dns`, `proxy.fail_closed` | `true` | Both required and fixed. These settings protect proxied transport only. |
| `proxy.isolate` | `true` | Boolean. Use per-session credentials for Tor isolation. Set false for a trusted no-auth SOCKS5 listener. |

Obtain the base64url SHA-256 CA fingerprint and advertised hostnames
from each relay operator over an authenticated channel. IANUS checks for
a 32-byte pin, valid host syntax, distinct aliases and ports 1–65,535.
Use a full printable ASCII URI of at most 4,096 bytes. A creation password
requires encrypted SQLite stores and a reference such as
`smp = ["credential:server-smp-primary"]`. Put the entire URI in the
private credential. Its 4,096-byte file limit includes any final LF.
Use ASCII letters, digits and hyphens in credential names with a nonempty
suffix after `server-` and 80 characters at most including that prefix.
For systemd add a drop-in alongside the existing database credential.

```ini
[Service]
LoadCredential=server-smp-primary:/etc/ianus/server-smp-primary
```

Peer-selected routes can use other relays. For Tor-only operation pair
the proxy with [host egress rules](../../contrib/README.md#linux-service-and-firewall).
Review DNS brokers, database access and the [optional HTTPS download](source.md)
separately. Changing a relay does not move existing queues.

## Storage, resource limits and logging

| Key in `storage` | SQLite template | Accepted values and effect |
|---|---|---|
| `backend` | Omitted | Defaults to `"sqlite"`. Select `"postgresql"` for the [corresponding binary](postgresql.md). |
| `directory` | `"/var/lib/ianus"` | Required dedicated absolute path outside runtime storage. Exclude root, dot components and control characters. |
| `encrypted` | `true` | Required Boolean. Enables SQLCipher for both identity files. |
| `encrypt_links` | `false` | Boolean. Requires encrypted identity files and an independent key. Both encryption flags must be false on PostgreSQL. |
| `require_existing_identity` | `false` | Boolean. Set true to prevent SQLite startup on empty state. PostgreSQL always requires initialization. |
| `retention_seconds` | 3,600 | Integer, 1–3,600. Caps item retention. Cleanup is asynchronous and shorter positive settings survive. |
| `link_registry_max_bytes` | 1,000,000,000 | Integer, 65,536–4,398,046,507,008. See [backend accounting](operations.md#link-registry). |

| Integer key in `limits` | Template | Range |
|---|---|---|
| `max_contacts` | 10,000 | Required, 1–100,000 |
| `max_pending_requests` | 100 | Required, 1–10,000 |
| `max_groups`, `max_pending_group_invitations` | 100 each | 1–10,000 each |
| `max_group_connections` | 256 | 1–4,096 |
| `max_concurrent_operations` | 1 | Required, fixed |
| `connection_requests_per_minute` | 30 | Required, 1–10,000 |
| `public_per_conversation_per_minute` | 3 | 1–10,000 |
| `public_per_member_per_minute` | 2 | 1–10,000 |

All three `logging` fields are required. Keep `level = "info"`,
`log_messages = false` and `log_sensitive_data = false`. Protect service
logs and CLI exports separately. See the [security model](../security/security-model.md).

## Language and welcome text

If the optional `[bot]` table or its `language` key is absent, IANUS uses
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

## Configure the personality

Edit the [TOML configuration](../../config/ianus.toml) and restart the service.
The settings below also apply when an older configuration omits the table.

```toml
[personality]
enabled = true
group_mentions = true
direct_mentions = false
user_cooldown_seconds = 60
group_cooldown_seconds = 15
group_window_seconds = 600
group_max_responses = 10
global_window_seconds = 60
global_max_responses = 30
recent_phrases = 15
```

Set `enabled = false` here to disable Latin replies while keeping commands
available. Group replies also require `group_mentions = true` and the
group's own `personality` command permission. To opt one managed group
out, use its local ID in an override. Merge this key into an existing
table for the same ID when present.

```toml
[group.commands.overrides.42]
personality = false
```

Time settings accept 1 through 3,600 seconds. Group and global maxima
accept 1 through 100 and 1 through 1,000 respectively. Set `recent_phrases`
between 1 and 64. Selection excludes the most recent choices in the same
conversation and uses local operating system randomness.

Use `ianus personality phrases` to read the catalog and `ianus personality
status` to inspect the running policy. The sender and conversation maps
each hold up to 4,096 entries. New identities can be denied until cleanup
frees space. See [participant behavior and privacy](../user-guide/personality.md).

## Group command policy

The following optional settings illustrate the defaults and a local
exception that hides the link command in one group.

```toml
[group.commands]
source = true
link = true
address = true
help = true
personality = true

[group.commands.overrides.42]
link = false
```

Replace `42` with the local numeric group ID from `ianus group list`.
Use up to 10,000 positive signed 64-bit decimal IDs without leading zeros. Each override inherits
omitted keys from the shared policy. An override cannot select a group
excluded by `group.id` or activate groups when `group.enabled = false`.
Disabling a chat command leaves previously shared links and local CLI
operations intact. Use explicit link revocation when appropriate.

The `help` switch covers all public information commands. The legacy
`info` setting aliases `source` and must agree with it if both are set. The `address`
switch allows the active permanent address only when everyone can use
direct messages and IANUS can post SimpleX links. The `personality`
switch also requires [Latin replies](../user-guide/personality.md) to be enabled.
These switches default to true on upgrade. Review existing settings
before deployment. Check the effective switches with
`ianus group permissions ID`.

## Remote access and request budgets

The optional `[administration]` table defaults to `remote_enabled = false`.
The legacy `admin_requests` setting grants no group commands.
For compatibility `admin_requests = true` still requires remote opt-in.

Each public command must fit the shared global and conversation budgets.
Group members also have an individual budget. Raising one ceiling leaves
the others unchanged. Leave room for confirmations in private chats. The
socket, admission workers and public chat each have independent sliding
windows using `connection_requests_per_minute`. See the [queue counters](operations.md#request-limits-and-queues).

### Private invitation references

A contact can use `!invite list` to retrieve pending references for the
current connection. The bounded owner index exists only in memory.
After restart or eviction, use the [local CLI](../reference/cli.md)
to check outstanding reservations. An unanswered request can reserve
a slot. Inspect the list before issuing another invitation.

## Source archives

The `source_enabled` setting in `[bot]` defaults to true. Disable it and
restart to return a link in private chats and remain silent in groups.
See [source archives and XFTP cleanup](source.md) for aliases, budgets,
destination checks and corresponding source obligations.

## Group conversations

Consult the [command and permission matrix](../user-guide/chat-commands.md)
for chat examples, QR codes and authority checks. Group replies stay in
the original conversation. SimpleX does not provide a separate expiring
group URL through this controller.

The `link` command switch and its
per-chat overrides also apply to participant requests in private chats.
Ordinary groups default to Member and also allow Observer. Channels default
to Observer. Contributor cannot be guaranteed by the relay API. See
[invitation roles](operations.md#invitation-roles) for the required
membership binding, mixed audiences and administrative changes.

In an existing private chat, IANUS checks every shared group linked by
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
