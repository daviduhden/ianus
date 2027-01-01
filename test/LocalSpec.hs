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

module LocalSpec (localTests) where

import Control.Concurrent.Async (concurrently, link, withAsync)
import Control.Concurrent.MVar (newMVar, readMVar, tryReadMVar)
import Control.Concurrent.STM qualified as STM
import Control.Exception (IOException, bracket, throwIO, try)
import Control.Monad (unless)
import Data.Aeson (object, toJSON, (.=))
import Data.Bits ((.&.))
import Data.ByteString qualified as B
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Sequence qualified as Seq
import Data.Text qualified as T
import Ianus.CLI (commandHelp, jsonResult, qrRows)
import Ianus.Contact (withAddressChange)
import Ianus.Control
import Ianus.InvitationRole (JoinRole (..))
import Ianus.Protocol (ProfileField (..), allowedAtChatEndpoint, allowedInGroupMode, encodeRequest, mutating, requestLimit)
import Ianus.RateLimit
import Ianus.Security (AdminError (..), checkPrivateDirectory, checkStateLocation, ensurePrivateDirectory, printableName)
import Ianus.Storage
import Network.Socket
import Network.Socket.ByteString qualified as NS
import System.Directory (removeDirectoryRecursive, removeFile)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Posix.Files (createSymbolicLink, fileMode, getSymbolicLinkStatus, setFileMode)
import System.Posix.Process (ProcessStatus (..), exitImmediately, forkProcess, getProcessStatus)
import System.Posix.Temp (mkdtemp)
import System.Timeout (timeout)

