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

# Troubleshooting IANUS

Run local checks as the service account with the matching executable and
runtime directory. Use a private terminal. Keep raw logs, IDs, addresses,
QR codes, message bodies, credentials and database files out of public
reports. Inspect the result of an uncertain operation before trying it
again. A missing reply can follow a committed change.

## Service does not start

| Symptom and likely cause | Inspect | Correct and verify |
|---|---|---|
| Configuration rejected after an edit | Run `ianus config validate` with the daemon's path and credentials. Check UTF-8, duplicate tables, spelling, integer ranges, server placeholders and image access. | Merge the edit into the [configuration](configuration.md). Validate again, then run `ianus config check --deployment` with the service directories mounted. |
| Missing credential or permission denied | Check the effective systemd credential names, file owners, modes, parent directories and AppArmor denials. A normal login shell lacks the service's credential mount. | Restore only the required mappings and file access. Check in the service context. Never print keys or disable confinement to diagnose a missing file. |
| Repeated restarts or startup timeout | Review `systemctl status ianus.service` and the private journal for lock contention, storage failures, slow migrations or SMP outages. | Stop the restart loop. Confirm no second writer exists, correct the underlying problem and review startup time limits. After correcting a start-limit failure, use `systemctl reset-failed ianus.service`. Verify [service readiness](../../INSTALL.md#initialize-and-verify-the-service). |
| Socket unavailable, unsafe peer or handshake timeout | Check the runtime path, service UID, private directory mode 0700, socket mode 0600, matching CLI and daemon, and control request volume. | Restore the intended owner and path with the service stopped. Reduce polling, wait for a busy operation and run `ianus status`. Never replace a live socket or bypass the handshake. |

## Storage unavailable

**SQLite or SQLCipher.** A missing volume, wrong key, mixed snapshot or
unexpected companion file can prevent startup. Check `ianus version`, the
mount and the complete stopped state, including both identity stores,
registry and markers. Confirm the original database and registry keys and
formats. A deployment check cannot prove the keys unlock existing files.
Follow [offline recovery](recovery.md), then check the restored identity
and link history privately. Never run `init` to replace missing state,
delete a journal or reset an issuance marker.

**PostgreSQL.** A stale binding, incorrect database, missing schema,
insufficient privileges or a lost lock session can stop the controller.
Check the intended socket, database, service role, pgcrypto, schema owners
and availability of a single writable primary. Stop all writers before the
[registry audit and coordinated restore](postgresql.md#backup-and-recovery).
Use the matching binding and all three schemas. Verify the audit and
confirm `postgres_probe_age_seconds` in `ianus diagnostics` refreshes
after startup. A new binding selects a different identity.

**Registry writes suspended.** Inspect `ianus --json storage status`,
volume and database quotas, free space and the
[backend accounting rules](operations.md#link-registry). Make room
outside the identity set or increase the configured budget if appropriate.
Restart after repair and confirm `writes` is `enabled`. Deleting the archive
would lose the history used to prevent link reuse.

## Ready locally but no chat response

1. Check `ianus status`, `ianus health`, `ianus diagnostics` and
   `ianus limits status`. A `ready` response proves the local control
   path is available. Compare counters before and after a new command.
   Review clock skew, delivery delay, queue pressure and reconnects.
   If status is `public-commands-suspended`, investigate subscription
   overflow and reduce connection churn before a controlled restart.
2. Confirm the sender is admitted and the message reached the intended
   chat. A client may interpret a slash command locally. Wait for budgets
   to recover, then send a new `!help` in an admitted private chat.
   Quotes, edits, forwards, historical messages and group threads do not
   qualify. See the [permission matrix](../user-guide/chat-commands.md).
3. If delivery still fails, verify the SMP hostname, CA pin, port, relay
   availability and peer-selected routes. Check the SOCKS5 listener,
   remote name resolution, isolation support and firewall counters.
   Verify the intended [egress policy](../../contrib/README.md) remains
   enforced. Never switch to a direct connection to diagnose a Tor-only
   deployment. Confirm a fresh exchange with a consenting peer.

## Group link unavailable

A missing `/link` response can reflect membership, audience or listener
checks. Empty descriptions are allowed. Use the local ID from
`ianus group list` in place of 42.

```sh
ianus group status 42
ianus group permissions 42
ianus group link-info 42
```

Check the selected group, IANUS's current administrator or owner role,
the sender's posting permission, the link switch and permission to post
SimpleX links. Verify the expected listener role. A Member link cannot
be broadcast to a group with Observer readers. Channels require an
existing verified Observer listener. Consult the
[group state table](operations.md#status-admission-and-recovery)
before considering reconciliation. A previous attempt can be uncertain.

After correcting the policy or role, inspect the listener again and try
a matching `!link` or `!link observer` only if everyone may receive it.
Changing the listener role affects all previously distributed copies.
Never change roles just to diagnose an export failure.

## Address unavailable

A revoked address, a disallowed SMP listener or restricted direct messaging
can prevent `/address` replies. Check `ianus address` privately. Review
`ianus group permissions ID`, the link posting policy and whether even
Observers may use direct messages. Private requests also consider linked
shared groups. A direct-contact invitation is a separate capability.

Respect intentional revocation. Restore an authorized relay configuration
only after reviewing its pin and route. If a replacement is required,
follow the [address procedure](operations.md#permanent-contact-address).
Verify the result privately with an eligible contact using `!address`.
A group test would publish the address to the whole conversation.

## Source does not arrive

Check `ianus source status`, `ianus source cleanup --dry-run` and
`ianus diagnostics`. A busy worker can return zero file counts. Wait for
it to finish. Check `bot.source_enabled`, the group switch, ordinary group
file permissions, Python, curl, trusted CAs, proxy reachability to
`codeload.github.com`, the XFTP server and the state volume. A queue
refusal or failed download can spend the [download budget](source.md#download-policy).

Wait for the agent to release pending input. Review unrecognized entries
offline. Use `ianus source cleanup --yes` only for confirmed cleanup,
then inspect the counts again. Never remove live inputs or encrypted
chunks manually. After the cooldown verify one permitted `!source` request
and confirm receipt separately. A queued send cannot prove delivery.

For high memory use, compare the [service memory and swap counters](source.md#memory-and-swap)
with transfer activity and disk usage. Check pressure events and the
effective cgroup limits. Resolve capacity issues or disable downloads
and restart. Verify the counters under controlled traffic. Do not disable
host swap or grant the service memory administration privileges.
