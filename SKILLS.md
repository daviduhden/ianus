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

# Maintenance playbook

## Controller and schema review

Compare each constructor, exported module, record label, migration, SQL column
and response case against the revisions in cabal.project and scripts/prepare-sources.sh.
Inspect Simplex.Chat, Library.Commands, Library.Subscriber and Store.Profiles.
Trace new and restored profiles separately. Check exception paths between opening
each store, starting workers and entering the administration loop.

Review both branches of Ianus.Database and Ianus.StoreOptions against
Simplex.Chat.Options.DB and the agent store selected by client_postgres.
Check the Cabal plan for matching flags in all three packages. Compare
SQLite and PostgreSQL column types, byte encodings and query limits.
Trace guardedChatRef through each destination lock. Compare direct and
group commands with the same numeric ID and reject scoped sends.
Trace the notice argument through removeCustomer before the deletion lock.
Compare both relay overrides and the effective network configuration after
the controller reapplies parsed options for a restored identity. Check
the default ChatHooks constructor separately from the Ianus opt-in.
Use [the patch procedure](docs/development/patch-maintenance.md) on the pin and candidate.
Verify a missing schema or local binding stops startup before migration.
Check the PostgreSQL plan selects vendor/current/postgresql-simple. Apply
the PostgreSQL patches against the recorded sources and confirm there is
one FromField instance each for Word16 and Word32 in the class module.
Preserve Int64 range checks and recheck all libpq result constructors
without weakening -Werror. For a live test use zero, the maximum, negative
one and one above the maximum for each unsigned type.
Check the driver dependencies of all three libraries with
`scripts/build-record.py check-backend postgresql` or the sqlite variant.
Review Ianus.LinkRegistry.Postgres with the session lock, quota and replay
checks in GatewaySpec. Reject legacy local archives before creating a binding.
Keep the three schemas together and use only a disposable PostgreSQL cluster
for integration. Follow [the PostgreSQL recovery guide](docs/administration/postgresql.md).

For `/source` review both the embedded helper and the agent's send
lifecycle. Confirm `snd_files.path`, `user_id`, `failed`, `deleted`
and the status encoding in both upstream schemas. A successful
APISendMessages result can precede encryption. Keep the unique input
until the agent releases it, including across restart. Keep GitHub out
of relay fixtures. Review SOCKS remote DNS, inherited environment, GNU
tar exclusions and the per-conversation budget on every transport change.

## Transport review

Trace getProtocolClient, getXFTPClient and getSMPProxyClient to their socket or
forwarding call. Check the actual host, port, protocol and CA before lookup.
Inspect the hs-socks fork with a numeric listener and a named destination.
Review alternate agents, notifications, directory lookup, badge services and
link previews when updating either dependency. Trace startBadgeWork to its
controller setting (currently storeServiceAddress). Check that networkConfig
clears a supplied address in both direct and proxied configurations even
when the upstream default is already Nothing. Keep the upstream short-link
index stable; peer rendering and local authorization are different operations.

## Supervision and packaging

Review both lock lifetimes, file descriptors, Unix socket permissions, queue
bounds, signal cleanup and the revocation marker ordering. Compare systemd paths
with AppArmor and nftables. A change to the proxy listener requires an equivalent
firewall change. Operations under an untrusted or shared service UID are outside
the security model.

The Linux Ianus runtime enumerates NUMA nodes during startup. Keep the
AppArmor read rule scoped to the exact `/sys/devices/system/node/`
directory so enumeration does not grant access to descendant paths.

## Validation handoff

The unit suite, real local-relay suite and manual network/failure matrix are
distinct. Record exact versions, environment and observed outcomes separately.
Static inspection cannot establish compilability, leak freedom or crash safety.

When reviewing documentation-only diffs, compare against the worktree as
it stood before editing, including untracked source modules. Check both
CPP branches and preserve comments used as tool directives. The CLI embeds
config/ianus.toml and the source worker embeds scripts/source-archive.py.
Even comment changes there alter runtime bytes. Explain those contracts at
the embedding sites. The inventory also fingerprints both Cabal project files.

In CPP-enabled Haskell modules, concatenate SQL fragments explicitly.
A trailing backslash splices lines before GHC can parse a string gap.
Check the preprocessed text for both database drivers.

## Administrative changes

