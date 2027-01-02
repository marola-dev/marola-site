-- | Record the completed artifacts for each forecast model in an MLflow experiment.
module Marola.Tools.WaveTrack (main, syncMain, syncGlobalMain, importMain, publishMain) where

import Codec.Compression.GZip qualified as GZip
import Control.Exception (bracket, finally)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson qualified as A
import Data.Aeson.Types (Pair, Parser, parseEither)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAlphaNum, isAscii)
import Data.List (nub, sortOn)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Data.Text.IO qualified as TIO
import Data.Text.Read (decimal)
import Data.Time (UTCTime, defaultTimeLocale, formatTime, parseTimeM)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Database.PostgreSQL.Simple qualified as PG
import Database.PostgreSQL.Simple.Types (Binary (..), Only (..))
import Marola.Tools.Client qualified as C
import Network.HTTP.Client qualified as H
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, renameDirectory, renameFile)
import System.Exit (die)
import System.FilePath (splitDirectories, takeDirectory, takeFileName, (</>))
import System.IO.Temp (withTempDirectory)
import System.Process (callProcess)

data Model = Model {name :: Text, arm :: Text, indexPath :: Text}

data Cycle = Cycle {initTime :: Text, models :: [Model], scoresPath :: Maybe Text}

data Index = Index {initTime :: Text, model :: Text, arm :: Text, source :: Text, grid :: A.Value, forcing :: A.Value, steps :: [Step]}

data Step = Step {file :: Text, validTime :: Text, lead :: Int}

parseCycle :: A.Value -> Parser Cycle
parseCycle = A.withObject "wave manifest" $ \o -> do
  entries <- o A..: "models"
  Cycle <$> o A..: "run_init" <*> traverse parseModel entries <*> o A..:? "scores"
  where
    parseModel = A.withObject "model" $ \o ->
      Model <$> o A..: "model" <*> o A..: "arm" <*> o A..: "index"

parseIndex :: A.Value -> Parser Index
parseIndex = A.withObject "wave index" $ \o -> do
  entries <- o A..: "steps"
  Index
    <$> o A..: "run_init"
    <*> o A..: "model"
    <*> o A..: "arm"
    <*> o A..: "source"
    <*> o A..: "grid"
    <*> o A..: "forcing"
    <*> traverse (A.withObject "step" (\step -> Step <$> step A..: "file" <*> step A..: "valid_time" <*> step A..: "lead_h")) entries

decode :: (A.Value -> Parser a) -> BL.ByteString -> IO a
decode parser = either (die . ("wave-track: " <>)) pure . (>>= parseEither parser) . A.eitherDecode

safePart :: Text -> Bool
safePart part =
  not (T.null part)
    && part /= "."
    && part /= ".."
    && T.all (\c -> isAscii c && (isAlphaNum c || c `elem` ("-._" :: String))) part

readArtifact :: FilePath -> Text -> IO BL.ByteString
readArtifact root path = do
  let segments = T.splitOn "/" path
  unless (all safePart segments) (die "wave-track: invalid artifact path")
  target <- canonicalizePath (root </> T.unpack path)
  unless
    (splitDirectories target == splitDirectories root <> map T.unpack segments)
    (die "wave-track: artifact path resolves outside its declared location")
  bytes <- BL.readFile target
  _ <- decode pure bytes
  pure bytes

type Request = ByteString -> ByteString -> ByteString -> BL.ByteString -> IO BL.ByteString

request :: H.Manager -> String -> Request
request manager url method path content body = do
  response <- C.send manager url method path [("Content-Type", content)] (H.RequestBodyLBS body)
  unless (response.status >= 200 && response.status < 300) $
    die ("wave-track: MLflow returned HTTP " <> show response.status <> " for " <> show path)
  pure response.body

post :: Request -> ByteString -> [Pair] -> IO A.Value
post send path pairs = send "POST" ("/api/2.0/mlflow/" <> path) "application/json" (A.encode (A.object pairs)) >>= decode pure

pair :: Text -> Text -> A.Value
pair key value = A.object ["key" A..= key, "value" A..= value]

millis :: IO Integer
millis = floor . (* 1000) <$> getPOSIXTime

