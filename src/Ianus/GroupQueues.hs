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

module Ianus.GroupQueues (QueuePolicy (..), QueueUse (..), knownGroupQueues, classifyQueues) where

import Control.Concurrent.STM (readTVarIO)
import Control.Monad.Except (runExceptT)
import Data.Int (Int64)
import Data.List (sort)
import Database.SQLite.Simple (Query)
import Ianus.Config (Config, cfgMaxGroupConnections, configuredSmpServer)
import Simplex.Chat.Controller (ChatController (ChatController, chatStore, currentUser, smpAgent))
import Simplex.Chat.Store (withTransaction)
import Simplex.Chat.Types (AgentConnId (AgentConnId), User (User, userId))
import Simplex.Messaging.Agent (getConnectionServers)
import Simplex.Messaging.Agent.Protocol (ConnectionStats (rcvQueuesInfo, sndQueuesInfo), RcvQueueInfo (rcvServer), SndQueueInfo (sndServer))
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Protocol (SMPServer)
import System.Timeout (timeout)

data QueuePolicy = QueuesAllowed | QueuesUnauthorized | QueuesUnknown deriving (Eq, Show)

data QueueUse = GroupListener | MemberConnection deriving (Eq, Show)

-- A group link listens for requests. An established member connection must
-- expose both directions. Evaluate every queue, including replacements.
classifyQueues :: Config -> QueueUse -> [SMPServer] -> [SMPServer] -> QueuePolicy
classifyQueues cfg purpose incoming outgoing
    | any unauthorized incoming || any unauthorized outgoing = QueuesUnauthorized
    | null incoming || (purpose == MemberConnection && null outgoing) = QueuesUnknown
    | otherwise = QueuesAllowed
  where
    unauthorized = not . configuredSmpServer cfg

data Route = Route QueueUse AgentConnId

-- Query the local stores only. Release the chat transaction before inspecting
-- the agent, and compare the scoped route IDs again before granting access.
-- Concurrent queue rotation remains subject to the transport allowlist.
knownGroupQueues :: Config -> ChatController -> Int64 -> IO QueuePolicy
knownGroupQueues cfg cc@ChatController{currentUser} gid = do
    active <- readTVarIO currentUser
    case active of
        Nothing -> pure QueuesUnknown
        Just User{userId} -> do
            result <- timeout 5000000 $ inspect userId
            pure $ maybe QueuesUnknown id result
  where
    budget = cfgMaxGroupConnections cfg
    -- SQL can stop after the overflow row; sort only this bounded result.
    snapshot uid = withTransaction (chatStore cc) $ \db ->
        sort <$> (DB.query db routeQuery (uid, gid, budget + 2) :: IO [(Int, Maybe AgentConnId)])
    inspect uid = do
        first <- snapshot uid
        case first of
            (anchor, Nothing) : rows
                | anchor `elem` [0, 1] && length rows <= budget
                , Just routes <- traverse route rows
                , anchor == 0 || any isMember routes -> do
                    policy <- verify routes
                    if policy /= QueuesAllowed
                        then pure policy
                        else do
                            lastRead <- snapshot uid
                            pure $ if first == lastRead then QueuesAllowed else QueuesUnknown
            _ -> pure QueuesUnknown
    route (2, Just ident) = Just $ Route MemberConnection ident
    route (3, Just ident) = Just $ Route GroupListener ident
    route _ = Nothing
    isMember (Route purpose _) = purpose == MemberConnection
    verify [] = pure QueuesAllowed
    verify (Route purpose (AgentConnId conn) : rs) = do
        result <- runExceptT $ getConnectionServers (smpAgent cc) conn
        case result of
            Left _ -> pure QueuesUnknown
            Right stats -> case classifyQueues cfg purpose (map rcvServer $ rcvQueuesInfo stats) (map sndServer $ sndQueuesInfo stats) of
                QueuesAllowed -> verify rs
                denied -> pure denied

-- The anchor distinguishes a scoped creator-only group (which can create its
-- first link) from a missing group or an imported membership without a host.
-- Live connections of former members are also checked until locally deleted.
routeQuery :: Query
routeQuery =
    "WITH target AS (SELECT g.user_id,g.group_id FROM groups g JOIN users u ON u.user_id=g.user_id \
    \ WHERE u.active_user=1 AND g.user_id=? AND g.group_id=?) \
    \ SELECT CASE WHEN own.member_status='creator' THEN 0 ELSE 1 END,NULL FROM target t \
    \ JOIN group_members own ON own.user_id=t.user_id AND own.group_id=t.group_id AND own.member_category='user' \
    \ UNION ALL SELECT 2,c.agent_conn_id FROM target t \
    \ JOIN group_members m ON m.user_id=t.user_id AND m.group_id=t.group_id AND m.member_category<>'user' \
    \ LEFT JOIN connections c ON c.user_id=t.user_id AND c.group_member_id=m.group_member_id \
    \ AND c.conn_type='member' AND c.conn_status<>'deleted' \
    \ WHERE c.connection_id IS NOT NULL OR m.member_status NOT IN ('rejected','removed','left','deleted') \
    \ UNION ALL SELECT 3,c.agent_conn_id FROM target t \
    \ JOIN user_contact_links l ON l.user_id=t.user_id AND l.group_id=t.group_id \
    \ LEFT JOIN connections c ON c.user_id=t.user_id AND c.user_contact_link_id=l.user_contact_link_id \
    \ AND c.conn_type='user_contact' AND c.conn_status<>'deleted' \
    \ LIMIT ?"
