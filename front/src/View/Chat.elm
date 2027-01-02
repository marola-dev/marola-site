module View.Chat exposing (view)

import Chat exposing (Msg(..), Reply(..), Scope(..))
import Html exposing (Html, text)
import Html.Attributes as A
import Html.Events as Events
import I18n
import Language
import Model exposing (Model)
import Msg
import Ui exposing (attr, cls, idAttr, onClick)
import Words


view : Model -> Html Msg.Msg
view model =
    if model.chat.available && List.member model.loc.language [ Language.PtBr, Language.En ] then
        Html.map Msg.ChatMessage (widget model)

    else
        text ""


widget : Model -> Html Chat.Msg
widget model =
    let
        chat =
            model.chat

        t key =
            Words.t model ("chat." ++ key)

        busy =
            chat.reply == Pending

        repos =
            chat.scope == Repos

        escape =
            Ui.onKey
                (\key ->
                    if key == "Escape" then
                        Just Toggle

                    else
                        Nothing
                )
    in
    Html.div []
        [ Html.button [ idAttr "chat-toggle", cls "chat-toggle", attr "aria-controls" "chat-panel", Words.expanded chat.open, onClick Toggle ] [ text (t "open") ]
        , Html.section ([ idAttr "chat-panel", cls "chat-panel", attr "aria-labelledby" "chat-title", escape ] ++ Ui.hidden (not chat.open))
            [ Html.header []
                [ Html.h2 [ idAttr "chat-title" ] [ text (t "title") ]
                , Html.button [ idAttr "chat-close", attr "aria-label" (t "close"), onClick Toggle ] [ text "×" ]
                ]
            , Html.div [ cls "chat-body" ]
                [ Html.label [ cls "chat-scope" ]
                    [ text (t "scope")
                    , Html.select
                        [ idAttr "chat-scope"
                        , A.disabled busy
                        , Events.onInput
                            (\s ->
                                ChangeScope
                                    (if s == "repos" then
                                        Repos

                                     else
                                        Ocean
                                    )
                            )
                        ]
                        [ Html.option [ A.value "ocean", A.selected (not repos) ] [ text (t "ocean") ], Html.option [ A.value "repos", A.selected repos ] [ text (t "repos") ] ]
                    ]
                , Html.p [ cls "chat-hint" ]
                    [ text
                        (t
                            (if repos then
                                "projects"

                             else
                                "placeholder"
                            )
                        )
                    ]
                , Html.p [ cls "chat-notice" ] [ text (t "privacy") ]
                , Html.div [ idAttr "chat-log", attr "role" "status", attr "aria-live" "polite", attr "aria-atomic" "true" ] (turn model)
                ]
            , Html.form [ idAttr "chat-form", Events.onSubmit Submit ]
                [ Html.input [ idAttr "chat-input", attr "aria-label" (t "question"), A.placeholder (t "question"), A.maxlength 500, A.autocomplete False, A.required True, A.readonly busy, A.value chat.draft, Events.onInput Edit ] []
                , Html.button [ A.type_ "submit", A.disabled busy ] [ text (t "send") ]
                ]
            ]
        ]


turn : Model -> List (Html Chat.Msg)
turn model =
    let
        t key =
            Words.t model ("chat." ++ key)

        source item =
            Html.li [] [ Html.a [ A.href item.url, A.target "_blank", A.rel "noopener noreferrer" ] [ text item.title ] ]

        message s =
            Html.p [ cls "chat-msg assistant" ] [ text s ]

        reply =
            case model.chat.reply of
                Idle ->
                    []

                Pending ->
                    [ message (t "pending") ]

                Answer answer sources ->
                    [ message answer, Html.strong [] [ text (t "sources") ], Html.ol [] (List.map source sources), Html.p [ cls "chat-notice" ] [ text (t "safety") ] ]

                Refused ->
                    [ message (t "refusal"), Html.a [ A.href "https://docs.marola.dev", A.target "_blank", A.rel "noopener noreferrer" ] [ text "docs.marola.dev" ] ]

                Limited minutes ->
                    [ message (Words.ta model "chat.retry" [ I18n.arg "minutes" (String.fromInt minutes) ]) ]

                Offline ->
                    [ message (t "offline") ]
    in
    if model.chat.reply == Idle then
        []

    else
        Html.p [ cls "chat-msg user" ] [ text model.chat.question ] :: reply
