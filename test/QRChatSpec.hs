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

module QRChatSpec (qrChatTests) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Ianus.CLI (qrRows)
import Ianus.Public.QR (chatQR)

qrChatTests :: IO ()
qrChatTests = do
    let sample = "disposable-fixture"
    case (qrRows sample, chatQR sample) of
        (Just (width, rows), Just body) -> do
            let linesOfBlocks = T.lines body
                framed line =
                    T.length line == width + 2
                        && T.isPrefixOf "\x2800" line
                        && T.isSuffixOf "\x2800" line
                -- Reverse the half-block encoding without calling the renderer
                -- again. Each cell represents two modules after removing the
                -- outer guards, including the final white padding row.
                unpack line =
                    let cells = T.unpack $ T.dropEnd 1 $ T.drop 1 line
                     in [map (\c -> c == '▀' || c == '█') cells, map (\c -> c == '▄' || c == '█') cells]
            unless (B.length (TE.encodeUtf8 body) <= 4096 && all framed linesOfBlocks) $
                fail "Chat QR exceeds one message or loses the whitespace guards."
            unless (concatMap unpack linesOfBlocks == rows ++ [replicate width False]) $
                fail "Chat QR lost modules or differs from the CLI quiet zone."
        _ -> fail "Cannot render a short disposable chat QR."
    unless (all ((== Nothing) . chatQR) ["", T.replicate 4097 "0", T.replicate 750 "x"]) $
        fail "Empty or oversized QR must fall back without sending partial rows."
