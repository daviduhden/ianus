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

# Manual build inventory and advisory review

Use a clean, disposable build checkout. The inventory tool uses
Python 3.9+ and the standard library. Inventory and advisory review use
local files. Only `compare-runs` reads GitHub through gh. The `guarded`
subcommand executes the explicit command supplied by the builder.

Use [the build sequence](testing.md#build-sequence) to produce the plan.
Follow [regression prevention](regression-prevention.md) if either backend
fails before inventory collection.

## Compare manual checks

Use `python3 -B scripts/build-record.py guarded COMMAND ARG...` from
the repository root after preparation. Keep compilation and tests inside
one invocation. Publication of a new vendor/current and guarded builds
share an exclusive directory lock. A conflicting operation fails. The
wrapper checks the resolved directory, source record, preparation inputs
and patched tree before and after the command. A change that is reverted
between checks may escape detection. A digest cannot authenticate its author.
Use a trusted checkout and separate worktrees for parallel builds.

Both standalone dispatches use the committed `simplex.lock` at their revision.
After both finish, run the following in the same repository.

    python3 -B scripts/build-record.py compare-runs SQLITE_RUN_ID POSTGRES_RUN_ID

The command checks the workflow names, manual trigger, conclusions,
IANUS revision, GHC and Cabal versions, upstream commits and full source
lock digest, including patches. It prints only the selected evidence.
Missing evidence, a failed job or differing inputs prevent qualification.
Keep historical results separate. Recheck both builds after upstream
changes. A matching pair does not establish binary reproducibility.

## Hosted inventory and advisory checks

Each hosted build creates a temporary CycloneDX inventory from its selected
plan, executable, source lock, installed Debian packages and runner image
version. After unit tests, the job fetches the Haskell advisory database
branch `generated/osv-export` as data and records the exact feed commit.
The runner deletes the inventory and the detailed review on exit. Neither
is uploaded. The hosted image version is useful for comparisons but does
not supply the immutable image digest required for release qualification.

An empty or invalid feed fails the check. A name match produces a warning
because the package may fall outside affected ranges or contain a backport.
For each warning, repeat the offline procedure below privately with the
same inputs and recorded feed commit. Also review the current feed before
deployment. Compare the source locks and feed commits across both jobs.

## Build evidence

Finish all preparation and repeatability checks before the build.
Do not prepare again during resolution,
compilation, testing or evidence collection. Record the IANUS commit, the
resolved Chat and MQ commits, host architecture, image digest, compiler and
linker versions. Use the same build targets and warning flags as the manual
backend checks. Collect the plan immediately after the build of the executable and
both test targets, before another Cabal command can replace it. Save the
binary path printed by the build in IANUS_BINARY and the immutable builder
image identifier in IANUS_IMAGE. Keep the original plan private as it can
contain local paths and source URLs.

In a minimal Debian or Ubuntu builder, the following records installed
packages as a conservative inventory of the native environment. On Arch
substitute `pacman -Q` for the package query. Add any manually built native
components as distinct whitespace-separated name and version pairs, including
the bundled SQLCipher and SQLite versions verified against the amalgamation
and native image codec revisions verified against their gitlinks.

```sh
set -eu
umask 077
record=$(mktemp -d)
cp dist-newstyle/cache/plan.json vendor/current/sources.lock "$record/"
dpkg-query -W -f='${db:Status-Status} ${binary:Package} ${Version}\n' > "$record/packages"
awk '$1 == "installed" {print $2, $3}' "$record/packages" > "$record/native.txt"
python3 scripts/build-record.py inventory \
    --revision "$(git rev-parse HEAD)" --environment "${IANUS_IMAGE:?}" \
    --native "$record/native.txt" --binary "${IANUS_BINARY:?}" \
    > "$record/build.cdx.json"
```

The CycloneDX 1.5 inventory includes test and build dependencies, Cabal unit
IDs and edges, local source identifiers, patch hashes, MQ native gitlinks,
the SQLCipher wrapper and amalgamation hashes and the executable hash. Host
packages describe the build environment. Verify actual binary linkage,
static libraries, license notices and architecture separately. Check the
inventory with a CycloneDX schema validator before distribution. The tool
checks the selected snapshot name, patch hashes, core package paths, manifest
versions, generated upstream flags, expected local packages, client and
SQLCipher flags and compiler/Cabal versions. The check-backend, evidence and
inventory commands all reject plans that predate the current selection or
name a different toolchain; check-backend also verifies the selected source
manifest and tree. Identical repeat preparation preserves the selection
timestamp. Hosted builds capture the solved plan before `cabal list-bin`
can replace it and pass that captured plan to evidence and inventory
collection. These checks cannot authenticate source contents,
a supplied revision, the correspondence of an arbitrary binary to a plan,
or the completeness of the host inventory.

Keep the selected snapshot, other prepared vendor trees and package cache
with the private build record. Reproduce in a separate clean checkout at the
same revision with the same prepared inputs, original vendor layout and
offline Cabal cache. A newer `simplex.lock` may select different commits. Run the
inventory command with `--compare /private/previous/build.cdx.json` and
redirect to a new file. Exit 1 means the new inventory differs. Compare both
JSON files with `diff -u` to locate the changed input or executable digest.
Exit 2 indicates invalid input. Repeat for each architecture independently.
Record the manual unit, private relay and deployment results separately as
described in [the test matrix](testing.md).

## Offline advisory triage

Obtain an authorized, current local snapshot of the
[Haskell OSV export](https://github.com/haskell/security-advisories/tree/generated/osv-export).
Record its revision and retrieval date. Use the directory containing the
individual OSV JSON records, without unrelated JSON files.

```sh
python3 scripts/build-record.py review "$record/build.cdx.json" /private/osv-export
```

Exit 1 requests human review of candidate matches. A listed version may
already have a local backport, and an export can omit versions described by
a range. The tool reports `check-range` for every other same-name match.
Check each advisory's affected ranges, affected code, selected flags, linked
components and patches. Record the decision, supporting evidence and owner
for each unresolved match. Exit 2 includes missing or empty advisory feeds.
Exit 0 only means this snapshot yielded no matching Hackage package names.
Review upstream SimpleX, distribution and native advisories separately,
including the bundled database engine and image codecs. The offline scan
cannot determine reachability or establish release readiness.
