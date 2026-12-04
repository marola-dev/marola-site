module WaveDiff exposing (Summary, classOf, compare, deltaDir, fieldJson)

{-| The difference layer (MIP-0093 §5.3): the two decoded fields, cell by cell, and the agreement
numbers a lead can carry. A difference is not a score: without buoy truth it says nothing about
which forecast is closer to the sea, so no function here returns a winner.
-}

import Config
import I18n exposing (Locale)
import Json.Encode as E
import Language exposing (Language(..))
import WaveColour
import WaveField exposing (Grid(..), Step)


type alias Summary =
    { biasCm : Float
    , maeCm : Float
    , rmseCm : Float
    , p95Cm : Float
    , within20 : Float
    , meanAbsDirDeg : Float
    , cells : Int
    }


{-| The third layer's reading of one cell: within 0.2 m, within 0.5 m, or apart.
-}
classOf : Float -> String
classOf absCm =
    if absCm <= 20 then
        "agree"

    else if absCm <= 50 then
        "close"

    else
        "apart"


{-| The smaller angle between two bearings, in degrees.
-}
deltaDir : Float -> Float -> Float
deltaDir a b =
    let
        d =
            abs (a - b)
    in
    min d (360 - d)


type alias Pair =
    { d : Float
    , a : WaveField.Reading
    , b : WaveField.Reading
    }


pairs : Step -> Step -> List Pair
pairs a b =
    if WaveField.pointCount a.grid /= WaveField.pointCount b.grid then
        []

    else
        List.range 0 (WaveField.pointCount a.grid - 1)
            |> List.filterMap
                (\index ->
                    case ( WaveField.reading a index, WaveField.reading b index ) of
                        ( Just ra, Just rb ) ->
                            Just { d = ra.hsCm - rb.hsCm, a = ra, b = rb }

                        _ ->
                            Nothing
                )


{-| `Nothing` when the two steps do not share a grid (or no cell has both heights).
-}
compare : Step -> Step -> Maybe Summary
compare a b =
    let
        found =
            pairs a b

        n =
            List.length found
    in
    if n == 0 then
        Nothing

    else
        let
            sum f =
                List.sum (List.map f found)

            mean f =
                sum f / toFloat n

            absDirs =
                List.filter (\p -> p.a.hsCm >= 50 && p.b.hsCm >= 50) found

            sorted =
                List.sort (List.map (\p -> abs p.d) found)

            p95 =
                List.head (List.drop (max 0 (ceiling (0.95 * toFloat n) - 1)) sorted)
                    |> Maybe.withDefault 0
        in
        Just
            { biasCm = mean .d
            , maeCm = sum (\p -> abs p.d) / toFloat n
            , rmseCm = sqrt (sum (\p -> p.d * p.d) / toFloat n)
            , p95Cm = p95
            , within20 = 100 * toFloat (List.length (List.filter (\p -> abs p.d <= 20) found)) / toFloat n
            , meanAbsDirDeg =
                if List.isEmpty absDirs then
                    0

                else
                    List.sum (List.map (\p -> deltaDir p.a.dirDeg p.b.dirDeg) absDirs) / toFloat (List.length absDirs)
            , cells = n
            }


nullable : Maybe Float -> E.Value
nullable value =
    case value of
        Just n ->
            E.float n

        Nothing ->
            E.null


difference : Step -> Step -> Int -> Maybe Float
difference a b index =
    case ( WaveField.reading a index, WaveField.reading b index ) of
        ( Just ra, Just rb ) ->
            Just (ra.hsCm - rb.hsCm)

        _ ->
            Nothing


dirs : Step -> Int -> E.Value
dirs step index =
    nullable (Maybe.map .dirDeg (WaveField.reading step index))


dots : Step -> Step -> E.Value
dots a b =
    E.list
        (\index ->
            E.object
                [ ( "lon", E.float (Tuple.first (Maybe.withDefault ( 0, 0 ) (WaveField.pointAt b.grid index))) )
                , ( "lat", E.float (Tuple.second (Maybe.withDefault ( 0, 0 ) (WaveField.pointAt b.grid index))) )
                , ( "c"
                  , E.string
                        (WaveColour.colour Config.waveDiffRamp
                            (0.5 + 0.5 * clamp -1 1 (Maybe.withDefault 0 (difference a b index) / 20))
                        )
                  )
                ]
        )
        (List.filter (\index -> difference a b index /= Nothing) (List.range 0 (WaveField.pointCount b.grid - 1)))


{-| The third layer's payload: the difference in centimetres, the same grid and ramp as the two
sources, and the text its hover needs.
-}
fieldJson : Locale -> String -> String -> Step -> Step -> String
fieldJson locale aModel bModel a b =
    let
        grid =
            b.grid

        labels =
            E.object
                [ ( "height", E.string (I18n.t locale "wave.unit.height" []) )
                , ( "period", E.string (I18n.t locale "wave.unit.period" []) )
                , ( "from", E.string (I18n.t locale "wave.unit.from" []) )
                , ( "ago", E.string (I18n.t locale "wave.diff.ago" []) )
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

        popup =
            E.object
                [ ( "title", E.string (I18n.t locale "wave.diff.popup" [ I18n.arg "a" aModel, I18n.arg "b" bModel ]) )
                , ( "note", E.string (I18n.t locale "wave.diff.note" []) )
                , ( "source", E.string (I18n.t locale "wave.diff.source" []) )
                , ( "source_url", E.string "https://github.com/marola-dev/marola-site" )
                , ( "disclaimer", E.string (I18n.t locale "wave.popup.disclaimer" []) )
                ]

        base =
            [ ( "kind", E.string "wave-diff" )
            , ( "a_model", E.string aModel )
            , ( "b_model", E.string bModel )
            , ( "valid_time", E.string b.validTime )
            , ( "lead_h", E.int b.leadH )
            , ( "grid", WaveField.encodeGrid grid )
            , ( "d_cm", E.list (\i -> nullable (difference a b i)) (List.range 0 (WaveField.pointCount grid - 1)) )
            , ( "a_cm", E.list (\i -> nullable (Maybe.map .hsCm (WaveField.reading a i))) (List.range 0 (WaveField.pointCount grid - 1)) )
            , ( "b_cm", E.list (\i -> nullable (Maybe.map .hsCm (WaveField.reading b i))) (List.range 0 (WaveField.pointCount grid - 1)) )
            , ( "a_dir", E.list (dirs a) (List.range 0 (WaveField.pointCount grid - 1)) )
            , ( "b_dir", E.list (dirs b) (List.range 0 (WaveField.pointCount grid - 1)) )
            , ( "max_cm", E.float 20 )
            , ( "ramp", E.list E.string Config.waveDiffRamp )
            , ( "labels", labels )
            , ( "popup", popup )
            ]
    in
    case WaveField.box grid of
        Just box ->
            E.object
                (base
                    ++ [ ( "w", E.int (nx grid) )
                       , ( "h", E.int (ny grid) )
                       , ( "x0", E.float box.x0 )
                       , ( "y0", E.float box.y0 )
                       , ( "x1", E.float box.x1 )
                       , ( "y1", E.float box.y1 )
                       ]
                )
                |> E.encode 0

        Nothing ->
            E.object (base ++ [ ( "dots", dots a b ) ]) |> E.encode 0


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
