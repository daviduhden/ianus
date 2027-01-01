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

module Ianus.Brand (
    productName,
    productNameString,
    defaultBotName,
) where

import Data.Text (Text)

-- Keep the visible application and default bot names in one place.
-- The executable, package, modules, paths and wire identifiers remain ianus.
productName :: Text
productName = "IANUS"

productNameString :: String
productNameString = "IANUS"

defaultBotName :: Text
defaultBotName = productName
