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

module StoreSpec (storeTests) where

import Control.Exception (bracket, try)
import Control.Monad (unless)
import Control.Monad.Except (runExceptT)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Data.Text (Text)
import Data.Time.Clock (getCurrentTime)
import Ianus.Contact (currentRequestConnection)
import Ianus.Database (Only (..), invitationBytes, invitationIdentity, invitationLength)
import Ianus.Public.Command (GroupRequest (GroupLinkRequest), PublicOperation (DirectCommand, GroupCommand))
import Ianus.Public.Source.State (Transfer (..), storedTransfer)
import Ianus.Security (AdminError)
import Ianus.Storage
import Ianus.Upstream (toDBOptsForIanus)
#ifndef dbPostgres
import Ianus.Upstream (openMemoryStore)
#endif
import Simplex.Chat.Options.DB (ChatDbOpts (..), agentSuffix, chatDBFunctions, chatSuffix)
import Simplex.Chat.Store (createChatStore, withTransaction)
import Simplex.Chat.Store.Profiles (createUserRecordAt, getUsers)
import Simplex.Chat.Types (AgentUserId (..), User (User, activeUser, userId), aUserId, profileFromName)
import Simplex.Messaging.Agent.Env.SQLite (createAgentStore)
import Simplex.Messaging.Agent.Store.AgentStore (createUserRecord, getUserIds)
import Simplex.Messaging.Agent.Store.Common (DBStore (dbNew))
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Agent.Store.Interface (closeDBStore)
import Simplex.Messaging.Agent.Store.Shared (MigrationConfig (MigrationConfig), MigrationConfirmation (MCYesUp))
#if defined(dbPostgres)
import Data.Char (isAlphaNum, isAscii)
import Data.Either (isLeft)
import Data.List (stripPrefix)
import Data.Word (Word16, Word32)
import Database.PostgreSQL.Simple qualified as PG
import Database.PostgreSQL.Simple.Types (Binary (Binary))
import System.Directory (doesFileExist)
import System.Environment (lookupEnv)
#else
import Simplex.Messaging.Agent.Store.SQLite.DB (TrackQueries (TQOff))
import System.IO (IOMode (ReadMode), withBinaryFile)
#endif
import System.Directory (removeDirectoryRecursive, removeFile)
import System.Posix.Files (createLink, createSymbolicLink, setFileMode)
import System.Posix.Temp (mkdtemp)
#ifndef dbPostgres
import LinkRegistrySpec (linkRegistryTests)
#endif

checkProvider :: IO ()
#if defined(dbPostgres)
checkProvider = do
    result <- try requireEncryptionBackend :: IO (Either AdminError ())
    unless (either (const True) (const False) result) $ fail "Unexpected SQLCipher provider."
    socket <- lookupEnv "IANUS_CI_PG_SOCKET"
    hosted <- lookupEnv "GITHUB_ACTIONS"
    case socket of
        Just path -> checkPostgres path
        Nothing | hosted == Just "true" -> fail "Missing disposable PostgreSQL socket in Actions."
        Nothing -> pure ()

-- Only the isolated cluster created by the hosted job is eligible. Never
-- fall back to a default server or use an operator's connection string.
checkPostgres :: FilePath -> IO ()
checkPostgres socket = do
    case stripPrefix "/tmp/ianus." socket of
        Just suffix | length suffix == 8 && all (\c -> isAscii c && isAlphaNum c) suffix -> pure ()
        _ -> fail "Expected the hosted job's private PostgreSQL socket directory."
    disposable <- doesFileExist (socket <> "/pgdata/PG_VERSION")
    unless disposable $ fail "Missing disposable PostgreSQL cluster."
    let dsn = "host=" <> socket <> " hostaddr='' port=5432 dbname=postgres"
    checkMigration $ ChatDbOpts dsn "ianus_test" 1 True

