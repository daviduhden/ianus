---
name: command-development
description: Audit CLI, socket, chat commands and translations when changing parsing, authorization, mentions, rate limits or replies.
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

# Command development

Start with `src/Ianus/CLI.hs`, `Protocol.hs`, `Control.hs`, `Public`, `RateLimit.hs`.
Compare the catalog, request constructors, daemon branches and four translations. Trace both a successful send and lost acknowledgment.

## Review procedure and regression risks

Review both CLI and daemon validation. Count wire lengths in UTF-8 bytes. Check that callers waiting in the listen backlog cannot submit an operation after abandoning the connection.
Inspect the official command response for partial success. Verify that a
lost acknowledgment cannot trigger automatic resubmission. When updating
profile fields, check both upstream Profile and LocalProfile plus their
conversion, and cover reloading an existing identity.

## Parsing and translation

For private slash aliases keep the original spelling in PublicRequest
through the final stored-item comparison. Normalize the command for
routing only. Check multi-word actions with Simplex.Chat.Markdown.
Match commandStr and memberName by field name across both Chat revisions.
Review new flags separately for changes to tap behavior. Check punctuation
and quoted display names against the native parser and the stored member ID.
Native quotes must use the validated incoming item in the same direct
chat and a fixed command allowlist. Exclude free text, confirmation
codes and bearer links. Keep group admission independent.

Compare Public.Catalog with Protocol, CLI and the command parity fixtures.
Keep TOML decoding and direct chat language selection on the same parser.
Check every Public.Language phrase against the UTF-8 reply limit. Translate
only known status fields in chat, preserving identifiers, personal data,
command spelling, the local wire protocol and group language isolation.
A direct operator needs a session grant bound to the original agent
connection. Route the parsed `nativeRequest` through the group policy once.
Check mention IDs and formatting against the pinned ChatItem and revalidate
chat_item_mentions before sending. Keep raw text separate from the parsed
action. Verify both group feature permissions and the current sender under
the send guard. Test disabled downloads and uncertain sends for silence. On
upstream changes compare `requirePrivateLink` with `getContactGroupPreferences`
and check the requesting contact's roles before and inside the send guard.
Review imported contact links and domains before subscriber startup.
Keep grant changes serialized with confirmation consumption and the
private Unix handshake. Recheck both the initiating and confirming items.
Guards inside upstream contact and group locks must never reacquire those
locks or the gateway mutex. Check the delivering connection’s subscription boundary and the exact
stored body after waits. Preserve uncertain reservations and avoid logging
chat text. Test the transport separately from actor authorization.

## Confirmation and recovery

Keep confirmation checks in two scopes. Recheck the initiating and
confirming items after the Unix handshake. Under the gateway gate use
only guards that never take it again. In particular compare the original
listener under the native group lock, even if the export budget is exhausted.
When editing admission SQL, inspect Contact.Admission and Group.Authorization
alongside the read-only roster queries. Keep diagnostic counters local.

Check negative control replies separately from lost acknowledgments.
Keep unknown mutation failures uncertain and diagnostics fixed. Compare
the health fields against both JSON parsing and the bounded STM counters.
Never infer delivery from a pending reservation after restart. A timeout
under the admission mutex must release the gate and reach supervision.

Review the CLI request round trip, mutation gate, chat endpoint allowlist
and JSON field lists together. For source changes trace the ownership
marker, exclusive worker slot, pending MQ states and cleanup after restart.
Compare both backend schemas before changing a terminal-state decision.

For public profile defaults, keep the embedded config/ianus.toml template
and the dual-network example in sync. Preserve the operator's configured
capitalization when applying the SimpleX display name.

## Acceptance

Check direct and group aliases, stale IDs, framing and JSON. For Latin replies inject time and choice, verify independent limits and bounded history, and reject text-only mentions.

Consult the [technical guide](../../../docs/user-guide/chat-commands.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
