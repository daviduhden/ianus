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
module Ianus.RateLimit (Limiter, newLimiter, admit, advance) where

import Control.Concurrent.MVar
import Data.Sequence (Seq, (|>))
import qualified Data.Sequence as Seq
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)

data Limiter = Limiter Int (MVar (Seq Word64))

newLimiter :: Int -> IO Limiter
newLimiter limit = Limiter limit <$> newMVar Seq.empty

-- The queue holds the times of permitted attempts in the last minute.
advance :: Int -> Word64 -> Seq Word64 -> (Seq Word64, Bool)
advance limit now entries
    | Seq.length active >= limit = (active, False)
    | otherwise = (active |> now, True)
  where
    active = Seq.dropWhileL (\stamp -> now - stamp >= 60000000000) entries

admit :: Limiter -> IO Bool
admit (Limiter limit entries) = modifyMVar entries $ \previous -> do
    now <- getMonotonicTimeNSec
    pure $! advance limit now previous
