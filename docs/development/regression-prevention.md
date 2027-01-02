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

# Preventing build and update regressions

Identify the first failed phase for **each** backend. A skipped job or a
missing artifact may be a consequence of an earlier failure. Compare runs
at the same IANUS commit and upstream pair. A fresh updater dispatch can
select different commits. A standalone check builds the committed lock.

## Collect evidence

Run these read-only commands in the repository. Set `RUN` to the numeric
run ID. Keep raw logs private and retain only sanitized findings.

```sh
gh workflow list --all
gh run list --workflow update-simplex.yml --limit 50
gh run list --event schedule --limit 50
gh run view "$RUN" --json event,headSha,attempt,conclusion,jobs,url
gh run view "$RUN" --log-failed
gh run view "$RUN" --log
gh api "repos/{owner}/{repo}/actions/runs/$RUN/artifacts" --jq '.artifacts[] | [.name,.expired]'
```

Record the triggering revision, attempt, both selected SHAs, runner image,
native packages and toolchain. Compare both prepared manifests, including
the tree and patch digests. Failed preparation jobs also retain a
`<backend>-prepare-<attempt>` artifact and summarize the recorded revisions
and recent diagnostics. Check the [update protocol](dependencies.md#daily-updates)
before interpreting a successful check as a published change.

## Diagnose the first failure

| Phase | Evidence and next check |
|---|---|
| Workflow discovery | Check the trigger, branch condition and repository-relative reusable workflow paths. Inspect the workflow at the triggering commit. |
| Source preparation | Compare the first failed hunk with the exact upstream file. Inspect the upstream change before [retiring or rebuilding a patch](patch-maintenance.md). |
| Tool selection | Check HTTP status, retry history, metadata revision and checksum before investigating secondary decoder errors. |
| Solver | Compare the index state, local package paths, client flags and selected backend in the plan. A stale plan cannot establish compatibility. |
| Compilation | Separate upstream diagnostics from IANUS errors. Inspect the first warning promoted to an error on each backend and each test component. |
| Unit suite | Distinguish cluster startup and credential errors from schema, migration, network policy and command failures. Keep private relay tests separate. |
| Manifest comparison or publication | Compare the pair digest and both complete manifest digests. Check whether main advanced after selection. Never publish a partial pair. |

## Regression examples

The following incidents are tied to the linked runs. They illustrate
failure mechanisms and do not qualify later code.

- [Both backend builds failed on January 1](https://github.com/daviduhden/ianus/actions/runs/53088390393)
  and [January 2](https://github.com/daviduhden/ianus/actions/runs/53247981989)
  after the regenerated `simplexmq-build-warnings.patch` omitted the new-file
  hunk for `Simplex.Messaging.Transport.Finished`. Preparation application
  checks passed because the remaining hunks still applied, but Cabal later
  rejected the missing module. The patch now creates the file, preparation
  requires its expected module header, and offline snapshot verification
  rejects a tree missing it. The generated `upstream.project` had also used
  an unsupported `cpp-options` field, so Cabal ignored the selected API
  definitions; it now emits `ghc-options: -optP-D...` entries and the hosted
  build rejects project parsing warnings. When regenerating a patch, stage
  new files before generating the diff so added modules cannot be dropped
  silently.
- [Both source preparations failed](https://github.com/daviduhden/ianus/actions/runs/52901366089)
  and [the preceding daily run](https://github.com/daviduhden/ianus/actions/runs/52679028463)
  after SimpleXMQ changed `strEncode` and `strEncodeServer` to
  `SizedBuilder` in [7c9068d](https://github.com/simplex-chat/simplexmq/commit/7c9068d8ae2526fb2fec0e4bcde3ecffa7f67ff0).
  The old `simplexmq-ipv6.patch` failed at `Protocol.hs:1425`; the build
  warnings and SQLite ShortByteString patches would also have failed on
  their changed import context. The new `Encoding.Builder` module also
  requires the pinned `base64-bytestring` fork. The repair selects explicit
  legacy and builder MQ patch variants, verifies the unselected variant
  fails, writes API flags into the verified snapshot, adapts IANUS through
  `Ianus.Upstream`, and keeps `simplex.lock` at the last passing pair until
  both backend checks succeed. Use the preparation diagnostic artifact and
  the revision lines in the job log to identify the failing patch and
  source commit. The [last successful automatic run](https://github.com/daviduhden/ianus/actions/runs/52449859285)
  tested the previous pinned pair before this upstream change.
- [Both unit test builds failed](https://github.com/daviduhden/ianus/actions/runs/52224588059)
  after [Chat added an edit flag](https://github.com/simplex-chat/simplex-chat/commit/4db67d5feefdc0d48d7b099507b2f3040f91c981)
  to Markdown commands. The source manifests matched. In
  `CommandParitySpec`, a positional pattern caused GHC-27346 and left three
  uses of `elem` ambiguous. Match the named command field and check the
  parsed multi-word actions against the [reviewed revisions](patch-maintenance.md).
- [Both preparations failed](https://github.com/daviduhden/ianus/actions/runs/50972020252)
  after MQ [removed an unused subscription lookup](https://github.com/simplex-chat/simplexmq/commit/165ac049c35a476a1cb1f43da78cb2e6ea7d054a).
  A PostgreSQL patch lost its target in `AgentStore.hs` before either
  backend reached GHC. The redundant guard was retired.
- [SQLite failed during tool selection](https://github.com/daviduhden/ianus/actions/runs/51896517012)
  when an HTTP 503 left GHCup without cached metadata. `GHCup-00160`
  followed the download failure. PostgreSQL passed. A [manual updater](https://github.com/daviduhden/ianus/actions/runs/51986803980)
  used a different upstream pair. Reproducing the failing check requires
  the original inputs.
- [A scheduled update](https://github.com/daviduhden/ianus/actions/runs/52056628451)
  passed both unit suites for Chat `7150ace7cd9a48ccb48eff5bf5cd53136a7d7df9`
  and MQ `f667956c6a93cbb2119c31c087f7d2018204f932`. It recorded source
  manifest SHA-256 `20585ba8f626674bca7de869bb10e7fa05fa36f46b83288cbe61509c820f759f`.
  [The writer commit](https://github.com/daviduhden/ianus/commit/2a6c8316d0150bd504ff5889bc09695a5b323dfc)
  identifies the resulting lock.
- [PostgreSQL orphan instances](https://github.com/daviduhden/ianus/actions/runs/49495287929)
  required moving unsigned decoders to the defining driver. [SQLite CPP](https://github.com/daviduhden/ianus/actions/runs/49518018262)
  spliced a multiline SQL string. Inspect both preprocessor branches before
  attributing a store-specific error to the database server.
- [Ambiguous role lists](https://github.com/daviduhden/ianus/actions/runs/49931965257)
  needed explicit types. [MQ changed fingerprint and onion fields](https://github.com/daviduhden/ianus/actions/runs/50509270454)
  to `ShortByteString`. Review configuration, wire conversion and both
  store adapters together.
- [The executable linked while both test components failed to compile](https://github.com/daviduhden/ianus/actions/runs/47683014227).
  Check for an explicit unit test summary before accepting any build.

## Compiler and packaging checklist

The early build sequence through run 11 exposed these independent issues.

| Build runs | Failure pattern observed in the logs | Regression check |
|---|---|---|
| 1–2 | Cabal read the project before the local packages existed. | Prepare and verify the source archives before the first Cabal operation. |
| 3 | The native toolchain could not find the linker during the basement build. | Check the selected linker and exact compiler before dependency resolution. |
| 4–5 | Deprecated Solo constructors in Aeson and partial positional patterns in its Template Haskell code. | Keep the pinned encoder, decoder and empty-record fixes together. |
| 6–8 | Client-only MQ flags exposed unused packages, parsers, exports, type aliases and redundant role constraints. | Keep server dependencies conditional and retain type evidence in client builds. |
| 9 | Chat/MQ warnings, x86-64 blst assembly section diagnostics, an unimported ChatController constructor and a local name collision. | Check the actual client flags, upstream exports and the verified assembly source before changing compiler options. |
| 10 | IANUS controller startup and group admission shadowed imported or enclosing names. | Review record selectors and local names in every component. |
| 11 | Two test variables shadowed the imported server port selector. The integration test used `void` without importing it. Arch's package-key update also emitted a signing error before the Haskell build. | Distinguish the sentinel and bound ports, import the sequencing combinator explicitly, and initialize the ephemeral pacman keyring before upgrade. |
