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

# Maintaining the SimpleX patches

The [preparation script](../../scripts/prepare-sources.sh) applies three
independent Chat patches in order. It also selects the SimpleXMQ patch
variants that match the encoding and SQLite APIs of the selected pair. It
does not rewrite the Chat package description, generate Chat modules, or
edit Chat with text substitutions. IANUS selects the upstream client library
and backend through Cabal flags.

## Audit every patch before an update

Start from the [selected revisions](../../simplex.lock), not from a nearby
commit from an earlier run. Fetch each full commit into a disposable tree
created with `mktemp -d`, for example with `git archive` or `git worktree`.
Inspect the selected pair as well as the candidate `master` pair. Compare
every changed upstream file, both CPP branches and every IANUS caller.

Use `git log --follow -p -- patches/FILE.patch` to recover the original
purpose of each change. Classify each modification as obsolete, integrated,
redundant, incompatible, replaceable by configuration, replaceable by
IANUS code, or necessary and needing regeneration. Check official upstream
flags and APIs before keeping a patch. Never keep a patch only because it
existed before.

The preparation script rejects ambiguous Chat patches with a reverse dry
run and checks every Chat patch independently before applying the series.
It applies strict forward and reverse checks without fuzz, checks that a
second forward application fails, and rejects `.rej` or `.orig` residue.
It also verifies that the selected SimpleX Chat and SimpleXMQ encodings
belong to the same API generation, rejects unreviewed patch files, and
requires the patched `Simplex.Messaging.Transport.Finished` module to exist
with its expected module header. Offline snapshot verification also rejects
a prepared tree missing that module.

## Why these changes remain

Use the [selected revisions](../../simplex.lock) as the baseline. Compare
the candidate with that exact baseline, even if an earlier run passed on
a nearby commit. [Past failures](regression-prevention.md) illustrate how
an upstream refactor can invalidate both patch context and IANUS APIs.
A clean application establishes structural compatibility only.

1. [Constraint evidence](../../patches/simplex-chat-constraint-evidence.patch)
   replaces the client warnings patch introduced in `945b69c` and revised in
   `623a92e`, `0110051`, `a0fe66e`, `f183cfb` and `9557a81`. GHC reports
   constraints that enforce a public type boundary as redundant in an
   implementation. The existing `constraints` dependency provides `withDict`.
   Each affected module enables `TypeApplications` and `ScopedTypeVariables`,
   so `Dict @(UserProtocol p)` can name the caller's constraint directly.
   Check `UserProtocol` in `Operators` and `Library.Commands`, `ChatTypeI` in
   `Library.Internal.mkChatItem_`, and `ChatTypeQuotable` in
   `Store.Messages.getChatItemQuote_`. Keep the latter's type variable
   distinct from the local polymorphic quote helper. Removing a restriction
   can widen the API or move the warning to its callers. An IANUS adapter
   cannot change warnings inside Chat. Retire each change when the unmodified
   definition builds with warnings as errors on both backends and retains
   those constraints.
