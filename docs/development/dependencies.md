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

The [revision file](../../simplex.lock) contains exactly two rows, each
with a full lowercase Git commit ID followed by its source name.
`scripts/prepare-sources.sh` fetches those commits and verifies the IDs
before applying any patches. A stale local snapshot must be prepared again.
It rejects stale `vendor/.prepare.*` directories rather than reusing or
silently deleting interrupted work.

The script detects the selected upstream API generation from source
markers. SimpleX Chat and SimpleXMQ must use the same encoding generation;
an incompatible pair stops before any patch is applied. It selects the
matching MQ patch variants, verifies that the unselected variants do not
apply, and writes `vendor/current/upstream.project` with the matching
compile-time compatibility flags as package `ghc-options` entries using
`-optP-D...` CPP definitions. `cabal.project` imports that generated file.
The hosted build rejects Cabal project parsing warnings so a compatibility
flag cannot be silently ignored. The file is covered by the snapshot tree
digest and input checks.

## Daily updates

At 04:23 UTC each day the [updater](../../.github/workflows/update-simplex.yml)
resolves `refs/heads/master` independently for
[SimpleX Chat](https://github.com/simplex-chat/simplex-chat) and
[SimpleXMQ](https://github.com/simplex-chat/simplexmq). To retry the whole
selection on demand, use `gh workflow run update-simplex.yml --ref main`.

The resolver compares the candidate with the file at the triggering commit.
Both reusable workflows receive that pair in separate read-only jobs. They
replace the revision file only in their disposable checkouts and run even
when neither upstream changed. No shared build, dependency or prepared-source
cache is restored between runs; each check builds from a fresh runner state
and verifies its own source manifest. Each job prepares twice from scratch,
compares the manifests, checks that repeat preparation preserves the
selection inode and timestamp, and retains its `sources.lock` artifact for
14 days. Each job checks that changes to the pins, patch residue, changed
source bytes, changed generated upstream flags, changed preparation inputs
and a modified manifest invalidate a disposable copy. A failed preparation
keeps a private diagnostic log artifact and adds the failing revisions and
recent patch diagnostics to the run summary. After preparation succeeds,
the job verifies the selected tree again even if compilation fails, unless
the run is canceled. A separate read-only job checks both job results. Each
backend hashes the first two rows of its prepared manifest. Both hashes must
match the resolver's candidate digest, and both complete manifest digests
must match each other. The workflow summary lists the recorded and proposed
commits and both job results.
See the [regression guide](regression-prevention.md) for examples
of preparation and tool download failures.
A private advisory warning still requires operator triage.

The hosted checks use fresh build directories. They download the GHCup
binary and metadata with bounded retries and verify both SHA-256 values.
If the raw metadata download fails, the GitHub contents API supplies
the same revision. A checksum mismatch stops the job on either path.
When updating the compiler or runner, review the metadata commit in
[check.sh](../../.github/check.sh), check both tool entries for the target
platform and update its digest together with the revision. A download
failure before tool selection can leave a fresh runner without metadata.
Check the first HTTP error before investigating solver or compiler output.

Only the isolated writer receives repository write access. It constructs
the two rows from the resolver outputs without checking out or executing
upstream files. It skips unchanged pairs and verifies the reconstructed file
against the resolver's SHA-256 digest. GitHub creates a single commit
for a changed pair only if `main` still points at the tested IANUS revision.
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

Use `scripts/prepare-sources.sh --verify` to validate the existing selection
without downloading or changing files. Run it outside a guarded build.
It checks the relative selection link, manifest name and encoding, the
first two rows against the lock, input hashes, generated upstream flags and
tree contents. `scripts/build-record.py check-backend` also verifies the
selected source record, local package origins and the expected driver set
for both backends. Retain an independent copy of the expected manifest for
comparison. An offline check cannot authenticate a replacement of both the
tree and its record.

Preparation rejects Chat patches whose reverse already applies to the clean
export. It checks each patch before applying it and verifies its result
with a reverse dry run before the next change. It also requires a second
forward check to fail. The Chat series repeats both checks on the final tree.
Later driver patches can change context used by earlier ones. Every patch file must appear exactly
once in the explicit series. Missing files, rejected hunks, leftover
`.orig` or `.rej` files, and unreviewed MQ native gitlinks stop selection.
The preparation script also requires the patched
`Simplex.Messaging.Transport.Finished` module to exist with its expected
module header; offline verification rejects a snapshot missing that file.
When a patch fails, compare the selected revisions and the named file in
the failing job with the last passing pair. Inspect the upstream change
before deciding whether to remove or regenerate a patch. See the
[Chat patch review and regeneration procedure](patch-maintenance.md).

Compare GHC boot libraries, Hackage index states, SOCKS and CBOR
revisions, and the package supplying `Data.ByteArray` across the IANUS,
Chat and MQ projects. Review the Chat project's preferred MQ revision
against the independently selected MQ commit. A matching version bound
does not establish protocol compatibility. Inspect changes to pending
event order, shutdown, migrations and remote control requirements.
The three local Chat changes cover constraint evidence, command guards
and quiet group rejection. The local MQ changes cover retry jitter and
cancellation, IPv6 authority bracketing, GHC 9.14 warnings and TLS Finished
access, PostgreSQL field instances and the SQLite ShortByteString field
instances. IPv6 and SQLite ShortByteString changes have explicit legacy and
builder variants selected by the detected API generation; see
[patch maintenance](patch-maintenance.md#simplexmq-patches-and-revision-specific-variants).
MQ removed the unused subscription helper in
[165ac04](https://github.com/simplex-chat/simplexmq/commit/165ac049c35a476a1cb1f43da78cb2e6ea7d054a).
Do not reintroduce a guard for that obsolete definition.

The builder API changed `strEncode` and `smpEncode` to return a
`SizedBuilder` and added `strEncodeBytes`, `smpEncodeBytes` and
`Encoding.Builder`. IANUS routes these differences through
`Ianus.Upstream`: encoding helpers switch to the byte-producing API, the
legacy server encoder uses `buildBytes`, and `toDBOpts` passes the new
`cacheStatements` argument as `False`. IANUS uses bounded dynamic SQL for
invitation reconciliation, so enabling the new per-connection statement
cache could retain one prepared statement per distinct ID list for the
process lifetime. The same module adapts the SQLite `DB.open` argument in
tests. Newer MQ also allows an effectively unbounded agent message queue
through `msgQLimit`; `Ianus.Network` sets it to the previous `tbqSize`
bound so the long-running gateway keeps bounded backpressure.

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

The `base64-bytestring` fork is pinned in `cabal.project` at
`7d4eb383db1ff7876331e8cc568eee199717429f`, matching the current
Chat/MQ project files. It adds `encodeInto` and `encodedLength`, which
`Simplex.Messaging.Encoding.Builder` uses. The fork keeps package version
1.2.1.0, so without the source-repository pin the solver would select the
Hackage release that lacks those functions.

The driver-only ShortByteString patch keeps conversions with the SQLCipher
and PostgreSQL class definitions. The selected MQ variant removes the
matching MQ SQLite orphan instances. Apply the driver part after both
driver patches and the MQ PostgreSQL patch, then apply the selected MQ
variant. Preserve strict conversion and the separate PostgreSQL Binary
instances. No stored representation changes.

The helper switches `vendor/current` to a completed snapshot directory named
from the SHA-256 digest of its source record. Earlier snapshots remain
available. The [guarded build](build-record.md#compare-manual-checks)
locks publication and rechecks the selected source record at completion.
Use separate checkouts for concurrent builds. Preserve local
modifications outside generated trees and monitor disk use before preparing
again. Review the resolved plan to confirm both local packages are selected.
Record the IANUS revision with the [build inventory](build-record.md).
If preparation fails, stop
the build. An older local package tree may still be present. Resolve the
failure before building again. Even a cleanly applied patch needs review
against the selected sources.

## Controller review checklist

The client_library flags omit the terminal/bot executables and server-only
modules. IANUS uses `execChatCommand'` in the official controller's `ReaderT`.
It does not call the interactive terminal parser for administration. It
uses the upstream parser's pure defaults for ChatOpts and overwrites network
options before constructing the controller. SimpleX Chat's terminal bot
helper is an alternative starting point, but it couples startup to terminal
behavior and supplies less control over admission and resource ownership.
The agent protocol alone lacks the chat identity, address and request model.

Trace profile and controller creation in Simplex.Chat and Library.Commands.
Trace incoming requests in Library.Subscriber and Store. Trace reconnect and
transport selection in the prepared MQ Agent.Client, Messaging.Client,
FileTransfer.Client and Transport.Client. Address commands are APICreateMyAddress,
APIShowMyAddress, APIDeleteMyAddress and APISetAddressSettings. Each call
specifies the gateway user ID. They operate on user contact links distinct
from one-time invitations and server URIs. Compare IANUS's index state and
fork list with both upstream projects at the recorded commits. A solver run
and native build are required for every proposed deployment.

## Native components and reproducibility

The direct-sqlcipher fork compiles its bundled SQLite/SQLCipher amalgamation
(SQLCipher 4.5.2 community, SQLite 3.39.2 in the pinned C source)
with SQLITE_HAS_CODEC and SQLCIPHER_CRYPTO_OPENSSL when openssl is selected
and systemlib is disabled. SQLite alone accepts unknown pragmas silently.
IANUS checks cipher_version on an in-memory connection before opening an
encrypted database pair. MQ links libcrypto and uses portable blst C and
assembly. OpenSSL development headers must match the target architecture.
Source preparation verifies the pinned direct-sqlcipher archive at
`4cd53db5ffebb43e2431afddd567bb73bf1b4135` (SHA-256
`ce218b9152b15fbaccae04fac2478debf2a0cb3b2dd3416ceb0c5b6443075fe6`). Its
Cabal package compiles `cbits/direct-sqlcipher.c`, a wrapper around the
tracked `cbits/sqlite3.c` amalgamation that registers an OpenSSL initializer
with `OPENSSL_INIT_NO_ATEXIT` so OpenSSL remains usable at process exit.
It does not fetch the unused SQLCipher submodule or its historical Git
objects. The build inventory records both the wrapper and amalgamation
SHA-256 values. The patched library lives in
`vendor/current/direct-sqlcipher` so old prepared trees can coexist with the
GHC 9.14 build. The Typeable patch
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

For each build, retain the compiler and Cabal versions, OS and
architecture, compiler toolchain and native package versions, verified source
archive digests, `sources.lock`, applied patch digests and dist-newstyle/cache/plan.json.
Resolve and freeze the plan on each target before comparing it with the other
architecture. Compare like-for-like rebuilds using a preserved copy of the
prepared input trees and a populated local package cache in an isolated lab.
Re-running preparation reads the same pair until `simplex.lock` changes.
Keep both resulting binaries and hashes with their build records. The source record covers only part of
the dependency graph. Verify byte-level reproducibility separately.

## Security advisory review

Upstream constraints can overlap advisory ranges. Reassess the exact resolved plan including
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
Keep the Solo patch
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

IANUS uses AGPL-3.0-only. The SimpleX Chat Cabal package declares AGPL-3 and
ships the GNU AGPL v3 text. SimpleXMQ declares AGPL-3.0-only. This choice
keeps the combined application and the modified MQ source under version 3.
Preserve copyright and license notices and provide corresponding source for
any distribution. Review AGPL section 13 for a modified network
service. A binary release also needs an inventory of resolved native and
Haskell dependencies and their notices.

Check the license files and package manifests in the prepared snapshot
for each build. The [source command](../administration/source.md) distributes a snapshot
of main. Operators serving a modified or older binary need to make the
corresponding source available separately when those sources differ.

## Relay selection and URI encoding

The queue audit uses the MQ agent's local `getConnectionServers` API.
IANUS compares DNS aliases using ASCII case folding. The local listener
checks apply to the queues backing issued links. A peer can choose a
different reply server. Independent host and proxy controls govern egress.


The MQ IPv6 patch has legacy and builder variants selected by the detected
API generation. A numeric IPv6 address may occupy the last position in a
multi-host server URI. The historical encoder appended the service port to
its plain IPv6 spelling, so parsing a generated URI could change the address
or lose the port. The authority encoder brackets that final literal whenever
a port is present, including in the legacy single-host encoder. Existing
clearnet and onion names and TLS or SOCKS destination bytes retain their
spelling. ConfigSpec exercises the patched public and authenticated-server
encoders through the compatibility helper.
Recheck every selected or alternate MQ patch in preparation order at each
commit. Test real IPv6 link exchange with the operator's private relay
before deploying the change.
