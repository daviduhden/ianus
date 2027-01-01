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
{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE CPP #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Storage (
    requireQuiescentTransfers,
    requireEncryptionBackend,
    withDirectoryLock,
    databasePrefix,
    addressRevoked,
    recordRevocation,
    clearRevocation,
    StoreState (..),
    fileStatus,
    privateRegularFile,
    inspectStores,
    inspectPostgresDirectory,
    markEstablished,
    wasEstablished,
    addressWasPublished,
    markAddressPublished,
    groupLinkAttempted,
    recordGroupLinkAttempt,
) where

import Control.Exception (bracket, tryJust)
import Control.Monad (unless, void)
import Data.Bits ((.&.), (.|.))
import Data.Int (Int64)
import Data.Maybe (catMaybes)
#ifndef dbPostgres
import Data.Text qualified as T
#endif
#ifndef dbPostgres
import Database.SQLite.Simple qualified as SQL
#endif
import Foreign.C.Error (throwErrnoIfMinus1Retry_)
import Foreign.C.Types (CInt (..))
import Ianus.Brand (productNameString)
import Ianus.Database (Only)
import Ianus.Security (ensurePrivateDirectory, reject)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import System.FilePath (takeDirectory, (</>))
import System.IO (SeekMode (AbsoluteSeek))
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.Posix.Files
import System.Posix.IO
import System.Posix.Types (UserID)
import System.Posix.Unistd (fileSynchronise)
import System.Posix.User (getEffectiveUserID)

-- Main-app controller startup resumes both XFTP workers and stored receive
-- intentions. Inspect an unmarked external import before creating any worker.
-- A new unsolicited offer has no receive intention and can remain in history.
requireQuiescentTransfers :: DB.Connection -> DB.Connection -> IO ()
requireQuiescentTransfers chat agent = do
    chatWork <-
        DB.query_
            chat
            ( "SELECT 1 FROM rcv_files r JOIN files f ON f.file_id=r.file_id "
                <> " WHERE (r.file_status='new' AND COALESCE(r.to_receive,0)<>0) "
                <> " OR (COALESCE(f.cancelled,0)<>1 AND r.file_status NOT IN ('new','complete','cancelled')) "
                <> " UNION ALL SELECT 1 FROM snd_files s JOIN files f ON f.file_id=s.file_id "
                <> " WHERE COALESCE(f.cancelled,0)<>1 AND s.file_status NOT IN ('complete','cancelled') LIMIT 1"
            ) ::
            IO [Only Int]
    agentWork <-
        DB.query_
            agent
            ( "SELECT 1 FROM rcv_files WHERE deleted<>1 AND status NOT IN ('complete','error') "
                <> " UNION ALL SELECT 1 FROM snd_files WHERE deleted<>1 AND status NOT IN ('complete','error') "
                <> " UNION ALL SELECT 1 FROM deleted_snd_chunk_replicas LIMIT 1"
            ) ::
            IO [Only Int]
    unless (null chatWork && null agentWork) $
        reject "Imported stores contain unfinished file transfers. Resolve them in the original client before migration."

requireEncryptionBackend :: IO ()
#if defined(dbPostgres)
requireEncryptionBackend = reject "SQLCipher is unavailable in PostgreSQL builds."
#else
-- SQLite ignores unknown pragmas. Detect accidental linkage to ordinary
-- SQLite before the agent could create a plaintext store with PRAGMA key.
requireEncryptionBackend = SQL.withConnection ":memory:" $ \db -> do
    versions <- SQL.query_ db "PRAGMA cipher_version" :: IO [SQL.Only T.Text]
    case versions of
        [SQL.Only version] | not (T.null version) -> pure ()
        _ -> reject "Encrypted storage requires a SQLCipher-enabled database library."

