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
module Ianus.RateLimit (Limiter, newLimiter, admit, advance, SourceWindow, emptyWindow, admitSource, enqueuePublic, QueueResult (..), tryEnqueuePublic) where

import Control.Concurrent.MVar
import Control.Concurrent.STM (STM, TBQueue, TVar, isFullTBQueue, readTVar, writeTBQueue, writeTVar)
import Control.Monad (void)
import Data.Map.Strict qualified as Map
import Data.Sequence (Seq, (|>))
import Data.Sequence qualified as Seq
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)

data Limiter = Limiter Int (MVar (Seq Word64))

newLimiter :: Int -> IO Limiter
newLimiter limit = Limiter limit <$> newMVar Seq.empty

-- Callers must supply nondecreasing monotonic nanoseconds. Unsigned
-- subtraction and prefix eviction both rely on that ordering. A timestamp
-- exactly one minute old no longer occupies a slot.
advance :: Int -> Word64 -> Seq Word64 -> (Seq Word64, Bool)
advance limit now entries
    | Seq.length active >= limit = (active, False)
    | otherwise = (active |> now, True)
  where
    active = Seq.dropWhileL (\stamp -> now - stamp >= 60000000000) entries

admit :: Limiter -> IO Bool
admit (Limiter limit entries) = modifyMVar entries $ \previous -> do
    now <- getMonotonicTimeNSec
    pure $! advance limit now previous

-- Only accepted attempts occupy memory. Evict in time order so rotating
-- through unknown senders cannot grow the map beyond the global budget.
data SourceWindow k = SourceWindow !(Seq (Word64, k)) !(Map.Map k Int)

emptyWindow :: SourceWindow k
emptyWindow = SourceWindow Seq.empty Map.empty

admitSource :: (Ord k) => Int -> Int -> Word64 -> k -> SourceWindow k -> (SourceWindow k, Bool)
admitSource total perSource now key = expire
  where
    expire (SourceWindow times counts) = case Seq.viewl times of
        (stamp, old) Seq.:< rest
            | now - stamp >= 60000000000 ->
                expire $ SourceWindow rest (Map.update decrement old counts)
        _
            | Seq.length times >= total || Map.findWithDefault 0 key counts >= perSource ->
                (SourceWindow times counts, False)
            | otherwise -> (SourceWindow (times |> (now, key)) (Map.insertWith (+) key 1 counts), True)
    decrement n = if n <= 1 then Nothing else Just (n - 1)

-- The budget is spent even if the worker queue is full. Never use a
-- blocking queue write here: it would stall the upstream event reader.
enqueuePublic :: (Ord k) => Int -> Int -> Word64 -> k -> TVar (SourceWindow k) -> TBQueue a -> a -> STM ()
enqueuePublic total perSource now key window queue request =
    void $ tryEnqueuePublic total perSource now key window queue request

data QueueResult = Queued | RateLimited | QueueFull deriving (Eq)

-- Contact uses the result to commit the group member charge in this same
-- transaction. A full queue spends both budgets. A rate denial spends
-- neither, even when the member check alone would have admitted the item.
tryEnqueuePublic :: (Ord k) => Int -> Int -> Word64 -> k -> TVar (SourceWindow k) -> TBQueue a -> a -> STM QueueResult
tryEnqueuePublic total perSource now key window queue request = do
    previous <- readTVar window
    let (updated, permitted) = admitSource total perSource now key previous
    writeTVar window $! updated
    if permitted
        then do
            full <- isFullTBQueue queue
            if full then pure QueueFull else writeTBQueue queue request >> pure Queued
        else pure RateLimited
