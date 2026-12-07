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

# Static consolidation and first build handoff

The implementation targets SimpleX Chat 7.1.6.0 and patched SimpleXMQ
7.1.1.1. No compiler, type checker, solver, project executable or test was
run during this phase. Use the [dependency audit](dependencies.md) for
source revisions and applicable advisory ranges.

## Current working-tree verification boundary

The latest historical amd64 matrix linked the executable at `99260ac`.
Both test components had compilation errors and the unit runner was skipped.
The [CI inventory and acceptance criteria](validation.md#recorded-ci-baseline-and-next-authorization)
distinguish these observations from the current source.

The public group path rechecks the incoming member, chat item, transport
inventory and current link under the pinned controller's group lock before
sending. Direct invitations use the originating admitted contact's connection.
The first pending message can be delivered before the agent's reconnect
notification. The worker verifies its delivery connection and excludes
pre-boundary, expired and uncertain requests. Tests include an ordinary member
in a group with an empty description and private quoted and edited commands.

The registry uses one URI column in each of two tables, a cross-table duplicate
guard, DELETE journaling and a page ceiling. An empty marker protects an
established archive from implicit recreation. A surviving nonempty archive
also prevents replacing a missing SimpleX identity. Archive and identity
stores must be backed up together. Complete loss of the state directory
cannot be detected by any in-directory marker.

The operator can inspect effective registry page accounting and configured
request budgets through the private socket. A refusal in the group admission
hook follows the pinned agent's local discard path. Saturation of the public
request queue and saturation of subscription tracking have different recovery
behavior; see [administration](administration.md#link-registry).

The source, TOML, manual, shell syntax and workflow definitions have static
checks. Public delivery and revocation races, actual disk exhaustion, sustained
pressure, IPv6 transport, host firewall enforcement and native builds still
require an authorized dynamic run. Observing a local role change cannot revoke
copies of a link already held by participants.

## Group operation and recovery review

The input already implemented persisted identity, contact admissions, event
wakeups, role-aware link export and direct transport allowlisting. The review
found three separate gaps: authorization used the saved link but omitted live
member queues; a missing chat row could trigger another create after an
uncertain remote outcome; and a group bootstrap contact could inherit a
direct-chat welcome message. The group state, queue audit and durable
creation-intent checks now cover these paths.

| Boundary | Invariant and evidence |
|---|---|
| Group state | CLI status projects the active user's own membership, link and policy. Notifications wake workers; they cannot authorize a transition. A prior demotion and a new ordinary member can have the same current state. |
| Known relay routes | `getConnectionServers` reads local agent send and receive queue information. The bounded check includes replacement queues, verifies the chat route inventory again and suspends the operation on missing information. Peer-to-peer routes between other members are outside this inventory. |
| Link identity | Only the native link stored by this SimpleX user can be exported. A URI and an issued QR remain bearer capabilities after export. Local permission loss does not prove remote revocation. |
| Crash recovery | Durable per-group intent precedes agent creation. Existing local group links are recorded before subscriptions resume. An ambiguous create needs an explicit confirmed reconcile. Back up the entire state directory, including `ianus.group-links/`. |
| Isolation | Group mode permits bootstrap contacts and group administration. Direct-only mode has its own startup restrictions. A privileged local socket client must also present the required Unix UID. |
| Availability | Separate group, invitation backlog and queue inspection budgets limit operator-facing work. Oversized or changing inventories can keep a legitimate group unavailable. Independent disk quotas, supervision and native failure tests remain necessary. |

The lifecycle implementation uses the pinned [chat command handlers](https://github.com/simplex-chat/simplex-chat/blob/f01bfa84e2963e5218639406bbeddded5682a521/src/Simplex/Chat/Library/Commands.hs)
and the [MQ agent](https://github.com/simplex-chat/simplexmq/blob/30d3edf0e272c2da0af64f83dce9b7d53a5f1eb2/src/Simplex/Messaging/Agent.hs).
The [operator guide](administration.md#status-admission-and-recovery)
describes the state labels, confirmation requirements and recovery procedure.

## Issues addressed in source

- A partial unversioned mutation could be interpreted as a complete shorter
  command. Version 1 accepts mutations only after validating the exact
  declared byte length and UTF-8 argument boundaries.
- An unrestricted contact listing could allocate an entire restored contact
  set before enforcing the reply limit. The current CLI uses cursor pages.
- A missing saved address row could cause startup to allocate a replacement
  without approval. Existing stores with no address now enter recovery with
  admissions closed. A store pair with no identity requires inspection.
- SQLite accepts unknown pragmas silently. Encrypted startup checks the
  SQLCipher provider on an in-memory connection before opening store files.
- Valid image and text components could collectively exceed the upstream
  connection-info limit. The profile path checks the encoded envelope.
- Manual and automatic admission share a gate and a rolling rate limiter.
  A stale request or contact ID is rechecked at the point of action.
- Short reads use bounded buffers. New text messages address one direct chat,
  carry one text item and do not support broadcasting, forwarding or files.
- MQ's queue retry lock could leave sleeping threads after an early wake.
  The patch scopes the timeout to the wait and jitters SMP resubscriptions.

## Additional findings before compilation

| Confirmed in the source | Change and test coverage |
|---|---|
| A mutating command could wait in the kernel listen backlog after its caller timed out. | Require a one-byte readiness exchange before sending the command. LocalSpec covers abandonment, old clients and acknowledgement loss after dispatch. |
| The controller timeout omitted construction of the success frame. UTF-8 output was copied in full to prepend its header. | Count bytes in bounded pieces inside the deadline and send the header only after validation. A multibyte response fixture exceeds the byte limit. |
| Closing another descriptor to the POSIX record-lock file in the same process can release its lock. | A separate directory descriptor holds a nonblocking file-description lock for the instance lifetime. Cross-process exclusion and read/close cases require testing on the actual filesystem. |
| A restored permanent address could still be exported after its relay was deauthorized. | Scope address commands to the gateway user and check every queue before publication or admission. Restore the authorized relay configuration or explicitly rotate the address. |
| The pinned Aeson fork checked only the upper bound of a scientific exponent for certain time and fixed-point conversions. | Keep the upstream fork and apply a targeted bounds fix. The unit suite includes ordinary fixed-point input and both sides of the exponent limit. |
| A string with the expected number of base32 characters could be accepted as a v3 onion service despite an invalid checksum or version. | Validate the decoded onion address and canonicalize duplicate relay comparisons without changing the aliases supplied to the agent. |

The historical address, storage and control protocol decisions are covered
in the [validation record](validation.md). In addition to existing gates,
test the busy-socket timeout and both lock mechanisms under the target
kernel, Mandatory Access Control policy and filesystem. Check the actual
resolved Aeson and text-iso8601 package sources in the first solver plan.

## Remaining gates

| Priority | Evidence and consequence | Required observation |
|---|---|---|
| High | Historical CI linked the daemon at commit 99260ac on three x86-64 distributions. The current source and the arm64 native graph still need a clean build. | Build both Linux architectures, retain the solver plan and native library inventory. |
| High | The source restricts endpoint selection. Socket capture and enforcement by Tor, nftables and AppArmor remain unverified. | Observe DNS, IPv4 and IPv6 under relay loss, proxy loss, restored queues and hostile peer relay selections. |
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

Use a disposable build checkout, GHC 9.6.3 and cabal-install 3.10.3.0.
Prepare private loopback SMP and XFTP relays separately. The integration
configuration must pass the fixture's strict numeric-loopback policy.

```sh
scripts/prepare-sources.sh
cabal update
cabal build ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration \
  --dry-run --with-compiler=ghc-9.6.3
cabal build ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration \
  --with-compiler=ghc-9.6.3
cabal test ianus-unit --with-compiler=ghc-9.6.3 --test-show-details=direct
IANUS_TEST_CONFIG=/absolute/path/to/disposable-loopback.toml \
  cabal test ianus-integration --with-compiler=ghc-9.6.3 --test-show-details=direct
```

Record dist-newstyle/cache/plan.json, dependency hashes, compiler and C toolchain
versions and the native architecture. The manual build matrix uses `-Werror`.
Review diagnostics from all three jobs. In a separate disposable deployment follow
the [installation guide](../INSTALL.md) and [validation matrix](validation.md).
Keep test configuration, databases, test messages, packet traces and keys
outside source control.

## Files touched by the additional review

- Controller, persistence and protocol: src/Ianus/{Config,Contact,Control,Daemon,Simplex,Storage}.hs (the protocol frame format remains version 1; the socket layer handles readiness).
- Regression coverage: test/{Main,ConfigSpec,LocalSpec,StoreSpec,GatewaySpec,ProfileIntegration}.hs.
- Dependency preparation and manual CI: cabal.project, ianus.cabal, scripts/prepare-sources.sh, patches/aeson-bounded-scientific.patch and .github/workflows/check.yml.
- Deployment and operator guidance: contrib/apparmor/usr.local.bin.ianus, man/ianus.1, AGENTS.md, SKILLS.md, README.md, INSTALL.md, SECURITY.md, CHANGELOG.md and docs/{administration,consolidation,dependencies,profile,validation}.md.

## Initial consolidation inventory

| Area | Paths relative to the project root |
|---|---|
| Profile and policy | src/Ianus/Config.hs, src/Ianus/Profile.hs, config/ianus.toml |
| Controller, contacts and recovery | src/Ianus/Simplex.hs, src/Ianus/Contact.hs, src/Ianus/Storage.hs |
| Local administration | src/Ianus/CLI.hs, src/Ianus/Protocol.hs, src/Ianus/Control.hs, src/Ianus/Daemon.hs |
| Build and agent | cabal.project, ianus.cabal, patches/simplexmq-server-policy.patch |
| Service policy | contrib/systemd/ianus.service, contrib/systemd/tor-only.conf, contrib/apparmor/usr.local.bin.ianus |
| Verification | test/AvatarFixture.hs, test/ConfigSpec.hs, test/GatewaySpec.hs, test/LocalSpec.hs, test/Main.hs, test/ProfileIntegration.hs, test/ProfileSpec.hs, test/RetrySpec.hs, test/StoreSpec.hs |
| Operator and maintainer documentation | README.md, INSTALL.md, SECURITY.md, CHANGELOG.md, AGENTS.md, SKILLS.md, man/ianus.1, docs/administration.md, docs/profile.md, docs/dependencies.md, docs/validation.md, docs/consolidation.md |


## Current change inventory

| Area | Files in this review |
|---|---|
| Groups and transport | `src/Ianus/{Group,GroupQueues,Simplex,Config,Contact}.hs`, `patches/simplexmq-server-policy.patch`, `ianus.cabal`, the TOML templates in `config/` and `contrib/config/` |
| Local control and recovery | `src/Ianus/{Storage,Protocol,Control,CLI,Daemon}.hs` |
| Regression fixtures | `test/{ConfigSpec,StoreSpec,LocalSpec,GatewaySpec}.hs` |
| Deployment | `contrib/systemd/{ianus.service,tor-only.conf}`, `contrib/apparmor/usr.local.bin.ianus`, `contrib/nftables/ianus-tor.nft` |
| Guidance | `README.md`, `INSTALL.md`, `SECURITY.md`, `AGENTS.md`, `SKILLS.md`, `CHANGELOG.md`, `man/ianus.1`, `docs/{administration,consolidation,dependencies,validation}.md` |

The review compared the lifecycle calls with the pinned command handlers, the
local queue API with the MQ connection store, and the recovery fixture with
the actual database prefix used by the running controller. Cross-review also
identified startup file-worker behavior and the agent/chat creation window.
One-shot initialization now uses the upstream create-only subscription mode;
background group provisioning belongs to the running daemon. Initial static
inspection found 37 distinct upstream SimpleX module imports; source lookup
is not a type check. The next gates are the solver plan, native build and
private-relay tests described above.
