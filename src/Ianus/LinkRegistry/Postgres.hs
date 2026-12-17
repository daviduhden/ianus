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

module Ianus.LinkRegistry.Postgres (
    LinkRegistry,
    LinkKind (..),
    openRegistry,
    probeRegistry,
    probeAge,
    recordLink,
    recordNewLink,
    requireRegistryWritable,
    registryStatus,
) where

import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Exception (Handler (..), IOException, catches)
import Control.Monad (unless, void, when)
import Data.ByteString qualified as B
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Int (Int64)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word64)
import Database.PostgreSQL.Simple qualified as PG
import Database.PostgreSQL.Simple.Types (Binary (..), Identifier (..))
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Security (reject)

data LinkKind = ContactLink | GeneratedLink deriving (Eq, Show)

-- Share the advisory-lock session with the monitor. Never reconnect a
-- failed session or let a probe interleave with a registry transaction.
data LinkRegistry = LinkRegistry !(MVar PG.Connection) !(IORef Bool) !Int64 !(IORef Word64)

-- Driver exceptions can carry SQL, parameters and server diagnostics.
registrySQL :: IO () -> IO a -> IO a
registrySQL suspend action =
    action
        `catches` [ Handler $ \(_ :: PG.SqlError) -> failed
                  , Handler $ \(_ :: PG.FormatError) -> failed
                  , Handler $ \(_ :: PG.QueryError) -> failed
                  , Handler $ \(_ :: PG.ResultError) -> failed
                  , Handler $ \(_ :: IOException) -> failed
                  ]
  where
    failed = suspend >> reject "PostgreSQL link registry operation failed."

openRegistry :: PG.Connection -> String -> Bool -> Int64 -> IO LinkRegistry
openRegistry db name fresh limit = registrySQL (pure ()) $ PG.withTransaction db $ do
    let schema = PG.Only $ Identifier $ T.pack name
    when fresh $ void $ PG.execute db "CREATE SCHEMA ?" schema
    owners <- PG.query db "SELECT pg_catalog.pg_get_userbyid(nspowner) = current_user FROM pg_catalog.pg_namespace WHERE nspname = ?" (PG.Only name)
    unless (owners == [PG.Only True]) $ reject "Missing or unexpected PostgreSQL link schema. Restore the complete backup."
    void $ PG.execute db "SET search_path TO ?, pg_catalog, pg_temp" schema
    when fresh $ do
        -- A fixed-size index also handles URIs larger than a B-tree key.
        void $ PG.execute_ db "CREATE TABLE links (uri bytea NOT NULL CHECK(octet_length(uri)>0), contact boolean NOT NULL, digest bytea GENERATED ALWAYS AS (sha256(uri)) STORED PRIMARY KEY)"
        void $ PG.execute_ db "CREATE TABLE registry (version integer PRIMARY KEY CHECK(version=1), used_bytes bigint NOT NULL CHECK(used_bytes>=0))"
        void $ PG.execute_ db "INSERT INTO registry VALUES (1,0)"
    tables <-
        PG.query
            db
            ( "SELECT count(*) FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON c.relnamespace=n.oid"
                <> " WHERE n.nspname=? AND c.relname IN ('links','registry') AND c.relkind='r'"
                <> " AND c.relpersistence='p' AND c.relowner=n.nspowner"
                <> " AND EXISTS (SELECT 1 FROM pg_catalog.pg_index i WHERE i.indrelid=c.oid AND i.indisprimary AND i.indisvalid)"
            )
            (PG.Only name) ::
            IO [PG.Only Int64]
    unless (tables == [PG.Only 2]) $ reject "Incomplete PostgreSQL link archive. Restore the complete backup."
    -- The startup probe checks whether the counter and table agree on
    -- emptiness. It deliberately avoids scanning or summing every stored URI.
    used <- usage db
    present <- PG.query_ db "SELECT EXISTS(SELECT uri, contact, digest FROM links)"
    unless (present == [PG.Only (used > 0)] && used >= 0 && used <= limit) $
        reject "Inconsistent PostgreSQL link registry or configured limit below current usage."
    LinkRegistry <$> newMVar db <*> newIORef True <*> pure limit <*> (getMonotonicTimeNSec >>= newIORef)

