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
module Ianus.Logging (Event (..), withPrivateOutput, diagnosticFor) where

import Control.Concurrent.Async (AsyncCancelled)
import Control.Exception (AsyncException, SomeException, bracket, bracketOnError, bracket_, fromException)
import Control.Monad (unless, void)
import Ianus.Brand (productNameString)
import Ianus.Security (AdminError (..))
import System.Exit (ExitCode)
import System.IO (hFlush, stderr, stdout)
import System.Posix.IO

data Event = Ready | Stopped

-- Only rethrow concrete process-control exceptions whose rendering is safe.
-- In particular, async's ExceptionInLinkedThread is a SomeAsyncException;
-- its Show instance includes the worker's original exception and payload.
-- AdminError messages pass through verbatim. Keep their construction
-- independent of exception text, credentials and received chat content.
diagnosticFor :: SomeException -> Maybe String
diagnosticFor err
    | Just (AdminError msg) <- fromException err = Just msg
    | Just _ <- (fromException err :: Maybe AsyncException) = Nothing
    | Just _ <- (fromException err :: Maybe AsyncCancelled) = Nothing
    | Just _ <- (fromException err :: Maybe ExitCode) = Nothing
    | otherwise = Just "Operation failed. Check service state, paths, permissions and credentials."

-- Direct writes by upstream Haskell or native code must not reach journald.
-- Keep a separate descriptor for the finite set of IANUS lifecycle events.
-- This wrapper is process-wide and is entered once, before starting threads.
withPrivateOutput :: ((Event -> IO ()) -> IO a) -> IO a
withPrivateOutput action =
    bracket (copy stdOutput) closeFd $ \origOut ->
        bracket (copy stdError) closeFd $ \origErr ->
            bracket (openFd "/dev/null" WriteOnly defaultFileFlags{cloexec = True}) closeFd $ \sink -> do
                let flush = hFlush stdout >> hFlush stderr
                    emit event = writeEvent origErr $ case event of
                        Ready -> productNameString ++ " ready.\n"
                        Stopped -> productNameString ++ " stopped.\n"
                    redirect fd original = bracket_ (void $ dupTo sink fd) (void $ dupTo original fd)
                -- Flush before swapping descriptors and again while output is still
                -- redirected. Restoring first could publish buffered controller output.
                flush
                redirect stdOutput origOut
                    $ redirect stdError origErr
                    $ bracket_ (pure ()) flush (action emit)
  where
    copy fd = bracketOnError (dup fd) closeFd $ \new -> do
        setFdOption new CloseOnExec True
        pure new
    -- All records above are ASCII. Avoid acquiring a second GHC Handle lock
    -- on stderr when a foreground operator redirects the service to a file.
    writeEvent fd str = unless (null str) $ do
        written <- fdWrite fd str
        if written == 0
            then ioError $ userError "Cannot write lifecycle event."
            else writeEvent fd $ drop (fromIntegral written) str
