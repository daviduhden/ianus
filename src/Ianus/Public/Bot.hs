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

-- Route admitted chat items to local replies or authorized daemon commands.
-- Contact owns the event queues and supplies a check that can be repeated
-- after waiting for a worker, the session gate or an upstream entity lock.
module Ianus.Public.Bot (runBot, operatorCommand, auditSummary, pageRows) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM hiding (check)
import Control.Exception (IOException, catch, onException)
import Control.Monad (forM_, forever, unless, void, when)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Data.Map.Strict qualified as M
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock (UTCTime, getCurrentTime)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.Contact
import Ianus.Control (authorizedRequest)
import Ianus.Diagnostic qualified as D
import Ianus.Group
import Ianus.InvitationRole (ChatKind (..), RoleError (..), joinRole, privilegedRoleName, roleError)
import Ianus.Personality qualified as P
import Ianus.Profile (profileGuard)
import Ianus.Protocol
import Ianus.Public.Catalog
import Ianus.Public.Command (DirectChannelRequest (..), GroupRequest (..), PublicOperation (..), directChannelRequest, directCommand, groupPolicy)
import Ianus.Public.Language (languageCommand, languageName)
import Ianus.Public.Language qualified as L
import Ianus.Public.QR (chatQR)
import Ianus.Public.Session
import Ianus.Public.Source (SourceQueue, requestSource, withSourceWorker)
import Ianus.Security (AdminError (..), reject)
import Simplex.Chat.Types (AgentConnId)
import System.Timeout (timeout)

decimal :: Int64 -> Text
decimal = T.pack . show

require :: Bool -> IO ()
require ok = unless ok $ reject "Request unavailable."

-- Called under the same serial gate as remote control operations. A grant
-- belongs to the current process and the specific active agent connection.
operatorCommand :: Config -> Gateway -> Command -> IO Text
operatorCommand cfg gw cmd = do
    unless (cfgRemoteEnabled cfg) $ reject "Remote administration is disabled."
    current <- readTVarIO (grants s)
    let missing :: IO a
        missing = reject "Operator not found."
        line (cid, Grant _ _ permissions _) = decimal cid <> "\t" <> T.intercalate "," (map permissionName permissions)
    case cmd of
        Operators -> pure $ T.intercalate "\n" (map line $ M.toAscList current)
        OperatorShow cid -> maybe missing (\g -> pure $ line (cid, g)) (M.lookup cid current)
        OperatorRemove cid -> do
            unless (M.member cid current) missing
            atomically $ clearOperator s cid
            pure "removed"
        OperatorAdd cid role -> do
            permissions <- maybe (reject "Invalid operator permissions.") pure (parsePermissions role)
            when (M.size current >= 32 && M.notMember cid current) $ reject "Operator limit reached."
            origin <- directOrigin gw cid
            now <- getCurrentTime
            atomically $ do
                clearOperator s cid
                modifyTVar' (grants s) (M.insert cid $ Grant origin now permissions Set.empty)
            pure "authorized"
        _ -> reject "Invalid control request."
  where
    s = gatewaySession gw

auditSummary :: Gateway -> IO Text
auditSummary gw = do
    counts <- readTVarIO $ audit $ gatewaySession gw
    pure $ T.intercalate "\n" [permissionName p <> (if ok then " completed " else " unconfirmed ") <> decimal n | ((p, ok), n) <- M.toAscList counts]

record :: Session -> Permission -> Bool -> IO ()
record s perm ok =
    atomically
        $ modifyTVar' (audit s)
        $ M.insertWith (\_ n -> if n == maxBound then n else n + 1) (perm, ok) 1

languageFor :: Config -> Session -> Peer -> IO Language
languageFor cfg s peer = M.findWithDefault (cfgBotLanguage cfg) peer <$> readTVarIO (languages s)

