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

# Glossary

## Conversations and authority

| Term | Meaning in IANUS |
|---|---|
| Identity | The bot's persistent SimpleX user, keys and associated state. Reusing the display name cannot recover an identity. |
| Direct chat | A private one-to-one conversation between a contact and IANUS. |
| Group | A shared conversation. An unqualified group command applies to the conversation in which it was received. |
| Channel | A broadcast group with Observer subscriptions. Posting and subscription permissions differ. |
| Group owner | The highest group role, with authority over that group. |
| Group administrator | A role that can manage members and links within its group. |
| Member | A participant who can normally post. A Member link grants that role on admission. |
| Observer | A read-only participant. Sharing a Member link with Observers can let them rejoin with greater privileges. |
| Operator | Someone authorized to administer IANUS locally or through an explicit remote grant. Group roles confer no global authority. |

See the [command and permission tables](../user-guide/chat-commands.md).

## Ways to connect

| Term | Purpose |
|---|---|
| Contact address | A reusable route to request a direct connection to IANUS. It remains usable across restarts unless revoked or restricted. |
| Invitation | In a direct `/invite` reply, a single-use way to contact IANUS. A group invitation instead asks an identity to join a group. |
| Group link | A reusable route to join one group under its current admission role. A channel link admits Observers. |
| Link registry | IANUS storage for issued links. Registry entries alone cannot establish current authority to share them. |

A QR code encodes the same resource as its text equivalent. Treat both as
credentials. See [link operations](../administration/operations.md).

## Software and services

| Term | Function |
|---|---|
| Chat controller | The SimpleX Chat library component that handles typed commands, events and chat state inside IANUS. |
| Messaging agent | The SimpleXMQ component responsible for connections, queues and file transfers. |
| Relay | A server that carries traffic. SMP handles message queues and XFTP handles files. |
| Source archive | The `ianus.tar.gz` file prepared from public `main` for `/source`. It may differ from the installed build. |

See [daemon architecture](../development/architecture.md) for the relationships
between these components.
