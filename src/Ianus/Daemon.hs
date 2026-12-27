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

module Ianus.Daemon (initialize, runDaemon, runDaemonWithConfig) where

import Control.Concurrent.Async (race_)
import Control.Concurrent.MVar
import Control.Concurrent.STM (atomically, writeTVar)
import Control.Exception (Exception, Handler (..), IOException, bracket, catches, throwIO)
import Control.Monad (void, when)
import Data.Text qualified as T
import Ianus.Config (Config, cfgEncrypted, cfgGroupEnabled, cfgPersonality, cfgPublicPerConversation, cfgRequestsPerMinute, cfgSourceEnabled, cfgStorageDirectory)
import Ianus.Contact (gatewayDiagnostics, gatewayHealth, gatewayRegistry, gatewaySession, gatewayStatus)
import Ianus.Contact qualified as Contact
import Ianus.Control
import Ianus.Database (postgres)
import Ianus.Group qualified as Group
import Ianus.LinkRegistry (registryStatus)
import Ianus.Logging
import Ianus.Personality qualified as Persona
import Ianus.Profile qualified as P
import Ianus.Protocol (ProfileField (..), allowedAtChatEndpoint, allowedInGroupMode, mutating)
import Ianus.Public.Bot (auditSummary, operatorCommand)
import Ianus.Public.Session (clearOperator, endpoint, serialized)
import Ianus.Public.Source (sourceReport)
import Ianus.Security
import Ianus.Simplex
import Ianus.Storage
import System.Posix.Files (setFileCreationMask)
import System.Posix.Signals (installHandler, sigINT, sigTERM)
import System.Posix.Signals qualified as Signals

-- The state lock spans controller startup and shutdown, including init.
-- Revocation is durable policy, so a missing address alone cannot authorize
-- publication of a replacement on restart.
withInstance :: GatewayOperation -> Config -> (Gateway -> IO a) -> IO a
withInstance operation config action = do
    -- Set once at process entry, before the upstream controller starts threads.
    void $ setFileCreationMask 0o077
    let dir = cfgStorageDirectory config
    withDirectoryLock dir $ do
        revoked <- addressRevoked dir
        when postgres $ do
            bound <- inspectPostgresDirectory (databasePrefix dir)
            when (operation == ServeGateway && not bound) $
                reject "PostgreSQL requires an initialized identity. Run init only for a new deployment."
        key <- credential $ cfgEncrypted config
        withGatewayOperation operation config (databasePrefix dir) key (not revoked) action

initialize :: Config -> FilePath -> IO ()
initialize conf runtime = withPrivateOutput $ \_ -> withTermination (reject "Initialization interrupted. Inspect the state before retrying.") $ \_ -> do
    checkStateLocation runtime (cfgStorageDirectory conf)
    withInstance InitializeGateway conf (const $ pure ())

runDaemon :: Config -> FilePath -> IO ()
runDaemon conf runtime = runDaemonWithConfig conf runtime (pure conf)

runDaemonWithConfig :: Config -> FilePath -> IO Config -> IO ()
runDaemonWithConfig conf runtime reload = withPrivateOutput $ \emit -> do
    withTermination (pure ()) $ \stopping -> do
        checkStateLocation runtime (cfgStorageDirectory conf)
        withDirectoryLock runtime $ withInstance ServeGateway conf $ \gateway ->
            withListener runtime $ \listener -> do
                -- Chat operations can already hold the session gate when invoking the
                -- endpoint. Publish the inner dispatcher to avoid taking it twice.
                -- The listener acquires the gate for local mutations here.
                let session = gatewaySession gateway
                    execute = dispatch conf reload gateway (pure ())
                    local cmd = if mutating cmd then serialized session (execute cmd) else execute cmd
                    remote check cmd
                        | allowedAtChatEndpoint cmd = dispatch conf reload gateway check cmd
                        | otherwise = reject "Invalid control request."
                atomically $ writeTVar (endpoint session) (Just remote)
                notifyReady
                emit Ready
                serve (cfgRequestsPerMinute conf) stopping listener local
    emit Stopped