experiment :: Request -> Text -> IO Text
experiment send name = do
  response <-
    post
      send
      "experiments/search"
      ["filter" A..= ("name = '" <> name <> "'"), "max_results" A..= (1 :: Int)]
  case parseEither (A.withObject "experiments" (A..:? "experiments")) response of
    Right (Just (first : _)) -> requiredText "experiment_id" first
    Right _ -> post send "experiments/create" ["name" A..= name] >>= requiredText "experiment_id"
    Left problem -> die problem

requiredText :: Text -> A.Value -> IO Text
requiredText key value =
  maybe (die ("wave-track: MLflow response is missing " <> T.unpack key)) pure (C.str (C.field key value))

forecastMetadata :: Index -> [(Text, BL.ByteString)] -> Maybe (Text, [A.Value], [A.Value])
forecastMetadata index artifacts = do
  (date, clock) <- nonemptyClock (T.breakOn "T" index.initTime)
  (hour, "Z") <- either (const Nothing) Just (decimal clock)
  if hour `notElem` ([0, 6, 12, 18] :: [Int]) then Nothing else pure ()
  resolution <- T.stripPrefix "global-" index.arm
  first : rest <- pure (sortOn (.lead) index.steps)
  let final = foldl (\_ step -> step) first rest
      number :: (Show a) => a -> Text
      number = T.pack . show
      slot = "cycle" <> number (hour `div` 6 + 1)
      spacing = case resolution of
        "0p25" -> "0.25deg"
        other -> other
      spanName = if final.lead `mod` 24 == 0 then number (final.lead `div` 24) <> "d" else number final.lead <> "h"
      name = T.intercalate "-" [date, slot, spacing, spanName]
      tags =
        [ pair "forecast.product" "marola-wave",
          pair "forecast.domain" "global",
          pair "forecast.kind" "operational-forecast",
          pair "forecast.run_init" index.initTime,
          pair "forecast.cycle" slot,
          pair "forecast.grid" spacing,
          pair "forecast.span" spanName,
          pair "mlflow.note.content" $
            T.unlines
              [ "**Marola Wave · global forecast**",
                "",
                "Open **Artifacts** for the forecast index and the complete cycle download.",
                "",
                "Run initialized at " <> index.initTime <> ". Valid from " <> first.validTime <> " to " <> final.validTime <> "."
              ]
        ]
      params =
        [ pair "forecast_lead_count" (number (length index.steps)),
          pair "forecast_first_lead_h" (number first.lead),
          pair "forecast_last_lead_h" (number final.lead),
          pair "forecast_first_valid_utc" first.validTime,
          pair "forecast_last_valid_utc" final.validTime,
          pair "forecast_artifact_bytes" (number (sum (map (BL.length . snd) artifacts)))
        ]
          <> maybe [] (pure . pair "forecast_wind_source") (C.str (C.field "source" index.forcing))
  pure (name, params, tags)
  where
    nonemptyClock (date, clock) = fmap (date,) (T.stripPrefix "T" clock)

-- Assemble validated JSON directly so a whole grid never has to be decoded into an AST at once.
forecastBundle :: [(Text, BL.ByteString)] -> BL.ByteString
forecastBundle files =
  "{\"schema\":1,\"files\":{" <> BL.intercalate "," [A.encode path <> ":" <> bytes | (path, bytes) <- files] <> "}}"

