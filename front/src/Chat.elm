module Chat exposing (Model, Msg(..), Reply(..), Scope(..), Source, healthy, initial, payload, response, update)

{-| One independent question at a time. A reply without evidence is a refusal,
never permission to show generated prose.
-}

import Dict
import Effect exposing (Effect(..))
import Http
import Json.Decode as D
import Json.Encode as E
import Language exposing (Language)


type Scope
    = Ocean
    | Repos


type alias Source =
    { title : String, url : String }


type Reply
    = Idle
    | Pending
    | Answer String (List Source)
    | Refused
    | Limited Int
    | Offline


type alias Model =
    { available : Bool, open : Bool, scope : Scope, draft : String, question : String, reply : Reply }


initial : Model
initial =
    Model False False Ocean "" "" Idle


type Msg
    = Health Bool
    | Toggle
    | ChangeScope Scope
    | Edit String
    | Submit
    | Received Language Reply


update : Language -> Msg -> Model -> ( Model, List Effect )
update lang msg model =
    case msg of
        Health ok ->
            ( { model | available = ok }, [] )

        Toggle ->
            ( { model | open = not model.open }
            , [ Focus
                    (if model.open then
                        "chat-toggle"

                     else
                        "chat-input"
                    )
              ]
            )

        ChangeScope scope ->
            if model.reply == Pending then
                ( model, [] )

            else
                ( { model | scope = scope, reply = Idle, question = "" }, [] )

        Edit draft ->
            ( { model | draft = draft }, [] )

        Submit ->
            let
                question =
                    String.trim model.draft
            in
            if not model.available || model.reply == Pending || String.isEmpty question || String.length question > 500 then
                ( model, [] )

            else
                ( { model | question = question, draft = "", reply = Pending }
                , [ AskChat lang (payload lang model.scope question) ]
                )

        Received language reply ->
            if lang /= language || model.reply /= Pending then
                ( model, [] )

            else
                ( { model
                    | reply = reply
                    , draft =
                        case reply of
                            Limited _ ->
                                model.question

                            Offline ->
                                model.question

                            _ ->
                                ""
                  }
                , []
                )


payload : Language -> Scope -> String -> E.Value
payload lang scope question =
    E.object
        [ ( "question", E.string question )
        , ( "lang", E.string (Language.tag lang) )
        , ( "scope"
          , E.string
                (if scope == Ocean then
                    "ocean"

                 else
                    "repos"
                )
          )
        ]


healthy : Http.Response String -> Bool
healthy result =
    case result of
        Http.GoodStatus_ meta body ->
            meta.statusCode == 200 && D.decodeString (D.field "status" D.string) body == Ok "ok"

        _ ->
            False


response : Http.Response String -> Reply
response result =
    case result of
        Http.GoodStatus_ _ body ->
            let
                source =
                    D.map2 Source (D.field "title" D.string) (D.field "url" D.string)

                answer prose sources =
                    if List.isEmpty sources then
                        Refused

                    else if String.isEmpty (String.trim prose) || not (List.all valid sources) then
                        Offline

                    else
                        Answer prose sources

                valid item =
                    String.startsWith "https://" item.url && String.length item.url > 8 && not (String.isEmpty (String.trim item.title))
            in
            D.decodeString (D.map2 answer (D.field "answer" D.string) (D.field "sources" (D.list source))) body
                |> Result.withDefault Offline

        Http.BadStatus_ meta _ ->
            let
                seconds =
                    Dict.get "retry-after" meta.headers |> Maybe.andThen String.toInt
            in
            if meta.statusCode == 429 || (meta.statusCode == 503 && seconds /= Nothing) then
                Limited (max 1 ((Maybe.withDefault 60 seconds + 59) // 60))

            else
                Offline

        _ ->
            Offline
