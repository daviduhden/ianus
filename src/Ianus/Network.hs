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
{-# LANGUAGE DuplicateRecordFields #-}

module Ianus.Network (defaultControllerOptions, networkConfig, networkOptions, integrationSafe) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.List.NonEmpty qualified as NE
import Data.Maybe (isNothing)
import Ianus.Config
import Options.Applicative (defaultPrefs, execParserPure, getParseResult, info)
import Simplex.Chat.Controller qualified as C
import Simplex.Chat.Library.Commands (updateNetworkConfig)
import Simplex.Chat.Operators qualified as Ops
import Simplex.Chat.Options qualified as O
import Simplex.Messaging.Agent.Env.SQLite qualified as A
import Simplex.Messaging.Agent.RetryInterval qualified as Retry
import Simplex.Messaging.Client qualified as N
import Simplex.Messaging.Protocol (ProtoServerWithAuth (..), ProtocolServer (..))
import Simplex.Messaging.Transport.Client (TransportHost (..))
import System.FilePath (takeDirectory, takeFileName)

-- Use the same backend-specific defaults in startup and the network policy
-- checks. Neither path passes process arguments or credentials to the parser.
defaultControllerOptions :: FilePath -> Maybe O.ChatOpts
defaultControllerOptions prefix =
    getParseResult $ execParserPure defaultPrefs (info parser mempty) []
  where
    parser = O.chatOptsP (takeDirectory prefix) (takeFileName prefix)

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

-- Presets cover the bot's own server selection. Peers may supply other
-- routes, so restricting destinations also requires an egress policy.
-- Clear the optional store service separately from the relay presets.
networkConfig :: Config -> C.ChatConfig -> C.ChatConfig
networkConfig config chat =
    chat
        { C.presetServers = C.PresetServers (custom :| []) [] network
        , C.presetDomains = []
        , C.storeServiceAddress = Nothing
        , C.webPreviewConfig = Nothing
        , C.agentConfig = configuredAgent agent retry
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
            }
    retry =
        Retry.RetryInterval
            { Retry.initialInterval = fromIntegral (cfgRetryInitial config) * 1000000
            , Retry.increaseAfter = 0
            , Retry.maxInterval = fromIntegral (cfgRetryMax config) * 1000000
            }

-- Newer SimpleXMQ defaults to an effectively unbounded message queue.
-- Keep the previously bounded queue size for the long-running bot.
configuredAgent :: A.AgentConfig -> Retry.RetryInterval -> A.AgentConfig
#if defined(upstreamMsgQLimit)
configuredAgent agent retry =
    agent{A.tcpPort = Nothing, A.reconnectInterval = retry, A.msgQLimit = Just (A.tbqSize agent)}
#else
configuredAgent agent retry =
    agent{A.tcpPort = Nothing, A.reconnectInterval = retry}
#endif

-- The live fixture requires every configured relay alias to be numeric
-- loopback. This tests the initial configuration only. It cannot constrain
-- destinations a peer supplies later.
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
