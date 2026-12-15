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

module Ianus.Public.QR (qrRows, chatQR) where

import qualified Codec.QRCode as QR
import Control.Monad (guard)
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE

-- Return the matrix shared with the CLI, including four white modules
-- on every edge. Even an all-numeric QR symbol holds fewer than 8192
-- characters, so reject larger control replies before segmentation.
qrRows :: T.Text -> Maybe (Int, [[Bool]])
qrRows address
    | T.length address > 8192 = Nothing
    | otherwise = do
        qr <- QR.encodeText (QR.defaultQRCodeOptions QR.M) QR.Utf8WithoutECI (T.unpack address)
        let width = QR.qrImageSize qr + 8
            quiet = replicate 4 False
            border = replicate 4 (replicate width False)
            rows = border ++ map (\row -> quiet ++ row ++ quiet) (QR.toMatrix True False qr :: [[Bool]]) ++ border
        pure (width, rows)

-- Two vertical modules per character cell. Pad the odd final row with
-- white. Blank braille cells at the margins preserve the quiet zone when
-- clients trim ordinary leading or trailing whitespace. Fall back to the
-- original URI when the entire symbol cannot fit in a single message.
chatQR :: T.Text -> Maybe T.Text
chatQR uri = do
    guard (not (T.null uri) && T.length uri <= 4096)
    (width, rows) <- qrRows uri
    let render [] = []
        render [top] = render [top, replicate width False]
        render (top : bottom : rest) =
            let line = T.pack (zipWith cell top bottom)
             in ("\x2800" <> line <> "\x2800") : render rest
        cell True True = '█'
        cell True False = '▀'
        cell False True = '▄'
        cell False False = ' '
        result = T.intercalate "\n" (render rows)
    guard (B.length (TE.encodeUtf8 result) <= 4096)
    pure result
