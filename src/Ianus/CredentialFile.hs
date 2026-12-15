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
{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE CPP #-}

module Ianus.CredentialFile (credentialAccessOK, matchesServiceReadACL) where

import Data.Bits ((.&.))
import Data.ByteString qualified as B
import Data.ByteString.Builder qualified as Builder
import Data.ByteString.Lazy qualified as L
import System.Posix.Files (FileStatus, fileMode, fileOwner, isRegularFile)
import System.Posix.Types (Fd, UserID)
#ifdef linux_HOST_OS
import Foreign.C.String (CString, withCString)
import Foreign.C.Types (CInt (..), CSize (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr, castPtr)
import System.Posix.Types (CSsize (..))
#endif

-- The caller supplies the status of the same open descriptor used for
-- ACL inspection. Only Linux can establish the narrow root-owned 0440
-- exception below. An unavailable or different ACL fails that exception.
credentialAccessOK :: Fd -> FileStatus -> UserID -> IO Bool
credentialAccessOK fd st uid
    | not (isRegularFile st) || fileOwner st `notElem` [0, uid] = pure False
    | mode .&. 0o077 == 0 = pure True
    | fileOwner st == 0 && uid /= 0 && mode .&. 0o7777 == 0o440 = hasServiceReadACL fd uid
    | otherwise = pure False
  where
    mode = fileMode st

-- Linux UAPI posix_acl_xattr_header and posix_acl_xattr_entry. Match the
-- exact canonical ACL systemd derives from 0400 plus ACL_READ for the user.
-- A stat group bit can represent the ACL mask even when GROUP_OBJ is empty.
matchesServiceReadACL :: UserID -> B.ByteString -> Bool
matchesServiceReadACL uid bytes = uid /= 0 && bytes == expected
  where
    entry tag perms who = Builder.word16LE tag <> Builder.word16LE perms <> Builder.word32LE who
    expected =
        L.toStrict
            $ Builder.toLazyByteString
            $ Builder.word32LE 2
                <> entry 0x01 4 maxBound -- owner: read
                <> entry 0x02 4 (fromIntegral uid) -- named service user: read
                <> entry 0x04 0 maxBound -- owning group: none
                <> entry 0x10 4 maxBound -- effective mask: read
                <> entry 0x20 0 maxBound -- other: none

-- The fixed buffer fits one header and five entries. Only an exact-length
-- read is copied out of the temporary allocation. Short reads and
-- errors never expose uninitialized bytes to the decoder.
hasServiceReadACL :: Fd -> UserID -> IO Bool
#ifdef linux_HOST_OS
hasServiceReadACL fd uid =
  withCString "system.posix_acl_access" $ \name -> allocaBytes aclSize $ \buf -> do
    n <- c_fgetxattr (fromIntegral fd) name buf (fromIntegral aclSize)
    if n == fromIntegral aclSize
      then matchesServiceReadACL uid <$> B.packCStringLen (castPtr buf, aclSize)
      else pure False
  where aclSize = 4 + 5 * 8

foreign import capi unsafe "sys/xattr.h fgetxattr"
  c_fgetxattr :: CInt -> CString -> Ptr () -> CSize -> IO CSsize
#else
hasServiceReadACL _ _ = pure False
#endif
