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
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module ProfileIntegration (profileIntegration) where

import AvatarFixture (header, metadata, pixels)
import Control.Exception (bracket, try)
import Control.Monad (unless, void)
import qualified Data.ByteString as B
import Ianus.Config (Config, cfgBiography, cfgDescription, cfgFullName, cfgImage)
import Ianus.Profile (ProfileCommand (..), checkProfilePrivacy, desiredProfile, profileAdmin)
import Ianus.Security (AdminError)
import Ianus.Simplex (Gateway, getAddress, listContacts, sendChatCmd, withProfileController)
import Simplex.Chat.Controller (ChatCommand (ShowActiveUser), ChatResponse (CRActiveUser))
import Simplex.Chat.Types (Profile (Profile, contactDomain, contactLink, description, displayName, fullName, image, shortDescr), User (User, agentUserId, profile, userId), fromLocalProfile, localProfileId)
import System.Directory (removeDirectoryRecursive)
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import System.Posix.Temp (mkdtemp)

-- Exercise the gateway's typed profile administration path without opening a
-- second database handle. The caller has already connected two distinct peers.
profileIntegration :: Config -> Gateway -> IO ()
profileIntegration cfg gw = bracket (mkdtemp "/tmp/ianus-profile-") removeDirectoryRecursive $ \dir -> do
    let isMutation ShowProfile = False
        isMutation _ = True
        execute config cmd = withProfileController gw (isMutation cmd) $ \_ cc -> profileAdmin cc (pure config) cmd
        -- Compare all three identifiers separately from the visible profile.
        -- Recreating a user could reproduce the public fields while breaking
        -- existing connections.
        snapshot = withProfileController gw False $ \_ cc ->
            sendChatCmd cc ShowActiveUser >>= \case
                Right (CRActiveUser User{userId, agentUserId, profile}) ->
                    pure ((userId, agentUserId, localProfileId profile), fromLocalProfile profile)
                _ -> fail "Cannot inspect active profile."
        ensure label ok = unless ok $ fail label
        path = dir </> "avatar.png"
    address <- getAddress gw
    contacts <- listContacts gw
    ensure "Live profile fixture requires a published address and two contacts." (address /= Nothing && length contacts == 2)
    (identity, original) <- snapshot
    case original of
        Profile{contactLink = Nothing, contactDomain = Nothing} -> pure ()
        _ -> fail "The active profile advertises contact information."
    exposed <- try (checkProfilePrivacy original{description = address}) :: IO (Either AdminError ())
    ensure "The public biography accepted the private contact URI." $ either (const True) (const False) exposed
    let Profile{displayName = originalName} = original
        nextName = if originalName == "IanusRenamed" then "IanusRenamedAgain" else "IanusRenamed"
    void $ execute cfg (SetName nextName)
    (renamedIdentity, renamed@Profile{displayName = actualName}) <- snapshot
    ensure
        "Renaming the profile changed its identity or lost the public name."
        (renamedIdentity == identity && actualName == nextName)
    invalid <- try (void $ execute cfg $ SetFullName "First\x2028Second") :: IO (Either AdminError ())
    ensure "A multiline full name reached the controller." $ either (const True) (const False) invalid
    ensure "Rejected update altered the active profile." . (== (identity, renamed)) =<< snapshot
    B.writeFile path (header <> metadata <> pixels)
    setFileMode path 0o600
    let updated =
            cfg
                { cfgFullName = "Updated Ianus"
                , cfgDescription = "Short public summary"
                , cfgBiography = "First line\n二"
                , cfgImage = ""
                }
    void $ execute updated UpdateProfile
    void $ execute updated (SetImage path)
    (_, Profile{fullName, shortDescr, description, image}) <- snapshot
    ensure
        "Update lost or mixed public profile fields."
        ( fullName == "Updated Ianus"
            && shortDescr == Just "Short public summary"
            && description == Just "First line\n二"
            && image /= Nothing
        )
    void $ execute updated RemoveDescription
    (_, Profile{shortDescr = summary, description = bio}) <- snapshot
    ensure "Removing the short description changed the biography." (summary == Nothing && bio == Just "First line\n二")
    void $ execute updated RemoveBiography
    void $ execute updated RemoveImage
    (_, Profile{description = cleared, image = avatar}) <- snapshot
    ensure "Optional attributes survived explicit removal." (cleared == Nothing && avatar == Nothing)
    void $ execute cfg UpdateProfile
    unchanged <- execute cfg UpdateProfile
    ensure "Second declarative reconciliation made a redundant update." (unchanged == "Profile unchanged.")
    (identityAfter, restored) <- snapshot
    expected <- desiredProfile cfg
    ensure
        "Profile update changed identity or failed to restore the public fields."
        (identityAfter == identity && restored == original && samePublicFields restored expected)
    ensure "Profile update changed the address." . (== address) =<< getAddress gw
    ensure "Profile update changed the active contact set." . (== contacts) =<< listContacts gw
  where
    samePublicFields
        Profile{shortDescr = s, description = d, image = i}
        Profile{shortDescr = s', description = d', image = i'} =
            (s, d, i) == (s', d', i')
