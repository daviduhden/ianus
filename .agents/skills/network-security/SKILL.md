---
name: network-security
description: Review defensive controls when changing SMP, XFTP, Tor, source downloads, temporary files or service confinement.
---

<!--
Copyright (c) 2026, David Uhden Collado <david@uhden.dev>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License
as published by the Free Software Foundation, version 3.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
See the GNU Affero General Public License for more details.

You should have received a copy of the
GNU Affero General Public License along with this program.
If not, see <https://www.gnu.org/licenses/>.
-->

# Network security

Start with `src/Ianus/Network.hs`, `Public/Source.hs`, `scripts/source-archive.py`, `contrib`.
Trace outbound destinations through proxy selection and service policy. Follow owned files through every transfer state.

## Review procedure and regression risks

Trace getProtocolClient, getXFTPClient and getSMPProxyClient to their socket or
forwarding call. Check the actual host, port, protocol and CA before lookup.
Inspect the hs-socks fork with a numeric listener and a named destination.
Review alternate agents, notifications, directory lookup, badge services and
link previews when updating either dependency. Trace startBadgeWork to its
controller setting (currently storeServiceAddress). Check that networkConfig
clears a supplied address in both direct and proxied configurations even
when the upstream default is already Nothing. Keep the upstream short-link
index stable. Peer rendering and local authorization are different operations.

Compare split SMP and XFTP configuration entries with the native multi-host
URI in tests. Preserve host order and verify authentication, port and pin
before passing the combined host list to the controller.

Check peer-selected reply routes separately from Ianus-issued invitation listeners.
Test a foreign peer relay for transport and reject the same relay in an issued link.

## File ownership and transfer state

For `/source` review both the embedded helper and the agent's send
lifecycle. Confirm `snd_files.path`, `user_id`, `failed`, `deleted`
and the status encoding in both upstream schemas. A successful
APISendMessages result can precede encryption. Keep the unique input
until the agent releases it, including across restart. Keep GitHub out
of relay fixtures. Review SOCKS remote DNS, inherited environment, streaming ZIP limits,
PAX exclusions and the per-conversation budget on every transport change.

## Service confinement

Review both lock lifetimes, file descriptors, Unix socket permissions, queue
bounds, signal cleanup and the revocation marker ordering. Compare systemd paths
with AppArmor and nftables. A change to the proxy listener requires an equivalent
firewall change. Operations under an untrusted or shared service UID are outside
the security model.

The Linux Ianus runtime enumerates NUMA nodes during startup. Keep the
AppArmor read rule scoped to the exact `/sys/devices/system/node/`
directory so enumeration does not grant access to descendant paths.

Use .sh for POSIX shell scripts and .ksh for Korn shell scripts. When renaming one,
check Cabal source lists, workflow commands and installation examples. Install
the OpenBSD service script as /etc/rc.d/ianus so rcctl uses the service name.

Keep OpenBSD rc.d checks scoped to ksh. On Linux, ShellCheck cannot
inspect the target's rc.subr. Annotate its external configuration
variables at their assignments so unused local variables still surface.

## Acceptance

Cover stopped proxy, failed and interrupted transfers, unknown ownership and restart. Never remove live inputs or modify system swap.

Consult the [technical guide](../../../docs/security/network-policy.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