-- Signal handlers only set the shared latch. The race cancels the losing
-- branch and unwinds its brackets, so shutdown can interrupt an in-flight
-- command even when the listener has already accepted the connection.
withTermination :: IO () -> (IO Bool -> IO ()) -> IO ()
withTermination onStop action = do
    stop <- newEmptyMVar
    let handler = Signals.Catch (void $ tryPutMVar stop ())
        install sig =
            bracket
                (installHandler sig handler Nothing)
                (\previous -> void $ installHandler sig previous Nothing)
    install sigTERM $ \_ -> install sigINT $ \_ -> race_ (action $ not <$> isEmptyMVar stop) (readMVar stop >> onStop)

dispatch :: Config -> IO Config -> Gateway -> IO () -> Command -> IO T.Text
dispatch cfg _ _ _ command
    | cfgGroupEnabled cfg
    , not (allowedInGroupMode command) =
        reject "Direct contact administration is disabled in group invitation mode."
dispatch cfg reload bot validate command = case command of
    Operators -> operatorCommand cfg bot command
    OperatorShow _ -> operatorCommand cfg bot command
    OperatorAdd _ _ -> operatorCommand cfg bot command
    OperatorRemove _ -> operatorCommand cfg bot command
    OperatorAudit -> auditSummary bot
    Diagnostics -> gatewayDiagnostics bot
    Health -> gatewayHealth bot
    SourceStatus -> sources False
    SourceCleanup -> sources True
    PersonalityStatus -> do
        let policy = cfgPersonality cfg
            field name get = name <> "=" <> T.pack (show $ get policy)
        pure $
            T.intercalate
                "\n"
                [ "enabled=" <> flag (Persona.personalityEnabled policy)
                , "group_mentions=" <> flag (Persona.groupMentions policy)
                , "direct_mentions=" <> flag (Persona.directMentions policy)
                , field "user_cooldown_seconds" Persona.userCooldownSeconds
                , field "group_cooldown_seconds" Persona.groupCooldownSeconds
                , field "group_window_seconds" Persona.groupWindowSeconds
                , field "group_max_responses" Persona.groupMaxResponses
                , field "global_window_seconds" Persona.globalWindowSeconds
                , field "global_max_responses" Persona.globalMaxResponses
                , field "recent_phrases" Persona.recentPhrases
                ]
    StorageStatus -> registryStatus (gatewayRegistry bot)
    LimitsStatus -> pure $ T.intercalate "\n" ["global_per_minute=" <> T.pack (show $ cfgRequestsPerMinute cfg), "per_conversation_per_minute=" <> T.pack (show $ cfgPublicPerConversation cfg)]
    Status -> gatewayStatus bot
    Address -> getAddress bot >>= maybe (reject "The permanent address is revoked.") pure
    GroupLinkInfo gid -> Group.groupLinkInfo bot gid
    GroupPermissions gid -> Group.groupPermissions bot gid
    ChannelLink gid -> Group.channelLink bot gid
    GroupStatus gid -> groupStatus bot gid
    GroupInvitations -> groupIds <$> pendingGroups bot 0
    GroupInvitationsAfter cursor -> groupIds <$> pendingGroups bot cursor
    GroupAccept gid -> Group.acceptGroupChecked bot gid validate
    GroupReject gid -> Group.rejectGroupChecked bot gid validate
    GroupRevokeLink gid -> Group.revokeGroupChecked bot gid validate
    GroupReconcile gid -> Group.reconcileChecked bot gid validate
    GroupLeave gid -> Group.leaveGroupChecked bot gid validate
    GroupLinkRole gid role -> Group.requestedGroupLink bot gid (Just role)
    GroupSetLinkRole gid role -> Group.setLinkRoleChecked bot gid role validate
    GroupLink -> groupInvitationLink bot
    GroupLinkFor gid -> groupInvitationLinkFor bot gid
    Groups -> groups 0
    GroupsAfter cursor -> groups cursor
    CreateInvitation -> createInvitation bot
    Invitations -> rows <$> listInvitationPage bot 0
    InvitationsAfter n -> rows <$> listInvitationPage bot n
    RevokeInvitation n -> Contact.revokeInvitationChecked bot n validate >> pure "revoked"
    Revoke -> Contact.revokeAddressChecked identityChange bot validate (recordRevocation dir) >> pure "revoked"
    -- Keep revocation in force until the replacement has been recorded.
    -- A restart between these writes must still see the conservative policy.
    Regenerate -> Contact.rotateAddressChecked identityChange bot validate (recordRevocation dir) $ do
        markAddressPublished (databasePrefix dir)
        clearRevocation dir
    -- An old client has no cursor. Probe past a full page so it never
    -- mistakes a truncated listing for the complete contact set.
    LegacyContacts -> do
        page <- listContactPage bot 0
        case reverse page of
            (cursor, _) : _ | length page == 256 -> do
                more <- listContactPage bot cursor
                if null more then pure (rows page) else reject "Use a current CLI to page through contacts."
            _ -> pure (rows page)
    Contacts -> rows <$> listContactPage bot 0
    ContactsAfter n -> rows <$> listContactPage bot n
    PendingAfter n -> rows <$> listPendingPage bot n
    Pending -> rows <$> listPendingPage bot 0
    ContactShow n -> line <$> showContact bot n
    Accept n -> Contact.decidePendingChecked True bot n validate >> pure "accepted"
    RejectRequest n -> Contact.decidePendingChecked False bot n validate >> pure "rejected"
    SendText n msg -> sendDirectText bot n msg >> pure "submitted"
    Recent n -> rows <$> recentDirectText bot n
    ProfileShow -> profile P.ShowProfile
    ProfileUpdate -> profile P.UpdateProfile
    ProfileSet field value -> profile $ case field of
        Name -> P.SetName value
        FullName -> P.SetFullName value
        Description
            | T.null value -> P.RemoveDescription
            | otherwise -> P.SetDescription value
        Biography
            | T.null value -> P.RemoveBiography
            | otherwise -> P.SetBiography value
        Image
            | T.null value -> P.RemoveImage
            | otherwise -> P.SetImage (T.unpack value)
    -- Discard session privileges before deletion. A failed removal leaves
    -- the contact without its old grant.
    Remove n -> atomically (clearOperator (gatewaySession bot) n) >> Contact.removeContactChecked bot n validate >> pure "removed"
  where
    flag enabled = if enabled then "1" else "0"
    sources clean = do
        summary <- sourceReport bot clean
        pure $ "enabled=" <> flag (cfgSourceEnabled cfg) <> "\n" <> summary
    groupIds = T.intercalate "\n" . map (T.pack . show)
    groups cursor = groupIds <$> listInvitationGroups bot cursor
    dir = cfgStorageDirectory cfg
    profile op = withProfileController bot (mutating command) $ \_ cc -> validate >> P.profileAdmin cc reload op
    rows = T.intercalate "\n" . map line
    line (n, name) = T.pack (show n) <> "\t" <> printableName name

-- An address change can fail while recording intent or after updating Chat.
-- Escalate either failure past the per-request handlers so the supervisor
-- can reopen the stores and inspect whichever markers reached disk.
data AddressRecoveryRequired = AddressRecoveryRequired deriving (Show)
instance Exception AddressRecoveryRequired

identityChange :: IO a -> IO a
identityChange op =
    op
        `catches` [ Handler ioFailed
                  , Handler adminFailed
                  ]
  where
    ioFailed :: IOException -> IO a
    ioFailed _ = throwIO AddressRecoveryRequired
    adminFailed :: AdminError -> IO a
    adminFailed _ = throwIO AddressRecoveryRequired
