-- Copyright (c) 2026, David Uhden Collado <david@uhden.dev>
--
-- This program is free software: you can redistribute it and/or modify
-- it under the terms of the GNU Affero General Public License
-- as published by the Free Software Foundation, version 3.
--
-- This program is distributed in the hope that it will be useful,
-- but WITHOUT ANY WARRANTY; without even the implied warranty of
-- MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
-- See the GNU Affero General Public License for more details.
--
-- You should have received a copy of the
-- GNU Affero General Public License along with this program.
-- If not, see <https://www.gnu.org/licenses/>.
{-# LANGUAGE OverloadedStrings #-}

module PublicCommandSpec (publicCommandTests) where

import Control.Concurrent.MVar (newMVar, tryReadMVar, withMVar)
import Control.Concurrent.STM (atomically, newTBQueueIO, newTVarIO, tryReadTBQueue)
import Control.Exception (IOException, try)
import Control.Monad (unless)
import Data.Either (isLeft)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Time.Clock (addUTCTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Ianus.Contact (DeliveryOutcome (..), admissionAttempt, trackDelivery)
import Ianus.InvitationRole
import Ianus.Public.Command (DirectChannelRequest (..), GroupRequest (..), PublicOperation (..), WorkClass (..), connectionBoundary, directChannelRequest, directCommand, emptySubscriptionGate, expiredByOtherSubscription, freshPublicTimestamp, groupAddressAllowed, groupRequest, matchesPublicCommand, nativeRequest, privateLinkAllowed, quoteDirectCommand, subscriptionAvailable, updateSubscriptions, workClasses)
import Ianus.RateLimit (QueueResult (..), emptyWindow, tryEnqueuePublic)
import Simplex.Chat.Controller (ChatCommand (APICreateGroupLink, APIDeleteChat, APIDeleteGroupLink, APIGroupLinkMemberRole, APISendMessages, ShowActiveUser), ChatDeleteMode (CDMEntity, CDMFull), ComposedMessage (ComposedMessage), SendRef (SRDirect, SRGroup), defaultChatHooks, dropRejectedGroupRequests)
import Simplex.Chat.Library.Commands (guardedChatRef)
import Simplex.Chat.Markdown (parseMarkdownList)
import Simplex.Chat.Messages (CIMention (CIMention), ChatRef (ChatRef), ChatType (CTDirect, CTGroup, CTLocal), GroupChatScope (GCSMemberSupport))
import Simplex.Chat.Protocol (LinkNotice (LinkNotice), MsgContent (MCText), MsgPriority (MPNormal))
import Simplex.Chat.Types (GroupType (..), MemberId (MemberId))
import Simplex.Chat.Types.Preferences (DirectMessagesGroupPreference (DirectMessagesGroupPreference), FullGroupPreferences (directMessages), GroupFeatureEnabled (FEOff, FEOn), defaultGroupPrefs)
import Simplex.Chat.Types.Shared (GroupMemberRole (GRAdmin, GRAuthor, GRMember, GRModerator, GRObserver, GROwner, GRRelay, GRUnknown))
import Simplex.Messaging.Agent.Protocol (SubscriptionStatus (SSActive, SSPending))

publicCommandTests :: IO ()
publicCommandTests = do
    let check label value = unless value $ fail label
        group = matchesPublicCommand CTGroup
        direct = matchesPublicCommand CTDirect
        destination = ChatRef CTGroup 7 Nothing
        body = ComposedMessage Nothing Nothing (MCText "/link") mempty MPNormal :| []
        send target = APISendMessages target False Nothing False body
    check "quiet rejection requires explicit opt-in" $ not (dropRejectedGroupRequests defaultChatHooks)
    check "guard distinguishes identical group and contact IDs" $
        guardedChatRef (send (SRDirect 7)) == Just (ChatRef CTDirect 7 Nothing)
            && guardedChatRef (send (SRGroup 7 Nothing False)) == Just destination
    check "guard accepts ordinary link operations and a silent decline" $
        all
            ((== Just destination) . guardedChatRef)
            [ APICreateGroupLink 7 GRObserver
            , APIGroupLinkMemberRole 7 GRMember
            , APIDeleteGroupLink 7
            , APIDeleteChat destination (CDMFull False) Nothing
            ]
    check "guard refuses other scopes, roles, message modes and commands" $
        all
            ((== Nothing) . guardedChatRef)
            [ send (SRGroup 7 (Just (GCSMemberSupport Nothing)) False)
            , send (SRGroup 7 Nothing True)
            , APISendMessages (SRDirect 7) True Nothing False body
            , APISendMessages (SRDirect 7) False (Just 1) False body
            , APISendMessages (SRDirect 7) False Nothing True body
            , APICreateGroupLink 7 GRAdmin
            , APIGroupLinkMemberRole 7 GRRelay
            , APIDeleteChat destination (CDMFull True) Nothing
            , APIDeleteChat destination (CDMFull False) (Just (LinkNotice Nothing))
            , APIDeleteChat destination (CDMEntity False) Nothing
            , APIDeleteChat (ChatRef CTDirect 7 Nothing) (CDMFull False) Nothing
            , APIDeleteChat (ChatRef CTGroup 7 (Just (GCSMemberSupport Nothing))) (CDMFull False) Nothing
            , ShowActiveUser
            ]
    check "only native relay channels have channel semantics" $
        classifyChat False Nothing == Just OrdinaryGroup
            && classifyChat False (Just GTGroup) == Just OrdinaryGroup
            && classifyChat True (Just GTChannel) == Just Channel
            && classifyChat False (Just GTChannel) == Nothing
            && classifyChat True Nothing == Nothing
            && classifyChat True (Just (GTUnknown "future")) == Nothing
    check "group defaults and explicit roles" $
        joinRole OrdinaryGroup Nothing == Right GRMember
            && joinRole OrdinaryGroup (Just MemberRole) == Right GRMember
            && joinRole OrdinaryGroup (Just ObserverRole) == Right GRObserver
            && joinRole OrdinaryGroup (Just ContributorRole) == Left GroupRoles
    check "channel defaults and relay limitation" $
        joinRole Channel Nothing == Right GRObserver
            && joinRole Channel (Just ObserverRole) == Right GRObserver
            && joinRole Channel (Just MemberRole) == Left ChannelRoles
            && matchesRole Channel (Just ContributorRole) GRMember == Left NoContributorLink
            && matchesRole Channel Nothing GRMember == Left DifferentRole
    check "matching a stored role is mandatory" $
        matchesRole OrdinaryGroup Nothing GRObserver == Left DifferentRole
            && matchesRole OrdinaryGroup (Just ObserverRole) GRObserver == Right ()
            && matchesRole OrdinaryGroup Nothing GRAdmin == Left DifferentRole
    check "unknown, reserved and read-only roles cannot originate a group action" $
        all postingAllowed [GRMember, GRModerator, GRAdmin, GROwner]
            && all (not . postingAllowed) [GRObserver, GRAuthor, GRRelay, GRUnknown "future"]
    check "participant and manager privileges are distinct" $
        requesterAllowedFor OrdinaryGroup GRMember MemberRole
            && requesterAllowedFor Channel GRObserver ObserverRole
            && not (requesterAllowedFor OrdinaryGroup GRObserver MemberRole)
            && all (\actor -> not (requesterAllowedFor Channel actor ContributorRole || managerAllowed actor)) [GRObserver, GRMember, GRModerator, GRRelay, GRUnknown "future"]
            && all (\actor -> requesterAllowedFor Channel actor ContributorRole && managerAllowed actor) [GRAdmin, GROwner]
            && not (requesterAllowedFor OrdinaryGroup GROwner ContributorRole)
    check "unknown and privileged roles cannot be parsed" $
        all ((== Nothing) . parseRole) ["owner", "admin", "moderator", "author", "relay", "future", "Member"]
    check "explicit group forms keep their scope" $
        all group ["/link member", "/link observer --qr", "!group link observer", "!link contributor"]
            && all (not . group) ["/link 1 member", "/link  observer extra", "/link member observer", "/link admin", "/link owner", "/link unexpected"]
    check "private requests select a single canonical local ID" $
        directChannelRequest "/channel link 7" == Just (DirectChannelLink 7 Nothing False)
            && directChannelRequest "!channel link 7 contributor --qr" == Just (DirectChannelLink 7 (Just ContributorRole) True)
            && directChannelRequest "/link 7 member" == Just (DirectGroupLink 7 (Just MemberRole) False)
            && all (not . direct) ["/channel link 0", "/channel link 07", "/channel link 9223372036854775808", "/channel link 4 member observer"]
    check "private commands never enter the group queue" $
        all
            (\cmd -> direct cmd && not (group cmd))
            ["!help admin", "!ping", "!status", "!address revoke", "!invite --qr", "!group commands", "!group info", "!group status", "!group revoke-link", "!group reconcile", "!cancel", "!confirm CODE"]
    let policy enabled role = defaultGroupPrefs{directMessages = DirectMessagesGroupPreference enabled role}
        closed = policy FEOff Nothing
        moderated = policy FEOn (Just GRModerator)
    check "restricted groups protect private links" $
        all
            ( \prefs ->
                all (\role -> not $ privateLinkAllowed role prefs) [GRObserver, GRMember]
                    && all (\role -> privateLinkAllowed role prefs) [GRModerator, GRAdmin, GROwner]
            )
            [closed, moderated]
    check "open groups respect the sender's own role" $
        privateLinkAllowed GRMember (policy FEOn Nothing) && not (privateLinkAllowed GRObserver (policy FEOn (Just GRMember)))
    check "source archive is scoped to direct and group conversations" $
        all (\cmd -> direct cmd && group cmd && not (matchesPublicCommand CTLocal cmd)) ["/source", "!source", "/Source", "/socurce", "!socurce"]
    check "source never accepts arguments" $
        all (\cmd -> not (direct cmd || group cmd)) ["/source main", "!source /tmp", "/source\n", "/Source URL", "!source --help"]
    check "Directory aliases stay private" $
        all (\cmd -> direct cmd && not (group cmd)) ["/help invite", "/invite", "/invite list", "/invite revoke", "/invite status", "/language ru", "/address regenerate", "/admin permissions", "/confirm 123"]
    check "slash syntax is exact" $ all (not . direct) ["//help", "/Help\t", "/info extra", "/invite \r", "/invite\n", " /help\n", "/invite /invite"]
    check "only the command prefix changes" $
        directCommand "/message send 7 /help !info" == "!message send 7 /help !info" && directCommand "/info" == "!about"
    check "quote only fixed commands" $
        all quoteDirectCommand ["/ping", "!status", "/language es", "!contacts list"]
            && all (not . quoteDirectCommand) ["/message send 2 text", "!confirm SECRET", "/profile set-name name", "/help", "/invite", "/address", "/invite status REF", "/contacts list text"]
    check "language settings are private" $
        all (\cmd -> direct cmd && not (group cmd)) ["!language  es", "!language en", "!language en-US", "!language es", "!language es-ES", "!language ru", "!language ru-RU", "!language zh", "!language zh-CN", "!language zh-Hans"]
    check "language selection requires an exact supported tag" $
        all (not . direct) ["!language fr", "!language zh-Hant", "!language RU", "!language es extra", "!language zh extra"]
    check "no group admin IDs" $ all (not . group) ["!contacts list", "!group link 42", "!message recent 42", "!admin", "!address revoke"]
    check "oversized commands rejected" $ not $ direct ("!message send 1 " <> T.replicate 2048 "界")
    check "group public command and legacy spelling" $ all group ["/link", "!link", "!group link", "/link --qr", "!link --qr", "!group link --qr"]
    check "direct link requests require an explicit ID" $ direct "!invite" && all (not . direct) ["/link", "!link"]
    check "group cannot mint individual invitations" $ not (group "!invite")
    check "command matching requires an entire single line" $
        all (not . group) [" /link extra", "/link \r", "/link\n", "/LINK\x2028", "/link 2", "/link!", "text /link", "／link"]
            && all (not . direct) ["!Invite\r", "!invite other", "!invite\n"]
    check "normalize single-line actions without changing operator arguments" $
        all direct ["!Invite", "/invite ", " /help", "/Help", "/address qr", "/version", "/permissions"]
            && all group [" /link", "/link ", "/LINK", "/link  observer", "/link member qr", "/link observer qr", "/link qr"]
            && directCommand "!address qr" == "!address --qr"
            && groupRequest "/link  observer qr" == Just (GroupLinkRequest (Just ObserverRole) True)
    check "shared information and address syntax" $
        all (\cmd -> direct cmd && group cmd) ["/help", "/help commands", "!help address", "/info", "!info", "!privacy", "/about", "/license", "!version", "/language", "/permissions", "/address", "!address", "!address qr", "/address --qr"]
    check "group address requires unrestricted DMs even for a manager" $
        groupAddressAllowed (policy FEOn Nothing) && not (any groupAddressAllowed [closed, moderated, policy FEOn (Just GRMember)])
    check "QR requests spend both work budgets regardless of spelling" $
        workClasses (DirectCommand 1 "/invite qr") == [InviteWork, QRWork]
            && workClasses (DirectCommand 1 "!address --qr") == [LinkWork, QRWork]
            && workClasses (GroupCommand 1 2 "@Porta link qr" (GroupLinkRequest Nothing True)) == [LinkWork, QRWork]
            && workClasses (DirectCommand 1 "/profile show") == [OperatorWork]
    let local = MemberId "bot"
        target = Map.singleton "Porta" (CIMention local Nothing)
        native refs text = nativeRequest local refs (Just $ parseMarkdownList text) text
    check "only the protocol member ID grants a directed response" $
        native target "@Porta salve" == Just GroupAphorism
            && native target "@Porta, /link" == groupRequest "/link"
            && native (Map.singleton "Porta Roma" (CIMention local Nothing)) "@'Porta Roma': /link" == groupRequest "/link"
            && native target "@'Porta Roma': /link" == Nothing
            && all (\suffix -> native target ("@Porta " <> suffix) == groupRequest ("/" <> suffix)) ["link", "address", "source", "socurce", "help"]
            && all (\suffix -> native target ("@Porta " <> suffix) == groupRequest suffix) ["/link", "!link", "/address", "!address", "/source"]
            && native target "@Porta !unknown" == Just (GroupInformation "unknown")
            && native target "@Porta link owner" == Just (GroupInformation "unknown")
            && native Map.empty "@Porta link" == Nothing
            && native (Map.singleton "Porta" (CIMention (MemberId "other") Nothing)) "@Porta link" == Nothing
            && all ((== Nothing) . native target) ["> @Porta link", "@Porta @Porta link", "@Porta /link\n/help", "`@Porta link`"]
    check "private notes cannot request either capability" $
        all (not . matchesPublicCommand CTLocal) ["/link", "!link", "!invite"]
    let start = posixSecondsToUTCTime 100
        at seconds = addUTCTime seconds start
        fresh = freshPublicTimestamp start
    check "offline delivery before startup is ignored even inside the age budget" $ not (fresh (at 5) (at (-1)))
    check "unambiguously live message survives queueing" $ fresh (at 62) (at 3)
    check "stale and future messages cannot trigger a command" $ not (fresh (at 63) (at 3)) && not (fresh (at 5) (at 6))
    check "reconnection invalidates a request still queued for dispatch" $ not (freshPublicTimestamp (at 7) (at 8) (at 6))
    let boundaries = Map.singleton (1 :: Int) (at 7)
    check "an unrelated subscription cannot expire this connection" $
        connectionBoundary 2 start boundaries == start && connectionBoundary 1 start boundaries == at 7
    let down = updateSubscriptions False SSPending [1, 2 :: Int] emptySubscriptionGate
        overlapping = updateSubscriptions True SSPending [1] down
        partial = updateSubscriptions False SSActive [1] overlapping
        recovered = updateSubscriptions True SSActive [1] partial
        flooded = updateSubscriptions False SSPending [1 .. 16385 :: Int] emptySubscriptionGate
    check "a reconnecting source cannot execute the SUB response before UP" $
        not (subscriptionAvailable 1 down) && subscriptionAvailable 3 down
    check "UP releases only the exact affected connection and relay" $
        not (subscriptionAvailable 1 partial) && subscriptionAvailable 1 recovered && not (subscriptionAvailable 2 recovered)
    check "subscription tracking overflow cannot forget a disconnection" $
        not (subscriptionAvailable 20000 flooded) && not (subscriptionAvailable 1 $ updateSubscriptions False SSActive [1] flooded)
    -- Availability is per connection, while the freshness boundary is
    -- global. A request can pass the former and fail the latter.
    let other = updateSubscriptions False SSPending [2 :: Int] emptySubscriptionGate
        latest = Just (Set.singleton (2 :: Int))
        observed source = expiredByOtherSubscription source latest (at 7) (at 8)
    check "B reconnecting still expires A's queued command at the global boundary" $
        subscriptionAvailable 1 other
            && fresh (at 6) (at 5)
            && not (freshPublicTimestamp (at 7) (at 8) (at 5))
            && observed 1 (at 5)
    check "exclude the source's own event, age expiry and fresh items from the cross-connection count" $
        not (observed 2 (at 5))
            && not (observed 1 (at (-52)))
            && not (observed 1 (at 7))
            && not (expiredByOtherSubscription (1 :: Int) Nothing (at 7) (at 8) (at 5))

    queue <- newTBQueueIO 1
    window <- newTVarIO emptyWindow
    let enqueue key = atomically $ tryEnqueuePublic 2 1 0 key window queue key
    decisions <- mapM enqueue [1, 1, 2, 3 :: Int]
    original <- atomically $ tryReadTBQueue queue
    check "queue saturation spends the global budget and never replaces an accepted item" $
        decisions == [Queued, RateLimited, QueueFull, RateLimited] && original == Just 1

    -- Inject failures on opposite sides of the submission boundary. Only
    -- a preparation failure proves that the send was never attempted.
    let delivery prepare submit = do
            outcomes <- newIORef []
            calls <- newIORef (0 :: Int)
            let record () outcome = modifyIORef' outcomes (outcome :)
                attempt () = modifyIORef' calls (+ 1) >> submit
            result <- try (trackDelivery (pure ()) record (const prepare) attempt) :: IO (Either IOException ())
            (,,) (isLeft result) <$> readIORef calls <*> readIORef outcomes
    check "failed revalidation leaves an unsent reservation" . (== (True, 0, [Unsent]))
        =<< delivery (fail "expired") (pure ())
    check "lost acknowledgement has one uncertain submission and no retry" . (== (True, 1, [Uncertain]))
        =<< delivery (pure ()) (fail "lost acknowledgement")
    check "confirmed local submission is recorded once" . (== (False, 1, [Submitted]))
        =<< delivery (pure ()) (pure ())

    -- A zero budget deterministically takes the timeout branch without
    -- sleeping or starting another admission attempt.
    gate <- newMVar True
    started <- newIORef False
    failed <- try (withMVar gate $ const $ admissionAttempt 0 $ modifyIORef' started (const True)) :: IO (Either IOException ())
    released <- tryReadMVar gate
    ran <- readIORef started
    check "automatic admission timeout escapes the worker and releases the gate" $
        isLeft failed && released == Just True && not ran
