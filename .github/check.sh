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

# Shared by both backend checks on disposable GitHub-hosted Ubuntu runners.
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
dpkg-query -W "$@"
echo "::endgroup::"

echo "::group::Select pinned Haskell tools"
export GHCUP_SKIP_UPDATE_CHECK=1 GHCUP_INSTALL_BASE_PREFIX="$RUNNER_TEMP"
ghcup="$RUNNER_TEMP/ghcup"
curl -q -fsSL --connect-timeout 30 --max-time 900 --proto '=https' --proto-redir '=https' \
	https://downloads.haskell.org/~ghcup/0.2.6.2/x86_64-linux-ghcup-0.2.6.2 -o "$ghcup"
echo "9ed5da5449b48043a0d17e767c05d2ef585e25a639bb934329496c6d2fad9cf8  $ghcup" | sha256sum -c -
chmod 0755 "$ghcup"
"$ghcup" install ghc --set 9.14.2
"$ghcup" install cabal --set 3.16.1.0
export PATH="$GHCUP_INSTALL_BASE_PREFIX/.ghcup/bin:$PATH"
test "$(ghc --numeric-version)" = '9.14.2'
test "$(cabal --numeric-version)" = '3.16.1.0'
echo "::endgroup::"

echo "::group::Prepare selected SimpleX sources"
# A reusable workflow tests the candidate in its own disposable checkout.
if test -n "${CHAT_REV:-}${MQ_REV:-}"; then
	printf '%s simplex-chat\n%s simplexmq\n' "${CHAT_REV:?}" "${MQ_REV:?}" > simplex.lock
fi
scripts/prepare-sources.sh
echo "::endgroup::"

exec python3 -B scripts/build-record.py guarded sh .github/build.sh "$backend" "$project"
