#!/bin/ksh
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
daemon="/usr/local/bin/ianus"
daemon_user="_ianus"
daemon_flags="--config /etc/ianus/ianus.toml --runtime-dir /var/run/ianus run"
. /etc/rc.d/rc.subr
rc_bg=YES
rc_reload=NO
rc_pre() {
    install -d -o _ianus -g _ianus -m 0700 /var/run/ianus
}
rc_start() {
    # rc_exec starts a fresh login environment for daemon_user.
    rc_exec "CREDENTIALS_DIRECTORY=/etc/ianus/credentials ${daemon} ${daemon_flags}"
}
rc_cmd "$1"
