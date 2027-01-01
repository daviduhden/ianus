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
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}

module ConfigSpec (run) where

import Control.Exception (IOException, bracket, bracket_, try)
import Control.Monad (forM_, unless, when)
import Data.ByteString qualified as B
import Data.ByteString.Short qualified as SB
import Data.List.NonEmpty qualified as NE
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TEncoding
import Data.Text.IO qualified as T
import Ianus.Brand (defaultBotName, productName, productNameString)
import Ianus.CLI (configSummary)
import Ianus.Config
import Ianus.CredentialFile (matchesServiceReadACL)
import Ianus.Database (backendTemplate, postgres)
import Ianus.GroupQueues (QueuePolicy (..), classifyQueues)
import Ianus.Network
import Ianus.Public.Language (Language (..))
import Ianus.Security (AdminError, credential)
import Ianus.Upstream (encodeBytes, encodeLegacyServer)
import Network.Socket qualified as Socket
import Simplex.Chat (defaultChatConfig)
import Simplex.Chat.Controller qualified as C
import Simplex.Chat.Library.Commands (updateNetworkConfig)
import Simplex.Chat.Options qualified as O
import Simplex.Messaging.Client qualified as N
import Simplex.Messaging.Crypto (KeyHash (..))
import Simplex.Messaging.Encoding.String (strDecode)
import Simplex.Messaging.Protocol (ProtoServerWithAuth (..), ProtocolServer (..))
#if defined(upstreamMsgQLimit)
import Simplex.Messaging.Agent.Env.SQLite qualified as A
#endif
import Simplex.Messaging.Transport (TLS, TransportPeer (TClient))
import Simplex.Messaging.Transport.Client (TransportHost (..), runTransportClient)
import System.Directory (createDirectory, removeDirectoryRecursive)
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath ((</>))
import System.Posix.Files (createSymbolicLink, setFileMode)
import System.Posix.Temp (mkdtemp)
import System.Timeout (timeout)

