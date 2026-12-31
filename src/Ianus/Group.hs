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

module Ianus.Group (
    withGroupLinks,
    withGroupLinksOn,
    groupInvitationLink,
    groupInvitationLinkFor,
    groupInvitationLinkAs,
    linkIdentity,
    revocationGuard,
    groupLinkInfo,
    groupPermissions,
    channelLink,
    publishAddress,
    publishInformation,
    rejectGroupChecked,
    replyMemberLink,
    setLinkRoleChecked,
    requestedGroupLink,
    publishGroupLinkFor,
    publishRenderedLink,
    roleChangeGuard,
    operatorLinkGuard,
    publishMemberLink,
    replyOperatorLink,
    checkSourceGroup,
    revokeGroupChecked,
    reconcileChecked,
    revokeGroupLink,
    listInvitationGroups,
    groupStatus,
    groupStateGuard,
    pendingGroups,
    acceptGroup,
    acceptGroupChecked,
    leaveGroupChecked,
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
import Control.Monad (unless, void, when)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8')
import Ianus.Config
import Ianus.Contact (Gateway, gatewayGroupLimiter, gatewayPrefix, gatewayRegistry, replyDirectLocked, replyGroupAddress, sendGroupLinkReply, sendGroupReply, withGatewayController)
import Ianus.Database (Only (..), Query, invitationBytes, invitationLength)
import Ianus.Group.Authorization (linkManager, managedGroup, validGroupURI, validLink)
import Ianus.GroupQueues (QueuePolicy (..), knownGroupQueues, knownLinkQueues)
import Ianus.InvitationRole
import Ianus.LinkRegistry (LinkKind (GeneratedLink), LinkRegistry, recordLink, requireRegistryWritable)
import Ianus.Personality qualified as P
import Ianus.Public.Command (groupAddressAllowed)
import Ianus.Public.QR (chatQR)
import Ianus.RateLimit (admit)
import Ianus.Security (AdminError (..), reject)
import Ianus.Simplex.Command (sendChatCmd, sendGuardedGroupCmd)
import Ianus.Storage (groupLinkAttempted, recordGroupLinkAttempt)
import Ianus.Upstream (encodeBytes)
import Simplex.Chat.Controller (ChatCommand (APICreateGroupLink, APIDeleteChat, APIDeleteGroupLink, APIGetGroupLink, APIGroupInfo, APIGroupLinkMemberRole, APIJoinGroup, APILeaveGroup), ChatConfig (channelSubscriberRole), ChatController (chatStore, config, currentUser), ChatDeleteMode (CDMFull), ChatError (ChatErrorStore), ChatResponse (CRGroupDeletedUser, CRGroupInfo, CRGroupLink, CRGroupLinkCreated, CRGroupLinkDeleted, CRLeftMemberUser, CRUserAcceptedGroupSent))
import Simplex.Chat.Messages (ChatRef (ChatRef), ChatType (CTGroup))
import Simplex.Chat.Store (StoreError (SEGroupLinkNotFound, SEGroupNotFound), withTransaction)
import Simplex.Chat.Types (BoolDef (BoolDef), ConnReqContact, ConnReqInvitation, GroupInfo (GroupInfo, businessChat, fullGroupPreferences, groupId, groupProfile, membership, useRelays), GroupLink (GroupLink, acceptMemberRole, connLinkContact, groupLinkId, shortLinkDataSet, userContactLinkId), GroupLinkId, GroupMember (GroupMember, memberRole, memberStatus), GroupMemberStatus (..), GroupProfile (GroupProfile, publicGroup), MsgFilter (MFNone), PublicGroupProfile (PublicGroupProfile, groupLink), ShortLinkContact, User (User, activeUser, userId), groupFeatureMemberAllowed, groupMemberId')
import Simplex.Chat.Types.Preferences (SGroupFeature (SGFFiles, SGFSimplexLinks))
import Simplex.Chat.Types.Shared (GroupMemberRole (GRMember, GRObserver, GROwner))
import Simplex.Messaging.Agent.Protocol (ConnShortLink (CSLContact), ConnectionRequestUri (CRInvitationUri), ContactConnType (CCTChannel), CreatedConnLink (CCLink), simplexConnReqUri, simplexShortLink)
import Simplex.Messaging.Agent.Store.Common (DBStore)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Encoding.String (strDecode)
import Simplex.Messaging.Protocol (SMPServer)
import System.Timeout (timeout)

groupUnavailable :: IO a
groupUnavailable = reject "The configured group invitation is unavailable or violates relay policy."

requireEnabled :: Config -> IO ()
requireEnabled cfg = unless (cfgGroupEnabled cfg) $ reject "Group invitation mode is disabled."

-- Keep this SQL predicate in step with linkManager. The read-only index
-- scopes discovery to the active user and returns no names or invitation data.
eligibleIds :: Config -> ChatController -> Bool -> Int64 -> Int -> IO [Int64]
eligibleIds cfg cc missingOnly cursor pageSize = do
    requireEnabled cfg
    User{userId, activeUser} <- readTVarIO (currentUser cc) >>= maybe groupUnavailable pure
    unless activeUser groupUnavailable
    let selected = cfgGroupId cfg
        missing :: Query
        missing =
            if missingOnly
                then
                    " AND g.use_relays=0 AND NOT EXISTS (SELECT 1 FROM user_contact_links l WHERE l.user_id=g.user_id AND l.group_id=g.group_id)"
                else ""
    map (\(Only gid) -> gid)
        <$> withTransaction
            (chatStore cc)
            ( \db ->
                DB.query
                    db
                    ( "SELECT g.group_id FROM groups g WHERE g.user_id=? AND g.group_id>? AND (? IS NULL OR g.group_id=?) \
                      \ AND g.business_chat IS NULL AND EXISTS (SELECT 1 FROM group_profiles gp WHERE gp.group_profile_id=g.group_profile_id \
                      \ AND ((g.use_relays=0 AND (gp.group_type IS NULL OR gp.group_type='group')) OR (g.use_relays=1 AND gp.group_type='channel'))) AND EXISTS (SELECT 1 FROM group_members m \
                      \ WHERE m.user_id=g.user_id AND m.group_id=g.group_id AND m.member_category='user' \
                      \ AND (m.member_restriction IS NULL OR m.member_restriction='unrestricted') \
                      \ AND m.member_role IN ('admin','owner') AND m.member_status IN ('connected','complete','creator'))"
                        <> missing
                        <> " ORDER BY g.group_id LIMIT ?"
                    )
                    (userId, cursor, selected, selected, pageSize)
            )

listInvitationGroups :: Gateway -> Int64 -> IO [Int64]
listInvitationGroups gw cursor = withGatewayController gw $ \cfg cc -> eligibleIds cfg cc False cursor 256

groupInvitationLink :: Gateway -> IO Text
groupInvitationLink gw = requestedGroupLink gw Nothing Nothing

requestedGroupLink :: Gateway -> Maybe Int64 -> Maybe JoinRole -> IO Text
requestedGroupLink gw selectedId requested = withGatewayController gw $ \cfg cc -> do
    requireEnabled cfg
    gid <- case maybe (cfgGroupId cfg) Just selectedId of
        Just selected -> pure selected
        Nothing ->
            eligibleIds cfg cc False 0 2 >>= \case
                [one] -> pure one
                [] -> groupUnavailable
                _ -> reject "Multiple eligible groups. Use 'ianus group link ID'."
    readLink gw cfg cc gid requested

groupInvitationLinkFor :: Gateway -> Int64 -> IO Text
groupInvitationLinkFor gw gid = withGatewayController gw $ \cfg cc -> readLink gw cfg cc gid Nothing

groupInvitationLinkAs :: Gateway -> Int64 -> JoinRole -> IO Text
groupInvitationLinkAs gw gid role = withGatewayController gw $ \cfg cc -> readLink gw cfg cc gid (Just role)

publishGroupLinkFor :: Gateway -> Int64 -> IO () -> IO ()
publishGroupLinkFor gw gid = publishRenderedLink gw gid False

checkedGroup :: Config -> ChatController -> Int64 -> IO GroupInfo
checkedGroup cfg cc gid = do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Right (CRGroupInfo User{userId} info@GroupInfo{groupId})
            | userId == uid && groupId == gid && linkManager cfg info -> pure info
        _ -> groupUnavailable

checkSourceGroup :: Config -> ChatController -> Int64 -> IO ()
checkSourceGroup cfg cc gid = do
    info <- checkedGroup cfg cc gid
    unless (broadcastAllowed cfg gid info "source") groupUnavailable

replyOperatorLink :: Gateway -> Int64 -> Int64 -> Maybe JoinRole -> (Text -> Text) -> IO () -> Text -> IO ()
replyOperatorLink gw cid gid requested render validate uri = withGatewayController gw $ \cfg cc ->
    replyDirectLocked gw cid (requireSameLink gw cfg cc gid requested uri >> validate >> checkParticipant cfg cc gid (LinkedContact cid) Nothing requested) (render uri)

-- A direct contact must be bound to exactly one active membership in this
-- chat. Display names, profile equality and forwarded items prove nothing.
replyMemberLink :: Gateway -> ChatKind -> Int64 -> Int64 -> Maybe JoinRole -> (Text -> Text) -> IO () -> IO ()
replyMemberLink gw kind cid gid requested render validate = withGatewayController gw $ \cfg cc -> do
    let authorize = validate >> checkParticipant cfg cc gid (LinkedContact cid) (Just kind) requested
    uri <- participantLink gw cfg cc gid requested (LinkedContact cid) authorize
    replyDirectLocked gw cid (requireSameLink gw cfg cc gid requested uri >> authorize) (render uri)

-- Trusted callers must supply their own origin check. The audience
-- restriction applies to every group send, including this legacy entry.
publishRenderedLink :: Gateway -> Int64 -> Bool -> IO () -> IO ()
publishRenderedLink gw gid qr validate = withGatewayController gw $ \cfg cc -> do
    let authorize = do
            validate
            kind <- checkedGroup cfg cc gid >>= maybe groupUnavailable pure . chatKind
            wanted <- either (reject . roleError) pure (resolveRole kind Nothing)
            checkAudience cfg cc gid wanted
    authorize
    uri <- readLink gw cfg cc gid Nothing
    sendGroupLinkReply gw gid (requireSameLink gw cfg cc gid Nothing uri >> authorize) (if qr then fromMaybe uri (chatQR uri) else uri)

-- Policy for a broadcast applies to the whole audience. A manager's
-- personal exemption from a direct-message restriction cannot be shared.
broadcastAllowed :: Config -> Int64 -> GroupInfo -> String -> Bool
broadcastAllowed cfg gid info@GroupInfo{membership, fullGroupPreferences} key =
    groupCommandEnabled cfg gid key && case key of
        "address" -> links && groupAddressAllowed fullGroupPreferences
        "link" -> links
        "help" -> True
        "personality" -> P.personalityEnabled persona && P.groupMentions persona
        "source" -> cfgSourceEnabled cfg && managedGroup cfg info && groupFeatureMemberAllowed SGFFiles membership info
        _ -> False
  where
    links = groupFeatureMemberAllowed SGFSimplexLinks membership info
    persona = cfgPersonality cfg

authorizePost :: Int64 -> Int64 -> String -> IO () -> Config -> ChatController -> IO ()
authorizePost gid mid key validate cfg cc = do
    validate
    (_, role) <- participantIdentity cfg cc gid (PostingMember mid)
    info <- checkedGroup cfg cc gid
    unless (postingAllowed role && broadcastAllowed cfg gid info key) groupUnavailable

publishAddress :: Gateway -> Int64 -> Int64 -> Bool -> IO () -> IO ()
publishAddress gw gid mid qr validate =
    replyGroupAddress gw gid (authorizePost gid mid "address" validate) (\uri -> if qr then fromMaybe uri (chatQR uri) else uri)

publishInformation :: Gateway -> Int64 -> Int64 -> String -> Maybe Int64 -> IO () -> Text -> IO ()
publishInformation gw gid mid key quote validate text = withGatewayController gw $ \cfg cc -> do
    let authorize = authorizePost gid mid key validate cfg cc
    sendGroupReply gw gid quote authorize text

groupPermissions :: Gateway -> Int64 -> IO Text
groupPermissions gw gid = withGatewayController gw $ \cfg cc -> do
    info@GroupInfo{membership = GroupMember{memberRole}} <- checkedGroup cfg cc gid
    let kind = if chatKind info == Just Channel then "channel" else "group"
        role = if memberRole == GROwner then "owner" else "admin"
        entry key = T.pack key <> if broadcastAllowed cfg gid info key then "=on" else "=off"
    pure $ T.intercalate "\n" $ ["kind=" <> kind, "role=" <> role] ++ map entry ["link", "address", "source", "help", "personality"]

channelLink :: Gateway -> Int64 -> IO Text
channelLink gw gid = withGatewayController gw $ \cfg cc -> do
    info <- checkedGroup cfg cc gid
    unless (chatKind info == Just Channel) groupUnavailable
    readLink gw cfg cc gid (Just ObserverRole)

publishMemberLink :: Gateway -> Int64 -> Int64 -> Maybe JoinRole -> Bool -> IO () -> IO ()
publishMemberLink gw gid mid requested qr validate = withGatewayController gw $ \cfg cc -> do
    let authorize = validate >> checkParticipant cfg cc gid (PostingMember mid) Nothing requested
    uri <- participantLink gw cfg cc gid requested (PostingMember mid) authorize
    sendGroupLinkReply gw gid (requireSameLink gw cfg cc gid requested uri >> authorize) (if qr then fromMaybe uri (chatQR uri) else uri)

data LinkRequester = LinkedContact Int64 | PostingMember Int64

participantIdentity :: Config -> ChatController -> Int64 -> LinkRequester -> IO (Int64, GroupMemberRole)
participantIdentity cfg cc gid sender = do
    uid <- withScope cfg cc gid
    let (column, ident) = case sender of
            LinkedContact cid -> ("contact_id", cid)
            PostingMember mid -> ("group_member_id", mid)
    rows <- withTransaction (chatStore cc) $ \db ->
        DB.query
            db
            ( "SELECT group_member_id, member_role FROM group_members WHERE user_id=? AND group_id=? AND "
                <> column
                <> "=? AND member_category<>'user' AND show_messages=1 AND member_status IN ('connected','complete','creator') \
                   \ AND (member_restriction IS NULL OR member_restriction='unrestricted') LIMIT 2"
            )
            (uid, gid, ident)
    case rows of
        [row] -> pure row
        _ -> groupUnavailable

-- Check grants in the dispatcher and membership here, before the
-- operator can learn whether a particular listener exists.
operatorLinkGuard :: Gateway -> Int64 -> Int64 -> Maybe JoinRole -> IO (IO ())
operatorLinkGuard gw cid gid requested = withGatewayController gw $ \cfg cc ->
    pure $ checkParticipant cfg cc gid (LinkedContact cid) Nothing requested

-- Recheck the target inside the native lock without taking the gateway
-- mutex again. Writing the issuance marker can change the missing state.
roleChangeGuard :: Gateway -> Int64 -> Int64 -> IO (IO ())
roleChangeGuard gw cid gid = withGatewayController gw $ \cfg cc -> do
    let snapshot = do
            (requester, actor) <- participantIdentity cfg cc gid (LinkedContact cid)
            unless (managerAllowed actor) groupUnavailable
            info <- checkedGroup cfg cc gid
            unless (managedGroup cfg info) $ reject (roleError ChannelReadOnly)
            state <-
                inspectGroup gw cfg cc gid >>= \case
                    LinkMissing -> pure Nothing
                    LinkMissingAfterIssue -> pure Nothing
                    LinkReady OrdinaryGroup role uri -> pure (Just (role, uri))
                    _ -> groupUnavailable
            pure (requester, actor, groupMemberId' (membership info), state)
    initial <- snapshot
    pure $ snapshot >>= \current -> unless (initial == current) groupUnavailable

checkParticipant :: Config -> ChatController -> Int64 -> LinkRequester -> Maybe ChatKind -> Maybe JoinRole -> IO ()
checkParticipant cfg cc gid sender target requested = do
    (_, actor) <- participantIdentity cfg cc gid sender
    info <- checkedGroup cfg cc gid
    kind <- maybe groupUnavailable pure (chatKind info)
    unless (maybe True (== kind) target) groupUnavailable
    wanted <- either (reject . roleError) pure (resolveRole kind requested)
    unless (requesterAllowedFor kind actor wanted) groupUnavailable
    case sender of
        PostingMember _ -> do
            unless (postingAllowed actor && broadcastAllowed cfg gid info "link") groupUnavailable
            checkAudience cfg cc gid wanted
        LinkedContact _ -> pure ()

-- Every reader receives the same bearer link, even when an administrator
-- requested it. Mixed audiences must use DMs for posting privileges.
checkAudience :: Config -> ChatController -> Int64 -> JoinRole -> IO ()
checkAudience _ _ _ ContributorRole = groupUnavailable
checkAudience _ _ _ ObserverRole = pure ()
checkAudience cfg cc gid MemberRole = do
    uid <- withScope cfg cc gid
    readers <- withTransaction (chatStore cc) $ \db ->
        DB.query
            db
            "SELECT 1 FROM group_members WHERE user_id=? AND group_id=? \
            \ AND member_role NOT IN ('member','moderator','admin','owner') \
            \ AND member_status NOT IN ('left','removed','deleted','rejected') LIMIT 1"
            (uid, gid) ::
            IO [Only Int]
    unless (null readers) groupUnavailable

participantLink :: Gateway -> Config -> ChatController -> Int64 -> Maybe JoinRole -> LinkRequester -> IO () -> IO Text
participantLink gw cfg cc gid requested sender validate = do
    unless (groupCommandEnabled cfg gid "link") groupUnavailable
    validate
    -- First issuance chooses the role for everyone. Only a manager can
    -- provision a non-default listener. No public request replaces a link.
    let beforeCreate = do
            validate
            when (requested == Just ObserverRole) $ do
                (_, actor) <- participantIdentity cfg cc gid sender
                unless (managerAllowed actor) groupUnavailable
    inspectGroup gw cfg cc gid >>= \case
        LinkReady kind role uri -> exportVerified gw cfg cc gid requested kind role uri
        LinkMissing -> do
            issueMissing gw cfg cc gid requested beforeCreate
            readLink gw cfg cc gid requested
        _ -> groupUnavailable

requireSameLink :: Gateway -> Config -> ChatController -> Int64 -> Maybe JoinRole -> Text -> IO ()
requireSameLink gw cfg cc gid requested uri =
    inspectGroup gw cfg cc gid >>= \case
        LinkReady kind role current | current == uri && matchesRole kind requested role == Right () -> pure ()
        _ -> groupUnavailable

-- Confirmation must also work for a non-default listener. Never render
-- this snapshot or pass it to the message formatter.
linkIdentity :: Gateway -> Int64 -> IO (Text, GroupMemberRole)
linkIdentity gw gid = withGatewayController gw $ \cfg cc ->
    inspectGroup gw cfg cc gid >>= \case
        LinkReady OrdinaryGroup role uri -> pure (uri, role)
        _ -> groupUnavailable

-- A suspension of new invitations must not prevent an explicit revocation.
-- Verify the listener itself, independently of other participants' queues.
revocationTarget :: Config -> ChatController -> Int64 -> IO (Text, GroupMemberRole)
revocationTarget cfg cc gid = do
    uid <- withScope cfg cc gid
    policy <- knownLinkQueues cfg cc gid
    unless (policy == QueuesAllowed) groupUnavailable
    inspectLocalLink (configuredSmpServer cfg) cfg cc uid gid >>= \case
        LinkReady OrdinaryGroup role uri -> pure (uri, role)
        _ -> groupUnavailable

-- Capture the controller once. The returned guard also runs under the
-- gateway mutex, so it must never acquire that mutex recursively.
revocationGuard :: Gateway -> Int64 -> IO (IO ())
revocationGuard gw gid = withGatewayController gw $ \cfg cc -> do
    let target = revocationTarget cfg cc gid
    before <- target
    pure $ target >>= \current -> unless (current == before) groupUnavailable

-- This is the only operation allowed to change an existing capability.
-- Its confirmation covers the original URI and role. A missing listener
-- can be created explicitly even if a previous attempt left a marker.
setLinkRoleChecked :: Gateway -> Int64 -> JoinRole -> IO () -> IO Text
setLinkRoleChecked gw gid requested validate = withGatewayController gw $ \cfg cc -> do
    validate
    info <- checkedGroup cfg cc gid
    unless (managedGroup cfg info) $ reject (roleError ChannelReadOnly)
    expected <- either (reject . roleError) pure $ joinRole OrdinaryGroup (Just requested)
    let create = ensureMissing gw cfg cc gid True (Just requested) validate
    inspectGroup gw cfg cc gid >>= \case
        LinkMissing -> create
        LinkMissingAfterIssue -> create
        LinkReady OrdinaryGroup prior uri -> unless (prior == expected) $ do
            uid <- withScope cfg cc gid
            requireRegistryWritable (gatewayRegistry gw)
            recordLink (gatewayRegistry gw) GeneratedLink uri
            let authorize = do
                    validate
                    inspectGroup gw cfg cc gid >>= \case
                        LinkReady OrdinaryGroup role current | role == prior && current == uri -> pure ()
                        _ -> groupUnavailable
            sendGuardedGroupCmd cc gid authorize (APIGroupLinkMemberRole gid expected) >>= \case
                Right (CRGroupLink User{userId} current updated@GroupLink{acceptMemberRole})
                    | userId == uid && acceptMemberRole == expected && managedGroup cfg current
                    , localURI (invitationServerAllowed cfg) cfg gid current updated == Just uri ->
                        pure ()
                _ -> reject "Link role update unconfirmed. Inspect the group before retrying."
        _ -> groupUnavailable
    void $ readLink gw cfg cc gid (Just requested)
    pure "link-available"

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
            revocationTarget cfg cc gid
    validate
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
    | LinkReady ChatKind GroupMemberRole Text
    | LocalConnectionMissing
    | Removed
    | LeftGroup
    | DeletedGroup
    | UnsupportedGroup
    | PolicyViolation
    | StateUnknown
    | GroupAbsent
    deriving (Eq)

stateName :: GroupState -> Text
stateName = \case
    Invited -> "invited"
    InvitationRejected -> "invitation-rejected"
    Joining -> "joining"
    OrdinaryMember -> "member"
    LinkMissing -> "link-missing"
    LinkMissingAfterIssue -> "link-missing-after-issue"
    LinkReady{} -> "link-available"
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

-- Metadata only. Inspection must never provision a listener or expose a URI.
groupLinkInfo :: Gateway -> Int64 -> IO Text
groupLinkInfo gw gid = withGatewayController gw $ \cfg cc -> do
    kind <- checkedGroup cfg cc gid >>= maybe groupUnavailable pure . chatKind
    state <- inspectGroup gw cfg cc gid
    role <- case state of
        LinkReady actual native _ | actual == kind -> either (reject . roleError) (pure . roleName) (roleOfUpstream kind native)
        LinkReady{} -> groupUnavailable
        _ -> pure "unknown"
    let label = if kind == Channel then "channel" else "group"
    pure $ "chat_type=" <> label <> "\nlink_state=" <> stateName state <> "\njoin_role=" <> role

-- Compare the typed state, including the URI and role when present.
-- Reconciliation may create a listener only if it was missing at the
-- prompt. Issuance itself can change the attempt marker before the guard.
groupStateGuard :: Gateway -> Int64 -> IO (IO (), Bool)
groupStateGuard gw gid = withGatewayController gw $ \cfg cc -> do
    let inspect = inspectGroup gw cfg cc gid
    expected <- inspect
    let check = inspect >>= \actual -> unless (actual == expected) groupUnavailable
    pure (check, expected == LinkMissing || expected == LinkMissingAfterIssue)

groupStatus :: Gateway -> Int64 -> IO Text
groupStatus gw gid = withGatewayController gw $ \cfg cc -> stateName <$> inspectGroup gw cfg cc gid

inspectGroup :: Gateway -> Config -> ChatController -> Int64 -> IO GroupState
inspectGroup gw cfg cc gid = do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Left (ChatErrorStore (SEGroupNotFound missing)) | missing == gid -> pure GroupAbsent
        Right (CRGroupInfo User{userId} info@GroupInfo{groupId, membership = GroupMember{memberStatus}})
            | uid == userId && gid == groupId ->
                if chatKind info == Nothing
                    then pure UnsupportedGroup
                    else case memberStatus of
                        GSMemInvited -> invitationPermitted cc uid gid >>= \ok -> pure $ if ok then Invited else PolicyViolation
                        GSMemRejected -> pure InvitationRejected
                        GSMemLeft -> pure LeftGroup
                        GSMemRemoved -> pure Removed
                        GSMemGroupDeleted -> pure DeletedGroup
                        GSMemUnknown -> pure StateUnknown
                        _
                            | linkManager cfg info ->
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

readLink :: Gateway -> Config -> ChatController -> Int64 -> Maybe JoinRole -> IO Text
readLink gw cfg cc gid requested = do
    kind <- checkedGroup cfg cc gid >>= maybe groupUnavailable pure . chatKind
    _ <- either (reject . roleError) pure (joinRole kind requested)
    inspectGroup gw cfg cc gid >>= \case
        LinkReady actualKind role uri | kind == actualKind -> exportVerified gw cfg cc gid requested kind role uri
        _ -> groupUnavailable

exportVerified :: Gateway -> Config -> ChatController -> Int64 -> Maybe JoinRole -> ChatKind -> GroupMemberRole -> Text -> IO Text
exportVerified gw cfg cc gid requested kind role uri = do
    either (reject . roleError) pure $ matchesRole kind requested role
    recordLink (gatewayRegistry gw) GeneratedLink uri
    requireSameLink gw cfg cc gid requested uri
    pure uri

inspectLink :: Config -> ChatController -> Int64 -> Int64 -> IO GroupState
inspectLink cfg = inspectLocalLink (invitationServerAllowed cfg) cfg

inspectLocalLink :: (SMPServer -> Bool) -> Config -> ChatController -> Int64 -> Int64 -> IO GroupState
inspectLocalLink allowed cfg cc uid gid =
    sendChatCmd cc (APIGetGroupLink gid) >>= \case
        Left (ChatErrorStore (SEGroupLinkNotFound info@GroupInfo{groupId}))
            | gid == groupId && managedGroup cfg info -> pure LinkMissing
        Right (CRGroupLink User{userId} info linkInfo@GroupLink{userContactLinkId, groupLinkId, acceptMemberRole, connLinkContact = CCLink storedUri short})
            | userId == uid
            , Just kind <- chatKind info
            , kind == OrdinaryGroup || channelSubscriberRole (config cc) == GRObserver
            , Just uri <- localURI allowed cfg gid info linkInfo -> do
                -- Compare the role, token, active owner and connection in one
                -- snapshot. NULL is Chat's legacy default for ordinary groups.
                rows <- withTransaction (chatStore cc) $ \db ->
                    DB.query
                        db
                        "SELECT l.short_link_contact FROM user_contact_links l JOIN connections c ON c.user_id=l.user_id \
                        \ AND c.user_contact_link_id=l.user_contact_link_id AND c.conn_type='user_contact' AND c.conn_status<>'deleted' \
                        \ JOIN group_members m ON m.group_id=l.group_id AND m.user_id=l.user_id \
                        \ JOIN groups g ON g.user_id=l.user_id AND g.group_id=l.group_id \
                        \ JOIN group_profiles gp ON gp.group_profile_id=g.group_profile_id \
                        \ JOIN users u ON u.user_id=g.user_id AND u.active_user=1 \
                        \ WHERE l.user_id=? AND l.group_id=? AND l.user_contact_link_id=? AND l.group_link_id=? \
                        \ AND COALESCE(l.group_link_member_role,'member')=? AND l.conn_req_contact=? AND g.business_chat IS NULL \
                        \ AND ((g.use_relays=0 AND (gp.group_type IS NULL OR gp.group_type='group')) OR \
                        \ (g.use_relays=1 AND gp.group_type='channel' AND gp.group_link=l.short_link_contact AND l.short_link_data_set=1)) \
                        \ AND g.use_relays=? AND m.member_category='user' AND m.member_role IN ('admin','owner') \
                        \ AND (m.member_restriction IS NULL OR m.member_restriction='unrestricted') \
                        \ AND m.member_status IN ('connected','complete','creator') LIMIT 1"
                        (uid, gid, userContactLinkId, groupLinkId, acceptMemberRole, storedUri, fromEnum (kind == Channel)) ::
                        IO [Only (Maybe ShortLinkContact)]
                pure $ case rows of
                    [Only current] | short == current -> LinkReady kind acceptMemberRole uri
                    _ -> LocalConnectionMissing
            | otherwise -> pure PolicyViolation
        _ -> pure StateUnknown

localURI :: (SMPServer -> Bool) -> Config -> Int64 -> GroupInfo -> GroupLink -> Maybe Text
localURI allowed cfg gid info@GroupInfo{groupId, groupProfile = GroupProfile{publicGroup}} GroupLink{connLinkContact = CCLink uri short, groupLinkId, acceptMemberRole, shortLinkDataSet}
    | gid == groupId && linkManager cfg info && validLink allowed groupLinkId uri =
        case (chatKind info, publicGroup, short) of
            (Just OrdinaryGroup, _, _)
                | acceptMemberRole `elem` [GRMember, GRObserver] ->
                    render (encodeBytes $ simplexConnReqUri uri)
            -- A channel is joined through the published short link. A
            -- regular contact URI would bypass prepared-group handling.
            (Just Channel, Just PublicGroupProfile{groupLink}, Just sl@(CSLContact _ CCTChannel srv _))
                | acceptMemberRole == GRObserver && shortLinkDataSet && sl == groupLink && allowed srv ->
                    render (encodeBytes $ simplexShortLink sl)
            _ -> Nothing
    | otherwise = Nothing
  where
    render = either (const Nothing) Just . decodeUtf8'

-- Only a typed missing-link response permits creation. A recorded attempt
-- requires explicit reconciliation even after a restart.
ensureMissing :: Gateway -> Config -> ChatController -> Int64 -> Bool -> Maybe JoinRole -> IO () -> IO ()
ensureMissing gw cfg cc gid confirmed requested validate =
    inspectGroup gw cfg cc gid >>= \case
        LinkMissing -> issue
        LinkMissingAfterIssue | confirmed -> issue
        _ -> pure ()
  where
    issue = issueMissing gw cfg cc gid requested validate

issueMissing :: Gateway -> Config -> ChatController -> Int64 -> Maybe JoinRole -> IO () -> IO ()
issueMissing gw cfg cc gid requested validate = do
    role <- either (reject . roleError) pure (joinRole OrdinaryGroup requested)
    requireRegistryWritable (gatewayRegistry gw)
    uid <- withScope cfg cc gid
    let authorize = do
            validate
            current <- withScope cfg cc gid
            unless (current == uid) groupUnavailable
            knownGroupQueues cfg cc gid >>= \policy -> unless (policy == QueuesAllowed) groupUnavailable
            inspectLink cfg cc uid gid >>= \case
                LinkMissing -> pure ()
                _ -> groupUnavailable
    authorize
    recordGroupLinkAttempt (gatewayPrefix gw) gid
    timeout 60000000 (sendGuardedGroupCmd cc gid authorize $ APICreateGroupLink gid role) >>= \case
        Just (Right (CRGroupLinkCreated User{userId} info linkInfo@GroupLink{acceptMemberRole}))
            | uid == userId
            , role == acceptMemberRole
            , managedGroup cfg info
            , Just uri <- localURI (invitationServerAllowed cfg) cfg gid info linkInfo ->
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
                            either (const groupUnavailable) (recordLink archive GeneratedLink) (decodeUtf8' $ encodeBytes $ simplexConnReqUri u)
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
    ensureMissing gw cfg cc gid True Nothing validate
    stateName <$> inspectGroup gw cfg cc gid

-- An incoming group invitation can be declined in the official client by
-- deleting its unjoined local group chat. Never issue that command for a
-- joined group: an owner's deletion can send a group-wide deletion notice.
rejectGroup :: Gateway -> Int64 -> IO Text
rejectGroup gw gid = rejectGroupChecked gw gid (pure ())

rejectGroupChecked :: Gateway -> Int64 -> IO () -> IO Text
rejectGroupChecked gw gid validate = withGatewayController gw $ \cfg cc -> do
    uid <- withScope cfg cc gid
    let pendingMember = do
            current <- withScope cfg cc gid
            unless (uid == current) groupUnavailable
            sendChatCmd cc (APIGroupInfo gid) >>= \case
                Right (CRGroupInfo User{userId} GroupInfo{groupId, membership = member@GroupMember{memberStatus = GSMemInvited, memberRole}})
                    | memberRole /= GROwner && uid == userId && gid == groupId -> pure (groupMemberId' member)
                _ -> groupUnavailable
    expected <- pendingMember
    let authorize = validate >> pendingMember >>= \actual -> unless (actual == expected) groupUnavailable
    sendGuardedGroupCmd cc gid authorize (APIDeleteChat (ChatRef CTGroup gid Nothing) (CDMFull False) Nothing) >>= \case
        Right (CRGroupDeletedUser User{userId = owner} GroupInfo{groupId = deleted} _ True)
            | uid == owner && gid == deleted -> pure "rejected"
        _ -> reject "Group rejection unconfirmed. Inspect group status before retrying."

leaveGroup :: Gateway -> Int64 -> IO Text
leaveGroup gw gid = leaveGroupChecked gw gid (pure ())

leaveGroupChecked :: Gateway -> Int64 -> IO () -> IO Text
leaveGroupChecked gw gid validate = withGatewayController gw $ \cfg cc -> do
    uid <- withScope cfg cc gid
    sendChatCmd cc (APIGroupInfo gid) >>= \case
        Right (CRGroupInfo User{userId} GroupInfo{groupId, businessChat = Nothing, useRelays = BoolDef False, membership = GroupMember{memberStatus}})
            | uid == userId && gid == groupId && memberStatus `elem` [GSMemConnected, GSMemComplete, GSMemCreator] ->
                (validate >> sendChatCmd cc (APILeaveGroup gid)) >>= \case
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
                   \ AND use_relays=0 AND business_chat IS NULL AND "
                <> invitationLength
                <> " BETWEEN 1 AND 65536"
            )
            (uid, gid) ::
            IO [Only B.ByteString]
    pure $ case rows of
        [Only encoded] -> case strDecode encoded :: Either String ConnReqInvitation of
            Right (CRInvitationUri _ _) -> True
            Left _ -> False
        _ -> False

-- Manual and automatic joins share authorization, serialization and rate limits.
tryJoin :: Gateway -> Config -> ChatController -> Int64 -> IO () -> IO Bool
tryJoin gw cfg cc gid validate = do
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
                            (validate >> sendChatCmd cc (APIJoinGroup gid MFNone)) >>= \case
                                Right (CRUserAcceptedGroupSent User{userId} GroupInfo{groupId} _) -> pure (uid == userId && gid == groupId)
                                _ -> pure False
                _ -> pure False

acceptGroup :: Gateway -> Int64 -> IO Text
acceptGroup gw gid = acceptGroupChecked gw gid (pure ())

acceptGroupChecked :: Gateway -> Int64 -> IO () -> IO Text
acceptGroupChecked gw gid validate = withGatewayController gw $ \cfg cc -> do
    accepted <- timeout 60000000 $ tryJoin gw cfg cc gid validate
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
                        [gid] -> void (timeout 60000000 $ tryJoin gw cfg cc gid (pure ())) >> pure gid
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
                    let provision = withGatewayController gw $ \cfg cc -> ensureMissing gw cfg cc gid False Nothing (pure ())
                    provision `catch` \(AdminError _) -> pure ()
                    threadDelay (max 1000000 ((60000000 + limit - 1) `div` limit))
            )
            ids
        case reverse ids of
            next : _ | length ids == 32 -> threadDelay 1000000 >> sweep limit next
            _ -> void (timeout 30000000 $ atomically $ takeTMVar wake) >> threadDelay 1000000 >> sweep limit 0
