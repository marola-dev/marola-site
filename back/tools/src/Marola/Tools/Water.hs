-- | Update curated map points without changing their identities or inventing collection dates.
module Marola.Tools.Water (refresh, update) where

import Control.Exception (SomeException, displayException, try)
import Control.Monad (forM, unless, when)
import Data.Aeson
import Data.Aeson.Key qualified as K
import Data.Aeson.KeyMap qualified as M
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString.Lazy qualified as BL
import Data.List (nub, sort)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Network.HTTP.Client qualified as H
import Network.HTTP.Client.TLS (newTlsManager)
import System.Directory (renameFile)
import System.FilePath ((</>))
import Text.Read (readMaybe)

brazil :: UTCTime -> Day
brazil = localDay . utcToLocalTime (hoursToTimeZone (-3))

condition :: Text -> Parser Text
condition raw = case T.toUpper raw of
  "PRÓPRIO" -> pure "proper"
  "IMPRÓPRIO" -> pure "improper"
  "SUSPENSO" -> pure "unknown"
  _ -> fail "unrecognised bathing condition"

one :: [a] -> Parser a
one [x] = pure x
one _ = fail "missing or ambiguous water station or bulletin"

ima :: [Object] -> Object -> Parser (Day, Text, Maybe Day)
ima rows point = do
  lat <- point .: "lat"
  lon <- point .: "lon"
  name <- point .: "point" :: Parser Text
  let close n (Just (String s)) = maybe False (\v -> abs (v - n) < (0.000001 :: Double)) (readMaybe (T.unpack s))
      close _ _ = False
  row <- one [r | r <- rows, M.lookup "PONTO_NOME" r == Just (String name), close lat (M.lookup "LATITUDE" r), close lon (M.lookup "LONGITUDE" r)]
  day <- row .: "ULTIMA_COLETA"
  status <- row .: "CONDICAO" >>= condition
  pure (day, status, Nothing)

iat :: Day -> [Object] -> Object -> Parser (Day, Text, Maybe Day)
iat today rows point = do
  code <- point .: "point" :: Parser Text
  row <- one [r | r <- rows, M.lookup "cod" r == Just (String code)]
  slots <- forM [1 .. 11 :: Int] $ \i -> do
    let key = K.fromString ("b" ++ show i)
    millis <- row .:? (key <> "_data") :: Parser (Maybe Integer)
    verdict <- row .:? key
    pure (fmap (brazil . posixSecondsToUTCTime . (/ 1000) . fromInteger) millis, verdict)
  case reverse (sort [(d, s) | (Just d, Just s) <- slots, d <= today]) of
    [] -> fail "no published IAT bulletin"
    (day, raw) : _ -> do
      current <- row .: "situacao_atual"
      unless (current == raw) (fail "inconsistent IAT bulletin")
      status <- condition raw
      let next = case sort [d | (Just d, _) <- slots, d > day] of
            [] -> Nothing
            d : _ -> Just d
      pure (day, status, next)

update :: Day -> Value -> Object -> Parser Object
update today feed snapshot = do
  area <- snapshot .: "area" :: Parser Text
  let pr = area == "parana"
  lookupPoint <-
    if pr
      then do
        features <- withObject "IAT" (.: "features") feed
        iat today <$> traverse (.: "attributes") features
      else ima <$> parseJSON feed
  points <- snapshot .: "points"
  results <- forM points $ \p -> do
    (day, status, due) <- lookupPoint p
    previous <- p .: "sampled_on"
    when (day < previous || day > today) (fail "sample date regressed or is in the future")
    let changed = M.insert "condition" (String status) $ M.insert "sampled_on" (toJSON day) p
    pure (changed, day, status, due)
  due <- one (nub [d | (_, _, _, d) <- results])
  latest <- case [d | (_, d, s, _) <- results, s /= "unknown"] of
    [] -> fail "no classified water samples"
    dates -> pure (maximum dates)
  let extra = if pr then M.insert "next_bulletin" (toJSON due) else id
      note = if pr then "O mapa do IAT/PR informa a data do boletim e não a coleta de cada ponto." else "Cada ponto mantém a data da última coleta informada pelo IMA/SC. Pontos suspensos aparecem sem classificação."
  pure $ extra $ M.insert "note" (String note) $ M.insert "sampled_on" (toJSON latest) $ M.insert "points" (toJSON [p | (p, _, _, _) <- results]) snapshot

refresh :: FilePath -> IO ()
refresh dir = do
  manager <- newTlsManager
  today <- brazil <$> getCurrentTime
  let run area = do
        let path = dir </> area ++ ".json"
        snapshot <- either fail pure =<< eitherDecodeFileStrict path
        unless (M.lookup "area" snapshot == Just (String (T.pack area))) (fail "wrong water area")
        req <-
          H.parseRequest $
            if area == "parana"
              then "https://geopr.iat.pr.gov.br/server/rest/services/Boletins_Balneabilidade/FeatureServer/0/query?where=1%3D1&outFields=*&outSR=4326&f=json"
              else "POST https://balneabilidade.ima.sc.gov.br/relatorio/mapa"
        response <- H.httpLbs req manager
        feed <- either fail pure (eitherDecode (H.responseBody response))
        result <- either fail pure (parseEither (update today feed) snapshot)
        let tmp = path ++ ".tmp"
        BL.writeFile tmp (encode result <> "\n")
        renameFile tmp path
        putStrLn (area ++ " " ++ show (M.lookup "sampled_on" result))
  attempts <- forM ["floripa", "complexo-lagunar", "parana"] $ \area -> do
    result <- try @SomeException (run area)
    pure [area ++ ": " ++ displayException e | Left e <- [result]]
  unless (null (concat attempts)) (fail (unlines (concat attempts)))
