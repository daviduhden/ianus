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

# Command-line reference

Run administrative commands on the host that runs IANUS. For commands
you can send in SimpleX Chat, see the [participant guide](../user-guide/getting-started.md).

```text
ianus [--config FILE] [--runtime-dir DIR] [--json] COMMAND [ARGUMENT ...]
```

Use `ianus help` for the index, `ianus group --help` or `ianus help group`
for one category, and `ianus help chat` for the chat catalogs. The local
catalog includes operator commands for reference. Seeing them grants no
privileges. Both `operator` and `operators` select the local grant manager.

## Select the right installation

| Option | Default | Scope |
|---|---|---|
| `--config FILE` | `/etc/ianus/ianus.toml` | Configuration checks, summary, initialization and startup |
| `--runtime-dir DIR` | `/run/ianus` | Absolute directory containing `control.sock`, also used for deployment checks and startup |
| `--json` | Off | Structured output for supported commands |

Put options before the command. Specifying a configuration file does
not select a running daemon. To inspect another instance, pass its
runtime directory. The private socket accepts the service account and
root. Treat both as having full control of the identity.

The examples use illustrative local IDs. Replace them with positive
decimal IDs from the correct list, without signs or leading zeros.
A request ID, a contact ID and a group ID can have the same digits.
A personal reference from `!invite list` in chat belongs to a separate
session and cannot be used as a CLI ID.

## Start and inspect

| Command after `ianus` | Effect |
|---|---|
| `version` | Show this executable's version and storage backend |
| `config generate` | Write the backend template to stdout |
| `config check [--deployment]`, `config validate [--deployment]` | Validate the selected file and check local prerequisites |
| `config show` | Show selected policy fields from disk |
| `init` | Initialize or reopen the identity, reconcile the profile and address, then exit |
| `run` | Open the stores and serve until shutdown |
| `status` | Check local readiness and public command suspension |
| `health`, `diagnostics` | Inspect aggregate counters, queue depths and supervision data |
| `storage status` | Check link registry capacity and write availability |
| `limits status` | Check global and conversation request budgets |

Stop the service before `init`. This operation can contact relays and
change stored state. Follow the [installation procedure](../../INSTALL.md)
for credentials, first startup and identity protection. Run only one
service for each identity.

## Inspect policy without exporting a link

```sh
ianus version
ianus --config /etc/ianus/ianus.toml config validate
ianus --json config show
ianus --json status
ianus --json health
ianus --json diagnostics
ianus --json storage status
ianus --json limits status
ianus group list
ianus group status 42
ianus --json group permissions 42
ianus group link-info 42
```

`config validate` is an alias for `config check`. Add `--deployment` under
the service identity to check directory and credential prerequisites.
`config show` reads the selected TOML file and displays an allowlist of
policy fields. It omits passwords, relay endpoints, profile text, paths
and group IDs. The daemon keeps its startup settings until restarted.
Use `group permissions ID` to see its current group command policy and
management role. An enabled command can still be refused by membership,
audience, privacy, rate, relay or storage checks.

## Groups and channels

Use `group list` for eligible local groups or `group invitations` for
pending invitations. Both accept `--after ID` to read another page.
Inspect a local group with `group status ID` or its alias `group show ID`.
Compare `group permissions ID` with `group link-info ID`. The latter
shows the current listener state and join role without disclosing its URI.

| Action after `ianus` | Effect |
|---|---|
| `group accept ID` | Request admission. This changes state immediately |
| `group reject ID --yes` | Delete a pending unjoined group chat |
| `group reconcile ID --yes` | Recheck membership and link policy, possibly provisioning a link |
| `group set-link-role ID ROLE --yes` | Create or change the ordinary group listener for **all** holders |
| `group revoke-link ID --yes` | Revoke this identity's listener |
| `group leave ID --yes` | Leave the group and remove its local listener |

Use `member` for posting or `observer` for reading. Revoke the old
listener first if previous recipients must remain unable to post.
A channel can export an existing verified Observer link only.

## Export a capability

Choose IDs from the local inventory. Keep terminal output and redirected
files private. Use a private directory, `umask 077` and shell noclobber
before exporting. A redirected QR code is a portable bitmap.

```sh
ianus group link 42
ianus group link 42 observer --qr
ianus channel link 71 --qr
ianus address
```