checkUnsignedFields :: PG.Connection -> IO ()
checkUnsignedFields db = do
    bounds <- PG.query_ db "SELECT 0::bigint,65535::bigint,0::bigint,4294967295::bigint" :: IO [(Word16, Word16, Word32, Word32)]
    let reject16 query = isLeft <$> try @PG.ResultError (PG.query_ db query :: IO [PG.Only Word16])
        reject32 query = isLeft <$> try @PG.ResultError (PG.query_ db query :: IO [PG.Only Word32])
    rejected <- sequence [reject16 "SELECT -1::bigint", reject16 "SELECT 65536::bigint", reject32 "SELECT -1::bigint", reject32 "SELECT 4294967296::bigint"]
    unless (bounds == [(0, maxBound, 0, maxBound)] && and rejected) $
        fail "PostgreSQL unsigned field conversion crossed a type boundary."
#else
checkProvider = do
    requireEncryptionBackend
    linkRegistryTests
    bracket (mkdtemp "/tmp/ianus-migration-XXXXXX") removeDirectoryRecursive $ \dir -> do
        let prefix = databasePrefix dir
        checkMigration $ ChatDbOpts prefix "disposable-passphrase" TQOff True
        mapM_ (checkHeader . (prefix <>)) [chatSuffix, agentSuffix]
  where
    checkHeader path = do
        header <- withBinaryFile path ReadMode (\h -> B.hGet h 16)
        unless (B.length header == 16 && header /= "SQLite format 3\NUL") $
            fail "Expected a SQLCipher identity store."
#endif

-- Keep backend differences outside the shared migration and query blocks.
checkNewStore :: DBStore -> IO ()
reopenOptions :: ChatDbOpts -> ChatDbOpts
#if defined(dbPostgres)
checkNewStore chat = withTransaction chat checkUnsignedFields
reopenOptions options = options{dbCreateSchema = False}

binaryParam :: B.ByteString -> Binary B.ByteString
binaryParam = Binary
#else
checkNewStore _ = pure ()
reopenOptions = id

binaryParam :: B.ByteString -> B.ByteString
binaryParam = id
#endif

-- Exercise both upstream migration histories and their native identity
-- mapping without starting a controller, agent worker or network client.
checkMigration :: ChatDbOpts -> IO ()
checkMigration options = do
    let migration = MigrationConfig MCYesUp (Just "")
        checked :: Either e DBStore -> IO DBStore
        checked = either (const $ fail "Disposable store migration failed.") pure
        openPair :: ChatDbOpts -> (DBStore -> DBStore -> IO a) -> IO a
        openPair opts use =
            bracket (createChatStore (toDBOptsForIanus opts chatSuffix False chatDBFunctions) migration >>= checked) closeDBStore $ \chat ->
                bracket (createAgentStore (toDBOptsForIanus opts agentSuffix False []) migration >>= checked) closeDBStore $ use chat
    (uid, aid) <- openPair options $ \chat agent -> do
        unless (dbNew chat && dbNew agent) $ fail "Expected two new disposable stores."
        checkNewStore chat
        agentId <- withTransaction agent createUserRecord
        now <- getCurrentTime
        created <- withTransaction chat $ \db ->
            runExceptT $ createUserRecordAt db (AgentUserId agentId) False False (profileFromName "Fixture") True now
        case created of
            Right User{userId = createdId} -> pure (createdId, agentId)
            Left _ -> fail "Cannot create a disposable identity."
    openPair (reopenOptions options) $ \chat agent -> do
        unless (not (dbNew chat || dbNew agent)) $ fail "Replaced an existing store."
        withTransaction chat $ \chatDB -> withTransaction agent (requireQuiescentTransfers chatDB)
        withTransaction chat $ checkInvitationFields uid
        checkMissingRequests chat uid
        withTransaction agent $ checkTransferFields aid
        users <- withTransaction chat getUsers
        agents <- withTransaction agent getUserIds
        case users of
            [u@User{activeUser = True, userId = restored}] | restored == uid && aUserId u == aid && agents == [aid] -> pure ()
            _ -> fail "Reopening changed the chat and agent identity mapping."