run :: IO ()
run = do
    -- Construct the Linux ACL bytes independently of the production builder.
    -- The all-ones ID marks entries without a named user or group.
    let absentId = [255, 255, 255, 255]
        -- Literal Linux xattr fixture for service UID 1000, distinct from
        -- ordinary group-read mode. The group object has no permissions.
        acl groupPerm otherPerm =
            B.pack $
                [2, 0, 0, 0, 1, 0, 4, 0]
                    ++ absentId
                    ++ [2, 0, 4, 0, 232, 3, 0, 0, 4, 0, groupPerm, 0]
                    ++ absentId
                    ++ [16, 0, 4, 0]
                    ++ absentId
                    ++ [32, 0, otherPerm, 0]
                    ++ absentId
    check "exact systemd read ACL" $ matchesServiceReadACL 1000 (acl 0 0)
    check "ACL for another user" $ not $ matchesServiceReadACL 1001 (acl 0 0)
    check "group-readable ACL" $ not $ matchesServiceReadACL 1000 (acl 4 0)
    check "world-readable ACL" $ not $ matchesServiceReadACL 1000 (acl 0 4)
    check "plain group mode without ACL" $ not $ matchesServiceReadACL 1000 B.empty
    check "extra ACL entry" $ not $ matchesServiceReadACL 1000 (acl 0 0 <> B.replicate 8 0)

    -- Exercise the template shipped by this build, including its deliberate
    -- placeholder rejection. Substitute a syntactically valid fixture pin.
    template <- backendTemplate <$> T.readFile "config/ianus.toml"
    check "template rejects placeholder fingerprints" (invalid template)
    let valid = T.replace "FINGERPRINT" (T.replicate 43 "A" <> "=") template
        parse = either (fail . ("test configuration: " ++)) pure . parseConfig
    cfg <- parse valid
    let visiblePolicy = configSummary cfg
        hidden = cfg{cfgDisplayName = "Secret", cfgBiography = "Private", cfgStorageDirectory = "/private/fixture"}
    check "configuration summary omits names, biography and state path" $ visiblePolicy == configSummary hidden
    check "configuration summary has a closed field set" $
        map fst visiblePolicy
            == [ "backend"
               , "encrypted"
               , "group_enabled"
               , "strict_servers"
               , "socks"
               , "remote_enabled"
               , "source_enabled"
               , "personality_enabled"
               , "global_per_minute"
               , "per_conversation_per_minute"
               ]
    check "configuration summary hides endpoint details" $
        all (\(_, value) -> not $ any (\needle -> T.isInfixOf needle value) ["smp.example.org", "xftp.example.org", T.replicate 43 "A"]) visiblePolicy
    check "duplicate keys rejected before decoding" $ invalid $ T.replace "source_enabled = true" "source_enabled = true\nsource_enabled = false" valid
    check "quoted and bare keys share one namespace" $ invalid $ T.replace "source_enabled = true" "source_enabled = true\n'source_enabled' = true" valid
    check "server lists require strings" $ invalid $ T.replace "notifications = []" "notifications = [1]" valid
    check "shared product branding constants" $
        productName == "IANUS" && productNameString == "IANUS" && defaultBotName == "IANUS"
    check "default SimpleX display name" $ cfgDisplayName cfg == "IANUS"
    check "default SimpleX full name" $ cfgFullName cfg == "IANUS SimpleX Gateway"
    check "default welcome names the product" $ "Welcome to IANUS!" `T.isInfixOf` cfgWelcomeMessage cfg
    omittedName <- parse $ T.replace "display_name = \"IANUS\"\n" "" valid
    check "omitted display name falls back to the product name" $ cfgDisplayName omittedName == "IANUS"
    customName <- parse $ T.replace "display_name = \"IANUS\"" "display_name = \"CustomBot\"" valid
    check "custom display name overrides the default" $ cfgDisplayName customName == "CustomBot"
    forM_
        [ ("max_groups = 100", 10000)
        , ("max_pending_group_invitations = 100", 10000)
        , ("max_group_connections = 256", 4096)
        ]
        $ \(setting, upper) -> do
            let fieldName = T.takeWhile (/= ' ') setting <> " = "
            forM_ [0, upper + 1 :: Int] $ \bad ->
                check "group resource limit bounds" $ invalid $ T.replace setting (fieldName <> T.pack (show bad)) valid
    legacyLimits <-
        parse
            $ T.replace "max_groups = 100" ""
            $ T.replace "max_group_connections = 256" ""
            $ T.replace "max_pending_group_invitations = 100" "" valid
    check "group resource defaults independent of contact count" $
        (cfgMaxGroups legacyLimits, cfgMaxPendingGroupInvitations legacyLimits, cfgMaxGroupConnections legacyLimits) == (100, 100, 256)
    let policyText mode = T.replace "invitation_hosts = \"auto\"" ("invitation_hosts = \"" <> mode <> "\"")
        -- Synthetic key bytes 0..31, Tor v3 version 03 and checksum b510.
        onionHost = "aaaqeayeaudaocajbifqydiob4ibceqtcqkrmfyydenbwha5dyp3kead.onion"
        enableTor = T.replace "[proxy]\nenabled = false" "[proxy]\nenabled = true"
        onionOnly = T.replace "smp.example.org" onionHost valid
        dualHosts = "smp.example.org," <> onionHost
        dual = T.replace "smp.example.org" dualHosts valid
        splitSmp = T.replace "smp.example.org" ("smp.example.org\", \"smp://" <> T.replicate 43 "A" <> "=@" <> onionHost) valid
        differentPin = "B" <> T.replicate 42 "A" <> "="
        differentRelays = T.replace ("smp://" <> T.replicate 43 "A" <> "=@" <> onionHost) ("smp://" <> differentPin <> "@" <> onionHost) splitSmp
    let withGroup groupId = T.replace "[group]" ("[group]\nid = " <> groupId)
        direct = T.replace "[group]\nenabled = true" "[group]\nenabled = false"
        moreXftp = T.replace "xftp.example.org" ("xftp.example.org\", \"xftp://" <> differentPin <> "@second.invalid") valid
    check "default group management discovers eligible groups" $ cfgGroupEnabled cfg && cfgGroupId cfg == Nothing
    check "source archives enabled by default" $ cfgSourceEnabled cfg
    check "source downloads can be disabled" . not . cfgSourceEnabled =<< parse (T.replace "source_enabled = true" "source_enabled = false" valid)
    check "default welcome explains commands" $ "!help" `T.isInfixOf` cfgWelcomeMessage cfg
    check "remote access and group delegation default off" $ not (cfgRemoteEnabled cfg || groupCommandEnabled cfg 42 "admin_requests")
    check "default group policy permits ordinary operations only" $
        all (groupCommandEnabled cfg 42) ["source", "link", "address", "help", "personality"] && all (not . groupCommandEnabled cfg 42) ["info", "unknown"]
    check "initial language and member limit" $ cfgBotLanguage cfg == English && cfgMemberLimit cfg == 2
    forM_ [("en-US", English), ("es-ES", Spanish), ("ru", Russian), ("ru-RU", Russian), ("zh", SimplifiedChinese), ("zh-Hans", SimplifiedChinese), ("zh-CN", SimplifiedChinese)] $ \(tag, expected) -> do
        localized <- parse $ T.replace "language = \"en\"" ("language = \"" <> tag <> "\"") valid
        check "bot language tag" $ cfgBotLanguage localized == expected
    let remoteConfig = T.replace "remote_enabled = false" "remote_enabled = true"
        override gid body = "\n[group.commands.overrides." <> gid <> "]\n" <> body <> "\n"
        restrictedGroup = valid <> override "42" "link = false\nadmin_requests = true"
    check "group overrides require opt-in for administration" $ invalid restrictedGroup
    custom <- parse $ remoteConfig $ T.replace "language = \"en\"" "language = \"es\"" restrictedGroup
    check "language and remote opt-in parsed" $ cfgBotLanguage custom == Spanish && cfgRemoteEnabled custom
    check "overrides inherit defaults without crossing groups" $
        groupCommandEnabled custom 42 "source"
            && not (groupCommandEnabled custom 42 "admin_requests")
            && not (groupCommandEnabled custom 42 "link")
            && not (groupCommandEnabled custom 43 "admin_requests")
            && groupCommandEnabled custom 43 "link"
    legacyPolicy <- parse $ valid <> override "42" "info = false\nhelp = true"
    check "legacy download switch is independent of help" $
        groupCommandEnabled legacyPolicy 42 "help" && not (groupCommandEnabled legacyPolicy 42 "source") && groupCommandEnabled legacyPolicy 43 "source"
    check "reject conflicting source controls" $ invalid $ valid <> override "42" "info = false\nsource = true"
    forM_ ["0", "-1", "042", "9223372036854775808", "name"] $ \bad ->
        check "reject ambiguous group policy target" $ invalid $ valid <> override bad "link = false"
    forM_ ["unexpected = false", "help = 0", "link = true\nlink = false"] $ \bad ->
        check "reject malformed group override" $ invalid $ valid <> override "42" bad
    reviewed <- parse $ T.replace "auto_accept = true\n# Optional" "auto_accept = false\n# Optional" valid
    check "manual group review does not change contact admission" $ cfgAutoAccept reviewed && not (cfgGroupAutoAccept reviewed)
    let (beforeGroup, groupAndNetwork) = T.breakOn "[group]" valid
        (_, fromNetwork) = T.breakOn "[network]" groupAndNetwork
    implicit <- parse (beforeGroup <> fromNetwork)
    check "omitting group table enables group management" $ cfgGroupEnabled implicit && cfgGroupId implicit == Nothing
    let (beforeBot, _) = T.breakOn "[bot]" beforeGroup
    legacyBot <- parse $ T.replace "public_per_member_per_minute = 2" "" (beforeBot <> fromNetwork)
    check "legacy configuration defaults to local administration and public links" $
        not (cfgRemoteEnabled legacyBot)
            && cfgBotLanguage legacyBot == English
            && cfgSourceEnabled legacyBot
            && groupCommandEnabled legacyBot 42 "link"
            && cfgMemberLimit legacyBot == 2
    groupCfg <- parse $ withGroup "42" dual
    check "one dual-address relay is a single group server" $ cfgGroupEnabled groupCfg && cfgGroupId groupCfg == Just 42
    check "group selection constrains commands" $ groupCommandEnabled groupCfg 42 "source" && not (groupCommandEnabled groupCfg 43 "source")
    forM_ ["0", "-1", "9223372036854775808", "1.5", "\"42\""] $ \value ->
        check "invalid group ID rejected" $ invalid $ withGroup value valid
    check "invalid group switch" $ invalid $ T.replace "[group]\nenabled = true" "[group]\nenabled = 'yes'" valid
    check "unknown group key rejected" $ invalid $ T.replace "[group]" "[group]\nname = 'group'" valid
    directCfg <- parse $ direct valid
    check "direct mode explicitly opts out of group management" $ not $ cfgGroupEnabled directCfg
    check "no group commands in direct mode" $ not $ groupCommandEnabled directCfg 42 "link"
    check "a group ID is incompatible with disabled management" $ invalid $ withGroup "42" $ direct valid
    manualContacts <- parse $ T.replace "permanent_address = true\nauto_accept = true" "permanent_address = true\nauto_accept = false" valid
    check "manual contact admission can coexist with automatic group joins" $ not (cfgAutoAccept manualContacts) && cfgGroupAutoAccept manualContacts
    check "default group management requires strict servers" $ invalid $ T.replace "strict_servers = true" "strict_servers = false" valid
    check "group links require a single SMP relay" $ invalid $ enableTor differentRelays
    check "distinct XFTP addresses accepted in direct mode" $ not $ invalid $ direct moreXftp
    check "group links require a single XFTP relay" $ invalid moreXftp
    check "default alias policy accepted when omitted" $ not $ invalid $ T.replace "invitation_hosts = \"auto\"" "" valid
    check "unknown invitation policy rejected" $ invalid $ policyText "unknown" valid
    check "clearnet-only SMP satisfies clearnet policy" $ not $ invalid $ policyText "clearnet" valid
    check "clearnet-only SMP cannot guarantee onion access" $ invalid $ policyText "onion" valid
    check "onion-only SMP requires Tor proxy" $ invalid $ policyText "onion" onionOnly
    check "onion-only SMP usable through Tor with independent clearnet XFTP" $ not $ invalid $ enableTor $ policyText "onion" onionOnly
    check "v3 address with modified checksum rejected"
        $ invalid
        $ enableTor
        $ T.replace onionHost "aaaqeayeaudaocajbifqydiob4ibceqtcqkrmfyydenbwha5dyp3kaad.onion" onionOnly
    check "valid checksum for an unsupported onion version rejected"
        $ invalid
        $ enableTor
        $ T.replace onionHost "aaaqeayeaudaocajbifqydiob4ibceqtcqkrmfyydenbwha5dyprozyc.onion" onionOnly
    check "onion-only SMP cannot guarantee clearnet access" $ invalid $ enableTor $ policyText "clearnet" onionOnly
    let onionFiles = T.replace "xftp.example.org" onionHost valid
    check "XFTP-only onion host needs its own usable proxy path" $ invalid $ policyText "clearnet" onionFiles
    check "XFTP alias types need not match the SMP policy" $ not $ invalid $ enableTor $ policyText "clearnet" onionFiles
    check "dual SMP does not require the bot itself to use Tor" $ not $ invalid $ policyText "dual" dual
    check "direct contact links require one configured SMP relay even with Tor" $ invalid $ direct $ enableTor differentRelays
    check "separate single-network relays cannot guarantee dual invitations" $ invalid $ direct $ enableTor $ policyText "dual" differentRelays
    dualConfig <- parse $ policyText "dual" dual
    splitConfig <- parse $ policyText "dual" splitSmp
    check "separate SMP aliases produce the same native server as a multi-host URI" $ cfgSmp splitConfig == cfgSmp dualConfig
    let splitFiles = T.replace "xftp.example.org" ("xftp.example.org\", \"xftp://" <> T.replicate 43 "A" <> "=@" <> onionHost <> ":443") valid
    check "third SMP alias rejected across separate entries" $ invalid $ T.replace "smp.example.org" "smp.example.org,other.invalid" splitSmp
    splitFileConfig <- parse splitFiles
    combinedFileConfig <- parse $ T.replace "xftp.example.org" ("xftp.example.org," <> onionHost) valid
    check "separate XFTP aliases preserve host order and normalize the default port" $ cfgXftp splitFileConfig == cfgXftp combinedFileConfig
    let ProtoServerWithAuth dualServer _ = NE.head $ cfgSmp dualConfig
    check "dual policy preserves the complete official alias list" $
        NE.toList (host dualServer) == [THDomainName "smp.example.org", THOnionHost (SB.toShort $ TEncoding.encodeUtf8 onionHost)]
    dualTor <- parse $ enableTor $ policyText "dual" dual
    let select conf hosts =
            either (const Nothing) Just $
                N.chooseTransportHost (C.netCfg $ C.presetServers $ networkConfig conf defaultChatConfig) hosts
        onion = THOnionHost (SB.toShort $ TEncoding.encodeUtf8 onionHost)
        public = THDomainName "smp.example.org"
    forM_ [host dualServer, NE.reverse (host dualServer)] $ \aliases -> do
        check "direct transport selects clearnet regardless of alias order" $ select dualConfig aliases == Just public
        check "proxied transport selects onion regardless of alias order" $ select dualTor aliases == Just onion
    check "direct transport cannot resolve an onion-only peer" $ select dualConfig (NE.singleton onion) == Nothing
    check "proxy supports a clearnet-only peer" $ select dualTor (NE.singleton public) == Just public
    let otherSpelling = onionHost <> ",SMP.EXAMPLE.ORG:5223"
        duplicateSmp = T.replace dualHosts (dualHosts <> "\", \"smp://" <> T.replicate 43 "A" <> "=@" <> otherSpelling) dual
        duplicateXftp = T.replace "xftp.example.org" ("xftp.example.org\", \"xftp://" <> T.replicate 43 "A" <> "=@XFTP.EXAMPLE.ORG:443") valid
    check "reordered relay aliases and explicit default port cannot duplicate an SMP entry" $ invalid $ direct duplicateSmp
    check "implicit and explicit default XFTP port identify one server" $ invalid $ direct duplicateXftp
    check "DNS aliases differing only in case are duplicates"
        $ invalid
        $ T.replace "smp.example.org" "smp.example.org,SMP.EXAMPLE.ORG" valid
    ipv6Config <- parse $ T.replace "smp.example.org" "smp.example.org,[::1]:443" valid
    let withPort = NE.head $ cfgSmp ipv6Config
        publicServer = protoServer withPort
        authenticatedServer = withPort{serverBasicAuth = Just "fixture"}
        singleAlias = publicServer{host = NE.singleton (THIPv6 (0, 0, 0, 1))}
    check "IPv6 alias and explicit port survive native server URI encoding" $
        strDecode (encodeBytes authenticatedServer) == Right authenticatedServer
            && strDecode (encodeBytes publicServer) == Right publicServer
            && strDecode (encodeLegacyServer singleAlias) == Right singleAlias
    let foreignRelay = dualServer{port = "5555"}
    check "link listener requires a known receive queue" $
        classifyQueues dualConfig [dualServer] == QueuesAllowed && classifyQueues dualConfig [] == QueuesUnknown
    check "foreign replacement listener is rejected" $
        classifyQueues dualConfig [dualServer, foreignRelay] == QueuesUnauthorized
    check "issued dual queue matches its configured relay" $ invitationServerAllowed dualConfig dualServer
    check "an issued dual invitation cannot lose its onion alias"
        $ not
        $ invitationServerAllowed dualConfig (dualServer{host = NE.singleton $ THDomainName "smp.example.org"})
    check "issued invitation rejects a substituted key or extra host" $
        not (invitationServerAllowed dualConfig (dualServer{keyHash = KeyHash "different"}))
            && not (invitationServerAllowed dualConfig (dualServer{host = host dualServer <> NE.singleton (THDomainName "unknown.invalid")}))
    check "issued invitation recognizes the default port but rejects a different port" $
        invitationServerAllowed dualConfig (dualServer{port = "5223"})
            && not (invitationServerAllowed dualConfig (dualServer{port = "443"}))
    let summary = "A self-hosted gateway for SimpleX Chat group invitations, with one configured SMP relay and one XFTP server."
        sourceBio = "Source code: https://github.com/daviduhden/ianus"
        bioLine = "biography = \"" <> sourceBio <> "\""
        legacy = T.replace (bioLine <> "\n") "" valid
        body = "Línea uno\n二"
        withBio = T.replace bioLine ("biography = \"\"\"" <> body <> "\"\"\"") valid
    check "default public profile includes the source repository" $ cfgDescription cfg == summary && cfgBiography cfg == sourceBio
    check "network configuration preserves the bounded agent message queue" $ messageQueueBounded directCfg
    cleared <- parse (T.replace bioLine "biography = \"\"" valid)
    check "explicit empty biography clears the source link" $ T.null (cfgBiography cleared)
    old <- parse legacy
    check "legacy description stays in native long field" $ T.null (cfgDescription old) && cfgBiography old == summary
    multiline <- parse withBio
    check "UTF-8 multiline biography" $ cfgBiography multiline == body
    forM_ ["IANUS\x2028Gateway", "IANUS\x2029Gateway"] $ \name ->
        check "single-line full name rejects Unicode separators"
            $ invalid
            $ T.replace "IANUS SimpleX Gateway" name valid
    check "short description bound" $ invalid $ T.replace summary (T.replicate 161 "界") valid
    check "long description bound" $ invalid $ T.replace body (T.replicate 2049 "界") withBio
    check "shorter retention policy" . (== 60) . cfgRetentionSeconds =<< parse (T.replace "retention_seconds = 3600" "retention_seconds = 60" valid)
    check "legacy retention policy" . (== 3600) . cfgRetentionSeconds =<< parse (T.replace "retention_seconds = 3600" "" valid)
    let perChat = "public_per_conversation_per_minute = 3"
    check "old config defaults to three public attempts per conversation" . (== 3) . cfgPublicPerConversation =<< parse (T.replace perChat "" valid)
    check "per-conversation rate can be configured" . (== 7) . cfgPublicPerConversation =<< parse (T.replace perChat "public_per_conversation_per_minute = 7" valid)
    check "invalid per-conversation budgets rejected" $ all (invalid . (\v -> T.replace perChat ("public_per_conversation_per_minute = " <> v) valid)) ["0", "-1", "10001", "true"]
    let secureLinks = T.replace "encrypt_links = false" "encrypt_links = true" valid
    check "legacy link storage" . not . cfgEncryptLinks =<< parse (T.replace "encrypt_links = false" "" valid)
    if postgres
        then do
            check "PostgreSQL refuses SQLCipher link encryption" $ invalid secureLinks
            check "PostgreSQL requires explicit backend" $ invalid $ T.replace "backend = \"postgresql\"" "" valid
            check "PostgreSQL refuses an identity key" $ invalid $ T.replace "encrypted = false" "encrypted = true" valid
        else do
            check "link encryption opt-in" . cfgEncryptLinks =<< parse secureLinks
            check "SQLite refuses PostgreSQL configuration" $ invalid $ T.replace "[storage]" "[storage]\nbackend = \"postgresql\"" valid
            check "link encryption requires encrypted identity" $ invalid $ T.replace "encrypted = true" "encrypted = false" secureLinks
    check "invalid link encryption setting" $ invalid $ T.replace "encrypt_links = false" "encrypt_links = 1" valid
    let registrySetting = "link_registry_max_bytes = 1000000000"
        registrySettingWith value = T.replace registrySetting ("link_registry_max_bytes = " <> value) valid
    check "shipped registry size and path" $
        cfgLinkRegistryMaxBytes cfg == 1000000000 && linkRegistryPath cfg == "/var/lib/ianus/links.sqlite3"
    check "legacy registry limit defaults to decimal 1 GB" . (== 1000000000) . cfgLinkRegistryMaxBytes =<< parse (T.replace registrySetting "" valid)
    check "custom registry limit" . (== 65536) . cfgLinkRegistryMaxBytes =<< parse (registrySettingWith "65536")
    check "large registry limit" . (== 4398046507008) . cfgLinkRegistryMaxBytes =<< parse (registrySettingWith "4398046507008")
    check "strict startup opt-in" . cfgRequireExistingIdentity =<< parse (T.replace "require_existing_identity = false" "require_existing_identity = true" valid)
    check "legacy startup" . not . cfgRequireExistingIdentity =<< parse (T.replace "require_existing_identity = false" "" valid)
    check "invalid startup option" $ invalid $ T.replace "require_existing_identity = false" "require_existing_identity = 1" valid
    check "registry follows configured state directory" . (== "/var/db/ianus/links.sqlite3") . linkRegistryPath =<< parse (T.replace "/var/lib/ianus" "/var/db/ianus" valid)
    forM_ ["-1", "65535", "4398046507009", "'1000000000'", "100000.5"] $ \value ->
        check "invalid registry limit" $ invalid $ registrySettingWith value
    check "size bound counts UTF-8 bytes" $ invalid $ valid <> "\n#" <> T.replicate 44000 "界"
    bracket (mkdtemp "/tmp/ianus-config-") removeDirectoryRecursive $ \dir -> do
        let path = dir </> "config.toml"
        T.writeFile path valid
        setFileMode path 0o644
        loaded <- loadConfig path
        check "owner-controlled readable configuration" $ either (const False) (const True) loaded
        forM_ [0o664, 0o646] $ \mode -> do
            setFileMode path mode
            insecure <- loadConfig path
            check "reject writable network policy" $ either (const True) (const False) insecure
        setFileMode path 0o644
        let current = dir </> "current"
            shared = dir </> "shared"
        createSymbolicLink "config.toml" current
        loadConfig current >>= check "trusted configuration symlink" . either (const False) (const True)
        createDirectory shared
        setFileMode shared 0o777
        createSymbolicLink "../config.toml" (shared </> "alias")
        createSymbolicLink "shared/alias" (dir </> "indirect")
        loadConfig (dir </> "indirect") >>= check "reject writable intermediate configuration directory" . either (const True) (const False)
        let uri = "smp://" <> T.replicate 43 "A" <> "=@smp.example.org"
            reference = T.replace uri "credential:server-local" valid
            credentialsDir = dir </> "credentials"
            cred = credentialsDir </> "server-local"
        createDirectory credentialsDir
        T.writeFile cred (T.replace "@" ":fixture@" uri)
        setFileMode cred 0o600
        T.writeFile path reference
        previous <- lookupEnv "CREDENTIALS_DIRECTORY"
        let restore = maybe (unsetEnv "CREDENTIALS_DIRECTORY") (setEnv "CREDENTIALS_DIRECTORY") previous
        bracket_ (setEnv "CREDENTIALS_DIRECTORY" credentialsDir) restore $ do
            when postgres $ do
                let dsnFile = credentialsDir </> "postgres-dsn"
                    sample = "host=/tmp/ianus-pg-fixture dbname=ianus_test"
                B.writeFile dsnFile (sample <> "\n")
                setFileMode dsnFile 0o600
                check "private PostgreSQL credential" . (== sample) =<< credential False
                forM_ [" ", "host=a\nhost=b", "host=a\NUL", B.replicate 4097 97] $ \bad -> do
                    B.writeFile dsnFile bad
                    result <- try (credential False) :: IO (Either AdminError B.ByteString)
                    check "reject invalid PostgreSQL credential" $ either (const True) (const False) result
            loadConfig path >>= check "relay password requires encrypted identity" . (== not postgres) . either (const False) (const True)
            T.writeFile path (T.replace "credential:server-local" ("credential:server-local\", \"" <> T.replace "smp.example.org" "alias.invalid" uri) reference)
            loadConfig path >>= check "aliases cannot drop the server creation password" . either (const True) (const False)
            T.writeFile path (T.replace "encrypted = true" "encrypted = false" reference)
            loadConfig path >>= check "authenticated relay credentials require encrypted stores" . either (const True) (const False)
            -- Even a parseable value under this reserved name must be ignored.
            T.writeFile (credentialsDir </> "db-key") uri
            setFileMode (credentialsDir </> "db-key") 0o600
            T.writeFile path (T.replace "credential:server-local" "credential:db-key" reference)
            loadConfig path >>= check "database credential cannot be a relay reference" . either (const True) (const False)
            T.writeFile path reference
            T.writeFile cred uri
            loadConfig path >>= check "read credential from protected directory" . either (const False) (const True)
            createSymbolicLink credentialsDir (shared </> "source")
            setEnv "CREDENTIALS_DIRECTORY" (shared </> "source")
            loadConfig path >>= check "reject replaceable ancestor of private credential" . either (const True) (const False)
    check "test fixture uses explicit servers" (length (cfgSmp cfg) == 1 && length (cfgXftp cfg) == 1)
    check "DNS configuration rejected by loopback tests" (not $ integrationSafe cfg)
    let local = T.replace "smp.example.org" "127.0.0.1" $ T.replace "xftp.example.org" "[::1]" valid
    parse local >>= check "loopback-only configuration allowed for live tests" . integrationSafe
    parse (enableTor local) >>= check "proxied live fixture rejected" . not . integrationSafe
    parse (direct $ T.replace "strict_servers = true" "strict_servers = false" local) >>= check "non-strict live fixture rejected" . not . integrationSafe
    forM_ invalidEdits $ \(before, after) -> do
        check "invalid test edits target the template" $ before `T.isInfixOf` valid
        check "configuration rejects unsafe or unsupported values" $ invalid $ T.replace before after valid
    check "unknown table" $ invalid $ valid <> "\n[telemetry]\nenabled = false\n"
    check "unknown key" $ invalid $ valid <> "\nunknown_field = false\n"
    check "duplicate key" $ invalid $ valid <> "\nlevel = \"info\"\n"

    proxyCfg <- parse $ enableTor valid
    -- Detect inherited service addresses even when upstream defaults to Nothing.
    let withStore = defaultChatConfig{C.storeServiceAddress = Just (error "unexpected store endpoint evaluation")}
    defaults <- maybe (fail "Cannot parse controller defaults.") pure $ defaultControllerOptions "fixture/identity"
    forM_ [cfg, proxyCfg, dualConfig] $ \conf -> do
        let chat = networkConfig conf withStore
            core = O.coreOptions $ networkOptions conf defaults
            preset = C.netCfg $ C.presetServers chat
            -- newChatController reapplies the options to the preset and
            -- uses both server lists to override restored user settings.
            effective = updateNetworkConfig preset (O.simpleNetCfg core)
        check "store and badge service disabled" $ isNothing (C.storeServiceAddress chat)
        check "controller cannot start as a relay or preview service" $
            not (O.chatRelay core) && isNothing (O.chatRelayServer core) && isNothing (O.webPreviewConfig core)
        check "restored identities receive both relay overrides" $
            O.smpServers core == NE.toList (cfgSmp conf) && O.xftpServers core == NE.toList (cfgXftp conf)
        check "controller options preserve the full network policy" $
            effective == preset && N.socksProxy effective == cfgProxy conf
        check "no automatic SMP port changes or relay forwarding" $
            N.smpWebPortServers effective == N.SWPOff
                && N.smpProxyMode effective == N.SPMNever
                && N.smpProxyFallback effective == N.SPFProhibit
    let proxied = C.netCfg $ C.presetServers $ networkConfig proxyCfg defaultChatConfig
    check "all protocol hosts require the configured SOCKS proxy" $
        isJust (N.socksProxy proxied) && N.socksMode proxied == N.SMAlways
    closedProxy valid
    let policy = C.netCfg $ C.presetServers $ networkConfig cfg defaultChatConfig
        ProtoServerWithAuth srv _ = NE.head $ cfgSmp cfg
        upperDns = srv{host = NE.singleton $ THDomainName "SMP.EXAMPLE.ORG"}
        peer = srv{host = NE.singleton $ THDomainName "peer.invalid", keyHash = KeyHash "peer"}
    check "DNS letter case is equivalent for admission" $ configuredSmpServer cfg upperDns
    check "peer host selection is independent of permission to issue a link" $
        case N.chooseTransportHost policy (host peer) of
            Right (THDomainName "peer.invalid") -> not (invitationServerAllowed cfg peer)
            _ -> False
  where
    invalid = either (const True) (const False) . parseConfig
    check label ok = unless ok $ fail label
    invalidEdits =
        [ ("smp.example.org", "smp8.simplex.im")
        , ("smp.example.org", "smp.example.org:65536")
        , ("smp.example.org", "127.0.0.256")
        , ("smp.example.org", "bad_domain")
        , ("smp.example.org", "single.onion")
        , ("@smp.example.org", ":secret@smp.example.org")
        , ("smp://", "xftp://")
        , ("remote_dns = true", "remote_dns = false")
        , ("fail_closed = true", "fail_closed = false")
        , ("127.0.0.1", "proxy.invalid")
        , ("port = 9050", "port = -1")
        , ("retry_max = 180", "retry_max = 1")
        , ("ipv4 = true", "ipv4 = false")
        , ("max_pending_requests = 100", "max_pending_requests = 0")
        , ("source_enabled = true", "source_enabled = 1")
        , ("language = \"en\"", "language = \"fr\"")
        , ("language = \"en\"", "language = \"zh-Hant\"")
        , ("remote_enabled = false", "remote_enabled = 1")
        , ("source = true", "source = 0")
        , ("public_per_member_per_minute = 2", "public_per_member_per_minute = 0")
        , ("public_per_member_per_minute = 2", "public_per_member_per_minute = 10001")
        , ("max_concurrent_operations = 1", "max_concurrent_operations = 2")
        , ("log_messages = false", "log_messages = true")
        , (if postgres then "encrypted = false" else "encrypted = true", "encrypted = 1")
        , ("retention_seconds = 3600", "retention_seconds = 0")
        , ("retention_seconds = 3600", "retention_seconds = 3601")
        , ("chat_relays = []", "chat_relays = [\"https://relay.invalid\"]")
        ]