-- Compare the broker timestamp with the local grant time. This keeps a
-- command queued before a grant from gaining that permission while it waits.
-- Clock skew between the broker and daemon can affect this decision.
rights :: Config -> Gateway -> Peer -> UTCTime -> IO [Permission]
rights cfg gw peer stamp
    | not (cfgRemoteEnabled cfg) = pure []
    | otherwise = case peer of
        Direct cid origin -> do
            stored <- M.lookup cid <$> readTVarIO (grants $ gatewaySession gw)
            case stored of
                Just (Grant bound since permissions _) | bound == origin && stamp > since -> do
                    active <- directOrigin gw cid
                    require (active == origin)
                    pure permissions
                _ -> pure []
        _ -> pure []

-- Notices are best effort. Drain categories once per pass so a slow or
-- failed send cannot replay the batch. A grant can change while waiting
-- for the serial gate, so compare its connection, issue time and choices.
notifyLoop :: Config -> Gateway -> IO ()
notifyLoop cfg gw = forever $ do
    threadDelay 60000000
    events <- atomically $ do
        pending <- readTVar (notices s)
        writeTVar (notices s) Set.empty
        pure pending
    ticks <- getMonotonicTimeNSec
    atomically $ P.expireMentions (gatewayPersonality gw) (cfgPersonality cfg) ticks
    atomically $ modifyTVar' (tickets s) $ M.filter (\(Ticket end _ _) -> ticks < end)
    subscribers <- M.toList <$> readTVarIO (grants s)
    forM_ subscribers $ \(cid, Grant origin since _ subs) -> do
        let kinds = Set.intersection events subs
            validate = do
                directOrigin gw cid >>= require . (== origin)
                M.lookup cid <$> readTVarIO (grants s) >>= \case
                    Just (Grant active start _ enabled) -> require (origin == active && since == start && Set.isSubsetOf kinds enabled)
                    _ -> require False
        unless (Set.null kinds) $
            void $
                timeout 10000000 $
                    serialized
                        s
                        ( do
                            validate
                            lang <- languageFor cfg s (Direct cid origin)
                            let commands = ["/'contacts pending'" | Set.member ContactsRead kinds] ++ ["/'group invitations'" | Set.member GroupsRead kinds]
                            replyDirect gw cid validate $ L.render lang L.Activity <> "\n" <> T.intercalate "\n" commands
                        )
                        `catch` \(AdminError _) -> pure ()
  where
    s = gatewaySession gw

runBot :: Config -> Gateway -> IO ()
runBot cfg gw = withSourceWorker gw $ \sources -> withAsync (notifyLoop cfg gw) $ \worker -> link worker >> publicInvitations gw (handle sources cfg gw)

renderLink :: Text -> Text -> Text
renderLink command uri
    | " --qr" `T.isSuffixOf` command = fromMaybe uri (chatQR uri)
    | otherwise = uri

