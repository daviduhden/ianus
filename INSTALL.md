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

# Build and operate Ianus

Build on a trusted host. Install on the service host with a dedicated
account. Plan the [network path](contrib/README.md), review
[configuration defaults](docs/administration/configuration.md) and choose a storage backend
before creating an identity. Keep a complete stopped backup before
upgrading. See [troubleshooting](docs/administration/troubleshooting.md)
for startup failures.

The steps below target SQLite and SQLCipher. For the PostgreSQL build,
use the same source preparation and follow [the separate installation,
credentials and recovery steps](docs/administration/postgresql.md). Choose the backend
before initialization. Rebuilding does not migrate an identity.

## Build prerequisites

Use GHC 9.14.2 and cabal-install 3.16.1.0 on Linux amd64 or arm64.
Ianus uses GHC2024 for its library, executable and both test suites.
The Cabal projects select `ghc-9.14.2` on PATH. If your installation only
provides `ghc`, check `ghc --numeric-version` and pass its absolute path
with `--with-compiler`. SimpleXMQ requires base 4.22 and template-haskell
2.24. Check the compiler before updating an installation. A Debian toolchain
that still provides GHC 9.6 cannot build this revision. On Debian 13
and Kicksecure use development tools including gcc, g++, make, git, curl,
pkg-config, libgmp-dev, libffi-dev, libnuma-dev, libssl-dev and zlib1g-dev.
Source preparation also requires Python 3.9+, GNU coreutils, sed, diffutils, tar and
trusted HTTPS CA roots.
Allow sufficient disk for a native GHC build. Use `-j1` on low-memory
machines. Verify native library linkage on the target system.

From the repository root, as the build user, prepare the SQLite executable.

    set -e
    scripts/prepare-sources.sh
    cat vendor/current/sources.lock
    cabal update
    python3 -B scripts/build-record.py guarded sh -ec '
        cabal build ianus:exe:ianus --with-compiler=ghc-9.14.2
        python3 -B scripts/build-record.py check-backend sqlite
        cabal list-bin ianus:exe:ianus --with-compiler=ghc-9.14.2
    '

