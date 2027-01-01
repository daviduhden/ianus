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
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Profile (
    ProfileCommand (..),
    profileAdmin,
    profileGuard,
    loadAvatar,
    desiredProfile,
    checkProfilePrivacy,
    createProfile,
    reconcileProfile,
) where

import Codec.Picture.JPEGTurbo qualified as Jpeg
import Codec.Picture.Spng qualified as Png
import Control.Exception (ErrorCall, catch)
import Control.Monad (unless, void, when)
import Data.ByteString.Lazy qualified as LB
import Data.Char (toLower)
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Ianus.Brand (productNameString)
import Ianus.Config
import Ianus.Security (printableName, readTrustedInput, reject)
import Ianus.Simplex.Command (sendChatCmd)
import Simplex.Chat.Controller (ChatCommand (APIUpdateProfile, CreateActiveUser, ShowActiveUser), ChatController, ChatResponse (CRActiveUser, CRUserProfileNoChange, CRUserProfileUpdated), UserProfileUpdateSummary (UserProfileUpdateSummary, updateFailures, updateSuccesses))
import Simplex.Chat.Image (cropToSquare, decodeResizable, resizeImageDataUri)
import Simplex.Chat.Library.Commands (maxProfileImageSize)
import Simplex.Chat.Markdown (hasObfuscatedSimplexLink)
import Simplex.Chat.Protocol (ChatMessage (ChatMessage), ChatMsgEvent (XInfo), EncodedChatMessage (..), encodeChatMessage, maxEncodedInfoLength, supportedChatVRange)
import Simplex.Chat.Types (BoolDef (..), ChatPeerType (CPTBot), ImageData (ImageData), NewUser (NewUser), Profile (Profile, badge, contactDomain, contactLink, description, displayName, fullName, image, peerType, preferences, shortDescr), User (User, profile, userId), fromLocalProfile, profileFromName)
import Simplex.Chat.Types.Preferences (FeatureAllowed (FANo), FilesPreference (FilesPreference), Preferences (files), emptyChatPrefs)
import System.FilePath (takeExtension)

data ProfileCommand
    = ShowProfile
    | UpdateProfile
    | SetName T.Text
    | SetFullName T.Text
    | SetDescription T.Text
    | SetBiography T.Text
    | SetImage FilePath
    | RemoveDescription
    | RemoveBiography
    | RemoveImage

