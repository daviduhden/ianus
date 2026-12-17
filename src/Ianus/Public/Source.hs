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

module Ianus.Public.Source (SourceQueue, withSourceWorker, requestSource) where

import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM
import Control.Exception (Handler (..), IOException, catch, catches, finally)
import Control.Monad (forM_, forever, unless, void, when)
import Data.ByteString.Char8 qualified as B
import Data.FileEmbed (embedFile)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.Contact (Gateway, gatewayPrefix, gatewaySession, withGatewayController)
import Ianus.Database (Only (..))
import Ianus.Group (checkSourceGroup)
import Ianus.Public.Language (Language, translate)
import Ianus.Public.Session (Peer (..), reference, reserveSource)
import Ianus.Public.Session qualified as S
import Ianus.Security (AdminError, checkPrivateDirectory, ensurePrivateDirectory, reject)
import Ianus.Simplex.Command (sendGuardedDirect, sendGuardedGroupCmd)
import Ianus.Storage (fileStatus)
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
import System.Directory (createDirectory, doesFileExist, listDirectory, removeDirectoryRecursive)
import System.Exit (ExitCode (ExitSuccess))
import System.FilePath ((</>))
import System.IO (IOMode (ReadWriteMode), withFile)
import System.Process (CreateProcess (..), StdStream (UseHandle), proc, waitForProcess, withCreateProcess)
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
        worker = forever $ do
            next <- timeout 60000000 $ atomically $ do
                job <- takeTMVar jobs
                writeTVar (S.sourceQueued session) False
                writeTVar (S.sourceBusy session) True
                pure job
            let action = maybe (void $ reap gw) id next
            void (timeout 40000000 action)
                `finally` atomically (writeTVar (S.sourceBusy session) False)
                `catches` [ Handler $ \(_ :: IOException) -> pure ()
                          , Handler $ \(_ :: AdminError) -> pure ()
                          ]
    withAsync worker $ \thread -> link thread >> use (SourceQueue jobs)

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
            ready <- reap gw
            if not ready
                then busy
                else do
                    let root = gatewayPrefix gw <> ".source-tmp"
                    ensurePrivateDirectory root
                    dir <- (root </>) . T.unpack <$> reference
                    createDirectory dir
                    checkPrivateDirectory dir
                    ok <- prepare cfg dir `catch` \(_ :: IOException) -> pure False
                    if ok
                        then withGatewayController gw $ \_ cc -> do
                            checkPeer cc
                            sendArchive cc peer (checkPeer cc) (dir </> "ianus.tar.gz")
                        else removeDirectoryRecursive dir >> unavailable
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
                , std_in = UseHandle sink
                , std_out = UseHandle sink
                , std_err = UseHandle sink
                }
    result <- timeout 26000000 $ withFile "/dev/null" ReadWriteMode $ \sink -> withCreateProcess (child sink) $ \_ _ _ handle -> waitForProcess handle
    pure (result == Just ExitSuccess)

-- The agent reads the original file asynchronously, including on restart.
-- Never reuse its pathname. Remove only private per-job directories that
-- have no nonterminal agent send, even after an uncertain submission.
reap :: Gateway -> IO Bool
reap gw = do
    let root = gatewayPrefix gw <> ".source-tmp"
    fileStatus root >>= \case
        Nothing -> pure True
        Just _ -> do
            checkPrivateDirectory root
            jobs <- listDirectory root
            forM_ jobs $ \name -> do
                unless (length name == 20 && all (\c -> elem c ("0123456789abcdef" :: String)) name) $
                    reject "Unexpected source temporary directory entry."
                let dir = root </> name
                checkPrivateDirectory dir
                pending <- withGatewayController gw $ \_ cc ->
                    readTVarIO (currentUser cc) >>= \case
                        Just user@User{activeUser = True} -> withTransaction (agentClientStore $ smpAgent cc) $ \db ->
                            DB.query
                                db
                                "SELECT 1 FROM snd_files WHERE user_id=? AND path=? AND deleted=0 AND COALESCE(failed,0)=0 AND status NOT IN ('complete','error') LIMIT 1"
                                (aUserId user, dir </> "ianus.tar.gz") ::
                                IO [Only Int]
                        _ -> reject "No active source transfer owner."
                when (null pending) $ removeDirectoryRecursive dir
            -- A surviving transfer owns its input across restarts. Defer
            -- another download until all such inputs have been released.
            null <$> listDirectory root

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
