-- | Same-origin facade for the private marola-app answer service.
module Marola.Server.Chat (new) where

import Control.Exception (try)
import Control.Monad (guard)
import Data.Aeson (FromJSON (..), ToJSON (..), decode, decodeStrict, encode, object, withObject, (.!=), (.:), (.:?), (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime)
import GHC.Clock (getMonotonicTimeNSec)
import Marola.Server.ChatLimit qualified as Gate
import Marola.Server.ChatStore qualified as Store
import Marola.Server.Config (Config (..))
import Marola.Server.Http
import Marola.Server.Security (requestKey)
import Marola.Server.Session (checkSigned, setCookie, signValue)
import Marola.Server.StudyStore (hexLower, randomBytes)
import Network.HTTP.Client qualified as H
import Network.HTTP.Client.TLS (newTlsManager)
import Network.HTTP.Types
import Network.Wai
import System.Timeout (timeout)
import Text.Read (readMaybe)

data Ask = Ask Text Text Text

instance FromJSON Ask where
  parseJSON = withObject "question" $ \o -> do
    question <- T.strip <$> o .: "question"
    lang <- o .: "lang"
    scope <- o .:? "scope" .!= "ocean"
    guard (not (T.null question) && T.length question <= 500 && lang `elem` ["pt-BR", "en"] && scope `elem` ["ocean", "repos"])
    pure (Ask question lang scope)

data Source = Source Text Text

instance FromJSON Source where
  parseJSON = withObject "source" $ \o -> do
    title <- o .: "title"
    url <- o .: "url"
    guard ("https://" `T.isPrefixOf` url && not (T.null (T.strip title)))
    pure (Source title url)

instance ToJSON Source where
  toJSON (Source title url) = object ["title" .= title, "url" .= url]

data Reply = Reply Text [Source] Text

instance FromJSON Reply where
  parseJSON = withObject "answer" $ \o -> Reply <$> o .: "answer" <*> o .: "sources" <*> o .: "model"

allowed :: Bool -> Request -> Bool
allowed dev req =
  let host = header req "Host"
      local = case T.stripPrefix "localhost:" host of
        Just p | T.all (\c -> c >= '0' && c <= '9') p, Just n <- readMaybe (T.unpack p) -> n >= (1 :: Int) && n <= 65535
        _ -> False
      origin = if local then "http://" <> host else "https://" <> host
      values k = [v | (name, v) <- requestHeaders req, name == k]
   in length (values hHost) == 1
        && (host `elem` ["marola.dev", "marola.piabrota.art"] || (dev && local))
        && case values "Origin" of
          [] -> requestMethod req == methodGet || (origin <> "/") `T.isPrefixOf` header req "Referer"
          xs -> xs == [TE.encodeUtf8 origin]

-- Never follow redirects with the bearer token, relay upstream errors, or log HTTP exceptions.
budget :: Int
budget = 20_000_000

upstream :: H.Manager -> String -> [Header] -> Maybe BL.ByteString -> IO (Either Status BL.ByteString)
upstream manager base auth body = do
  response <- timeout budget $ try $ do
    req <- H.parseRequest (reverse (dropWhile (== '/') (reverse base)) <> maybe "/health" (const "/ask") body)
    let call =
          req
            { H.method = maybe "GET" (const "POST") body,
              H.requestHeaders = (hContentType, "application/json") : auth,
              H.requestBody = H.RequestBodyLBS (maybe "" id body),
              H.redirectCount = 0,
              H.responseTimeout = H.responseTimeoutMicro budget
            }
    H.withResponse call manager $ \res -> do
      bytes <- H.brReadSome (H.responseBody res) 65537
      pure $ case statusCode (H.responseStatus res) of
        200 | BL.length bytes <= 65536 -> Right bytes
        504 -> Left status504
        _ -> Left status503
  pure $ case response of
    Nothing -> Left status504
    Just (Left (H.HttpExceptionRequest _ H.ResponseTimeout)) -> Left status504
    Just (Left (H.HttpExceptionRequest _ H.ConnectionTimeout)) -> Left status504
    Just (Left _) -> Left status503
    Just (Right r) -> r

new :: Config -> IO UTCTime -> ByteString -> Logger -> IO (Request -> IO Response)
new cfg clock key logger = case cfg.chatUpstream of
  Nothing -> pure (const (pure offline))
  Just base -> do
    auth <- case cfg.chatTokenFile of
      Nothing | cfg.dev -> pure []
      Nothing -> fail "MAROLA_CHAT_TOKEN_FILE is required when chat is enabled"
      Just path -> do
        token <- BC.strip <$> BC.readFile path
        if BC.null token || BC.any (\c -> c < '!' || c > '~') token
          then fail "invalid chat credential"
          else pure [(hAuthorization, "Bearer " <> token)]
    manager <- newTlsManager
    gate <- Gate.new
    identify <- Store.identity cfg.db
    let call = upstream manager base auth
        ask req (Ask question lang scope) = do
          start <- getMonotonicTimeNSec
          now <- clock
          rid <- newId
          let addr = requestKey req
              name = if cfg.dev then "mchat" else "__Host-mchat"
              signed = cookie req name >>= checkSigned key >>= T.stripPrefix "chat:"
          known <- case signed of
            Just candidate -> do
              active <- Store.active cfg.db now candidate
              pure (if active then signed else Nothing)
            Nothing -> pure Nothing
          sid <- maybe newId pure known
          let cookieHeader = [("Set-Cookie", setCookie cfg.dev name (signValue key ("chat:" <> sid)) 86400) | known == Nothing]
          (ip, ua, blocked) <- identify now addr (header req hUserAgent)
          outcome <-
            if blocked
              then pure (Left (Gate.Limited 60))
              else
                Gate.runWithin budget gate now addr sid $
                  call (Just (encode (object ["question" .= question, "lang" .= lang, "scope" .= scope])))
          let failure st state hs = (st, state, Nothing, [], Nothing, hs)
              retry n = [("Retry-After", BC.pack (show n))]
              (st, state, answer, sources, model, hs) = case outcome of
                Left (Gate.Limited n) -> failure status429 "limited" (retry n)
                Left Gate.TimedOut -> failure status504 "timeout" []
                Left Gate.Full -> failure status503 "limited" (retry (5 :: Int))
                Right (Left s) | s == status504 -> failure s "timeout" []
                Right (Right bytes)
                  | Just (Reply a ss m) <- decode bytes ->
                      (status200, if null ss then "refused" else "ok", Just a, ss, Just m, [])
                _ -> failure status503 "offline" []
              body =
                if st == status200
                  then object ["answer" .= answer, "sources" .= sources, "model" .= model, "request_id" .= rid]
                  else object ["status" .= state, "request_id" .= rid]
          end <- getMonotonicTimeNSec
          let ms = fromIntegral ((end - start) `div` 1000000)
          Store.record cfg.db now (Store.Turn rid sid ip ua lang scope question answer (jsonText sources) model ms state)
          logger "Marola.Chat" Information (jsonText (object ["request_id" .= rid, "session_id" .= sid, "latency_ms" .= ms, "status" .= state]))
          pure (jsonResponse st "no-store" (encode body) (cookieHeader <> hs))
    pure $ \req ->
      if
        | not (allowed cfg.dev req) -> pure (plain status403 "forbidden")
        | requestMethod req == methodGet ->
            call Nothing >>= \case
              Right bytes | decode bytes == Just (object ["status" .= ("ok" :: Text)]) -> pure (jsonResponse status200 "no-store" "{\"status\":\"ok\"}" [])
              _ -> pure offline
        | KnownLength n <- requestBodyLength req, n > 4096 -> pure (plain status413 "payload too large")
        | T.toLower (T.strip (T.takeWhile (/= ';') (header req hContentType))) /= "application/json" -> pure (plain status415 "expected JSON")
        | otherwise -> readBodyLimited 4096 req >>= maybe (pure (plain status400 "invalid question")) (ask req) . decodeStrict
  where
    offline = jsonResponse status503 "no-store" "{\"status\":\"offline\"}" []
    newId = TE.decodeUtf8 . hexLower <$> randomBytes 16
    jsonText x = TE.decodeUtf8 (BL.toStrict (encode x))