-- Both header inspection and pixel conversion consume the same bounded input.
-- Re-encoding copies pixels and, when recognized, the stock P3 colour profile.
loadAvatar :: FilePath -> IO ImageData
loadAvatar path = convert `catch` encoderFailed
  where
    encoderFailed :: ErrorCall -> IO ImageData
    encoderFailed _ = reject "Cannot encode profile image."
    checked :: Either String a -> IO a
    checked = either (const $ reject "Invalid profile image.") pure
    convert = do
        either reject pure $ validateImagePath (T.pack path)
        let ext = map toLower (takeExtension path)
        unless (ext `elem` [".jpg", ".jpeg", ".png"]) $ reject "Use a JPEG or PNG profile image."
        bytes <- readTrustedInput path (3 * 1024 * 1024)
        (w, h) <-
            if ext == ".png"
                then do
                    hdr <- Png.readPngHeader bytes >>= checked
                    pure (Png.pngWidth hdr, Png.pngHeight hdr)
                else do
                    hdr <- Jpeg.readJpegHeader bytes >>= checked
                    pure (Jpeg.jpegWidth hdr, Jpeg.jpegHeight hdr)
        unless (w > 0 && h > 0 && w <= 2048 && h <= 2048) $
            reject "Profile image dimensions must be in the range 1 to 2048 pixels per side."
        (picture, colour) <- decodeResizable bytes >>= checked
        encoded <- resizeImageDataUri (fromIntegral maxProfileImageSize) (cropToSquare picture) colour >>= checked
        ImageData <$> either (const $ reject "Invalid encoded profile image.") pure (TE.decodeUtf8' $ LB.toStrict encoded)

optionalText :: T.Text -> Maybe T.Text
optionalText t = if T.null t then Nothing else Just t

desiredProfile :: Config -> IO Profile
desiredProfile cfg = do
    avatar <- if T.null (cfgImage cfg) then pure Nothing else Just <$> loadAvatar (T.unpack $ cfgImage cfg)
    checkWireProfile
        (profileFromName (cfgDisplayName cfg))
            { fullName = cfgFullName cfg
            , shortDescr = optionalText $ cfgDescription cfg
            , description = optionalText $ cfgBiography cfg
            , image = avatar
            , peerType = Just CPTBot
            , preferences = Just emptyChatPrefs{files = Just (FilesPreference FANo)}
            }

-- Mirror the controller's checkInfoSize on the unsigned wire profile.
-- Text and avatar share the connection-info budget. Exclude the badge
-- from this size probe while retaining it on the returned profile.
checkWireProfile :: Profile -> IO Profile
checkWireProfile target = do
    checkProfilePrivacy target
    case encodeChatMessage maxEncodedInfoLength (ChatMessage supportedChatVRange Nothing (XInfo unsigned Nothing)) of
        ECMEncoded _ -> pure target
        ECMLarge -> reject "The combined public profile exceeds the SimpleX connection-info limit."
  where
    unsigned = target{badge = Nothing}

checkProfilePrivacy :: Profile -> IO ()
checkProfilePrivacy Profile{contactLink, contactDomain, displayName, fullName, shortDescr, description} =
    when (isJust contactLink || isJust contactDomain || any hasObfuscatedSimplexLink fields) $
        reject "Public profiles cannot contain SimpleX links or contact domains."
  where
    fields = [displayName, fullName, fromMaybe "" shortDescr, fromMaybe "" description]

createProfile :: ChatController -> Profile -> IO User
createProfile controller initial = do
    let newUser = NewUser (Just initial) False (BoolDef False) (BoolDef False)
    sendChatCmd controller (CreateActiveUser newUser) >>= \case
        Right (CRActiveUser user) -> pure user
        _ -> reject $ "Cannot create the " ++ productNameString ++ " profile."

-- Startup clears public address fields. Preserve badges and other preferences.
managedProfile :: Profile -> Profile -> Profile
managedProfile old@Profile{preferences = existing} Profile{displayName, fullName, shortDescr, description, image} =
    old
        { displayName = displayName
        , fullName = fullName
        , shortDescr = shortDescr
        , description = description
        , image = image
        , peerType = Just CPTBot
        , preferences = Just ((fromMaybe emptyChatPrefs existing){files = Just (FilesPreference FANo)})
        }

reconcileProfile :: ChatController -> User -> Profile -> IO ()
reconcileProfile controller user@User{profile = local} configured =
    void $ applyProfile controller user (managedProfile (fromLocalProfile local) configured)

-- APIUpdateProfile may fail after local persistence while notifying peers.
-- Re-read the controller's current user on every request. It is also the
-- authority after an interrupted command or a failed delivery.
applyProfile :: ChatController -> User -> Profile -> IO T.Text
applyProfile controller User{userId, profile = local} target
    | target == fromLocalProfile local = pure "Profile unchanged."
    | otherwise = do
        void $ checkWireProfile target
        sendChatCmd controller (APIUpdateProfile userId target) >>= \case
            Right CRUserProfileNoChange{} -> pure "Profile unchanged."
            Right (CRUserProfileUpdated _ _ _ UserProfileUpdateSummary{updateSuccesses, updateFailures}) ->
                pure $
                    "Profile saved. Contact updates submitted: "
                        <> T.pack (show updateSuccesses)
                        <> ". Failed submissions: "
                        <> T.pack (show updateFailures)
                        <> "."
            _ -> reject "Profile update unconfirmed. Inspect the active profile before retrying."

profileGuard :: ChatController -> IO (IO ())
profileGuard controller = do
    -- Display output loses image bytes and normalizes some text. Compare
    -- the actual profile and user ID without rendering either in a reply.
    let readCurrent =
            sendChatCmd controller ShowActiveUser >>= \case
                Right (CRActiveUser User{userId, profile = local}) -> pure (userId, fromLocalProfile local)
                _ -> reject "Cannot read the active profile."
    before <- readCurrent
    pure $ readCurrent >>= \actual -> unless (actual == before) $ reject "Profile changed."

-- Only UpdateProfile reloads configuration. Individual changes leave the
-- file untouched and can be superseded by later reconciliation.
profileAdmin :: ChatController -> IO Config -> ProfileCommand -> IO T.Text
profileAdmin controller reload command =
    sendChatCmd controller ShowActiveUser >>= \case
        Right (CRActiveUser user@User{profile = local}) -> do
            let current = fromLocalProfile local
                change target = applyProfile controller user target
                validated validator t next = either reject pure (validator t) >> change (next t)
            case command of
                ShowProfile -> pure $ displayProfile current
                UpdateProfile -> reload >>= desiredProfile >>= change . managedProfile current
                SetName t -> validated validateDisplayName t $ \v -> current{displayName = v}
                SetFullName t -> validated validateFullName t $ \v -> current{fullName = v}
                SetDescription t -> validated validateDescription t $ \v -> current{shortDescr = optionalText v}
                SetBiography t -> validated validateBiography t $ \v -> current{description = optionalText v}
                SetImage path -> do
                    value <- loadAvatar path
                    change (current{image = Just value})
                RemoveDescription -> change (current{shortDescr = Nothing})
                RemoveBiography -> change (current{description = Nothing})
                RemoveImage -> change (current{image = Nothing})
        _ -> reject "Cannot read the active profile."

displayProfile :: Profile -> T.Text
displayProfile Profile{displayName, fullName, shortDescr, description, image} =
    T.intercalate
        "\n"
        [ "display_name\t" <> printableName displayName
        , "full_name\t" <> printableName fullName
        , "description\t" <> maybe "" printableName shortDescr
        , "biography\t" <> maybe "" printableName description
        , "image\t" <> if isJust image then "present" else "absent"
        ]
