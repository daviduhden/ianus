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

module Ianus.Control (
    Command (..),
    withListener,
    serve,
    request,
    authorizedRequest,
    parseCommand,
    parseContactId,
    notifyReady,
) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (concurrently)
import Control.Exception (Exception, Handler (..), IOException, bracket, bracketOnError, catches, finally, onException, throwIO)
import Control.Monad (unless, void, when)
import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as C
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (castPtr, plusPtr)
import Ianus.InvitationRole (RoleError (..), roleError)
import Ianus.Protocol
import Ianus.RateLimit (admit, newLimiter)
import Ianus.Security (AdminError (..), checkControlSocket, reject)
import Network.Socket
import Network.Socket.ByteString qualified as NS
import System.Directory (removeFile)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.Posix.Files (deviceID, fileID, fileOwner, getSymbolicLinkStatus, isSocket, setFileMode)
import System.Posix.Types (UserID)
import System.Posix.User (getEffectiveUserID)
import System.Timeout (timeout)

-- The daemon holds the runtime directory lock from before stale socket
-- cleanup until after the listener and all accepted clients are closed.
withListener :: FilePath -> (Socket -> IO a) -> IO a
withListener dir action = bracket acquire release (action . fst)
  where
    path = dir </> "control.sock"
    acquire = bracketOnError (socket AF_UNIX Stream defaultProtocol) close $ \sock -> do
        checkUnixPath path
        removeStale
        bind sock (SockAddrUnix path)
        bound <- getSymbolicLinkStatus path
        (setFileMode path 0o600 >> listen sock 16) `onException` removeBound bound
        pure (sock, bound)
    removeStale =
        ( do
            st <- getSymbolicLinkStatus path
            uid <- getEffectiveUserID
            unless (isSocket st && fileOwner st == uid) $
                reject "The control path must contain a socket owned by the daemon."
            removeFile path
        )
            `catchIOError` \err -> unless (isDoesNotExistError err) $ ioError err
    -- The pathname can be rebound while a descriptor remains open. Compare
    -- the device and inode captured at bind time before unlinking it.
    removeBound bound =
        ( do
            st <- getSymbolicLinkStatus path
            when (isSocket st && deviceID st == deviceID bound && fileID st == fileID bound) $
                removeFile path
        )
            `catchIOError` \err -> unless (isDoesNotExistError err) $ ioError err
    release (sock, bound) = close sock `finally` removeBound bound

-- A request is one bounded command terminated by a write half-close.
-- A success reply carries '+' followed by its decimal byte length, LF and
-- the UTF-8 payload. A failed or truncated write must never look like a
-- successful export. Error replies start with '-' and a fixed diagnostic.
data OperationTimeout = OperationTimeout deriving (Show)
instance Exception OperationTimeout

serve :: Int -> IO Bool -> Socket -> (Command -> IO T.Text) -> IO ()
serve limit stopping listener handle = newLimiter limit >>= loop
  where
    -- The latch prevents another accept once shutdown is observed. The
    -- daemon can also cancel this loop while a response is in progress.
    loop budget = do
        done <- stopping
        unless done $ bracket (fst <$> accept listener) close (respond budget) >> loop budget
    respond budget client = do
        let send parts = void $ timeout 5000000 $ mapM_ (NS.sendAll client) parts
            perform = do
                -- Charge accepted sockets before reading any peer-controlled bytes.
                -- This budget is independent of the public chat admission windows.
                permitted <- admit budget
                unless permitted $ threadDelay 50000 >> reject "Local control rate limit reached."
                uid <- getEffectiveUserID
                requirePeer [uid, 0] client
                cmd <- timely 5000000 $ receiveCommand client
                -- A timed-out mutation may have been committed. Unwind the
                -- controller and its locks before the supervisor restarts it.
                let expired = if mutating cmd then throwIO OperationTimeout else reject "Local control request timed out."
                timeout 110000000 (handle cmd >>= successFrame) >>= maybe expired pure
        reply <-
            perform
                `catches` [ Handler $ \(AdminError msg) -> pure ["-" <> publicReason (C.pack msg)]
                          , Handler $ \(_ :: IOException) -> pure ["-The operation failed."]
                          ]
        send reply `catchIOError` const (pure ())

