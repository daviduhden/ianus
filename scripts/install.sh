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
# Stage or install files only. No account creation, policy load or service actions.
set -eu
backend=sqlite
if test "${1:-}" = --postgresql; then
	backend=postgresql
	shift
fi
test "$#" -eq 1 || {
	echo "usage: scripts/install.sh [--postgresql] PATH-TO-IANUS" >&2; exit 2
}
test -f "$1"
test -x "$1"
script=$(readlink -f -- "$0")
source_dir=$(dirname -- "$(dirname -- "$script")")
umask 022
root=${DESTDIR:-}
mkdir -p "$root/usr/local/bin" "$root/usr/local/share/man/man1" "$root/etc/ianus" \
	"$root/usr/local/lib/systemd/system" "$root/usr/local/lib/sysusers.d"
# Prepare the executable on the destination filesystem. A failed copy must
# leave a runnable previous version for the supervisor to restart.
binary=$(mktemp "$root/usr/local/bin/.ianus.XXXXXXXX")
staged=''
cleanup() {
	rm -f -- "$binary"
	if test -n "$staged"; then rm -f -- "$staged"; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
install -m 0755 -- "$1" "$binary"
# Publish a site default by hard link so a concurrent creator wins.
# A symlink to a regular file is an existing choice. A dangling one
# must block the upgrade rather than receive a replacement default.
install_default() {
	site="$root/etc/ianus/$1"
	if test ! -e "$site" && test ! -L "$site"; then
		staged=$(mktemp "$root/etc/ianus/.ianus.XXXXXXXX")
		install -m 0644 -- "$source_dir/config/$1" "$staged"
		if test "$backend" = postgresql && test "$1" = ianus.toml; then
			# Never execute a supplied binary as the installing user.
			sed '/^\[storage\]$/,/^\[limits\]$/s/^encrypted *=.*/backend = "postgresql"\nencrypted = false/' "$source_dir/config/$1" >"$staged"
			grep -qx 'backend = "postgresql"' "$staged"
		fi
		ln -T -- "$staged" "$site" || test -f "$site"
		rm -f -- "$staged"
		staged=''
	fi
	test -f "$site" || {
		echo "Expected a regular file at $site." >&2; exit 1
	}
}
install_default profile.png
install_default ianus.toml

# Replace package-owned files individually, with the executable last.
# A failure can leave newer support files beside the previous binary.
install_asset() {
	staged=$(mktemp "${2%/*}/.ianus.XXXXXXXX")
	install -m 0644 -- "$source_dir/$1" "$staged"
	if test "$backend" = postgresql && test "$1" = contrib/systemd/ianus.service; then
		sed '/^# This mapping assumes/,/^# it with postgres-dsn/d;s|^LoadCredential=db-key:.*|LoadCredential=postgres-dsn:/etc/ianus/postgres-dsn|' "$source_dir/$1" >"$staged"
		grep -qx 'LoadCredential=postgres-dsn:/etc/ianus/postgres-dsn' "$staged"
	fi
	mv -T -- "$staged" "$2"
	staged=''
}
install_asset man/ianus.1 "$root/usr/local/share/man/man1/ianus.1"
install_asset contrib/systemd/ianus.service "$root/usr/local/lib/systemd/system/ianus.service"
install_asset contrib/sysusers.d/ianus.conf "$root/usr/local/lib/sysusers.d/ianus.conf"
mv -T -- "$binary" "$root/usr/local/bin/ianus"
