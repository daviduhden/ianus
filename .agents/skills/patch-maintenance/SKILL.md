---
name: patch-maintenance
description: Evaluate upstream API changes and regenerate minimal dependency patches when pins or source preparation change.
---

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

# Patch maintenance

Start with `simplex.lock`, `scripts/prepare-sources.sh`, `scripts/build-record.py`, `patches`, `cabal.project`.
Read patch history and check official interfaces first. Compare clean source copies at full commit IDs. Follow the patch guide for removal or regeneration. Detect the selected upstream API generation from source markers, never from branch names; reject incompatible Chat/MQ pairs. Keep legacy and builder variants for IPv6 and ShortByteString fields explicit and verify that the unselected variant fails. Keep the generated `vendor/current/upstream.project` inside the verified tree, use Cabal-supported `ghc-options: -optP-D...` entries, and update its documentation when adding a compatibility flag.

## Review procedure and regression risks

Compare every native directory in simplexmq.cabal with the gitlinks in
the selected MQ tree. Keep the approved repositories in prepare-sources.sh
and the required NATIVE set in build-record.py in sync. Recheck both
Client.hs import blocks when refreshing the Dict warning patch and anchor
shared hunks only on context common to both API generations. Keep the
`base64-bytestring` fork pin in `cabal.project` for the builder API. When
updating direct-sqlcipher, verify the tar digest, both C sources and the
OpenSSL at-exit wrapper recorded by the build inventory.
Verify one ShortByteString encoder and decoder in each driver and the
extra Binary pair in PostgreSQL. Remove the matching MQ instances together.
Check the upstream KeyHash and THOnionHost payload types in both server
validation and relay fixtures. Convert onion bytes without re-encoding them
and keep the fingerprint length check in bytes.

Check both client plans for attoparsec-aeson under the Aeson archive
and yaml under vendor/current. Compare parser sources before changing
either origin. Keep the server-only Warp fork out of the client project
unless a selected target actually depends on it.

Verify GHC 9.14.2 and cabal-install 3.16.1.0 in the runner and the
inventory. Chat supplies its own GHC 9.14 support since 676efa9.
Compare the library stanza and both client_postgres branches before
updating the Chat patches. Verify each patch independently on clean
sources, then check the series in preparation order and test that a second application fails.
Require a reverse dry run to fail on the clean Chat tree and succeed after
the series. Regenerate Chat patches from clean current sources rather than
editing old hunk line numbers, and test them on the pinned and candidate
pairs. Stage all new and modified files before generating a patch diff so
added modules are not omitted; verify patch-added files exist after applying
the series. Run scripts/prepare-sources.sh --verify outside the exclusive
build lock when authorized. Compare its digest with an independent manifest
and verify stale preparation directories, changed inputs and incompatible
API pairs are rejected.
Keep the TLS deprecation exception confined to Transport.Finished. Compare
client Finished bytes on full and resumed TLS 1.2 and TLS 1.3 before
changing either accessor.

## Vendored libraries

For a vendored Aeson build failure, check both encoding and decoding
against the pinned compiler. Check both exponent bounds in the fork before
applying the Solo constructor patch. Pin the exact Hackage timestamp reported by
Cabal when the requested snapshot falls between index entries.

For unused SimpleXMQ packages, compare direct imports with the modules
enabled by client_library. Keep a server-only dependency and its original
compiler-specific bounds in the server build when removing it from the client.

When removing an unused upstream parser, check the library and upstream
test imports separately. Keep the original version bound on any dependency
that moves from the library to the tests.

## Compiler failures and prepared snapshots

When Cabal reports several package diagnostics, check which package
actually stopped the build. Compare record patterns to their constructor
imports. Verify dependency patches in preparation order against the
exact commits in the job log or source lock and any fixed archives.
For unused imports, search the full upstream module including conditional
backend branches. Check line numbers after earlier patch hunks have shifted
the diagnostic location. When upstream removes a helper,
review its callers on both the pinned and candidate trees. Retire a patch
whose target disappeared from both. Compare the tree digest as well as
each input hash in both source manifests. Compare the pair digest from
each job with the resolver independently of full manifest equality. Repeat preparation must
preserve the verified selection timestamp. Exercise a stale Cabal plan
before compilation and review the invitation byte projections on both
reopened stores. Keep all prepared Cabal packages
under the selected snapshot and build outputs outside it.

## Acceptance

Confirm strict, independent application, deterministic repeat preparation and matching manifests. Preserve validated pins until both mandatory builds pass.

Consult the [technical guide](../../../docs/development/patch-maintenance.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
