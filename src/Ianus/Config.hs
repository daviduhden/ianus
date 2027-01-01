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
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}

module Ianus.Config (
    Config,
    cfgDisplayName,
    cfgFullName,
    cfgDescription,
    cfgBiography,
    cfgImage,
    cfgWelcomeMessage,
    cfgBotLanguage,
    cfgPersonality,
    cfgSourceEnabled,
    cfgRemoteEnabled,
    cfgAutoAccept,
    cfgEncrypted,
    cfgRequireExistingIdentity,
    cfgEncryptLinks,
    cfgStrictServers,
    cfgStorageDirectory,
    cfgLinkRegistryMaxBytes,
    linkRegistryPath,
    cfgRetentionSeconds,
    cfgMaxContacts,
    cfgMaxGroups,
    cfgMaxPendingGroupInvitations,
    cfgMaxGroupConnections,
    cfgMaxPendingRequests,
    cfgMaxConcurrentOperations,
    cfgRequestsPerMinute,
    cfgPublicPerConversation,
    cfgMemberLimit,
    cfgGroupEnabled,
    cfgGroupAutoAccept,
    cfgGroupId,
    groupCommandEnabled,
    cfgSmp,
    cfgXftp,
    cfgProxy,
    cfgConnectTimeout,
    cfgRetryInitial,
    cfgRetryMax,
    validateDisplayName,
    validateFullName,
    validateDescription,
    validateBiography,
    validateImagePath,
    configuredSmpServer,
    invitationServerAllowed,
    loadConfig,
    parseConfig,
) where

import Control.Exception (IOException, catch)
import Control.Monad (foldM, unless, when)
import Data.ByteArray.Encoding (Base (Base32), convertFromBase)
import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Short qualified as SB
import Data.Char (isAscii, isAsciiLower, isAsciiUpper, isControl, isDigit, toLower, toUpper)
import Data.Foldable (traverse_)
import Data.Int (Int64)
import Data.List (isSuffixOf, nub)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as M
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Ianus.Brand (defaultBotName)
import Ianus.Database (identityBackend, postgres)
import Ianus.Personality (PersonalityConfig (..), defaultPersonalityConfig)
import Ianus.Public.Language (Language (English), parseLanguage)
import Ianus.Security (AdminError (..), readPrivateCredential, readTrustedInput)
import Ianus.Upstream (encodeBytes)
import Simplex.Chat.Library.Commands (mkValidName)
import Simplex.Chat.Operators (presetServerAddress)
import Simplex.Chat.Operators.Presets (allPresetServers, fluxXFTPServers)
import Simplex.FileTransfer.Client.Presets (defaultXFTPServers)
import Simplex.Messaging.Crypto (KeyHash (..), sha3_256)
import Simplex.Messaging.Encoding.String (strDecode)
import Simplex.Messaging.Protocol (
    ProtoServerWithAuth (..),
    ProtocolServer (..),
    ProtocolTypeI,
    SMPServer,
    SMPServerWithAuth,
    XFTPServerWithAuth,
 )
import Simplex.Messaging.Transport.Client (SocksAuth (..), SocksProxyWithAuth (..), TransportHost (..))
import System.FilePath (isAbsolute, normalise, splitDirectories, (</>))
import Text.Read (readMaybe)
import Toml qualified

-- Deliberately opaque, with no Show instance: server creation passwords may
-- be present after resolving credentials. The constructor stays private,
-- but callers can update exported fields on a decoded record.
data Config = Config
    { cfgDisplayName, cfgFullName, cfgDescription, cfgBiography, cfgImage, cfgWelcomeMessage :: Text
    , cfgAutoAccept, cfgEncrypted, cfgRequireExistingIdentity, cfgEncryptLinks, cfgStrictServers, cfgGroupEnabled, cfgGroupAutoAccept :: Bool
    , cfgBotLanguage :: Language
    , cfgPersonality :: PersonalityConfig
    , cfgRemoteEnabled, cfgSourceEnabled :: Bool
    , cfgMemberLimit :: Int
    , cfgGroupCommands :: GroupCommands
    , cfgStorageDirectory :: FilePath
    , cfgLinkRegistryMaxBytes :: Int64
    , cfgMaxContacts, cfgMaxGroups, cfgMaxPendingGroupInvitations, cfgMaxGroupConnections, cfgMaxPendingRequests, cfgMaxConcurrentOperations, cfgRequestsPerMinute, cfgPublicPerConversation :: Int
    , cfgGroupId :: Maybe Int64
    , cfgInvitationHosts :: InvitationHosts
    , cfgSmp :: NonEmpty SMPServerWithAuth
    , cfgXftp :: NonEmpty XFTPServerWithAuth
    , cfgProxy :: Maybe SocksProxyWithAuth
    , cfgConnectTimeout, cfgRetryInitial, cfgRetryMax, cfgRetentionSeconds :: Int
    }

