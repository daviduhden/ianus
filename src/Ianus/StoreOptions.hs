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

module Ianus.StoreOptions (withStoreOptions) where

import Control.Monad (unless, when)
import qualified Data.ByteString as B
import Ianus.Security (reject)
import Ianus.Storage
import Simplex.Chat.Options.DB (ChatDbOpts (..))
#if defined(dbPostgres)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Exception (bracket)
import Control.Monad (forever, forM_)
import qualified Data.ByteString.Char8 as BC
import qualified Database.PostgreSQL.Simple as PG
import Ianus.Security (readTrustedInput)
import Simplex.Chat.Options.DB (agentSuffix, chatSuffix)
import System.FilePath (takeDirectory)
import System.IO (hClose)
import System.Posix.IO (OpenFileFlags (..), OpenMode (ReadOnly, WriteOnly), closeFd, defaultFileFlags, dup, fdToHandle, openFd)
import System.Posix.Unistd (fileSynchronise)
#else
import qualified Data.ByteArray as BA
import Simplex.Messaging.Agent.Store.SQLite.DB (TrackQueries (TQOff))
#endif

-- Run the archive check before creating any part of a fresh identity.
withStoreOptions :: FilePath -> Bool -> B.ByteString -> ChatDbOpts -> IO () -> (StoreState -> ChatDbOpts -> IO a) -> IO a
#if defined(dbPostgres)
withStoreOptions prefix encrypted dsn defaults checkFresh use = do
    when (encrypted || B.null dsn) $ reject "PostgreSQL requires a connection credential and no SQLCipher identity key."
    bound <- inspectPostgresDirectory prefix
    unless bound checkFresh
    let path = prefix <> ".postgres"
    bracket (PG.connectPostgreSQL dsn) PG.close $ \guardDB -> do
        token <- if bound then readTrustedInput path 32 else newToken guardDB
        -- Upstream interpolates schema names directly into SET search_path.
        unless (B.length token == 32 && BC.all (\c -> c >= '0' && c <= '9' || c >= 'a' && c <= 'f') token) $
            reject "Invalid PostgreSQL identity binding."
        let name = "ianus_" <> BC.unpack token
            db = defaults{dbConnstr = BC.unpack dsn, dbSchemaPrefix = name, dbPoolSize = 1, dbCreateSchema = not bound}
        locked <- PG.query guardDB "SELECT pg_catalog.pg_try_advisory_lock(1767992947, pg_catalog.hashtext(?))" (PG.Only name)
        unless (locked == [PG.Only True]) $ reject "PostgreSQL identity already in use."
        forM_ [chatSuffix, agentSuffix] $ \suffix -> do
            rows <- PG.query guardDB
                ( "SELECT n.nspowner = (SELECT oid FROM pg_catalog.pg_roles WHERE rolname = current_user),"
                    <> " (SELECT count(*) FROM pg_catalog.pg_class c WHERE c.relnamespace=n.oid AND c.relkind='r'"
                    <> " AND c.relname IN ('users','connections','migrations')) = 3"
                    <> " FROM pg_catalog.pg_namespace n WHERE n.nspname=?"
                )
                (PG.Only (name <> suffix)) :: IO [(Bool, Bool)]
            unless (if bound then rows == [(True, True)] else null rows) $
                reject "Missing, incomplete or unexpected PostgreSQL identity schemas. Restore the matching state."
        unless bound $ saveToken path token
        -- A lost session also releases its advisory lock. Stop the controller.
        let monitor = forever $ do
                threadDelay 5000000
                alive <- PG.query_ guardDB "SELECT 1" :: IO [PG.Only Int]
                unless (alive == [PG.Only 1]) $ reject "PostgreSQL lock session unavailable."
        withAsync monitor $ \worker -> do
            link worker
            use (if bound then EstablishedStores else FreshStores) db

newToken :: PG.Connection -> IO B.ByteString
newToken db = do
    result <- PG.query_ db "SELECT replace(pg_catalog.gen_random_uuid()::text, '-', '')" :: IO [PG.Only String]
    case result of
        [PG.Only token] -> pure (BC.pack token)
        _ -> reject "Cannot allocate PostgreSQL schema names."

-- Persist the binding before either upstream migrator runs. On interruption
-- an incomplete pair requires inspection, never automatic reinitialization.
saveToken :: FilePath -> B.ByteString -> IO ()
saveToken path token = do
    let flags = defaultFileFlags{creat = Just 0o600, exclusive = True, nofollow = True, cloexec = True}
    bracket (openFd path WriteOnly flags) closeFd $ \fd -> do
        bracket (dup fd >>= fdToHandle) hClose $ \h -> B.hPut h token
        fileSynchronise fd
    bracket (openFd (takeDirectory path) ReadOnly defaultFileFlags{directory = True, cloexec = True}) closeFd fileSynchronise
#else
withStoreOptions prefix encrypted key defaults checkFresh use = do
    unless (encrypted == not (B.null key)) $ reject "Database credential and encryption setting disagree."
    when encrypted requireEncryptionBackend
    state <- inspectStores prefix
    when (state == FreshStores) checkFresh
    use state defaults{dbFilePrefix = prefix, dbKey = BA.convert key, trackQueries = TQOff}
#endif
