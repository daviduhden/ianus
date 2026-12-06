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
{-# LANGUAGE NamedFieldPuns #-}

module Ianus.Network (networkConfig, networkOptions, integrationSafe) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import qualified Data.List.NonEmpty as NE
import Data.Maybe (isNothing)
import Ianus.Config
import qualified Simplex.Chat.Controller as C
import Simplex.Chat.Library.Commands (updateNetworkConfig)
import qualified Simplex.Chat.Operators as Ops
import qualified Simplex.Chat.Options as O
import qualified Simplex.Messaging.Agent.Env.SQLite as A
import qualified Simplex.Messaging.Agent.RetryInterval as Retry
import qualified Simplex.Messaging.Client as N
import Simplex.Messaging.Protocol (ProtoServerWithAuth (..), ProtocolServer (..), ProtocolTypeI)
import Simplex.Messaging.Transport.Client (TransportHost (..))

-- Supplying *both* options makes newChatController replace previous per-user
-- agent server selections as well as the list used for newly-created users.
networkOptions :: Config -> O.ChatOpts -> O.ChatOpts
networkOptions config opts =
    opts
        { O.coreOptions =
            core
                { O.smpServers = NE.toList $ cfgSmp config
                , O.xftpServers = NE.toList $ cfgXftp config
                , O.simpleNetCfg = simpleNetwork config
                , O.logConnections = False
                , O.logServerHosts = False
                , O.logFile = Nothing
                , O.logAgent = Nothing
                , O.webPreviewConfig = Nothing
                , O.chatRelay = False
                , O.chatRelayServer = Nothing
                }
        , O.chatServerPort = Nothing
        , O.allowInstantFiles = False
        , O.autoAcceptFileSize = 0
        , O.chatCmdLog = O.CCLNone
        , O.muteNotifications = True
        }
  where
    core = O.coreOptions opts

-- newChatController reapplies SimpleNetCfg when it builds the agent's network
-- configuration. Use the same values at both layers, including during tests.
simpleNetwork :: Config -> C.SimpleNetCfg
simpleNetwork config =
    C.defaultSimpleNetCfg
        { C.socksProxy = cfgProxy config
        , C.socksMode = N.SMAlways
        , C.hostMode = N.HMOnionViaSocks
        , C.requiredHostMode = isNothing $ cfgProxy config
        , C.smpProxyMode_ = Just N.SPMNever
        , C.smpProxyFallback_ = Just N.SPFProhibit
        , C.smpWebPortServers = N.SWPOff
        , C.tcpTimeout_ = Nothing
        , C.logTLSErrors = False
        }

networkConfig :: Config -> C.ChatConfig -> C.ChatConfig
networkConfig config chat =
    chat
        { C.presetServers = C.PresetServers (custom :| []) [] network
        , C.presetDomains = []
        , C.badgeServiceAddress = Nothing
        , C.webPreviewConfig = Nothing
        , C.agentConfig = agent{A.tcpPort = Nothing, A.reconnectInterval = retry}
        }
  where
    agent = C.agentConfig chat
    custom =
        Ops.PresetOperator
            Nothing
            (map Ops.newUserServer $ NE.toList $ cfgSmp config)
            0
            (map Ops.newUserServer $ NE.toList $ cfgXftp config)
            0
            []
            0
    timeout = cfgConnectTimeout config * 1000000
    network = updateNetworkConfig secured (simpleNetwork config)
    secured =
        N.defaultNetworkConfig
            { N.tcpConnectTimeout = N.NetworkTimeout timeout timeout
            , N.allowedServerEndpoints =
                if cfgStrictServers config
                    then Just $ endpoints "5223" (cfgSmp config) ++ endpoints "443" (cfgXftp config)
                    else Nothing
            }
    retry =
        Retry.RetryInterval
            { Retry.initialInterval = fromIntegral (cfgRetryInitial config) * 1000000
            , Retry.increaseAfter = 0
            , Retry.maxInterval = fromIntegral (cfgRetryMax config) * 1000000
            }

endpoints :: (ProtocolTypeI p) => String -> NonEmpty (ProtoServerWithAuth p) -> [N.ServerEndpoint]
endpoints defaultPort = concatMap keys
  where
    keys (ProtoServerWithAuth srv@ProtocolServer{port} _) =
        N.serverEndpoints srv (if null port then defaultPort else port)

-- Safety gate for the opt-in live tests, applied before opening any database
-- or starting the upstream controller. DNS, onion aliases and proxies fail it.
integrationSafe :: Config -> Bool
integrationSafe cfg =
    cfgStrictServers cfg
        && isNothing (cfgProxy cfg)
        && all loopbackServer (cfgSmp cfg)
        && all loopbackServer (cfgXftp cfg)
  where
    loopbackServer (ProtoServerWithAuth ProtocolServer{host} _) = all loopback host
    loopback (THIPv4 (127, _, _, _)) = True
    loopback (THIPv6 (0, 0, 0, 1)) = True
    loopback _ = False
