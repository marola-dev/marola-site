module WaveLayer exposing (fieldJson, json)

{-| The two forecast layers (MIP-0093 §5.3): one payload per model, with the height field, the
crest ticks and the hover text the custom layer reads.
-}

import Config
import I18n exposing (Locale)
import Json.Encode as E
import Language exposing (Language(..))
import Layer exposing (Layer)
import Model exposing (WaveRun, WaveState(..))
import WaveColour
import WaveDiff
import WaveField exposing (Grid(..), Index, Step)
import WaveTicks


nullable : Maybe Float -> E.Value
nullable value =
    case value of
        Just n ->
            E.float n

        Nothing ->
            E.null


labels : Locale -> E.Value
labels locale =
    E.object
        [ ( "height", E.string (I18n.t locale "wave.unit.height" []) )
        , ( "period", E.string (I18n.t locale "wave.unit.period" []) )
        , ( "from", E.string (I18n.t locale "wave.unit.from" []) )
        , ( "na", E.string (I18n.t locale "common.na" []) )
        , ( "decimal"
          , E.string
                (case locale.language of
                    PtBr ->
                        ","

                    _ ->
                        "."
                )
          )
        ]


popup : Locale -> String -> String -> String -> E.Value
popup locale model arm forcing =
    E.object
        [ ( "title"
          , E.string
                (I18n.t locale
                    (if model == "ww3-gpu" then
                        "wave.popup.own"

                     else
                        "wave.popup.gfs"
                    )
                    [ I18n.arg "arm" arm ]
                )
          )
        , ( "about"
          , E.string
                (I18n.t locale
                    (if model == "ww3-gpu" then
                        "wave.popup.about.ww3"

                     else
                        "wave.popup.about.gfs"
                    )
                    [ I18n.arg "forcing" forcing ]
                )
          )
        , ( "note", E.string (I18n.t locale "wave.popup.note" []) )
        , ( "source", E.string (I18n.t locale "wave.popup.source" []) )
        , ( "source_name"
          , E.string
                (if model == "ww3-gpu" then
                    "h0ffmann/ww3-gpu"

                 else
                    "NOAA NCEP, GFS-Wave"
                )
          )
        , ( "source_url"
          , E.string
                (if model == "ww3-gpu" then
                    "https://github.com/h0ffmann/ww3-gpu"

                 else
                    "https://nomads.ncep.noaa.gov/pub/data/nccf/com/gfs/prod/"
                )
          )
        , ( "disclaimer", E.string (I18n.t locale "wave.popup.disclaimer" []) )
        ]


dots : Step -> E.Value
dots step =
    E.list
        (\index ->
            case ( WaveField.pointAt step.grid index, WaveField.reading step index ) of
                ( Just ( lon, lat ), Just reading ) ->
                    E.object
                        [ ( "lon", E.float lon )
                        , ( "lat", E.float lat )
                        , ( "c", E.string (WaveColour.colour Config.waveForecastRamp (reading.hsCm / 100 / Config.waveMaxM)) )
                        ]

                _ ->
                    E.null
        )
        (List.range 0 (WaveField.pointCount step.grid - 1))


fieldJson : Locale -> Index -> Step -> String
fieldJson locale index step =
    let
        count =
            WaveField.pointCount step.grid

        base =
            [ ( "kind", E.string "wave" )
            , ( "model", E.string index.model )
            , ( "arm", E.string index.arm )
            , ( "grid_label", E.string index.gridLabel )
            , ( "run_init", E.string index.runInit )
            , ( "valid_time", E.string step.validTime )
            , ( "lead_h", E.int step.leadH )
            , ( "grid", WaveField.encodeGrid step.grid )
            , ( "hs_cm", E.list (\i -> nullable (Maybe.map .hsCm (WaveField.reading step i))) (List.range 0 (count - 1)) )
            , ( "tp_s", E.list (\i -> nullable (Maybe.map .tpS (WaveField.reading step i))) (List.range 0 (count - 1)) )
            , ( "dir_deg", E.list (\i -> nullable (Maybe.map .dirDeg (WaveField.reading step i))) (List.range 0 (count - 1)) )
            , ( "periodic", E.bool (WaveField.isGlobal step.grid) )
            , ( "max_m", E.float Config.waveMaxM )
            , ( "ramp", E.list E.string Config.waveForecastRamp )
            , ( "ticks", E.list (E.list E.float) (WaveTicks.segments { every = tickEvery step.grid, minHsCm = 30 } step) )
            , ( "labels", labels locale )
            , ( "popup", popup locale index.model index.arm index.forcing.source )
            ]
    in
    case WaveField.box step.grid of
        Just box ->
            E.object
                (base
                    ++ [ ( "w", E.int (nx step.grid) )
                       , ( "h", E.int (ny step.grid) )
                       , ( "x0", E.float box.x0 )
                       , ( "y0", E.float box.y0 )
                       , ( "x1", E.float box.x1 )
                       , ( "y1", E.float box.y1 )
                       ]
                )
                |> E.encode 0

        Nothing ->
            E.object (base ++ [ ( "dots", dots step ) ]) |> E.encode 0


tickEvery : Grid -> Int
tickEvery grid =
    case grid of
        Structured _ ->
            max 2 (ceiling (toFloat (WaveField.pointCount grid) / 800))

        Unstructured _ ->
            6


nx : Grid -> Int
nx grid =
    case grid of
        Structured g ->
            g.nx

        Unstructured _ ->
            0


ny : Grid -> Int
ny grid =
    case grid of
        Structured g ->
            g.ny

        Unstructured _ ->
            0


own : WaveRun -> Maybe ( Index, Step )
own run =
    case ( run.ownIndex, run.ownStep ) of
        ( Just index, Just step ) ->
            Just ( index, step )

        _ ->
            Nothing


gfs : WaveRun -> Maybe ( Index, Step )
gfs run =
    case ( run.gfsIndex, run.gfsStep ) of
        ( Just index, Just step ) ->
            Just ( index, step )

        _ ->
            Nothing


{-| The payload of the layer on show, or `null` when it has no field yet.
-}
json : Locale -> Layer -> WaveState -> String
json locale layer state =
    case state of
        WavesReady run ->
            case layer of
                Layer.WavesOwn ->
                    case own run of
                        Just ( index, step ) ->
                            fieldJson locale index step

                        Nothing ->
                            "null"

                Layer.WavesGfs ->
                    case gfs run of
                        Just ( index, step ) ->
                            fieldJson locale index step

                        Nothing ->
                            "null"

                Layer.WavesDiff ->
                    case ( own run, gfs run ) of
                        ( Just ( aIndex, a ), Just ( bIndex, b ) ) ->
                            if WaveField.sameForcing aIndex bIndex then
                                WaveDiff.fieldJson locale (I18n.t locale "wave.name.ww3" []) (I18n.t locale "wave.name.gfs" []) a b

                            else
                                "null"

                        _ ->
                            "null"

                _ ->
                    "null"

        _ ->
            "null"
