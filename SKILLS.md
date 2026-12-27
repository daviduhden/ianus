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

# Maintenance playbook

Start with [the operating rules](AGENTS.md). Choose the relevant procedures
below. Their verification steps remain subject to the execution policy.
Paths to Haskell modules are relative to `src/Ianus/` unless otherwise marked.

| Task | Procedure |
|---|---|
| Review Haskell, CPP and package changes when editing shared modules, diagnosing GHC errors or planning backend tests. | [Haskell development](.agents/skills/haskell-development/SKILL.md) |
| Trace SimpleX Chat and MQ events when changing controller startup, group admission, channels, link roles or revocation. | [SimpleX integration](.agents/skills/simplex-integration/SKILL.md) |
| Audit CLI, socket, chat commands and translations when changing parsing, authorization, mentions, rate limits or replies. | [Command development](.agents/skills/command-development/SKILL.md) |
| Review SQLite, SQLCipher and PostgreSQL changes when touching schemas, link persistence, migrations, backup or recovery. | [Database maintenance](.agents/skills/database-maintenance/SKILL.md) |
| Review defensive controls when changing SMP, XFTP, Tor, source downloads, temporary files or service confinement. | [Network security](.agents/skills/network-security/SKILL.md) |
| Evaluate upstream API changes and regenerate minimal dependency patches when pins or source preparation change. | [Patch maintenance](.agents/skills/patch-maintenance/SKILL.md) |
| Diagnose GitHub Actions, verify candidate builds and collect release evidence when changing CI, dependencies or packaging. | [Workflow debugging](.agents/skills/workflow-debugging/SKILL.md) |
| Maintain human guides and agent procedures when changing behavior, onboarding, cross-references or repository instructions. | [Documentation](.agents/skills/documentation/SKILL.md) |

## Reviewing knowledge changes

Use Python 3.11 or later and Git at the repository root.

```sh
python3 scripts/validate-docs.py
python3 scripts/validate-agent-knowledge.py --scope worktree
python3 scripts/validate-agent-knowledge.py --scope range --base BASE --head HEAD
```

Replace `BASE` and `HEAD` with committed revisions for a range review.
Worktree mode includes untracked, non-ignored skills. Range mode reads Git
objects at the selected head and compares with the merge base. For a manual
knowledge workflow covering several commits, supply the parent of the first
as `base`. The default covers the final commit.

The knowledge checker verifies entry points, required headings, reciprocal
links and skill registration. Use `--format json` for automation. Exit codes
are 0 for success, 1 for findings and 2 for input or Git errors. The
documentation checker inspects the checkout. Review the diff yourself for
technical relevance. A change can preserve existing guidance without adding
new instructions.
