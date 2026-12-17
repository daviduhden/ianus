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
cat vendor/current/sources.lock
cabal update --project-file="$project"
for script in scripts/*.sh .github/*.sh; do sh -n "$script"; done
python3 -B scripts/test-source-archive.py
python3 -B scripts/test-snapshot.py
sh scripts/check-install.sh

# Check the solver plan before compiling and the resulting plan afterwards.
# The executable banner alone cannot identify both upstream store drivers.
set -- --project-file="$project" --ghc-options=-Werror --builddir=dist-newstyle
cabal build "$@" --dry-run ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
python3 -B scripts/build-record.py check-backend "$backend"
cabal build "$@" ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
python3 -B scripts/build-record.py check-backend "$backend"
python3 -B scripts/build-record.py evidence "$backend"
binary=$(cabal list-bin "$@" ianus:exe:ianus)
version=$("$binary" version)
echo "$version"
case "$version" in
*"($backend)") ;;
*)
	echo "Unexpected compiled backend" >&2; exit 1
	;;
esac
stage=$(mktemp -d)
trap 'rm -rf -- "${stage:?}"' EXIT
export DESTDIR="$stage"
if test "$backend" = postgresql; then
	sh scripts/install.sh --postgresql "$binary"
	grep -qx 'LoadCredential=postgres-dsn:/etc/ianus/postgres-dsn' "$stage/usr/local/lib/systemd/system/ianus.service"
else
	sh scripts/install.sh "$binary"
fi
"$binary" config generate >"$stage/generated"
cmp "$stage/generated" "$stage/etc/ianus/ianus.toml"
# The integration suite needs private relays and disposable stores. Compile
# it above to catch API drift, then run only the unit suite on this runner.
cabal test "$@" --test-show-details=direct ianus-unit
