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
module Ianus.Security (
    AdminError (..),
    reject,
    ensurePrivateDirectory,
    checkPrivateDirectory,
    checkStateLocation,
    checkControlSocket,
    trustedConfigPath,
    readTrustedInput,
    credential,
    readPrivateCredential,
    printableName,
) where

import Control.Exception (Exception, bracket, bracketOnError, catch, throwIO)
import Control.Monad (unless, when)
import Data.Bits ((.&.))
import Data.ByteString qualified as B
import Data.Char (GeneralCategory (..), generalCategory, isAsciiLower, isAsciiUpper, isDigit, ord)
import Data.List (isPrefixOf)
import Data.Text qualified as T
import Ianus.CredentialFile (credentialAccessOK)
import Ianus.Database (postgres)
import Numeric (showHex)
import System.Directory (canonicalizePath, getCurrentDirectory)
import System.Environment (lookupEnv)
import System.FilePath (dropTrailingPathSeparator, isAbsolute, splitDirectories, takeDirectory, takeFileName, (</>))
import System.IO (hClose)
import System.IO.Error (catchIOError, isAlreadyExistsError)
import System.Posix.Directory qualified as D
import System.Posix.Files
import System.Posix.IO
import System.Posix.Types (UserID)
import System.Posix.User (getEffectiveUserID)

-- Only these operator-facing errors may reach a terminal. Upstream exceptions
-- can contain chat content, server passwords or database connection details.
newtype AdminError = AdminError String deriving (Show)
instance Exception AdminError

reject :: String -> IO a
reject = throwIO . AdminError

ensurePrivateDirectory :: FilePath -> IO ()
ensurePrivateDirectory path = do
    uid <- getEffectiveUserID
    checkParents [0, uid] path
    D.createDirectory path 0o700 `catch` \err ->
        unless (isAlreadyExistsError err) (ioError err)
    verifyDirectory uid path

-- Deployment checks must not create runtime/state paths or acquire locks.
checkPrivateDirectory :: FilePath -> IO ()
checkPrivateDirectory path = do
    uid <- getEffectiveUserID
    checkParents [0, uid] path
    verifyDirectory uid path
    available <- fileAccess path True True True
    unless available $ reject "The service needs read, write and search access to its private directories."

verifyDirectory :: UserID -> FilePath -> IO ()
verifyDirectory uid path = do
    st <- getSymbolicLinkStatus (dropTrailingPathSeparator path)
    unless (isDirectory st && fileOwner st == uid && fileMode st .&. 0o077 == 0) $
        reject "Use a private directory owned by the daemon account (mode 0700)."

-- Follow each symlink explicitly so both its owner and the directories
-- traversed inside its target are checked. A sticky directory protects an
-- entry only from users other than its owner.
checkParents :: [UserID] -> FilePath -> IO ()
checkParents trusted path = do
    let leaf = dropTrailingPathSeparator path
    unless (isAbsolute leaf && takeFileName leaf `notElem` ["", ".", ".."]) $
        reject "A trusted path must be absolute and end in a name."
    checkDirectory =<< getFileStatus "/"
    walk "/" (0 :: Int) $ components (takeDirectory leaf)
  where
    components = filter (/= "/") . splitDirectories
    walk _ _ [] = pure ()
    walk dir hops ("." : rest) = walk dir hops rest
    walk dir hops (".." : rest) = walk (takeDirectory dir) hops rest
    walk dir hops (component : rest) = do
        let entry = dir </> component
        st <- getSymbolicLinkStatus entry
        if isSymbolicLink st
            then do
                unless (fileOwner st `elem` trusted && hops < 40) $ reject unsafe
                target <- readSymbolicLink entry
                walk (if isAbsolute target then "/" else dir) (hops + 1) (components target ++ rest)
            else checkDirectory st >> walk entry hops rest
    checkDirectory st = do
        let mode = fileMode st
            stickyRoot = fileOwner st == 0 && mode .&. 0o1000 /= 0
        unless (isDirectory st && fileOwner st `elem` trusted && (mode .&. 0o022 == 0 || stickyRoot)) $
            reject unsafe
    unsafe = "A path ancestor has unsafe ownership or permissions."

-- Sticky public directories can protect an existing private subtree, but
-- are not trusted publication directories for the named policy or secret.
checkFileParents :: [UserID] -> FilePath -> IO ()
checkFileParents trusted file = do
    checkParents trusted file
    parent <- getFileStatus (takeDirectory file)
    unless (fileMode parent .&. 0o022 == 0) $ reject "The input directory permits untrusted writes."

-- An administrator may deploy the TOML or avatar through a symlink. Check the owner
-- of each such entry, including final links in a root-owned sticky directory,
-- and check the directories on both sides before opening the final file.
trustedConfigPath :: UserID -> FilePath -> IO FilePath
trustedConfigPath uid path = do
    absolute <- if isAbsolute path then pure path else (</> path) <$> getCurrentDirectory
    resolve (0 :: Int) absolute
  where
    resolve hops file = do
        checkFileParents [0, uid] file
        st <- getSymbolicLinkStatus file
        if isSymbolicLink st
            then do
                unless (fileOwner st `elem` [0, uid] && hops < 40) $ reject "Unsafe input symlink."
                target <- readSymbolicLink file
                resolve (hops + 1) (takeDirectory file </> target)
            else pure file

