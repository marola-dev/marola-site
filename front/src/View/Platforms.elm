module View.Platforms exposing (card, headline, key, list, picked)

{-| The offshore platforms and FPSO registry layer: ANP's operating maritime units, their list,
card and key. Registry values (names, operators, fields, classifications) stay verbatim in
Portuguese; the chrome around them is translated.
-}

import DateFmt
import Fmt
import Html exposing (Html)
import Html.Keyed
import Icu
import Model exposing (Model, Panel(..), PlatformsState(..))
import Msg exposing (Msg(..))
import Platforms exposing (Platform)
import Ui exposing (attr, cls, idAttr)
import Words


anpUrl : String
anpUrl =
    "https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/fase-de-desenvolvimento-e-producao"


headline : Model -> Platform -> String
headline model p =
    Words.ta model
        "platforms.headline"
        [ ( "name", Icu.Text p.name )
        , ( "basin", Icu.Text p.basin )
        , ( "kind", Icu.Text (Words.t model (Platforms.kindKey p.kind)) )
        ]


updatedText : Model -> Maybe String -> String
updatedText model maybeDate =
    case maybeDate of
        Just date ->
            Words.ta model "platforms.updated" [ ( "date", Icu.Text (DateFmt.short date model.loc.language) ) ]

        Nothing ->
            Words.t model "platforms.registry"


readText : Model -> String -> String
readText model date =
    Words.ta model "platforms.read" [ ( "when", Icu.Text (DateFmt.short date model.loc.language) ) ]


sourceLink : Model -> String -> Html Msg
sourceLink model url =
    Html.a [ attr "href" url, attr "target" "_blank", attr "rel" "noopener" ] [ Html.text (Words.t model "platforms.source_link") ]


row : Model -> Platform -> ( String, Html Msg )
row model p =
    ( p.id
    , Html.li
        [ attr "data-platform" p.id
        , attr "tabindex" "0"
        , attr "role" "button"
        , Ui.onClick (PlatformPicked p.id True)
        , Ui.onActivate (PlatformPicked p.id True)
        ]
        [ Html.span [ cls "name" ] [ Html.text p.name ]
        , Html.span [ cls "meta" ]
            [ Html.span [ cls "dist" ] [ Html.text p.basin ]
            , Html.span [ cls "platform-fields" ] [ Html.text p.fields ]
            ]
        , Html.span [ cls ("pkind " ++ Platforms.kindClass p.kind) ] [ Html.text (Words.t model (Platforms.kindBadgeKey p.kind)) ]
        ]
    )


list : Model -> Html Msg
list model =
    Html.aside
        ([ idAttr "list", cls "list" ] ++ Ui.hidden (model.panel /= BeachList))
        [ case model.platforms of
            PlatformsPending ->
                Html.p [ cls "platform-empty" ] [ Html.text (Words.t model "platforms.loading") ]

            PlatformsFailed ->
                Html.p [ cls "platform-empty" ]
                    [ Html.text (Words.t model "platforms.failed")
                    , Html.text " "
                    , sourceLink model anpUrl
                    ]

            PlatformsReady found ->
                if List.isEmpty found.platforms then
                    Html.p [ cls "platform-empty" ] [ Html.text (Words.t model "platforms.empty") ]

                else
                    Html.div []
                        [ Html.p [ cls "platform-when" ]
                            [ Html.text
                                (Words.ta model
                                    "platforms.count"
                                    [ ( "n", Icu.Num (toFloat (List.length found.platforms)) ) ]
                                    ++ " · "
                                    ++ updatedText model found.registry.updatedAt
                                )
                            ]
                        , Html.Keyed.node "ol" [] (List.map (row model) found.platforms)
                        ]
        ]


detailRow : String -> String -> List (Html Msg)
detailRow label value =
    [ Html.dt [] [ Html.text label ]
    , Html.dd [] [ Html.text value ]
    ]


verbatimRow : String -> String -> List (Html Msg)
verbatimRow label value =
    [ Html.dt [] [ Html.text label ]
    , Html.dd [ attr "lang" "pt-BR" ] [ Html.text value ]
    ]