-- Run the real delivery and native mention joins against each migrated
-- schema. Only the expected absence of a request may fail authorization.
checkMissingRequests :: DBStore -> Int64 -> IO ()
checkMissingRequests chat uid = do
    let denied operation = do
            result <- try @AdminError $ currentRequestConnection chat uid 1 operation
            case result of
                Left _ -> pure ()
                Right _ -> fail "An absent chat item authorized a reply."
    denied $ DirectCommand 1 "/invite"
    denied $ GroupCommand 1 1 "@Porta /link" (GroupLinkRequest Nothing False)
    _ <-
        withTransaction chat $ \db ->
            DB.query
                db
                ( "SELECT "
                    <> invitationBytes
                    <> " FROM groups WHERE user_id=? AND group_id=? AND use_relays=0"
                    <> " AND business_chat IS NULL AND "
                    <> invitationLength
                    <> " BETWEEN 1 AND 65536"
                )
                (uid, 1 :: Int64) ::
                IO [Only B.ByteString]
    pure ()

-- No worker runs against these disposable stores. Check the actual MQ
-- column types, the ownership filter and a cancellation during encryption.
checkTransferFields :: Int64 -> DB.Connection -> IO ()
checkTransferFields aid db = do
    let path = "/fixture/ianus.tar.gz"
        token = binaryParam (B.pack [0, 128, 255])
    DB.execute
        db
        ( "INSERT INTO snd_files (snd_file_entity_id, user_id, num_recipients, key, nonce, path, status, deleted)"
            <> " VALUES (?, ?, 1, ?, ?, ?, 'encrypting', 1)"
        )
        (token, aid, token, token, path)
    held <- storedTransfer db aid path
    otherOwner <- storedTransfer db (aid + 1) path
    otherPath <- storedTransfer db aid (path <> ".other")
    DB.execute db "UPDATE snd_files SET status='complete' WHERE user_id=? AND path=?" (aid, path)
    released <- storedTransfer db aid path
    unless (held == Pending && released == Released && otherOwner == Unrecorded && otherPath == Unrecorded) $
        fail "Source cleanup lost its agent owner, pathname or transfer status."

-- Project the actual columns after migration. Supply synthetic binary values
-- without creating a contact, an invitation or a network connection.
checkInvitationFields :: Int64 -> DB.Connection -> IO ()
checkInvitationFields uid db = do
    let token = B.pack [0, 171, 255]
        queue = B.pack [255, 0, 128, 1]
        params = (uid, binaryParam token, uid, binaryParam queue)
    rows <-
        DB.query
            db
            ( "WITH r AS (SELECT agent_invitation_id FROM contact_requests WHERE user_id=? UNION ALL SELECT ?), "
                <> "q AS (SELECT inv_queue_info FROM groups WHERE user_id=? AND use_relays=0 AND business_chat IS NULL UNION ALL SELECT ?) "
                <> "SELECT "
                <> invitationIdentity
                <> ", "
                <> invitationBytes
                <> " FROM r CROSS JOIN q"
            )
            params ::
            IO [(Text, B.ByteString)]
    unless (rows == [("00ABFF", queue)]) $
        fail "Unexpected invitation identity or queue encoding after migration."

