module View.Alerts exposing (bulletinText, card, headline, key, list, picked)

{-| The alerts layer: CEMADEN's national points, its list and its card. The bulletin's words are
data, not catalog copy, and stay in Portuguese; the chrome around them is translated.
-}

import Alerts exposing (Alert, Risk)
import DateFmt
import Html exposing (Html)
import Html.Keyed
import Icu
import Model exposing (AlertsState(..), Model, Panel(..))
import Msg exposing (Msg(..))
import Ui exposing (attr, cls, idAttr)
import Words


headline : Model -> Alert -> String
headline model a =
    Words.ta model
        "alerts.headline"
        [ ( "level", Icu.Text a.levelLabel )
        , ( "region", Icu.Text a.region )
        , ( "uf", Icu.Text a.uf )
        , ( "kinds", Icu.Text (kindsText model a.risks) )
        ]


kindsText : Model -> List Risk -> String
kindsText model risks =
    risks
        |> List.map (\r -> Words.t model (Alerts.kindKey r.kind))
        |> String.join (Words.t model "alerts.and")


bulletinText : Model -> String -> String
bulletinText model date =
    Words.ta model "alerts.bulletin" [ ( "date", Icu.Text (DateFmt.short date model.loc.language) ) ]


readText : Model -> String -> String
readText model date =
    Words.ta model "alerts.read" [ ( "when", Icu.Text (DateFmt.short date model.loc.language) ) ]


sourceLink : Model -> String -> Html Msg
sourceLink model url =
    Html.a [ attr "href" url, attr "target" "_blank", attr "rel" "noopener" ] [ Html.text (Words.t model "alerts.source_link") ]


row : Model -> Alert -> ( String, Html Msg )
row model a =
    ( a.id
    , Html.li
        [ attr "data-alert" a.id
        , attr "tabindex" "0"
        , attr "role" "button"
        , Ui.onClick (AlertPicked a.id True)
        , Ui.onActivate (AlertPicked a.id True)
        ]
        [ Html.span [ cls "name" ] [ Html.text a.region ]
        , Html.span [ cls "meta" ]
            [ Html.span [ cls "dist" ] [ Html.text a.uf ]
            , Html.span [ cls "alert-kinds" ] [ Html.text (kindsText model a.risks) ]
            ]
        , Html.span [ cls ("alevel " ++ Alerts.levelClass a.level) ] [ Html.text a.levelLabel ]
        ]
    )


list : Model -> Html Msg
list model =
    Html.aside
        ([ idAttr "list", cls "list" ] ++ Ui.hidden (model.panel /= BeachList))
        [ case model.alerts of
            AlertsPending ->
                Html.p [ cls "alert-empty" ] [ Html.text (Words.t model "alerts.loading") ]

            AlertsFailed ->
                Html.p [ cls "alert-empty" ]
                    [ Html.text (Words.t model "alerts.failed")
                    , Html.text " "
                    , Html.a
                        [ attr "href" "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos"
                        , attr "target" "_blank"
                        , attr "rel" "noopener"
                        ]
                        [ Html.text (Words.t model "alerts.source_link") ]
                    ]

            AlertsReady found ->
                if List.isEmpty found.alerts then
                    Html.p [ cls "alert-empty" ] [ Html.text (Words.ta model "alerts.empty" [ ( "date", Icu.Text (DateFmt.short found.bulletin.date model.loc.language) ) ]) ]

                else
                    Html.div []
                        [ Html.p [ cls "alert-when" ] [ Html.text (bulletinText model found.bulletin.date) ]
                        , Html.Keyed.node "ol" [] (List.map (row model) found.alerts)
                        ]
        ]


riskRow : Model -> Risk -> List (Html Msg)
riskRow model risk =
    [ Html.dt [ cls (Alerts.levelClass risk.level) ] [ Html.text risk.levelLabel ]
    , Html.dd []
        [ Html.span [ cls "kind" ] [ Html.text (Words.t model (Alerts.kindKey risk.kind)) ]
        , Html.p [ cls "alert-text", attr "lang" "pt-BR" ] [ Html.text risk.text ]
        ]
    ]


card : Model -> Alert -> Html Msg
card model a =
    Html.section [ idAttr "card", cls "card", attr "aria-live" "polite" ]
        [ Html.button [ cls "close", attr "type" "button", attr "aria-label" (Words.t model "card.close"), Ui.onClick CardClosed ] [ Html.text "×" ]
        , Html.h2 [] [ Html.text (a.region ++ " (" ++ a.uf ++ ")") ]
        , Html.p [ cls "alert-headline" ] [ Html.text (headline model a) ]
        , Html.dl [] (List.concatMap (riskRow model) a.risks)
        , case model.alerts of
            AlertsReady found ->
                Html.p [ cls "alert-source" ]
                    ([ Html.text (bulletinText model found.bulletin.date) ]
                        ++ (case found.bulletin.publishedAt of
                                Just when ->
                                    [ Html.text " · "
                                    , Html.text (Words.ta model "alerts.published" [ ( "when", Icu.Text (String.slice 11 16 when) ) ])
                                    ]

                                Nothing ->
                                    []
                           )
                        ++ [ Html.text " · "
                           , Html.text (readText model (String.left 10 found.generatedAt))
                           , Html.text " "
                           , sourceLink model found.bulletin.url
                           ]
                    )

            _ ->
                Html.p [ cls "alert-source" ] []
        , Html.p [ cls "alert-limit" ] [ Html.text (Words.t model "alerts.limit") ]
        ]


key : Model -> List (Html Msg)
key model =
    case model.alerts of
        AlertsReady found ->
            [ Html.span [ cls "dots" ]
                [ Html.span [] [ Html.i [ cls "akey high" ] [], Html.text "ALTA" ]
                , Html.span [] [ Html.i [ cls "akey moderate" ] [], Html.text "MODERADA" ]
                ]
            , Html.span [] [ Html.text (Words.t model "flow.key_alerts") ]
            , Html.span [ cls "when" ] [ Html.text (DateFmt.short found.bulletin.date model.loc.language) ]
            , Html.a [ attr "href" found.bulletin.url, attr "target" "_blank", attr "rel" "noopener" ] [ Html.text found.source.name ]
            ]

        AlertsFailed ->
            [ Html.span [] [ Html.text (Words.t model "alerts.failed") ]
            , Html.a
                [ attr "href" "https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos"
                , attr "target" "_blank"
                , attr "rel" "noopener"
                ]
                [ Html.text (Words.t model "alerts.source_link") ]
            ]

        AlertsPending ->
            [ Html.span [] [ Html.text (Words.t model "alerts.loading") ] ]


picked : Model -> Maybe Alert
picked model =
    model.selectedAlert
        |> Maybe.andThen
            (\id ->
                case model.alerts of
                    AlertsReady found ->
                        Alerts.byId id found

                    _ ->
                        Nothing
            )
