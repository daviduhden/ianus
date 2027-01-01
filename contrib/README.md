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

# Deploying IANUS with clearnet and onion relays

The [dual-via-Tor configuration](config/dual-via-tor.toml) targets an
encrypted SQLite deployment. Use the firewall and systemd policies below
to confine the gateway's outbound TCP connections to its Tor listener. Replace the SMP and XFTP fingerprints and hostnames before
using it. The SMP entry pairs the clearnet and onion names of one relay in a
single URI. Both aliases must reach the same queue on the same effective port.
XFTP uses its own fingerprint and may have a different set of aliases.

| Intended deployment | Aliases in the SMP URI | network.invitation_hosts | proxy.enabled |
|---|---|---|---|
| Clearnet relay reached directly | Clearnet hostname or IP | `clearnet` | `false` |
| Clearnet relay reached through Tor | Clearnet hostname or IP | `clearnet` | `true` |
| Onion-only relay | Onion v3 hostname | `onion` | `true` |
| One invitation reachable from either network | Both aliases, separated by a comma | `dual` | `true` for Tor egress, or `false` for direct clearnet egress |

Configure one SMP relay in either mode. Its aliases may share a URI or span entries. The `auto` policy accepts
any supported combination of aliases for that relay. Enable the proxy if
the SMP or an XFTP server is onion-only. The recipient's client chooses
how to reach the queue advertised in the invitation.

## Linux service and firewall

The [unit](systemd/ianus.service) uses the dedicated account defined by
[sysusers](sysusers.d/ianus.conf). For Tor-only gateway egress, load the
[nftables rules](nftables/ianus-tor.nft) at boot and use the optional
[systemd drop-in](systemd/tor-only.conf) with the matching SOCKS listener
on 127.0.0.1:9050. The drop-in alone permits all ports on that address.
Create the service account before loading the rules. Check the effective
UID after account changes and adjust every layer together if the listener
moves. Inspect `sudo nft list table inet ianus_tor` and confirm both the
loopback exception and the final reject rule. Protect against other local
DNS or network brokers as described in the [security model](../SECURITY.md).
Keep this egress restriction for dual invitations as well.
Relays do not initiate an inbound connection to IANUS. Use the
[installation guide](../INSTALL.md) for credential provisioning, AppArmor
and OpenBSD service paths.

## Export a group invitation

The dual example enables automatic joins. Set `group.auto_accept = false`
for manual review. Install the supplied profile image or set `profile.image`
to an empty string. Choose an eligible group from `ianus group list` and
replace 42 with its local ID. From a private operator-owned directory run

```sh
(umask 077; set -C; sudo -u ianus ianus group link 42 --qr > group.pbm)
```

Check the exit status before distributing the file. A failed redirection
or export can leave an empty or incomplete file. Re-exporting the stored
group link preserves the URI.

## Export a one-time invitation in direct mode

For this example, provision a dedicated identity with `group.enabled = false`.
The default group configuration declines CLI creation of direct invitations.
Changing this switch cannot remove memberships from an existing account.

Run the following from a private operator-owned directory on a configured
instance. The shell opens the output file, so set its permissions before
invoking the CLI. Noclobber prevents replacing an existing regular file.

```sh
(umask 077; set -C; sudo -u ianus ianus invitation create --qr > invitation.pbm)
```

Each successful call creates a new invitation. Share the QR privately. If export fails,
inspect `ianus invitation list` before retrying and revoke an unused
reservation with `ianus invitation revoke ID --yes`. The [administration
guide](../docs/administration/operations.md) describes the permanent address and
individual invitation lifecycle.
