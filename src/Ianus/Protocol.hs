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

module Ianus.Protocol (
    Command (..),
    ProfileField (..),
    encodeRequest,
    parseCommand,
    parseContactId,
    requestLimit,
    mutating,
    allowedInGroupMode,
    allowedAtChatEndpoint,
) where

import Control.Monad (guard)
import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as C
import Data.Int (Int64)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Ianus.InvitationRole (JoinRole, parseRole, roleName)
import Text.Read (readMaybe)

-- The CLI and permitted chat actions share Command values. Each caller must
-- check permissions separately. Keep Command without a Show instance because
-- its arguments can include private text.
data ProfileField = Name | FullName | Description | Biography | Image deriving (Eq, Enum, Bounded, Show)
data Command
    = Status
    | Health
    | Diagnostics
    | SourceStatus
    | SourceCleanup
    | PersonalityStatus
    | GroupPermissions Int64
    | ChannelLink Int64
    | StorageStatus
    | LimitsStatus
    | Operators
    | OperatorAudit
    | OperatorShow Int64
    | OperatorAdd Int64 Text
    | OperatorRemove Int64
    | Address
    | GroupLink
    | GroupLinkFor Int64
    | GroupLinkRole (Maybe Int64) JoinRole
    | GroupSetLinkRole Int64 JoinRole
    | Groups
    | GroupsAfter Int64
    | CreateInvitation
    | Invitations
    | InvitationsAfter Int64
    | RevokeInvitation Int64
    | Revoke
    | Regenerate
    | Contacts
    | LegacyContacts
    | Remove Int64
    | GroupStatus Int64
    | GroupLinkInfo Int64
    | GroupInvitations
    | GroupInvitationsAfter Int64
    | GroupAccept Int64
    | GroupReject Int64
    | GroupRevokeLink Int64
    | GroupReconcile Int64
    | GroupLeave Int64
    | ProfileShow
    | ProfileUpdate
    | ProfileSet ProfileField Text
    | ContactShow Int64
    | ContactsAfter Int64
    | PendingAfter Int64
    | Recent Int64
    | Pending
    | Accept Int64
    | RejectRequest Int64
    | SendText Int64 Text
    deriving (Eq)

-- Opt in each operation explicitly: future direct operations stay unavailable
-- on a group gateway until their scope has been reviewed.
allowedInGroupMode :: Command -> Bool
allowedInGroupMode cmd = case cmd of
    Health -> True
    Diagnostics -> True
    SourceStatus -> True
    SourceCleanup -> True
    PersonalityStatus -> True
    GroupPermissions _ -> True
    ChannelLink _ -> True
    StorageStatus -> True
    LimitsStatus -> True
    OperatorAudit -> True
    Operators -> True
    OperatorShow _ -> True
    OperatorAdd _ _ -> True
    OperatorRemove _ -> True
    Invitations -> True
    InvitationsAfter _ -> True
    RevokeInvitation _ -> True
    Status -> True
    Address -> True
    Contacts -> True
    ContactsAfter _ -> True
    ContactShow _ -> True
    Remove _ -> True
    Revoke -> True
    Regenerate -> True
    Pending -> True
    PendingAfter _ -> True
    Accept _ -> True
    RejectRequest _ -> True
    GroupLinkFor _ -> True
    GroupLinkRole _ _ -> True
    GroupSetLinkRole _ _ -> True
    Groups -> True
    GroupsAfter _ -> True
    GroupStatus _ -> True
    GroupLinkInfo _ -> True
    GroupInvitations -> True
    GroupInvitationsAfter _ -> True
    GroupAccept _ -> True
    GroupReject _ -> True
    GroupRevokeLink _ -> True
    GroupReconcile _ -> True
    GroupLeave _ -> True
    GroupLink -> True
    ProfileShow -> True
    ProfileUpdate -> True
    ProfileSet _ _ -> True
    _ -> False

