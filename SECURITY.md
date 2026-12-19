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

# Security and privacy model

## Report a vulnerability

[Report a vulnerability privately](https://github.com/daviduhden/ianus/security/advisories/new)
through GitHub Private Vulnerability Reporting. From the repository, open
**Security and quality → Advisories → Report a vulnerability**. If the form is unavailable,
ask the maintainer for a private channel without describing the issue.
Keep details and fixes out of public issues, discussions, pull requests,
CI logs and artifacts until disclosure is coordinated. Report incidents
specific to an installation privately to its operator as well.

Include the Ianus commit, platform, storage backend, affected operation,
required privileges, expected behavior, observed impact and minimal steps
using disposable state and private relays. Include the Chat and MQ commit
IDs if known. Omit real identities, addresses, messages, invitation links,
QR codes, credentials, database files, connection strings and raw logs.
Share any proposed mitigation and disclosure constraints privately.

### Scope and coordination

[0.1.0.0 is unreleased](CHANGELOG.md). No supported release series has
been announced. Identify the exact revision even for reports against
`main`. Relevant areas include the controller integration, local patches,
authorization, storage, recovery, packaging and build workflows.

For triage, maintainers should confirm impact privately, identify affected
revisions and deployments, evaluate workarounds and verify a fix on the
affected backends. Coordinate timing and attribution with the reporter.
For upstream defects, use the dependency maintainer's private process
and coordinate any Ianus mitigation before disclosure. Include the exact
upstream revisions and account for local patches.

See [published advisories](https://github.com/daviduhden/ianus/security/advisories)
and the [maintainer procedure](docs/github-security.md).

## Deployment trust

The service trusts its host kernel, dedicated account, deployment administrator,
selected client libraries, configured credential source, and directory parents.
The TOML file must belong to root or the effective service user and must
deny group and other write access. Ianus checks the ancestor directories and configuration symlink chain.
The directories immediately containing configuration and credentials must
exclude group and other write access. The public address is intentionally shareable. The database key, server
passwords, chat stores, contact list and local socket are private. Separate
the daemon account from Tor and from any untrusted software. A process with the
daemon UID or root privileges can obtain private data and administer the gateway.

## Server and proxy boundaries

The reviewed SimpleX Chat controller accepts separate lists of SMP and XFTP
servers. Both must be nonempty. The upstream agent also processes server
addresses supplied by peers and restored from its stores. Choosing one's own
servers for queue creation alone is insufficient to restrict outbound traffic.
Ianus checks its own invitation listeners and issued links against the configured
SMP identity. A peer can choose a different server for a reply queue or for
an invitation it sends to Ianus. The peer's relay can see connections from
Ianus. Operators should independently restrict access to internal networks
and metadata endpoints, including through DNS resolution and SOCKS.
Direct operation permits DNS and
discloses the host IP to a relay. With SOCKS enabled, the configured listener
is numeric, SOCKS applies to all transport hosts, and the SOCKS branch supplies
hostnames to the proxy. The reviewed connection path contains no direct retry
after a SOCKS failure. SMP relay forwarding and its direct fallback are
disabled. Tor requires a separately administered SOCKS listener. A SOCKS proxy
can observe destinations and traffic timing; SOCKS alone does not provide
anonymity. A relay DNS name can resolve to a different IP, which
receives a connection attempt before the TLS pin can be checked.

In strict mode, exporting a restored permanent address also checks each queue
against the configured SMP relays. If a former relay is no longer authorized,
Ianus suspends admissions through that address. The stored link can be
re-enabled by restoring the appropriate policy and restarting, or explicitly
revoked and replaced. Copies of links previously shared with peers remain
outside the gateway's control.

For Tor-only Linux operation, review contrib/nftables/ianus-tor.nft. Configure
the numeric listener first and load the rule before starting the service,
including at boot. The example permits the ianus UID only a TCP connection to
127.0.0.1:9050 on lo; all other IP output, including IPv6 and ordinary DNS, is
rejected. It does not configure Tor or its exit policy. Sites running a
transparent proxy, a shared UID, container networking or a local DNS resolver
reachable over AF_UNIX need a separate review. The installer does not change
host firewall policy. The optional contrib/systemd/tor-only.conf orders startup
after nftables.service and binds Ianus to its lifetime. On systems with
cgroup BPF support it also restricts IP traffic to 127.0.0.1. The nftables
rule still supplies the TCP port check. Verify the rule is actually loaded
and the target supports cgroup IP filtering. An active firewall service
alone does not prove which rules are installed. Onion services avoid exit relay exposure. A destination,
host owner or network observer may still correlate users through content,
arrival time, profile reuse and other behavior.

## Public source downloads

A permitted `/source` request can cause an outbound HTTPS connection to
`codeload.github.com`. GitHub can observe timing and the direct or proxy
exit address. The download uses a fixed public repository and branch.
With SOCKS enabled curl resolves the host through the proxy, uses fresh
isolation credentials when configured and does not retry directly.
The helper inherits a fixed executable search path without service
credentials or proxy environment overrides. Disable this endpoint with
`bot.source_enabled = false` if the site's network policy forbids it.

The helper accepts up to 8 MiB of ZIP data, 4096 entries, 32 MiB of
expanded file content and an 8 MiB output. It copies regular files into
a private fresh tree, rejects traversal and links, and never executes the
download. Reserve extra space for metadata and XFTP work. The PAX archive
uses numeric UID and GID zero, omits owner names and drops access and
change times. File modification times can still reveal preparation time.
The downloaded code is public and mutable. It has no build attestation.

Ianus never accepts a chat-supplied URL, filename or archive option.
The rate gate is independent of `/link`. The worker revalidates the
request and the current conversation under the guarded send path.
An uncertain send is never retried automatically. Cleanup checks the
active user's exact source path in the agent store about once a minute
and before new downloads. Preserve pending jobs on restart. Incoming
files remain outside the command protocol.

## State, messages and abuse

The [PostgreSQL build](docs/postgresql.md) trusts the database server,
its administrators and its backups with the Chat, MQ and link registry schemas. SQLCipher
does not protect these schemas. Keep the connection credential private.
Database traffic uses libpq independently of the SimpleX proxy. Prefer a
local Unix socket. Never enable SQL or parameter logging for these stores.
Keep the local binding and markers with the three-schema backup.
Older PostgreSQL deployments also need their original local link archive.

In SQLite builds the link registry defaults to plaintext SQLite even with encrypted identity
stores. Anyone able to read that file can recover active bearer links.
For new installations, `storage.encrypt_links = true` selects SQLCipher
with an independent `links-key`. The running service still has access to
all three databases. Keep query tracing disabled to avoid exposing keys.
Protect the service directory and backups with filesystem permissions and disk encryption.
The registry records only URIs. The official stores also contain the contact,
group and connection state required by the protocol.

SQLCipher protects both identity stores when enabled. The process and its
dependencies handle plaintext while running. Haskell's runtime, allocator,
swap, backups and crash dumps require host protections. The unit disables core
dumps. Secure erasure from SSDs, snapshots, journals and the Haskell heap is
not established. On startup the established-state marker and any remaining SQLite companion
files provide evidence of prior initialization. An issued-address marker also
survives revocation and identifies a prefix that previously had an address. An incomplete pair requires
a consistent restore. Loss of the entire directory, including markers, can
still look like a first installation. For SQLite set
`storage.require_existing_identity = true` to refuse a fresh directory
during `run`. Only use `init` after verifying the intended storage mount.
Keep offline backups separately.
An encrypted startup checks the linked SQLite library for a SQLCipher
version before opening either store. Ordinary SQLite silently accepts an
unknown key pragma. This guard catches that build error.
The database credential is provided as a file, never a command
line option; the agent may persist authenticated server URIs in its encrypted
store. Do not select plaintext storage for sensitive deployments.

The controller can store incoming chat items before the application sees an
event. Startup caps account and chat item retention with storage.retention_seconds
(1 to 3600 seconds, default 3600), including on restored profiles. It preserves shorter positive settings and
removes per-chat overrides that disable expiry. The default upstream cleanup interval is 30 minutes. Item expiry is
asynchronous and excludes some upstream item types.
The gateway disables automatic file acceptance and drains event payloads
without recording them in application logs. Revocation queues remote deletion at the relay. Pending rows can
outlive the deleted link; admission filters by the current link.
Expiration depends on upstream cleanup and does not erase backups,
SQLite free pages or messages kept by peers. The built-in SimpleX team
contact card is local profile data; its creation establishes no connection.
A site avatar and description become public. Supply trusted, small local
images. Ianus reads up to 3 MiB from a verified regular file and limits
both dimensions to 2048 pixels before decoding it. Decoding still allocates
native buffers. The process memory limit covers concurrent runtime allocations.

Automatic acceptance, manual acceptance and outgoing invitation creation share
a rolling one-minute limit. An attempt that reaches the controller consumes
rate capacity even if the controller later fails. An eligible automatic
request can wait for a rate slot. When active contacts and outstanding
invitations exhaust the contact limit, the worker can reject incoming
requests. Restarting clears the rate window. Outstanding invitations still
reserve contact slots until consumed or revoked. A single worker and bounded control frames limit concurrent
application work. The upstream agent creates its own threads, stores requests
before Ianus can reject them and can consume resources under a flood. Contact
and pending limits are admission policy, not physical quotas or guarantees
against denial of service. Apply independent filesystem quotas, cgroup limits
and relay-side abuse controls. Quotas must include migration backups.

Lifecycle log records have fixed text. During controller operations upstream
stdout and stderr are redirected. Command failures are reported without raw
upstream exception strings. Administrator-issued exports, stdout redirection,
shell history, systemd failures, operating-system audit records, the proxy and
relay logs are other disclosure channels. Administrative message text placed
on the command line can also enter shell history or the process list. Use
the file-input form and restrict access to the source file.

One-time invitation links are bearer secrets. Issuing one reserves an
outbound connection and preauthorizes the recipient. Protect terminal output,
QR files, shell redirection and the encrypted store accordingly. The pending
inventory only discloses local reservation IDs. Each advertised SMP queue
must agree with the configured invitation host policy, including its relay
key and effective port. Relay aliases in a link are visible to its recipient,
even when the two clients use different routes to reach that relay.

## Hardening and residual risk

The systemd unit confines privileged operations, namespaces, devices and
persistent writes. It permits AF_UNIX for local control/notification and
AF_INET/AF_INET6 for transport. It permits normal thread creation, signals and
file locking; it does not apply an unverified syscall filter or executable-memory
restriction to GHC or native image and crypto code. ProtectClock restricts clock
changes while allowing monotonic and wall-clock reads. StateDirectory and
RuntimeDirectory are writable under ProtectSystem=strict. ConfigurationDirectory
is intentionally omitted. The administrator owns the TOML, key sources and
avatar directory. The daemon needs read access. CPUQuota limits sustained
CPU consumption without filtering runtime or native-library system calls. Test these assumptions
with the actual compiler, distribution and LSM. The AppArmor profile is a
candidate for the documented Debian layout. It permits the stock profile image
filenames. Use a local override for a custom
state, runtime, credential or approved avatar path. Validate denial logs before
production. No watchdog, app-level disk quota, mandatory Tor daemon, push token,
analytics, public admin listener or external QR service is configured.

The initial source is a static candidate. Connection capture, relay outage,
DNS behavior, crash recovery and end-to-end cryptographic interoperability
require an isolated, authorized test. See [validation](docs/validation.md).


## Group invitation links

A group link is a reusable admission capability. Keep exported text, QR images
and backups private until the administrator intends to distribute them.
By default Ianus joins eligible group invitations received by its identity.
A contact admitted through the public address can invite Ianus. Joining can
disclose the bot's profile and membership to other participants, who may
store messages independently. Incoming invitations consume resources before
Ianus can inspect them. Provision filesystem and memory limits and use a
dedicated identity. Set `group.enabled = false` for direct-only deployments;
when upgrading older configurations, omission enables group management.
Direct-only startup still checks for existing group state. Switching the
configuration does not leave groups or remove their connections.

The join worker accepts structurally valid invitations from peers using other SMP relays. The optional local `group.id` restricts the invitations it joins
and the groups for which it manages links. Joining a group and admitting
others through its link are separate operations. The latter requires an
active local administrator or owner role and a permitted link. The bot
creates a member-role link for an eligible group that lacks one. Discovery
is asynchronous. Losing the role prevents subsequent export and admission
through the Ianus hook; there is no promise that an already shared URI
disappears from recipients' devices. Stopping Ianus suspends its processing
and preserves the durable link.

One configured SMP relay and one configured XFTP server constrain Ianus's
selection for its own queues and uploads. A group's reusable link advertises the SMP queues.
Members select their own infrastructure for their queues. The admission
rate window is local to this process. Link admission reserves capacity
conservatively, and aborted joins can consume capacity until restart.
Account-level member counts include persisted membership records. Resource
limits remain necessary for incoming traffic and traffic from other group
administrators. When the Ianus membership hook refuses a request, the
subscriber discards the agent invitation without creating a rejection member
or sending a rejection message. The remote requester may see no response.


The Tor systemd drop-in also masks the usual systemd-resolved, nscd and SSSD
Unix endpoints so those brokers cannot bypass UID-based IP filtering on a
standard Debian deployment. Inventory additional site-specific broker sockets.
The nftables allow and reject counters can be inspected separately during
validation. Direct-mode contact welcome text is disabled in group mode,
including when reconciling an address imported from a direct-mode instance.

The Unix control protocol also checks kernel peer credentials in both
directions. The daemon accepts its service UID and root. Before sending a
command the CLI checks that the peer UID owns the private runtime directory.
An unavailable peer identity fails closed. Linux and OpenBSD need native
credential and socket-cleanup tests. AppArmor explicitly denies packet and
raw IP sockets. The daemon still needs ordinary TCP and Unix sockets.

### Remote operator boundary

See [operator grants](docs/bot-config.md#authorize-a-remote-operator).
A compromised operator account can exercise its permissions. Grant only
what is needed. The daemon requires a local opt-in and a live contact
binding for global privileges. Group commands cannot exercise operator
permissions. Grant changes and remote operations share a serial gate. A
private socket pair enforces peer credentials, framing, command equality
and readiness independently of the CLI listener. The peer UID identifies
the local adapter. Chat authorization depends on the original delivered
item, user, connection, grants and revalidation after the handshake.

Commands and responses may be visible on recipient devices and retained
in SimpleX stores. Never send secrets. The session keeps bounded grants,
single-use challenges, navigation state, personal invitation references,
language choices and category counters in memory. An outstanding challenge
can retain command text until consumption, cancellation or expiry cleanup.
Neither contact names nor request bodies enter audit totals.

### Resource exhaustion

`limits.connection_requests_per_minute` sets independent sliding-minute
budgets. The private control socket charges each accepted connection before
reading the request, including reads, malformed requests and abandoned
handshakes. Remote chat traffic cannot spend the operator's control budget.
Public chat commands share a global budget and a configurable per-conversation budget
(`limits.public_per_conversation_per_minute`, default 3). The event reader enforces
both bounds before queueing work. A separate bounded window charges each
group member before the shared budget. Rate-limited messages receive no
reply. The limits reset when the process restarts.

Contact overflow cleanup has a separate budget. Group joins are charged
before the membership and queue inspection. Only one group-link admission
inspection can run at a time; overlapping attempts are declined. Background
scans coalesce event notifications and pause between passes.

The systemd unit sets a 768 MiB memory pressure threshold, a 1 GiB memory
ceiling and a zero swap allowance on systems with the corresponding cgroup
controllers. Upstream SimpleX still receives and may store traffic before
Ianus sees it. Configure a filesystem quota or dedicated volume for the
entire state directory, including journals and the identity databases.
The link registry size limit protects only its own main file.


### Public command freshness

Commands are case-sensitive, standalone text. Outer whitespace, quotes,
forwards, edits, attachments and scoped group conversations are ineligible.
Group replies contain only the verified group invitation (text or QR) or
the requested source archive. Address and personal invitation requests
require a direct chat and a fresh check of the contact's shared groups.
A restricted group requires moderator, administrator or owner status.
The decision uses local membership data. It cannot identify an unrelated
incognito profile, anticipate undelivered role changes or recall links
already shared. Revoke exposed capabilities explicitly.

Group links grant access to anyone holding a copy. Changing a listener from
Observer to Member also upgrades old copies, including those in history.
Revoke it explicitly and create a fresh link before expanding the audience
if earlier recipients must keep read-only access. Ianus suppresses Member
broadcasts when the local roster includes observers. A private request
requires a unique active membership linked by contact ID. Channel relay
admission is outside the ordinary group admission hook. See
[invitation roles](docs/administration.md#invitation-roles).

The bot accepts `/link` and the older `!link` spelling in the main group chat
and `!invite` in an admitted direct chat. Both group spellings consume the
same conversation budget. Work can be dropped when a queue fills, the
request expires, or authorization becomes uncertain. A participant can send a
fresh command. An uncertain reply never triggers automatic delivery to another
conversation.

The reviewed controller and agent allocate bounded internal queues from
`tbqSize` (observed default 1024). Their entries are events and may contain several
items. Ianus examines at most 32 items per new-item event. These limits
bound queued entries, not the total bytes in upstream storage or transport
buffers. A working egress policy and a quota on the entire state volume
remain deployment requirements for strict network and disk isolation.

## Upstream trust

The [daily updater](docs/dependencies.md#daily-updates) tests upstream
`master` commits on disposable runners with read-only repository access.
A separate writer updates only `simplex.lock` after both builds pass.
Passing tests cannot establish the trustworthiness of new upstream code.
Retain `vendor/current/sources.lock` with the
build. Review the selected code and native dependencies before deployment,
including worker startup, queue bounds, public reply authorization, transport,
credential handling and schema migrations. Earlier observations about these
paths can become stale on the next preparation. See the
[dependency checklist](docs/dependencies.md).
