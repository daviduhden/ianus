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

# Authenticating an offline recovery set

This procedure covers a cleanly stopped, established SQLite installation.
For PostgreSQL use the [three-schema recovery procedure](postgresql.md#backup-and-recovery).
Preserve the complete original first, including recovery files. Work on
a separate, private, encrypted volume under the dedicated service account.
Keep the source and every other copy fenced from the network and from
automatic restart. See [host migration](../../INSTALL.md#move-an-identity-to-a-new-host) for the full procedure.

## Seal and compare

Use Python 3.9+ on a local Unix filesystem with directory flock support.
Use trusted, private parent directories. The build record is the exact
[private inventory](../development/build-record.md) for the installed binary. Provide an
independent 32-byte random authentication key stored outside the state
and separate from the backup, db-key and links-key. Never put its value in
arguments, configuration, CI, or a terminal transcript.

For a new backup key only, with an existing private key directory and
the shell variables set to dedicated absolute paths, run the following
on the backup host. Keep the key securely for later verification.

    (umask 077; set -C; openssl rand 32 > "$BACKUP_KEY")

Set `STOPPED_STATE` to the state directory and `BUILD_RECORD` to the
installed build inventory. Choose an unused path for `MANIFEST`. Run the
scripts from the matching repository root.

After clean shutdown, seal the original before copying it. Keep the manifest
outside the state directory and protect it like the backup. The command
refuses an existing manifest. It synchronizes a private temporary file,
publishes it by hard link and synchronizes its parent directory. Use a
filesystem supporting these operations. After an interrupted publication,
inspect the directory for a leftover `.ianus-manifest-*` file or an
already published record. Verify before relying on either copy. Preserve the manifest and build record with
the encrypted backup. Keep an independent record of which snapshot is
current to prevent rollback to an older valid set.

    python3 scripts/snapshot.py seal "$STOPPED_STATE" "$MANIFEST" \
        --key "$BACKUP_KEY" --build-record "$BUILD_RECORD"

Copy the whole directory, including hidden files, group markers,
`ianus.source-tmp` and `ianus.xftp-tmp`. Drain [transfers](source.md)
before changing the state path. Set `RESTORED_STATE` to the new copy. On
the destination restore it into an empty private directory, preserve modes,
and remap ownership to the destination service account. Verify under that
account before opening any database or starting a controller.

    python3 scripts/snapshot.py verify "$RESTORED_STATE" "$MANIFEST" \
        --key "$BACKUP_KEY" --build-record "$BUILD_RECORD"

Both commands take a nonblocking exclusive directory lock. They inspect
paths, modes, file kinds, sizes and SHA-256 contents without interpreting
chat messages or opening databases through SQLite. Verification compares
a fresh canonical inventory against the complete HMAC-SHA256 authenticated
record. UID numbers may change. Every file and directory must belong to
the effective UID and exclude group and other access. Symlinks, special
files, additional hard links, missing stores, missing establishment markers
and outstanding SQLite sidecars fail the clean-snapshot check.

On failure keep the original and the failed copy. Never remove a journal,
replace an individual database or regenerate a manifest merely to get a
match. A crash snapshot requires separate recovery on an isolated copy
using its original backend before creating a new clean backup. Record a
new baseline only after independently establishing consistency.

A matching inventory proves equality to the sealed files. It cannot
establish that the source was consistent before sealing, detect a replay
of a complete older authenticated backup, encrypt files, or prove that
the database key works. The trusted administrator must prevent concurrent
writes, including by software ignoring the lock. The integration fixture
checks schema access with correct and incorrect keys for each disposable
store, SQLCipher page authentication and SQLite structural integrity.
Repeat recovery checks on isolated copies before upgrading the only
recoverable deployment. Never emit raw integrity-check rows into logs.

## Registry confidentiality decision

Choose the registry mode before creating the archive. Omitting
`storage.encrypt_links` retains plaintext SQLite. Protect the volume and
backups in either mode. A live service can read every stored URI.

For SQLCipher, keep the original links-key and db-key in separate custody
from the backup. The keys have different purposes. Keep the configuration
and format choice with the recovery instructions. Losing links-key prevents
recovery of the archive even with both SimpleX stores and their key.

Add `--registry-format plaintext` or `--registry-format encrypted` to both
snapshot commands to check the expected header. This leaves the manifest
format unchanged. A missing SQLite signature alone cannot establish
encryption. A corrupt file could pass that check. Before allowing network
access, verify a disposable copy using the matching SQLCipher build and
original credential. Check schema readability, page authentication,
structural integrity, DELETE journal mode and the configured page budget.
Never put the passphrase in command arguments or query logs.

Ianus rejects WAL and SHM companions before opening either format. Only
plaintext permits inspecting the persistent WAL flag before opening.
For encrypted files the journal mode check runs on the keyed connection,
so SQLite may already have opened a WAL for an incompatible restored file.
Preserve the original and investigate on an isolated copy.

Startup never converts a registry or retries an encrypted file without a
key. Keep existing plaintext installations on an encrypted volume. Offline
conversion remains unimplemented. It needs a new private encrypted copy,
verification of both URI sets and uniqueness guards, durable publication
and interrupted-restore testing with the complete identity set. Never
delete the archive or its marker to switch modes.

## Disposable verification cases

Seal a clean laboratory copy and compare a second identical copy. On
separate copies change one store, a group marker, a mode, the build record,
the authentication key and the manifest in turn. Each mismatch must fail
with a fixed diagnostic. Repeat with a held directory lock, a sidecar,
a symlink, an extra file and an empty registry. Confirm an existing manifest
cannot be overwritten and no check alters the source state.
