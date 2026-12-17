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
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Simplex (
    Gateway,
    groupInvitationLink,
    groupInvitationLinkFor,
    listInvitationGroups,
    GatewayOperation (..),
    withGatewayOperation,
    withGateway,
    withClient,
    createInvitation,
    listInvitationPage,
    revokeInvitation,
    getAddress,
    revokeAddress,
    revokeAddressWith,
    regenerateAddress,
    rotateAddress,
    rotateAddressWithRecovery,
    withGatewayController,
    withProfileController,
    showContact,
    listContactPage,
    listPending,
    listPendingPage,
    acceptPending,
    rejectPending,
    sendDirectText,
    recentDirectText,
    groupStatus,
    revokeGroupLink,
    pendingGroups,
    acceptGroup,
    rejectGroup,
    leaveGroup,
    reconcileGroup,
    listContacts,
    removeContact,
    pendingCount,
    sendChatCmd,
) where

import Control.Concurrent.Async (link, wait, withAsync)
import Control.Concurrent.MVar (modifyMVar, newMVar, putMVar, tryTakeMVar)
import Control.Concurrent.STM (TVar, atomically, newTVarIO, putTMVar, readTVarIO, writeTVar)
import Control.Exception (bracket, finally)
import Control.Monad (unless, void, when)
import Control.Monad.Except (runExceptT)
import Control.Monad.Reader (runReaderT)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Ianus.Config
import Ianus.Contact
import Ianus.Database (Only (..), Query)
import Ianus.Group (acceptGroup, groupInvitationLink, groupInvitationLinkFor, groupStatus, joinInvitedGroups, leaveGroup, listInvitationGroups, managedGroup, pendingGroups, reconcileGroup, recordRestoredLinks, rejectGroup, revokeGroupLink, validGroupURI, withGroupLinksOn)
import Ianus.GroupQueues (QueuePolicy (..), knownGroupQueues)
import Ianus.LinkRegistry (LinkRegistry)
import Ianus.Network (networkConfig, networkOptions)
import Ianus.Profile
import Ianus.Public.Bot (runBot)
import Ianus.RateLimit (admit, newLimiter)
import Ianus.Security (ensurePrivateDirectory, reject)
import Ianus.Simplex.Command (sendChatCmd)
import Ianus.Storage (StoreState (..), addressWasPublished, databasePrefix, markAddressPublished, markEstablished, recordRevocation, requireQuiescentTransfers)
import Ianus.StoreOptions (withStoreOptions)
import Options.Applicative (defaultPrefs, execParserPure, getParseResult, info)
import Simplex.Chat (defaultChatConfig, newChatController)
import Simplex.Chat.Controller (ChatCommand (APISetChatItemTTL, ShowActiveUser), ChatConfig (chatHooks, confirmMigrations), ChatController (currentUser, smpAgent), ChatDatabase (ChatDatabase), ChatHooks (acceptMember, dropRejectedGroupRequests), ChatResponse (CRActiveUser, CRCmdOk))
import Simplex.Chat.Library.Commands (startChatController, stopChatController)
import Simplex.Chat.Options (ChatOpts (coreOptions, optTempDirectory), CoreChatOpts (dbOptions, headless), chatOptsP)
import Simplex.Chat.Options.DB (ChatDbOpts, agentSuffix, chatDBFunctions, chatSuffix, toDBOpts)
import Simplex.Chat.Store (AddressSettings (AddressSettings), GroupLinkInfo (GroupLinkInfo, groupId, memberRole), StoreError (SEUserContactLinkNotFound), UserContactLink (UserContactLink, addressSettings), createChatStore, withTransaction)
import Simplex.Chat.Store.Direct (setDirectChatTTL)
import Simplex.Chat.Store.Groups (setGroupChatTTL)
import Simplex.Chat.Store.Messages (getChatItemTTL)
import Simplex.Chat.Store.Profiles (UserMsgReceiptSettings (UserMsgReceiptSettings), getUser, getUserAddress, getUsers, setUserProfileContactLink, updateUserAutoAcceptGroupInvitations, updateUserAutoAcceptMemberContacts, updateUserContactReceipts, updateUserGroupReceipts)
import Simplex.Chat.Types (BoolDef (BoolDef), GroupInfo (GroupInfo, groupId), GroupRejectionReason (GRRUnknown), Profile, User (User, activeUser, clientService, userChatRelay, userId))
import Simplex.Chat.Types qualified as Chat
import Simplex.Chat.Types.Shared (GroupAcceptance (GAAccepted), GroupMemberRole (GRMember, GRObserver))
import Simplex.Messaging.Agent (disposeAgentClient)
import Simplex.Messaging.Agent.Env.SQLite (createAgentStore)
import Simplex.Messaging.Agent.Store.Common (DBStore (dbClosed))
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Agent.Store.Interface (closeDBStore)
import Simplex.Messaging.Agent.Store.Shared (MigrationConfig (MigrationConfig), MigrationConfirmation (MCYesUp))
import System.FilePath (takeDirectory, takeFileName)

