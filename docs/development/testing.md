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

# Building, testing and qualifying Ianus

Qualify the default SQLite build and the optional [PostgreSQL
build](../administration/postgresql.md) separately. Use the private relay fixture for both.
Record the backend flags, data store versions and exact source lock.

## Build sequence

Use a separate clean checkout per backend. Run from the repository root
with GHC 9.14.2 and cabal-install 3.16.1.0 on PATH. See the [installation
guide](../../INSTALL.md) for native packages. The following example selects
SQLite. For PostgreSQL use `backend=postgresql` and
`project=cabal.project.postgres` together. Prepare the [disposable
cluster](../administration/postgresql.md#manual-validation) before running database tests.

```sh
set -eu
backend=sqlite
project=cabal.project
export backend project
scripts/prepare-sources.sh
cat vendor/current/sources.lock
python3 -B scripts/build-record.py guarded sh -ec '
    cabal update --project-file="$project"
    set -- --project-file="$project" --builddir=dist-newstyle --ghc-options=-Werror \
        ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
    cabal build --dry-run "$@"
    python3 -B scripts/build-record.py check-backend "$backend"
    cabal build "$@"
    python3 -B scripts/build-record.py evidence "$backend"
'
```

Save the [build inventory](build-record.md) before another Cabal invocation
can replace the plan. Retain the same project and environment for testing.
Leave `IANUS_CI_PG_SOCKET` unset outside CI. Without the hosted cluster the
PostgreSQL unit suite skips the live migration and unsigned decoder checks.
Review the hosted result before qualifying those paths.
After reopening both identity stores, the migration fixture runs the
direct and group authorization queries against missing messages. It also
checks the agent's send table with a synthetic transfer. A canceled send
during encryption must retain its input. Completion releases it, and
neither a different owner nor a different path may match the row.

```sh
python3 -B scripts/build-record.py guarded cabal test --project-file="$project" \
    --ghc-options=-Werror --test-show-details=direct ianus-unit
```

Only run the integration suite in the [private lab](#provision-a-disposable-relay-fixture).
Export `IANUS_TEST_CONFIG` with the absolute fixture path. PostgreSQL also
needs `IANUS_TEST_PG_SOCKET`. Populate the Cabal cache before isolation.

```sh
python3 -B scripts/build-record.py guarded cabal test --offline --project-file="$project" \
    --ghc-options=-Werror --test-show-details=direct ianus-integration
```

## Release qualification

For each candidate keep a private report with the Ianus SHA, both source locks,
tool versions, platform, backend, fixture size, observed results and
unexecuted cases. Run the existing integration suite on disposable stores
with the private numeric loopback relays described below. Keep all external
egress blocked. Repeat separately for PostgreSQL with the
[disposable cluster](../administration/postgresql.md#manual-validation).

| Exercise | Required observation |
|---|---|
| Empty directory, partial restore and foreign backend | Strict startup refuses each, with no new registry file or marker. Explicit init works on fresh state. |
| Change a grant, connection, membership or listener after a prompt | Confirmation fails without modifying a replacement. A second confirmation cannot replay it. |
| Restrict the roster budget to one listener | Full export fails. Explicit revocation still checks the local listener and persists across restart. |
| Private channel with Observer and linked administrator | Only verified Observer admission succeeds. No Contributor link or group error is sent. |
| Stop the proxy with direct traffic blocked | No direct retry. Check capture and firewall counters in a separate proxy lab. |
| Hold a registry lock, then disconnect the session in a disposable cluster | Observe statement refusal, write suspension on failed writes and controller shutdown on probe loss. |
| Interrupt delivery or fill the quota | No automatic retry or loss of pending reservations. Recheck under the same identity after restart. |
| Restore a sealed copy in isolation | Modified bytes, missing schemas and wrong keys fail verification or opening. Recheck identity, role and quota before enabling traffic. |

Measure repeated existing-link requests and personal invitation listings
with 0, 32, 33, 100 and 10,000 live or stale references. Record transaction
counts and p50, p95 and p99 separately. A completely stale list of 10,000
uses 79 batches of at most 128. Preserve newest-first cursors and compare
against the same fixture before claiming any latency improvement.

### Manual portability and accessibility

The automated target is ubuntu-latest. On Linux ARM64 repeat the build,
native codec and SQLCipher provider checks, Unix credential handshake,
service readiness, file permissions and clean shutdown. On OpenBSD first
verify compiler availability, rc.d and ksh syntax, directory locks and
sync, socket credentials, curl, Python with zlib and native crypto linkage.
Record unsupported primitives explicitly. Neither platform inherits a
pass from a different host. Keep these checks outside GitHub triggers.

With disposable links only, compare CLI PBM and chat QR output using a
separate offline decoder. Check quiet zones on mobile and desktop, both
themes, scaled text and screen readers. Confirm that omitting `--qr`
provides copyable text and that an oversized chat QR falls back to the
unchanged URI. Never submit invitations to an online decoder.

## Source archive qualification

Run `python3 -B scripts/test-source-archive.py` with
the [archive dependencies](../administration/source.md#download-policy). It builds a synthetic snapshot offline. Check exclusions,
PAX headers, unsafe members and SOCKS failure. The gateway integration
fixture disables GitHub requests. For end-to-end file tests use a disposable
build with the download replaced by the synthetic fixture and private
relays only. Verify direct and group destinations, denied group files,
membership changes during preparation, global and per-chat cooldowns,
an interrupted upload and cleanup after restart on both store backends.
Confirm a failed send cannot trigger another submission and incoming
attachments are ignored. Compare `ianus source cleanup --dry-run` with
`ianus source cleanup --yes`. Preserve active jobs and ambiguous paths. A legacy unmarked archive
requires a matching agent record for the same owner and path. Repeat with a canceled transfer still encrypting and a
released input. Record resident memory, swap and file usage separately.

## Manual qualification by target

The daily updater calls both backend checks. Each also supports manual
dispatch.
[Automated security checks](../security/github-security.md) do not qualify a build.
Both hosted builds cover Linux amd64 compilation and unit tests on
`ubuntu-latest`. [The shared build script](../../.github/build.sh) also checks
shell syntax, source packaging, snapshot handling, staged installation,
stale plan rejection, CLI help, the JSON phrase catalog and configuration
generation. A compiled integration suite still needs live private relays.
See [regression prevention](regression-prevention.md) for failure triage. Use the private laboratory
for native and deployment checks. No target below is qualified by this
document. For every run, record the Ianus commit, `vendor/current/sources.lock`,
OS release and kernel, architecture, toolchain, package plan, native library
versions, test counts, failures and explicit skips. Check whether separate
jobs selected the same upstream commits before comparing results.

| Target | Manual procedure | Evidence needed |
|---|---|---|
| Linux amd64 | Inspect the SQLite3/SQLCipher and PostgreSQL builds. Run the installer checks below and the private relay suite on a disposable deployment with the target kernel and service manager. | Successful executable and both test builds, passing unit and integration results, effective confinement and recovery observations. |
| Linux arm64 | Use a native machine, the matching GHC and Cabal tools and the same [build sequence](#build-sequence). Repeat the service and relay checks. | Native assembler, SQLCipher, OpenSSL, image codec and ACL results. Compare the source record and resolved plans with amd64. |
| OpenBSD | Record available GHC, Cabal and crypto provider versions before attempting the native build. Stage dependency sources as described in [INSTALL.md](../../INSTALL.md#openbsd). Review the rc.d script with target ksh. Use a disposable service UID, private state and private relays. | Record any toolchain blocker. Verify rc.d start, status, stop and restart, environment, both locks, directory synchronization, Unix peer credentials, stale-socket cleanup and shutdown during work. |

Keep failures and untested platforms visible. A hosted Ubuntu build cannot
establish service isolation on a deployment kernel. Never transfer live
identities, private URIs, chat content, credentials or packet captures to CI.

See [authenticated recovery](../administration/recovery.md) for whole-snapshot mismatch
cases and [admission measurements](performance.md) for the SQL and queue
checks. Retain the [build record](build-record.md) with the results.

## Acceptance criteria

Use one reviewed commit for all stages.

1. Dispatch `check.yml` and `check-postgres.yml`.
   Require successful compilation of both test components with warnings
   treated as errors and an explicit passing unit-suite summary for each
   backend. Record commit, tool versions, runner image version, native
   package versions and the resolved Cabal plan. Images and package mirrors
   move independently of the two upstream branches.
2. Run `ianus-integration` in the isolated private relay lab described below.
   Record one-use invitation consumption, group response scope, ordinary
   sender eligibility, bot demotion, duplicate suppression and identity
   preservation across restart. The hosted build only compiles this suite.
3. Exercise registry-full and crash recovery on disposable storage. Check
   that no new URI is delivered after a failed write, previous rows remain
   readable, and the effective page count fits the configured byte ceiling.
   Budget rollback journals separately. Inspect actual permissions of data,
   journal and backup files. Logs and test artifacts must exclude URIs.
4. In the operator's lab, measure bounded queue depth, retained memory,
   descriptor counts and refusal behavior during sustained mixed traffic.
   Check the target system's service confinement and test Tor outage
   with a controlled resolver and packet capture. Require zero unauthorized
   egress, clean termination and continued access to local administration
   during chat saturation. Repeat the native dependency build and these
   checks on arm64 before making an arm64 support claim.

## Automated coverage

| Suite | Coverage |
|---|---|
| ianus-unit / ConfigSpec | Template rejection, unsupported fields, malformed values, limits, loopback fixture guard, invitation host policies for clearnet, onion and dual relays, host selection with and without SOCKS, IPv6 authority encoding on both API generations, issued-link checks for aliases, port and CA, bounded agent queue configuration on newer MQ, separate peer transport and a failed SOCKS listener with a direct TCP sentinel |
| ianus-unit / LocalSpec | Protected real Unix socket, framing, malformed input, interprocess lock, durable revocation, terminal control characters and rolling rate window |
| ianus-unit / LoggingSpec | Redaction of linked and synchronous exception payloads, operator errors and process-control exceptions |
| ianus-unit / StoreSpec | Chat and agent migrations, identity mapping after reopen, SQLCipher headers or PostgreSQL unsigned bounds on hosted runners, backend-specific group invitation query execution, migration from pre-marker state, orphan sidecars, symlinks, multiple hard links and loss of both stores |
| ianus-unit / ProfileSpec | Avatar size, dimensions, path permissions and metadata removal |
| ianus-unit / RetrySpec | Early wake and cancellation of the MQ retry worker |
| ianus-unit / LinkRegistrySpec | Persistent URI recording, duplicate and capacity checks |
| ianus-unit / PersonalitySpec | TOML defaults and bounds, deterministic selection, history, cooldowns and rolling windows |
| ianus-unit / SourceSpec | Transfer classification, interrupted jobs, safe reconciliation and unsafe file rejection |
| ianus-unit / PublicCommandSpec | Guarded destinations, roles, scopes, quiet rejection defaults, exact command forms, subscription churn, queue saturation, pre-send cancellation, ambiguous submission and admission timeout |
| ianus-unit / SessionSpec | Ownership, pagination, connection changes, confirmation scope and source cooldowns |
| ianus-unit / CommandParitySpec | Operator command mappings, required grants and wire encoding |
| ianus-unit / QRChatSpec | Chat QR byte cap, quiet zone, whitespace guards and equivalence to CLI modules |
| ianus-unit / Main | QuickCheck comparison of the admission window to an independent timestamp-list model |
| ianus-integration / GatewaySpec | Fresh identity and reusable address, two independent peer controllers, accept/retain/reject decisions, close/reopen, revoke/rotate, live profile changes, invitation reservation and contact limits across restart, revocation and connection via a one-time invitation, last-moment rejection guard, listener-only revocation, per-store wrong-key and integrity checks |

The integration suite requires an operator-provided, already running SMP and
XFTP fixture. Use dedicated disposable loopback servers with known fingerprints.
No public presets, aliases or SOCKS listeners qualify. Supply a fixture with
`storage.encrypted=true` to exercise SQLCipher. The suite creates and deletes
temporary database prefixes and never uses `storage.directory` for its test
databases. The fixture relay may retain test queues.

### Provision a disposable relay fixture

Use a disposable Debian 13 build environment on each architecture. Install the
native build prerequisites and GHC 9.14.2 / cabal-install 3.16.1.0 as described
in [INSTALL.md](../../INSTALL.md).

```sh
sudo apt-get update
sudo apt-get install build-essential pkg-config libgmp-dev libffi-dev libnuma-dev libssl-dev zlib1g-dev ca-certificates curl git diffutils openssl iproute2
```

Follow the [build sequence](#build-sequence).
Use standalone `smp-server` and `xftp-server` from the MQ commit recorded in the source snapshot for
the fixture. The Ianus client-library build deliberately omits those executables.
With the prepared sources available, an isolated build of the two test-server
executables can use MQ's own project file and solver plan.

```sh
(
  set -e
  copy=$(mktemp -d)
  cp -R vendor/current/simplexmq "$copy/"
  cd "$copy/simplexmq"
  cabal build --project-file=cabal.project --with-compiler=ghc-9.14.2 exe:smp-server exe:xftp-server
  cabal list-bin --project-file=cabal.project --with-compiler=ghc-9.14.2 exe:smp-server
  cabal list-bin --project-file=cabal.project --with-compiler=ghc-9.14.2 exe:xftp-server
)
```

Use the printed binary paths for the following commands in the isolated
lab. Keep the temporary build copy until both servers have stopped.
Cabal artifacts in a prepared source directory can prevent later integrity
checks.
Record their hashes and versions. Run both servers and the integration suite
inside the same lab network namespace with only loopback enabled. Populate
the Cabal cache before disconnecting the lab. Confirm with `ip -brief addr`
and `ip route` that there is no non-loopback interface or default route.
The advertised address passed to `init` alone does not restrict listening.

```sh
umask 077
lab=$(mktemp -d)
export SMP_SERVER_CFG_PATH="$lab/smp" SMP_SERVER_LOG_PATH="$lab/smp-log"
export XFTP_SERVER_CFG_PATH="$lab/xftp" XFTP_SERVER_LOG_PATH="$lab/xftp-log"
mkdir -p "$SMP_SERVER_CFG_PATH" "$SMP_SERVER_LOG_PATH" "$XFTP_SERVER_CFG_PATH" "$XFTP_SERVER_LOG_PATH" "$lab/files"
smp-server init --yes --ip 127.0.0.1 --no-password --disable-web
xftp-server init --ip 127.0.0.1 --path "$lab/files" --quota 100mb
```

In the generated INI files set `[TRANSPORT].port` to `5223` in
`smp-server.ini` and `4443` in `file-server.ini`. The latter permits an
unprivileged XFTP process. Start each in a separate terminal with the same
environment and namespace.

```sh
smp-server start
# In the second terminal
xftp-server start
```

Check the numeric-loopback URIs printed by both servers against the
generated identities. Put exactly those URIs (including the XFTP port) in
a private copy of `config/ianus.toml`. Leave `group.id` unset. Set
`profile.image = ""` or use an absolute path to the checked-in avatar.
Run the integration suite using that configuration. Repeat with a second
private relay and the separate failure/egress matrix below. Preserve the plan,
binary hashes, assertions and sanitized results. Keep lab keys, databases,
private links and packet captures outside the source tree.

## Deployment tests

1. Build on a clean Debian/Kicksecure amd64 and native arm64 host with GHC 9.14.2.
   Record the resolved graph, native libraries and hashes. Exercise actual
   SQLCipher wrong-key failures on copies and verify absence of plaintext.
   Run LinkRegistrySpec with the same SQLCipher library. In a separate
   disposable deployment enable encrypt_links with a distinct credential.
   Check missing, reused and wrong credentials, wrong mode, encrypted WAL
   rejection, interrupted rollback recovery and a full archive. Verify
   both snapshot header choices against each copy. GatewaySpec disables
   registry credential lookup to isolate it from service credentials.
2. Run the provided tests with local private relays. Validate the welcome
   message at a receiving client, that an old address fails for a fresh peer
   after deletion propagates, and that accepted identities survive rotation.
3. Put the daemon and observer into isolated test networking with a controlled
   resolver, Tor/SOCKS listener and relays. Capture IPv4, IPv6 and DNS during
   cold start and an incoming address with unauthorized aliases and fingerprint.
   Drop the proxy, restart the relay and restore it. Verify no direct or local
   resolver traffic and eventual delivery when service returns. A unit test of
   endpoint selection alone cannot establish wire-level behavior.
4. Force a crash before and after each revocation-marker/store transition,
   try mismatched/corrupt stores, test offline backups and dropped network
   responses. Inspect for unexpected identity creation and stranded threads.
5. Exercise a sustained request flood, huge input/avatars, slow administrators,
   disk-full and OOM conditions on disposable data. Verify rate/backlog
   behavior, memory, disk quota and recovery. Confirm stdout/journal contain
   only permitted events.
6. On target distributions verify systemd readiness, SIGTERM/SIGINT, restart
   throttling, socket cleanup and AppArmor denials under load. Validate nftables
   counters at boot and during Tor failure. Inspect actual GHC/native needs
   before tightening syscall or executable-memory policy. Test OpenBSD rc.d and
   filesystem locking separately, including directory fsync support.
7. Only after these gates, prepare reproducible native binaries, a dependency
   notice inventory, checksums and a release review.

## Staged installation and confinement

In a disposable Linux environment as an unprivileged
user with an executable `/tmp` mount, run `sh scripts/check-install.sh` from
the repository root. It creates
a private temporary DESTDIR, invokes the packaging helpers outside the
checkout with a dummy executable, checks packaged content and modes, keeps
local configuration and avatar inodes on upgrade, and checks regular and
dangling symlinks, a FIFO, failed replacement, repeated removal and
preservation of dummy state and credential files. The
two expected negative cases print diagnostics. Require exit status zero
and the final success message. The temporary directory is removed on exit.
Separately interrupt an asset copy before its rename and verify the old
destination remains complete. Retry and compare all files with one build.

On an isolated target with disposable credentials and private relays only,
perform the following service checks separately from the staging test.

1. Inspect the installed executable and effective unit including drop-ins.
   Run `systemd-analyze verify ianus.service` on the target. Record unsupported
   directives. Check the effective UID, capability set, writable directories,
   CPU, memory, swap and task limits against the actual cgroup controllers.
2. With the reviewed AppArmor policy loaded, confirm readiness, credential
   and avatar access, both locks, registry writes and local socket access.
   Confirm that an unrelated UID cannot use the socket. Review denials
   privately, including a deliberate test with an unapproved avatar path.
3. For Tor-only operation, inspect the installed firewall after boot. Compare
   `nft list table inet ianus_tor` counters and a controlled capture at startup,
   during a proxy outage and after recovery. Expect only the configured SOCKS
   endpoint for the Ianus UID, including when a peer selects another relay.
   Check local resolver brokers separately. The proxy needs its own policy.
4. Verify clean stop removes the socket and leaves state intact. Restart
   and check that the same identity and reservations return. Record failures
   by phase, without copying private unit logs or link material.

## Group and channel fixtures

Leave `group.id` unset. The integration test selects direct or group
management explicitly for each disposable identity. Its cases cover reopening
an imported owner with a legacy NULL link role, preserving the original
Member URI and refusing a group
identity in direct-only mode. The automatic case connects a separate owner
to the bot and invites it as an ordinary member. It checks that export is
denied until promotion, compares the administrator link across restart,
and checks that demotion removes the group from the list and blocks export.
The fixture races Member and Observer reads, changes the role explicitly,
restarts and checks a new peer's actual Observer membership. For a channel
use a disposable owner with private relays. Verify the signed subscription
link, the observed role on each relay, private contact binding and refusal
of Contributor even for the owner. Repeat after reconnect, removal and
local listener loss. Never substitute a public channel for this fixture.

Before production, use separate disposable accounts to test an ordinary-member
invitation, subsequent promotion to administrator, demotion, selection among
multiple groups, and an invitation queued while the bot is offline. Confirm
that an eligible promotion creates one reusable link, that demotion prevents
further export or admission, and that stopping the service leaves the link
stable across restart. Verify repeated joins from independent peers and the
effect of cap exhaustion or local storage failure. Exercise an invitation on
a second private SMP server selected by a peer. Under a lab policy that
permits both servers, verify the peer invitation and reply can use that
second server. Separately import an Ianus-issued link whose listener uses
that server or a changed fingerprint. Require local export and admission
to be suspended without automatic replacement. Observe network traffic
independently. A rejected local export does not block all transport.

## Protocol and lifecycle regressions

- Fragment a request and a UTF-8 reply across socket reads. Check the
  declared byte count, oversized frames and EOF. Preserve precision for
  JSON identifiers above the safe integer range of JavaScript numbers.
- Verify that closing a second descriptor cannot release either process
  lock. Exercise shutdown during an admission attempt and an active retry.
  Look for detached timers and residual workers.
- Check the `LoadCredential` access ACL against the actual daemon UID.
  Reject a grant to a different UID, a group or other users. Verify
  descriptor-based attribute access on each Linux architecture.
- Test short and long chat retention overrides after reopening. Preserve
  stricter expiration policies and verify that a missing published address
  cannot silently trigger regeneration.
- Send a deliberately private fixture payload through a failing linked
  worker. Check CLI and service output for redaction and confirm that
  interrupts and cancellation still terminate the operation.

## Chat control acceptance checks

These checks require disposable identities and private
loopback relays. Keep links and messages out of transcripts. Use the
provided template with group links enabled and no group overrides for the
integration suite. GatewaySpec sets its own admission budgets and opts into
a temporary disposable operator for the grant and revocation scenario.

1. Compare `ianus help chat` with the authorized command set. Check the
   local Unix handshake on Linux and OpenBSD for both a listener and a
   socket pair. Refuse missing peer identity and every truncated frame.
2. With remote access disabled, exercise ordinary commands, then try
   operator commands privately and in a group. Confirm no mutation.
   Compare `/help`, `/help commands` and `/info` with their private `!`
   equivalents in each language. Select a multi-word action and verify
   the complete command reaches Ianus. Check the original message ID on
   the Pong quote. Confirm that arguments and codes are never quoted.
   Enable remote administration without granting a contact. Repeat.
3. Grant an observer and then an individual management permission. Remove
   the grant while a request is queued. Repeat after reconnect, contact
   replacement, role change and restart. Try confirming from another
   contact, group or connection. Edit or delete the initiating item.
   Replay, expire, replace and cancel confirmation codes.
4. Trigger concurrent group promotion and demotion during link publication,
   creation and revocation. Test both a group override and a disabled
   default. Confirm no direct conversation can request another contact's
   personal invitation and no group can name a different target.
5. Interrupt a reply after reservation. Verify the CLI still accounts for
   the reservation after restart and that the previous personal reference
   no longer works. Compare QR and textual encodings on real clients.
6. Fill each queue separately, exhaust one member's window and check
   independent local control access. Verify language fallback, pagination,
   stale cursors, notification coalescing, subscription removal and absence
   of identifiers or content in aggregate audit output.


## Chat command qualification

Use disposable private fixtures on both backends. Exercise the
[permission matrix](../user-guide/chat-commands.md) with an empty group description.
Compare `!link`, `/link member qr` and native mentions after renaming
Ianus. Verify a concurrent request cannot issue a second listener or
change its role. Remove Ianus's privileges while work is queued. Check
that no link is sent. Repeat with Observers in the audience and an
Observer channel link.

Check `!address qr` before and after restricting DMs to administrators.
Test revocation and verify that no request recreates the address.
Change a private language and verify another contact and the group
retain their settings. Test the four locales and both prefixes.

Compare a conversational mention with a typed alias, a quoted mention,
a duplicate event and a mention followed by a command. Only the first
should trigger Latin. Exhaust the independent personality budget and
confirm normal commands still work. Check `/ianus` privately with direct
mentions disabled and enabled.