messageQueueBounded :: Config -> Bool
#if defined(upstreamMsgQLimit)
messageQueueBounded cfg =
    A.msgQLimit (C.agentConfig (networkConfig cfg defaultChatConfig)) == Just 1024
#else
messageQueueBounded _ = True
#endif

-- Exercise the official TLS transport against two allocated IPv4 loopback
-- ports. One is reserved and never listens (proxy failure). The other is a
-- TCP sentinel: a direct fallback would connect to it. No DNS names, external
-- relays, credentials or application messages are involved.
closedProxy :: T.Text -> IO ()
closedProxy valid = withBound $ \_ proxyPort -> withBound $ \sentinel sentinelPort -> do
    Socket.listen sentinel 1
    let text =
            T.replace "[proxy]\nenabled = false" "[proxy]\nenabled = true" $
                T.replace "port = 9050" ("port = " <> T.pack (show proxyPort)) valid
    cfg <- either fail pure $ parseConfig text
    let net = C.netCfg $ C.presetServers $ networkConfig cfg defaultChatConfig
        dest = THIPv4 (127, 0, 0, 1)
        transport = N.transportClientConfig net N.NRMBackground dest False Nothing
        client :: TLS 'TClient -> IO ()
        client _ = fail "Unexpected TLS connection in the proxy failure test."
        connect = runTransportClient transport Nothing dest (show sentinelPort) Nothing client
    result <- timeout 2000000 (try connect :: IO (Either IOException ()))
    case result of
        Just (Left _) -> pure ()
        _ -> fail "The unavailable proxy did not produce a bounded connection failure."
    -- Inspect the listening backlog directly after the transport returns. An
    -- observer thread can be scheduled after a failed direct attempt is reported.
    attempted <- timeout 200000 $ bracket (fst <$> Socket.accept sentinel) Socket.close (const $ pure ())
    case attempted of
        Nothing -> pure ()
        Just () -> fail "A direct connection followed SOCKS failure."
  where
    withBound action = bracket (Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol) Socket.close $ \sock -> do
        Socket.bind sock $ Socket.SockAddrInet 0 $ Socket.tupleToHostAddress (127, 0, 0, 1)
        address <- Socket.getSocketName sock
        case address of
            Socket.SockAddrInet boundPort _ -> action sock boundPort
            _ -> fail "Expected an IPv4 loopback socket."