Review both CLI and daemon validation. Count wire lengths in UTF-8 bytes. Check that callers waiting in the listen backlog cannot submit an operation after abandoning the connection.
Inspect the official command response for partial success. Verify that a
lost acknowledgement cannot trigger automatic resubmission. When updating
profile fields, check both upstream Profile and LocalProfile plus their
conversion, and cover reloading an existing identity.

For invitation changes, check capacity against both established contacts and
persisted outbound reservations. Exercise an interrupted export and a restart
with outstanding invitations. Compare the aliases in the emitted SMP queue
with the configured relay, including its fingerprint and effective port.

## Group reconciliation

Compare `InvitationRole.chatKind` with both store schemas, the discovery
query and the guarded export query. Check `APIGroupLinkMemberRole` under
the group lock against the exact URI and old role. Test mixed audiences
and private contact bindings. For channels trace `APINewPublicGroup`,
`channelSubscriberRole` and `memberJoinRequestViaRelay` together. The
posting role in a roster is insufficient evidence of relay admission.
The upstream command module enables OverloadedLists. Use explicit role
comparisons or a concrete list type in guard predicates to avoid ambiguous
Foldable constraints. Recheck both backends after changing the guard.

Trace the active user's own membership and its local group ID across invitation,
promotion, demotion and restore. Check both kinds of incoming invitation.
Use the store and typed controller responses to resolve delayed signals.
Distinguish a missing local link from a failed lookup or a changed relay.
Administrators on other clients have separate stores and capabilities.
A link or QR that a recipient has already copied is outside local control.
When adding a controller operation, trace it through Library.Commands to the
mutation and the response. Review partial success before permitting retries.

## Reviewing chat operations

For private slash aliases keep the original spelling in PublicRequest
through the final stored-item comparison. Normalize the command for
routing only. Check multi-word actions with Simplex.Chat.Markdown.
Native quotes must use the validated incoming item in the same direct
chat and a fixed command allowlist. Exclude free text, confirmation
codes and bearer links. Keep group admission independent.

Compare Public.Catalog with Protocol, CLI and the command parity fixtures.
Keep TOML decoding and direct chat language selection on the same parser.
Check every Public.Language phrase against the UTF-8 reply limit. Translate
only known status fields in chat, preserving identifiers, personal data,
command spelling, the local wire protocol and group language isolation.
A direct operator needs a session grant bound to the original agent
connection. Keep group admission and dispatch on `groupRequest`. Only a
verified current-group link (including QR) or the source attachment may
leave that branch. Check disabled downloads and errors for silence. On
upstream changes compare `requirePrivateLink` with `getContactGroupPreferences`
and check the requesting contact's roles before and inside the send guard.
Review imported contact links and domains before subscriber startup.
Keep grant changes serialized with confirmation consumption and the
private Unix handshake. Recheck both the initiating and confirming items.
Guards inside upstream contact and group locks must never reacquire those
locks or the gateway mutex. Check the subscription boundary and the exact
stored body after waits. Preserve uncertain reservations and avoid logging
chat text. Test the transport separately from actor authorization.

## Reviewing build diagnostics

Compare every native directory in simplexmq.cabal with the gitlinks in
the selected MQ tree. Keep the approved repositories in prepare-sources.sh
and the required NATIVE set in build-record.py in sync. Recheck both
Client.hs import blocks when refreshing the Dict warning patch.
Verify one ShortByteString encoder and decoder in each driver and the
extra Binary pair in PostgreSQL. Remove the matching MQ instances together.
Check the upstream KeyHash and THOnionHost payload types in both server
validation and relay fixtures. Convert onion bytes without re-encoding them
and keep the fingerprint length check in bytes.

When collecting warnings across both backend builds, compare the SimpleX
revisions in their source locks. Group shared diagnostics by file and
location and check backend-specific CPP paths separately. Restore
`--ghc-options=-Werror` in `.github/build.sh` before final validation.
Require both backends to pass on the same Ianus commit. Check the two
backend verification lines in each log and the final unit suite result.
The hosted runner compiles the private relay fixture without running it.

Compare the hosted inventory with the final solver plan before unit tests
replace it. Keep the report and OSV matches in the private staging directory.
Check feed revisions separately from source lock equality. Treat advisory
warnings as a request for private range and backport review. When dispatching
dependency review, compare the pre-change commit with the selected head.
Verify that PR runs still use both SHAs from the event.

## Reviewing knowledge changes

Use Python 3 and Git. From inside the checkout, the following commands
inspect the worktree or compare a committed revision to its merge base.

