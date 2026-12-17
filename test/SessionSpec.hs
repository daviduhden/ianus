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

module SessionSpec (sessionTests) where

import Control.Concurrent.STM (atomically, modifyTVar', readTVarIO, writeTVar)
import Control.Exception (try)
import Control.Monad (forM_, unless)
import Data.ByteString qualified as B
import Data.Either (isLeft)
import Data.IORef
import Data.Map.Strict qualified as M
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import Data.Text qualified as T
import Ianus.Control (authorizedRequest)
import Ianus.Protocol
import Ianus.Public.Bot (pageRows)
import Ianus.Public.Session
import Ianus.Security (AdminError, reject)
import Simplex.Chat.Types (AgentConnId (..))

sessionTests :: IO ()
sessionTests = do
    let check label value = unless value (fail label)
        -- Reuse numeric IDs deliberately. Confirmation keys distinguish
        -- connections, while source cooldowns survive a connection change.
        owner = Direct 7 (AgentConnId "disposable-owner")
        changed = Direct 7 (AgentConnId "disposable-new-connection")
        group = Member 7 3 (AgentConnId "disposable-owner")
    s <- newSession
    let origin = AgentConnId "disposable-invitation"
        listing n = [(i, T.pack (show i), origin) | i <- reverse [1 .. n]]
        populate rows = atomically $ writeTVar (owned s) $ M.fromList [(i, (owner, ref, agent)) | (i, ref, agent) <- rows]
        live ids = pure $ M.fromList [(i, origin) | i <- ids]
    forM_ [0, 32, 33, 100, 10000] $ \size -> do
        let rows = listing size
        populate rows
        page <- invitationPage s owner live rows
        check "Invitation page changed order or continuation." (page == take 33 [ref | (_, ref, _) <- rows])
    batches <- newIORef (0 :: Int)
    let stale ids = do
            check "Oversized query." (length ids <= 128)
            modifyIORef' batches (+ 1)
            atomically $ modifyTVar' (owned s) $ M.insert 1 (changed, "new", origin)
            pure M.empty
    check "Stale invitations disclosed." . null =<< invitationPage s owner stale (listing 10000)
    check "Unexpected number of queries." . (== 79) =<< readIORef batches
    check "Concurrent replacement lost." . (== M.singleton 1 (changed, "new", origin)) =<< readTVarIO (owned s)
    let minute = 60000000000
        attempt t who = atomically $ reserveSource s t who
    check "First source request denied." =<< attempt 0 owner
    check "Global source cooldown bypassed." . not =<< attempt (5 * minute - 1) group
    check "Global source limit failed to reopen." =<< attempt (5 * minute) group
    check "Changing group member bypassed the source limit." . not =<< attempt (10 * minute) (Member 7 4 (AgentConnId "another"))
    check "Changing direct connection bypassed the source limit." . not =<< attempt (30 * minute - 1) changed
    check "Private source cooldown failed to expire." =<< attempt (30 * minute) owner
    let arm = atomically $ modifyTVar' (tickets s) $ M.insert owner (Ticket 100 "test" (\validate -> validate >> pure (Acknowledgement "done")))
        takeCode peer stamp code = atomically $ consume s peer stamp code
    arm
    forM_ [changed, group] $ \who -> takeCode who 1 "test" >>= check "Confirmation crossed identities." . isNothing
    takeCode owner 99 "test" >>= check "Valid confirmation lost." . isJust
    takeCode owner 99 "test" >>= check "Confirmation replayed." . isNothing
    arm
    takeCode owner 100 "test" >>= check "Expired confirmation accepted." . isNothing
    arm
    atomically $ clearOperator s 7
    takeCode owner 1 "test" >>= check "Revocation retained a pending confirmation." . isNothing
    arm
    atomically $ cancel s owner
    takeCode owner 1 "test" >>= check "Cancelled confirmation accepted." . isNothing
    let (page, next) = pageRows $ T.unlines [T.pack (show n) <> "\tfixture" | n <- [1 .. 13 :: Int]]
    check "Wrong page continuation." (length page == 12 && next == Just 12)
    forM_ [Operators, OperatorAudit, OperatorShow 7, OperatorAdd 7 "groups.read,groups.manage", OperatorRemove 7] $ \cmd -> do
        let frame = encodeRequest cmd
        check "Operator frame mismatch." (parseCommand frame == Just cmd)
        check "Operator prefix accepted." (all (isNothing . parseCommand) (init $ B.inits frame))
    -- A valid socket exchange must still reach the authorization check.
    -- Observe dispatch separately from the reported failure.
    let cmd = GroupReject 19
    executed <- newIORef False
    let handle actual = check "Unexpected decoded command." (actual == cmd) >> writeIORef executed True >> pure "ok"
    refused <- try (authorizedRequest cmd (reject "stale") handle) :: IO (Either AdminError Text)
    check "Stale request accepted." $ isLeft refused
    readIORef executed >>= check "Dispatch preceded authorization." . not
    authorizedRequest cmd (pure ()) handle >>= check "Authorized round trip failed." . (== "ok")