data GatewayOperation = InitializeGateway | ServeGateway deriving (Eq)

-- Callers hold the exclusive Ianus storage lock for the entire scope.
withGateway :: Config -> FilePath -> B.ByteString -> Bool -> (Gateway -> IO a) -> IO a
withGateway = withGatewayOperation ServeGateway

-- The address flag reflects revocation policy. Creation also requires fresh
-- stores and no publication marker. Recover pending invitations before any
-- gateway worker can hand out another link.
withGatewayOperation :: GatewayOperation -> Config -> FilePath -> B.ByteString -> Bool -> (Gateway -> IO a) -> IO a
withGatewayOperation operation cfg prefix key createAddress use =
    withController True operation cfg prefix key $ \archive initialState user cc signals reconcile -> do
        registry <- maybe (reject "Missing gateway link registry.") pure archive
        gw <- gatewayWithSignals registry prefix cfg cc user signals
        reconcilePendingInvitations gw
        published <- addressWasPublished prefix
        let recordPublished = unless published $ markAddressPublished prefix
        if not createAddress
            then revokeAddress gw >> recordPublished >> reconcile
            else
                if not published && initialState == FreshStores
                    then void (regenerateAddress gw) >> recordPublished >> reconcile
                    else
                        configureExistingAddress gw >>= \case
                            AddressEnabled -> recordPublished >> reconcile
                            -- Profile changes can refresh upstream short-link data.
                            -- Defer them while the stored relay is outside policy.
                            AddressSuspended -> recordPublished
                            -- A group-only import might never have had a contact address.
                            AddressMissing | cfgGroupEnabled cfg && not published -> reconcile
                            AddressMissing -> do
                                -- Legacy stores cannot distinguish first publication from selective
                                -- loss. Only an explicit rotation may replace an existing address.
                                unless (prefix == databasePrefix (takeDirectory prefix)) $
                                    fail "Published address is missing. Restore a consistent gateway backup."
                                recordRevocation $ takeDirectory prefix
                                recordPublished
                                reconcile
        case operation of
            InitializeGateway -> use gw
            ServeGateway -> do
                stop <- newTVarIO False
                withAsync (runBot cfg gw) $ \publicWorker -> do
                    link publicWorker
                    withAsync (admissions stop gw) $ \worker ->
                        ( link worker
                            >> if cfgGroupEnabled cfg
                                then withAsync (joinInvitedGroups gw (invitationWake signals)) $ \joins -> link joins >> withGroupLinksOn gw (groupLinkWake signals) (use gw)
                                else use gw
                        )
                            `finally` atomically (writeTVar stop True)

-- Also used by the private-relay integration test to originate real contact
-- requests with independent chat and agent databases.
withClient :: Config -> FilePath -> B.ByteString -> (User -> ChatController -> IO a) -> IO a
withClient cfg prefix key use = withController False ServeGateway cfg prefix key $ \_ _ user cc _ reconcile -> reconcile >> use user cc

