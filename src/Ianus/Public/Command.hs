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
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Public.Command (
    PublicOperation (..),
    PublicRequest (..),
    publicRequest,
    WorkClass (..),
    workClasses,
    classLimit,
    GroupRequest (..),
    groupRequest,
    nativeRequest,
    publicLine,
    groupPolicy,
    DirectChannelRequest (..),
    directChannelRequest,
    privateLinkAllowed,
    groupAddressAllowed,
    matchesPublicCommand,
    directCommand,
    quoteDirectCommand,
    freshPublicTimestamp,
    expiredByOtherSubscription,
    SubscriptionGate (..),
    emptySubscriptionGate,
    subscriptionAvailable,
    connectionBoundary,
    updateSubscriptions,
) where

import Control.Monad (guard)
import Data.ByteString qualified as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock (UTCTime, diffUTCTime)
import Ianus.InvitationRole (JoinRole, parseRole, postingAllowed, privilegedRoleName)
import Ianus.Protocol (parseContactId)
import Ianus.Public.Language (languageCommand)
import Simplex.Chat.Markdown (Format (Mention, memberName), FormattedText (FormattedText), mentionedNames)
import Simplex.Chat.Messages (AChatItem (AChatItem), CIDirection (CIDirectRcv, CIGroupRcv), CIMention (CIMention), CIMeta (CIMeta, forwardedByMember, itemDeleted, itemEdited, itemForwarded, itemId, itemLive, itemTs, showGroupAsSender), ChatInfo (DirectChat, GroupChat), ChatItem (ChatItem, chatDir, content, file, formattedText, mentions, meta, quotedItem), ChatType (CTDirect, CTGroup), SChatType (SCTDirect, SCTGroup))
import Simplex.Chat.Messages.CIContent (CIContent (CIRcvMsgContent), SMsgDirection (SMDRcv))
import Simplex.Chat.Protocol (MsgContent (MCText))
import Simplex.Chat.Types (GroupInfo (membership), GroupMember (GroupMember, groupId, memberRole), IsContact (contactId'), MemberId, groupId', groupMemberId', memberActive, memberBlocked, memberId', memberPending)
import Simplex.Chat.Types.Preferences (FullGroupPreferences, SGroupFeature (SGFDirectMessages), groupFeatureMemberAllowed')
import Simplex.Chat.Types.Shared (GroupMemberRole (GRAdmin, GRMember, GRModerator, GRObserver, GROwner))
import Simplex.Messaging.Agent.Protocol (SubscriptionStatus (SSActive), UserId)

-- Retain the bounded original spelling for a parameterized equality check.
-- Never render an operation in logs, it may contain private message text.
data PublicOperation = DirectCommand !Int64 !Text | GroupCommand !Int64 !Int64 !Text !GroupRequest
data PublicRequest = PublicRequest !UserId !Int64 !UTCTime !PublicOperation

-- These are additional per-conversation ceilings. A QR invitation
-- consumes both budgets, including when a later send fails.
data WorkClass = LinkWork | QRWork | InviteWork | OperatorWork deriving (Eq, Ord, Show)

classLimit :: WorkClass -> Int
classLimit LinkWork = 6
classLimit QRWork = 2
classLimit InviteWork = 3
classLimit OperatorWork = 10

workClasses :: PublicOperation -> [WorkClass]
workClasses (GroupCommand _ _ _ action) = case action of
    GroupLinkRequest _ qr -> LinkWork : [QRWork | qr]
    GroupAddressRequest qr -> LinkWork : [QRWork | qr]
    _ -> []
workClasses (DirectCommand _ input)
    | command `elem` ["!invite", "!invite --qr", "!invitation create", "!invitation create --qr"] = InviteWork : qr
    | command `elem` ["!address", "!address --qr"] = LinkWork : qr
    | Just (DirectGroupLink _ _ render) <- directChannelRequest command = LinkWork : [QRWork | render]
    | Just (DirectChannelLink _ _ render) <- directChannelRequest command = LinkWork : [QRWork | render]
    | any (`T.isPrefixOf` command) ["!group link ", "!admin invitation create"] = OperatorWork : LinkWork : qr
    | name `elem` ["!admin", "!health", "!contacts", "!group", "!groups", "!profile", "!message", "!invitation", "!address", "!notifications", "!confirm", "!next", "!previous"] = [OperatorWork]
    | otherwise = []
  where
    command = directCommand input
    name = T.takeWhile (/= ' ') command
    qr = [QRWork | " --qr" `T.isSuffixOf` command]

-- MQ may deliver the first queued message in the SUB response before UP.
-- A different connection (or another server on the same connection) coming
-- UP cannot authorize that queued message. Overflow suspends public commands
-- until restart rather than evicting an unresolved DOWN entry.
data SubscriptionGate c s = SubscriptionOverflow | PendingSubscriptions !(Map.Map c (Set.Set s))

emptySubscriptionGate :: SubscriptionGate c s
emptySubscriptionGate = PendingSubscriptions Map.empty

connectionBoundary :: (Ord c) => c -> UTCTime -> Map.Map c UTCTime -> UTCTime
connectionBoundary origin started boundaries = max started (Map.findWithDefault started origin boundaries)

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

-- Normalize only command syntax. Free text, references and confirmation
-- codes must survive byte for byte. Never join separate message lines.
publicLine :: Text -> Bool
publicLine input =
    T.length input <= 4096
        && B.length (TE.encodeUtf8 input) <= 4096
        && not (T.any (\c -> isControl c || c == '\x2028' || c == '\x2029') input)

directCommand :: Text -> Text
directCommand input = case T.uncons (T.dropWhile (== ' ') input) of
    Just (prefix, rest)
        | prefix == '/' || prefix == '!' ->
            let (name, args) = T.breakOn " " rest
                command = case T.toLower name of
                    "info" -> "about"
                    "socurce" -> "source"
                    key -> key
                words' = filter (not . T.null) (T.splitOn " " args)
                suffix = case (command, words') of
                    ("invite", ["qr"]) -> " --qr"
                    ("address", ["qr"]) -> " --qr"
                    _
                        | command `elem` ["message", "profile", "confirm"] -> args
                        | otherwise -> T.concat (map (" " <>) words')
             in "!" <> command <> suffix
    _ -> input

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
        || (role `elem` [GRMember, GRObserver] && groupFeatureMemberAllowed' SGFDirectMessages GRMember prefs && groupFeatureMemberAllowed' SGFDirectMessages role prefs)

-- Every reader can use a public address, including an observer.
groupAddressAllowed :: FullGroupPreferences -> Bool
groupAddressAllowed = groupFeatureMemberAllowed' SGFDirectMessages GRObserver

-- This closed type is produced once at admission. Raw text remains
-- separate for the final equality check against the delivered item.
data GroupRequest
    = GroupLinkRequest (Maybe JoinRole) Bool
    | GroupLinkInvalidRole Text
    | GroupSourceRequest
    | GroupAddressRequest Bool
    | GroupInformation Text
    | GroupAphorism
    deriving (Eq, Show)

groupPolicy :: GroupRequest -> String
groupPolicy GroupSourceRequest = "source"
groupPolicy GroupAddressRequest{} = "address"
groupPolicy GroupInformation{} = "help"
groupPolicy GroupAphorism = "personality"
groupPolicy _ = "link"

groupRequest :: Text -> Maybe GroupRequest
groupRequest body = do
    guard (publicLine body)
    case T.words (T.toLower $ directCommand body) of
        ["!source"] -> Just GroupSourceRequest
        ["!address"] -> Just (GroupAddressRequest False)
        ["!address", qr] | qr `elem` ["qr", "--qr"] -> Just (GroupAddressRequest True)
        ["!help", topic] | topic `elem` (["commands", "info", "address", "link", "source"] ++ topics) -> Just (GroupInformation topic)
        [key] | Just topic <- T.stripPrefix "!" key, topic `elem` topics -> Just (GroupInformation topic)
        "!link" : args -> link args
        "!group" : "link" : args -> link args
        _ -> Nothing
  where
    topics = ["help", "about", "version", "permissions", "language", "privacy", "license"]
    link args = case parseLinkArgs args of
        Just result@GroupLinkRequest{} -> Just result
        _ -> Nothing

nativeRequest :: MemberId -> Map.Map Text CIMention -> Maybe [FormattedText] -> Text -> Maybe GroupRequest
nativeRequest local targets formatting body = case Map.toList targets of
    [] -> groupRequest body
    [(name, CIMention target _)] | target == local -> do
        parts <- formatting
        guard (mentionedNames parts == [name])
        [token] <- pure [t | FormattedText (Just Mention{memberName = label}) t <- parts, label == name]
        directedRequest token body
    _ -> Nothing

-- The caller supplies the one native mention token only after matching
-- its protocol member ID to our own. A visible alias alone has no authority.
directedRequest :: Text -> Text -> Maybe GroupRequest
directedRequest token body = do
    guard (publicLine body && "@" `T.isPrefixOf` token)
    rest <- T.stripPrefix token (T.stripStart body)
    guard (maybe True ((`elem` [' ', ',', ':']) . fst) (T.uncons rest))
    let value = T.dropWhile (\c -> c `elem` [' ', ',', ':']) rest
        prefixed = any (\p -> p `T.isPrefixOf` value) ["/", "!"]
    guard (not (T.any (\c -> c == '@' || c == '\x60') value))
    case groupRequest (if prefixed then value else "!" <> value) of
        Just request -> Just request
        Nothing
            | prefixed || known value -> Just (GroupInformation "unknown")
            | otherwise -> Just GroupAphorism
  where
    known text = case T.words (T.toLower text) of
        name : _ -> name `elem` ["help", "link", "source", "socurce", "address", "language", "invite", "admin", "group", "channel"]
        [] -> False

parseLinkArgs :: [Text] -> Maybe GroupRequest
parseLinkArgs args = case map (\a -> if a == "qr" then "--qr" else a) args of
    [] -> Just $ GroupLinkRequest Nothing False
    ["--qr"] -> Just $ GroupLinkRequest Nothing True
    [raw] -> roleToken raw False
    [raw, "--qr"] -> roleToken raw True
    ["--qr", raw] -> roleToken raw True
    _ -> Nothing
  where
    roleToken raw qr
        | Just role <- parseRole raw = Just $ GroupLinkRequest (Just role) qr
        | privilegedRoleName raw || roleWord raw = Just $ GroupLinkInvalidRole raw
        | otherwise = Nothing

roleWord :: Text -> Bool
roleWord raw =
    let value = T.toLower raw
     in not (T.null value) && T.length value <= 32 && T.all isAsciiLower value

isAsciiLower :: Char -> Bool
isAsciiLower c = c >= 'a' && c <= 'z'

-- Private interface for a participant whose direct contact is
-- linked to the active membership. The explicit numeric local ID
-- removes ambiguity because a direct chat can span several shared chats.
data DirectChannelRequest
    = DirectGroupLink Int64 (Maybe JoinRole) Bool
    | DirectChannelLink Int64 (Maybe JoinRole) Bool
    | DirectChannelInvalidRole Int64 Text
    deriving (Eq, Show)

directChannelRequest :: Text -> Maybe DirectChannelRequest
directChannelRequest body = do
    let command = directCommand body
    (make, suffix) <- case T.stripPrefix "!channel link " command of
        Just rest -> Just (DirectChannelLink, rest)
        Nothing -> (,) DirectGroupLink <$> T.stripPrefix "!link " command
    ident : args <- pure $ T.splitOn " " suffix
    gid <- parseContactId (TE.encodeUtf8 ident)
    case parseLinkArgs args of
        Just (GroupLinkRequest role qr) -> Just $ make gid role qr
        Just (GroupLinkInvalidRole raw) -> Just $ DirectChannelInvalidRole gid raw
        _ -> Nothing

-- This is a queue admission filter. A recognized direct prefix can still
-- have invalid arguments or require a grant at dispatch. Group requests
-- must match a complete form before they consume a queue slot.
matchesPublicCommand :: ChatType -> Text -> Bool
matchesPublicCommand kind original =
    publicLine original
        && case kind of
            CTDirect ->
                common
                    || body `elem` ["!invite", "!invite --qr", "!invite list", "!invite revoke", "!invite status", "!invitation create", "!invitation create --qr", "!address", "!address --qr", "!language", "!next", "!previous", "!admin", "!health", "!groups", "!profile", "!notifications"]
                    || isJust (directChannelRequest body)
                    || isJust (languageCommand body)
                    || any (`T.isPrefixOf` body) ["!invite list --after ", "!invite status ", "!invite revoke ", "!admin ", "!notifications ", "!contacts ", "!group ", "!invitation ", "!address ", "!profile ", "!message "]
            CTGroup -> isJust (groupRequest body)
            _ -> False
  where
    body = if kind == CTDirect then directCommand original else original
    common =
        body `elem` ["!help", "!ping", "!status", "!version", "!permissions", "!ianus", "!source", "!license", "!privacy", "!about", "!cancel"]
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
publicRequest uid (AChatItem chatType SMDRcv chat ChatItem{chatDir, mentions, formattedText, meta = CIMeta{itemId, itemTs, itemDeleted = Nothing, itemForwarded = Nothing, itemEdited = False, itemLive = Nothing, forwardedByMember = Nothing, showGroupAsSender = False}, content = CIRcvMsgContent (MCText body), file = Nothing, quotedItem = Nothing}) =
    case (chatType, chat, chatDir) of
        (SCTDirect, DirectChat ct, CIDirectRcv)
            | matchesPublicCommand CTDirect body -> Just $ PublicRequest uid itemId itemTs $ DirectCommand (contactId' ct) body
        (SCTGroup, GroupChat group Nothing, CIGroupRcv sender@GroupMember{groupId = senderGroup, memberRole = senderRole})
            | groupMemberId' sender /= groupMemberId' (membership group)
            , senderGroup == groupId' group
            , postingAllowed senderRole
            , memberActive sender && not (memberPending sender || memberBlocked sender)
            , publicLine body -> do
                request <- nativeRequest (memberId' $ membership group) mentions formattedText body
                pure $ PublicRequest uid itemId itemTs $ GroupCommand senderGroup (groupMemberId' sender) body request
        _ -> Nothing
publicRequest _ _ = Nothing

-- An observation for the private counters only. A later unrelated event
-- does not prove that the origin was continuously connected in the interim.
expiredByOtherSubscription :: (Ord c) => c -> Maybe (Set.Set c) -> UTCTime -> UTCTime -> UTCTime -> Bool
expiredByOtherSubscription origin changed boundary now stamp =
    stamp < boundary && freshPublicTimestamp stamp now stamp && maybe False (Set.notMember origin) changed
