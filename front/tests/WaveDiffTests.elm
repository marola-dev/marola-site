module WaveDiffTests exposing (suite)

{-| The third layer's arithmetic (MIP-0093 §5.3): the circular direction, the agreement numbers of a
hand-computed pair, and the two class edges.
-}

import Array
import Expect
import Test exposing (Test, describe, test)
import WaveDiff
import WaveField exposing (Grid(..), Step)


step : List (Maybe Float) -> List (Maybe Float) -> Step
step hs dirs =
    { validTime = "2026-12-02T03:00:00Z"
    , leadH = 3
    , grid = Structured { lon0 = -49.0, lat0 = -30.0, dx = 0.25, dy = 0.25, nx = 2, ny = 2 }
    , hsCm = Array.fromList hs
    , tpS = Array.fromList [ Just 9.0, Just 10.0, Just 11.0, Just 12.0 ]
    , dirDeg = Array.fromList dirs
    , u10Cms = Array.fromList [ Just 400.0, Just 400.0, Just 400.0, Just 400.0 ]
    , v10Cms = Array.fromList [ Just -100.0, Just -100.0, Just -100.0, Just -100.0 ]
    }


own : Step
own =
    step [ Just 100, Just 200, Just 50, Just 60 ] [ Just 355, Just 90, Just 10, Just 200 ]


gfs : Step
gfs =
    step [ Just 90, Just 180, Just 40, Just 20 ] [ Just 5, Just 90, Just 20, Just 210 ]


close : Float -> Float -> Bool
close a b =
    abs (a - b) < 1.0e-6


suite : Test
suite =
    describe "WaveDiff"
        [ describe "deltaDir"
            [ test "crosses the 360 to 0 wrap" <|
                \_ ->
                    Expect.equal (WaveDiff.deltaDir 355 5) 10
            , test "is symmetric" <|
                \_ ->
                    Expect.equal (WaveDiff.deltaDir 5 355) (WaveDiff.deltaDir 355 5)
            ]
        , describe "classOf"
            [ test "0.2 m is agree, a hair above is close" <|
                \_ ->
                    Expect.equal ( WaveDiff.classOf 20, WaveDiff.classOf 20.1 ) ( "agree", "close" )
            , test "0.5 m is close, a hair above is apart" <|
                \_ ->
                    Expect.equal ( WaveDiff.classOf 50, WaveDiff.classOf 50.1 ) ( "close", "apart" )
            ]
        , describe "compare"
            [ test "bias, MAE, RMSE, p95 and the agree share of a hand-computed pair" <|
                \_ ->
                    case WaveDiff.compare own gfs of
                        Just summary ->
                            Expect.all
                                [ \s -> Expect.equal (close s.biasCm 20) True
                                , \s -> Expect.equal (close s.maeCm 20) True
                                , \s -> Expect.equal (close s.rmseCm (sqrt 550)) True
                                , \s -> Expect.equal (close s.p95Cm 40) True
                                , \s -> Expect.equal (close s.within20 75) True
                                , \s -> Expect.equal s.cells 4
                                ]
                                summary

                        Nothing ->
                            Expect.fail "the pair did not compare"
            , test "a direction is compared only above both heights' 0.5 m floor" <|
                \_ ->
                    case WaveDiff.compare own gfs of
                        Just summary ->
                            Expect.equal (close summary.meanAbsDirDeg 5) True

                        Nothing ->
                            Expect.fail "the pair did not compare"
            , test "two different grids do not compare" <|
                \_ ->
                    let
                        other =
                            { gfs | grid = Unstructured { lon = [ -48.0 ], lat = [ -27.0 ] } }
                    in
                    Expect.equal (WaveDiff.compare own other) Nothing
            ]
        ]
