module WaveField exposing
    ( Forcing
    , Grid(..)
    , Index
    , Latest
    , ModelRef
    , Reading
    , Step
    , StepRef
    , box
    , compassKey
    , decoder
    , encodeGrid
    , gridDecoder
    , isGlobal
    , latestDecoder
    , meanDirection
    , nameKey
    , pointAt
    , pointCount
    , reading
    , sameForcing
    , stepDecoder
    , stepForLead
    )

{-| The plotted field of one wave run (`waves/<run>/<model>/<arm>/`), as MIP-0093 §5.1 defines it:
an index with the run and its steps, and one file per step with the flat arrays.

The grid is the ww3-gpu one: `lon0` and `lat0` are the centre of the south-west cell, `dx` and `dy`
are positive, and the arrays run south to north, west to east. Heights are whole centimetres,
periods whole seconds, directions the degrees the waves come **from**, winds tenths of a metre per
second, all quantised by the producer.

-}

import Array exposing (Array)
import Dec exposing (required)
import Json.Decode as D exposing (Decoder)
import Json.Encode as E
import Mercator


{-| The points the two layers share.
-}
type Grid
    = Structured
        { lon0 : Float
        , lat0 : Float
        , dx : Float
        , dy : Float
        , nx : Int
        , ny : Int
        }
    | Unstructured
        { lon : List Float
        , lat : List Float
        }


type alias StepRef =
    { validTime : String
    , leadH : Int
    , file : String
    }


type alias Step =
    { validTime : String
    , leadH : Int
    , grid : Grid
    , hsCm : Array (Maybe Float)
    , tpS : Array (Maybe Float)
    , dirDeg : Array (Maybe Float)
    , u10Cms : Array (Maybe Float)
    , v10Cms : Array (Maybe Float)
    }


{-| The wind both runs were given. ww3-gpu is forced with the same GFS cycle and dataset as
GFS-Wave, so the comparison is the grid and its resolution, not the forcing.
-}
type alias Forcing =
    { source : String
    , cycle : String
    , dataset : String
    , windLevel : String
    }


type alias Index =
    { model : String
    , arm : String
    , runInit : String
    , cycle : String
    , grid : Grid
    , gridLabel : String
    , steps : List StepRef
    , forcing : Forcing
    , source : String
    , licence : String
    , note : Maybe String
    }


{-| One entry of `waves/latest.json`: which directory holds the model's index.
-}
type alias ModelRef =
    { model : String
    , arm : String
    , gridLabel : String
    , index : String
    }


type alias Latest =
    { runInit : String
    , generated : String
    , models : List ModelRef
    , scores : Maybe String
    }


type alias Reading =
    { hsCm : Float
    , tpS : Float
    , dirDeg : Float
    , u10Cms : Float
    , v10Cms : Float
    }


gridDecoder : Decoder Grid
gridDecoder =
    D.field "type" D.string
        |> D.andThen
            (\kind ->
                case kind of
                    "structured" ->
                        D.succeed
                            (\lon0 lat0 dx dy nx ny ->
                                Structured { lon0 = lon0, lat0 = lat0, dx = dx, dy = dy, nx = nx, ny = ny }
                            )
                            |> required "lon0" D.float
                            |> required "lat0" D.float
                            |> required "dx" D.float
                            |> required "dy" D.float
                            |> required "nx" D.int
                            |> required "ny" D.int

                    "unstructured" ->
                        D.map2 (\lon lat -> Unstructured { lon = lon, lat = lat })
                            (D.field "lon" (D.list D.float))
                            (D.field "lat" (D.list D.float))

                    other ->
                        D.fail ("unknown grid type " ++ other)
            )


stepRefDecoder : Decoder StepRef
stepRefDecoder =
    D.succeed StepRef
        |> required "valid_time" D.string
        |> required "lead_h" D.int
        |> required "file" D.string


forcingDecoder : Decoder Forcing
forcingDecoder =
    D.succeed Forcing
        |> required "source" D.string
        |> required "cycle" D.string
        |> required "dataset" D.string
        |> required "wind_level" D.string


decoder : Decoder Index
decoder =
    D.succeed Index
        |> required "model" D.string
        |> required "arm" D.string
        |> required "run_init" D.string
        |> required "cycle" D.string
        |> required "grid" gridDecoder
        |> required "grid_label" D.string
        |> required "steps" (D.list stepRefDecoder)
        |> required "forcing" forcingDecoder
        |> required "source" D.string
        |> required "licence" D.string
        |> Dec.andMap (Dec.optional "note" D.string)


{-| True only when the two indexes name the same GFS cycle, dataset and wind level.
-}
sameForcing : Index -> Index -> Bool
sameForcing a b =
    a.forcing == b.forcing


{-| The circular mean of the directions the waves come from, over the cells whose height is at
least 0.5 m. Direction on flat water is noise.
-}
meanDirection : Step -> Maybe Float
meanDirection step =
    let
        strong =
            List.filterMap (\index -> reading step index)
                (List.range 0 (pointCount step.grid - 1))
                |> List.filter (\r -> r.hsCm >= 50)
    in
    if List.isEmpty strong then
        Nothing

    else
        let
            radians =
                List.map (\r -> r.dirDeg * pi / 180) strong

            sinSum =
                List.sum (List.map sin radians)

            cosSum =
                List.sum (List.map cos radians)

            degrees =
                atan2 sinSum cosSum * 180 / pi
        in
        Just
            (if degrees < 0 then
                degrees + 360

             else
                degrees
            )


{-| The catalog key of a model's page name: `ww3-gpu` is Marola Wave, `gfs-wave` is NOAA GFS-Wave.
-}
nameKey : String -> String
nameKey model =
    if model == "ww3-gpu" then
        "wave.name.ww3"

    else
        "wave.name.gfs"


