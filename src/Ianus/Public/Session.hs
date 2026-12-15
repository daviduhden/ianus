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

module Ianus.Public.Session where

import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Monad (unless)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time.Clock (UTCTime)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Protocol (Command)
import Ianus.Public.Catalog (Language, Permission)
import Ianus.Security (reject)
import Simplex.Chat.Types (AgentConnId)
import System.IO (IOMode (ReadMode), withBinaryFile)

-- One session belongs to exactly one controller and local user.
data Peer = Direct !Int64 !AgentConnId | Member !Int64 !Int64 !AgentConnId deriving (Eq, Ord)
data Grant = Grant !AgentConnId !UTCTime ![Permission] !(S.Set Permission)
data Outcome = Acknowledgement !Text | NewAddress
data Ticket = Ticket !Word64 !Text !(IO () -> IO Outcome)
data Cursor = Cursor !Text ![Int64] !(Maybe Int64)
data Session = Session
    { serial :: MVar ()
    , endpoint :: TVar (Maybe (Command -> IO Text))
    , grants :: TVar (M.Map Int64 Grant)
    , languages :: TVar (M.Map Peer Language)
    , tickets :: TVar (M.Map Peer Ticket)
    , cursors :: TVar (M.Map Peer Cursor)
    , owned :: TVar (M.Map Int64 (Peer, Text, AgentConnId))
    , recentGroups :: TVar (M.Map (Peer, Text) Word64)
    , sourceAttempts :: TVar (M.Map (Either Int64 Int64) Word64)
    , notices :: TVar (S.Set Permission)
    , audit :: TVar (M.Map (Permission, Bool) Int64)
    }

newSession :: IO Session
newSession = do
    lock <- newMVar ()
    atomically $ Session lock <$> newTVar Nothing <*> newTVar M.empty <*> newTVar M.empty <*> newTVar M.empty <*> newTVar M.empty <*> newTVar M.empty <*> newTVar M.empty <*> newTVar M.empty <*> newTVar S.empty <*> newTVar M.empty

serialized :: Session -> IO a -> IO a
serialized s action = withMVar (serial s) $ const action

boundedInsert :: (Ord k) => Int -> k -> v -> M.Map k v -> M.Map k v
boundedInsert limit key value m
    | M.member key m || M.size m < limit = M.insert key value m
    | otherwise = M.insert key value (M.deleteMin m)

reference :: IO Text
reference = withBinaryFile "/dev/urandom" ReadMode $ \h -> do
    bytes <- B.hGet h 10
    unless (B.length bytes == 10) $ reject "No confirmation entropy."
    let digit i = "0123456789abcdef" !! fromIntegral i
    pure $ T.pack $ concatMap (\b -> [digit (b `div` 16), digit (b `mod` 16)]) (B.unpack bytes)

cancel :: Session -> Peer -> STM ()
cancel s peer = do
    modifyTVar' (tickets s) (M.delete peer)
    modifyTVar' (cursors s) (M.delete peer)

clearOperator :: Session -> Int64 -> STM ()
clearOperator s cid = do
    let other (Direct n _) = n /= cid
        other _ = True
    modifyTVar' (grants s) (M.delete cid)
    modifyTVar' (tickets s) (M.filterWithKey (\k _ -> other k))
    modifyTVar' (cursors s) (M.filterWithKey (\k _ -> other k))

challenge :: Session -> Peer -> (IO () -> IO Outcome) -> IO Text
challenge s peer action = do
    code <- reference
    now <- getMonotonicTimeNSec
    atomically $ modifyTVar' (tickets s) $ boundedInsert 128 peer (Ticket (now + 60000000000) code action) . M.filter (\(Ticket end _ _) -> now < end)
    pure code

-- Consume before execution so failure cannot re-arm an operation.
consume :: Session -> Peer -> Word64 -> Text -> STM (Maybe (IO () -> IO Outcome))
consume s peer now code = do
    pending <- readTVar (tickets s)
    modifyTVar' (tickets s) (M.delete peer)
    pure $ case M.lookup peer pending of
        Just (Ticket end expected run) | now < end && code == expected -> Just run
        _ -> Nothing

-- The worker is single threaded. Suppress duplicate group replies from the
-- same member without letting a member suppress another member's request.
quietGroup :: Session -> Peer -> Text -> IO () -> IO ()
quietGroup s peer kind send = do
    now <- getMonotonicTimeNSec
    let key = (peer, kind)
    previous <- M.lookup key <$> readTVarIO (recentGroups s)
    unless (maybe False (\t -> now - t < 10000000000) previous) $ do
        send
        finished <- getMonotonicTimeNSec
        atomically $ modifyTVar' (recentGroups s) $ boundedInsert 1024 key finished

-- Charge failures too. A group shares its budget across members, and a
-- contact keeps its cooldown through connection changes. At most six
-- conversations can enter this thirty-minute window.
reserveSource :: Session -> Word64 -> Peer -> STM Bool
reserveSource s now peer = do
    previous <- readTVar (sourceAttempts s)
    let minute = 60000000000
        active = M.filter (\t -> now - t < 30 * minute) previous
        key = case peer of
            Direct cid _ -> Left cid
            Member gid _ _ -> Right gid
        allowed = M.notMember key active && all (\t -> now - t >= 5 * minute) active
    writeTVar (sourceAttempts s) $! if allowed then M.insert key now active else active
    pure allowed
