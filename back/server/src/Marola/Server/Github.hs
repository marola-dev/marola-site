-- | Login with GitHub, the web flow with an empty scope: the only data read is the public profile
-- (id, login, creation date). The access token lives in one request and is dropped. Without an OAuth
-- app, the same profile is read after a public-gist challenge; no password or token is involved.
module Marola.Server.Github (loginPath, callbackPath, startPath, verifyPath, login, callback, start, verify, newHttp) where

import Control.Exception (SomeException (..), try)
import Data.Aeson qualified as A
import Data.Aeson.Key qualified as K
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAsciiLower, isAsciiUpper, isDigit, isHexDigit)
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Scientific (floatingOrInteger)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime, ZonedTime, diffUTCTime, zonedTimeToUTC)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Time.Format.ISO8601 (iso8601ParseM)
import Data.Typeable (typeOf)
import Marola.Layout (Language (..), Locale (..))
import Marola.Server.Config (Config (..))
import Marola.Server.Contact (sameSite)
import Marola.Server.Http
import Marola.Server.Session qualified as Session
import Marola.Server.Store (utc)
import Marola.Server.StudyApi (minAccountAge)
import Marola.Server.StudyStore qualified as StudyStore
import Marola.Server.Views qualified as Views
import Network.HTTP.Client qualified as H
import Network.HTTP.Client.TLS (newTlsManager)
import Network.HTTP.Types
import Network.Wai
import System.Directory (doesFileExist)
import Text.Read (readMaybe)

loginPath, callbackPath, startPath, verifyPath :: Text
loginPath = "/auth/github/login"
callbackPath = "/auth/github/callback"
startPath = "/auth/github/start"
verifyPath = "/auth/github/verify"

-- | The login page's language, from @?lang=@. The auth routes carry no language prefix.
loginLang :: Request -> Text
loginLang req = case queryText req "lang" of
  "en" -> "en"
  "ja" -> "ja"
  "zh-Hant" -> "zh-Hant"
  _ -> "pt"

accountPath :: Text -> Text
accountPath = \case
  "en" -> "/en/account"
  "ja" -> "/ja/account"
  "zh-Hant" -> "/zh-Hant/account"
  _ -> "/account"

localeFor :: Env -> Text -> Locale
localeFor env lang =
  Locale
    { catalog = env.catalog,
      language = case lang of
        "en" -> En
        "ja" -> Ja
        "zh-Hant" -> ZhHant
        _ -> PtBr
    }

-- | The client of the two GitHub calls: 10 seconds, at most 64 KB of answer.
newHttp :: IO GithubHttp
newHttp = do
  manager <- newTlsManager
  pure $ \r -> do
    base <- H.parseRequest (T.unpack r.url)
    let req =
          base
            { H.method = r.method,
              H.requestHeaders = r.headers,
              H.requestBody = H.RequestBodyBS r.body,
              H.responseTimeout = H.responseTimeoutMicro 10000000
            }
    H.withResponse req manager $ \resp -> do
      body <- H.brReadSome (H.responseBody resp) 65536
      pure (statusCode (H.responseStatus resp), BL.toStrict body)

-- | The client id and the secret, or 'Nothing'. The secret is read from its file at each use and never held.
secret :: Config -> IO (Maybe (Text, Text))
secret cfg = case (cfg.githubClientId, cfg.githubSecretFile) of
  (Just cid, Just file) -> do
    exists <- doesFileExist file
    if not exists
      then pure Nothing
      else do
        s <- T.strip . TE.decodeUtf8 <$> readStrict file
        pure (if T.null s then Nothing else Just (cid, s))
  _ -> pure Nothing
  where
    readStrict f = BL.toStrict <$> BL.readFile f

-- | A plain answer with no text from GitHub and no detail of what failed.
page :: Int -> Text -> Response
page st t = responseLBS (toEnum st) [(hContentType, "text/plain; charset=utf-8"), (hCacheControl, "no-store")] (BL.fromStrict (TE.encodeUtf8 (t <> "\n")))

loginShape :: Text -> Bool
loginShape l = case T.uncons l of
  Just (c, rest) -> alnum c && T.length rest <= 38 && T.all (\x -> alnum x || x == '-') rest
  Nothing -> False
  where
    alnum x = isAsciiUpper x || isAsciiLower x || isDigit x