{-| The eight-point compass key of `dir.` in the catalog.
-}
compassKey : Float -> String
compassKey degrees =
    let
        keys =
            [ "n", "ne", "e", "se", "s", "sw", "w", "nw" ]
    in
    List.head (List.drop (modBy 8 (round (degrees / 45))) keys) |> Maybe.withDefault "n"


modelRefDecoder : Decoder ModelRef
modelRefDecoder =
    D.succeed ModelRef
        |> required "model" D.string
        |> required "arm" D.string
        |> required "grid_label" D.string
        |> required "index" D.string


latestDecoder : Decoder Latest
latestDecoder =
    D.succeed Latest
        |> required "run_init" D.string
        |> required "generated" D.string
        |> required "models" (D.list modelRefDecoder)
        |> Dec.andMap (Dec.optional "scores" D.string)


stepDecoder : Decoder Step
stepDecoder =
    D.succeed Step
        |> required "valid_time" D.string
        |> required "lead_h" D.int
        |> required "grid" gridDecoder
        |> required "hs_cm" arrayDecoder
        |> required "tp_s" arrayDecoder
        |> required "dir_deg" arrayDecoder
        |> required "u10_cms" arrayDecoder
        |> required "v10_cms" arrayDecoder
        |> D.andThen
            (\step ->
                let
                    n =
                        pointCount step.grid

                    same list =
                        Array.length list == n
                in
                if same step.hsCm && same step.tpS && same step.dirDeg && same step.u10Cms && same step.v10Cms then
                    D.succeed step

                else
                    D.fail "the step's arrays do not match its grid"
            )


arrayDecoder : Decoder (Array (Maybe Float))
arrayDecoder =
    D.array (D.nullable D.float)


pointCount : Grid -> Int
pointCount grid =
    case grid of
        Structured g ->
            g.nx * g.ny

        Unstructured g ->
            min (List.length g.lon) (List.length g.lat)


{-| The centre of the cell at `index`, in degrees.
-}
pointAt : Grid -> Int -> Maybe ( Float, Float )
pointAt grid index =
    if index < 0 then
        Nothing

    else
        case grid of
            Structured g ->
                if index >= g.nx * g.ny then
                    Nothing

                else
                    Just
                        ( g.lon0 + toFloat (modBy g.nx index) * g.dx
                        , g.lat0 + toFloat (index // g.nx) * g.dy
                        )

            Unstructured g ->
                case ( listAt index g.lon, listAt index g.lat ) of
                    ( Just lon, Just lat ) ->
                        Just ( lon, lat )

                    _ ->
                        Nothing


listAt : Int -> List a -> Maybe a
listAt index list =
    List.head (List.drop index list)


nth : Int -> Array (Maybe Float) -> Maybe Float
nth index values =
    Array.get index values |> Maybe.withDefault Nothing


{-| The cell's numbers, or nothing when any of them is missing (a land cell).
-}
reading : Step -> Int -> Maybe Reading
reading step index =
    Maybe.map5
        (\hs tp dir u v ->
            { hsCm = hs
            , tpS = tp
            , dirDeg = dir
            , u10Cms = u
            , v10Cms = v
            }
        )
        (nth index step.hsCm)
        (nth index step.tpS)
        (nth index step.dirDeg)
        (nth index step.u10Cms)
        (nth index step.v10Cms)


{-| The index's step at a lead, else the one closest to it.
-}
stepForLead : Int -> Index -> Maybe StepRef
stepForLead lead index =
    let
        exact =
            List.filter (\s -> s.leadH == lead) index.steps

        closest =
            List.sortBy (\s -> abs (s.leadH - lead)) index.steps
    in
    case ( exact, closest ) of
        ( found :: _, _ ) ->
            Just found

        ( [], found :: _ ) ->
            Just found

        _ ->
            Nothing


isGlobal : Grid -> Bool
isGlobal grid =
    case grid of
        Structured g ->
            abs (g.dx * toFloat g.nx - 360)
                < 0.000001
                && g.dy
                > 0
                && g.lat0
                - g.dy
                / 2
                <= -60
                && g.lat0
                + (toFloat g.ny - 0.5)
                * g.dy
                >= 60

        Unstructured _ ->
            False


{-| The field texture's box in Mercator unit space: north-west to south-east, cell centres at the
edges.
-}
box : Grid -> Maybe { x0 : Float, y0 : Float, x1 : Float, y1 : Float }
box grid =
    case grid of
        Structured g ->
            Just
                { x0 =
                    if isGlobal grid then
                        0

                    else
                        Mercator.x (g.lon0 - g.dx / 2)
                , y0 = Mercator.y (g.lat0 + (toFloat g.ny - 0.5) * g.dy)
                , x1 =
                    if isGlobal grid then
                        1

                    else
                        Mercator.x (g.lon0 + (toFloat g.nx - 0.5) * g.dx)
                , y1 = Mercator.y (g.lat0 - g.dy / 2)
                }

        Unstructured _ ->
            Nothing


{-| The grid as the custom layer reads it for a click: the same fields the producer wrote.
-}
encodeGrid : Grid -> E.Value
encodeGrid grid =
    case grid of
        Structured g ->
            E.object
                [ ( "type", E.string "structured" )
                , ( "lon0", E.float g.lon0 )
                , ( "lat0", E.float g.lat0 )
                , ( "dx", E.float g.dx )
                , ( "dy", E.float g.dy )
                , ( "nx", E.int g.nx )
                , ( "ny", E.int g.ny )
                ]

        Unstructured g ->
            E.object
                [ ( "type", E.string "unstructured" )
                , ( "lon", E.list E.float g.lon )
                , ( "lat", E.list E.float g.lat )
                ]