-- Count actual UTF-8 bytes before publishing the success header. Encoding
-- large Text values in pieces bounds temporary allocation and avoids copying
-- a complete payload a second time to prepend its header.
successFrame :: T.Text -> IO [B.ByteString]
successFrame = collect 0 []
  where
    collect size pieces rest
        | T.null rest = pure (("+" <> C.pack (show size) <> "\n") : reverse pieces)
        | otherwise = do
            let (part, remaining) = T.splitAt 4096 rest
                encoded = TE.encodeUtf8 part
                total = size + B.length encoded
            when (total > responseLimit) $ reject "The response exceeds the local control limit."
            collect total (encoded : pieces) remaining

-- A connected client may still be in the kernel listen backlog. Require a
-- round trip before accepting a mutation so a client that gives up waiting
-- for a busy daemon cannot leave an executable command in the backlog.
mutationHello, mutationReady :: B.ByteString
mutationHello = B.singleton 0
mutationReady = B.singleton 1

receiveCommand :: Socket -> IO Command
receiveCommand sock = do
    first <- NS.recv sock 1
    let negotiated = first == mutationHello
    bytes <-
        if negotiated
            then NS.sendAll sock mutationReady >> receiveLimited requestLimit sock
            else (first <>) <$> receiveLimited (requestLimit - B.length first) sock
    cmd <- maybe (reject "Invalid control request.") pure $ parseCommand bytes
    when (mutating cmd && not negotiated) $ reject "This operation requires a current Ianus CLI."
    pure cmd

requestFrame :: Command -> IO B.ByteString
requestFrame cmd = do
    let frame = encodeRequest cmd
    when (B.length frame > requestLimit) $ reject "Request exceeds the local control limit."
    pure frame

negotiate :: Socket -> Command -> IO ()
negotiate sock cmd = when (mutating cmd) $ do
    ready <- timeout 5000000 (NS.sendAll sock mutationHello >> NS.recv sock 1)
    unless (ready == Just mutationReady) $
        reject "Daemon busy or incompatible. The operation was not submitted."

-- This one-shot Unix channel shares the CLI framing and readiness checks.
-- It never connects to the privileged listener or spends its local budget.
-- Only the caller retains the authorization context. Revalidate it after
-- both transport workers have finished and before serialized dispatch.
authorizedRequest :: Command -> IO () -> (Command -> IO T.Text) -> IO T.Text
authorizedRequest expected authorize handle = do
    frame <- requestFrame expected
    uid <- getEffectiveUserID
    let release (client, server) = close client `finally` close server
    cmd <- bracket (socketPair AF_UNIX Stream defaultProtocol) release $ \(client, server) -> do
        requirePeer [uid] client
        requirePeer [uid] server
        let submit = negotiate client expected >> NS.sendAll client frame >> shutdown client ShutdownSend
            receive = do
                decoded <- receiveCommand server
                unless (decoded == expected) $ reject "Invalid control request."
                pure decoded
        snd <$> timely 5000000 (concurrently submit receive)
    authorize
    handle cmd

