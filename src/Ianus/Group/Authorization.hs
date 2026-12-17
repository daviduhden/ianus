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

module Ianus.Group.Authorization (linkManager, managedGroup, validGroupURI, validLink) where

import Data.ByteString qualified as B
import Ianus.Config (Config, cfgGroupEnabled, cfgGroupId, invitationServerAllowed)
import Ianus.InvitationRole (ChatKind (OrdinaryGroup), chatKind, managerAllowed)
import Simplex.Chat.Types (CReqClientData (CRDataGroup), ConnReqContact, GroupInfo (GroupInfo, groupId, membership), GroupLinkId (GroupLinkId), GroupMember (GroupMember, blockedByAdmin, memberRole, memberStatus), GroupMemberStatus (GSMemComplete, GSMemConnected, GSMemCreator))
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (crClientData, crSmpQueues), ConnectionRequestUri (CRContactUri), SMPQueue (qServer))
import Simplex.Messaging.Protocol (SMPServer)
import Simplex.Messaging.Util (decodeJSON)

-- This is the bot's authority to manage a local listener. The role
-- offered to someone joining through that listener is checked separately.
managedGroup :: Config -> GroupInfo -> Bool
managedGroup cfg info = chatKind info == Just OrdinaryGroup && linkManager cfg info

-- Channel subscriptions are managed by Chat's relay protocol. Keep
-- ordinary admission, deletion and provisioning off that path.
linkManager :: Config -> GroupInfo -> Bool
linkManager cfg info@GroupInfo{groupId, membership = GroupMember{memberRole, memberStatus, blockedByAdmin}} =
    cfgGroupEnabled cfg
        && maybe True (== groupId) (cfgGroupId cfg)
        && chatKind info /= Nothing
        && not blockedByAdmin
        && managerAllowed memberRole
        && memberStatus `elem` [GSMemConnected, GSMemComplete, GSMemCreator]

validGroupURI :: Config -> GroupLinkId -> ConnReqContact -> Bool
validGroupURI cfg = validLink (invitationServerAllowed cfg)

-- The public URI embeds a group link token in its client data. Match it
-- to the local record as well as checking every advertised queue.
validLink :: (SMPServer -> Bool) -> GroupLinkId -> ConnReqContact -> Bool
validLink allowed token@(GroupLinkId raw) (CRContactUri details _) =
    B.length raw == 16
        && all (allowed . qServer) (crSmpQueues details)
        && case crClientData details >>= decodeJSON of
            Just (CRDataGroup actual) -> actual == token
            Nothing -> False
