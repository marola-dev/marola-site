module ChatSpec (spec) where

import Control.Concurrent
import Control.Monad (forM_, replicateM_, unless)
import Data.Aeson qualified as A
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Time (addUTCTime)
import Database.SQLite.Simple
import Harness (Res (status))
import Harness hiding (Res (..))
import Marola.Server.ChatLimit qualified as Gate
import Marola.Server.Config (Config (..))
import Marola.Server.Store (withConn)
import Network.HTTP.Types
import Network.Wai qualified as W
import Network.Wai.Handler.Warp (testWithApplication)
import System.Timeout (timeout)
import Test.Hspec

ask :: Req
ask = post "/api/chat" [(hHost, "marola.dev"), ("Origin", "https://marola.dev"), (hContentType, "application/json")] "{\"question\":\"  secret question \",\"lang\":\"en\",\"scope\":\"repos\"}"

siteWith :: W.Application -> (Site -> IO a) -> IO a
siteWith app f = testWithApplication (pure app) $ \port ->
  withSiteWith (\c -> c {chatUpstream = Just ("http://127.0.0.1:" <> show port), chatTokenFile = c.githubSecretFile}) [] f

reply :: Status -> W.Application
reply status _ respond = respond (W.responseLBS status [] "{\"answer\":\"private answer https://invented.invalid\",\"sources\":[{\"title\":\"doc\",\"url\":\"https://marola.dev/doc\"}],\"model\":\"test\",\"private\":true}")

code :: Site -> Req -> IO Int
code s r = (\res -> res.status) <$> send s r