probeRegistry :: LinkRegistry -> IO ()
probeRegistry (LinkRegistry conn _ _ stamp) = withMVar conn $ \db -> registrySQL (pure ()) $ do
    alive <- PG.query_ db "SELECT 1" :: IO [PG.Only Int]
    unless (alive == [PG.Only 1]) $ reject "PostgreSQL lock session unavailable."
    getMonotonicTimeNSec >>= writeIORef stamp

probeAge :: LinkRegistry -> IO Int64
probeAge (LinkRegistry _ _ _ stamp) = do
    lastSuccess <- readIORef stamp
    now <- getMonotonicTimeNSec
    pure $ fromIntegral ((now - lastSuccess) `div` 1000000000)

usage :: PG.Connection -> IO Int64
usage db = do
    rows <- PG.query_ db "SELECT used_bytes FROM registry WHERE version=1"
    case rows of
        [PG.Only n] -> pure n
        _ -> reject "Unrecognized PostgreSQL link registry."

requireRegistryWritable :: LinkRegistry -> IO ()
requireRegistryWritable (LinkRegistry _ writable _ _) =
    readIORef writable >>= flip unless writesSuspended

writesSuspended :: IO a
writesSuspended = reject "Link registry writes suspended. Check storage and restart."

recordLink :: LinkRegistry -> LinkKind -> Text -> IO ()
recordLink registry = insertLink registry False

recordNewLink :: LinkRegistry -> Text -> IO ()
recordNewLink registry = insertLink registry True GeneratedLink

insertLink :: LinkRegistry -> Bool -> LinkKind -> Text -> IO ()
insertLink archive@(LinkRegistry conn writable limit _) unique kind uri = withMVar conn $ \db -> do
    let bytes = TE.encodeUtf8 uri
        payload = Binary bytes
        contact = kind == ContactLink
        size = fromIntegral (B.length bytes) :: Int64
        suspend = writeIORef writable False
    when (B.null bytes) $ reject "Empty link."
    registrySQL suspend $ PG.withTransaction db $ do
        -- Check the full bytes even on a digest match. A known permanent
        -- link remains readable when new writes have been suspended.
        matches <- PG.query db "SELECT contact = ? AND uri = ?::bytea FROM links WHERE digest = sha256(?::bytea)" (contact, payload, payload)
        case matches of
            [PG.Only True] | not unique -> pure ()
            [] -> do
                requireRegistryWritable archive
                when (size > limit) $ suspend >> writesSuspended
                -- Reserve the UTF-8 bytes and insert in one transaction. A rollback
                -- releases the quota, while the in-memory suspension survives until
                -- the registry is reopened.
                changed <- PG.execute db "UPDATE registry SET used_bytes=used_bytes+? WHERE version=1 AND used_bytes<=?" (size, limit - size)
                unless (changed == 1) $ suspend >> writesSuspended
                inserted <- PG.execute db "INSERT INTO links(uri,contact) VALUES (?,?)" (payload, contact)
                unless (inserted == 1) $ suspend >> writesSuspended
            _ -> reject "Link already registered."

-- The PostgreSQL quota counts UTF-8 bytes, independent of server pages,
-- indexes, TOAST, vacuum and WAL. Preserve the private socket fields.
registryStatus :: LinkRegistry -> IO Text
registryStatus (LinkRegistry conn writable limit _) = withMVar conn $ \db -> registrySQL (pure ()) $ do
    used <- usage db
    enabled <- readIORef writable
    pure $
        T.intercalate
            "\n"
            [ "allocated_bytes=" <> T.pack (show used)
            , "effective_limit_bytes=" <> T.pack (show limit)
            , "reusable_bytes=0"
            , "page_size_bytes=1"
            , if enabled then "writes=enabled" else "writes=suspended"
            ]
