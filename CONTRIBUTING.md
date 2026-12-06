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

# Contributing

Use English for code and documentation. Read AGENTS.md and SKILLS.md. Keep a
change within one trust boundary where possible. Explain its effects on state
migration, transport policy, credentials and shutdown. Include a regression
case that uses disposable state. Never include a real credential, database,
contact address or traffic capture in an issue or change.

For a dependency update, record the upstream commits, Haskell package bounds,
native dependencies and submodule hashes. Re-audit the allowlist patch and SQL
queries; replacing just the Cabal version is insufficient. Report static review
and actual execution separately. This initial checkout has no public issue
tracker, release channel or authorized publishing workflow.
