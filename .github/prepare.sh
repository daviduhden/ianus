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
# Standalone dispatch uses the recorded pair. Only a reusable call can
# supply a replacement in this disposable checkout.
if test -n "${CHAT_REV:-}${MQ_REV:-}"; then
	printf '%s simplex-chat\n%s simplexmq\n' "${CHAT_REV:?}" "${MQ_REV:?}" > simplex.lock
fi
echo "Preparing revisions for $1"
cat simplex.lock
scripts/prepare-sources.sh
selection=$(stat -c '%d:%i' vendor/current)
cp vendor/current/sources.lock "$RUNNER_TEMP/sources.lock"
echo "Checking repeat preparation for $1"
scripts/prepare-sources.sh
cmp "$RUNNER_TEMP/sources.lock" vendor/current/sources.lock
if test "$(stat -c '%d:%i' vendor/current)" != "$selection"; then
	echo "Repeat preparation replaced the source selection for $1" >&2
	exit 1
fi
# Bind the backend output to the actual first two records, even if both
# jobs accidentally prepared the same stale pair.
head -n 2 "$RUNNER_TEMP/sources.lock" > "$RUNNER_TEMP/prepared-pair"
cmp simplex.lock "$RUNNER_TEMP/prepared-pair"
pair=$(sha256sum "$RUNNER_TEMP/prepared-pair")
echo "pair=${pair%% *}" >> "${GITHUB_OUTPUT:?}"
digest=$(sha256sum "$RUNNER_TEMP/sources.lock")
echo "digest=${digest%% *}" >> "${GITHUB_OUTPUT:?}"
