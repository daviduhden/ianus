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
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

-- Central policy for group and channel invitation links.
--
-- SimpleX Chat 7.2 identifies channels with the relay group flag and the
-- publicGroup groupType "channel". Its wire role for a posting channel
-- member is "member" (GRMember). Relay admission is separate from this
-- membership label and cannot be configured by a local listener update.
module Ianus.InvitationRole (
    ChatKind (..),
    JoinRole (..),
    RoleError (..),
    parseRole,
    roleName,
    chatKind,
    classifyChat,
    resolveRole,
    joinRole,
    roleOfUpstream,
    requesterAllowed,
    requesterAllowedFor,
    managerAllowed,
    postingAllowed,
    roleAllowed,
    roleOptions,
    roleError,
    matchesRole,
    privilegedRoleName,
) where

import Data.Text (Text)
import Data.Text qualified as T
import Ianus.Brand (productNameString)
import Simplex.Chat.Types (BoolDef (BoolDef), GroupInfo (GroupInfo, businessChat, groupProfile, useRelays), GroupProfile (GroupProfile, publicGroup), GroupType (..), PublicGroupProfile (PublicGroupProfile, groupType))
import Simplex.Chat.Types.Shared (GroupMemberRole (..))

data ChatKind = OrdinaryGroup | Channel deriving (Eq, Show)

data JoinRole = MemberRole | ObserverRole | ContributorRole deriving (Eq, Show)

data RoleError
    = GroupRoles
    | ChannelRoles
    | ChannelReadOnly
    | NoContributorLink
    | DifferentRole
    | UnsupportedRole
    | PrivilegedRole
    | UnknownRole
    deriving (Eq, Show)

parseRole :: Text -> Maybe JoinRole
parseRole = \case
    "member" -> Just MemberRole
    "observer" -> Just ObserverRole
    "contributor" -> Just ContributorRole
    _ -> Nothing

roleName :: JoinRole -> Text
roleName = \case
    MemberRole -> "member"
    ObserverRole -> "observer"
    ContributorRole -> "contributor"

-- Reject inconsistent profiles and future group types before examining any
-- listener. A relay flag alone does not identify a channel.
chatKind :: GroupInfo -> Maybe ChatKind
chatKind GroupInfo{businessChat = Nothing, useRelays = BoolDef relayed, groupProfile = GroupProfile{publicGroup}} =
    classifyChat relayed $ (\PublicGroupProfile{groupType} -> groupType) <$> publicGroup
chatKind _ = Nothing

classifyChat :: Bool -> Maybe GroupType -> Maybe ChatKind
classifyChat False Nothing = Just OrdinaryGroup
classifyChat False (Just GTGroup) = Just OrdinaryGroup
classifyChat True (Just GTChannel) = Just Channel
classifyChat _ _ = Nothing

resolveRole :: ChatKind -> Maybe JoinRole -> Either RoleError JoinRole
resolveRole OrdinaryGroup Nothing = Right MemberRole
resolveRole Channel Nothing = Right ObserverRole
resolveRole OrdinaryGroup (Just ContributorRole) = Left GroupRoles
resolveRole Channel (Just MemberRole) = Left ChannelRoles
resolveRole _ (Just role) = Right role

-- Contributor is the channel-facing name for SimpleX Chat's posting member
-- role (GRMember). Groups and channels use the same upstream role value.
joinRole :: ChatKind -> Maybe JoinRole -> Either RoleError GroupMemberRole
joinRole kind requested = do
    role <- resolveRole kind requested
    case (kind, role) of
        (OrdinaryGroup, MemberRole) -> Right GRMember
        (OrdinaryGroup, ObserverRole) -> Right GRObserver
        (Channel, ObserverRole) -> Right GRObserver
        (Channel, ContributorRole) -> Left NoContributorLink
        _ -> Left $ if kind == OrdinaryGroup then GroupRoles else ChannelRoles

roleOfUpstream :: ChatKind -> GroupMemberRole -> Either RoleError JoinRole
roleOfUpstream kind actual = case (kind, actual) of
    (OrdinaryGroup, GRMember) -> Right MemberRole
    (OrdinaryGroup, GRObserver) -> Right ObserverRole
    (Channel, GRMember) -> Right ContributorRole
    (Channel, GRObserver) -> Right ObserverRole
    _ -> Left UnsupportedRole

roleAllowed :: ChatKind -> JoinRole -> Bool
roleAllowed OrdinaryGroup MemberRole = True
roleAllowed OrdinaryGroup ObserverRole = True
roleAllowed OrdinaryGroup ContributorRole = False
roleAllowed Channel ObserverRole = True
roleAllowed Channel ContributorRole = True
roleAllowed Channel MemberRole = False

roleOptions :: ChatKind -> Text
roleOptions OrdinaryGroup = "member or observer"
roleOptions Channel = "observer"

-- Only known posting roles can originate a main-conversation request.
-- Observers can still request an Observer link over a bound direct chat.
postingAllowed :: GroupMemberRole -> Bool
postingAllowed role = role == GRMember || role == GRModerator || managerAllowed role

managerAllowed :: GroupMemberRole -> Bool
managerAllowed role = role == GRAdmin || role == GROwner

-- This is a role ceiling. Always check the chat kind as well.
requesterAllowed :: GroupMemberRole -> JoinRole -> Bool
requesterAllowed actor requested
    | managerAllowed actor = True
    | requested == ContributorRole = False
    | actor == GRObserver = requested == ObserverRole
    | otherwise = actor == GRMember || actor == GRModerator

-- Check the caller independently of whether the relay can provide the
-- requested role. Even an authorized Contributor request fails at issuance.
requesterAllowedFor :: ChatKind -> GroupMemberRole -> JoinRole -> Bool
requesterAllowedFor kind actor requested
    | not $ roleAllowed kind requested = False
    | kind == Channel && requested == ContributorRole = managerAllowed actor
    | otherwise = requesterAllowed actor requested

roleError :: RoleError -> String
roleError = \case
    GroupRoles -> "Group links support " <> T.unpack (roleOptions OrdinaryGroup) <> "."
    ChannelRoles -> "Channel links support " <> T.unpack (roleOptions Channel) <> ". Member is a group role."
    ChannelReadOnly -> "SimpleX manages channel subscription links. Request the existing observer link."
    NoContributorLink -> "SimpleX Chat cannot guarantee Contributor admission. Use observer."
    DifferentRole -> "The existing link grants a different role. Ask an administrator to change it explicitly."
    UnsupportedRole -> "The existing link uses a role that cannot be managed by " <> productNameString <> ". The link was not modified."
    PrivilegedRole -> "Admin, owner and other privileged roles cannot be issued through invitation links."
    UnknownRole -> "Unknown role. Use member or observer for groups and observer for channels."

matchesRole :: ChatKind -> Maybe JoinRole -> GroupMemberRole -> Either RoleError ()
matchesRole kind requested actual = do
    expected <- joinRole kind requested
    if expected == actual then Right () else Left DifferentRole

privilegedRoleName :: Text -> Bool
privilegedRoleName raw =
    let value = T.toLower raw
     in value `elem` ["owner", "admin", "moderator", "relay", "author"]