localTests :: IO ()
localTests = bracket (mkdtemp "/tmp/ianus-local-") removeDirectoryRecursive $ \dir -> do
    assert "oversized control output is rejected before QR encoding" $
        qrRows (T.replicate 8193 "0") == Nothing
    case qrRows "simplex:/contact#fixture" of
        Nothing -> fail "Short fixture did not fit a QR symbol."
        Just (width, rows) -> do
            let white = replicate width False
                outside row = take 4 row == replicate 4 False && drop (width - 4) row == replicate 4 False
                finder = map (map (== '1')) ["1111111", "1000001", "1011101", "1011101", "1011101", "1000001", "1111111"]
            assert "QR dimensions, quiet zone and finder polarity" $
                width >= 29
                    && length rows == width
                    && all ((== width) . length) rows
                    && all outside rows
                    && take 4 rows == replicate 4 white
                    && drop (width - 4) rows == replicate 4 white
                    && map (take 7 . drop 4) (take 7 $ drop 4 rows) == finder
    mapM_
        (\topic -> assert "Missing category help" $ maybe False (not . null) $ commandHelp topic)
        ["status", "version", "health", "diagnostics", "config", "storage", "address", "profile", "contacts", "invitation", "group", "channel", "operator", "limits", "transfers", "source", "personality"]
    assert "unknown help topic" $ commandHelp "private-no-such-topic" == Nothing
    assert "operator help alias" $ commandHelp "operator" == commandHelp "operators"
    case commandHelp "group" of
        Nothing -> fail "Missing group help for branding check."
        Just helpText -> do
            assert "help banner names the product" $ "IANUS" `T.isInfixOf` helpText
            assert "help usage keeps the executable lowercase" $
                "Usage: ianus " `T.isInfixOf` helpText && not ("Usage: IANUS" `T.isInfixOf` helpText)
    assert "malformed command" $ parseCommand "status\0" == Nothing
    assert "unconfirmed revocation" $ parseCommand "revoke" == Nothing
    assert "integer overflow" $ parseCommand "remove-confirmed 18446744073709551617" == Nothing
    assert "positive contact id" $ parseCommand (encodeRequest $ Remove 1) == Just (Remove 1)
    assert "legacy reads remain compatible" $ parseCommand "status" == Just Status
    assert "legacy mutations require a versioned frame" $ parseCommand "remove-confirmed 1" == Nothing
    assert "group link rejects a negative identifier" $
        parseCommand "IANUS/1 13\ngroup-link -2" == Nothing
    assert "invitation creation requires a versioned frame" $ parseCommand "create-invitation" == Nothing
    -- A command-shaped second line is user text. Framing must preserve the
    -- entire value without interpreting the embedded newline as a delimiter.
    let message = SendText 17 "α\nremove-confirmed 2"
        frame = encodeRequest message
        groupReads = [SourceStatus, PersonalityStatus, GroupPermissions 9, ChannelLink 9, GroupLinkRole Nothing MemberRole, GroupLinkRole (Just 7) ObserverRole, Health, Diagnostics, GroupLinkInfo 4, StorageStatus, LimitsStatus, GroupStatus 4, GroupInvitations, GroupInvitationsAfter 5]
        groupWrites = [SourceCleanup, GroupSetLinkRole 7 ObserverRole, GroupAccept 6, GroupReject 7, GroupReconcile 8, GroupRevokeLink 10, GroupLeave 9]
        commands =
            groupReads
                ++ groupWrites
                ++ [ Status
                   , Address
                   , GroupLink
                   , GroupLinkFor 2
                   , Groups
                   , GroupsAfter 3
                   , CreateInvitation
                   , Invitations
                   , InvitationsAfter 2
                   , RevokeInvitation 3
                   , Revoke
                   , Regenerate
                   , Contacts
                   , Remove 12
                   , ContactShow 12
                   , Pending
                   , ContactsAfter 5
                   , PendingAfter 6
                   , Accept 12
                   , RejectRequest 12
                   , Recent 12
                   , message
                   , ProfileShow
                   , ProfileUpdate
                   , ProfileSet Biography "biography\nline"
                   , ProfileSet Image ""
                   ]
    assert "group mode isolates direct operations" $
        all
            ( \op ->
                allowedInGroupMode op
                    == ( op
                            `elem` ( groupReads
                                        ++ groupWrites
                                        ++ [ Status
                                           , Invitations
                                           , InvitationsAfter 2
                                           , RevokeInvitation 3
                                           , Address
                                           , GroupLink
                                           , GroupLinkFor 2
                                           , Groups
                                           , GroupsAfter 3
                                           , Contacts
                                           , ContactsAfter 5
                                           , ContactShow 12
                                           , Remove 12
                                           , Revoke
                                           , Regenerate
                                           , Pending
                                           , PendingAfter 6
                                           , Accept 12
                                           , RejectRequest 12
                                           , ProfileShow
                                           , ProfileUpdate
                                           , ProfileSet Biography "biography\nline"
                                           , ProfileSet Image ""
                                           ]
                                   )
                       )
            )
            commands
    assert "group lifecycle operations require mutation negotiation" $
        all mutating groupWrites && all (not . mutating) groupReads
    assert "local maintenance and bearer exports stay outside chat dispatch" $
        all
            (not . allowedAtChatEndpoint)
            [ SourceStatus
            , SourceCleanup
            , PersonalityStatus
            , Diagnostics
            , Health
            , StorageStatus
            , LimitsStatus
            , OperatorAdd 7 "observer"
            , OperatorRemove 7
            , Operators
            , OperatorAudit
            , GroupPermissions 7
            , Address
            , CreateInvitation
            , GroupLink
            , GroupLinkRole Nothing MemberRole
            , ChannelLink 7
            , ProfileSet Image "/tmp/example.png"
            , message
            ]
    assert "personal revocation remains available after chat authorization" $ allowedAtChatEndpoint (RevokeInvitation 1)
    assert "cleanup requires a confirmed versioned frame" $
        all ((== Nothing) . parseCommand) ["source-cleanup-confirmed", "IANUS/1 14\nsource-cleanup", B.init (encodeRequest SourceCleanup)]
    assert "role changes require a complete confirmed frame" $
        all ((== Nothing) . parseCommand) ["group-set-link-role-confirmed 7 observer", "group-set-link-role 7 member", "group-link-role 7 admin"]
    assert "group leave, rejection and reconciliation require explicit wire confirmation" $
        all ((== Nothing) . parseCommand) ["IANUS/1 13\ngroup-leave 9", "IANUS/1 14\ngroup-reject 7", "IANUS/1 17\ngroup-reconcile 8"]
    assert "all protocol operations round trip" $ all (\op -> parseCommand (encodeRequest op) == Just op) commands
    assert "truncated message cannot become a shorter successful send" $
        all (\n -> parseCommand (B.take n frame) == Nothing) [0 .. B.length frame - 1]
    assert "unknown protocol, noncanonical header and trailing data rejected" $
        all ((== Nothing) . parseCommand) ["IANUS/2 6\nstatus", "IANUS/1 06\nstatus", frame <> "x"]
    assert "invalid payload encoding rejected" $
        parseCommand ("IANUS/1 8\nsend 1 " <> B.singleton 255) == Nothing
    assert "terminal escaping" $ printableName "a\ESC\x202e\&b" == "a\\u{1b}\\u{202e}b"
    assert "literal escape is distinguishable" $
        printableName "\\u{9}" == "\\\\u{9}" && printableName "\t" == "\\u{9}"
    assert "remote name cannot add rows or columns" $
        printableName "\n\r\t\x85\x2028\x2029" == "\\u{a}\\u{d}\\u{9}\\u{85}\\u{2028}\\u{2029}"
    assert "invisible grapheme joiner is explicit" $ printableName "\x034f" == "\\u{34f}"
    assert "international display name preserved" $ printableName "María 李" == "María 李"
    assert "maximum contact ID" $ parseContactId "9223372036854775807" == Just maxBound
    assert "out-of-range or noncanonical contact IDs" $
        all
            ((== Nothing) . parseContactId)
            ["", "0", "01", "-1", "+1", " 1", "1 ", "1.0", "9223372036854775808", B.replicate 10000 57]
    -- These rows model the daemon's text replies before JSON conversion.
    -- IDs retain their decimal spelling while capacity counters are numbers.
    let healthReport = "public_queue_depth=1\npublic_queued=2\npublic_rate_limited=0\npublic_queue_full=0\npublic_expired=0\npublic_other_subscription=0\npublic_timeouts=0\ninvitation_unsent=0\ninvitation_uncertain=1\ninvitation_submitted=0"
    let report = "version=1\nregular_depth=0\nlight_depth=1\nmember_per_minute=2\nmember_denied=0\nsource_queued=0\nsource_busy=1\nsource_denied=0\npersonal_revoked=0\npersonal_unconfirmed=0\npostgres_probe_age_seconds=0"
    let source = "enabled=1\nowned=2\npending=1\nreclaimable=1\nremoved=0\nbusy=0\nqueued=1"
        personality = "enabled=1\ngroup_mentions=1\ndirect_mentions=0\nuser_cooldown_seconds=60\ngroup_cooldown_seconds=15\ngroup_window_seconds=600\ngroup_max_responses=10\nglobal_window_seconds=60\nglobal_max_responses=30\nrecent_phrases=15"
        policy = "kind=group\nrole=admin\nlink=on\naddress=off\nsource=on\nhelp=on\npersonality=off"
    _ <- jsonResult SourceStatus source
    _ <- jsonResult SourceCleanup (T.replace "removed=0" "removed=1" source)
    _ <- jsonResult PersonalityStatus personality
    _ <- jsonResult (GroupPermissions 7) policy
    expectRejected "source status rejects extra paths" $ jsonResult SourceStatus (source <> "\npath=/private")
    expectRejected "invalid source queue flag" $ jsonResult SourceStatus (T.replace "queued=1" "queued=2" source)
    expectRejected "invalid personality flags" $ jsonResult PersonalityStatus (T.replace "enabled=1" "enabled=2" personality)
    expectRejected "group policy refuses unknown identity" $ jsonResult (GroupPermissions 7) (T.replace "role=admin" "role=unknown" policy)
    expectRejected "duplicate policy row" $ jsonResult (GroupPermissions 7) (T.replace "address=off" "link=on" policy)
    expectRejected "contact show rejects stale response" $ jsonResult (ContactShow 7) "6\tuser"
    _ <- jsonResult Diagnostics report
    expectRejected "unrecognized diagnostics version" $ jsonResult Diagnostics (T.replace "version=1" "version=2" report)
    expectRejected "unexpected diagnostics field" $ jsonResult Diagnostics (report <> "\nuri=0")
    let info = "chat_type=group\nlink_state=link-available\njoin_role=member"
    _ <- jsonResult (GroupLinkInfo 1) info
    expectRejected "unexpected link metadata field" $ jsonResult (GroupLinkInfo 1) (info <> "\nuri=hidden")
    expectRejected "unexpected link role" $ jsonResult (GroupLinkInfo 1) (T.replace "member" "admin" info)
    _ <- jsonResult Health healthReport
    expectRejected "health rejects extra data" $ jsonResult Health (healthReport <> "\nuri=0")
    expectRejected "health rejects malformed counts" $ jsonResult Health (T.replace "queued=2" "queued=-1" healthReport)
    pendingJson <- jsonResult Pending "9223372036854775807\tuser"
    assert "JSON request IDs retain precision and namespace" $
        pendingJson == toJSON [object ["request_id" .= ("9223372036854775807" :: T.Text), "display_name" .= ("user" :: T.Text)]]
    expectRejected "group list rejects invalid IDs in JSON mode" $ jsonResult GroupInvitations "5\n-1"
    stateJson <- jsonResult (GroupStatus 12) "link-available"
    assert "group status keeps its identifier separate from its state" $
        stateJson == object ["group_id" .= ("12" :: T.Text), "state" .= ("link-available" :: T.Text)]
    let registryMetrics = "allocated_bytes=8192\neffective_limit_bytes=65536\nreusable_bytes=0\npage_size_bytes=4096\nwrites=suspended"
    storageJson <- jsonResult StorageStatus registryMetrics
    assert "storage metrics use JSON numbers and explicit write state" $
        storageJson == object ["allocated_bytes" .= (8192 :: Int), "effective_limit_bytes" .= (65536 :: Int), "reusable_bytes" .= (0 :: Int), "page_size_bytes" .= (4096 :: Int), "writes" .= ("suspended" :: T.Text)]
    rateJson <- jsonResult LimitsStatus "per_conversation_per_minute=3\nglobal_per_minute=30"
    assert "limit metrics preserve numeric types across field ordering" $
        rateJson == object ["global_per_minute" .= (30 :: Int), "per_conversation_per_minute" .= (3 :: Int)]
    mapM_
        (expectRejected "invalid storage status" . jsonResult StorageStatus)
        [ T.replace "writes=suspended" "writes=unknown" registryMetrics
        , T.replace "reusable_bytes" "allocated_bytes" registryMetrics
        , T.replace "page_size_bytes" "private_detail" registryMetrics
        , T.replace "8192" "-2" registryMetrics
        , T.replace "8192" "08192" registryMetrics
        , T.replace "65536" "9223372036854775808" registryMetrics
        , T.replace "\nwrites=suspended" "" registryMetrics
        ]
    expectRejected "malformed daemon row in JSON mode" $ jsonResult Contacts "3 missing separator"
    -- An empty gate means a change owns the mutex. A full gate containing
    -- False means the mutex was released but admissions remain suspended.
    gate <- newMVar True
    reserved <- withAddressChange gate True $ tryReadMVar gate
    assert "address change excludes admissions" (reserved == Nothing)
    failed <- try $ withAddressChange gate True $ ioError $ userError "Injected publication failure."
    case failed of
        Left (_ :: IOException) -> pure ()
        Right () -> fail "The injected failure did not propagate."
    readMVar gate >>= assert "failed address change disables admissions" . not
    withAddressChange gate True (pure ())
    readMVar gate >>= assert "completed reconciliation enables admissions"
    let (senderWindow, firstSender) = admitSource 2 1 0 False emptyWindow
        (afterRepeat, repeatedSender) = admitSource 2 1 1 False senderWindow
        (fullWindow, secondSender) = admitSource 2 1 2 True afterRepeat
        (_, burst) = admitSource 2 2 3 False fullWindow
        (_, afterExpiry) = admitSource 2 1 60000000000 False fullWindow
    assert "public budget isolates senders and expires at the window boundary" $
        firstSender && not repeatedSender && secondSender && not burst && afterExpiry
    window <- STM.newTVarIO emptyWindow
    -- Two simultaneous attempts compete for one slot. Draining it reveals
    -- whether the dropped attempt still consumed its conversation budget.
    pendingQueue <- STM.newTBQueueIO 1
    let enqueue key = STM.atomically $ enqueuePublic 3 2 0 key window pendingQueue key
    finished <- timeout 2000000 $ concurrently (enqueue True) (enqueue True)
    assert "dropping work at a full queue is nonblocking" (finished == Just ((), ()))
    firstQueued <- STM.atomically $ STM.tryReadTBQueue pendingQueue
    enqueue True
    afterOverflow <- STM.atomically $ STM.tryReadTBQueue pendingQueue
    enqueue False
    otherChat <- STM.atomically $ STM.tryReadTBQueue pendingQueue
    enqueue False
    atGlobalLimit <- STM.atomically $ STM.tryReadTBQueue pendingQueue
    assert "a full queue charges attempts without blocking another conversation or leaking capacity" $
        firstQueued == Just True && afterOverflow == Nothing && otherChat == Just False && atGlobalLimit == Nothing
    let (atStart, first) = advance 1 0 Seq.empty
        (stillLimited, early) = advance 1 59999999999 atStart
        (_, expired) = advance 1 60000000000 stillLimited
    assert "rolling one-minute window" $ first && not early && expired
    checkPrivateDirectory dir
    absent <- try (checkPrivateDirectory (dir </> "absent")) :: IO (Either IOException ())
    assert "deployment preflight does not create missing paths" $ either (const True) (const False) absent
    -- Check a trailing slash cannot conceal a symlink at the final component.
    let alias = dir </> "alias"
    createSymbolicLink dir alias
    expectRejected "symlink at private directory leaf" $ ensurePrivateDirectory (alias ++ "/")
    expectRejected "runtime cannot own the state files" $ checkStateLocation alias (dir </> "state")
    expectRejected "runtime and state must be distinct" $ checkStateLocation alias dir
    checkStateLocation (dir </> "run") (dir </> "runtime-state")
    let shared = dir </> "shared"
    ensurePrivateDirectory shared
    setFileMode shared 0o777
    -- A symlink target containing '..' must still traverse a trusted directory.
    let indirect = dir </> "indirect"
    createSymbolicLink (shared </> "..") indirect
    expectRejected "writable ancestor inside symlink target" $ ensurePrivateDirectory (indirect </> "child")
    withDirectoryLock dir $ do
        -- A child opening the directory must contend with the parent instance.
        pid <- forkProcess $ do
            outcome <- try (withDirectoryLock dir $ pure ())
            exitImmediately $ case outcome of
                Left (_ :: AdminError) -> ExitSuccess
                Right () -> ExitFailure 1
        result <- getProcessStatus True False pid
        assert "exclusive cross-process lock" $ result == Just (Exited ExitSuccess)
        addressRevoked dir >>= assert "initial address policy" . not
        recordRevocation dir
    withDirectoryLock dir $ do
        addressRevoked dir >>= assert "revocation survives reopening"
        clearRevocation dir
        addressRevoked dir >>= assert "explicit regeneration clears intent" . not
        withListener dir $ \sock ->
            withAsync (serve 30 (pure False) sock $ const $ pure "ok") $ \_ -> do
                mode <- fileMode <$> getSymbolicLinkStatus (dir </> "control.sock")
                assert "protected socket" $ mode .&. 0o777 == 0o600
                request dir Status >>= assert "real control round trip" . (== "ok")
                bracket (socket AF_UNIX Stream defaultProtocol) close $ \client -> do
                    connect client $ SockAddrUnix (dir </> "control.sock")
                    NS.sendAll client $ B.replicate (requestLimit + 1) 65
                    shutdown client ShutdownSend
                    reply <- NS.recv client 64
                    assert "oversized request rejected" $ B.take 1 reply == "-"
                request dir Status >>= assert "listener survives malformed input" . (== "ok")
        withListener dir $ \sock -> do
            let produce op = pure $ case op of
                    Address -> T.replicate (4 * 1024 * 1024) "界"
                    _ -> "ready"
            withAsync (serve 30 (pure False) sock produce) $ \worker -> do
                link worker
                oversized <- try (request dir Address)
                case oversized of
                    Left (AdminError why) -> assert "UTF-8 response cap" $ why == "The response exceeds the local control limit."
                    Right _ -> fail "An oversized response was delivered."
                request dir Status >>= assert "oversized response preserves listener" . (== "ready")
        let socketPath = dir </> "control.sock"
        withListener dir $ \_ -> do
            removeFile socketPath
            B.writeFile socketPath "replacement"
        B.readFile socketPath >>= assert "listener teardown preserves a replacement file" . (== "replacement")
        expectRejected "occupied control path rejected" $ withListener dir (const $ pure ())
        removeFile socketPath
        withListener dir $ \sock ->
            withAsync (serve 30 (pure False) sock $ const $ throwIO $ AdminError "sensitive stored text") $ \worker -> do
                link worker
                bracket (socket AF_UNIX Stream defaultProtocol) close $ \client -> do
                    connect client $ SockAddrUnix socketPath
                    NS.sendAll client $ encodeRequest Status
                    shutdown client ShutdownSend
                    let readDiagnostic remaining = do
                            chunk <- NS.recv client remaining
                            if B.null chunk || B.length chunk == remaining
                                then pure chunk
                                else (chunk <>) <$> readDiagnostic (remaining - B.length chunk)
                    raw <- readDiagnostic 128
                    assert "raw clients receive only redacted diagnostics" $
                        raw == "-The local service could not complete the request."
        withListener dir $ \sock ->
            withAsync (serve 1 (pure False) sock $ const $ pure "ok") $ \worker -> do
                link worker
                request dir Status >>= assert "first control request accepted" . (== "ok")
                bracket (socket AF_UNIX Stream defaultProtocol) close $ \client -> do
                    connect client $ SockAddrUnix (dir </> "control.sock")
                    -- The limiter must answer before reading even one byte.
                    limited <- timeout 2000000 (NS.recv client 1)
                    assert "exhausted control quota rejects before parsing" (limited == Just "-")
        let warning = "Message submission unconfirmed. Do not retry automatically."
            refusal cmd
                | cmd == message = warning
                | cmd == SourceCleanup = "Source worker busy."
                | otherwise = "sensitive stored text"
        withListener dir $ \sock ->
            withAsync (serve 30 (pure False) sock $ throwIO . AdminError . refusal) $ \worker -> do
                link worker
                cleanup <- try (request dir SourceCleanup)
                case cleanup of
                    Left (AdminError why) -> assert "busy worker refusal survives the handshake" (why == "Source worker busy.")
                    Right _ -> fail "Busy source worker reported cleanup success."
                outcome <- try (request dir message)
                case outcome of
                    Left (AdminError why) -> assert "complete negative reply retains uncertainty" (why == warning)
                    Right _ -> fail "Unconfirmed send reported success."
                hidden <- try (request dir Regenerate)
                case hidden of
                    Left (AdminError why) -> assert "unknown mutation diagnostics remain private and uncertain" ("Address change unconfirmed." `T.isPrefixOf` T.pack why)
                    Right _ -> fail "Unknown mutation error reported success."
        unexpectedMutation <- newIORef False
        withListener dir $ \sock ->
            withAsync
                ( serve 30 (pure False) sock $ \cmd -> case cmd of
                    Status -> pure "ready"
                    _ -> writeIORef unexpectedMutation True >> pure "unexpected"
                )
                $ \worker -> do
                    link worker
                    bracket (socket AF_UNIX Stream defaultProtocol) close $ \client -> do
                        connect client $ SockAddrUnix (dir </> "control.sock")
                        NS.sendAll client (encodeRequest Regenerate)
                        shutdown client ShutdownSend
                        reply <- NS.recv client 64
                        assert "mutations require a readiness handshake" $ B.take 1 reply == "-"
                    bracket (socket AF_UNIX Stream defaultProtocol) close $ \client -> do
                        connect client $ SockAddrUnix (dir </> "control.sock")
                        NS.sendAll client (B.singleton 0)
                        ready <- NS.recv client 1
                        assert "mutation handshake has a distinct acknowledgement" $ ready == B.singleton 1
                    request dir Status >>= assert "closed handshake did not affect service" . (== "ready")
        readIORef unexpectedMutation >>= assert "abandoned or legacy mutation reached no handler" . not
        withListener dir $ \sock -> do
            let expectFrame client op = do
                    let collect size chunks = do
                            chunk <- NS.recv client 128
                            let total = size + B.length chunk
                            if total > requestLimit
                                then fail "Fixture received an oversized command."
                                else
                                    if B.null chunk
                                        then pure (B.concat $ reverse chunks)
                                        else collect total (chunk : chunks)
                    collect 0 [] >>= assert "fixture received exactly one complete frame" . (== encodeRequest op)
                incomplete = bracket (fst <$> accept sock) close $ \client -> do
                    expectFrame client Address
                    NS.sendAll client "+20\nshort"
                escape = bracket (fst <$> accept sock) close $ \client -> do
                    expectFrame client Status
                    NS.sendAll client "+4\n\ESC[2J"
                fragmented = bracket (fst <$> accept sock) close $ \client -> do
                    expectFrame client Address
                    NS.sendAll client "+8193\n"
                    mapM_ (NS.sendAll client) (replicate 2731 "abc")
            (_, payload) <- concurrently fragmented (request dir Address)
            assert "fragmented multi-block reply" $ payload == T.replicate 2731 "abc"
            _ <- concurrently escape (expectRejected "terminal control in a success frame" $ request dir Status)
            _ <- concurrently incomplete (expectRejected "truncated successful export" $ request dir Address)
            let loseMutationReply = bracket (fst <$> accept sock) close $ \client -> do
                    hello <- NS.recv client 1
                    assert "CLI waits before submitting a mutation" $ hello == B.singleton 0
                    NS.sendAll client (B.singleton 1)
                    expectFrame client Regenerate
                    NS.sendAll client "+20\nshort"
            _ <- concurrently loseMutationReply $ do
                outcome <- try (request dir Regenerate)
                case outcome of
                    Left (AdminError msg) ->
                        assert "lost acknowledgement reports uncertain mutation" $
                            msg == "Address change unconfirmed. Check service status and run 'ianus address' before retrying."
                    Right _ -> fail "The client reported an unacknowledged rotation as complete."
            pure ()
  where
    assert label passed = unless passed $ fail label
    expectRejected label action = do
        outcome <- try action
        case outcome of
            Left (_ :: AdminError) -> pure ()
            Right _ -> fail label