-- PostgreSQL gateways also inspect this SQLite path. A surviving archive
-- or marker from an older deployment must block a fresh history.
linkRegistryPath :: Config -> FilePath
linkRegistryPath cfg = cfgStorageDirectory cfg </> "links.sqlite3"

-- A policy only filters requests. It grants no membership or controller role.
data GroupCommands = GroupCommands (M.Map String Bool) (M.Map Int64 (M.Map String Bool))

groupCommandEnabled :: Config -> Int64 -> String -> Bool
groupCommandEnabled cfg gid command =
    cfgGroupEnabled cfg
        && gid > 0
        && maybe True (== gid) (cfgGroupId cfg)
        && M.member command publicGroupCommands
        && M.findWithDefault False command (M.findWithDefault defaults gid overrides)
  where
    GroupCommands defaults overrides = cfgGroupCommands cfg

type Checked a = Either String a
type Credentials = M.Map String B.ByteString

-- Resolve only validated server credential names. Parsing and decoding stay
-- separate so a reference cannot turn an arbitrary TOML value into a path.
loadConfig :: FilePath -> IO (Checked Config)
loadConfig path = (readConfig `catch` ioErrorResult) `catch` safeDiagnostic
  where
    ioErrorResult :: IOException -> IO (Checked Config)
    ioErrorResult _ = pure $ Left "Cannot read configuration or a required credential."
    safeDiagnostic (AdminError message) = pure $ Left message
    readConfig = do
        raw <- readTrustedInput path maxConfigBytes
        case TE.decodeUtf8' raw of
            Right txt -> case parseTable txt of
                Left e -> pure $ Left e
                Right tbl -> case serverRefs tbl of
                    Left e -> pure $ Left e
                    Right names -> do
                        creds <- traverse (\n -> (,) n <$> readPrivateCredential n 4096) names
                        pure $ decodeConfig (M.fromList creds) tbl
            _ -> pure $ Left "Configuration must be UTF-8 and at most 128 KiB."

-- Pure decoder for configurations containing public URIs only.
parseConfig :: Text -> Checked Config
parseConfig text = parseTable text >>= decodeConfig M.empty

maxConfigBytes :: Int
maxConfigBytes = 128 * 1024

-- Keep source positions inside the parser. Translate keys only at each
-- table boundary so validation and diagnostics keep the existing schema.
type ConfigTable = M.Map String Toml.Value

tableFields :: Toml.Table -> ConfigTable
tableFields (Toml.MkTable entries) = M.mapKeys T.unpack $ M.map snd entries

parseTable :: Text -> Checked ConfigTable
parseTable text
    | T.length text > maxConfigBytes || B.length (TE.encodeUtf8 text) > maxConfigBytes = Left "Configuration exceeds size limit."
    | otherwise = case Toml.parse text of
        Left _ -> Left "Invalid TOML (check syntax and duplicate keys)."
        Right t -> Right $ tableFields $ Toml.forgetTableAnns t

type Section = (String, ConfigTable)

known :: [String] -> Section -> Checked ()
known keys (name, t) = require (all (`elem` keys) $ M.keys t) $ "Unknown key in " ++ name ++ "."

section :: ConfigTable -> String -> [String] -> Checked Section
section table name keys = case M.lookup name table of
    Just (Toml.Table t) -> do
        let result = (name, tableFields t)
        known keys result
        pure result
    _ -> Left $ "Expected table [" ++ name ++ "]."

optionalSection :: ConfigTable -> String -> [String] -> Checked Section
optionalSection table name keys
    | M.member name table = section table name keys
    | otherwise = pure (name, M.empty)

require :: Bool -> String -> Checked ()
require ok why = unless ok $ Left why

