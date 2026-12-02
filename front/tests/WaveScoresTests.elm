module WaveScoresTests exposing (suite)

{-| The producer's scorecard (MIP-0093 §5.1): the file decodes with its units, a lead with no cells
still reads, and a missing file is a decode error, not a crash.
-}

import Expect
import Json.Decode as D
import Test exposing (Test, describe, test)
import WaveScores


sample : String
sample =
    """
{"schema":1,"run_init":"2026-12-02T00Z","model_a":"ww3-gpu","model_b":"gfs-wave","direction_floor_cm":50,
 "leads":[
  {"valid_time":"2026-12-02T03:00:00Z","lead_h":3,"bias_cm":2,"mae_cm":18,"rmse_cm":24,"p95_cm":41,"within_20cm":86,"mean_abs_dir_deg":6,"cells":1200},
  {"valid_time":"2026-12-02T06:00:00Z","lead_h":6,"bias_cm":0,"mae_cm":0,"rmse_cm":0,"p95_cm":0,"within_20cm":0,"mean_abs_dir_deg":0,"cells":0}
 ]}
"""


decode : String -> Result D.Error WaveScores.Scores
decode =
    D.decodeString WaveScores.decoder


suite : Test
suite =
    describe "WaveScores"
        [ test "reads the run, the pair and every lead" <|
            \_ ->
                case decode sample of
                    Ok scores ->
                        Expect.all
                            [ \s -> Expect.equal s.modelA "ww3-gpu"
                            , \s -> Expect.equal s.modelB "gfs-wave"
                            , \s -> Expect.equal s.directionFloorCm 50
                            , \s -> Expect.equal (List.length s.leads) 2
                            ]
                            scores

                    Err e ->
                        Expect.fail (D.errorToString e)
        , test "a lead keeps its units: cm, degrees and cells" <|
            \_ ->
                case decode sample of
                    Ok scores ->
                        case scores.leads of
                            lead :: _ ->
                                Expect.all
                                    [ \l -> Expect.equal l.biasCm 2
                                    , \l -> Expect.equal l.rmseCm 24
                                    , \l -> Expect.equal l.within20 86
                                    , \l -> Expect.equal l.meanAbsDirDeg 6
                                    , \l -> Expect.equal l.cells 1200
                                    ]
                                    lead

                            [] ->
                                Expect.fail "no lead"

                    Err e ->
                        Expect.fail (D.errorToString e)
        , test "a lead with no cells still decodes" <|
            \_ ->
                case decode sample of
                    Ok scores ->
                        Expect.equal (List.map .cells scores.leads) [ 1200, 0 ]

                    Err e ->
                        Expect.fail (D.errorToString e)
        , test "a missing file fails as a decode error" <|
            \_ ->
                case decode "" of
                    Ok _ ->
                        Expect.fail "an empty file decoded"

                    Err _ ->
                        Expect.pass
        ]
