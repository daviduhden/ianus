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
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}

module Ianus.Public.Source (SourceQueue, withSourceWorker, requestSource, sourceReport) where

import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM
import Control.Exception (Handler (..), IOException, catch, catches, finally, onException)
import Control.Monad (forever, unless, void, when)
import Data.ByteString.Char8 qualified as B
import Data.FileEmbed (embedFile)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.Contact (Gateway, gatewayPrefix, gatewaySession, withGatewayController)
import Ianus.Group (checkSourceGroup)
import Ianus.Public.Language (Language, translate)
import Ianus.Public.Session (Peer (..), reference, reserveSource)
import Ianus.Public.Session qualified as S
import Ianus.Public.Source.State qualified as State
import Ianus.Security (AdminError, reject)
import Ianus.Simplex.Command (sendGuardedDirect, sendGuardedGroupCmd)
import Simplex.Chat.Controller (ChatCommand (APISendMessages), ChatController (currentUser, smpAgent), ChatResponse (CRNewChatItems), ComposedMessage (ComposedMessage), SendRef (SRDirect, SRGroup))
import Simplex.Chat.Messages (AChatItem (AChatItem), ChatInfo (DirectChat, GroupChat), SChatType (SCTDirect, SCTGroup))
import Simplex.Chat.Messages.CIContent (SMsgDirection (SMDSnd))
import Simplex.Chat.Protocol (MsgContent (MCFile), MsgPriority (MPNormal))
import Simplex.Chat.Store (withTransaction)
import Simplex.Chat.Types (IsContact (contactId'), User (User, activeUser, userId), aUserId, groupId')
import Simplex.Messaging.Agent.Client (agentClientStore)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Crypto.File qualified as CF
import Simplex.Messaging.Encoding.String (strEncode)
import Simplex.Messaging.Transport.Client (SocksAuth (..), SocksProxyWithAuth (..))
import System.Directory (doesFileExist)
import System.Exit (ExitCode (ExitSuccess))
import System.IO (IOMode (ReadWriteMode), withFile)
import System.Process (CreateProcess (..), StdStream (UseHandle), interruptProcessGroupOf, proc, waitForProcess, withCreateProcess)
import System.Timeout (timeout)

-- One pending job can wait while another runs. A job captures the original
-- peer and request checks so the worker never needs to look up a new target.
newtype SourceQueue = SourceQueue (TMVar (IO ()))

-- One supervised worker. Neither a slow GitHub connection nor gzip holds
-- the controller lock or the public command worker.
withSourceWorker :: Gateway -> (SourceQueue -> IO a) -> IO a
withSourceWorker gw use = do
    jobs <- newEmptyTMVarIO
    let session = gatewaySession gw
        locked = State.withSourceAccess (S.sourceBusy session) True
        denied = atomically $ S.incrementCount (S.sourceDenied session)
        supervised micros action =
            (timeout micros action >>= maybe denied pure)
                `catches` [ Handler $ \(_ :: IOException) -> denied
                          , Handler $ \(_ :: AdminError) -> denied
                          ]
        cleanup = supervised 5000000 $ void $ scan gw True
        worker = forever $ do
            tick <- registerDelay 60000000
            next <-
                atomically $
                    (Just <$> takeTMVar jobs)
                        `orElse` (readTVar tick >>= check >> pure Nothing)
            void $ locked $ case next of
                Nothing -> cleanup
                Just job -> do
                    atomically $ writeTVar (S.sourceQueued session) False
                    supervised 40000000 job `finally` cleanup
    -- Reconcile before serving requests, even when downloads are disabled.
    void $ locked cleanup
    withAsync worker (\thread -> link thread >> use (SourceQueue jobs))
        `finally` void (locked cleanup)

-- Repeat the checks before charging, after dequeue, after the download
-- and inside the guarded send. The validation hook runs under locks and
-- must not acquire the gateway mutex again.
requestSource :: SourceQueue -> Config -> Gateway -> Peer -> Language -> IO () -> (T.Text -> IO ()) -> IO ()
requestSource (SourceQueue jobs) cfg gw peer lang validate answer = do
    let tr = translate lang
        unavailable = answer $ tr "Source archive unavailable." "Archivo de código no disponible." "Архив исходного кода недоступен." "源码压缩包暂不可用。" <> "\nhttps://github.com/daviduhden/ianus"
        busy = answer $ tr "Source request limit reached. Try again later." "Límite de solicitudes de código alcanzado. Inténtalo más tarde." "Лимит запросов исходного кода исчерпан. Попробуйте позже." "源码请求已达上限，请稍后重试。"
        checkPeer cc = do
            validate
            case peer of
                Direct{} -> pure ()
                Member gid _ _ -> checkSourceGroup cfg cc gid
        run = do
            withGatewayController gw $ \_ cc -> checkPeer cc
            summary <- scan gw True
            if State.pending summary /= 0
                then busy
                else do
                    owner <- withGatewayController gw $ \_ cc -> activeOwner cc
                    dir <- State.newSourceJob (sourceRoot gw) owner . T.unpack =<< reference
                    ok <- prepare cfg dir `catch` \(_ :: IOException) -> pure False
                    if ok
                        then withGatewayController gw $ \_ cc -> do
                            path <- State.readyArchive owner dir
                            let stillEligible = do
                                    activeOwner cc >>= \current -> unless (current == owner) $ reject "Source owner changed."
                                    checkPeer cc
                            stillEligible
                            sendArchive cc peer stillEligible path
                        else unavailable
    eligible <-
        if cfgSourceEnabled cfg
            then (withGatewayController gw (\_ cc -> checkPeer cc) >> pure True) `catch` \(_ :: AdminError) -> pure False
            else pure False
    if not eligible
        then unavailable
        else do
            now <- getMonotonicTimeNSec
            -- A full slot returns False without retrying the transaction,
            -- so an allowed attempt still spends the download budget.
            queued <- atomically $ do
                allowed <- reserveSource (gatewaySession gw) now peer
                accepted <- if allowed then tryPutTMVar jobs run else pure False
                let session = gatewaySession gw
                if accepted then writeTVar (S.sourceQueued session) True else S.incrementCount (S.sourceDenied session)
                pure accepted
            unless queued busy

-- The embedded helper owns endpoint selection and archive policy. Give it
-- a private working directory and only the local proxy settings as inputs.
-- Replacing the environment keeps service credentials out of the child.
prepare :: Config -> FilePath -> IO Bool
prepare cfg dir = do
    (proxy, mode) <- case cfgProxy cfg of
        Nothing -> pure ("", "")
        Just (SocksProxyWithAuth auth endpoint) -> do
            isolation <- case auth of
                SocksIsolateByAuth -> pure "isolate"
                SocksAuthNull -> pure ""
                _ -> reject "Unsupported source proxy authentication."
            pure (B.unpack $ strEncode endpoint, isolation)
    systemPython <- doesFileExist "/usr/bin/python3"
    let python = if systemPython then "/usr/bin/python3" else "/usr/local/bin/python3"
        program = B.unpack $(embedFile "scripts/source-archive.py")
        child sink =
            (proc python ["-I", "-S", "-B", "-c", program, proxy, mode])
                { cwd = Just dir
                , env = Just [("PATH", "/usr/bin:/bin:/usr/local/bin")]
                , close_fds = True
                , create_group = True
                , std_in = UseHandle sink
                , std_out = UseHandle sink
                , std_err = UseHandle sink
                }
    result <- timeout 26000000 $ withFile "/dev/null" ReadWriteMode $ \sink ->
        withCreateProcess (child sink) $ \_ _ _ handle ->
            waitForProcess handle `onException` interruptProcessGroupOf handle
    pure (result == Just ExitSuccess)

sourceRoot :: Gateway -> FilePath
sourceRoot gw = gatewayPrefix gw <> ".source-tmp"

activeOwner :: ChatController -> IO Int64
activeOwner cc =
    readTVarIO (currentUser cc) >>= \case
        Just user@User{activeUser = True} -> pure (aUserId user)
        _ -> reject "No active source transfer owner."

-- A prepared send has already stored the absolute path. Even after an
-- unconfirmed send the agent may need it to resume encryption on restart.
-- Treat every unknown status and multiple records as pending.
scan :: Gateway -> Bool -> IO State.SourceSummary
scan gw clean = withGatewayController gw $ \_ cc -> do
    owner <- activeOwner cc
    let lookupTransfer :: FilePath -> IO State.Transfer
        lookupTransfer path = do
            rows <- withTransaction (agentClientStore $ smpAgent cc) $ \db ->
                DB.query
                    db
                    "SELECT deleted, COALESCE(failed,0), status FROM snd_files WHERE user_id=? AND path=? LIMIT 2"
                    (owner, path)
            pure $ State.classifyTransfer rows
    State.reconcile clean (sourceRoot gw) owner lookupTransfer
        `catch` \(_ :: DB.SQLError) -> reject "Cannot inspect source transfers."

-- Local socket only. Never return agent identifiers, paths or peer names.
sourceReport :: Gateway -> Bool -> IO T.Text
sourceReport gw clean = do
    let session = gatewaySession gw
    report <- State.withSourceAccess (S.sourceBusy session) False $ scan gw clean
    queued <- readTVarIO (S.sourceQueued session)
    when (clean && report == Nothing) $ reject "Source worker busy."
    let field label value = label <> "=" <> T.pack (show (value :: Int))
    pure $
        T.intercalate
            "\n"
            [ field "owned" (maybe 0 State.owned report)
            , field "pending" (maybe 0 State.pending report)
            , field "reclaimable" (maybe 0 State.reclaimable report)
            , field "removed" (maybe 0 State.removed report)
            , field "busy" (maybe 1 (const 0) report)
            , field "queued" (fromEnum queued)
            ]

sendArchive :: ChatController -> Peer -> IO () -> FilePath -> IO ()
sendArchive cc peer validate path = do
    let message = ComposedMessage (Just $ CF.plain path) Nothing (MCFile "") mempty MPNormal
        send target = APISendMessages target False Nothing False (message :| [])
        failed :: IO a
        failed = reject "Source submission unconfirmed."
    owner <- readTVarIO (currentUser cc) >>= maybe failed (pure . userId)
    case peer of
        Direct cid _ ->
            sendGuardedDirect cc cid validate (send $ SRDirect cid) >>= \case
                Right (CRNewChatItems User{userId} [AChatItem SCTDirect SMDSnd (DirectChat ct) _])
                    | owner == userId && contactId' ct == cid -> pure ()
                _ -> failed
        Member gid _ _ ->
            sendGuardedGroupCmd cc gid validate (send $ SRGroup gid Nothing False) >>= \case
                Right (CRNewChatItems User{userId} [AChatItem SCTGroup SMDSnd (GroupChat group Nothing) _])
                    | owner == userId && groupId' group == gid -> pure ()
                _ -> failed
