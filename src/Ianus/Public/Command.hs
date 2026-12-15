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
{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Public.Command (
    PublicOperation (..),
    PublicRequest (..),
    publicRequest,
    GroupRequest (..),
    groupRequest,
    privateLinkAllowed,
    matchesPublicCommand,
    directCommand,
    quoteDirectCommand,
    freshPublicTimestamp,
    expiredByOtherSubscription,
    SubscriptionGate (..),
    emptySubscriptionGate,
    subscriptionAvailable,
    updateSubscriptions,
) where

import qualified Data.ByteString as B
import Data.Char (isControl)
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Clock (UTCTime, diffUTCTime)
import Ianus.Public.Language (languageCommand)
import Simplex.Chat.Messages (AChatItem (AChatItem), CIDirection (CIDirectRcv, CIGroupRcv), CIMeta (CIMeta, forwardedByMember, itemDeleted, itemEdited, itemForwarded, itemId, itemLive, itemTs, showGroupAsSender), ChatInfo (DirectChat, GroupChat), ChatItem (ChatItem, chatDir, content, file, meta, quotedItem), ChatType (CTDirect, CTGroup), SChatType (SCTDirect, SCTGroup))
import Simplex.Chat.Messages.CIContent (CIContent (CIRcvMsgContent), SMsgDirection (SMDRcv))
import Simplex.Chat.Protocol (MsgContent (MCText))
import Simplex.Chat.Types (GroupInfo (membership), GroupMember (GroupMember, blockedByAdmin, groupId), IsContact (contactId'), groupId', groupMemberId', memberActive, memberPending)
import Simplex.Chat.Types.Preferences (FullGroupPreferences, SGroupFeature (SGFDirectMessages), groupFeatureMemberAllowed')
import Simplex.Chat.Types.Shared (GroupMemberRole (GRAdmin, GRMember, GRModerator, GROwner))
import Simplex.Messaging.Agent.Protocol (SubscriptionStatus (SSActive), UserId)

-- Retain the bounded original spelling for a parameterized equality check.
-- Never render an operation in logs, it may contain private message text.
data PublicOperation = DirectCommand !Int64 !Text | GroupCommand !Int64 !Int64 !Text
data PublicRequest = PublicRequest !UserId !Int64 !UTCTime !PublicOperation

-- MQ may deliver the first queued message in the SUB response before UP.
-- A different connection (or another server on the same connection) coming
-- UP cannot authorize that queued message. Overflow suspends public commands
-- until restart rather than evicting an unresolved DOWN entry.
data SubscriptionGate c s = SubscriptionOverflow | PendingSubscriptions !(Map.Map c (Set.Set s))

emptySubscriptionGate :: SubscriptionGate c s
emptySubscriptionGate = PendingSubscriptions Map.empty

subscriptionAvailable :: (Ord c) => c -> SubscriptionGate c s -> Bool
subscriptionAvailable _ SubscriptionOverflow = False
subscriptionAvailable conn (PendingSubscriptions pending) = Map.notMember conn pending

updateSubscriptions :: (Ord c, Ord s) => s -> SubscriptionStatus -> [c] -> SubscriptionGate c s -> SubscriptionGate c s
updateSubscriptions _ _ _ SubscriptionOverflow = SubscriptionOverflow
updateSubscriptions relay status conns (PendingSubscriptions pending) = walk (0 :: Int) pending conns
  where
    walk _ state [] = PendingSubscriptions state
    walk n !state (conn : rest)
        | n >= 16384 = SubscriptionOverflow
        | status == SSActive =
            let remove servers =
                    let remaining = Set.delete relay servers
                     in if Set.null remaining then Nothing else Just remaining
             in walk (n + 1) (Map.update remove conn state) rest
        | otherwise =
            let servers = Set.insert relay $ Map.findWithDefault Set.empty conn state
                next = Map.insert conn servers state
             in if Set.size servers > 8 || Map.size next > 16384
                    then SubscriptionOverflow
                    else walk (n + 1) next rest

-- Map the two exact info aliases to about. Otherwise change only a leading
-- slash for private routing. Store checks still use the original body.
directCommand :: Text -> Text
directCommand input = case input of
    "/info" -> "!about"
    "!info" -> "!about"
    _ -> maybe input ("!" <>) (T.stripPrefix "/" input)

-- Native quotes duplicate message content. Only quote known, fixed forms.
quoteDirectCommand :: Text -> Bool
quoteDirectCommand input =
    let command = directCommand input
     in command `elem` ["!ping", "!status", "!language", "!invite list", "!next", "!previous", "!admin permissions", "!health", "!contacts list", "!contacts pending", "!group list", "!group invitations", "!invitation list", "!notifications", "!cancel"]
            || isJust (languageCommand command)

-- The caller checks each shared group before disclosing a private link.
-- Below moderator, DMs must be open to ordinary members and to this role.
-- The exception for moderators and above applies only in a direct chat.
privateLinkAllowed :: GroupMemberRole -> FullGroupPreferences -> Bool
privateLinkAllowed role prefs =
    role `elem` [GRModerator, GRAdmin, GROwner]
        || (groupFeatureMemberAllowed' SGFDirectMessages GRMember prefs && groupFeatureMemberAllowed' SGFDirectMessages role prefs)

data GroupRequest = GroupLinkRequest Bool | GroupSourceRequest

-- Closed set shared by queue admission and dispatch. Never normalize a
-- group message through the private command parser.
groupRequest :: Text -> Maybe GroupRequest
groupRequest body
    | body `elem` ["/link", "!link", "!group link"] = Just (GroupLinkRequest False)
    | body `elem` ["/link --qr", "!link --qr", "!group link --qr"] = Just (GroupLinkRequest True)
    | body `elem` ["/source", "!source"] = Just GroupSourceRequest
    | otherwise = Nothing

-- This is a queue admission filter. A recognized direct prefix can still
-- have invalid arguments or require a grant at dispatch. Group requests
-- must match a complete form before they consume a queue slot.
matchesPublicCommand :: ChatType -> Text -> Bool
matchesPublicCommand kind original =
    T.length body <= 4096
        && B.length (TE.encodeUtf8 body) <= 4096
        && T.strip body == body
        && not (T.any (\c -> isControl c || c == '\x2028' || c == '\x2029') body)
        && case kind of
            CTDirect ->
                common
                    || body `elem` ["!invite", "!invite --qr", "!invite list", "!invitation create", "!invitation create --qr", "!address", "!address --qr", "!language", "!next", "!previous", "!admin", "!health", "!groups", "!profile", "!notifications"]
                    || isJust (languageCommand body)
                    || any (`T.isPrefixOf` body) ["!invite list --after ", "!invite status ", "!invite revoke ", "!admin ", "!notifications ", "!contacts ", "!group ", "!invitation ", "!address ", "!profile ", "!message "]
            CTGroup -> isJust (groupRequest body)
            _ -> False
  where
    body = if kind == CTDirect then directCommand original else original
    common =
        body `elem` ["!help", "!ping", "!status", "!source", "!license", "!privacy", "!about", "!cancel"]
            || "!help " `T.isPrefixOf` body
            || "!confirm " `T.isPrefixOf` body

-- The received item timestamp comes from the broker. Clock skew and delayed
-- delivery can suppress a legitimate request; clients can send a fresh one.
freshPublicTimestamp :: UTCTime -> UTCTime -> UTCTime -> Bool
freshPublicTimestamp boundary now stamp =
    stamp >= boundary && stamp <= now && diffUTCTime now stamp < 60

-- Only commands delivered as new, ordinary inbound text qualify. Scoped group
-- conversations cannot trigger a reply into the group's wider conversation.
publicRequest :: UserId -> AChatItem -> Maybe PublicRequest
publicRequest uid (AChatItem chatType SMDRcv chat ChatItem{chatDir, meta = CIMeta{itemId, itemTs, itemDeleted = Nothing, itemForwarded = Nothing, itemEdited = False, itemLive = Nothing, forwardedByMember = Nothing, showGroupAsSender = False}, content = CIRcvMsgContent (MCText body), file = Nothing, quotedItem = Nothing}) =
    case (chatType, chat, chatDir) of
        (SCTDirect, DirectChat ct, CIDirectRcv)
            | matchesPublicCommand CTDirect body -> Just $ PublicRequest uid itemId itemTs $ DirectCommand (contactId' ct) body
        (SCTGroup, GroupChat group Nothing, CIGroupRcv sender@GroupMember{groupId = senderGroup, blockedByAdmin = False})
            | matchesPublicCommand CTGroup body && groupMemberId' sender /= groupMemberId' (membership group) && senderGroup == groupId' group && memberActive sender && not (memberPending sender) ->
                Just $ PublicRequest uid itemId itemTs $ GroupCommand senderGroup (groupMemberId' sender) body
        _ -> Nothing
publicRequest _ _ = Nothing

-- An observation for the private counters only. A later unrelated event
-- does not prove that the origin was continuously connected in the interim.
expiredByOtherSubscription :: (Ord c) => c -> Maybe (Set.Set c) -> UTCTime -> UTCTime -> UTCTime -> Bool
expiredByOtherSubscription origin changed boundary now stamp =
    stamp < boundary && freshPublicTimestamp stamp now stamp && maybe False (Set.notMember origin) changed
