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

-- Only the controller and agent use this dialect. The link archive is local.
module Ianus.Database (
    Only (..),
    Query,
    postgres,
    identityBackend,
    backendTemplate,
    invitationIdentity,
    invitationBytes,
) where

import Data.Text (Text)
import qualified Data.Text as T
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
invitationIdentity, invitationBytes :: Query
#if defined(dbPostgres)
postgres = True
identityBackend = "postgresql"
invitationIdentity = "upper(encode(r.agent_invitation_id, 'hex'))"
invitationBytes = "inv_queue_info"
#else
postgres = False
identityBackend = "sqlite"
invitationIdentity = "hex(r.agent_invitation_id)"
invitationBytes = "CAST(inv_queue_info AS BLOB)"
#endif

-- The CLI embeds the SQLite template at compile time. The exact spelling
-- of its encryption assignment is also the PostgreSQL insertion point.
backendTemplate :: Text -> Text
backendTemplate
    | postgres = T.replace "encrypted = true" "backend = \"postgresql\"\nencrypted = false"
    | otherwise = id
