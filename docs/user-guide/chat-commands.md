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

# Chat commands and permissions

Start with `!help` in a private conversation or in the main chat of a
managed group. Send one new plain text message. Both `/` and `!` work.
The pinned SimpleX terminal recognizes `/address`, `/help` and `/version`
as local actions in command mode. If a client handles a slash command
locally, IANUS receives no event.
Try `!link`, or select the bot from the group's native mention picker and
send `@IANUS link`. The actual displayed name can differ.

## Command reference

For a walkthrough, see [Getting started](getting-started.md). A **Yes**
means the command is available in that conversation under the stated
conditions. Direct chats require an admitted contact. In groups and
channels you must be allowed to post in the main conversation, IANUS
must be an active administrator or owner and the relevant command must
be enabled. See the [permission matrix](#permission-matrix) below.

| Command | Description | Direct chat | Group | Channel | Required permissions |
|---|---|---|---|---|---|
| `/help`, `/help commands`, `/help link` | Introduction, menu or help on a topic | Yes | Yes | Yes | Public information enabled in shared chats |
| `/info`, `/about`, `/version` | Project information or version | Yes | Yes | Yes | Public information |
| `/privacy`, `/license`, `/permissions` | Data handling, license or access guidance | Yes | Yes | Yes | Public information |
| `/language` | Show the reply language | Yes | Yes | Yes | Public information |
| `/language en`, `/language es`, `/language ru`, `/language zh` | Set your private reply language | Yes | No | No | Your current connection only |
| `/ping`, `/status` | Check responsiveness or availability | Yes | No | No | Admitted contact |
| `/address`, `/address qr` | Get the active permanent contact address | Yes | Yes | Yes | Private DM checks or broadcast rules below |
| `/invite`, `/invite qr`, `/invitation create` | Issue a single-use contact invitation | Yes | No | No | Active address, private DM checks and available capacity |
| `/invite list`, `/invite list --after REF` | Page through your pending invitations | Yes | No | No | Your connection's session references |
| `/invite status REF`, `/invite revoke REF` | Inspect an invitation or request its withdrawal | Yes | No | No | Own reference and confirmation for revocation |
| `/confirm CODE`, `/cancel` | Confirm or abandon a pending action | Yes | No | No | Same connection and pending action for confirmation |
| `/link`, `/link qr`, `/group link` | Get this conversation's reusable link | No | Yes | Yes | Link posting, audience and role checks |
| `/link member`, `/link member qr` | Request the group link for future Members | No | Yes | No | No Observer or unknown reader in the audience |
| `/link observer`, `/link observer qr` | Request a read-only link | No | Yes | Yes | Administrator or owner for initial group issuance |
| `/link 42`, `/link 42 observer qr` | Request a specific ordinary group's link privately | Yes | No | No | Unique linked membership with the requested access |
| `/channel link 71` | Get an existing Observer subscription link | Yes | No | No | Unique linked channel membership |
| `/source`, `/socurce` | Receive the [source archive](../administration/source.md) from public main via XFTP | Yes | Yes | No | Downloads enabled and group file posting permitted |
| `@IANUS salve` | Request a [Latin aphorism](personality.md) | No | Yes | Yes | Native mention and conversational replies enabled |
| `/ianus` | Request a Latin aphorism privately | Yes | No | No | Direct replies enabled, off by default |
| `/admin`, `/admin permissions` | Consult your operator menu or grants | Yes | No | No | Private operator grant for privileged details |

## Choose a resource

Use the local ID from the operator's `ianus group list` for private
participant requests. A guessed ID cannot establish membership. A group
request cannot specify an ID, start a DM or address another group.

A role on a link request specifies the expected admission role. Ordinary
groups default to Member and channels to Observer. SimpleX keeps one
listener per local group. A missing, never-issued ordinary listener may be
created on demand. Only the group's administrator or owner can request an
initial Observer listener. IANUS reuses a matching listener across
restarts. A mismatch, prior revocation or ambiguous issuance requires
operator review. A role change affects **all distributed copies** on future
joins. See [changing admission policy](../administration/operations.md#invitation-roles).

Append `qr` or `--qr` to `/invite`, `/address` or a participant link request.
Chat QR codes use
Unicode blocks and can fall back to the same URI as text. Treat both as
bearer credentials. Revoking the permanent address prevents its export.
Requesting it never recreates it.

## Message format

Use leading native mentions such as `@IANUS /link`, `@IANUS !address`,
`@IANUS help` or `@IANUS source`. A recognized command takes precedence
over conversation. A typed alias alone does not identify a member.
Commands accept extra spaces and mixed-case names. Preserve the case
of language tags, references, codes and arguments. Newlines, control
characters, quotes, forwards, edits, attachments, live messages, scoped
conversations and messages over 4,096 UTF-8 bytes are ineligible.

Send as yourself. Posts on behalf of the channel and messages forwarded
by another member are ineligible. If you cannot post as yourself, use
`!channel link ID` in a linked direct chat.

The menu shows available command forms. A listed command can still be
disabled in your conversation. For example, `/source` appears in the
shared help menu even in channels. The compatibility forms `!source`
and `!socurce` have the same limits. An attempt can use the download
allowance for 30 minutes in your conversation and five minutes across
all chats. A failed transfer can also use this allowance.

Use the reference returned in your own `!invite list` for `REF`.
A page shows up to 32 entries. Follow the next-page instruction when
shown. Use the private prompt's code for `CODE`. Never publish either
value. Revocation applies only to a pending invitation. It cannot
disconnect someone who already used the link.

## Permission matrix

These checks combine with the site's [command switches](../administration/configuration.md#group-command-policy).
A group reply requires an active, unrestricted sender and an active IANUS
administrator or owner in the selected group. Everyone in the conversation
can see the result. A posting role in a channel is called Contributor.
An Observer generally cannot post, even when eligible for a private read.

| Actor | Public information and Latin | Link access | Address and invitations | Administration |
|---|---|---|---|---|
| Active Member or Moderator | In the current managed chat | Matching Member or Observer, subject to audience policy | Group address only under the broadcast rules below | None by role |
| Active administrator or owner | Same | Same, plus initial ordinary Observer issuance | Same group restrictions, even for an owner | No global grant by role |
| Channel Contributor | Where posting is allowed | Existing Observer only | Same group address restrictions | None by role |
| Observer | Cannot post group commands | Observer only, normally requested privately | No exemption from group restrictions | None |
| Relay, reserved Author, unknown role, pending, blocked, removed or departed member | No group reply | No participant export | No group reply | None by role |
| IANUS itself | No automatic self-replies | No self-triggered export | No self-triggered invitation | No chat self-grant |
| Pending contact | None | None | None | None |
| Admitted direct contact | Private help and personal language. Latin by opt-in | Only with a unique active linked membership, within that role | Address, single-use invitations and own session references under private policy | None by default |
| Granted remote operator | Same as contact | Participant checks still apply to exports | Personal access plus explicit grants | Private, connection-bound grants and required confirmations only |
| Local operator | Local CLI | Verified local listener | Explicit operations over the private socket | Grant management, recovery and local diagnostics |

### Additional checks

- **Links.** IANUS must be allowed to post SimpleX links. Member links
  stay out of conversations with Observers or unknown readers. Local tokens,
  listener ownership and advertised relay routes must match. A channel
  requires its existing signed Observer link. Contributor admission cannot
  be guaranteed through this API.
- **Address.** Broadcasting requires permission to post SimpleX links and
  direct messages open even to Observers. A moderator's private exception
  cannot authorize publication to everyone. Private address and invitation
  requests consider all linked shared groups. A restricted group requires
  moderator, administrator or owner status there. See [private checks](../administration/configuration.md#group-conversations).
- **Source.** A group attachment requires an ordinary group with file
  permission for IANUS. Personal invitations never appear in a group.
- **Administration.** Remote access defaults off. See the [grant matrix](../administration/configuration.md#authorize-a-remote-operator)
  for specific permissions and [CLI guide](../reference/cli.md) for local controls.

## If IANUS stays silent

Try a fresh plain text `!help` after the cooldown. The
[first steps](getting-started.md#if-you-get-no-reply) describe the
default limits. Avoid repeating a
mutation after a missing response. Ask the local operator to inspect
`ianus group permissions 42`, `ianus group link-info 42`, `ianus status`
and `ianus health` without posting their output in chat. Check the
group selection, current listener role, source and address settings,
subscription health, request budgets and both devices' clocks. Empty
group descriptions are supported.