login :: Env -> Request -> IO Response
login env req = do
  let cfg = env.config
  s <- secret cfg
  case s of
    Nothing -> pure (html status200 "no-store" (Views.loginPage (localeFor env (loginLang req)) Nothing))
    Just (clientId, _) -> do
      state <- TE.decodeUtf8 . hex <$> StudyStore.randomBytes 16
      let lang = loginLang req
          -- GitHub uses the callback registered with the app. Dev mode names it, for a fake GitHub that has none.
          redirectUri =
            if cfg.dev
              then "&redirect_uri=" <> urlEncode True ("http://" <> maybe "" id (requestHeaderHost req) <> TE.encodeUtf8 callbackPath)
              else ""
          -- No `scope`: an empty scope reads public data only.
          location =
            TE.encodeUtf8 cfg.githubBase
              <> "/login/oauth/authorize?client_id="
              <> urlEncode True (TE.encodeUtf8 clientId)
              <> "&state="
              <> TE.encodeUtf8 state
              <> redirectUri
      pure $
        responseLBS
          status302
          [ (hLocation, location),
            (hCacheControl, "no-store"),
            ("Set-Cookie", Session.setCookie cfg.dev (Session.stateCookie cfg.dev) (state <> "." <> lang) 600)
          ]
          ""
  where
    hex = StudyStore.hexLower

data Profile = Profile {pid :: Int64, plogin :: Text, created :: Text}

jsonObject :: (Int, ByteString) -> Maybe A.Object
jsonObject (st, body)
  | st < 200 || st > 299 = Nothing
  | otherwise = case A.decodeStrict body of
      Just (A.Object o) -> Just o
      _ -> Nothing

str :: A.Object -> A.Key -> Maybe Text
str o k = case KM.lookup k o of
  Just (A.String s) -> Just s
  _ -> Nothing

parseTime' :: Text -> Maybe UTCTime
parseTime' s = case iso8601ParseM (T.unpack s) of
  Just u -> Just u
  Nothing -> zonedTimeToUTC <$> (iso8601ParseM (T.unpack s) :: Maybe ZonedTime)

-- | The code for the profile. The token is a local of this function and goes out of scope with it.
fetchProfile :: Env -> Text -> Text -> Text -> IO (Maybe Profile)
fetchProfile env clientId clientSecret code = do
  let cfg = env.config
      form = renderSimpleQuery False [("client_id", TE.encodeUtf8 clientId), ("client_secret", TE.encodeUtf8 clientSecret), ("code", TE.encodeUtf8 code)]
  tokenAnswer <-
    env.github
      GithubRequest
        { method = "POST",
          url = cfg.githubBase <> "/login/oauth/access_token",
          headers = [(hAccept, "application/json"), (hUserAgent, "marola-site"), (hContentType, "application/x-www-form-urlencoded")],
          body = form
        }
  case jsonObject tokenAnswer >>= (`str` "access_token") of
    Nothing -> pure Nothing
    Just token -> do
      user <-
        env.github
          GithubRequest
            { method = "GET",
              url = cfg.githubApiBase <> "/user",
              headers = [(hAuthorization, "Bearer " <> TE.encodeUtf8 token), (hAccept, "application/vnd.github+json"), (hUserAgent, "marola-site")],
              body = ""
            }
      pure $ do
        o <- jsonObject user
        i <- case KM.lookup "id" o of
          Just (A.Number n) | Right v <- (floatingOrInteger n :: Either Double Integer), v > 0, v <= fromIntegral (maxBound :: Int64) -> Just (fromIntegral v)
          _ -> Nothing
        l <- str o "login"
        if loginShape l then Just () else Nothing
        c <- str o "created_at" >>= parseTime'
        Just (Profile i l (utc c))

