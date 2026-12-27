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

module SourceSpec (sourceTests) where

import Control.Concurrent.Async (cancel, withAsync)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.STM (newTVarIO, readTVarIO)
import Control.Exception (IOException, bracket, try)
import Control.Monad (unless, void)
import Data.ByteString qualified as B
import Data.Either (isLeft)
import Ianus.Public.Source.State
import Ianus.Security (AdminError)
import System.Directory (doesFileExist, listDirectory, removeDirectoryRecursive, removeFile)
import System.FilePath ((</>))
import System.Posix.Files (createLink, createSymbolicLink, setFileMode)
import System.Posix.Temp (mkdtemp)

sourceTests :: IO ()
sourceTests = do
    let check label value = unless value $ fail label
        scratch = bracket (mkdtemp "/tmp/ianus-source-XXXXXX") removeDirectoryRecursive
        token = "0123456789abcdef0123"
        job root = newSourceJob root 7 token
        write path = B.writeFile path "fixture" >> setFileMode path 0o600
        scan clean root status = reconcile clean root 7 (const $ pure status)
        refused action = do
            result <- try (void action) :: IO (Either AdminError ())
            check "Unsafe source cleanup accepted." (isLeft result)
    check "Agent status lost pending inputs." $
        all (\state -> classifyTransfer [(0, 0, state)] == Pending) ["prepared", "new", "encrypting", "encrypted", "uploading", "unknown"]
    check "Cancellation may still overlap encryption." $ classifyTransfer [(1, 0, "encrypting")] == Pending
    check "Duplicate transfer record accepted." $ classifyTransfer [(0, 0, "complete"), (0, 0, "new")] == Pending
    check "Terminal XFTP states leaked the input." $
        all (\row -> classifyTransfer [row] == Released) [(0, 0, "complete"), (0, 0, "error"), (0, 1, "new"), (1, 0, "uploading")]
    check "Missing row not recognized." $ classifyTransfer [] == Unrecorded
    scratch $ \root -> do
        dir <- job root
        let archive = dir </> archiveName
        write archive
        check "Source path changed." . (== archive) =<< readyArchive 7 dir
        refused $ reconcile True root 8 (const $ pure Unrecorded)
        let active path = check "Checked another job." (path == archive) >> pure Pending
        check "Pending send not retained." . (== SourceSummary 1 1 0 0) =<< reconcile True root 7 active
        check "Pending archive removed." =<< doesFileExist archive
        check "Dry run counted the wrong files." . (== SourceSummary 1 0 1 0) =<< scan False root Released
        check "Dry run deleted the input." =<< doesFileExist archive
        check "Terminal send leaked." . (== SourceSummary 1 0 1 1) =<< scan True root Released
        check "Repeated cleanup changed state." . (== SourceSummary 0 0 0 0) =<< scan True root Released
    -- A restart must recover a partially prepared job, while an unavailable
    -- agent store must leave it untouched for a later successful check.
    scratch $ \root -> do
        dir <- job root
        let snapshot = dir </> "main.zip"
        write snapshot
        refused $ readyArchive 7 dir
        result <- try (reconcile True root 7 $ const $ fail "agent unavailable") :: IO (Either IOException SourceSummary)
        check "Agent lookup failure hidden." (isLeft result)
        check "Unknown transfer removed." =<< doesFileExist snapshot
        check "Orphaned partial download." . (== SourceSummary 1 0 1 1) =<< scan True root Unrecorded
        check "Partial download remains." . null =<< listDirectory root
    scratch $ \root -> do
        dir <- job root
        let archive = dir </> archiveName
            other = dir </> "other"
        write other
        refused $ scan True root Unrecorded
        check "Foreign file removed." =<< doesFileExist other
        removeFile other
        createSymbolicLink "foreign" archive
        refused $ scan True root Unrecorded
        removeFile archive
        write archive
        createLink archive (dir </> "main.zip")
        refused $ scan True root Unrecorded
        check "Hard-linked archive removed." =<< doesFileExist archive
        refused $ newSourceJob root 7 "../outside"
    -- Hold the slot using a barrier. No sleeps or network connection.
    gate <- newTVarIO False
    started <- newEmptyMVar
    blocked <- newEmptyMVar
    let hold = withSourceAccess gate True (putMVar started () >> takeMVar blocked :: IO ())
    withAsync hold $ \worker -> do
        takeMVar started
        check "Concurrent cleanup entered." . (== Nothing) =<< withSourceAccess gate False (pure ())
        cancel worker
    check "Cancelled worker retained source slot." . not =<< readTVarIO gate
    result <- try (withSourceAccess gate True $ fail "network failure") :: IO (Either IOException (Maybe ()))
    check "Worker swallowed failure." (isLeft result)
    check "Source slot unavailable after exception." . (== Just ()) =<< withSourceAccess gate False (pure ())