The role selects the expected existing listener. It cannot change admission
policy. The channel command also checks the chat type. The permanent
address is independent of every group link. In direct-contact mode,
`ianus invitation create` reserves a single-use contact invitation.
See [administration](../administration/operations.md) before changing any listener,
revoking a capability or granting access.

## Contacts, profiles and grants

The following operations use the running daemon. A final `--yes` is
required where shown. Creation, acceptance and message submission can
take effect immediately without that flag.

| Command after `ianus` | Scope |
|---|---|
| `address [--qr]` | Export the current permanent address |
| `address revoke --yes`, `address regenerate --yes` | Retire the address or replace it. Existing contacts retain their connections |
| `invitation create [--qr]` | Create a single-use invitation in direct-contact mode |
| `invitation list [--after ID]`, `invitation revoke ID --yes` | Inspect pending outbound reservations or revoke one |
| `contacts list [--after ID]`, `contacts show ID` | List or inspect active contacts |
| `contacts pending [--after ID]`, `contacts accept ID`, `contacts reject ID --yes` | Work with inbound requests |
| `contacts remove ID --yes` | Delete a contact's chat and connection. Persistent blocking is unavailable |
| `message recent ID`, `message send ID --file PATH` | Read incoming text or submit a direct message in direct-contact mode |
| `profile show`, `profile update --yes` | Inspect or reapply the configured public profile |
| `profile set-name VALUE --yes`, `profile set-biography --file PATH --yes` | Set a public profile field |
| `profile remove-biography --yes` | Clear an optional field |
| `operators list`, `operators show ID`, `operators audit` | Inspect session grants and aggregate outcomes |
| `operators add ID --role ROLE --yes`, `operators remove ID --yes` | Grant or withdraw remote access for a verified contact |

For `profile set-`, choose `name`, `full-name`, `description`, `biography`
or `image`. All except `name` have a matching `remove-` command. The CLI
reads biography and message files as UTF-8. Prefer files to inline text
in shell history and process listings. For `profile set-image` the daemon
reads the supplied path under its own permissions.

Remote access defaults off. Review the [grant matrix](../administration/configuration.md#authorize-a-remote-operator)
before assigning `observer`, `moderator`, `administrator` or an explicit
comma-separated list of permissions. Grants are temporary and do not
follow a group role.

## Source and personality

```sh
ianus --json transfers status
ianus --json source status
ianus source cleanup --dry-run
ianus source cleanup --yes
ianus --json personality status
ianus personality phrases
```

The two status commands for source transfers and the cleanup preview inspect
the same aggregate state. The daemon reports `enabled`, `busy`, `queued`,
`owned`, `pending`, `reclaimable` and `removed`. When the worker is busy,
a report can omit directory inspection and return zero counts. Try again
when idle. The cleanup command rechecks ownership and pending transfers
before removal. It never requests cancellation by a raw transfer ID.
The native cancellation operation cannot require an IANUS source path
and owner under the file lock. The CLI provides
no global file inventory or cancellation interface.

The personality report uses the running policy. The phrase list comes from
the local executable and works without a running daemon. These Latin
aphorisms are original compositions inspired by Roman mythology.

## Automation

Place `--json` before the command. Successful structured output has a numeric
`version` of 1 and a `result`. Configuration summary values and IDs are
strings. Status counters and mention limits are numbers. Binary flags in
source and personality reports are 0 or 1. The phrase catalog is an array.
Help, QR output, template generation, `init` and `run` reject `--json`.

For example, a successful `ianus --json config validate` response has
this shape. JSON field order can vary.

```json
{"version":1,"result":{"valid":true,"deployment":false}}
```

A successful `ianus --json group list` returns an array of ID strings
inside `result`. An empty list is valid. For example, a daemon with two
eligible groups might return the following.

```json
{"version":1,"result":["42","71"]}
```

## Exit status and sensitive output

Exit code **0** means the command completed. The CLI uses **1** for
handled errors, including invalid arguments, configuration failures and
rejected requests. Treat every nonzero exit as a failure. A successful
send acknowledges submission only. It cannot confirm delivery.

JSON link exports contain the actual capability. Do not copy them into logs.

Check the exit status before using stdout. Diagnostics go to stderr and
failures return a nonzero exit code. An unconfirmed change may already
have taken effect. Inspect the active state before attempting another
change. The [local protocol](../administration/operations.md#automation-and-protocol)
uses a private Unix socket, kernel peer credentials, bounded frames and a
readiness handshake for every mutation. Remote chat operators cannot invoke
local maintenance or inspect the source worker.
