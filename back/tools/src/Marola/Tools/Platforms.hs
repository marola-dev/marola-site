-- | The ANP open data registry of operating offshore petroleum platforms and FPSOs (PLATFORMS.md).
--
-- Reads the ANP/SDP CSV (`dados-abertos-plataformas-operacao.csv`) and the portal page's update
-- date, validates coordinates and unique IDs, and writes the snapshot @site/platforms/latest.json@.
module Marola.Tools.Platforms
  ( Kind (..),
    Platform (..),
    PlatformsDoc (..),
    Registry (..),
    Source (..),
    kindOf,
    main,
    parseCsv,
    parseUpdatedDate,
    selfTest,
    slugOf,
  )
where

import Control.Monad (unless, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAlphaNum, isDigit, toLower)
import Data.List (sortOn)
import Data.Maybe (fromMaybe)
import Data.Set qualified as S
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.IO qualified as TIO
import Data.Time
  ( UTCTime,
    defaultTimeLocale,
    formatTime,
    getCurrentTime,
    hoursToTimeZone,
    utcToZonedTime,
  )
import Network.HTTP.Client qualified as H
import Network.HTTP.Client.TLS (newTlsManagerWith, tlsManagerSettings)
import Network.HTTP.Types (statusCode)
import Network.HTTP.Types.Header (hUserAgent)
import System.Directory (doesFileExist)
import System.Exit (exitFailure)
import Text.Read (readMaybe)

anpPageUrl :: Text
anpPageUrl = "https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/fase-de-desenvolvimento-e-producao"

anpCsvUrl :: Text
anpCsvUrl = "https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/arquivos/arquivos-fase-de-desenvolvimento-e-producao/lpo/dados-abertos-plataformas-operacao.csv"

data Kind = Fixed | Fpso | SemiSub | Tlp | Other
  deriving (Eq, Ord, Show)

data Platform = Platform
  { id :: Text,
    code :: Text,
    name :: Text,
    kind :: Kind,
    classification :: Text,
    basin :: Text,
    fields :: Text,
    operator :: Text,
    waterDepthM :: Maybe Int,
    offloading :: Text,
    startYear :: Maybe Int,
    lat :: Double,
    lon :: Double,
    oilCapacityBpd :: Maybe Double,
    gasCapacityKm3d :: Maybe Double
  }
  deriving (Eq, Show)

data Registry = Registry
  { updatedAt :: Maybe Text,
    csvUrl :: Text,
    pageUrl :: Text,
    datum :: Text
  }
  deriving (Eq, Show)

data Source = Source
  { name :: Text,
    fullName :: Text,
    url :: Text,
    licence :: Text,
    licenceUrl :: Text
  }
  deriving (Eq, Show)

data PlatformsDoc = PlatformsDoc
  { schemaVersion :: Int,
    generatedAt :: Text,
    registry :: Registry,
    source :: Source,
    platforms :: [Platform]
  }
  deriving (Eq, Show)

anpSource :: Source
anpSource =
  Source
    "ANP"
    "Agência Nacional do Petróleo, Gás Natural e Biocombustíveis"
    anpPageUrl
    "CC BY-ND 3.0"
    "https://creativecommons.org/licenses/by-nd/3.0/br/"

kindOf :: Text -> Kind
kindOf raw =
  let lower = T.toLower raw
   in if "fpso" `T.isInfixOf` lower
        then Fpso
        else
          if "fixa" `T.isInfixOf` lower
            then Fixed
            else
              if "semissubmers" `T.isInfixOf` lower || " - ss" `T.isSuffixOf` lower
                then SemiSub
                else
                  if "tension leg" `T.isInfixOf` lower || " - tlp" `T.isSuffixOf` lower
                    then Tlp
                    else Other

slugOf :: Text -> Text
slugOf =
  T.intercalate "-"
    . filter (not . T.null)
    . T.split (not . isAsciiAlphaNum)
    . T.map toLower
  where
    isAsciiAlphaNum c = isAlphaNum c && c <= 'z'

-- JSON ---------------------------------------------------------------------------------------

instance A.ToJSON Kind where
  toJSON Fixed = A.String "fixed"
  toJSON Fpso = A.String "fpso"
  toJSON SemiSub = A.String "semi_sub"
  toJSON Tlp = A.String "tlp"
  toJSON Other = A.String "other"