#endif
-- flock is tied to the open directory description. Closing an unrelated
-- input handle cannot release it. Keep the historical record lock on its
-- separate file so earlier IANUS versions still see an occupied instance.
withDirectoryLock :: FilePath -> IO a -> IO a
withDirectoryLock dir action = do
    ensurePrivateDirectory dir
    bracket (openFd dir ReadOnly dirFlags) closeFd $ \directoryFd -> do
        ( throwErrnoIfMinus1Retry_ "flock" $
                c_flock (fromIntegral directoryFd) (lockExclusive .|. lockNonBlock)
            )
            `catchIOError` const (reject unavailable)
        bracket (openFd (dir </> ".ianus.lock") ReadWrite fileFlags) closeFd $ \fd -> do
            st <- getFdStatus fd
            uid <- getEffectiveUserID
            unless (privateRegularFile uid st) $
                reject "Unsafe instance lock file."
            setLock fd (WriteLock, AbsoluteSeek, 0, 0) `catchIOError` const (reject unavailable)
            action
  where
    unavailable = "Cannot acquire the instance lock. Check the filesystem and other " ++ productNameString ++ " processes."
    dirFlags = defaultFileFlags{directory = True, nofollow = True, cloexec = True}
    fileFlags = defaultFileFlags{creat = Just 0o600, nofollow = True, cloexec = True, nonBlock = True}

foreign import capi unsafe "sys/file.h flock"
    c_flock :: CInt -> CInt -> IO CInt

foreign import capi "sys/file.h value LOCK_EX"
    lockExclusive :: CInt

foreign import capi "sys/file.h value LOCK_NB"
    lockNonBlock :: CInt

databasePrefix :: FilePath -> FilePath
databasePrefix dir = dir </> "ianus"

marker :: FilePath -> FilePath
marker dir = dir </> "address.revoked"

addressRevoked :: FilePath -> IO Bool
addressRevoked = regularMarker . marker

regularMarker :: FilePath -> IO Bool
regularMarker path = do
    uid <- getEffectiveUserID
    fileStatus path
        >>= maybe
            (pure False)
            ( \st ->
                if privateRegularFile uid st then pure True else reject "Unsafe identity marker."
            )

-- Renaming a file into a private directory does not change its owner, mode
-- or hard links. Check the inode before allowing SQLite or lock operations.
privateRegularFile :: UserID -> FileStatus -> Bool
privateRegularFile uid st =
    isRegularFile st && fileOwner st == uid && linkCount st == 1 && fileMode st .&. 0o077 == 0

fileStatus :: FilePath -> IO (Maybe FileStatus)
fileStatus path = either (const Nothing) Just <$> tryJust missing (getSymbolicLinkStatus path)
  where
    missing e
        | isDoesNotExistError e = Just ()
        | otherwise = Nothing

recordRevocation :: FilePath -> IO ()
recordRevocation = writeMarker . marker

-- Recovery uses the presence of the directory entry as its signal.
-- Sync both the inode and its parent before a caller proceeds with a change.
writeMarker :: FilePath -> IO ()
writeMarker path = do
    let flags = defaultFileFlags{creat = Just 0o600, nofollow = True, cloexec = True, nonBlock = True}
    bracket (openFd path WriteOnly flags) closeFd $ \fd -> do
        st <- getFdStatus fd
        uid <- getEffectiveUserID
        unless (privateRegularFile uid st) $ reject "Unsafe identity marker."
        fileSynchronise fd
    syncDir (takeDirectory path)

clearRevocation :: FilePath -> IO ()
clearRevocation dir = do
    void $ tryJust (\e -> if isDoesNotExistError e then Just () else Nothing) (removeLink $ marker dir)
    syncDir dir

syncDir :: FilePath -> IO ()
syncDir dir = bracket (openFd dir ReadOnly defaultFileFlags{directory = True, cloexec = True}) closeFd fileSynchronise

-- This directory records only that link creation may have reached the agent.
-- Its existence is evidence of prior identity state even if the stores vanish.
groupHistory :: FilePath -> IO Bool
groupHistory prefix = do
    let dir = prefix <> ".group-links"
    fileStatus dir >>= \case
        Nothing -> pure False
        Just st -> do
            uid <- getEffectiveUserID
            unless (isDirectory st && fileOwner st == uid && fileMode st .&. 0o077 == 0) $
                reject "Unsafe group link history directory."
            pure True

