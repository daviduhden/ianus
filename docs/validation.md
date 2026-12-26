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

# Verification record and next gates

Qualify the default SQLite build and the optional [PostgreSQL
build](postgresql.md) separately. Use the private relay fixture for both.
Record the backend flags, data store versions and exact source lock.

## Release qualification

Historical records below apply only to their recorded revisions. For each
candidate keep a private report with the Ianus SHA, both source locks,
tool versions, platform, backend, fixture size, observed results and
unexecuted cases. Run the existing integration suite on disposable stores
with the private numeric loopback relays described below. Keep all external
egress blocked. Repeat separately for PostgreSQL with the
[disposable cluster](postgresql.md#manual-validation).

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
sync, socket credentials, GNU tar, gzip, Python and native crypto linkage.
Record unsupported primitives explicitly. Neither platform inherits a
pass from a different host. Keep these checks outside GitHub triggers.

With disposable links only, compare CLI PBM and chat QR output using a
separate offline decoder. Check quiet zones on mobile and desktop, both
themes, scaled text and screen readers. Confirm that omitting `--qr`
provides copyable text and that an oversized chat QR falls back to the
unchanged URI. Never submit invitations to an online decoder.

## Source archive qualification

After authorization, run `python3 -B scripts/test-source-archive.py` with
GNU tar and gzip. It builds a synthetic snapshot offline. Check exclusions,
PAX headers, unsafe members and SOCKS failure. The gateway integration
fixture disables GitHub requests. For end-to-end file tests use a disposable
build with the download replaced by the synthetic fixture and private
relays only. Verify direct and group destinations, denied group files,
membership changes during preparation, global and per-chat cooldowns,
an interrupted upload and cleanup after restart on both store backends.
Confirm a failed send cannot trigger another submission and incoming
attachments are ignored.

## Manual qualification by target

The daily updater calls both backend checks. Each also supports manual
dispatch. The knowledge check remains manual.
[Automated security checks](github-security.md) do not qualify a build.
The two hosted builds
cover Linux amd64 compilation and unit tests on `ubuntu-latest`. Use the private laboratory
for native and deployment checks. No target below is qualified by this
document. For every run, record the Ianus commit, `vendor/current/sources.lock`,
OS release and kernel, architecture, toolchain, package plan, native library
versions, test counts, failures and explicit skips. Check whether separate
jobs selected the same upstream commits before comparing results.

| Target | Manual procedure | Evidence needed |
|---|---|---|
| Linux amd64 | Inspect the SQLite3/SQLCipher and PostgreSQL builds. Run the installer checks below and the private relay suite on a disposable deployment with the target kernel and service manager. | Successful executable and both test builds, passing unit and integration results, effective confinement and recovery observations. |
| Linux arm64 | Use a native machine, the matching GHC and Cabal tools and the same [build sequence](consolidation.md#commands-reserved-for-the-authorized-dynamic-phase). Repeat the service and relay checks. | Native assembler, SQLCipher, OpenSSL, image codec and ACL results. Compare the source record and resolved plans with amd64. |
| OpenBSD | Record available GHC, Cabal and crypto provider versions before attempting the native build. Stage dependency sources as described in [INSTALL.md](../INSTALL.md#openbsd). Review the rc.d script with target ksh. Use a disposable service UID, private state and private relays. | Record any toolchain blocker. Verify rc.d start, status, stop and restart, environment, both locks, directory synchronization, Unix peer credentials, stale-socket cleanup and shutdown during work. |

Keep failures and untested platforms visible. A hosted Ubuntu build cannot
establish service isolation on a deployment kernel. Never transfer live
identities, private URIs, chat content, credentials or packet captures to CI.

See [authenticated recovery](recovery.md) for whole-snapshot mismatch
cases and [admission measurements](performance.md) for the SQL and queue
checks. Retain the [build record](build-record.md) with the results.

## Acceptance criteria

For the next authorized round use the same reviewed commit for all stages:

1. Dispatch `agent-knowledge.yml` with the reviewed base, then `check.yml`
   and `check-postgres.yml`.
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

## Tests provided for an authorized run

| Suite | Coverage |
|---|---|
| ianus-unit / ConfigSpec | Template rejection, unsupported fields, malformed values, limits, loopback fixture guard, invitation host policies for clearnet, onion and dual relays, host selection with and without SOCKS, issued-link checks for aliases, port and CA, separate peer transport; failed SOCKS listener with a direct TCP sentinel |
| ianus-unit / LocalSpec | Protected real Unix socket, framing, malformed input, interprocess lock, durable revocation, terminal control characters and rolling rate window |
| ianus-unit / LoggingSpec | Redaction of linked and synchronous exception payloads, operator errors and process-control exceptions |
| ianus-unit / StoreSpec | Chat and agent migrations, identity mapping after reopen, SQLCipher headers or PostgreSQL unsigned bounds on hosted runners, migration from pre-marker state, orphan sidecars, symlinks, multiple hard links and loss of both stores |
| ianus-unit / ProfileSpec | Avatar size, dimensions, path permissions and metadata removal |
| ianus-unit / RetrySpec | Early wake and cancellation of the MQ retry worker |
| ianus-unit / LinkRegistrySpec | Persistent URI recording, duplicate and capacity checks |
| ianus-unit / PublicCommandSpec | Guarded destinations, roles, scopes, quiet rejection defaults, exact command forms, subscription churn, queue saturation, pre-send cancellation, ambiguous submission and admission timeout |
| ianus-unit / Main | QuickCheck comparison of the admission window to an independent timestamp-list model |
| ianus-integration / GatewaySpec | Fresh identity and reusable address, two independent peer controllers, accept/retain/reject decisions, close/reopen, revoke/rotate, live profile changes, invitation reservation and contact limits across restart, revocation and connection via a one-time invitation, last-moment rejection guard, listener-only revocation, per-store wrong-key and integrity checks |

The integration suite requires an operator-provided, already running SMP and
XFTP fixture. Use dedicated disposable loopback servers with known fingerprints;
no public presets, aliases or SOCKS listeners qualify. Supply a fixture with
storage.encrypted=true to exercise SQLCipher. The suite creates and deletes
temporary database prefixes and never uses storage.directory for its test
databases. The fixture's relay may retain test queues. After authorization:

    IANUS_TEST_CONFIG=/absolute/path/to/fixture.toml cabal test ianus-integration

### Provision the disposable relay fixture after authorization

Use a disposable Debian 13 build environment on each architecture. Install the
native build prerequisites and GHC 9.14.2 / cabal-install 3.16.1.0 as described
in [INSTALL.md](../INSTALL.md). For example:

```sh
sudo apt-get update
sudo apt-get install build-essential pkg-config libgmp-dev libffi-dev libnuma-dev libssl-dev zlib1g-dev ca-certificates curl git diffutils openssl iproute2
```

Use the build and solver commands in [the first-build handoff](consolidation.md).
Use standalone `smp-server` and `xftp-server` from the MQ commit recorded in the source snapshot for
the fixture. The Ianus client-library build deliberately omits those executables.
With the prepared sources available, an isolated build of the two test-server
executables can use MQ's own project file (and its own solver plan):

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
environment and namespace:

```sh
smp-server start
# In the second terminal:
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

## Outstanding deployment tests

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
   notice inventory, checksums and a release review. Publication and activation
   require separate authorization.

## Staged installation and confinement

After authorization, in a disposable Linux environment as an unprivileged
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

## Additional fixture checks

The [architecture handoff](consolidation.md) records controller and
recovery decisions and the ordered first-build checks.

The consolidation fixtures cover protocol truncation and JSON ID precision,
live profile updates with stable identity/address/contacts, metadata-bearing
PNG and JPEG input, per-contact inbound and outbound text, manual acceptance
and rejection, encryption-provider detection, missing-address recovery and
retry cancellation. All require a future authorized test run.


The integration fixture requires one private loopback SMP server and one private
loopback XFTP server. Leave `group.id` unset. The test selects direct or group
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

## Historical CI baseline

The Actions history reviewed on December 6, 2026 contains eleven build runs;
all ended in failure. In run 11, the Ubuntu 26.04, Debian 13 and Arch Linux
amd64 jobs reached executable linking at commit `99260ac`. Both test
components failed to compile and GitHub skipped the unit test step. The
knowledge workflow passed at that commit. These observations concern the
committed source; the public commands, SQLite registry and recent resource
controls in the working tree have separate validation gates.
[Build 11](https://github.com/daviduhden/ianus/actions/runs/47683014227) ·
[Knowledge 5](https://github.com/daviduhden/ianus/actions/runs/47683014267).

| Build runs | Failure pattern observed in the logs | Regression check |
|---|---|---|
| 1–2 | Cabal read the project before the local packages existed. | Prepare and verify the source archives before the first Cabal operation. |
| 3 | The native toolchain could not find the linker during the basement build. | Check the selected linker and exact compiler before dependency resolution. |
| 4–5 | Deprecated Solo constructors in Aeson and partial positional patterns in its Template Haskell code. | Keep the pinned encoder, decoder and empty-record fixes together. |
| 6–8 | Client-only MQ flags exposed unused packages, parsers, exports, type aliases and redundant role constraints. | Keep server dependencies conditional and retain type evidence in client builds. |
| 9 | Chat/MQ warnings, x86-64 blst assembly section diagnostics, an unimported ChatController constructor and an Ianus binder collision. | Check the actual client flags, upstream exports and the verified assembly source before changing compiler options. |
| 10 | Ianus controller startup and group admission shadowed imported or enclosing names. | Review record selectors and local names in every component. |
| 11 | Two test variables shadowed the imported server port selector. The integration test used `void` without importing it. Arch's package-key update also emitted a signing error before the Haskell build. | Distinguish the sentinel and bound ports, import the sequencing combinator explicitly, and initialize the ephemeral pacman keyring before upgrade. |

Of the five knowledge runs, number 2 rejected a revision range without a
substantive guide change. Select a base that includes the full series intended
for review. Preserve the checker and its substantive-update requirement.
[Knowledge 2](https://github.com/daviduhden/ianus/actions/runs/47657818437).

## Historical inspection notes

The following observations apply only to the initial checkout and subsequent
static reviews. They predate the switch to preparing both upstream master
branches and the separation of peer transport from local issuance checks.

## Static review in the initial checkout

The three implementation tracks covered controller/store lifecycle, configuration
and transport, and daemon administration. Cross-review followed the pinned
upstream source through each boundary. In particular:

- Both lists of custom servers reach newChatController before agent construction
  for new and existing users. The optional endpoint policy survives the
  SimpleNetCfg update. The pinned patch applies to its source revision.
- The full contact URI comes from the user's saved contact link. A failed
  lookup is distinct from an absent link. Address rotation, recovery intent,
  controller teardown and partial store pairs have explicit paths.
- Incoming requests are already in the chat store when an event arrives.
  Admission uses a bounded batch, one wake-up bit, a high-water mark, an
  authoritative recheck and an upstream accept/reject command. Db schema and
  getUserContacts were reviewed at the pinned revision.
- The control and admission loops check stop state
  in addition to asynchronous cancellation. The chat and agent handles have
  separate cleanup; the upstream agent's residual thread is disposed.
- TOML syntax, manifest/module paths, control frame lengths, directory modes,
  notification target and unit paths were inspected. Haskell symbols were
  compared with upstream exports. The man page, workflow and installation
  scripts were checked with static lint tools.

No complete type check, dependency resolution, compilation, link, service launch,
test run, Tor connection, packet trace or platform qualification was performed.
Before the static-only instruction arrived, a contributor invoked GHC with
-fno-code on four preliminary standalone modules. They have since changed;
that early check is not evidence that the final sources type-check.

The Haskell tree-sitter grammar accepted the 23 Haskell source files present in the previous review. A separate static
inspection resolved the local module paths and checked the TOML template syntax
and documentation links. ShellCheck, mandoc lint and actionlint reported no
errors on the reviewed files. The systemd static verifier exited with status 1:
the configured executable is absent on this host. It also reported an unrelated
permission denial reading a host rpm-ostreed drop-in. The unit is unverified
against an installed executable.

### Local control protocol review

The reader copies completed 4 KiB blocks and reuses a single scratch buffer
for short socket reads. It requests one extra byte at the frame limit to
distinguish EOF from an oversized frame. The server selects a single response
before writing it. LocalSpec includes an 8193-byte payload sent in small
writes. The kernel may coalesce those writes. This fixture awaits execution.

### Follow-up static review

The file checks now precede SQLite opens. Existing stores require regular,
nonempty files without additional hard links. Missing stores with a surviving
establishment marker, revocation record or SQLite companion files cause a
startup error. The marker attests to previous initialization of the directory;
it cannot verify that two restored databases came from the same snapshot.

Persisting revocation intent, deleting or replacing the upstream address, and
changing its admission state now share the admission lock. A failed operation
leaves admission closed. Local control replies declare their UTF-8 byte length
so a truncated export produces an error. Parent-directory checks follow each
symlink through its target, including intermediate directories. Both startup paths reject persistent state
inside the configured runtime directory, which the service manager may remove.

Both configuration entry points apply the same byte limit. The file loader
checks ownership and write permissions on the open descriptor.
The Linux installer publishes the initial template by linking a completed file
and preserves existing directory modes. On OpenBSD the rc.d script supplies
the credential directory inside the service user's login shell, after rc_exec
switches accounts. See the [OpenBSD rc.subr source](https://github.com/openbsd/src/blob/master/etc/rc.d/rc.subr).

A source and manifest inspection located the imported upstream SimpleX
modules in the pinned client-library sources. Function-level review and syntax
parsing leave type inference, linking and runtime behavior unverified.

### Profile, admission and systemd credential review

ProfileSpec covers avatar path permissions, file type and input size. The
gateway fixture uses one acceptance attempt per minute for two peers to
exercise deferred admission. ConfigSpec compares the exact Linux access ACL
with fixtures granting a different UID, group or other users access. These
tests await execution. The Linux descriptor-based xattr call also needs a
build on both target architectures and a service start with LoadCredential.
The expected ACL follows [systemd v257 credential setup](https://github.com/systemd/systemd/blob/v257/src/core/exec-credential.c).

### Credential, message and recovery review

Startup verifies the path to each credential and configuration before opening
the final file. The SQLite pair, companion files, markers and locks must be
private and owned by the daemon UID. See INSTALL.md for offline restore modes.
After a mutating control request has been sent, a missing acknowledgement
directs the administrator to inspect the address or contact list before retry.
Updates copy the executable to a temporary file on the destination filesystem
and publish it by rename once the installation files are in place.

SimpleX Chat's store gives chat-specific retention settings precedence over
account expiry. Startup clears overrides that disable expiry or exceed the
one-hour ceiling using the pinned setters and keeps shorter settings.
The live fixture includes assertions for receipt of the welcome text at both
peers and for retention settings after reopening their stores. Startup rejects
saved relay and client-service profiles before constructing the controller.

The async library represents a linked worker failure as an asynchronous
exception whose display includes the original exception. The CLI now reports
a fixed diagnostic for this case and preserves normal interrupt, cancellation
and exit semantics. The regression uses a deliberately private fixture payload.

### Historical static audit

The request handshake regression checks that abandoning an accepted socket
before the command, or submitting a mutation from a legacy client, never
reaches the mutation handler. A separate case loses the reply after dispatch
and expects an uncertain outcome. Additional fixtures cover UTF-8 reply
limits, both process lock lifetimes, relay authorization on restored
addresses, group-account preflight, Tor address checksums and signed numeric
and year bounds in JSON decoding.

Repeat the manual signal, disk-full, proxy-outage and network capture tests
on disposable deployments after the first native builds. In particular,
observe whether acquisition of the directory lock is permitted under the
loaded AppArmor profile and whether the client times out cleanly behind a
slow operation. None of these runtime observations was made during this audit.


An earlier source inspection located all 35 distinct SimpleX modules imported
by the application and its fixtures in the pinned Chat and MQ archives. Both
Ianus patches passed an application check against their original source
files. Neither check resolves types, package exposure or native symbols.

## Chat control acceptance checks

These checks require execution approval, disposable identities and private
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
