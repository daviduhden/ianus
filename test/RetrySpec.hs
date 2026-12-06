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
module RetrySpec (retryTests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (asyncThreadId, withAsync)
import Control.Concurrent.STM (atomically, newEmptyTMVarIO, newTMVarIO, takeTMVar, tryTakeTMVar)
import Control.Monad (unless, when)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import GHC.Conc.Sync (BlockReason (BlockedOnSTM), ThreadStatus (ThreadBlocked), threadStatus)
import Simplex.Messaging.Agent.RetryInterval (
    RetryInterval (RetryInterval),
    RetryInterval2 (RetryInterval2),
    RetryIntervalMode (RIFast),
    withRetryLock2,
 )
import System.Timeout (timeout)

retryTests :: IO ()
retryTests = do
    -- An externally signalled retry should complete immediately even with a
    -- long configured timeout, and consume the notification exactly once.
    let minute = RetryInterval 60000000 0 60000000
    lock <- newTMVarIO ()
    passes <- newIORef (0 :: Int)
    result <- timeout 2000000 $ withRetryLock2 (RetryInterval2 minute minute) lock $ \_ again -> do
        first <- atomicModifyIORef' passes $ \n -> (n + 1, n == 0)
        when first $ again RIFast
    count <- readIORef passes
    token <- atomically $ tryTakeTMVar lock
    unless (result == Just () && count == 2 && token == Nothing) $
        fail "An early queue wake lost or duplicated a retry."

    -- Observe the old worker inside its STM wait before cancelling it. A
    -- detached timeout from that worker would signal the replacement's lock.
    let interval = RetryInterval 500000 0 500000
    shared <- newEmptyTMVarIO
    withAsync (withRetryLock2 (RetryInterval2 interval interval) shared $ \_ again -> again RIFast) $ \worker -> do
        let blocked = do
                status <- threadStatus (asyncThreadId worker)
                case status of
                    ThreadBlocked BlockedOnSTM -> pure ()
                    _ -> threadDelay 1000 >> blocked
        waiting <- timeout 2000000 blocked
        unless (waiting == Just ()) $ fail "The queue retry never reached its lock wait."
    stale <- timeout 1000000 (atomically $ takeTMVar shared)
    unless (stale == Nothing) $
        fail "A cancelled retry worker signalled a later worker's lock."
