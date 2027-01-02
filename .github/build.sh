#!/bin/sh
# Copyright (c) 2026, David Uhden Collado <david@uhden.dev>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License
# as published by the Free Software Foundation, version 3.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU Affero General Public License for more details.
#
# You should have received a copy of the
# GNU Affero General Public License along with this program.
# If not, see <https://www.gnu.org/licenses/>.

# The caller holds the source selection lock through unit tests.
set -eu
backend=$1
project=$2
if test "$backend" != postgresql; then
	unset IANUS_CI_PG_SOCKET
fi
reject_project_warnings() {
	if grep -Eq 'Warnings found while parsing the project file|Unrecognized field' "$1"; then
		echo "::error::Cabal project parsing emitted warnings for $backend" >&2
		exit 1
	fi
}
cat vendor/current/sources.lock
echo "Updating the package index for $backend"
update_log="$RUNNER_TEMP/update-$backend.log"
cabal update --project-file="$project" >"$update_log" 2>&1 && status=0 || status=$?
cat "$update_log"
test "$status" -eq 0 || exit "$status"
reject_project_warnings "$update_log"
for script in scripts/*.sh .github/*.sh; do sh -n "$script"; done
python3 -B scripts/test-source-archive.py
python3 -B scripts/test-snapshot.py
sh scripts/check-install.sh

# Check the solver plan before compiling and the resulting plan afterwards.
# The executable banner alone cannot identify both upstream store drivers.
set -- --project-file="$project" --ghc-options=-Werror --builddir=dist-newstyle
echo "Resolving the $backend build plan"
plan_log="$RUNNER_TEMP/resolve-$backend.log"
cabal build "$@" --dry-run ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration >"$plan_log" 2>&1 && status=0 || status=$?
cat "$plan_log"
test "$status" -eq 0 || exit "$status"
reject_project_warnings "$plan_log"
python3 -B scripts/build-record.py check-backend "$backend"
# A valid plan for an earlier selection must fail before compilation.
old_plan="${RUNNER_TEMP:?}/stale-plan.json"
cp dist-newstyle/cache/plan.json "$old_plan"
touch -t 200001010000 "$old_plan"
if python3 -B scripts/build-record.py check-backend "$backend" --plan "$old_plan" 2>"$old_plan.err"; then
	echo "Accepted a stale Cabal plan for $backend" >&2
	exit 1
else
	test "$?" -eq 2
	grep -Fxq 'Build record input error: Cabal plan predates source selection' "$old_plan.err"
fi
echo "Compiling the $backend executable and both test suites"
cabal build "$@" ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
python3 -B scripts/build-record.py check-backend "$backend"
stage=$(mktemp -d /tmp/ianus.XXXXXXXX)
pgbin=
cleanup_build() {
	if test -n "$pgbin" && test -f "$stage/pgdata/postmaster.pid"; then
		"$pgbin/pg_ctl" -D "$stage/pgdata" -w -m fast stop >/dev/null 2>&1 || true
	fi
	rm -rf -- "${stage:?}"
}
trap cleanup_build EXIT
# Keep the solved plan that produced the tested executable and suites before
# another Cabal command, such as list-bin, can replace it.
plan="$stage/plan.json"
cp dist-newstyle/cache/plan.json "$plan"
python3 -B scripts/build-record.py evidence "$backend" --plan "$plan"
binary=$(cabal list-bin "$@" ianus:exe:ianus)
record="$stage/build.cdx.json"
dpkg-query -W -f='${db:Status-Status} ${binary:Package} ${Version}\n' >"$stage/packages"
awk '$1 == "installed" {print $2, $3}' "$stage/packages" | LC_ALL=C sort -u >"$stage/native.txt"
python3 -B scripts/build-record.py inventory --plan "$plan" --revision "$GITHUB_SHA" \
	--environment "${ImageOS:?}-${ImageVersion:?}" --native "$stage/native.txt" \
	--binary "$binary" >"$record"
version=$("$binary" version)
echo "$version"
case "$version" in
*"($backend)") ;;
*)
	echo "Unexpected compiled backend" >&2; exit 1
	;;
esac
# Exercise the installed command surface without starting a gateway.
"$binary" help chat >"$stage/chat-help"
grep -Fq '!link' "$stage/chat-help"
grep -Fq '/address' "$stage/chat-help"
"$binary" source --help >"$stage/source-help"
grep -Fq 'cleanup --dry-run' "$stage/source-help"
"$binary" --json personality phrases >"$stage/phrases.json"
python3 - "$stage/phrases.json" <<'PYTHON'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    report = json.load(source)
phrases = report["result"]
if report["version"] != 1 or not isinstance(phrases, list) or len(set(phrases)) < 100:
    sys.exit("Invalid personality catalog")
PYTHON
export DESTDIR="$stage/install"
mkdir "$DESTDIR"
if test "$backend" = postgresql; then
	sh scripts/install.sh --postgresql "$binary"
	grep -qx 'LoadCredential=postgres-dsn:/etc/ianus/postgres-dsn' "$DESTDIR/usr/local/lib/systemd/system/ianus.service"
else
	sh scripts/install.sh "$binary"
fi
"$binary" config generate >"$stage/generated"
cmp "$stage/generated" "$DESTDIR/etc/ianus/ianus.toml"
# The integration suite needs private relays and disposable stores. Compile
# it above to catch API drift, then run only the unit suite on this runner.
if test "$backend" = postgresql; then
	pgbin=$(pg_config --bindir)
	"$pgbin/initdb" -D "$stage/pgdata" --auth-local=trust --auth-host=reject \
		--encoding=UTF8 --locale=C
	"$pgbin/pg_ctl" -D "$stage/pgdata" -l "$stage/postgres.log" \
		-o "-c listen_addresses='' -k $stage -p 5432" -w start
	"$pgbin/psql" -X -v ON_ERROR_STOP=1 -h "$stage" -p 5432 -d postgres \
		-c 'CREATE EXTENSION pgcrypto WITH SCHEMA public'
	export IANUS_CI_PG_SOCKET="$stage"
fi
echo "Running the $backend unit suite"
cabal test "$@" --test-show-details=direct ianus-unit

# Read the advisory export as data only. Keep the inventory and matches local.
feed="$stage/advisories"
git clone --quiet --depth 1 --single-branch --no-tags --branch generated/osv-export \
	https://github.com/haskell/security-advisories.git "$feed"
git -C "$feed" log -1 --format='Haskell OSV revision %H (%cI)'
if test -n "$(find "$feed" -type l -print -quit)"; then
	echo "Unexpected symbolic link in the advisory export" >&2
	exit 1
fi
status=0
python3 -B scripts/build-record.py review "$record" "$feed" >"$stage/review" || status=$?
case "$status" in
0) echo "No package names matched the Haskell advisory export" ;;
1)
	# A Python startup failure may also return 1 without a completed review.
	grep -q '^Reviewed [0-9][0-9]* affected-package records against ' "$stage/review"
	echo "::warning::Haskell advisory candidates require private range and patch review"
	;;
*) exit "$status" ;;
esac
