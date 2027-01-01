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

module PersonalitySpec (personalityTests) where

import Control.Concurrent.Async (replicateConcurrently)
import Control.Concurrent.STM (atomically)
import Control.Monad (forM_, replicateM, unless)
import Data.Either (isLeft)
import Data.List (nub)
import Data.Text qualified as T
import Data.Text.IO qualified as Text
import Data.Word (Word64)
import Ianus.Config (cfgPersonality, groupCommandEnabled, parseConfig)
import Ianus.Database (backendTemplate)
import Ianus.Personality

seconds :: Word64 -> Word64
seconds n = n * 1000000000

check :: String -> Bool -> IO ()
check label ok = unless ok $ fail label

personalityTests :: IO ()
personalityTests = do
    let cfg = defaultPersonalityConfig
        first = GroupMention 7 11
        second = GroupMention 7 12
        another = GroupMention 8 11
        reserve state policy ticks actor = atomically $ admitMention state policy ticks actor
    check "Latin catalog size and uniqueness" $ length phrases >= 100 && nub phrases == phrases
    check "Latin catalog contains standalone lines" $
        all (\line -> T.length line <= 160 && "." `T.isSuffixOf` line && not (T.any (`elem` ['*', '@', '\r', '\n']) line)) phrases
    template <- backendTemplate <$> Text.readFile "config/ianus.toml"
    let valid = T.replace "FINGERPRINT" (T.replicate 43 "A" <> "=") template
        parse = either fail pure . parseConfig
        (before, table) = T.breakOn "[personality]" valid
        (_, after) = T.breakOn "[administration]" table
    installed <- parse valid
    legacy <- parse (before <> after)
    check "installed and omitted personality defaults agree" $
        cfgPersonality installed == cfg && cfgPersonality legacy == cfg
    custom <-
        parse $
            before
                <> "[personality]\ndirect_mentions = true\ngroup_mentions = false\nrecent_phrases = 2\n"
                <> after
                <> "\n[group.commands.overrides.9]\npersonality = false\n"
    check "partial personality configuration keeps defaults" $
        cfgPersonality custom == cfg{groupMentions = False, directMentions = True, recentPhrases = 2}
    check "personality override does not disable commands" $
        not (groupCommandEnabled custom 9 "personality") && groupCommandEnabled custom 9 "link"
    forM_
        [ "enabled = 1"
        , "group_mentions = 'true'"
        , "direct_mentions = 0"
        , "recent_phrases = 0"
        , "recent_phrases = 65"
        , "user_cooldown_seconds = -1"
        , "group_cooldown_seconds = 0"
        , "global_window_seconds = 3601"
        , "group_window_seconds = 0"
        , "global_max_responses = 1001"
        , "group_max_responses = 101"
        , "unknown = true"
        ]
        $ \bad -> check "invalid personality setting" $ isLeft $ parseConfig $ before <> "[personality]\n" <> bad <> "\n" <> after

    disabled <- newPersonality
    check "disabled personality" . not =<< reserve disabled cfg{personalityEnabled = False} 0 first
    check "group mentions disabled" . not =<< reserve disabled cfg{groupMentions = False} 0 first
    check "direct mentions default off" . not =<< reserve disabled cfg 0 (DirectMention 7)
    check "direct opt-in" =<< reserve disabled cfg{directMentions = True} 0 (DirectMention 7)
    check "direct and group namespaces are distinct" =<< reserve disabled cfg 0 first
    check "invalid sender" . not =<< reserve disabled cfg 0 (GroupMention 9 0)

    concurrent <- newPersonality
    accepted <- replicateConcurrently 12 $ reserve concurrent cfg 0 first
    check "only one concurrent admission for the same member" $ length (filter id accepted) == 1
    check "independent member in a different group" =<< reserve concurrent cfg 0 another
    check "group cooldown" . not =<< reserve concurrent cfg (seconds 15 - 1) second
    check "group cooldown boundary" =<< reserve concurrent cfg (seconds 15) second
    check "member cooldown" . not =<< reserve concurrent cfg (seconds 60 - 1) first
    check "member cooldown boundary" =<< reserve concurrent cfg (seconds 60) first

    window <- newPersonality
    forM_ [0 .. 9] $ \n ->
        check "eligible mention in group window" =<< reserve window cfg (seconds $ 15 * n) (GroupMention 1 $ fromIntegral n + 1)
    check "group sliding maximum" . not =<< reserve window cfg (seconds 600 - 1) (GroupMention 1 11)
    check "group window expires independently" =<< reserve window cfg (seconds 600) (GroupMention 1 11)
    global <- newPersonality
    forM_ [1 .. 30] $ \gid -> check "global admission" =<< reserve global cfg 0 (GroupMention gid 1)
    check "global budget exhausted" . not =<< reserve global cfg (seconds 60 - 1) (GroupMention 31 1)
    check "global budget exact expiration" =<< reserve global cfg (seconds 60) (GroupMention 31 1)

    history <- newPersonality
    let draw actor = atomically $ choosePhraseWith history cfg actor 0
    check "unreserved room stays silent" . T.null =<< draw first
    check "reserve history" =<< reserve history cfg 0 first
    check "reserve independent history" =<< reserve history cfg 0 another
    samples <- replicateM 16 (draw first)
    check "constant draw still excludes 15 recent phrases" $ nub samples == samples
    check "signature and emphasis" $ all (\t -> "*" `T.isPrefixOf` t && ".*\n\n— IANUS" `T.isSuffixOf` t) samples
    separate <- draw another
    check "history is local to one group" $ take 1 samples == [separate]
    check "oldest choice returns after bounded history" . (== separate) =<< draw first
    atomically $ expireMentions history cfg (seconds 3600)
    check "inactive rooms are reclaimed" . T.null =<< draw first
    check "expired user can return" =<< reserve history cfg (seconds 3600) first
