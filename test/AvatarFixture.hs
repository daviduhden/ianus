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
module AvatarFixture (header, metadata, pixels) where

import qualified Data.ByteString as B

header, metadata, pixels :: B.ByteString
-- A 1x1 RGBA PNG, with an optional ancillary tEXt chunk. Both files
-- decode to the same pixel; the public image should contain no annotation.
header =
    B.pack
        [ 0x89
        , 0x50
        , 0x4e
        , 0x47
        , 0x0d
        , 0x0a
        , 0x1a
        , 0x0a
        , 0x00
        , 0x00
        , 0x00
        , 0x0d
        , 0x49
        , 0x48
        , 0x44
        , 0x52
        , 0x00
        , 0x00
        , 0x00
        , 0x01
        , 0x00
        , 0x00
        , 0x00
        , 0x01
        , 0x08
        , 0x06
        , 0x00
        , 0x00
        , 0x00
        , 0x1f
        , 0x15
        , 0xc4
        , 0x89
        ]
metadata =
    B.pack
        [ 0x00
        , 0x00
        , 0x00
        , 0x22
        , 0x74
        , 0x45
        , 0x58
        , 0x74
        , 0x43
        , 0x6f
        , 0x6d
        , 0x6d
        , 0x65
        , 0x6e
        , 0x74
        , 0x00
        , 0x70
        , 0x72
        , 0x69
        , 0x76
        , 0x61
        , 0x74
        , 0x65
        , 0x20
        , 0x66
        , 0x69
        , 0x78
        , 0x74
        , 0x75
        , 0x72
        , 0x65
        , 0x20
        , 0x61
        , 0x6e
        , 0x6e
        , 0x6f
        , 0x74
        , 0x61
        , 0x74
        , 0x69
        , 0x6f
        , 0x6e
        , 0x60
        , 0xe4
        , 0x34
        , 0x76
        ]
pixels =
    B.pack
        [ 0x00
        , 0x00
        , 0x00
        , 0x0d
        , 0x49
        , 0x44
        , 0x41
        , 0x54
        , 0x78
        , 0x9c
        , 0x63
        , 0x10
        , 0x34
        , 0x0e
        , 0x6d
        , 0x00
        , 0x00
        , 0x02
        , 0x0c
        , 0x01
        , 0x1a
        , 0xee
        , 0x11
        , 0x08
        , 0x42
        , 0x00
        , 0x00
        , 0x00
        , 0x00
        , 0x49
        , 0x45
        , 0x4e
        , 0x44
        , 0xae
        , 0x42
        , 0x60
        , 0x82
        ]
