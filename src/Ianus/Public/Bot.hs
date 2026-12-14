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

module Ianus.Public.Bot (runBot, operatorCommand, auditSummary, pageRows) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM hiding (check)
import Control.Exception (IOException, catch, onException)
import Control.Monad (forM_, forever, unless, void, when)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Map.Strict as M
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Clock (UTCTime, getCurrentTime)
import GHC.Clock (getMonotonicTimeNSec)
import Ianus.Config
import Ianus.Contact
import Ianus.Control (authorizedRequest)
import Ianus.Group
import Ianus.Protocol
import Ianus.Public.Catalog
import Ianus.Public.Command (PublicOperation (..))
import Ianus.Public.QR (chatQR)
import Ianus.Public.Session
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
languageFor cfg s peer = M.findWithDefault (if cfgBotSpanish cfg then Spanish else English) peer <$> readTVarIO (languages s)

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
        Member gid mid _ | groupCommandEnabled cfg gid "admin_requests" -> do
            admin <- groupAdministrator gw gid mid
            pure [GroupsManage | admin]
        _ -> pure []

-- Notices are opt-in invalidations. Only a category is retained and each
-- subscribed contact receives at most one digest per minute.
notifyLoop :: Config -> Gateway -> IO ()
notifyLoop cfg gw = forever $ do
    threadDelay 60000000
    events <- atomically $ do
        pending <- readTVar (notices s)
        writeTVar (notices s) Set.empty
        pure pending
    ticks <- getMonotonicTimeNSec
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
                            let commands = ["!contacts pending" | Set.member ContactsRead kinds] ++ ["!group invitations" | Set.member GroupsRead kinds]
                            replyDirect gw cid validate $ translate lang "New activity. Check pending requests." "Hay actividad. Revisa las solicitudes pendientes." <> "\n" <> T.intercalate "\n" commands
                        )
                        `catch` \(AdminError _) -> pure ()
  where
    s = gatewaySession gw

runBot :: Config -> Gateway -> IO ()
runBot cfg gw = withAsync (notifyLoop cfg gw) $ \worker -> link worker >> publicInvitations gw (handle cfg gw)

renderLink :: Text -> Text -> Text
renderLink command uri
    | " --qr" `T.isSuffixOf` command = fromMaybe uri (chatQR uri)
    | otherwise = uri

