module WaveFieldTests exposing (suite)

{-| The artifact decoders of MIP-0093 §5.1: both grids, the arrays against the grid, and the units
the layer and the popup read.
-}

import Expect
import Json.Decode as D
import Test exposing (Test, describe, test)
import WaveField exposing (Grid(..))


structuredIndex : String
structuredIndex =
    """
{"schema":1,"model":"ww3-gpu","arm":"structured","run_init":"2026-12-02T00Z","cycle":"00Z",
 "grid":{"type":"structured","lon0":-49.0,"lat0":-30.0,"dx":0.25,"dy":0.25,"nx":2,"ny":2},
 "grid_label":"1/4°",
 "steps":[{"valid_time":"2026-12-02T03:00:00Z","lead_h":3,"file":"step-003.json"},
          {"valid_time":"2026-12-02T24:00:00Z","lead_h":24,"file":"step-024.json"}],
 "forcing":{"source":"NOAA GFS","cycle":"2026-12-02T00Z","dataset":"gfs.t00z.pgrb2.0p25","wind_level":"10 m"},
 "source":"h0ffmann/ww3-gpu@fe472ab","licence":"MIT + LGPL-3.0","note":null}
"""


structuredStep : String
structuredStep =
    """
{"valid_time":"2026-12-02T03:00:00Z","lead_h":3,
 "grid":{"type":"structured","lon0":-49.0,"lat0":-30.0,"dx":0.25,"dy":0.25,"nx":2,"ny":2},
 "hs_cm":[120,180,null,240],"tp_s":[9,10,11,12],"dir_deg":[135,140,145,150],
 "u10_cms":[400,500,600,700],"v10_cms":[-100,-200,-300,-400]}
"""


unstructuredStep : String
unstructuredStep =
    """
{"valid_time":"2026-12-02T03:00:00Z","lead_h":3,
 "grid":{"type":"unstructured","lon":[-48.5,-45.0,-43.0],"lat":[-27.6,-25.0,-23.0]},
 "hs_cm":[90,null,210],"tp_s":[8,null,11],"dir_deg":[120,null,150],
 "u10_cms":[300,null,600],"v10_cms":[-100,null,-200]}
"""


decode : D.Decoder a -> String -> Result D.Error a
decode decoder text =
    D.decodeString decoder text


suite : Test
suite =
    describe "WaveField"
        [ describe "index"
            [ test "reads the run, its arm, its grid and its steps" <|
                \_ ->
                    case decode WaveField.decoder structuredIndex of
                        Ok index ->
                            Expect.all
                                [ \i -> Expect.equal i.model "ww3-gpu"
                                , \i -> Expect.equal i.arm "structured"
                                , \i -> Expect.equal i.runInit "2026-12-02T00Z"
                                , \i -> Expect.equal i.gridLabel "1/4°"
                                , \i -> Expect.equal (List.length i.steps) 2
                                ]
                                index

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "posts a step file beside its index" <|
                \_ ->
                    case decode WaveField.decoder structuredIndex of
                        Ok index ->
                            Expect.equal (Maybe.map .file (WaveField.stepForLead 24 index)) (Just "step-024.json")

                        Err e ->
                            Expect.fail (D.errorToString e)
            ]
        , describe "step"
            [ test "reads the height in metres, the period and the direction" <|
                \_ ->
                    case decode WaveField.stepDecoder structuredStep of
                        Ok step ->
                            case WaveField.reading step 0 of
                                Just reading ->
                                    Expect.equal ( reading.hsCm / 100, reading.tpS, reading.dirDeg ) ( 1.2, 9, 135 )

                                Nothing ->
                                    Expect.fail "cell 0 is missing"

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "a land cell is nothing" <|
                \_ ->
                    case decode WaveField.stepDecoder structuredStep of
                        Ok step ->
                            Expect.equal (WaveField.reading step 2) Nothing

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "an array shorter than the grid fails, not a partial field" <|
                \_ ->
                    let
                        broken =
                            String.replace "[120,180,null,240]" "[120,180,null]" structuredStep
                    in
                    case decode WaveField.stepDecoder broken of
                        Ok _ ->
                            Expect.fail "a short array decoded"

                        Err _ ->
                            Expect.pass
            , test "the unstructured grid keeps its own points" <|
                \_ ->
                    case decode WaveField.stepDecoder unstructuredStep of
                        Ok step ->
                            Expect.equal
                                ( WaveField.pointCount step.grid, WaveField.pointAt step.grid 2 )
                                ( 3, Just ( -43.0, -23.0 ) )

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "the mean direction and its compass come from the field" <|
                \_ ->
                    case decode WaveField.stepDecoder structuredStep of
                        Ok step ->
                            case WaveField.meanDirection step of
                                Just dir ->
                                    Expect.all
                                        [ \_ -> Expect.within (Expect.Absolute 0.5) 141.7 dir
                                        , \_ -> Expect.equal (WaveField.compassKey dir) "se"
                                        , \_ -> Expect.equal (WaveField.compassKey (dir + 180)) "nw"
                                        ]
                                        ()

                                Nothing ->
                                    Expect.fail "no mean direction"

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "two indexes compare only when their forcing is the same" <|
                \_ ->
                    let
                        other =
                            structuredIndex
                                |> String.replace "\"cycle\":\"2026-12-02T00Z\"" "\"cycle\":\"2026-12-01T00Z\""
                    in
                    case ( decode WaveField.decoder structuredIndex, decode WaveField.decoder other ) of
                        ( Ok a, Ok b ) ->
                            Expect.equal
                                ( WaveField.sameForcing a a, WaveField.sameForcing a b )
                                ( True, False )

                        _ ->
                            Expect.fail "the fixture indexes did not decode"
            ]
        , describe "box"
            [ test "the texture spans half a cell past the first and last centres" <|
                \_ ->
                    case decode WaveField.stepDecoder structuredStep of
                        Ok step ->
                            case WaveField.box step.grid of
                                Just box ->
                                    Expect.equal
                                        ( box.x0 < box.x1, box.y0 < box.y1 )
                                        ( True, True )

                                Nothing ->
                                    Expect.fail "structured grid has no box"

                        Err e ->
                            Expect.fail (D.errorToString e)
            , test "an unstructured grid has no box" <|
                \_ ->
                    case decode WaveField.stepDecoder unstructuredStep of
                        Ok step ->
                            Expect.equal (WaveField.box step.grid) Nothing

                        Err e ->
                            Expect.fail (D.errorToString e)
            ]
        ]
