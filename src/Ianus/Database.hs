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
{-# LANGUAGE CPP #-}
{-# LANGUAGE OverloadedStrings #-}

-- The controller, agent and link registry share the compiled backend.
module Ianus.Database (
    Only (..),
    Query,
    postgres,
    identityBackend,
    backendTemplate,
    invitationIdentity,
    invitationBytes,
    invitationLength,
) where

import Data.Text (Text)
import Data.Text qualified as T
#if defined(dbPostgres)
import Database.PostgreSQL.Simple (Only (..), Query)
#else
import Database.SQLite.Simple (Only (..), Query)
#endif

postgres :: Bool
identityBackend :: Text
-- Pending request comparisons need the same uppercase hex identity on
-- both backends. Queue inspection instead needs the original encoded bytes.
-- These fragments are fixed SQL, independent of request parameters.
invitationIdentity, invitationBytes, invitationLength :: Query
#if defined(dbPostgres)
postgres = True
identityBackend = "postgresql"
invitationIdentity = "upper(encode(r.agent_invitation_id, 'hex'))"
invitationBytes = "inv_queue_info"
invitationLength = "octet_length(inv_queue_info)"
#else
postgres = False
identityBackend = "sqlite"
invitationIdentity = "hex(r.agent_invitation_id)"
invitationBytes = "CAST(inv_queue_info AS BLOB)"
invitationLength = "length(CAST(inv_queue_info AS BLOB))"
#endif

-- Rewrite only storage keys in the embedded template. Comments, profile
-- text and assignments in other sections must survive verbatim.
backendTemplate :: Text -> Text
backendTemplate
    | postgres = T.unlines . render False . T.lines
    | otherwise = id
  where
    render _ [] = []
    render inside (line : rest)
        | stripped == "[storage]" = line : render True rest
        | "[" `T.isPrefixOf` stripped = line : render False rest
        | inside && key == "encrypted" = "backend = \"postgresql\"" : "encrypted = false" : render True rest
        | inside && key == "backend" = render True rest
        | otherwise = line : render inside rest
      where
        stripped = T.strip line
        key = T.strip (T.takeWhile (/= '=') line)
