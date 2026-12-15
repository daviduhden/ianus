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
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Group (
    withGroupLinks,
    withGroupLinksOn,
    groupInvitationLink,
    groupInvitationLinkFor,
    publishGroupLinkFor,
    publishRenderedLink,
    replyOperatorLink,
    checkSourceGroup,
    revokeGroupChecked,
    reconcileChecked,
    revokeGroupLink,
    listInvitationGroups,
    groupStatus,
    pendingGroups,
    acceptGroup,
    rejectGroup,
    leaveGroup,
    reconcileGroup,
    joinInvitedGroups,
    validGroupURI,
    managedGroup,
    recordRestoredLinks,
) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM (TMVar, atomically, newEmptyTMVarIO, readTVarIO, takeTMVar)
import Control.Exception (catch)
import Control.Monad (unless, void)
import qualified Data.ByteString as B
import Data.Int (Int64)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8')
import Ianus.Config
import Ianus.Contact (Gateway, gatewayGroupLimiter, gatewayPrefix, gatewayRegistry, replyDirectLocked, sendGroupLinkReply, withGatewayController)
import Ianus.Database (Only (..), Query, invitationBytes)
import Ianus.GroupQueues (QueuePolicy (..), knownGroupQueues, knownLinkQueues)
import Ianus.LinkRegistry (LinkKind (GeneratedLink), LinkRegistry, recordLink, requireRegistryWritable)
import Ianus.Public.QR (chatQR)
import Ianus.RateLimit (admit)
import Ianus.Security (AdminError (..), reject)
import Ianus.Simplex.Command (sendChatCmd, sendGuardedGroupCmd)
import Ianus.Storage (groupLinkAttempted, recordGroupLinkAttempt)
import Simplex.Chat.Controller (ChatCommand (APICreateGroupLink, APIDeleteChat, APIDeleteGroupLink, APIGetGroupLink, APIGroupInfo, APIJoinGroup, APILeaveGroup), ChatController (chatStore, currentUser), ChatDeleteMode (CDMFull), ChatError (ChatErrorStore), ChatResponse (CRGroupDeletedUser, CRGroupInfo, CRGroupLink, CRGroupLinkCreated, CRGroupLinkDeleted, CRLeftMemberUser, CRUserAcceptedGroupSent))
import Simplex.Chat.Messages (ChatRef (ChatRef), ChatType (CTGroup))
import Simplex.Chat.Store (StoreError (SEGroupLinkNotFound, SEGroupNotFound), withTransaction)
import Simplex.Chat.Types (BoolDef (BoolDef), CReqClientData (CRDataGroup), ConnReqContact, ConnReqInvitation, GroupInfo (GroupInfo, businessChat, groupId, membership, useRelays), GroupLink (GroupLink, acceptMemberRole, connLinkContact, groupLinkId, userContactLinkId), GroupLinkId (GroupLinkId), GroupMember (GroupMember, memberRole, memberStatus), GroupMemberStatus (..), MsgFilter (MFNone), User (User, activeUser, userId), groupFeatureMemberAllowed, groupMemberId')
import Simplex.Chat.Types.Preferences (SGroupFeature (SGFFiles))
import Simplex.Chat.Types.Shared (GroupMemberRole (GRAdmin, GRMember, GRObserver, GROwner))
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (crClientData, crSmpQueues), ConnectionRequestUri (CRContactUri, CRInvitationUri), CreatedConnLink (CCLink), SMPQueue (qServer), simplexConnReqUri)
import Simplex.Messaging.Agent.Store.Common (DBStore)
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Encoding.String (strDecode, strEncode)
import Simplex.Messaging.Protocol (SMPServer)
import Simplex.Messaging.Util (decodeJSON)
import System.Timeout (timeout)

-- This is the bot's authority to manage a local listener. The role
-- offered to someone joining through that listener is checked separately.
managedGroup :: Config -> GroupInfo -> Bool
managedGroup cfg GroupInfo{groupId, businessChat, useRelays = BoolDef relayed, membership = GroupMember{memberRole, memberStatus}} =
    cfgGroupEnabled cfg
        && maybe True (== groupId) (cfgGroupId cfg)
        && businessChat == Nothing
        && not relayed
        && memberRole `elem` [GRAdmin, GROwner]
        && memberStatus `elem` [GSMemConnected, GSMemComplete, GSMemCreator]

