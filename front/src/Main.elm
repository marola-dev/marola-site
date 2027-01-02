port module Main exposing (main)

{-| The page's entry point: `Update` runs the page, and this module carries out the effects it
asks for. Requests and focus are Elm's own (elm/http, Browser.Dom); the rest goes through two
ports, because `ports.js` holds what Elm has no binding for: MapLibre, WebGL, geolocation, the
browser's storage and history, the document's language, and alerts (ADR 0007).
-}

import Alerts
import Area
import Browser
import Browser.Dom
import Browser.Events
import Chat
import Config
import Effect exposing (Effect(..))
import Http
import I18n
import Json.Decode as D
import Json.Encode as E
import Language
import MapJson
import Model exposing (Model)
import Msg exposing (Msg(..))
import Platforms
import Task
import Trails
import Update
import View.Page
import WaterFile
import Waterways
import WaveField
import WaveScores
import WindField
import Wire exposing (Request(..))


port toJs : E.Value -> Cmd msg


port fromJs : (D.Value -> msg) -> Sub msg


main : Program D.Value Model Msg
main =
    Browser.element
        { init = \flags -> Update.init (Wire.env flags) |> withEffects
        , update = \msg model -> Update.update msg model |> withEffects
        , view = View.Page.view
        , subscriptions = subscriptions
        }


{-| The map events, and the pointer while a drag of the player is on: Elm's own subscriptions, so
the drag itself stays in the update, testable (ADR 0007).
-}
subscriptions : Model -> Sub Msg
subscriptions model =
    Sub.batch
        ([ fromJs incoming
         , Browser.Events.onKeyDown
            (D.field "key" D.string
                |> D.andThen
                    (\key ->
                        if key == "Escape" then
                            D.succeed WaveScoresClosed

                        else
                            D.fail "not Escape"
                    )
            )
         ]
            ++ (case model.playerDrag of
                    Just _ ->
                        [ Browser.Events.onMouseMove (D.map2 PlayerDragged (D.field "pageX" D.int) (D.field "pageY" D.int))
                        , Browser.Events.onMouseUp (D.succeed PlayerDragEnded)
                        ]

                    Nothing ->
                        []
               )
        )


withEffects : ( Model, List Effect ) -> ( Model, Cmd Msg )
withEffects ( model, effects ) =
    ( model, Cmd.batch (List.map run effects) )


send : String -> List ( String, E.Value ) -> Cmd msg
send kind fields =
    toJs (E.object (( "kind", E.string kind ) :: fields))


{-| A GET whose answer reaches `answered` as the ports once sent it: status 0 with the body, -1 for
a network failure, else the HTTP status.
-}
fetch : Request -> Cmd Msg
fetch request =
    Http.get
        { url = Wire.requestUrl request
        , expect = Http.expectStringResponse (answered request) (\response -> Ok (statusOf response))
        }


statusOf : Http.Response String -> ( Int, String )
statusOf response =
    case response of
        Http.GoodStatus_ _ body ->
            ( 0, body )

        Http.BadStatus_ metadata _ ->
            ( metadata.statusCode, "" )

        Http.BadUrl_ _ ->
            ( -1, "" )

        Http.Timeout_ ->
            ( -1, "" )

        Http.NetworkError_ ->
            ( -1, "" )


text : String -> String -> List ( String, E.Value )
text name value =
    [ ( name, E.string value ) ]