field :: Section -> String -> (Toml.Value -> Maybe a) -> Checked a
field (name, t) key f =
    maybe (Left $ "Invalid or missing " ++ name ++ "." ++ key ++ ".") Right $
        M.lookup key t >>= f

string :: Section -> String -> Checked Text
string s k = field s k $ \v -> case v of
    Toml.Text x -> Just x
    _ -> Nothing

bool :: Section -> String -> Checked Bool
bool s k = field s k $ \v -> case v of
    Toml.Bool x -> Just x
    _ -> Nothing

bounded :: Section -> String -> Integer -> Integer -> Checked Int
bounded s k lo hi = field s k $ \v -> case v of
    Toml.Integer x | lo <= x && x <= hi -> Just $ fromInteger x
    _ -> Nothing

strings :: Section -> String -> Checked [String]
strings s k = field s k $ \v -> case v of
    Toml.List xs | length xs <= 32 -> traverse asString xs
    _ -> Nothing
  where
    asString (Toml.Text x) | T.length x <= 4096 = Just $ T.unpack x
    asString _ = Nothing

servers :: ConfigTable -> Checked Section
servers t = section t "servers" ["smp", "xftp", "chat_relays", "notifications"]

serverRefs :: ConfigTable -> Checked [String]
serverRefs t = do
    s <- servers t
    vals <- (++) <$> strings s "smp" <*> strings s "xftp"
    let names = nub [T.unpack n | v <- vals, Just n <- [T.stripPrefix "credential:" $ T.pack v]]
    traverse_ checkName names
    pure names
  where
    checkName n =
        require
            ( "server-" `T.isPrefixOf` T.pack n
                && length n > 7
                && length n <= 80
                && all (\c -> asciiAlnum c || c == '-') n
            )
            "Use a credential:server-NAME reference with ASCII letters, numbers and hyphens."

asciiAlnum :: Char -> Bool
asciiAlnum c = isAsciiLower c || isAsciiUpper c || isDigit c

-- Group aliases by pinned key and effective port before counting servers.
-- Two routes to one relay must not become two independent choices for Chat.
serverList :: (ProtocolTypeI p) => Credentials -> Bool -> Section -> String -> String -> Checked (NonEmpty (ProtoServerWithAuth p))
serverList creds strict s k defaultPort = do
    xs <- strings s k >>= traverse one
    grouped <- foldM addServer [] xs
    maybe (Left $ "Configure at least one pinned server in servers." ++ k ++ ".") Right $ NE.nonEmpty grouped
  where
    -- Chat reports USETooManyHosts above two SMP hosts.
    hostLimit = if k == "smp" then 2 else 8
    endpoint srv = (keyHash srv, if null (port srv) then defaultPort else port srv)
    -- Preserve the operator's host order in the single upstream server value.
    addServer seen entry@(ProtoServerWithAuth srv auth) =
        case break ((== endpoint srv) . endpoint . protoServer) seen of
            (_, []) -> pure $ seen ++ [entry]
            (before, ProtoServerWithAuth first firstAuth : after) -> do
                require (auth == firstAuth) "Aliases for one server must use identical authentication."
                let hosts = host first <> host srv
                    names = map canonicalServerHost $ NE.toList hosts
                    merged = ProtoServerWithAuth (first{host = hosts}) auth
                require (length names <= hostLimit && length (nub names) == length names) "Duplicate or excessive server aliases."
                require (B.length (encodeBytes merged) <= 4096) "Combined server URI exceeds its size limit."
                pure $ before ++ (merged : after)
    one item = do
        (uri, private) <- case T.stripPrefix "credential:" $ T.pack item of
            Nothing -> pure (TE.encodeUtf8 $ T.pack item, False)
            Just name -> case M.lookup (T.unpack name) creds of
                Nothing -> Left "A referenced server credential is unavailable."
                Just bytes -> pure (maybe bytes id $ B.stripSuffix "\n" bytes, True)
        require (B.length uri <= 4096 && BC.all (\c -> isAscii c && not (isControl c)) uri) "Invalid server URI."
        server@(ProtoServerWithAuth srv auth) <- either (const $ Left $ "Invalid server URI in servers." ++ k ++ ".") Right (strDecode uri)
        require (private || not (isJust auth)) "Keep server passwords outside TOML using credential:server-NAME."
        let ProtocolServer{host, port, keyHash = KeyHash fp} = srv
        require (SB.length fp == 32) "Expected a SHA-256 server CA fingerprint."
        require (null port || maybe False (\p -> p >= 1 && p <= 65535) (readMaybe port :: Maybe Integer)) "Invalid server port."
        -- Reject overflowed/sanitized ports and wrapped IPv4 octets accepted
        -- by the upstream permissive parser, as well as duplicate host aliases.
        let authority = BC.drop 1 $ BC.dropWhile (/= '@') uri
        require (validAuthority authority) "Invalid server host or port."
        require (length host <= hostLimit && length (nub $ map canonicalServerHost $ NE.toList host) == length host) "Invalid server host list."
        traverse_ checkHost host
        when strict $ require (not $ isPreset srv) "Public preset infrastructure is prohibited in strict mode."
        pure server