validGroupURI :: Config -> GroupLinkId -> ConnReqContact -> Bool
validGroupURI cfg = validLink (invitationServerAllowed cfg)

-- The public URI embeds a group link token in its client data. Match it
-- to the local record as well as checking every advertised queue.
validLink :: (SMPServer -> Bool) -> GroupLinkId -> ConnReqContact -> Bool
validLink allowed token@(GroupLinkId raw) (CRContactUri details _) =
    B.length raw == 16
        && all (allowed . qServer) (crSmpQueues details)
        && case crClientData details >>= decodeJSON of
            Just (CRDataGroup actual) -> actual == token
            Nothing -> False

groupUnavailable :: IO a
groupUnavailable = reject "The configured group invitation is unavailable or violates relay policy."

requireEnabled :: Config -> IO ()
requireEnabled cfg = unless (cfgGroupEnabled cfg) $ reject "Group invitation mode is disabled."

-- Keep this SQL predicate in step with managedGroup. The read-only index
-- scopes discovery to the active user and returns no names or invitation data.
eligibleIds :: Config -> ChatController -> Bool -> Int64 -> Int -> IO [Int64]
eligibleIds cfg cc missingOnly cursor pageSize = do
    requireEnabled cfg
    User{userId} <- readTVarIO (currentUser cc) >>= maybe groupUnavailable pure
    let selected = cfgGroupId cfg
        missing :: Query
        missing =
            if missingOnly
                then
                    " AND NOT EXISTS (SELECT 1 FROM user_contact_links l WHERE l.user_id=g.user_id AND l.group_id=g.group_id)"
                else ""
    map (\(Only gid) -> gid)
        <$> withTransaction
            (chatStore cc)
            ( \db ->
                DB.query
                    db
                    ( "SELECT g.group_id FROM groups g WHERE g.user_id=? AND g.group_id>? AND (? IS NULL OR g.group_id=?) \
                      \ AND g.use_relays=0 AND g.business_chat IS NULL AND EXISTS (SELECT 1 FROM group_members m \
                      \ WHERE m.user_id=g.user_id AND m.group_id=g.group_id AND m.member_category='user' \
                      \ AND m.member_role IN ('admin','owner') AND m.member_status IN ('connected','complete','creator'))"
                        <> missing
                        <> " ORDER BY g.group_id LIMIT ?"
                    )
                    (userId, cursor, selected, selected, pageSize)
            )

listInvitationGroups :: Gateway -> Int64 -> IO [Int64]
listInvitationGroups gw cursor = withGatewayController gw $ \cfg cc -> eligibleIds cfg cc False cursor 256

groupInvitationLink :: Gateway -> IO Text
groupInvitationLink gw = withGatewayController gw $ \cfg cc -> do
    requireEnabled cfg
    gid <- case cfgGroupId cfg of
        Just selected -> pure selected
        Nothing ->
            eligibleIds cfg cc False 0 2 >>= \case
                [one] -> pure one
                [] -> groupUnavailable
                _ -> reject "Multiple eligible groups. Use 'ianus group link ID'."
    readLink gw cfg cc gid

groupInvitationLinkFor :: Gateway -> Int64 -> IO Text
groupInvitationLinkFor gw gid = withGatewayController gw $ \cfg cc -> readLink gw cfg cc gid

publishGroupLinkFor :: Gateway -> Int64 -> IO () -> IO ()
publishGroupLinkFor gw gid = publishRenderedLink gw gid False

checkedGroup :: Config -> ChatController -> Int64 -> IO GroupInfo
checkedGroup cfg cc gid = do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Right (CRGroupInfo User{userId} info@GroupInfo{groupId})
            | userId == uid && groupId == gid && managedGroup cfg info -> pure info
        _ -> groupUnavailable

checkSourceGroup :: Config -> ChatController -> Int64 -> IO ()
checkSourceGroup cfg cc gid = do
    info@GroupInfo{membership} <- checkedGroup cfg cc gid
    unless (groupCommandEnabled cfg gid "source" && groupFeatureMemberAllowed SGFFiles membership info) groupUnavailable