track :: Request -> Text -> Cycle -> BL.ByteString -> (Model, Index, [(Text, BL.ByteString)]) -> IO ()
track send experimentId cycle manifest (model, index, files) = do
  let runKey = T.intercalate "/" [cycle.initTime, model.name, model.arm]
      filesWithManifest = ("latest.json", manifest) : files
      bundle = forecastBundle filesWithManifest
      metadata = forecastMetadata index filesWithManifest
      (name, params, tags) = fromMaybe (runKey, [], []) metadata
      formatTag = "forecast.archive_format"
      formatName = "json-gzip-v1"
  response <-
    post
      send
      "runs/search"
      ["experiment_ids" A..= [experimentId], "filter" A..= ("tags.wave_cycle = '" <> runKey <> "'"), "max_results" A..= (2 :: Int)]
  runs <- either die (pure . fromMaybe []) (parseEither (A.withObject "runs" (A..:? "runs")) response)
  (info, bundled) <- case runs of
    [] -> do
      now <- millis
      created <-
        post
          send
          "runs/create"
          [ "experiment_id" A..= experimentId,
            "run_name" A..= name,
            "start_time" A..= now,
            "tags" A..= (pair "wave_cycle" runKey : tags <> [pair formatTag formatName | Just _ <- [metadata]])
          ]
      pure (C.field "info" (C.field "run" created), maybe False (const True) metadata)
    [existing] ->
      let storedTags = C.field "tags" (C.field "data" existing)
          hasBundle = any (\tag -> C.str (C.field "key" tag) == Just formatTag && C.str (C.field "value" tag) == Just formatName) (fromMaybe [] (A.decode (A.encode storedTags)))
       in pure (C.field "info" existing, hasBundle)
    _ -> die "wave-track: multiple runs have the same cycle, model and arm"
  runId <- requiredText "run_id" info
  uri <- requiredText "artifact_uri" info
  path <-
    maybe
      (die "wave-track: enable proxied MLflow artifacts for this experiment")
      pure
      (T.stripPrefix "mlflow-artifacts:/" uri)
  unless (all safePart (T.splitOn "/" path)) (die "wave-track: invalid MLflow artifact URI")
  let remote file = "/api/2.0/mlflow-artifacts/artifacts/" <> encodeUtf8 (path <> "/" <> file)
      artifacts
        | bundled = ("forecast.json.gz", GZip.compress bundle) : [("index.json", bytes) | (file, bytes) <- files, file == model.indexPath]
        | otherwise = filesWithManifest
      content file = if file == "forecast.json.gz" then "application/gzip" else "application/octet-stream"
  if C.str (C.field "status" info) == Just "FINISHED"
    then forM_ artifacts $ \(file, bytes) -> do
      existing <- send "GET" (remote file) (content file) ""
      same <-
        if file == "forecast.json.gz"
          then pure (GZip.decompress existing == bundle)
          else (==) <$> decode pure existing <*> decode pure bytes
      unless same (die "wave-track: a completed cycle has different artifacts")
    else do
      _ <-
        post
          send
          "runs/log-batch"
          [ "run_id" A..= runId,
            "params" A..= ([pair "model" model.name, pair "arm" model.arm, pair "run_init" cycle.initTime, pair "source" index.source] <> params)
          ]
      forM_ artifacts $ \(file, bytes) -> do
        _ <- send "PUT" (remote file) (content file) bytes
        pure ()
      now <- millis
      _ <- post send "runs/update" ["run_id" A..= runId, "status" A..= ("FINISHED" :: Text), "end_time" A..= now]
      pure ()
  TIO.putStrLn (runKey <> " " <> runId)

type Input = (Model, Index, [(Text, BL.ByteString)])

loadCycle :: FilePath -> IO (Cycle, BL.ByteString, [Input])
loadCycle dir = do
  root <- canonicalizePath dir
  manifest <- readArtifact root "latest.json"
  cycle <- decode parseCycle manifest
  unless (safePart cycle.initTime && not (null cycle.models)) (die "wave-track: empty or invalid cycle")
  let identities = map (\m -> (m.name, m.arm)) cycle.models
  unless
    (length (nub identities) == length identities && all (\(m, a) -> safePart m && safePart a) identities)
    (die "wave-track: invalid or duplicate model and arm")
  scores <- forM cycle.scoresPath $ \path -> do
    unless ((cycle.initTime <> "/") `T.isPrefixOf` path) (die "wave-track: scores outside the forecast cycle")
    (path,) <$> readArtifact root path
  inputs <- forM cycle.models $ \model -> do
    unless ((cycle.initTime <> "/") `T.isPrefixOf` model.indexPath) (die "wave-track: index outside the forecast cycle")
    indexFile <- readArtifact root model.indexPath
    index <- decode parseIndex indexFile
    let stepFiles = map file index.steps
        leads = map lead index.steps
    when
      ( index.initTime /= cycle.initTime
          || index.model /= model.name
          || index.arm /= model.arm
          || null index.steps
          || any (not . safePart) stepFiles
          || nub stepFiles /= stepFiles
          || nub leads /= leads
          || takeFileName (T.unpack model.indexPath) `elem` map T.unpack stepFiles
      )
      (die "wave-track: index disagrees with the manifest or has invalid steps")
    steps <- forM index.steps $ \step -> do
      let path = T.pack (takeDirectory (T.unpack model.indexPath)) <> "/" <> step.file
      bytes <- readArtifact root path
      actual <- decode (A.withObject "forecast step" (\o -> (,,) <$> o A..: "valid_time" <*> o A..: "lead_h" <*> o A..: "grid")) bytes
      unless (actual == (step.validTime, step.lead, index.grid)) (die "wave-track: forecast step disagrees with its index")
      pure (path, bytes)
    pure (model, index, (model.indexPath, indexFile) : steps <> maybe [] pure scores)
  pure (cycle, manifest, inputs)

