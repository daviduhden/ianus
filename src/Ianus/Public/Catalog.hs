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
    directHelp,
    groupHelp,
    directInformation,
    information,
) where

import Control.Monad (guard)
import Data.ByteString qualified as B
import Data.Char (isControl)
import Data.Int (Int64)
import Data.List (nub)
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Version (showVersion)
import Ianus.Brand (productName)
import Ianus.InvitationRole (parseRole)
import Ianus.Protocol (Command (..), ProfileField (..), mutating, parseContactId)
import Ianus.Public.Language (Language (..))
import Ianus.Public.Language qualified as L
import Paths_ianus (version)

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
data Form
    = Fixed Command
    | Entity (Int64 -> Command)
    | Value (Text -> Command)
    | Message
    | GroupLinkCommand
    | GroupSetLinkRoleCommand
data Spec = Spec Permission Text Form

-- These entries drive both parsing and permission-filtered help. The
-- direct dispatcher handles personal commands first, so an operator's
-- explicit invitation creation command needs the admin prefix.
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
    , Spec GroupsRead "!group link-info" (Entity GroupLinkInfo)
    , Spec GroupsRead "!group status" (Entity GroupStatus)
    , Spec GroupsManage "!group link" GroupLinkCommand
    , Spec GroupsManage "!group set-link-role" GroupSetLinkRoleCommand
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
        _ -> input
    identifier = parseContactId . TE.encodeUtf8
    value t = do
        guard (not (T.null t) && T.strip t == t)
        guard (all (`notElem` ["--file", "--yes"]) $ T.words t)
        pure t
    tokens argument = do
        raw <- argument
        guard (not (T.null raw) && T.strip raw == raw)
        let parts = T.splitOn " " raw
        guard (all (not . T.null) parts)
        pure parts
    match (Spec permission name form) = do
        let argument = T.stripPrefix (name <> " ") body
        command <- case form of
            Fixed cmd -> cmd <$ guard (body == name)
            Entity make -> make <$> (argument >>= identifier)
            Value make -> make <$> (argument >>= value)
            Message -> do
                (key, rest) <- T.breakOn " " <$> argument
                SendText <$> identifier key <*> (T.stripPrefix " " rest >>= value)
            GroupLinkCommand -> do
                parts <- tokens argument
                case parts of
                    [gid] -> GroupLinkFor <$> identifier gid
                    [gid, "--qr"] -> GroupLinkFor <$> identifier gid
                    [gid, role] -> GroupLinkRole . Just <$> identifier gid <*> parseRole role
                    [gid, role, "--qr"] -> GroupLinkRole . Just <$> identifier gid <*> parseRole role
                    _ -> Nothing
            GroupSetLinkRoleCommand -> do
                parts <- tokens argument
                case parts of
                    [gid, role] -> GroupSetLinkRole <$> identifier gid <*> parseRole role
                    _ -> Nothing
        pure (permission, command)

-- Creation uses the guarded invitation reply path directly. Its rate and
-- capacity checks still apply even though there is no confirmation ticket.
needsConfirmation :: Command -> Bool
needsConfirmation CreateInvitation = False
needsConfirmation command = mutating command

information :: Language -> Text -> Maybe Text
information language input = case input of
    "!about" -> Just $ tr L.About
    "!source" -> Just "https://github.com/daviduhden/ianus"
    "!license" -> Just "GNU AGPLv3 · https://www.gnu.org/licenses/agpl-3.0.html"
    "!ping" -> Just "Pong"
    "!version" -> Just $ productName <> " version " <> T.pack (showVersion version)
    "!permissions" ->
        Just $
            L.translate
                language
                "Private chat. Manage your own invitations here. Operator commands require a separate grant."
                "Chat privado. Gestiona tus propias invitaciones aquí. Los comandos de operador requieren autorización aparte."
                "Личный чат. Здесь можно управлять своими приглашениями. Команды оператора требуют отдельных прав."
                "私聊中可以管理自己的邀请。操作员命令需要另行授权。"
    "!status" -> Just $ tr L.PublicStatus
    "!privacy" -> Just $ tr L.Privacy
    _ -> Nothing
  where
    tr = L.render language

