module FlowData exposing (json)

{-| The GFS wind grid or the legacy wave field at the beach slider's hour, in the flat arrays
`flow_layer_ffi.mjs` samples every frame.
-}

import Array
import Beach
import Config
import Flow exposing (Cell, Reading)
import Json.Encode as E
import Layer
import Model exposing (Model, WindState(..))
import WindField


waveReadings : Model -> List Reading
waveReadings model =
    Model.beaches model
        |> List.filterMap
            (\b ->
                Beach.hourEntry b (Beach.shown b model.selection)
                    |> Maybe.map (\entry -> { lon = b.lon, lat = b.lat, mag = entry.waveM, dir = b.sea.waveDirDeg })
            )


{-| `v` rounded to 4 decimals, half to even.
-}
round4 : Float -> Float
round4 v =
    let
        n =
            v * 10000

        i =
            toFloat (floor n)

        f =
            n - i

        r =
            if f > 0.5 - 1.0e-8 && f < 0.5 + 1.0e-8 then
                if modBy 2 (floor n) == 0 then
                    i

                else
                    i + 1

            else
                toFloat (round n)
    in
    r / 10000


rounded : (Cell -> Float) -> List Cell -> E.Value
rounded pick cells =
    E.list (pick >> round4 >> E.float) cells


json : Model -> String
json model =
    case model.layer of
        Layer.Wind ->
            case model.wind of
                WindReady forecast lead ->
                    forecast.steps
                        |> List.filter (\step -> step.leadH == lead)
                        |> List.head
                        |> Maybe.map (WindField.json forecast.grid)
                        |> Maybe.withDefault "null"

                _ ->
                    "null"

        Layer.Waves ->
            waveField model

        _ ->
            "null"


waveField : Model -> String
waveField model =
    case Flow.buildField (waveReadings model) 3 of
        Nothing ->
            "null"

        Just f ->
            let
                cells =
                    Array.toList f.cells
            in
            E.object
                [ ( "kind", E.string (Layer.key model.layer) )
                , ( "w", E.int f.w )
                , ( "h", E.int f.h )
                , ( "x0", E.float f.x0 )
                , ( "x1", E.float f.x1 )
                , ( "y0", E.float f.y0 )
                , ( "y1", E.float f.y1 )
                , ( "u", rounded .u cells )
                , ( "v", rounded .v cells )
                , ( "m", rounded .m cells )
                , ( "a", rounded .a cells )
                , ( "ramp", E.list E.string Config.waveRamp )
                ]
                |> E.encode 0