replyOperatorLink :: Gateway -> Int64 -> Int64 -> (Text -> Text) -> IO () -> Text -> IO ()
replyOperatorLink gw cid gid render validate uri = withGatewayController gw $ \cfg cc ->
    replyDirectLocked gw cid (requireSameLink gw cfg cc gid uri >> validate) (render uri)

publishRenderedLink :: Gateway -> Int64 -> Bool -> IO () -> IO ()
publishRenderedLink gw gid qr validate = withGatewayController gw $ \cfg cc -> do
    validate
    uri <- readLink gw cfg cc gid
    let authorize = requireSameLink gw cfg cc gid uri >> validate
    sendGroupLinkReply gw gid authorize (if qr then fromMaybe uri (chatQR uri) else uri)

-- Compare the exact URI again after waiting to send. A group post holds
-- the upstream group lock at this point. A private operator reply runs
-- the same check before submission and under the recipient's contact lock.
requireSameLink :: Gateway -> Config -> ChatController -> Int64 -> Text -> IO ()
requireSameLink gw cfg cc gid uri =
    inspectGroup gw cfg cc gid >>= \case
        LinkReady current | current == uri -> pure ()
        _ -> groupUnavailable

revokeGroupLink :: Gateway -> Int64 -> IO Text
revokeGroupLink gw gid = revokeGroupChecked gw gid (pure ())

revokeGroupChecked :: Gateway -> Int64 -> IO () -> IO Text
revokeGroupChecked gw gid validate = withGatewayController gw $ \cfg cc -> do
    uid <- withScope cfg cc gid
    -- Do not export or insert a URI to revoke it. The listener must still
    -- belong to the configured relay, even if issuance rules have changed.
    let target = do
            current <- withScope cfg cc gid
            unless (current == uid) groupUnavailable
            policy <- knownLinkQueues cfg cc gid
            unless (policy == QueuesAllowed) groupUnavailable
            inspectLocalLink (configuredSmpServer cfg) cfg cc uid gid >>= \case
                LinkReady uri -> pure uri
                _ -> groupUnavailable
    expected <- target
    let authorize = validate >> target >>= \actual -> unless (actual == expected) groupUnavailable
    -- Keep the intent even after successful deletion. Without it the
    -- automatic provisioning sweep could replace a revoked link.
    recorded <- groupLinkAttempted (gatewayPrefix gw) gid
    unless recorded $ recordGroupLinkAttempt (gatewayPrefix gw) gid
    sendGuardedGroupCmd cc gid authorize (APIDeleteGroupLink gid) >>= \case
        Right (CRGroupLinkDeleted User{userId} info@GroupInfo{groupId})
            | uid == userId && gid == groupId && managedGroup cfg info ->
                inspectLink cfg cc uid gid >>= \case
                    LinkMissing -> pure "revoked"
                    _ -> uncertain
        _ -> uncertain
  where
    uncertain = reject "Group link revocation unconfirmed. Inspect group status before retrying."

-- Each value is an observation of the official store, scoped to this identity.
-- LinkReady carries the URI under the caller's policy. Revocation can
-- omit the public alias check. Status never renders the URI.
data GroupState
    = Invited
    | InvitationRejected
    | Joining
    | OrdinaryMember
    | LinkMissing
    | LinkMissingAfterIssue
    | LinkReady Text
    | LocalConnectionMissing
    | Removed
    | LeftGroup
    | DeletedGroup
    | UnsupportedGroup
    | PolicyViolation
    | StateUnknown
    | GroupAbsent

stateName :: GroupState -> Text
stateName = \case
    Invited -> "invited"
    InvitationRejected -> "invitation-rejected"
    Joining -> "joining"
    OrdinaryMember -> "member"
    LinkMissing -> "link-missing"
    LinkMissingAfterIssue -> "link-missing-after-issue"
    LinkReady _ -> "link-available"
    LocalConnectionMissing -> "link-unavailable"
    Removed -> "removed"
    LeftGroup -> "left"
    DeletedGroup -> "deleted"
    UnsupportedGroup -> "unsupported-group"
    PolicyViolation -> "policy-violation"
    StateUnknown -> "unknown"
    GroupAbsent -> "absent"

