module View.WaveScores exposing (scorecard)

{-| The fourth rail entry's panel (MIP-0093 §5.3): the producer's per-lead agreement numbers.
The panel paints nothing on the map and recomputes nothing; it says plainly that agreement is not
a verdict.
-}

import Fmt
import Html exposing (Html)
import I18n
import Layer
import Model exposing (Model, WaveState(..))
import Msg exposing (Msg(..))
import Ui exposing (attr, cls, idAttr)
import WaveField
import WaveScores exposing (Lead)
import Words


cell : String -> String -> Html Msg
cell kind text =
    Html.td [ cls kind ] [ Html.text text ]


row : Model -> Lead -> Html Msg
row model lead =
    let
        metres value =
            Fmt.num model.loc (value / 100) 2 ++ " m"
    in
    Html.tr []
        [ cell "lead" ("+" ++ String.padLeft 2 '0' (String.fromInt lead.leadH) ++ " h")
        , cell "bias" (Fmt.signed model.loc (lead.biasCm / 100) 2 ++ " m")
        , cell "mae" (metres lead.maeCm)
        , cell "rmse" (metres lead.rmseCm)
        , cell "p95" (metres lead.p95Cm)
        , cell "within" (Fmt.num model.loc lead.within20 0 ++ " %")
        , cell "dir" (Fmt.num model.loc lead.meanAbsDirDeg 0 ++ "°")
        ]


prettyModel : Model -> String -> String
prettyModel model name =
    Words.t model (WaveField.nameKey name)


prettyRun : String -> String
prettyRun runInit =
    case String.split "T" runInit of
        [ day, cycle ] ->
            day ++ " " ++ cycle

        _ ->
            runInit


body : Model -> Html Msg
body model =
    case model.waves of
        WavesReady run ->
            case run.scores of
                Just scores ->
                    Html.div [ cls "wave-scores-body" ]
                        [ Html.p [ cls "wave-scores-run" ]
                            [ Html.text
                                (Words.ta model
                                    "wave.scores.run"
                                    [ I18n.arg "a" (prettyModel model scores.modelA)
                                    , I18n.arg "b" (prettyModel model scores.modelB)
                                    , I18n.arg "run" (prettyRun scores.runInit)
                                    ]
                                )
                            ]
                        , Html.table []
                            [ Html.thead []
                                [ Html.tr []
                                    [ Html.th [ cls "lead" ] [ Html.text (Words.t model "wave.scores.lead") ]
                                    , Html.th [ cls "bias" ] [ Html.text (Words.t model "wave.scores.bias") ]
                                    , Html.th [ cls "mae" ] [ Html.text (Words.t model "wave.scores.mae") ]
                                    , Html.th [ cls "rmse" ] [ Html.text (Words.t model "wave.scores.rmse") ]
                                    , Html.th [ cls "p95" ] [ Html.text (Words.t model "wave.scores.p95") ]
                                    , Html.th [ cls "within" ] [ Html.text (Words.t model "wave.scores.within") ]
                                    , Html.th [ cls "dir" ] [ Html.text (Words.t model "wave.scores.direction") ]
                                    ]
                                ]
                            , Html.tbody [] (List.map (row model) scores.leads)
                            ]
                        , Html.p [ cls "wave-scores-note" ] [ Html.text (Words.t model "wave.scores.note") ]
                        ]

                Nothing ->
                    Html.p [ cls "wave-scores-empty" ] [ Html.text (Words.t model "wave.scores.missing") ]

        _ ->
            Html.p [ cls "wave-scores-empty" ] [ Html.text (Words.t model "wave.scores.missing") ]


scorecard : Model -> Html Msg
scorecard model =
    let
        open =
            model.layer == Layer.WavesScores
    in
    Html.section
        ([ idAttr "wave-scores"
         , cls "wave-scores"
         , attr "role" "dialog"
         , attr "aria-labelledby" "wave-scores-title"
         ]
            ++ Ui.hidden (not open)
        )
        [ Html.header []
            [ Html.h2 [ idAttr "wave-scores-title" ] [ Html.text (Words.t model "wave.scores.title") ]
            , Html.button
                [ attr "type" "button"
                , attr "aria-label" (Words.t model "wave.scores.close")
                , Ui.onClick WaveScoresClosed
                ]
                [ Html.text "×" ]
            ]
        , body model
        ]
