-- | Admission and queue reservation share a lock. Only admitted work consumes a permit.
module Marola.Server.ChatLimit (Gate, new, run, runWithin, occupancy, Denial (..)) where

import Control.Concurrent.MVar
import Control.Exception (bracket)
import Data.List (delete)
import Data.Text (Text)
import Data.Time (UTCTime)
import Marola.Server.RateLimit qualified as Rate
import System.Timeout (timeout)

data Denial = Limited Int | Full | TimedOut deriving (Eq, Show)

data Gate = Gate (MVar [(String, Text)]) (MVar ()) [(Rate.Window String, String -> String)]

occupancy :: Gate -> IO Int
occupancy (Gate active _ _) = length <$> readMVar active

new :: IO Gate
new = do
  visitor <- Rate.newWindow 6 600
  daily <- Rate.newWindow 30 86400
  minute <- Rate.newWindow 10 60
  total <- Rate.newWindow 200 86400
  Gate <$> newMVar [] <*> newMVar () <*> pure [(visitor, id), (daily, id), (minute, const ""), (total, const "")]

-- The caller's deadline covers admission, waiting and upstream I/O together.
-- Cancellation unwinds both brackets, including a reservation still in the queue.
runWithin :: Int -> Gate -> UTCTime -> String -> Text -> IO a -> IO (Either Denial a)
runWithin micros gate now addr sid action =
  maybe (Left TimedOut) id <$> timeout micros (run gate now addr sid action)

run :: Gate -> UTCTime -> String -> Text -> IO a -> IO (Either Denial a)
run (Gate active worker windows) now addr sid action =
  bracket reserve release $ \case
    Left denial -> pure (Left denial)
    Right () -> withMVar worker (\_ -> Right <$> action)
  where
    reserve = modifyMVar active $ \xs ->
      if
        | any (\(a, s) -> a == addr || s == sid) xs -> pure (xs, Left (Limited 1))
        | length xs >= 4 -> pure (xs, Left Full)
        | otherwise -> do
            let apply f = mapM (\(w, key) -> f w (key addr) 1 now) windows
            checks <- apply Rate.check
            case [retry | Left retry <- checks] of
              [] -> apply Rate.take >> pure ((addr, sid) : xs, Right ())
              retries -> pure (xs, Left (Limited (maximum retries)))
    release (Right ()) = modifyMVar_ active (pure . delete (addr, sid))
    release (Left _) = pure ()
