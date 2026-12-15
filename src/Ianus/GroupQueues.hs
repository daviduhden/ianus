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
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.GroupQueues (QueuePolicy (..), knownGroupQueues, knownLinkQueues, classifyQueues) where

import Control.Concurrent.STM (readTVarIO)
import Control.Monad.Except (runExceptT)
import Data.Int (Int64)
import Data.List (sort)
import Data.Maybe (catMaybes)
import Ianus.Config (Config, cfgMaxGroupConnections, configuredSmpServer)
import Ianus.Database (Query)
import Simplex.Chat.Controller (ChatController (ChatController, chatStore, currentUser, smpAgent))
import Simplex.Chat.Store (withTransaction)
import Simplex.Chat.Types (AgentConnId (AgentConnId), User (User, userId))
import Simplex.Messaging.Agent (getConnectionServers)
import Simplex.Messaging.Agent.Protocol (ConnectionStats (rcvQueuesInfo), RcvQueueInfo (rcvServer))
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Protocol (SMPServer)
import System.Timeout (timeout)

data QueuePolicy = QueuesAllowed | QueuesUnauthorized | QueuesUnknown deriving (Eq, Show)

-- Only receive queues of the group's invitation listener back the issued link.
classifyQueues :: Config -> [SMPServer] -> QueuePolicy
classifyQueues cfg incoming
    | null incoming = QueuesUnknown
    | all (configuredSmpServer cfg) incoming = QueuesAllowed
    | otherwise = QueuesUnauthorized

-- Query the local stores only. Release the chat transaction before inspecting
-- the agent, and compare the scoped route IDs again before granting access.
knownGroupQueues :: Config -> ChatController -> Int64 -> IO QueuePolicy
knownGroupQueues = checkQueues True

-- Revocation only needs the local listener. A large member roster must
-- not prevent its removal. Require at least one positively verified route.
knownLinkQueues :: Config -> ChatController -> Int64 -> IO QueuePolicy
knownLinkQueues = checkQueues False

checkQueues :: Bool -> Config -> ChatController -> Int64 -> IO QueuePolicy
checkQueues includeMembers cfg cc@ChatController{currentUser} gid = do
    active <- readTVarIO currentUser
    case active of
        Nothing -> pure QueuesUnknown
        Just User{userId} -> do
            result <- timeout 5000000 $ inspect userId
            pure $ maybe QueuesUnknown id result
  where
    budget = cfgMaxGroupConnections cfg
    -- Reserve one row for the group anchor and one for overflow. Sort
    -- the bounded rows so SQL ordering alone cannot invalidate a snapshot.
    snapshot uid = withTransaction (chatStore cc) $ \db ->
        sort <$> (DB.query db routeQuery (uid, gid, includeMembers, budget + 2) :: IO [(Int, Maybe AgentConnId)])
    inspect uid = do
        first <- snapshot uid
        case first of
            (0, Nothing) : rows
                | length rows <= budget
                , Just routes <- traverse route rows -> do
                    let listeners = catMaybes routes
                    policy <- if not includeMembers && null listeners then pure QueuesUnknown else verify listeners
                    if policy /= QueuesAllowed
                        then pure policy
                        else do
                            lastRead <- snapshot uid
                            pure $ if first == lastRead then QueuesAllowed else QueuesUnknown
            _ -> pure QueuesUnknown
    -- Count member connections toward the inspection budget without pinning peers.
    route (2, Just _) = Just Nothing
    route (3, Just ident) = Just (Just ident)
    route _ = Nothing
    -- A scoped group can legitimately lack a link before provisioning.
    -- A link row with no live connection instead produces (3, Nothing)
    -- through the left join and fails the route check above.
    verify [] = pure QueuesAllowed
    verify (AgentConnId conn : rs) = do
        result <- runExceptT $ getConnectionServers (smpAgent cc) conn
        case result of
            Left _ -> pure QueuesUnknown
            Right stats -> case classifyQueues cfg (map rcvServer $ rcvQueuesInfo stats) of
                QueuesAllowed -> verify rs
                denied -> pure denied

-- The anchor distinguishes a scoped group without a listener from a missing group.
routeQuery :: Query
routeQuery =
    "WITH target AS (SELECT g.user_id,g.group_id FROM groups g JOIN users u ON u.user_id=g.user_id \
    \ WHERE u.active_user=1 AND g.user_id=? AND g.group_id=?) \
    \ SELECT 0,NULL FROM target t \
    \ UNION ALL SELECT 2,c.agent_conn_id FROM target t \
    \ JOIN group_members m ON m.user_id=t.user_id AND m.group_id=t.group_id AND m.member_category<>'user' \
    \ JOIN connections c ON c.user_id=t.user_id AND c.group_member_id=m.group_member_id \
    \ AND ? AND c.conn_type='member' AND c.conn_status<>'deleted' \
    \ UNION ALL SELECT 3,c.agent_conn_id FROM target t \
    \ JOIN user_contact_links l ON l.user_id=t.user_id AND l.group_id=t.group_id \
    \ LEFT JOIN connections c ON c.user_id=t.user_id AND c.user_contact_link_id=l.user_contact_link_id \
    \ AND c.conn_type='user_contact' AND c.conn_status<>'deleted' \
    \ LIMIT ?"
