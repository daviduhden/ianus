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
# Run from the repository root. Download only public dependency sources.
set -eu
umask 077
export LC_ALL=C
test -f ianus.cabal
if test "$#" -eq 1 && test "$1" = --verify; then
	exec python3 -B scripts/build-record.py verify
elif test "$#" -ne 0; then
	echo "Usage: scripts/prepare-sources.sh [--verify]" >&2
	exit 2
fi
if test -L vendor; then
	echo "vendor must be a directory inside the checkout." >&2
	exit 1
fi
# Only accept the two canonical rows published by the daily workflow.
{
	read -r chat_rev chat_name
	read -r mq_rev mq_name
} <simplex.lock
test "$chat_name" = simplex-chat && test "$mq_name" = simplexmq || exit 1
for pin in "$chat_rev" "$mq_rev"; do
	case "$pin" in
	*[!0123456789abcdef]*) exit 1 ;;
	esac
	test "${#pin}" = 40
done
printf '%s simplex-chat\n%s simplexmq\n' "$chat_rev" "$mq_rev" | cmp - simplex.lock

mkdir -p vendor
stage=$(mktemp -d vendor/.prepare.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
# Pin local inputs for the duration of preparation, including the recipe.
inputs() {
	sha256sum simplex.lock ianus.cabal cabal.project cabal.project.postgres scripts/prepare-sources.sh scripts/build-record.py patches/*.patch
}
inputs >"$stage/inputs"

# Keep local Git preferences from changing whitespace or hunk matching.
strict_apply() {
	git -c apply.ignoreWhitespace=no -c core.whitespace=blank-at-eol,blank-at-eof,space-before-tab \
		apply --whitespace=error-all "$@"
}

# Only a patch mismatch (exit 1) is expected. Preserve other Git errors.
expect_mismatch() {
	reason=$1
	shift
	if strict_apply --check "$@" 2>"$stage/recheck"; then
		echo "$reason: $*" >&2
		exit 1
	else
		status=$?
		if test "$status" -ne 1; then
			cat "$stage/recheck" >&2
			exit "$status"
		fi
	fi
}

apply_patch() {
	printf 'Checking %s in %s\n' "$2" "${1#"$stage/snapshot"/}"
	test -f "$2" && test ! -L "$2" || exit 1
	# Check and apply only forward. The reverse dry run verifies the postimage.
	strict_apply --directory="$1" --check "$2"
	strict_apply --directory="$1" "$2"
	strict_apply --directory="$1" --reverse --check "$2"
	expect_mismatch "Patch still applies after preparation" --directory="$1" "$2"
	printf '%s\n' "$2" >>"$stage/applied"
}

unpack() {
	url=$1 digest=$2 target=$3
	curl -q -fsSL --retry 4 --retry-max-time 180 --connect-timeout 30 --max-time 900 --proto '=https' --proto-redir '=https' "$url" -o "$stage/source.tar.gz"
	printf '%s  %s\n' "$digest" "$stage/source.tar.gz" | sha256sum -c -
	printf '%s %s\n' "$digest" "${target##*/}" >>"$stage/snapshot/sources.lock"
	mkdir -p "$target"
	tar -xzf "$stage/source.tar.gz" --strip-components=1 -C "$target"
}

publish() {
	prepared="$stage/$1"
	destination="vendor/$1"
	# GNU mv -n can succeed without moving anything. A remaining source
	# means we must compare the existing tree, including symlink targets.
	# This comparison ignores metadata such as permissions.
	if mv -nT -- "$prepared" "$destination" && ! test -d "$prepared"; then
		return
	fi
	if test -L "$destination" || ! test -d "$destination" ||
		! diff -qr --no-dereference -- "$prepared" "$destination" >/dev/null; then
		echo "Could not publish or verify $destination; inspect it before preparing again." >&2
		exit 1
	fi
}

