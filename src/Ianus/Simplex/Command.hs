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
module Ianus.Simplex.Command (sendChatCmd, sendGuardedDirect, sendGuardedGroupCmd) where

import Control.Monad.Reader (runReaderT)
import Simplex.Chat.Controller (ChatCommand, ChatController, ChatError, ChatResponse)
import Simplex.Chat.Library.Commands (execChatCommand', execGuardedDirectMessage, execGuardedGroupCommand)
import Simplex.Chat.Types (ContactId, GroupId)

-- This is the typed upstream entry point. The equivalent Simplex.Chat.Core
-- helper belongs to the interactive CLI build of the dependency.
sendChatCmd :: ChatController -> ChatCommand -> IO (Either ChatError ChatResponse)
sendChatCmd cc command = runReaderT (execChatCommand' command 0) cc

-- The callback runs under the subscriber's group lock. It must only read
-- current state and must never acquire that same lock recursively.
sendGuardedGroupCmd :: ChatController -> GroupId -> IO () -> ChatCommand -> IO (Either ChatError ChatResponse)
sendGuardedGroupCmd cc gid check command = runReaderT (execGuardedGroupCommand gid check command) cc

sendGuardedDirect :: ChatController -> ContactId -> IO () -> ChatCommand -> IO (Either ChatError ChatResponse)
sendGuardedDirect cc cid check command = runReaderT (execGuardedDirectMessage cid check command) cc
