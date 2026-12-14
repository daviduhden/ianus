{-# LANGUAGE BangPatterns #-}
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
    gatewayWithSignals,
    gatewayStatus,
    gatewayPrefix,
    gatewayRegistry,
    publicInvitations,
    matchesPublicCommand,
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
import qualified Data.ByteString as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty ((:|)))
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Time.Clock (UTCTime, diffUTCTime, getCurrentTime)
import Database.SQLite.Simple (Only (..), Query)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.LinkRegistry (LinkKind (ContactLink, GeneratedLink), LinkRegistry, recordLink, recordNewLink, requireRegistryWritable)
import Ianus.RateLimit (Limiter, SourceWindow, admit, emptyWindow, enqueuePublic, newLimiter)
import qualified Ianus.Security as Security
import Ianus.Simplex.Command (sendChatCmd, sendGuardedGroupCmd)
import Ianus.Storage (databasePrefix)
import Simplex.Chat.Controller (ChatCommand (APIAcceptContact, APIAddContact, APICreateMyAddress, APIDeleteChat, APIDeleteMyAddress, APIGetChat, APIRejectContact, APISendMessages, APISetAddressSettings, APIShowMyAddress), ChatController (ChatController, chatStore, outputQ), ChatDeleteMode (CDMFull), ChatError (ChatErrorStore), ChatEvent (CEvtMemberRole, CEvtNewChatItems, CEvtReceivedContactRequest, CEvtReceivedGroupInvitation, CEvtReceivedGroupInvitationViaGroup, CEvtSubscriptionStatus, CEvtUserJoinedGroup, groupInfo, member), ChatPagination (CPLast), ChatResponse (CRAcceptingContactRequest, CRApiChat, CRContactConnectionDeleted, CRContactDeleted, CRContactRequestRejected, CRInvitation, CRNewChatItems, CRUserContactLink, CRUserContactLinkCreated, CRUserContactLinkDeleted, CRUserContactLinkUpdated), ComposedMessage (ComposedMessage), SendRef (SRDirect, SRGroup))
import Simplex.Chat.Messages (AChat (AChat), AChatItem (AChatItem), CChatItem (CChatItem), CIDirection (CIDirectRcv, CIGroupRcv), CIMeta (CIMeta, forwardedByMember, itemDeleted, itemEdited, itemForwarded, itemId, itemLive, itemTs, showGroupAsSender), Chat (Chat, chatInfo, chatItems), ChatInfo (DirectChat, GroupChat), ChatItem (ChatItem, chatDir, content, file, meta, quotedItem), ChatRef (ChatRef), ChatType (CTContactConnection, CTDirect, CTGroup), SChatType (SCTDirect, SCTGroup))
import Simplex.Chat.Messages.CIContent (CIContent (CIRcvMsgContent), SMsgDirection (SMDRcv, SMDSnd))
import Simplex.Chat.Protocol (MsgContent (MCText), MsgContentTag (MCText_))
import Simplex.Chat.Store (AddressSettings (AddressSettings, chatLayout), StoreError (SEUserContactLinkNotFound), UserContactLink (UserContactLink, addressSettings, connLinkContact), withTransaction)
import Simplex.Chat.Types (AgentConnId, ConnReqInvitation, GroupInfo (membership), GroupMember (GroupMember, blockedByAdmin, groupId), IsContact (contactId'), PendingContactConnection (PendingContactConnection, pccConnId), User (User, userId), groupId', groupMemberId', memberActive, memberPending)
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (crSmpQueues), ConnectionRequestUri (CRContactUri, CRInvitationUri), CreatedConnLink (CCLink), SMPQueue (qServer), SubscriptionStatus (SSActive), UserId, simplexConnReqUri)
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Encoding.String (strEncode)
import Simplex.Messaging.Protocol (SMPServer)
import System.Timeout (timeout)

-- The lock serializes address replacement, admission and deletion.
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

-- Only a fully reconciled active address admits requests. Keep the gate
-- closed if a filesystem or upstream operation fails, including cancellation.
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
regenerateAddress gw@(Gateway cfg cc _ uid mutex _ _) =
    withAddressChange mutex True $ ensureAddress (gatewayRegistry gw) cfg cc uid

rotateAddress :: Gateway -> IO () -> IO () -> IO Text
rotateAddress = rotateAddressWithRecovery id

-- A read-only preflight refusal preserves a working contact address. The
-- daemon's restart-on-ambiguity handler applies once rotation actually starts.
rotateAddressWithRecovery :: (IO Text -> IO Text) -> Gateway -> IO () -> IO () -> IO Text
rotateAddressWithRecovery recover gw@(Gateway cfg cc _ uid mutex _ _) recordIntent clearIntent =
    checkedAddressChange mutex True (requireRegistryWritable $ gatewayRegistry gw)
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

-- APIAddContact creates a direct connection before a contact exists. Count
-- its outstanding slot across restarts and release it when the same
-- connection is attached to a contact or deleted by the controller.
issuedFrom :: Query
issuedFrom =
    " FROM connections WHERE user_id=? AND conn_type='contact' AND contact_id IS NULL \
    \ AND conn_level=0 AND via_contact IS NULL AND contact_conn_initiated=1 AND conn_req_inv IS NOT NULL"

createInvitation :: Gateway -> IO Text
createInvitation gw@(Gateway _ _ _ _ mutex _ _) = withMVar mutex $ const (issueInvitation gw)

-- The caller holds the admission mutex until the reservation is recorded.
issueInvitation :: Gateway -> IO Text
issueInvitation (Gateway cfg cc@ChatController{chatStore} _ uid _ (limiter, _, registry) _) = do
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
                            pure link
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
    sendChatCmd cc (APIDeleteChat (ChatRef CTContactConnection ident Nothing) (CDMFull False) Nothing) >>= \case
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
    sendChatCmd cc (APIDeleteChat (ChatRef CTDirect ident Nothing) (CDMFull False) Nothing) >>= \case
        Right (CRContactDeleted User{userId = owner} ct) | owner == uid && contactId' ct == ident -> pure ()
        _ -> Security.reject "Could not remove the direct contact."

-- No forwarding, group, attachment, quote or mentions are representable here.
sendDirectText :: Gateway -> Int64 -> Text -> IO ()
sendDirectText (Gateway _ cc _ uid mutex _ _) ident body = withMVar mutex $ const (sendDirectTextLocked cc uid ident body)

sendDirectTextLocked :: ChatController -> UserId -> Int64 -> Text -> IO ()
sendDirectTextLocked cc uid ident body = do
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

-- Only numeric identities and the operation cross the event/worker boundary.
-- A group command has no caller-supplied target and cannot reach a direct chat.
data PublicOperation = DirectInvitation !Int64 | CurrentGroupLink !Int64 !Int64
data PublicRequest = PublicRequest !UserId !Int64 !UTCTime !PublicOperation

-- Separate one-slot signals ensure workers cannot consume each other's wakeup.
data WorkerSignals = WorkerSignals
    { contactWake :: TMVar ()
    , invitationWake :: TMVar ()
    , groupLinkWake :: TMVar ()
    , sessionStart :: TVar UTCTime
    , subscriptions :: TVar (SubscriptionGate AgentConnId SMPServer)
    , publicWindow :: TVar (SourceWindow (Either Int64 Int64))
    , publicRequests :: TBQueue PublicRequest
    }

newWorkerSignals :: IO WorkerSignals
newWorkerSignals = do
    start <- getCurrentTime
    atomically $ WorkerSignals <$> newEmptyTMVar <*> newEmptyTMVar <*> newEmptyTMVar <*> newTVar start <*> newTVar emptySubscriptionGate <*> newTVar emptyWindow <*> newTBQueue 32

-- MQ may deliver the first queued message in the SUB response before UP.
-- A different connection (or another server on the same connection) coming
-- UP cannot authorize that queued message. Overflow suspends public commands
-- until restart rather than evicting an unresolved DOWN entry.
data SubscriptionGate c s = SubscriptionOverflow | PendingSubscriptions !(Map.Map c (Set.Set s))

emptySubscriptionGate :: SubscriptionGate c s
emptySubscriptionGate = PendingSubscriptions Map.empty

subscriptionAvailable :: (Ord c) => c -> SubscriptionGate c s -> Bool
subscriptionAvailable _ SubscriptionOverflow = False
subscriptionAvailable conn (PendingSubscriptions pending) = Map.notMember conn pending

updateSubscriptions :: (Ord c, Ord s) => s -> SubscriptionStatus -> [c] -> SubscriptionGate c s -> SubscriptionGate c s
updateSubscriptions _ _ _ SubscriptionOverflow = SubscriptionOverflow
updateSubscriptions relay status conns (PendingSubscriptions pending) = walk (0 :: Int) pending conns
  where
    walk _ state [] = PendingSubscriptions state
    walk n !state (conn : rest)
        | n >= 16384 = SubscriptionOverflow
        | status == SSActive =
            let remove servers =
                    let remaining = Set.delete relay servers
                     in if Set.null remaining then Nothing else Just remaining
             in walk (n + 1) (Map.update remove conn state) rest
        | otherwise =
            let servers = Set.insert relay $ Map.findWithDefault Set.empty conn state
                next = Map.insert conn servers state
             in if Set.size servers > 8 || Map.size next > 16384
                    then SubscriptionOverflow
                    else walk (n + 1) next rest

matchesPublicCommand :: ChatType -> Text -> Bool
matchesPublicCommand CTDirect body = body == "!invite"
matchesPublicCommand CTGroup body = body == "/link" || body == "!link"
matchesPublicCommand _ _ = False

-- The received item timestamp comes from the broker. Clock skew and delayed
-- delivery can suppress a legitimate request; clients can send a fresh one.
freshPublicTimestamp :: UTCTime -> UTCTime -> UTCTime -> Bool
freshPublicTimestamp boundary now stamp =
    stamp >= boundary && stamp <= now && diffUTCTime now stamp < 60

-- Only commands delivered as new, ordinary inbound text qualify. Scoped group
-- conversations cannot trigger a reply into the group's wider conversation.
publicRequest :: UserId -> AChatItem -> Maybe PublicRequest
publicRequest uid (AChatItem chatType SMDRcv chat ChatItem{chatDir, meta = CIMeta{itemId, itemTs, itemDeleted = Nothing, itemForwarded = Nothing, itemEdited = False, itemLive = Nothing, forwardedByMember = Nothing, showGroupAsSender = False}, content = CIRcvMsgContent (MCText body), file = Nothing, quotedItem = Nothing}) =
    case (chatType, chat, chatDir) of
        (SCTDirect, DirectChat ct, CIDirectRcv)
            | matchesPublicCommand CTDirect body -> Just $ PublicRequest uid itemId itemTs $ DirectInvitation (contactId' ct)
        (SCTGroup, GroupChat group Nothing, CIGroupRcv sender@GroupMember{groupId = senderGroup, blockedByAdmin = False})
            | matchesPublicCommand CTGroup body && groupMemberId' sender /= groupMemberId' (membership group) && senderGroup == groupId' group && memberActive sender && not (memberPending sender) ->
                Just $ PublicRequest uid itemId itemTs $ CurrentGroupLink senderGroup (groupMemberId' sender)
        _ -> Nothing
publicRequest _ _ = Nothing

-- The caller holds the gateway mutex across group authorization and submission.
sendGroupLinkReply :: Gateway -> Int64 -> IO () -> Text -> IO ()
sendGroupLinkReply (Gateway _ cc _ uid _ _ _) gid authorize uri = do
    let response = ComposedMessage Nothing Nothing (MCText uri) mempty
    sendGuardedGroupCmd cc gid authorize (APISendMessages (SRGroup gid Nothing False) False Nothing False (response :| [])) >>= \case
        Right (CRNewChatItems User{userId = owner} [AChatItem SCTGroup SMDSnd (GroupChat group Nothing) _])
            | owner == uid && groupId' group == gid -> pure ()
        _ -> Security.reject "Group message submission unconfirmed."

-- A single worker handles a bounded number of commands per minute. Track a
-- small window of official item IDs so repeated and stale events cannot issue
-- extra invitations. Incoming chat history is never scanned on startup.
publicInvitations :: Gateway -> (Int64 -> IO () -> IO ()) -> IO ()
publicInvitations gw@(Gateway cfg cc _ uid mutex _ signals) publishGroup = loop 0 Set.empty
  where
    loop high seen = do
        PublicRequest owner ident stamp operation <- atomically $ readTBQueue (publicRequests signals)
        if owner /= uid || ident <= 0 || ident <= high - 256 || Set.member ident seen
            then loop high seen
            else do
                let next = max high ident
                    recent = Set.insert ident $ Set.filter (> next - 256) seen
                    validate = do
                        origin <- currentRequestConnection cc uid ident operation
                        (boundary, available) <- atomically $ (,) <$> readTVar (sessionStart signals) <*> (subscriptionAvailable origin <$> readTVar (subscriptions signals))
                        unless available $ Security.reject "Public request unavailable."
                        now <- getCurrentTime
                        unless (freshPublicTimestamp boundary now stamp) $ Security.reject "Public request expired."
                -- There is no automatic replay after a timeout or ambiguous
                -- acknowledgement. A minted invitation still occupies its slot.
                void $ timeout 30000000 $ dispatch operation validate `catch` \(Security.AdminError _) -> pure ()
                recent `seq` loop next recent
    dispatch (CurrentGroupLink gid _) validate = when (cfgGroupEnabled cfg) $ publishGroup gid validate
    dispatch (DirectInvitation cid) validate = withMVar mutex $ \enabled -> when enabled $ do
        validate
        void $ activeContact cc uid cid
        body <- issueInvitation gw `catch` \(Security.AdminError _) -> pure "Invitation unavailable."
        validate
        sendDirectTextLocked cc uid cid body

-- An edit, moderation or removal may arrive while a request waits behind
-- another operation. The original message tag also excludes synthesized
-- chat items created by an update to a missing message.
currentRequestConnection :: ChatController -> UserId -> Int64 -> PublicOperation -> IO AgentConnId
currentRequestConnection ChatController{chatStore} uid ident operation = do
    let original =
            "SELECT delivered.agent_conn_id FROM chat_items i JOIN messages m ON m.message_id=i.created_by_msg_id \
            \ JOIN msg_deliveries md ON md.message_id=m.message_id JOIN connections delivered ON delivered.connection_id=md.connection_id AND delivered.user_id=i.user_id \
            \ WHERE i.user_id=? AND i.chat_item_id=? AND i.item_sent=0 AND m.msg_sent=0 \
            \ AND m.chat_msg_event='x.msg.new' AND i.msg_content_tag='text' AND i.item_deleted=0 \
            \ AND COALESCE(i.item_edited,0)=0 AND i.item_live IS NULL AND i.fwd_from_tag IS NULL \
            \ AND i.quoted_content IS NULL AND i.forwarded_by_group_member_id IS NULL \
            \ AND i.show_group_as_sender=0 AND i.group_scope_tag IS NULL AND i.group_scope_group_member_id IS NULL"
    rows <- withTransaction chatStore $ \db -> case operation of
        DirectInvitation cid ->
            DB.query
                db
                ( original
                    <> " AND i.contact_id=? AND i.group_id IS NULL AND i.item_text='!invite' \
                       \ AND EXISTS (SELECT 1 FROM contacts ct JOIN connections c ON c.user_id=ct.user_id AND c.contact_id=ct.contact_id \
                       \ WHERE ct.user_id=i.user_id AND ct.contact_id=i.contact_id AND ct.deleted=0 AND ct.is_user=0 AND ct.contact_status='active' \
                       \ AND c.conn_type='contact' AND c.connection_id=m.connection_id AND c.connection_id=delivered.connection_id AND c.conn_status IN ('ready','snd-ready')) LIMIT 2"
                )
                (uid, ident, cid)
        CurrentGroupLink gid mid ->
            DB.query
                db
                ( original
                    <> " AND i.group_id=? AND i.group_member_id=? AND i.contact_id IS NULL AND delivered.group_member_id=i.group_member_id \
                       \ AND i.item_text IN ('/link','!link') AND EXISTS (SELECT 1 FROM group_members gm \
                       \ WHERE gm.user_id=i.user_id AND gm.group_id=i.group_id AND gm.group_member_id=i.group_member_id \
                       \ AND gm.member_category<>'user' AND gm.member_status IN ('connected','complete','creator') \
                       \ AND (gm.member_restriction IS NULL OR gm.member_restriction='unrestricted')) LIMIT 2"
                )
                (uid, ident, gid, mid)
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
drainWorkerEvents limit perSource ChatController{outputQ} signals = forever $ do
    (_, event) <- atomically $ readTBQueue outputQ
    let notify field = atomically $ void $ tryPutTMVar (field signals) ()
    case event of
        Right (CEvtNewChatItems User{userId = owner} items) -> forM_ (take 32 items) $ \item ->
            case publicRequest owner item of
                Nothing -> pure ()
                Just request@(PublicRequest _ _ stamp operation) -> do
                    let source = case operation of
                            DirectInvitation cid -> Left cid
                            CurrentGroupLink gid _ -> Right gid
                    ticks <- getMonotonicTimeNSec
                    now <- getCurrentTime
                    atomically $
                        readTVar (subscriptions signals) >>= \case
                            SubscriptionOverflow -> pure ()
                            PendingSubscriptions _ -> do
                                boundary <- readTVar (sessionStart signals)
                                when (freshPublicTimestamp boundary now stamp) $
                                    enqueuePublic limit perSource ticks source (publicWindow signals) (publicRequests signals) request
        Right (CEvtSubscriptionStatus relay status conns) -> do
            now <- getCurrentTime
            atomically $ do
                modifyTVar' (sessionStart signals) (max now)
                modifyTVar' (subscriptions signals) (updateSubscriptions relay status conns)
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
decidePending approve (Gateway cfg cc@ChatController{chatStore} _ uid mutex (limiter, _, _) _) ident =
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
