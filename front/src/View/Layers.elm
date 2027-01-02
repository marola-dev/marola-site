module View.Layers exposing (key, player, rail)

{-| The rail of map layers and the key of the one on show.
-}

import DateFmt
import Html exposing (Html)
import Html.Attributes
import Html.Events
import Html.Keyed
import Icu
import Json.Decode as D
import Layer exposing (Layer)
import Model exposing (Model, Panel(..), WindState(..))
import Msg exposing (Msg(..))
import Playlist
import Raster
import Ui exposing (attr, cls, idAttr)
import View.Alerts
import View.Platforms
import View.WaveKey
import Words


{-| The iframe exists only while the player is open, so Spotify is not contacted before a click. The selector opens individual tracks. The original playlist link sits above it. The player sits beside
the layer rail, above the attribution, not inside the rail's scrolling box (which clipped it to a
sliver); the grip at its top edge drags it anywhere over the map: the drag lives in the update (Elm's
own pointer subscriptions); only the moved pixels, which the CSP keeps out of inline styles, go
through a port (ADR 0007).
-}
player : Model -> Html Msg
player model =
    if model.playlistOpen then
        Html.section [ idAttr "player", cls "player", attr "aria-label" (Words.t model "player.label") ]
            [ Html.span
                [ cls "grip"
                , attr "role" "button"
                , attr "tabindex" "0"
                , attr "aria-label" (Words.t model "player.drag")
                , attr "title" (Words.t model "player.drag")
                , Html.Events.preventDefaultOn "mousedown" (D.map2 PlayerDragStarted (D.field "pageX" D.int) (D.field "pageY" D.int) |> D.map (\m -> ( m, True )))
                ]
                []
            , Html.div [ cls "player-info" ]
                [ Html.a [ attr "href" Playlist.url, attr "target" "_blank", attr "rel" "noopener" ] [ Html.text "GREAT RESET ↗" ]
                , Html.span [ cls "credit" ] [ Html.text (Words.t model "player.credit") ]
                ]
            , Html.select [ attr "aria-label" (Words.t model "player.label"), Html.Events.onInput TrackSelected ]
                (List.map
                    (\( trackId, label ) ->
                        Html.option [ Html.Attributes.value trackId, Html.Attributes.selected (trackId == model.trackId) ] [ Html.text label ]
                    )
                    Playlist.tracks
                )
            , Html.iframe
                [ attr "src" ("https://open.spotify.com/embed/track/" ++ model.trackId ++ "?theme=0")
                , attr "title" (Words.t model "player.label")
                , attr "allow" "autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture"
                , attr "loading" "lazy"
                ]
                []
            ]

    else
        Html.section ([ idAttr "player", cls "player" ] ++ Ui.hidden True) []


iconOf : Layer -> String
iconOf layer =
    case layer of
        Layer.Alerts ->
            "alert"

        Layer.Wind ->
            "wind"

        Layer.Waves ->
            "waves"

        Layer.Water ->
            "droplet"

        Layer.Clouds ->
            "cloud"

        Layer.Sst ->
            "thermometer"

        Layer.Anomaly ->
            "pulse"

        Layer.Elnino ->
            "globe"

        Layer.WavesOwn ->
            "waves"

        Layer.WavesGfs ->
            "waves"

        Layer.WavesDiff ->
            "pulse"

        Layer.WavesScores ->
            "list"

        Layer.Platforms ->
            "rig"

        Layer.Off ->
            "list"


{-| The ww3-gpu layer is marola's own run, so its button wears the marola badge, favicon.png, the
same round mark as the nav; the GFS-Wave layer wears NOAA's own logo, so a visitor knows whose
forecast it is; the others keep the line icons.
-}
mark : Layer -> Html Msg
mark layer =
    if layer == Layer.WavesOwn then
        Html.i [ cls "logo-badge", attr "aria-hidden" "true" ] []

    else if layer == Layer.WavesGfs then
        Html.i [ cls "noaa-badge", attr "aria-hidden" "true" ] []

    else
        Words.icon (iconOf layer)


