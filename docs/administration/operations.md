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

# Local administration

Use the [local CLI](../reference/cli.md) as the service UID. Daemon commands use
the private Unix socket at `/run/ianus/control.sock`. Only the daemon opens
the live databases. Keep the CLI and daemon at the same revision. For
another instance, place `--runtime-dir DIR` before the command.
See [troubleshooting](troubleshooting.md) for failed checks.

Use the local ID from the relevant listing in place of each example ID.
Treat commands with `--yes` as separate decisions. For file input, use a
trusted private directory and a mode-0600 file readable by the CLI user.
Keep QR and text exports private. For example, from a private directory
as the service user, export a group link with

    (umask 077; set -C; ianus group link 42 --qr > group-42.pbm)

The shell opens the file before running the client. Check the exit status
and discard incomplete output after an error. Recheck the relevant listing
before retrying a mutation.

## Private inspection

| Task | Local CLI after `ianus` | Direct message | Group |
|---|---|---|---|
| Inspect availability | `status` | `/status` | Silent |
| Read queue metrics | `diagnostics` | Local only | Silent |
| Inspect command policy | `group permissions ID` | `/permissions` for general guidance | `/permissions` for general guidance |
| Inspect listener | `group link-info ID` | `/group link-info ID` with `groups.read` | Silent |
| Request an invitation | `group link ID [ROLE]` | `/link ID [ROLE]` with linked membership | `/link [ROLE]` under audience policy |
| Change all holders' role | `group set-link-role ID ROLE --yes` | `/group set-link-role ID ROLE` with `groups.manage`, linked manager and confirmation | Silent |
| Revoke local listener | `group revoke-link ID --yes` | `/group revoke-link ID` with `groups.manage` and confirmation | Silent |

`group link-info` requires Ianus to manage the selected chat. It returns
`chat_type`, `link_state` and `join_role` without issuing or exporting a
capability. JSON also includes `group_id` as a string. Treat `unknown` as
insufficient evidence. A failed export inspection can coexist with a
revocable listener. Revocation checks the configured listener, local user,
membership, role and URI even if the full roster exceeds the export budget.

