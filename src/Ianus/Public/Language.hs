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

module Ianus.Public.Language (
    Language (..),
    parseLanguage,
    languageCommand,
    languageName,
    roleMessage,
    translate,
    Phrase (..),
    render,
    statusText,
) where

import Data.Text (Text)
import Data.Text qualified as T
import Ianus.Brand (productName)
import Ianus.InvitationRole (RoleError (..), roleError)

-- Keep the original short codes valid for both configuration and direct chat.
data Language = English | Spanish | Russian | SimplifiedChinese deriving (Eq, Show, Enum, Bounded)

parseLanguage :: Text -> Maybe Language
parseLanguage code =
    lookup
        code
        [ ("en", English)
        , ("en-US", English)
        , ("es", Spanish)
        , ("es-ES", Spanish)
        , ("ru", Russian)
        , ("ru-RU", Russian)
        , ("zh", SimplifiedChinese)
        , ("zh-Hans", SimplifiedChinese)
        , ("zh-CN", SimplifiedChinese)
        ]

languageCommand :: Text -> Maybe Language
languageCommand body = T.stripPrefix "!language " body >>= parseLanguage

languageName :: Language -> Text
languageName lang = translate lang "English (US)" "Español (España)" "Русский" "简体中文"

-- Phrase tables use the same positional order throughout the chat UI.
-- Pass only display text here. Command tokens and wire values stay stable.
translate :: Language -> Text -> Text -> Text -> Text -> Text
translate English en _ _ _ = en
translate Spanish _ es _ _ = es
translate Russian _ _ ru _ = ru
translate SimplifiedChinese _ _ _ zh = zh

roleMessage :: Language -> RoleError -> Text
roleMessage lang problem = case problem of
    GroupRoles -> tr "En grupos usa member u observer." "В группах используйте member или observer." "群组请使用 member 或 observer。"
    ChannelRoles -> tr "En canales usa observer. Member solo se admite en grupos." "В каналах используйте observer. Member доступен только в группах." "频道请使用 observer。member 仅适用于群组。"
    ChannelReadOnly -> tr "SimpleX gestiona el canal. Solicita el enlace observer existente." "Каналом управляет SimpleX. Запросите существующую ссылку observer." "频道由 SimpleX 管理。请请求现有的 observer 链接。"
    NoContributorLink -> tr "SimpleX Chat no garantiza el rol contributor. Usa observer." "SimpleX Chat не гарантирует роль contributor. Используйте observer." "SimpleX Chat 无法保证 contributor 身份。请使用 observer。"
    DifferentRole -> tr "El enlace tiene otro rol. Pide a un administrador que lo cambie explícitamente." "У ссылки другая роль. Попросите администратора явно изменить её." "链接的角色不同。请管理员明确更改。"
    UnsupportedRole -> tr (productName <> " no admite este rol. El enlace sigue intacto.") (productName <> " не поддерживает эту роль. Ссылка не изменена.") (productName <> " 不支持此角色。链接未修改。")
    PrivilegedRole -> tr "No se admiten roles privilegiados en los enlaces." "Ссылки не могут предоставлять привилегированные роли." "链接不能授予特权角色。"
    UnknownRole -> tr "Rol desconocido. Usa member u observer en grupos y observer en canales." "Неизвестная роль. Для групп используйте member или observer, для каналов observer." "未知角色。群组请使用 member 或 observer，频道请使用 observer。"
  where
    tr = translate lang (T.pack $ roleError problem)

data Phrase
    = Activity
    | Unavailable
    | InvalidConfirmation
    | Canceled
    | CommandUnavailable
    | Responding
    | AddressEnabled
    | AddressSuspended
    | GroupManagement
    | NoPage
    | MissingInvitation
    | AddressUnavailable
    | NoEntries
    | NoInvitations
    | PendingSuffix
    | ConfirmPrompt
    | InvitationUnavailable
    | About
    | PublicStatus
    | Privacy
    | NoTopic
    | Intro
    | InviteHelp
    deriving (Eq, Show, Enum, Bounded)