-- The remote adapter validates the contact, grant and confirmation before
-- dispatch. Keep an independent ceiling here so adding a socket verb cannot
-- expose local resources to chat. Sends and invitation creation have their
-- own guarded paths in Public.Bot and must never use raw local dispatch.
allowedAtChatEndpoint :: Command -> Bool
allowedAtChatEndpoint cmd = case cmd of
    Status -> True
    Contacts -> True
    ContactsAfter _ -> True
    ContactShow _ -> True
    Pending -> True
    PendingAfter _ -> True
    Accept _ -> True
    RejectRequest _ -> True
    Remove _ -> True
    Recent _ -> True
    Groups -> True
    GroupsAfter _ -> True
    GroupInvitations -> True
    GroupInvitationsAfter _ -> True
    GroupLinkInfo _ -> True
    GroupStatus _ -> True
    GroupLinkFor _ -> True
    GroupLinkRole (Just _) _ -> True
    GroupSetLinkRole _ _ -> True
    GroupAccept _ -> True
    GroupReject _ -> True
    GroupReconcile _ -> True
    GroupRevokeLink _ -> True
    GroupLeave _ -> True
    Invitations -> True
    InvitationsAfter _ -> True
    RevokeInvitation _ -> True
    Revoke -> True
    Regenerate -> True
    ProfileShow -> True
    ProfileUpdate -> True
    ProfileSet Image path -> T.null path
    ProfileSet _ _ -> True
    _ -> False

-- Classify operations for the readiness handshake and local session gate.
-- Default to requiring both. Even a read such as a link export can record
-- a URI in the registry, so this is not a database read-only guarantee.
mutating :: Command -> Bool
mutating cmd = case cmd of
    Health -> False
    Diagnostics -> False
    SourceStatus -> False
    PersonalityStatus -> False
    GroupPermissions _ -> False
    ChannelLink _ -> False
    StorageStatus -> False
    LimitsStatus -> False
    OperatorAudit -> False
    Operators -> False
    OperatorShow _ -> False
    Status -> False
    Address -> False
    GroupLinkFor _ -> False
    Groups -> False
    GroupsAfter _ -> False
    GroupStatus _ -> False
    GroupLinkInfo _ -> False
    GroupInvitations -> False
    GroupInvitationsAfter _ -> False
    GroupLink -> False
    GroupLinkRole _ _ -> False
    GroupSetLinkRole _ _ -> True
    Invitations -> False
    InvitationsAfter _ -> False
    Contacts -> False
    LegacyContacts -> False
    ProfileShow -> False
    ContactShow _ -> False
    ContactsAfter _ -> False
    PendingAfter _ -> False
    Recent _ -> False
    Pending -> False
    _ -> True

fieldName :: ProfileField -> B.ByteString
fieldName f = case f of
    Name -> "name"
    FullName -> "full-name"
    Description -> "description"
    Biography -> "biography"
    Image -> "image"

-- The cap includes the envelope. The decimal count in the envelope covers
-- only the encoded body, so embedded newlines need no escaping.
requestLimit :: Int
requestLimit = 64 * 1024