trackCycle :: String -> Text -> Cycle -> BL.ByteString -> [Input] -> IO ()
trackCycle url name cycle manifest inputs = do
  unless (safePart name) (die "wave-track: invalid experiment name")
  manager <- C.newManager
  let send = request manager url
  experimentId <- experiment send name
  forM_ inputs (track send experimentId cycle manifest)

main :: [String] -> IO ()
main [url, dir, experimentName] = do
  (cycle, manifest, inputs) <- loadCycle dir
  trackCycle url (T.pack experimentName) cycle manifest inputs
main _ = die "usage: marola-tools wave-track <tracking-url> <wave-dir> <experiment-name>"

cycleTime :: Cycle -> IO UTCTime
cycleTime cycle = do
  let format = "%Y-%m-%dT%HZ"
      value = T.unpack cycle.initTime
      parsed = parseTimeM True defaultTimeLocale format value
  case parsed of
    Just t | formatTime defaultTimeLocale format t == value -> pure t
    _ -> die "wave-sync: invalid UTC forecast cycle"

checkedFiles :: [Input] -> IO [(Text, BL.ByteString)]
checkedFiles inputs =
  forM (nub (map fst allFiles)) $ \path ->
    case nub [bytes | (file, bytes) <- allFiles, path == file] of
      [bytes] -> pure (path, bytes)
      _ -> die "wave-sync: two artifacts disagree for the same path"
  where
    allFiles = concatMap (\(_, _, files) -> files) inputs

-- The public difference layer pairs grid cells by index. Keep unmatched candidates private.
requireComparable :: [Input] -> IO ()
requireComparable inputs =
  case (pick "ww3-gpu" "structured", pick "gfs-wave" "gsouth.0p25") of
    ([own], [noaa]) ->
      unless
        (own.grid == noaa.grid && own.forcing == noaa.forcing && validSteps own == validSteps noaa)
        (die "wave-sync: models disagree on the grid, GFS forcing or valid times")
    _ -> die "wave-sync: the structured Marola and NOAA forecasts are required"
  where
    pick model arm = [index | (_, index, _) <- inputs, index.model == model, index.arm == arm]
    validSteps index = map (\step -> (step.lead, step.validTime)) index.steps

publish :: FilePath -> FilePath -> Cycle -> BL.ByteString -> [(Text, BL.ByteString)] -> IO ()
publish staging public cycle manifest files = do
  let cycleDir = T.unpack cycle.initTime
      target = public </> cycleDir
      candidate = staging </> cycleDir
      latest = staging </> "latest.json"
  alreadyPresent <- doesDirectoryExist target
  if alreadyPresent
    then forM_ files $ \(path, bytes) -> do
      onDisk <- readArtifact public path
      unless (onDisk == bytes) (die "wave-sync: existing published cycle has different artifacts")
    else do
      forM_ files $ \(path, bytes) -> do
        let out = staging </> T.unpack path
        createDirectoryIfMissing True (takeDirectory out)
        BL.writeFile out bytes
      renameDirectory candidate target
  BL.writeFile latest manifest
  renameFile latest (public </> "latest.json")

requireGlobal :: [Input] -> IO ()
requireGlobal inputs =
  case inputs of
    [(_, index, _)]
      | index.model == "ww3-gpu" && index.arm `elem` ["global-1deg", "global-0p25"] ->
          unless (parseEither (globalGrid index.arm) index.grid == Right True) (die "wave-sync: expected a full-world WW3 grid matching the resolution")
    _ -> die "wave-sync: expected one global WW3 forecast"
  where
    globalGrid arm = A.withObject "global grid" $ \grid -> do
      kind <- grid A..: "type"
      nx <- grid A..: "nx"
      ny <- grid A..: "ny"
      lon <- grid A..: "lon0"
      lat <- grid A..: "lat0"
      dx <- grid A..: "dx"
      dy <- grid A..: "dy"
      pure
        ( kind == ("structured" :: Text)
            && lon == (-180 :: Double)
            && dx == (dy :: Double)
            && case arm of
              "global-0p25" -> nx == (1440 :: Int) && ny == (721 :: Int) && lat == (-90 :: Double) && dx == 0.25
              _ -> nx == 360 && ny == 171 && lat == -85 && dx == 1
        )