card : Model -> Platform -> Html Msg
card model p =
    let
        depth =
            case p.waterDepthM of
                Just m ->
                    detailRow (Words.t model "platforms.depth") (Fmt.num model.loc (toFloat m) 0 ++ "\u{00A0}m")

                Nothing ->
                    []

        offloading =
            if String.isEmpty p.offloading then
                []

            else
                verbatimRow (Words.t model "platforms.offloading") p.offloading

        since =
            case p.startYear of
                Just y ->
                    detailRow (Words.t model "platforms.since") (String.fromInt y)

                Nothing ->
                    []

        oil =
            case p.oilCapacityBpd of
                Just bpd ->
                    detailRow (Words.t model "platforms.oil") (Fmt.num model.loc bpd 0 ++ "\u{00A0}bbl/d")

                Nothing ->
                    []

        gas =
            case p.gasCapacityKm3d of
                Just km3 ->
                    detailRow (Words.t model "platforms.gas") (Fmt.num model.loc km3 0 ++ "\u{00A0}" ++ Words.t model "platforms.gas_unit")

                Nothing ->
                    []

        coords =
            detailRow (Words.t model "platforms.coords")
                (Fmt.num model.loc p.lat 4 ++ ", " ++ Fmt.num model.loc p.lon 4 ++ " (SIRGAS 2000)")

        rows =
            List.concat
                [ verbatimRow (Words.t model "platforms.basin") p.basin
                , verbatimRow (Words.t model "platforms.fields") p.fields
                , verbatimRow (Words.t model "platforms.operator") p.operator
                , depth
                , offloading
                , since
                , oil
                , gas
                , coords
                ]
    in
    Html.section [ idAttr "card", cls "card", attr "aria-live" "polite" ]
        [ Html.button [ cls "close", attr "type" "button", attr "aria-label" (Words.t model "card.close"), Ui.onClick CardClosed ] [ Html.text "×" ]
        , Html.h2 [] [ Html.text p.name ]
        , Html.p [ cls "platform-headline", attr "lang" "pt-BR" ]
            [ Html.span [ cls ("pkind-inline " ++ Platforms.kindClass p.kind) ] [ Html.text p.code ]
            , Html.text (" · " ++ p.classification)
            ]
        , Html.dl [] rows
        , case model.platforms of
            PlatformsReady found ->
                Html.p [ cls "platform-source" ]
                    [ Html.text (updatedText model found.registry.updatedAt)
                    , Html.text ", "
                    , Html.text (readText model (String.left 10 found.generatedAt))
                    , Html.text ", "
                    , sourceLink model found.registry.pageUrl
                    ]

            _ ->
                Html.p [ cls "platform-source" ] []
        , Html.p [ cls "platform-limit" ] [ Html.text (Words.t model "platforms.limit") ]
        ]


key : Model -> List (Html Msg)
key model =
    case model.platforms of
        PlatformsReady found ->
            [ Html.span [ cls "dots" ]
                [ Html.span [] [ Html.i [ cls "pkey fpso" ] [], Html.text (Words.t model "platforms.badge_fpso") ]
                , Html.span [] [ Html.i [ cls "pkey fixed" ] [], Html.text (Words.t model "platforms.badge_fixed") ]
                , Html.span [] [ Html.i [ cls "pkey other" ] [], Html.text "SS / TLP" ]
                ]
            , Html.span [] [ Html.text (Words.t model "flow.key_platforms") ]
            , Html.span [ cls "when" ]
                [ Html.text
                    (Words.ta model
                        "platforms.count"
                        [ ( "n", Icu.Num (toFloat (List.length found.platforms)) ) ]
                        ++ (case found.registry.updatedAt of
                                Just date ->
                                    " · " ++ DateFmt.short date model.loc.language

                                Nothing ->
                                    ""
                           )
                    )
                ]
            , Html.a [ attr "href" found.registry.pageUrl, attr "target" "_blank", attr "rel" "noopener" ] [ Html.text found.source.name ]
            ]

        PlatformsFailed ->
            [ Html.span [] [ Html.text (Words.t model "platforms.failed") ]
            , sourceLink model anpUrl
            ]

        PlatformsPending ->
            [ Html.span [] [ Html.text (Words.t model "platforms.loading") ] ]


picked : Model -> Maybe Platform
picked model =
    model.selectedPlatform
        |> Maybe.andThen
            (\id ->
                case model.platforms of
                    PlatformsReady found ->
                        Platforms.byId id found

                    _ ->
                        Nothing
            )