withController :: Bool -> GatewayOperation -> Config -> FilePath -> B.ByteString -> (Maybe LinkRegistry -> StoreState -> User -> ChatController -> WorkerSignals -> IO () -> IO a) -> IO a
withController isGateway operation cfg prefix key use = do
    profile <- desiredProfile cfg
    defaults <-
        maybe (fail "Cannot initialize upstream options.") pure $
            getParseResult (execParserPure defaultPrefs (info (chatOptsP (takeDirectory prefix) (takeFileName prefix)) mempty) [])
    let requireExisting = isGateway && operation == ServeGateway && cfgRequireExistingIdentity cfg
    withStoreOptions cfg prefix isGateway requireExisting key (dbOptions $ coreOptions defaults) $ \state db registry ->
        startController registry operation cfg prefix profile defaults state db (use registry)

startController :: Maybe LinkRegistry -> GatewayOperation -> Config -> FilePath -> Profile -> ChatOpts -> StoreState -> ChatDbOpts -> (StoreState -> User -> ChatController -> WorkerSignals -> IO () -> IO a) -> IO a
startController registry operation cfg prefix profile defaults storeState db use = do
    let core = coreOptions defaults
        -- Pass the credential only to database opening, never via argv, logging
        -- or the options retained by the controller.
        -- XFTP stores relative encrypted chunk paths across restarts.
        xftpWork = prefix <> ".xftp-tmp"
        opts = networkOptions cfg (defaults{coreOptions = core{headless = True}, optTempDirectory = Just xftpWork})
        config = networkConfig cfg (defaultChatConfig{confirmMigrations = MCYesUp})
        migration = MigrationConfig MCYesUp (Just "")
        openChat = createChatStore (toDBOpts db chatSuffix False chatDBFunctions) migration
        openAgent = createAgentStore (toDBOpts db agentSuffix False []) migration
    bracket (openChat >>= checked "Cannot open the chat database.") closeDBStore $ \chat ->
        bracket (openAgent >>= checked "Cannot open the agent database.") closeIfOpen $ \agent -> do
            users <- withTransaction chat getUsers
            existing <- case users of
                [] | storeState == FreshStores -> pure Nothing
                [] -> fail "Existing stores contain no chat identity. Inspect or restore a consistent backup."
                [u@User{activeUser = True, userChatRelay = BoolDef False, clientService = BoolDef False}] -> do
                    when (storeState == ExistingStores) $ withTransaction chat $ \chatDB ->
                        withTransaction agent (requireQuiescentTransfers chatDB)
                    unless (cfgGroupEnabled cfg) $ withTransaction chat $ \chatDB -> checkDirectAccount chatDB u
                    pure (Just u)
                [User{activeUser = True}] -> fail "Cannot open a chat relay or client service identity as a contact gateway."
                _ -> fail "The database must contain one active gateway profile."
            -- The hook must be installed before the controller exists. Only a
            -- serving controller publishes a handle for queue inspection.
            liveController <- newTVarIO Nothing
            policy <-
                if cfgGroupEnabled cfg
                    then do
                        hooks <- groupHooks cfg chat liveController (chatHooks config)
                        pure config{chatHooks = hooks}
                    else pure config
            when (operation == ServeGateway) $ ensurePrivateDirectory xftpWork
            let open = newChatController (ChatDatabase chat agent) existing policy opts False >>= checked "Cannot initialize the SimpleX controller."
            let close cc = stopChatController cc `finally` disposeAgentClient (smpAgent cc)
            bracket open close $ \cc -> do
                when (operation == ServeGateway) $ atomically $ writeTVar liveController (Just cc)
                initialUser <- maybe (createProfile cc profile) pure existing
                (user@User{userId = uid}, retention) <- prepareUser cfg chat initialUser
                atomically $ writeTVar (currentUser cc) (Just user)
                when (cfgGroupEnabled cfg) $ recordRestoredLinks registry cfg prefix chat uid
                markEstablished prefix
                signals <- newWorkerSignals
                atomically $ putTMVar (contactWake signals) ()
                -- Launch the event reader before starting subscriptions so the
                -- bounded queue can drain as startup produces events.
                -- The reader and subscriber monitor leave scope before the controller
                -- is stopped, while its database handles are still available.
                withAsync (drainWorkerEventsWith (Just uid) (cfgMemberLimit cfg) (cfgRequestsPerMinute cfg) (cfgPublicPerConversation cfg) cc signals) $ \reader -> do
                    link reader
                    -- Upstream non-main startup selects create-only subscriptions and
                    -- skips the file, delivery and maintenance workers during init.
                    subscriber <- runReaderT (startChatController (operation == ServeGateway) False False) cc
                    -- A subscriber ending without the application requesting shutdown is
                    -- a failure too; release resources and let the supervisor restart.
                    withAsync (wait subscriber >> fail "SimpleX subscriber stopped." :: IO ()) $ \monitor -> do
                        link monitor
                        sendChatCmd cc (APISetChatItemTTL uid retention) >>= \case
                            Right CRCmdOk{} -> pure ()
                            _ -> fail "Cannot apply message retention."
                        let reconcile =
                                when (storeState /= FreshStores) $
                                    sendChatCmd cc ShowActiveUser >>= \case
                                        Right (CRActiveUser refreshed@User{userId = owner})
                                            | owner == uid ->
                                                reconcileProfile cc refreshed profile
                                        _ -> fail "Cannot reload the active profile."
                        use storeState user cc signals reconcile

