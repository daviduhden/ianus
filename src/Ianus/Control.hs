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
{-# LANGUAGE ScopedTypeVariables #-}

module Ianus.Control (
    Command (..),
    withListener,
    serve,
    request,
    parseCommand,
    parseContactId,
    notifyReady,
) where

import Control.Concurrent (threadDelay)
import Control.Exception (Exception, Handler (..), IOException, bracket, bracketOnError, catches, finally, onException, throwIO)
import Control.Monad (unless, void, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (castPtr, plusPtr)
import Ianus.Protocol
import Ianus.RateLimit (admit, newLimiter)
import Ianus.Security (AdminError (..), checkControlSocket, reject)
import Network.Socket
import qualified Network.Socket.ByteString as NS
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
    -- A shutdown request is sticky. Finish the current response when possible
    -- and check the stop bit before accepting another client.
    loop budget = do
        done <- stopping
        unless done $ bracket (fst <$> accept listener) close (respond budget) >> loop budget
    respond budget client = do
        let send parts = void $ timeout 5000000 $ mapM_ (NS.sendAll client) parts
            perform = do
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

request :: FilePath -> Command -> IO T.Text
request dir cmd = bracket (socket AF_UNIX Stream defaultProtocol) close $ \sock -> do
    let frame = encodeRequest cmd
    when (B.length frame > requestLimit) $ reject "Request exceeds the local control limit."
    checkUnixPath (dir </> "control.sock")
    checkControlSocket dir
    owner <- fileOwner <$> getSymbolicLinkStatus dir
    timely 5000000 $ connect sock (SockAddrUnix $ dir </> "control.sock")
    requirePeer [owner] sock
    when (mutating cmd) $ do
        ready <- timeout 5000000 (NS.sendAll sock mutationHello >> NS.recv sock 1)
        unless (ready == Just mutationReady) $
            reject "Daemon busy or incompatible. The operation was not submitted."
    -- Once a write has been attempted, EOF can deliver a complete command
    -- even when the caller fails to receive its acknowledgement.
    let exchange = do
            timely 5000000 $ NS.sendAll sock frame >> shutdown sock ShutdownSend
            readReply sock
        unconfirmed diagnostic =
            exchange
                `catches` [ Handler $ \(_ :: IOException) -> reject diagnostic
                          , Handler $ \(_ :: AdminError) -> reject diagnostic
                          ]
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

-- Sanitize at both ends: raw local clients also receive only fixed messages.
publicReason :: B.ByteString -> B.ByteString
publicReason reason
    | reason `elem` publicReasons = reason
    | otherwise = "The local service could not complete the request."
  where
    publicReasons =
        [ "Local control rate limit reached."
        , "Local control request timed out."
        , "Invalid control request."
        , "This operation requires a current Ianus CLI."
        , "The permanent address is revoked."
        , "Active direct contact not found."
        , "Group invitation mode is disabled."
        , "Direct contact administration is disabled in group invitation mode."
        , "Multiple eligible groups. Use 'ianus group link ID'."
        , "The configured group invitation is unavailable or violates relay policy."
        , "Permanent address relay is outside the configured SMP policy."
        , "The outstanding invitation limit has been reached."
        , "Link registry writes suspended. Check storage and restart."
        , "Outstanding invitation not found."
        , "The invitation queues do not meet the configured relay policy."
        , "Pending request not found."
        , "The contact limit has been reached."
        , "Admission rate limit reached. Try later."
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
