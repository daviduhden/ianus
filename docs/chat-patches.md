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

# Maintaining the SimpleX Chat patches

The [preparation script](../scripts/prepare-sources.sh) applies the three
independent patches below in order. It does not rewrite the Chat package
description, generate Chat modules, or edit Chat with text substitutions.
Ianus selects the upstream client library and backend through Cabal flags.

## Why these changes remain

The December 27 review regenerated all three changes from clean Chat
[3026558](https://github.com/simplex-chat/simplex-chat/tree/3026558da934fd796dc66e65fde62024e5a63079).
Relative to the [tested pin](https://github.com/simplex-chat/simplex-chat/tree/7150ace7cd9a48ccb48eff5bf5cd53136a7d7df9),
only documentation and Node.js and Python packaging changed. Each change
applied independently and in sequence on both trees, the December 22 and 26
failed selections, the December 25 pair and the December 26 manual selection.
See the [run history](ci-review-2026-12-27.md) for exact revisions.
These are structural checks. Both hosted builds still need to verify the
compiler diagnostics and exercise the new code.

The three changes remain necessary. None has an equivalent client flag.
The first affects compilation inside Chat. The other two depend on the
order of effects inside Chat. Keep Ianus policy in the callbacks.

1. [Constraint evidence](../patches/simplex-chat-constraint-evidence.patch)
   replaces the client warnings patch introduced in `945b69c` and revised in
   `623a92e` and `0110051`. GHC can report constraints that enforce a public
   type boundary as redundant in an implementation. The existing
   `constraints` dependency provides `withDict` to use that evidence without
   changing the protocol and chat direction cases. Check `UserProtocol` in
   `Operators` and `Library.Commands`, `ChatTypeI` in
   `Library.Internal.mkChatItem_`, and `ChatTypeQuotable` in
   `Store.Messages.getChatItemQuote_`. Keep the latter's type variable
   distinct from the local polymorphic quote helper. Removing a restriction
   can widen the API or move the warning to its callers. An Ianus adapter
   cannot change warnings inside Chat. Retire each change when the unmodified
   definition builds with warnings as errors on both backends and retains
   those constraints. Historical import and SQLite helper fixes were already
   retired before this review.
2. [Command guards](../patches/simplex-chat-command-guards.patch) replace
   the group command patch introduced in `f7b5439` and extended in
   `19fd16e` and `7192b86`. Ianus supplies a native `ChatRef` and a read-only
   check through `Ianus.Simplex.Command`. In `Library.Commands` only the
   approved send, link and invitation deletion forms can reach this path.
   The interpreter runs the check under the destination lock. The ordinary
   typed entry point bypasses `preCmdHook`, and the parsed entry point runs
   that hook before acquiring the lock. A check in Ianus alone would allow
   authorization to change while waiting. Review all six lock sites for
   earlier side effects. In particular, deletion must exclude notices and
   owners. A notice allows `removeCustomer` to run before the group lock.
   Ianus must reread the same invited member under the lock.
   Neither `APIGroupInfo` nor `APIGetGroupLink` may reacquire that lock.
   A stale local view of a remote permission change remains possible.
   Replace the patch when upstream provides equivalent checks inside these
   locks. Review `PublicCommandSpec` and the private `GatewaySpec` fixture.
3. [Quiet group rejection](../patches/simplex-chat-quiet-group-rejection.patch)
   retains the opt-in policy from `cd14b9c`. `Ianus.Simplex.groupHooks`
   enables the new `Controller.ChatHooks` field. On refusal,
   `Library.Subscriber` uses its own `dropRequest` with the agent invitation
   ID. The official `acceptMember` hook does not receive that ID. Returning
   a rejection alone can persist a member and queue a reply even after the
   admission budget is spent. The requester may receive no reply with this
   option. Check all positional hook constructors and preserve the default
   behavior for other clients. Remove the patch when the hook can discard an
   invitation without either side effect.

## Regenerating a change

Read the original intent with `git log --follow -p -- patches/FILE.patch`.
Inspect both upstream revisions, the CPP branches, and every Ianus caller.
If a native interface now suffices, migrate the callers, remove the patch and
its preparation entry together, and retain regression coverage.

For each remaining change, start in the Ianus checkout. Set `CHAT` to an
absolute path to a clean upstream Git repository containing both revisions
and `REV` to the full candidate commit. Use a fresh set of directories for
each patch. Save the previous patches and their applied source tree outside
the checkout first. When retiring a series, remove only the reviewed files
after saving the reference. Start every new diff from the clean export.

```sh
set -eu
original=$(mktemp -d)
reference=$(mktemp -d)
modified=$(mktemp -d)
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
cp -R "$original/src" "$modified/"
git -C "$modified" init -q
git -C "$modified" add src
```

Implement the behavior directly in `$modified/src`. Keep unrelated edits
out of the diff. Set `PATCH` to the reviewed patch basename. Preserve
the license header and normalize only empty context lines.

```sh
git -C "$modified" diff --check
git -C "$modified" diff --no-color --no-ext-diff --abbrev=12 -U3 > "$generated/change.diff"
test -s "$generated/change.diff"
head -n 14 "$reference/$PATCH" > "$generated/$PATCH"
sed 's/^ $//' "$generated/change.diff" >> "$generated/$PATCH"
git -C "$original" apply --check --whitespace=error-all "$generated/$PATCH"
```

Review the generated file, replace the intended patch, and verify the
complete series from the checkout. Compare each modified file against the
reviewed implementation. Run the same review for a failed job's exact SHA
if it differs from both commits.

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
automatically. Remove the temporary trees after review. Dispatch both backend
checks and the daily updater for the reviewed Ianus commit. Only the updater
may advance [the lock](../simplex.lock).
