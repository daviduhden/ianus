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
# Stop the service first. Configuration and avatar files belong to the site
# after installation, even when they still match the packaged defaults.
set -eu
root=${DESTDIR:-}
rm -f "$root/usr/local/bin/ianus" "$root/usr/local/share/man/man1/ianus.1" \
	"$root/usr/local/lib/systemd/system/ianus.service" "$root/usr/local/lib/sysusers.d/ianus.conf"
