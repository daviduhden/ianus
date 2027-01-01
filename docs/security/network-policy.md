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

# Network policy and external services

The configured SMP relay determines which queues IANUS can advertise.
It does not define a firewall. Check the [service configuration](../administration/configuration.md)
and [deployment examples](../../contrib/README.md) together.

## Server and proxy boundaries

The SimpleX Chat controller accepts separate lists of SMP and XFTP
servers. Both must be nonempty. The SimpleXMQ messaging agent also processes server
addresses supplied by peers and restored from its stores. Choosing one's own
servers for queue creation alone is insufficient to restrict outbound traffic.
IANUS checks its own invitation listeners and issued links against the configured
SMP identity. A peer can choose a different server for a reply queue or for
an invitation it sends to IANUS. The peer's relay can see connections from
IANUS. Operators should independently restrict access to internal networks
and metadata endpoints, including through DNS resolution and SOCKS.
Direct operation permits DNS and
discloses the host IP to a relay. With SOCKS enabled, the configured listener
is numeric, SOCKS applies to all transport hosts, and the SOCKS branch supplies
hostnames to the proxy. The configured connection path contains no direct retry
after a SOCKS failure. SMP relay forwarding and its direct fallback are
disabled. Tor requires a separately administered SOCKS listener. A SOCKS proxy
can observe destinations and traffic timing. SOCKS alone does not provide
anonymity. A relay DNS name can resolve to a different IP, which
receives a connection attempt before the TLS pin can be checked.

Exporting a restored permanent address checks each queue
against the configured SMP relays. If a former relay is no longer authorized,
IANUS suspends admissions through that address. The stored link can be
re-enabled by restoring the appropriate policy and restarting, or explicitly
revoked and replaced. Copies of links previously shared with peers remain
outside the gateway's control.

## Tor isolation on Linux

For Tor-only Linux operation, review [the nftables example](../../contrib/nftables/ianus-tor.nft). Configure
the numeric listener first and load the rule before starting the service,
including at boot. The example permits the ianus UID only a TCP connection to
`127.0.0.1:9050` on `lo`. It rejects all other IP output, including IPv6 and ordinary DNS. It does not configure Tor or its exit policy. Sites running a
transparent proxy, a shared UID, container networking or a local DNS resolver
reachable over AF_UNIX need a separate review. The installer does not change
host firewall policy. The optional [systemd drop-in](../../contrib/systemd/tor-only.conf) orders startup
after nftables.service and binds IANUS to its lifetime. On systems with
cgroup BPF support it also restricts IP traffic to 127.0.0.1. The nftables
rule still supplies the TCP port check. Verify the rule is actually loaded
and the target supports cgroup IP filtering. An active firewall service
alone does not prove which rules are installed. Onion services avoid exit relay exposure. A destination,
host owner or network observer may still correlate users through content,
arrival time, profile reuse and other behavior.

The Tor systemd drop-in also masks the usual systemd-resolved, nscd and SSSD
Unix endpoints so those brokers cannot bypass UID-based IP filtering on a
standard Debian deployment. Inventory additional site-specific broker sockets.
The nftables allow and reject counters can be inspected separately during validation.

## Public source downloads

A permitted `/source` request can cause an outbound HTTPS connection to
`codeload.github.com`. GitHub can observe timing and the direct or proxy
exit address. The download uses a fixed public repository and branch.
With SOCKS enabled curl resolves the host through the proxy, uses fresh
isolation credentials when configured and does not retry directly.
The helper inherits a fixed executable search path without service
credentials or proxy environment overrides. Disable this endpoint with
`bot.source_enabled = false` if the site's network policy forbids it.

The helper rejects redirects, unexpected archive entries and oversized inputs.
A request can still consume disk and memory before it fails. See the
[download limits and recovery procedure](../administration/source.md).
The moving branch has no build attestation.

IANUS never accepts a chat-supplied URL, filename or archive option.
A separate download budget applies after public admission. The worker revalidates the
request and the current conversation under the guarded send path.
An uncertain send is never retried automatically. Reconciliation checks
the active user's exact source path in the messaging agent store before reclaiming
a marked job. Keep pending jobs across restart. Unknown ownership, unsafe
permissions and uncertain agent state require offline review. The private
cleanup command shares the worker's exclusion gate. Incoming
files remain outside the command protocol.

## Verify the deployment

Use disposable identities and private relays. Observe DNS, IPv4, IPv6 and
Unix socket traffic during startup, reconnects and proxy failure. Check
the firewall counters and test a stopped proxy before trusting a Tor-only
deployment. Repeat after changing the proxy, resolver or service account.
See the [validation plan](../development/testing.md).
