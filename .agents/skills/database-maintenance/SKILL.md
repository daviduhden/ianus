---
name: database-maintenance
description: Review SQLite, SQLCipher and PostgreSQL changes when touching schemas, link persistence, migrations, backup or recovery.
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

# Database maintenance

Start with `src/Ianus/Database.hs`, `StoreOptions.hs`, `LinkRegistry`, `Storage.hs`, `cabal.project.postgres`.
Compare all three driver selections before tracing identity binding, opening, migration and restoration.

## Review procedure and regression risks

Review both branches of Ianus.Database and Ianus.StoreOptions against
Simplex.Chat.Options.DB and the agent store selected by client_postgres.
Check the Cabal plan for matching flags in all three packages. Compare
SQLite and PostgreSQL column types, byte encodings and query limits. Use
backend-specific SQL fragments such as `invitationLength` instead of
SQLite-only functions on PostgreSQL bytea columns; the migrated invitation
query is exercised on both hosted backends. Keep the SQLite statement cache
disabled unless every dynamic query is converted to a bounded prepared set.

## PostgreSQL driver and binding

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
for integration. Follow [the PostgreSQL recovery guide](../../../docs/administration/postgresql.md).

## Registry and SQLCipher

Check link issuance against the configured SMP identity. Review the registry schema and private directory permissions together. Check duplicate rejection across both URI kinds, including after restart. SQLite uses two tables. PostgreSQL uses a shared digest index and verifies exact URI bytes.

Check the registry mode before opening a backup. Plaintext exposes the WAL
flag directly. With SQLCipher reject WAL sidecars before opening and check
journal mode on the keyed connection. Keep the key pragma first, restrict
its input alphabet and test wrong keys against a closed disposable copy.
Never enable SQL tracing or load deployment links-key in a test fixture.

After changing the imported cabal.project, resolve the PostgreSQL plan
with a fresh build directory. Check package origins as well as flags.
For sqlcipher-simple, check fieldWith on the last column and on exhausted
input. Both a missing value and a column past the declared count must
return ColumnOutOfBounds with the one-based column number.

Keep direct-sqlcipher on the checksum-verified archive path. Check which C
sources its Cabal manifest compiles before updating the SQLCipher pin and
record both the OpenSSL wrapper and the amalgamation hashes. The tracked
amalgamation does not require the separate gitlink or its history.

When auditing SQLite qualifier warnings, trace writes through the pointer
returned by string functions. Shadow-table lookup copies the base name
with the database allocator and preserves the full name for validation.

## Deployment and restore

Compare scripts/install.sh defaults against config generate for both builds.
The backend checks enter .github/build.sh through build-record.py guarded.
Review both source lock digests before treating the two runs as comparable.
For PostgreSQL recovery review the offline audit query and the dump table
list with both upstream suffixes and the registry DDL. Keep verification
independent of pg_restore until the entire dump has been authenticated.

Review the offline inventory and database preflight together. Authentication
of the complete closed directory complements structural and key checks.
Keep the manifest, build record and independent backup key outside state.
Compare the same checks after an ownership remap on a disposable restore.

## Acceptance

Check missing components, wrong keys and interrupted restore on disposable copies. Preserve identity and quota accounting across reopen.

Consult the [technical guide](../../../docs/administration/recovery.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
