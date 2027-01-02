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
echo "Recorded revisions at ${GITHUB_SHA:?}"
cat simplex.lock
cp simplex.lock "$RUNNER_TEMP/recorded.lock"
# Standalone dispatch uses the recorded pair. Only a reusable call can
# supply a replacement in this disposable checkout.
if test -n "${CHAT_REV:-}${MQ_REV:-}"; then
	printf '%s simplex-chat\n%s simplexmq\n' "${CHAT_REV:?}" "${MQ_REV:?}" >simplex.lock
	echo "Candidate revisions for $1"
	cat simplex.lock
fi
echo "Preparing revisions for $1"
cat simplex.lock
scripts/prepare-sources.sh
test -f vendor/current/upstream.project
grep -Eq '^  ghc-options: (-optP-D[[:alnum:]-]+)( -optP-D[[:alnum:]-]+)*$' vendor/current/upstream.project || {
	echo "Generated upstream.project uses unsupported Cabal options" >&2
	exit 1
}
selection=$(stat -c '%d:%i:%y' vendor/current)
cp vendor/current/sources.lock "$RUNNER_TEMP/sources.lock"
echo "Checking repeat preparation for $1"
scripts/prepare-sources.sh
cmp "$RUNNER_TEMP/sources.lock" vendor/current/sources.lock
if test "$(stat -c '%d:%i:%y' vendor/current)" != "$selection"; then
	echo "Repeat preparation replaced the source selection for $1" >&2
	exit 1
fi

# Corrupt only a disposable copy. Require the specific rejection so an
# unrelated failure (missing file, broken verifier) cannot pass this check.
echo "Checking offline source verification for $1"
fixture=$(mktemp -d "$RUNNER_TEMP/verify.XXXXXXXX")
trap 'rm -rf -- "${fixture:?}"' EXIT
cp -a scripts patches vendor simplex.lock ianus.cabal cabal.project cabal.project.postgres "$fixture/"
(
	cd "$fixture"
	reject_snapshot() {
		if sh scripts/prepare-sources.sh --verify 2>diagnostic; then
			echo "Expected verification to reject: $1" >&2
			exit 1
		else
			test "$?" -eq 2
			cat diagnostic
			grep -Fxq "Build record input error: $1" diagnostic
		fi
	}
	sh scripts/prepare-sources.sh --verify
	cp -a simplex.lock simplex.lock.keep
	printf '\n' >>simplex.lock
	reject_snapshot "Source manifest must start with simplex.lock"
	cp -a simplex.lock.keep simplex.lock
	touch vendor/current/unexpected.rej
	reject_snapshot "Patch residue at unexpected.rej"
	rm vendor/current/unexpected.rej
	cp -a vendor/current/simplex-chat/simplex-chat.cabal chat.cabal.keep
	printf '\n' >>vendor/current/simplex-chat/simplex-chat.cabal
	reject_snapshot "Prepared source tree changed"
	cp -a chat.cabal.keep vendor/current/simplex-chat/simplex-chat.cabal
	cp -a vendor/current/upstream.project upstream.project.keep
	printf '\n' >>vendor/current/upstream.project
	reject_snapshot "Prepared source tree changed"
	cp -a upstream.project.keep vendor/current/upstream.project
	sed -i 's/^  ghc-options:/  cpp-options:/' vendor/current/upstream.project
	reject_snapshot "Invalid upstream.project compatibility flags"
	cp -a upstream.project.keep vendor/current/upstream.project
	cp -a vendor/current/sources.lock sources.lock.keep
	printf '\n' >>vendor/current/sources.lock
	reject_snapshot "Source record differs from snapshot name"
	cp -a sources.lock.keep vendor/current/sources.lock
	cp -a ianus.cabal ianus.cabal.keep
	printf '\n' >>ianus.cabal
	reject_snapshot "Preparation input changed: ianus.cabal"
	cp -a ianus.cabal.keep ianus.cabal
	finished=vendor/current/simplexmq/src/Simplex/Messaging/Transport/Finished.hs
	cp -a "$finished" finished.hs.keep
	rm "$finished"
	reject_snapshot "Missing SimpleXMQ Transport.Finished module"
	cp -a finished.hs.keep "$finished"
	sh scripts/prepare-sources.sh --verify
)
# Bind the backend output to the actual first two records, even if both
# jobs accidentally prepared the same stale pair.
head -n 2 "$RUNNER_TEMP/sources.lock" >"$RUNNER_TEMP/prepared-pair"
cmp simplex.lock "$RUNNER_TEMP/prepared-pair"
pair=$(sha256sum "$RUNNER_TEMP/prepared-pair")
echo "pair=${pair%% *}" >>"${GITHUB_OUTPUT:?}"
digest=$(sha256sum "$RUNNER_TEMP/sources.lock")
echo "digest=${digest%% *}" >>"${GITHUB_OUTPUT:?}"