-- Subscriber invokes this before accepting a request through a group link.
-- Check the persisted invitation against the transport policy as well as the
-- owner's current role. This covers links restored from previous installations.
groupHooks :: Config -> DBStore -> TVar (Maybe ChatController) -> ChatHooks -> IO ChatHooks
groupHooks cfg store liveController hooks = do
    limiter <- newLimiter (cfgRequestsPerMinute cfg)
    inspection <- newMVar ()
    reservations <- newMVar Nothing
    let denied = Left $ GRRUnknown "Admission unavailable"
        decide candidateGroup@GroupInfo{groupId = actual} GroupLinkInfo{groupId = target, memberRole = role} _
            | managedGroup cfg candidateGroup && actual == target && (role == GRMember || role == GRObserver) = do
                ok <- admit limiter
                if not ok
                    then pure denied
                    else bracket (tryTakeMVar inspection) (mapM_ $ putMVar inspection) $ \case
                        Nothing -> pure denied
                        Just () -> inspect actual role
        decide _ _ _ = pure denied
        inspect actual role = do
            topology <- readTVarIO liveController >>= maybe (pure QueuesUnknown) (\cc -> knownGroupQueues cfg cc actual)
            if topology /= QueuesAllowed
                then pure denied
                else modifyMVar reservations $ \prior -> do
                    remaining <- withTransaction store $ \db -> do
                        links <-
                            DB.query
                                db
                                "SELECT l.conn_req_contact,l.group_link_id,COALESCE(l.group_link_member_role,'member') \
                                \ FROM user_contact_links l JOIN users u ON l.user_id=u.user_id \
                                \ JOIN group_members m ON m.group_id=l.group_id AND m.user_id=l.user_id \
                                \ WHERE u.active_user=1 AND l.group_id=? AND m.member_category='user' \
                                \ AND m.member_role IN ('admin','owner') AND m.member_status IN ('connected','complete','creator') LIMIT 2"
                                (Only actual)
                        case links of
                            [(uri, token, storedRole)] | storedRole == role && validGroupURI cfg token uri -> do
                                count <-
                                    DB.query
                                        db
                                        "SELECT COUNT(*) FROM (SELECT 1 FROM group_members m JOIN users u ON u.user_id=m.user_id \
                                        \ WHERE u.active_user=1 AND m.member_category<>'user' LIMIT ?) members"
                                        (Only $ cfgMaxContacts cfg) ::
                                        IO [Only Int]
                                pure $ case count of
                                    [Only n] -> max 0 (cfgMaxContacts cfg - n)
                                    _ -> 0
                            _ -> pure 0
                    -- An accepted join may not yet appear in the membership count.
                    -- Only decrease the in-memory allowance on acceptance. Aborted
                    -- joins can therefore cost a slot until the next startup.
                    let free = maybe remaining (min remaining) prior
                    pure $ if free > 0 then (Just (free - 1), Right (GAAccepted, role)) else (prior, denied)
    pure hooks{acceptMember = Just decide, dropRejectedGroupRequests = True}

