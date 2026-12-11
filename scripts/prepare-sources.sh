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
test -f patches/simplexmq-server-policy.patch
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
    mkdir -p "$target"
    tar -xzf "$stage/source.tar.gz" --strip-components=1 -C "$target"
}

publish() {
    prepared="$stage/$1"
    destination="vendor/$1"
    # Concurrent invocations and interrupted preparations may leave some
    # packages in place. Reuse an existing byte-identical source tree only.
    if mv -nT -- "$prepared" "$destination" && ! test -d "$prepared"; then
        return
    fi
    if test -L "$destination" || ! test -d "$destination" ||
        ! diff -qr --no-dereference -- "$prepared" "$destination" >/dev/null; then
        echo "Could not publish or verify $destination; inspect it before preparing again." >&2
        exit 1
    fi
}

github=https://codeload.github.com
unpack "$github/simplex-chat/simplex-chat/tar.gz/8a2524bc8fd621ac9ee3912b566a596ecadb1470" f1ba33227d837fb266b35447a31b6748ce927b774a62cbe8dee227f3ba3dfe57 "$stage/simplex-chat"
git apply --directory="$stage/simplex-chat" patches/simplex-chat-client-warnings.patch
git apply --directory="$stage/simplex-chat" patches/simplex-chat-group-command-guard.patch
git apply --directory="$stage/simplex-chat" patches/simplex-chat-quiet-group-rejection.patch
publish simplex-chat

unpack "$github/simplex-chat/simplexmq/tar.gz/58b9ad474a6c49d2a7537d5bc4373567363feafe" 453a5f10d271012c0bb1ed81b4588a2510a774d20a968bad06d0535b32f533a0 "$stage/simplexmq"
unpack "$github/supranational/blst/tar.gz/db3defd0d501cc2bb1cdd59cb955d1a421821441" 960c397b801b891e5ca14890c5f9ece050b6c10d5dd6bdcbe8a658e769ac2c8e "$stage/simplexmq/cbits/blst"
# assembly.S combines these ELF inputs. Let the assembler infer the
# GNU-stack section type, preserving its empty (non-executable) flags.
sed -i 's/^\([.]section[[:space:]][[:space:]]*[.]note[.]GNU-stack,""\),@progbits$/\1/' "$stage"/simplexmq/cbits/blst/build/elf/*-x86_64.s
unpack "$github/simplex-chat/libbbs/tar.gz/5a51a4307e7983d76165e654f34507def5ed409f" dd068067699cddf00fc7a0d707ed180ab667278a5782ed48414e230f52987e46 "$stage/simplexmq/cbits/libbbs"
unpack "$github/bitcoin-core/secp256k1/tar.gz/6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d" 3fe9fd705f4fdf2fe90d6e04b6c1fedd7e8f244a119315886f6468f52c2dfc33 "$stage/simplexmq/cbits/libsecp256k1"
git apply --directory="$stage/simplexmq" patches/simplexmq-server-policy.patch
git apply --directory="$stage/simplexmq" patches/simplexmq-client-dependencies.patch
git apply --directory="$stage/simplexmq" patches/simplexmq-unused-parsers.patch
git apply --directory="$stage/simplexmq" patches/simplexmq-entity-service-role.patch
git apply --directory="$stage/simplexmq" patches/simplexmq-build-warnings.patch
publish simplexmq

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