request :: FilePath -> Command -> IO T.Text
request dir cmd = bracket (socket AF_UNIX Stream defaultProtocol) close $ \sock -> do
    frame <- requestFrame cmd
    checkUnixPath (dir </> "control.sock")
    checkControlSocket dir
    owner <- fileOwner <$> getSymbolicLinkStatus dir
    timely 5000000 $ connect sock (SockAddrUnix $ dir </> "control.sock")
    requirePeer [owner] sock
    negotiate sock cmd
    -- Once a write has been attempted, EOF can deliver a complete command
    -- even when the caller fails to receive its acknowledgement.
    let exchange = do
            timely 5000000 $ NS.sendAll sock frame >> shutdown sock ShutdownSend
            readReply sock
        unconfirmed diagnostic = do
            response <-
                exchange
                    `catches` [ Handler $ \(_ :: IOException) -> reject diagnostic
                              , Handler $ \(_ :: AdminError) -> reject diagnostic
                              ]
            case response of
                Left reason | C.pack reason == redactedFailure -> reject diagnostic
                _ -> pure response
        inspectAddress = "Address change unconfirmed. Check service status and run 'ianus address' before retrying."
    result <- case cmd of
        CreateInvitation -> unconfirmed "Invitation creation unconfirmed. Inspect 'ianus invitation list' before retrying."
        Revoke -> unconfirmed inspectAddress
        Regenerate -> unconfirmed inspectAddress
        Remove _ -> unconfirmed "Contact removal unconfirmed. Check service status and run 'ianus contacts list' before retrying."
        SendText _ _ -> unconfirmed "Message submission unconfirmed. Do not retry automatically."
        _
            | mutating cmd -> unconfirmed "Operation unconfirmed. Inspect the active state before retrying."
            | otherwise -> exchange
    either reject pure result

