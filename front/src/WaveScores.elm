module WaveScores exposing (Lead, Scores, decoder)

{-| The per-lead scorecard the producer writes (`waves/<run>/scores.json`, MIP-0093 §5.1): agreement
numbers between the two forecasts, never a verdict, because no buoy truth is attached yet.
-}

import Dec exposing (required)
import Json.Decode as D exposing (Decoder)


type alias Lead =
    { validTime : String
    , leadH : Int
    , biasCm : Float
    , maeCm : Float
    , rmseCm : Float
    , p95Cm : Float
    , within20 : Float
    , meanAbsDirDeg : Float
    , cells : Int
    }


type alias Scores =
    { runInit : String
    , modelA : String
    , modelB : String
    , directionFloorCm : Float
    , leads : List Lead
    }


leadDecoder : Decoder Lead
leadDecoder =
    D.succeed Lead
        |> required "valid_time" D.string
        |> required "lead_h" D.int
        |> required "bias_cm" D.float
        |> required "mae_cm" D.float
        |> required "rmse_cm" D.float
        |> required "p95_cm" D.float
        |> required "within_20cm" D.float
        |> required "mean_abs_dir_deg" D.float
        |> required "cells" D.int


decoder : Decoder Scores
decoder =
    D.succeed Scores
        |> required "run_init" D.string
        |> required "model_a" D.string
        |> required "model_b" D.string
        |> required "direction_floor_cm" D.float
        |> required "leads" (D.list leadDecoder)