-- A host list may contain bracketed IPv6 addresses. Verify IPv4 octets and
-- the raw port before upstream's bounded numeric parser can wrap.
validAuthority :: B.ByteString -> Bool
validAuthority input = case splitPort (BC.unpack input) of
    Nothing -> False
    Just (hosts, p) -> validPort p && all validRawHost (T.splitOn "," $ T.pack hosts)
  where
    splitPort = go False []
    go inside acc [] = if inside then Nothing else Just (reverse acc, Nothing)
    go False acc ('[' : rs) = go True ('[' : acc) rs
    go True acc (']' : rs) = go False (']' : acc) rs
    go False acc (':' : rs) = Just (reverse acc, Just rs)
    go inside acc (c : rs) = go inside (c : acc) rs
    validPort Nothing = True
    validPort (Just ds) =
        not (null ds)
            && length ds <= 5
            && all isDigit ds
            && maybe False (\p -> p >= 1 && p <= 65535) (readMaybe ds :: Maybe Int)
    validRawHost h
        | T.all (\c -> isDigit c || c == '.') h =
            let octets = T.splitOn "." h in length octets == 4 && all octet octets
        | otherwise = not $ T.null h
    octet x =
        not (T.null x)
            && T.length x <= 3
            && (x == "0" || not ("0" `T.isPrefixOf` x))
            && maybe False (\n -> n <= 255) (readMaybe (T.unpack x) :: Maybe Int)

isOnionHost :: TransportHost -> Bool
isOnionHost (THOnionHost _) = True
isOnionHost _ = False

-- Local transport and advertised routes are independent. IANUS can reach
-- a relay via clearnet while a recipient reaches the same queue via Tor.
data InvitationHosts = AnyHosts | ClearnetHosts | OnionHosts | DualHosts

-- These are presence requirements. A dual-address relay can satisfy either
-- single-host policy without removing its other address from the link.
matchesInvitationHosts :: InvitationHosts -> NonEmpty TransportHost -> Bool
matchesInvitationHosts policy hosts = case policy of
    AnyHosts -> True
    ClearnetHosts -> clearnet
    OnionHosts -> onion
    DualHosts -> clearnet && onion
  where
    clearnet = any (not . isOnionHost) hosts
    onion = any isOnionHost hosts

-- A queued connection may carry a different representation than the
-- configured URI. Check the actual advertised hosts before exporting it.
invitationServerAllowed :: Config -> SMPServer -> Bool
invitationServerAllowed cfg srv@ProtocolServer{host} =
    matchesInvitationHosts (cfgInvitationHosts cfg) host && configuredSmpServer cfg srv

-- Normalize ASCII DNS letters for comparison only. Keep the original
-- spelling in transport requests and issued URIs.
canonicalServerHost :: TransportHost -> TransportHost
canonicalServerHost (THDomainName dns) = THDomainName $ map lower dns
  where
    lower c = if isAsciiUpper c then toLower c else c
canonicalServerHost other = other

-- A listener may advertise a subset of the configured aliases. Every host
-- it does advertise must belong to the same pinned endpoint.
configuredSmpServer :: Config -> SMPServer -> Bool
configuredSmpServer cfg ProtocolServer{host = advertised, port = advertisedPort, keyHash = pin} =
    any sameRelay (cfgSmp cfg)
  where
    effectivePort "" = "5223"
    effectivePort p = p
    sameRelay (ProtoServerWithAuth ProtocolServer{host, port, keyHash} _) =
        keyHash == pin && effectivePort port == effectivePort advertisedPort && all ((`elem` fmap canonicalServerHost host) . canonicalServerHost) advertised

