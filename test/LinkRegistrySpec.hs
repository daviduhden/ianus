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

module LinkRegistrySpec (linkRegistryTests) where

import Control.Concurrent.Async (concurrently)
import Control.Exception (bracket, try)
import Control.Monad (unless)
import Data.Bits ((.&.))
import qualified Data.ByteString as B
import Data.Either (isLeft)
import Data.List (sort)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Database.SQLite.Simple as SQL
import Ianus.LinkRegistry
import Ianus.Security (AdminError)
import System.Directory (doesFileExist, removeDirectoryRecursive, removeFile)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (IOMode (ReadMode), withBinaryFile)
import System.Posix.Files (createLink, createSymbolicLink, fileMode, fileSize, getFileStatus, setFileMode)
import System.Posix.Process (ProcessStatus (Exited), exitImmediately, forkProcess, getProcessStatus)
import System.Posix.Temp (mkdtemp)

linkRegistryTests :: IO ()
linkRegistryTests = bracket (mkdtemp "/tmp/ianus-links-XXXXXX") removeDirectoryRecursive $ \dir -> do
    let path = dir </> "links.sqlite3"
        budget = 65536
        -- Opaque fixture values exercise storage without making network links.
        contact = "test-contact"
        invitation = "test-invitation"
        group = "test-group"
        rejected action = isLeft <$> (try action :: IO (Either AdminError ()))
        assert message condition = unless condition (fail message)
        contents db table =
            SQL.query_ db (SQL.Query $ "SELECT uri FROM " <> table <> " ORDER BY uri") :: IO [SQL.Only Text]
    withLinkRegistry path budget $ \registry -> do
        hasRegisteredLinks registry >>= assert "A fresh registry has prior identity history." . not
        recordLink registry ContactLink contact
        hasRegisteredLinks registry >>= assert "Contact link alone failed to establish prior identity history."
        recordLink registry ContactLink contact
        recordLink registry GeneratedLink group
        recordLink registry GeneratedLink group
        -- Either writer may win. A duplicate rejection must leave the registry
        -- writable so the next insertion can exercise an actual capacity failure.
        (a, b) <- concurrently (rejected $ recordNewLink registry invitation) (rejected $ recordNewLink registry invitation)
        assert "Exactly one concurrent invitation insertion must succeed." (a /= b)
        rejected (recordLink registry ContactLink invitation) >>= assert "Contact and generated links must share a namespace."
        rejected (recordNewLink registry contact) >>= assert "A contact address must not be issued as a new invitation."
        rejected (recordNewLink registry $ T.replicate 70000 "x") >>= assert "SQLite accepted a link larger than the database budget."
        rejected (requireRegistryWritable registry) >>= assert "A capacity failure left remote issuance enabled."
        rejected (recordNewLink registry "after-full") >>= assert "A suspended registry accepted a new link."
        recordLink registry ContactLink contact
        rejected (recordLink registry ContactLink "absent") >>= assert "A suspended registry reported an absent link as recorded."
        status <- registryStatus registry
        let fields = T.lines status
        assert "Status lost the effective byte cap or the write failure." $
            "effective_limit_bytes=65536" `elem` fields && "writes=suspended" `elem` fields
        assert "Status included an invitation URI." (not $ invitation `T.isInfixOf` status)
    withLinkRegistry path budget $ \registry -> do
        requireRegistryWritable registry
        recordNewLink registry "after-full"
    header <- withBinaryFile path ReadMode (\h -> B.hGet h 16)
    assert "Link registry does not have a standard SQLite header." (header == "SQLite format 3\NUL")
    st <- getFileStatus path
    assert "Link registry permissions are not private." (fileMode st .&. 0o777 == 0o600)
    let actual = fileSize st
    assert "Registry exceeded its configured size." (toInteger actual <= toInteger budget)
    SQL.withConnection path $ \db -> do
        integrity <- SQL.query_ db "PRAGMA integrity_check" :: IO [SQL.Only Text]
        assert "Registry integrity check failed." (integrity == [SQL.Only "ok"])
        contacts <- contents db "contact_links"
        generated <- contents db "generated_links"
        assert "Unexpected contact link rows." (contacts == [SQL.Only contact])
        assert "Unexpected generated link rows." (generated == map SQL.Only (sort [group, invitation, "after-full"]))
        columns <- SQL.query_ db "SELECT name FROM pragma_table_info('contact_links') UNION ALL SELECT name FROM pragma_table_info('generated_links')" :: IO [SQL.Only Text]
        assert "Link registry has unexpected user columns." (columns == replicate 2 (SQL.Only "uri"))
    withLinkRegistry path budget $ \registry -> do
        recordLink registry ContactLink contact
        rejected (recordNewLink registry invitation) >>= assert "A restart lost duplicate protection."
    let encryptedPath = dir </> "protected.sqlite3"
        identity = B.replicate 64 97
        separate = B.replicate 64 98
        invalidKey raw = rejected (linkKey identity raw >> pure ()) >>= assert "Invalid registry credential accepted."
    mapM_ invalidKey [identity, B.take 63 separate, separate <> "\n\n", B.cons 39 (B.tail separate), B.replicate 64 103]
    good <- linkKey identity (separate <> "\n")
    wrong <- linkKey identity (B.replicate 64 99)
    let protected = withLinkRegistryKey (Just good) encryptedPath budget
        openOnly k file = withLinkRegistryKey k file budget (const $ pure ())
    rejected (openOnly (Just good) path) >>= assert "Plaintext registry silently converted."
    protected $ \registry -> do
        recordLink registry ContactLink contact
        recordNewLink registry invitation
        status <- registryStatus registry
        assert "Encrypted archive lost its page budget." ("effective_limit_bytes=65536" `elem` T.lines status)
    -- Take the reference bytes after close. Compare them again after failed
    -- opens to detect accidental reinitialization with a different key.
    ciphertext <- B.readFile encryptedPath
    assert "Unexpected encrypted registry size." (not (B.null ciphertext) && toInteger (B.length ciphertext) <= toInteger budget)
    assert "Plaintext found in protected archive."
        $ not
        $ any (`B.isInfixOf` ciphertext) ["SQLite format 3\NUL", "test-contact", "test-invitation", "generated_links"]
    rejected (openOnly Nothing encryptedPath) >>= assert "Encrypted registry accepted without a key."
    rejected (openOnly (Just wrong) encryptedPath) >>= assert "Wrong registry key accepted."
    B.readFile encryptedPath >>= assert "Rejected open changed the encrypted registry." . (== ciphertext)
    protected $ \registry -> do
        hasRegisteredLinks registry >>= assert "Encrypted registry lost its history."
        rejected (recordNewLink registry invitation) >>= assert "Encrypted registry forgot a duplicate."
        rejected (recordNewLink registry contact) >>= assert "Encrypted registry lost cross-table uniqueness."
    let encryptedWal = encryptedPath <> "-wal"
    B.writeFile encryptedWal ""
    setFileMode encryptedWal 0o600
    rejected (openOnly (Just good) encryptedPath) >>= assert "Encrypted archive accepted a WAL sidecar."
    removeFile encryptedWal
    SQL.withConnection encryptedPath $ \db -> do
        let fixtureKey = SQL.Query $ "PRAGMA key = '" <> T.replicate 64 "b" <> "'"
        applied <- SQL.query_ db fixtureKey :: IO [SQL.Only Text]
        assert "Cannot key disposable archive." (applied == [SQL.Only "ok"])
        pages <- SQL.query_ db "PRAGMA cipher_integrity_check" :: IO [SQL.Only Text]
        structure <- SQL.query_ db "PRAGMA integrity_check" :: IO [SQL.Only Text]
        assert "Encrypted registry integrity failure." (null pages && structure == [SQL.Only "ok"])
        mode <- SQL.query_ db "PRAGMA journal_mode=WAL" :: IO [SQL.Only Text]
        assert "Cannot prepare encrypted WAL fixture." (mode == [SQL.Only "wal"])
    rejected (openOnly (Just good) encryptedPath) >>= assert "Closed encrypted WAL archive accepted."
    removeFile encryptedPath
    rejected (openOnly (Just good) encryptedPath) >>= assert "Lost encrypted registry recreated."
    let alias = dir </> "alias.sqlite3"
    createSymbolicLink path alias
    rejected (withLinkRegistry alias budget (const $ pure ())) >>= assert "Link registry followed a symlink."
    let openRegistry = withLinkRegistry path budget (const $ pure ())
        wal = path <> "-wal"
        journal = path <> "-journal"
    createLink path (dir </> "hardlink")
    rejected openRegistry >>= assert "Link registry accepted a multiply linked database."
    removeFile (dir </> "hardlink")
    setFileMode path 0o640
    rejected openRegistry >>= assert "Link registry accepted group access."
    setFileMode path 0o600
    createSymbolicLink path journal
    rejected openRegistry >>= assert "Link registry followed a journal symlink."
    removeFile journal
    B.writeFile wal ""
    setFileMode wal 0o600
    rejected openRegistry >>= assert "Link registry opened with a stray WAL."
    removeFile wal
    SQL.withConnection path $ \db -> do
        mode <- SQL.query_ db "PRAGMA journal_mode=WAL" :: IO [SQL.Only Text]
        assert "The disposable database could not switch to WAL mode." (mode == [SQL.Only "wal"])
    rejected openRegistry >>= assert "Link registry accepted a closed WAL database."
    SQL.withConnection path $ \db -> do
        mode <- SQL.query_ db "PRAGMA journal_mode=DELETE" :: IO [SQL.Only Text]
        assert "The disposable database could not switch to rollback mode." (mode == [SQL.Only "delete"])
        SQL.execute_ db "CREATE TABLE unexpected_data(value TEXT)"
    rejected openRegistry >>= assert "Registry accepted an unrecognized schema."
    withLinkRegistry (dir </> "generated-only.sqlite3") budget $ \registry -> do
        recordNewLink registry invitation
        hasRegisteredLinks registry >>= assert "An issued invitation alone must establish prior identity history."
    let crashPath = dir </> "crash.sqlite3"
        crashBudget = 1048576
    withLinkRegistry crashPath crashBudget $ \registry ->
        recordLink registry ContactLink contact
    -- No open parent connection is inherited by the child. Exit before
    -- COMMIT and without closing the writer to leave a rollback journal.
    writer <- forkProcess $ SQL.withConnection crashPath $ \db -> do
        SQL.execute_ db "PRAGMA cache_size=1"
        SQL.execute_ db "BEGIN IMMEDIATE"
        SQL.execute db "INSERT INTO generated_links(uri) VALUES (?)" (SQL.Only $ T.replicate 32768 "x")
        exitImmediately (ExitFailure 86)
    result <- getProcessStatus True False writer
    assert "Child failed before interrupting the registry transaction." (result == Just (Exited $ ExitFailure 86))
    doesFileExist (crashPath <> "-journal") >>= assert "Interrupted writer left no rollback journal."
    withLinkRegistry crashPath crashBudget $ \registry -> do
        recordLink registry ContactLink contact
        recordNewLink registry invitation
    SQL.withConnection crashPath $ \db -> do
        integrity <- SQL.query_ db "PRAGMA integrity_check" :: IO [SQL.Only Text]
        assert "Registry integrity check failed." (integrity == [SQL.Only "ok"])
        contacts <- contents db "contact_links"
        generated <- contents db "generated_links"
        assert "Recovery lost a committed link or retained interrupted data." $
            contacts == [SQL.Only contact] && generated == [SQL.Only invitation]
    B.writeFile crashPath ""
    rejected (withLinkRegistry crashPath crashBudget (const $ pure ())) >>= assert "A truncated registry was silently replaced."
    removeFile crashPath
    rejected (withLinkRegistry crashPath crashBudget (const $ pure ())) >>= assert "A lost registry was silently replaced."
    doesFileExist crashPath >>= assert "Refusal created an empty replacement registry." . not
