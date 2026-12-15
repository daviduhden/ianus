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
module LoggingSpec (loggingTests) where

import Control.Concurrent.Async (AsyncCancelled (..), ExceptionInLinkedThread (..), withAsync)
import Control.Exception (AsyncException (UserInterrupt), toException)
import Control.Monad (unless)
import Ianus.Logging (diagnosticFor)
import Ianus.Security (AdminError (..))
import System.Exit (ExitCode (ExitFailure))

loggingTests :: IO ()
loggingTests = withAsync (pure ()) $ \worker -> do
    -- A linked worker can wrap private exception text in an asynchronous
    -- exception. The wrapper must take the same redaction path as the cause.
    let upstream = toException (userError "private upstream payload")
        linked = toException (ExceptionInLinkedThread worker upstream)
        generic = Just "Operation failed. Check service state, paths, permissions and credentials."
        check label condition = unless condition $ fail label
    check "redact linked worker failure" (diagnosticFor linked == generic)
    check "redact synchronous upstream failure" (diagnosticFor upstream == generic)
    check "preserve administrative diagnostic" $
        diagnosticFor (toException $ AdminError "Invalid request.") == Just "Invalid request."
    check "preserve interrupt" (diagnosticFor (toException UserInterrupt) == Nothing)
    check "preserve cancellation" (diagnosticFor (toException AsyncCancelled) == Nothing)
    check "preserve exit status" (diagnosticFor (toException $ ExitFailure 1) == Nothing)
