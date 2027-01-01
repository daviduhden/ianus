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

# Working on IANUS

IANUS runs a SimpleX Chat controller and the SimpleXMQ messaging agent in one
Haskell process. It manages group links for one persistent identity.

## Start here

1. Read [the playbook](SKILLS.md), [security policy](SECURITY.md), applicable
   directory instructions and relevant skills before editing. Use the
   [human documentation index](docs/README.md) for product behavior.
2. Inspect Git status, unstaged and staged diffs, untracked files, recent
   history and the current source. Preserve existing work. Record a baseline
   when a dirty tree makes it difficult to identify your own changes.
3. For broad tasks, launch subagents for reconnaissance and independent
   changes. Assign separate files, coordinate shared contracts and review
   all results. Wait for every delegate, integrate and finish the active
   task before starting the next queued prompt.

## Execution and publication

- Default to static review. Inspect files, history, diffs and documentation
  checks. Obtain explicit authorization before running GHC, Cabal, type
  checks, project or dependency code, tests or services, or changing the host.
  Use disposable state and private relays for authorized tests. Never use
  public example URIs as fixtures.
- Keep project source inside the checkout. Do not send it externally,
  dispatch workflows, commit, push, tag or publish releases without explicit
  authorization for that operation. For authorized commits, use only the
  configured Git identity, small coherent changes and US English messages.
  Never attribute authorship or coauthorship to an agent.
- Use `gh` for Actions investigations. Trace the first failing step, compare
  revisions and check downstream paths and equivalent failures. Never weaken
  tests, warnings or security controls to hide an error.

## Required invariants

- Preserve the typed controller. Do not substitute a terminal process,
  WebSocket server or command parser. Keep patches, credentials and the
  wire protocol minimal. Preserve both stores, registry, local binding and
  markers as one identity, including all three PostgreSQL schemas.
- Require the Unix readiness handshake and versioned envelope for mutations.
  Serialize destructive operations and require explicit intent. Check
  truncated frames and stale IDs. Keep reads scoped to user and chat.
  [Profile reload](docs/administration/profile.md) owns only documented fields.
- Charge global and conversation windows before enqueueing. Revalidate item,
  sender, destination and current authority before replying in the same chat.
  Require the active user, selected group, administrator or owner membership,
  local token and authorized relay for link export. Record links before
  returning them. Preserve pending reservations after uncertain sends.
- Route operator mutations through the Unix socket. Keep registry capacity
  private. Exclude stored contact text, links and upstream diagnostics from
  logs. Review the integration fixture and read-only SQL after admission or
  schema changes.
- Build the pair in `simplex.lock` and verify `vendor/current/sources.lock`.
  Source preparation must reject incompatible upstream API generations, keep
  `vendor/current/upstream.project` in the verified tree, and select only the
  reviewed revision-bound patch variants. Resolve each master independently
  once in the daily updater. Only that updater may publish new pins after
  both reusable checks produce identical source locks. Keep both backend and
  knowledge workflows manually available.

## Maintaining agent knowledge

Use US English for code comments and documentation except translations.
Update affected human guides, especially changes to endpoints, credentials,
file permissions, backups and recovery. Keep agent procedures separate.
Review this guide, [SKILLS.md](SKILLS.md) and applicable skills on every
change. Update the appropriate source when new reusable knowledge emerges.
Skip cosmetic guidance edits when nothing new was learned.

Run the [knowledge checks](SKILLS.md#reviewing-knowledge-changes) and review
the complete diff for relevance, secrets and unintended files. Report the
changes, evidence, limitations and pending checks separately. Static review
cannot establish that a build or runtime scenario passed.