instance A.FromJSON Kind where
  parseJSON = A.withText "kind" $ \case
    "fixed" -> pure Fixed
    "fpso" -> pure Fpso
    "semi_sub" -> pure SemiSub
    "tlp" -> pure Tlp
    "other" -> pure Other
    other -> fail ("unknown kind " <> T.unpack other)

instance A.ToJSON Platform where
  toJSON p =
    A.object
      [ "id" .= p.id,
        "code" .= p.code,
        "name" .= p.name,
        "kind" .= p.kind,
        "classification" .= p.classification,
        "basin" .= p.basin,
        "fields" .= p.fields,
        "operator" .= p.operator,
        "water_depth_m" .= p.waterDepthM,
        "offloading" .= p.offloading,
        "start_year" .= p.startYear,
        "lat" .= p.lat,
        "lon" .= p.lon,
        "oil_capacity_bpd" .= p.oilCapacityBpd,
        "gas_capacity_km3d" .= p.gasCapacityKm3d
      ]

instance A.FromJSON Platform where
  parseJSON = A.withObject "platform" $ \o ->
    Platform
      <$> o A..: "id"
      <*> o A..: "code"
      <*> o A..: "name"
      <*> o A..: "kind"
      <*> o A..: "classification"
      <*> o A..: "basin"
      <*> o A..: "fields"
      <*> o A..: "operator"
      <*> o A..: "water_depth_m"
      <*> o A..: "offloading"
      <*> o A..: "start_year"
      <*> o A..: "lat"
      <*> o A..: "lon"
      <*> o A..: "oil_capacity_bpd"
      <*> o A..: "gas_capacity_km3d"

instance A.ToJSON Registry where
  toJSON r =
    A.object
      [ "updated_at" .= r.updatedAt,
        "csv_url" .= r.csvUrl,
        "page_url" .= r.pageUrl,
        "datum" .= r.datum
      ]

instance A.FromJSON Registry where
  parseJSON = A.withObject "registry" $ \o ->
    Registry
      <$> o A..: "updated_at"
      <*> o A..: "csv_url"
      <*> o A..: "page_url"
      <*> o A..: "datum"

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
  parseJSON = A.withObject "source" $ \o ->
    Source
      <$> o A..: "name"
      <*> o A..: "full_name"
      <*> o A..: "url"
      <*> o A..: "licence"
      <*> o A..: "licence_url"

instance A.ToJSON PlatformsDoc where
  toJSON d =
    A.object
      [ "schema_version" .= d.schemaVersion,
        "generated_at" .= d.generatedAt,
        "registry" .= d.registry,
        "source" .= d.source,
        "platforms" .= d.platforms
      ]

instance A.FromJSON PlatformsDoc where
  parseJSON = A.withObject "platforms" $ \o ->
    PlatformsDoc
      <$> o A..: "schema_version"
      <*> o A..: "generated_at"
      <*> o A..: "registry"
      <*> o A..: "source"
      <*> o A..: "platforms"

-- CSV parser ---------------------------------------------------------------------------------

stripBom :: Text -> Text
stripBom t = fromMaybe t (T.stripPrefix "\xFEFF" t)