callback :: Env -> Request -> IO Response
callback env req = do
  let cfg = env.config
      dev = cfg.dev
      stateName = Session.stateCookie dev
      -- The state is single-use: a replayed callback finds no cookie.
      clear = ("Set-Cookie", Session.clearCookie dev stateName)
      (state, lang) = case cookie req stateName of
        Nothing -> ("", "pt")
        Just c -> case T.breakOnEnd "." c of
          ("", _) -> ("", "pt")
          (before, after) -> (T.dropEnd 1 before, if after `elem` ["en", "ja", "zh-Hant"] then after else "pt" :: Text)
      code = queryText req "code"
      withClear r = mapResponseHeaders (clear :) r
  s <- secret cfg
  case s of
    Nothing -> pure (withClear (page 503 "login is not configured"))
    Just (clientId, clientSecret)
      | T.null state || not (Session.safeEquals state (queryText req "state")) || T.null code || T.length code > 200 ->
          pure (withClear (page 400 "login failed: start again from the site"))
      | otherwise -> do
          result <- try (fetchProfile env clientId clientSecret code)
          profile <- case result of
            Right p -> pure p
            Left (SomeException e) -> do
              -- The type only: a message could carry a URL, and nothing here may carry a token.
              env.logger "Marola.Login" Warning ("github login failed " <> T.pack (show (typeOf e)))
              pure Nothing
          case profile of
            Nothing -> pure (withClear (page 502 "login failed: GitHub did not confirm the login"))
            Just p -> do
              now <- env.clock
              StudyStore.upsertAccount cfg.db now (StudyStore.Account p.pid p.plogin p.created)
              token <- StudyStore.createSession cfg.db now p.pid
              env.logger "Marola.Login" Information ("login " <> tshow p.pid)
              pure $
                responseLBS
                  status303
                  [ clear,
                    ("Set-Cookie", Session.setCookie dev (Session.sessionCookie dev) token StudyStore.sessionLifetime),
                    (hLocation, TE.encodeUtf8 (accountPath lang)),
                    (hCacheControl, "no-store")
                  ]
                  ""

-- | The login without an OAuth app: the visitor names the GitHub account and proves it with a
-- public gist whose file name carries a nonce. The signed cookie is the only browser that can
-- finish the challenge, so an onlooker who reads the gist cannot take it over.
start :: Env -> Request -> IO Response
start env req
  | not (sameSite (header req "Host") (header req "Origin") (header req "Referer")) = pure (plain status403 "forbidden\n")
  | otherwise = do
      f <- readForm req
      let loc = localeFor env (loginLang req)
      case f of
        Right fields -> case T.strip (Map.findWithDefault "" "login" fields) of
          login
            | loginShape login -> do
                now <- env.clock
                nonce <- TE.decodeUtf8 . StudyStore.hexLower <$> StudyStore.randomBytes 16
                let lang = loginLang req
                    expires = floor (utcTimeToPOSIXSeconds now) + 600 :: Integer
                    payload = login <> "." <> nonce <> "." <> tshow expires <> "." <> lang
                    value = Session.signValue env.csrfKey payload
                    dev = env.config.dev
                pure $
                  mapResponseHeaders
                    (("Set-Cookie", Session.setCookie dev (Session.loginCookie dev) value 600) :)
                    (html status200 "no-store" (Views.loginChallengePage loc login nonce Nothing))
          _ ->
            pure
              ( html
                  status400
                  "no-store"
                  ( Views.loginPage
                      loc
                      (Just (Views.tr loc "Escreva um usuário do GitHub válido." "Write a valid GitHub username." "有効なGitHubユーザー名を入力してください。" "請輸入有效的 GitHub 帳號。"))
                  )
              )
        Left _ -> pure (plain status400 "bad form\n")

-- | The gist the visitor made is checked against the unauthenticated GitHub API. Nothing is stored
-- until the account exists and is old enough.
verify :: Env -> Request -> IO Response
verify env req
  | not (sameSite (header req "Host") (header req "Origin") (header req "Referer")) = pure (plain status403 "forbidden\n")
  | otherwise = do
      now <- env.clock
      let dev = env.config.dev
          name = Session.loginCookie dev
      case cookie req name >>= Session.checkSigned env.csrfKey of
        Nothing -> pure (page 400 "login failed: start again from the site")
        Just payload -> case T.splitOn "." payload of
          [login, nonce, expiresText, lang]
            | loginShape login,
              T.length nonce == 32,
              T.all isHexDigit nonce,
              Just expires <- (readMaybe (T.unpack expiresText) :: Maybe Integer),
              expires > floor (utcTimeToPOSIXSeconds now) -> do
                let loc = localeFor env lang
                found <- fetchByName env login nonce
                case found of
                  Left code ->
                    pure (html status502 "no-store" (Views.loginChallengePage loc login nonce (Just (githubMessage loc code))))
                  Right Nothing ->
                    pure (html status200 "no-store" (Views.loginChallengePage loc login nonce (Just (gistMissing loc))))
                  Right (Just p) -> do
                    let tooNew = case iso8601ParseM (T.unpack p.created) :: Maybe UTCTime of
                          Just created -> diffUTCTime now created < minAccountAge
                          Nothing -> True
                    if tooNew
                      then pure (html status200 "no-store" (Views.loginChallengePage loc login nonce (Just (tooNewMessage loc))))
                      else do
                        StudyStore.upsertAccount env.config.db now (StudyStore.Account p.pid p.plogin p.created)
                        token <- StudyStore.createSession env.config.db now p.pid
                        env.logger "Marola.Login" Information ("login " <> tshow p.pid)
                        pure $
                          responseLBS
                            status303
                            [ ("Set-Cookie", Session.clearCookie dev name),
                              ("Set-Cookie", Session.setCookie dev (Session.sessionCookie dev) token StudyStore.sessionLifetime),
                              (hLocation, TE.encodeUtf8 (accountPath lang)),
                              (hCacheControl, "no-store")
                            ]
                            ""
          _ -> pure (page 400 "login failed: start again from the site")

