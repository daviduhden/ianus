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
{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module GatewaySpec (runGatewayTests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (concurrently, concurrently_)
import Control.Exception (throwIO, try)
import Control.Monad (forM_, unless, void, when)
import Control.Monad.Reader (runReaderT)
import Data.ByteString qualified as B
import Data.ByteString.Short qualified as SB
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Int (Int64)
import Data.List (find, sort)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Ianus.Config
import Ianus.Contact (gatewayRegistry, gatewaySession, requirePrivateLink)
import Ianus.Control (authorizedRequest)
import Ianus.Database (Only (..), postgres)
import Ianus.Group (groupInvitationLinkAs, groupLinkInfo, groupPermissions, revocationGuard, revokeGroupChecked, setLinkRoleChecked)
import Ianus.GroupQueues (QueuePolicy (..), knownGroupQueues)
import Ianus.InvitationRole (JoinRole (..), RoleError (DifferentRole), roleError)
import Ianus.LinkRegistry (LinkKind (..), recordLink, recordNewLink, registryStatus, requireRegistryWritable)
import Ianus.Personality (phrases)
import Ianus.Protocol (Command (OperatorAdd, OperatorRemove))
import Ianus.Public.Bot (operatorCommand)
import Ianus.Public.Catalog (directHelp, groupHelp)
import Ianus.Public.Language (Language (English, SimplifiedChinese))
import Ianus.Public.Session (serialized)
import Ianus.Security (AdminError (..))
import Ianus.Simplex
import Ianus.Storage (addressRevoked, clearRevocation, databasePrefix, recordRevocation)
import Ianus.Upstream (encodeBytes)
import ProfileIntegration (profileIntegration)
import Simplex.Chat.Controller (ChatCommand (APIAddMember, APIConnect, APICreateGroupLink, APIDeleteChat, APIDeleteGroupLink, APIListGroups, APIListMembers, APIMembersRole, APINewGroup, APISendMessages, APISetChatItemTTL, APISetChatTTL, APIShowMyAddress, APIUpdateChatItem, APIUpdateGroupProfile, ListContacts, ShowActiveUser), ChatController (chatStore), ChatDeleteMode (CDMFull), ChatResponse (CRActiveUser, CRChatItemUpdated, CRCmdOk, CRContactsList, CRGroupCreated, CRGroupLinkCreated, CRGroupLinkDeleted, CRGroupMembers, CRGroupUpdated, CRGroupsList, CRMembersRoleUser, CRNewChatItems, CRSentConfirmation, CRSentGroupInvitation, CRSentInvitation, CRUserContactLink), ComposedMessage (ComposedMessage), SendRef (SRDirect, SRGroup), UpdatedMessage (UpdatedMessage))
import Simplex.Chat.Library.Commands (execGuardedChatCommand)
import Simplex.Chat.Messages (ChatRef (ChatRef), ChatType (CTDirect, CTGroup), aChatItemId)
import Simplex.Chat.Protocol (MsgContent (MCText), MsgPriority (MPNormal))
import Simplex.Chat.Store (AddressSettings (AddressSettings, autoReply), UserContactLink (UserContactLink, addressSettings), withTransaction)
import Simplex.Chat.Store.Direct (getDirectChatTTL)
import Simplex.Chat.Store.Messages (getChatItemTTL)
import Simplex.Chat.Types (Group (Group), GroupInfo (GroupInfo, membership), GroupLink (GroupLink, connLinkContact), GroupMember (GroupMember, memberRole), GroupProfile (GroupProfile, groupPreferences), IsContact (contactId'), Profile (Profile, fullName), User (User, profile, userId), fromLocalProfile, groupId', groupMemberId', memberActive)
import Simplex.Chat.Types.Preferences (DirectMessagesGroupPreference (DirectMessagesGroupPreference), GroupFeatureEnabled (FEOn), GroupPreferences (directMessages), emptyGroupPrefs)
import Simplex.Chat.Types.Shared (GroupMemberRole (GRAdmin, GRMember, GRObserver))
import Simplex.Messaging.Agent.Protocol (ACreatedConnLink (ACCL), ConnReqUriData (crSmpQueues), ConnectionMode (CMInvitation), ConnectionRequestUri (CRInvitationUri), CreatedConnLink (CCLink), SConnectionMode (SCMContact, SCMInvitation), SMPQueue (qServer), simplexConnReqUri)
import Simplex.Messaging.Agent.Store.DB qualified as DB
import Simplex.Messaging.Crypto (KeyHash (..))
import Simplex.Messaging.Encoding.String (strDecode)
import Simplex.Messaging.Protocol (ProtoServerWithAuth (..), ProtocolServer (keyHash))
import System.Directory (doesPathExist, removeFile)
import System.FilePath ((</>))
#if defined(dbPostgres)
import Control.Exception (bracket)
import Database.PostgreSQL.Simple qualified as PG
import Data.ByteString.Char8 qualified as BC
import Data.List (isPrefixOf, stripPrefix)
import System.Environment (getEnvironment, lookupEnv)
#else
import Database.SQLite.Simple qualified as SQL
import System.Directory (copyFile)
import System.IO (IOMode (ReadMode), withBinaryFile)
#endif
import System.Timeout (timeout)

-- The test driver requires numeric loopback relays and creates a fresh private
-- directory. Never point these clients at the deployment's database prefix.
runGatewayTests :: Config -> FilePath -> IO ()
runGatewayTests example root = do
    key <- fixtureCredential example
    let welcome = "Ianus fixture welcome."
        offlineSource = "Source archive unavailable.\nhttps://github.com/daviduhden/ianus" :: Text
        -- Keep the operator's relay and encryption settings. The scenarios
        -- own admission policy and must also work with a direct-only TOML.
        config =
            example
                { cfgStorageDirectory = root
                , cfgRequireExistingIdentity = False
                , -- Never resolve deployment links-key in a disposable fixture.
                  cfgEncryptLinks = False
                , cfgSourceEnabled = False
                , cfgRemoteEnabled = False
                , cfgBotLanguage = English
                , cfgMemberLimit = 2
                , cfgRetentionSeconds = 3600
                , cfgWelcomeMessage = welcome
                , cfgAutoAccept = True
                , cfgGroupEnabled = False
                , cfgGroupAutoAccept = False
                , cfgGroupId = Nothing
                , cfgMaxGroups = 10
                , cfgMaxPendingGroupInvitations = 8
                , cfgMaxGroupConnections = 256
                , cfgMaxContacts = 10
                , cfgMaxPendingRequests = 8
                , cfgRequestsPerMinute = 1
                , cfgPublicPerConversation = 3
                , cfgLinkRegistryMaxBytes = 16777216
                }
        prefix = databasePrefix root
        server :: Config -> (Gateway -> IO a) -> IO a
        server cfg use = do
            revoked <- addressRevoked root
            withGateway cfg prefix key (not revoked) use
        peer :: Text -> FilePath -> (User -> ChatController -> IO a) -> IO a
        peer name peerPrefix use = withClient (config{cfgDisplayName = name}) (root </> peerPrefix) key use
    unless postgres $ do
        let tryStart cfg = expectRegistryFailure "identity preflight" $ server cfg (const $ pure ())
            noArchive = do
                present <- mapM (doesPathExist . (linkRegistryPath config <>)) ["", ".established"]
                check "preflight cannot create a registry" (not $ or present)
        tryStart config{cfgRequireExistingIdentity = True}
        noArchive
        forM_ [".postgres", "_chat.db"] $ \suffix -> do
            B.writeFile (prefix <> suffix) "fixture"
            tryStart config
            noArchive
            removeFile (prefix <> suffix)
    -- Provision the invitation outside the gateway. Reopening this prefix
    -- must distinguish an existing group identity from a fresh direct account.
    (fixtureGroup, expectedGroupLink) <- peer "ImportedGroupAccount" "imported-group" $ \User{userId = peerUid} cc -> do
        let group = GroupProfile "PrivateFixture" "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
        sendChatCmd cc (APINewGroup peerUid False group) >>= \case
            Right (CRGroupCreated _ info) -> do
                let gid = groupId' info
                sendChatCmd cc (APICreateGroupLink gid GRMember) >>= \case
                    Right (CRGroupLinkCreated _ _ GroupLink{connLinkContact = CCLink uri _}) -> do
                        -- Simulate a pre-role listener in this disposable store.
                        -- Chat reads NULL as Member. Reopening must keep the URI.
                        withTransaction (chatStore cc) $ \db ->
                            DB.execute db "UPDATE user_contact_links SET group_link_member_role=NULL WHERE user_id=? AND group_id=?" (peerUid, gid)
                        pure (gid, encodeBytes $ simplexConnReqUri uri)
                    _ -> fail "Could not provision the disposable group link."
            _ -> fail "Could not create the disposable restored-group fixture."
    groupResult <- try (withGateway config (root </> "imported-group") key True (const $ pure ())) :: IO (Either AdminError ())
    case groupResult of
        Left (AdminError why) ->
            check "restored group creator rejected before subscription" $
                why == "Restored account has group memberships or connections. Use a dedicated direct-contact identity."
        Right () -> fail "Restored group creator started as a direct gateway."
    let groupCfg = config{cfgStorageDirectory = root </> "imported-registry", cfgGroupEnabled = True, cfgGroupId = Just fixtureGroup}
        readFixtureLink = withGateway groupCfg (root </> "imported-group") key True groupInvitationLink
    exported <- readFixtureLink
    check "group export returned the original owner-provisioned URI" (encodeUtf8 exported == expectedGroupLink)
    check "group export remains stable across restart" . (== exported) =<< readFixtureLink
    let automatic = config{cfgRequestsPerMinute = 30, cfgMemberLimit = 8, cfgPublicPerConversation = 12, cfgStorageDirectory = root </> "automatic-registry", cfgGroupEnabled = True, cfgGroupAutoAccept = True}
        botPrefix = root </> "automatic-group-bot"
        runAutomatic :: (Gateway -> IO a) -> IO a
        runAutomatic action = withGateway automatic botPrefix key True action
    peer "InvitingOwner" "inviting-owner" $ \owner@User{userId = ownerId} cc -> do
        (gid, botMember, localId, issued, ownerContact) <- runAutomatic $ \gw -> do
            withGatewayController gw $ \_ bot ->
                sendChatCmd bot ShowActiveUser >>= \case
                    Right (CRActiveUser User{userId = botId}) ->
                        sendChatCmd bot (APIShowMyAddress botId) >>= \case
                            Right (CRUserContactLink User{userId = ownerOfAddress} UserContactLink{addressSettings = AddressSettings{autoReply = Nothing}}) ->
                                check "group bootstrap address belongs to the active bot" (ownerOfAddress == botId)
                            _ -> fail "Group bootstrap address inherited the direct-mode welcome message."
                    _ -> fail "Cannot inspect the group bootstrap identity."
            address <- requiredAddress gw
            request address owner cc
            eventually "bot established contact with inviting owner" $ (== 1) . length <$> listContacts gw
            eventually "owner established contact with bot" $
                sendChatCmd cc ListContacts >>= \case
                    Right (CRContactsList _ [_]) -> pure True
                    _ -> pure False
            target <- onlyContactId cc
            let group = GroupProfile "PrivateAdminFixture" "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
            gid <-
                sendChatCmd cc (APINewGroup ownerId False group) >>= \case
                    Right (CRGroupCreated _ info) -> pure $ groupId' info
                    _ -> fail "Could not create the inviter's group."
            botMember <-
                sendChatCmd cc (APIAddMember gid target GRMember) >>= \case
                    Right (CRSentGroupInvitation _ _ _ member) -> pure $ groupMemberId' member
                    _ -> fail "Could not invite the bot as an ordinary member."
            let joinedGroup = withGatewayController gw $ \_ bot ->
                    sendChatCmd bot ShowActiveUser >>= \case
                        Right (CRActiveUser User{userId = botId}) ->
                            sendChatCmd bot (APIListGroups botId Nothing Nothing) >>= \case
                                Right (CRGroupsList _ [info@GroupInfo{membership = member@GroupMember{memberRole = GRMember}}])
                                    | memberActive member -> pure $ Just (groupId' info)
                                _ -> pure Nothing
                        _ -> pure Nothing
            eventually "ordinary member invitation was accepted" $ (/= Nothing) <$> joinedGroup
            localId <- joinedGroup >>= maybe (fail "Joined group disappeared.") pure
            -- The DM preference defaults to off. The requester is the owner,
            -- while the bot still has an ordinary membership.
            withGatewayController gw $ \_ bot -> onlyContactId bot >>= requirePrivateLink gw
            check "ordinary member cannot list groups for export" . null =<< listInvitationGroups gw 0
            check "ordinary member status is distinct from a missing link" . (== "member") =<< groupStatus gw localId
            expectExportDenied gw localId
            eventually "owner confirmed the bot is an active group member" $
                sendChatCmd cc (APIListMembers gid) >>= \case
                    Right (CRGroupMembers _ (Group _ members)) ->
                        pure $ any (\m -> groupMemberId' m == botMember && memberActive m) members
                    _ -> pure False
            changeRole cc gid botMember GRAdmin
            eventually "promoted administrator provisioned its group link" $ do
                result <- try (groupInvitationLinkFor gw localId) :: IO (Either AdminError Text)
                pure $ either (const False) (not . B.null . encodeUtf8) result
            withGatewayController gw $ \cfg bot -> do
                let rekey (ProtoServerWithAuth srv auth) =
                        let original = keyHash srv
                            fixturePin n = KeyHash $ SB.toShort $ B.replicate 32 n
                            alternate = fixturePin (if original == fixturePin 0 then 1 else 0)
                         in ProtoServerWithAuth (srv{keyHash = alternate}) auth
                    changed = cfg{cfgSmp = fmap rekey (cfgSmp cfg)}
                check "local group topology agrees with the private relay" . (== QueuesAllowed) =<< knownGroupQueues cfg bot localId
                check "a changed pin suspends the same local group topology" . (== QueuesUnauthorized) =<< knownGroupQueues changed bot localId
            check "reconcile observed the stored link" . (== "link-available") =<< reconcileGroup gw localId
            link <- groupInvitationLink gw
            concurrentLinks <- concurrently (groupInvitationLinkFor gw localId) (groupInvitationLinkFor gw localId)
            check "concurrent readers reuse the same listener" $ concurrentLinks == (link, link)
            sendChatCmd cc (APISendMessages (SRGroup gid Nothing False) False Nothing False (ComposedMessage Nothing Nothing (MCText "/link") mempty MPNormal :| [])) >>= \case
                Right CRNewChatItems{} -> pure ()
                _ -> fail "Could not request the group link."
            eventually "group command returns its own current link" $ withTransaction (chatStore cc) $ \db -> do
                hits <- DB.query db "SELECT 1 FROM chat_items WHERE user_id=? AND group_id=? AND item_sent=0 AND item_text=? LIMIT 1" (ownerId, gid, link) :: IO [Only Int]
                pure (hits == [Only 1])
            peer "OrdinaryLinkRequester" "ordinary-link-member" $ \ordinary@User{userId = ordinaryId} participant -> do
                request link ordinary participant
                let memberGroup =
                        sendChatCmd participant (APIListGroups ordinaryId Nothing Nothing) >>= \case
                            Right (CRGroupsList _ [info@GroupInfo{membership = m@GroupMember{memberRole = GRMember}}]) | memberActive m -> pure (Just $ groupId' info)
                            _ -> pure Nothing
                eventually "new participant joined with ordinary member role" $ (/= Nothing) <$> memberGroup
                memberGid <- memberGroup >>= maybe (fail "Ordinary group membership disappeared.") pure
                eventually "joined participant has policy-compliant queues" $
                    withGatewayController gw $
                        \cfg bot -> (== QueuesAllowed) <$> knownGroupQueues cfg bot localId
                let incoming = withTransaction (chatStore participant) $ \db ->
                        DB.query db "SELECT COUNT(*) FROM chat_items WHERE user_id=? AND group_id=? AND item_sent=0 AND item_text=?" (ordinaryId, memberGid, link) :: IO [Only Int]
                let otherText = withTransaction (chatStore participant) $ \db ->
                        DB.query db "SELECT COUNT(*) FROM chat_items WHERE user_id=? AND group_id=? AND item_sent=0 AND msg_content_tag='text' AND item_text<>?" (ordinaryId, memberGid, link) :: IO [Only Int]
                before <- incoming
                baseline <- otherText
                let posted text = withTransaction (chatStore participant) $ \db -> do
                        hits <- DB.query db "SELECT 1 FROM chat_items WHERE user_id=? AND group_id=? AND item_sent=0 AND item_text=? LIMIT 1" (ordinaryId, memberGid, text :: Text) :: IO [Only Int]
                        pure (hits == [Only 1])
                    post body =
                        sendChatCmd participant (APISendMessages (SRGroup memberGid Nothing False) False Nothing False (ComposedMessage Nothing Nothing (MCText body) mempty MPNormal :| [])) >>= \case
                            Right CRNewChatItems{} -> pure ()
                            _ -> fail "Ordinary member could not post the group command."
                forM_ ["!address", "!help", "!group commands", "!source", "/link"] post
                eventually "short group help is available" $ posted (groupHelp English "help")
                eventually "ordinary member received a fresh group reply" $ do
                    after <- incoming
                    pure $ case (before, after) of
                        ([Only old], [Only new]) -> new == old + 1
                        _ -> False
                afterHelp <- otherText
                check "only the requested help, no restricted address or source failure" $ case (baseline, afterHelp) of
                    ([Only old], [Only new]) -> new == old + 1
                    _ -> False
                check "DM policy blocks even an owner's address request" . T.isInfixOf "address=off" =<< groupPermissions gw localId
                let prefs = emptyGroupPrefs{directMessages = Just $ DirectMessagesGroupPreference FEOn Nothing}
                sendChatCmd cc (APIUpdateGroupProfile gid group{groupPreferences = Just prefs}) >>= \case
                    Right CRGroupUpdated{} -> pure ()
                    _ -> fail "Could not open group DMs."
                eventually "bot observed the new audience policy" $ T.isInfixOf "address=on" <$> groupPermissions gw localId
                post "/address"
                eventually "address matches the existing permanent contact" $ posted address
            -- The protocol ID, not the bot's profile name, identifies the
            -- target. Use an arbitrary sender-local label in this message.
            let mention body =
                    sendChatCmd
                        cc
                        ( APISendMessages
                            (SRGroup gid Nothing False)
                            False
                            Nothing
                            False
                            (ComposedMessage Nothing Nothing (MCText body) (Map.singleton "Porta" botMember) MPNormal :| [])
                        )
                        >>= \case
                            Right CRNewChatItems{} -> pure ()
                            _ -> fail "Could not send a native mention."
                recentReplies = withTransaction (chatStore cc) $ \db ->
                    DB.query db "SELECT item_text FROM chat_items WHERE user_id=? AND group_id=? AND item_sent=0 AND msg_content_tag='text' ORDER BY chat_item_id DESC LIMIT 12" (ownerId, gid) :: IO [Only Text]
            mention "@Porta /version"
            eventually "directed command has priority over conversation" $
                elem (Only $ groupHelp English "version") <$> recentReplies
            mention "@Porta salve"
            eventually "a conversational mention produces a signed catalog entry" $ do
                replies <- recentReplies
                pure $ any (\line -> Only ("*" <> line <> "*\n\n— IANUS") `elem` replies) phrases
            void $ reconcileGroup gw localId
            check "repeated reconciliation preserved the capability" . (== link) =<< groupInvitationLinkFor gw localId
            pure (gid, botMember, localId, link, target)
        runAutomatic $ \gw -> do
            check "the automatic administrator link survived restart" . (== issued) =<< groupInvitationLinkFor gw localId
            withGatewayController gw $ \_ bot ->
                sendChatCmd bot (APIDeleteGroupLink localId) >>= \case
                    Right CRGroupLinkDeleted{} -> pure ()
                    _ -> fail "Could not revoke the disposable group link."
            check "missing recorded link requires explicit reconciliation" . (== "link-missing-after-issue") =<< groupStatus gw localId
            expectExportDenied gw localId
        runAutomatic $ \gw -> do
            check "restart preserved evidence of external revocation" . (== "link-missing-after-issue") =<< groupStatus gw localId
            check "explicit reconciliation issued a replacement" . (== "link-available") =<< reconcileGroup gw localId
            replacement <- groupInvitationLinkFor gw localId
            check "the revoked capability was not returned" (replacement /= issued)
            let fetch role = try (groupInvitationLinkAs gw localId role) :: IO (Either AdminError Text)
            (ordinary, observer) <- concurrently (fetch MemberRole) (fetch ObserverRole)
            check "concurrent reads cannot change a listener" $ case (ordinary, observer) of
                (Right uri, Left (AdminError why)) -> uri == replacement && why == roleError DifferentRole
                _ -> False
            void $ setLinkRoleChecked gw localId ObserverRole (pure ())
            expectRoleMismatch gw localId
            check "an explicit role change preserves the URI" . (== replacement) =<< groupInvitationLinkAs gw localId ObserverRole
        runAutomatic $ \gw -> do
            expectRoleMismatch gw localId
            restored <- groupInvitationLinkAs gw localId ObserverRole
            void $ setLinkRoleChecked gw localId ObserverRole (pure ())
            check "observer metadata without bearer" . (== "chat_type=group\nlink_state=link-available\njoin_role=observer") =<< groupLinkInfo gw localId
            check "restart and repeated configuration preserve Observer" . (== restored) =<< groupInvitationLinkAs gw localId ObserverRole
            peer "ObserverLinkRequester" "observer-link-member" $ \reader@User{userId = readerId} client -> do
                request restored reader client
                eventually "new participant joined with read-only privileges" $
                    sendChatCmd client (APIListGroups readerId Nothing Nothing) >>= \case
                        Right (CRGroupsList _ [GroupInfo{membership = m@GroupMember{memberRole = GRObserver}}]) -> pure (memberActive m)
                        _ -> pure False
        -- One listener fits, but including the joined members exceeds this
        -- budget. Export remains denied while explicit revocation can proceed.
        withGateway (automatic{cfgMaxGroupConnections = 1}) botPrefix key True $ \gw -> do
            expectExportDenied gw localId
            guardListener <- revocationGuard gw localId
            check "listener-only revocation" . (== "revoked") =<< revokeGroupChecked gw localId guardListener
            expectRegistryFailure "stale listener confirmation" guardListener
            expectExportDenied gw localId
        runAutomatic $ \gw -> do
            check "operator revocation suppresses automatic replacement" . (== "link-missing-after-issue") =<< groupStatus gw localId
            void $ reconcileGroup gw localId
            changeRole cc gid botMember GRMember
            eventually "demotion removed the group from the bot's eligible list" $ null <$> listInvitationGroups gw 0
            expectExportDenied gw localId
            refused <- try (rejectGroup gw localId) :: IO (Either AdminError Text)
            check "invitation rejection refused to delete an active group" $ either (const True) (const False) refused
            check "confirmed leave returned the upstream outcome" . (== "left") =<< leaveGroup gw localId
            check "left group remains visible as a terminal state" . (== "left") =<< groupStatus gw localId
            expectExportDenied gw localId
        let manual = automatic{cfgGroupAutoAccept = False}
        withGateway manual botPrefix key True $ \gw -> do
            let invite name = do
                    let fixtureProfile = GroupProfile name "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
                    sent <-
                        sendChatCmd cc (APINewGroup ownerId False fixtureProfile) >>= \case
                            Right (CRGroupCreated _ info) -> sendChatCmd cc (APIAddMember (groupId' info) ownerContact GRMember)
                            _ -> fail "Could not create manual admission fixture."
                    case sent of
                        Right CRSentGroupInvitation{} -> pure ()
                        _ -> fail "Could not invite manual admission fixture."
                    eventually "manual invitation remains pending" $ (== 1) . length <$> pendingGroups gw 0
                    pendingGroups gw 0 >>= \case
                        [ident] -> pure ident
                        _ -> fail "Expected one pending invitation."
            first <- invite "DeclineFixture"
            -- Simulate a stale observation at the last possible guard.
            -- A refusal must run before any local deletion side effects.
            called <- newIORef False
            let destination = ChatRef CTGroup first Nothing
                decline = APIDeleteChat destination (CDMFull False) Nothing
                changed = writeIORef called True >> throwIO (AdminError "Membership changed.")
            forM_ [ChatRef CTDirect first Nothing, ChatRef CTGroup (first + 1) Nothing] $ \other -> do
                rejected <- withGatewayController gw $ \_ controller ->
                    runReaderT (execGuardedChatCommand other changed decline) controller
                check "wrong destination rejected" $ either (const True) (const False) rejected
                check "wrong destination never entered the guard" . not =<< readIORef called
            refusal <- try $ withGatewayController gw $ \_ controller ->
                runReaderT (execGuardedChatCommand destination changed decline) controller
            readIORef called >>= check "controller entered the final invitation guard"
            check "guard prevented deletion" $ case refusal of
                Left (AdminError _) -> True
                Right (Left _) -> True
                Right (Right _) -> False
            check "refused deletion preserved the invitation" . (== "invited") =<< groupStatus gw first
            check "decline applied to the pending group" . (== "rejected") =<< rejectGroup gw first
            check "official decline removed the local invitation" . (== "absent") =<< groupStatus gw first
            replay <- try (rejectGroup gw first) :: IO (Either AdminError Text)
            check "a deleted invitation cannot be rejected twice" $ either (const True) (const False) replay
            second <- invite "AcceptFixture"
            check "manual join authorized the private relay" . (== "joining") =<< acceptGroup gw second
            eventually "manual join reached active member state" $ (== "member") <$> groupStatus gw second
    initGroup <- peer "InitOwner" "init-only" $ \User{userId = ownerId} cc -> do
        let group = GroupProfile "InitOnlyFixture" "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
        sendChatCmd cc (APINewGroup ownerId False group) >>= \case
            Right (CRGroupCreated _ info) -> pure $ groupId' info
            _ -> fail "Could not create the initialization-only fixture."
    withGatewayOperation InitializeGateway (automatic{cfgStorageDirectory = root </> "init-registry"}) (root </> "init-only") key True $ \gw ->
        check "initialization preserved the unissued group link" . (== "link-missing") =<< groupStatus gw initGroup
    (original, enrolled) <- server config $ \gw -> do
        when postgres $ do
            concurrent <- try (withClient config prefix key (\_ _ -> pure ())) :: IO (Either AdminError ())
            check "PostgreSQL session lock excludes another controller" $ case concurrent of
                Left (AdminError why) -> why == "PostgreSQL identity already in use."
                Right () -> False
        address <- requiredAddress gw
        let registry = gatewayRegistry gw
        before <- registryStatus registry
        recordLink registry ContactLink address
        check "contact replay does not consume quota" . (== before) =<< registryStatus registry
        expectRegistryFailure "cross-kind reuse" $ recordLink registry GeneratedLink address
        recordNewLink registry "disposable-once"
        requireRegistryWritable registry
        let connect name peerPrefix chatTTL = peer name peerPrefix $ \user@User{userId = uid} cc -> do
                request address user cc
                eventuallyWithin 150000000 "both clients accepted across the rolling rate window" $ (== ["IanusPeerA", "IanusPeerB"]) . sort . map snd <$> listContacts gw
                eventually "configured welcome received by the peer" $ withTransaction (chatStore cc) $ \db -> do
                    hits <-
                        DB.query
                            db
                            "SELECT 1 FROM chat_items WHERE user_id = ? AND contact_id IS NOT NULL AND item_sent = 0 AND item_text = ? LIMIT 1"
                            (uid, welcome) ::
                            IO [Only Int]
                    pure (hits == [Only 1])
                contactId <- onlyContactId cc
                expectOk =<< sendChatCmd cc (APISetChatTTL uid (ChatRef CTDirect contactId Nothing) (Just chatTTL))
                expectOk =<< sendChatCmd cc (APISetChatItemTTL uid 1800)
        concurrently_ (connect "IanusPeerA" "peer-a" 0) (connect "IanusPeerB" "peer-b" 300)
        profileIntegration config gw
        contacts <- sort <$> listContacts gw
        let exchange name peerPrefix inbound outbound otherInbound otherOutbound =
                peer name peerPrefix $ \User{userId = peerUid} cc -> do
                    ident <- case [n | (n, label) <- contacts, label == name] of
                        [n] -> pure n
                        _ -> fail "Expected an unambiguous active contact."
                    check "contact lookup preserved its ID" . (== (ident, name)) =<< showContact gw ident
                    peerTarget <- onlyContactId cc
                    sendChatCmd
                        cc
                        ( APISendMessages
                            (SRDirect peerTarget)
                            False
                            Nothing
                            False
                            (ComposedMessage Nothing Nothing (MCText inbound) mempty MPNormal :| [])
                        )
                        >>= \case
                            Right CRNewChatItems{} -> pure ()
                            _ -> fail "Could not send inbound fixture text."
                    eventually "gateway received selected peer text" $ do
                        texts <- map snd <$> recentDirectText gw ident
                        pure $ inbound `elem` texts
                    sendDirectText gw ident outbound
                    let received body = withTransaction (chatStore cc) $ \db -> do
                            hits <-
                                DB.query
                                    db
                                    "SELECT COUNT(*) FROM chat_items WHERE user_id=? AND contact_id=? AND item_sent=0 AND item_text=?"
                                    (peerUid, peerTarget, body) ::
                                    IO [Only Int]
                            pure hits
                    eventually "direct reply reached the selected peer" $ (== [Only 1]) <$> received outbound
                    check "the welcome was stored exactly once" . (== [Only 1]) =<< received welcome
                    pure (ident, name, peerPrefix, otherInbound, otherOutbound)
            isolated (ident, name, peerPrefix, otherInbound, otherOutbound) = do
                texts <- map snd <$> recentDirectText gw ident
                check "direct history excludes other peer text" $ otherInbound `notElem` texts
                peer name peerPrefix $ \User{userId = peerUid} cc -> do
                    hits <- withTransaction (chatStore cc) $ \db ->
                        DB.query
                            db
                            "SELECT 1 FROM chat_items WHERE user_id=? AND item_sent=0 AND item_text=? LIMIT 1"
                            (peerUid, otherOutbound) ::
                            IO [Only Int]
                    check "other peer's reply never entered this conversation" $ null hits
        a <- exchange "IanusPeerA" "peer-a" "inbound-A" "reply-A" "inbound-B" ("reply-B" :: Text)
        b <- exchange "IanusPeerB" "peer-b" "inbound-B" "reply-B" "inbound-A" ("reply-A" :: Text)
        mapM_ isolated [a, b]
        case contacts of
            [(firstId, _), second] -> check "contact cursor excludes previous rows" . (== [second]) =<< listContactPage gw firstId
            _ -> fail "Expected two connected clients."
        pure (address, contacts)
    let chatCfg = config{cfgRequestsPerMinute = 20, cfgPublicPerConversation = 12, cfgRemoteEnabled = True}
    server chatCfg $ \gw -> do
        peer "IanusPeerA" "peer-a" $ \User{userId = peerUid} cc -> do
            target <- onlyContactId cc
            let post quote body =
                    sendChatCmd cc (APISendMessages (SRDirect target) False Nothing False (ComposedMessage Nothing quote (MCText body) mempty MPNormal :| [])) >>= \case
                        Right (CRNewChatItems _ [item]) -> pure (aChatItemId item)
                        _ -> fail "Could not post a public-command fixture."
            let receivedReply expected = withTransaction (chatStore cc) $ \db -> do
                    rows <- DB.query db "SELECT 1 FROM chat_items WHERE user_id=? AND contact_id=? AND item_sent=0 AND item_text=? LIMIT 1" (peerUid, target, expected :: Text) :: IO [Only Int]
                    pure $ rows == [Only 1]
                changeGrant cmd = serialized (gatewaySession gw) $ authorizedRequest cmd (pure ()) (operatorCommand chatCfg gw)
            pingId <- post Nothing "/ping"
            eventually "Pong quotes this peer's command" $ withTransaction (chatStore cc) $ \db -> do
                hits <- DB.query db "SELECT 1 FROM chat_items reply JOIN chat_items request ON request.user_id=reply.user_id AND request.contact_id=reply.contact_id AND request.shared_msg_id=reply.quoted_shared_msg_id WHERE reply.user_id=? AND reply.contact_id=? AND reply.item_sent=0 AND reply.item_text='Pong' AND request.chat_item_id=? AND request.item_sent=1 LIMIT 1" (peerUid, target, pingId) :: IO [Only Int]
                pure (hits == [Only 1])
            void $ post Nothing "!address"
            eventually "private contact receives the existing permanent address" (receivedReply original)
            void $ post Nothing "/source"
            eventually "disabled source downloads stay offline" (receivedReply offlineSource)
            void $ post Nothing "/help"
            eventually "private getting started guide" (receivedReply $ directHelp English [] "")
            forM_
                [ ("!language es", "Español (España)")
                , ("!language ru", "Русский")
                , ("!language zh", "简体中文")
                , ("/info", directHelp SimplifiedChinese [] "info")
                , ("!language en", "English (US)")
                ]
                $ \(requestText, expectedReply) -> do
                    void $ post Nothing requestText
                    eventually "direct chat language selection" (receivedReply expectedReply)
            cid <-
                listContacts gw >>= \rows -> case [n | (n, name) <- rows, name == "IanusPeerA"] of
                    [n] -> pure n
                    _ -> fail "No unique disposable operator."
            void $ changeGrant (OperatorAdd cid "status.read")
            threadDelay 1100000
            void $ post Nothing "!admin permissions"
            eventually "the grant is scoped to the current connection" (receivedReply "status.read")
            void $ changeGrant (OperatorRemove cid)
            void $ post Nothing "!admin permissions"
            eventually "revocation removes private commands" (receivedReply "Command unavailable. Send /'help commands'.")
            draft <- post Nothing "edit this fixture"
            void $ post (Just draft) "!invite"
            sendChatCmd cc (APIUpdateChatItem (ChatRef CTDirect target Nothing) draft False False (UpdatedMessage (MCText "!invite") mempty MPNormal)) >>= \case
                Right CRChatItemUpdated{} -> pure ()
                _ -> fail "Could not edit the private command fixture."
            eventually "both ineligible command forms reached the bot" $
                withGatewayController gw $ \_ bot -> withTransaction (chatStore bot) $ \db -> do
                    observed <- DB.query_ db "SELECT COUNT(*) FROM chat_items WHERE contact_id IS NOT NULL AND item_sent=0 AND item_text='!invite' AND (quoted_content IS NOT NULL OR item_edited=1)" :: IO [Only Int]
                    pure (observed == [Only 2])
            check "quoted and edited commands leave no pending invitations" . null =<< listInvitationPage gw 0
            sendChatCmd cc (APISendMessages (SRDirect target) False Nothing False (ComposedMessage Nothing Nothing (MCText "!invite") mempty MPNormal :| [])) >>= \case
                Right CRNewChatItems{} -> pure ()
                _ -> fail "Could not request a private invitation."
            eventually "contact command returns an invitation on the fixture relay" $ do
                bodies <- withTransaction (chatStore cc) $ \db ->
                    DB.query db "SELECT item_text FROM chat_items WHERE user_id=? AND contact_id=? AND item_sent=0 ORDER BY chat_item_id DESC LIMIT 8" (peerUid, target) :: IO [Only Text]
                case [u | Only body <- bodies, Right u <- [strDecode (encodeUtf8 body)]] of
                    [uri] -> checkInvitationRelay config uri >> pure True
                    _ -> pure False
        reservations <- listInvitationPage gw 0
        case reservations of
            [(ident, "pending")] -> revokeInvitation gw ident
            _ -> fail "Expected one invitation from the public command."
    -- Existing peers can have chat-specific TTL overrides and a stricter
    -- account policy. Reopening must remove the opt-out and keep shorter TTLs.
    let verifyRetention name peerPrefix expected = peer name peerPrefix $ \user cc -> do
            contactId <- onlyContactId cc
            (account, local) <- withTransaction (chatStore cc) $ \db ->
                (,) <$> getChatItemTTL db user <*> getDirectChatTTL db contactId
            check "retained the shorter account policy" (account == 1800)
            check "reconciled the chat-specific retention policy" (local == expected)
    verifyRetention "IanusPeerA" "peer-a" Nothing
    verifyRetention "IanusPeerB" "peer-b" (Just 300)
    let shorter = config{cfgDisplayName = "IanusPeerA", cfgRetentionSeconds = 600}
    withClient shorter (root </> "peer-a") key $ \user cc -> do
        account <- withTransaction (chatStore cc) $ \db -> getChatItemTTL db user
        check "configured retention ceiling applied on restart" (account == 600)
    checkStoreLayout config prefix
    -- A pending request from an unrelated third account survives a full stop.
    server (config{cfgAutoAccept = False}) $ \gw -> do
        expectRegistryFailure "duplicate after restart" $ recordNewLink (gatewayRegistry gw) "disposable-once"
        requireRegistryWritable (gatewayRegistry gw)
        check "address survived restart" . (== original) =<< requiredAddress gw
        check "contact identities survived restart" . (== enrolled) . sort =<< listContacts gw
        peer "IanusPeerC" "peer-c" $ \user cc -> do
            request original user cc
            eventually "third request retained for approval" $ (== 1) <$> pendingCount gw
            check "manual mode kept the two original contacts" . (== enrolled) . sort =<< listContacts gw
    server (config{cfgAutoAccept = False}) $ \gw -> do
        pending <- listPendingPage gw 0
        case pending of
            [(rid, "IanusPeerC")] -> do
                acceptPending gw rid
                eventually "manual acceptance removes pending entry" $ null <$> listPending gw
                contacts <- listContacts gw
                case [n | (n, name) <- contacts, name == "IanusPeerC"] of
                    [n] -> removeContact gw n
                    _ -> fail "Manually accepted peer was missing."
                stale <- try (acceptPending gw rid) :: IO (Either AdminError ())
                check "accepted request ID cannot be replayed" $ either (const True) (const False) stale
            _ -> fail "Expected one pending request after restart."
        peer "IanusPeerD" "peer-d" $ \user cc -> do
            request original user cc
            eventually "fourth request arrived" $ (== 1) <$> pendingCount gw
            listPending gw >>= \case
                [(rid, "IanusPeerD")] -> rejectPending gw rid
                _ -> fail "Pending recipient mismatch."
            check "manual rejection never added a contact" . (== enrolled) . sort =<< listContacts gw
        peer "IanusPeerE" "peer-e" $ \user cc -> do
            request original user cc
            eventually "pending request carried to capped restart" $ (== 1) <$> pendingCount gw
    -- With the cap set to the current population, the next reconciliation
    -- explicitly rejects the pending request instead of creating another contact.
    server (config{cfgMaxContacts = 2}) $ \gw -> do
        eventually "excess request rejected" $ (== 0) <$> pendingCount gw
        check "contact cap" . (== enrolled) . sort =<< listContacts gw
        revokeAddressWith gw (recordRevocation root)
        addressRevoked root >>= check "revocation intent persisted"
        check "revoked address" . (== Nothing) =<< getAddress gw
    rotated <- server config $ \gw -> do
        check "revoked address stayed absent" . (== Nothing) =<< getAddress gw
        peer "IanusPeerA" "peer-a" $ \User{userId = peerUid} cc -> do
            target <- onlyContactId cc
            sendChatCmd cc (APISendMessages (SRDirect target) False Nothing False (ComposedMessage Nothing Nothing (MCText "/address qr") mempty MPNormal :| [])) >>= \case
                Right CRNewChatItems{} -> pure ()
                _ -> fail "Could not request the revoked address."
            eventually "a revoked address returns no bearer" $ withTransaction (chatStore cc) $ \db -> do
                hits <- DB.query db "SELECT 1 FROM chat_items WHERE user_id=? AND contact_id=? AND item_sent=0 AND item_text='Address unavailable.' LIMIT 1" (peerUid, target) :: IO [Only Int]
                pure (hits == [Only 1])
            check "chat did not republish a revoked address" . (== Nothing) =<< getAddress gw
        fresh <- rotateAddress gw (recordRevocation root) (clearRevocation root)
        addressRevoked root >>= check "published rotation cleared revocation intent" . not
        check "regeneration changed the address" (fresh /= original)
        pure fresh
    -- Keep the exact private loopback endpoints, but simulate an operator
    -- replacing the SMP CA pin. No old queue may be advertised or admitted.
    let previousPins = fmap (keyHash . protoServer) (cfgSmp config)
        candidates = [KeyHash (SB.toShort $ B.replicate 32 n) | n <- [0 .. 32]]
    changedPin <- maybe (fail "Expected an unused fixture pin.") pure (find (`notElem` previousPins) candidates)
    let rekey (ProtoServerWithAuth srv auth) = ProtoServerWithAuth (srv{keyHash = changedPin}) auth
        newName = "Deferred until the relay is authorized"
        observedName gw = withProfileController gw False $ \_ cc ->
            sendChatCmd cc ShowActiveUser >>= \case
                Right (CRActiveUser User{profile = local}) -> case fromLocalProfile local of
                    Profile{fullName = name} -> pure name
                _ -> fail "Cannot inspect the active user."
    server (config{cfgSmp = fmap rekey (cfgSmp config), cfgFullName = newName}) $ \gw -> do
        check "startup deferred profile changes on the suspended address" . (== cfgFullName config) =<< observedName gw
        mutation <- try (withProfileController gw True $ \_ _ -> pure ()) :: IO (Either AdminError ())
        case mutation of
            Left (AdminError why) ->
                check "suspended address blocks live profile mutation" $
                    why == "Permanent address relay is outside the configured SMP policy."
            Right () -> fail "An unauthorized relay was available for profile mutation."
        addressResult <- try (getAddress gw) :: IO (Either AdminError (Maybe Text))
        case addressResult of
            Left (AdminError why) ->
                check "address export diagnosed removed relay" $
                    why == "Permanent address relay is outside the configured SMP policy."
            Right _ -> fail "An unauthorized permanent address was exported or treated as missing."
        decision <- try (acceptPending gw 1) :: IO (Either AdminError ())
        case decision of
            Left (AdminError why) ->
                check "withdrawn relay suspended admissions" $
                    why == "Address is revoked or unavailable."
            Right () -> fail "A request was accepted on a disabled address."
        addressRevoked root >>= check "network policy changes cannot revoke the address" . not
    server (config{cfgFullName = newName}) $ \gw -> do
        check "reauthorization reconciled the configured profile" . (== newName) =<< observedName gw
        check "deferred profile update preserved the address" . (== rotated) =<< requiredAddress gw
    let inviteCfg = config{cfgRequestsPerMinute = 5, cfgMaxPendingRequests = 2}
        refusedInvitation gw reason = do
            result <- try (createInvitation gw) :: IO (Either AdminError Text)
            case result of
                Left (AdminError msg) -> check "expected invitation capacity diagnostic" (msg == reason)
                Right _ -> fail "An invitation exceeded the configured limit."
    (savedFirst, savedSecond, savedLink) <- server inviteCfg $ \gw -> do
        check "regenerated address survived restart" . (== rotated) =<< requiredAddress gw
        check "rotation preserved established contacts" . (== enrolled) . sort =<< listContacts gw
        firstLink <- createInvitation gw
        firstId <-
            listInvitationPage gw 0 >>= \case
                [(ident, "pending")] -> pure ident
                _ -> fail "Expected one outstanding invitation with a public reservation ID."
        invitation <- createInvitation gw
        check "distinct outstanding invitations have distinct links" (firstLink /= invitation)
        secondId <-
            listInvitationPage gw firstId >>= \case
                [(ident, "pending")] -> pure ident
                _ -> fail "The invitation cursor did not isolate the second reservation."
        refusedInvitation gw "The outstanding invitation limit has been reached."
        pure (firstId, secondId, invitation)
    -- The limiter starts fresh, but persisted invitations still reserve slots.
    server (inviteCfg{cfgMaxContacts = length enrolled + 2, cfgMaxPendingRequests = 3}) $ \gw -> do
        check "pending invitations survived restart" . (== [(savedFirst, "pending"), (savedSecond, "pending")]) =<< listInvitationPage gw 0
        refusedInvitation gw "The contact limit has been reached."
        revokeInvitation gw savedFirst
        let staleRevoke ident = do
                result <- try (revokeInvitation gw ident) :: IO (Either AdminError ())
                check "revoking a stale invitation ID failed" $ either (const True) (const False) result
        staleRevoke savedFirst
        check "revocation preserved only the other invitation" . (== [(savedSecond, "pending")]) =<< listInvitationPage gw 0
        peer "IanusInvited" "peer-invited" $ \User{userId = peerUid} cc -> do
            uri <-
                either
                    (const $ fail "Expected a full one-time invitation URI.")
                    pure
                    (strDecode $ encodeUtf8 savedLink)
            checkInvitationRelay config uri
            sendChatCmd cc (APIConnect peerUid False (Just $ ACCL SCMInvitation (CCLink uri Nothing))) >>= \case
                Right CRSentConfirmation{} -> pure ()
                _ -> fail "The independent peer could not join the one-time invitation."
            eventually "invited peer established its direct connection" $ withTransaction (chatStore cc) $ \db -> do
                ready <-
                    DB.query
                        db
                        "SELECT 1 FROM connections WHERE user_id=? AND contact_id IS NOT NULL AND conn_status='ready' LIMIT 1"
                        (Only peerUid) ::
                        IO [Only Int]
                pure (ready == [Only 1])
            eventually "invited peer appeared in the gateway's contact list" $
                elem "IanusInvited" . map snd <$> listContacts gw
            check "connected invitation released its reservation" . null =<< listInvitationPage gw 0
            staleRevoke savedSecond
            listContacts gw >>= \contacts -> case [n | (n, "IanusInvited") <- contacts] of
                [n] -> removeContact gw n
                _ -> fail "Invited peer has no unique contact."
        check "issuing an invitation left the permanent address unchanged" . (== rotated) =<< requiredAddress gw
        -- Remove only the upstream link in the disposable fixture, leaving the
        -- published-address marker intact and no revocation intent on disk.
        revokeAddress gw
    server config $ \gw -> do
        check "missing published address was not silently replaced" . (== Nothing) =<< getAddress gw
        addressRevoked root >>= check "missing published address switched to revoked policy"
        check "recovery preserved existing contacts" . (== enrolled) . sort =<< listContacts gw
    checkArchiveRecovery config root key original
    verifyDamage <- damageFixture prefix
    reopened <- try (server config (const $ pure ())) :: IO (Either AdminError ())
    case reopened of
        Left _ -> pure ()
        Right () -> fail "The gateway silently replaced its established identity."
    verifyDamage

fixtureCredential :: Config -> IO B.ByteString
#if defined(dbPostgres)
fixtureCredential _ = do
    env <- getEnvironment
    unless (all (not . isPrefixOf "PG" . fst) env) $ fail "Clear inherited PG* variables before the disposable cluster test."
    socket <- lookupEnv "IANUS_TEST_PG_SOCKET" >>= maybe (fail "Set IANUS_TEST_PG_SOCKET to a disposable cluster directory.") pure
    case stripPrefix "/tmp/ianus-pg-" socket of
        Just suffix | not (null suffix) && all (\c -> elem c ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-" :: String)) suffix -> pure ()
        _ -> fail "Expected a private /tmp/ianus-pg-* Unix socket directory."
    pure $ BC.pack ("host=" <> socket <> " port=5432 dbname=ianus_test connect_timeout=5")
#else
fixtureCredential config = pure $ if cfgEncrypted config then "disposable-local-test-credential" else B.empty
#endif

checkArchiveRecovery :: Config -> FilePath -> B.ByteString -> Text -> IO ()
#if defined(dbPostgres)
checkArchiveRecovery config root key original = do
    let server cfg = withGateway cfg (databasePrefix root) key False
    server (config{cfgLinkRegistryMaxBytes = 65536}) $ \gw -> do
        let registry = gatewayRegistry gw
        before <- registryStatus registry
        -- Each character takes two UTF-8 bytes. The payload alone exceeds the
        -- 64 KiB limit even though its character count fits.
        expectRegistryFailure "quota overflow" $ recordNewLink registry (T.replicate 32769 "é")
        expectRegistryFailure "suspended registry" $ requireRegistryWritable registry
        recordLink registry ContactLink original
        check "failed writes preserve usage" . (== T.replace "writes=enabled" "writes=suspended" before) =<< registryStatus registry
    let legacy = linkRegistryPath config
    B.writeFile legacy "legacy archive"
    refused <- try (server config (const $ pure ())) :: IO (Either AdminError ())
    check "hybrid upgrade refuses to ignore link history" $ case refused of
        Left (AdminError why) -> "Local SQLite link archive detected." `isPrefixOf` why
        Right () -> False
    check "legacy archive untouched" . (== "legacy archive") =<< B.readFile legacy
    removeFile legacy
#else
checkArchiveRecovery config root key _ = do
    -- A surviving archive is independently sufficient evidence against
    -- first-run identity creation, even when both store markers are absent.
    let missingPrefix = root </> "unmarked-missing-identity"
    remembered <- try (withGateway config missingPrefix key True (const $ pure ())) :: IO (Either AdminError ())
    check "orphaned link history prevents creating an unrelated identity" $ case remembered of
        Left (AdminError why) -> why == "Link history exists for a missing identity. Restore the matching offline backup."
        Right () -> False
    newFiles <- mapM (doesPathExist . (missingPrefix <>)) ["_chat.db", "_agent.db"]
    check "orphaned link history creates no replacement files" (not $ or newFiles)
    check "orphaned link history creates no binding" . not =<< doesPathExist (missingPrefix <> ".postgres")
#endif

expectRegistryFailure :: String -> IO () -> IO ()
expectRegistryFailure label action = do
    result <- try action :: IO (Either AdminError ())
    check label $ either (const True) (const False) result

damageFixture :: FilePath -> IO (IO ())
#if defined(dbPostgres)
damageFixture prefix = do
    let binding = prefix <> ".postgres"
    B.writeFile binding "invalid"
    pure $ check "failed reopen preserved the damaged binding" . (== "invalid") =<< B.readFile binding
#else
damageFixture prefix = do
    let pair = map (prefix <>) ["_chat.db", "_agent.db"]
    mapM_ removeFile pair
    pure $ do
        present <- mapM doesPathExist pair
        check "failed reopen created no replacement stores" (not $ or present)
#endif

checkInvitationRelay :: Config -> ConnectionRequestUri 'CMInvitation -> IO ()
checkInvitationRelay config (CRInvitationUri info _) =
    check "invitation preserves the configured SMP relay and all its aliases" $
        all (\q -> qServer q `elem` fmap protoServer (cfgSmp config)) (crSmpQueues info)

onlyContactId :: ChatController -> IO Int64
onlyContactId cc =
    sendChatCmd cc ListContacts >>= \case
        Right (CRContactsList _ [ct]) -> pure (contactId' ct)
        _ -> fail "Expected one connected gateway."

expectOk :: Either e ChatResponse -> IO ()
expectOk (Right CRCmdOk{}) = pure ()
expectOk _ = fail "Could not set the fixture retention policy."

checkStoreLayout :: Config -> FilePath -> IO ()
#if defined(dbPostgres)
checkStoreLayout config prefix = do
    local <- mapM (doesPathExist . (linkRegistryPath config <>)) ["", ".established", "-wal", "-shm", "-journal"]
    check "PostgreSQL keeps the link registry off the filesystem" (not $ or local)
    check "PostgreSQL binding exists" =<< doesPathExist (prefix <> ".postgres")
    pair <- mapM (doesPathExist . (prefix <>)) ["_chat.db", "_agent.db"]
    check "PostgreSQL did not create local identity databases" (not $ or pair)
    -- Derive all names from the persisted binding. Merely finding three
    -- tables somewhere in this cluster could match a different fixture peer.
    token <- BC.readFile (prefix <> ".postgres")
    let name = "ianus_" <> BC.unpack token
    dsn <- fixtureCredential config
    bracket (PG.connectPostgreSQL dsn) PG.close $ \db -> do
        forM_ [("_chat_schema", "users"), ("_agent_schema", "connections"), ("_links_schema", "links")] $ \(suffix, table) -> do
            rows <- PG.query db
                "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_tables WHERE schemaname=? AND tablename=? AND tableowner=current_user)"
                (name <> suffix, table :: String)
            check ("missing PostgreSQL table in " <> suffix) (rows == [Only True])
#else
checkStoreLayout config prefix = when (cfgEncrypted config) $ checkEncryptedPair prefix

-- Copy the pair together while the gateway is closed. No live credential
-- enters these literal queries. Only the schema read may fail with NOTADB.
checkEncryptedPair :: FilePath -> IO ()
checkEncryptedPair prefix = do
    let pair = [prefix <> "_chat.db", prefix <> "_agent.db"]
    mapM_ snapshot pair
    mapM_ (probe . (<> ".probe")) pair
  where
    snapshot path = do
        checkEncryptedHeader path
        companions <- mapM (doesPathExist . (path <>)) ["-wal", "-journal"]
        check "encrypted snapshot requires cleanly closed stores" (not $ or companions)
        copyFile path (path <> ".probe")
    probe path = do
        let readSchema pragma = SQL.withConnection path $ \db -> do
                applied <- SQL.query_ db pragma :: IO [Only Text]
                check "SQLCipher accepted the fixture key pragma" (applied == [Only "ok"])
                result <- try (SQL.query_ db "SELECT 1 FROM sqlite_schema WHERE type='table' LIMIT 1") :: IO (Either SQL.SQLError [Only Int])
                case result of
                    Right _ -> do
                        pages <- SQL.query_ db "PRAGMA cipher_integrity_check" :: IO [Only Text]
                        structure <- SQL.query_ db "PRAGMA integrity_check" :: IO [Only Text]
                        check "encrypted snapshot passes page and structure checks" (null pages && structure == [Only "ok"])
                    Left _ -> pure ()
                pure result
            valid = do
                result <- readSchema "PRAGMA key = 'disposable-local-test-credential'"
                check "fixture key opens an existing schema" $ case result of
                    Right [Only 1] -> True
                    _ -> False
        valid
        wrong <- readSchema "PRAGMA key = 'different-disposable-credential'"
        check "wrong fixture key rejected while reading schema" $ case wrong of
            Left err -> SQL.sqlError err == SQL.ErrorNotADatabase
            Right _ -> False
        valid

checkEncryptedHeader :: FilePath -> IO ()
checkEncryptedHeader path = withBinaryFile path ReadMode $ \h -> do
    header <- B.hGet h 16
    check "database uses an encrypted header" (B.length header == 16 && header /= "SQLite format 3\NUL")

#endif
-- The member ID is local to the inviter; link export takes the bot's group ID.
changeRole :: ChatController -> Int64 -> Int64 -> GroupMemberRole -> IO ()
changeRole cc gid member role =
    sendChatCmd cc (APIMembersRole gid (member :| []) role) >>= \case
        Right (CRMembersRoleUser _ info [changed] assigned _) ->
            check "role change affected the selected member and group" $
                groupId' info == gid && groupMemberId' changed == member && assigned == role
        _ -> fail "Owner could not change the bot's group role."

expectRoleMismatch :: Gateway -> Int64 -> IO ()
expectRoleMismatch gw gid = do
    result <- try (groupInvitationLinkFor gw gid) :: IO (Either AdminError Text)
    check "default export must reject the stored Observer role" $ case result of
        Left (AdminError why) -> why == roleError DifferentRole
        Right _ -> False

expectExportDenied :: Gateway -> Int64 -> IO ()
expectExportDenied gw gid = do
    result <- try (groupInvitationLinkFor gw gid) :: IO (Either AdminError Text)
    case result of
        Left (AdminError why) ->
            check "export failed for the expected policy reason" $
                why == "The configured group invitation is unavailable or violates relay policy."
        Right _ -> fail "Bot exported a group link without an administrator role."

requiredAddress :: Gateway -> IO Text
requiredAddress gw = getAddress gw >>= maybe (fail "Expected permanent address.") pure

request :: Text -> User -> ChatController -> IO ()
request address User{userId} cc = do
    uri <- either (const $ fail "Exported contact URI could not be decoded.") pure (strDecode $ encodeUtf8 address)
    sendChatCmd cc (APIConnect userId False (Just $ ACCL SCMContact (CCLink uri Nothing))) >>= \case
        Right CRSentInvitation{} -> pure ()
        _ -> fail "Private-relay contact request failed."

eventually :: String -> IO Bool -> IO ()
eventually = eventuallyWithin 90000000

eventuallyWithin :: Int -> String -> IO Bool -> IO ()
eventuallyWithin micros name condition = do
    let wait = condition >>= \done -> unless done (threadDelay 150000 >> wait)
    timeout micros wait >>= maybe (fail $ "Timed out: " <> name) pure

check :: String -> Bool -> IO ()
check name ok = unless ok $ fail ("Integration check failed: " <> name)
