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

# Dependency and API audit

## Source selection for a new build

The [revision file](../simplex.lock) contains exactly two rows, each
with a full lowercase Git commit ID followed by its source name.
`scripts/prepare-sources.sh` fetches those commits and verifies the IDs
before applying any patches. A stale local snapshot must be prepared again.

## Daily updates

At 04:23 UTC each day the [updater](../.github/workflows/update-simplex.yml)
resolves `refs/heads/master` independently for
[SimpleX Chat](https://github.com/simplex-chat/simplex-chat) and
[SimpleXMQ](https://github.com/simplex-chat/simplexmq). To retry the whole
selection on demand, use `gh workflow run update-simplex.yml --ref main`.

The resolver compares the candidate with the file at the triggering commit.
Both reusable workflows receive that pair in separate read-only jobs. They
replace the revision file only in their disposable checkouts and run even
when neither upstream changed. Each job prepares twice from scratch,
compares the manifests and retains its `sources.lock` artifact for 14 days.
The job checks the manifest again after the build. A separate read-only job
checks both job results. Each backend hashes the first two rows of its
prepared manifest. Both hashes must match the resolver's candidate digest,
and both complete manifest digests must match each other. The workflow
summary lists the recorded and proposed commits and both job results.
See the [December 2026 investigation](ci-review-2026-12-27.md) for examples
of preparation and tool download failures.
A private advisory warning still requires operator triage.

The hosted checks use fresh build directories. They download the GHCup
binary and metadata with bounded retries and verify both SHA-256 values.
If the raw metadata download fails, the GitHub contents API supplies
the same revision. A checksum mismatch stops the job on either path.
When updating the compiler or runner, review the metadata commit in
[check.sh](../.github/check.sh), check both tool entries for the target
platform and update its digest together with the revision. A download
failure before tool selection can leave a fresh runner without metadata.
Check the first HTTP error before investigating solver or compiler output.

Only the isolated writer receives repository write access. It constructs
the two rows from the resolver outputs without checking out or executing
upstream files. It skips unchanged pairs. GitHub creates a single commit
for a changed pair only if `main` still points at the tested Ianus revision.
If a build fails or the branch advances, inspect the run and start a fresh
dispatch after addressing the cause. The next daily run resolves both tips
again. No personal token, release or deployment is involved.

## Review a prepared snapshot

Review `vendor/current/sources.lock` after a successful preparation. Each row
records a digest or Git object ID and a source name. Compare it with the
last qualified build and review changes to both upstream manifests, the MQ
native gitlinks, patches, controller constructors, lock ownership, migrations,
SQL columns, relay selection and subscriber behavior. Git object IDs identify
content. They cannot establish upstream trust, patch semantics or ABI
compatibility. SHA-256 digests check the fixed Aeson, text-iso8601,
direct-sqlcipher, yaml and postgresql-simple archives.
The record also identifies the local patches, revision file, `ianus.cabal`,
Cabal projects, preparation and inventory scripts, and the complete patched tree. The tree
digest excludes the manifest itself. Its inputs include relative paths,
file types, executable flags, contents and symbolic link targets.

Preparation checks each patch before applying it and verifies its result
with a reverse dry run before the next change. It also requires a second
forward check to fail. The Chat series repeats both checks on the final tree.
Later driver patches can change context used by earlier ones. Every patch file must appear exactly
once in the explicit series. Missing files, rejected hunks, leftover
`.orig` or `.rej` files, and unreviewed MQ native gitlinks stop selection.
When a patch fails, compare the selected revisions and the named file in
the failing job with the last passing pair. Inspect the upstream change
before deciding whether to remove or regenerate a patch. See the
[Chat patch review and regeneration procedure](chat-patches.md).

[SimpleX Chat 676efa9](https://github.com/simplex-chat/simplex-chat/commit/676efa9bcae6d247dc38814315e94e4242c4948d)
and [SimpleXMQ ab2e289](https://github.com/simplex-chat/simplexmq/commit/ab2e289de9d02ca229c26c05df2660c3075819e6)
use the GHC 9.14 boot libraries. Ianus shares their Hackage index state,
SOCKS and CBOR revisions and uses ram for Data.ByteArray. Chat now
provides the GHC 9.14.2 library changes directly. The three local Chat changes
cover constraint evidence, command authorization and quiet group rejection.
MQ removed the unused subscription helper in
[165ac04](https://github.com/simplex-chat/simplexmq/commit/165ac049c35a476a1cb1f43da78cb2e6ea7d054a).
Both supported trees omit it, so preparation has no conditional patch for it.

The MQ library builds native sources from blst, libbbs, libntruprime and
libsecp256k1. Preparation fetches each exact gitlink from its approved
repository. Check all four revisions in the source lock and the CycloneDX
inventory. Older snapshots lacking libntruprime require a fresh preparation.

MQ uses the client's TLS Finished bytes on both peers. The tls 2.6.4
getTLSUnique helper returns Nothing for TLS 1.3 and can choose the server's
bytes for resumed TLS 1.2. The private Transport.Finished module isolates
the two deprecated accessors and their warning exception. Changing this
binding requires protocol interoperability tests with existing relays.

Cabal reads `vendor/current/simplex-chat` and `vendor/current/simplexmq`.
The PostgreSQL project also selects `vendor/current/postgresql-simple`
from the same snapshot. Preparation downloads the checksum-pinned
[0.7.0.1 fork](https://github.com/simplex-chat/postgresql-simple/tree/b82b7742b052d6a8588e03552f35e6d32a6e6d5d)
for both builds. Only the PostgreSQL build compiles it. The paired patches
move the bounded Word16 and Word32 decoders from SimpleXMQ to the module
defining FromField. They remove redundant imports and handle libpq's
CopyBoth and SingleTuple statuses explicitly. Keep the two patches together
when refreshing either dependency. The array parser extracts the element
type in the Array branch and passes it to the private parser. Preserve
the element delimiter and OID, and the original field for nested arrays.

The ShortByteString patch keeps MQ field conversions with their SQLCipher
and PostgreSQL class definitions. Apply it after both driver patches and
the MQ PostgreSQL patch. Preserve strict conversion and the separate
PostgreSQL Binary instances. No stored representation changes.

The helper switches `vendor/current` to a completed snapshot directory named
from the SHA-256 digest of its source record. Earlier snapshots remain
available. The [guarded build](build-record.md#compare-manual-checks)
locks publication and rechecks the selected source record at completion.
Use separate checkouts for concurrent builds. Preserve local
modifications outside generated trees and monitor disk use before preparing
again. Review the resolved plan to confirm both local packages are selected.
Record the Ianus revision with the [build inventory](build-record.md).
If preparation fails, stop
the build. An older local package tree may still be present. Resolve the
failure before building again. Even a cleanly applied patch needs review
against the selected sources.

## Historical reference for the initial review

The following table describes an earlier static inspection. Use the build's
recorded revisions for current API, advisory and licensing checks.

| Component | Source examined | Use |
|---|---|---|
| SimpleX Chat 7.1.7 | tag v7.1.7, commit 8a2524bc8fd621ac9ee3912b566a596ecadb1470 | Controller, typed commands, profile, address, subscriptions, migrations |
| SimpleXMQ 7.2.0.0 | 58b9ad474a6c49d2a7537d5bc4373567363feafe with the former combined MQ patch | Agent, encryption, retry engine, SMP/XFTP transports, store handles |
| hs-socks | a30cc7a79a08d8108316094f8f2f82a0c5e1ac51 | Upstream SOCKS path |
| direct-sqlcipher / sqlcipher-simple | 2330df3dc8c4b660674d3c02d76bb86f66c2abee / 6bf2796de625dca678c70e98560010c6ec7ed635 | Encrypted SQLite with OpenSSL; schema-specific read-only request census |
| blst / libbbs | db3defd0d501cc2bb1cdd59cb955d1a421821441 / 5a51a4307e7983d76165e654f34507def5ed409f | Required C/assembly in MQ's library, even with server build disabled |
| aeson / text-iso8601 | SimpleX fork 2.2.1.0 at aab7b5a14d6c5ea64c64dcaee418de1bb00dcc2b with numeric bounds backport, text-iso8601 0.1.1.2 | JSON decoding in the controller and agent, date parsing and CLI JSON output |
| toml-parser / qrcode-core | 1.3.x / 0.9.9 series | Strict schema decoder and offline QR generation |

Chat release v7.1.7 declared Cabal package version 7.1.6.0 and
pinned MQ 7.1.1.1 upstream. Ianus then selected MQ 7.2.0.0. Its
project supplied the wide-word fork and the sqlcipher-simple revision
listed above. MQ also builds bitcoin-core/secp256k1 from gitlink
`6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d` under its MIT license.
The revisions above have no role in selecting current Chat or MQ sources.

## Controller review checklist

The client_library flags omit the terminal/bot executables and server-only
modules. Ianus uses execChatCommand' in the official controller's ReaderT.
It does not call the interactive terminal parser for administration. It
uses the upstream parser's pure defaults for ChatOpts and overwrites network
options before constructing the controller. SimpleX Chat's terminal bot
helper is an alternative starting point, but it couples startup to terminal
behavior and supplies less control over admission and resource ownership.
The agent protocol alone lacks the chat identity, address and request model.

Trace profile and controller creation in Simplex.Chat and Library.Commands;
trace incoming requests in Library.Subscriber and Store; trace reconnect and
transport selection in the prepared MQ Agent.Client, Messaging.Client,
FileTransfer.Client and Transport.Client. Address commands are APICreateMyAddress,
APIShowMyAddress, APIDeleteMyAddress and APISetAddressSettings. Each call
specifies the gateway user ID. They operate on user contact links distinct
from one-time invitations and server URIs. Compare Ianus's index state and
fork list with both upstream projects at the recorded commits. A solver run
and native build are required for every proposed deployment.

## Native components and reproducibility

The direct-sqlcipher fork compiles its bundled SQLite/SQLCipher amalgamation
(SQLCipher 4.5.2 community, SQLite 3.39.2 in the pinned C source)
with SQLITE_HAS_CODEC and SQLCIPHER_CRYPTO_OPENSSL when openssl is selected
and systemlib is disabled. SQLite alone accepts unknown pragmas silently.
Ianus checks cipher_version on an in-memory connection before opening an
encrypted database pair. MQ links libcrypto and uses portable blst C and
assembly. OpenSSL development headers must match the target architecture.
Source preparation verifies the pinned direct-sqlcipher archive. Its Cabal
package compiles the tracked `cbits/sqlite3.c` amalgamation, so it does not
fetch the unused SQLCipher submodule or its historical Git objects.
The patched library lives in `vendor/current/direct-sqlcipher` so old
prepared trees can coexist with the GHC 9.14 build. The Typeable patch
removes redundant derivations for SQLData and SQLError. GHC provides
both instances automatically and diagnoses explicit derivation under
`-Wderiving-typeable`. The same adjustment applies to the local Aeson
and postgresql-simple libraries, and to yaml 0.11.11.2. Keep Typeable constraints used by
field decoders and runtime casts.
Source preparation also checks out sqlcipher-simple at
`6bf2796de625dca678c70e98560010c6ec7ed635` in the same snapshot. Its
GHC 9.14 patch removes redundant Typeable derivations and checks for
a remaining field before advancing the row parser. The direct-sqlcipher
manifest points to the upstream repository over HTTPS.
The local shadow-table patch looks up the base name without writing into
the caller's read-only string. It preserves the pinned schema search order.

The pinned JPEG and PNG bindings include mozjpeg at 08265790774cd0714832c9e675522acbe5581437,
libspng at fb768002d4288590083a476af628e51c3f1d47cd and miniz at
77d0dce8627735138c51770d1799a1ef48f2117d. The resize binding includes stb
at 1ee679ca2ef753a528db5ba6801e1067b40481b8. Preserve these gitlinks with
their parent revisions. Verify that Cabal fetched the required submodules recursively. The source helper prepares the native dependencies
from the MQ commit and applies local patches before Cabal reads the packages.
Check for new or moved submodules at each update. Chat's Android submodule
was outside the reviewed Haskell client build.

For x86-64 ELF, the reviewed blst assembly included multiple GNU-stack
section declarations in one translation unit. Source preparation keeps
their empty flags and lets the assembler infer the section type. This
change concerns object metadata only.
[Image bindings](https://github.com/simplex-chat/hs-jpeg-turbo/tree/d0a4d954038ee5bcb5c4dc9372a6fb0b05fed77c)
and [Cabal git driver](https://github.com/haskell/cabal/blob/cabal-install-v3.16.1.0/cabal-install/src/Distribution/Client/VCS.hs).

For the first authorized build, retain the compiler and Cabal versions, OS and
architecture, compiler toolchain and native package versions, verified source
archive digests, `sources.lock`, applied patch digests and dist-newstyle/cache/plan.json.
Resolve and freeze the plan on each target before comparing it with the other
architecture. Compare like-for-like rebuilds using a preserved copy of the
prepared input trees and a populated local package cache in an isolated lab.
Re-running preparation reads the same pair until `simplex.lock` changes.
Keep both resulting binaries and hashes with their build records. The source record covers only part of
the dependency graph. Verify byte-level reproducibility separately.

## Security advisory review

The December 2026 review identified advisories relevant to the ranges
allowed by the upstream manifests. Reassess the exact resolved plan including
native code and vendor backports before releasing a binary.

| Package | Static scope and remaining check |
|---|---|
| aeson 2.2.5.1 and text-iso8601 | The selected SimpleX fork checks both exponent bounds in withBoundedScientific. Upstream text-iso8601 0.1.1.2 adds a year-length bound. Both packages are local solver inputs. [HSEC-2026-0007](https://haskell.github.io/security-advisories/advisory/HSEC-2026-0007.html) and [upstream Aeson fix](https://github.com/haskell/aeson/commit/42775f45ff8dad934d44617f6f38ee874e1c9df1). |
| crypton 2.3.* | Recheck the resolved release when reviewing the earlier 0.34 advisory. MQ's sign' derives the Ed25519 public key from the private key for each signature. Review callers in the complete TLS and certificate dependency closure. [HSEC-2025-0002](https://github.com/haskell/security-advisories/blob/main/advisories/published/2025/HSEC-2025-0002.md) |
| http2 4.2.* | The advisory concerns validation of incoming HTTP CONNECT requests by a server. The XFTP path inspected here opens an HTTP/2 client and the local admin socket uses its own framing. Check the final component set before enabling any server features. [HSEC-2026-0015](https://github.com/haskell/security-advisories/blob/main/advisories/published/2026/HSEC-2026-0015.md) |
| JuicyPixels 3.3.* | Versions before 3.3.10 include affected BMP/TIFF decoders. SimpleX.Image dispatches the avatar to the JPEG or PNG binding. Keep BMP/TIFF outside this path and verify any new image consumer. [HSEC-2026-0017](https://github.com/haskell/security-advisories/blob/main/advisories/published/2026/HSEC-2026-0017.md) |

Track newer SQLite and SQLCipher fixes against the bundled C source. System
sqlite3 package updates do not replace this copy. The admin protocol accepts
typed operations and restoration assumes authenticated offline snapshots.
Evaluate upstream database fixes and test migration compatibility before
changing the amalgamation. [SQLCipher release notes](https://discuss.zetetic.net/t/sqlcipher-4-5-2-release/5502)
and [SQLite vulnerability assessments](https://www.sqlite.org/cves.html).

Check the plan for [Aeson 2.2.5.1](https://github.com/simplex-chat/aeson/tree/ffd6c0d89ab02b06991d8157724ba95885a72b34)
from `vendor/current/aeson` and text-iso8601 0.1.1.2 from `vendor/current/text-iso8601`.
The same archive supplies `attoparsec-aeson` 2.2.2.1. Its parser sources
match 2.2.2.0 and the manifest uses HTTPS for the upstream repository.
The client builds omit the server-only Warp fork. Cabal would otherwise
fetch and parse its manifest even when the library is absent from the plan.
The earlier `vendor/aeson` tree can remain on disk. Keep the Solo patch
scoped to the constructor used for encoding and decoding. The tagged-object
patch matches TaggedObject before adding the tag to the known fields,
both in generic decoding and in the Template Haskell parser. Preserve the
BSD license notices in the
dependency archives. [text-iso8601 release history](https://hackage-content.haskell.org/package/text-iso8601-0.1.1.2/src/changelog.md).

The SOCKS proxy and relay selection checks do not mitigate a defect in a reachable native
decoder or TLS library. Revisit upstream advisories and release notes before
each deployment. The upstream policy describes delayed public disclosure of
some security fixes. [SimpleX security policy](https://github.com/simplex-chat/simplex-chat/security).

## Platform boundaries

Linux amd64 and arm64 are the first build targets. Both require the matching
GHC 9.14.2 toolchain, SQLCipher/OpenSSL linkage, image libraries and native
assembler support. OpenBSD uses rc.d and the POSIX credential mode checks.
Check SQLCipher linking with the installed OpenSSL-compatible provider, C
assembly and directory fsync on the target filesystem before qualification.
The source uses CPP to restrict Linux credential ACL access to Linux builds.
Other BSD systems have no maintained supervisor integration or build result.

## Retry implementation

`patches/simplexmq-retry.patch` adds bounded jitter to the agent's SMP resubscription
timer. Each wait uses 75 to 100 percent of the current interval. The
geometric progression remains capped by the configured maximum. A foreground
transition or a network-online event may still wake the worker early. The
agent keeps retrying outstanding subscriptions while active. Other message,
quota and connection retry policies belong to the controller and agent.
An early wake-up of a queue retry lock now cancels its timeout with the worker.
This avoids accumulating detached sleeping threads on repeated wakes.
Inspect both timer paths when rebasing the patch.

## License decision

Ianus uses AGPL-3.0-only. The SimpleX Chat Cabal package declares AGPL-3 and
ships the GNU AGPL v3 text. SimpleXMQ declares AGPL-3.0-only. This choice
keeps the combined application and the modified MQ source under version 3.
Preserve copyright and license notices and provide corresponding source for
any future distribution; review AGPL section 13 for a modified network
service. A binary release also needs an inventory of resolved native and
Haskell dependencies and their notices. No binary distribution is part of
this initial delivery.

Historical sources include [Chat](https://github.com/simplex-chat/simplex-chat/tree/8a2524bc8fd621ac9ee3912b566a596ecadb1470),
[MQ](https://github.com/simplex-chat/simplexmq/tree/58b9ad474a6c49d2a7537d5bc4373567363feafe),
[upstream dependency list](https://github.com/simplex-chat/simplex-chat/blob/8a2524bc8fd621ac9ee3912b566a596ecadb1470/cabal.project),
[MQ license](https://github.com/simplex-chat/simplexmq/blob/58b9ad474a6c49d2a7537d5bc4373567363feafe/LICENSE).

## Relay selection and URI encoding

The queue audit uses the MQ agent's local `getConnectionServers` API.
Ianus compares DNS aliases using ASCII case folding. The local listener
checks apply to the queues backing issued links. A peer can choose a
different reply server. Independent host and proxy controls govern egress.


`patches/simplexmq-ipv6.patch` covers the authority encoder independently
of retry behavior. A numeric IPv6 address may occupy the last position in a multi-host server
URI. The historical encoder appended the service port to its plain
IPv6 spelling, so parsing a generated URI could change the address or lose
the port. The authority encoder brackets that final literal whenever a port
is present, including in the legacy single-host encoder. Existing clearnet
and onion names and TLS or SOCKS destination bytes retain their spelling.
ConfigSpec exercises the patched public and authenticated-server encoders.
Recheck every MQ patch in preparation order at each commit.
Test real IPv6 link exchange with
the operator's private relay before deploying the change.