-- Keep group help independent of private grants and contact data.
groupHelp :: Language -> Text -> Text
groupHelp lang topic = case topic of
    "link" ->
        link
            <> "\n"
            <> tr
                "One reusable link. Channels use observer. Requests never change an existing role."
                "Un enlace reutilizable. Los canales usan observer. Las solicitudes nunca cambian un rol existente."
                "Одна постоянная ссылка. Для каналов используется observer. Запрос не меняет текущую роль."
                "只有一个可重复使用的链接。频道使用 observer。请求不会更改现有角色。"
    "address" ->
        address
            <> "\n"
            <> tr
                "My permanent contact address, only where everyone can send direct messages."
                "Mi dirección de contacto permanente, solo si todos pueden enviar mensajes directos."
                "Мой постоянный адрес, только если всем разрешены личные сообщения."
                "仅当所有人都能发送私信时才提供我的长期联系地址。"
    "source" -> "/source · !source · GitHub main (ianus.tar.gz)"
    "language" -> L.languageName lang
    "permissions" ->
        tr
            "Active participants can request enabled commands here while I am an admin or owner. Group roles grant no operator access."
            "Los participantes activos pueden usar los comandos habilitados si soy administrador o propietario. Los roles del grupo no dan acceso de operador."
            "Активные участники могут использовать разрешённые команды, пока я администратор или владелец. Роли группы не дают прав оператора."
            "当我是管理员或群主时，活跃成员可以使用已启用的命令。群组角色不授予操作员权限。"
    "info" -> groupHelp lang "about"
    _
        | topic `elem` ["about", "version", "license", "privacy"], Just text <- information lang ("!" <> topic) -> text
        | topic `elem` ["", "help", "group", "commands"] ->
            T.intercalate
                "\n"
                [ tr "Send a new message with / or !" "Envía un mensaje nuevo con / o !" "Отправьте новое сообщение с / или !" "请用 / 或 ! 发送新消息"
                , link
                , address
                , "/help · /info · /about · /version · /source"
                , "/language · /permissions · /privacy · /license"
                ]
        | otherwise -> L.render lang L.NoTopic <> " · !help"
  where
    tr = L.translate lang
    link = "/link · !link · `/link [member|observer] [qr]`"
    address = "/address · !address · `/address qr`"

helpText :: Language -> Bool -> [Permission] -> Text -> Text
helpText language group grants topic
    | group = groupHelp language topic
    | T.null topic = T.intercalate "\n" (intro : common ++ contextual ++ operators)
    | null details = tr L.NoTopic
    | otherwise = T.intercalate "\n" details
  where
    tr = L.render language
    intro = tr L.Intro
    common =
        [ "!help [topic] · !about · !privacy · !license · !source"
        , "!ping · !status"
        ]
    contextual = ["!address [--qr] · !invite [--qr]", "!invite list · !invite status REF · !invite revoke REF", "!language [en|es|ru|zh]"]
    isOperator = not (null grants)
    operators
        | isOperator = ["!admin · !admin permissions · !help admin", "!next · !previous · !cancel · !confirm CODE"]
        | otherwise = []
    details =
        case topic of
            "invite" ->
                [ tr L.InviteHelp
                , "!invite [--qr] · !invite list · !invite status REF · !invite revoke REF"
                ]
            "address" -> "!address [--qr]" : matching
            "language" -> ["!language", "!language en · English (US)", "!language es · Español (España)", "!language ru · Русский", "!language zh · 简体中文"]
            "admin" | isOperator -> operators ++ adminCommands ++ notifications
            "notifications" | isOperator -> notifications
            _ -> maybe matching pure (information language $ "!" <> topic)
    notifications =
        ["!notifications"]
            ++ ["!notifications enable contacts · !notifications disable contacts" | ContactsRead `elem` grants]
            ++ ["!notifications enable groups · !notifications disable groups" | GroupsRead `elem` grants]
    adminCommands =
        [ name <> suffix form
        | Spec permission name form <- catalog
        , isOperator
        , permission `elem` grants
        ]
    suffix (Fixed _) = ""
    suffix (Entity _) = " ID"
    suffix (Value _) = " TEXT"
    suffix Message = " ID TEXT"
    suffix GroupLinkCommand = " ID [ROLE] [--qr]"
    suffix GroupSetLinkRoleCommand = " ID ROLE"
    matching = filter ((== "!" <> topic) . T.takeWhile (/= ' ')) adminCommands

