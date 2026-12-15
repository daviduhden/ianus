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
# Manual Linux packaging test. Never start a daemon or install on the host.
set -eu
umask 077
fail() {
	printf '%s\n' "$1" >&2; exit 1
}
test "$#" -eq 0 || fail "Usage: sh scripts/check-install.sh"
uid=$(id -u)
test "$uid" -ne 0 || fail "Run as an unprivileged user in a disposable environment."
script=$(readlink -f -- "$0")
repo=$(dirname -- "$(dirname -- "$script")")
lab=$(mktemp -d /tmp/ianus-install.XXXXXXXX)
trap 'rm -rf -- "${lab:?}"' EXIT
trap 'exit 1' HUP INT TERM
cd "$lab"
DESTDIR="$lab/staged files"
export DESTDIR
site="$DESTDIR/etc/ianus"
config="$site/ianus.toml"
avatar="$site/profile.png"
binary="$DESTDIR/usr/local/bin/ianus"
manual="$DESTDIR/usr/local/share/man/man1/ianus.1"
unit="$DESTDIR/usr/local/lib/systemd/system/ianus.service"
account="$DESTDIR/usr/local/lib/sysusers.d/ianus.conf"
install_fixture() { sh "$repo/scripts/install.sh" "$lab/fixture"; }
check_asset() {
	cmp -- "$1" "$2"
	test "$(stat -c %a -- "$2")" = "$3" || fail "Unexpected installed mode for $2"
}
printf 'version one\n' >fixture
chmod 700 fixture
test -x fixture || fail "Use a disposable lab where /tmp permits executable files."
install_fixture
check_asset fixture "$binary" 755
check_asset "$repo/config/ianus.toml" "$config" 644
check_asset "$repo/config/profile.png" "$avatar" 644
check_asset "$repo/man/ianus.1" "$manual" 644
check_asset "$repo/contrib/systemd/ianus.service" "$unit" 644
check_asset "$repo/contrib/sysusers.d/ianus.conf" "$account" 644

printf 'local configuration\n' >local.toml
printf 'local avatar\n' >local.png
printf 'private fixture\n' >sentinel
mkdir -p "$DESTDIR/var/lib/ianus"
cp sentinel "$site/db-key"
cp sentinel "$site/links-key"
cp sentinel "$DESTDIR/var/lib/ianus/sentinel"
cp local.toml "$config"
cp local.png "$avatar"
chmod 600 "$config" "$avatar"
chmod 700 "$site"
# A replacement could preserve bytes and mode. Check device and inode
# as well so an upgrade cannot silently break links to local assets.
before=$(stat -c '%d:%i' "$config" "$avatar")
printf 'version two\n' >fixture
install_fixture
check_asset fixture "$binary" 755
check_asset local.toml "$config" 600
check_asset local.png "$avatar" 600
test "$(stat -c %a "$site")" = 700
test "$(stat -c '%d:%i' "$config" "$avatar")" = "$before"

mv "$config" "$site/local.toml"
ln -s local.toml "$config"
install_fixture
test "$(readlink "$config")" = local.toml
check_asset local.toml "$site/local.toml" 600
mv "$site/local.toml" "$site/saved.toml"
cp fixture previous
printf 'failed upgrade\n' >fixture
if install_fixture; then fail "Accepted a dangling configuration symlink."; fi
test "$(readlink "$config")" = local.toml
check_asset previous "$binary" 755
rm "$config"
mkfifo "$config"
if install_fixture; then fail "Accepted a configuration FIFO."; fi
test -p "$config"
check_asset previous "$binary" 755
rm "$config"
mv "$site/saved.toml" "$config"
install_fixture
check_asset fixture "$binary" 755

# Removal must be repeatable even when only site-owned files remain.
sh "$repo/scripts/uninstall.sh"
sh "$repo/scripts/uninstall.sh"
for path in "$binary" "$manual" "$unit" "$account"; do
	test ! -e "$path" && test ! -L "$path" || fail "Packaged file still present."
done
check_asset local.toml "$config" 600
check_asset local.png "$avatar" 600
check_asset sentinel "$site/db-key" 600
check_asset sentinel "$site/links-key" 600
check_asset sentinel "$DESTDIR/var/lib/ianus/sentinel" 600
printf '%s\n' 'Staged install, upgrade, failure and removal checks passed.'
