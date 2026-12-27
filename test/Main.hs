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

module Main (main) where

import CommandParitySpec (commandParityTests)
import ConfigSpec qualified
import Control.Monad (unless)
import Data.Aeson (eitherDecodeStrict')
import Data.ByteString qualified as B
import Data.Either (isLeft, isRight)
import Data.Fixed (Pico)
import Data.Sequence qualified as Seq
import Data.Text qualified as T
import Data.Time (UTCTime)
import Data.Word (Word64)
import Ianus.Protocol (Command (SendText), encodeRequest, parseCommand)
import Ianus.Public.Command (groupRequest)
import Ianus.RateLimit (admitSource, advance, emptyWindow)
import LocalSpec (localTests)
import LoggingSpec (loggingTests)
import PersonalitySpec (personalityTests)
import ProfileSpec (profileTests)
import PublicCommandSpec (publicCommandTests)
import QRChatSpec (qrChatTests)
import RetrySpec (retryTests)
import SessionSpec (sessionTests)
import SourceSpec (sourceTests)
import StoreSpec (storeTests)
import System.Exit (exitFailure)
import Test.QuickCheck

-- Compare the bounded queue against an independent list model, including
-- repeated timestamps, exactly one-minute gaps and idle periods.
propAdmissions :: Positive Int -> [NonNegative Int] -> Bool
propAdmissions (Positive rawLimit) deltas =
    go Seq.empty [] (scanl (+) 0 (map nanos deltas))
  where
    limit = 1 + rawLimit `mod` 32
    nanos (NonNegative n) = fromIntegral (n `mod` 62) * 1000000000 :: Word64
    go _ _ [] = True
    go actual prior (t : ts) =
        let recent = filter (\s -> t - s < 60000000000) prior
            expected = length recent < limit
            next = if expected then recent ++ [t] else recent
            (updated, accepted) = advance limit t actual
         in accepted == expected && updated == Seq.fromList next && go updated next ts

-- Compare per-conversation and global decisions with an independent log.
-- Rejected attempts must not extend another conversation's window.
propPublicWindow :: Positive Int -> Positive Int -> [(NonNegative Int, Int)] -> Bool
propPublicWindow (Positive globalRaw) (Positive localRaw) = go 0 emptyWindow []
  where
    global = 1 + globalRaw `mod` 32
    local = 1 + localRaw `mod` 8
    go _ _ _ [] = True
    go previous window history ((NonNegative delta, source) : rest) =
        let now = previous + fromIntegral (delta `mod` 11) * 1000000000
            key = source `mod` 9
            active = filter (\(stamp, _) -> now - stamp < 60000000000) history
            expected = length active < global && length (filter ((== key) . snd) active) < local
            (updated, permitted) = admitSource global local now key window
            accepted = if expected then (now, key) : active else active
         in permitted == expected && go now updated accepted rest

-- A syntactically valid command on another line must never authorize
-- a reply to the entire message, regardless of Unicode in the first line.
propGroupLine :: String -> Bool
propGroupLine input = groupRequest (T.pack input <> "\n/link") == Nothing

-- A byte cut can fall inside an identifier, a UTF-8 character or the
-- declared length. No strict prefix may become a different valid send.
propSendFrame :: Positive Int -> NonNegative Int -> String -> Bool
propSendFrame (Positive recipient) (NonNegative offset) source =
    let cmd = SendText (fromIntegral recipient) (T.pack $ take 4096 source)
        frame = encodeRequest cmd
        cut = offset `mod` B.length frame
     in parseCommand frame == Just cmd && parseCommand (B.take cut frame) == Nothing

-- Exercise the fork's bounded numeric conversion with small boundary
-- values. Invalid input must be rejected before the conversion to Pico.
checkJSONBounds :: IO ()
checkJSONBounds = do
    let decodeNumber :: B.ByteString -> Either String Pico
        decodeNumber = eitherDecodeStrict'
        rejected = isLeft . decodeNumber
        decodeTime :: B.ByteString -> Either String UTCTime
        decodeTime = eitherDecodeStrict'
    unless
        ( decodeNumber "1.25" == Right 1.25
            && all rejected ["1e1025", "1e-1025"]
        )
        $ fail "The JSON fixed-point decoder did not enforce signed exponent bounds."
    unless
        ( isRight (decodeTime "\"2025-01-01T12:00:00Z\"")
            && isLeft (decodeTime "\"1234567890123456-01-01T12:00:00Z\"")
        )
        $ fail "The JSON timestamp decoder did not enforce the year limit."

main :: IO ()
main = do
    checkJSONBounds
    ConfigSpec.run
    localTests
    loggingTests
    personalityTests
    sourceTests
    profileTests
    publicCommandTests
    commandParityTests
    qrChatTests
    sessionTests
    storeTests
    retryTests
    -- Printing a counterexample alone would let the test executable exit
    -- successfully. Propagate the combined result to the process status.
    result <- quickCheckWithResult stdArgs{maxSuccess = 500} propAdmissions
    public <- quickCheckWithResult stdArgs{maxSuccess = 500} propPublicWindow
    framing <- quickCheckWithResult stdArgs{maxSuccess = 500} propSendFrame
    singleLine <- quickCheckWithResult stdArgs{maxSuccess = 500} propGroupLine
    unless (isSuccess result && isSuccess public && isSuccess framing && isSuccess singleLine) exitFailure