encodeRequest :: Command -> B.ByteString
encodeRequest cmd = "IANUS/1 " <> decimal (B.length body) <> "\n" <> body
  where
    decimal :: (Show a) => a -> B.ByteString
    decimal = C.pack . show
    body = case cmd of
        Health -> "health"
        Diagnostics -> "diagnostics"
        SourceStatus -> "source-status"
        SourceCleanup -> "source-cleanup-confirmed"
        PersonalityStatus -> "personality-status"
        GroupPermissions gid -> "group-permissions " <> decimal gid
        ChannelLink gid -> "channel-link " <> decimal gid
        StorageStatus -> "storage-status"
        LimitsStatus -> "limits-status"
        OperatorAudit -> "operator-audit"
        Operators -> "operators"
        OperatorShow n -> "operator-show " <> decimal n
        OperatorAdd n role -> "operator-add-confirmed " <> decimal n <> " " <> TE.encodeUtf8 role
        OperatorRemove n -> "operator-remove-confirmed " <> decimal n
        Status -> "status"
        Address -> "address"
        GroupStatus gid -> "group-status " <> decimal gid
        GroupLinkInfo gid -> "group-link-info " <> decimal gid
        GroupInvitations -> "group-invitations"
        GroupInvitationsAfter gid -> "group-invitations-after " <> decimal gid
        GroupAccept gid -> "group-accept " <> decimal gid
        GroupReject gid -> "group-reject-confirmed " <> decimal gid
        GroupRevokeLink gid -> "group-revoke-link-confirmed " <> decimal gid
        GroupReconcile gid -> "group-reconcile-confirmed " <> decimal gid
        GroupLeave gid -> "group-leave-confirmed " <> decimal gid
        GroupLink -> "group-link"
        GroupLinkFor n -> "group-link " <> decimal n
        GroupLinkRole Nothing role -> "group-link-role " <> TE.encodeUtf8 (roleName role)
        GroupLinkRole (Just gid) role -> "group-link-role " <> decimal gid <> " " <> TE.encodeUtf8 (roleName role)
        GroupSetLinkRole gid role -> "group-set-link-role-confirmed " <> decimal gid <> " " <> TE.encodeUtf8 (roleName role)
        Groups -> "groups"
        GroupsAfter n -> "groups-after " <> decimal n
        CreateInvitation -> "create-invitation"
        Invitations -> "invitations"
        InvitationsAfter n -> "invitations-after " <> decimal n
        RevokeInvitation n -> "invitation-revoke-confirmed " <> decimal n
        Revoke -> "revoke-confirmed"
        Regenerate -> "regenerate-confirmed"
        Contacts -> "contacts-page"
        LegacyContacts -> "contacts"
        Remove n -> "remove-confirmed " <> decimal n
        ProfileShow -> "profile-show"
        ProfileUpdate -> "profile-update"
        ProfileSet f t -> "profile-set " <> fieldName f <> " " <> TE.encodeUtf8 t
        ContactShow n -> "contact-show " <> decimal n
        ContactsAfter n -> "contacts-after " <> decimal n
        PendingAfter n -> "pending-after " <> decimal n
        Recent n -> "recent " <> decimal n
        Pending -> "pending"
        Accept n -> "accept " <> decimal n
        RejectRequest n -> "reject-confirmed " <> decimal n
        SendText n t -> "send " <> decimal n <> " " <> TE.encodeUtf8 t
