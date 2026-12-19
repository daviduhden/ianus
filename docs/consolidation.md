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

# Architecture decisions and build handoff

The [validation record](validation.md) separates historical observations
from pending tests. See [dependencies](dependencies.md) for the actual source
selection process. Earlier release numbers are historical references.

## Decisions to preserve

### One controller owns one identity

Ianus needs typed user, contact, group and chat-item state. The daemon owns
the official Haskell controller and its messaging agent. All operator mutations use a Unix socket.
The CLI connects to the private listener. The optional chat adapter uses
a one-shot socket pair for a single authorized typed command. It lets the CLI run without
opening the databases, starting a second controller or parsing terminal
output. In exchange, the project must review constructor, schema and lock
changes at every upstream revision.

Both identity stores, their sidecars, the separate URI registry
and evidence of prior issuance belong in one offline snapshot. A marker
can detect a missing file while its directory survives. It cannot prove
that two nonempty stores came from the same backup. Directory and file
locks protect concurrent use on a local filesystem. An offline restore
also requires fencing any other host with the same keys.

### Separate operator requests from public commands

The daemon checks local credentials, readiness and exact frame lengths
before dispatching mutations. A lost acknowledgement can follow a local
commit. Clients must inspect the result before attempting another mutation.

Public requests use a separate bounded queue, a global sliding window and a
per-conversation window. A new item identifies the conversation. The worker
rechecks the initiating item, membership or contact, freshness and available
link before replying. This costs a second lookup and can drop requests
during churn. It keeps replies in the original conversation. Operators can
inspect aggregate counters through the private socket. See
[administration](administration.md#link-registry).

### Limit what Ianus issues while allowing peer transport

A recipient's reply queue can reside on a different relay from the one
Ianus advertises. Enforcing the local invitation policy on every peer route
would prevent such conversations. Ianus therefore checks local issuance
and relies on the host and proxy to enforce network isolation. Membership
changes can reach the local subscriber late. Copies of issued links can
outlive their distribution here.

| Boundary | Invariant and evidence |
|---|---|
| Group state | Re-read the active user's own membership and selected group. Notifications only wake workers. |
| Relay inventory | Count local member and listener connections for issuance and export. Revocation checks the listener separately. Verify local invitation receive queues against the configured SMP identity. Recheck the scoped inventory after querying the agent. |
| Link identity | Export only a native token held by the local user with a current administrator or owner role. Verify the advertised aliases on the link. |
| Recovery | Persist creation intent before calling the agent. A missing link after an ambiguous create requires an explicit confirmed reconcile. Back up `ianus.group-links/`. |
| Capacity | Record a URI before delivery and preserve pending reservations after uncertain sends. Monitor page accounting and provision a separate filesystem quota for all state. |
| Service lifetime | `init` uses create-only subscriptions. The running daemon starts the background workers and only signals readiness after binding its control socket. |

The [operator guide](administration.md#status-admission-and-recovery)
describes the state labels, confirmation requirements and recovery procedure.

### Select upstream revisions together

The daily updater resolves both `master` branches independently and tests
a single candidate pair. Each preparation records the selected revisions
from `simplex.lock`, the MQ native gitlinks and local patch hashes.
Cabal consumes the completed snapshot. New upstream APIs, database migrations
and changes to the protocol can invalidate a previously working build.
Keep the source record with the binary and repeat the checks below whenever
it changes.

## Remaining gates

| Priority | Evidence and consequence | Required observation |
|---|---|---|
| High | Historical CI linked the daemon at commit 99260ac on three x86-64 distributions. The current source and the arm64 native graph still need a clean build. | Build both Linux architectures, retain the solver plan and native library inventory. |
| High | The source checks locally issued links and permits peer-selected relays. Socket capture and enforcement by Tor, nftables and AppArmor remain unverified. | Observe DNS, IPv4 and IPv6 under relay loss, proxy loss, restored queues and hostile peer relay selections. |
| High | Controller/database and filesystem marker updates use distinct transactions. A complete lost state directory also loses local evidence of its identity. | Inject failures on disposable stores and verify an offline restore with only one identity running. |
| High | The native codec, FFI credential ACL handling and SQLCipher provider checks require platform testing. | Verify actual credential delivery, wrong-key rejection, header checks, metadata removal and peak memory. |
| Medium | A profile update can commit before all notifications are submitted. A send can commit before an acknowledgement reaches the operator. | Inspect the local profile and individual peer receipts after an interrupted request. |
| Medium | Timers, cancellation and OS confinement depend on runtime and kernel behavior. | Exercise SIGTERM during admission and profile updates, failed transfers, restart throttling and resource pressure. |
| Medium | Advisory ranges intersect upstream constraints. Reachability was reviewed for specific paths. | Re-audit the resolved dependency graph and native libraries before deployment. |

The initial qualification targets Debian or Kicksecure Linux on amd64 and
arm64. The OpenBSD rc.d example requires a native build and lifecycle test.
FreeBSD has no qualified build or deployment target. There is no claim of
anonymity, exactly-once delivery, guaranteed peer notification or secure
erasure. A peer can apply again with a fresh identity.

## Commands reserved for the authorized dynamic phase

Use a disposable build checkout, GHC 9.14.2 and cabal-install 3.16.1.0.
Prepare private loopback SMP and XFTP relays separately. The integration
configuration must pass the fixture's strict numeric-loopback policy.

```sh
set -e
scripts/prepare-sources.sh
cat vendor/current/sources.lock
cabal update
cabal build ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration \
  --dry-run --with-compiler=ghc-9.14.2 --ghc-options=-Werror
cabal build ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration \
  --with-compiler=ghc-9.14.2 --ghc-options=-Werror
```

Save the [build inventory](build-record.md) before further Cabal commands
can replace the plan. Run integration only once the isolated laboratory
and private relay fixture are ready.

```sh
set -e
cabal test ianus-unit --with-compiler=ghc-9.14.2 --ghc-options=-Werror --test-show-details=direct
IANUS_TEST_CONFIG=/absolute/path/to/disposable-loopback.toml \
  cabal test ianus-integration --with-compiler=ghc-9.14.2 --ghc-options=-Werror --test-show-details=direct
```

Record `vendor/current/sources.lock`, dist-newstyle/cache/plan.json, dependency hashes, compiler and C toolchain
versions and the native architecture. Both manual backend builds use `-Werror`.
Review diagnostics from all three jobs. In a separate disposable deployment follow
the [installation guide](../INSTALL.md) and [validation matrix](validation.md).
Keep test configuration, databases, test messages, packet traces and keys
outside source control.

## Historical review

Earlier reviews identified unversioned partial mutations, unbounded contact
listings, silent address recreation, SQLite accepting unknown pragmas,
oversized profile envelopes, a POSIX record lock released by another close,
and detached retry timers. Keep regression coverage for these cases.
The [historical CI and inspection record](validation.md#historical-ci-baseline)
documents the scope of those observations. Re-evaluate the selected upstream
sources before relying on old evidence.
