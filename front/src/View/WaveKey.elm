module View.WaveKey exposing (key)

{-| The key of a wave layer (MIP-0093 §5.3): which run and grid are on screen, the lead selector,
and, for the difference, the agreement numbers of that lead. The numbers never name a winner.
-}

import Config
import Fmt
import Html exposing (Html)
import Html.Events
import I18n
import Json.Decode as D
import Layer
import Model exposing (Model, WaveRun, WaveState(..))
import Msg exposing (Msg(..))
import Ui exposing (attr)
import WaveDiff
import WaveField exposing (Index, Step)
import Words


leadLabel : Int -> String
leadLabel lead =
    if lead < 24 then
        "+" ++ String.fromInt lead ++ " h"

    else
        let
            hours =
                modBy 24 lead

            days =
                "+" ++ String.fromInt (lead // 24) ++ " d"
        in
        if hours == 0 then
            days

        else
            days ++ " " ++ String.fromInt hours ++ " h"


runLabel : String -> String
runLabel runInit =
    case String.split "T" runInit of
        [ day, cycle ] ->
            day ++ " " ++ cycle

        _ ->
            runInit


modelIndex : String -> WaveRun -> Maybe Index
modelIndex model run =
    if model == "ww3-gpu" then
        run.ownIndex

    else
        run.gfsIndex


modelStep : String -> WaveRun -> Maybe Step
modelStep model run =
    if model == "ww3-gpu" then
        run.ownStep

    else
        run.gfsStep


line : String -> Html Msg
line text =
    Html.span [] [ Html.text text ]


{-| What the model is, for now: the key's one line, which a phone keeps while the popup drops its
longer paragraph.
-}
aboutLine : Model -> String -> Html Msg
aboutLine model label =
    Html.span [ attr "class" "wave-about" ] [ Html.text (Words.t model label) ]


leadSelector : Model -> WaveRun -> Html Msg
leadSelector model run =
    let
        steps =
            case ( run.ownIndex, run.gfsIndex ) of
                ( Just index, _ ) ->
                    index.steps

                ( Nothing, Just index ) ->
                    index.steps

                _ ->
                    []

        option ref =
            Html.option
                ([ attr "value" (String.fromInt ref.leadH) ]
                    ++ (if ref.leadH == run.lead then
                            [ attr "selected" "selected" ]

                        else
                            []
                       )
                )
                [ Html.text (leadLabel ref.leadH) ]
    in
    Html.span [ attr "class" "wave-lead" ]
        [ Html.text (Words.t model "wave.key.lead")
        , Html.select
            [ attr "id" "wave-lead"
            , attr "aria-label" (Words.t model "wave.key.lead")
            , Html.Events.on "change"
                (D.at [ "target", "value" ] D.string
                    |> D.map (String.toInt >> Maybe.withDefault run.lead >> WaveLeadPicked)
                )
            ]
            (List.map option steps)
        ]


fieldLine : Model -> WaveRun -> String -> Html Msg
fieldLine model run name =
    case ( modelIndex name run, modelStep name run ) of
        ( Just index, Just step ) ->
            line
                (Words.ta model
                    "wave.key.run"
                    [ I18n.arg "model" (Words.t model (WaveField.nameKey name))
                    , I18n.arg "grid" index.gridLabel
                    , I18n.arg "run" (runLabel index.runInit)
                    , I18n.arg "lead" (leadLabel step.leadH)
                    ]
                )

        _ ->
            line (Words.t model "wave.key.loading")


directionLine : Model -> Maybe Step -> List (Html Msg)
directionLine model maybeStep =
    case Maybe.andThen WaveField.meanDirection maybeStep of
        Just from ->
            let
                to =
                    if from + 180 >= 360 then
                        from - 180

                    else
                        from + 180
            in
            [ Html.span [ attr "class" ("wave-dir dir-" ++ WaveField.compassKey to) ]
                [ Words.icon "arrow"
                , Html.text
                    (Words.ta model
                        "wave.key.direction"
                        [ I18n.arg "from" (I18n.word model.loc "dir." (WaveField.compassKey from))
                        , I18n.arg "to" (I18n.word model.loc "dir." (WaveField.compassKey to))
                        ]
                    )
                ]
            ]

        Nothing ->
            []


summaryLine : Model -> String -> String -> Html Msg
summaryLine model loc value =
    line (Words.t model loc ++ " " ++ value)


diffKey : Model -> WaveRun -> List (Html Msg)
diffKey model run =
    case ( run.ownIndex, run.gfsIndex ) of
        ( Just aIndex, Just bIndex ) ->
            case ( run.ownStep, run.gfsStep ) of
                ( Just a, Just b ) ->
                    if not (WaveField.sameForcing aIndex bIndex) then
                        [ line (Words.t model "wave.key.different_forcing") ]

                    else
                        case WaveDiff.compare a b of
                            Just summary ->
                                let
                                    metres value =
                                        Fmt.num model.loc (value / 100) 2 ++ " m"
                                in
                                [ line (Words.ta model "wave.key.same_forcing" [ I18n.arg "cycle" aIndex.forcing.cycle ])
                                , line (Words.t model "wave.key.agreement")
                                , summaryLine model "wave.scores.bias" (Fmt.signed model.loc (summary.biasCm / 100) 2 ++ " m")
                                , summaryLine model "wave.scores.rmse" (metres summary.rmseCm)
                                , summaryLine model "wave.scores.p95" (metres summary.p95Cm)
                                , summaryLine model "wave.scores.within" (Fmt.num model.loc summary.within20 0 ++ " %")
                                , summaryLine model "wave.scores.direction" (Fmt.num model.loc summary.meanAbsDirDeg 0 ++ "°")
                                ]

                            Nothing ->
                                [ line (Words.t model "wave.key.no_both") ]

                _ ->
                    [ line (Words.t model "wave.key.loading") ]

        _ ->
            [ line (Words.t model "wave.key.loading") ]


oceanScale : Model -> WaveRun -> List (Html Msg)
oceanScale model run =
    let
        tab period label =
            Html.button
                [ attr "type" "button"
                , attr "aria-pressed"
                    (if period == model.wavePeriod then
                        "true"

                     else
                        "false"
                    )
                , Html.Events.onClick (WavePeriodPicked period)
                ]
                [ Html.text (Words.t model label) ]

        marks =
            if model.wavePeriod then
                [ "0", "5", "10", "15", "20+ s" ]

            else
                [ "0", "1", "2", "3", "4+ m" ]
    in
    [ Html.span [ attr "class" "ocean-tabs" ]
        [ tab False "wave.key.height", tab True "wave.key.period" ]
    , Html.span [ attr "class" "ramp ocean-ramp" ] []
    , Html.span [ attr "class" "ends" ] (List.map line marks)
    , Html.span [ attr "class" "ocean-valid" ]
        [ Html.text
            (case run.ownStep of
                Just step ->
                    String.left 16 (runLabel step.validTime) ++ " UTC"

                Nothing ->
                    Words.t model "wave.key.loading"
            )
        ]
    ]


ready : Model -> WaveRun -> List (Html Msg)
ready model run =
    case model.layer of
        Layer.WavesDiff ->
            diffKey model run

        Layer.WavesScores ->
            [ line (Words.t model "wave.key.agreement") ]

        Layer.WavesGfs ->
            [ fieldLine model run "gfs-wave", leadSelector model run ]
                ++ directionLine model (modelStep "gfs-wave" run)
                ++ [ aboutLine model "wave.key.about.gfs", line (Words.t model "wave.key.same_wind") ]

        _ ->
            oceanScale model run
                ++ [ leadSelector model run, fieldLine model run "ww3-gpu" ]
                ++ directionLine model (modelStep "ww3-gpu" run)
                ++ (case run.ownIndex of
                        Just index ->
                            [ Html.span [ attr "class" "wave-about" ]
                                [ Html.text (Words.ta model "wave.key.about.ww3" [ I18n.arg "forcing" index.forcing.source ]) ]
                            ]

                        Nothing ->
                            []
                   )


key : Model -> List (Html Msg)
key model =
    case Model.waveState model of
        WavesReady run ->
            ready model run

        WavesPending ->
            [ line (Words.t model "wave.key.loading") ]

        WavesNoRun ->
            [ line (Words.t model "wave.key.no_run") ]