groupLinkAttempted :: FilePath -> Int64 -> IO Bool
groupLinkAttempted prefix gid = do
    unless (gid > 0) $ reject "Invalid group ID."
    exists <- groupHistory prefix
    if exists then regularMarker ((prefix <> ".group-links") </> show gid) else pure False

recordGroupLinkAttempt :: FilePath -> Int64 -> IO ()
recordGroupLinkAttempt prefix gid = do
    unless (gid > 0) $ reject "Invalid group ID."
    let dir = prefix <> ".group-links"
    exists <- groupHistory prefix
    unless exists $ do
        ensurePrivateDirectory dir
        syncDir (takeDirectory prefix)
    writeMarker (dir </> show gid)

-- An older installation can have a complete pair without an establishment
-- marker. Mark it only after reopening its single active user successfully.
data StoreState = FreshStores | ExistingStores | EstablishedStores
    deriving (Eq, Show)

inspectStores :: FilePath -> IO StoreState
inspectStores prefix = do
    binding <- fileStatus (prefix <> ".postgres")
    unless (null binding) $ reject $ "PostgreSQL identity found. Check the installed " ++ productNameString ++ " backend."
    inspectLocalPair prefix

-- Never switch an existing identity to another backend in place.
inspectPostgresDirectory :: FilePath -> IO Bool
inspectPostgresDirectory prefix = do
    bound <- regularMarker (prefix <> ".postgres")
    if bound
        then do
            established <- wasEstablished prefix
            unless established $ reject "Incomplete PostgreSQL initialization. Inspect all three schemas and local state."
            void $ addressWasPublished prefix
            void $ groupHistory prefix
            let paths = map (prefix <>) ["_chat.db", "_agent.db"]
            local <- catMaybes <$> mapM fileStatus [path <> suffix | path <- paths, suffix <- ["", "-journal", "-wal", "-shm", ".bak"]]
            unless (null local) $ reject "Unexpected SQLite files alongside PostgreSQL state."
            pure True
        else do
            state <- inspectLocalPair prefix
            unless (state == FreshStores) $ reject "Cannot use a SQLite identity with PostgreSQL."
            pure False

-- Classify the pair before opening either database. An open can create a
-- missing file and hide evidence of a partial restore. Sidecars and durable
-- policy markers count as history even when both main files are gone.
inspectLocalPair :: FilePath -> IO StoreState
inspectLocalPair prefix = do
    established <- wasEstablished prefix
    published <- addressWasPublished prefix
    groups <- groupHistory prefix
    let dir = takeDirectory prefix
        paths = map (prefix <>) ["_chat.db", "_agent.db"]
        sidecars = [path <> suffix | path <- paths, suffix <- ["-journal", "-wal", "-shm", ".bak"]]
    revoked <- if prefix == databasePrefix dir then addressRevoked dir else pure False
    stores <- catMaybes <$> mapM fileStatus paths
    artifacts <- catMaybes <$> mapM fileStatus sidecars
    -- SQLite writes both stores and journals; migrations overwrite .bak.
    -- Multiple hard links allow those writes to affect another pathname.
    uid <- getEffectiveUserID
    unless (all (privateRegularFile uid) (stores ++ artifacts)) $
        reject "Store files must be separate regular files owned by the daemon account with no group or other permissions."
    case stores of
        [] | not (established || published || revoked || groups) && null artifacts -> pure FreshStores
        [chat, agent]
            | all ((> 0) . fileSize) [chat, agent] ->
                pure $ if established || published || revoked || groups then EstablishedStores else ExistingStores
        _ -> reject "Missing or invalid database pair. Restore a consistent offline backup."

wasEstablished :: FilePath -> IO Bool
wasEstablished prefix = regularMarker (prefix <> ".established")

markEstablished :: FilePath -> IO ()
markEstablished prefix = writeMarker (prefix <> ".established")

-- Historical evidence for this database prefix. Explicit rotation and
-- revocation leave it in place. A missing link alone never clears it.
addressWasPublished :: FilePath -> IO Bool
addressWasPublished prefix = regularMarker (prefix <> ".address-issued")

markAddressPublished :: FilePath -> IO ()
markAddressPublished prefix = writeMarker (prefix <> ".address-issued")
