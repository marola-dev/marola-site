-- | The CEMADEN daily geo-hydrological bulletin as the map's alert points (ALERTS.md).
--
-- The bulletin is one gov.br page a day, with no feed and no JSON. This tool reads the page,
-- extracts every `Considera-se ALTA|MODERADA ... Região Geográfica Intermediária de ...` sentence,
-- joins each region to the centroid table in @site/alerts/regions.json@ and writes the snapshot
-- @site/alerts/latest.json@. It never redraws CEMADEN's maps: the text is quoted and the page linked
-- (CC BY-ND 3.0).
module Marola.Tools.Alerts
  ( AlertsDoc (..),
    Alert (..),
    Bulletin (..),
    Kind (..),
    Level (..),
    Region (..),
    Risk (..),
    Source (..),
    main,
    parseBulletin,
    selfTest,
  )
where

import Control.Monad (unless, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAsciiLower, isDigit, isSpace, isUpper, toLower)
import Data.List (foldl', sortOn)
import Data.Map.Strict qualified as M
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.IO qualified as TIO
import Data.Time
  ( Day,
    UTCTime,
    defaultTimeLocale,
    formatTime,
    fromGregorian,
    getCurrentTime,
    hoursToTimeZone,
    localDay,
    parseTimeM,
    utcToZonedTime,
    zonedTimeToLocalTime,
  )
import Network.HTTP.Client qualified as H
import Network.HTTP.Client.TLS (newTlsManagerWith, tlsManagerSettings)
import Network.HTTP.Types (statusCode)
import Network.HTTP.Types.Header (hUserAgent)
import System.Directory (doesFileExist)
import System.Exit (exitFailure)
import Text.Read (readMaybe)

type URL = String

data Level = High | Moderate | Low
  deriving (Eq, Ord, Show)

data Kind = Hydrological | Geological
  deriving (Eq, Show)

data Region = Region
  { code :: Text,
    name :: Text,
    uf :: Text,
    lat :: Float,
    lon :: Float
  }
  deriving (Show)

data Risk = Risk
  { kind :: Kind,
    level :: Level,
    levelLabel :: Text,
    text :: Text
  }
  deriving (Eq, Show)

data Alert = Alert
  { id :: Text,
    regionCode :: Text,
    region :: Text,
    uf :: Text,
    lat :: Float,
    lon :: Float,
    level :: Level,
    levelLabel :: Text,
    risks :: [Risk]
  }
  deriving (Eq, Show)

data Bulletin = Bulletin
  { date :: Text,
    publishedAt :: Maybe Text,
    url :: Text,
    title :: Text
  }
  deriving (Show)

data Source = Source
  { name :: Text,
    fullName :: Text,
    url :: Text,
    licence :: Text,
    licenceUrl :: Text
  }
  deriving (Show)

data AlertsDoc = AlertsDoc
  { schemaVersion :: Int,
    generatedAt :: Text,
    bulletin :: Bulletin,
    source :: Source,
    alerts :: [Alert]
  }
  deriving (Show)

cemaden :: Source
cemaden =
  Source
    "CEMADEN"
    "Centro Nacional de Monitoramento e Alertas de Desastres Naturais"
    "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos"
    "CC BY-ND 3.0"
    "https://creativecommons.org/licenses/by-nd/3.0/br/"

levelOf :: Text -> Maybe Level
levelOf value = case T.toUpper value of
  "ALTA" -> Just High
  "MODERADA" -> Just Moderate
  "BAIXA" -> Just Low
  _ -> Nothing

labelOf :: Level -> Text
labelOf High = "ALTA"
labelOf Moderate = "MODERADA"
labelOf Low = "BAIXA"

rank :: Level -> Int
rank High = 3
rank Moderate = 2
rank Low = 1

tidy :: Text -> Text
tidy = T.replace " ." "." . T.replace " ," "," . T.replace " ;" ";"

kindOfPhrase :: Text -> Kind
kindOfPhrase phrase
  | "massa" `T.isInfixOf` T.toLower phrase || "geol" `T.isInfixOf` T.toLower phrase = Geological
  | otherwise = Hydrological

-- JSON ---------------------------------------------------------------------------------------

instance A.ToJSON Level where
  toJSON High = A.String "high"
  toJSON Moderate = A.String "moderate"
  toJSON Low = A.String "low"

levelFromJson :: Text -> Maybe Level
levelFromJson value = case value of
  "high" -> Just High
  "moderate" -> Just Moderate
  "low" -> Just Low
  _ -> Nothing

instance A.FromJSON Level where
  parseJSON = A.withText "level" $ \value ->
    maybe (fail ("unknown level " <> T.unpack value)) pure (levelFromJson value)

instance A.ToJSON Kind where
  toJSON Hydrological = A.String "hydrological"
  toJSON Geological = A.String "geological"

instance A.FromJSON Kind where
  parseJSON = A.withText "kind" $ \case
    "hydrological" -> pure Hydrological
    "geological" -> pure Geological
    other -> fail ("unknown kind " <> T.unpack other)

instance A.ToJSON Region where
  toJSON r = A.object ["code" .= r.code, "name" .= r.name, "uf" .= r.uf, "lat" .= r.lat, "lon" .= r.lon]

instance A.FromJSON Region where
  parseJSON = A.withObject "Region" $ \o ->
    Region <$> o A..: "code" <*> o A..: "name" <*> o A..: "uf" <*> o A..: "lat" <*> o A..: "lon"

instance A.ToJSON Risk where
  toJSON r =
    A.object
      [ "kind" .= r.kind,
        "level" .= r.level,
        "level_label" .= r.levelLabel,
        "text" .= r.text
      ]

instance A.FromJSON Risk where
  parseJSON = A.withObject "Risk" $ \o ->
    Risk <$> o A..: "kind" <*> o A..: "level" <*> o A..: "level_label" <*> o A..: "text"

instance A.ToJSON Alert where
  toJSON a =
    A.object
      [ "id" .= a.id,
        "region_code" .= a.regionCode,
        "region" .= a.region,
        "uf" .= a.uf,
        "lat" .= a.lat,
        "lon" .= a.lon,
        "level" .= a.level,
        "level_label" .= a.levelLabel,
        "risks" .= a.risks
      ]

instance A.FromJSON Alert where
  parseJSON = A.withObject "Alert" $ \o ->
    Alert
      <$> o A..: "id"
      <*> o A..: "region_code"
      <*> o A..: "region"
      <*> o A..: "uf"
      <*> o A..: "lat"
      <*> o A..: "lon"
      <*> o A..: "level"
      <*> o A..: "level_label"
      <*> o A..: "risks"

instance A.ToJSON Bulletin where
  toJSON b =
    A.object
      [ "date" .= b.date,
        "published_at" .= b.publishedAt,
        "url" .= b.url,
        "title" .= b.title
      ]

instance A.FromJSON Bulletin where
  parseJSON = A.withObject "Bulletin" $ \o ->
    Bulletin
      <$> o A..: "date"
      <*> o A..:? "published_at"
      <*> o A..: "url"
      <*> o A..: "title"

instance A.ToJSON Source where
  toJSON s =
    A.object
      [ "name" .= s.name,
        "full_name" .= s.fullName,
        "url" .= s.url,
        "licence" .= s.licence,
        "licence_url" .= s.licenceUrl
      ]

instance A.FromJSON Source where
  parseJSON = A.withObject "Source" $ \o ->
    Source
      <$> o A..: "name"
      <*> o A..: "full_name"
      <*> o A..: "url"
      <*> o A..: "licence"
      <*> o A..: "licence_url"

instance A.ToJSON AlertsDoc where
  toJSON d =
    A.object
      [ "schema_version" .= d.schemaVersion,
        "generated_at" .= d.generatedAt,
        "bulletin" .= d.bulletin,
        "source" .= d.source,
        "alerts" .= d.alerts
      ]

instance A.FromJSON AlertsDoc where
  parseJSON = A.withObject "AlertsDoc" $ \o ->
    AlertsDoc
      <$> o A..: "schema_version"
      <*> o A..: "generated_at"
      <*> o A..: "bulletin"
      <*> o A..: "source"
      <*> o A..: "alerts"

-- HTML -------------------------------------------------------------------------------------

between :: Text -> Text -> Text -> Maybe Text
between open close html =
  case T.breakOn open html of
    (_, rest) | T.null rest -> Nothing
    (_, rest) ->
      let afterOpen = T.drop 1 (T.dropWhile (/= '>') rest)
          (body, after) = T.breakOn close afterOpen
       in if T.null after then Nothing else Just body

dropTag :: Text -> Text
dropTag t =
  let after = T.drop 1 (T.dropWhile (/= '>') t)
   in if T.null after then "" else after

stripTags :: Text -> Text
stripTags t = case T.breakOn "<" t of
  (before, rest) | T.null rest -> before
  (before, rest) -> before <> " " <> stripTags (dropTag rest)

decodeEntities :: Text -> Text
decodeEntities =
  T.replace "&nbsp;" " "
    . T.replace "&#39;" "'"
    . T.replace "&quot;" "\""
    . T.replace "&gt;" ">"
    . T.replace "&lt;" "<"
    . T.replace "&amp;" "&"

normalizeText :: Text -> Text
normalizeText = T.unwords . T.words . decodeEntities . stripTags

articleText :: Text -> Text
articleText html =
  normalizeText (fromMaybe html (between "<article" "</article>" html))

titleText :: Text -> Text
titleText html =
  case between "<title>" "</title>" html of
    Nothing -> ""
    Just body -> T.strip (fst (T.breakOn " — " (normalizeText body)))

publishedText :: Text -> Maybe Text
publishedText text =
  case T.breakOn "Publicado em " text of
    (_, rest) | T.null rest -> Nothing
    (_, rest) -> parseStamp (T.take 17 (T.drop (T.length "Publicado em ") rest))
  where
    parseStamp stamp = case T.words stamp of
      [day, time] -> case (T.splitOn "/" day, T.splitOn "h" time) of
        ([dd, mm, yyyy], [hh, mi]) ->
          Just (yyyy <> "-" <> pad2 mm <> "-" <> pad2 dd <> "T" <> pad2 hh <> ":" <> pad2 mi <> ":00-03:00")
        _ -> Nothing
      _ -> Nothing
    pad2 value = if T.length value == 1 then "0" <> value else value

removeFigureNotes :: Text -> Text
removeFigureNotes t =
  case T.breakOn "(Figura" t of
    (_, rest) | T.null rest -> t
    (before, rest) ->
      let after = T.drop 1 rest
          (_, afterClose) = T.breakOn ")" after
          tailText = T.drop 1 afterClose
       in if T.null afterClose then before else before <> " " <> removeFigureNotes tailText

cutAt :: [Text] -> Text -> Text
cutAt markers t =
  let found = [i | marker <- markers, let (before, rest) = T.breakOn marker t, not (T.null rest), let i = T.length before]
   in case found of
        [] -> t
        xs -> T.take (minimum xs) t

-- | `(MG) (Figura 2 - em laranja)` after the last UF must not stop the region parser: the figure
-- note is dropped first.
regionGroups :: Text -> [(Text, Text)]
regionGroups t = case T.breakOn "(" t of
  (_, rest) | T.null rest -> []
  (before, rest) ->
    let inside = T.takeWhile (/= ')') (T.drop 1 rest)
        after = T.drop 1 (T.dropWhile (/= ')') (T.drop 1 rest))
        cleaned = T.strip (T.dropWhile (\c -> c == ',' || isSpace c) before)
        cleaned' = fromMaybe cleaned (T.stripPrefix "e " cleaned)
     in if T.length inside == 2 && T.all isUpper inside
          then (map (,inside) (splitNames cleaned')) ++ regionGroups after
          else regionGroups after
  where
    splitNames names =
      [ T.strip name
      | part <- T.splitOn "," names,
        name <- T.splitOn " e " part,
        not (T.null (T.strip name))
      ]

parseRisk :: Text -> Maybe Risk
parseRisk chunk = do
  let levelWord = T.takeWhile isUpper chunk
  level <- levelOf levelWord
  let rest0 = T.stripStart (T.drop (T.length levelWord) chunk)
      rest1 = fromMaybe rest0 (T.stripPrefix "a possibilidade de ocorrência de eventos " rest0)
      (kindPhrase, rest2) = T.breakOn " n" rest1
      (_, rest3) = T.breakOn "Intermediári" rest2
      (_, rest4) = T.breakOn " de " rest3
      regionsAndReason = removeFigureNotes (T.drop 4 rest4)
      listText = cutAt [", devido", ". Figura", ". Atenção", ". Gostaria"] regionsAndReason
      regionList = regionGroups listText
      full = "Considera-se " <> cutAt ["Figura ", "Risco Hidrológico", "Risco Geológico", "Atenção", "Gostaria de contribuir"] (removeFigureNotes chunk)
      text = tidy (T.unwords (T.words (T.dropWhileEnd (\c -> c == '(' || isSpace c) full)))
  if null regionList
    then Nothing
    else Just (Risk (kindOfPhrase kindPhrase) level (labelOf level) text)

-- | The region list a risk names, with its UF.
riskRegions :: Text -> [(Text, Text)]
riskRegions chunk =
  let levelWord = T.takeWhile isUpper chunk
      rest0 = T.stripStart (T.drop (T.length levelWord) chunk)
      rest1 = fromMaybe rest0 (T.stripPrefix "a possibilidade de ocorrência de eventos " rest0)
      (_, rest2) = T.breakOn " n" rest1
      (_, rest3) = T.breakOn "Intermediári" rest2
      (_, rest4) = T.breakOn " de " rest3
      regionsAndReason = removeFigureNotes (T.drop 4 rest4)
      listText = cutAt [", devido", ". Figura", ". Atenção", ". Gostaria"] regionsAndReason
   in regionGroups listText

normalize :: Text -> Text
normalize =
  T.unwords
    . T.words
    . T.filter (\c -> isAsciiLower c || isDigit c || c == '-' || c == ' ')
    . squeezeDashes
    . T.toLower
    . T.map foldChar

foldChar :: Char -> Char
foldChar c = case c of
  'á' -> 'a'
  'à' -> 'a'
  'â' -> 'a'
  'ã' -> 'a'
  'ä' -> 'a'
  'é' -> 'e'
  'è' -> 'e'
  'ê' -> 'e'
  'ë' -> 'e'
  'í' -> 'i'
  'ì' -> 'i'
  'î' -> 'i'
  'ï' -> 'i'
  'ó' -> 'o'
  'ò' -> 'o'
  'ô' -> 'o'
  'õ' -> 'o'
  'ö' -> 'o'
  'ú' -> 'u'
  'ù' -> 'u'
  'û' -> 'u'
  'ü' -> 'u'
  'ç' -> 'c'
  _ -> toLower c

squeezeDashes :: Text -> Text
squeezeDashes = T.replace " - " "-" . T.replace " -" "-" . T.replace "- " "-" . T.replace "–" "-" . T.replace "—" "-"

findRegion :: [Region] -> (Text, Text) -> Maybe Region
findRegion regions (name', uf') =
  let key = normalize name'
      exact = [r | r <- regions, r.uf == uf', normalize r.name == key]
      prefix = [r | r <- regions, r.uf == uf', normalize r.name `T.isPrefixOf` key || key `T.isPrefixOf` normalize r.name]
   in case exact of
        r : _ -> Just r
        [] -> case prefix of
          [r] -> Just r
          _ -> Nothing

addRisk :: M.Map Text Alert -> Region -> Risk -> M.Map Text Alert
addRisk found r risk =
  case M.lookup r.code found of
    Nothing -> M.insert r.code (Alert r.code r.code r.name r.uf r.lat r.lon risk.level risk.levelLabel [risk]) found
    Just a ->
      let same = [r | r <- a.risks, r.kind == risk.kind]
          risks' = case same of
            [old] | rank risk.level > rank old.level -> map (\r -> if r.kind == risk.kind then risk else r) a.risks
            [] -> a.risks ++ [risk]
            _ -> a.risks
          best = if rank risk.level > rank a.level then (risk.level, risk.levelLabel) else (a.level, a.levelLabel)
       in M.insert r.code a {level = fst best, levelLabel = snd best, risks = risks'} found

-- | The alert points of one bulletin, from the HTML page and the region table.
parseBulletin :: Text -> URL -> [Region] -> Text -> Either Text AlertsDoc
parseBulletin page pageUrl regions generated =
  case parseBulletinDate pageUrl of
    Nothing -> Left ("not a CEMADEN bulletin URL: " <> T.pack pageUrl)
    Just day ->
      let text = articleText page
          chunks = drop 1 (T.splitOn "Considera-se " text)
          found =
            foldl'
              ( \acc chunk ->
                  case parseRisk chunk of
                    Nothing -> acc
                    Just risk ->
                      foldl'
                        ( \m (name', uf') -> case findRegion regions (name', uf') of
                            Nothing -> m
                            Just r -> addRisk m r risk
                        )
                        acc
                        (riskRegions chunk)
              )
              M.empty
              chunks
          alerts' =
            sortOn (\a -> (negate (rank a.level), a.uf, a.region)) (M.elems found)
          bulletin' =
            Bulletin
              (T.pack (formatTime defaultTimeLocale "%Y-%m-%d" day))
              (publishedText text)
              (T.pack pageUrl)
              (titleText page)
       in if null alerts' && not (null chunks)
            then Left "the bulletin names regions, but none is in the centroid table"
            else Right (AlertsDoc 1 generated bulletin' cemaden alerts')

parseBulletinDate :: URL -> Maybe Day
parseBulletinDate pageUrl =
  let segment = last (T.splitOn "/" (T.pack pageUrl))
      (datePart, _) = T.breakOn "-previsao-de-riscos-geo-hidrologicos" segment
   in case T.splitOn "-" datePart of
        [dd, mm, yyyy] -> do
          d <- readMaybe (T.unpack dd)
          m <- readMaybe (T.unpack mm)
          y <- readMaybe (T.unpack yyyy)
          if m >= 1 && m <= 12 && d >= 1 && d <= 31 then Just (fromGregorian y m d) else Nothing
        _ -> Nothing

-- Network ----------------------------------------------------------------------------------

manager :: IO H.Manager
manager = newTlsManagerWith (H.managerSetProxy H.noProxy tlsManagerSettings)

fetch :: H.Manager -> URL -> IO (Either Text Text)
fetch mgr url = do
  request <- H.parseRequest url
  let request' = request {H.requestHeaders = (hUserAgent, "Mozilla/5.0 (compatible; marola.dev alerts; +https://marola.dev/)") : H.requestHeaders request}
  response <- H.httpLbs request' mgr
  let code = statusCode (H.responseStatus response)
  pure $
    if code == 200
      then Right (TE.decodeUtf8With lenientDecode (BL.toStrict (H.responseBody response)))
      else Left ("HTTP " <> T.pack (show code) <> " " <> T.pack url)

bulletinUrls :: Text -> [URL]
bulletinUrls page =
  let base = "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos/"
   in [ T.unpack (base <> T.takeWhile (/= '"') rest)
      | rest <- drop 1 (T.splitOn base page)
      ]

urlForDate :: Text -> Day -> Maybe URL
urlForDate page day =
  case filter (\u -> parseBulletinDate u == Just day) (bulletinUrls page) of
    [] -> Nothing
    us -> Just (maximum us)

latestUrl :: Text -> Day -> Maybe URL
latestUrl page today =
  let urls = mapMaybe (\u -> (,) <$> parseBulletinDate u <*> Just u) (bulletinUrls page)
      candidates = filter (\(day, _) -> day <= today) urls
   in case candidates of
        [] -> Nothing
        _ ->
          let newest = maximum (map fst candidates)
           in Just (snd (maximum (filter ((== newest) . fst) candidates)))

-- CLI --------------------------------------------------------------------------------------

usage :: String
usage =
  unlines
    [ "usage: marola-tools alerts [--out FILE] [--date YYYY-MM-DD] [--from-file FILE] [--now ISO]",
      "       marola-tools alerts --check",
      "       marola-tools alerts --self-test"
    ]

main :: [String] -> IO ()
main args = case args of
  ["--self-test"] -> selfTest >>= \ok -> unless ok exitFailure
  ["--check"] -> check
  _ -> run args

data Options = Options {optOut :: FilePath, optDate :: Maybe Day, optFile :: Maybe FilePath, optNow :: Maybe Text}

defaults :: Options
defaults = Options "site/alerts/latest.json" Nothing Nothing Nothing

parseOptions :: [String] -> Either String Options
parseOptions = go defaults
  where
    go opts = \case
      [] -> Right opts
      "--out" : value : rest -> go opts {optOut = value} rest
      "--date" : value : rest -> case parseTimeM True defaultTimeLocale "%Y-%m-%d" value of
        Nothing -> Left ("bad --date: " <> value)
        Just day -> go opts {optDate = Just day} rest
      "--from-file" : value : rest -> go opts {optFile = Just value} rest
      "--now" : value : rest -> go opts {optNow = Just (T.pack value)} rest
      other -> Left ("unknown argument: " <> unwords other)

stamp :: UTCTime -> Text
stamp utc =
  let zoned = utcToZonedTime (hoursToTimeZone (-3)) utc
   in T.pack (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S" zoned <> "-03:00")

today :: UTCTime -> Day
today utc = localDay (zonedTimeToLocalTime (utcToZonedTime (hoursToTimeZone (-3)) utc))

run :: [String] -> IO ()
run args = case parseOptions args of
  Left message -> TIO.putStrLn (T.pack message) >> TIO.putStrLn (T.pack usage) >> exitFailure
  Right opts -> do
    now <- getCurrentTime
    regions <- loadRegions
    case regions of
      Left message -> TIO.putStrLn message >> exitFailure
      Right table -> do
        let generated = fromMaybe (stamp now) opts.optNow
        result <- case opts.optFile of
          Just file -> do
            page <- TIO.readFile file
            case findBulletinUrl page of
              Nothing -> pure (Left "no CEMADEN bulletin URL in the file")
              Just url -> pure (parseBulletin page url table generated)
          Nothing -> do
            mgr <- manager
            case opts.optDate of
              Just day -> do
                index <- fetch mgr "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos"
                case index >>= \page -> maybe (Left "no bulletin for that day") Right (urlForDate page day) of
                  Left message -> pure (Left message)
                  Right url -> fetch mgr url >>= \page -> pure (page >>= \html -> parseBulletin html url table generated)
              Nothing -> do
                index <- fetch mgr "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos"
                case index >>= \page -> maybe (Left "no bulletin on or before today") Right (latestUrl page (today now)) of
                  Left message -> pure (Left message)
                  Right url -> fetch mgr url >>= \page -> pure (page >>= \html -> parseBulletin html url table generated)
        case result of
          Left message -> TIO.putStrLn ("alerts: " <> message) >> exitFailure
          Right doc -> do
            BL.writeFile opts.optOut (A.encode doc)
            TIO.putStrLn ("alerts: wrote " <> T.pack opts.optOut <> " (" <> T.pack (show (length doc.alerts)) <> " points, " <> doc.bulletin.date <> ")")

findBulletinUrl :: Text -> Maybe URL
findBulletinUrl page =
  let urls = bulletinUrls page
      valid = filter (\u -> parseBulletinDate u /= Nothing) urls
   in case valid of
        u : _ -> Just u
        [] -> Nothing

loadRegions :: IO (Either Text [Region])
loadRegions = do
  exists <- doesFileExist "site/alerts/regions.json"
  if not exists
    then pure (Left "site/alerts/regions.json is missing")
    else do
      bytes <- BL.readFile "site/alerts/regions.json"
      pure $
        case A.eitherDecode bytes of
          Left message -> Left (T.pack message)
          Right regions -> Right regions

check :: IO ()
check = do
  exists <- doesFileExist "site/alerts/latest.json"
  if not exists
    then TIO.putStrLn "alerts: site/alerts/latest.json is missing" >> exitFailure
    else do
      bytes <- BL.readFile "site/alerts/latest.json"
      case A.eitherDecode bytes :: Either String AlertsDoc of
        Left message -> TIO.putStrLn ("alerts: " <> T.pack message) >> exitFailure
        Right doc ->
          if doc.schemaVersion /= 1 || T.null doc.bulletin.date || T.null doc.source.name
            then TIO.putStrLn "alerts: the snapshot has no schema 1, no bulletin date or no source" >> exitFailure
            else TIO.putStrLn ("alerts: ok (" <> T.pack (show (length doc.alerts)) <> " points, " <> doc.bulletin.date <> ")")

selfTest :: IO Bool
selfTest = do
  let regions =
        [ Region "3106" "Juíz de Fora" "MG" (-20.9981) (-42.8103),
          Region "4304" "Uruguaiana" "RS" (-29.8823) (-55.9159)
        ]
      page =
        "<html><head><title>30/11/2026 - Previsão de Riscos Geo-Hidrológicos — CEMADEN</title></head><body><article><p>Publicado em 30/11/2026 03h26</p><h2>Risco Hidrológico</h2><p>Considera-se ALTA a possibilidade de ocorrência de eventos hidrológicos na Região Geográfica Intermediária de Juiz de Fora (MG), devido à cheia observada.</p><p>Considera-se MODERADA a possibilidade de ocorrência de eventos hidrológicos na Região Geográfica Intermediária de Uruguaiana (RS), devido à onda de cheia.</p><h2>Risco Geológico</h2><p>Considera-se ALTA a possibilidade de ocorrência de eventos de movimentos de massa na Região Geográfica Intermediária de Juiz de Fora (MG) (Figura 2 - em laranja), devido ao acumulado.</p></article></body></html>"
      url = "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos/30-11-2026-previsao-de-riscos-geo-hidrologicos-1"
      result = parseBulletin page url regions "2026-11-30T12:00:00-03:00"
      labels = case result of
        Left _ -> []
        Right doc -> [(a.region, a.levelLabel, length a.risks) | a <- doc.alerts]
      roundTrip = case result of
        Left _ -> False
        Right doc -> case A.eitherDecode (A.encode doc) :: Either String AlertsDoc of
          Left _ -> False
          Right again -> again.alerts == doc.alerts
  let emptyPage =
        "<html><head><title>01/12/2026 - Previsão de Riscos Geo-Hidrológicos</title></head><body><article><p>Publicado em 01/12/2026 03h20</p><p>Não há previsão de riscos geo-hidrológicos para as regiões monitoradas.</p></article></body></html>"
      emptyUrl = "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos/01-12-2026-previsao-de-riscos-geo-hidrologicos-1"
      emptyResult = parseBulletin emptyPage emptyUrl regions "2026-12-01T12:00:00-03:00"
      emptyOk = case emptyResult of
        Right doc -> null doc.alerts
        Left _ -> False
  let ok =
        case result of
          Left _ -> False
          Right doc ->
            doc.bulletin.date == "2026-11-30"
              && doc.bulletin.publishedAt == Just "2026-11-30T03:26:00-03:00"
              && labels == [("Juíz de Fora", "ALTA", 2), ("Uruguaiana", "MODERADA", 1)]
              && all (not . T.isInfixOf "Figura" . text) (concatMap risks doc.alerts)
              && roundTrip
  when (not ok || not emptyOk) (TIO.putStrLn (T.pack (show result)))
  pure ok