```sh
python3 scripts/validate-agent-knowledge.py --scope worktree
python3 scripts/validate-agent-knowledge.py --scope range --base BASE --head HEAD
```

Worktree mode includes untracked, non-ignored files and tracked changes
relative to HEAD. Range mode reads both guides from Git objects. Both
guides must contain their required headings. A nonempty diff must add or
revise prose in at least one guide. Comments, headings, reordered lines
and spacing alone do not qualify. Review the substance of the added line
against the changed behavior. Use --format json for automation. Exit
codes are 0 for success, 1 for a policy finding and 2 for an input or
Git error.

For a manual dispatch covering several atomic commits, set the workflow's
`base` input to the commit immediately before the first change under review.
Leaving it empty checks only the dispatched commit against its first parent.
Inspect the same range locally before dispatch. If the range lacks guidance,
record the maintenance decision alongside the change.

Resolve master once per upstream in the daily job. Check that the two
reusable workflows use the same candidate pair and distinct concurrency
groups. Compare both source lock digests before allowing publication.
Keep the writer isolated from checkout, build code and artifacts. Require
the tested main head for the atomic update. Check that unchanged revisions
still run both builds and skip the commit. Compare upstream manifests,
constructors, migrations and gitlinks when reviewing an automated update.
Keep standalone dispatch for both builds and the manual knowledge check.
When checking a range ending in an automatic pin update, include the
associated maintenance guidance in the range. A pin file alone carries
no guidance. Review workflow
dependency changes with read-only graph access and no PR checkout. Verify each
action SHA against its publisher's release and check advisories manually.
GitHub does not generate Dependabot alerts for SHA references. Check the
[repository security settings](docs/security/github-security.md) before adding any
CodeQL workflow to avoid conflicting with default setup.

Use check.yml for SQLite3
with SQLCipher and check-postgres.yml for PostgreSQL. Review the shared
`.github/prepare.sh`, `.github/check.sh` and `.github/build.sh` with both callers.
Check GHCup metadata and its digest against the selected tool releases.
For hosted PostgreSQL tests, verify pgcrypto availability and restrict
IANUS_CI_PG_SOCKET to the fresh cluster in the private job directory.
Verify that every Cabal step uses the selected project and that the binary reports the
expected backend before running unit tests.

Use .sh for POSIX shell scripts and .ksh for Korn shell scripts. When renaming one,
check Cabal source lists, workflow commands and installation examples. Install
the OpenBSD service script as /etc/rc.d/ianus so rcctl uses the service name.

Keep GHC2024 in the common Ianus settings. Check local helper types under
MonoLocalBinds when migrating modules and keep extensions outside the
edition, such as DataKinds and LambdaCase, explicit where needed. Build
both test suites with each backend to cover conditional modules.
When refreshing the Typeable patches, preserve decoder constraints
and runtime casts. Verify the patched SQLCipher path against the source
inventory and the Cabal plan.

Check both client plans for attoparsec-aeson under the Aeson archive
and yaml under vendor/current. Compare parser sources before changing
either origin. Keep the server-only Warp fork out of the client project
unless a selected target actually depends on it.

After changing the imported cabal.project, resolve the PostgreSQL plan
with a fresh build directory. Check package origins as well as flags.
For sqlcipher-simple, check fieldWith on the last column and on exhausted
input. Both a missing value and a column past the declared count must
return ColumnOutOfBounds with the one-based column number.

Verify GHC 9.14.2 and cabal-install 3.16.1.0 in the runner and the
inventory. Chat supplies its own GHC 9.14 support since 676efa9.
Compare the library stanza and both client_postgres branches before
updating the Chat patches. Verify each patch independently on clean
sources, then check the series in preparation order and test that a second application fails.
Keep the TLS deprecation exception confined to Transport.Finished. Compare
client Finished bytes on full and resumed TLS 1.2 and TLS 1.3 before
changing either accessor.

When updating toml-parser, unwrap each nested MkTable including group
overrides. Test duplicate quoted keys, non-text server values, Unicode
profile text and both backend templates.

Keep OpenBSD rc.d checks scoped to ksh. On Linux, ShellCheck cannot
inspect the target's rc.subr. Annotate its external configuration
variables at their assignments so unused local variables still surface.

For a vendored Aeson build failure, check both encoding and decoding
against the pinned compiler. Check both exponent bounds in the fork before
applying the Solo constructor patch. Pin the exact Hackage timestamp reported by
Cabal when the requested snapshot falls between index entries.

