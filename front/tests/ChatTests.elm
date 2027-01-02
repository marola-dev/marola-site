module ChatTests exposing (suite)

import Chat exposing (Msg(..), Reply(..), Scope(..))
import Dict
import Effect exposing (Effect(..))
import Expect
import Http
import Json.Encode as E
import Language exposing (Language(..))
import Test exposing (Test, describe, test)


meta : Int -> Http.Metadata
meta status =
    { url = "/api/chat", statusCode = status, statusText = "", headers = Dict.singleton "retry-after" "181" }


step : Chat.Msg -> Chat.Model -> Chat.Model
step msg model =
    Chat.update En msg model |> Tuple.first


suite : Test
suite =
    describe "marolaGPT"
        [ test "only a healthy JSON response enables the launcher" <|
            \_ ->
                List.map Chat.healthy [ Http.NetworkError_, Http.GoodStatus_ (meta 200) "<html>", Http.GoodStatus_ (meta 200) """{"status":"ok"}""" ]
                    |> Expect.equal [ False, False, True ]
        , test "one trimmed project question in the page language, with no duplicate sends" <|
            \_ ->
                let
                    ready =
                        Chat.initial |> step (Health True) |> step Toggle |> step (ChangeScope Repos) |> step (Edit "  docs? ")

                    ( pending, effects ) =
                        Chat.update En Submit ready
                in
                case effects of
                    [ AskChat En body ] ->
                        Expect.equal ( E.encode 0 body, Chat.update En Submit pending ) ( """{"question":"docs?","lang":"en","scope":"repos"}""", ( pending, [] ) )

                    _ ->
                        Expect.fail "expected one question"
        , test "blank and oversized questions stay local" <|
            \_ ->
                List.map (\s -> Chat.initial |> step (Health True) |> step (Edit s) |> Chat.update En Submit |> Tuple.second) [ " ", String.repeat 501 "x" ]
                    |> Expect.equal [ [], [] ]
        , test "only cited prose with safe links can render" <|
            \_ ->
                [ """{"answer":"text","sources":[]}"""
                , """{"answer":"text","sources":[{"title":"source","url":"javascript:alert(1)"}]}"""
                , """{"answer":"text","sources":[{"title":"source","url":"https://example.org"}]}"""
                ]
                    |> List.map (Http.GoodStatus_ (meta 200) >> Chat.response)
                    |> Expect.equal [ Refused, Offline, Answer "text" [ Chat.Source "source" "https://example.org" ] ]
        , test "rate limit rounds up to minutes and restores the draft" <|
            \_ ->
                let
                    pending =
                        Chat.initial |> step (Health True) |> step (Edit "why?") |> step Submit

                    result =
                        step (Received En (Chat.response (Http.BadStatus_ (meta 429) ""))) pending
                in
                Expect.equal ( result.reply, result.draft, Chat.response Http.Timeout_ ) ( Limited 4, "why?", Offline )
        ]