checkHost :: TransportHost -> Checked ()
checkHost h = case h of
    THDomainName name -> require (length name <= 253 && not (".onion" `isSuffixOf` map toLower name) && all label (T.splitOn "." $ T.pack name)) "Invalid DNS server name."
    THOnionHost n -> require (validOnionV3 $ SB.fromShort n) "Invalid v3 onion service address."
    _ -> Right ()
  where
    label x =
        not (T.null x)
            && T.length x <= 63
            && T.all (\c -> asciiAlnum c || c == '-') x
            && not (T.isPrefixOf "-" x || T.isSuffixOf "-" x)

-- Tor rend-spec ONIONADDRESS encodes a 32-byte identity key, a two-byte
-- checksum and the version byte. The upstream host parser checks the suffix.
validOnionV3 :: B.ByteString -> Bool
validOnionV3 hostname =
    case B.stripSuffix ".onion" hostname of
        Just label | B.length label == 56 && BC.all validChar label ->
            case convertFromBase Base32 (BC.map toUpper label) of
                Right payload ->
                    let (key, suffix) = B.splitAt 32 payload
                        version = B.singleton 3
                        checksum = B.take 2 $ sha3_256 (".onion checksum" <> key <> version)
                     in B.length key == 32 && suffix == checksum <> version
                Left _ -> False
        _ -> False
  where
    validChar c = isAsciiLower c || (c >= '2' && c <= '7')

isPreset :: ProtocolServer p -> Bool
isPreset ProtocolServer{host, keyHash} = keyHash `elem` keys || any public host
  where
    smp = NE.toList allPresetServers
    xftp = map protoServer (NE.toList defaultXFTPServers) ++ map presetServerAddress fluxXFTPServers
    keys = map serverKey smp ++ map serverKey xftp
    aliases = concatMap serverNames smp ++ concatMap serverNames xftp
    serverKey ProtocolServer{keyHash = k} = k
    serverNames ProtocolServer{host = hs} = NE.toList hs
    public h =
        canonicalServerHost h `elem` map canonicalServerHost aliases || case h of
            THDomainName hh -> let n = map toLower hh in any (\d -> n == d || ('.' : d) `isSuffixOf` n) ["simplex.im", "simplexonflux.com"]
            _ -> False

safePath :: Text -> Bool
safePath path =
    isAbsolute p
        && normalise p /= "/"
        && not (T.any isControl path)
        && all (\component -> component `notElem` [".", ".."]) (splitDirectories p)
  where
    p = T.unpack path

validateDisplayName, validateFullName, validateDescription, validateBiography, validateImagePath :: Text -> Checked ()
validateDisplayName name =
    require
        (not (T.null name) && T.length name <= 50 && T.unpack name == mkValidName (T.unpack name))
        "Invalid profile.display_name."
validateFullName name = require (T.length name <= 128 && T.all singleLine name) "Invalid profile.full_name."
  where
    singleLine c = not (isControl c) && c /= '\x2028' && c /= '\x2029'
validateDescription t = require (T.length t <= 160 && cleanMultiline t) "Invalid short description (maximum 160 characters)."
validateBiography t = require (T.length t <= 2048 && cleanMultiline t) "Invalid biography (maximum 2048 characters)."
validateImagePath path = require (T.null path || safePath path) "profile.image must be empty or an absolute path."

cleanMultiline :: Text -> Bool
cleanMultiline = T.all (\c -> not (isControl c) || c == '\n')

publicGroupCommands :: M.Map String Bool
publicGroupCommands = M.fromList [(key, True) | key <- ["link", "source", "help", "address", "personality"]]

