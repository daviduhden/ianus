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

module Ianus.Diagnostic (ControlFailure (..), classifyFailure, publicReason, redactedFailure) where

import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as C
import Ianus.Brand (productNameString)
import Ianus.InvitationRole (RoleError (..), roleError)

-- Only exact safe diagnostics may cross the socket. An unknown failure
-- after a mutation was sent is ambiguous, including a partial error frame.
data ControlFailure = Unconfirmed | Refused | RoleFailure RoleError | InvitationMissing | AddressMissing | TargetMissing | RateLimited | RecoveryRequired | Redacted

redactedFailure :: B.ByteString
redactedFailure = "The local service could not complete the request."

publicReason :: B.ByteString -> B.ByteString
publicReason reason = case classifyFailure reason of
    Redacted -> redactedFailure
    _ -> reason

classifyFailure :: B.ByteString -> ControlFailure
classifyFailure msg
    | msg `elem` uncertain = Unconfirmed
    | msg `elem` ["Local control rate limit reached.", "Admission rate limit reached. Try later."] = RateLimited
    | msg == "Link registry writes suspended. Check storage and restart." = RecoveryRequired
    | Just problem <- lookup msg [(C.pack (roleError e), e) | e <- [GroupRoles, ChannelRoles, ChannelReadOnly, NoContributorLink, DifferentRole, UnsupportedRole]] = RoleFailure problem
    | msg == "Outstanding invitation not found." = InvitationMissing
    | msg == "Address is revoked or unavailable." = AddressMissing
    | msg `elem` ["The configured group invitation is unavailable or violates relay policy.", "Pending request not found.", "Active direct contact not found.", "Direct contact administration is disabled in group invitation mode."] = TargetMissing
    | msg `elem` publicReasons = Refused
    | otherwise = Redacted
  where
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
        , "Source worker busy."
        , "Remote administration is disabled."
        , "Invalid operator permissions."
        , "Operator not found."
        , "Operator limit reached."
        , "A single active direct connection is required."
        , "This operation requires a current " <> C.pack productNameString <> " CLI."
        , "The permanent address is revoked."
        , "Group invitation mode is disabled."
        , "Multiple eligible groups. Use 'ianus group link ID'."
        , "Permanent address relay is outside the configured SMP policy."
        , "The outstanding invitation limit has been reached."
        , "The invitation queues do not meet the configured relay policy."
        , "The contact limit has been reached."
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
