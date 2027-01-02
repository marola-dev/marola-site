-- | The rotating salt stays outside SQLite so database backups contain no salt.
module Marola.Server.ChatStore (identity, active, Turn (..), record, prune) where

import Control.Concurrent.MVar
import Control.Exception (bracketOnError)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.Text (Text)
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime, addUTCTime, defaultTimeLocale, formatTime)
import Database.SQLite.Simple
import Marola.Server.Store (utc, withConn)
import Marola.Server.StudyStore (randomBytes, sha256Hex)
import System.Directory
import System.FilePath
import System.IO

-- | A single site process owns the salt. Replace it atomically on first use each UTC month.
identity :: FilePath -> IO (UTCTime -> String -> Text -> IO (Text, Text, Bool))
identity db = do
  lock <- newMVar ()
  let file = db <> ".chat-salt"
  pure $ \now addr ua -> do
    salt <- withMVar lock $ \_ -> do
      let month = BC.pack (formatTime defaultTimeLocale "%Y-%m" now)
      exists <- doesFileExist file
      old <- if exists then BS.readFile file else pure ""
      if BS.take 7 old == month && BS.length old == 39
        then pure (BS.drop 7 old)
        else do
          fresh <- randomBytes 32
          bracketOnError (openBinaryTempFile (takeDirectory db) "chat-salt") (\(p, h) -> hClose h >> removeFile p) $ \(p, h) -> do
            BS.hPut h (month <> fresh)
            hClose h
            renameFile p file
          pure fresh
    let ip = sha256Hex (salt <> BC.pack addr)
    blocked <- withConn db $ \c -> query c "select 1 from chat_block where ip_hash=? and until>?" (ip, utc now) :: IO [Only Int]
    pure (ip, sha256Hex (salt <> TE.encodeUtf8 ua), not (null blocked))

-- Enforce both lifetimes server-side, even if a client replays an old signed cookie.
active :: FilePath -> UTCTime -> Text -> IO Bool
active db now sid = withConn db $ \c -> do
  rows <- query c "select 1 from chat_session where id=? and last_seen>? and created_at>?" (sid, utc (addUTCTime (-1800) now), utc (addUTCTime (-86400) now)) :: IO [Only Int]
  pure (not (null rows))

data Turn = Turn {requestId :: Text, sessionId :: Text, ipHash :: Text, uaHash :: Text, lang :: Text, scope :: Text, question :: Text, answer :: Maybe Text, sources :: Text, model :: Maybe Text, latency :: Int, status :: Text}

record :: FilePath -> UTCTime -> Turn -> IO ()
record db now Turn {..} = withConn db $ \c -> withTransaction c $ do
  execute c "insert into chat_session(id,created_at,last_seen,ip_hash,ua_hash,lang,turns) values(?,?,?,?,?,?,1) on conflict(id) do update set last_seen=max(last_seen,excluded.last_seen), ip_hash=excluded.ip_hash, ua_hash=excluded.ua_hash, lang=excluded.lang, turns=turns+1" (sessionId, utc now, utc now, ipHash, uaHash, lang)
  execute c "insert into chat_turn(id,session_id,at,question,answer,sources_json,model,latency_ms,status,scope) values(?,?,?,?,?,?,?,?,?,?)" (requestId, sessionId, utc now, question, answer, sources, model, latency, status, scope)
  execute c "insert into chat_counts(status,turns) values(?,1) on conflict(status) do update set turns=turns+1" (Only status)

prune :: FilePath -> UTCTime -> Int -> IO ()
prune db now days = withConn db $ \c -> withTransaction c $ do
  let cutoff = Only (utc (addUTCTime (negate (fromIntegral days * 86400)) now))
  execute c "delete from chat_turn where at <= ?" cutoff
  execute c "delete from chat_session where last_seen <= ? and not exists (select 1 from chat_turn where session_id=chat_session.id)" cutoff
  execute c "delete from chat_block where until <= ?" (Only (utc now))
