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
module ProfileSpec (profileTests) where

import AvatarFixture (header, metadata, pixels)
import Control.Exception (bracket, try)
import Control.Monad (unless)
import qualified Data.ByteString as B
import Ianus.Profile (loadAvatar)
import Ianus.Security (AdminError (..))
import Simplex.Chat.Types (ImageData)
import System.Directory (copyFile, removeDirectoryRecursive)
import System.FilePath ((</>))
import System.Posix.Files (createNamedPipe, createSymbolicLink, setFileMode)
import System.Posix.Temp (mkdtemp)

profileTests :: IO ()
profileTests = bracket (mkdtemp "/tmp/ianus-avatar-") removeDirectoryRecursive $ \dir -> do
    let plain = dir </> "photo.png"
        annotated = dir </> "annotated.PNG"
        link = dir </> "selected.png"
        fifo = dir </> "pipe.jpg"
        large = dir </> "large.jpg"
        refused label path = do
            result <- try (loadAvatar path) :: IO (Either AdminError ImageData)
            case result of
                Left _ -> pure ()
                Right _ -> fail label
    let bundled = dir </> "default.png"
    copyFile "config/profile.png" bundled
    setFileMode bundled 0o600
    _ <- loadAvatar bundled
    B.writeFile plain (header <> pixels)
    B.writeFile annotated (header <> metadata <> pixels)
    setFileMode plain 0o600
    setFileMode annotated 0o600
    createSymbolicLink plain link
    expected <- loadAvatar plain
    linked <- loadAvatar link
    sanitized <- loadAvatar annotated
    unless (expected == linked && expected == sanitized) $
        fail "Avatar metadata or the selected pathname changed the output."
    let jpeg = dir </> "photo.jpg"
        tagged = dir </> "photo-with-gps.jpeg"
        -- Baseline 1x1 grey image. One zero DC coefficient and end-of-block
        -- use the two one-symbol Huffman tables.
        start = B.pack [0xff, 0xd8]
        quant = B.pack [0xff, 0xdb, 0, 67, 0] <> B.replicate 64 1
        frame = B.pack [0xff, 0xc0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0]
        codes = B.singleton 1 <> B.replicate 15 0 <> B.singleton 0
        tables = B.pack [0xff, 0xc4, 0, 38, 0] <> codes <> B.singleton 0x10 <> codes
        scan = B.pack [0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0, 0x3f, 0xff, 0xd9]
        raster = quant <> frame <> tables <> scan
        -- Little-endian TIFF. IFD0 links to a GPS IFD holding latitude
        -- reference N and a latitude of 37 degrees.
        exif =
            B.pack
                [ 69
                , 120
                , 105
                , 102
                , 0
                , 0
                , 73
                , 73
                , 42
                , 0
                , 8
                , 0
                , 0
                , 0
                , 1
                , 0
                , 0x25
                , 0x88
                , 4
                , 0
                , 1
                , 0
                , 0
                , 0
                , 26
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 2
                , 0
                , 1
                , 0
                , 2
                , 0
                , 2
                , 0
                , 0
                , 0
                , 78
                , 0
                , 0
                , 0
                , 2
                , 0
                , 5
                , 0
                , 3
                , 0
                , 0
                , 0
                , 56
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 37
                , 0
                , 0
                , 0
                , 1
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 1
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 0
                , 1
                , 0
                , 0
                , 0
                ]
        app1 = B.pack [0xff, 0xe1, 0, fromIntegral (2 + B.length exif)] <> exif
    -- Keep the encoded raster identical. Only the second file carries the
    -- APP1 metadata, so both public images should compare equal.
    B.writeFile jpeg (start <> raster)
    B.writeFile tagged (start <> app1 <> raster)
    setFileMode jpeg 0o600
    setFileMode tagged 0o600
    plainJpeg <- loadAvatar jpeg
    cleanJpeg <- loadAvatar tagged
    unless (plainJpeg == cleanJpeg) $ fail "GPS metadata changed the public JPEG."
    setFileMode plain 0o666
    refused "World-writable avatar was accepted" link
    createNamedPipe fifo 0o600
    refused "Avatar FIFO was accepted" fifo
    let oversized = dir </> "wide.png"
        bad = dir </> "corrupt.png"
        mismatch = dir </> "wrong.jpeg"
        -- Set the IHDR width to 2049 with a matching CRC. The original pixel
        -- stream is too short for that width, so check the specific header error.
        wideHeader =
            B.take 16 header
                <> B.pack [0, 0, 8, 1]
                <> B.take 9 (B.drop 20 header)
                <> B.pack [165, 214, 37, 204]
    B.writeFile oversized (wideHeader <> pixels)
    setFileMode oversized 0o600
    dimensionResult <- try (loadAvatar oversized) :: IO (Either AdminError ImageData)
    case dimensionResult of
        Left (AdminError "Profile image dimensions must be in the range 1 to 2048 pixels per side.") -> pure ()
        _ -> fail "Oversized dimensions reached pixel decoding."
    B.writeFile bad (B.take 20 header)
    setFileMode bad 0o600
    refused "Truncated PNG was accepted" bad
    B.writeFile mismatch (header <> pixels)
    setFileMode mismatch 0o600
    refused "PNG with JPEG extension was accepted" mismatch
    B.writeFile large (B.replicate (3 * 1024 * 1024 + 1) 0)
    setFileMode large 0o600
    result <- try (loadAvatar large) :: IO (Either AdminError ImageData)
    case result of
        Left (AdminError "Input exceeds its size limit.") -> pure ()
        _ -> fail "Oversized avatar reached the decoder."