-- The only chat entrypoint. A group never enters the direct operator parser.
handle :: SourceQueue -> Config -> Gateway -> PublicOperation -> Maybe Int64 -> AgentConnId -> UTCTime -> IO () -> IO ()
handle sources cfg gw op quote origin stamp validate = do
    let s = gatewaySession gw
        (peer, body) = case op of
            DirectCommand cid input -> (Direct cid origin, directCommand input)
            GroupCommand gid mid input _ -> (Member gid mid origin, input)
    lang <- languageFor cfg s peer
    let tr = L.render lang
        unavailable = tr L.Unavailable
        directCheck cid = validate >> directOrigin gw cid >>= require . (== origin)
        reply check text = case peer of
            Direct cid _ -> replyToCommand gw cid quote (directCheck cid >> check) text
            Member{} -> pure ()
        answer = reply (pure ())
        general permissions = case directInformation lang body of
            Just info -> answer info
            Nothing -> answer $ directHelp lang permissions (fromMaybe "" $ T.stripPrefix "!help " body)
        -- The ticket closure retains the original request's checks. Supply the
        -- confirmation item's check separately so both must still be valid.
        confirm code = serialized s $ do
            now <- getMonotonicTimeNSec
            action <- atomically $ consume s peer now code
            case action of
                Nothing -> answer $ tr L.InvalidConfirmation
                Just confirmedAction -> do
                    let check =
                            validate >> case peer of
                                Direct cid _ -> directCheck cid
                                Member _ _ _ -> pure ()
                    result <-
                        confirmedAction check `catch` \(AdminError why) -> pure $ Acknowledgement $ case D.classifyFailure (TE.encodeUtf8 $ T.pack why) of
                            D.Unconfirmed -> L.translate lang "Result unconfirmed. Inspect the state before retrying." "Resultado sin confirmar. Comprueba el estado antes de reintentar." "Результат не подтверждён. Перед повтором проверьте состояние." "结果未确认。重试前请检查状态。"
                            D.RoleFailure problem -> L.roleMessage lang problem
                            _ -> unavailable
                    case (result, peer) of
                        (Acknowledgement response, _) -> reply check response
                        (NewAddress, Direct cid _) -> replyAddress gw cid (check >> rights cfg gw peer stamp >>= require . elem AddressManage) id
                        _ -> require False
        cancelHere = atomically (cancel s peer) >> answer (tr L.Canceled)
        direct cid = do
            directCheck cid
            permissions <- rights cfg gw peer stamp
            let visible = filter (\p -> not (cfgGroupEnabled cfg) || p `notElem` [MessagesRead, MessagesSend, InvitationsCreate]) permissions
            let check p = rights cfg gw peer stamp >>= require . elem p
                preference l = atomically (modifyTVar' (languages s) $ boundedInsert 1024 peer l) >> answer (languageName l)
                own = ownInvitations gw peer lang body (directCheck cid) answer
                invite = replyInvitation gw cid origin (directCheck cid) (renderLink body) unavailable
                memberLink kind gid requested qr =
                    replyMemberLink gw kind cid gid requested (if qr then renderLink "link --qr" else id) (directCheck cid)
                operator input = case parseOperator input of
                    Just (p, command) | p `elem` visible -> do
                        checkLink <- case command of
                            GroupLinkFor gid -> operatorLinkGuard gw cid gid Nothing
                            GroupLinkRole (Just gid) role -> operatorLinkGuard gw cid gid (Just role)
                            GroupSetLinkRole gid role -> do
                                guard <- roleChangeGuard gw cid gid
                                void $ either (reject . roleError) pure (joinRole OrdinaryGroup (Just role))
                                pure guard
                            _ -> pure (pure ())
                        let guardOp = do
                                directCheck cid
                                check p
                                checkLink
                                when (command == Regenerate) $ requirePrivateLink gw cid
                        serialized s $ executeChat gw peer lang input p command guardOp (reply guardOp)
                    Nothing
                        | GroupsManage `elem` visible
                        , ["!group", action, gid, raw] <- T.splitOn " " input
                        , action `elem` ["set-link-role", "link"]
                        , Just _ <- parseContactId (TE.encodeUtf8 gid) ->
                            answer $ L.roleMessage lang (if privilegedRoleName raw then PrivilegedRole else UnknownRole)
                    _ -> answer $ tr L.CommandUnavailable
            case body of
                "!source" -> requestSource sources cfg gw peer lang (directCheck cid) answer
                "!cancel" -> cancelHere
                "!ianus" -> aphorism (P.DirectMention cid) answer
                _
                    | Just (DirectChannelLink gid role qr) <- directChannelRequest body -> memberLink Channel gid role qr
                    | Just (DirectGroupLink gid role qr) <- directChannelRequest body -> memberLink OrdinaryGroup gid role qr
                    | Just (DirectChannelInvalidRole _ raw) <- directChannelRequest body -> answer $ L.roleMessage lang (if privilegedRoleName raw then PrivilegedRole else UnknownRole)
                    | Just code <- T.stripPrefix "!confirm " body -> confirm code
                    | body `elem` ["!invite", "!invite --qr", "!invitation create", "!invitation create --qr"] -> invite
                    | body `elem` ["!address", "!address --qr"] -> replyAddress gw cid (directCheck cid) (renderLink body)
                    | "!invite " `T.isPrefixOf` body -> own
                "!status" -> do
                    enabled <- addressEnabled gw
                    answer
                        $ T.intercalate "\n"
                        $ [ tr L.Responding
                          , if enabled then tr L.AddressEnabled else tr L.AddressSuspended
                          ]
                            ++ [tr L.GroupManagement | cfgGroupEnabled cfg]
                "!language" -> answer (languageName lang)
                _ | Just selected <- languageCommand body -> preference selected
                "!admin" -> answer $ directHelp lang visible "admin"
                "!admin permissions" | not (null permissions) -> do
                    let sameGrant = rights cfg gw peer stamp >>= require . (== permissions)
                    reply sameGrant $ T.intercalate "\n" $ map permissionName permissions
                _
                    | "!notifications" `T.isPrefixOf` body && not (null permissions) -> serialized s $ do
                        active <- rights cfg gw peer stamp
                        require (permissions == active)
                        preferences s cid body active >>= answer
                    | body `elem` ["!next", "!previous"] -> do
                        target <- (Just <$> navigate s peer body) `catch` \(AdminError _) -> pure Nothing
                        maybe (answer $ tr L.NoPage) operator target
                    | "!help" `T.isPrefixOf` body || directInformation lang body /= Nothing -> general visible
                    | otherwise -> operator body
        -- A group can receive the requested attachment, but the shared
        -- source worker must suppress busy and unavailable replies there.
        aphorism actor deliver = do
            validate
            phrase <- P.choosePhrase (gatewayPersonality gw) (cfgPersonality cfg) actor
            unless (T.null phrase) $ deliver phrase
        group gid mid action = when (groupCommandEnabled cfg gid (groupPolicy action)) $ case action of
            GroupLinkRequest requested qr ->
                quietGroup s peer (if qr then "qr" else "link") $ publishMemberLink gw gid mid requested qr validate
            GroupAddressRequest qr ->
                quietGroup s peer (if qr then "qr" else "address") $ publishAddress gw gid mid qr validate
            GroupSourceRequest ->
                quietGroup s peer "source" $ requestSource sources cfg gw peer lang validate (const $ pure ())
            GroupInformation topic ->
                quietGroup s peer ("help/" <> topic) $ publishInformation gw gid mid "help" quote validate (groupHelp lang topic)
            GroupAphorism ->
                aphorism (P.GroupMention gid mid) $ publishInformation gw gid mid "personality" Nothing validate
            GroupLinkInvalidRole _ -> pure ()
        run = case op of
            DirectCommand cid _ -> direct cid
            GroupCommand gid mid _ action -> group gid mid action
    -- Do not retry failed sends. Never expose upstream exceptions in chat.
    let failed (AdminError why) = case D.classifyFailure (TE.encodeUtf8 $ T.pack why) of
            D.RoleFailure DifferentRole
                | GroupCommand gid mid _ GroupLinkRequest{} <- op ->
                    quietGroup s peer "role" $
                        publishInformation gw gid mid "link" Nothing validate (L.roleMessage lang DifferentRole)
            D.RoleFailure problem -> answer $ L.roleMessage lang problem
            D.InvitationMissing -> answer $ tr L.MissingInvitation
            D.AddressMissing -> answer $ tr L.AddressUnavailable
            D.TargetMissing -> answer unavailable
            _ -> pure ()
    (run `catch` failed) `catch` ignoreIO
  where
    ignoreIO :: IOException -> IO ()
    ignoreIO _ = pure ()

preferences :: Session -> Int64 -> Text -> [Permission] -> IO Text
preferences s cid body permissions = do
    let choice = case T.splitOn " " body of
            ["!notifications", action, kind]
                | action `elem` ["enable", "disable"] ->
                    (,) (action == "enable") <$> lookup kind [("contacts", ContactsRead), ("groups", GroupsRead)]
            _ -> Nothing
    case choice of
        Just (enable, p)
            | p `elem` permissions ->
                atomically
                    $ modifyTVar' (grants s)
                    $ M.adjust (\(Grant origin since ps subs) -> Grant origin since ps ((if enable then Set.insert else Set.delete) p subs)) cid
        _ -> require (body == "!notifications")
    M.lookup cid <$> readTVarIO (grants s) >>= \case
        Just (Grant _ _ _ subs) -> pure $ if Set.null subs then "—" else T.intercalate "\n" (map permissionName $ Set.toList subs)
        _ -> reject "Operator not found."

-- Cursors retain only numeric offsets and a fixed command prefix. Read a
-- fresh page under the current grant for each navigation request.
navigate :: Session -> Peer -> Text -> IO Text
navigate s peer direction = do
    state <- M.lookup peer <$> readTVarIO (cursors s)
    case state of
        Just (Cursor name history next) -> do
            let destination =
                    if direction == "!next"
                        then next
                        else case history of
                            _ : prior : _ -> Just prior
                            _ -> Nothing
            case destination of
                Just 0 -> pure name
                Just n -> pure $ name <> " --after " <> decimal n
                _ -> reject "No page."
        _ -> reject "No page."

-- Only paged results with a leading numeric ID can be continued. Use the
-- last displayed ID as the exclusive offset so the first hidden row remains
-- eligible on the next read, even if IDs are sparse.
pageRows :: Text -> ([Text], Maybe Int64)
pageRows text = (visible, continuation)
  where
    rows = T.lines text
    visible = take 12 $ map (T.take 80) rows
    continuation = case reverse visible of
        row : _ | length rows > length visible -> parseContactId $ TE.encodeUtf8 $ T.takeWhile (/= '\t') row
        _ -> Nothing

renderResult :: Session -> Peer -> Language -> Command -> Text -> IO Text
renderResult s peer lang command result = case page of
    Nothing -> pure $ case command of
        Status -> L.statusText lang result
        GroupStatus _ -> L.statusText lang result
        Recent _ -> if T.null result then empty else fit $ T.unlines $ map ("· " <>) (T.lines result)
        _ -> if T.null result then empty else fit result
    Just (name, start) -> do
        let (rows, next) = pageRows result
            display row = case command of
                Invitations -> invitationRow row
                InvitationsAfter _ -> invitationRow row
                _ -> row
            invitationRow row = case T.splitOn "\t" row of
                [ident, state] -> ident <> "\t" <> L.statusText lang state
                _ -> row
        old <- M.lookup peer <$> readTVarIO (cursors s)
        let history = case old of
                Just (Cursor previous (current : prior) _) | previous == name ->
                    case prior of
                        n : _ | start == n -> prior
                        _ | start == current -> current : prior
                        _ -> start : current : take 14 prior
                _ -> [start]
        atomically $ modifyTVar' (cursors s) $ boundedInsert 128 peer (Cursor name history next)
        let navigation = ["/previous" | length history > 1] ++ ["/next" | Just _ <- [next]]
            entries = if null rows then empty else T.intercalate "\n" (map display rows)
        pure $ T.intercalate "\n\n" $ entries : [T.intercalate " · " navigation | not (null navigation)]
  where
    empty = L.render lang L.NoEntries
    fit t
        | B.length (TE.encodeUtf8 t) <= 4096 = t
        | otherwise = T.take 1000 t <> "…"
    page = case command of
        Contacts -> Just ("!contacts list", 0)
        ContactsAfter n -> Just ("!contacts list", n)
        Pending -> Just ("!contacts pending", 0)
        PendingAfter n -> Just ("!contacts pending", n)
        GroupInvitations -> Just ("!group invitations", 0)
        GroupInvitationsAfter n -> Just ("!group invitations", n)
        Groups -> Just ("!group list", 0)
        GroupsAfter n -> Just ("!group list", n)
        Invitations -> Just ("!invitation list", 0)
        InvitationsAfter n -> Just ("!invitation list", n)
        _ -> Nothing

-- The session never stores the bearer URI as proof of ownership. Recheck
-- both the reservation and its agent identity before disclosure or deletion.
ownInvitations :: Gateway -> Peer -> Language -> Text -> IO () -> (Text -> IO ()) -> IO ()
ownInvitations gw peer lang body validate answer = do
    allRefs <- M.toDescList <$> readTVarIO (owned s)
    let mine = [(n, ref, agent) | (n, (owner, ref, agent)) <- allRefs, owner == peer]
        current n agent = invitationOrigin gw n >>= require . (== Just agent)
        findRef ref = case filter (\(_, r, _) -> r == ref) mine of
            [row] -> pure row
            _ -> reject "Outstanding invitation not found."
        listPage candidates = do
            rows <- invitationPage s peer (invitationOrigins gw) candidates
            let visible = take 32 rows
                more = ["\n/'invite list --after " <> ref <> "'" | length rows > 32, ref <- take 1 (reverse visible)]
            answer $ if null rows then tr L.NoInvitations else T.intercalate "\n" (visible ++ more)
    case T.splitOn " " body of
        ["!invite", "list"] -> listPage mine
        ["!invite", "list", "--after", ref] -> do
            (cursor, _, _) <- findRef ref
            listPage $ filter (\(n, _, _) -> n < cursor) mine
        ["!invite", "status", ref] -> do
            (n, _, agent) <- findRef ref
            current n agent
            answer $ ref <> tr L.PendingSuffix
        ["!invite", "revoke", ref] -> do
            (n, _, agent) <- findRef ref
            let guardOwner = do
                    validate
                    entry <- M.lookup n <$> readTVarIO (owned s)
                    require (entry == Just (peer, ref, agent))
                    current n agent
            guardOwner
            prompt s peer lang body answer $ \again -> do
                let check = guardOwner >> again
                execute <- readTVarIO (endpoint s) >>= maybe (reject "Control unavailable.") pure
                result <- authorizedRequest (RevokeInvitation n) check (execute check) `onException` atomically (incrementCount $ personalFailures s)
                atomically $ incrementCount (personalRevokes s)
                atomically $ modifyTVar' (owned s) $ M.update (\entry -> if entry == (peer, ref, agent) then Nothing else Just entry) n
                pure (Acknowledgement (L.statusText lang result))
        _ -> answer $ directHelp lang [] "invite"
  where
    tr = L.render lang
    s = gatewaySession gw
prompt :: Session -> Peer -> Language -> Text -> (Text -> IO ()) -> (IO () -> IO Outcome) -> IO ()
prompt s peer lang label answer action = do
    code <- challenge s peer action
    let tr = L.render lang
        message = case peer of
            Direct{} -> "**" <> tr L.ConfirmPrompt <> "**\n`" <> maybe label ("/" <>) (T.stripPrefix "!" label) <> "`\n\n`/confirm " <> code <> "`\n/cancel"
            Member{} -> tr L.ConfirmPrompt <> "\n" <> label <> "\n!confirm " <> code <> "\n!cancel"
    answer message
        `onException` atomically (cancel s peer)

-- Return a check to run at confirmation. A group ID can survive a change
-- of membership or link. Revocation compares the actual URI, while
-- reconciliation and membership actions compare membership and status.
-- Checks that read daemon state can take the gateway mutex. Run them
-- after the handshake. Only lock-safe checks can run again inside Chat.
data ConfirmationTarget = ConfirmationTarget {beforeDispatch :: IO (), insideGuard :: IO ()}

snapshot :: Gateway -> Command -> IO ConfirmationTarget
snapshot gw command = case command of
    GroupRevokeLink gid -> do
        listener <- revocationGuard gw gid
        membership <- unchanged (membershipIdentity gw gid)
        let check = listener >> insideGuard membership
        pure $ ConfirmationTarget check check
    GroupSetLinkRole gid _ -> unchanged (membershipIdentity gw gid)
    GroupReconcile gid -> groupTarget gid
    GroupAccept gid -> groupTarget gid
    GroupReject gid -> groupTarget gid
    GroupLeave gid -> groupTarget gid
    Revoke -> locked (addressGuard gw)
    Regenerate -> locked (addressGuard gw)
    Remove cid -> unchanged (directOrigin gw cid)
    SendText cid _ -> unchanged (directOrigin gw cid)
    Accept n -> pending n
    RejectRequest n -> pending n
    RevokeInvitation n -> unchanged (invitationOrigin gw n >>= maybe (reject "Outstanding invitation not found.") pure)
    ProfileSet{} -> profile
    ProfileUpdate -> profile
    _ -> reject "No confirmation policy."
  where
    groupTarget gid = do
        target <- unchanged (membershipIdentity gw gid)
        (state, missing) <- groupStateGuard gw gid
        let allowCreation = case command of
                GroupReconcile{} -> require missing
                _ -> pure ()
        pure $ ConfirmationTarget (beforeDispatch target >> state) (allowCreation >> insideGuard target)
    unchanged :: (Eq a) => IO a -> IO ConfirmationTarget
    unchanged readState = do
        before <- readState
        let check = readState >>= require . (== before)
        pure $ ConfirmationTarget check check
    pending n = do
        listPendingPage gw (n - 1) >>= \case
            (ident, _) : _ | ident == n -> pure ()
            _ -> reject "Pending request not found."
        unchanged (pendingIdentity gw n)
    locked prepare = ConfirmationTarget (pure ()) <$> prepare
    profile = locked $ withGatewayController gw $ \_ cc -> profileGuard cc

-- The caller holds the session gate. The permission labels the audit
-- counter. Authorization comes from the supplied check, which runs after
-- the private socket handshake. The daemon endpoint dispatches directly
-- because taking the same session gate again would deadlock.
runAuthorized :: Gateway -> Permission -> Command -> IO () -> IO Text
runAuthorized gw permission command validate = runGuarded gw permission command validate validate

runGuarded :: Gateway -> Permission -> Command -> IO () -> IO () -> IO Text
runGuarded gw permission command authorize validate = do
    handleCommand <- readTVarIO (endpoint s) >>= maybe (reject "Control unavailable.") pure
    let dispatch cmd = case cmd of
            SendText n text -> do
                groupMode <- withGatewayController gw $ \cfg _ -> pure (cfgGroupEnabled cfg)
                require (not groupMode)
                expected <- directOrigin gw n
                sendCheckedText gw n text (validate >> directOrigin gw n >>= require . (== expected))
            _ -> handleCommand validate cmd
    result <- authorizedRequest command authorize dispatch `onException` record s permission False
    record s permission True
    pure result
  where
    s = gatewaySession gw

executeChat :: Gateway -> Peer -> Language -> Text -> Permission -> Command -> IO () -> (Text -> IO ()) -> IO ()
executeChat gw peer lang body permission command validate answer = do
    validate
    case command of
        Remove n -> protect n
        Recent n -> protect n
        SendText n _ -> protect n
        _ -> pure ()
    if needsConfirmation command
        then do
            checkTarget <- snapshot gw command
            -- Keep user-supplied message and profile text out of the prompt.
            -- The closure below still captures the full command.
            let label = case command of
                    GroupSetLinkRole{} -> body <> L.translate lang " (affects all existing link holders)" " (afecta a quienes ya tienen el enlace)" " (затронет всех владельцев ссылки)" "（影响所有已持有链接的人）"
                    SendText n _ -> "!message send " <> decimal n
                    ProfileSet{} -> T.takeWhile (/= ' ') (T.drop 9 body)
                    _ -> body
            prompt s peer lang label answer $ \again -> do
                validate
                case command of
                    SendText n _ -> protect n
                    Remove n -> protect n
                    _ -> pure ()
                let recheck = validate >> again
                result <- runGuarded gw permission command (recheck >> beforeDispatch checkTarget) (recheck >> insideGuard checkTarget)
                pure $ if command == Regenerate then NewAddress else Acknowledgement (L.statusText lang result)
        else case (command, peer) of
            (CreateInvitation, Direct cid origin) -> do
                let send _ = do
                        groupMode <- withGatewayController gw $ \cfg _ -> pure (cfgGroupEnabled cfg)
                        when groupMode $ reject "Direct contact administration is disabled in group invitation mode."
                        replyInvitation gw cid origin validate id (L.render lang L.InvitationUnavailable)
                        pure "submitted"
                void (authorizedRequest command validate send) `onException` record s permission False
                record s permission True
            (GroupLinkFor gid, Direct cid _) -> runAuthorized gw permission command validate >>= replyOperatorLink gw cid gid Nothing (renderLink body) validate
            (GroupLinkRole (Just gid) role, Direct cid _) -> runAuthorized gw permission command validate >>= replyOperatorLink gw cid gid (Just role) (renderLink body) validate
            _ -> runAuthorized gw permission command validate >>= renderResult s peer lang command >>= answer
  where
    s = gatewaySession gw
    protect n = M.member n <$> readTVarIO (grants s) >>= require . not