Use `ianus --json diagnostics` for schema version 1. The regular and light
queue depths count waiting jobs. `member_per_minute` is the configured
ceiling and `member_denied` counts refusals at that gate. Source flags
`source_queued` and `source_busy` are 0 or 1. `source_denied` counts cooldown
and queue refusals, worker errors and cleanup timeouts. `personal_revoked` and `personal_unconfirmed` count
personal revocation submissions separately from delegated operator audit.
`postgres_probe_age_seconds` measures monotonic time since registry startup
or the last successful probe and is always zero on SQLite. Counts reset at
restart. See [request limits and queues](#request-limits-and-queues) for health counters.

## Profile ownership

The [public profile guide](profile.md) lists the managed fields,
input limits and update procedure. An interactive edit changes the saved
profile immediately. A restart or `ianus profile update --yes` reapplies
the daemon's TOML values. Inspect the active profile before retrying an
interrupted change.

## Permanent contact address

Use `ianus address` or `ianus address --qr` privately. This capability
allows repeated contact requests. A fresh identity creates its first
address at initialization. Keep it separate from group admission links
and single-use invitations. Review the [broadcast policy](configuration.md#group-command-policy)
before enabling group access.

- `ianus address revoke --yes` suspends address-based enrollment. Existing
  contacts and independent invitations remain. The revocation marker
  survives a restart. Requests in chat cannot recreate the address.
- `ianus address regenerate --yes` replaces the address. Check the
  resulting address privately before sharing it. Manage previously
  exported copies as exposed capabilities.
- If an imported identity has no address, verify the backup and its
  markers before deciding whether a new address is appropriate. Missing
  or unauthorized listeners require [operator review](troubleshooting.md#address-unavailable).

## Group invitation links

Group operation is enabled by default, including in configurations that omit
`[group]`. Configure exactly one SMP relay and one XFTP relay and keep
`network.strict_servers = true`. Multiple clearnet/onion aliases in a single
server URI still identify one server. Existing deployments that require
direct-contact-only operation should explicitly set `[group]` with
`enabled = false` before upgrading.

On a fresh identity, export `ianus address` and give that personal contact
address to the group administrator. After establishing contact, the administrator
invites Ianus using the normal SimpleX group invitation. Ianus joins eligible
ordinary groups automatically when automatic joining is enabled. Once its local membership is active and has
the administrator or owner role, the daemon looks up its existing group link.
For a first issuance, the daemon records its intent and creates a reusable
link granting the member role only after the store confirms its absence. A promotion can take effect while Ianus is running.
The optional `group.id` limits management to one local group ID.

Use `ianus group list` to see eligible local IDs. Continue a full page with
`ianus group list --after ID`. Use `ianus group link ID` to export the native
link, or `ianus group link ID --qr` for the QR code. You may omit the ID when
the selection is unambiguous. These commands read the current state. Repeated
exports do not rotate the link. Treat the link and QR as admission capabilities.
Stopping the daemon interrupts its processing of new requests. The stored
link persists for reuse on restart. Other participants control their own
infrastructure. Ianus can contact their relays to accept invitations and send replies.
An operating-system egress filter can still restrict those connections.
XFTP is the configured file server and does not appear in the group invitation.

The one-shot `ianus init` uses upstream create-only subscriptions and skips
the Ianus admission and link workers. Only `run` owns the runtime lock. Normal subscriptions and reconciliation
start with `ianus run`. Initialization can still contact the configured SMP
server to create a fresh personal address.

### Status, admission and recovery

`group list` lists groups with a qualifying membership. Use `ianus group
status ID` (or `group show ID`) for the effective state. Listing a group
does not by itself establish that its link is available.

| Observed state | Operator action |
|---|---|
| `invited`, `joining` | Allow the worker to proceed or inspect the pending invitation. |
| `member` | Wait for an administrator or owner role before requesting a link. This state also covers demotion to an ordinary role. |
| `link-missing` | A first issuance is eligible. The worker must check local group connections before creating it. |
| `link-available` | Export the native URI or QR. The answer represents a local observation, not a remote delivery receipt. |
| `link-missing-after-issue` | Check backups, prior operations and the authorized SMP server. An earlier creation may have reached the agent or the local link may have been deleted. |
| `link-unavailable`, `unknown`, `policy-violation` | Check the selected group, connection state, pins, queues and inspection budget. Export remains closed. |
| `unsupported-group`, `invitation-rejected`, `left`, `removed`, `deleted`, `absent` | Inspect the account and membership. A missing row does not establish how or when it disappeared. |

Set `group.auto_accept = false` for manual review. List the pending IDs with
`ianus group invitations`, then use `ianus group accept ID` or `ianus group
reject ID --yes`. Rejection deletes the unjoined local invitation chat.
`ianus group leave ID --yes` invokes SimpleX's leave operation, which also
removes this identity's own group link. The service never leaves a group
automatically because some queues are unknown or a relay is offline.

`ianus group reconcile ID --yes` authorizes another creation attempt if the
official store has no link and policy permits it. Use this after investigating
a missing previously issued link. Local state cannot prove whether an
unacknowledged remote connection still exists. Other administrators hold
their own links. Losing a role stops local export and admission, but cannot
erase a URI already distributed to a recipient.

`limits.max_groups` bounds new joins independently of the direct-contact cap.
`limits.max_pending_group_invitations` suspends automatic joins when the
review backlog exceeds the cap. Operators can still inspect and reject
pending rows. `limits.max_group_connections` bounds the locally visible
member and link connections counted for each group. Missing listener queues,
excessive fanout or an incomplete check suspend issuance and export.
Revocation checks the local listener separately so a large membership
alone cannot prevent removal. A group
with an authorized link can still contain participants whose connections
to one another are invisible to Ianus.

### Invitation roles

| Chat | Default | Other requests |
|---|---|---|
| Ordinary group | Member can post | Observer can read without posting |
| Relay channel | Observer can read without posting | Contributor can post, but the reviewed relay API cannot issue that guarantee |

Send `/link`, `/link member` or `/link observer --qr` as a new message.
The same arguments work with `!link` and `!group link`. A group command
always targets its own conversation. Invalid roles are ignored. An authorized
request for a different join role can receive a brief explanation without
the link. Use `/help link` for guidance. Admin, Owner,
Moderator and unknown roles are never valid invitation roles.

For a private reply, ask the operator for the numeric ID shown by
`ianus group list` on **Ianus's account**. Send `/link 42 member` for a
group or `/channel link 42 observer` for a channel. Omit the role to use
the default. Both forms accept a trailing `--qr`. The ID only selects
the chat. SimpleX must already link that direct contact to exactly one
active, unrestricted membership there. A matching name or a separate
incognito identity cannot establish this binding. Ianus never initiates
a DM in response to a group request.

Observers can request only Observer. A Member link is withheld from the
whole conversation when the local roster includes observers or an unknown
reader role. Eligible members can use the private form instead. These
checks reflect the local store. They cannot recall copies, prevent
forwarding or predict which messages a later joiner will see in history.

The local bot must be an active admin or owner. The SimpleX store has one
listener per local group ID. Other identities may hold separate links.
A first automatic issuance for an ordinary group uses Member. A group admin or owner may request
Observer first if there is no listener or prior attempt. Once a listener
exists, even the default request must match its role. Reads never switch
it. A revoked or uncertain listener still requires explicit recovery.

    ianus group link 42 observer
    ianus group set-link-role 42 observer --yes
    ianus group link 42 observer --qr

The first command reads only. The second explicitly creates a missing
ordinary group link or changes the existing listener in place. **Every
copy retains the same URI and grants the new role on future joins.**
Existing participants keep their roles. To avoid upgrading old copies,
revoke the link first, verify the result and explicitly issue a replacement.
Check status after an uncertain result. Never retry a mutation blindly.
Remote operators need `groups.manage` and linked membership for export.
`/group set-link-role 42 observer` additionally requires an active admin
or owner membership and a private confirmation. It checks the original
link and role again before changing them.

#### Channel limits and upgrades

The [selected SimpleX Chat revision](../../simplex.lock) creates the signed channel link with `APINewPublicGroup`. Ianus recognizes
`GTChannel` with relays enabled. It exports only the existing local
`CCTChannel` short link when the public profile, listener, token, Observer
role, local subscriber configuration and pinned server checks agree.
An admin without the local listener cannot export through Ianus. A missing
pin or incomplete local queue information also prevents export.

The channel roster calls a posting Member a Contributor. Each relay uses
its own subscription listener in `memberJoinRequestViaRelay`. Ianus cannot
attest a remote relay's settings. Only an admin or owner may request
`/channel link 42 contributor` privately, and even that request is refused
because a local role change cannot provision Contributor access across
relays. Ianus never creates, changes or revokes the channel root, posts
Contributor links or promotes a subscriber after joining.

SimpleX treats a missing legacy group role as Member. For an existing
Observer listener in an ordinary group use the explicit role. Each export
reads live state again after restart or reconnection. Incoming invitations,
joins and role changes wake background workers. Repeated notifications
coalesce and periodic scans recover missed events.

## One-time invitations and relay addresses

Use the reusable address for open enrollment. To invite one person privately,
in direct-contact mode, generate a fresh SimpleX invitation and send it to that
person over a trusted channel. Whoever receives the link can attempt to use
it. Each invocation below creates a separate invitation.

    ianus invitation create
    ianus invitation create --qr

The second form displays a QR code on a terminal or writes a PBM image when
redirected. A recipient opens the link in a SimpleX client. The link encodes
the SMP queue and its relay aliases. Its outer URI scheme does not determine
whether the client connects over clearnet or Tor.

Issuing an invitation authorizes that one direct connection, including when
automatic acceptance on the permanent address is disabled. The permanent
address's welcome message applies only to its own admission path. Revoking
the permanent address and revoking a one-time invitation are separate actions.

List outstanding IDs with `ianus invitation list`. To cancel an unused
invitation run `ianus invitation revoke ID --yes`. The list omits the private
links. If creation loses its acknowledgment, or QR rendering fails, inspect
the list before issuing another invitation. Each outstanding invitation
reserves a contact slot, and creation shares the configured admission rate
limit. The outgoing inventory is capped at `limits.max_pending_requests`
independently of pending requests on the permanent address.

The inventory can include `pending-unsent` when preparation of a private
`!invite` reply failed before submission or `pending-uncertain` when the send
outcome is unknown. These annotations are bounded and last only for this
daemon session. A plain `pending` row carries no delivery guarantee.
Reservations remain in the official store across restarts until consumed
or explicitly revoked. Never automatically reissue an uncertain invitation.

Set `network.invitation_hosts` to describe which aliases each configured SMP
relay must advertise for new invitations.

| Value | Required across the combined SMP aliases |
|---|---|
| `auto` (default) | Any supported host or combination |
| `clearnet` | At least one public-network hostname or IP address |
| `onion` | At least one v3 onion hostname |
| `dual` | Both kinds for the same relay, queue, port and certificate fingerprint |

For example, the following are URI shapes. Replace the angle-bracketed parts
with the actual CA fingerprint and the relay operator's v3 onion hostname.

    smp://<PIN>@smp.example.org
    smp://<PIN>@<V3-HOST>.onion
    smp://<PIN>@smp.example.org,<V3-HOST>.onion

For either protocol, aliases can share a comma-separated URI or appear in
separate TOML array entries. Ianus combines entries with the same CA pin and
effective port in configuration order. Authentication must agree, hosts must
be distinct, and the combined Ianus limit is two hosts for SMP
and eight for XFTP. The invitation host policy applies to the combined SMP
relay. It preserves all advertised aliases. To advertise only an onion
address, supply only that alias in the SMP URI.
A configuration change cannot rewrite invitations already issued.

XFTP is configured independently and does not determine which SMP aliases an
invitation contains. An onion-only SMP or XFTP relay needs a Tor-capable
SOCKS5 proxy on the Ianus side. With the proxy enabled, Ianus prefers an
onion alias when available and routes clearnet-only destinations through the
proxy too. With the proxy disabled, Ianus requires a clearnet alias. On a
dual-address relay Ianus and the recipient can use different networks to
reach the same queue. Other relays used later by either peer and network
reachability still affect whether the conversation works.

## Private conversations

The CLI message commands below require direct-contact mode. Contact
administration also applies to bootstrap contacts in group mode.

    ianus contacts pending
    ianus contacts accept 7
    ianus contacts reject 9 --yes
    ianus contacts list
    ianus contacts list --after 42
    ianus contacts show 42
    ianus message send 42 --file message.txt
    ianus message recent 42
    ianus contacts remove 42 --yes

Use the request ID from the pending list to admit or reject a request. Use the
contact ID from the active list to read or send messages or remove a contact.
The two ID spaces can contain the same decimal number. Each listing returns
up to 256 rows in ascending ID order. Pass the last ID as `--after ID` to
the same list for the next page. Listings taken at different times can change.

A send targets one direct chat and contains one plain text message of up to
4096 UTF-8 bytes. A successful response means submission to the controller.
If acknowledgment is lost, delivery is uncertain. Automatic retry could
duplicate the message. Inline message arguments can appear in process lists
or shell history. Use a private file for sensitive text. The CLI reads text
files locally and the daemon reads avatar files. Text and avatar inputs
must meet Ianus's regular-file ownership and path checks.

Recent history is a bounded view of incoming text from the selected contact.
It is subject to expiry and excludes deleted items and files. The gateway
does not forward received text to other contacts. Direct-contact blocking
and detection of a peer's incognito identity are unavailable in this model.
Deleting a contact removes its local chat and connection. A new identity
can still apply through the public address.

## Automation and protocol

    ianus --json contacts pending
    ianus --json profile show
    ianus --json health

Successful JSON replies have a numeric version and a result. Listings use
arrays containing decimal string IDs, profiles use a field object, and simple
commands return a string. Names and recent text retain the terminal-safe
escapes used by the tabular display. Check exit status before consuming
stdout. Failures produce a diagnostic on stderr and a nonzero exit status.

The client sends one UTF-8 request per connection. Before sending a mutation,
it sends a single zero byte and waits up to five seconds for a single byte
of value one. Only the daemon that accepted the connection can acknowledge
it. If the socket is still queued when the client times out, the mutation
has never been transmitted. Older clients may continue to issue reads.
Upgrade both ends to use mutations. The ASCII header
`IANUS/1 N` followed by LF declares the exact byte length of the body.
The client half-closes its write side. The daemon checks the complete
frame, capped at 64 KiB, before dispatch. A success reply carries a plus
sign, the decimal byte length, LF and its UTF-8 payload. The reply limit
is 8 MiB. The daemon services one administrative connection at a time.
A read exceeding the 110-second operation timeout returns an error.
A timed-out mutation terminates the service for supervised recovery.
A timeout during profile propagation or
message submission can leave a locally committed result. Check the effective
state before retrying. Uninterruptible native calls can delay shutdown.
Clients never negotiate by resending a mutation. An unrecognized negative
reply after sending a mutation also counts as uncertain. Inspect the active
state before any manual retry. Automatic contact admission and rejection
have a separate 110-second limit for each attempt inside the gateway lock.
An expired attempt stops the linked worker and triggers supervised recovery.
Waiting for the lock and uninterruptible native calls can take longer.

## Request limits and queues

Consult the [chat permission matrix](../user-guide/chat-commands.md) and
[configured budgets](configuration.md#remote-access-and-request-budgets).
[Latin replies](../user-guide/personality.md) have independent limits.
Within the ordinary per-minute conversation budget, Ianus accepts up to
six participant link or address requests,
two QR requests, three personal invitation creations and ten operator
requests. A QR invitation consumes both the QR and invitation budgets.
A lower configured limit still applies.

The event reader checks the broker timestamp against session start.
The worker checks the latest subscription boundary for the delivering
connection and a 60-second freshness window. Clock skew or slow delivery
can suppress a valid command. The worker rechecks the item and its sender
before dispatch. Under load a request may receive no reply. When tracking
more than 16,384 connection timestamps, Ianus advances the session boundary
and clears the timestamp table. Pending subscriptions are tracked in memory for
at most 16,384 connections, with eight relays per connection and up to 16,384
entries in a subscription event. An overflow suspends public commands until
restart. The local `ianus status` then returns `public-commands-suspended`.
Investigate connection churn or excessive fanout before restarting.

`ianus health` reports process-local counters over the private control socket.
The JSON form is `ianus --json health`. The `public_queue_depth` gauge
reports combined occupancy of eight light, 24 regular and four lower-priority
mention slots. The counters cover public commands
queued, rate limited, dropped at a full queue, expired or timed out, and
one-time invitation replies unsent, uncertain or submitted. The
`public_other_subscription` counter is a subset of expirations at dispatch
where an age-valid item predates its boundary and the latest subscription
event excluded its connection. This cannot establish causation. Do not add it again
to the expiration total. Counters reset on restart and do not provide
individual delivery receipts. See [performance checks](../development/performance.md).

## Link registry

Use `ianus --json limits status` for the running global and per-conversation
budgets. `ianus --json storage status` reports allocated, reusable, effective
limit and page size in bytes as JSON numbers, plus a `writes` state of
`enabled` or `suspended`. Both queries use the protected daemon socket. The
operator can list and explicitly revoke outstanding private invitations in
either mode, including an invitation whose reply was lost.

The [PostgreSQL build](postgresql.md) records links in the third schema.
Its quota counts the total UTF-8 bytes of distinct URIs. The socket reports
that sum as `allocated_bytes`, a one-byte accounting unit as `page_size_bytes`
and zero `reusable_bytes`. Monitor physical database usage separately.

For SQLite the registry path is `links.sqlite3` under `storage.directory`, normally
`/var/lib/ianus`. The two tables, `contact_links` and `generated_links`, each
contain one column, `uri`. A URI can occur only once across both tables.
Entries survive consumption and revocation.

The SQLite registry defaults to plaintext independently of identity encryption.
For a fresh deployment choose `storage.encrypt_links = true` with
`storage.encrypted = true` and provision [both keys](../../INSTALL.md).
The separate links-key must contain exactly 64 lowercase hexadecimal
digits with an optional final LF. Ianus uses that text as a SQLCipher
passphrase. Keep this setting and key unchanged across restarts. A profile
reload cannot change them. Deployment checks validate credential syntax
and backend availability. Only opening the existing schema tests the key.

Use the live controller to check availability. Keep the empty `links.sqlite3.established` marker with the
archive. It prevents silent recreation after the loss of the database alone.
The registry cannot reconstruct a link that was never recorded. It has
no supported live link enumeration interface.

Use `ianus group revoke-link ID --yes` to revoke the link managed by the
bot for that group. Inspect `ianus group status ID` after an interrupted
operation. An authorized operator can still revoke the link during registry
write suspension if the local listener and role can be verified and the
durable issuance marker exists or can be created. This path does not return
the URI. The listener must still use the configured SMP identity, port and known
aliases. A changed invitation host requirement or an oversized member roster
alone does not block removal. Restore the authorized relay configuration
under the operator's egress policy if its identity has changed.
A recorded issuance prevents automatic replacement. Explicit
reconciliation authorizes a new attempt. A role change can stop future
distribution while previously distributed invitations remain usable.

Set `storage.link_registry_max_bytes` to change the default of 1,000,000,000
bytes. SQLite rounds down to whole pages. New links must be recorded before
delivery. A storage write failure such as a full disk suspends new issuance
for the lifetime of the process. Inspect `ianus storage status`, correct the
underlying storage issue, and restart to clear the suspension. For an
exhausted registry file, increase the configured limit first. Previously
recorded URIs can still be checked during suspension. Keep the existing
archive so consumed or revoked URIs remain protected against reuse.
On SQLite the limit covers the main registry file. Budget separately for SQLite's
temporary rollback journal, the two SimpleX identity databases and backups.