-- A success must consume the entire connection and match the canonical
-- byte count, even if a truncated prefix happens to be valid UTF-8.
readReply :: Socket -> IO (Either String T.Text)
readReply sock = do
    let frameLimit = responseLimit + length (show responseLimit) + 2
    bytes <- timely 120000000 $ receiveLimited frameLimit sock
    case B.uncons bytes of
        Just (43, frame) -> do
            let (declared, body) = C.break (== '\n') frame
                payload = B.drop 1 body
            unless (not (B.null body) && B.length payload <= responseLimit && declared == C.pack (show $ B.length payload)) $
                reject "Incomplete or invalid response from the local service."
            either (const $ reject "Invalid UTF-8 from the local service.") (pure . Right) (TE.decodeUtf8' payload)
        -- Only fixed, recognized diagnostics cross into the operator's terminal.
        Just (45, reason) -> pure (Left $ C.unpack $ publicReason reason)
        _ -> reject "Invalid response from the local service."

-- Only exact safe diagnostics may cross the socket. An unknown failure
-- after a mutation was sent is ambiguous, including a partial error frame.
data ControlFailure = Unconfirmed | Refused | RateLimited | RecoveryRequired | Redacted

redactedFailure :: B.ByteString
redactedFailure = "The local service could not complete the request."

publicReason :: B.ByteString -> B.ByteString
publicReason reason = case classify reason of
    Redacted -> redactedFailure
    _ -> reason
  where
    classify msg
        | msg `elem` uncertain = Unconfirmed
        | msg `elem` ["Local control rate limit reached.", "Admission rate limit reached. Try later."] = RateLimited
        | msg == "Link registry writes suspended. Check storage and restart." = RecoveryRequired
        | msg `elem` map (C.pack . roleError) [GroupRoles, ChannelRoles, ChannelReadOnly, NoContributorLink, DifferentRole, UnsupportedRole] = Refused
        | msg `elem` publicReasons = Refused
        | otherwise = Redacted
    uncertain =
        [ "Invitation creation unconfirmed. Inspect pending invitations before retrying."
        , "Invitation revocation unconfirmed. Inspect pending invitations before retrying."
        , "Message submission unconfirmed. Do not retry automatically."
        , "Profile update unconfirmed. Inspect the active profile before retrying."
        , "Contact acceptance unconfirmed. Inspect contacts and pending requests."
        , "Contact rejection unconfirmed. Inspect pending requests."
        , "Group rejection unconfirmed. Inspect group status before retrying."
        , "Link role update unconfirmed. Inspect the group before retrying."
        , "Group link revocation unconfirmed. Inspect group status before retrying."
        ]
    publicReasons =
        [ "Local control request timed out."
        , "Invalid control request."
        , "Remote administration is disabled."
        , "Invalid operator permissions."
        , "Operator not found."
        , "Operator limit reached."
        , "A single active direct connection is required."
        , "This operation requires a current Ianus CLI."
        , "The permanent address is revoked."
        , "Active direct contact not found."
        , "Group invitation mode is disabled."
        , "Direct contact administration is disabled in group invitation mode."
        , "Multiple eligible groups. Use 'ianus group link ID'."
        , "The configured group invitation is unavailable or violates relay policy."
        , "Permanent address relay is outside the configured SMP policy."
        , "The outstanding invitation limit has been reached."
        , "Outstanding invitation not found."
        , "The invitation queues do not meet the configured relay policy."
        , "Pending request not found."
        , "The contact limit has been reached."
        , "Address is revoked or unavailable."
        , "Invalid message. Use up to 4096 UTF-8 bytes of plain text."
        , "Invalid profile.display_name."
        , "Invalid profile.full_name."
        , "Invalid short description (maximum 160 characters)."
        , "Invalid biography (maximum 2048 characters)."
        , "The combined public profile exceeds the SimpleX connection-info limit."
        , "Profile image dimensions must be in the range 1 to 2048 pixels per side."
        , "Use a JPEG or PNG profile image."
        , "Invalid profile image."
        , "Input exceeds its size limit."
        , "Use a current CLI to page through contacts."
        , "The response exceeds the local control limit."
        ]

-- On Linux and BSD the kernel reports the credentials of the connected
-- AF_UNIX peer. Refuse an unavailable UID before exchanging request data.
requirePeer :: [UserID] -> Socket -> IO ()
requirePeer allowed sock = do
    (_, uid, _) <- getPeerCredential sock
    unless (maybe False (\u -> toInteger u `elem` map toInteger allowed) uid) $
        reject "Unrecognized local control peer."

-- sockaddr_un.sun_path is 104 bytes on OpenBSD and 108 on Linux.
checkUnixPath :: FilePath -> IO ()
checkUnixPath path =
    when ('\0' `elem` path || B.length (TE.encodeUtf8 $ T.pack path) >= 104) $
        reject "The control socket path exceeds the portable Unix path limit."

responseLimit :: Int
responseLimit = 8 * 1024 * 1024

timely :: Int -> IO a -> IO a
timely micros action = timeout micros action >>= maybe (reject "Local control request timed out.") pure

-- The scratch allocation lasts only for this call. packCStringLen copies
-- each block before reuse so the returned bytes never alias the buffer.
receiveLimited :: Int -> Socket -> IO B.ByteString
receiveLimited limit sock = allocaBytes capacity $ \buffer -> do
    let collect total used blocks = do
            -- Read one byte beyond the limit to distinguish EOF at the limit
            -- from an oversized frame. Short reads share this scratch buffer.
            let room = min (capacity - used) (limit - total + 1)
            n <- recvBuf sock (buffer `plusPtr` used) room
            let size = used + n
                received = total + n
                copyBlock = B.packCStringLen (castPtr buffer, size)
            if received > limit
                then reject "Control message exceeds the size limit."
                else
                    if n == 0
                        then do
                            tailBlock <- copyBlock
                            pure (B.concat $ reverse (tailBlock : blocks))
                        else
                            if size == capacity
                                then do
                                    block <- copyBlock
                                    collect received 0 (block : blocks)
                                else collect received size blocks
    collect 0 0 []
  where
    capacity = min 4096 (limit + 1)

-- Native sd_notify protocol. Normal interactive and OpenBSD runs lack this
-- environment variable and need no systemd library.
notifyReady :: IO ()
notifyReady = lookupEnv "NOTIFY_SOCKET" >>= maybe (pure ()) send
  where
    send path = bracket (socket AF_UNIX Datagram defaultProtocol) close $ \sock -> do
        target <- case path of
            '@' : rest -> pure $ '\0' : rest
            '/' : _ -> pure path
            _ -> reject "Invalid NOTIFY_SOCKET address."
        NS.sendAllTo sock "READY=1" (SockAddrUnix target)
