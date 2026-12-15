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
module Main (main) where

import Control.Exception (bracket)
import Control.Monad (unless, void)
import GatewaySpec (runGatewayTests)
import Ianus.Config (cfgGroupId, cfgSmp, cfgXftp, loadConfig)
import Ianus.Logging (withPrivateOutput)
import Ianus.Network (integrationSafe)
import System.Directory (removeDirectoryRecursive)
import System.Environment (lookupEnv)
import System.Posix.Files (setFileCreationMask)
import System.Posix.Temp (mkdtemp)

-- Deliberately separate from the unit suite. Never discover external servers
-- or reuse the configured storage directory for a test.
main :: IO ()
main = do
    -- This fixture constructs controllers directly, bypassing daemon startup.
    void $ setFileCreationMask 0o077
    path <- lookupEnv "IANUS_TEST_CONFIG" >>= maybe (fail "Set IANUS_TEST_CONFIG to a private relay fixture.") pure
    config <- loadConfig path >>= either fail pure
    unless (integrationSafe config) $ fail "Integration tests require strict, direct, numeric loopback relays."
    unless (cfgGroupId config == Nothing && length (cfgSmp config) == 1 && length (cfgXftp config) == 1) $
        fail "Use one SMP and one XFTP server and leave group.id unset; the test provisions its own group."
    -- The bracket removes local state only. PostgreSQL fixtures leave their
    -- schemas in the disposable cluster, which the lab must discard separately.
    withPrivateOutput $ \_ -> bracket (mkdtemp "/tmp/ianus-integration-XXXXXX") removeDirectoryRecursive (runGatewayTests config)