For public profile defaults, keep the embedded config/ianus.toml template
and the dual-network example in sync. Preserve the operator's configured
capitalization when applying the SimpleX display name.

When reviewing Aeson TH parser changes, check empty field lists as well
as nonempty records and positional products. Preserve field order and
the generated array-length and unknown-field checks.

For unused SimpleXMQ packages, compare direct imports with the modules
enabled by client_library. Keep a server-only dependency and its original
compiler-specific bounds in the server build when removing it from the client.

When removing an unused upstream parser, check the library and upstream
test imports separately. Keep the original version bound on any dependency
that moves from the library to the tests.

Treat GHC warnings as errors in both backend builds. Compare diagnostics
by backend, package and source location. Run ShellCheck on the shared
script, yamllint --strict and zizmor on all workflows, and actionlint on
the callers. Keep the tool path and project selection local to the script.

When reviewing a redundant constraint on a role-indexed GADT, check which
constructors the public signature permits. Preserve that boundary when
making the evidence explicit in the implementation.
For SimpleX Chat item construction, trace both the parsed and unparsed
paths. Removing ChatTypeI from mkChatItem_ alone can move the diagnostic
to mkChatItem and the send and receive helpers that call it.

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

In controller startup and admission hooks, distinguish database options
from transaction handles and group records from CLI parser combinators.
GHC checks for shadowing of imported names as well as local bindings.

Check link issuance against the configured SMP identity. Review the registry schema and private directory permissions together. Check duplicate rejection across both URI kinds, including after restart. SQLite uses two tables. PostgreSQL uses a shared digest index and verifies exact URI bytes.

Check the registry mode before opening a backup. Plaintext exposes the WAL
flag directly. With SQLCipher reject WAL sidecars before opening and check
journal mode on the keyed connection. Keep the key pragma first, restrict
its input alphabet and test wrong keys against a closed disposable copy.
Never enable SQL tracing or load deployment links-key in a test fixture.

Compare public commands with the pinned controller's received-item
constructors, store columns and broker timestamp semantics. Test exact text
and group scope separately from CLI parsing. Validate that an ordinary
member can request a link while revoked or unavailable authority prevents
export. Keep storage accounting independent of link enumeration.

Keep direct-sqlcipher on the checksum-verified archive path. Check which C
sources its Cabal manifest compiles before updating the SQLCipher pin. The
tracked amalgamation does not require the separate gitlink or its history.

Compare split SMP and XFTP configuration entries with the native multi-host
URI in tests. Preserve host order and verify authentication, port and pin
before passing the combined host list to the controller.

Check peer-selected reply routes separately from Ianus-issued invitation listeners.
Test a foreign peer relay for transport and reject the same relay in an issued link.

When auditing SQLite qualifier warnings, trace writes through the pointer
returned by string functions. Shadow-table lookup copies the base name
with the database allocator and preserves the full name for validation.


## Recovery and operational checks

Keep confirmation checks in two scopes. Recheck the initiating and
confirming items after the Unix handshake. Under the gateway gate use
only guards that never take it again. In particular compare the original
listener under the native group lock, even if the export budget is exhausted.
When editing admission SQL, inspect Contact.Admission and Group.Authorization
alongside the read-only roster queries. Keep diagnostic counters local.

Compare scripts/install.sh defaults against config generate for both builds.
The backend checks enter .github/build.sh through build-record.py guarded.
Review both source lock digests before treating the two runs as comparable.
For PostgreSQL recovery review the offline audit query and the dump table
list with both upstream suffixes and the registry DDL. Keep verification
independent of pg_restore until the entire dump has been authenticated.

For group rejection check the local member ID before dispatch and again
under the group lock. An ordinary joined group must survive a stale
rejection. For revocation, require the same local token and configured
listener twice, even if the public alias policy or roster budget prevents
export. Keep the durable marker before deletion and test the missing-link
state across restart.

Check negative control replies separately from lost acknowledgements.
Keep unknown mutation failures uncertain and diagnostics fixed. Compare
the health fields against both JSON parsing and the bounded STM counters.
Never infer delivery from a pending reservation after restart. A timeout
under the admission mutex must release the gate and reach supervision.

Review the offline inventory and database preflight together. Authentication
of the complete closed directory complements structural and key checks.
Keep the manifest, build record and independent backup key outside state.
Compare the same checks after an ownership remap on a disposable restore.