withScope :: Config -> ChatController -> Int64 -> IO Int64
withScope cfg cc gid = do
    requireEnabled cfg
    unless (gid > 0 && maybe True (== gid) (cfgGroupId cfg)) groupUnavailable
    readTVarIO (currentUser cc) >>= \case
        Just User{userId, activeUser = True} -> pure userId
        _ -> groupUnavailable

groupStatus :: Gateway -> Int64 -> IO Text
groupStatus gw gid = withGatewayController gw $ \cfg cc -> stateName <$> inspectGroup gw cfg cc gid

inspectGroup :: Gateway -> Config -> ChatController -> Int64 -> IO GroupState
inspectGroup gw cfg cc gid = do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Left (ChatErrorStore (SEGroupNotFound missing)) | missing == gid -> pure GroupAbsent
        Right (CRGroupInfo User{userId} info@GroupInfo{groupId, businessChat, useRelays = BoolDef relayed, membership = GroupMember{memberStatus}})
            | uid == userId && gid == groupId ->
                if relayed || businessChat /= Nothing
                    then pure UnsupportedGroup
                    else case memberStatus of
                        GSMemInvited -> invitationPermitted cc uid gid >>= \ok -> pure $ if ok then Invited else PolicyViolation
                        GSMemRejected -> pure InvitationRejected
                        GSMemLeft -> pure LeftGroup
                        GSMemRemoved -> pure Removed
                        GSMemGroupDeleted -> pure DeletedGroup
                        GSMemUnknown -> pure StateUnknown
                        _
                            | managedGroup cfg info ->
                                knownGroupQueues cfg cc gid >>= \case
                                    QueuesAllowed ->
                                        inspectLink cfg cc uid gid >>= \case
                                            LinkMissing -> do
                                                attempted <- groupLinkAttempted (gatewayPrefix gw) gid
                                                pure $ if attempted then LinkMissingAfterIssue else LinkMissing
                                            state -> pure state
                                    QueuesUnauthorized -> pure PolicyViolation
                                    QueuesUnknown -> pure StateUnknown
                            | memberStatus `elem` [GSMemConnected, GSMemComplete, GSMemCreator] -> pure OrdinaryMember
                            | otherwise -> pure Joining
        _ -> pure StateUnknown

readLink :: Gateway -> Config -> ChatController -> Int64 -> IO Text
readLink gw cfg cc gid =
    inspectGroup gw cfg cc gid >>= \case
        LinkReady uri -> recordLink (gatewayRegistry gw) GeneratedLink uri >> pure uri
        _ -> groupUnavailable

inspectLink :: Config -> ChatController -> Int64 -> Int64 -> IO GroupState
inspectLink cfg = inspectLocalLink (invitationServerAllowed cfg) cfg

inspectLocalLink :: (SMPServer -> Bool) -> Config -> ChatController -> Int64 -> Int64 -> IO GroupState
inspectLocalLink allowed cfg cc uid gid =
    sendChatCmd cc (APIGetGroupLink gid) >>= \case
        Left (ChatErrorStore (SEGroupLinkNotFound info@GroupInfo{groupId}))
            | gid == groupId && managedGroup cfg info -> pure LinkMissing
        Right (CRGroupLink User{userId} info linkInfo@GroupLink{userContactLinkId, groupLinkId, connLinkContact = CCLink storedUri _})
            | userId == uid -> case localURI allowed cfg gid info linkInfo of
                Nothing -> pure PolicyViolation
                Just uri -> do
                    -- A subscriber can update roles and links outside the Ianus mutex.
                    -- Recheck effective role and the exact local URI together before export.
                    rows <- withTransaction (chatStore cc) $ \db ->
                        DB.query
                            db
                            "SELECT 1 FROM user_contact_links l JOIN connections c ON c.user_id=l.user_id \
                            \ AND c.user_contact_link_id=l.user_contact_link_id AND c.conn_type='user_contact' AND c.conn_status<>'deleted' \
                            \ JOIN group_members m ON m.group_id=l.group_id AND m.user_id=l.user_id \
                            \ WHERE l.user_id=? AND l.group_id=? AND l.user_contact_link_id=? AND l.group_link_id=? \
                            \ AND COALESCE(l.group_link_member_role,'member') IN ('member','observer') AND l.conn_req_contact=? AND m.member_category='user' AND m.member_role IN ('admin','owner') \
                            \ AND m.member_status IN ('connected','complete','creator') LIMIT 1"
                            (uid, gid, userContactLinkId, groupLinkId, storedUri) ::
                            IO [Only Int]
                    pure $ if null rows then LocalConnectionMissing else LinkReady uri
        _ -> pure StateUnknown