-- checkProvider also runs SQLite registry tests in their own directory.
-- The files below model identity layout without opening them as stores.
storeTests :: IO ()
storeTests = bracket (mkdtemp "/tmp/ianus-store-XXXXXX") removeDirectoryRecursive $ \dir -> do
    checkProvider
    let prefix = databasePrefix dir
        chat = prefix <> "_chat.db"
        agent = prefix <> "_agent.db"
        writePrivate path bytes = B.writeFile path bytes >> setFileMode path 0o600
        state expected =
            inspectStores prefix >>= \actual ->
                unless (actual == expected) $ fail "Unexpected database preflight result."
        refused = do
            result <- try (inspectStores prefix) :: IO (Either AdminError StoreState)
            case result of
                Left _ -> pure ()
                Right _ -> fail "Unsafe database state was admitted."
    let pg = prefix <> "-pg"
        deniedPG path = do
            result <- try (inspectPostgresDirectory path) :: IO (Either AdminError Bool)
            case result of
                Left _ -> pure ()
                Right _ -> fail "Unsafe PostgreSQL state was admitted."
    -- A binding without the establishment marker models an interruption
    -- between persisting the token and completing controller initialization.
    initial <- inspectPostgresDirectory pg
    unless (not initial) $ fail "Expected a new PostgreSQL directory."
    writePrivate (pg <> ".postgres") (B.replicate 32 97)
    deniedPG pg
    markEstablished pg
    bound <- inspectPostgresDirectory pg
    unless bound $ fail "Missing PostgreSQL binding."
    writePrivate (pg <> "_chat.db-wal") B.empty
    deniedPG pg
    writePrivate (prefix <> ".postgres") (B.replicate 32 97)
    refused
    removeFile (prefix <> ".postgres")
    state FreshStores
    issued <- addressWasPublished prefix
    unless (not issued) $ fail "Fresh state carried an issued-address marker."
    markAddressPublished prefix
    addressWasPublished prefix >>= \exists -> unless exists $ fail "Lost issued-address marker."
    refused
    otherPrefix <- inspectStores (dir <> "/other")
    unless (otherPrefix == FreshStores) $ fail "Issued address affected a different database prefix."
    setFileMode (prefix <> ".address-issued") 0o640
    refused
    removeFile (prefix <> ".address-issued")
    withDirectoryLock dir (pure ())
    let lock = dir <> "/.ianus.lock"
        alias = dir <> "/extra-lock-link"
    withDirectoryLock dir $ do
        -- An input opened and closed during the session must not unlock the
        -- storage directory. A second open description in-process must conflict.
        _ <- B.readFile lock
        nested <- try (withDirectoryLock dir $ pure ()) :: IO (Either AdminError ())
        case nested of
            Left _ -> pure ()
            Right () -> fail "Closing an unrelated descriptor released instance exclusion."
    withDirectoryLock dir (pure ())
    createLink lock alias
    unsafeLock <- try (withDirectoryLock dir (pure ())) :: IO (Either AdminError ())
    case unsafeLock of
        Left _ -> pure ()
        Right () -> fail "The process locked a multiply linked file."
    removeFile alias
    recordRevocation dir
    refused
    other <- inspectStores (dir <> "/peer")
    unless (other == FreshStores) $ fail "Revocation affected a different database prefix."
    clearRevocation dir
    createSymbolicLink (dir <> "/gone") chat
    refused
    removeFile chat
    writePrivate (agent <> "-wal") B.empty
    refused
    removeFile (agent <> "-wal")
    writePrivate chat (B.singleton 1)
    refused
    createLink chat agent
    refused
    removeFile agent
    writePrivate agent B.empty
    refused
    writePrivate agent (B.singleton 1)
    state ExistingStores
    importedTransfers prefix
    setFileMode chat 0o640
    refused
    setFileMode chat 0o600
    writePrivate (agent <> "-wal") B.empty
    setFileMode (agent <> "-wal") 0o620
    refused
    removeFile (agent <> "-wal")
    let otherFile = dir <> "/unrelated"
    writePrivate otherFile B.empty
    createLink otherFile (dir <> "/address.revoked")
    refused
    removeFile (dir <> "/address.revoked")
    state ExistingStores
    recordRevocation dir
    state EstablishedStores
    clearRevocation dir
    state ExistingStores
    createLink chat (agent <> ".bak")
    refused
    removeFile (agent <> ".bak")
    createSymbolicLink (dir <> "/gone") (chat <> ".bak")
    refused
    removeFile (chat <> ".bak")
    markAddressPublished prefix
    state EstablishedStores
    clearRevocation dir
    state EstablishedStores
    let scoped = dir <> "/scoped"
    recordGroupLinkAttempt scoped 41
    attempted <- groupLinkAttempted scoped 41
    different <- groupLinkAttempted scoped 42
    otherIdentity <- groupLinkAttempted prefix 41
    unless (attempted && not different && not otherIdentity) $
        fail "Group link intent crossed group or identity boundaries."
    orphan <- try (inspectStores scoped) :: IO (Either AdminError StoreState)
    case orphan of
        Left _ -> pure ()
        Right _ -> fail "An orphaned group link history was treated as a fresh identity."
    markEstablished prefix
    state EstablishedStores
    deniedPG prefix
    removeFile chat
    removeFile agent
    refused

