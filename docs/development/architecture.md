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

# Daemon architecture

IANUS runs one SimpleX Chat controller and its SimpleXMQ agent in the same
Haskell process. The CLI connects to the running daemon for stateful
operations. Opening another controller against the same identity would
compete for its queues, database locks and network sessions.

## Process boundaries

```mermaid
flowchart LR
    CLI[Local CLI] -->|Unix socket| Control
    subgraph Daemon
        Control --> Dispatch
        Dispatch --> Gateway
        Bot[Public.Bot] -->|Authorized socket pair| Dispatch
        Bot -->|Scoped reply| Gateway
        Gateway -->|Typed commands| Controller[SimpleX Chat]
        Controller -->|Events| Contact
        Contact -->|Bounded queues| Bot
        Controller <--> Agent[SimpleXMQ]
        Gateway --> Registry[Link registry]
    end
    Agent <--> SMP[SMP relays]
    Agent <--> XFTP[XFTP relays]
    Controller --> ChatDB[Chat store]
    Agent --> AgentDB[Agent store]
```

Start in [Daemon.hs](../../src/Ianus/Daemon.hs) for process lifetime,
signal handling and dispatch. [Simplex.hs](../../src/Ianus/Simplex.hs)
owns startup, user selection, hooks, retention and controller teardown.
`Config`, `Network`, `Profile`, `Security` and `CredentialFile` validate the
inputs. [Simplex.Command](../../src/Ianus/Simplex/Command.hs) connects
IANUS to typed Chat commands. Changes to the controller's lock boundaries
require a [patch review](patch-maintenance.md).

## Control protocol and failure handling

[Control](../../src/Ianus/Control.hs) checks Unix peer credentials. The
listener accepts the daemon UID or root and charges the socket budget
before reading the command. The CLI checks the server against the runtime
directory owner. Remote administration uses a one-shot socket pair inside
the process, with its own authorization check before dispatch.

[Protocol](../../src/Ianus/Protocol.hs) encodes one request as
`IANUS/1 <decimal byte length>\n<body>`. The envelope and body together
must fit in 64 KiB. For mutations the client first sends byte 0 and waits
for byte 1. This prevents a client timing out in the listen backlog from
leaving an executable mutation behind. Legacy unframed requests are
restricted to reads. The sender shuts down its write side. A success
reply starts with `+<decimal byte length>\n` and carries at most 8 MiB
of UTF-8. A negative response starts with `-`. Check both the byte count
and EOF even when a truncated payload still decodes.

The server allows 5 seconds to read a request and 110 seconds for the
handler and success encoding. The client allows 120 seconds to read the
response. A mutation timeout unwinds the service. Losing an acknowledgment
after submission leaves the outcome uncertain. Inspect state before retrying.
Keep linked worker exceptions out of logs because they can embed upstream
payloads. `Logging` and `Diagnostic` separate fixed diagnostics from private
details. Preserve cancellation and process termination when handling errors.

## Message processing and concurrency

```mermaid
flowchart TD
    Event[CEvtNewChatItems] --> Parse{Eligible inbound text?}
    Parse -->|No| Drop[Ignore]
    Parse -->|Yes| Type{Conversational mention?}
    Type -->|Yes| Latin[Personality limits and queue]
    Type -->|No| Commands[Command limits and regular or light queue]
    Latin --> Worker[Single public worker]
    Commands --> Worker
    Worker --> Verify{Fresh item and current origin?}
    Verify -->|No| Drop
    Verify -->|Yes| Bot[Public.Bot dispatch]
    Bot --> Guard{Authorized at send time?}
    Guard -->|No| Drop
    Guard -->|Yes| Send[Reply in the original conversation]
```

[Public.Command](../../src/Ianus/Public/Command.hs) accepts new inbound
plain text and excludes edits, forwards, quotes, files, live items and
scoped group chats. A directed command needs native mention metadata and
a matching formatting token for the bot's member ID. A bare prefix works
without a mention. A display name provides no authority.

[Contact](../../src/Ianus/Contact.hs) charges monotonic rate windows and
enqueues via STM. Its worker alternates between regular and light
`TBQueue`s (24 and 8 slots) and takes conversational mentions (4 slots)
when both are empty. Avoid network calls inside STM transactions. Admission
workers coalesce wake-ups with `TMVar`s and reread the stores. Keep database
work bounded when changing [admission](../../src/Ianus/Contact/Admission.hs).

The public worker rejects duplicate or out-of-window IDs using a sliding
range of 256 IDs. Broker timestamps must be less than 60 seconds old,
no later than the current time and within the session and subscription
boundary. Delayed events and clock skew can suppress legitimate requests.
The worker checks the original item and connection again before delivery.
Its 30-second timeout does not establish whether Chat accepted a send.

[Public.Bot](../../src/Ianus/Public/Bot.hs) dispatches commands.
`Public.Catalog` supplies command help and `Public.Language` maps display
text to US English, Spanish, Russian and Simplified Chinese. Keep command
tokens and wire values stable across locales. `Public.Session` holds
in-memory peer preferences, grants and confirmations. The configured
language supplies the fallback. [Personality](../user-guide/personality.md) uses
independent limits and keeps the original Latin in all locales.

## Authorization

