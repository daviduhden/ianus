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
{-# LANGUAGE CPP #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}

module Ianus.CLI (main, jsonResult, qrRows, commandHelp, configSummary) where

import Control.Exception (catch, throwIO)
import Control.Monad (unless, void)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import Data.ByteString qualified as B
import Data.ByteString.Lazy.Char8 qualified as L
import Data.FileEmbed (embedFile)
import Data.List (isPrefixOf)
import Data.Map.Strict qualified as M
import Data.Maybe (isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.IO qualified as T
import Data.Version (showVersion)
import Ianus.Brand (productNameString)
import Ianus.Config (Config, cfgEncrypted, cfgGroupEnabled, cfgPersonality, cfgProxy, cfgPublicPerConversation, cfgRemoteEnabled, cfgRequestsPerMinute, cfgSourceEnabled, cfgStorageDirectory, cfgStrictServers, loadConfig)
import Ianus.Control qualified as Control
import Ianus.Daemon
import Ianus.Database (backendTemplate, identityBackend)
#ifndef dbPostgres
import Control.Monad (when)
import Ianus.Config (cfgEncryptLinks)
import Ianus.LinkRegistry (linkCredential)
#endif
import Ianus.InvitationRole (parseRole)
import Ianus.Logging (diagnosticFor)
import Ianus.Personality (personalityEnabled, phrases)
import Ianus.Profile (desiredProfile)
import Ianus.Protocol (ProfileField (..))
import Ianus.Public.Catalog (Language (English), directHelp, groupHelp, helpText, parsePermissions, permissionName)
import Ianus.Public.QR (qrRows)
import Ianus.Security (checkPrivateDirectory, checkStateLocation, credential, readTrustedInput, reject)
#ifndef dbPostgres
import Ianus.Storage (requireEncryptionBackend)
#endif
import Paths_ianus (version)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath (isAbsolute)
import System.IO (hIsTerminalDevice, hPutStrLn, stderr, stdout)

-- Deployment checks exercise credential access under the invoking UID.
-- Only opening the stores can establish that a key or DSN actually works.
checkCredentials :: Config -> IO ()
#if defined(dbPostgres)
checkCredentials conf = void $ credential (cfgEncrypted conf)
#else
checkCredentials conf = do
    key <- credential (cfgEncrypted conf)
    void $ linkCredential (cfgEncryptLinks conf) key
    when (cfgEncrypted conf || cfgEncryptLinks conf) requireEncryptionBackend
#endif

main :: IO ()
main =
    (getArgs >>= options False "/etc/ianus/ianus.toml" "/run/ianus") `catch` \err ->
        case diagnosticFor err of
            Just message -> hPutStrLn stderr message >> exitFailure
            Nothing -> throwIO err

-- Keep the configuration load lazy at the command boundary. Administrative
-- clients only need the runtime socket, even when the daemon needs secrets.
options :: Bool -> FilePath -> FilePath -> [String] -> IO ()
options json _ runtime ("--config" : path : rest) = options json path runtime rest
options json config _ ("--runtime-dir" : path : rest) = options json config path rest
options _ config runtime ("--json" : rest) = options True config runtime rest
options json config runtime ("operator" : rest) = options json config runtime ("operators" : rest)
options json config runtime ("config" : "validate" : rest) = options json config runtime ("config" : "check" : rest)
options json config runtime args = do
    unless (isAbsolute runtime) $ reject "--runtime-dir requires an absolute path."
    let rpc = Control.request runtime
        withConfig f = readConfig config >>= f
        emit result = L.putStrLn (encode $ object ["version" .= (1 :: Int), "result" .= result])
        local result plain = if json then emit result else plain
        topicHelp topic = maybe (reject "Unknown help topic. See 'ianus help'.") putStr (commandHelp topic)
        call op = do
            answer <- rpc op
            if json
                then jsonResult op answer >>= emit
                else T.putStrLn answer
        identifier raw =
            maybe
                (reject "Invalid ID. Use the positive decimal ID from the relevant listing.")
                pure
                (Control.parseContactId $ TE.encodeUtf8 $ T.pack $ take 20 raw)
        byId op raw = identifier raw >>= call . op
        readRole raw = maybe (reject "Use member or observer for groups, observer for channels.") pure (parseRole $ T.pack raw)
        roleLink gid raw = Control.GroupLinkRole <$> traverse identifier gid <*> readRole raw
        linkArgument raw
            | all (\c -> c >= '0' && c <= '9') raw = Control.GroupLinkFor <$> identifier raw
            | otherwise = roleLink Nothing raw
        groupQr op = rpc op >>= printQr "Group link exceeds QR capacity. Export it as text."
        -- The CLI sends file contents for text. Avatar paths instead cross the
        -- socket as paths and must be readable by the daemon on its host.
        textFile path = do
            bytes <- readTrustedInput path 16384
            either (const $ reject "Input file must contain UTF-8 text.") pure (TE.decodeUtf8' bytes)
        set field t = call (Control.ProfileSet field t)
        requireYes = reject "Repeat this operation with --yes as its last argument."
    whenJsonUnsupported json args
    case args of
        [] -> putStr help
        ["help"] -> putStr help
        ["help", "chat"] ->
            mapM_
                T.putStrLn
                [ "Groups and channels"
                , groupHelp English "commands"
                , "Private chats"
                , directHelp English [] "commands"
                , "Authorized operators"
                , helpText English False [minBound .. maxBound] "admin"
                ]
        ["help", topic] -> topicHelp topic
        ["--help"] -> putStr help
        [topic, "--help"] -> topicHelp topic
        [topic, _, "--help"] -> topicHelp topic
        ["version"] ->
            local
                (object ["version" .= showVersion version, "backend" .= identityBackend])
                (putStrLn $ productNameString ++ " version " ++ showVersion version ++ " (" ++ T.unpack identityBackend ++ ")")
        ["config", "show"] -> withConfig $ \conf -> do
            let summary = configSummary conf
            local (toJSON $ M.fromList summary) $ mapM_ (\(k, v) -> T.putStrLn $ k <> "=" <> v) summary
        "config" : "check" : flags | null flags || flags == ["--deployment"] -> withConfig $ \conf -> do
            checkStateLocation runtime (cfgStorageDirectory conf)
            void $ desiredProfile conf
            let valid = object ["valid" .= True, "deployment" .= not (null flags)]
            if null flags
                then local valid (putStrLn "Configuration valid.")
                else do
                    checkPrivateDirectory runtime
                    checkPrivateDirectory (cfgStorageDirectory conf)
                    checkCredentials conf
                    local valid (putStrLn "Configuration, directories and credential prerequisites valid.")
        ["config", "generate"] -> B.putStr $ TE.encodeUtf8 $ backendTemplate $ TE.decodeUtf8 $(embedFile "config/ianus.toml")
        ["init"] -> withConfig $ \conf -> initialize conf runtime
        ["run"] -> withConfig $ \conf -> runDaemonWithConfig conf runtime (readConfig config)
        ["diagnostics"] -> call Control.Diagnostics
        ["personality", "phrases"] -> local (toJSON phrases) (mapM_ T.putStrLn phrases)
        ["personality", "status"] -> call Control.PersonalityStatus
        ["transfers", "status"] -> call Control.SourceStatus
        ["source", "status"] -> call Control.SourceStatus
        ["source", "cleanup", "--dry-run"] -> call Control.SourceStatus
        ["source", "cleanup", "--yes"] -> call Control.SourceCleanup
        ["source", "cleanup"] -> reject "Inspect 'ianus source cleanup --dry-run' or confirm with --yes."
        ["channel", "link", gid] -> byId Control.ChannelLink gid
        ["channel", "link", gid, "--qr"] -> identifier gid >>= groupQr . Control.ChannelLink
        ["health"] -> call Control.Health
        ["storage", "status"] -> call Control.StorageStatus
        ["limits", "status"] -> call Control.LimitsStatus
        ["status"] -> call Control.Status
        ["operators", "audit"] -> call Control.OperatorAudit
        ["operators", "list"] -> call Control.Operators
        ["operators", "show", ident] -> byId Control.OperatorShow ident
        ["operators", "add", ident, "--role", role, "--yes"] -> do
            n <- identifier ident
            case parsePermissions (T.pack role) of
                Nothing -> reject "Invalid operator role or permission list."
                Just _ -> call (Control.OperatorAdd n $ T.pack role)
        ["operators", "remove", ident, "--yes"] -> byId Control.OperatorRemove ident
        ["operators", "add", ident, "--role", _] -> identifier ident >> requireYes
        ["operators", "remove", ident] -> identifier ident >> requireYes
        ["group", "link"] -> call Control.GroupLink
        ["group", "link", "--qr"] -> groupQr Control.GroupLink
        ["group", "link", raw] -> linkArgument raw >>= call
        ["group", "link", raw, "--qr"] -> linkArgument raw >>= groupQr
        ["group", "link", gid, role] -> roleLink (Just gid) role >>= call
        ["group", "link", gid, role, "--qr"] -> roleLink (Just gid) role >>= groupQr
        ["group", "set-link-role", gid, role, "--yes"] -> (Control.GroupSetLinkRole <$> identifier gid <*> readRole role) >>= call
        ["group", "set-link-role", _, _] -> requireYes
        ["group", "permissions", gid] -> byId Control.GroupPermissions gid
        ["group", "link-info", gid] -> byId Control.GroupLinkInfo gid
        ["group", op, gid] | op `elem` ["show", "status"] -> byId Control.GroupStatus gid
        ["group", "invitations"] -> call Control.GroupInvitations
        ["group", "invitations", "--after", gid] -> byId Control.GroupInvitationsAfter gid
        ["group", "accept", gid] -> byId Control.GroupAccept gid
        ["group", "revoke-link", gid, "--yes"] -> byId Control.GroupRevokeLink gid
        ["group", "reconcile", gid, "--yes"] -> byId Control.GroupReconcile gid
        ["group", "reject", gid, "--yes"] -> byId Control.GroupReject gid
        ["group", "leave", gid, "--yes"] -> byId Control.GroupLeave gid
        ["group", op, gid] | op `elem` ["reject", "leave", "reconcile", "revoke-link"] -> identifier gid >> requireYes
        ["group", "list"] -> call Control.Groups
        ["group", "list", "--after", gid] -> byId Control.GroupsAfter gid
        ["invitation", "list"] -> call Control.Invitations
        ["invitation", "list", "--after", ident] -> byId Control.InvitationsAfter ident
        ["invitation", "revoke", ident, "--yes"] -> byId Control.RevokeInvitation ident
        ["invitation", "revoke", ident] -> identifier ident >> requireYes
        ["invitation", "create"] -> call Control.CreateInvitation
        ["invitation", "create", "--qr"] -> rpc Control.CreateInvitation >>= printQr "Invitation created but too large for QR. Inspect 'ianus invitation list' before retrying."
        ["address"] -> call Control.Address
        ["address", "--qr"] -> rpc Control.Address >>= printQr "Address exceeds QR capacity. Use 'ianus address' to export the text."
        ["address", "revoke", "--yes"] -> call Control.Revoke
        ["address", "regenerate", "--yes"] -> call Control.Regenerate
        ["contacts", "list"] -> call Control.Contacts
        ["contacts", "pending"] -> call Control.Pending
        ["contacts", "list", "--after", ident] -> byId Control.ContactsAfter ident
        ["contacts", "pending", "--after", ident] -> byId Control.PendingAfter ident
        ["contacts", "show", ident] -> byId Control.ContactShow ident
        ["contacts", "accept", ident] -> byId Control.Accept ident
        ["contacts", "reject", ident, "--yes"] -> byId Control.RejectRequest ident
        ["contacts", "remove", ident, "--yes"] -> byId Control.Remove ident
        ["contacts", op, ident] | op `elem` ["remove", "reject"] -> identifier ident >> requireYes
        ["message", "recent", ident] -> byId Control.Recent ident
        ["message", "send", ident, "--file", path] -> do
            n <- identifier ident
            textFile path >>= call . Control.SendText n
        ["message", "send", ident, value] | value /= "--file" -> do
            n <- identifier ident
            call (Control.SendText n $ T.pack value)
        ["profile", "show"] -> call Control.ProfileShow
        ["profile", "update", "--yes"] -> call Control.ProfileUpdate
        ["profile", "set-biography", "--file", path, "--yes"] -> textFile path >>= set Biography
        ["profile", "set-biography", "--file", "--yes"] -> reject "Provide a UTF-8 biography file after --file."
        ["profile", "set-image", path, "--yes"] -> do
            unless (isAbsolute path) $ reject "Use an absolute avatar path on the daemon host."
            set Image (T.pack path)
        ["profile", op, value, "--yes"]
            | Just field <- lookup op setters ->
                if null value
                    then reject "Use the corresponding remove command to clear an optional field."
                    else set field (T.pack value)
        ["profile", op, "--yes"] | Just field <- lookup op removals -> set field T.empty
        "profile" : op : rest
            | op `elem` ("update" : "set-image" : map fst setters ++ map fst removals)
                && "--yes" `notElem` rest ->
                requireYes
        ["contacts", "block", _] -> reject unsupportedBlock
        ["contacts", "unblock", _] -> reject unsupportedBlock
        ["address", op] | op `elem` ["revoke", "regenerate"] -> reject confirm
        _ -> reject "Invalid command or arguments. See 'ianus help'."
  where
    setters = [("set-name", Name), ("set-full-name", FullName), ("set-description", Description), ("set-biography", Biography)]
    removals = [("remove-description", Description), ("remove-biography", Biography), ("remove-image", Image), ("remove-full-name", FullName)]
    confirm = "This changes public identity or contacts. Repeat with --yes to confirm."
    unsupportedBlock = "SimpleX Chat has no persistent direct-contact block. Remove a contact to delete its connection."

-- Enumerate safe policy fields instead of trying to redact the raw TOML.
-- Never include profile text, endpoints, credentials, IDs or local paths.
configSummary :: Config -> [(T.Text, T.Text)]
configSummary cfg =
    [ ("backend", identityBackend)
    , ("encrypted", flag $ cfgEncrypted cfg)
    , ("group_enabled", flag $ cfgGroupEnabled cfg)
    , ("strict_servers", flag $ cfgStrictServers cfg)
    , ("socks", flag $ isJust $ cfgProxy cfg)
    , ("remote_enabled", flag $ cfgRemoteEnabled cfg)
    , ("source_enabled", flag $ cfgSourceEnabled cfg)
    , ("personality_enabled", flag $ personalityEnabled $ cfgPersonality cfg)
    , ("global_per_minute", T.pack $ show $ cfgRequestsPerMinute cfg)
    , ("per_conversation_per_minute", T.pack $ show $ cfgPublicPerConversation cfg)
    ]
  where
    flag enabled = if enabled then "on" else "off"

-- JSON is a client-side rendering of the daemon's text protocol. Changing
-- row delimiters or counter names also changes what this decoder accepts.
-- IDs stay decimal strings so JSON clients retain all 63 positive bits.
jsonResult :: Control.Command -> T.Text -> IO Value
jsonResult op answer = case op of
    Control.SourceStatus -> sourceFields
    Control.SourceCleanup -> sourceFields
    Control.PersonalityStatus ->
        statusObject
            [ "enabled"
            , "group_mentions"
            , "direct_mentions"
            , "user_cooldown_seconds"
            , "group_cooldown_seconds"
            , "group_window_seconds"
            , "group_max_responses"
            , "global_window_seconds"
            , "global_max_responses"
            , "recent_phrases"
            ]
    Control.GroupPermissions gid -> do
        let flags = ["link", "address", "source", "help", "personality"]
            schema = [("kind", ["group", "channel"]), ("role", ["admin", "owner"])] ++ [(k, ["on", "off"]) | k <- flags]
        unless (T.null $ T.drop 256 answer) $ reject invalidStatus
        let rows = T.splitOn "\n" answer
        pairs <- mapM (policyField schema) rows
        let fields = M.fromList pairs
        unless (length pairs == length schema && M.size fields == length schema) $ reject invalidStatus
        pure $ toJSON $ M.insert "group_id" (T.pack $ show gid) fields
    Control.Diagnostics -> do
        unless ("version=1\n" `T.isPrefixOf` answer) $ reject invalidStatus
        statusObject ["version", "regular_depth", "light_depth", "member_per_minute", "member_denied", "source_queued", "source_busy", "source_denied", "personal_revoked", "personal_unconfirmed", "postgres_probe_age_seconds"]
    Control.Health ->
        statusObject
            [ "public_queue_depth"
            , "public_queued"
            , "public_rate_limited"
            , "public_queue_full"
            , "public_expired"
            , "public_other_subscription"
            , "public_timeouts"
            , "invitation_unsent"
            , "invitation_uncertain"
            , "invitation_submitted"
            ]
    Control.StorageStatus -> statusObject ["allocated_bytes", "effective_limit_bytes", "reusable_bytes", "page_size_bytes", "writes"]
    Control.LimitsStatus -> statusObject ["global_per_minute", "per_conversation_per_minute"]
    Control.Operators -> toJSON <$> mapM operator (T.lines answer)
    Control.OperatorShow ident -> do
        unless ((T.pack (show ident) <> "\t") `T.isPrefixOf` answer) $
            reject "Unexpected operator identifier in the daemon response."
        operator answer
    Control.Groups -> groupIds
    Control.GroupsAfter _ -> groupIds
    Control.GroupInvitations -> groupIds
    Control.GroupInvitationsAfter _ -> groupIds
    Control.GroupLinkInfo gid -> case T.lines answer of
        [a, b, c]
            | Just kind <- T.stripPrefix "chat_type=" a
            , kind `elem` ["group", "channel"]
            , Just state <- T.stripPrefix "link_state=" b
            , not (T.null state)
            , T.all (\x -> x == '-' || x >= 'a' && x <= 'z') state
            , Just role <- T.stripPrefix "join_role=" c
            , role `elem` ["member", "observer", "unknown"] ->
                pure $ object ["group_id" .= show gid, "chat_type" .= kind, "link_state" .= state, "join_role" .= role]
        _ -> reject invalidStatus
    Control.GroupStatus gid -> pure $ object ["group_id" .= show gid, "state" .= answer]
    Control.Invitations -> invitations
    Control.InvitationsAfter _ -> invitations
    Control.Contacts -> contacts
    Control.ContactsAfter _ -> contacts
    Control.ContactShow ident -> do
        (n, name) <- numericRow answer
        unless (n == T.pack (show ident)) $ reject "Unexpected contact identifier in the daemon response."
        pure (object ["contact_id" .= n, "display_name" .= name])
    Control.Pending -> pending
    Control.PendingAfter _ -> pending
    Control.Recent _ -> table (\(n, t) -> object ["item_id" .= n, "text" .= t])
    Control.ProfileShow -> toJSON . M.fromList <$> mapM splitRow (T.lines answer)
    _ -> pure (toJSON answer)
  where
    sourceFields = statusObject ["enabled", "owned", "pending", "reclaimable", "removed", "busy", "queued"]
    policyField schema row = case T.splitOn "=" row of
        [key, value] | Just choices <- lookup key schema, value `elem` choices -> pure (key, value)
        _ -> reject invalidStatus
    statusObject keys = do
        -- All status messages fit in 512 characters even at the largest
        -- supported limits. Bound row splitting on a malformed reply.
        unless (T.null $ T.drop 512 answer) $ reject invalidStatus
        let rows = T.splitOn "\n" answer
        unless (length rows == length keys) $ reject invalidStatus
        pairs <- mapM (statusField keys) rows
        let fields = M.fromList pairs
        unless (M.size fields == length keys) $ reject invalidStatus
        pure $ toJSON fields
    statusField keys row = do
        let (key, suffix) = T.breakOn "=" row
        unless (key `elem` keys && not (T.null suffix)) $ reject invalidStatus
        let value = T.drop 1 suffix
        if key == "writes"
            then case value of
                "enabled" -> pure (key, toJSON value)
                "suspended" -> pure (key, toJSON value)
                _ -> reject invalidStatus
            else case if value == "0" then Just 0 else Control.parseContactId (TE.encodeUtf8 value) of
                Just number
                    | number <= 1 || key `notElem` ["enabled", "busy", "queued", "group_mentions", "direct_mentions"] -> pure (key, toJSON number)
                    | otherwise -> reject invalidStatus
                Nothing -> reject invalidStatus
    invalidStatus = "Invalid status fields in the daemon response."
    groupIds = toJSON <$> mapM validId (T.lines answer)
    validId key = case Control.parseContactId (TE.encodeUtf8 key) of
        Just _ -> pure key
        Nothing -> reject "Invalid identifier in the daemon response."
    operator row = do
        (ident, spec) <- numericRow row
        case parsePermissions spec of
            Just permissions -> pure $ object ["contact_id" .= ident, "permissions" .= map permissionName permissions]
            Nothing -> reject "Invalid operator permissions in the daemon response."
    invitations = table (\(n, t) -> object ["invitation_id" .= n, "state" .= t])
    contacts = table (\(n, t) -> object ["contact_id" .= n, "display_name" .= t])
    pending = table (\(n, t) -> object ["request_id" .= n, "display_name" .= t])
    table f = toJSON . map f <$> mapM numericRow (T.lines answer)
    numericRow t = do
        pair@(key, _) <- splitRow t
        pair <$ validId key
    splitRow t = case T.breakOn "\t" t of
        (key, rest) | not (T.null key || T.null rest) -> pure (key, T.drop 1 rest)
        _ -> reject "Invalid row in the daemon response."

-- Check presentation before dispatch. A rejected QR request must not
-- accidentally reserve an invitation or print a bearer in text form.
whenJsonUnsupported :: Bool -> [String] -> IO ()
whenJsonUnsupported False _ = pure ()
whenJsonUnsupported True args = unless supported $ reject "--json requires a command with structured output."
  where
    supported = case args of
        [_, "--help"] -> False
        [_, _, "--help"] -> False
        ["version"] -> True
        "config" : op : _ -> op `elem` ["check", "show"]
        cmd : rest
            | cmd `elem` ["group", "channel", "invitation", "address"] -> "--qr" `notElem` rest
            | otherwise -> cmd `elem` ["source", "transfers", "personality", "health", "diagnostics", "storage", "limits", "status", "operators", "contacts", "message", "profile"]
        _ -> False

readConfig :: FilePath -> IO Config
readConfig path = loadConfig path >>= either reject pure

printQr :: String -> T.Text -> IO ()
printQr capacityError address = case qrRows address of
    Nothing -> reject capacityError
    Just (width, rows) -> do
        tty <- hIsTerminalDevice stdout
        if tty
            then mapM_ (putStrLn . (++ "\ESC[0m") . concatMap cell) rows
            else do
                putStrLn $ "P1\n" ++ show width ++ " " ++ show width
                mapM_ (putStrLn . unwords . map (\black -> if black then "1" else "0")) rows
  where
    cell black = if black then "\ESC[40m  " else "\ESC[107m  "

commandHelp :: String -> Maybe String
commandHelp topic =
    let key = if topic == "operator" then "operators" else topic
        relevant row = ("  " ++ key ++ " ") `isPrefixOf` row || (key == "operators" && "      " `isPrefixOf` row)
        rows = filter relevant helpRows
     in if null rows then Nothing else Just $ unlines (banner : usage : rows)

usage :: String
usage = "Usage: ianus [--config FILE] [--runtime-dir DIR] [--json] COMMAND"

banner :: String
banner = productNameString ++ " command-line interface"

help :: String
help = unlines (banner : usage : helpRows)

helpRows :: [String]
helpRows =
    [ "  help CATEGORY | CATEGORY --help    Show related commands"
    , "  init                               Initialize an identity"
    , "  run                                Run the gateway"
    , "  diagnostics                        Private queue and supervision metrics"
    , "  health                             Private aggregate counters since startup"
    , "  storage status                     Inspect registry capacity"
    , "  limits status                      Show configured request budgets"
    , "  transfers status                   Inspect source worker and retained inputs"
    , "  source status                      Show source policy and pending work"
    , "  source cleanup --dry-run           Count unused source directories"
    , "  source cleanup --yes               Remove only verified unused inputs"
    , "  personality status                 Show active mention limits and policy"
    , "  personality phrases                List the built-in Latin catalog"
    , "  status                             Query the running local daemon"
    , "  operators audit                    Session totals by permission and outcome"
    , "  operators list | show CONTACT      Inspect active remote grants"
    , "  operators add CONTACT --role ROLE --yes"
    , "      ROLE is observer, moderator, administrator or comma-separated permissions"
    , "      No role includes messages.read or messages.send by default"
    , "  operators remove CONTACT --yes     Revoke remote administration"
    , "  group list [--after ID]            List eligible local group IDs"
    , "  group permissions ID               Inspect effective group command policy"
    , "  channel link ID [--qr]             Export a verified observer link"
    , "  group link-info ID                 Inspect link state and join role without a URI"
    , "  group show ID | status ID          Inspect the current local group state"
    , "  group invitations [--after ID]     List pending local group invitation IDs"
    , "  group accept ID | reject ID --yes"
    , "  group reconcile ID --yes | leave ID --yes"
    , "  group revoke-link ID --yes         Revoke the bot's link for this group"
    , "  group link [ID] [ROLE] [--qr]      Group member (default) or observer, channel observer only"
    , "  group set-link-role ID ROLE --yes  Create or change a group link for all holders"
    , "  invitation list [--after ID] | revoke ID --yes"
    , "  invitation create [--qr]           Create a one-time private contact invitation"
    , "  address [--qr]                     Print address, terminal QR or redirected PBM"
    , "  address revoke --yes               Revoke the public contact address"
    , "  address regenerate --yes           Replace the public contact address"
    , "  contacts list [--after ID]         Print a page of active contact IDs and names"
    , "  contacts show ID | pending [--after ID] | accept REQUEST | reject REQUEST --yes"
    , "  message recent CONTACT | send CONTACT TEXT | send CONTACT --file PATH"
    , "  profile show | update --yes"
    , "  profile set-{name,full-name,description,biography,image} VALUE --yes"
    , "  profile set-biography --file PATH --yes"
    , "  profile remove-{full-name,description,biography,image} --yes"
    , "  contacts remove ID --yes           Remove a contact"
    , "  config check [--deployment]        Validate configuration or service prerequisites"
    , "  config validate [--deployment]     Alias for config check"
    , "  config show                        Print a redacted policy summary"
    , "  config generate                    Print the configuration template"
    , "  help chat                          Print the complete remote command catalog"
    , "  version                            Show release and backend"
    ]
