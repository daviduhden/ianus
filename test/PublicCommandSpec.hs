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

module PublicCommandSpec (publicCommandTests) where

import Control.Concurrent.MVar (newMVar, tryReadMVar, withMVar)
import Control.Concurrent.STM (atomically, newTBQueueIO, newTVarIO, tryReadTBQueue)
import Control.Exception (IOException, try)
import Control.Monad (unless)
import Data.Either (isLeft)
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.Set as Set
import qualified Data.Text as T
import Data.Time.Clock (addUTCTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Ianus.Contact (DeliveryOutcome (..), admissionAttempt, trackDelivery)
import Ianus.Public.Command (emptySubscriptionGate, expiredByOtherSubscription, freshPublicTimestamp, matchesPublicCommand, subscriptionAvailable, updateSubscriptions)
import Ianus.RateLimit (QueueResult (..), emptyWindow, tryEnqueuePublic)
import Simplex.Chat.Messages (ChatType (CTDirect, CTGroup, CTLocal))
import Simplex.Messaging.Agent.Protocol (SubscriptionStatus (SSActive, SSPending))

publicCommandTests :: IO ()
publicCommandTests = do
    let check label value = unless value $ fail label
        group = matchesPublicCommand CTGroup
        direct = matchesPublicCommand CTDirect
    check "public help contexts" $ all (\cmd -> direct cmd && group cmd) ["!help", "!ping", "!privacy"]
    check "no group admin IDs" $ all (not . group) ["!contacts list", "!group link 42", "!message recent 42", "!admin", "!address"]
    check "oversized commands rejected" $ not $ direct ("!message send 1 " <> T.replicate 2048 "界")
    check "group public command and legacy spelling" $ group "/link" && group "!link"
    check "direct command cannot request the group link" $ direct "!invite" && all (not . direct) ["/link", "!link"]
    check "group cannot mint individual invitations" $ not (group "!invite")
    check "command matching uses the entire case-sensitive body" $
        all (not . group) [" /link", "/link ", "/link\n", "/LINK", "/link 2", "/link!", "text /link", "／link"]
            && all (not . direct) ["!Invite", "!invite other", "!invite\n"]
    check "private notes cannot request either capability" $
        all (not . matchesPublicCommand CTLocal) ["/link", "!link", "!invite"]
    let start = posixSecondsToUTCTime 100
        at seconds = addUTCTime seconds start
        fresh = freshPublicTimestamp start
    check "offline delivery before startup is ignored even inside the age budget" $ not (fresh (at 5) (at (-1)))
    check "unambiguously live message survives queueing" $ fresh (at 62) (at 3)
    check "stale and future messages cannot trigger a command" $ not (fresh (at 63) (at 3)) && not (fresh (at 5) (at 6))
    check "reconnection invalidates a request still queued for dispatch" $ not (freshPublicTimestamp (at 7) (at 8) (at 6))
    let down = updateSubscriptions False SSPending [1, 2 :: Int] emptySubscriptionGate
        overlapping = updateSubscriptions True SSPending [1] down
        partial = updateSubscriptions False SSActive [1] overlapping
        recovered = updateSubscriptions True SSActive [1] partial
        flooded = updateSubscriptions False SSPending [1 .. 16385 :: Int] emptySubscriptionGate
    check "a reconnecting source cannot execute the SUB response before UP" $
        not (subscriptionAvailable 1 down) && subscriptionAvailable 3 down
    check "UP releases only the exact affected connection and relay" $
        not (subscriptionAvailable 1 partial) && subscriptionAvailable 1 recovered && not (subscriptionAvailable 2 recovered)
    check "subscription tracking overflow cannot forget a disconnection" $
        not (subscriptionAvailable 20000 flooded) && not (subscriptionAvailable 1 $ updateSubscriptions False SSActive [1] flooded)
    let other = updateSubscriptions False SSPending [2 :: Int] emptySubscriptionGate
        latest = Just (Set.singleton (2 :: Int))
        observed source = expiredByOtherSubscription source latest (at 7) (at 8)
    check "B reconnecting still expires A's queued command at the global boundary" $
        subscriptionAvailable 1 other
            && fresh (at 6) (at 5)
            && not (freshPublicTimestamp (at 7) (at 8) (at 5))
            && observed 1 (at 5)
    check "exclude the source's own event, age expiry and fresh items from the cross-connection count" $
        not (observed 2 (at 5))
            && not (observed 1 (at (-52)))
            && not (observed 1 (at 7))
            && not (expiredByOtherSubscription (1 :: Int) Nothing (at 7) (at 8) (at 5))

    queue <- newTBQueueIO 1
    window <- newTVarIO emptyWindow
    let enqueue key = atomically $ tryEnqueuePublic 2 1 0 key window queue key
    decisions <- mapM enqueue [1, 1, 2, 3 :: Int]
    original <- atomically $ tryReadTBQueue queue
    check "queue saturation spends the global budget and never replaces an accepted item" $
        decisions == [Queued, RateLimited, QueueFull, RateLimited] && original == Just 1

    let delivery prepare submit = do
            outcomes <- newIORef []
            calls <- newIORef (0 :: Int)
            let record () outcome = modifyIORef' outcomes (outcome :)
                attempt () = modifyIORef' calls (+ 1) >> submit
            result <- try (trackDelivery (pure ()) record (const prepare) attempt) :: IO (Either IOException ())
            (,,) (isLeft result) <$> readIORef calls <*> readIORef outcomes
    check "failed revalidation leaves an unsent reservation" . (== (True, 0, [Unsent]))
        =<< delivery (fail "expired") (pure ())
    check "lost acknowledgement has one uncertain submission and no retry" . (== (True, 1, [Uncertain]))
        =<< delivery (pure ()) (fail "lost acknowledgement")
    check "confirmed local submission is recorded once" . (== (False, 1, [Submitted]))
        =<< delivery (pure ()) (pure ())

    -- A zero budget deterministically takes the timeout branch without
    -- sleeping or starting another admission attempt.
    gate <- newMVar True
    started <- newIORef False
    failed <- try (withMVar gate $ const $ admissionAttempt 0 $ modifyIORef' started (const True)) :: IO (Either IOException ())
    released <- tryReadMVar gate
    ran <- readIORef started
    check "automatic admission timeout escapes the worker and releases the gate" $
        isLeft failed && released == Just True && not ran
