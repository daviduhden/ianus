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

# PostgreSQL identity stores

Choose this build for a new deployment or to restore an existing IANUS
three-schema backup. It stores IANUS links alongside the client stores in SimpleX Chat and
SimpleXMQ. The default build still uses SQLite and supports SQLCipher.
The two builds cannot open each other's identity. There is no conversion
or import of unrelated PostgreSQL schemas.

## Upgrading an older PostgreSQL deployment

Earlier builds kept links in a local SQLite or SQLCipher archive. This
build refuses a local archive or a bound identity missing its links schema.
There is no automatic conversion. Keep the matching old binary, keys, local
state and database backup together until an offline migration has been
validated. Never delete or rename the old archive to bypass this check.
A migration must preserve every contact and generated URI including consumed
and revoked links, verify byte totals and kinds, and retain a rollback copy.

## Build

Follow the [build prerequisites](../../INSTALL.md#build-prerequisites).
Use the commands below in place of the SQLite build.
Add the libpq development files (libpq-dev on Debian) and install the
matching runtime library on the service host. Use Cabal with project import
support, such as the documented cabal-install 3.16.1.0.

```sh
scripts/prepare-sources.sh
cat vendor/current/sources.lock
cabal update --project-file=cabal.project.postgres
python3 -B scripts/build-record.py guarded sh -ec '
cabal build --project-file=cabal.project.postgres --builddir=dist-newstyle/postgres exe:ianus
python3 -B scripts/build-record.py check-backend postgresql --plan dist-newstyle/postgres/cache/plan.json
cabal list-bin --project-file=cabal.project.postgres --builddir=dist-newstyle/postgres exe:ianus
'
```

The [project file](../../cabal.project.postgres) imports the normal dependency
selection and sets client_postgres on ianus, simplex-chat and simplexmq.
Keep client_library on both upstream packages. Check these flags in
dist-newstyle/postgres/cache/plan.json. Use the same options on each
Cabal command and retain the source lock with the binary. Check
`ianus version` for `(postgresql)` after every update. The standard
build and SQLite deployment scripts select SQLite by default.

## Prepare a fresh installation

1. Use a dedicated UTF-8 database on a supported PostgreSQL release with
   pg_catalog.gen_random_uuid() (PostgreSQL 13 or later). Provide a
   dedicated login with CONNECT and CREATE on this database to create and
   own all three schemas. Keep other writers out. Superuser, CREATEDB and
   CREATEROLE are unnecessary. Reserve at least five connections per
   identity, including one shared by the link registry and session advisory lock. Connect
   directly to one writable primary. Transaction pooling, load balancing
   across servers and simultaneous active replicas are unsupported.

   Have the database administrator install `pgcrypto` in the `public`
   schema of the dedicated database. The MQ service queue triggers call
   `public.digest(bytea, text)`. Check that the service login can use
   that function after installation and after restoring a backup.
2. Use a new private state directory and a separate private runtime
   directory, owned by the daemon account, mode 0700. Install the binary
   reported above with `scripts/install.sh --postgresql PATH-TO-IANUS`.
   Use the same switch on upgrades. It selects the postgres-dsn unit
   and seeds a missing configuration. Existing TOML and avatar files are
   preserved. The unit and executable are replaced.
   For a manual installation generate a fresh
   configuration with the PostgreSQL binary's `ianus config generate`,
   review the relay settings, profile and paths, and install it without
   overwriting any previous deployment. Keep the other storage settings
   in that template. The following lines belong in its storage section.

   ```toml
   [storage]
   backend = "postgresql"
   encrypted = false
   encrypt_links = false
   ```

   Omitting backend selects SQLite for compatibility. The binary rejects
   mismatches. The encrypted setting controls SQLCipher for identity files.
   Protect PostgreSQL storage, logs and backups separately. Server creation
   passwords remain disallowed because IANUS cannot verify database
   encryption. Both SQLCipher settings must remain false. The links schema
   stores exact UTF-8 bytes and the link kind. A SHA-256 primary key covers
   both kinds. The quota counts URI bytes in the same transaction as the
   insert. Allow separate disk capacity for indexes, row overhead and WAL.
   Disable SQL, parameter and error-statement logging of sensitive queries.
3. Put a single libpq connection string in the private credential
   `postgres-dsn` (1–4096 printable ASCII bytes, optional final LF).
   A local Unix socket with peer authentication avoids a database password.

   ```text
   host=/run/postgresql port=5432 dbname=ianus user=ianus connect_timeout=5
   ```

   Keep secrets out of TOML, command arguments, logs and environment
   variables. Use a trusted service environment without inherited PG*
   settings. For TCP require certificate and hostname verification with
   sslmode=verify-full and a trusted CA. The SimpleX proxy does not route
   database traffic. Review egress rules and AppArmor local overrides for
   the intended socket or certificates.
4. For systemd, keep the source credential root-owned, mode 0600. If the unit
   still uses db-key, replace that mapping with this service drop-in. The empty
   LoadCredential resets all mappings. Remove any SQLite links-key mapping.

   ```ini
   [Service]
   LoadCredential=
   LoadCredential=postgres-dsn:/etc/ianus/postgres-dsn
   ```

5. With the service stopped, run the following as the service user with
   the configured directories present and CREDENTIALS_DIRECTORY pointing
   to a protected directory of service-readable credentials. For systemd
   use the [one-shot override](../../INSTALL.md#initialize-and-verify-the-service)
   with the same credentials, network policy and directory setup.
   Reload systemd after installing overrides. Start the regular service
   only after init succeeds.

   ```sh
   ianus config check --deployment
   ianus init
   ```

   The deployment check validates the credential envelope offline. The
   first init connects, saves a private ianus.postgres binding and creates
   ianus_TOKEN_chat_schema, ianus_TOKEN_agent_schema and
   ianus_TOKEN_links_schema. TOKEN is the
   32-character lowercase hex value in the binding. The daemon requires
   initialized state. On reopen it checks all three schema owners and the
   expected core tables before migrations; it does not validate every
   column, trigger or row at startup. The offline check below performs the
   deeper registry audit. The monitor stops the controller on a detected
   disconnect.

## Lock supervision

The lock and registry session uses a three-second lock timeout and an
eight-second statement timeout. After each five-second pause the probe has
a twelve-second budget including contention on the connection. Failure
reaches controller supervision. Blocking native calls and shutdown can
delay cancellation. This mechanism cannot fence another primary or provide
a hard deadline. Keep a single active writer and a libpq connection timeout.

## Backup and recovery

Stop all writers before upgrades or backups. Take one consistent dump of
the dedicated database including all three schemas, sequences and migration
history. Back up the entire state directory at the same stop, including
ianus.postgres, markers, revocations and group history.
Keep credentials and configuration protected separately. Use the same
trusted login as the daemon, a local socket with peer authentication,
a matching PostgreSQL client toolset and a private empty backup directory.
Set `PGHOST` to the socket directory and `PGDATABASE` to the dedicated database.
Confirm `PGPORT` and `PGUSER` also select the correct instance and login.
Keep secrets out of the environment. Use the [independent backup key and
build record](recovery.md#seal-and-compare). As the service user, with all
writers stopped, choose fresh absolute paths outside the state directory.

```sh
set -eu
umask 077
python3 -B scripts/check-postgres.py "$STOPPED_STATE"
(set -C; pg_dump -w -Fc > "$DUMP")
python3 -B scripts/snapshot.py seal "$STOPPED_STATE" "$MANIFEST" \
    --postgres-dump "$DUMP" --key "$BACKUP_KEY" --build-record "$BUILD_RECORD"
```

The offline check takes the directory lock and a transaction advisory
lock. It scans the archive in a read-only transaction for column, ownership,
primary key, digest and total byte mismatches. It prints no rows and never
repairs the registry. Allow time and I/O for a full scan. A failed check
requires investigation even if the daemon's cheaper startup check passes.

The version 2 manifest covers the private tree, binding, build record
and SHA-256 digest of the entire custom dump. At seal time pg_restore
lists the trusted dump so the tool can check for required table data
entries in the three bound schemas. This cannot prove a common backup
time, complete migration history or successful restoration. Protect the
dump and manifest with encryption and independent rollback protection.
Verify the restored private tree and original dump **before** pg_restore.

```sh
python3 -B scripts/snapshot.py verify "$RESTORED_STATE" "$MANIFEST" \
    --postgres-dump "$DUMP" --key "$BACKUP_KEY" --build-record "$BUILD_RECORD"
```

Select an isolated empty database with the original login and required
extension available. Confirm the destination independently before applying
the authenticated dump. Use a matching client and a fresh shell with no
inherited connection overrides.

```sh
export PGDATABASE="${RESTORE_DATABASE:?Set a dedicated empty recovery database}"
pg_restore --exit-on-error --single-transaction --no-password --dbname="$PGDATABASE" "$DUMP"
python3 -B scripts/check-postgres.py "$RESTORED_STATE"
```

Check the daemon's private DSN separately. It must reference the intended
restored database when the recovery copy is activated. Never
start two copies of a live identity.

Restore all three schemas with their original names and owner, the matching
private state tree and credentials before running the matching binary.
Confirm the expected identity, address and link history before reopening
access. If initialization was interrupted or any schema is missing,
stop and inspect both sides. Never delete the binding to bypass a failed
check. A new init with empty local state creates a different identity.

## Manual validation

The hosted PostgreSQL job gives the unit suite a fresh cluster on a
private Unix socket through `IANUS_CI_PG_SOCKET`. It applies the Chat and
MQ migrations, creates a linked user, closes both stores, and verifies
the identity after reopening with schema creation disabled. It also checks
unsigned field conversions at and beyond their limits. Both backend
suites check the invitation ID and queue projections with synthetic bytes
against the reopened Chat schema. A hosted PostgreSQL run fails if the
socket variable is missing. This fixture uses no relay.
Leave the CI variable unset for local tests.

Use the [private relay lab](../development/testing.md) and a disposable local cluster
with a fresh ianus_test database, port 5432, trusted private Unix socket
directory named /tmp/ianus-pg-SUFFIX (letters, digits, hyphens or
underscores), and a test login matching the local user. Clear inherited
libpq settings. Set IANUS_TEST_CONFIG to the private loopback fixture
with the storage settings above and IANUS_TEST_PG_SOCKET to that directory.

```sh
cabal test --project-file=cabal.project.postgres --builddir=dist-newstyle/postgres ianus-unit
cabal test --project-file=cabal.project.postgres --builddir=dist-newstyle/postgres ianus-integration
```

The integration fixture creates several independent sets of three schemas. Discard
the entire disposable cluster afterwards. Separately verify restart,
concurrent lock rejection, loss of a schema, failure of the lock session,
wrong credentials and coordinated recovery in that lab. Repeat the
default SQLite suites with the standard project and SQLite fixture.