importedTransfers :: FilePath -> IO ()
#if defined(dbPostgres)
-- Unmarked external store imports are only supported by SQLite.
importedTransfers prefix = do
    result <- try (inspectPostgresDirectory prefix) :: IO (Either AdminError Bool)
    case result of
        Left _ -> pure ()
        Right _ -> fail "PostgreSQL accepted an unmarked SQLite import."
#else
-- Isolate the preflight predicates from on-disk identities and credentials.
importedTransfers _ = memory $ \chat -> memory $ \agent -> do
    DB.execute_ chat "CREATE TABLE files (file_id INTEGER PRIMARY KEY, cancelled INTEGER)"
    DB.execute_ chat "CREATE TABLE rcv_files (file_id INTEGER, file_status TEXT NOT NULL, to_receive INTEGER)"
    DB.execute_ chat "CREATE TABLE snd_files (file_id INTEGER, file_status TEXT NOT NULL)"
    DB.execute_ agent "CREATE TABLE rcv_files (deleted INTEGER NOT NULL, status TEXT NOT NULL)"
    DB.execute_ agent "CREATE TABLE snd_files (deleted INTEGER NOT NULL, status TEXT NOT NULL)"
    DB.execute_ agent "CREATE TABLE deleted_snd_chunk_replicas (id INTEGER)"
    let inspect = requireQuiescentTransfers chat agent
        deny = do
            result <- try inspect :: IO (Either AdminError ())
            unless (either (const True) (const False) result) $ fail "Imported work escaped transfer preflight."
    DB.execute_ chat "INSERT INTO files VALUES (1,NULL)"
    DB.execute_ chat "INSERT INTO rcv_files VALUES (1,'new',NULL)"
    DB.execute_ agent "INSERT INTO snd_files VALUES (0,'complete'),(0,'error'),(1,'uploading')"
    inspect
    DB.execute_ chat "UPDATE rcv_files SET to_receive=1"
    deny
    DB.execute_ chat "UPDATE files SET cancelled=1"
    deny
    DB.execute_ chat "UPDATE files SET cancelled=NULL"
    DB.execute_ chat "UPDATE rcv_files SET file_status='cancelled'"
    DB.execute_ chat "INSERT INTO snd_files VALUES (1,'accepted')"
    deny
    DB.execute_ chat "UPDATE snd_files SET file_status='complete'"
    DB.execute_ agent "INSERT INTO rcv_files VALUES (0,'receiving')"
    deny
    DB.execute_ agent "UPDATE rcv_files SET status='complete'"
    DB.execute_ agent "INSERT INTO snd_files VALUES (0,'new')"
    deny
    DB.execute_ agent "UPDATE snd_files SET deleted=1"
    DB.execute_ agent "INSERT INTO deleted_snd_chunk_replicas VALUES (1)"
    deny
  where
    memory = bracket openMemoryStore DB.close
#endif
