---
name: simplex-integration
description: Trace SimpleX Chat and MQ events when changing controller startup, group admission, channels, link roles or revocation.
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

# SimpleX integration

Start with `src/Ianus/Simplex.hs`, `Group.hs`, `Group/Authorization.hs`, `Contact.hs`, `simplex.lock`.
Follow each received event to its current store row, authorization guard and final typed response.

## Review procedure and regression risks

Compare each constructor, exported module, record label, migration, SQL column
and response case against the revisions in `simplex.lock` and the prepared source manifest.
Inspect Simplex.Chat, Library.Commands, Library.Subscriber and Store.Profiles.
Trace new and restored profiles separately. Check exception paths between opening
each store, starting workers and entering the administration loop. Keep the
encoding and database-option differences in `Ianus.Upstream`; keep the new
agent message queue bounded with `msgQLimit` when the field exists, and keep
the SQLite statement cache disabled for Ianus's bounded dynamic invitation
SQL.

## Controller locks and network options

Trace guardedChatRef through each destination lock. Compare direct and
group commands with the same numeric ID and reject scoped sends.
Trace the notice argument through removeCustomer before the deletion lock.
Compare both relay overrides and the effective network configuration after
the controller reapplies parsed options for a restored identity. Check
the default ChatHooks constructor separately from the Ianus opt-in.
Use [the patch procedure](../../../docs/development/patch-maintenance.md) on the pin and candidate.

## Group roles and admission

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

Compare public commands with the pinned controller's received-item
constructors, store columns and broker timestamp semantics. Test exact text
and group scope separately from CLI parsing. Validate that an ordinary
member can request a link while revoked or unavailable authority prevents
export. Keep storage accounting independent of link enumeration.

For group rejection check the local member ID before dispatch and again
under the group lock. An ordinary joined group must survive a stale
rejection. For revocation, require the same local token and configured
listener twice, even if the public alias policy or roster budget prevents
export. Keep the durable marker before deletion and test the missing-link
state across restart.

For invitation changes, check capacity against both established contacts and
persisted outbound reservations. Exercise an interrupted export and a restart
with outstanding invitations. Compare the aliases in the emitted SMP queue
with the configured relay, including its fingerprint and effective port.

## Acceptance

Reject stale authority, mismatched destinations and invalid relay tokens even after restart. Never silently change an existing link role.

Consult the [technical guide](../../../docs/development/architecture.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