splitCsvRows :: Text -> Either Text [[Text]]
splitCsvRows input = go [] [] (T.replace "\r\n" "\n" (stripBom input))
  where
    go rows cur rest
      | T.null rest =
          let finalRows = if null cur then reverse rows else reverse (reverse cur : rows)
           in Right finalRows
      | otherwise = do
          (field, after) <- parseField rest
          case T.uncons after of
            Nothing -> Right (reverse (reverse (field : cur) : rows))
            Just (',', more) -> go rows (field : cur) more
            Just ('\n', more) -> go (reverse (field : cur) : rows) [] more
            Just (c, _) -> Left ("unexpected character after CSV field: " <> T.singleton c)

    parseField t = case T.uncons t of
      Just ('"', more) -> parseQuoted [] more
      _ ->
        let (chunk, after) = T.break (\c -> c == ',' || c == '\n') t
         in Right (chunk, after)

    parseQuoted acc t =
      let (chunk, after) = T.break (== '"') t
       in case T.uncons after of
            Nothing -> Left "unterminated quoted CSV field"
            Just ('"', more) -> case T.uncons more of
              Just ('"', more') -> parseQuoted ("\"" : chunk : acc) more'
              _ -> Right (T.concat (reverse (chunk : acc)), more)
            _ -> Left "unexpected CSV quote state"

parseDoubleBr :: Text -> Maybe Double
parseDoubleBr raw =
  let cleaned = T.replace "," "." (T.strip raw)
   in if T.null cleaned then Nothing else readMaybe (T.unpack cleaned)

parseIntOpt :: Text -> Either Text (Maybe Int)
parseIntOpt raw =
  let cleaned = T.strip raw
   in if T.null cleaned
        then Right Nothing
        else case readMaybe (T.unpack cleaned) of
          Just n -> Right (Just n)
          Nothing -> Left ("bad integer: " <> cleaned)

parseDoubleOpt :: Text -> Either Text (Maybe Double)
parseDoubleOpt raw =
  let cleaned = T.strip raw
   in if T.null cleaned
        then Right Nothing
        else case parseDoubleBr cleaned of
          Just n -> Right (Just n)
          Nothing -> Left ("bad number: " <> cleaned)

parseRow :: Int -> [Text] -> Either Text Platform
parseRow lineNo cols = case cols of
  [codeRaw, nameRaw, fieldsRaw, basinRaw, operatorRaw, classRaw, depthRaw, offloadRaw, yearRaw, latRaw, lonRaw, oilRaw, gasRaw] -> do
    let code = T.strip codeRaw
        name = T.strip nameRaw
        pid = slugOf code
        basin = T.strip basinRaw
        classification = T.strip classRaw
    when (T.null pid || T.null name) $ Left ("line " <> T.pack (show lineNo) <> ": empty code or name")
    depth <- parseIntOpt depthRaw
    year <- parseIntOpt yearRaw
    latVal <- maybe (Left ("line " <> T.pack (show lineNo) <> ": bad latitude " <> latRaw)) Right (parseDoubleBr latRaw)
    lonVal <- maybe (Left ("line " <> T.pack (show lineNo) <> ": bad longitude " <> lonRaw)) Right (parseDoubleBr lonRaw)
    unless (latVal >= -40 && latVal <= 10 && lonVal >= -60 && lonVal <= -25) $
      Left ("line " <> T.pack (show lineNo) <> ": coordinates outside Brazil offshore bounds")
    oil <- parseDoubleOpt oilRaw
    gas <- parseDoubleOpt gasRaw
    pure
      Platform
        { id = pid,
          code = code,
          name = name,
          kind = kindOf classification,
          classification = classification,
          basin = basin,
          fields = T.strip fieldsRaw,
          operator = T.strip operatorRaw,
          waterDepthM = depth,
          offloading = T.strip offloadRaw,
          startYear = year,
          lat = latVal,
          lon = lonVal,
          oilCapacityBpd = oil,
          gasCapacityKm3d = gas
        }
  _ -> Left ("line " <> T.pack (show lineNo) <> ": expected 13 columns, got " <> T.pack (show (length cols)))

ensureUnique :: [Platform] -> Either Text [Platform]
ensureUnique ps = go S.empty ps
  where
    go _ [] = Right ps
    go seen (p : rest)
      | S.member p.id seen = Left ("duplicate platform id: " <> p.id)
      | otherwise = go (S.insert p.id seen) rest

parseCsv :: Text -> Maybe Text -> Text -> Either Text PlatformsDoc
parseCsv body updated generated = do
  rows <- splitCsvRows body
  let nonEmpty = filter (not . all (T.null . T.strip)) rows
  case nonEmpty of
    [] -> Left "empty CSV"
    _header : dataRows -> do
      parsed <- zipWithM parseRow [2 ..] dataRows
      unique <- ensureUnique parsed
      when (null unique) $ Left "CSV has no platform rows"
      let sorted = sortOn (\p -> (p.basin, p.name)) unique
      pure
        PlatformsDoc
          { schemaVersion = 1,
            generatedAt = generated,
            registry = Registry updated anpCsvUrl anpPageUrl "SIRGAS2000",
            source = anpSource,
            platforms = sorted
          }
  where
    zipWithM _ [] _ = Right []
    zipWithM _ _ [] = Right []
    zipWithM f (x : xs) (y : ys) = (:) <$> f x y <*> zipWithM f xs ys

-- Portal date extraction ---------------------------------------------------------------------

-- | Reads `(atualizado em D/M/YYYY)` beside the platforms CSV link on ANP's open data page.
parseUpdatedDate :: Text -> Maybe Text
parseUpdatedDate html =
  case T.splitOn "dados-abertos-plataformas-operacao.csv" html of
    _ : after : _ ->
      let snippet = T.take 300 after
       in case T.splitOn "atualizado em " (T.toLower snippet) of
            _ : rest : _ ->
              let token = T.takeWhile (\c -> isDigit c || c == '/') rest
               in case T.splitOn "/" token of
                    [d, m, y]
                      | T.length y == 4 && all (T.all isDigit) [d, m, y] ->
                          Just (y <> "-" <> pad2 m <> "-" <> pad2 d)
                    _ -> Nothing
            _ -> Nothing
    _ -> Nothing
  where
    pad2 t = if T.length t == 1 then "0" <> t else t

-- HTTP ---------------------------------------------------------------------------------------

fetch :: H.Manager -> Text -> IO (Either Text Text)
fetch mgr url = do
  req0 <- H.parseRequest (T.unpack url)
  let req = req0 {H.requestHeaders = (hUserAgent, "marola-site/platforms") : H.requestHeaders req0}
  res <- H.httpLbs req mgr
  let code = statusCode (H.responseStatus res)
  if code >= 200 && code < 300
    then pure (Right (TE.decodeUtf8With lenientDecode (BL.toStrict (H.responseBody res))))
    else pure (Left ("HTTP " <> T.pack (show code) <> " for " <> url))

-- CLI ----------------------------------------------------------------------------------------

usage :: String
usage =
  unlines
    [ "usage: marola-tools platforms [--out FILE] [--from-csv FILE] [--updated YYYY-MM-DD] [--now ISO]",
      "       marola-tools platforms --check",
      "       marola-tools platforms --self-test"
    ]

main :: [String] -> IO ()
main args = case args of
  ["--self-test"] -> selfTest >>= \ok -> unless ok exitFailure
  ["--check"] -> check
  _ -> run args

data Options = Options
  { optOut :: FilePath,
    optCsv :: Maybe FilePath,
    optUpdated :: Maybe Text,
    optNow :: Maybe Text
  }

defaults :: Options
defaults = Options "site/platforms/latest.json" Nothing Nothing Nothing

parseOptions :: [String] -> Either String Options
parseOptions = go defaults
  where
    go opts = \case
      [] -> Right opts
      "--out" : value : rest -> go opts {optOut = value} rest
      "--from-csv" : value : rest -> go opts {optCsv = Just value} rest
      "--updated" : value : rest -> go opts {optUpdated = Just (T.pack value)} rest
      "--now" : value : rest -> go opts {optNow = Just (T.pack value)} rest
      other -> Left ("unknown argument: " <> unwords other)

stamp :: UTCTime -> Text
stamp utc =
  let zoned = utcToZonedTime (hoursToTimeZone (-3)) utc
   in T.pack (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S" zoned <> "-03:00")

run :: [String] -> IO ()
run args = case parseOptions args of
  Left message -> TIO.putStrLn (T.pack message) >> TIO.putStrLn (T.pack usage) >> exitFailure
  Right opts -> do
    now <- getCurrentTime
    let generated = fromMaybe (stamp now) opts.optNow
    fetched <- case opts.optCsv of
      Just path -> do
        body <- TIO.readFile path
        pure (Right (body, opts.optUpdated))
      Nothing -> do
        mgr <- newTlsManagerWith tlsManagerSettings
        csvRes <- fetch mgr anpCsvUrl
        pageRes <- fetch mgr anpPageUrl
        let updated = case opts.optUpdated of
              Just u -> Just u
              Nothing -> either (const Nothing) parseUpdatedDate pageRes
        pure (fmap (,updated) csvRes)
    case fetched >>= \(csvBody, updated) -> parseCsv csvBody updated generated of
      Left message -> TIO.putStrLn ("platforms: " <> message) >> exitFailure
      Right doc -> do
        BL.writeFile opts.optOut (A.encode doc)
        TIO.putStrLn
          ( "platforms: wrote "
              <> T.pack opts.optOut
              <> " ("
              <> T.pack (show (length doc.platforms))
              <> " units"
              <> maybe "" (", updated " <>) doc.registry.updatedAt
              <> ")"
          )

checkFile :: FilePath -> IO Bool
checkFile path = do
  exists <- doesFileExist path
  if not exists
    then TIO.putStrLn ("platforms: " <> T.pack path <> " is missing") >> pure False
    else do
      bytes <- BL.readFile path
      case A.eitherDecode bytes :: Either String PlatformsDoc of
        Left message -> TIO.putStrLn ("platforms: " <> T.pack path <> ": " <> T.pack message) >> pure False
        Right doc ->
          let uniqueOk = either (const False) (const True) (ensureUnique doc.platforms)
              coordsOk = all (\p -> p.lat >= -40 && p.lat <= 10 && p.lon >= -60 && p.lon <= -25) doc.platforms
              valid = doc.schemaVersion == 1 && not (null doc.platforms) && doc.source.name == "ANP" && uniqueOk && coordsOk
           in if not valid
                then TIO.putStrLn ("platforms: " <> T.pack path <> " failed validation") >> pure False
                else do
                  TIO.putStrLn ("platforms: " <> T.pack path <> " ok (" <> T.pack (show (length doc.platforms)) <> " units)")
                  pure True

check :: IO ()
check = do
  a <- checkFile "site/platforms/latest.json"
  b <- checkFile "site/fixtures/platforms.json"
  unless (a && b) exitFailure

selfTest :: IO Bool
selfTest = do
  let sampleCsv =
        T.unlines
          [ "\xFEFF[SIGLA DA INSTALAÇÃO],[NOME DA INSTALAÇÃO],[CAMPOS],[BACIA],[OPERADOR],[CLASSIFICAÇÃO],[LÂMINA D'ÁGUA (m)],[SISTEMA DE ESCOAMENTO],[ANO DE INÍCIO DE OPERAÇÃO],[LATITUDE],[LONGITUDE],[CAPACIDADE DE PRODUÇÃO DE PETRÓLEO (bbl/d)],[CAPACIDADE DE PRODUÇÃO DE GÁS NATURAL (Mil m³/d)]",
            "FPADG,FPSO ALEXANDRE DE GUSMÃO,AnC_MERO / MERO,Santos,PETRÓLEO BRASILEIRO S.A. - PETROBRAS,Floating Production Storage Offloading - FPSO,1890,Navio Aliviador,2025,\"-24,55964917\",\"-42,18826083\",225000,15000",
            "PCE-1,PLATAFORMA DE ENCHOVA,BONITO / ENCHOVA,Campos,TRIDENT ENERGY DO BRASIL LTDA.,Plataforma Fixa - Jaqueta,116,Duto,1983,\"-22,70836167\",\"-40,69321500\",,",
            "P-25,PETROBRAS 25,ALBACORA,Campos,PETRÓLEO BRASILEIRO S.A. - PETROBRAS,Semissubmersível - SS,570,Duto,1996,\"-22,10946389\",\"-39,91692611\",120768,3250",
            "3R-2,PLATAFORMA 3R-2,PAPA-TERRA,Campos,3R PETROLEUM OFFSHORE S.A.,Tension Leg Platform - TLP,1185,Duto,2014,\"-23,51603889\",\"-41,06129250\",,"
          ]
      sampleHtml = "<a href=\".../lpo/dados-abertos-plataformas-operacao.csv\">Dados Abertos</a> <span class=\"discreet\">(atualizado em 2/12/2026)</span>"
      parsedDate = parseUpdatedDate sampleHtml
      result = parseCsv sampleCsv parsedDate "2026-12-04T23:25:00-03:00"
      roundTrip = case result of
        Left _ -> False
        Right doc -> A.eitherDecode (A.encode doc) == Right doc
      ok = case result of
        Left _ -> False
        Right doc ->
          parsedDate == Just "2026-12-02"
            && doc.registry.updatedAt == Just "2026-12-02"
            && map (\p -> (p.id, p.kind)) doc.platforms
              == [("p-25", SemiSub), ("3r-2", Tlp), ("pce-1", Fixed), ("fpadg", Fpso)]
            && roundTrip
  when (not ok) (TIO.putStrLn (T.pack (show result)))
  pure ok
