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

# Working on Ianus

Read SKILLS.md and SECURITY.md before editing. The initial delivery is a
static-only review. Obtain explicit authorization before invoking GHC or Cabal,
type-checking, executing project or dependency code, running tests, starting
services, or changing the host. Manual workflows are provided for future use.
Do not commit, push, publish or send project source outside this checkout.

Resolve both SimpleX master branches independently in the daily updater.
Build the exact pair in simplex.lock and check vendor/current/sources.lock.
Keep manual dispatch for both backends and the knowledge workflow. Only the
daily updater may publish a changed pair after both reusable checks pass
with identical source locks. Treat both stores as one identity. For PostgreSQL preserve the Chat, MQ and link registry schemas together with the private local binding and markers.
Do not substitute the terminal executable, WebSocket server or a parser for
the typed controller. Keep upstream diagnostics and stored contact text out
of logs. Keep destructive operations explicit and serialized. Test examples
must use disposable state and private relays. Public example URIs are never
valid test fixtures.

Keep the wire protocol, credentials and dependency patch small. Document any
change that affects endpoint selection, backups, recovery or file permissions.
Review the integration fixture whenever changing request admissions or the
database schema used by the read-only query.

Require the socket readiness handshake and versioned request envelope for every mutation. Test truncated frames and stale entity IDs. Keep direct reads scoped to the selected user and chat. Group link export must verify the active local user, selected group, current administrator or owner membership, locally held link token and relay policy before returning the native URI.
Profile reload owns only the fields listed in docs/administration/profile.md.

## Maintaining agent knowledge

When changing Ianus, update this guide or [the maintenance playbook](SKILLS.md)
with the decision or review technique a future maintainer needs. Inspect the
diff with the Python knowledge checker described in the playbook. A passing
result still requires a reviewer to judge whether the guidance fits the change.

Record links before returning them through the CLI or SimpleX Chat. Keep public replies scoped to the incoming conversation and keep operator mutations on the Unix socket.

Public requests must charge the global and per-conversation sliding windows
before enqueueing. Revalidate the initiating chat item, sender and link
before replying. Recovery after an uncertain send must preserve pending
reservations. Keep registry capacity reporting on the private daemon socket.
