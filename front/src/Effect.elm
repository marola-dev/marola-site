module Effect exposing (Camera(..), Effect(..))

{-| What `update` asks of the world. A value, not an action: the tests read it, and `Main` is the
one place that carries it out through the ports.
-}

import Json.Encode
import Language exposing (Language)


type Camera
    = Jump Float Float Float
      -- west, south, east, north, padding, max zoom (a lone beach must not fill the screen), instant
    | Fit Float Float Float Float Int Int Bool
    | Pan Float Float
      -- The Pacific, whose Nino 3.4 box needs a zoom the area's minimum forbids.
    | Pacific Bool
    | FitWaveCoast Bool
    | MinZoom Int


type Effect
    = FetchCatalog Language
    | CheckChat
    | AskChat Language Json.Encode.Value
    | FetchAreas
    | FetchLatest String
    | FetchBoard String String String
    | FetchTrails String
    | FetchWater String
    | FetchWaterways String
    | FetchAlerts
    | FetchPlatforms
    | FetchWind
    | FetchWaveLatest
    | FetchWaveFile String
    | ReplaceUrl String String
    | SetDocument String String
    | StoreLanguage Language
    | InitMap Float Float Float
      -- The markers, raster and visibility of the map, as one JSON text.
    | SyncMap String
      -- The GeoJSON of the trail routes.
    | SetTrails String
      -- The GeoJSON of the named waterways, drawn in every view.
    | SetWaterways String
      -- The flow layer's field as JSON, or `null` for none.
    | SetFlow String
      -- A wave forecast field, its difference, or `null` for none.
    | SetWavePeriod Bool
    | SetWave String
    | MoveCamera Camera
    | Locate
    | Alert String
    | Focus String
      -- The player's dragged offset in pixels, applied to #player as a transform.
    | MovePlayer Int Int
