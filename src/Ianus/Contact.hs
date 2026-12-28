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
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Contact (
    Gateway,
    gateway,
    gatewayAt,
    gatewayWithSignals,
    gatewayStatus,
    addressEnabled,
    gatewayHealth,
    gatewayDiagnostics,
    DeliveryOutcome (..),
    trackDelivery,
    gatewayPrefix,
    gatewayRegistry,
    publicInvitations,
    gatewaySession,
    gatewayPersonality,
    drainConfiguredEvents,
    replyGroupAddress,
    sendGroupReply,
    directOrigin,
    invitationOrigin,
    invitationOrigins,
    requirePrivateLink,
    membershipIdentity,
    pendingIdentity,
    replyDirect,
    replyToCommand,
    sendCheckedText,
    replyDirectLocked,
    replyAddress,
    replyInvitation,
    drainWorkerEventsWith,
    matchesPublicCommand,
    currentRequestConnection,
    freshPublicTimestamp,
    SubscriptionGate,
    emptySubscriptionGate,
    updateSubscriptions,
    subscriptionAvailable,
    sendGroupLinkReply,
    gatewayGroupLimiter,
    RestoredAddress (..),
    createInvitation,
    listInvitationPage,
    reconcilePendingInvitations,
    revokeInvitation,
    revokeInvitationChecked,
    removeContactChecked,
    decidePendingChecked,
    addressGuard,
    revokeAddressChecked,
    rotateAddressChecked,
    configureExistingAddress,
    getAddress,
    revokeAddress,
    revokeAddressWith,
    regenerateAddress,
    rotateAddress,
    rotateAddressWithRecovery,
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
    admissionAttempt,
    drainEvents,
    drainWorkerEvents,
    WorkerSignals (..),
    newWorkerSignals,
    withAddressChange,
) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (AsyncCancelled (..))
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (catch, mask, onException, throwIO)
import Control.Monad (forM_, forever, unless, void, when)
import Data.ByteString qualified as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Time.Clock (UTCTime, getCurrentTime)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.Contact.Admission (activeFrom, issuedFrom, pendingFrom)
import Ianus.Database (Only (..), invitationIdentity)
import Ianus.LinkRegistry (LinkKind (ContactLink, GeneratedLink), LinkRegistry, recordLink, recordNewLink, requireRegistryWritable)
import Ianus.LinkRegistry qualified as Registry
import Ianus.Personality qualified as P
import Ianus.Public.Catalog (Permission (ContactsRead, GroupsRead))
import Ianus.Public.Command
import Ianus.Public.Session qualified as S
import Ianus.RateLimit (Limiter, QueueResult (..), SourceWindow, admit, admitSource, emptyWindow, newLimiter, tryEnqueuePublic)
import Ianus.Security qualified as Security
import Ianus.Simplex.Command (sendChatCmd, sendGuardedDirect, sendGuardedGroupCmd)
import Ianus.Storage (databasePrefix)
import Simplex.Chat.Controller (ChatCommand (APIAcceptContact, APIAddContact, APICreateMyAddress, APIDeleteChat, APIDeleteMyAddress, APIGetChat, APIRejectContact, APISendMessages, APISetAddressSettings, APIShowMyAddress), ChatController (ChatController, chatStore, outputQ), ChatDeleteMode (CDMFull), ChatError (ChatErrorStore), ChatEvent (CEvtMemberRole, CEvtNewChatItems, CEvtReceivedContactRequest, CEvtReceivedGroupInvitation, CEvtReceivedGroupInvitationViaGroup, CEvtSubscriptionStatus, CEvtUserJoinedGroup, groupInfo, member), ChatPagination (CPLast), ChatResponse (CRAcceptingContactRequest, CRApiChat, CRContactConnectionDeleted, CRContactDeleted, CRContactRequestRejected, CRInvitation, CRNewChatItems, CRUserContactLink, CRUserContactLinkCreated, CRUserContactLinkDeleted, CRUserContactLinkUpdated), ComposedMessage (ComposedMessage), SendRef (SRDirect, SRGroup))
import Simplex.Chat.Messages (AChat (AChat), AChatItem (AChatItem), CChatItem (CChatItem), CIMeta (CIMeta, itemDeleted, itemId), Chat (Chat, chatInfo, chatItems), ChatInfo (DirectChat, GroupChat), ChatItem (ChatItem, content, file, meta), ChatRef (ChatRef), ChatType (CTContactConnection, CTDirect), SChatType (SCTDirect, SCTGroup))
import Simplex.Chat.Messages.CIContent (CIContent (CIRcvMsgContent), SMsgDirection (SMDRcv, SMDSnd))
import Simplex.Chat.Protocol (MsgContent (MCText), MsgContentTag (MCText_), MsgPriority (MPNormal))
import Simplex.Chat.Store (AddressSettings (AddressSettings, chatLayout), StoreError (SEUserContactLinkNotFound), UserContactLink (UserContactLink, addressSettings, connLinkContact), withTransaction)
import Simplex.Chat.Types (AgentConnId, ConnReqInvitation, GroupInfo (membership), IsContact (contactId'), PendingContactConnection (PendingContactConnection, pccConnId), User (User, userId), groupId', groupMemberId')
import Simplex.Chat.Types.Preferences (groupPrefsFromRow, mergeGroupPreferences)
import Simplex.Chat.Types.Shared (GroupMemberRole)
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (crSmpQueues), ConnectionRequestUri (CRContactUri, CRInvitationUri), CreatedConnLink (CCLink), SMPQueue (qServer), UserId, simplexConnReqUri)
import Simplex.Messaging.Agent.Store.Common (DBStore)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Encoding.String (strEncode)
import Simplex.Messaging.Protocol (SMPServer)
import System.Timeout (timeout)

-- Taking the MVar serializes admission and address changes. Its value controls
-- admissions through the permanent address. Upstream subscribers can
-- still change the underlying chat state while Ianus holds the mutex.
data Gateway = Gateway Config ChatController FilePath UserId (MVar Bool) (Limiter, Limiter, LinkRegistry) WorkerSignals

gateway :: LinkRegistry -> Config -> ChatController -> User -> TMVar () -> IO Gateway
gateway registry cfg = gatewayAt registry (databasePrefix $ cfgStorageDirectory cfg) cfg

gatewayAt :: LinkRegistry -> FilePath -> Config -> ChatController -> User -> TMVar () -> IO Gateway
gatewayAt registry prefix cfg cc user wake = do
    signals <- newWorkerSignals
    gatewayWithSignals registry prefix cfg cc user (signals{contactWake = wake})

gatewayWithSignals :: LinkRegistry -> FilePath -> Config -> ChatController -> User -> WorkerSignals -> IO Gateway
gatewayWithSignals registry prefix cfg cc User{userId} signals = do
    mutex <- newMVar False
    let limiter = newLimiter (cfgRequestsPerMinute cfg)
    admissionLimit <- limiter
    groupLimit <- limiter
    pure $ Gateway cfg cc prefix userId mutex (admissionLimit, groupLimit, registry) signals

addressEnabled :: Gateway -> IO Bool
addressEnabled (Gateway _ _ _ _ mutex _ _) = readMVar mutex

gatewayStatus :: Gateway -> IO Text
gatewayStatus (Gateway _ _ _ _ _ _ signals) =
    readTVarIO (subscriptions signals) >>= \case
        SubscriptionOverflow -> pure "public-commands-suspended"
        PendingSubscriptions _ -> pure "ready"

gatewayPrefix :: Gateway -> FilePath
gatewayPrefix (Gateway _ _ prefix _ _ _ _) = prefix

gatewayGroupLimiter :: Gateway -> Limiter
gatewayGroupLimiter (Gateway _ _ _ _ _ (_, groups, _) _) = groups

gatewayRegistry :: Gateway -> LinkRegistry
gatewayRegistry (Gateway _ _ _ _ _ (_, _, registry) _) = registry

-- Low-level access for trusted embedders; commands accepted over the admin
-- socket must use the policy-aware operations below.
withGatewayController :: Gateway -> (Config -> ChatController -> IO a) -> IO a
withGatewayController (Gateway cfg cc _ _ mutex _ _) action =
    withMVar mutex $ const (action cfg cc)

-- Updating the public profile also updates the upstream short-link data.
withProfileController :: Gateway -> Bool -> (Config -> ChatController -> IO a) -> IO a
withProfileController (Gateway cfg cc _ uid mutex _ _) mutation action = withMVar mutex $ \_ -> do
    when mutation $
        currentAddress cc uid >>= mapM_ (requireAddressAllowed cfg)
    action cfg cc

getAddress :: Gateway -> IO (Maybe Text)
getAddress gw@(Gateway cfg cc _ uid mutex _ _) = withMVar mutex $ \_ ->
    currentAddress cc uid >>= traverse (exportAddress (gatewayRegistry gw) cfg)

currentAddress :: ChatController -> UserId -> IO (Maybe UserContactLink)
currentAddress cc uid =
    sendChatCmd cc (APIShowMyAddress uid) >>= \case
        Right (CRUserContactLink User{userId = owner} address) | owner == uid -> pure (Just address)
        Left (ChatErrorStore SEUserContactLinkNotFound) -> pure Nothing
        _ -> fail "Cannot look up the contact address."

addressAllowed :: Config -> UserContactLink -> Bool
addressAllowed cfg UserContactLink{connLinkContact = CCLink (CRContactUri details _) _} =
    all (configuredSmpServer cfg . qServer) (crSmpQueues details)

requireAddressAllowed :: Config -> UserContactLink -> IO ()
requireAddressAllowed cfg address =
    unless (addressAllowed cfg address) $
        Security.reject "Permanent address relay is outside the configured SMP policy."

exportAddress :: LinkRegistry -> Config -> UserContactLink -> IO Text
exportAddress registry cfg address@UserContactLink{connLinkContact = CCLink uri _} = do
    requireAddressAllowed cfg address
    uriText <- either (const $ fail "Invalid address encoding.") pure (decodeUtf8' $ strEncode uri)
    recordLink registry ContactLink uriText
    pure uriText

-- Only a fully reconciled active address admits requests. Restore the
-- previous gate on preflight failure. Once a mutation may have started,
-- any exception, including cancellation, leaves admissions disabled.
withAddressChange :: MVar Bool -> Bool -> IO a -> IO a
withAddressChange mutex enabled = checkedAddressChange mutex enabled (pure ())

checkedAddressChange :: MVar Bool -> Bool -> IO () -> IO a -> IO a
checkedAddressChange mutex enabled preflight action = mask $ \restore -> do
    prior <- takeMVar mutex
    restore preflight `onException` putMVar mutex prior
    result <- restore action `onException` putMVar mutex False
    putMVar mutex enabled
    pure result

revokeAddress :: Gateway -> IO ()
revokeAddress gw = revokeAddressWith gw (pure ())

revokeAddressWith :: Gateway -> IO () -> IO ()
revokeAddressWith gw recordIntent = revokeAddressChecked id gw (pure ()) recordIntent

addressGuard :: Gateway -> IO (IO ())
addressGuard gw@(Gateway cfg cc _ uid mutex _ _) = withMVar mutex $ \_ -> do
    let readCurrent = currentAddress cc uid >>= traverse (exportAddress (gatewayRegistry gw) cfg)
    expected <- readCurrent
    pure $ readCurrent >>= \actual -> unless (actual == expected) $ Security.reject "Address is revoked or unavailable."

revokeAddressChecked :: (IO () -> IO ()) -> Gateway -> IO () -> IO () -> IO ()
revokeAddressChecked recover (Gateway _ cc _ uid mutex _ _) validate recordIntent =
    checkedAddressChange mutex False validate $ recover $ recordIntent >> deleteCurrentAddress cc uid

deleteCurrentAddress :: ChatController -> UserId -> IO ()
deleteCurrentAddress cc uid = currentAddress cc uid >>= mapM_ (const revoke)
  where
    revoke =
        sendChatCmd cc (APIDeleteMyAddress uid) >>= \case
            Right (CRUserContactLinkDeleted User{userId = owner}) | owner == uid -> pure ()
            _ -> fail "Cannot revoke the contact address."

-- Reuse an existing address if present. This path preserves the listener.
-- Gateway startup calls it only for a fresh identity.
regenerateAddress :: Gateway -> IO Text
regenerateAddress gw@(Gateway cfg cc _ uid mutex _ _) =
    withAddressChange mutex True $ ensureAddress (gatewayRegistry gw) cfg cc uid

rotateAddress :: Gateway -> IO () -> IO () -> IO Text
rotateAddress = rotateAddressWithRecovery id

-- A read-only preflight refusal preserves a working contact address. The
-- daemon's restart-on-ambiguity handler applies once rotation actually starts.
rotateAddressWithRecovery :: (IO Text -> IO Text) -> Gateway -> IO () -> IO () -> IO Text
rotateAddressWithRecovery recover gw = rotateAddressChecked recover gw (pure ())

rotateAddressChecked :: (IO Text -> IO Text) -> Gateway -> IO () -> IO () -> IO () -> IO Text
rotateAddressChecked recover gw@(Gateway cfg cc _ uid mutex _ _) validate recordIntent clearIntent =
    checkedAddressChange mutex True (validate >> requireRegistryWritable (gatewayRegistry gw))
        $ recover
        $ recordIntent >> deleteCurrentAddress cc uid >> (ensureAddress (gatewayRegistry gw) cfg cc uid <* clearIntent)

ensureAddress :: LinkRegistry -> Config -> ChatController -> UserId -> IO Text
ensureAddress registry cfg cc uid = do
    address <- currentAddress cc uid >>= maybe create pure
    full <- exportAddress registry cfg address
    configureAddress cfg cc uid address
    pure full
  where
    create = do
        requireRegistryWritable registry
        sendChatCmd cc (APICreateMyAddress uid Nothing Nothing) >>= \case
            Right (CRUserContactLinkCreated User{userId = owner} _)
                | owner == uid ->
                    currentAddress cc uid >>= maybe (fail "Missing new address.") pure
            _ -> fail "Cannot create the contact address."

-- Under one gate, distinguish a missing row from lookup failure. Restoring
-- a database may only configure an existing link, never create a new one.
data RestoredAddress = AddressMissing | AddressSuspended | AddressEnabled

configureExistingAddress :: Gateway -> IO RestoredAddress
configureExistingAddress gw@(Gateway cfg cc _ uid mutex _ _) = modifyMVar mutex $ \_ ->
    currentAddress cc uid >>= \case
        Nothing -> pure (False, AddressMissing)
        Just address
            | addressAllowed cfg address -> do
                void $ exportAddress (gatewayRegistry gw) cfg address
                configureAddress cfg cc uid address
                pure (True, AddressEnabled)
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

createInvitation :: Gateway -> IO Text
createInvitation gw@(Gateway _ _ _ _ mutex _ _) = withMVar mutex $ const (snd <$> issueInvitation gw)

-- The caller holds the admission mutex until the reservation is recorded.
issueInvitation :: Gateway -> IO (Int64, Text)
issueInvitation (Gateway cfg cc@ChatController{chatStore} _ uid _ (limiter, _, registry) signals) = do
    allowed <- admit limiter
    unless allowed $ Security.reject "Admission rate limit reached. Try later."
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
    requireRegistryWritable registry
    sendChatCmd cc (APIAddContact uid False) >>= \case
        Right (CRInvitation User{userId = owner} (CCLink uri@(CRInvitationUri details _) _) PendingContactConnection{pccConnId})
            | owner == uid ->
                if all (invitationServerAllowed cfg . qServer) (crSmpQueues details)
                    then
                        ( do
                            link <- either (const $ Security.reject "Invalid invitation encoding.") pure (decodeUtf8' $ strEncode $ simplexConnReqUri uri)
                            recordNewLink registry link
                            atomically $ modifyTVar' (deliveryNotes signals) (Map.delete pccConnId)
                            pure (pccConnId, link)
                        )
                            `onException` (deleteInvitation cc uid pccConnId `catch` \(Security.AdminError _) -> pure ())
                    else do
                        deleteInvitation cc uid pccConnId
                        Security.reject "The invitation queues do not meet the configured relay policy."
        _ -> Security.reject "Invitation creation unconfirmed. Inspect pending invitations before retrying."

-- Recover a creation interrupted between the upstream store and the registry.
-- Pagination releases the upstream transaction before each registry write.
-- Consumed invitations have no recoverable URI in the official chat store.
reconcilePendingInvitations :: Gateway -> IO ()
reconcilePendingInvitations (Gateway _ ChatController{chatStore} _ uid mutex (_, _, registry) _) =
    withMVar mutex $ const (page 0)
  where
    page cursor = do
        rows <- withTransaction chatStore $ \db ->
            DB.query db ("SELECT connection_id, conn_req_inv" <> issuedFrom <> " AND connection_id>? ORDER BY connection_id LIMIT 32") (uid, cursor) :: IO [(Int64, ConnReqInvitation)]
        walk rows
    walk [] = pure ()
    walk ((ident, uri) : rest) = do
        link <- either (const $ Security.reject "Invalid stored invitation encoding.") pure (decodeUtf8' $ strEncode $ simplexConnReqUri uri)
        recordLink registry GeneratedLink link
        if null rest then page ident else walk rest

-- List reservation IDs only. Reading the inventory must not disclose invite secrets.
listInvitationPage :: Gateway -> Int64 -> IO [(Int64, Text)]
listInvitationPage (Gateway _ ChatController{chatStore} _ uid mutex _ signals) cursor = withMVar mutex $ \_ -> do
    ids <- withTransaction chatStore $ \db ->
        DB.query
            db
            ("SELECT connection_id" <> issuedFrom <> " AND connection_id>? ORDER BY connection_id LIMIT 256")
            (uid, cursor)
    notes <- readTVarIO (deliveryNotes signals)
    let label ident = case Map.lookup ident notes of
            Just Unsent -> "pending-unsent"
            Just Uncertain -> "pending-uncertain"
            _ -> "pending"
    pure [(ident, label ident) | Only ident <- ids]

revokeInvitation :: Gateway -> Int64 -> IO ()
revokeInvitation gw ident = revokeInvitationChecked gw ident (pure ())

revokeInvitationChecked :: Gateway -> Int64 -> IO () -> IO ()
revokeInvitationChecked (Gateway _ cc@ChatController{chatStore} _ uid mutex _ signals) ident validate = withMVar mutex $ \_ -> do
    issued <- withTransaction chatStore $ \db ->
        DB.query
            db
            ("SELECT 1" <> issuedFrom <> " AND connection_id=?")
            (uid, ident) ::
            IO [Only Int]
    unless (issued == [Only 1]) $ Security.reject "Outstanding invitation not found."
    validate
    deleteInvitation cc uid ident
    atomically $ modifyTVar' (deliveryNotes signals) (Map.delete ident)

deleteInvitation :: ChatController -> UserId -> Int64 -> IO ()
deleteInvitation cc uid ident =
    -- Inside the upstream connection lock CTContactConnection rechecks that
    -- contact_id is NULL. A concurrently consumed link cannot delete a chat.
    sendChatCmd cc (APIDeleteChat (ChatRef CTContactConnection ident Nothing) (CDMFull False) Nothing) >>= \case
        Right (CRContactConnectionDeleted User{userId = owner} PendingContactConnection{pccConnId})
            | owner == uid && pccConnId == ident -> pure ()
        _ -> Security.reject "Invitation revocation unconfirmed. Inspect pending invitations before retrying."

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
removeContact gw ident = removeContactChecked gw ident (pure ())

removeContactChecked :: Gateway -> Int64 -> IO () -> IO ()
removeContactChecked (Gateway _ cc _ uid mutex _ _) ident validate = withMVar mutex $ \_ -> do
    void $ activeContact cc uid ident
    validate
    sendChatCmd cc (APIDeleteChat (ChatRef CTDirect ident Nothing) (CDMFull False) Nothing) >>= \case
        Right (CRContactDeleted User{userId = owner} ct) | owner == uid && contactId' ct == ident -> pure ()
        _ -> Security.reject "Could not remove the direct contact."

-- No forwarding, group, attachment, quote or mentions are representable here.
sendDirectText :: Gateway -> Int64 -> Text -> IO ()
sendDirectText (Gateway _ cc _ uid mutex _ _) ident body = withMVar mutex $ const (sendDirectTextLocked cc uid ident body)

sendCheckedText :: Gateway -> Int64 -> Text -> IO () -> IO Text
sendCheckedText gw cid body validate = do
    replyDirect gw cid validate body
    pure "submitted"

sendDirectTextLocked :: ChatController -> UserId -> Int64 -> Text -> IO ()
sendDirectTextLocked cc uid ident body =
    prepareDirectText cc uid ident body >> submitDirectText cc uid ident body

prepareDirectText :: ChatController -> UserId -> Int64 -> Text -> IO ()
prepareDirectText cc uid ident body = do
    unless
        ( T.length body <= 4096
            && not (T.null $ T.strip body)
            && B.length (encodeUtf8 body) <= 4096
            && not (T.any (\c -> isControl c && c /= '\n' && c /= '\t') body)
        )
        $ Security.reject "Invalid message. Use up to 4096 UTF-8 bytes of plain text."
    void $ activeContact cc uid ident

submitDirectText :: ChatController -> UserId -> Int64 -> Text -> IO ()
submitDirectText cc uid ident = submitChecked cc uid ident (pure ())

submitChecked :: ChatController -> UserId -> Int64 -> IO () -> Text -> IO ()
submitChecked cc uid ident = submitReply cc uid ident Nothing

submitReply :: ChatController -> UserId -> Int64 -> Maybe Int64 -> IO () -> Text -> IO ()
submitReply cc uid ident quote validate body = do
    let message = ComposedMessage Nothing quote (MCText body) mempty MPNormal
    sendGuardedDirect cc ident validate (APISendMessages (SRDirect ident) False Nothing False (message :| [])) >>= \case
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
    { contactWake :: TMVar ()
    , invitationWake :: TMVar ()
    , groupLinkWake :: TMVar ()
    , sessionStart :: TVar UTCTime
    , connectionStarts :: TVar (Map.Map AgentConnId UTCTime)
    , personality :: P.Personality
    , mentionRequests :: TBQueue PublicRequest
    , subscriptions :: TVar (SubscriptionGate AgentConnId SMPServer)
    , publicWindow :: TVar (SourceWindow (Either Int64 Int64))
    , classWindows :: TVar (Map.Map WorkClass (SourceWindow (Either Int64 Int64)))
    , memberWindow :: TVar (SourceWindow (Int64, Int64))
    , chatSession :: S.Session
    , publicRequests :: TBQueue PublicRequest
    , lightRequests :: TBQueue PublicRequest
    , preferLight :: TVar Bool
    , lastSubscription :: TVar (Maybe (Set.Set AgentConnId))
    , publicCounts :: TVar (Map.Map Counter Int64)
    , deliveryNotes :: TVar (Map.Map Int64 DeliveryOutcome)
    }

newWorkerSignals :: IO WorkerSignals
newWorkerSignals = do
    start <- getCurrentTime
    session <- S.newSession
    persona <- P.newPersonality
    atomically $
        WorkerSignals
            <$> newEmptyTMVar
            <*> newEmptyTMVar
            <*> newEmptyTMVar
            <*> newTVar start
            <*> newTVar Map.empty
            <*> pure persona
            <*> newTBQueue 4
            <*> newTVar emptySubscriptionGate
            <*> newTVar emptyWindow
            <*> newTVar Map.empty
            <*> newTVar emptyWindow
            <*> pure session
            <*> newTBQueue 24
            <*> newTBQueue 8
            <*> newTVar True
            <*> newTVar Nothing
            <*> newTVar Map.empty
            <*> newTVar Map.empty

data Counter
    = PublicQueued
    | PublicRateLimited
    | PublicQueueFull
    | PublicExpired
    | PublicOtherSubscription
    | PublicTimeouts
    | InvitationUnsent
    | InvitationUncertain
    | InvitationSubmitted
    deriving (Eq, Ord, Enum, Bounded)

counterName :: Counter -> Text
counterName = \case
    PublicQueued -> "public_queued"
    PublicRateLimited -> "public_rate_limited"
    PublicQueueFull -> "public_queue_full"
    PublicExpired -> "public_expired"
    PublicOtherSubscription -> "public_other_subscription"
    PublicTimeouts -> "public_timeouts"
    InvitationUnsent -> "invitation_unsent"
    InvitationUncertain -> "invitation_uncertain"
    InvitationSubmitted -> "invitation_submitted"

countPublic :: WorkerSignals -> Counter -> STM ()
countPublic signals key = modifyTVar' (publicCounts signals) $ Map.insertWith increment key 1
  where
    increment _ n = if n == maxBound then n else n + 1

-- The private health request can complete while a controller operation holds
-- the gateway lock. Never read conversation keys, reservations or chat data.
gatewayHealth :: Gateway -> IO Text
gatewayHealth (Gateway _ _ _ _ _ _ signals) = do
    (depth, counts) <-
        atomically $
            (,) <$> ((\a b c -> a + b + c) <$> lengthTBQueue (publicRequests signals) <*> lengthTBQueue (lightRequests signals) <*> lengthTBQueue (mentionRequests signals)) <*> readTVar (publicCounts signals)
    let fields = [counterName k <> "=" <> T.pack (show $ Map.findWithDefault 0 k counts) | k <- [minBound .. maxBound]]
    pure $ T.intercalate "\n" (("public_queue_depth=" <> T.pack (show depth)) : fields)

-- Kept separate from the stable health response. Never block on a busy
-- database session or expose a queue entry through this endpoint.
gatewayDiagnostics :: Gateway -> IO Text
gatewayDiagnostics gw@(Gateway cfg _ _ _ _ _ signals) = do
    age <- Registry.probeAge (gatewayRegistry gw)
    let session = chatSession signals
        field :: Text -> Int64 -> Text
        field name value = name <> "=" <> T.pack (show value)
        flag name var = field name . fromIntegral . fromEnum <$> readTVar var
    atomically $
        T.intercalate "\n"
            <$> sequence
                [ pure "version=1"
                , field "regular_depth" . fromIntegral <$> lengthTBQueue (publicRequests signals)
                , field "light_depth" . fromIntegral <$> lengthTBQueue (lightRequests signals)
                , pure $ field "member_per_minute" (fromIntegral $ cfgMemberLimit cfg)
                , field "member_denied" <$> readTVar (S.memberDenied session)
                , flag "source_queued" (S.sourceQueued session)
                , flag "source_busy" (S.sourceBusy session)
                , field "source_denied" <$> readTVar (S.sourceDenied session)
                , field "personal_revoked" <$> readTVar (S.personalRevokes session)
                , field "personal_unconfirmed" <$> readTVar (S.personalFailures session)
                , pure $ field "postgres_probe_age_seconds" age
                ]

data DeliveryOutcome = Unsent | Uncertain | Submitted deriving (Eq, Show)

-- Cancellation during submission is ambiguous even if the controller may
-- have committed locally. Neither failure path retries or deletes a link.
trackDelivery :: IO a -> (a -> DeliveryOutcome -> IO ()) -> (a -> IO ()) -> (a -> IO ()) -> IO ()
trackDelivery issue record prepare submit = mask $ \restore -> do
    reservation <- restore issue
    restore (prepare reservation) `onException` record reservation Unsent
    restore (submit reservation) `onException` record reservation Uncertain
    record reservation Submitted

-- These annotations exist only for this process. The official store alone
-- decides which reservations are pending, including after a restart.
noteDelivery :: WorkerSignals -> Int -> Int64 -> DeliveryOutcome -> IO ()
noteDelivery signals capacity ident outcome = atomically $ do
    countPublic signals $ case outcome of
        Unsent -> InvitationUnsent
        Uncertain -> InvitationUncertain
        Submitted -> InvitationSubmitted
    when (outcome /= Submitted) $ modifyTVar' (deliveryNotes signals) $ \notes ->
        let updated = Map.insert ident outcome notes
         in if Map.size updated > capacity then Map.deleteMin updated else updated

-- The caller holds the gateway mutex across group authorization and submission.
sendGroupLinkReply :: Gateway -> Int64 -> IO () -> Text -> IO ()
sendGroupLinkReply gw gid = sendGroupReply gw gid Nothing

sendGroupReply :: Gateway -> Int64 -> Maybe Int64 -> IO () -> Text -> IO ()
sendGroupReply (Gateway _ cc _ uid _ _ _) gid quote authorize body = do
    unless (not (T.null body) && B.length (encodeUtf8 body) <= 4096) $ Security.reject "Invalid group response."
    authorize
    let response = ComposedMessage Nothing quote (MCText body) mempty MPNormal
    sendGuardedGroupCmd cc gid authorize (APISendMessages (SRGroup gid Nothing False) False Nothing False (response :| [])) >>= \case
        Right (CRNewChatItems User{userId = owner} [AChatItem SCTGroup SMDSnd (GroupChat group Nothing) _])
            | owner == uid && groupId' group == gid -> pure ()
        _ -> Security.reject "Group message submission unconfirmed."

-- The light and regular queues can deliver item IDs out of order. Remember
-- seen IDs in a sliding range ending at the highest ID and discard
-- older work, even if unseen. Failed dispatches also consume their ID.
publicInvitations :: Gateway -> (PublicOperation -> Maybe Int64 -> AgentConnId -> UTCTime -> IO () -> IO ()) -> IO ()
publicInvitations (Gateway _ ChatController{chatStore} _ uid _ _ signals) handle = loop 0 Set.empty
  where
    loop high seen = do
        PublicRequest owner ident stamp operation <- atomically $ do
            light <- readTVar (preferLight signals)
            let takeWork isLight = do
                    item <- readTBQueue $ (if isLight then lightRequests else publicRequests) signals
                    writeTVar (preferLight signals) (not isLight)
                    pure item
            -- Prefer the other queue after each success. STM tries the
            -- alternative only when the preferred queue is empty.
            takeWork light `orElse` takeWork (not light) `orElse` readTBQueue (mentionRequests signals)
        if owner /= uid || ident <= 0 || ident <= high - 256 || Set.member ident seen
            then loop high seen
            else do
                let next = max high ident
                    recent = Set.insert ident $ Set.filter (> next - 256) seen
                    validate = do
                        origin <- currentRequestConnection chatStore uid ident operation
                        (boundary, available, changed) <-
                            atomically $
                                (,,)
                                    <$> (connectionBoundary origin <$> readTVar (sessionStart signals) <*> readTVar (connectionStarts signals))
                                    <*> (subscriptionAvailable origin <$> readTVar (subscriptions signals))
                                    <*> readTVar (lastSubscription signals)
                        unless available $ Security.reject "Public request unavailable."
                        now <- getCurrentTime
                        unless (freshPublicTimestamp boundary now stamp) $ do
                            atomically $ do
                                countPublic signals PublicExpired
                                when (expiredByOtherSubscription origin changed boundary now stamp) $
                                    countPublic signals PublicOtherSubscription
                            Security.reject "Public request expired."
                        pure origin
                -- There is no automatic replay after a timeout or ambiguous
                -- acknowledgement. A minted invitation still occupies its slot.
                let run = do
                        origin <- validate
                        -- A command's original connection must still match after
                        -- waiting for the gateway mutex or a send lock.
                        let recheck = validate >>= \current -> unless (current == origin) $ Security.reject "Public connection changed."
                        let quote = case operation of
                                DirectCommand _ input | quoteDirectCommand input -> Just ident
                                GroupCommand _ _ input (GroupInformation _) | not ("@" `T.isPrefixOf` T.stripStart input) -> Just ident
                                _ -> Nothing
                        handle operation quote origin stamp recheck
                result <- timeout 30000000 $ run `catch` \(Security.AdminError _) -> pure ()
                when (result == Nothing) $ atomically $ countPublic signals PublicTimeouts
                recent `seq` loop next recent

gatewayPersonality :: Gateway -> P.Personality
gatewayPersonality (Gateway _ _ _ _ _ _ signals) = personality signals

gatewaySession :: Gateway -> S.Session
gatewaySession (Gateway _ _ _ _ _ _ signals) = chatSession signals

-- Bind privileges to a unique live connection as well as a scoped contact.
directOrigin :: Gateway -> Int64 -> IO AgentConnId
directOrigin (Gateway _ ChatController{chatStore} _ uid _ _ _) cid =
    withTransaction
        chatStore
        ( \db ->
            DB.query db "SELECT c.agent_conn_id FROM contacts ct JOIN connections c ON c.user_id=ct.user_id AND c.contact_id=ct.contact_id JOIN users u ON u.user_id=ct.user_id WHERE u.active_user=1 AND ct.user_id=? AND ct.contact_id=? AND ct.deleted=0 AND ct.is_user=0 AND ct.contact_status='active' AND c.conn_type='contact' AND c.conn_status IN ('ready','snd-ready') LIMIT 2" (uid, cid)
        )
        >>= \case
            [Only origin] -> pure origin
            _ -> Security.reject "A single active direct connection is required."

membershipIdentity :: Gateway -> Int64 -> IO (Int64, Text, Text)
membershipIdentity (Gateway _ ChatController{chatStore} _ uid _ _ _) gid =
    withTransaction chatStore (\db -> DB.query db "SELECT group_member_id, member_role, member_status FROM group_members WHERE user_id=? AND group_id=? AND member_category='user' LIMIT 2" (uid, gid))
        >>= \case
            [row] -> pure row
            _ -> Security.reject "Group membership unavailable."

pendingIdentity :: Gateway -> Int64 -> IO Text
pendingIdentity (Gateway _ ChatController{chatStore} _ uid _ _ _) rid =
    withTransaction chatStore (\db -> DB.query db ("SELECT " <> invitationIdentity <> pendingFrom <> " AND r.contact_request_id=?") (uid, rid))
        >>= \case
            [Only identity] | not (T.null identity) -> pure identity
            _ -> Security.reject "Pending request not found."

-- Check the requester's roles, never the bot's. Like SimpleX's
-- getContactGroupPreferences, use the linked contact ID and both preference
-- encodings. Every shared group must allow disclosure. No controller locks
-- are acquired here because submission also runs this guard under a lock.
requirePrivateLink :: Gateway -> Int64 -> IO ()
requirePrivateLink (Gateway cfg ChatController{chatStore} _ uid _ _ _) cid =
    withTransaction chatStore $ \db -> do
        let cap = cfgMaxGroups cfg
        rows <-
            DB.query
                db
                "SELECT m.member_role, gp.preferences, gp.preferences_json, m.member_restriction, m.member_status, m.show_messages \
                \ FROM group_members m JOIN groups g ON g.group_id=m.group_id AND g.user_id=m.user_id \
                \ JOIN group_profiles gp ON gp.group_profile_id=g.group_profile_id \
                \ WHERE m.user_id=? AND m.contact_id=? AND m.member_category<>'user' \
                \ AND m.member_status NOT IN ('rejected','removed','left','deleted') \
                \ AND EXISTS (SELECT 1 FROM group_members me WHERE me.user_id=g.user_id \
                \ AND me.group_id=g.group_id AND me.member_category='user' \
                \ AND me.member_status IN ('connected','complete','creator')) LIMIT ?"
                (uid, cid, cap + 1) ::
                IO [(GroupMemberRole, Maybe Text, Maybe Text, Maybe Text, Text, Int)]
        let allowed (role, encoded, received, restriction, status, visible) =
                visible == 1
                    && status `elem` ["connected", "complete", "creator"]
                    && maybe True (== "unrestricted") restriction
                    && privateLinkAllowed role (mergeGroupPreferences $ groupPrefsFromRow encoded received)
        unless (length rows <= cap && all allowed rows) $ Security.reject "Address is revoked or unavailable."

-- Both drivers accept the same bounded list of decimal Int64 literals.
-- Never interpolate chat text or an opaque reference into this query.
invitationOrigins :: Gateway -> [Int64] -> IO (Map.Map Int64 AgentConnId)
invitationOrigins _ [] = pure Map.empty
invitationOrigins (Gateway _ ChatController{chatStore} _ uid _ _ _) ids = do
    unless (length ids <= 128 && all (> 0) ids) $ Security.reject "Invalid invitation batch."
    let literals = T.intercalate "," (map (T.pack . show) ids)
        selection = fromString $ " AND connection_id IN (" <> T.unpack literals <> ")"
    withTransaction chatStore $ \db ->
        Map.fromList <$> DB.query db ("SELECT connection_id,agent_conn_id" <> issuedFrom <> selection) (Only uid)

invitationOrigin :: Gateway -> Int64 -> IO (Maybe AgentConnId)
invitationOrigin (Gateway _ ChatController{chatStore} _ uid _ _ _) ident =
    withTransaction chatStore (\db -> DB.query db ("SELECT agent_conn_id" <> issuedFrom <> " AND connection_id=?") (uid, ident))
        >>= \case
            [Only origin] -> pure $ Just origin
            _ -> pure Nothing

replyDirect :: Gateway -> Int64 -> IO () -> Text -> IO ()
replyDirect gw@(Gateway _ _ _ _ mutex _ _) cid validate body = withMVar mutex $ const (replyDirectLocked gw cid validate body)

replyDirectLocked :: Gateway -> Int64 -> IO () -> Text -> IO ()
replyDirectLocked gw cid = replyLocked gw cid Nothing

replyToCommand :: Gateway -> Int64 -> Maybe Int64 -> IO () -> Text -> IO ()
replyToCommand gw@(Gateway _ _ _ _ mutex _ _) cid quote validate body =
    withMVar mutex $ const (replyLocked gw cid quote validate body)

replyLocked :: Gateway -> Int64 -> Maybe Int64 -> IO () -> Text -> IO ()
replyLocked (Gateway _ cc _ uid _ _ _) cid quote validate body = do
    prepareDirectText cc uid cid body
    validate
    submitReply cc uid cid quote validate body

replyAddress :: Gateway -> Int64 -> IO () -> (Text -> Text) -> IO ()
replyAddress gw cid validateRequest render =
    withReplyAddress gw (validateRequest >> requirePrivateLink gw cid) $ \same uri ->
        replyDirectLocked gw cid same (render uri)

-- The group policy callback must be read-only and safe inside the native lock.
replyGroupAddress :: Gateway -> Int64 -> (Config -> ChatController -> IO ()) -> (Text -> Text) -> IO ()
replyGroupAddress gw@(Gateway cfg cc _ _ _ _ _) gid authorize render =
    withReplyAddress gw (authorize cfg cc) $ \same uri ->
        sendGroupLinkReply gw gid same (render uri)

withReplyAddress :: Gateway -> IO () -> (IO () -> Text -> IO ()) -> IO ()
withReplyAddress gw@(Gateway cfg cc _ uid mutex _ _) validate submit = withMVar mutex $ \enabled -> do
    unless enabled $ Security.reject "Address is revoked or unavailable."
    validate
    address <- currentAddress cc uid >>= maybe (Security.reject "Address is revoked or unavailable.") pure
    uri <- exportAddress (gatewayRegistry gw) cfg address
    let sameAddress = do
            current <- currentAddress cc uid >>= maybe (Security.reject "Address is revoked or unavailable.") pure
            active <- exportAddress (gatewayRegistry gw) cfg current
            unless (active == uri) $ Security.reject "Address changed."
            validate
    submit sameAddress uri

replyInvitation :: Gateway -> Int64 -> AgentConnId -> IO () -> (Text -> Text) -> Text -> IO ()
replyInvitation gw@(Gateway cfg cc _ uid mutex _ signals) cid origin validateRequest render unavailable = withMVar mutex $ \enabled -> do
    let validate = validateRequest >> requirePrivateLink gw cid
    unless enabled $ Security.reject "Address is revoked or unavailable."
    validate
    void $ activeContact cc uid cid
    ref <- S.reference
    let issue = (Just <$> issueInvitation gw) `catch` \(Security.AdminError _) -> pure Nothing
        body = maybe unavailable (render . snd)
        record issued outcome = forM_ issued $ \(reservation, _) ->
            noteDelivery signals (cfgMaxPendingRequests cfg) reservation outcome
        -- Bind the requester's connection and the pending invitation's
        -- connection separately. A reused local ID alone must not grant
        -- control over a replacement invitation.
        prepare issued = do
            forM_ issued $ \(reservation, _) -> do
                pending <- invitationOrigin gw reservation >>= maybe (Security.reject "Outstanding invitation not found.") pure
                atomically $ modifyTVar' (S.owned $ chatSession signals) $ S.boundedInsert (cfgMaxPendingRequests cfg) reservation (S.Direct cid origin, ref, pending)
            prepareDirectText cc uid cid (body issued)
            validate
    let submit issued = do
            let verifyReservation = do
                    forM_ issued $ \(n, _) -> do
                        pending <- invitationOrigin gw n
                        entry <- Map.lookup n <$> readTVarIO (S.owned $ chatSession signals)
                        unless (pending /= Nothing && entry == fmap (\agent -> (S.Direct cid origin, ref, agent)) pending) $ Security.reject "Outstanding invitation not found."
                    validate
            submitChecked cc uid cid verifyReservation (body issued)
    trackDelivery issue record prepare submit

-- An edit, moderation or removal may arrive while a request waits behind
-- another operation. The original message tag also excludes synthesized
-- chat items created by an update to a missing message.
currentRequestConnection :: DBStore -> UserId -> Int64 -> PublicOperation -> IO AgentConnId
currentRequestConnection store uid ident operation = do
    let original =
            "SELECT delivered.agent_conn_id FROM chat_items i JOIN messages m ON m.message_id=i.created_by_msg_id \
            \ JOIN msg_deliveries md ON md.message_id=m.message_id JOIN connections delivered ON delivered.connection_id=md.connection_id AND delivered.user_id=i.user_id \
            \ WHERE i.user_id=? AND EXISTS (SELECT 1 FROM users u WHERE u.user_id=i.user_id AND u.active_user=1) AND i.chat_item_id=? AND i.item_sent=0 AND m.msg_sent=0 \
            \ AND m.chat_msg_event='x.msg.new' AND i.msg_content_tag='text' AND i.item_deleted=0 \
            \ AND COALESCE(i.item_edited,0)=0 AND i.item_live IS NULL AND i.fwd_from_tag IS NULL \
            \ AND i.quoted_content IS NULL AND i.forwarded_by_group_member_id IS NULL \
            \ AND i.show_group_as_sender=0 AND i.group_scope_tag IS NULL AND i.group_scope_group_member_id IS NULL"
    rows <- withTransaction store $ \db -> case operation of
        DirectCommand cid body ->
            DB.query
                db
                ( original
                    <> " AND i.contact_id=? AND i.group_id IS NULL AND i.item_text=? \
                       \ AND EXISTS (SELECT 1 FROM contacts ct JOIN connections c ON c.user_id=ct.user_id AND c.contact_id=ct.contact_id \
                       \ WHERE ct.user_id=i.user_id AND ct.contact_id=i.contact_id AND ct.deleted=0 AND ct.is_user=0 AND ct.contact_status='active' \
                       \ AND c.conn_type='contact' AND c.connection_id=m.connection_id AND c.connection_id=delivered.connection_id AND c.conn_status IN ('ready','snd-ready')) LIMIT 2"
                )
                (uid, ident, cid, body)
        GroupCommand gid mid body _ ->
            DB.query
                db
                ( original
                    <> " AND i.group_id=? AND i.group_member_id=? AND i.contact_id IS NULL AND delivered.group_member_id=i.group_member_id \
                       \ AND m.group_id=i.group_id AND m.author_group_member_id=i.group_member_id AND delivered.conn_type='member' \
                       \ AND delivered.conn_status IN ('ready','snd-ready') AND m.forwarded_by_group_member_id IS NULL \
                       \ AND (?=0 OR EXISTS (SELECT 1 FROM chat_item_mentions mt JOIN group_members me \
                       \ ON me.group_id=mt.group_id AND me.member_id=mt.member_id AND me.user_id=i.user_id \
                       \ WHERE mt.chat_item_id=i.chat_item_id AND mt.group_id=i.group_id AND me.member_category='user')) \
                       \ AND i.item_text=? AND EXISTS (SELECT 1 FROM group_members gm \
                       \ WHERE gm.user_id=i.user_id AND gm.group_id=i.group_id AND gm.group_member_id=i.group_member_id \
                       \ AND gm.member_category<>'user' AND gm.show_messages=1 AND gm.member_role IN ('member','moderator','admin','owner') \
                       \ AND gm.member_status IN ('connected','complete','creator') \
                       \ AND (gm.member_restriction IS NULL OR gm.member_restriction='unrestricted')) LIMIT 2"
                )
                (uid, ident, gid, mid, fromEnum ("@" `T.isPrefixOf` T.stripStart body), body)
    case rows of
        [Only origin] -> pure origin
        _ -> Security.reject "Public request unavailable."

drainEvents :: ChatController -> TMVar () -> IO ()
drainEvents cc wake = do
    signals <- newWorkerSignals
    drainWorkerEvents 30 3 cc (signals{contactWake = wake})

-- Consume every upstream event. Workers reread current state under the gateway
-- lock, so a delayed notification cannot authorize a join or a role change.
drainWorkerEvents :: Int -> Int -> ChatController -> WorkerSignals -> IO ()
drainWorkerEvents = drainWorkerEventsWith Nothing 2

drainWorkerEventsWith :: Maybe UserId -> Int -> Int -> Int -> ChatController -> WorkerSignals -> IO ()
drainWorkerEventsWith = drainConfiguredEvents Nothing

drainConfiguredEvents :: Maybe Config -> Maybe UserId -> Int -> Int -> Int -> ChatController -> WorkerSignals -> IO ()
drainConfiguredEvents policy selected perMember limit perSource ChatController{outputQ} signals = forever $ do
    (_, event) <- atomically $ readTBQueue outputQ
    let notify field = atomically $ void $ tryPutTMVar (field signals) ()
    let notice owner kind = when (Just owner == selected) $ atomically $ modifyTVar' (S.notices $ chatSession signals) (Set.insert kind)
    case event of
        Right (CEvtNewChatItems User{userId = owner} items) -> forM_ (take 32 items) $ \item ->
            case publicRequest owner item of
                Nothing -> pure ()
                Just request@(PublicRequest _ _ stamp operation) -> when (maybe True (== owner) selected) $ do
                    let (source, enabled, myth, light) = case operation of
                            DirectCommand cid input ->
                                let command = directCommand input
                                 in ( Left cid
                                    , True
                                    , if command == "!ianus" then Just (P.DirectMention cid) else Nothing
                                    , command `elem` ["!help", "!ping", "!about", "!status", "!license", "!privacy", "!version", "!permissions"]
                                    )
                            GroupCommand gid mid _ action ->
                                ( Right gid
                                , maybe True (\cfg -> groupCommandEnabled cfg gid (groupPolicy action) && (action /= GroupSourceRequest || cfgSourceEnabled cfg)) policy
                                , if action == GroupAphorism then Just (P.GroupMention gid mid) else Nothing
                                , case action of GroupInformation{} -> True; _ -> False
                                )
                    when enabled $ do
                        ticks <- getMonotonicTimeNSec
                        now <- getCurrentTime
                        let ordinary = do
                                (permitted, chargeMember) <- case operation of
                                    DirectCommand{} -> pure (True, pure ())
                                    GroupCommand gid mid _ _ -> do
                                        window <- readTVar (memberWindow signals)
                                        let (updated, ok) = admitSource limit perMember ticks (gid, mid) window
                                        pure (ok, writeTVar (memberWindow signals) $! updated)
                                windows <- readTVar (classWindows signals)
                                let queue = if light then lightRequests else publicRequests
                                    charge kind = admitSource limit (classLimit kind) ticks source (Map.findWithDefault emptyWindow kind windows)
                                    costs = [(kind, charge kind) | kind <- workClasses operation]
                                    accepted = permitted && all (snd . snd) costs
                                result <- if accepted then tryEnqueuePublic limit perSource ticks source (publicWindow signals) (queue signals) request else pure RateLimited
                                unless permitted $ S.incrementCount $ S.memberDenied $ chatSession signals
                                when (result /= RateLimited) $ do
                                    chargeMember
                                    let updates = Map.fromList [(kind, window) | (kind, (window, _)) <- costs]
                                    writeTVar (classWindows signals) $! Map.union updates windows
                                pure result
                            enqueue = case myth of
                                Nothing -> ordinary
                                Just actor -> do
                                    allowed <- case policy of
                                        Nothing -> pure False
                                        Just cfg -> P.admitMention (personality signals) (cfgPersonality cfg) ticks actor
                                    full <- isFullTBQueue (mentionRequests signals)
                                    if not allowed
                                        then pure RateLimited
                                        else
                                            if full
                                                then pure QueueFull
                                                else writeTBQueue (mentionRequests signals) request >> pure Queued
                        atomically $ do
                            boundary <- readTVar (sessionStart signals)
                            readTVar (subscriptions signals) >>= \case
                                SubscriptionOverflow -> pure ()
                                PendingSubscriptions _
                                    | freshPublicTimestamp boundary now stamp -> do
                                        result <- enqueue
                                        countPublic signals $ case result of
                                            Queued -> PublicQueued
                                            RateLimited -> PublicRateLimited
                                            QueueFull -> PublicQueueFull
                                    | otherwise -> countPublic signals PublicExpired
        Right (CEvtSubscriptionStatus relay status conns) -> do
            now <- getCurrentTime
            atomically $ do
                boundary <- readTVar (sessionStart signals)
                updated <- updateSubscriptions relay status conns <$> readTVar (subscriptions signals)
                writeTVar (subscriptions signals) $! updated
                -- Only the delivering connection can invalidate an otherwise
                -- fresh request. On overflow move the global barrier forward
                -- before dropping any per-connection timestamp.
                case updated of
                    SubscriptionOverflow -> writeTVar (lastSubscription signals) Nothing
                    PendingSubscriptions _ -> do
                        previous <- readTVar (connectionStarts signals)
                        let changed = Map.fromList [(conn, now) | conn <- conns]
                            next = Map.unionWith max changed previous
                        writeTVar (lastSubscription signals) (Just $ Map.keysSet changed)
                        if Map.size next <= 16384
                            then writeTVar (connectionStarts signals) $! next
                            else do
                                writeTVar (sessionStart signals) $! Map.foldl' max boundary next
                                writeTVar (connectionStarts signals) Map.empty
        Right (CEvtReceivedContactRequest User{userId = owner} _ _) -> notify contactWake >> notice owner ContactsRead
        Right (CEvtReceivedGroupInvitation User{userId = owner} _ _ _ _) -> notify invitationWake >> notice owner GroupsRead
        Right (CEvtReceivedGroupInvitationViaGroup User{userId = owner} _ _ _ _ _) -> notify invitationWake >> notice owner GroupsRead
        Right CEvtUserJoinedGroup{} -> notify groupLinkWake
        Right CEvtMemberRole{groupInfo, member}
            | groupMemberId' member == groupMemberId' (membership groupInfo) -> notify groupLinkWake
        _ -> pure ()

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
acceptPending gw ident = decidePendingChecked True gw ident (pure ())

rejectPending :: Gateway -> Int64 -> IO ()
rejectPending gw ident = decidePendingChecked False gw ident (pure ())

decidePendingChecked :: Bool -> Gateway -> Int64 -> IO () -> IO ()
decidePendingChecked approve (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _, _) _) ident validate =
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
        validate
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

-- Probe for the last occupied slot across contacts and unconsumed
-- outbound reservations. UNION ALL preserves one row per slot even though
-- both projections return the same constant.
atContactLimit :: Config -> UserId -> DB.Connection -> IO Bool
atContactLimit cfg uid db = do
    rows <-
        DB.query
            db
            ("SELECT 1" <> activeFrom <> " UNION ALL SELECT 1" <> issuedFrom <> " LIMIT 1 OFFSET ?")
            (uid, uid, cfgMaxContacts cfg - 1) ::
            IO [Only Int]
    pure $ not (null rows)

-- Failure propagates through the linked admission worker. Reopening the
-- stores under supervision rechecks pending state before any new attempt.
admissionAttempt :: Int -> IO a -> IO a
admissionAttempt micros action =
    timeout micros action >>= maybe (fail "Automatic contact admission timed out.") pure

admissions :: TVar Bool -> Gateway -> IO ()
admissions stop (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _, _) WorkerSignals{contactWake = wake}) = do
    cleanup <- newLimiter (cfgRequestsPerMinute cfg)
    loop cleanup 0 0
  where
    loop cleanup previous overPrevious = do
        ensureRunning
        void $ timeout 30000000 (atomically $ takeTMVar wake `orElse` (readTVar stop >>= check))
        ensureRunning
        -- Freeze this sweep at the newest pending ID. Track the oldest
        -- cfgMaxPendingRequests rows and overflow with separate cursors.
        -- Recheck overflow before rejection as the eligible prefix can shrink.
        (upper, cutoff) <- withTransaction chatStore $ \db -> do
            newest <- DB.query db ("SELECT r.contact_request_id" <> pendingFrom <> " ORDER BY r.contact_request_id DESC LIMIT 1") (Only uid)
            boundary <- DB.query db ("SELECT r.contact_request_id" <> pendingFrom <> " ORDER BY r.contact_request_id LIMIT 1 OFFSET ?") (uid, cfgMaxPendingRequests cfg - 1)
            let upper = oneId 0 newest
            pure (upper, oneId upper boundary)
        if upper == 0
            then threadDelay 1000000 >> loop cleanup 0 0
            else do
                -- Recheck capacity under the gate for each eligible row. A concurrent
                -- administrative removal can free a slot after this initial census.
                next <-
                    if cfgAutoAccept cfg
                        then cycleRange 0 previous cutoff (accept cleanup)
                        else do
                            full <- withTransaction chatStore (atContactLimit cfg uid)
                            if full then cycleRange 0 previous cutoff (rejectIfFull cleanup) else pure 0
                overNext <- cycleRange cutoff overPrevious upper (rejectOverflow cleanup)
                -- Coalesce floods and bound continuously failing cleanup attempts.
                delay <- registerDelay 1000000
                atomically $ (readTVar delay >>= check) `orElse` (readTVar stop >>= check)
                loop cleanup next overNext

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
                            else admissionAttempt 110000000 $ do
                                ensureRunning
                                exists <- withTransaction chatStore $ \db ->
                                    DB.query db ("SELECT 1" <> pendingFrom <> " AND r.contact_request_id=?") (uid, request) :: IO [Only Int]
                                if null exists then pure True else step request
                    if more then page request rest else pure (Just lastId)
            page cursor ids

    reject cleanup request = do
        permit <- admit cleanup
        when permit $ void (sendChatCmd cc (APIRejectContact request False))
        pure permit

    -- Requests can move into the eligible prefix while a page is processed.
    rejectOverflow cleanup request = do
        overflow <- withTransaction chatStore $ \db ->
            DB.query
                db
                ("SELECT 1" <> pendingFrom <> " AND r.contact_request_id<? LIMIT 1 OFFSET ?")
                (uid, request, cfgMaxPendingRequests cfg - 1) ::
                IO [Only Int]
        if null overflow then pure True else reject cleanup request

    rejectIfFull cleanup request = do
        full <- withTransaction chatStore (atContactLimit cfg uid)
        if full then reject cleanup request else pure False

    accept cleanup request = do
        -- Charge an attempt even if its acknowledgement fails. Reconciliation
        -- retries only if the official store still identifies a pending request.
        full <- withTransaction chatStore (atContactLimit cfg uid)
        if full
            then reject cleanup request
            else do
                allowed <- admit limiter
                if allowed
                    then void (sendChatCmd cc (APIAcceptContact False request)) >> pure True
                    else pure False
