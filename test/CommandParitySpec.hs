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

module CommandParitySpec (commandParityTests) where

import Control.Monad (forM_, unless)
import Data.ByteString qualified as B
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Ianus.InvitationRole (JoinRole (..), RoleError (..), roleError)
import Ianus.Protocol
import Ianus.Public.Catalog
import Ianus.Public.Language qualified as L
import Simplex.Chat.Markdown qualified as Markdown

commandParityTests :: IO ()
commandParityTests = do
    let check label ok = unless ok (fail label)
        -- Keep expectations independent of the catalog so changing a grant
        -- or mapping an alias to another operation fails the same wire test.
        cases =
            [ ("!admin status", StatusRead, Status)
            , ("!admin invitation create", InvitationsCreate, CreateInvitation)
            , ("!health", StatusRead, Status)
            , ("!contacts list", ContactsRead, Contacts)
            , ("!contacts list --after 42", ContactsRead, ContactsAfter 42)
            , ("!contacts pending", ContactsRead, Pending)
            , ("!contacts pending --after 42", ContactsRead, PendingAfter 42)
            , ("!contacts show 42", ContactsRead, ContactShow 42)
            , ("!contacts accept 42", ContactsManage, Accept 42)
            , ("!contacts reject 42", ContactsManage, RejectRequest 42)
            , ("!contacts remove 42", ContactsManage, Remove 42)
            , ("!groups", GroupsRead, Groups)
            , ("!group list", GroupsRead, Groups)
            , ("!group list --after 42", GroupsRead, GroupsAfter 42)
            , ("!group invitations", GroupsRead, GroupInvitations)
            , ("!group invitations --after 42", GroupsRead, GroupInvitationsAfter 42)
            , ("!group link-info 42", GroupsRead, GroupLinkInfo 42)
            , ("!group status 42", GroupsRead, GroupStatus 42)
            , ("!group link 42", GroupsManage, GroupLinkFor 42)
            , ("!group link 42 observer --qr", GroupsManage, GroupLinkRole (Just 42) ObserverRole)
            , ("!group set-link-role 42 member", GroupsManage, GroupSetLinkRole 42 MemberRole)
            , ("!group link 42 --qr", GroupsManage, GroupLinkFor 42)
            , ("!group accept 42", GroupsManage, GroupAccept 42)
            , ("!group reject 42", GroupsManage, GroupReject 42)
            , ("!group revoke-link 42", GroupsManage, GroupRevokeLink 42)
            , ("!group reconcile 42", GroupsManage, GroupReconcile 42)
            , ("!group leave 42", GroupsManage, GroupLeave 42)
            , ("!invitation list", InvitationsManage, Invitations)
            , ("!invitation list --after 42", InvitationsManage, InvitationsAfter 42)
            , ("!invitation revoke 42", InvitationsManage, RevokeInvitation 42)
            , ("!address revoke", AddressManage, Revoke)
            , ("!address regenerate", AddressManage, Regenerate)
            , ("!profile", ProfileRead, ProfileShow)
            , ("!profile show", ProfileRead, ProfileShow)
            , ("!profile update", ProfileManage, ProfileUpdate)
            , ("!profile set-name Ianus", ProfileManage, ProfileSet Name "Ianus")
            , ("!profile set-full-name My Bot", ProfileManage, ProfileSet FullName "My Bot")
            , ("!profile set-description Bot", ProfileManage, ProfileSet Description "Bot")
            , ("!profile set-biography ¡Hola!", ProfileManage, ProfileSet Biography "¡Hola!")
            , ("!profile remove-description", ProfileManage, ProfileSet Description "")
            , ("!profile remove-full-name", ProfileManage, ProfileSet FullName "")
            , ("!profile remove-biography", ProfileManage, ProfileSet Biography "")
            , ("!profile remove-image", ProfileManage, ProfileSet Image "")
            , ("!message recent 42", MessagesRead, Recent 42)
            , ("!message send 42 ¡Hola, mundo!", MessagesSend, SendText 42 "¡Hola, mundo!")
            ]
    forM_ cases $ \(body, permission, command) -> do
        check "Chat operation or grant differs from the reviewed mapping." $ parseOperator body == Just (permission, command)
        let guardedSeparately = case command of
                SendText{} -> True
                CreateInvitation -> True
                _ -> False
        check "Remote command does not match daemon endpoint policy." $ allowedAtChatEndpoint command /= guardedSeparately
        let frame = encodeRequest command
        check "Chat operation did not survive the CLI wire protocol." $ parseCommand frame == Just command
        check "Truncated operation accepted." $ isNothing (parseCommand $ B.init frame)
        check "Wrong confirmation policy." $ needsConfirmation command == (mutating command && command /= CreateInvitation)
        check "Trailing whitespace accepted." $ isNothing (parseOperator $ body <> " ")
    forM_
        [ "!operators add 42"
        , "!diagnostics"
        , "!source cleanup"
        , "!source status"
        , "!transfers status"
        , "!personality status"
        , "!group permissions 42"
        , "!channel link 42"
        , "!storage status"
        , "!limits status"
        , "!run"
        , "!config generate"
        , "!contacts remove 0"
        , "!contacts remove 042"
        , "!contacts remove -42"
        , "!group link 9223372036854775808"
        , "!group link 42 owner"
        , "!group set-link-role 42 admin"
        , "!group set-link-role 42 observer --yes"
        , "!group leave 42 --yes"
        , "!group leave 42\n!group leave 57"
        , "!group status １"
        , "!message send 42 --file /tmp/file"
        , "!message send 42 "
        , "!message send 42 a\NULb"
        , "!profile set-image /tmp/image"
        , "!profile set-biography --file /tmp/file"
        , "!profile set-name  Bot"
        , "!profile set-name " <> T.replicate 2048 "界"
        ]
        $ \text -> check "Malformed or local-only command accepted." (isNothing $ parseOperator text)
    forM_ [minBound .. maxBound] $ \p -> check "Permission name changed on round trip." $ parsePermissions (permissionName p) == Just [p]
    forM_ ["observer", "moderator", "administrator"] $ \role -> case parsePermissions role of
        Just grants -> check "Role granted mailbox access." $ all (`notElem` grants) [MessagesRead, MessagesSend]
        Nothing -> fail "Built-in role missing."
    check "Invalid grant accepted." $ all (isNothing . parsePermissions) ["", "administrator,", "groups.read,groups.read", "status.read,invalid", "contacts.*"]
    check "Explicit mailbox grants unavailable." $ parsePermissions "messages.read,messages.send" == Just [MessagesRead, MessagesSend]
    let admin = helpText English False [ContactsRead, GroupsRead] "admin"
    check "Unauthorized management in read-only help." $ "!contacts show ID" `T.isInfixOf` admin && not ("!contacts remove" `T.isInfixOf` admin)
    check "Operator details exposed to groups." $ not $ "!contacts list" `T.isInfixOf` helpText English True [ContactsRead] "admin"
    forM_ [(English, "en", "English (US)"), (Spanish, "es", "Español (España)"), (Russian, "ru", "Русский"), (SimplifiedChinese, "zh", "简体中文")] $ \(lang, tag, label) -> do
        forM_ [GroupRoles, ChannelRoles, ChannelReadOnly, NoContributorLink, DifferentRole, UnsupportedRole, PrivilegedRole, UnknownRole] $ \problem -> do
            let diagnostic = L.roleMessage lang problem
            check "Empty or untranslated role diagnostic." $ not (T.null diagnostic) && (diagnostic == T.pack (roleError problem)) == (lang == English)
        check "Language selection failed." $ L.languageCommand ("!language " <> tag) == Just lang && L.languageName lang == label
        check "Language not advertised." $ label `T.isInfixOf` helpText lang False [] "language"
        check "Invitation command translated." $ "!invite" `T.isInfixOf` helpText lang False [] "invite"
        let quick = directHelp lang [] ""
            menu = directHelp lang [] "commands"
            privateAdmin = directHelp lang [ContactsRead] "admin"
            -- A visible argument can still fall outside the clickable action.
            -- Check the tokens recognized by SimpleX, not just the spelling.
            actions :: T.Text -> [T.Text]
            actions text =
                [ cmd
                | Markdown.FormattedText (Just Markdown.Command{Markdown.commandStr = cmd}) _ <-
                    maybe [] id (Markdown.parseMaybeMarkdownList text)
                ]
        let member = groupHelp lang "commands"
        check "Missing group actions." $ all (`T.isInfixOf` member) ["/help", "/link", "!link", "/address", "/source"]
        forM_ ["", "commands", "link", "address", "source"] $ \topic -> do
            let text = groupHelp lang topic
            check "Group help empty or too long." $ not (T.null text) && B.length (TE.encodeUtf8 text) <= 4096
            check "Wrong commands exposed in group help." $
                not (any (`T.isInfixOf` text) ["!status", "!group info", "!invite", "!admin", "!group revoke-link", "/invite", "/admin", "/group revoke-link"])
        check "Private help lacks a next step." $ all (flip T.isInfixOf quick) ["/invite", "/address", "**", "\n\n"]
        check "SimpleX split a multi-word help action." $ all (\cmd -> elem cmd (actions quick)) ["help commands", "help language"]
        check "SimpleX lost the language command argument." $ elem ("language " <> tag) (actions $ directHelp lang [] "language")
        check "SimpleX split the private invitation list action." $ elem "invite list" (actions menu)
        check "Private command menu has no descriptions." $ all (flip T.isInfixOf menu) ["/info - ", "/invite - ", "/privacy - "]
        check "Private help leaked operator capabilities." $ not (T.isInfixOf "/admin" menu) && T.isInfixOf "/contacts show ID" privateAdmin && not (T.isInfixOf "/contacts remove" privateAdmin)
        check "Missing direct information." $ maybe False (T.isInfixOf "**IANUS**") (directInformation lang "!about")
        let brandedReplies =
                [ L.roleMessage lang UnsupportedRole
                , L.render lang L.Responding
                , L.render lang L.About
                , L.render lang L.PublicStatus
                , L.render lang L.Privacy
                , L.render lang L.Intro
                ]
        check "Localized replies use the official product name." $ all (T.isInfixOf "IANUS") brandedReplies
        check "Localized replies keep legacy product capitalization." $ not $ any (T.isInfixOf "Ianus") brandedReplies
        check "Version information uses the official product name." $
            maybe False (T.isPrefixOf "IANUS version ") (information lang "!version")
        check "Private info help uses the official product name." $ "IANUS" `T.isInfixOf` directHelp lang [] "info"
        forM_ ["", "commands", "language", "invite", "info", "address", "admin", "notifications", "privacy"] $ \topic -> do
            let text = directHelp lang [minBound .. maxBound] topic
            check "Private help exceeds chat limit." $ not (T.null text) && B.length (TE.encodeUtf8 text) <= 4096
        check "Unknown controller value changed." $ L.statusText lang "unknown-value" == "unknown-value"
        forM_ [minBound .. maxBound] $ \phrase -> do
            let reply = L.render lang phrase
            check "Missing or oversized localized reply." $ not (T.null reply) && B.length (TE.encodeUtf8 reply) <= 4096
            check "Unexpected English fallback." $ lang == English || reply /= L.render English phrase
