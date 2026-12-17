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
import Control.Monad (forM_, unless)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Data.Map.Strict qualified as M
import Data.Set qualified as S
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time.Clock (UTCTime)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Protocol (Command)
import Ianus.Public.Catalog (Language, Permission)
import Ianus.Security (reject)
import Simplex.Chat.Types (AgentConnId)
import System.IO (IOMode (ReadMode), withBinaryFile)

-- A session belongs to one controller and local user. Peer keys include
-- the delivering connection so a replacement connection cannot inherit
-- a ticket, cursor or personal invitation reference.
data Peer = Direct !Int64 !AgentConnId | Member !Int64 !Int64 !AgentConnId deriving (Eq, Ord)
data Grant = Grant !AgentConnId !UTCTime ![Permission] !(S.Set Permission)
data Outcome = Acknowledgement !Text | NewAddress
data Ticket = Ticket !Word64 !Text !(IO () -> IO Outcome)
data Cursor = Cursor !Text ![Int64] !(Maybe Int64)
data Session = Session
    { serial :: MVar ()
    , endpoint :: TVar (Maybe (IO () -> Command -> IO Text))
    , grants :: TVar (M.Map Int64 Grant)
    , languages :: TVar (M.Map Peer Language)
    , tickets :: TVar (M.Map Peer Ticket)
    , cursors :: TVar (M.Map Peer Cursor)
    , owned :: TVar (M.Map Int64 (Peer, Text, AgentConnId))
    , recentGroups :: TVar (M.Map (Peer, Text) Word64)
    , sourceAttempts :: TVar (M.Map (Either Int64 Int64) Word64)
    , notices :: TVar (S.Set Permission)
    , sourceQueued :: TVar Bool
    , sourceBusy :: TVar Bool
    , sourceDenied :: TVar Int64
    , memberDenied :: TVar Int64
    , personalRevokes :: TVar Int64
    , personalFailures :: TVar Int64
    , audit :: TVar (M.Map (Permission, Bool) Int64)
    }

newSession :: IO Session
newSession = do
    lock <- newMVar ()
    atomically $ do
        handler <- newTVar Nothing
        permissions <- newTVar M.empty
        choices <- newTVar M.empty
        challenges <- newTVar M.empty
        pages <- newTVar M.empty
        invitations <- newTVar M.empty
        groups <- newTVar M.empty
        downloads <- newTVar M.empty
        events <- newTVar S.empty
        queued <- newTVar False
        busy <- newTVar False
        denied <- newTVar 0
        limited <- newTVar 0
        revoked <- newTVar 0
        failed <- newTVar 0
        counts <- newTVar M.empty
        pure
            Session
                { serial = lock
                , endpoint = handler
                , grants = permissions
                , languages = choices
                , tickets = challenges
                , cursors = pages
                , owned = invitations
                , recentGroups = groups
                , sourceAttempts = downloads
                , notices = events
                , sourceQueued = queued
                , sourceBusy = busy
                , sourceDenied = denied
                , memberDenied = limited
                , personalRevokes = revoked
                , personalFailures = failed
                , audit = counts
                }

incrementCount :: TVar Int64 -> STM ()
incrementCount counter = modifyTVar' counter $ \n -> if n == maxBound then n else n + 1

-- Fetch one extra live reference to decide whether to offer a next page.
-- Recheck ownership in STM before pruning a stale ID that may have been reused.
invitationPage :: Session -> Peer -> ([Int64] -> IO (M.Map Int64 AgentConnId)) -> [(Int64, Text, AgentConnId)] -> IO [Text]
invitationPage s peer lookupOrigins = collect 33
  where
    collect :: Int -> [(Int64, Text, AgentConnId)] -> IO [Text]
    collect 0 _ = pure []
    collect _ [] = pure []
    collect count candidates = do
        let (batch, rest) = splitAt 128 candidates
        pending <- lookupOrigins [n | (n, _, _) <- batch]
        visible <- atomically $ do
            refs <- readTVar (owned s)
            let current (n, ref, agent) = M.lookup n refs == Just (peer, ref, agent)
                live (n, _, agent) = M.lookup n pending == Just agent
                rows = filter current batch
            forM_ (filter (not . live) rows) $ \(n, _, _) -> modifyTVar' (owned s) (M.delete n)
            pure $ take count [ref | row@(_, ref, _) <- rows, live row]
        (visible ++) <$> collect (count - length visible) rest

-- Use this gate across IO that must not race with local grant changes.
-- STM protects individual state transitions, not a whole controller call.
serialized :: Session -> IO a -> IO a
serialized s action = withMVar (serial s) $ const action

-- Eviction follows key order. A ticket or reference can disappear under
-- load even if it was issued recently.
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

-- The one-minute deadline uses monotonic nanoseconds. The saved action receives
-- a fresh validation callback for the item carrying the confirmation code.
challenge :: Session -> Peer -> (IO () -> IO Outcome) -> IO Text
challenge s peer action = do
    code <- reference
    now <- getMonotonicTimeNSec
    atomically $ modifyTVar' (tickets s) $ boundedInsert 128 peer (Ticket (now + 60000000000) code action) . M.filter (\(Ticket end _ _) -> now < end)
    pure code

-- Any attempt by this peer consumes its ticket, even a wrong code. Remove
-- it in STM before running the action so an IO failure cannot re-arm it.
consume :: Session -> Peer -> Word64 -> Text -> STM (Maybe (IO () -> IO Outcome))
consume s peer now code = do
    pending <- readTVar (tickets s)
    modifyTVar' (tickets s) (M.delete peer)
    pure $ case M.lookup peer pending of
        Just (Ticket end expected run) | now < end && code == expected -> Just run
        _ -> Nothing

-- The single public worker sequences this read, action and write. The
-- ten-second interval starts when the action returns. For a source job
-- this can precede submission, so the timestamp is no delivery receipt.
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
