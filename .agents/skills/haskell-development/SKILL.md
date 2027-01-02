---
name: haskell-development
description: Review Haskell, CPP and package changes when editing shared modules, diagnosing GHC errors or planning backend tests.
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

# Haskell development

Start with `ianus.cabal`, `src/Ianus`, `test`, `cabal.project.postgres`.
Trace imports and constraints through callers, then compare the two solver plans and both test targets.

## Review procedure and regression risks

Keep GHC2024 in the common IANUS settings. Check local helper types under
MonoLocalBinds when migrating modules and keep extensions outside the
edition, such as DataKinds and LambdaCase, explicit where needed. Put the
small upstream API-generation differences in `Ianus.Upstream` and guard them
with the CPP flags written to `vendor/current/upstream.project` as supported
package `ghc-options: -optP-D...` entries; do not disable warnings to bridge
an upstream change. Build both test suites with
each backend to cover conditional modules and both upstream API generations.
When refreshing the Typeable patches, preserve decoder constraints
and runtime casts. Verify the patched SQLCipher path against the source
inventory and the Cabal plan.

In CPP-enabled Haskell modules, concatenate SQL fragments explicitly.
A trailing backslash splices lines before GHC can parse a string gap.
Check the preprocessed text for both database drivers.

When reviewing a redundant constraint on a role-indexed GADT, check which
constructors the public signature permits. Preserve that boundary when
making the evidence explicit in the implementation.
For SimpleX Chat item construction, trace both the parsed and unparsed
paths. Removing ChatTypeI from mkChatItem_ alone can move the diagnostic
to mkChatItem and the send and receive helpers that call it.

In controller startup and admission hooks, distinguish database options
from transaction handles and group records from CLI parser combinators.
GHC checks for shadowing of imported names as well as local bindings.

When updating toml-parser, unwrap each nested MkTable including group
overrides. Test duplicate quoted keys, non-text server values, Unicode
profile text and both backend templates.

When reviewing Aeson TH parser changes, check empty field lists as well
as nonempty records and positional products. Preserve field order and
the generated array-length and unknown-field checks.

The unit suite, real local-relay suite and manual network/failure matrix are
distinct. Record exact versions, environment and observed outcomes separately.
Static inspection cannot establish compilability, leak freedom or crash safety.

## Acceptance

Both CPP paths preserve type and warning boundaries. Distinguish unit, relay and deployment evidence.

Consult the [technical guide](../../../docs/development/testing.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
