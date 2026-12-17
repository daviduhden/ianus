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

#if defined(dbPostgres)
module Ianus.LinkRegistry (LinkRegistry, LinkKind (..), recordLink, recordNewLink, requireRegistryWritable, registryStatus, probeAge) where
import Ianus.LinkRegistry.Postgres
#else
module Ianus.LinkRegistry (
    LinkRegistry,
    LinkKind (..),
    LinkKey,
    linkKey,
    linkCredential,
    withLinkRegistry,
    withLinkRegistryKey,
    recordLink,
    recordNewLink,
    requireRegistryWritable,
    registryStatus,
    probeAge,
    hasRegisteredLinks,
) where

import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Exception (bracket, bracketOnError, catch, throwIO)
import Control.Monad (unless, when)
import Data.ByteString qualified as B
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Int (Int64)
import Data.List (sort)
import Data.Maybe (catMaybes, isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Database.SQLite.Simple qualified as SQL
import Ianus.Security (ensurePrivateDirectory, readPrivateCredential, reject)
import Ianus.Storage (fileStatus, markEstablished, privateRegularFile, requireEncryptionBackend, wasEstablished)
import System.FilePath (takeDirectory)
import System.IO (hClose)
import System.Posix.Files (fileSize, getFdStatus)
import System.Posix.IO (OpenFileFlags (..), OpenMode (ReadWrite), closeFd, defaultFileFlags, dup, fdToHandle, openFd)
import System.Posix.User (getEffectiveUserID)

data LinkRegistry = LinkRegistry !(MVar SQL.Connection) !(IORef Bool)

data LinkKind = ContactLink | GeneratedLink deriving (Eq, Show)

-- Each WITHOUT ROWID table stores the payload just once. The write guard
-- enforces a single namespace across the two kinds without a third index
-- containing a second copy of every bearer URI.
schema :: [SQL.Query]
schema = map table names ++ concatMap guards [(contacts, generated), (generated, contacts)]
  where
    contacts = "contact_links"
    generated = "generated_links"
    names = [contacts, generated]
    table name = SQL.Query $ "CREATE TABLE " <> name <> " (uri TEXT PRIMARY KEY CHECK(uri <> '')) WITHOUT ROWID"
    guards (name, other) =
        [ SQL.Query $
            "CREATE TRIGGER "
                <> name
                <> "_insert BEFORE INSERT ON "
                <> name
                <> " WHEN EXISTS (SELECT 1 FROM "
                <> other
                <> " WHERE uri = NEW.uri)"
                <> " BEGIN SELECT RAISE(ABORT, 'link already registered'); END"
        , SQL.Query $
            "CREATE TRIGGER "
                <> name
                <> "_update BEFORE UPDATE ON "
                <> name
                <> " BEGIN SELECT RAISE(ABORT, 'immutable link'); END"
        ]

-- No Show instance. Keep the key outside Config, the registry and diagnostics.
newtype LinkKey = LinkKey B.ByteString

linkKey :: B.ByteString -> B.ByteString -> IO LinkKey
linkKey identity raw = do
    let key = maybe raw id (B.stripSuffix "\n" raw)
        hex c = (c >= 48 && c <= 57) || (c >= 97 && c <= 102)
    unless (B.length key == 64 && B.all hex key && key /= identity && not (B.null identity)) $
        reject "Use an independent links-key with 64 lowercase hexadecimal digits and an optional final LF."
    pure (LinkKey key)

linkCredential :: Bool -> B.ByteString -> IO (Maybe LinkKey)
linkCredential False _ = pure Nothing
linkCredential True identity = Just <$> (readPrivateCredential "links-key" 65 >>= linkKey identity)

withLinkRegistry :: FilePath -> Int64 -> (LinkRegistry -> IO a) -> IO a
withLinkRegistry = withLinkRegistryKey Nothing

withLinkRegistryKey :: Maybe LinkKey -> FilePath -> Int64 -> (LinkRegistry -> IO a) -> IO a
withLinkRegistryKey key path maxBytes use = do
    when (isJust key) $ registrySQL requireEncryptionBackend
    unless (maxBytes >= 65536 && maxBytes <= 4398046507008) $ reject "Invalid link registry size limit."
    ensurePrivateDirectory (takeDirectory path)
    established <- wasEstablished path
    mainFile <- fileStatus path
    when (established && maybe True ((== 0) . fileSize) mainFile) $
        reject "Established link registry is missing or empty. Restore a consistent backup."
    journal <- fileStatus (path <> "-journal")
    wal <- fileStatus (path <> "-wal")
    shm <- fileStatus (path <> "-shm")
    -- Opening a WAL database can replay it or checkpoint it on close. A
    -- deployment created by Ianus uses DELETE journaling exclusively.
    when (isJust wal || isJust shm) $ reject "Unexpected link registry WAL files. Inspect the offline backup."
    let companions = catMaybes [journal]
    uid <- getEffectiveUserID
    unless (all (privateRegularFile uid) (catMaybes [mainFile] ++ companions)) $
        reject "Unsafe link registry file permissions or type."
    when (maybe True ((== 0) . fileSize) mainFile && not (null companions)) $
        reject "Link registry is missing while SQLite recovery files remain."
    -- Pre-create the empty main file with private permissions even if this
    -- library is used outside the daemon, under a permissive process umask.
    let flags = defaultFileFlags{creat = Just 0o600, nofollow = True, cloexec = True, nonBlock = True}
    bracket (openFd path ReadWrite flags) closeFd $ \fd -> do
        st <- getFdStatus fd
        unless (privateRegularFile uid st) $ reject "Unsafe link registry file."
        when (toInteger (fileSize st) > toInteger maxBytes) $ reject "Link registry exceeds its configured size limit."
        -- Only plaintext exposes the persistent journal mode in its header.
        when (fileSize st > 0) $
            bracket (bracketOnError (dup fd) closeFd fdToHandle) hClose $ \handle -> do
                header <- B.hGet handle 20
                let plain = B.take 16 header == "SQLite format 3\NUL"
                when (B.length header /= 20 || plain == isJust key) $
                    reject "Link registry format does not match configuration. Check the original registry and credentials."
                when (plain && B.elem 2 (B.drop 18 header)) $
                    reject "Unsupported link registry journal mode."
    bracket (registrySQL $ SQL.open path) (registrySQL . SQL.close) $ \db -> do
        registrySQL $ initialize established db
        unless established $ markEstablished path
        registry <- LinkRegistry <$> newMVar db <*> newIORef True
        use registry
  where
    initialize established db = do
        case key of
            Nothing -> pure ()
            Just (LinkKey passphrase) -> do
                -- PRAGMA does not bind parameters. Only the closed hex alphabet
                -- accepted above can enter this statement. Never trace queries.
                applied <- SQL.query_ db (SQL.Query $ "PRAGMA key = '" <> TE.decodeUtf8 passphrase <> "'") :: IO [SQL.Only Text]
                unless (applied == [SQL.Only "ok"]) $ reject "Cannot key link registry."
        SQL.execute_ db "PRAGMA trusted_schema=OFF"
        SQL.execute_ db "PRAGMA synchronous=FULL"
        SQL.execute_ db "PRAGMA temp_store=MEMORY"
        -- DELETE keeps rollback data transient and leaves a single database
        -- file after a clean commit. Refuse an incompatible restored journal.
        mode <- SQL.query_ db "PRAGMA journal_mode" :: IO [SQL.Only Text]
        unless (mode == [SQL.Only "delete"]) $ reject "Unsupported link registry journal mode."
        pageSize <- SQL.query_ db "PRAGMA page_size" :: IO [SQL.Only Int64]
        pages <- case pageSize of
            [SQL.Only size] | size >= 512 && size <= 65536 -> pure (min 4294967294 $ maxBytes `div` size)
            _ -> reject "Invalid link registry page size."
        -- max_page_count is connection-local. Check SQLite's effective value:
        -- it refuses to reduce the limit below an already allocated database.
        actual <- SQL.query_ db (SQL.Query $ "PRAGMA max_page_count=" <> T.pack (show pages))
        unless (actual == [SQL.Only pages]) $ reject "Cannot enforce the link registry size limit."
        -- The expected schema has two tables and four triggers. Reading one
        -- extra row detects additional objects while bounding the result. A
        -- missing schema is acceptable only before the establishment marker.
        SQL.withImmediateTransaction db $ do
            objects <- SQL.query_ db "SELECT CASE WHEN length(CAST(sql AS BLOB)) <= 1024 THEN sql END FROM sqlite_schema LIMIT 7" :: IO [SQL.Only (Maybe Text)]
            if null objects && not established
                then mapM_ (SQL.execute_ db) schema
                else
                    unless (sort (map SQL.fromOnly objects) == map Just (sort (map SQL.fromQuery schema))) $
                        reject "Unrecognized link registry schema."

-- A full catalog, a constraint violation or a storage failure must not
-- disclose a URI in the diagnostic or be mistaken for successful delivery.
registrySQL :: IO a -> IO a
registrySQL action = action `catch` \(_ :: SQL.SQLError) -> reject "Link registry operation failed."

-- The controller can return the same permanent link on every restart or
-- export. Re-observing it leaves its original entry untouched.
recordLink :: LinkRegistry -> LinkKind -> Text -> IO ()
recordLink registry kind uri = case kind of
    ContactLink -> insertLink registry "INSERT INTO contact_links(uri) VALUES (?) ON CONFLICT(uri) DO NOTHING" (Just "SELECT 1 FROM contact_links WHERE uri=?") uri
    GeneratedLink -> insertLink registry "INSERT INTO generated_links(uri) VALUES (?) ON CONFLICT(uri) DO NOTHING" (Just "SELECT 1 FROM generated_links WHERE uri=?") uri

-- A new one-use invitation must not be handed out twice.
recordNewLink :: LinkRegistry -> Text -> IO ()
recordNewLink registry = insertLink registry "INSERT INTO generated_links(uri) VALUES (?)" Nothing

-- An early check before issuing a capability can avoid an unnecessary
-- controller mutation. It reserves no space. The later insert can still fail.
requireRegistryWritable :: LinkRegistry -> IO ()
requireRegistryWritable (LinkRegistry _ writable) =
    readIORef writable >>= flip unless writesSuspended

writesSuspended :: IO a
writesSuspended = reject "Link registry writes suspended. Check storage and restart."

insertLink :: LinkRegistry -> SQL.Query -> Maybe SQL.Query -> Text -> IO ()
insertLink (LinkRegistry conn writable) writeQuery lookupQuery uri = withMVar conn $ \db -> registrySQL $ do
    enabled <- readIORef writable
    if enabled
        then
            SQL.execute db writeQuery (SQL.Only uri) `catch` \err ->
                case SQL.sqlError err of
                    -- These are the only expected constraint failures in the
                    -- exact schema. A duplicate cannot damage the archive.
                    code | code `elem` [SQL.ErrorConstraint, SQL.ErrorConstraintPrimaryKey, SQL.ErrorConstraintTrigger, SQL.ErrorConstraintCheck] -> throwIO err
                    _ -> writeIORef writable False >> writesSuspended
        else case lookupQuery of
            Nothing -> writesSuspended
            Just sql -> do
                existing <- SQL.query db sql (SQL.Only uri) :: IO [SQL.Only Int]
                unless (existing == [SQL.Only 1]) writesSuspended

-- SQLite has no remote session to supervise.
probeAge :: LinkRegistry -> IO Int64
probeAge _ = pure 0

-- The connection mutex keeps these pager counters consistent with our writes.
registryStatus :: LinkRegistry -> IO Text
registryStatus (LinkRegistry conn writable) = withMVar conn $ \db -> registrySQL $ do
    let readCounter sql = do
            result <- SQL.query_ db sql :: IO [SQL.Only Int64]
            case result of
                [SQL.Only value] | value >= 0 -> pure value
                _ -> reject "Cannot read link registry accounting."
        field label value = label <> "=" <> T.pack (show value)
    size <- readCounter "PRAGMA page_size"
    pages <- readCounter "PRAGMA page_count"
    maximumPages <- readCounter "PRAGMA max_page_count"
    reusable <- readCounter "PRAGMA freelist_count"
    enabled <- readIORef writable
    pure $
        T.intercalate
            "\n"
            [ field "allocated_bytes" (pages * size)
            , field "effective_limit_bytes" (maximumPages * size)
            , field "reusable_bytes" (reusable * size)
            , field "page_size_bytes" size
            , if enabled then "writes=enabled" else "writes=suspended"
            ]

-- A surviving archive is evidence of prior identity state. Check existence
-- without reading a URI or performing an unbounded COUNT of either table.
hasRegisteredLinks :: LinkRegistry -> IO Bool
hasRegisteredLinks (LinkRegistry conn _) = withMVar conn $ \db -> registrySQL $ do
    result <- SQL.query_ db "SELECT EXISTS(SELECT 1 FROM contact_links) OR EXISTS(SELECT 1 FROM generated_links)" :: IO [SQL.Only Int]
    case result of
        [SQL.Only 0] -> pure False
        [SQL.Only 1] -> pure True
        _ -> reject "Cannot inspect link registry state."
#endif