-- Check restored state before the controller resumes any subscriptions.
-- Merely receiving an invitation creates a local "invited" membership.
-- Keeping it inert is safe; rejecting all group rows would let a direct
-- contact prevent the daemon from restarting by sending an invitation.
checkDirectAccount :: DB.Connection -> User -> IO ()
checkDirectAccount db User{userId} = do
    groupState <-
        DB.query
            db
            "SELECT 1 FROM group_members WHERE user_id=? AND member_category='user' \
            \ AND member_status NOT IN ('invited','rejected','removed','left','deleted') \
            \ UNION ALL SELECT 1 FROM connections WHERE user_id=? AND (conn_type='member' OR group_link_id IS NOT NULL) LIMIT 1"
            (userId, userId) ::
            IO [Only Int]
    unless (null groupState) $
        reject "Restored account has group memberships or connections. Use a dedicated direct-contact identity."

-- Set account-level policy before the subscriber can process any incoming
-- event. Reload the user so the controller's current-user cache agrees.
prepareUser :: Config -> DBStore -> User -> IO (User, Int64)
prepareUser cfg store user@User{userId} = withTransaction store $ \db -> do
    runExceptT (getUserAddress db user) >>= \case
        Left SEUserContactLinkNotFound -> pure ()
        Right UserContactLink{addressSettings = AddressSettings False Nothing _ _} -> pure ()
        _ -> fail "Incompatible address policy in the gateway database."
    -- Unpublish imported profile metadata before subscriptions start. This
    -- keeps the address listener and the independently managed group links.
    case user of
        Chat.User{Chat.profile = Chat.LocalProfile{Chat.contactLink = Nothing, Chat.contactDomain = Nothing}} -> pure ()
        _ -> void $ setUserProfileContactLink db user Nothing
    -- Leave joins to tryJoin, which checks invitation structure, scope
    -- and capacity. An inviting peer may use a different SMP server.
    updateUserAutoAcceptGroupInvitations db user False
    updateUserAutoAcceptMemberContacts db user False
    let receipts = UserMsgReceiptSettings False True
    updateUserContactReceipts db user receipts
    updateUserGroupReceipts db user receipts
    retention <- prepareRetention (fromIntegral $ cfgRetentionSeconds cfg) db user
    refreshed <- runExceptT (getUser db userId) >>= checked "Cannot reload the chat profile."
    case refreshed of
        Chat.User{Chat.profile = local} -> checkProfilePrivacy (Chat.fromLocalProfile local)
    pure (refreshed, retention)

-- SimpleX treats zero at chat scope as "never expire". Positive per-chat
-- values also override the account TTL. Preserve stronger local policies.
prepareRetention :: Int64 -> DB.Connection -> User -> IO Int64
prepareRetention ceilingSeconds db user@User{userId} = do
    -- Clearing a TTL removes that row from the query. Advance by ID so
    -- shrinking the result set cannot skip the next batch.
    let clearWeak :: Query -> (DB.Connection -> Int64 -> Maybe Int64 -> IO ()) -> Int64 -> IO ()
        clearWeak query setTTL cursor = do
            rows <- DB.query db query (userId, cursor, ceilingSeconds)
            mapM_ (\(Only chatId) -> setTTL db chatId Nothing) rows
            case reverse rows of
                Only lastId : _ | length rows == 128 -> clearWeak query setTTL lastId
                _ -> pure ()
    clearWeak
        "SELECT contact_id FROM contacts WHERE user_id = ? AND contact_id > ? AND (chat_item_ttl <= 0 OR chat_item_ttl > ?) ORDER BY contact_id LIMIT 128"
        setDirectChatTTL
        0
    clearWeak
        "SELECT group_id FROM groups WHERE user_id = ? AND group_id > ? AND (chat_item_ttl <= 0 OR chat_item_ttl > ?) ORDER BY group_id LIMIT 128"
        setGroupChatTTL
        0
    previous <- getChatItemTTL db user
    pure $ if previous > 0 then min previous ceilingSeconds else ceilingSeconds

-- disposeAgentClient also closes its store. This fallback covers failures
-- before the agent could take ownership, including controller creation.
closeIfOpen :: DBStore -> IO ()
closeIfOpen st = readTVarIO (dbClosed st) >>= flip unless (closeDBStore st)

checked :: String -> Either e a -> IO a
checked message = either (const $ fail message) pure
