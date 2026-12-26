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
import Simplex.Chat.Library.Commands (execChatCommand', execGuardedChatCommand)
import Simplex.Chat.Messages (ChatRef (ChatRef), ChatType (CTDirect, CTGroup))
import Simplex.Chat.Types (ContactId, GroupId)

-- This is the typed upstream entry point. The equivalent Simplex.Chat.Core
-- helper belongs to the interactive CLI build of the dependency.
sendChatCmd :: ChatController -> ChatCommand -> IO (Either ChatError ChatResponse)
sendChatCmd cc command = runReaderT (execChatCommand' command 0) cc

-- The local dependency patch checks the command shape and target, then
-- runs the guard under the upstream group lock. A guard may already be
-- inside the gateway mutex and must not reacquire either lock.
sendGuardedGroupCmd :: ChatController -> GroupId -> IO () -> ChatCommand -> IO (Either ChatError ChatResponse)
sendGuardedGroupCmd cc gid check command = runReaderT (execGuardedChatCommand (ChatRef CTGroup gid Nothing) check command) cc

-- For direct sends the guard runs after acquiring the recipient's
-- contact lock. Revalidate the initiating item here even if the caller
-- already checked it before waiting for that lock.
sendGuardedDirect :: ChatController -> ContactId -> IO () -> ChatCommand -> IO (Either ChatError ChatResponse)
sendGuardedDirect cc cid check command = runReaderT (execGuardedChatCommand (ChatRef CTDirect cid Nothing) check command) cc