-- Only format trusted catalog entries. Never rewrite a link or user text.
directInformation :: Language -> Text -> Maybe Text
directInformation lang input = case input of
    "!about" ->
        Just $
            T.intercalate
                "\n\n"
                [ tr
                    ("**" <> productName <> "** is a self-hosted invitation bot for SimpleX Chat.")
                    ("**" <> productName <> "** es un bot de invitaciones autoalojado para SimpleX Chat.")
                    ("**" <> productName <> "** — бот для приглашений в SimpleX Chat на собственном сервере.")
                    ("**" <> productName <> "** 是一个自托管的 SimpleX Chat 邀请机器人。")
                , tr
                    "Send /invite for a single-use invitation or /address for my reusable contact address."
                    "Envía /invite para obtener una invitación de un solo uso o /address para ver mi dirección de contacto reutilizable."
                    "Отправьте /invite для одноразового приглашения или /address для получения моего постоянного адреса."
                    "发送 /invite 获取一次性邀请，或发送 /address 获取我的长期联系地址。"
                , tr
                    "/help - get started.\n/privacy - how I handle your data."
                    "/help - primeros pasos.\n/privacy - cómo trato tus datos."
                    "/help - с чего начать.\n/privacy - как обрабатываются ваши данные."
                    "/help - 使用入门。\n/privacy - 了解数据处理方式。"
                , source <> " · " <> license
                ]
    "!source" -> Just source
    "!license" -> Just license
    _ -> information lang input
  where
    tr = L.translate lang
    source = "[GitHub](https://github.com/daviduhden/ianus)"
    license = "[GNU AGPLv3](https://www.gnu.org/licenses/agpl-3.0.html)"

