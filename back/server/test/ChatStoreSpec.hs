module ChatStoreSpec (spec) where

import Data.Time (addUTCTime)
import Database.SQLite.Simple
import Harness
import Marola.Server.ChatStore qualified as Chat
import Marola.Server.Store (withConn)
import Test.Hspec

spec :: Spec
spec = describe "ChatStore" $ do
  it "keeps a salt across restart, enforces blocks and rotates in a new UTC month" $ withDb $ \db -> do
    identify <- Chat.identity db
    (ip, ua, False) <- identify now0 "192.0.2.9" "browser"
    withConn db $ \c -> execute c "insert into chat_block(ip_hash,until) values(?,'2030-01-01')" (Only ip)
    restarted <- Chat.identity db
    restarted now0 "192.0.2.9" "browser" `shouldReturn` (ip, ua, True)
    (next, _, False) <- restarted (addUTCTime (31 * 86400) now0) "192.0.2.9" "browser"
    next `shouldNotBe` ip
  it "prunes old turns at 90 days, keeps active sessions and retains anonymous counts" $ withDb $ \db -> do
    let add n sid rid = Chat.record db (addUTCTime (n * 86400) now0) (Chat.Turn rid sid "ip" "ua" "en" "ocean" "q" Nothing "[]" Nothing 3 "offline")
    add 0 "one" "a"
    add 0 "two" "b"
    add 1 "two" "c"
    Chat.prune db (addUTCTime (90 * 86400) now0) 90
    withConn db $ \c -> do
      query_ c "select id from chat_turn" `shouldReturn` [Only ("c" :: String)]
      query_ c "select id from chat_session" `shouldReturn` [Only ("two" :: String)]
      query_ c "select turns from chat_counts" `shouldReturn` [Only (3 :: Int)]
