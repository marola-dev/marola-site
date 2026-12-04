-- | Record the completed artifacts for each forecast model in an MLflow experiment.
module Marola.Tools.WaveTrack (main, syncMain) where

import Control.Monad (forM, forM_, unless, when)
import Data.Aeson qualified as A
import Data.Aeson.Types (Pair, Parser, parseEither)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAlphaNum, isAscii)
import Data.List (nub)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Data.Text.IO qualified as TIO
import Data.Time (UTCTime, defaultTimeLocale, formatTime, parseTimeM)
import Data.Time.Clock.POSIX (getPOSIXTime)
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

type Request = ByteString -> ByteString -> ByteString -> BL.ByteString -> IO A.Value

request :: H.Manager -> String -> Request
request manager url method path content body = do
  response <- C.send manager url method path [("Content-Type", content)] (H.RequestBodyLBS body)
  unless (response.status >= 200 && response.status < 300) $
    die ("wave-track: MLflow returned HTTP " <> show response.status <> " for " <> show path)
  pure (C.json response)

post :: Request -> ByteString -> [Pair] -> IO A.Value
post send path = send "POST" ("/api/2.0/mlflow/" <> path) "application/json" . A.encode . A.object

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

track :: Request -> Text -> Cycle -> BL.ByteString -> (Model, Index, [(Text, BL.ByteString)]) -> IO ()
track send experimentId cycle manifest (model, index, files) = do
  let runKey = T.intercalate "/" [cycle.initTime, model.name, model.arm]
  response <-
    post
      send
      "runs/search"
      ["experiment_ids" A..= [experimentId], "filter" A..= ("tags.wave_cycle = '" <> runKey <> "'"), "max_results" A..= (2 :: Int)]
  runs <- either die (pure . fromMaybe []) (parseEither (A.withObject "runs" (A..:? "runs")) response)
  info <- case runs of
    [] -> do
      now <- millis
      created <-
        post
          send
          "runs/create"
          [ "experiment_id" A..= experimentId,
            "run_name" A..= runKey,
            "start_time" A..= now,
            "tags" A..= [pair "wave_cycle" runKey]
          ]
      pure (C.field "info" (C.field "run" created))
    [existing] -> pure (C.field "info" existing)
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
      artifacts = ("latest.json", manifest) : files
  if C.str (C.field "status" info) == Just "FINISHED"
    then forM_ artifacts $ \(file, bytes) -> do
      existing <- send "GET" (remote file) "application/octet-stream" ""
      expected <- decode pure bytes
      unless (existing == expected) (die "wave-track: a completed cycle has different artifacts")
    else do
      _ <-
        post
          send
          "runs/log-batch"
          [ "run_id" A..= runId,
            "params" A..= [pair "model" model.name, pair "arm" model.arm, pair "run_init" cycle.initTime, pair "source" index.source]
          ]
      forM_ artifacts $ \(file, bytes) -> do
        _ <- send "PUT" (remote file) "application/octet-stream" bytes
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

syncMain :: [String] -> IO ()
syncMain [repository, url, publicDir, workDir, experimentName] = do
  public <- canonicalizePath publicDir
  withTempDirectory workDir "waves-" $ \staging -> do
    let checkout = staging </> "candidate"
        remote = checkout </> "waves"
    callProcess "git" ["clone", "--quiet", "--depth=1", "--filter=blob:none", "--sparse", "--branch", "site-data", "--", repository, checkout]
    callProcess "git" ["-C", checkout, "sparse-checkout", "set", "waves"]
    available <- doesFileExist (remote </> "latest.json")
    if not available
      then putStrLn "wave-sync: no candidate manifest"
      else do
        (cycle, manifest, inputs) <- loadCycle remote
        newTime <- cycleTime cycle
        let latest = public </> "latest.json"
        hasLive <- doesFileExist latest
        live <- if hasLive then Just <$> readArtifact public "latest.json" else pure Nothing
        previous <- traverse (\bytes -> decode parseCycle bytes >>= cycleTime) live
        if maybe False (> newTime) previous || live == Just manifest
          then putStrLn "wave-sync: deployed cycle is current"
          else do
            when (previous == Just newTime) (die "wave-sync: a candidate changes the current immutable cycle")
            requireComparable inputs
            files <- checkedFiles inputs
            trackCycle url (T.pack experimentName) cycle manifest inputs
            publish staging public cycle manifest files
            TIO.putStrLn ("wave-sync: published " <> cycle.initTime)
syncMain _ = die "usage: marola-tools wave-sync <repository> <tracking-url> <public-dir> <work-dir> <experiment-name>"