syncForecast :: Bool -> String -> Text -> FilePath -> FilePath -> FilePath -> ([Input] -> IO ()) -> IO ()
syncForecast archiveOlder url experimentName staging remote public validate = do
  (cycle, manifest, inputs) <- loadCycle remote
  newTime <- cycleTime cycle
  let publicManifest = public </> "latest.json"
  exists <- doesFileExist publicManifest
  live <- if exists then Just <$> readArtifact public "latest.json" else pure Nothing
  previous <- traverse (\bytes -> decode parseCycle bytes >>= cycleTime) live
  if maybe False (> newTime) previous || live == Just manifest
    then do
      -- A delayed cycle still belongs in MLflow even when the public feed is newer.
      when (maybe False (> newTime) previous && archiveOlder) $
        validate inputs >> trackCycle url experimentName cycle manifest inputs
      TIO.putStrLn ("wave-sync: deployed cycle is current at " <> T.pack public)
    else do
      when (previous == Just newTime) (die "wave-sync: a candidate changes the current immutable cycle")
      validate inputs
      files <- checkedFiles inputs
      trackCycle url experimentName cycle manifest inputs
      publish staging public cycle manifest files
      TIO.putStrLn ("wave-sync: published " <> cycle.initTime <> " at " <> T.pack public)

syncMain :: [String] -> IO ()
syncMain [repository, url, publicDir, workDir, experimentName] = do
  public <- canonicalizePath publicDir
  withTempDirectory workDir "waves-" $ \staging -> do
    let checkout = staging </> "candidate"
        remote = checkout </> "waves"
    callProcess "git" ["clone", "--quiet", "--depth=1", "--filter=blob:none", "--sparse", "--branch", "site-data", "--", repository, checkout]
    callProcess "git" ["-C", checkout, "sparse-checkout", "set", "waves"]
    syncForecast False url (T.pack experimentName) staging remote public requireComparable
syncMain _ = die "usage: marola-tools wave-sync <site-data-git-url> <tracking-url> <public-wave-dir> <private-work-dir> <experiment-name>"

-- Publish only after MLflow records the complete global cycle.
syncGlobalMain :: [String] -> IO ()
syncGlobalMain [remote, url, publicDir, workDir, experimentName] = do
  let public = publicDir </> "global"
  createDirectoryIfMissing True public
  withTempDirectory workDir "global-" $ \staging ->
    syncForecast True url (T.pack experimentName) staging remote public requireSupportedHorizon
  where
    requireSupportedHorizon inputs = do
      requireGlobal inputs
      unless
        ([map (.lead) index.steps | (_, index, _) <- inputs] `elem` [[[30, 36 .. 168]], [[30, 36 .. 720]]])
        (die "wave-sync-global: expected a complete seven-day or thirty-day six-hourly forecast")
syncGlobalMain _ = die "usage: marola-tools wave-sync-global <wave-dir> <tracking-url> <public-wave-dir> <private-work-dir> <experiment-name>"

data Feed = Regional | Global

feedName :: Feed -> Text
feedName Regional = "regional"
feedName Global = "global"

feedOf :: String -> IO Feed
feedOf "regional" = pure Regional
feedOf "global" = pure Global
feedOf _ = die "expected the regional or global wave feed"

validateFeed :: Feed -> [Input] -> IO ()
validateFeed Regional = requireComparable
validateFeed Global = requireGlobal

withDatabase :: String -> (PG.Connection -> IO a) -> IO a
withDatabase dsn = bracket (PG.connectPostgreSQL (encodeUtf8 (T.pack dsn))) PG.close