{-| A layer that is not built shows as "(soon)" and cannot be pressed.
-}
layerButton : Model -> Layer -> ( String, Html Msg )
layerButton model layer =
    let
        k =
            Layer.key layer

        enabled =
            Layer.enabled layer

        label =
            if enabled then
                Words.t model ("flow." ++ k)

            else
                Words.t model ("flow." ++ k ++ "_soon")

        tail =
            if enabled then
                [ Ui.onClick (LayerPressed layer) ]

            else
                [ cls "soon", Ui.flag "disabled" True ]
    in
    ( k
    , Html.button
        ([ attr "type" "button", attr "data-layer" k, attr "title" label, Words.pressed (model.layer == layer) ] ++ tail)
        [ mark layer, Html.span [] [ Html.text label ] ]
    )


toggle : Model -> String -> String -> Bool -> Msg -> ( String, Html Msg )
toggle model k iconName on message =
    ( k
    , Html.button
        [ attr "type" "button", attr "data-toggle" k, attr "title" (Words.t model ("flow." ++ k)), Words.pressed on, Ui.onClick message ]
        [ Words.icon iconName, Html.span [] [ Html.text (Words.t model ("flow." ++ k)) ] ]
    )


{-| Every child has a key so the buttons keep their DOM nodes when the page repaints.
-}
rail : Model -> Html Msg
rail model =
    let
        trailsList =
            ( "trails-list"
            , Html.button
                [ attr "type" "button"
                , attr "aria-controls" "trails-panel"
                , attr "data-panel" "trails"
                , attr "title" (Words.t model "trails.list")
                , Words.expanded (model.panel == TrailList)
                , Ui.onClick TrailPanelToggled
                ]
                [ Words.icon "list", Html.span [] [ Html.text (Words.t model "trails.list") ] ]
            )

        scuba =
            toggle model "scuba" "scuba" model.scuba ScubaToggled

        playlist =
            ( "playlist"
            , Html.button
                [ attr "type" "button"
                , attr "data-toggle" "playlist"
                , attr "aria-controls" "player"
                , attr "title" (Words.t model "controls.playlist_title")
                , Words.pressed model.playlistOpen
                , Ui.onClick PlaylistPressed
                ]
                [ Words.icon "music", Html.span [] [ Html.text (Words.t model "controls.playlist") ] ]
            )
    in
    Html.div
        [ idAttr "flow", cls "flow", attr "role" "group", attr "aria-label" (Words.t model "flow.label") ]
        [ Html.Keyed.node "div"
            [ cls "layers" ]
            ([ toggle model "beaches" "pin" model.showBeaches BeachesToggled
             , toggle model "trails" "footprints" model.showTrails TrailsToggled
             , trailsList
             , playlist
             , ( "sep", Html.span [ cls "sep", attr "aria-hidden" "true" ] [] )
             ]
                ++ List.map (layerButton model) Layer.all
                ++ [ scuba ]
            )
        ]


ends : String -> String -> Html Msg
ends left right =
    Html.span [ cls "ends" ] [ Html.span [] [ Html.text left ], Html.span [] [ Html.text right ] ]


ramp : String -> Html Msg
ramp kind =
    Html.span [ cls ("ramp " ++ kind), attr "aria-hidden" "true" ] []


{-| The day of the imagery, which is not the day of the board.
-}
whenText : Model -> Layer -> String
whenText model layer =
    case ( Raster.ofLayer layer, model.board ) of
        ( Just r, Just board ) ->
            Raster.day r board.today

        _ ->
            ""


dated : Model -> String -> Layer -> Html Msg
dated model k layer =
    let
        day =
            whenText model layer

        label =
            Words.t model k
    in
    Html.span []
        [ Html.text
            (if day == "" then
                label

             else
                label ++ " " ++ DateFmt.short day model.loc.language
            )
        ]


note : Model -> String -> Html Msg
note model k =
    Html.span [] [ Html.text (Words.t model k) ]


