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

import Control.Monad (unless)
import Data.Time.Clock (addUTCTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Ianus.Contact (emptySubscriptionGate, freshPublicTimestamp, matchesPublicCommand, subscriptionAvailable, updateSubscriptions)
import Simplex.Chat.Messages (ChatType (CTDirect, CTGroup, CTLocal))
import Simplex.Messaging.Agent.Protocol (SubscriptionStatus (SSActive, SSPending))

publicCommandTests :: IO ()
publicCommandTests = do
    let check label value = unless value $ fail label
        group = matchesPublicCommand CTGroup
        direct = matchesPublicCommand CTDirect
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