-- The only chat entrypoint. A group never enters the direct operator parser.
handle :: Config -> Gateway -> PublicOperation -> AgentConnId -> UTCTime -> IO () -> IO ()
handle cfg gw op origin stamp validate = do
    let s = gatewaySession gw
        (peer, body) = case op of
            DirectCommand cid input -> (Direct cid origin, input)
            GroupCommand gid mid input -> (Member gid mid origin, input)
    lang <- languageFor cfg s peer
    let tr = translate lang
        unavailable = tr "Unavailable. Check state before retrying." "No disponible. Comprueba el estado antes de reintentar."
        directCheck cid = validate >> directOrigin gw cid >>= require . (== origin)
        reply check text = case peer of
            Direct cid _ -> replyDirect gw cid (directCheck cid >> check) text
            Member gid _ _ -> publishGroupText gw gid (validate >> check) text
        answer = reply (pure ())
        help permissions isGroupChat = helpText lang isGroupChat permissions (fromMaybe "" $ T.stripPrefix "!help " body)
        general permissions isGroupChat = case information lang body of
            Just info -> answer info
            Nothing -> answer (help permissions isGroupChat)
        confirm code = serialized s $ do
            now <- getMonotonicTimeNSec
            action <- atomically $ consume s peer now code
            case action of
                Nothing -> answer $ tr "Confirmation expired or invalid." "Confirmación caducada o no válida."
                Just confirmedAction -> do
                    let check =
                            validate >> case peer of
                                Direct cid _ -> directCheck cid
                                Member _ _ _ -> pure ()
                    result <- confirmedAction check `catch` \(AdminError _) -> pure (Acknowledgement unavailable)
                    case (result, peer) of
                        (Acknowledgement response, _) -> reply check response
                        (NewAddress, Direct cid _) -> replyAddress gw cid (check >> rights cfg gw peer stamp >>= require . elem AddressManage) id
                        _ -> require False
        cancelHere = atomically (cancel s peer) >> answer (tr "Cancelled." "Cancelado.")
        direct cid = do
            directCheck cid
            permissions <- rights cfg gw peer stamp
            let visible = filter (\p -> not (cfgGroupEnabled cfg) || p `notElem` [MessagesRead, MessagesSend, InvitationsCreate]) permissions
            let check p = rights cfg gw peer stamp >>= require . elem p
                preference l = atomically (modifyTVar' (languages s) $ boundedInsert 1024 peer l) >> answer (translate l "English" "Español")
                own = ownInvitations gw peer lang body (directCheck cid) answer
                invite = replyInvitation gw cid origin (directCheck cid) (renderLink body) unavailable
                operator input = case parseOperator input of
                    Just (p, command) | p `elem` visible -> do
                        let guardOp = directCheck cid >> check p
                        serialized s $ executeChat gw peer lang input p command guardOp (reply guardOp)
                    _ -> answer $ tr "Command unavailable. Send !help." "Comando no disponible. Envía !help."
            case body of
                "!cancel" -> cancelHere
                _
                    | Just code <- T.stripPrefix "!confirm " body -> confirm code
                    | body `elem` ["!invite", "!invite --qr", "!invitation create", "!invitation create --qr"] -> invite
                    | body `elem` ["!address", "!address --qr"] -> replyAddress gw cid (directCheck cid) (renderLink body)
                    | "!invite " `T.isPrefixOf` body -> own
                "!status" -> do
                    enabled <- addressEnabled gw
                    answer
                        $ T.intercalate "\n"
                        $ [ tr "Ianus is responding." "Ianus responde."
                          , if enabled then tr "Address and invitation requests enabled." "Dirección y solicitudes de invitación habilitadas." else tr "Address and invitation requests suspended." "Dirección y solicitudes de invitación suspendidas."
                          ]
                            ++ [tr "Group management enabled." "Gestión de grupos habilitada." | cfgGroupEnabled cfg]
                "!language en" -> preference English
                "!language es" -> preference Spanish
                "!language" -> answer (tr "English" "Español")
                "!admin" -> answer $ helpText lang False visible "admin"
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
                        maybe (answer $ tr "No further page." "No hay más páginas.") operator target
                    | "!help" `T.isPrefixOf` body || information lang body /= Nothing -> general visible False
                    | otherwise -> operator body
        group gid = do
            let allows = groupCommandEnabled cfg gid
                delegated = allows "admin_requests"
                auth = validate >> (rights cfg gw peer stamp >>= require . elem GroupsManage)
                groupOp cmd = do
                    auth
                    serialized s $ executeChat gw peer lang body GroupsManage cmd auth (reply auth)
            case body of
                _
                    | body `elem` ["!link", "/link", "!link --qr", "!group link", "!group link --qr"] ->
                        when (allows "link") $ quietGroup s peer (if " --qr" `T.isSuffixOf` body then "qr" else "link") $ publishRenderedLink gw gid (renderLink body) validate
                    | delegated, Just code <- T.stripPrefix "!confirm " body -> auth >> confirm code
                "!cancel" | delegated -> auth >> cancelHere
                "!group revoke-link" | delegated -> groupOp (GroupRevokeLink gid)
                "!group reconcile" | delegated -> groupOp (GroupReconcile gid)
                _
                    | body `elem` ["!group status", "!group info", "!status"] -> when (allows "info") $ quietGroup s peer "info" $ do
                        status <- groupStatus gw gid
                        answer $
                            if status == "link-available" && allows "link"
                                then tr "Group link available. Send !link." "Enlace disponible. Envía !link."
                                else tr "Ianus is active in this group." "Ianus está activo en este grupo."
                    | body == "!group commands" || "!help" `T.isPrefixOf` body -> when (allows "help") $ quietGroup s peer "help" $ do
                        permissions <- rights cfg gw peer stamp
                        let available =
                                [tr "Group commands" "Comandos del grupo", "!help · !group commands"]
                                    ++ ["!link [--qr] · /link · !group link" | allows "link"]
                                    ++ ["!group info · !group status · !about · !privacy · !ping · !source · !license" | allows "info"]
                                    ++ ["!group revoke-link · !group reconcile · !confirm CODE · !cancel" | GroupsManage `elem` permissions]
                        answer $ T.intercalate "\n" available
                    | otherwise -> when (allows "info") $ forM_ (information lang body) (quietGroup s peer body . answer)
        run = case peer of
            Direct cid _ -> direct cid
            Member gid _ _ -> group gid
    -- Do not retry failed sends. Never expose upstream exceptions in chat.
    let failed (AdminError why)
            | why == "Outstanding invitation not found." = answer $ tr "Invitation not found in this session." "Invitación no encontrada en esta sesión."
            | why == "Address is revoked or unavailable." = answer $ tr "Address unavailable." "Dirección no disponible."
            | why `elem` ["Pending request not found.", "Active direct contact not found.", "Direct contact administration is disabled in group invitation mode."] = answer unavailable
            | otherwise = pure ()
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
        Recent _ -> if T.null result then empty else fit $ T.unlines $ map ("· " <>) (T.lines result)
        _ -> if T.null result then empty else fit result
    Just (name, start) -> do
        let (rows, next) = pageRows result
        old <- M.lookup peer <$> readTVarIO (cursors s)
        let history = case old of
                Just (Cursor previous (current : prior) _) | previous == name ->
                    case prior of
                        n : _ | start == n -> prior
                        _ | start == current -> current : prior
                        _ -> start : current : take 14 prior
                _ -> [start]
        atomically $ modifyTVar' (cursors s) $ boundedInsert 128 peer (Cursor name history next)
        let navigation = ["!previous" | length history > 1] ++ ["!next" | Just _ <- [next]]
        pure $ T.intercalate "\n" ((if null rows then [empty] else rows) ++ navigation)
  where
    empty = translate lang "No entries." "Sin resultados."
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
            rows <- collect 33 candidates
            let visible = take 32 rows
                more = ["!invite list --after " <> ref | length rows > 32, ref <- take 1 (reverse visible)]
            answer $ if null rows then tr "No pending invitations in this session." "Sin invitaciones pendientes en esta sesión." else T.intercalate "\n" (visible ++ more)
    case T.splitOn " " body of
        ["!invite", "list"] -> listPage mine
        ["!invite", "list", "--after", ref] -> do
            (cursor, _, _) <- findRef ref
            listPage $ filter (\(n, _, _) -> n < cursor) mine
        ["!invite", "status", ref] -> do
            (n, _, agent) <- findRef ref
            current n agent
            answer $ ref <> tr " pending" " pendiente"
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
                result <- runAuthorized gw InvitationsManage (RevokeInvitation n) check
                atomically $ modifyTVar' (owned s) (M.delete n)
                pure (Acknowledgement result)
        _ -> answer $ helpText lang False [] "invite"
  where
    tr = translate lang
    s = gatewaySession gw
    collect :: Int -> [(Int64, Text, AgentConnId)] -> IO [Text]
    collect 0 _ = pure []
    collect _ [] = pure []
    collect count ((n, ref, agent) : rest) = do
        pending <- invitationOrigin gw n
        if pending == Just agent
            then (ref :) <$> collect (count - 1) rest
            else atomically (modifyTVar' (owned s) (M.delete n)) >> collect count rest

prompt :: Session -> Peer -> Language -> Text -> (Text -> IO ()) -> (IO () -> IO Outcome) -> IO ()
prompt s peer lang label answer action = do
    code <- challenge s peer action
    let tr = translate lang
    answer (tr "Confirm within 60 seconds" "Confirma en 60 segundos" <> "\n" <> label <> "\n!confirm " <> code <> "\n!cancel")
        `onException` atomically (cancel s peer)

-- Compare the selected entity again at confirmation. Issuance/revocation
-- must bind to the exact previous link, even when the group ID is unchanged.
snapshot :: Gateway -> Command -> IO (IO ())
snapshot gw command = case command of
    GroupRevokeLink gid -> unchanged ((,) <$> membershipIdentity gw gid <*> groupInvitationLinkFor gw gid)
    GroupReconcile gid -> unchanged ((,) <$> membershipIdentity gw gid <*> groupStatus gw gid)
    GroupAccept gid -> unchanged ((,) <$> membershipIdentity gw gid <*> groupStatus gw gid)
    GroupReject gid -> unchanged ((,) <$> membershipIdentity gw gid <*> groupStatus gw gid)
    GroupLeave gid -> unchanged ((,) <$> membershipIdentity gw gid <*> groupStatus gw gid)
    Revoke -> unchanged (getAddress gw)
    Regenerate -> unchanged (getAddress gw)
    Remove cid -> unchanged (directOrigin gw cid)
    SendText cid _ -> unchanged (directOrigin gw cid)
    Accept n -> unchanged (pending n)
    RejectRequest n -> unchanged (pending n)
    RevokeInvitation n -> unchanged (invitationOrigin gw n >>= maybe (reject "Outstanding invitation not found.") pure)
    ProfileSet{} -> unchanged profile
    ProfileUpdate -> unchanged profile
    _ -> reject "No confirmation policy."
  where
    unchanged :: (Eq a) => IO a -> IO (IO ())
    unchanged readState = do
        before <- readState
        pure $ readState >>= require . (== before)
    pending n =
        listPendingPage gw (n - 1) >>= \case
            (ident, _) : _ | ident == n -> pendingIdentity gw n
            _ -> reject "Pending request not found."
    profile = readTVarIO (endpoint $ gatewaySession gw) >>= maybe (reject "Control unavailable.") ($ ProfileShow)

-- Only operations from the permission catalog, the scoped group branch
-- and owner-checked revocation enter this private transport.
runAuthorized :: Gateway -> Permission -> Command -> IO () -> IO Text
runAuthorized gw permission command validate = do
    handleCommand <- readTVarIO (endpoint s) >>= maybe (reject "Control unavailable.") pure
    let dispatch cmd = case cmd of
            GroupRevokeLink gid -> revokeGroupChecked gw gid validate
            GroupReconcile gid -> reconcileChecked gw gid validate
            SendText n text -> do
                groupMode <- withGatewayController gw $ \cfg _ -> pure (cfgGroupEnabled cfg)
                require (not groupMode)
                expected <- directOrigin gw n
                sendCheckedText gw n text (validate >> directOrigin gw n >>= require . (== expected))
            _ -> handleCommand cmd
    result <- authorizedRequest command validate dispatch `onException` record s permission False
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
            let label = case command of
                    SendText n _ -> "!message send " <> decimal n
                    ProfileSet{} -> T.takeWhile (/= ' ') (T.drop 9 body)
                    _ -> body
            prompt s peer lang label answer $ \again -> do
                validate
                case command of
                    SendText n _ -> protect n
                    Remove n -> protect n
                    _ -> pure ()
                checkTarget
                let recheck = validate >> again
                result <- runAuthorized gw permission command recheck
                pure $ if command == Regenerate then NewAddress else Acknowledgement result
        else case (command, peer) of
            (CreateInvitation, Direct cid origin) -> do
                let send _ = do
                        groupMode <- withGatewayController gw $ \cfg _ -> pure (cfgGroupEnabled cfg)
                        when groupMode $ reject "Direct contact administration is disabled in group invitation mode."
                        replyInvitation gw cid origin validate id (translate lang "Invitation unavailable." "Invitación no disponible.")
                        pure "submitted"
                void (authorizedRequest command validate send) `onException` record s permission False
                record s permission True
            (GroupLinkFor gid, Direct cid _) -> runAuthorized gw permission command validate >>= replyOperatorLink gw cid gid (renderLink body) validate
            _ -> runAuthorized gw permission command validate >>= renderResult s peer lang command >>= answer
  where
    s = gatewaySession gw
    protect n = M.member n <$> readTVarIO (grants s) >>= require . not
