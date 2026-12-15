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

# Shared by the two manual builds on disposable GitHub-hosted Ubuntu runners.
set -eu
: "${RUNNER_TEMP:?Missing runner temporary directory}"
backend=$1
set -- python3 build-essential pkg-config libgmp-dev libffi-dev libnuma-dev \
	libssl-dev zlib1g-dev curl git xz-utils
# Hosted Ubuntu already supplies the CA bundle. Avoid triggering a full
# rehash of the concatenated bundle just to install build dependencies.
if ! test -s /etc/ssl/certs/ca-certificates.crt; then
	set -- "$@" ca-certificates
fi
case "$backend" in
sqlite) project=cabal.project ;;
postgresql)
	project=cabal.project.postgres
	set -- "$@" libpq-dev
	;;
*)
	echo "Unsupported identity backend" >&2; exit 1
	;;
esac

echo "::group::Install native dependencies"
sudo apt-get update
sudo apt-get install -y --no-install-recommends "$@"
# The pinned GHC bindist requests gold when hsc2hs links its probes.
if ! command -v ld.gold >/dev/null; then
	sudo apt-get install -y --no-install-recommends binutils-gold
fi
ld.gold --version
dpkg-query -W "$@"
echo "::endgroup::"

echo "::group::Select pinned Haskell tools"
export GHCUP_SKIP_UPDATE_CHECK=1 GHCUP_INSTALL_BASE_PREFIX="$RUNNER_TEMP"
ghcup="$RUNNER_TEMP/ghcup"
curl -fsSL https://downloads.haskell.org/~ghcup/0.2.6.2/x86_64-linux-ghcup-0.2.6.2 -o "$ghcup"
echo "9ed5da5449b48043a0d17e767c05d2ef585e25a639bb934329496c6d2fad9cf8  $ghcup" | sha256sum -c -
chmod 0755 "$ghcup"
"$ghcup" install ghc --set 9.6.3
"$ghcup" install cabal --set 3.10.3.0
export PATH="$GHCUP_INSTALL_BASE_PREFIX/.ghcup/bin:$PATH"
test "$(ghc --numeric-version)" = '9.6.3'
test "$(cabal --numeric-version)" = '3.10.3.0'
echo "::endgroup::"

echo "::group::Prepare current SimpleX sources"
scripts/prepare-sources.sh
cat vendor/current/sources.lock
cabal update --project-file="$project"
echo "::endgroup::"

# Check the solver plan before compiling and the resulting plan afterwards.
# The executable banner alone cannot identify both upstream store drivers.
set -- --project-file="$project" --builddir=dist-newstyle
if [ "$backend" = sqlite ]; then
	set -- "$@" --ghc-options=-Werror
fi
cabal build "$@" --dry-run ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
python3 -B scripts/build-record.py check-backend "$backend"
cabal build "$@" ianus:exe:ianus ianus:test:ianus-unit ianus:test:ianus-integration
python3 -B scripts/build-record.py check-backend "$backend"
binary=$(cabal list-bin "$@" ianus:exe:ianus)
version=$("$binary" version)
echo "$version"
case "$version" in
*"($backend)") ;;
*)
	echo "Unexpected compiled backend" >&2; exit 1
	;;
esac
# The integration suite needs private relays and disposable stores. Compile
# it above to catch API drift, then run only the unit suite on this runner.
cabal test "$@" --test-show-details=direct ianus-unit