```mermaid
flowchart TD
    Origin{Request origin} -->|Local| Local[Socket credentials and command policy]
    Origin -->|Direct| Direct[Current admitted contact and connection]
    Origin -->|Group| Group[Active posting member and current group]
    Direct -->|Operator action| Remote[Remote enabled and current grant]
    Direct -->|Personal request| Scope[Own resources or linked membership]
    Group --> Audience[Bot authority and audience restrictions]
    Remote --> Confirm[Confirm sensitive actions and recheck target]
    Local --> Check{All applicable checks pass?}
    Scope --> Check
    Audience --> Check
    Confirm --> Check
    Check -->|No| Refuse[Deny]
    Check -->|Yes| Act[Dispatch in authorized scope]
```

A grant binds a direct contact to its connection. Its timestamp must
precede the command. Membership in a group never supplies remote operator
rights. `Group.Authorization` checks the bot's membership, role, scope and
local token. `InvitationRole` classifies ordinary groups and relay channels
and checks requested roles. `Group` also evaluates the audience. A public
address requires direct messaging for the whole audience and a current
published address. A revoked address stays revoked. See the [permission
matrix](../user-guide/chat-commands.md) for individual commands.

## Reusable links

```mermaid
flowchart TD
    Request[Participant link request] --> Policy[Check user, group, roles and relay policy]
    Policy --> State{Local listener state}
    State -->|Verified| Match{Requested role matches?}
    State -->|Missing in ordinary group| Intent{First issuance permitted?}
    State -->|Unknown or revoked| Stop[Withhold link]
    Intent -->|No| Stop
    Intent -->|Yes| Create[Record intent and create under group lock]
    Create --> Read[Read back listener and token]
    Read --> Match
    Match -->|No| Stop
    Match -->|Yes| Record[Record URI in registry]
    Record --> Guard[Recheck same URI and authority under send lock]
    Guard -->|Valid| Send[Send text or QR]
    Guard -->|Changed| Stop
```

[Group](../../src/Ianus/Group.hs) serializes participant operations through
the gateway. The default role is Member in ordinary groups and Observer
in channels. A channel can expose an existing signed subscription link.
Only ordinary groups support local creation. A participant request cannot
change a listener's role. An explicit first Observer creation needs a manager.
A public Member link is withheld when it would confer posting rights on
restricted readers. Recheck the token, role, local user, membership and
connection together. A lost creation result can require explicit
reconciliation. Preserve pending reservations after uncertain sends.

[GroupQueues](../../src/Ianus/GroupQueues.hs) inspects local connections.
A peer can select a different reply relay. The host and proxy enforce
egress isolation. Remote membership changes can arrive late and previously
distributed links can survive outside the service.

## Source transfers

```mermaid
flowchart TD
    Request[Authorized source request] --> Slot[Reserve budget and single pending slot]
    Slot --> Worker[Source worker rechecks peer and scans existing jobs]
    Worker --> Download[Download and repack in private job directory]
    Download --> Guard[Revalidate owner, peer and file policy]
    Guard --> Submit[Submit file through Chat]
    Submit --> MQ[MQ encryption and XFTP upload]
    Submit --> Scan[Reconcile by agent user and path]
    Download -->|Interrupted| Scan
    MQ -->|Later scan| Scan
    Scan -->|Pending or ambiguous| Keep[Preserve input]
    Scan -->|Owned and released or unrecorded| Remove[Remove validated job files]
```

[Public.Source](../../src/Ianus/Public/Source.hs) supervises one worker
with `withAsync` and a single `TMVar` slot. The helper streams a bounded
ZIP into a compressed tar archive. A successful Chat response confirms
submission only. [Source.State](../../src/Ianus/Public/Source/State.hs)
classifies agent rows before cleanup. A canceled send may still be reading
its input. Never remove an active file based on age. See [source archive
operations](../administration/source.md) for cleanup and memory diagnostics.

## Identity persistence

```mermaid
flowchart TD
    Start[Acquire exclusive locks] --> Inspect[Inspect stores, backend and markers]
    Inspect -->|Allowed first use| Create[Create identity and stores]
    Inspect -->|Established| Open[Open matching stores and verify user mapping]
    Inspect -->|Missing or inconsistent| Refuse[Stop and investigate offline]
    Create --> Ready[Bind controller to one identity]
    Open --> Ready
    Ready --> Chat[Chat identities and contacts]
    Ready --> MQ[Agent keys and queues]
    Ready --> Links[Link registry]
    Ready --> Local[Local markers and backend binding]
    Chat --> Backup[One coordinated offline backup]
    MQ --> Backup
    Links --> Backup
    Local --> Backup
```

An empty directory can create a new SQLite identity during `run` unless
`storage.require_existing_identity` is set. PostgreSQL requires explicit
initialization. Verify the expected mount and markers before first use.

`Storage`, `StoreOptions` and `Database` separate filesystem checks and
backend selection. Preserve the SQLite pair with sidecars and registry,
or all three [PostgreSQL schemas](../administration/postgresql.md) with their local binding.
Both layouts need local revocation, establishment and issuance evidence.
A marker can detect some missing state. It cannot authenticate two nonempty
stores from different backups. Fence every other host with the same keys
before [recovery](../administration/recovery.md). Keep persistent state outside the runtime
directory that a supervisor may recreate.

For a controller or schema change, review [dependencies](dependencies.md)
and repeat the [qualification matrix](testing.md). A successful build alone
does not establish interoperability, anonymity or exactly-once delivery.