run : Effect -> Cmd Msg
run effect =
    case effect of
        FetchCatalog language ->
            fetch (Catalog language)

        CheckChat ->
            Http.request
                { method = "GET"
                , headers = []
                , url = "./api/chat/health"
                , body = Http.emptyBody
                , expect = Http.expectStringResponse (Result.withDefault False >> Chat.Health >> ChatMessage) (Chat.healthy >> Ok)
                , timeout = Just 4000
                , tracker = Nothing
                }

        AskChat lang payload ->
            Http.request
                { method = "POST"
                , headers = []
                , url = "./api/chat"
                , body = Http.jsonBody payload
                , expect = Http.expectStringResponse (Result.withDefault Chat.Offline >> Chat.Received lang >> ChatMessage) (Chat.response >> Ok)
                , timeout = Just 25000
                , tracker = Nothing
                }

        FetchAreas ->
            fetch Areas

        FetchLatest area ->
            fetch (Latest area)

        FetchBoard area day file ->
            fetch (BoardFile area day file)

        FetchTrails area ->
            fetch (TrailsFile area)

        FetchWater area ->
            fetch (WaterFile area)

        FetchWaterways name ->
            fetch (WaterwaysFile name)

        FetchAlerts ->
            fetch AlertsFile

        FetchPlatforms ->
            fetch PlatformsFile

        FetchWind ->
            fetch WindFile

        FetchWaveLatest ->
            fetch WaveLatest

        FetchWaveFile path ->
            fetch (WaveFile path)

        ReplaceUrl path query ->
            send "replaceUrl" (text "path" path ++ text "query" query)

        SetDocument language title ->
            send "setDocument" (text "language" language ++ text "title" title)

        StoreLanguage language ->
            send "storeLanguage" (text "tag" (Language.tag language))

        InitMap lon lat zoom ->
            send "initMap" (text "json" (MapJson.mapConfig lon lat zoom))

        SyncMap json ->
            send "syncMap" (text "json" json)

        SetTrails json ->
            send "setTrails" (text "json" json)

        SetWaterways json ->
            send "setWaterways" (text "json" json)

        SetFlow json ->
            send "setFlow" (text "json" json)

        SetWavePeriod period ->
            send "setWavePeriod" [ ( "period", E.bool period ) ]

        SetWave json ->
            send "setWave" (text "json" json)

        MoveCamera view ->
            send "camera" (text "json" (MapJson.cameraJson view))

        Locate ->
            send "locate" []

        Alert message ->
            send "alert" (text "text" message)

        MovePlayer x y ->
            send "movePlayer" [ ( "x", E.int x ), ( "y", E.int y ) ]

        Focus id ->
            Task.attempt (\_ -> Ignored) (Browser.Dom.focus id)


{-| What `ports.js` sends back: a map event or a position.
-}
incoming : D.Value -> Msg
incoming value =
    D.decodeValue (D.field "kind" D.string |> D.andThen incomingOf) value
        |> Result.withDefault Ignored


incomingOf : String -> D.Decoder Msg
incomingOf kind =
    case kind of
        "map" ->
            D.map2 MapEvent (D.field "event" D.string) (D.field "arg" D.string)

        "located" ->
            D.map2 (\lat lon -> Located (Ok { lat = lat, lon = lon })) (D.field "lat" D.float) (D.field "lon" D.float)

        "locateFailed" ->
            D.map (Located << Err) (D.field "why" D.string)

        _ ->
            D.fail kind


armOf : String -> String
armOf path =
    if String.startsWith "global/" path then
        "global"

    else if String.contains "/gfs-wave/" path then
        "gfs"

    else
        "own"


answered : Request -> Result Never ( Int, String ) -> Msg
answered request result =
    let
        ( status, body ) =
            case result of
                Ok answer ->
                    answer

                Err impossible ->
                    never impossible

        decode decoder =
            Wire.decodeBody decoder status body
    in
    case request of
        Catalog language ->
            CatalogLoaded language (decode I18n.messagesDecoder)

        Areas ->
            AreasLoaded (decode Area.listDecoder)

        Latest area ->
            LatestLoaded area (decode Wire.days)

        BoardFile area day file ->
            BoardLoaded area day file (decode Wire.board)

        TrailsFile area ->
            TrailsFileLoaded area (decode Trails.decoder)

        WaterFile area ->
            WaterFileLoaded area (decode WaterFile.decoder)

        WaterwaysFile name ->
            WaterwaysLoaded name (decode Waterways.decoder)

        AlertsFile ->
            AlertsLoaded (decode Alerts.decoder)

        PlatformsFile ->
            PlatformsLoaded (decode Platforms.decoder)

        WindFile ->
            WindLoaded (decode WindField.decoder)

        WaveLatest ->
            WaveLatestLoaded (decode WaveField.latestDecoder)

        WaveFile path ->
            if path == "global/latest.json" then
                WaveGlobalLatestLoaded (decode WaveField.latestDecoder)

            else if String.endsWith "/scores.json" path then
                WaveScoresLoaded (decode WaveScores.decoder)

            else if String.endsWith "/index.json" path then
                WaveIndexLoaded (armOf path) (decode WaveField.decoder)

            else
                WaveStepLoaded (armOf path) (decode WaveField.stepDecoder)
