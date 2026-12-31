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
import Data.ByteString qualified as B
import Ianus.Config (Config, cfgEncryptLinks, cfgEncrypted, cfgLinkRegistryMaxBytes, linkRegistryPath)
import Ianus.LinkRegistry (LinkRegistry)
import Ianus.Security (reject)
import Ianus.Storage
import Simplex.Chat.Options.DB (ChatDbOpts (..))
#if defined(dbPostgres)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Exception (bracket)
import Control.Monad (forever, forM_)
import Data.ByteString.Char8 qualified as BC
import Database.PostgreSQL.Simple qualified as PG
import Ianus.LinkRegistry.Postgres (openRegistry, probeRegistry)
import Ianus.Security (readTrustedInput)
import Simplex.Chat.Options.DB (agentSuffix, chatSuffix)
import System.FilePath (takeDirectory)
import System.IO (hClose)
import System.Timeout (timeout)
import System.Posix.IO (OpenFileFlags (..), OpenMode (ReadOnly, WriteOnly), closeFd, defaultFileFlags, dup, fdToHandle, openFd)
import System.Posix.Unistd (fileSynchronise)
#else
import Data.ByteArray qualified as BA
import Ianus.LinkRegistry (hasRegisteredLinks, linkCredential, withLinkRegistryKey)
import Simplex.Messaging.Agent.Store.SQLite.DB (TrackQueries (TQOff))
#endif

-- Supply the controller options and any gateway registry for this scope.
-- The flags select a gateway registry and require a prior identity.
-- A fixture peer may reopen as a gateway, so PostgreSQL still initializes
-- its links schema.
-- SQLite peers skip the shared configuration directory's registry entirely.
withStoreOptions :: Config -> FilePath -> Bool -> Bool -> B.ByteString -> ChatDbOpts -> (StoreState -> ChatDbOpts -> Maybe LinkRegistry -> IO a) -> IO a
#if defined(dbPostgres)
withStoreOptions cfg prefix gateway requireExisting dsn defaults use = do
    when (cfgEncrypted cfg || B.null dsn) $ reject "PostgreSQL requires a connection credential and no SQLCipher identity key."
    when (cfgEncryptLinks cfg) $ reject "PostgreSQL does not use SQLCipher link encryption."
    bound <- inspectPostgresDirectory prefix
    when (requireExisting && not bound) $ reject "PostgreSQL requires an initialized identity."
    when gateway $ forM_ ["", ".established", "-journal", "-wal", "-shm", ".bak"] $ \suffix -> do
        legacy <- fileStatus (linkRegistryPath cfg <> suffix)
        unless (null legacy) $ reject "Local SQLite link archive detected. Restore the matching build and migrate the full archive before upgrading."
    let path = prefix <> ".postgres"
    bracket (PG.connectPostgreSQL dsn) PG.close $ \guardDB -> do
        -- Limit waits on this session only. Controller migrations use their own pool.
        _ <- PG.execute_ guardDB "SET lock_timeout = '3s'"
        _ <- PG.execute_ guardDB "SET statement_timeout = '8s'"
        token <- if bound then readTrustedInput path 32 else newToken guardDB
        -- Upstream interpolates schema names directly into SET search_path.
        unless (B.length token == 32 && BC.all (\c -> c >= '0' && c <= '9' || c >= 'a' && c <= 'f') token) $
            reject "Invalid PostgreSQL identity binding."
        let name = "ianus_" <> BC.unpack token
            db = defaults{dbConnstr = BC.unpack dsn, dbSchemaPrefix = name, dbPoolSize = 1, dbCreateSchema = not bound}
        -- The first integer namespaces the lock. The hash lets different schema
        -- prefixes share a database. A collision can refuse a second start, but
        -- schema selection always uses the full validated token.
        locked <- PG.query guardDB "SELECT pg_catalog.pg_try_advisory_lock(1767992947, pg_catalog.hashtext(?))" (PG.Only name)
        unless (locked == [PG.Only True]) $ reject "PostgreSQL identity already in use."
        -- The upstream migrators may create missing tables. Check both stores
        -- before either runs, leaving version compatibility to the migrators.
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
        registry <- openRegistry guardDB (name <> "_links_schema") (not bound) (cfgLinkRegistryMaxBytes cfg)
        -- A lost session also releases its advisory lock. Stop the controller.
        let monitor = forever $ do
                threadDelay 5000000
                -- Include time waiting for the registry mutex.
                timeout 12000000 (probeRegistry registry) >>= maybe (reject "PostgreSQL session probe timed out.") pure
        -- Link the probe to the owner of the controller scope. The guard session
        -- outlives both workers and stores. Polling can only report a disconnect
        -- after a probe fails.
        withAsync monitor $ \worker -> do
            link worker
            use (if bound then EstablishedStores else FreshStores) db (if gateway then Just registry else Nothing)

newToken :: PG.Connection -> IO B.ByteString
newToken db = do
    result <- PG.query_ db "SELECT replace(pg_catalog.gen_random_uuid()::text, '-', '')" :: IO [PG.Only String]
    case result of
        [PG.Only token] -> pure (BC.pack token)
        _ -> reject "Cannot allocate PostgreSQL schema names."

-- Persist the binding before either upstream migrator runs. On interruption
-- an incomplete set requires inspection, never automatic reinitialization.
saveToken :: FilePath -> B.ByteString -> IO ()
saveToken path token = do
    let flags = defaultFileFlags{creat = Just 0o600, exclusive = True, nofollow = True, cloexec = True}
    bracket (openFd path WriteOnly flags) closeFd $ \fd -> do
        bracket (dup fd >>= fdToHandle) hClose $ \h -> B.hPut h token
        fileSynchronise fd
    bracket (openFd (takeDirectory path) ReadOnly defaultFileFlags{directory = True, cloexec = True}) closeFd fileSynchronise
#else
withStoreOptions cfg prefix gateway requireExisting key defaults use = do
    unless (cfgEncrypted cfg == not (B.null key)) $ reject "Database credential and encryption setting disagree."
    when (cfgEncrypted cfg) requireEncryptionBackend
    state <- inspectStores prefix
    when (requireExisting && state == FreshStores) $
        reject "No existing SQLite identity. Restore the state or run init for a new deployment."
    let open registry = do
            when (state == FreshStores) $ do
                remembered <- maybe (pure False) hasRegisteredLinks registry
                when remembered $ reject "Link history exists for a missing identity. Restore the matching offline backup."
            use state defaults{dbFilePrefix = prefix, dbKey = BA.convert key, trackQueries = TQOff} registry
    if gateway
        then do
            registryKey <- linkCredential (cfgEncryptLinks cfg) key
            withLinkRegistryKey registryKey (linkRegistryPath cfg) (cfgLinkRegistryMaxBytes cfg) (open . Just)
        else open Nothing
#endif