render :: Language -> Phrase -> Text
render lang phrase =
    case phrase of
        Activity ->
            tr
                "New activity. Check pending requests."
                "Hay actividad. Revisa las solicitudes pendientes."
                "Новая активность. Проверьте ожидающие запросы."
                "有新动态。请查看待处理的请求。"
        Unavailable ->
            tr
                "Unavailable. Check state before retrying."
                "No disponible. Comprueba el estado antes de reintentar."
                "Недоступно. Перед повторной попыткой проверьте состояние."
                "暂时不可用。请先检查状态再重试。"
        InvalidConfirmation ->
            tr
                "Confirmation expired or invalid."
                "Confirmación caducada o no válida."
                "Код подтверждения недействителен или истёк."
                "确认码无效或已过期。"
        Canceled ->
            tr
                "Canceled."
                "Cancelado."
                "Отменено."
                "已取消。"
        CommandUnavailable ->
            tr
                "Command unavailable. Send /'help commands'."
                "Comando no disponible. Envía /'help commands'."
                "Команда недоступна. Отправьте /'help commands'."
                "此命令不可用。请发送 /'help commands'。"
        Responding ->
            tr
                (productName <> " is responding.")
                (productName <> " responde.")
                (productName <> " отвечает.")
                (productName <> " 正在响应。")
        AddressEnabled ->
            tr
                "Address and invitation requests enabled."
                "Dirección y solicitudes de invitación habilitadas."
                "Адрес и запросы на приглашения доступны."
                "已启用联系地址和邀请请求。"
        AddressSuspended ->
            tr
                "Address and invitation requests suspended."
                "Dirección y solicitudes de invitación suspendidas."
                "Адрес и запросы на приглашения временно недоступны."
                "已暂停使用联系地址和处理邀请请求。"
        GroupManagement ->
            tr
                "Group management enabled."
                "Gestión de grupos habilitada."
                "Управление группами включено."
                "已启用群组管理。"
        NoPage ->
            tr
                "No further page."
                "No hay más páginas."
                "Больше страниц нет."
                "没有更多页面。"
        MissingInvitation ->
            tr
                "Invitation not found in this session."
                "Invitación no encontrada en esta sesión."
                "Приглашение не найдено в текущем сеансе."
                "当前会话中未找到此邀请。"
        AddressUnavailable ->
            tr
                "Address unavailable."
                "Dirección no disponible."
                "Адрес недоступен."
                "联系地址不可用。"
        NoEntries ->
            tr
                "No entries."
                "Sin resultados."
                "Нет записей."
                "暂无记录。"
        NoInvitations ->
            tr
                "No pending invitations in this session.\nSend /invite to create one."
                "No tienes invitaciones pendientes en esta sesión.\nEnvía /invite para crear una."
                "В текущем сеансе нет ожидающих приглашений.\nОтправьте /invite, чтобы создать приглашение."
                "当前会话中没有待处理的邀请。\n发送 /invite 创建邀请。"
        PendingSuffix ->
            tr
                " pending"
                " pendiente"
                " ожидает принятия"
                " 待接受"
        ConfirmPrompt ->
            tr
                "Confirm within 60 seconds"
                "Confirma en 60 segundos"
                "Подтвердите в течение 60 секунд"
                "请在 60 秒内确认"
        InvitationUnavailable ->
            tr
                "Invitation unavailable."
                "Invitación no disponible."
                "Приглашение недоступно."
                "邀请不可用。"
        About ->
            tr
                (productName <> " is a self-hosted SimpleX invitation gateway. Send !help for commands.")
                (productName <> " es un servicio autoalojado de invitaciones de SimpleX. Envía !help para ver los comandos.")
                (productName <> " — сервис приглашений SimpleX на собственном сервере. Отправьте !help для просмотра команд.")
                (productName <> " 是自托管的 SimpleX 邀请服务。请发送 !help 查看命令。")
        PublicStatus ->
            tr
                (productName <> " received your request. Link availability depends on current permissions and service limits.")
                (productName <> " recibió tu solicitud. Los enlaces dependen de los permisos y límites vigentes.")
                (productName <> " получил ваш запрос. Доступность ссылок зависит от текущих прав и ограничений сервиса.")
                (productName <> " 已收到您的请求。链接是否可用取决于当前权限和服务限制。")
        Privacy ->
            tr
                ("SimpleX may store messages before " <> productName <> " processes them. The expiry setting is at most one hour. Cleanup is asynchronous and excludes some items. Issued links stay in a separate archive even after revocation. Deletion cannot erase copies held by peers or backups. Keep invitations private.")
                ("SimpleX puede guardar mensajes antes de que " <> productName <> " los procese. El plazo configurado es de una hora como máximo. La limpieza es asíncrona y excluye algunos elementos. Los enlaces emitidos quedan en un registro separado incluso tras revocarlos. El borrado no elimina copias de terceros o de respaldo. Mantén las invitaciones en privado.")
                ("SimpleX может сохранять сообщения до их обработки " <> productName <> ". Срок хранения в настройках — не более часа. Очистка выполняется в фоновом режиме и затрагивает не все записи. Выданные ссылки остаются в отдельном архиве даже после отзыва. Удаление не затрагивает копии у собеседников и в резервных копиях. Не публикуйте приглашения.")
                ("SimpleX 可能会在 " <> productName <> " 处理消息前存储消息。设置的保留时间最长为一小时。系统会异步清理消息，部分内容除外。已发放的链接保存在单独的存档中，即使撤销后也会保留。删除操作无法清除其他用户或备份中的副本。请勿公开邀请链接。")
        NoTopic ->
            tr
                "No such topic here. Send !help."
                "Tema no disponible aquí. Envía !help."
                "Эта тема здесь недоступна. Отправьте !help."
                "此处没有该帮助主题。请发送 !help。"
        Intro ->
            tr
                (productName <> " · Send one new plain text command per message.")
                (productName <> " · Envía un comando por mensaje nuevo de texto.")
                (productName <> " · Отправляйте каждую команду отдельным новым текстовым сообщением.")
                (productName <> " · 请将每条命令作为单独的新文本消息发送。")
        InviteHelp ->
            tr
                "Send !invite or !invitation create for a new single-use invitation. Share it privately."
                "Envía !invite o !invitation create para obtener una invitación de un solo uso. Compártela en privado."
                "Отправьте !invite или !invitation create для получения одноразового приглашения. Передавайте его только лично."
                "请发送 !invite 或 !invitation create 获取一次性邀请。请仅私下分享。"
  where
    tr = translate lang

