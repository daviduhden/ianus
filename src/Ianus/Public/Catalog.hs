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

module Ianus.Public.Catalog (
    Language (..),
    Permission (..),
    parsePermissions,
    permissionName,
    parseOperator,
    needsConfirmation,
    helpText,
    information,
    translate,
) where

import Control.Monad (guard)
import qualified Data.ByteString as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.List (nub)
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Ianus.Protocol (Command (..), ProfileField (..), mutating, parseContactId)

data Language = English | Spanish deriving (Eq, Show)

translate :: Language -> Text -> Text -> Text
translate English en _ = en
translate Spanish _ es = es

data Permission
    = StatusRead
    | ContactsRead
    | ContactsManage
    | GroupsRead
    | GroupsManage
    | InvitationsCreate
    | InvitationsManage
    | MessagesRead
    | MessagesSend
    | ProfileRead
    | ProfileManage
    | AddressManage
    deriving (Eq, Ord, Enum, Bounded, Show)

permissionName :: Permission -> Text
permissionName permission = case permission of
    StatusRead -> "status.read"
    ContactsRead -> "contacts.read"
    ContactsManage -> "contacts.manage"
    GroupsRead -> "groups.read"
    GroupsManage -> "groups.manage"
    InvitationsCreate -> "invitations.create"
    InvitationsManage -> "invitations.manage"
    MessagesRead -> "messages.read"
    MessagesSend -> "messages.send"
    ProfileRead -> "profile.read"
    ProfileManage -> "profile.manage"
    AddressManage -> "address.manage"

-- Keep the role definitions explicit. Future capabilities and access to
-- private correspondence must never be granted by an enum range.
parsePermissions :: Text -> Maybe [Permission]
parsePermissions raw = case raw of
    "observer" -> Just observer
    "moderator" -> Just moderator
    "administrator" -> Just (moderator ++ [ProfileManage, AddressManage])
    _ -> do
        guard (T.length raw <= 512)
        let names = T.splitOn "," raw
        guard (length names <= length known && names == nub names)
        traverse (`lookup` known) names
  where
    observer = [StatusRead, ContactsRead, GroupsRead, ProfileRead]
    moderator = observer ++ [ContactsManage, GroupsManage, InvitationsCreate, InvitationsManage]
    known = [(permissionName p, p) | p <- [minBound .. maxBound]]

-- Closed set of argument shapes. No local file loading, control frames
-- or local confirmation flags.
data Form = Fixed Command | Entity (Int64 -> Command) | Value (Text -> Command) | Message
data Spec = Spec Permission Text Form

catalog :: [Spec]
catalog =
    [ Spec StatusRead "!admin status" (Fixed Status)
    , Spec InvitationsCreate "!admin invitation create" (Fixed CreateInvitation)
    , Spec StatusRead "!health" (Fixed Status)
    , Spec ContactsRead "!contacts list" (Fixed Contacts)
    , Spec ContactsRead "!contacts list --after" (Entity ContactsAfter)
    , Spec ContactsRead "!contacts pending" (Fixed Pending)
    , Spec ContactsRead "!contacts pending --after" (Entity PendingAfter)
    , Spec ContactsRead "!contacts show" (Entity ContactShow)
    , Spec ContactsManage "!contacts accept" (Entity Accept)
    , Spec ContactsManage "!contacts reject" (Entity RejectRequest)
    , Spec ContactsManage "!contacts remove" (Entity Remove)
    , Spec GroupsRead "!group list" (Fixed Groups)
    , Spec GroupsRead "!group list --after" (Entity GroupsAfter)
    , Spec GroupsRead "!group invitations" (Fixed GroupInvitations)
    , Spec GroupsRead "!group invitations --after" (Entity GroupInvitationsAfter)
    , Spec GroupsRead "!group status" (Entity GroupStatus)
    , Spec GroupsManage "!group link" (Entity GroupLinkFor)
    , Spec GroupsManage "!group accept" (Entity GroupAccept)
    , Spec GroupsManage "!group reject" (Entity GroupReject)
    , Spec GroupsManage "!group reconcile" (Entity GroupReconcile)
    , Spec GroupsManage "!group revoke-link" (Entity GroupRevokeLink)
    , Spec GroupsManage "!group leave" (Entity GroupLeave)
    , Spec InvitationsManage "!invitation list" (Fixed Invitations)
    , Spec InvitationsManage "!invitation list --after" (Entity InvitationsAfter)
    , Spec InvitationsManage "!invitation revoke" (Entity RevokeInvitation)
    , Spec AddressManage "!address revoke" (Fixed Revoke)
    , Spec AddressManage "!address regenerate" (Fixed Regenerate)
    , Spec ProfileRead "!profile show" (Fixed ProfileShow)
    , Spec ProfileManage "!profile update" (Fixed ProfileUpdate)
    , Spec ProfileManage "!profile set-name" (Value $ ProfileSet Name)
    , Spec ProfileManage "!profile set-full-name" (Value $ ProfileSet FullName)
    , Spec ProfileManage "!profile set-description" (Value $ ProfileSet Description)
    , Spec ProfileManage "!profile set-biography" (Value $ ProfileSet Biography)
    , Spec ProfileManage "!profile remove-full-name" (Fixed $ ProfileSet FullName "")
    , Spec ProfileManage "!profile remove-description" (Fixed $ ProfileSet Description "")
    , Spec ProfileManage "!profile remove-biography" (Fixed $ ProfileSet Biography "")
    , Spec ProfileManage "!profile remove-image" (Fixed $ ProfileSet Image "")
    , Spec MessagesRead "!message recent" (Entity Recent)
    , Spec MessagesSend "!message send" Message
    ]

