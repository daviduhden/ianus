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
	set -- "$@" libpq-dev postgresql
	;;
*)
	echo "Unsupported identity backend" >&2; exit 1
	;;
esac

echo "::group::Install native dependencies"
export DEBIAN_FRONTEND=noninteractive
sudo -E apt-get -o Acquire::Retries=3 update
sudo -E apt-get -o Acquire::Retries=3 install -y --no-install-recommends "$@"
dpkg-query -W "$@"
echo "::endgroup::"

echo "::group::Select pinned Haskell tools"
export GHCUP_SKIP_UPDATE_CHECK=1 GHCUP_INSTALL_BASE_PREFIX="$RUNNER_TEMP"
ghcup="$RUNNER_TEMP/ghcup"
download_tool_input() {
	curl -q -fsSL --show-error --retry 4 --retry-connrefused --connect-timeout 30 \
		--max-time 180 --proto '=https' --proto-redir '=https' "$@"
}
download_tool_input https://downloads.haskell.org/~ghcup/0.2.6.2/x86_64-linux-ghcup-0.2.6.2 -o "$ghcup"
echo "9ed5da5449b48043a0d17e767c05d2ef585e25a639bb934329496c6d2fad9cf8  $ghcup" | sha256sum -c -
chmod 0755 "$ghcup"
# A fresh runner has no metadata cache if the default channel returns 503.
revision=ae917931648dac21f7d205b0a600f0bf849ac02b
metadata="$RUNNER_TEMP/ghcup-0.1.0.yaml"
if ! download_tool_input "https://raw.githubusercontent.com/haskell/ghcup-metadata/$revision/ghcup-0.1.0.yaml" -o "$metadata"; then
	echo "Retrying GHCup metadata at $revision through the GitHub contents API"
	download_tool_input -H 'Accept: application/vnd.github.raw+json' \
		"https://api.github.com/repos/haskell/ghcup-metadata/contents/ghcup-0.1.0.yaml?ref=$revision" -o "$metadata"
fi
echo "b18877df4deaf9ed90ca64d3969472e79cc994159a0b1513639558bf892ce05f  $metadata" | sha256sum -c -
export GHCUP_CURL_OPTS='--retry 4 --retry-connrefused --connect-timeout 30'
"$ghcup" --url-source "file://$metadata" --metadata-fetching-mode Strict install ghc --set 9.14.2
"$ghcup" --url-source "file://$metadata" --metadata-fetching-mode Strict install cabal --set 3.16.1.0
export PATH="$GHCUP_INSTALL_BASE_PREFIX/.ghcup/bin:$PATH"
test "$(ghc --numeric-version)" = '9.14.2'
test "$(cabal --numeric-version)" = '3.16.1.0'
echo "::endgroup::"

exec python3 -B scripts/build-record.py guarded sh .github/build.sh "$backend" "$project"