{-| The area's own file, when it has one: who sampled and when, so a dot never reads as today's.
-}
waterFileKey : Model -> List (Html Msg)
waterFileKey model =
    case model.waterFile of
        Model.WaterFileLoaded file ->
            [ Html.span []
                [ Html.text
                    (case file.season of
                        Just season ->
                            Words.ta model
                                "flow.key_water_season"
                                [ ( "source", Icu.Text file.source )
                                , ( "season", Icu.Text season )
                                , ( "when", Icu.Text (DateFmt.short file.sampledOn model.loc.language) )
                                ]

                        Nothing ->
                            Words.ta model
                                "flow.key_water_file"
                                [ ( "source", Icu.Text file.source )
                                , ( "when", Icu.Text (DateFmt.short file.sampledOn model.loc.language) )
                                ]
                    )
                ]
            ]
                ++ (case file.nextBulletin of
                        Just day ->
                            [ Html.span []
                                [ Html.text
                                    (Words.ta model
                                        "flow.key_water_next"
                                        [ ( "when", Icu.Text (DateFmt.short day model.loc.language) ) ]
                                    )
                                ]
                            ]

                        Nothing ->
                            []
                   )

        _ ->
            []


windKey : Model -> List (Html Msg)
windKey model =
    case model.wind of
        WindReady forecast lead ->
            let
                option step =
                    Html.option
                        ([ attr "value" (String.fromInt step.leadH) ]
                            ++ (if step.leadH == lead then
                                    [ attr "selected" "selected" ]

                                else
                                    []
                               )
                        )
                        [ Html.text (utcHour step.validTime) ]

                label =
                    Words.t model "flow.wind_valid"
            in
            [ ramp "wind"
            , ends "0" "40 km/h"
            , Html.span [] [ Html.text (Words.t model "flow.wind_gfs" ++ " · " ++ utcHour forecast.runInit) ]
            , Html.label [ cls "wave-lead wind-valid" ]
                [ Html.text label
                , Html.select
                    [ idAttr "wind-valid"
                    , Html.Events.on "change"
                        (D.at [ "target", "value" ] D.string
                            |> D.map (String.toInt >> Maybe.withDefault lead >> WindLeadPicked)
                        )
                    ]
                    (List.map option forecast.steps)
                ]
            ]

        WindMissing ->
            [ note model "flow.wind_gfs", note model "wave.key.no_run" ]

        _ ->
            [ note model "flow.wind_gfs", note model "wave.key.loading" ]


utcHour : String -> String
utcHour iso =
    String.left 10 iso ++ " " ++ String.slice 11 16 iso ++ " UTC"


{-| The key under the rail: what the colours mean, for the layer on show.
-}
key : Model -> Html Msg
key model =
    let
        shown =
            case model.layer of
                Layer.Off ->
                    []

                Layer.Alerts ->
                    View.Alerts.key model

                Layer.Wind ->
                    windKey model

                Layer.Waves ->
                    [ ramp "waves", ends "0" "3 m", note model "flow.key_waves" ]

                Layer.Water ->
                    note model "flow.key_water" :: waterFileKey model

                Layer.Clouds ->
                    [ dated model "flow.key_clouds" Layer.Clouds ]

                Layer.Sst ->
                    [ ramp "sst", ends (Words.t model "flow.cold") (Words.t model "flow.warm"), dated model "flow.key_sst" Layer.Sst ]

                Layer.Anomaly ->
                    [ ramp "anomaly", ends (Words.t model "flow.colder") (Words.t model "flow.warmer"), dated model "flow.key_anomaly" Layer.Anomaly ]

                Layer.Elnino ->
                    [ ramp "anomaly", ends (Words.t model "flow.colder") (Words.t model "flow.warmer"), note model "flow.key_elnino" ]

                Layer.WavesOwn ->
                    View.WaveKey.key model

                Layer.WavesGfs ->
                    View.WaveKey.key model

                Layer.WavesDiff ->
                    View.WaveKey.key model

                Layer.WavesScores ->
                    View.WaveKey.key model

                Layer.Platforms ->
                    View.Platforms.key model

        parts =
            shown
                ++ (if model.scuba then
                        [ note model "flow.key_scuba" ]

                    else
                        []
                   )
    in
    Html.div [ idAttr "flowkeys", cls "flowkeys" ]
        (case parts of
            [] ->
                []

            shownParts ->
                [ Html.p [ cls "flowkey", attr "data-key" (Layer.key model.layer) ] shownParts ]
        )
