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

# Getting started with Ianus

Ianus is a SimpleX Chat bot that shares invitations and helps people
contact each other. Each installation has its own identity and rules.
Ask the person who runs yours for its contact address or an invitation.
Check the sender before opening a link or scanning a QR code.

## Start a private chat

Open the address in SimpleX Chat, choose the profile you want to use
and send a connection request. If you have a one-time invitation, open
it once and wait for the connection. A pending request cannot run
commands. You may receive a welcome message once connected.

Send one new text message at a time. Try `!help` for a short introduction,
`!help commands` for the menu or `!help invite` for invitation options.
Both `/` and `!` work. Use `!` if your app opens its own menu instead of
sending your message.

Use `!language` to see your current language. Choose US English with
`!language en`, Spanish from Spain with `!language es`, Russian with
`!language ru` or Simplified Chinese with `!language zh`. This changes only
your private replies. You may need to set it again after reconnecting or
after Ianus restarts.

For example, in a new private chat using the default language, you can
check the connection and the reply language without sharing a link.

| You send | Ianus replies |
|---|---|
| `!ping` | Pong |
| `!language` | English (US) |

## Choose a link

- **Connect someone to Ianus once.** Send `!invite` privately. Share the
  resulting link only with the intended person. Use `!invite list` to
  check pending invitations. To withdraw one, copy its reference into
  `!invite revoke REF` and follow the confirmation prompt in the same chat.
- **Share a reusable contact address.** Ask for `!address` privately.
  In a group, this request can publish the address to every reader if
  the group's rules allow it.
- **Invite someone to your group.** In its main chat, send `!link`.
  Everyone there can see the reply. A Member link allows posting.
  An Observer link allows reading. Asking for `!link observer` cannot
  change an existing Member link.
- **Share a channel.** If you can post under your own membership, try `!link` in the channel.
  Subscribers with a linked private chat can ask Ianus privately with
  `!channel link 71`. Replace `71` with the channel ID supplied by the
  operator. It has to match your membership.

For a QR code, add `qr` at the end, as in `!address qr`, `!invite qr`
or `!link member qr`. Ianus may return the same link as text if the code
would be too large. A screenshot can grant access just like the link.
Check who will receive it before sharing.

## Mention Ianus in a group

Select the bot in SimpleX's mention picker at the start of your message.
For example, send `@Ianus help` or `@Ianus !link`, using the actual name
shown in your group. A conversational greeting like `@Ianus salve` can
receive an [original Latin reply](personality.md). Typing the name alone
does not create a native mention.

## If you get no reply

Send a fresh plain text command in the main conversation. Avoid replies
to other messages, forwards, edits and attachments. A group must allow
the command and Ianus must still be its administrator or owner. Observers
can read but cannot post.

The default limits allow two commands per member per minute in a group
and three per minute for the entire conversation. All conversations
share a limit of 30 per minute. Wait before trying again. If you asked
for a new invitation, check your list before requesting another one.

## What Ianus remembers

Ianus keeps its identity, contacts, memberships and issued links across
restarts. The SimpleX stores can hold messages until cleanup. Personal
language choices, invitation references and recent Latin selections are
temporary. Losing a reference does not revoke a link. Recipients can
keep copies of messages and QR codes. Avoid sending passwords or
confidential information. Use `!privacy` for a short explanation.

See [chat commands and permissions](chat-commands.md) for all supported
participant commands, limits and access rules.
