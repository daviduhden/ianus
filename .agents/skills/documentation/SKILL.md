---
name: documentation
description: Maintain human guides and agent procedures when changing behavior, onboarding, cross-references or repository instructions.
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

# Documentation

Start with `README.md`, `docs/README.md`, `AGENTS.md`, `SKILLS.md`, `scripts/validate-docs.py`.
Identify the audience and authoritative page. Check examples against actual command routing, current role checks, both templates and installed paths.

## Review procedure and regression risks

When reviewing documentation-only diffs, compare against the worktree as
it stood before editing, including untracked source modules. Check both
CPP branches and preserve comments used as tool directives. The CLI embeds
config/ianus.toml and the source worker embeds scripts/source-archive.py.
Even comment changes there alter runtime bytes. Explain those contracts at
the embedding sites. The inventory also fingerprints both Cabal project files.

Trace the human navigation graph from `README.md` without crossing into
internal guides. Route agent procedures from `AGENTS.md` through `SKILLS.md`.
Keep the skill directory name and the YAML `name` identical. Add a task
description with a concrete trigger. Preserve legal notices below the YAML.

Run `python3 scripts/validate-docs.py` from the repository root. The command
audit checks literal forms. Trace dynamic aliases manually. If an example
moves from the configuration reference, update the corresponding TOML check.
Use `mandoc -Tlint man/ianus.1` for changes to the installed manual.

## Acceptance

Follow the playbook checks. Verify human navigation independently, inspect moved anchors, review manual pages and Cabal source lists, and check new skill metadata. Document only observed capabilities.

Consult the [technical guide](../../../docs/README.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