-- Translate recognized controller states and the fixed parts of the
-- profile summary. Unknown results pass through verbatim. Callers must
-- keep names, message bodies and bearer links out of this formatter.
statusText :: Language -> Text -> Text
statusText lang value = case value of
    "ready" -> tr "Ready." "Servicio listo." "Сервис готов." "服务已就绪。"
    "public-commands-suspended" -> tr "Public commands suspended." "Comandos públicos suspendidos." "Обработка публичных команд приостановлена." "已暂停处理公开命令。"
    "revoked" -> tr "Revoked." "Revocación completada." "Отозвано." "已撤销。"
    "accepted" -> tr "Accepted." "Solicitud aceptada." "Запрос принят." "已接受请求。"
    "rejected" -> tr "Rejected." "Solicitud rechazada." "Отклонено." "已拒绝。"
    "submitted" -> tr "Message submitted." "Mensaje enviado al servicio." "Сообщение передано для отправки." "消息已提交。"
    "invited" -> tr "Invited." "Invitación recibida." "Получено приглашение." "已收到邀请。"
    "invitation-rejected" -> tr "Invitation rejected." "Invitación rechazada." "Приглашение отклонено." "已拒绝邀请。"
    "joining" -> tr "Joining group." "Uniéndose al grupo." "Вступление в группу." "正在加入群组。"
    "member" -> tr "Group member." "Miembro del grupo." "Участник группы." "群组成员。"
    "link-missing" -> tr "No link." "Sin enlace." "Ссылки нет." "暂无链接。"
    "link-missing-after-issue" -> tr "Previously issued link missing." "Falta el enlace emitido anteriormente." "Ранее выданная ссылка отсутствует." "先前发放的链接已不存在。"
    "link-available" -> tr "Link available." "Enlace disponible." "Ссылка доступна." "链接可用。"
    "link-unavailable" -> tr "Link unavailable." "Enlace no disponible." "Ссылка недоступна." "链接不可用。"
    "removed" -> tr "Removed." "Eliminado." "Удалено." "已移除。"
    "left" -> tr "Left the group." "Se ha salido del grupo." "Выход из группы выполнен." "已退出群组。"
    "deleted" -> tr "Group deleted." "Grupo eliminado." "Группа удалена." "群组已删除。"
    "unsupported-group" -> tr "Unsupported group." "Grupo no compatible." "Группа не поддерживается." "不支持此群组。"
    "policy-violation" -> tr "Policy violation." "Incumplimiento de la política." "Нарушение правил." "违反策略。"
    "unknown" -> tr "Unknown status." "Estado desconocido." "Состояние неизвестно." "状态未知。"
    "absent" -> tr "Group not found." "Grupo no encontrado." "Группа не найдена." "未找到群组。"
    "pending" -> tr "pending" "pendiente" "ожидает принятия" "待接受"
    "pending-unsent" -> tr "pending, unsent" "pendiente, sin enviar" "ожидает принятия, не отправлено" "待接受，未发送"
    "pending-uncertain" -> tr "pending, submission uncertain" "pendiente, envío sin confirmar" "ожидает принятия, отправка не подтверждена" "待接受，发送状态未知"
    "Profile unchanged." -> tr value "Perfil sin cambios." "Профиль не изменён." "个人资料未更改。"
    _
        | Just counts <- T.stripPrefix "Profile saved. Contact updates submitted: " value ->
            tr "Profile saved. Contact updates submitted: " "Perfil guardado. Actualizaciones enviadas a contactos: " "Профиль сохранён. Обновлений отправлено контактам: " "个人资料已保存。已向联系人提交的更新数："
                <> T.replace ". Failed submissions: " (tr ". Failed submissions: " ". Envíos fallidos: " ". Ошибок отправки: " "。提交失败数：") counts
        | otherwise -> value
  where
    tr = translate lang
