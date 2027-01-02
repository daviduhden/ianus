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
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
test -f ianus.cabal
if test "$#" -eq 1 && test "$1" = --verify; then
	exec python3 -B scripts/build-record.py verify
elif test "$#" -ne 0; then
	echo "Usage: scripts/prepare-sources.sh [--verify]" >&2
	exit 2
fi
fail() {
	echo "$*" >&2
	exit 1
}
if test -L vendor; then
	fail "vendor must be a directory inside the checkout."
fi
if test -d vendor; then
	for stale in vendor/.prepare.*; do
		if test -e "$stale" || test -L "$stale"; then
			fail "Stale source preparation directory $stale. Inspect and remove it before preparing again."
		fi
	done
fi
# Only accept the two canonical rows published by the daily workflow.
test -f simplex.lock || fail "Missing simplex.lock."
{
	IFS=' ' read -r chat_rev chat_name || fail "simplex.lock is missing the SimpleX Chat row."
	IFS=' ' read -r mq_rev mq_name || fail "simplex.lock is missing the SimpleXMQ row."
	if IFS=' ' read -r _; then
		fail "simplex.lock must contain exactly two rows."
	fi
} <simplex.lock
test "$chat_name" = simplex-chat || fail "First simplex.lock row must name simplex-chat."
test "$mq_name" = simplexmq || fail "Second simplex.lock row must name simplexmq."
for pin in "$chat_rev" "$mq_rev"; do
	case "$pin" in
	*[!0123456789abcdef]*) fail "simplex.lock contains a non-lowercase-hex revision: $pin" ;;
	esac
	test "${#pin}" = 40 || fail "simplex.lock revision must be a full commit ID: $pin"
done
printf '%s simplex-chat\n%s simplexmq\n' "$chat_rev" "$mq_rev" | cmp - simplex.lock ||
	fail "simplex.lock is not in canonical two-row form."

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
	status=0
	strict_apply --check "$@" 2>"$stage/recheck" || status=$?
	if test "$status" -eq 0; then
		echo "$reason: $*" >&2
		exit 1
	elif test "$status" -ne 1; then
		cat "$stage/recheck" >&2
		exit "$status"
	fi
}

apply_patch() {
	tree=$1
	patch=$2
	label=$3
	revision=$4
	printf 'Checking %s in %s at %s\n' "$patch" "$label" "$revision"
	if test ! -f "$patch" || test -L "$patch"; then
		fail "Missing or linked patch $patch."
	fi
	status=0
	strict_apply --directory="$tree" --check "$patch" || status=$?
	if test "$status" -ne 0; then
		echo "::error::Patch $patch does not apply to $label at $revision" >&2
		exit "$status"
	fi
	status=0
	strict_apply --directory="$tree" "$patch" || status=$?
	if test "$status" -ne 0; then
		echo "::error::Patch $patch failed while applying to $label at $revision" >&2
		exit "$status"
	fi
	status=0
	strict_apply --directory="$tree" --reverse --check "$patch" || status=$?
	if test "$status" -ne 0; then
		echo "::error::Patch $patch did not produce its expected result in $label at $revision" >&2
		exit "$status"
	fi
	expect_mismatch "Patch still applies after preparation" --directory="$tree" "$patch"
	printf '%s\n' "$patch" >>"$stage/applied"
}

unpack() {
	url=$1 digest=$2 target=$3
	if ! curl -q -fsSL --retry 4 --retry-max-time 180 --connect-timeout 30 --max-time 900 --proto '=https' --proto-redir '=https' "$url" -o "$stage/source.tar.gz"; then
		echo "::error::Failed to download $url" >&2
		exit 1
	fi
	if ! printf '%s  %s\n' "$digest" "$stage/source.tar.gz" | sha256sum -c -; then
		echo "::error::Checksum mismatch for $url (expected $digest)" >&2
		exit 1
	fi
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
	while ! git -C "$objects" fetch --quiet --no-tags --depth=1 "https://github.com/$repo.git" "$ref"; do
		test "$attempt" -lt 3 || fail "Failed to fetch $repo at $ref after $attempt attempts."
		sleep "$((attempt * 5))"
		attempt=$((attempt + 1))
	done
	revision=$(git -C "$objects" rev-parse --verify 'FETCH_HEAD^{commit}')
	test "$revision" = "$ref" || fail "Fetched $repo revision $revision does not match $ref."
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
cmp simplex.lock "$stage/snapshot/sources.lock" ||
	fail "Fetched SimpleX revisions do not match simplex.lock."

# The encoding refactor and the statement-cache change are revision-bound APIs.
# Detect the selected pair explicitly and reject mutually incompatible masters.
marker_present() {
	file=$1
	marker=$2
	test -f "$file" && test ! -L "$file" || fail "Missing expected upstream source file: $file"
	status=0
	grep -Fq "$marker" "$file" || status=$?
	case "$status" in
	0) return 0 ;;
	1) return 1 ;;
	*) fail "Failed to inspect upstream source file: $file" ;;
	esac
}
builder_api=false
if marker_present "$mq/src/Simplex/Messaging/Encoding/String.hs" 'strEncodeBytes'; then
	builder_api=true