-- SimpleX recognizes quoted multi-word slash actions as a single command.
-- Keep examples with placeholders in code spans so they remain instructions.
directHelp :: Language -> [Permission] -> Text -> Text
directHelp lang grants topic = case topic of
    "" ->
        paragraphs $
            [ tr
                "**To invite someone**, send /invite and share the single-use link privately."
                "**Para invitar a alguien**, envía /invite y comparte el enlace de un solo uso en privado."
                "**Чтобы пригласить человека**, отправьте /invite и передайте одноразовую ссылку лично."
                "**邀请他人**，请发送 /invite，然后私下分享一次性链接。"
            , tr
                "**To share my permanent address**, send /address. For a QR code, try `/address --qr`."
                "**Para compartir mi dirección permanente**, envía /address. Para obtener un código QR, prueba `/address --qr`."
                "**Чтобы поделиться моим постоянным адресом**, отправьте /address. Для QR-кода используйте `/address --qr`."
                "**分享我的长期地址**，请发送 /address。如需二维码，请发送 `/address --qr`。"
            , linesOf $ [commands, languages, info] ++ operator
            , tr
                "_Send each command as a new text message._"
                "_Envía cada comando en un mensaje de texto nuevo._"
                "_Отправляйте каждую команду отдельным текстовым сообщением._"
                "_请将每条命令作为一条新的文本消息发送。_"
            ]
    "commands" -> paragraphs [linesOf [commands, start, info], linesOf [invite, pending, manage, address, qr "/address", channelLink, "/'help link'"], linesOf $ [languages, privacy, status, ping, source, license, "/version · /permissions · /about"] ++ operator]
    "invite" ->
        paragraphs
            [ linesOf [invite, qr "/invite", pending, checkRef, revoke]
            , tr
                "Use the _REF_ from `/invite list`. Only share the link privately."
                "Usa la referencia _REF_ de `/invite list`. Comparte el enlace solo en privado."
                "Возьмите _REF_ из `/invite list`. Передавайте ссылку только лично."
                "请使用 `/invite list` 中的 _REF_。请仅私下分享链接。"
            ]
    "link" ->
        paragraphs
            [ linesOf ["`/link ID [ROLE] [--qr]`", channelLink]
            , tr
                "Groups use member (default) or observer. Channels use observer. SimpleX cannot guarantee Contributor admission. Use the bot's local ID in a linked private chat. A different role requires an explicit administrative change."
                "Los grupos usan member (por defecto) u observer. Los canales usan observer. SimpleX no garantiza la admisión como Contributor. Usa el ID local del bot en un chat privado vinculado. Cambiar el rol requiere una acción administrativa explícita."
                "Группы используют member (по умолчанию) или observer. Каналы используют observer. SimpleX не гарантирует роль Contributor. В связанном личном чате укажите локальный ID бота. Для смены роли требуется явное действие администратора."
                "群组使用 member（默认）或 observer。频道使用 observer。SimpleX 无法保证以 Contributor 身份加入。在关联的私聊中使用机器人本地的聊天 ID。更改角色需要管理员明确操作。"
            ]
    "address" -> linesOf [address, qr "/address"]
    "language" -> linesOf $ entry "/language" "show the current language." "ver el idioma actual." "текущий язык." "查看当前语言。" : ["/'language " <> tag <> "' - " <> L.languageName l | (tag, l) <- [("en", English), ("es", Spanish), ("ru", Russian), ("zh", SimplifiedChinese)]]
    "info" -> directHelp lang grants "about"
    _
        | Just text <- directInformation lang ("!" <> topic) -> text
        | otherwise -> linesOf $ map syntax $ concatMap (T.splitOn " · ") $ T.lines $ helpText lang False grants topic
  where
    tr = L.translate lang
    syntax line
        | T.isPrefixOf "!" line = "`" <> T.replace "!" "/" line <> "`"
        | otherwise = T.replace "!help" "/help" line
    linesOf = T.intercalate "\n"
    paragraphs = T.intercalate "\n\n"
    entry cmd en es ru zh = cmd <> " - " <> tr en es ru zh
    start = entry "/help" "get started." "primeros pasos." "с чего начать." "使用入门。"
    manage = entry "/'help invite'" "check or revoke an invitation." "consultar o revocar una invitación." "проверить или отозвать приглашение." "查看或撤销邀请。"
    commands = entry "/'help commands'" "list commands." "ver los comandos." "список команд." "查看命令列表。"
    channelLink = entry "`/channel link ID [ROLE] [--qr]`" "get a channel link privately." "obtener un enlace de canal en privado." "получить ссылку канала лично." "私下获取频道链接。"
    languages = entry "/'help language'" "change the reply language." "cambiar el idioma de las respuestas." "изменить язык ответов." "更改回复语言。"
    info = entry "/info" ("about " <> productName <> ".") ("información sobre " <> productName <> ".") ("об " <> productName <> ".") ("了解 " <> productName <> "。")
    invite = entry "/invite" "create a single-use invitation." "crear una invitación de un solo uso." "создать одноразовое приглашение." "创建一次性邀请。"
    address = entry "/address" "get my permanent address." "obtener mi dirección permanente." "получить мой постоянный адрес." "获取我的长期地址。"
    qr cmd = entry ("`" <> cmd <> " --qr`") "request a QR code. Long links arrive as text. Omit --qr for text." "solicitar un código QR. Los enlaces largos se envían como texto. Omite --qr para texto." "получить QR-код. Длинные ссылки приходят текстом. Для текста опустите --qr." "获取二维码。长链接以文本发送。如需文本，请省略 --qr。"
    pending = entry "/'invite list'" "see your pending invitations." "ver tus invitaciones pendientes." "ваши ожидающие приглашения." "查看待接受的邀请。"
    checkRef = entry "`/invite status <REF>`" "check an invitation." "consultar una invitación." "проверить приглашение." "查看邀请状态。"
    revoke = entry "`/invite revoke <REF>`" "request revocation." "solicitar la revocación." "запросить отзыв приглашения." "请求撤销邀请。"
    privacy = entry "/privacy" "how I handle your data." "cómo trato tus datos." "обработка данных." "数据处理方式。"
    status = entry "/status" "check availability." "consultar la disponibilidad." "проверить доступность." "查看可用状态。"
    ping = entry "/ping" "check the connection." "comprobar la conexión." "проверить соединение." "检查连接。"
    source = entry "/source" "get current GitHub main (.tar.gz), which may differ from this build." "recibir main de GitHub (.tar.gz), que puede diferir de esta versión." "получить main с GitHub (.tar.gz). Версия может отличаться." "获取 GitHub main 分支源码 (.tar.gz)，可能与此版本不同。"
    license = entry "/license" "read the license." "leer la licencia." "лицензия." "查看许可证。"
    operator = [entry "/admin" "see your operator commands." "ver tus comandos de administración." "ваши команды управления." "查看你的管理命令。" | not (null grants)]