Use the printed path for installation. For a qualified deployment follow
the [build inventory procedure](docs/development/build-record.md) and review
[both backend checks](#manual-build-checks).

Prepare sources **before every new build**.
The helper fetches the two commits in [simplex.lock](simplex.lock).
After updating the checkout, rerun it to select those commits, their required
native sources and local patches. Cabal reads `vendor/current/simplex-chat`
and `vendor/current/simplexmq`. Direct Cabal commands reuse the prepared
snapshot. The daemon does not perform updates. Chat users can request
a separate source archive when enabled.

Inspect and retain `vendor/current/sources.lock` with the build plan. It
records the revisions selected for that preparation. Preparation also
writes `vendor/current/upstream.project` with the compile-time flags that
match the selected upstream APIs; the manifest tree digest covers it.
A guarded build rejects stale revisions and changes to the prepared tree.
Preparation refuses stale `vendor/.prepare.*` directories from interrupted
runs. Prepare again after editing `ianus.cabal`, either project file, the
patch series or the preparation and inventory scripts. Preparing identical
inputs verifies the existing selection without replacing its symlink.
Run `scripts/prepare-sources.sh --verify` between builds to check the selected
snapshot offline and print the revisions and SHA-256 digests. A failed
check leaves the selection in place for inspection.
Use a fresh build directory after switching revisions or backends.
Upstream changes can break a patch, package
constraint, schema assumption or runtime behavior. Stop on failure, review
the [dependency checklist](docs/development/dependencies.md) and repeat preparation
after resolving incompatibilities. Avoid concurrent preparation and builds
in the same checkout. Keep build directories away from the daemon account.

Use local filesystems for state and runtime directories. Ianus takes an
exclusive nonblocking flock on each open directory and retains the POSIX
record lock on its .ianus.lock file. Both operations must succeed. Stop older
versions before upgrading. An AppArmor override for a relocated directory
must allow locks on the directory itself and its lock file.

## Runtime requirements for source archives

For `/source` install Python 3.9 or later with zlib, curl 7.63 or later
with HTTPS support, and CA certificates on the daemon host. On Debian
install `python3 curl ca-certificates`. On OpenBSD provide Python as
`/usr/local/bin/python3`. The streaming Python helper is embedded at
build time. Allow HTTPS to `codeload.github.com` through the configured
network path and keep the configured XFTP service available. Review
AppArmor executable and Python library paths for the installed versions.
For a relay-only deployment set `source_enabled = false` under `[bot]`
before starting the upgraded daemon.

Keep `ianus.source-tmp` and `ianus.xftp-tmp` under the private state
directory (0700). The former holds a per-request scratch directory and
the outgoing file, the latter holds agent-managed encrypted work.
Preserve both in stopped-state backups with the two stores. Wait for
transfers to finish before changing the absolute state path. An in-flight
transfer can reference its original path after restart.
Use `ianus source status` and `ianus source cleanup --dry-run` before
requesting cleanup. See [transfer recovery and memory monitoring](docs/administration/source.md).

## Review chat access before upgrading

The [group command defaults](docs/administration/configuration.md#group-command-policy)
also apply to existing deployments that omit the new keys. Review address
publication, help and Latin replies before restart. To keep a group limited
to its earlier invitation and source commands, set `address = false`,
`help = false` and `personality = false` under `[group.commands]` or the
appropriate group override. A legacy `help = true` now enables public
information. A legacy `info` key still controls source downloads.
Use `ianus config validate` before starting and inspect the active
policy afterward with `ianus group permissions ID` and
`ianus personality status`. See [the CLI reference](docs/reference/cli.md).

## Identity startup policy

For a managed SQLite installation, add `require_existing_identity = true`
under `[storage]` and provision with `ianus init` before enabling the unit.
With this setting `run` refuses an empty state directory, including after
loss of a storage mount. The default is false for compatibility. Complete
legacy pairs still go through account and transfer checks. A partial pair
or a PostgreSQL binding stops SQLite startup before the link registry opens.
The setting cannot determine whether a complete but unrelated pair was
restored. Verify the [offline inventory](docs/administration/recovery.md) first.
Use `scripts/install.sh --postgresql PATH-TO-IANUS` only with the matching
[PostgreSQL build](docs/administration/postgresql.md). Existing site files are preserved.

## Debian or Kicksecure installation

Stop any prior service before upgrading.
The install helper copies the binary, manual, template, unit and sysusers
definition from the checkout containing the helper. Use a trusted checkout
and trusted destination directories. Each packaged file is replaced by rename
on its own filesystem, with the executable published last. An interruption
can leave files from different versions. Repeat the same installation to
finish the update. An existing regular configuration file, including one
reached through a symlink, is preserved. A dangling symlink or other file
type at the configuration path stops the installation. DESTDIR supports staging. It leaves service activation to the operator.

    sudo scripts/install.sh "${IANUS_BINARY:?Set IANUS_BINARY to the verified executable path}"
    sudo systemd-sysusers /usr/local/lib/sysusers.d/ianus.conf

For a **new SQLite installation only**, generate a key once with a secure
source and a private umask. The shell's
noclobber mode prevents accidental replacement of an existing credential.

    sudo sh -c 'umask 077; set -C; openssl rand -hex 32 > /etc/ianus/db-key'

Back up this credential separately. Existing encrypted stores require their original
key. The `db-key` file accepts 32–256 printable non-space ASCII bytes
with one optional final LF. The systemd `LoadCredential` directive exposes
the key as a per-service file. On Linux, Ianus accepts a root-owned
credential with an ACL granting read access exclusively to root and the
service UID. A plain group-readable file fails the permission check.
For an encrypted systemd credential
use a site drop-in that clears LoadCredential and loads the same name with
LoadCredentialEncrypted. Add separate LoadCredential entries when using
`credential:server-NAME` URI references. Restrict source credential files to
mode 0400 or 0600. The template contains no real URI or key.

For a new registry only, choose `storage.encrypt_links = true` before
initialization to encrypt bearer links with SQLCipher. Keep
`storage.encrypted = true`. Generate an independent credential once.

    sudo sh -c 'umask 077; set -C; openssl rand -hex 32 > /etc/ianus/links-key'

Add the following to a local service drop-in alongside the existing database
credential. Supply the same two credential names for manual initialization
and deployment checks. On other supervisors use the private credentials
directory. Back up the two keys separately from state.

    [Service]
    LoadCredential=links-key:/etc/ianus/links-key

Existing registries must keep their original mode. See
[offline recovery](docs/administration/recovery.md#registry-confidentiality-decision).

1. Edit /etc/ianus/ianus.toml with both complete server lists. Each URI needs
   the actual base64url SHA-256 CA fingerprint. Supply authenticated URIs only
   through named credential files. Ensure the daemon can read the configuration.
2. Select relay aliases and egress using the [deployment examples](contrib/README.md).
   Keep strict_servers enabled. For Tor, enable the proxy and supply its
   numeric IPv4 listener and port. The pinned SOCKS client opens an IPv4
   listener connection even when the final destination uses IPv6. Use
   proxy.isolate for Tor stream isolation, or disable it for a no-auth SOCKS
   proxy. Before starting the gateway, add contrib/nftables/ianus-tor.nft to
   the host's persistent nftables policy. Sites using nftables.service and
   the default listener can install contrib/systemd/tor-only.conf as
   /etc/systemd/system/ianus.service.d/tor-only.conf. On other setups, order
   startup after the local firewall manager and adjust the IP allowlist to
   match the SOCKS listener. See SECURITY.md.
3. Review contrib/apparmor/usr.local.bin.ianus against local paths and kernel
   ABI. The profile includes /etc/ianus/profile.png, profile.jpg and
   profile.jpeg. Grant read access to any alternative avatar path through
   the local AppArmor override. The CLI runs under the same executable
   profile. To use --file, allow the administrator's specific input path
   and use a private, trusted directory and a mode-0600 file.
4. With plain public URIs, `ianus config check` validates the TOML directly.
   For credential references run the check with the same credential directory
   and permissions as the service. The check also validates separation of state
   and runtime paths. The packaged SQLite unit loads `db-key` and assumes
   encrypted storage. The PostgreSQL installer selects `postgres-dsn`.
5. Review the effective unit and overrides with `systemctl cat ianus.service`.
   Confirm the backend, protected credentials, storage mount and network
   policy. Follow the [initialization steps](#initialize-and-verify-the-service)
   for a new identity. For an upgrade, skip initialization and start the
   service only after checking the stopped backup.

StateDirectory and RuntimeDirectory create private directories. For foreground
operation create the directory parents first, run as the dedicated account,
and set CREDENTIALS_DIRECTORY to a protected directory containing db-key
and, when configured, links-key.
Place global options before the command.

    ianus --config /etc/ianus/ianus.toml --runtime-dir /var/run/ianus run

For an additional service-context check, use `ianus config check --deployment`
under the service UID **after** both private directories and the credential
mount exist. For a systemd deployment this can be an optional site drop-in
with the following lines.

    [Service]
    ExecStartPre=/usr/local/bin/ianus config check --deployment

Use the same global options as the main process for custom paths. This
check requires existing readable, writable and searchable private directories.
With encryption enabled it checks the key format and SQLCipher provider
in memory. It does not open the identity stores. Verify the actual key
against disposable restored copies and check relay reachability separately.

## Initialize and verify the service

Use `init` only for a new identity. It can contact the SMP relay to create
the first address. Confirm the service is stopped, boot activation is
disabled and the intended private state directory is empty. Prepare the
[PostgreSQL database and binding prerequisites](docs/administration/postgresql.md#prepare-a-fresh-installation)
first for that backend. Avoid running `init` as root.

For systemd, one option is to temporarily override the installed unit.
Use a new file under `/run/systemd/system/ianus.service.d/`, for example
`90-initialize.conf`. Using the same unit name preserves the service's
credential mount, AppArmor paths, state ownership and egress rules. For
custom paths include the same global options in both commands. Review
other overrides for conflicting directives.

```ini
[Service]
Type=oneshot
Restart=no
ExecStart=
ExecStart=/usr/local/bin/ianus config check --deployment
ExecStart=/usr/local/bin/ianus init
```

Run `sudo systemctl daemon-reload`. Confirm the effective commands using
`systemctl show ianus.service -p Type -p ExecStart -p Restart`. Start the
one-shot unit with `sudo systemctl start ianus.service`. Verify
`systemctl show ianus.service -p Result -p ExecMainStatus` reports success
and status 0. If initialization fails, inspect the state before any retry.
Preserve partial stores and markers.

After success remove **only** the temporary initialization override.
Reload systemd again. Confirm the effective unit uses `Type=notify` and
`ExecStart=/usr/local/bin/ianus run`. For managed SQLite deployments
ensure `storage.require_existing_identity = true`. Then start the daemon.

```sh
sudo systemctl start ianus.service
systemctl is-active ianus.service
sudo -u ianus /usr/local/bin/ianus status
sudo -u ianus /usr/local/bin/ianus --json health
sudo -u ianus /usr/local/bin/ianus --json storage status
```

Check for an active service, `ready` from the daemon and registry writes
enabled. Inspect the address privately with `ianus address` as the service
user if enabled. Verify one new `!help` exchange with a consenting contact.
Local readiness alone cannot demonstrate relay connectivity. Enable boot
startup with `sudo systemctl enable ianus.service` after verification.
Review lifecycle events privately with `journalctl -u ianus.service`.

## Maintenance

Stop Ianus cleanly before backing up or restoring the **whole** state directory,
including both SQLCipher stores, their journals if present, ianus.established,
ianus.address-issued and address.revoked when present. The establishment marker prevents silent creation of a
new identity if established store files are lost. It cannot identify a pair
of nonempty databases copied from different backups.
When restoring, preserve service-account ownership and mode 0600 for database
files, journals, backups, locks and markers. Preflight rejects extra hard links
and group or other permissions. For trusted backups restored with the wrong
permissions, stop the service, verify the files, then correct the ownership
and modes. A permissions change cannot repair an incomplete database pair.
Use a consistent offline snapshot. Never mix stores from different snapshots
or copy a live SQLite database without its WAL. Back up before upgrading.
Upward database migrations can create .bak files with older data.
Rolling a ratcheted messaging database backward can desynchronize existing
connections. A restored instance must not run alongside its original.
Use the same account, directories and credential after upgrading.

Include the private link archive (`links.sqlite3` and its empty
`links.sqlite3.established` marker) in the stopped-service
backup so duplicate detection retains its history across restores. Protect
its contents even when the identity stores use SQLCipher. Restore the complete
stopped-service directory, including a rollback journal if one was present.
A WAL or SHM file for `links.sqlite3` is unexpected. Preserve the backup
and investigate offline before reopening the service.

Set a filesystem quota on state storage and plan for migrations and backups.
The unit limits CPU time to one full CPU, memory to 1 GiB, tasks to 128 and
open descriptors to 4096. On cgroup v2 it also sets a 768 MiB memory
pressure threshold and disables swap for the service. Tune CPUQuota,
MemoryHigh, MemoryMax, MemorySwapMax, TasksMax and LimitNOFILE
through a systemd drop-in. Startup has a 15-minute budget for migrations and
the first address. Allow more for a large offline store or a slow relay.
Ordinary service retries back off from 10 seconds to five minutes. Five
starts within one minute trigger the supervisor limit on subsequent starts.
After correcting the failure, use systemctl reset-failed ianus.service before starting it. Deployment
readiness uses `NOTIFY_SOCKET`. There is no watchdog heartbeat. For
maintenance remove files only after stopping and disabling the unit. The
uninstall helper leaves accounts, configuration, policy, credentials and data.

### Import a stopped SimpleX identity

Before importing an external database pair, finish or cancel outstanding sends,
receives, and pending XFTP replica deletions in the original client. Stop that
client cleanly and back up both stores. An unmarked import with unfinished
file work stops before Ianus starts the controller. SimpleX main-app mode
resumes stored work independently of automatic acceptance of new attachments.
A completed transfer or an incoming offer that was never accepted can remain
in history. Retain the source backup and resolve a refusal in the original
client. Preserve all Ianus state markers when migrating an established
installation. An ordinary restart resumes its protocol workers.

### Move an identity to a new host

1. In group mode, privately record each eligible local group ID and its link
   using `ianus group list` and `ianus group link ID`. In direct mode, record the current permanent address or its revoked status and the outstanding
   invitation IDs separately. Page through `ianus invitation list --after ID`
   if necessary. Keep this inventory private. Stop
   the source daemon, confirm it exited and disable its automatic start. Keep
   the source fenced while the destination can access the relays.
2. Make an encrypted offline copy of the complete state directory. Include
   dotfiles and the `ianus.group-links/` directory. Its private, empty files
   identify groups with previous link issuance or an outstanding creation attempt.
   Restore the directory from the same snapshot as both databases. Use the [offline snapshot tool](docs/administration/recovery.md) to seal and verify clean
   copies. Keep an authenticated inventory of paths, modes, sizes and
   digests alongside the protected backup. Back up the TOML, avatar, server
   credential sources and database key using separately protected storage.
   Runtime sockets and systemd's temporary credential mounts can be recreated.
3. On the destination install the same release and database backend first.
   Recreate the service account, restore files into an empty private state
   directory, remap ownership to the destination UID and verify the inventory.
   Restore the credential sources with restrictive permissions. Adjust local
   path and proxy configuration and install the egress policy before startup.
4. Start only the destination. In group mode, compare the exported group
   link with the recorded URI. In direct mode, compare the returned address or revoked status
   with the separate record. Check the contact and pending invitation IDs through the local socket.
   An invitation consumed since the inventory was taken may now be a contact.
   Stop and investigate any mismatch. Preserve the backup for recovery.
5. After the new host processes traffic, its ratchets and queues may have
   advanced. Moving back requires shutting it down and copying that new
   consistent state. Restoring a stale snapshot can require peers to reconnect.

In direct-contact mode, restore the dedicated direct-contact identity. Before building the
controller, Ianus checks its own group membership records and existing
group connections. A joined, joining or unrecognized membership, a member
connection or a connection associated with a group link stops startup.
An ordinary unanswered group invitation alone can remain in the chat store.
Inspect any incompatible backup offline and preserve the original pair.

### Change relay infrastructure

Ianus accepts **one SMP identity** in either mode and **one XFTP identity**
in group mode. To add an alias for the same server, use the same CA pin,
effective port and authentication. Verify that every alias reaches the same
queues. A different pin or port is a replacement, even at the same hostname.
Direct mode can configure multiple XFTP identities.

1. Rehearse a replacement with disposable identities and private relays.
   Inventory outstanding invitation IDs, reusable links, group roles and
   active contacts privately. Arrange a maintenance window with peers.
2. Before retiring the old server, identify unused invitations and decide
   explicitly which to revoke. Review reusable links separately with their
   owners. Changing TOML cannot migrate a queue or invalidate a copied URI.
3. Stop the service and back up the complete state and configuration.
   Replace the server entry and credential, validate the configuration and
   start once. Inspect `ianus status`, `ianus address`, group states and
   the pending inventory before authorizing any replacement links.
4. Check delivery with cooperating peers. Established connections can still
   depend on the old infrastructure and may need to be re-established.
   Distribute new links privately. Follow the same restore precautions as
   for a host move if the destination has processed traffic.

Removing a pin changes eligibility for locally issued links. A peer can
still select that relay for transport, including on restored connections.
Enforce outbound restrictions at the host and proxy, including name
resolution. Test the effective policy independently of `strict_servers`.

When an existing address contains an unauthorized SMP endpoint, Ianus suspends
address export, admissions and profile changes. The upstream profile update can
also refresh the saved short link. The local administrator can still inspect
the profile and revoke or rotate the address. Restore the required pin and
restart to reconcile the configured profile automatically, or run
`ianus profile update --yes` after revoking or rotating the suspended address.

## OpenBSD

The Haskell core uses POSIX locks, signals, Unix sockets and filesystem modes.
The rc.d script requires a dedicated _ianus account and group, private state,
a trusted credentials directory and a readable private db-key. Install
contrib/openbsd/ianus.ksh as /etc/rc.d/ianus and adjust paths. Use /var/run/ianus
for runtime state and set storage.directory to /var/db/ianus. Create the state
directory with owner _ianus and mode 0700 before first startup. The rc.d
script sets `CREDENTIALS_DIRECTORY=/etc/ianus/credentials` for the
service user. Use `ianus --runtime-dir /var/run/ianus status` under that
identity. Use the same credentials and paths for initial provisioning.
On systems without the GNU coreutils used by scripts/prepare-sources.sh,
stage the verified dependencies on a build host first.
OpenBSD compilation, supervision and packaged GHC compatibility remain unverified.
The service does not call pledge or unveil. First inventory database journals,
TLS/entropy, runtime threads, resolver sockets and file descriptors in an
isolated OpenBSD test before designing a small pre-thread OS-specific binding.

## Manual build checks

The [daily updater](docs/development/dependencies.md#daily-updates) calls both build
workflows on separate GitHub-hosted `ubuntu-latest` runners. To check the
committed revisions manually, use the same workflows.
Dispatch [check.yml](.github/workflows/check.yml) for the default SQLite3
and SQLCipher build or [check-postgres.yml](.github/workflows/check-postgres.yml)
for PostgreSQL with libpq. Each workflow verifies the storage driver for Ianus,
SimpleX Chat and SimpleXMQ, compares repeated source preparations,
builds the executable and both test suites with warnings treated as errors,
checks the backend reported by `ianus version` and runs the unit suite.
The hosted tests migrate and reopen disposable identity stores. The
PostgreSQL job uses a private Unix socket and a temporary cluster.
Run integration tests separately with disposable state and private relays.