decodeGroupCommands :: Bool -> ConfigTable -> Checked GroupCommands
decodeGroupCommands remoteEnabled group = do
    let keys = ["info", "admin_requests"] ++ M.keys publicGroupCommands
        readPolicy table = do
            let policy = ("group.commands", table)
            known keys policy
            values <- M.traverseWithKey (\key _ -> bool policy key) table
            require (remoteEnabled || M.lookup "admin_requests" values /= Just True) "Group administration requests require administration.remote_enabled = true."
            -- Preserve old source opt-outs without reviving group administration.
            case M.lookup "info" values of
                Nothing -> pure values
                Just legacy -> do
                    require (maybe True (== legacy) $ M.lookup "source" values) "Conflicting group.commands.info and source."
                    pure $ M.insert "source" legacy values
    (_, commands) <- optionalSection group "commands" ("overrides" : keys)
    -- Left-biased union resolves policy once, from built-in defaults to site
    -- settings to a group's explicit keys. Lookup can then use one complete map.
    defaults <- (`M.union` publicGroupCommands) <$> readPolicy (M.delete "overrides" commands)
    let override (key, Toml.Table settings)
            | length key <= 19
            , all isDigit key
            , Just n <- (readMaybe key :: Maybe Integer)
            , n > 0 && n <= toInteger (maxBound :: Int64)
            , show n == key = do
                changes <- readPolicy $ tableFields settings
                pure (fromInteger n, changes `M.union` defaults)
        override _ = Left "Expected group.commands.overrides tables keyed by positive decimal group IDs."
    overrides <- case M.lookup "overrides" commands of
        Nothing -> pure M.empty
        Just (Toml.Table table)
            | let entries = tableFields table
            , M.size entries <= 10000 ->
                M.fromList <$> traverse override (M.toList entries)
        _ -> Left "Expected at most 10000 group command overrides."
    pure $ GroupCommands defaults overrides

decodePersonality :: ConfigTable -> Checked PersonalityConfig
decodePersonality t = do
    policy <-
        optionalSection
            t
            "personality"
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
    let defaults = defaultPersonalityConfig
        flag key value = if M.member key (snd policy) then bool policy key else pure (value defaults)
        limit key upper value = if M.member key (snd policy) then bounded policy key 1 upper else pure (value defaults)
    PersonalityConfig
        <$> flag "enabled" personalityEnabled
        <*> flag "group_mentions" groupMentions
        <*> flag "direct_mentions" directMentions
        <*> limit "user_cooldown_seconds" 3600 userCooldownSeconds
        <*> limit "group_cooldown_seconds" 3600 groupCooldownSeconds
        <*> limit "group_window_seconds" 3600 groupWindowSeconds
        <*> limit "group_max_responses" 100 groupMaxResponses
        <*> limit "global_window_seconds" 3600 globalWindowSeconds
        <*> limit "global_max_responses" 1000 globalMaxResponses
        <*> limit "recent_phrases" 64 recentPhrases

