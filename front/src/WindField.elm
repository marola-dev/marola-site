module WindField exposing (Forecast, Step, decoder, json)

import Array exposing (Array)
import Config
import Dec exposing (required)
import Json.Decode as D exposing (Decoder)
import Json.Encode as E
import WaveField exposing (Grid(..))


type alias Forecast =
    { runInit : String
    , grid : Grid
    , steps : List Step
    }


type alias Step =
    { leadH : Int
    , validTime : String
    , east : Array Int
    , north : Array Int
    }


decoder : Decoder Forecast
decoder =
    D.field "schema" D.int
        |> D.andThen
            (\schema ->
                if schema == 1 then
                    D.succeed Forecast
                        |> required "run_init" D.string
                        |> required "grid" WaveField.gridDecoder
                        |> required "steps" (D.list stepDecoder)
                        |> D.andThen validate

                else
                    D.fail "unsupported wind forecast schema"
            )


stepDecoder : Decoder Step
stepDecoder =
    D.succeed Step
        |> required "lead_h" D.int
        |> required "valid_time" D.string
        |> required "u10_cms" (D.array D.int)
        |> required "v10_cms" (D.array D.int)


validate : Forecast -> Decoder Forecast
validate forecast =
    case ( forecast.grid, forecast.steps ) of
        ( Structured grid, first :: _ ) ->
            let
                count =
                    WaveField.pointCount forecast.grid

                complete step =
                    Array.length step.east == count && Array.length step.north == count
            in
            if grid.nx > 0 && grid.ny > 0 && grid.dx > 0 && grid.dy > 0 && first.leadH >= 0 && List.map .leadH forecast.steps == List.range first.leadH (first.leadH + 23) && List.all complete forecast.steps then
                D.succeed forecast

            else
                D.fail "expected a structured wind grid with 24 consecutive hourly forecasts"

        _ ->
            D.fail "wind forecast has no structured grid or steps"


{-| NOAA's rows start in the south. The flow texture starts in the north and its vectors point
where the wind blows. Its separate speed ramp is in km/h.
-}
json : Grid -> Step -> String
json grid step =
    case ( grid, WaveField.box grid ) of
        ( Structured g, Just box ) ->
            let
                northFirst components =
                    flipRows g.nx g.ny (Array.toList components) []
                        |> List.concat
                        |> List.map (\value -> toFloat value * 36 / 1000)

                east =
                    northFirst step.east

                north =
                    northFirst step.north

                speeds =
                    List.map2 (\u v -> min 1 (sqrt (u * u + v * v) / 40)) east north
            in
            E.object
                [ ( "kind", E.string "wind" )
                , ( "w", E.int g.nx )
                , ( "h", E.int g.ny )
                , ( "x0", E.float box.x0 )
                , ( "y0", E.float box.y0 )
                , ( "x1", E.float box.x1 )
                , ( "y1", E.float box.y1 )
                , ( "south", E.float (g.lat0 - g.dy / 2) )
                , ( "north", E.float (g.lat0 + (toFloat g.ny - 0.5) * g.dy) )
                , ( "u", E.list E.float east )
                , ( "v", E.list E.float north )
                , ( "m", E.list E.float speeds )
                , ( "a", E.list (\_ -> E.int 1) speeds )
                , ( "ramp", E.list E.string Config.windRamp )
                ]
                |> E.encode 0

        _ ->
            "null"


flipRows : Int -> Int -> List a -> List (List a) -> List (List a)
flipRows width rows components acc =
    if rows <= 0 then
        acc

    else
        flipRows width (rows - 1) (List.drop width components) (List.take width components :: acc)