fi
chat_builder=false
if marker_present "$chat/src/Simplex/Chat/Types.hs" 'strEncodeBytes'; then
	chat_builder=true
fi
test "$builder_api" = "$chat_builder" ||
	fail "Incompatible upstream pair: SimpleX Chat $chat_rev and SimpleXMQ $mq_rev use different encoding APIs."
cached_statements=false
chat_sqlite_cache=false
chat_postgres_cache=false
if marker_present "$chat/src/Simplex/Chat/Options/SQLite.hs" 'cacheStatements'; then
	chat_sqlite_cache=true
fi
if marker_present "$chat/src/Simplex/Chat/Options/Postgres.hs" 'cacheStatements'; then
	chat_postgres_cache=true
fi
test "$chat_sqlite_cache" = "$chat_postgres_cache" ||
	fail "Incompatible SimpleX Chat $chat_rev database option definitions."
mq_sqlite_cache=false
if marker_present "$mq/src/Simplex/Messaging/Agent/Store/SQLite/Common.hs" 'cacheStatements'; then
	mq_sqlite_cache=true
fi
test "$chat_sqlite_cache" = "$mq_sqlite_cache" ||
	fail "Incompatible upstream pair: SimpleX Chat $chat_rev and SimpleXMQ $mq_rev use different statement-cache APIs."
if test "$chat_sqlite_cache" = true; then
	cached_statements=true
fi
message_queue_limit=false
if marker_present "$mq/src/Simplex/Messaging/Agent/Env/SQLite.hs" 'msgQLimit'; then
	message_queue_limit=true
fi
if test "$builder_api" = true; then
	ipv6_patch=patches/simplexmq-ipv6-builder.patch
	mq_short_patch=patches/simplexmq-short-bytestring-fields-builder.patch
	alternate_ipv6_patch=patches/simplexmq-ipv6-legacy.patch
	alternate_mq_short_patch=patches/simplexmq-short-bytestring-fields-legacy.patch
else
	ipv6_patch=patches/simplexmq-ipv6-legacy.patch
	mq_short_patch=patches/simplexmq-short-bytestring-fields-legacy.patch
	alternate_ipv6_patch=patches/simplexmq-ipv6-builder.patch
	alternate_mq_short_patch=patches/simplexmq-short-bytestring-fields-builder.patch
fi
printf 'Selected upstream APIs: builder=%s, statement_cache=%s, msg_queue_limit=%s\n' \
	"$builder_api" "$cached_statements" "$message_queue_limit"

native_source() {
	link=$(git -C "$stage/simplexmq.git" rev-parse --verify "FETCH_HEAD:cbits/$1")
	test "$(git -C "$stage/simplexmq.git" ls-tree FETCH_HEAD -- "cbits/$1" | cut -d' ' -f1)" = 160000 ||
		fail "Missing reviewed native gitlink: $1"
	test ! -L "$mq/cbits" && test ! -L "$mq/cbits/$1" || fail "Unexpected native source symlink: $1"
	snapshot_repo "$2" "$link" "$1" "$mq/cbits/$1"
}
git -C "$stage/simplexmq.git" ls-tree FETCH_HEAD:cbits >"$stage/cbits"
awk -F '\t' '/^160000 / {print $2}' "$stage/cbits" >"$stage/native"
printf '%s\n' blst libbbs libntruprime libsecp256k1 | diff -u - "$stage/native" ||
	fail "Reviewed SimpleXMQ native gitlinks changed."
