module Layer exposing (Layer(..), all, enabled, key, ofKey)

import Config


{-| The map layer on show. `Off` is none; the others are the buttons of the rail.
-}
type Layer
    = Off
    | Alerts
    | Wind
    | Waves
    | Water
    | Clouds
    | Sst
    | Anomaly
    | Elnino
    | WavesOwn
    | WavesGfs
    | WavesDiff
    | WavesScores
    | Platforms


{-| The layers of the rail, in order. The four wave entries are MIP-0093's: the two forecast
fields, their difference, and the scorecard button that paints nothing.
-}
all : List Layer
all =
    [ Alerts, Water, Clouds, Wind, WavesOwn, WavesGfs, WavesDiff, WavesScores, Platforms ]


key : Layer -> String
key layer =
    case layer of
        Off ->
            "off"

        Alerts ->
            "alerts"

        Wind ->
            "wind"

        Waves ->
            "waves"

        Water ->
            "water"

        Clouds ->
            "clouds"

        Sst ->
            "sst"

        Anomaly ->
            "anomaly"

        Elnino ->
            "elnino"

        WavesOwn ->
            "waves-ww3"

        WavesGfs ->
            "waves-gfs"

        WavesDiff ->
            "waves-diff"

        WavesScores ->
            "waves-scores"

        Platforms ->
            "platforms"


ofKey : String -> Maybe Layer
ofKey value =
    List.filter (\l -> key l == value) all |> List.head


enabled : Layer -> Bool
enabled layer =
    List.member (key layer) Config.enabledLayers