decodeConfig :: Credentials -> ConfigTable -> Checked Config
decodeConfig creds t = do
    known ["profile", "contact", "network", "servers", "proxy", "storage", "limits", "logging", "group", "bot", "administration", "personality"] ("configuration", t)
    p <- section t "profile" ["display_name", "full_name", "description", "biography", "image"]
    cfgDisplayName <-
        if M.member "display_name" (snd p)
            then string p "display_name"
            else pure defaultBotName
    cfgFullName <- string p "full_name"
    originalDescription <- string p "description"
    -- Existing configurations stored description in the long SimpleX field.
    (cfgDescription, cfgBiography) <-
        if M.member "biography" (snd p)
            then (,) originalDescription <$> string p "biography"
            else pure ("", originalDescription)
    cfgImage <- string p "image"
    validateDisplayName cfgDisplayName
    validateFullName cfgFullName
    validateDescription cfgDescription
    validateBiography cfgBiography
    validateImagePath cfgImage

    contact <- section t "contact" ["permanent_address", "auto_accept", "allow_incognito", "welcome_message"]
    bool contact "permanent_address" >>= (\b -> require b "Only permanent contact addresses are implemented.")
    cfgAutoAccept <- bool contact "auto_accept"
    bool contact "allow_incognito" >>= (\b -> require b "A remote incognito profile cannot be identified or rejected.")
    cfgWelcomeMessage <- string contact "welcome_message"
    require (T.length cfgWelcomeMessage <= 1024 && cleanMultiline cfgWelcomeMessage) "Invalid contact.welcome_message."

    bot <- optionalSection t "bot" ["language", "source_enabled"]
    cfgSourceEnabled <- if M.member "source_enabled" (snd bot) then bool bot "source_enabled" else pure True
    cfgBotLanguage <-
        if M.member "language" (snd bot)
            then do
                code <- string bot "language"
                maybe (Left "Expected bot.language to be en, es, ru or zh, or a supported locale tag.") pure (parseLanguage code)
            else pure English
    cfgPersonality <- decodePersonality t
    administration <- optionalSection t "administration" ["remote_enabled"]
    cfgRemoteEnabled <- if M.member "remote_enabled" (snd administration) then bool administration "remote_enabled" else pure False

    n <- section t "network" ["strict_servers", "connect_timeout", "reconnect", "ipv4", "ipv6", "retry_initial", "retry_max", "invitation_hosts"]
    cfgStrictServers <- bool n "strict_servers"
    cfgConnectTimeout <- bounded n "connect_timeout" 1 300
    bool n "reconnect" >>= (\b -> require b "The persistent agent requires reconnect = true.")
    ip4 <- bool n "ipv4"
    ip6 <- bool n "ipv6"
    require (ip4 && ip6) "The official resolver requires dual-stack mode; restrict IP families in the OS."
    let optionalBound key fallback = if M.member key (snd n) then bounded n key 1 1800 else pure fallback
    cfgRetryInitial <- optionalBound "retry_initial" 2
    cfgRetryMax <- optionalBound "retry_max" 180
    require (cfgRetryInitial <= cfgRetryMax) "retry_initial exceeds retry_max."

    s <- servers t
    cfgSmp <- serverList creds cfgStrictServers s "smp" "5223"
    require (null (NE.tail cfgSmp)) "Contact and invitation links require exactly one configured SMP server."
    cfgXftp <- serverList creds cfgStrictServers s "xftp" "443"
    g <- optionalSection t "group" ["enabled", "auto_accept", "id", "commands"]
    cfgGroupEnabled <- if M.member "enabled" (snd g) then bool g "enabled" else pure True
    accept <- if M.member "auto_accept" (snd g) then bool g "auto_accept" else pure True
    let cfgGroupAutoAccept = cfgGroupEnabled && accept
    cfgGroupId <-
        if M.member "id" (snd g)
            then
                Just
                    <$> field
                        g
                        "id"
                        ( \v -> case v of
                            Toml.Integer x | x > 0 && x <= toInteger (maxBound :: Int64) -> Just $ fromInteger x
                            _ -> Nothing
                        )
            else pure Nothing
    require (cfgGroupEnabled || not (isJust cfgGroupId)) "group.id requires group.enabled = true."
    cfgGroupCommands <- decodeGroupCommands cfgRemoteEnabled (snd g)
    when cfgGroupEnabled $ do
        require cfgStrictServers "Group invitations require network.strict_servers = true."
        require (null (NE.tail cfgXftp)) "Group invitations require exactly one configured XFTP server."
    invitationHosts <- if M.member "invitation_hosts" (snd n) then string n "invitation_hosts" else pure "auto"
    cfgInvitationHosts <- case invitationHosts of
        "auto" -> pure AnyHosts
        "clearnet" -> pure ClearnetHosts
        "onion" -> pure OnionHosts
        "dual" -> pure DualHosts
        _ -> Left "Expected network.invitation_hosts to be auto, clearnet, onion or dual."
    require
        (all (matchesInvitationHosts cfgInvitationHosts . host . protoServer) cfgSmp)
        "Each configured SMP server URI must advertise the alias types required by network.invitation_hosts."
    strings s "chat_relays" >>= (\xs -> require (null xs) "The gateway requires an empty chat_relays list.")
    when (M.member "notifications" $ snd s) $ strings s "notifications" >>= (\xs -> require (null xs) "The daemon does not register a mobile push token.")

    proxy <- section t "proxy" ["enabled", "address", "port", "remote_dns", "fail_closed", "isolate"]
    enabled <- bool proxy "enabled"
    address <- string proxy "address"
    portNumber <- bounded proxy "port" 1 65535
    remote <- bool proxy "remote_dns"
    closed <- bool proxy "fail_closed"
    require (remote && closed) "Only remote DNS and fail-closed SOCKS5 are supported."
    isolate <- if M.member "isolate" (snd proxy) then bool proxy "isolate" else pure True
    -- The pinned hs-socks client constructs an AF_INET socket even when given
    -- SockAddrInet6. IPv6 relay destinations still work through an IPv4 proxy.
    require (not (T.null address) && T.all (\c -> isDigit c || c == '.') address) "The SOCKS listener address must be numeric IPv4."
    let proxyAddr = T.unpack address ++ ":" ++ show portNumber
    require (validAuthority $ BC.pack proxyAddr) "Invalid proxy address."
    proxyEndpoint <-
        either (const $ Left "Invalid numeric IPv4 proxy address.") Right
            $ strDecode
            $ TE.encodeUtf8
            $ T.pack proxyAddr
    let auth = if isolate then SocksIsolateByAuth else SocksAuthNull
        cfgProxy = if enabled then Just (SocksProxyWithAuth auth proxyEndpoint) else Nothing
        hasClearnetHost server = matchesInvitationHosts ClearnetHosts (host $ protoServer server)
    require (enabled || (all hasClearnetHost cfgSmp && all hasClearnetHost cfgXftp)) "An onion-only server requires a SOCKS5 proxy."

    store <- section t "storage" ["backend", "directory", "encrypted", "require_existing_identity", "encrypt_links", "retention_seconds", "link_registry_max_bytes"]
    backend <- if M.member "backend" (snd store) then string store "backend" else pure "sqlite"
    require (backend == identityBackend) "storage.backend does not match the compiled identity backend."
    storage <- string store "directory"
    require (safePath storage) "storage.directory must be a dedicated absolute path."
    let cfgStorageDirectory = T.unpack storage
    cfgLinkRegistryMaxBytes <-
        if M.member "link_registry_max_bytes" (snd store)
            then field store "link_registry_max_bytes" $ \v -> case v of
                -- Keep headroom for the schema; SQLite 3.39 defaults to
                -- at most 1,073,741,823 pages of 4 KiB each.
                Toml.Integer x | x >= 65536 && x <= 4398046507008 -> Just (fromInteger x)
                _ -> Nothing
            else pure 1000000000
    cfgRequireExistingIdentity <- if M.member "require_existing_identity" (snd store) then bool store "require_existing_identity" else pure False
    cfgEncrypted <- bool store "encrypted"
    require (not (postgres && cfgEncrypted)) "PostgreSQL requires storage.encrypted = false. Configure database encryption separately."
    cfgEncryptLinks <- if M.member "encrypt_links" (snd store) then bool store "encrypt_links" else pure False
    require (not cfgEncryptLinks || cfgEncrypted) "Link encryption requires encrypted identity stores."
    cfgRetentionSeconds <- if M.member "retention_seconds" (snd store) then bounded store "retention_seconds" 1 3600 else pure 3600
    let authenticated = isJust . serverBasicAuth
    require
        (cfgEncrypted || not (any authenticated cfgSmp || any authenticated cfgXftp))
        "Server creation passwords require encrypted storage because the agent persists the server list."

    limits <- section t "limits" ["max_contacts", "max_groups", "max_pending_group_invitations", "max_group_connections", "max_pending_requests", "max_concurrent_operations", "connection_requests_per_minute", "public_per_conversation_per_minute", "public_per_member_per_minute"]
    let groupBound k hi fallback = if M.member k (snd limits) then bounded limits k 1 hi else pure fallback
    cfgMaxGroups <- groupBound "max_groups" 10000 100
    cfgMaxPendingGroupInvitations <- groupBound "max_pending_group_invitations" 10000 100
    cfgMaxGroupConnections <- groupBound "max_group_connections" 4096 256
    cfgMaxContacts <- bounded limits "max_contacts" 1 100000
    cfgMaxPendingRequests <- bounded limits "max_pending_requests" 1 10000
    cfgMaxConcurrentOperations <- bounded limits "max_concurrent_operations" 1 1
    cfgRequestsPerMinute <- bounded limits "connection_requests_per_minute" 1 10000

    cfgPublicPerConversation <- groupBound "public_per_conversation_per_minute" 10000 3
    cfgMemberLimit <- groupBound "public_per_member_per_minute" 10000 2

    logs <- section t "logging" ["level", "log_messages", "log_sensitive_data"]
    level <- string logs "level"
    contents <- bool logs "log_messages"
    sensitive <- bool logs "log_sensitive_data"
    require (level == "info" && not contents && not sensitive) "Only lifecycle logging (level = info, sensitive data and messages disabled) is supported."
    pure Config{..}