spec :: Spec
spec = describe "Chat" $ do
  it "is off by default" $ withSite $ \s -> code s ask `shouldReturn` 503
  it "checks origin, host, size, language, scope and trimmed length before forwarding" $ siteWith (reply status200) $ \s -> do
    code s ask {headers = [(hHost, "example.com"), ("Origin", "https://example.com")], body = BL.replicate 5000 0} `shouldReturn` 403
    code s ask {headers = [(hHost, "marola.dev"), ("Origin", "https://marola.piabrota.art")]} `shouldReturn` 403
    code s ask {body = BL.replicate 4097 0} `shouldReturn` 413
    forM_ ["{}", "{\"question\":\"x\",\"lang\":\"en\",\"scope\":\"all\"}", "{\"question\":\"x\",\"lang\":\"bad\"}", "{\"question\":\"" <> BL.replicate 501 97 <> "\",\"lang\":\"en\"}"] $ \b -> code s ask {body = b} `shouldReturn` 400
  it "authenticates health and ask, returns only structured sources, records turns without content in logs" $ do
    let app req respond
          | lookup hAuthorization (W.requestHeaders req) /= Just ("Bearer " <> BC.pack (T.unpack fakeClientSecret)) = reply status401 req respond
          | W.rawPathInfo req == "/health" = respond (W.responseLBS status200 [] "{\"status\":\"ok\"}")
          | otherwise = do
              body <- W.strictRequestBody req
              if W.rawPathInfo req == "/ask" && (A.decode body :: Maybe A.Value) == A.decode ("{\"question\":\"secret question\",\"lang\":\"en\",\"scope\":\"repos\"}" :: BL.ByteString) && (A.decode body :: Maybe A.Value) /= Nothing
                then reply status200 req respond
                else reply status400 req respond
    siteWith app $ \s -> do
      health <- send s (get "/api/chat/health") {headers = [(hHost, "marola.dev")]}
      jtext ["status"] (jsonOf health) `shouldBe` "ok"
      cookies health `shouldBe` Map.empty
      a <- send s ask
      a.status `shouldBe` 200
      jpath ["private"] (jsonOf a) `shouldBe` A.Null
      jpath ["sources"] (jsonOf a) `shouldBe` A.toJSON [A.object ["title" A..= ("doc" :: String), "url" A..= ("https://marola.dev/doc" :: String)]]
      T.length (jtext ["request_id"] (jsonOf a)) `shouldBe` 32
      let token = cookies a Map.! "__Host-mchat"
          again :: Req
          again = ask {headers = ("Cookie", "__Host-mchat=" <> token) : ask.headers}
      replicateM_ 5 (code s again `shouldReturn` 200)
      limited <- send s again
      limited.status `shouldBe` 429
      header limited "Retry-After" `shouldBe` Just "600"
      withConn s.config.db $ \c -> do
        query_ c "select turns from chat_session" `shouldReturn` [Only (7 :: Int)]
        query_ c "select count(*) from chat_turn" `shouldReturn` [Only (7 :: Int)]
      logs <- T.unlines <$> logLines s
      forM_ ["secret question", "private answer", fakeClientSecret] $ \private -> logs `shouldSatisfy` (not . T.isInfixOf private)
  it "sets a 24-hour cookie and rotates it after 30 idle minutes" $ siteWith (reply status200) $ \s -> do
    first <- send s ask
    let token = cookies first Map.! "__Host-mchat"
        again = ask {headers = ("Cookie", "__Host-mchat=" <> token) : ask.headers}
    setCookieHeader first "__Host-mchat" `shouldSatisfy` maybe False (BC.isInfixOf "max-age=86400;")
    advance s 1799
    active <- send s again
    cookies active `shouldBe` Map.empty
    advance s 1800
    fresh <- send s again
    cookies fresh Map.! "__Host-mchat" `shouldNotBe` token
    withConn s.config.db $ \c -> query_ c "select turns from chat_session order by created_at" `shouldReturn` [Only (2 :: Int), Only 1]
  it "accepts localhost only in dev and records an empty-source refusal" $ do
    let app _ respond = respond (W.responseLBS status200 [] "{\"answer\":\"No evidence\",\"sources\":[],\"model\":\"test\"}")
        local = post "/api/chat" [(hHost, "localhost:8080"), ("Origin", "http://localhost:8080"), (hContentType, "application/json")] "{\"question\":\"x\",\"lang\":\"pt-BR\"}"
    siteWith app $ \s -> code s local `shouldReturn` 403
    testWithApplication (pure app) $ \port ->
      withSiteWith (\c -> c {dev = True, chatUpstream = Just ("http://127.0.0.1:" <> show port)}) [] $ \s -> do
        code s local `shouldReturn` 200
        withConn s.config.db $ \c -> query_ c "select status,scope from chat_turn" `shouldReturn` [("refused" :: String, "ocean" :: String)]
  it "maps service errors without relaying private upstream bodies" $ forM_ [(status500, 503), (status504, 504)] $ \(st, n) -> siteWith (reply st) $ \s -> do
    r <- send s ask
    r.status `shouldBe` n
    bodyText r `shouldSatisfy` (not . T.isInfixOf "private")
  it "enforces the daily visitor and minute and daily global budgets" $ do
    gate <- Gate.new
    let run offset addr = Gate.run gate (addUTCTime offset now0) addr "sid" (pure ())
    forM_ [0 .. 29 :: Int] $ \i -> run (fromIntegral (i `div` 6) * 600) "a" `shouldReturn` Right ()
    run 3000 "a" `shouldReturn` Left (Gate.Limited 83400)
    forM_ [0 .. 169 :: Int] $ \i -> do
      run (3000 + fromIntegral (i `div` 10) * 60) (show i) `shouldReturn` Right ()
      if i == 9 then run 3000 "extra" `shouldReturn` Left (Gate.Limited 60) else pure ()
    run 4100 "extra" `shouldReturn` Left (Gate.Limited 82300)
  it "admits one worker and three waiters, excluding duplicate visitors and sessions" $ do
    gate <- Gate.new
    entered <- newEmptyMVar
    release <- newEmptyMVar
    done <- newEmptyMVar
    let run addr sid = Gate.run gate now0 addr sid
        launch addr sid action = forkIO (run addr sid action >>= putMVar done)
    _ <- launch "a" "1" (putMVar entered () >> takeMVar release)
    takeMVar entered
    run "a" "other" (pure ()) `shouldReturn` Left (Gate.Limited 1)
    run "b" "1" (pure ()) `shouldReturn` Left (Gate.Limited 1)
    -- The worker stays busy throughout this short deadline. The waiter must
    -- time out without running and return its reservation to the queue.
    Gate.runWithin 20000 gate now0 "waiting" "waiting" (expectationFailure "unexpected worker") `shouldReturn` Left Gate.TimedOut
    Gate.occupancy gate `shouldReturn` 1
    forM_ [(2, "b"), (3, "c"), (4, "d")] $ \(expected, addr) -> do
      _ <- launch addr (T.pack addr) (pure ())
      let loop = do
            count <- Gate.occupancy gate
            unless (count == expected) (yield >> loop)
      timeout 1000000 loop `shouldReturn` Just ()
    run "e" "5" (pure ()) `shouldReturn` Left Gate.Full
    putMVar release ()
    replicateM_ 4 (takeMVar done `shouldReturn` Right ())