-- Check the opened inode and consume only the permitted bytes, including
-- when the file grows between fstat and read. A FIFO cannot stall open.
readTrustedInput :: FilePath -> Int -> IO B.ByteString
readTrustedInput path limit = do
    unless (limit > 0 && limit < maxBound) $ reject "Invalid input size limit."
    uid <- getEffectiveUserID
    trusted <- trustedConfigPath uid path
    let flags = defaultFileFlags{nonBlock = True, cloexec = True, nofollow = True}
        acquire = bracketOnError (openFd trusted ReadOnly flags) closeFd $ \fd -> do
            st <- getFdStatus fd
            unless (isRegularFile st && fileOwner st `elem` [0, uid] && fileMode st .&. 0o022 == 0) $
                reject "Input must be a regular file owned by root or the current user without group or other write access."
            when (fileSize st > fromIntegral limit) $ reject "Input exceeds its size limit."
            fdToHandle fd
    bracket acquire hClose $ \h -> do
        bytes <- B.hGet h (limit + 1)
        when (B.length bytes > limit) $ reject "Input exceeds its size limit."
        pure bytes

-- Supervisors may remove the entire runtime directory when the service
-- stops. Compare components after symlink resolution, including a state
-- directory which will only be created on first use.
checkStateLocation :: FilePath -> FilePath -> IO ()
checkStateLocation runtime state = do
    runtimeParts <- splitDirectories <$> canonicalizePath runtime
    stateParts <- splitDirectories <$> canonicalizePath state
    when (runtimeParts `isPrefixOf` stateParts) $
        reject "The persistent state directory must be outside the runtime directory."

checkControlSocket :: FilePath -> IO ()
checkControlSocket dir = do
    uid <- getEffectiveUserID
    checkParents [0, uid] dir
    st <- getSymbolicLinkStatus (dropTrailingPathSeparator dir)
    -- A root administrator can trust the default service directory created in
    -- a root-controlled /run without a potentially remote name-service lookup.
    defaultService <-
        if uid == 0 && dir == "/run/ianus"
            then do
                parent <- getFileStatus "/run"
                pure $ fileOwner parent == 0 && fileMode parent .&. 0o022 == 0
            else pure False
    unless (isDirectory st && (fileOwner st == uid || defaultService) && fileMode st .&. 0o077 == 0) $
        reject "Unsafe control directory. Run administration as the daemon account."
    sock <- getSymbolicLinkStatus (dir </> "control.sock")
    unless (isSocket sock && fileOwner sock == fileOwner st && fileMode sock .&. 0o077 == 0) $
        reject "Unsafe control socket."

-- The switch is storage.encrypted, which controls SQLCipher only. False
-- still requires a libpq credential in a PostgreSQL build. Each decoder
-- allows one trailing LF for credentials written by line-oriented tools.
credential :: Bool -> IO B.ByteString
credential False | postgres = do
    raw <- readPrivateCredential "postgres-dsn" 4097
    let dsn = maybe raw id (B.stripSuffix (B.singleton 10) raw)
    when (B.null dsn || B.length dsn > 4096 || B.all (== 32) dsn || B.any (\c -> c < 32 || c > 126) dsn) $
        reject "Expected a single ASCII libpq connection string in postgres-dsn."
    pure dsn
credential False = pure B.empty
credential True = do
    raw <- readPrivateCredential "db-key" 257
    let key = maybe raw id (B.stripSuffix (B.singleton 10) raw)
    when (B.length key < 32 || B.length key > 256 || B.any (\c -> c < 33 || c > 126) key) $
        reject "Use 32 to 256 printable non-space ASCII bytes in db-key, with an optional final LF."
    pure key

-- Credential references are single names under the supervisor's directory.
-- Unlike an avatar, the final component may not be a symlink. After a
-- successful fdToHandle the handle owns the descriptor and closes it.
readPrivateCredential :: String -> Int -> IO B.ByteString
readPrivateCredential name maxBytes = do
    unless (not (null name) && length name <= 128 && all valid name && maxBytes > 0 && maxBytes <= 1048576) $
        reject "Invalid credential reference."
    dir <- lookupEnv "CREDENTIALS_DIRECTORY" >>= maybe (reject missing) pure
    unless (isAbsolute dir) $ reject missing
    let path = dir </> name
        flags = defaultFileFlags{nofollow = True, cloexec = True, nonBlock = True}
        acquire = do
            uid <- getEffectiveUserID
            checkFileParents [0, uid] path
            bracketOnError (openFd path ReadOnly flags) closeFd $ \fd -> do
                st <- getFdStatus fd
                allowed <- credentialAccessOK fd st uid
                unless allowed $ reject "Credentials must be readable only by root or the daemon."
                fdToHandle fd
    ( bracket acquire hClose $ \h -> do
            raw <- B.hGet h (maxBytes + 1)
            when (B.null raw || B.length raw > maxBytes) $ reject "Credential length is outside the permitted range."
            pure raw
        )
        `catchIOError` const (reject missing)
  where
    valid c = isAsciiLower c || isAsciiUpper c || isDigit c || c == '-'
    missing = "A required private credential is unavailable. Check CREDENTIALS_DIRECTORY."

-- Keep the tab-separated listing single-line and make each substitution
-- distinguishable from a literal escape sequence supplied by a contact.
printableName :: T.Text -> T.Text
printableName = T.concatMap render
  where
    render '\\' = T.pack "\\\\"
    render c
        | generalCategory c `elem` [Control, Format, LineSeparator, ParagraphSeparator]
            || c == '\x034f' =
            T.pack ("\\u{" ++ showHex (ord c) "}")
        | otherwise = T.singleton c
