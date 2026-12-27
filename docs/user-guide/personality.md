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

# Latin replies from Ianus

In a group, select the bot from the SimpleX mention picker at the start
of a new message. Try `@Ianus salve`, using the actual member entry shown
by your client. Ianus can answer with a line like this one.

> *Altera facie te excipio, altera te dimitto.*
>
> — Ianus

The [catalog](../../src/Ianus/Personality.hs) consists of original Latin
compositions inspired by the Roman god of doors, beginnings and transitions.
The lines are fictional, and the signature identifies the speaker in that
role. They stay in Latin in all interface languages. No remote service
generates them.

A command following a native mention takes precedence. For example,
`@Ianus link` requests the current group's invitation. An ordinary message
addressed to another member never qualifies. Typing a lookalike name
without the native mention, quoting a mention, or mentioning several
people cannot trigger a Latin reply. The match uses the bot's membership,
so renaming its profile does not change the authorization check.

SimpleX direct conversations lack the group member mention metadata.
When the operator enables direct replies, an admitted contact can ask
explicitly with `/ianus` or `!ianus`. Ordinary private text stays silent.

See [chat commands](chat-commands.md) for examples of requests that take
priority over a conversational reply.

## Limits and privacy

By default, each member can receive one reply per minute in their group. Group
replies are at least 15 seconds apart, with up to 10 attempts in a rolling
10 minutes. The global window covers up to 30 attempts per minute across
all conversations. Direct replies charge the contact cooldown and the
global window. Limits apply at admission, so a failed delivery can spend
a slot. An exhausted budget produces no warning in chat.

Ianus avoids recent choices in the same conversation. It remembers the
last 15 by default. The operator can [change these limits or turn off
Latin replies](../administration/configuration.md#configure-the-personality)
without disabling commands.

Ianus tracks monotonic times, local conversation and member IDs, and
catalog indices for this feature. It keeps no conversation text in the
personality history. After an hour of inactivity, Ianus forgets the recent
choices for that conversation. A restart resets
these in-memory limits and histories. The same phrase can recur after
expiration or restart. Messages remain subject to the normal SimpleX store
and recipient retention policies.