nativeLink :: Config -> Int64 -> GroupInfo -> GroupLink -> Maybe Text
nativeLink cfg = localURI (invitationServerAllowed cfg) cfg

localURI :: (SMPServer -> Bool) -> Config -> Int64 -> GroupInfo -> GroupLink -> Maybe Text
localURI allowed cfg gid info@GroupInfo{groupId} GroupLink{connLinkContact = CCLink uri _, groupLinkId, acceptMemberRole}
    | gid == groupId
        && managedGroup cfg info
        && acceptMemberRole `elem` [GRMember, GRObserver]
        && validLink allowed groupLinkId uri =
        either (const Nothing) Just (decodeUtf8' $ strEncode $ simplexConnReqUri uri)
    | otherwise = Nothing

-- Only a typed, group-scoped missing-link response permits creation.
-- If an earlier attempt left no visible link, only explicit reconciliation
-- may try again. An existing link outside policy is left intact.
ensureMissing :: Gateway -> Config -> ChatController -> Int64 -> Bool -> IO () -> IO ()
ensureMissing gw cfg cc gid confirmed validate =
    inspectGroup gw cfg cc gid >>= \case
        LinkMissing -> issue
        LinkMissingAfterIssue | confirmed -> issue
        _ -> pure ()
  where
    -- The agent creates its connection before the chat store records the
    -- link. A durable intent prevents automatic retries after that window.
    issue = do
        requireRegistryWritable (gatewayRegistry gw)
        recordGroupLinkAttempt (gatewayPrefix gw) gid
        uid <- withScope cfg cc gid
        timeout 60000000 (sendGuardedGroupCmd cc gid validate $ APICreateGroupLink gid GRMember) >>= \case
            Just (Right (CRGroupLinkCreated User{userId} info linkInfo))
                | uid == userId
                , Just uri <- nativeLink cfg gid info linkInfo ->
                    recordLink (gatewayRegistry gw) GeneratedLink uri
            _ -> pure ()

-- Imported links also need evidence of prior issuance. Capture the official
-- rows before the controller resumes subscriptions.
recordRestoredLinks :: Maybe LinkRegistry -> Config -> FilePath -> DBStore -> Int64 -> IO ()
recordRestoredLinks registry cfg prefix store uid = page 0
  where
    selected = cfgGroupId cfg
    page cursor = do
        rows <- withTransaction store $ \db ->
            DB.query
                db
                "SELECT user_contact_link_id,group_id,group_link_id,conn_req_contact FROM user_contact_links WHERE user_id=? AND group_id IS NOT NULL AND user_contact_link_id>? \
                \ AND (? IS NULL OR group_id=?) ORDER BY user_contact_link_id LIMIT 128"
                (uid, cursor, selected, selected) ::
                IO [(Int64, Int64, Maybe GroupLinkId, Maybe ConnReqContact)]
        mapM_
            ( \(_, gid, token, uri) -> do
                case (registry, token, uri) of
                    (Just archive, Just t, Just u)
                        | validGroupURI cfg t u ->
                            either (const groupUnavailable) (recordLink archive GeneratedLink) (decodeUtf8' $ strEncode $ simplexConnReqUri u)
                    _ -> pure ()
                -- Even an unexportable row is evidence of a past link. Losing
                -- it later must not authorize automatic replacement.
                observed <- groupLinkAttempted prefix gid
                unless observed $ recordGroupLinkAttempt prefix gid
            )
            rows
        case reverse rows of
            (next, _, _, _) : _ | length rows == 128 -> page next
            _ -> pure ()

reconcileGroup :: Gateway -> Int64 -> IO Text
reconcileGroup gw gid = reconcileChecked gw gid (pure ())

reconcileChecked :: Gateway -> Int64 -> IO () -> IO Text
reconcileChecked gw gid validate = withGatewayController gw $ \cfg cc -> do
    ensureMissing gw cfg cc gid True validate
    stateName <$> inspectGroup gw cfg cc gid

-- An incoming group invitation can be declined in the official client by
-- deleting its unjoined local group chat. Never issue that command for a
-- joined group: an owner's deletion can send a group-wide deletion notice.
rejectGroup :: Gateway -> Int64 -> IO Text
rejectGroup gw gid = withGatewayController gw $ \cfg cc -> do
    uid <- withScope cfg cc gid
    let pendingMember = do
            current <- withScope cfg cc gid
            unless (uid == current) groupUnavailable
            sendChatCmd cc (APIGroupInfo gid) >>= \case
                Right (CRGroupInfo User{userId} GroupInfo{groupId, membership = member@GroupMember{memberStatus = GSMemInvited, memberRole}})
                    | memberRole /= GROwner && uid == userId && gid == groupId -> pure (groupMemberId' member)
                _ -> groupUnavailable
    expected <- pendingMember
    let authorize = pendingMember >>= \actual -> unless (actual == expected) groupUnavailable
    sendGuardedGroupCmd cc gid authorize (APIDeleteChat (ChatRef CTGroup gid Nothing) (CDMFull False) Nothing) >>= \case
        Right (CRGroupDeletedUser User{userId = owner} GroupInfo{groupId = deleted} _ True)
            | uid == owner && gid == deleted -> pure "rejected"
        _ -> reject "Group rejection unconfirmed. Inspect group status before retrying."

leaveGroup :: Gateway -> Int64 -> IO Text
leaveGroup gw gid = withGatewayController gw $ \cfg cc -> do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Right (CRGroupInfo User{userId} GroupInfo{groupId, businessChat = Nothing, useRelays = BoolDef False, membership = GroupMember{memberStatus}})
            | uid == userId && gid == groupId && memberStatus `elem` [GSMemConnected, GSMemComplete, GSMemCreator] ->
                sendChatCmd cc (APILeaveGroup gid) >>= \case
                    Right (CRLeftMemberUser User{userId = owner} GroupInfo{groupId = left, membership = GroupMember{memberStatus = GSMemLeft}})
                        | uid == owner && gid == left -> pure "left"
                    _ -> groupUnavailable
        _ -> groupUnavailable

pendingIds :: Config -> ChatController -> Int64 -> Int -> IO [Int64]
pendingIds cfg cc cursor pageSize = do
    requireEnabled cfg
    User{userId} <- readTVarIO (currentUser cc) >>= maybe groupUnavailable pure
    let selected = cfgGroupId cfg
    map (\(Only gid) -> gid)
        <$> withTransaction
            (chatStore cc)
            ( \db ->
                DB.query
                    db
                    "SELECT g.group_id FROM groups g JOIN group_members m ON m.group_id=g.group_id AND m.user_id=g.user_id \
                    \ WHERE g.user_id=? AND g.group_id>? AND (? IS NULL OR g.group_id=?) AND m.member_category='user' \
                    \ AND m.member_status='invited' ORDER BY g.group_id LIMIT ?"
                    (userId, cursor, selected, selected, pageSize)
            )

pendingGroups :: Gateway -> Int64 -> IO [Int64]
pendingGroups gw cursor = withGatewayController gw $ \cfg cc -> pendingIds cfg cc cursor 256

-- An inbound invitation carries the peer's queue. Check its bounded
-- encoding here. The configured invitation host policy applies to links
-- Ianus issues, so using it here would exclude peers on other relays.
invitationPermitted :: ChatController -> Int64 -> Int64 -> IO Bool
invitationPermitted cc uid gid = do
    rows <- withTransaction (chatStore cc) $ \db ->
        DB.query
            db
            ( "SELECT "
                <> invitationBytes
                <> " FROM groups WHERE user_id=? AND group_id=? \
                   \ AND use_relays=0 AND business_chat IS NULL AND length(inv_queue_info) BETWEEN 1 AND 65536"
            )
            (uid, gid) ::
            IO [Only B.ByteString]
    pure $ case rows of
        [Only encoded] -> case strDecode encoded :: Either String ConnReqInvitation of
            Right (CRInvitationUri _ _) -> True
            Left _ -> False
        _ -> False

-- Manual and automatic joins share authorization, serialization and rate limits.
tryJoin :: Gateway -> Config -> ChatController -> Int64 -> IO Bool
tryJoin gw cfg cc gid = do
    permit <- admit (gatewayGroupLimiter gw)
    if not permit
        then pure False
        else do
            uid <- withScope cfg cc gid
            inspectGroup gw cfg cc gid >>= \case
                Invited -> do
                    full <- withTransaction (chatStore cc) $ \db ->
                        DB.query
                            db
                            "SELECT 1 FROM group_members WHERE user_id=? AND member_category='user' \
                            \ AND member_status NOT IN ('invited','rejected','removed','left','deleted') LIMIT 1 OFFSET ?"
                            (uid, cfgMaxGroups cfg - 1) ::
                            IO [Only Int]
                    if not (null full)
                        then pure False
                        else
                            sendChatCmd cc (APIJoinGroup gid MFNone) >>= \case
                                Right (CRUserAcceptedGroupSent User{userId} GroupInfo{groupId} _) -> pure (uid == userId && gid == groupId)
                                _ -> pure False
                _ -> pure False

acceptGroup :: Gateway -> Int64 -> IO Text
acceptGroup gw gid = withGatewayController gw $ \cfg cc -> do
    accepted <- timeout 60000000 $ tryJoin gw cfg cc gid
    if accepted == Just True then pure "joining" else groupUnavailable

joinInvitedGroups :: Gateway -> TMVar () -> IO ()
joinInvitedGroups gw wake = do
    enabled <- withGatewayController gw $ \cfg _ -> pure (cfgGroupAutoAccept cfg)
    if enabled then loop 0 else pure ()
  where
    loop cursor = do
        next <- withGatewayController gw $ \cfg cc -> do
            -- Upstream records requests before the worker sees them. Excess
            -- pending entries pause autojoin; operators can still inspect or
            -- reject them without automatically deleting a group chat.
            User{userId} <- readTVarIO (currentUser cc) >>= maybe groupUnavailable pure
            let selected = cfgGroupId cfg
            backlog <- withTransaction (chatStore cc) $ \db ->
                DB.query
                    db
                    "SELECT 1 FROM group_members WHERE user_id=? AND (? IS NULL OR group_id=?) \
                    \ AND member_category='user' AND member_status='invited' LIMIT 1 OFFSET ?"
                    (userId, selected, selected, cfgMaxPendingGroupInvitations cfg) ::
                    IO [Only Int]
            if not (null backlog)
                then pure 0
                else
                    pendingIds cfg cc cursor 1 >>= \case
                        [gid] -> void (timeout 60000000 $ tryJoin gw cfg cc gid) >> pure gid
                        _ -> pure 0
        if next == 0
            then void (timeout 2000000 (atomically $ takeTMVar wake)) >> threadDelay 1000000
            else threadDelay 2000000
        loop next

-- The provisioning worker processes one group at a time.
-- Releasing the mutex between groups allows administrative reads and contact
-- admission to progress. A new sweep also discovers promotions after startup.
withGroupLinks :: Gateway -> IO a -> IO a
withGroupLinks gw action = do
    wake <- newEmptyTMVarIO
    withGroupLinksOn gw wake action

withGroupLinksOn :: Gateway -> TMVar () -> IO a -> IO a
withGroupLinksOn gw wake action = do
    (enabled, limit) <- withGatewayController gw $ \cfg _ -> pure (cfgGroupEnabled cfg, cfgRequestsPerMinute cfg)
    if enabled then withAsync (sweep limit 0) $ \worker -> link worker >> action else action
  where
    sweep limit cursor = do
        ids <- withGatewayController gw $ \cfg cc -> eligibleIds cfg cc True cursor 32
        mapM_
            ( \gid -> do
                -- Missing rows with prior intent need operator recovery. Avoid an
                -- agent queue audit on every sweep for each such group.
                attempted <- groupLinkAttempted (gatewayPrefix gw) gid
                unless attempted $ do
                    let provision = withGatewayController gw $ \cfg cc -> ensureMissing gw cfg cc gid False (pure ())
                    provision `catch` \(AdminError _) -> pure ()
                    threadDelay (max 1000000 ((60000000 + limit - 1) `div` limit))
            )
            ids
        case reverse ids of
            next : _ | length ids == 32 -> threadDelay 1000000 >> sweep limit next
            _ -> void (timeout 30000000 $ atomically $ takeTMVar wake) >> threadDelay 1000000 >> sweep limit 0
