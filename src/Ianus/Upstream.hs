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

-- Keep the small source-level differences between SimpleX API generations in
-- one module. scripts/prepare-sources.sh selects the matching CPP flags from
-- the verified upstream pair.
module Ianus.Upstream (
    encodeBytes,
    encodeLegacyServer,
    toDBOptsForIanus,
    openMemoryStore,
) where

import Data.ByteString (ByteString)
import Simplex.Chat.Options.DB (ChatDbOpts, toDBOpts)
import Simplex.Messaging.Agent.Store.Interface (DBOpts)
import Simplex.Messaging.Encoding.String (StrEncoding)
#if defined(upstreamBuilder)
import Simplex.Messaging.Encoding.String (buildBytes, strEncodeBytes)
#else
import Simplex.Messaging.Encoding.String (strEncode)
#endif
import Simplex.Messaging.Protocol (ProtocolServer, ProtocolTypeI, legacyStrEncodeServer)
#if defined(dbPostgres)
type DBFunctions = [()]
#else
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Agent.Store.SQLite.Common (SQLiteFuncDef)
import Simplex.Messaging.Agent.Store.SQLite.DB (TrackQueries (TQOff))
type DBFunctions = [SQLiteFuncDef]
#endif

encodeBytes :: (StrEncoding a) => a -> ByteString
#if defined(upstreamBuilder)
encodeBytes = strEncodeBytes
#else
encodeBytes = strEncode
#endif

encodeLegacyServer :: (ProtocolTypeI p) => ProtocolServer p -> ByteString
#if defined(upstreamBuilder)
encodeLegacyServer = buildBytes . legacyStrEncodeServer
#else
encodeLegacyServer = legacyStrEncodeServer
#endif

-- Ianus builds bounded dynamic IN lists for invitation reconciliation. Avoid
-- retaining a prepared statement for every distinct list across the daemon
-- lifetime; preserve the uncached behavior available on earlier revisions.
toDBOptsForIanus :: ChatDbOpts -> String -> Bool -> DBFunctions -> DBOpts
#if defined(upstreamCachedStatements)
toDBOptsForIanus db suffix keep functions = toDBOpts db suffix keep functions False
#else
toDBOptsForIanus db suffix keep functions = toDBOpts db suffix keep functions
#endif

#if defined(dbPostgres)
openMemoryStore :: IO ()
openMemoryStore = fail "SQLite memory store is unavailable in PostgreSQL builds."
#else
openMemoryStore :: IO DB.Connection
#if defined(upstreamCachedStatements)
openMemoryStore = DB.open ":memory:" TQOff False
#else
openMemoryStore = DB.open ":memory:" TQOff
#endif
#endif