2. [Command guards](../../patches/simplex-chat-command-guards.patch) replace
   the group command patch introduced in `f7b5439` and extended in
   `19fd16e`, `7192b86`, `a0fe66e` and `f183cfb`. IANUS supplies a native
   `ChatRef` and a read-only check through `Ianus.Simplex.Command`. In
   `Library.Commands` only approved send, link and invitation deletion forms
   can reach this path. The interpreter lifts the callback into the
   controller monad once and runs it under the destination lock. The ordinary
   typed entry point bypasses `preCmdHook`, and the parsed entry point runs
   that hook before acquiring the lock. A check in IANUS alone would allow
   authorization to change while waiting. Review all six lock sites for
   earlier side effects. In particular, deletion must exclude notices and
   owners. A notice allows `removeCustomer` to run before the group lock.
   IANUS must reread the same invited member under the lock. Neither
   `APIGroupInfo` nor `APIGetGroupLink` may reacquire that lock. Since
   [the upstream deletion change](https://github.com/simplex-chat/simplex-chat/commit/cc6becb4912952cdd8169e0872c608eec70a26b3),
   `deleteGroupLink_` can acquire a separate user contact lock after the
   group check. Leave that lock to Chat so a pending update to the link can
   finish. Never acquire it in the check or wrap deletion with it. A stale
   local view of a remote permission change remains possible. Replace the
   patch when upstream provides equivalent checks inside these locks. Review
   `PublicCommandSpec` and the private `GatewaySpec` fixture.
3. [Quiet group rejection](../../patches/simplex-chat-quiet-group-rejection.patch)
   retains the opt-in policy from `cd14b9c`, rebuilt in `a0fe66e`, `f183cfb`
   and `9557a81`. `Ianus.Simplex.groupHooks` enables the new
   `Controller.ChatHooks` field. On refusal, `Library.Subscriber` uses its own
   `dropRequest` with the agent invitation ID. The official `acceptMember`
   hook does not receive that ID. Returning a rejection alone can persist a
   member and queue a reply even after the admission budget is spent. The
   requester may receive no reply with this option. Check all positional hook
   constructors and preserve the default behavior for other clients. Remove
   the patch when the hook can discard an invitation without either side
   effect.

## SimpleXMQ patches and revision-specific variants

MQ patches are applied after the Chat series and before the controller is
built. The preparation script detects the selected encoding and SQLite API
when it fetches the pair and selects exactly one variant from each pair:

- [Retry](../../patches/simplexmq-retry.patch) adds bounded jitter to the
  SMP resubscription timer and replaces detached retry timers with
  cancellable timeouts. It applies to both API generations.
- IPv6 authority encoding is split between
  [the legacy variant](../../patches/simplexmq-ipv6-legacy.patch) and
  [the builder variant](../../patches/simplexmq-ipv6-builder.patch). A
  numeric IPv6 address in the last alias position must be bracketed when an
  explicit port is present. The builder variant preserves this behavior
  with `SizedBuilder` and `BB.joinWith`; the legacy variant uses
  `ByteString`. Select the variant by the presence of `strEncodeBytes` in
  `Simplex.Messaging.Encoding.String`, never by line numbers. Retire the
  pair when upstream brackets IPv6 authorities in both encoders.
- [Build warnings](../../patches/simplexmq-build-warnings.patch) keeps
  GHC 9.14 constraint evidence in `Agent.Client`, `Client`, `Client.Agent`
  and `Protocol`, keeps warnings as errors, moves the server-only
  `template-haskell` dependency out of the client library, and isolates the
  deprecated TLS Finished accessors in `Simplex.Messaging.Transport.Finished`.
  The patch must create that new module as well as reference it from the
  package description and transport imports. Its import hunk is anchored
  only to common context so one patch applies to both the pinned and builder
  trees. Review both client import blocks and verify that every patch-added
  module exists after applying the series at each update.
- [PostgreSQL fields](../../patches/simplexmq-postgres-fields.patch) removes
  orphan `Word16`, `Word32` and `ShortByteString` instances from MQ so the
  matching driver modules own them. Keep it paired with the
  `postgresql-simple` and SQLite driver patches.
- [Driver ShortByteString fields](../../patches/short-bytestring-fields.patch)
  contains only the `postgresql-simple` and `sqlcipher-simple` instances. MQ's
  orphan-instance removal is selected between
  [the legacy variant](../../patches/simplexmq-short-bytestring-fields-legacy.patch)
  and [the builder variant](../../patches/simplexmq-short-bytestring-fields-builder.patch)
  because the SQLite import block changed with prepared-statement support.
  Preserve strict conversion, the separate PostgreSQL `Binary` instances and
  no stored representation change. Apply the driver patch before the MQ
  variant, after the other driver and MQ PostgreSQL patches.

The script rejects an upstream pair whose Chat and MQ encoding or
statement-cache generations disagree. It writes the selected compile-time
compatibility flags as
Cabal-supported `ghc-options: -optP-D...` entries into
`vendor/current/upstream.project`, which `cabal.project` imports. Never
use an unsupported project field or derive a patch selection from a branch
name or a moving `master` ref.

## Structural review of the regenerated series

The three Chat patches were regenerated from a clean copy of the reviewed
`master` tree, without editing old line numbers. Each applies independently
and in the listed order on the pinned and current trees. Each reverse check
succeeded on the final tree and each second forward application failed. The
MQ variants were verified on both generations; the preparation script also
verifies that the unselected variant fails and that the build warnings patch
created `Simplex.Messaging.Transport.Finished`.

| Source | SimpleX Chat | SimpleXMQ |
|---|---|---|
| [Last successful automatic update](https://github.com/daviduhden/ianus/actions/runs/52449859285) | `3fd286b2a678121af3bea70f883f9d1da6317560` | `ad705f55510defbded8849c1293cf018285458fb` |
| [Failed update, December 30](https://github.com/daviduhden/ianus/actions/runs/52679028463) | `55fd5cdf9dd304d248080679865f2ea90007096d` | `6b6d6562c3d3f8ce0f01ae5d464463eb6d8b541a` |
| [Failed update, December 31](https://github.com/daviduhden/ianus/actions/runs/52901366089) | `5b076524063eb7409eaf23998822c051a8f361da` | `a7e0b49e0af8f6daf0b26d555c94b9d48e92d0df` |
| [Failed update, January 1](https://github.com/daviduhden/ianus/actions/runs/53088390393) | `b16c4f73d045248f9eb26678a286d090a0a10e3c` | `cb8b654e00f924d4b3a9198a0cad84dc0c8ee2f5` |
| [Failed update, January 2](https://github.com/daviduhden/ianus/actions/runs/53247981989) | `cbd99fbd85e38283ffa1fef8913c0f60dd358c76` | `42266f5a1ee51f32ae1acf8fad11d0e7b93ef57c` |
| Current `master` reviewed statically | `cbd99fbd85e38283ffa1fef8913c0f60dd358c76` | `42266f5a1ee51f32ae1acf8fad11d0e7b93ef57c` |

The December 30 and 31 runs failed during preparation because the fixed MQ
IPv6 patch could not apply after `7c9068d8ae25` changed `strEncodeServer`
to `SizedBuilder`. The reviewed pair requires the builder path, the
`base64-bytestring` fork pin and the builder-compatible IANUS compatibility
module. The January 1 and 2 runs prepared both manifests but failed while
configuring SimpleXMQ because the regenerated warnings patch referenced
`Simplex.Messaging.Transport.Finished` without creating the source file.
Preparation now verifies that added module and offline verification rejects
a snapshot missing it. Both backends must still pass their hosted checks
before the updater advances `simplex.lock`.

## Regenerating a change

Read the original intent with `git log --follow -p -- patches/FILE.patch`.
Inspect both upstream revisions, the CPP branches, and every IANUS caller.
If a native interface now suffices, migrate the callers, remove the patch and
its preparation entry together, and retain regression coverage.

Start in the IANUS checkout. Keep reference copies outside the checkout in
independent directories created with `mktemp -d`. Set `CHAT` to an absolute
path to a clean upstream Git repository containing both revisions and `REV`
to the full candidate commit. Save the previous patches and their applied
source tree outside the checkout once. Inspect the reference before removing
the reviewed series.

```sh
set -eu
umask 077
original=$(mktemp -d)
reference=$(mktemp -d)
generated=$(mktemp -d)
cp patches/simplex-chat-*.patch "$reference/"
test "$(git -C "$CHAT" rev-parse --verify "$REV^{commit}")" = "$REV"
git -C "$CHAT" archive -o "$original/chat.tar" "$REV" src
tar -xf "$original/chat.tar" -C "$original"
pin=$(awk '$2 == "simplex-chat" {print $1}' simplex.lock)
git -C "$CHAT" archive -o "$reference/chat.tar" "$pin" src
tar -xf "$reference/chat.tar" -C "$reference"
for old in "$reference"/simplex-chat-constraint-evidence.patch \
           "$reference"/simplex-chat-command-guards.patch \
           "$reference"/simplex-chat-quiet-group-rejection.patch; do
    git -C "$reference" apply --check --whitespace=error-all "$old"
    git -C "$reference" apply --whitespace=error-all "$old"
done
```

After saving and reviewing the reference, remove the reviewed patch files
from the checkout. Repeat the next block for each remaining change.

```sh
modified=$(mktemp -d)
cp -R "$original/src" "$modified/"
git -C "$modified" init -q
git -C "$modified" add src
```

Implement the behavior directly in `$modified/src`. Keep unrelated edits
out of the diff. Set `PATCH` to the reviewed patch basename. Preserve the
license header and normalize only empty context lines.

```sh
# Stage new and modified files so git diff includes added modules.
git -C "$modified" add -A src
git -C "$modified" diff --cached --check
git -C "$modified" diff --cached --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --abbrev=12 -U3 > "$generated/change.diff"
test -s "$generated/change.diff"
head -n 14 "$reference/$PATCH" > "$generated/$PATCH"
sed 's/^ $//' "$generated/change.diff" >> "$generated/$PATCH"
git -C "$original" apply --check --whitespace=error-all "$generated/$PATCH"
check=$(mktemp -d)
cp -R "$original/src" "$check/"
git -C "$check" apply --whitespace=error-all "$generated/$PATCH"
diff -r "$modified/src" "$check/src"
```

Review the generated file, replace the intended patch, and verify the
complete series from the checkout. Compare each modified file against the
reviewed implementation. Run the same review for a failed job's exact SHA
if it differs from both commits. For MQ, regenerate each variant from the
clean tree of its API generation and verify that the other variant fails.

```sh
set -- "$PWD"/patches/simplex-chat-constraint-evidence.patch \
       "$PWD"/patches/simplex-chat-command-guards.patch \
       "$PWD"/patches/simplex-chat-quiet-group-rejection.patch
for sha in "$pin" "$REV"; do
    check=$(mktemp -d)
    git -C "$CHAT" archive -o "$check/chat.tar" "$sha" src
    tar -xf "$check/chat.tar" -C "$check"
    for patch do
        git -C "$check" apply --check --whitespace=error-all "$patch"
    done
    for patch do
        git -C "$check" apply --check --whitespace=error-all "$patch"
        git -C "$check" apply --whitespace=error-all "$patch"
    done
    for patch do
        git -C "$check" apply --check --reverse "$patch"
        if git -C "$check" apply --check "$patch" 2>"$check/recheck"; then
            echo "Unexpected second application of $patch" >&2
            exit 1
        else
            test "$?" -eq 1
        fi
    done
done
```

The reverse check only inspects the result. Never reverse a failed patch
automatically. Inspect every changed path, the rendered diff and the
manifest. Keep the patch list in this example synchronized with the
preparation script whenever a patch is retired. Remove only the temporary
trees created for this review. Verify both backend checks against the
reviewed IANUS commit. Only the [updater](dependencies.md#daily-updates)
may advance [the lock](../../simplex.lock).