parseCommand :: B.ByteString -> Maybe Command
parseCommand input = do
    guard (B.length input <= requestLimit)
    -- The legacy parser also decodes some verbs inside a versioned frame.
    -- Only its unframed entry point filters out mutations. Socket readiness
    -- is a separate check in Ianus.Control.receiveCommand.
    case B.stripPrefix "IANUS/1 " input of
        Nothing -> do
            cmd <- legacy input
            guard (not $ mutating cmd)
            pure cmd
        Just frame -> do
            let (count, rest) = C.break (== '\n') frame
            body <- B.stripPrefix "\n" rest
            guard (count == C.pack (show $ B.length body))
            case C.break (== ' ') body of
                ("health", "") -> Just Health
                ("diagnostics", "") -> Just Diagnostics
                ("source-status", "") -> Just SourceStatus
                ("source-cleanup-confirmed", "") -> Just SourceCleanup
                ("personality-status", "") -> Just PersonalityStatus
                ("group-permissions", arg) -> GroupPermissions <$> ident arg
                ("channel-link", arg) -> ChannelLink <$> ident arg
                ("storage-status", "") -> Just StorageStatus
                ("limits-status", "") -> Just LimitsStatus
                ("operator-audit", "") -> Just OperatorAudit
                ("operators", "") -> Just Operators
                ("operator-show", arg) -> OperatorShow <$> ident arg
                ("operator-add-confirmed", arg) -> do
                    (key, role) <- arguments arg
                    guard (not (B.null role) && B.length role <= 512 && C.all roleChar role)
                    OperatorAdd <$> parseContactId key <*> utf8 role
                ("operator-remove-confirmed", arg) -> OperatorRemove <$> ident arg
                ("group-status", arg) -> GroupStatus <$> ident arg
                ("group-link-info", arg) -> GroupLinkInfo <$> ident arg
                ("group-invitations", "") -> Just GroupInvitations
                ("group-invitations-after", arg) -> GroupInvitationsAfter <$> ident arg
                ("group-accept", arg) -> GroupAccept <$> ident arg
                ("group-reject-confirmed", arg) -> GroupReject <$> ident arg
                ("group-revoke-link-confirmed", arg) -> GroupRevokeLink <$> ident arg
                ("group-reconcile-confirmed", arg) -> GroupReconcile <$> ident arg
                ("group-leave-confirmed", arg) -> GroupLeave <$> ident arg
                ("group-link", "") -> Just GroupLink
                ("group-link", arg) -> GroupLinkFor <$> ident arg
                ("group-link-role", arg) -> do
                    raw <- B.stripPrefix " " arg >>= utf8
                    case T.splitOn " " raw of
                        [role] -> GroupLinkRole Nothing <$> parseRole role
                        [gid, role] -> GroupLinkRole . Just <$> parseContactId (TE.encodeUtf8 gid) <*> parseRole role
                        _ -> Nothing
                ("group-set-link-role-confirmed", arg) -> do
                    raw <- B.stripPrefix " " arg >>= utf8
                    case T.splitOn " " raw of
                        [gid, role] -> GroupSetLinkRole <$> parseContactId (TE.encodeUtf8 gid) <*> parseRole role
                        _ -> Nothing
                ("groups", "") -> Just Groups
                ("groups-after", arg) -> GroupsAfter <$> ident arg
                ("invitations", "") -> Just Invitations
                ("invitations-after", arg) -> InvitationsAfter <$> ident arg
                ("invitation-revoke-confirmed", arg) -> RevokeInvitation <$> ident arg
                ("create-invitation", "") -> Just CreateInvitation
                ("profile-show", "") -> Just ProfileShow
                ("profile-update", "") -> Just ProfileUpdate
                ("contacts-page", "") -> Just Contacts
                ("pending", "") -> Just Pending
                ("contacts-after", arg) -> ContactsAfter <$> ident arg
                ("pending-after", arg) -> PendingAfter <$> ident arg
                ("contact-show", arg) -> ContactShow <$> ident arg
                ("recent", arg) -> Recent <$> ident arg
                ("accept", arg) -> Accept <$> ident arg
                ("reject-confirmed", arg) -> RejectRequest <$> ident arg
                ("send", arg) -> do
                    (key, msg) <- arguments arg
                    SendText <$> parseContactId key <*> utf8 msg
                ("profile-set", arg) -> do
                    (key, value) <- arguments arg
                    ProfileSet <$> lookup key [(fieldName f, f) | f <- [minBound .. maxBound]] <*> utf8 value
                _ -> legacy body
  where
    ident arg = B.stripPrefix " " arg >>= parseContactId
    roleChar c = (c >= 'a' && c <= 'z') || c == '.' || c == ','
    utf8 = either (const Nothing) Just . TE.decodeUtf8'
    -- Split only at the two structural spaces. Leading spaces in the value
    -- are significant and an empty value can clear an optional profile field.
    arguments arg = do
        raw <- B.stripPrefix " " arg
        let (key, rest) = C.break (== ' ') raw
        value <- B.stripPrefix " " rest
        pure (key, value)
    legacy bytes = case bytes of
        "status" -> Just Status
        "address" -> Just Address
        "revoke-confirmed" -> Just Revoke
        "regenerate-confirmed" -> Just Regenerate
        "contacts" -> Just LegacyContacts
        _ -> Remove <$> (B.stripPrefix "remove-confirmed " bytes >>= parseContactId)

-- Shared by entity IDs and pagination cursors. Reject noncanonical decimal
-- spellings and check the range before narrowing to the signed store type.
parseContactId :: B.ByteString -> Maybe Int64
parseContactId raw = do
    guard (B.length raw <= 19)
    (first, _) <- B.uncons raw
    guard (first /= 48 && B.all (\digit -> digit >= 48 && digit <= 57) raw)
    value <- readMaybe (C.unpack raw) :: Maybe Integer
    guard (value <= toInteger (maxBound :: Int64))
    pure (fromInteger value)
