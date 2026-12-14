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
{-# LANGUAGE TemplateHaskell #-}

module Ianus.CLI (main, jsonResult, qrRows) where

import qualified Codec.QRCode as QR
import Control.Exception (catch, throwIO)
import Control.Monad (unless, void, when)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.FileEmbed (embedFile)
import qualified Data.Map.Strict as M
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Text.IO as T
import Data.Version (showVersion)
import Ianus.Config (Config, cfgEncryptLinks, cfgEncrypted, cfgStorageDirectory, loadConfig)
import qualified Ianus.Control as Control
import Ianus.Daemon
import Ianus.LinkRegistry (linkCredential)
import Ianus.Logging (diagnosticFor)
import Ianus.Profile (desiredProfile)
import Ianus.Protocol (ProfileField (..))
import Ianus.Security (checkPrivateDirectory, checkStateLocation, credential, readTrustedInput, reject)
import Ianus.Storage (requireEncryptionBackend)
import Paths_ianus (version)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath (isAbsolute)
import System.IO (hIsTerminalDevice, hPutStrLn, stderr, stdout)

main :: IO ()
main =
    (getArgs >>= options False "/etc/ianus/ianus.toml" "/run/ianus") `catch` \err ->
        case diagnosticFor err of
            Just message -> hPutStrLn stderr message >> exitFailure
            Nothing -> throwIO err

options :: Bool -> FilePath -> FilePath -> [String] -> IO ()
options json _ runtime ("--config" : path : rest) = options json path runtime rest
options json config _ ("--runtime-dir" : path : rest) = options json config path rest
options _ config runtime ("--json" : rest) = options True config runtime rest
options json config runtime args = do
    unless (isAbsolute runtime) $ reject "--runtime-dir requires an absolute path."
    let rpc = Control.request runtime
        withConfig f = readConfig config >>= f
        call op = do
            answer <- rpc op
            if json
                then do
                    result <- jsonResult op answer
                    L.putStrLn (encode $ object ["version" .= (1 :: Int), "result" .= result])
                else T.putStrLn answer
        identifier raw =
            maybe
                (reject "Invalid ID. Use the positive decimal ID from the relevant listing.")
                pure
                (Control.parseContactId $ TE.encodeUtf8 $ T.pack $ take 20 raw)
        byId op raw = identifier raw >>= call . op
        groupQr op = rpc op >>= printQr "Group link exceeds QR capacity. Export it as text."
        textFile path = do
            bytes <- readTrustedInput path 16384
            either (const $ reject "Input file must contain UTF-8 text.") pure (TE.decodeUtf8' bytes)
        set field t = call (Control.ProfileSet field t)
        requireYes = reject "Repeat this operation with --yes as its last argument."
    whenJsonUnsupported json args
    case args of
        [] -> putStr help
        ["help"] -> putStr help
        ["--help"] -> putStr help
        ["version"] -> putStrLn $ "ianus " ++ showVersion version
        "config" : "check" : flags | null flags || flags == ["--deployment"] -> withConfig $ \conf -> do
            checkStateLocation runtime (cfgStorageDirectory conf)
            void $ desiredProfile conf
            if null flags
                then putStrLn "Configuration valid."
                else do
                    checkPrivateDirectory runtime
                    checkPrivateDirectory (cfgStorageDirectory conf)
                    key <- credential (cfgEncrypted conf)
                    void $ linkCredential (cfgEncryptLinks conf) key
                    when (cfgEncrypted conf) requireEncryptionBackend
                    putStrLn "Configuration, directories and credential prerequisites valid."
        ["config", "generate"] -> B.putStr $(embedFile "config/ianus.toml")
        ["init"] -> withConfig $ \conf -> initialize conf runtime
        ["run"] -> withConfig $ \conf -> runDaemonWithConfig conf runtime (readConfig config)
        ["storage", "status"] -> call Control.StorageStatus
        ["limits", "status"] -> call Control.LimitsStatus
        ["status"] -> call Control.Status
        ["group", "link"] -> call Control.GroupLink
        ["group", "link", "--qr"] -> groupQr Control.GroupLink
        ["group", "link", gid] -> byId Control.GroupLinkFor gid
        ["group", "link", gid, "--qr"] -> identifier gid >>= groupQr . Control.GroupLinkFor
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

-- IDs stay decimal strings so JSON clients retain all 63 positive bits.
jsonResult :: Control.Command -> T.Text -> IO Value
jsonResult op answer = case op of
    Control.StorageStatus -> statusObject ["allocated_bytes", "effective_limit_bytes", "reusable_bytes", "page_size_bytes", "writes"]
    Control.LimitsStatus -> statusObject ["global_per_minute", "per_conversation_per_minute"]
    Control.Groups -> groupIds
    Control.GroupsAfter _ -> groupIds
    Control.GroupInvitations -> groupIds
    Control.GroupInvitationsAfter _ -> groupIds
    Control.GroupStatus gid -> pure $ object ["group_id" .= show gid, "state" .= answer]
    Control.Invitations -> invitations
    Control.InvitationsAfter _ -> invitations
    Control.Contacts -> contacts
    Control.ContactsAfter _ -> contacts
    Control.ContactShow _ -> do
        (n, name) <- numericRow answer
        pure (object ["contact_id" .= n, "display_name" .= name])
    Control.Pending -> pending
    Control.PendingAfter _ -> pending
    Control.Recent _ -> table (\(n, t) -> object ["item_id" .= n, "text" .= t])
    Control.ProfileShow -> toJSON . M.fromList <$> mapM splitRow (T.lines answer)
    _ -> pure (toJSON answer)
  where
    statusObject keys = do
        -- All status messages fit in 256 characters even at the largest
        -- supported limits. Bound row splitting on a malformed reply.
        unless (T.null $ T.drop 256 answer) $ reject invalidStatus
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
                Just number -> pure (key, toJSON number)
                Nothing -> reject invalidStatus
    invalidStatus = "Invalid status fields in the daemon response."
    groupIds = toJSON <$> mapM validId (T.lines answer)
    validId key = case Control.parseContactId (TE.encodeUtf8 key) of
        Just _ -> pure key
        Nothing -> reject "Invalid identifier in the daemon response."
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

whenJsonUnsupported :: Bool -> [String] -> IO ()
whenJsonUnsupported True ("group" : rest) | "--qr" `notElem` rest = pure ()
whenJsonUnsupported True (cmd : rest)
    | cmd `elem` ["storage", "limits", "status", "contacts", "message", "profile", "address", "invitation"] && rest `notElem` [["--qr"], ["create", "--qr"]] = pure ()
whenJsonUnsupported True _ = reject "--json requires an administrative command with text output."
whenJsonUnsupported False _ = pure ()

readConfig :: FilePath -> IO Config
readConfig path = loadConfig path >>= either reject pure

-- Even an all-numeric QR symbol holds fewer than 8192 characters. Avoid
-- asking the encoder to segment a large, valid plain-text control reply.
qrRows :: T.Text -> Maybe (Int, [[Bool]])
qrRows address
    | T.length address > 8192 = Nothing
    | otherwise = do
        qr <- QR.encodeText (QR.defaultQRCodeOptions QR.M) QR.Utf8WithoutECI (T.unpack address)
        let width = QR.qrImageSize qr + 8
            quiet = replicate 4 False
            border = replicate 4 (replicate width False)
            rows = border ++ map (\row -> quiet ++ row ++ quiet) (QR.toMatrix True False qr :: [[Bool]]) ++ border
        pure (width, rows)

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

help :: String
help =
    unlines
        [ "ianus [--config FILE] [--runtime-dir DIR] [--json] COMMAND"
        , "  init | run                         Initialize identity or run the gateway"
        , "  storage status | limits status     Inspect registry capacity or configured request limits"
        , "  status                             Query the running local daemon"
        , "  group list [--after ID]            List eligible local group IDs"
        , "  group show ID | status ID          Inspect the current local group state"
        , "  group invitations [--after ID]     List pending local group invitation IDs"
        , "  group accept ID | reject ID --yes"
        , "  group reconcile ID --yes | leave ID --yes"
        , "  group revoke-link ID --yes         Revoke the bot's link for this group"
        , "  group link [ID] [--qr]             Export a group invitation link"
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
        , "  config generate                    Print the configuration template"
        , "  version | help"
        ]