createArchive :: PG.Connection -> IO ()
createArchive connection = do
  -- An advisory lock serializes concurrent first imports while the schema is created.
  _ <- PG.query_ connection "SELECT 1::integer FROM pg_advisory_xact_lock(829352530)" :: IO [Only Int]
  _ <-
    PG.execute_
      connection
      "CREATE TABLE IF NOT EXISTS marola_wave_cycles \
      \(feed text NOT NULL CHECK (feed IN ('regional', 'global')), run_init text NOT NULL, \
      \ manifest bytea NOT NULL, imported_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (feed, run_init))"
  _ <-
    PG.execute_
      connection
      "CREATE TABLE IF NOT EXISTS marola_wave_artifacts \
      \(feed text NOT NULL, run_init text NOT NULL, path text NOT NULL, payload bytea NOT NULL, \
      \ PRIMARY KEY (feed, run_init, path), FOREIGN KEY (feed, run_init) REFERENCES marola_wave_cycles)"
  _ <-
    PG.execute_
      connection
      "CREATE OR REPLACE VIEW marola_wave_steps AS \
      \ SELECT feed, run_init, path, convert_from(payload, 'UTF8')::jsonb AS field \
      \ FROM marola_wave_artifacts WHERE path LIKE '%/step-%.json'"
  pure ()

importMain :: [String] -> IO ()
importMain [dsn, feedArg, directory] = do
  feed <- feedOf feedArg
  (cycle, manifest, inputs) <- loadCycle directory
  _ <- cycleTime cycle
  validateFeed feed inputs
  files <- sortOn fst <$> checkedFiles inputs
  let key = (feedName feed, cycle.initTime)
      archived = [(path, Binary (BL.toStrict payload)) | (path, payload) <- files]
      exactManifest = Binary (BL.toStrict manifest)
  withDatabase dsn $ \connection -> PG.withTransaction connection $ do
    createArchive connection
    inserted <- PG.execute connection "INSERT INTO marola_wave_cycles (feed, run_init, manifest) VALUES (?, ?, ?) ON CONFLICT DO NOTHING" (feedName feed, cycle.initTime, exactManifest)
    if inserted == 1
      then do
        _ <- PG.executeMany connection "INSERT INTO marola_wave_artifacts (feed, run_init, path, payload) VALUES (?, ?, ?, ?)" [(feedName feed, cycle.initTime, path, payload) | (path, payload) <- archived]
        pure ()
      else do
        previous <- PG.query connection "SELECT manifest FROM marola_wave_cycles WHERE feed = ? AND run_init = ?" key
        previousFiles <- PG.query connection "SELECT path, payload FROM marola_wave_artifacts WHERE feed = ? AND run_init = ? ORDER BY path COLLATE \"C\"" key
        unless (previous == [Only exactManifest] && previousFiles == archived) (die "wave-import: the archived cycle has different artifacts")
  TIO.putStrLn ("wave-import: archived " <> feedName feed <> " " <> cycle.initTime)
importMain _ = die "usage: marola-tools wave-import <postgres-conninfo> <regional|global> <wave-dir>"

publishMain :: [String] -> IO ()
publishMain [dsn, url, publicDir, workDir, experimentName] = withDatabase dsn $ \connection -> do
  present <- PG.query_ connection "SELECT to_regclass('public.marola_wave_cycles') IS NOT NULL" :: IO [Only Bool]
  when (present == [Only True]) $ do
    public <- canonicalizePath publicDir
    let publishFeed feed target = do
          newest <- PG.query connection "SELECT run_init, manifest FROM marola_wave_cycles WHERE feed = ? ORDER BY run_init DESC LIMIT 1" (Only (feedName feed))
          forM_ newest $ \(runInit, Binary manifest) -> withTempDirectory workDir "waves-pg-" $ \staging -> do
            createDirectoryIfMissing True target
            let candidate = staging </> "candidate"
            files <- PG.query connection "SELECT path, payload FROM marola_wave_artifacts WHERE feed = ? AND run_init = ?" (feedName feed, runInit :: Text)
            forM_ (("latest.json", Binary manifest) : files) $ \(path, Binary payload) -> do
              unless (all safePart (T.splitOn "/" path)) (die "wave-publish: invalid archive path")
              let destination = candidate </> T.unpack path
              createDirectoryIfMissing True (takeDirectory destination)
              BL.writeFile destination (BL.fromStrict payload)
            syncForecast False url (T.pack experimentName) staging candidate target (validateFeed feed)
    publishFeed Regional public `finally` publishFeed Global (public </> "global")
publishMain _ = die "usage: marola-tools wave-publish <postgres-conninfo> <tracking-url> <public-wave-dir> <private-work-dir> <experiment-name>"