native_source blst supranational/blst
native_source libbbs simplex-chat/libbbs
native_source libntruprime simplex-chat/libntruprime
native_source libsecp256k1 bitcoin-core/secp256k1
# Preserve non-executable stack flags on x86-64 ELF.
for asm in "$mq"/cbits/blst/build/elf/*-x86_64.s; do
	test -f "$asm" && test ! -L "$asm" || fail "Missing reviewed blst assembly source: $asm"
	if test "$(grep -c 'GNU-stack' "$asm")" != 1 ||
		! grep -Eqx '[.]section[[:space:]]+[.]note[.]GNU-stack,"",@progbits' "$asm"; then
		fail "Review GNU-stack declaration in $asm"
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
	apply_patch "$chat" "$change" simplex-chat "$chat_rev"
done
for change; do
	strict_apply --directory="$chat" --reverse --check "$change"
	expect_mismatch "Chat patch still applies after the series" --directory="$chat" "$change"
done

# Revision-specific MQ patches must reject the opposite generation.
expect_mismatch "Alternate MQ IPv6 patch unexpectedly applies" --directory="$mq" "$alternate_ipv6_patch"
expect_mismatch "Alternate MQ SQL field patch unexpectedly applies" --directory="$mq" "$alternate_mq_short_patch"
apply_patch "$mq" patches/simplexmq-retry.patch simplexmq "$mq_rev"
apply_patch "$mq" "$ipv6_patch" simplexmq "$mq_rev"
apply_patch "$mq" patches/simplexmq-build-warnings.patch simplexmq "$mq_rev"
finished_module="$mq/src/Simplex/Messaging/Transport/Finished.hs"
test -f "$finished_module" && test ! -L "$finished_module" ||
	fail "simplexmq-build-warnings.patch did not create Simplex.Messaging.Transport.Finished."
grep -Fq 'module Simplex.Messaging.Transport.Finished (localFinished, peerFinished) where' "$finished_module" ||
	fail "Simplex.Messaging.Transport.Finished has unexpected content."

# Keep the unsigned FromField instances with the class and publish both
# halves together. Only cabal.project.postgres selects this local library.
github=https://codeload.github.com
pg_rev=b82b7742b052d6a8588e03552f35e6d32a6e6d5d
pg_digest=b25ccf29e856256d69ee8b61088f13e878af6a09a18e2beb2209b3f81ba3e9a1
pg="$stage/snapshot/postgresql-simple"
unpack "$github/simplex-chat/postgresql-simple/tar.gz/$pg_rev" "$pg_digest" "$pg"
apply_patch "$pg" patches/postgresql-simple.patch postgresql-simple "$pg_rev"
apply_patch "$pg" patches/postgresql-simple-typeable.patch postgresql-simple "$pg_rev"
apply_patch "$pg" patches/postgresql-simple-array.patch postgresql-simple "$pg_rev"
apply_patch "$mq" patches/simplexmq-postgres-fields.patch simplexmq "$mq_rev"

# Keep Aeson in the snapshot so older checkouts can retain vendor/aeson.
aeson_rev=ffd6c0d89ab02b06991d8157724ba95885a72b34
aeson_digest=953476e998402e4f00d73edcdd2b1f38fda7a11aa2c1d1a26d56f5d86e2638d9
unpack "$github/simplex-chat/aeson/tar.gz/$aeson_rev" "$aeson_digest" "$stage/snapshot/aeson"
apply_patch "$stage/snapshot/aeson" patches/aeson-solo.patch aeson "$aeson_rev"
apply_patch "$stage/snapshot/aeson" patches/aeson-typeable.patch aeson "$aeson_rev"
apply_patch "$stage/snapshot/aeson" patches/aeson-tagged-object.patch aeson "$aeson_rev"

# Keep YAML under the same warning policy as the other local libraries.
yaml_archive=yaml-0.11.11.2
yaml_digest=ee74923ee5b0fef74413c58aaa20ea59baf5d29d256a62fb47cc279570d9dc2f
unpack "https://hackage-content.haskell.org/package/$yaml_archive/$yaml_archive.tar.gz" "$yaml_digest" "$stage/snapshot/yaml"
apply_patch "$stage/snapshot/yaml" patches/yaml-typeable.patch yaml "$yaml_archive"

text_archive=text-iso8601-0.1.1.2
text_digest=ddbb13aec70a2fd54c7a25bf85e38a467d0d5599980d21f4925b3c706f8f7398
unpack "https://hackage-content.haskell.org/package/$text_archive/$text_archive.tar.gz" "$text_digest" "$stage/snapshot/text-iso8601"

sqlcipher_rev=6bf2796de625dca678c70e98560010c6ec7ed635
snapshot_repo simplex-chat/sqlcipher-simple "$sqlcipher_rev" sqlcipher-simple "$stage/snapshot/sqlcipher-simple"
apply_patch "$stage/snapshot/sqlcipher-simple" patches/sqlcipher-simple-ghc914.patch sqlcipher-simple "$sqlcipher_rev"
apply_patch "$stage/snapshot" patches/short-bytestring-fields.patch snapshot "$chat_rev,$mq_rev"
apply_patch "$mq" "$mq_short_patch" simplexmq "$mq_rev"

# The Cabal build uses the checked-in amalgamation, not the upstream gitlink.
sqlcipher_rev=4cd53db5ffebb43e2431afddd567bb73bf1b4135
sqlcipher_digest=ce218b9152b15fbaccae04fac2478debf2a0cb3b2dd3416ceb0c5b6443075fe6
unpack "$github/simplex-chat/direct-sqlcipher/tar.gz/$sqlcipher_rev" "$sqlcipher_digest" "$stage/snapshot/direct-sqlcipher"
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-shadow-table-const.patch direct-sqlcipher "$sqlcipher_rev"
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-typeable.patch direct-sqlcipher "$sqlcipher_rev"
apply_patch "$stage/snapshot/direct-sqlcipher" patches/direct-sqlcipher-https.patch direct-sqlcipher "$sqlcipher_rev"

# Select the compile-time compatibility flags that match the detected upstream
# APIs. The file is part of the verified snapshot tree.
flags=
add_flag() {
	if test -n "$flags"; then
		flags="$flags $1"
	else
		flags=$1
	fi
}
if test "$builder_api" = true; then add_flag -optP-DupstreamBuilder; fi
if test "$cached_statements" = true; then add_flag -optP-DupstreamCachedStatements; fi
if test "$message_queue_limit" = true; then add_flag -optP-DupstreamMsgQLimit; fi
test -n "$flags" || flags=-optP-DupstreamLegacy
cat >"$stage/snapshot/upstream.project" <<EOF
-- Generated by scripts/prepare-sources.sh from the selected upstream APIs.
package ianus
  ghc-options: $flags
EOF
grep -Eq '^  ghc-options: (-optP-D[[:alnum:]-]+)( -optP-D[[:alnum:]-]+)*$' "$stage/snapshot/upstream.project" ||
	fail "Generated upstream.project uses an unsupported Cabal option syntax."

# The lock names inputs, including patches in a stable order. Its digest
# names the snapshot directory. Only the final rename switches both Cabal
# paths together. Keep vendor/current fixed throughout a build.
{
	printf '%s\n' \
		patches/simplex-chat-constraint-evidence.patch \
		patches/simplex-chat-command-guards.patch \
		patches/simplex-chat-quiet-group-rejection.patch \
		patches/simplexmq-retry.patch \
		"$ipv6_patch" \
		patches/simplexmq-build-warnings.patch \
		patches/postgresql-simple.patch \
		patches/postgresql-simple-typeable.patch \
		patches/postgresql-simple-array.patch \
		patches/simplexmq-postgres-fields.patch \
		patches/aeson-solo.patch \
		patches/aeson-typeable.patch \
		patches/aeson-tagged-object.patch \
		patches/yaml-typeable.patch \
		patches/sqlcipher-simple-ghc914.patch \
		patches/short-bytestring-fields.patch \
		"$mq_short_patch" \
		patches/direct-sqlcipher-shadow-table-const.patch \
		patches/direct-sqlcipher-typeable.patch \
		patches/direct-sqlcipher-https.patch
} >"$stage/expected"
sort "$stage/expected" >"$stage/expected.sorted"
sort "$stage/applied" >"$stage/series"
diff -u "$stage/expected.sorted" "$stage/series" || fail "Applied patch series differs from the selected series."
{
	printf '%s\n' "$alternate_ipv6_patch" "$alternate_mq_short_patch"
	cat "$stage/expected"
} | sort >"$stage/known"
printf '%s\n' patches/*.patch | sort | diff -u - "$stage/known" ||
	fail "Patch directory contains unreviewed or unapplied patches."
inputs >"$stage/final"
cmp "$stage/inputs" "$stage/final" || fail "Preparation inputs changed during preparation."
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