# Fetch each exact commit in a fresh object database. Native dependencies follow
# MQ's gitlinks, with repository URLs controlled here rather than by submodules.
mkdir "$stage/snapshot"
snapshot_repo() {
	repo=$1 ref=$2 name=$3 target=$4
	objects="$stage/$name.git"
	git init --quiet --bare "$objects"
	printf 'Fetching %s at %s\n' "$repo" "$ref"
	attempt=1
	until git -C "$objects" fetch --quiet --no-tags --depth=1 "https://github.com/$repo.git" "$ref"; do
		test "$attempt" -lt 3 || exit 1
		sleep "$((attempt * 5))"
		attempt=$((attempt + 1))
	done
	revision=$(git -C "$objects" rev-parse --verify 'FETCH_HEAD^{commit}')
	test "$revision" = "$ref"
	printf '%s %s\n' "$revision" "$name" >>"$stage/snapshot/sources.lock"
	printf 'Selected %s at %s\n' "$name" "$revision"
	git -C "$objects" archive --format=tar --output=tree.tar "$revision"
	mkdir -p "$target"
	tar -xf "$objects/tree.tar" -C "$target"
}

chat="$stage/snapshot/simplex-chat"
mq="$stage/snapshot/simplexmq"
snapshot_repo simplex-chat/simplex-chat "$chat_rev" simplex-chat "$chat"
snapshot_repo simplex-chat/simplexmq "$mq_rev" simplexmq "$mq"
cmp simplex.lock "$stage/snapshot/sources.lock"
native_source() {
	link=$(git -C "$stage/simplexmq.git" rev-parse --verify "FETCH_HEAD:cbits/$1")
	test "$(git -C "$stage/simplexmq.git" ls-tree FETCH_HEAD -- "cbits/$1" | cut -d' ' -f1)" = 160000
	test ! -L "$mq/cbits" && test ! -L "$mq/cbits/$1" || exit 1
	snapshot_repo "$2" "$link" "$1" "$mq/cbits/$1"
}
git -C "$stage/simplexmq.git" ls-tree FETCH_HEAD:cbits >"$stage/cbits"
awk -F '\t' '/^160000 / {print $2}' "$stage/cbits" >"$stage/native"
printf '%s\n' blst libbbs libntruprime libsecp256k1 | diff -u - "$stage/native"
native_source blst supranational/blst
native_source libbbs simplex-chat/libbbs
native_source libntruprime simplex-chat/libntruprime
native_source libsecp256k1 bitcoin-core/secp256k1
# Preserve non-executable stack flags on x86-64 ELF.
for asm in "$mq"/cbits/blst/build/elf/*-x86_64.s; do
	test -f "$asm" && test ! -L "$asm" || exit 1
	if test "$(grep -c 'GNU-stack' "$asm")" != 1 ||
		! grep -Eqx '[.]section[[:space:]]+[.]note[.]GNU-stack,"",@progbits' "$asm"; then
		echo "Review GNU-stack declaration in $asm" >&2
		exit 1
	fi
	sed -i '/GNU-stack/s/,@progbits$//' "$asm"
done

# Every Chat patch must stand alone on the original revision and remain
# verifiable after the complete series. Driver patches below are ordered.
set -- patches/simplex-chat-constraint-evidence.patch \
	patches/simplex-chat-command-guards.patch \
	patches/simplex-chat-quiet-group-rejection.patch
for change; do
	printf 'Checking independent application of %s at %s\n' "$change" "$chat_rev"
	expect_mismatch "Chat patch already present or ambiguous" --directory="$chat" --reverse "$change"
	strict_apply --directory="$chat" --check "$change"
done
for change; do
	apply_patch "$chat" "$change"
done
for change; do
	strict_apply --directory="$chat" --reverse --check "$change"
	expect_mismatch "Chat patch still applies after the series" --directory="$chat" "$change"
done

apply_patch "$mq" patches/simplexmq-retry.patch
apply_patch "$mq" patches/simplexmq-ipv6.patch
apply_patch "$mq" patches/simplexmq-build-warnings.patch

# Keep the unsigned FromField instances with the class and publish both
# halves together. Only cabal.project.postgres selects this local library.
github=https://codeload.github.com
pg="$stage/snapshot/postgresql-simple"
unpack "$github/simplex-chat/postgresql-simple/tar.gz/b82b7742b052d6a8588e03552f35e6d32a6e6d5d" b25ccf29e856256d69ee8b61088f13e878af6a09a18e2beb2209b3f81ba3e9a1 "$pg"
apply_patch "$pg" patches/postgresql-simple.patch
apply_patch "$pg" patches/postgresql-simple-typeable.patch
apply_patch "$pg" patches/postgresql-simple-array.patch
apply_patch "$mq" patches/simplexmq-postgres-fields.patch

# Keep Aeson in the snapshot so older checkouts can retain vendor/aeson.
unpack "$github/simplex-chat/aeson/tar.gz/ffd6c0d89ab02b06991d8157724ba95885a72b34" 953476e998402e4f00d73edcdd2b1f38fda7a11aa2c1d1a26d56f5d86e2638d9 "$stage/snapshot/aeson"
apply_patch "$stage/snapshot/aeson" patches/aeson-solo.patch
apply_patch "$stage/snapshot/aeson" patches/aeson-typeable.patch
apply_patch "$stage/snapshot/aeson" patches/aeson-tagged-object.patch

# Keep YAML under the same warning policy as the other local libraries.
unpack "https://hackage-content.haskell.org/package/yaml-0.11.11.2/yaml-0.11.11.2.tar.gz" ee74923ee5b0fef74413c58aaa20ea59baf5d29d256a62fb47cc279570d9dc2f "$stage/snapshot/yaml"
apply_patch "$stage/snapshot/yaml" patches/yaml-typeable.patch

unpack "https://hackage-content.haskell.org/package/text-iso8601-0.1.1.2/text-iso8601-0.1.1.2.tar.gz" ddbb13aec70a2fd54c7a25bf85e38a467d0d5599980d21f4925b3c706f8f7398 "$stage/snapshot/text-iso8601"

snapshot_repo simplex-chat/sqlcipher-simple 6bf2796de625dca678c70e98560010c6ec7ed635 sqlcipher-simple "$stage/snapshot/sqlcipher-simple"
apply_patch "$stage/snapshot/sqlcipher-simple" patches/sqlcipher-simple-ghc914.patch
apply_patch "$stage/snapshot" patches/short-bytestring-fields.patch

# The Cabal build uses the checked-in amalgamation, not the upstream gitlink.
unpack "$github/simplex-chat/direct-sqlcipher/tar.gz/2330df3dc8c4b660674d3c02d76bb86f66c2abee" 3fd469a49cef7e71ec4c4239e1aea2e6ecc14fd55009bd7ea68fd1245f3c79a6 "$stage/snapshot/direct-sqlcipher"
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-shadow-table-const.patch
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-typeable.patch
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-https.patch

# The lock names inputs, including patches in a stable order. Its digest
# names the snapshot directory. Only the final rename switches both Cabal
# paths together. Keep vendor/current fixed throughout a build.
sort "$stage/applied" >"$stage/series"
printf '%s\n' patches/*.patch | diff -u - "$stage/series"
inputs >"$stage/final"
cmp "$stage/inputs" "$stage/final"
cat "$stage/inputs" >>"$stage/snapshot/sources.lock"
python3 -B scripts/build-record.py tree "$stage/snapshot" >>"$stage/snapshot/sources.lock"
fingerprint=$(sha256sum "$stage/snapshot/sources.lock")
snapshot="snapshot-${fingerprint%% *}"
mv -T "$stage/snapshot" "$stage/$snapshot"
publish "$snapshot"
ln -s "$snapshot" "$stage/current"
# Coordinate with build-record.py guarded. A running build keeps its
# selection even if a second preparation finishes downloading first.
python3 -B scripts/build-record.py select "$stage/current"
