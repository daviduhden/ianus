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

module Ianus.Public.Source.State (
    SourceSummary (..),
    Transfer (..),
    storedTransfer,
    classifyTransfer,
    archiveName,
    withSourceAccess,
    newSourceJob,
    readyArchive,
    reconcile,
) where

import Control.Concurrent.STM (TVar, atomically, readTVar, retry, writeTVar)
import Control.Exception (bracket, mask_, onException)
import Control.Monad (unless, when)
import Data.Int (Int64)
import Data.List (sort)
import Data.Text (Text)
import Ianus.Security (checkPrivateDirectory, ensurePrivateDirectory, reject)
import Ianus.Storage (fileStatus, privateRegularFile)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import System.Directory (listDirectory, removeDirectory)
import System.FilePath ((</>))
import System.Posix.Directory qualified as Posix
import System.Posix.Files (fileSize, getSymbolicLinkStatus, removeLink)
import System.Posix.IO (OpenFileFlags (..), OpenMode (WriteOnly), closeFd, defaultFileFlags, openFd)
import System.Posix.User (getEffectiveUserID)

data Transfer = Unrecorded | Pending | Released deriving (Eq, Show)
data SourceSummary = SourceSummary
    { owned :: !Int
    , pending :: !Int
    , reclaimable :: !Int
    , removed :: !Int
    }
    deriving (Eq, Show)

storedTransfer :: DB.Connection -> Int64 -> FilePath -> IO Transfer
storedTransfer db owner path =
    classifyTransfer
        <$> DB.query
            db
            "SELECT deleted, COALESCE(failed,0), status FROM snd_files WHERE user_id=? AND path=? LIMIT 2"
            (owner, path)

-- An interrupted encryption can resume from the original path. MQ marks
-- unfinished sends deleted before its cleanup manager removes the row.
-- Keep the input if that cancellation may overlap the encryption worker.
classifyTransfer :: [(Int, Int, Text)] -> Transfer
classifyTransfer [] = Unrecorded
classifyTransfer [(deleted, failed, status)]
    | status `elem` ["complete", "error"] = Released
    | status `elem` ["prepared", "encrypted", "uploading"] && (deleted == 1 || failed == 1) = Released
    | status `elem` ["new", "encrypting"] && failed == 1 = Released
classifyTransfer _ = Pending

-- A job owns the slot from preflight through submission and reconciliation.
-- A socket query never waits for a network operation.
withSourceAccess :: TVar Bool -> Bool -> IO a -> IO (Maybe a)
withSourceAccess busy wait action = bracket acquire release $ \claimed ->
    if claimed then Just <$> action else pure Nothing
  where
    acquire = atomically $ do
        occupied <- readTVar busy
        if occupied
            then if wait then retry else pure False
            else writeTVar busy True >> pure True
    release claimed = when claimed $ atomically $ writeTVar busy False

archiveName :: FilePath
archiveName = "ianus.tar.gz"

marker :: Int64 -> FilePath
marker owner = ".ianus-source-v1-" <> show owner

validateToken :: FilePath -> IO ()
validateToken name =
    unless (length name == 20 && all (`elem` ("0123456789abcdef" :: String)) name) $
        reject "Unexpected source temporary directory entry."

-- Only the directory creator may mark the job. The agent's numeric user
-- distinguishes jobs restored under another local identity.
newSourceJob :: FilePath -> Int64 -> FilePath -> IO FilePath
newSourceJob root owner token = mask_ $ do
    validateToken token
    ensurePrivateDirectory root
    let dir = root </> token
        flags = defaultFileFlags{creat = Just 0o600, exclusive = True, cloexec = True, nofollow = True}
    Posix.createDirectory dir 0o700
    bracket (openFd (dir </> marker owner) WriteOnly flags) closeFd (const $ pure ())
        `onException` removeDirectory dir
    pure dir

checkEntry :: FilePath -> IO ()
checkEntry path = do
    uid <- getEffectiveUserID
    st <- getSymbolicLinkStatus path
    unless (privateRegularFile uid st && fileSize st <= 8 * 1024 * 1024) $
        reject "Unsafe source temporary file."

readyArchive :: Int64 -> FilePath -> IO FilePath
readyArchive owner dir = do
    checkPrivateDirectory dir
    names <- listDirectory dir
    unless (sort names == sort [marker owner, archiveName]) $ reject "Incomplete source archive."
    mapM_ (checkEntry . (dir </>)) names
    let path = dir </> archiveName
    st <- getSymbolicLinkStatus path
    unless (fileSize st > 0) $ reject "Empty source archive."
    pure path

-- Accept legacy unmarked archives only while the selected agent can
-- establish ownership from the exact pathname. Never recursively delete a
-- helper tree, symlink, hard link, unrelated file or another user's job.
reconcile :: Bool -> FilePath -> Int64 -> (FilePath -> IO Transfer) -> IO SourceSummary
reconcile clean root owner lookupTransfer = do
    exists <- fileStatus root
    entries <- case exists of
        Nothing -> pure []
        Just _ -> checkPrivateDirectory root >> listDirectory root
    unless (length entries <= 16) $ reject "Source directory requires inspection."
    jobs <- mapM inspect entries
    let total = length entries
        candidates = [job | Just job <- jobs]
        available = length candidates
    when clean $ mapM_ discard candidates
    pure $ SourceSummary total (total - available) available (if clean then available else 0)
  where
    inspect name = do
        validateToken name
        let dir = root </> name
            tag = marker owner
        checkPrivateDirectory dir
        files <- listDirectory dir
        unless (all (`elem` [archiveName, "main.zip", tag]) files) $ reject "Unexpected source job contents."
        mapM_ (checkEntry . (dir </>)) files
        transfer <- lookupTransfer (dir </> archiveName)
        let marked = tag `elem` files
            legacy = files == [archiveName] && transfer /= Unrecorded
        unless (marked || legacy) $ reject "Unrecognized source job."
        when marked $ do
            st <- getSymbolicLinkStatus (dir </> tag)
            unless (fileSize st == 0) $ reject "Invalid source owner marker."
        -- Leave the ownership marker until the last unlink.
        let ordered = filter (/= tag) files ++ [tag | marked]
        pure $ if transfer == Pending then Nothing else Just (dir, ordered)
    discard (dir, names) = mask_ $ do
        checkPrivateDirectory dir
        mapM_ (\name -> let path = dir </> name in checkEntry path >> removeLink path) names
        removeDirectory dir