-- | The public profile and whether one of its public gists carries the nonce in a file name.
fetchByName :: Env -> Text -> Text -> IO (Either Text (Maybe Profile))
fetchByName env login nonce = do
  let cfg = env.config
      get url =
        env.github
          GithubRequest
            { method = "GET",
              url = url,
              headers = [(hAccept, "application/vnd.github+json"), (hUserAgent, "marola-site")],
              body = ""
            }
  user <- get (cfg.githubApiBase <> "/users/" <> login)
  case user of
    (404, _) -> pure (Right Nothing)
    (st, _) | st == 403 || st == 429 -> pure (Left "busy")
    (st, body) | st >= 200 && st < 300 -> case profileOf (st, body) of
      Nothing -> pure (Left "bad")
      Just p -> do
        gists <- get (cfg.githubApiBase <> "/users/" <> login <> "/gists?per_page=100")
        case gists of
          (gst, _) | gst == 403 || gst == 429 -> pure (Left "busy")
          (gst, gbody) | gst >= 200 && gst < 300 -> pure (Right (if gistHas nonce gbody then Just p else Nothing))
          _ -> pure (Left "bad")
    _ -> pure (Left "bad")

profileOf :: (Int, ByteString) -> Maybe Profile
profileOf (st, body) = do
  o <- jsonObject (st, body)
  i <- case KM.lookup "id" o of
    Just (A.Number n) | Right v <- (floatingOrInteger n :: Either Double Integer), v > 0, v <= fromIntegral (maxBound :: Int64) -> Just (fromIntegral v)
    _ -> Nothing
  l <- str o "login"
  if loginShape l then Just () else Nothing
  c <- str o "created_at" >>= parseTime'
  Just (Profile i l (utc c))

gistHas :: Text -> ByteString -> Bool
gistHas nonce body = case A.decodeStrict body of
  Just (A.Array gists) -> any has gists
  _ -> False
  where
    name = "marola-" <> nonce <> ".txt"
    has (A.Object o) = case KM.lookup "files" o of
      Just (A.Object files) -> KM.member (K.fromText name) files
      _ -> False
    has _ = False

githubMessage :: Locale -> Text -> Text
githubMessage loc code = case code of
  "busy" ->
    Views.tr
      loc
      "O GitHub não respondeu agora. Tente de novo em alguns minutos."
      "GitHub did not answer now. Try again in a few minutes."
      "GitHubが応答しませんでした。数分後にもう一度お試しください。"
      "GitHub 目前沒有回應。請幾分鐘後再試。"
  _ ->
    Views.tr
      loc
      "Não foi possível confirmar a conta no GitHub. Tente de novo."
      "Could not confirm the account on GitHub. Try again."
      "GitHubでアカウントを確認できませんでした。もう一度お試しください。"
      "無法在 GitHub 確認帳號。請再試一次。"

gistMissing :: Locale -> Text
gistMissing loc =
  Views.tr
    loc
    "Não encontrei o gist. Confira o nome do arquivo e o usuário, e tente de novo."
    "I did not find the gist. Check the file name and the username, and try again."
    "gistが見つかりません。ファイル名とユーザー名を確認して、もう一度お試しください。"
    "找不到 gist。請確認檔名與帳號後再試一次。"

tooNewMessage :: Locale -> Text
tooNewMessage loc =
  Views.tr
    loc
    "A conta do GitHub precisa ter pelo menos 7 dias."
    "The GitHub account must be at least 7 days old."
    "GitHubアカウントは7日以上前のものが必要です。"
    "GitHub 帳號必須至少建立 7 天。"
