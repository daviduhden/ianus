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
test -f ianus.cabal
test -f patches/simplexmq-retry.patch
test -f patches/aeson-bounded-scientific.patch
if test -L vendor; then
	echo "vendor must be a directory inside the checkout." >&2
	exit 1
fi
mkdir -p vendor
stage=$(mktemp -d vendor/.prepare.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
unpack() {
	url=$1 digest=$2 target=$3
	curl -q -fsSL --connect-timeout 30 --max-time 900 --proto '=https' --proto-redir '=https' "$url" -o "$stage/source.tar.gz"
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

# Resolve a branch exactly once, in a fresh object database. Archive that
# commit even if master moves during preparation. Native dependencies follow
# MQ's gitlinks, with repository URLs controlled here rather than by submodules.
mkdir "$stage/snapshot"
snapshot_repo() {
	repo=$1 ref=$2 name=$3 target=$4
	objects="$stage/$name.git"
	git init --quiet --bare "$objects"
	git -C "$objects" fetch --quiet --no-tags --depth=1 "https://github.com/$repo.git" "$ref"
	revision=$(git -C "$objects" rev-parse --verify 'FETCH_HEAD^{commit}')
	if test "$ref" != refs/heads/master; then test "$revision" = "$ref"; fi
	printf '%s %s\n' "$revision" "$name" >>"$stage/snapshot/sources.lock"
	printf 'Selected %s at %s\n' "$name" "$revision"
	git -C "$objects" archive --format=tar --output=tree.tar "$revision"
	mkdir -p "$target"
	tar -xf "$objects/tree.tar" -C "$target"
}

chat="$stage/snapshot/simplex-chat"
mq="$stage/snapshot/simplexmq"
snapshot_repo simplex-chat/simplex-chat refs/heads/master simplex-chat "$chat"
snapshot_repo simplex-chat/simplexmq refs/heads/master simplexmq "$mq"
native_source() {
	link=$(git -C "$stage/simplexmq.git" rev-parse --verify "FETCH_HEAD:cbits/$1")
	test "$(git -C "$stage/simplexmq.git" ls-tree FETCH_HEAD -- "cbits/$1" | cut -d' ' -f1)" = 160000
	test ! -L "$mq/cbits" && test ! -L "$mq/cbits/$1" || exit 1
	snapshot_repo "$2" "$link" "$1" "$mq/cbits/$1"
}
native_source blst supranational/blst
native_source libbbs simplex-chat/libbbs
native_source libsecp256k1 bitcoin-core/secp256k1
# Preserve non-executable stack flags on x86-64 ELF.
sed -i 's/^\([.]section[[:space:]][[:space:]]*[.]note[.]GNU-stack,""\),@progbits$/\1/' "$mq"/cbits/blst/build/elf/*-x86_64.s

git apply --directory="$chat" patches/simplex-chat-client-warnings.patch
git apply --directory="$chat" patches/simplex-chat-group-command-guard.patch
git apply --directory="$chat" patches/simplex-chat-quiet-group-rejection.patch
git apply --directory="$mq" patches/simplexmq-retry.patch
git apply --directory="$mq" patches/simplexmq-ipv6.patch
git apply --directory="$mq" patches/simplexmq-client-dependencies.patch
git apply --directory="$mq" patches/simplexmq-unused-parsers.patch
git apply --directory="$mq" patches/simplexmq-entity-service-role.patch
git apply --directory="$mq" patches/simplexmq-build-warnings.patch

# Keep the unsigned FromField instances with the class and publish both
# halves together. Only cabal.project.postgres selects this local library.
pg="$stage/snapshot/postgresql-simple"
unpack "https://hackage-content.haskell.org/package/postgresql-simple-0.7.0.0/postgresql-simple-0.7.0.0.tar.gz" 8cb81bb55100715e590d3215d0f0eb6f6c39cc070c070ab621b00cfcc5e4a13e "$pg"
git apply --directory="$pg" patches/postgresql-simple-ghc96.patch
git apply --directory="$mq" patches/simplexmq-postgres-fields.patch

github=https://codeload.github.com
unpack "$github/simplex-chat/aeson/tar.gz/aab7b5a14d6c5ea64c64dcaee418de1bb00dcc2b" 5cedadff2ae3c4603cae46affdbcdf163b191c121993906172fb37c7834f3004 "$stage/aeson"
git apply --directory="$stage/aeson" patches/aeson-bounded-scientific.patch
git apply --directory="$stage/aeson" patches/aeson-ghc96-solo.patch
git apply --directory="$stage/aeson" patches/aeson-th-field-parsers.patch
publish aeson

unpack "https://hackage-content.haskell.org/package/text-iso8601-0.1.1.2/text-iso8601-0.1.1.2.tar.gz" ddbb13aec70a2fd54c7a25bf85e38a467d0d5599980d21f4925b3c706f8f7398 "$stage/text-iso8601"
publish text-iso8601

# The Cabal build uses the checked-in amalgamation, not the upstream gitlink.
unpack "$github/simplex-chat/direct-sqlcipher/tar.gz/2330df3dc8c4b660674d3c02d76bb86f66c2abee" 3fd469a49cef7e71ec4c4239e1aea2e6ecc14fd55009bd7ea68fd1245f3c79a6 "$stage/direct-sqlcipher"
git apply --directory="$stage/direct-sqlcipher" patches/direct-sqlcipher-shadow-table-const.patch
publish direct-sqlcipher

# The lock names inputs, including patches in a stable order. Its digest
# names the snapshot directory. Only the final rename switches both Cabal
# paths together. Keep vendor/current fixed throughout a build.
export LC_ALL=C
sha256sum patches/*.patch >>"$stage/snapshot/sources.lock"
fingerprint=$(sha256sum "$stage/snapshot/sources.lock")
snapshot="snapshot-${fingerprint%% *}"
mv -T "$stage/snapshot" "$stage/$snapshot"
publish "$snapshot"
ln -s "$snapshot" "$stage/current"
mv -Tf "$stage/current" vendor/current
