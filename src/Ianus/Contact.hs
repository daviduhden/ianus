{-# LANGUAGE DuplicateRecordFields #-}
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
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Contact (
    Gateway,
    gateway,
    gatewayAt,
    gatewayPrefix,
    gatewayGroupLimiter,
    RestoredAddress (..),
    createInvitation,
    listInvitationPage,
    revokeInvitation,
    configureExistingAddress,
    getAddress,
    revokeAddress,
    revokeAddressWith,
    regenerateAddress,
    rotateAddress,
    listContacts,
    pendingCount,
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
    removeContact,
    admissions,
    drainEvents,
    drainWorkerEvents,
    WorkerSignals (..),
    newWorkerSignals,
    withAddressChange,
) where

import Control.Concurrent.Async (AsyncCancelled (..))
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (mask, onException, throwIO)
import Control.Monad (forever, unless, void, when)
import qualified Data.ByteString as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Database.SQLite.Simple (Only (..), Query)
import Ianus.Config
import Ianus.RateLimit (Limiter, admit, newLimiter)
import qualified Ianus.Security as Security
import Ianus.Simplex.Command (sendChatCmd)
import Ianus.Storage (databasePrefix)
import Simplex.Chat.Controller (ChatCommand (APIAcceptContact, APIAddContact, APICreateMyAddress, APIDeleteChat, APIDeleteMyAddress, APIGetChat, APIRejectContact, APISendMessages, APISetAddressSettings, APIShowMyAddress), ChatController (ChatController, chatStore, outputQ), ChatDeleteMode (CDMFull), ChatError (ChatErrorStore), ChatEvent (CEvtMemberRole, CEvtReceivedContactRequest, CEvtReceivedGroupInvitation, CEvtReceivedGroupInvitationViaGroup, CEvtUserJoinedGroup, groupInfo, member), ChatPagination (CPLast), ChatResponse (CRAcceptingContactRequest, CRApiChat, CRContactConnectionDeleted, CRContactDeleted, CRContactRequestRejected, CRInvitation, CRNewChatItems, CRUserContactLink, CRUserContactLinkCreated, CRUserContactLinkDeleted, CRUserContactLinkUpdated), ComposedMessage (ComposedMessage), SendRef (SRDirect))
import Simplex.Chat.Messages (AChat (AChat), AChatItem (AChatItem), CChatItem (CChatItem), CIMeta (CIMeta, itemDeleted, itemId), Chat (Chat, chatInfo, chatItems), ChatInfo (DirectChat), ChatItem (ChatItem, content, file, meta), ChatRef (ChatRef), ChatType (CTContactConnection, CTDirect), SChatType (SCTDirect))
import Simplex.Chat.Messages.CIContent (CIContent (CIRcvMsgContent), SMsgDirection (SMDRcv, SMDSnd))
import Simplex.Chat.Protocol (MsgContent (MCText), MsgContentTag (MCText_))
import Simplex.Chat.Store (AddressSettings (AddressSettings, chatLayout), StoreError (SEUserContactLinkNotFound), UserContactLink (UserContactLink, addressSettings, connLinkContact), withTransaction)
import Simplex.Chat.Types (GroupInfo (membership), IsContact (contactId'), PendingContactConnection (PendingContactConnection, pccConnId), User (User, userId), groupMemberId')
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (crSmpQueues), ConnectionRequestUri (CRContactUri, CRInvitationUri), CreatedConnLink (CCLink), SMPQueue (qServer), UserId, simplexConnReqUri)
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Encoding.String (strEncode)
import System.Timeout (timeout)

-- The lock serializes address replacement, admission and deletion.
data Gateway = Gateway Config ChatController FilePath UserId (MVar Bool) (Limiter, Limiter) (TMVar ())

gateway :: Config -> ChatController -> User -> TMVar () -> IO Gateway
gateway cfg = gatewayAt (databasePrefix $ cfgStorageDirectory cfg) cfg

gatewayAt :: FilePath -> Config -> ChatController -> User -> TMVar () -> IO Gateway
gatewayAt prefix cfg cc User{userId} wake = do
    mutex <- newMVar False
    let limiter = newLimiter (cfgRequestsPerMinute cfg)
    limits <- (,) <$> limiter <*> limiter
    pure $ Gateway cfg cc prefix userId mutex limits wake

gatewayPrefix :: Gateway -> FilePath
gatewayPrefix (Gateway _ _ prefix _ _ _ _) = prefix

gatewayGroupLimiter :: Gateway -> Limiter
gatewayGroupLimiter (Gateway _ _ _ _ _ (_, groups) _) = groups

-- Low-level access for trusted embedders; commands accepted over the admin
-- socket must use the policy-aware operations below.
withGatewayController :: Gateway -> (Config -> ChatController -> IO a) -> IO a
withGatewayController (Gateway cfg cc _ _ mutex _ _) action =
    withMVar mutex $ const (action cfg cc)

-- Updating the public profile also updates the upstream short-link data.
withProfileController :: Gateway -> Bool -> (Config -> ChatController -> IO a) -> IO a
withProfileController (Gateway cfg cc _ uid mutex _ _) mutation action = withMVar mutex $ \_ -> do
    when (mutation && cfgStrictServers cfg) $
        currentAddress cc uid >>= mapM_ (requireAddressAllowed cfg)
    action cfg cc

getAddress :: Gateway -> IO (Maybe Text)
getAddress (Gateway cfg cc _ uid mutex _ _) = withMVar mutex $ \_ ->
    currentAddress cc uid >>= traverse (exportAddress cfg)

currentAddress :: ChatController -> UserId -> IO (Maybe UserContactLink)
currentAddress cc uid =
    sendChatCmd cc (APIShowMyAddress uid) >>= \case
        Right (CRUserContactLink User{userId = owner} address) | owner == uid -> pure (Just address)
        Left (ChatErrorStore SEUserContactLinkNotFound) -> pure Nothing
        _ -> fail "Cannot look up the contact address."

addressAllowed :: Config -> UserContactLink -> Bool
addressAllowed cfg UserContactLink{connLinkContact = CCLink (CRContactUri details _) _} =
    not (cfgStrictServers cfg) || all (configuredSmpServer cfg . qServer) (crSmpQueues details)

requireAddressAllowed :: Config -> UserContactLink -> IO ()
requireAddressAllowed cfg address =
    unless (addressAllowed cfg address) $
        Security.reject "Permanent address relay is outside the configured SMP policy."

exportAddress :: Config -> UserContactLink -> IO Text
exportAddress cfg address@UserContactLink{connLinkContact = CCLink uri _} = do
    requireAddressAllowed cfg address
    either (const $ fail "Invalid address encoding.") pure (decodeUtf8' $ strEncode uri)

-- Only a fully reconciled active address admits requests. Keep the gate
-- closed if a filesystem or upstream operation fails, including cancellation.
withAddressChange :: MVar Bool -> Bool -> IO a -> IO a
withAddressChange mutex enabled action = mask $ \restore -> do
    _ <- takeMVar mutex
    result <- restore action `onException` putMVar mutex False
    putMVar mutex enabled
    pure result

revokeAddress :: Gateway -> IO ()
revokeAddress gw = revokeAddressWith gw (pure ())

revokeAddressWith :: Gateway -> IO () -> IO ()
revokeAddressWith (Gateway _ cc _ uid mutex _ _) recordIntent =
    withAddressChange mutex False $ recordIntent >> deleteCurrentAddress cc uid

deleteCurrentAddress :: ChatController -> UserId -> IO ()
deleteCurrentAddress cc uid = currentAddress cc uid >>= mapM_ (const revoke)
  where
    revoke =
        sendChatCmd cc (APIDeleteMyAddress uid) >>= \case
            Right (CRUserContactLinkDeleted User{userId = owner}) | owner == uid -> pure ()
            _ -> fail "Cannot revoke the contact address."

-- Startup reuses an existing address. Rotation deletes the previous link and
-- commits the new link before allowing any requests on it.
regenerateAddress :: Gateway -> IO Text
regenerateAddress (Gateway cfg cc _ uid mutex _ _) =
    withAddressChange mutex True $ ensureAddress cfg cc uid

rotateAddress :: Gateway -> IO () -> IO () -> IO Text
rotateAddress (Gateway cfg cc _ uid mutex _ _) recordIntent clearIntent =
    withAddressChange mutex True $
        recordIntent >> deleteCurrentAddress cc uid >> (ensureAddress cfg cc uid <* clearIntent)

ensureAddress :: Config -> ChatController -> UserId -> IO Text
ensureAddress cfg cc uid = do
    address <- currentAddress cc uid >>= maybe create pure
    full <- exportAddress cfg address
    configureAddress cfg cc uid address
    pure full
  where
    create =
        sendChatCmd cc (APICreateMyAddress uid Nothing Nothing) >>= \case
            Right (CRUserContactLinkCreated User{userId = owner} _)
                | owner == uid ->
                    currentAddress cc uid >>= maybe (fail "Missing new address.") pure
            _ -> fail "Cannot create the contact address."

-- Under one gate, distinguish a missing row from lookup failure. Restoring
-- a database may only configure an existing link, never create a new one.
data RestoredAddress = AddressMissing | AddressSuspended | AddressEnabled

configureExistingAddress :: Gateway -> IO RestoredAddress
configureExistingAddress (Gateway cfg cc _ uid mutex _ _) = modifyMVar mutex $ \_ ->
    currentAddress cc uid >>= \case
        Nothing -> pure (False, AddressMissing)
        Just address
            | addressAllowed cfg address -> configureAddress cfg cc uid address >> pure (True, AddressEnabled)
            -- Preserve the link on disk. A subsequent restart with
            -- the original policy can restore admissions on it.
            | otherwise -> pure (False, AddressSuspended)

configureAddress :: Config -> ChatController -> UserId -> UserContactLink -> IO ()
configureAddress cfg cc uid UserContactLink{addressSettings = previous@AddressSettings{chatLayout}} = do
    let welcome = if cfgGroupEnabled cfg then T.empty else cfgWelcomeMessage cfg
        settings = AddressSettings False Nothing chatLayout (if T.null welcome then Nothing else Just $ MCText welcome)
    -- Library auto-accept bypasses admission limits. Accept via the documented
    -- API only after our single admission worker has checked capacity.
    unless (settings == previous) $
        sendChatCmd cc (APISetAddressSettings uid Nothing settings) >>= \case
            Right (CRUserContactLinkUpdated User{userId = owner} _) | owner == uid -> pure ()
            _ -> fail "Cannot configure the contact address."

-- APIAddContact creates a direct connection before a contact exists. Count
-- its outstanding slot across restarts and release it when the same
-- connection is attached to a contact or deleted by the controller.
issuedFrom :: Query
issuedFrom =
    " FROM connections WHERE user_id=? AND conn_type='contact' AND contact_id IS NULL \
    \ AND conn_level=0 AND via_contact IS NULL AND contact_conn_initiated=1 AND conn_req_inv IS NOT NULL"

createInvitation :: Gateway -> IO Text
createInvitation (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _) _) = withMVar mutex $ \_ -> do
    (full, outstanding) <- withTransaction chatStore $ \db -> do
        full <- atContactLimit cfg uid db
        pending <-
            DB.query
                db
                ("SELECT 1" <> issuedFrom <> " LIMIT 1 OFFSET ?")
                (uid, cfgMaxPendingRequests cfg - 1) ::
                IO [Only Int]
        pure (full, not $ null pending)
    when full $ Security.reject "The contact limit has been reached."
    when outstanding $ Security.reject "The outstanding invitation limit has been reached."
    allowed <- admit limiter
    unless allowed $ Security.reject "Admission rate limit reached. Try later."
    sendChatCmd cc (APIAddContact uid False) >>= \case
        Right (CRInvitation User{userId = owner} (CCLink uri@(CRInvitationUri details _) _) PendingContactConnection{pccConnId})
            | owner == uid ->
                if all (invitationServerAllowed cfg . qServer) (crSmpQueues details)
                    then either (const $ Security.reject "Invalid invitation encoding.") pure (decodeUtf8' $ strEncode $ simplexConnReqUri uri)
                    else do
                        deleteInvitation cc uid pccConnId
                        Security.reject "The invitation queues do not meet the configured relay policy."
        _ -> Security.reject "Invitation creation unconfirmed. Inspect pending invitations before retrying."

-- List reservation IDs only. Reading the inventory must not disclose invite secrets.
listInvitationPage :: Gateway -> Int64 -> IO [(Int64, Text)]
listInvitationPage (Gateway _ ChatController{chatStore} _ uid mutex _ _) cursor = withMVar mutex $ \_ ->
    withTransaction chatStore $ \db ->
        DB.query
            db
            ("SELECT connection_id, 'pending'" <> issuedFrom <> " AND connection_id>? ORDER BY connection_id LIMIT 256")
            (uid, cursor)

revokeInvitation :: Gateway -> Int64 -> IO ()
revokeInvitation (Gateway _ cc@ChatController{chatStore} _ uid mutex _ _) ident = withMVar mutex $ \_ -> do
    issued <- withTransaction chatStore $ \db ->
        DB.query
            db
            ("SELECT 1" <> issuedFrom <> " AND connection_id=?")
            (uid, ident) ::
            IO [Only Int]
    unless (issued == [Only 1]) $ Security.reject "Outstanding invitation not found."
    deleteInvitation cc uid ident

deleteInvitation :: ChatController -> UserId -> Int64 -> IO ()
deleteInvitation cc uid ident =
    -- Inside the upstream connection lock CTContactConnection rechecks that
    -- contact_id is NULL. A concurrently consumed link cannot delete a chat.
    sendChatCmd cc (APIDeleteChat (ChatRef CTContactConnection ident Nothing) (CDMFull False)) >>= \case
        Right (CRContactConnectionDeleted User{userId = owner} PendingContactConnection{pccConnId})
            | owner == uid && pccConnId == ident -> pure ()
        _ -> Security.reject "Invitation revocation unconfirmed. Inspect pending invitations before retrying."

-- Upstream getUserContacts loads full profiles and images before filtering
-- provisional contacts. Only project the two public administration fields.
activeFrom :: Query
activeFrom =
    " FROM contacts ct WHERE ct.user_id=? AND ct.deleted=0 AND EXISTS \
    \ (SELECT 1 FROM connections c WHERE c.user_id=ct.user_id AND c.contact_id=ct.contact_id)"

listContacts :: Gateway -> IO [(Int64, Text)]
listContacts (Gateway _ ChatController{chatStore} _ uid mutex _ _) = withMVar mutex $ \_ ->
    withTransaction chatStore $ \db ->
        DB.query db ("SELECT ct.contact_id, ct.local_display_name" <> activeFrom <> " ORDER BY ct.contact_id") (Only uid)

listContactPage :: Gateway -> Int64 -> IO [(Int64, Text)]
listContactPage (Gateway _ ChatController{chatStore} _ uid mutex _ _) cursor = withMVar mutex $ \_ ->
    withTransaction chatStore $ \db ->
        DB.query
            db
            ( "SELECT ct.contact_id, ct.local_display_name"
                <> activeFrom
                <> " AND ct.contact_id>? ORDER BY ct.contact_id LIMIT 256"
            )
            (uid, cursor)

activeContact :: ChatController -> UserId -> Int64 -> IO (Int64, Text)
activeContact ChatController{chatStore} uid ident =
    withTransaction
        chatStore
        ( \db ->
            DB.query db ("SELECT ct.contact_id, ct.local_display_name" <> activeFrom <> " AND ct.contact_id=?") (uid, ident)
        )
        >>= \case
            [row] -> pure row
            _ -> Security.reject "Active direct contact not found."

showContact :: Gateway -> Int64 -> IO (Int64, Text)
showContact (Gateway _ cc _ uid mutex _ _) ident =
    withMVar mutex $ const (activeContact cc uid ident)

removeContact :: Gateway -> Int64 -> IO ()
removeContact (Gateway _ cc _ uid mutex _ _) ident = withMVar mutex $ \_ -> do
    void $ activeContact cc uid ident
    sendChatCmd cc (APIDeleteChat (ChatRef CTDirect ident Nothing) (CDMFull False)) >>= \case
        Right (CRContactDeleted User{userId = owner} ct) | owner == uid && contactId' ct == ident -> pure ()
        _ -> Security.reject "Could not remove the direct contact."

-- No forwarding, group, attachment, quote or mentions are representable here.
sendDirectText :: Gateway -> Int64 -> Text -> IO ()
sendDirectText (Gateway _ cc _ uid mutex _ _) ident body = withMVar mutex $ \_ -> do
    unless
        ( T.length body <= 4096
            && not (T.null $ T.strip body)
            && B.length (encodeUtf8 body) <= 4096
            && not (T.any (\c -> isControl c && c /= '\n' && c /= '\t') body)
        )
        $ Security.reject "Invalid message. Use up to 4096 UTF-8 bytes of plain text."
    void $ activeContact cc uid ident
    let message = ComposedMessage Nothing Nothing (MCText body) mempty
    sendChatCmd cc (APISendMessages (SRDirect ident) False Nothing False (message :| [])) >>= \case
        Right (CRNewChatItems User{userId = owner} [AChatItem SCTDirect SMDSnd (DirectChat ct) _])
            | owner == uid && contactId' ct == ident -> pure ()
        _ -> Security.reject "Message submission unconfirmed. Do not retry automatically."

recentDirectText :: Gateway -> Int64 -> IO [(Int64, Text)]
recentDirectText (Gateway _ cc _ uid mutex _ _) ident = withMVar mutex $ \_ -> do
    void $ activeContact cc uid ident
    sendChatCmd cc (APIGetChat (ChatRef CTDirect ident Nothing) (Just MCText_) (CPLast 32) Nothing) >>= \case
        Right (CRApiChat User{userId = owner} (AChat SCTDirect Chat{chatInfo = DirectChat ct, chatItems}) _)
            | owner == uid && contactId' ct == ident ->
                pure
                    [ (itemId, body)
                    | CChatItem
                        SMDRcv
                        ChatItem
                            { meta = CIMeta{itemId, itemDeleted = Nothing}
                            , content = CIRcvMsgContent (MCText body)
                            , file = Nothing
                            } <-
                        chatItems
                    ]
        _ -> Security.reject "Could not read the selected direct conversation."

-- Separate one-slot signals ensure workers cannot consume each other's wakeup.
data WorkerSignals = WorkerSignals
    {contactWake :: TMVar (), invitationWake :: TMVar (), groupLinkWake :: TMVar ()}

newWorkerSignals :: IO WorkerSignals
newWorkerSignals = atomically $ WorkerSignals <$> newEmptyTMVar <*> newEmptyTMVar <*> newEmptyTMVar

drainEvents :: ChatController -> TMVar () -> IO ()
drainEvents cc wake = do
    signals <- newWorkerSignals
    drainWorkerEvents cc (signals{contactWake = wake})

-- Consume every upstream event. Workers reread current state under the gateway
-- lock, so a delayed notification cannot authorize a join or a role change.
drainWorkerEvents :: ChatController -> WorkerSignals -> IO ()
drainWorkerEvents ChatController{outputQ} signals = forever $ atomically $ do
    (_, event) <- readTBQueue outputQ
    let notify field = void $ tryPutTMVar (field signals) ()
    case event of
        Right CEvtReceivedContactRequest{} -> notify contactWake
        Right CEvtReceivedGroupInvitation{} -> notify invitationWake
        Right CEvtReceivedGroupInvitationViaGroup{} -> notify invitationWake
        Right CEvtUserJoinedGroup{} -> notify groupLinkWake
        Right CEvtMemberRole{groupInfo, member}
            | groupMemberId' member == groupMemberId' (membership groupInfo) -> notify groupLinkWake
        _ -> pure ()

-- The pinned chat store creates a provisional contact for an inbound request.
-- Accepted requests can remain in contact_requests; a connection distinguishes
-- them. Scope admission to the current address (never approve revoked links).
pendingFrom :: Query
pendingFrom =
    " FROM contact_requests r JOIN user_contact_links u ON u.user_contact_link_id=r.user_contact_link_id \
    \ WHERE u.user_id=r.user_id AND r.user_id=? AND u.local_display_name='' AND u.group_id IS NULL \
    \ AND r.business_group_id IS NULL AND NOT EXISTS \
    \ (SELECT 1 FROM connections c WHERE c.user_id=r.user_id AND c.contact_id=r.contact_id)"

-- Count only requests that still belong to the current address.
pendingCount :: Gateway -> IO Int
pendingCount (Gateway _ ChatController{chatStore} _ uid mutex _ _) = withMVar mutex $ \_ ->
    withTransaction chatStore (\db -> DB.query db ("SELECT COUNT(*)" <> pendingFrom) (Only uid)) >>= \case
        [Only n] -> pure n
        _ -> fail "Cannot count pending requests."

-- Snapshot at most the eligible pending prefix. Manual acceptance checks
-- membership again under the same gateway gate used by the automatic worker.
listPending :: Gateway -> IO [(Int64, Text)]
listPending (Gateway cfg ChatController{chatStore} _ uid mutex _ _) =
    withMVar mutex $ \enabled ->
        if not enabled
            then pure []
            else withTransaction chatStore $ \db ->
                DB.query
                    db
                    ("SELECT r.contact_request_id, r.local_display_name" <> pendingFrom <> " ORDER BY r.contact_request_id LIMIT ?")
                    (uid, cfgMaxPendingRequests cfg)

listPendingPage :: Gateway -> Int64 -> IO [(Int64, Text)]
listPendingPage (Gateway cfg ChatController{chatStore} _ uid mutex _ _) cursor =
    withMVar mutex $ \enabled ->
        if not enabled
            then pure []
            else withTransaction chatStore $ \db ->
                DB.query
                    db
                    ( "SELECT contact_request_id, local_display_name FROM (SELECT r.contact_request_id, r.local_display_name"
                        <> pendingFrom
                        <> " ORDER BY r.contact_request_id LIMIT ?) eligible WHERE contact_request_id>? ORDER BY contact_request_id LIMIT 256"
                    )
                    (uid, cfgMaxPendingRequests cfg, cursor)

acceptPending :: Gateway -> Int64 -> IO ()
acceptPending = decidePending True

rejectPending :: Gateway -> Int64 -> IO ()
rejectPending = decidePending False

decidePending :: Bool -> Gateway -> Int64 -> IO ()
decidePending approve (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _) _) ident =
    withMVar mutex $ \enabled -> do
        unless enabled $ Security.reject "Address is revoked or unavailable."
        -- Exclude overflow requests even when their upstream rows await cleanup.
        eligible <- withTransaction chatStore $ \db ->
            DB.query
                db
                ( "SELECT 1 FROM (SELECT r.contact_request_id"
                    <> pendingFrom
                    <> " ORDER BY r.contact_request_id LIMIT ?) eligible WHERE contact_request_id=?"
                )
                (uid, cfgMaxPendingRequests cfg, ident) ::
                IO [Only Int]
        unless (eligible == [Only 1]) $ Security.reject "Pending request not found."
        if approve
            then do
                full <- withTransaction chatStore (atContactLimit cfg uid)
                when full $ Security.reject "The contact limit has been reached."
                allowed <- admit limiter
                unless allowed $ Security.reject "Admission rate limit reached. Try later."
                sendChatCmd cc (APIAcceptContact False ident) >>= \case
                    Right CRAcceptingContactRequest{} -> pure ()
                    _ -> Security.reject "Contact acceptance unconfirmed. Inspect contacts and pending requests."
            else
                sendChatCmd cc (APIRejectContact ident False) >>= \case
                    Right CRContactRequestRejected{} -> pure ()
                    _ -> Security.reject "Contact rejection unconfirmed. Inspect pending requests."

atContactLimit :: Config -> UserId -> DB.Connection -> IO Bool
atContactLimit cfg uid db = do
    rows <-
        DB.query
            db
            ("SELECT 1" <> activeFrom <> " UNION ALL SELECT 1" <> issuedFrom <> " LIMIT 1 OFFSET ?")
            (uid, uid, cfgMaxContacts cfg - 1) ::
            IO [Only Int]
    pure $ not (null rows)

admissions :: TVar Bool -> Gateway -> IO ()
admissions stop (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _) wake) = loop 0 0
  where
    loop previous overPrevious = do
        ensureRunning
        void $ timeout 30000000 (atomically $ takeTMVar wake `orElse` (readTVar stop >>= check))
        ensureRunning
        (upper, cutoff) <- withTransaction chatStore $ \db -> do
            newest <- DB.query db ("SELECT r.contact_request_id" <> pendingFrom <> " ORDER BY r.contact_request_id DESC LIMIT 1") (Only uid)
            boundary <- DB.query db ("SELECT r.contact_request_id" <> pendingFrom <> " ORDER BY r.contact_request_id LIMIT 1 OFFSET ?") (uid, cfgMaxPendingRequests cfg - 1)
            let upper = oneId 0 newest
            pure (upper, oneId upper boundary)
        if upper == 0
            then loop 0 0
            else do
                -- Recheck capacity under the gate for each eligible row. A concurrent
                -- administrative removal can free a slot after this initial census.
                next <-
                    if cfgAutoAccept cfg
                        then cycleRange 0 previous cutoff accept
                        else do
                            full <- withTransaction chatStore (atContactLimit cfg uid)
                            if full then cycleRange 0 previous cutoff rejectIfFull else pure 0
                overNext <- cycleRange cutoff overPrevious upper rejectOverflow
                -- Coalesce floods and bound continuously failing cleanup attempts.
                delay <- registerDelay 1000000
                atomically $ (readTVar delay >>= check) `orElse` (readTVar stop >>= check)
                loop next overNext

    oneId fallback [] = fallback
    oneId _ (Only n : _) = n

    ensureRunning = readTVarIO stop >>= flip when (throwIO AsyncCancelled)

    -- Resume with the request that was waiting for a rate slot, then wrap.
    -- Returning the last visited ID also bounds rescanning under overload.
    cycleRange lower previous upper step = do
        let start = max lower (min previous upper)
        visit start upper step >>= \case
            Just cursor -> pure cursor
            Nothing -> fromMaybe lower <$> visit lower start step

    -- One query per range segment and at most one page of mutations. The
    -- cursor lets later sweeps reach the rest, even if early requests fail.
    visit :: Int64 -> Int64 -> (Int64 -> IO Bool) -> IO (Maybe Int64)
    visit cursor upper step
        | cursor >= upper = pure Nothing
        | otherwise = do
            ensureRunning
            ids <- withTransaction chatStore $ \db ->
                DB.query db ("SELECT r.contact_request_id" <> pendingFrom <> " AND r.contact_request_id>? AND r.contact_request_id<=? ORDER BY r.contact_request_id LIMIT 32") (uid, cursor, upper)
            let page lastId [] = pure $ if length ids == 32 then Just lastId else Nothing
                page lastId (Only request : rest) = do
                    more <- withMVar mutex $ \accepting ->
                        if not accepting
                            then pure False
                            else do
                                ensureRunning
                                exists <- withTransaction chatStore $ \db ->
                                    DB.query db ("SELECT 1" <> pendingFrom <> " AND r.contact_request_id=?") (uid, request) :: IO [Only Int]
                                if null exists then pure True else step request
                    if more then page request rest else pure (Just lastId)
            page cursor ids

    reject request = void (sendChatCmd cc (APIRejectContact request False)) >> pure True

    -- Requests can move into the eligible prefix while a page is processed.
    rejectOverflow request = do
        overflow <- withTransaction chatStore $ \db ->
            DB.query
                db
                ("SELECT 1" <> pendingFrom <> " AND r.contact_request_id<? LIMIT 1 OFFSET ?")
                (uid, request, cfgMaxPendingRequests cfg - 1) ::
                IO [Only Int]
        if null overflow then pure True else reject request

    rejectIfFull request = do
        full <- withTransaction chatStore (atContactLimit cfg uid)
        if full then reject request else pure False

    accept request = do
        -- Charge an attempt even if its acknowledgement fails. Reconciliation
        -- retries only if the official store still identifies a pending request.
        full <- withTransaction chatStore (atContactLimit cfg uid)
        if full
            then reject request
            else do
                allowed <- admit limiter
                if allowed
                    then void (sendChatCmd cc (APIAcceptContact False request)) >> pure True
                    else pure False
