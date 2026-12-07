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

## Recorded CI baseline and next authorization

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

For the next authorized round use the same reviewed commit for all stages:

1. Dispatch `agent-knowledge.yml` with the reviewed base, then `check.yml`.
   Require successful compilation of both test components with warnings
   treated as errors and an explicit passing unit-suite summary on every
   matrix leg. Record commit, tool versions, container image digests, native
   package versions and the resolved Cabal plan. Images and package mirrors
   move independently of the pinned source archives.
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
   Check the three distributions' service confinement and test Tor outage
   with a controlled resolver and packet capture. Require zero unauthorized
   egress, clean termination and continued access to local administration
   during chat saturation. Repeat the native dependency build and these
   checks on arm64 before making an arm64 support claim.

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

## Local control protocol review

The reader copies completed 4 KiB blocks and reuses a single scratch buffer
for short socket reads. It requests one extra byte at the frame limit to
distinguish EOF from an oversized frame. The server selects a single response
before writing it. LocalSpec includes an 8193-byte payload sent in small
writes. The kernel may coalesce those writes. This fixture awaits execution.

## Follow-up static review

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

## Profile, admission and systemd credential review

ProfileSpec covers avatar path permissions, file type and input size. The
gateway fixture uses one acceptance attempt per minute for two peers to
exercise deferred admission. ConfigSpec compares the exact Linux access ACL
with fixtures granting a different UID, group or other users access. These
tests await execution. The Linux descriptor-based xattr call also needs a
build on both target architectures and a service start with LoadCredential.
The expected ACL follows [systemd v257 credential setup](https://github.com/systemd/systemd/blob/v257/src/core/exec-credential.c).

## Credential, message and recovery review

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

## Tests provided for an authorized run

| Suite | Coverage |
|---|---|
| ianus-unit / ConfigSpec | Template rejection, unsupported fields, malformed values, limits, loopback fixture guard, invitation host policies for clearnet, onion and dual relays, host selection with and without SOCKS, allowlist decisions for aliases, port, CA and protocol; failed SOCKS listener with a direct TCP sentinel |
| ianus-unit / LocalSpec | Protected real Unix socket, framing, malformed input, interprocess lock, durable revocation, terminal control characters and rolling rate window |
| ianus-unit / LoggingSpec | Redaction of linked and synchronous exception payloads, operator errors and process-control exceptions |
| ianus-unit / StoreSpec | Fresh and established store pairs, migration from pre-marker state, orphan sidecars, symlinks, multiple hard links and loss of both stores |
| ianus-unit / ProfileSpec | Avatar size, dimensions, path permissions and metadata removal |
| ianus-unit / RetrySpec | Early wake and cancellation of the MQ retry worker |
| ianus-unit / Main | QuickCheck comparison of the admission window to an independent timestamp-list model |
| ianus-integration / GatewaySpec | Fresh identity and reusable address, two independent peer controllers, accept/retain/reject decisions, close/reopen, revoke/rotate, live profile changes, invitation reservation and contact limits across restart, revocation and connection via a one-time invitation |

The integration suite requires an operator-provided, already running SMP and
XFTP fixture. Use dedicated disposable loopback servers with known fingerprints;
no public presets, aliases or SOCKS listeners qualify. Supply a fixture with
storage.encrypted=true to exercise SQLCipher. The suite creates and deletes
temporary database prefixes and never uses storage.directory for its test
databases. The fixture's relay may retain test queues. After authorization:

    IANUS_TEST_CONFIG=/absolute/path/to/fixture.toml cabal test ianus-integration

### Provision the disposable relay fixture after authorization

Use a disposable Debian 13 build environment on each architecture. Install the
native build prerequisites and GHC 9.6.3 / cabal-install 3.10.3.0 as described
in [INSTALL.md](../INSTALL.md). For example:

```sh
sudo apt-get update
sudo apt-get install build-essential pkg-config libgmp-dev libffi-dev libnuma-dev libssl-dev zlib1g-dev ca-certificates curl git diffutils openssl iproute2
```

Use the build and solver commands in [the first-build handoff](consolidation.md).
Use standalone `smp-server` and `xftp-server` from the pinned MQ revision for
the fixture. The Ianus client-library build deliberately omits those executables.
With the prepared sources available, an isolated build of the two test-server
executables can use MQ's own project file (and its own solver plan):

```sh
(
  cd vendor/simplexmq
  cabal build --project-file=cabal.project --with-compiler=ghc-9.6.3 exe:smp-server exe:xftp-server
  cabal list-bin --project-file=cabal.project --with-compiler=ghc-9.6.3 exe:smp-server
  cabal list-bin --project-file=cabal.project --with-compiler=ghc-9.6.3 exe:xftp-server
)
```

Use the printed binaries for the following commands in the isolated lab.
Building inside the prepared MQ tree adds build artifacts; use a disposable
copy if the preparation integrity check will be rerun.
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

1. Build on a clean Debian/Kicksecure amd64 and native arm64 host with GHC 9.6.3.
   Record the resolved graph, native libraries and hashes. Exercise actual
   SQLCipher wrong-key failures on copies and verify absence of plaintext.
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

## Installer checks awaiting execution

In a private disposable DESTDIR, install from a working directory outside the
checkout and repeat after editing the site configuration. Compare its contents,
permissions and inode before and after the second installation. Repeat with a
symlink to a regular configuration file, then with a dangling link and a FIFO.
The last two cases should fail and leave the entry intact. Interrupt an asset
copy before its rename and check that the previous destination is complete.
Retry the installation and verify the installed files match one release.

The [consolidation handoff](consolidation.md) records the current profile, contact,
protocol, dependency and recovery changes and the ordered first-build gates.

The consolidation fixtures cover protocol truncation and JSON ID precision,
live profile updates with stable identity/address/contacts, metadata-bearing
PNG and JPEG input, per-contact inbound and outbound text, manual acceptance
and rejection, encryption-provider detection, missing-address recovery and
retry cancellation. All require a future authorized test run.


The integration fixture requires one private loopback SMP server and one private
loopback XFTP server. Leave `group.id` unset. The test selects direct or group
management explicitly for each disposable identity. Its cases cover reopening
an imported owner, preserving an existing native URI and refusing a group
identity in direct-only mode. The automatic case connects a separate owner
to the bot and invites it as an ordinary member. It checks that export is
denied until promotion, compares the administrator link across restart,
and checks that demotion removes the group from the list and blocks export.

Before production, use separate disposable accounts to test an ordinary-member
invitation, subsequent promotion to administrator, demotion, selection among
multiple groups, and an invitation queued while the bot is offline. Confirm
that an eligible promotion creates one reusable link, that demotion prevents
further export or admission, and that stopping the service leaves the link
stable across restart. Verify repeated joins from independent peers and the
effect of cap exhaustion or local storage failure. Exercise an invitation on
a second, unauthorized private SMP server and an imported outgoing link with
unauthorized aliases or a changed fingerprint. Observe traffic and verify
refusal without replacement or use of the second server.

## Current static audit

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


The latest source inspection located all 35 distinct SimpleX modules imported
by the application and its fixtures in the pinned Chat and MQ archives. Both
Ianus patches passed an application check against their original source
files. Neither check resolves types, package exposure or native symbols.