-- Parsing identifies the required grant. The dispatcher must still verify
-- the live sender and authorization before acting and before returning data.
parseOperator :: Text -> Maybe (Permission, Command)
parseOperator input = do
    guard (T.length input <= 4096 && B.length (TE.encodeUtf8 input) <= 4096)
    guard (not $ T.any (\c -> isControl c || c == '\x2028' || c == '\x2029') input)
    listToMaybe $ mapMaybe match catalog
  where
    body = case input of
        "!groups" -> "!group list"
        "!profile" -> "!profile show"
        _ | "!group link " `T.isPrefixOf` input, Just plain <- T.stripSuffix " --qr" input -> plain
        _ -> input
    identifier = parseContactId . TE.encodeUtf8
    value t = do
        guard (not (T.null t) && T.strip t == t)
        guard (all (`notElem` ["--file", "--yes"]) $ T.words t)
        pure t
    match (Spec permission name form) = do
        let argument = T.stripPrefix (name <> " ") body
        command <- case form of
            Fixed cmd -> cmd <$ guard (body == name)
            Entity make -> make <$> (argument >>= identifier)
            Value make -> make <$> (argument >>= value)
            Message -> do
                (key, rest) <- T.breakOn " " <$> argument
                SendText <$> identifier key <*> (T.stripPrefix " " rest >>= value)
        pure (permission, command)

needsConfirmation :: Command -> Bool
needsConfirmation CreateInvitation = False
needsConfirmation command = mutating command

information :: Language -> Text -> Maybe Text
information language input = case input of
    "!about" -> Just $ tr "Ianus is a self-hosted SimpleX invitation gateway. Send !help for commands." "Ianus es un servicio autoalojado de invitaciones de SimpleX. Envía !help para ver los comandos."
    "!source" -> Just "https://github.com/daviduhden/ianus"
    "!license" -> Just "GNU AGPLv3 · https://www.gnu.org/licenses/agpl-3.0.html"
    "!ping" -> Just "Pong"
    "!status" -> Just $ tr "Ianus received your request. Link availability depends on current permissions and service limits." "Ianus recibió tu solicitud. Los enlaces dependen de los permisos y límites vigentes."
    "!privacy" ->
        Just $
            tr
                "SimpleX may store messages before Ianus processes them. The expiry setting is at most one hour. Cleanup is asynchronous and excludes some items. Issued links stay in a separate archive even after revocation. Deletion cannot erase copies held by peers or backups. Keep invitations private."
                "SimpleX puede guardar mensajes antes de que Ianus los procese. El plazo configurado es de una hora como máximo. La limpieza es asíncrona y excluye algunos elementos. Los enlaces emitidos quedan en un registro separado incluso tras revocarlos. El borrado no elimina copias de terceros o de respaldo. Mantén las invitaciones en privado."
    _ -> Nothing
  where
    tr = translate language

-- The group catalog is for local reference only. Help replies are private.
helpText :: Language -> Bool -> [Permission] -> Text -> Text
helpText language group grants topic
    | group = if topic `elem` ["", "group", "link"] then "/link [--qr] · !link [--qr] · !group link [--qr]" else ""
    | T.null topic = T.intercalate "\n" (intro : common ++ contextual ++ operators)
    | null details = tr "No such topic here. Send !help." "Tema no disponible aquí. Envía !help."
    | otherwise = T.intercalate "\n" details
  where
    tr = translate language
    intro = tr "Ianus · Send one new plain text command per message." "Ianus · Envía un comando por mensaje nuevo de texto."
    common =
        [ "!help [topic] · !about · !privacy · !license · !source"
        , "!ping · !status"
        ]
    contextual
        | group = ["!link [--qr] · !group info · !group status", "!group commands · !group link"] ++ delegated
        | otherwise = ["!address [--qr] · !invite [--qr]", "!invite list · !invite status REF · !invite revoke REF", "!language [en|es]"]
    delegated = ["!group revoke-link · !group reconcile" | group && GroupsManage `elem` grants]
    isOperator = not group && not (null grants)
    operators
        | isOperator = ["!admin · !admin permissions · !help admin", "!next · !previous · !cancel · !confirm CODE"]
        | otherwise = []
    details =
        case topic of
            "invite"
                | not group ->
                    [ tr "Send !invite or !invitation create for a new single-use invitation. Share it privately." "Envía !invite o !invitation create para obtener una invitación de un solo uso. Compártela en privado."
                    , "!invite [--qr] · !invite list · !invite status REF · !invite revoke REF"
                    ]
            "address" | not group -> "!address [--qr]" : matching
            "group" | group -> contextual
            "link" | group -> [tr "Send !link or /link for the current group's reusable invitation." "Envía !link o /link para obtener la invitación reutilizable de este grupo.", "!link [--qr]"]
            "language" | not group -> ["!language · !language en · !language es"]
            "admin" | isOperator -> operators ++ adminCommands ++ notifications
            "notifications" | isOperator -> notifications
            _ -> maybe matching pure (information language $ "!" <> topic)
    notifications =
        ["!notifications"]
            ++ ["!notifications enable contacts · !notifications disable contacts" | ContactsRead `elem` grants]
            ++ ["!notifications enable groups · !notifications disable groups" | GroupsRead `elem` grants]
    adminCommands =
        [ name <> suffix form <> (if name == "!group link" then " [--qr]" else "")
        | Spec permission name form <- catalog
        , isOperator
        , permission `elem` grants
        ]
    suffix (Fixed _) = ""
    suffix (Entity _) = " ID"
    suffix (Value _) = " TEXT"
    suffix Message = " ID TEXT"
    matching = filter ((== "!" <> topic) . T.takeWhile (/= ' ')) adminCommands
