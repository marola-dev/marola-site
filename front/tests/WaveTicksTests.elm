module WaveTicksTests exposing (suite)

{-| The crest ticks of MIP-0093 §5.3: the bearing is `dir + 90°`, the segment is centred on the cell,
and the sampling and the height floor cull cells.
-}

import Array
import Expect
import Test exposing (Test, describe, test)
import WaveField exposing (Grid(..), Step)
import WaveTicks


step : Float -> List (Maybe Float) -> Step
step dir hs =
    { validTime = "2026-12-02T03:00:00Z"
    , leadH = 3
    , grid = Structured { lon0 = -49.0, lat0 = -30.0, dx = 0.25, dy = 0.25, nx = 2, ny = 2 }
    , hsCm = Array.fromList hs
    , tpS = Array.fromList [ Just 9.0, Just 9.0, Just 9.0, Just 9.0 ]
    , dirDeg = Array.fromList [ Just dir, Just dir, Just dir, Just dir ]
    , u10Cms = Array.fromList [ Just 400.0, Just 400.0, Just 400.0, Just 400.0 ]
    , v10Cms = Array.fromList [ Just -100.0, Just -100.0, Just -100.0, Just -100.0 ]
    }


near : Float -> Float -> Bool
near a b =
    abs (a - b) < 1.0e-9


suite : Test
suite =
    describe "WaveTicks"
        [ describe "bearing"
            [ test "a wave from the east has a north-south crest" <|
                \_ ->
                    Expect.equal (WaveTicks.bearing 90) 180
            , test "the turn wraps at 360" <|
                \_ ->
                    Expect.equal (WaveTicks.bearing 270) 0
            , test "a wave from the south-south-east turns the crest west" <|
                \_ ->
                    Expect.equal (WaveTicks.bearing 350) 80
            ]
        , describe "segments"
            [ test "one segment per valid cell" <|
                \_ ->
                    Expect.equal (List.length (WaveTicks.segments { every = 1, minHsCm = 20 } (step 90 [ Just 120, Just 180, Just 240, Just 300 ]))) 4
            , test "a wave from the east draws the tick north-south, centred on the cell" <|
                \_ ->
                    case WaveTicks.segments { every = 1, minHsCm = 20 } (step 90 [ Just 120, Just 180, Just 240, Just 300 ]) of
                        segment :: _ ->
                            case segment of
                                [ lon0, lat0, lon1, lat1 ] ->
                                    Expect.equal
                                        ( near lon0 lon1, min lat0 lat1 < -30.0, max lat0 lat1 > -30.0 )
                                        ( True, True, True )

                                _ ->
                                    Expect.fail "a segment is four numbers"

                        [] ->
                            Expect.fail "no segment"
            , test "every nth cell" <|
                \_ ->
                    Expect.equal (List.length (WaveTicks.segments { every = 2, minHsCm = 20 } (step 90 [ Just 120, Just 180, Just 240, Just 300 ]))) 2
            , test "a calm cell draws no tick" <|
                \_ ->
                    Expect.equal (List.length (WaveTicks.segments { every = 1, minHsCm = 20 } (step 90 [ Just 120, Just 10, Just 240, Just 300 ]))) 3
            , test "a land cell draws no tick" <|
                \_ ->
                    Expect.equal (List.length (WaveTicks.segments { every = 1, minHsCm = 20 } (step 90 [ Just 120, Nothing, Just 240, Just 300 ]))) 3
            ]
        ]
