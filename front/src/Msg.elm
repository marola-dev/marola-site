module Msg exposing (FetchError(..), Fold(..), Loaded(..), Msg(..))

import Alerts
import Area exposing (Area)
import Board exposing (Board)
import Chat
import Dict exposing (Dict)
import Geo exposing (Point)
import Language exposing (Language)
import Layer exposing (Layer)
import Model exposing (DayEntry)
import Platforms
import Trails exposing (Trails)
import WaterFile exposing (WaterFile)
import Waterways exposing (Waterways)
import WaveField
import WaveScores
import WindField


{-| Why a request gave no data, as the footer words it (`Update.describe`).
-}
type FetchError
    = HttpError Int
    | NetworkError
    | BadUrl
    | BadData String


{-| A board file, or the news that its schema is newer than this page.
-}
type Loaded
    = Read Board
    | Newer Int


type Fold
    = LoreFold
    | BlurbFold


type Msg
    = CatalogLoaded Language (Result FetchError (Dict String String))
    | ChatMessage Chat.Msg
    | AreasLoaded (Result FetchError (List Area))
    | LatestLoaded String (Result FetchError (List DayEntry))
    | BoardLoaded String String String (Result FetchError Loaded)
    | TrailsFileLoaded String (Result FetchError Trails)
    | WaterFileLoaded String (Result FetchError WaterFile)
    | WaterwaysLoaded String (Result FetchError Waterways)
    | AlertsLoaded (Result FetchError Alerts.Alerts)
    | PlatformsLoaded (Result FetchError Platforms.Platforms)
    | WindLoaded (Result FetchError WindField.Forecast)
    | WindLeadPicked Int
    | WaveLatestLoaded (Result FetchError WaveField.Latest)
    | WaveGlobalLatestLoaded (Result FetchError WaveField.Latest)
      -- The arm the index belongs to: `own` or `gfs`.
    | WaveIndexLoaded String (Result FetchError WaveField.Index)
    | WaveStepLoaded String (Result FetchError WaveField.Step)
    | WaveScoresLoaded (Result FetchError WaveScores.Scores)
    | WavePeriodPicked Bool
    | WaveLeadPicked Int
    | WaveScoresClosed
    | AreaPicked String
    | DayPicked String
      -- The slider's position: -1 is each beach at its own best hour.
    | HourMoved Int
      -- `pan` is true from the list and false from the map, where the beach is already in view.
    | BeachPicked String Bool
    | AlertPicked String Bool
    | PlatformPicked String Bool
    | CardClosed
    | LayerPressed Layer
    | BeachesToggled
    | TrailsToggled
    | ScubaToggled
    | ListToggled
    | TrailPanelToggled
      -- `fit` is true from the panel, which names a route the map may not show.
    | TrailChosen Int Bool
    | NearPressed
    | Located (Result String Point)
    | FoldToggled Fold
    | SosToggled
    | SosClosed
    | LanguagePicked Language
    | PlaylistPressed
    | PlayerDragStarted Int Int
    | PlayerDragged Int Int
    | PlayerDragEnded
      -- An event of the map named by `maplibre_ffi.mjs`: ready, error, click, beach, trail.
    | MapEvent String String
    | Ignored
