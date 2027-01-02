module View.Page exposing (view)

{-| The whole page, from the model. The map's `div` stays empty: MapLibre fills it.
-}

import Html exposing (Html)
import Layer
import Model exposing (MapState(..), Model, WaveState(..))
import Msg exposing (Msg)
import Ui exposing (attr, cls, idAttr)
import View.Alerts
import View.Bar
import View.Card
import View.Chat
import View.Footer
import View.Layers
import View.List
import View.Nav
import View.Platforms
import View.Sos
import View.Trails
import View.Watermark
import View.WaveScores
import Words


{-| The map's note when it could not start: the list carries the page.
-}
mapNote : Model -> Html Msg
mapNote model =
    case model.map of
        MapFailed key ->
            Html.p [ idAttr "map-note", cls "map-note", attr "aria-live" "polite" ] [ Html.text (Words.t model key) ]

        _ ->
            Html.p ([ idAttr "map-note", cls "map-note" ] ++ Ui.hidden True) []


{-| The classes the stylesheet reads to dim the dots under the water layer or hide them. They sit
on `main`, not on `#map`: MapLibre owns the map's classes.
-}
mainClass : Model -> String
mainClass model =
    "main"
        ++ (if model.layer == Layer.Water then
                " layer-water"

            else if model.layer == Layer.Alerts then
                " layer-alerts"

            else if model.layer == Layer.Platforms then
                " layer-platforms"

            else
                ""
           )
        ++ (if model.showBeaches then
                ""

            else
                " no-beaches"
           )


cardSlot : Model -> Html Msg
cardSlot model =
    case ( View.Trails.picked model, View.Alerts.picked model, View.Platforms.picked model ) of
        ( Just route, _, _ ) ->
            View.Trails.card model route

        ( Nothing, Just alert, _ ) ->
            View.Alerts.card model alert

        ( Nothing, Nothing, Just platform ) ->
            View.Platforms.card model platform

        ( Nothing, Nothing, Nothing ) ->
            View.Card.view model


{-| A map that failed to start has no layers to pick.
-}
rail : Model -> List (Html Msg)
rail model =
    case model.map of
        MapFailed _ ->
            []

        _ ->
            [ View.Layers.rail model, View.Layers.player model, View.Layers.key model ]


mapProgress : Model -> Html Msg
mapProgress model =
    let
        pending =
            case model.globalWaves of
                WavesPending ->
                    True

                WavesReady run ->
                    run.ownStep == Nothing

                WavesNoRun ->
                    False

        indicator key =
            Html.div [ cls "map-progress", attr "role" "status" ]
                [ Html.span [ attr "aria-hidden" "true" ] []
                , Html.text (Words.t model key)
                ]
    in
    case model.map of
        MapLoading ->
            indicator "status.loading"

        MapReady ->
            if model.layer == Layer.WavesOwn && pending then
                indicator "wave.key.loading"

            else
                Html.text ""

        _ ->
            Html.text ""


stage : Model -> Html Msg
stage model =
    Html.main_ [ cls (mainClass model) ]
        (List.concat
            [ [ Html.div [ idAttr "map", attr "role" "application", attr "aria-label" (Words.t model "map.label") ] [], View.Watermark.view model ]
            , rail model
            , View.Sos.view model
            , [ mapNote model, View.List.view model, View.Trails.panel model, cardSlot model, View.WaveScores.scorecard model, mapProgress model ]
            ]
        )


{-| The root keeps the id of the `div` it replaces, which `style.css` reads as `display: contents`.
In an embed (`?embed=1`, ADR 0008) the nav, the tool row and the footer go, and the stage keeps the
map, the rail, the panels, the card, the emergency button and the language switch.
-}
view : Model -> Html Msg
view model =
    Html.div [ idAttr "app" ]
        (if model.catalogsPending > 0 then
            [ Html.p [ cls "nojs" ] [ Html.text "…" ] ]

         else if model.embed then
            [ Html.div [ cls "embed" ]
                [ Html.div [ cls "embedbar" ] [ View.Nav.languageToggle model ]
                , stage model
                ]
            ]

         else
            [ View.Nav.view model, View.Bar.tools model, stage model, View.Footer.view model, View.Chat.view model ]
        )
