module Alerts exposing (Alert, Alerts, Bulletin, Kind(..), Level(..), Risk, Source, bounds, byId, decoder, kindKey, levelClass, levelOf)

{-| The CEMADEN daily bulletin as the map's alert points: one point per IBGE intermediate region,
with the agency's own grade and words. `site/alerts/latest.json` is the snapshot the server serves
as `alerts.json`; `ALERTS.md` is where the source is read and licensed. The text is data, not
catalog copy: it is shown verbatim in Portuguese.
-}

import Dec
import Json.Decode as D exposing (Decoder)


type Level
    = High
    | Moderate
    | Low


type Kind
    = Hydrological
    | Geological


type alias Risk =
    { kind : Kind
    , level : Level
    , levelLabel : String
    , text : String
    }


type alias Alert =
    { id : String
    , region : String
    , uf : String
    , lat : Float
    , lon : Float
    , level : Level
    , levelLabel : String
    , risks : List Risk
    }


type alias Bulletin =
    { date : String
    , publishedAt : Maybe String
    , url : String
    , title : String
    }


type alias Source =
    { name : String
    , url : String
    , licence : String
    }


type alias Alerts =
    { generatedAt : String
    , bulletin : Bulletin
    , source : Source
    , alerts : List Alert
    }


levelOf : String -> Level
levelOf value =
    case value of
        "high" ->
            High

        "moderate" ->
            Moderate

        _ ->
            Low


kindOf : String -> Kind
kindOf value =
    case value of
        "geological" ->
            Geological

        _ ->
            Hydrological


levelClass : Level -> String
levelClass level =
    case level of
        High ->
            "high"

        Moderate ->
            "moderate"

        Low ->
            "low"


kindKey : Kind -> String
kindKey kind =
    case kind of
        Hydrological ->
            "alerts.kind_hydrological"

        Geological ->
            "alerts.kind_geological"


riskDecoder : Decoder Risk
riskDecoder =
    D.map4 Risk
        (D.field "kind" (Dec.enum kindOf))
        (D.field "level" (Dec.enum levelOf))
        (D.field "level_label" D.string)
        (D.field "text" D.string)


alertDecoder : Decoder Alert
alertDecoder =
    D.map8 Alert
        (D.field "id" D.string)
        (D.field "region" D.string)
        (D.field "uf" D.string)
        (D.field "lat" D.float)
        (D.field "lon" D.float)
        (D.field "level" (Dec.enum levelOf))
        (D.field "level_label" D.string)
        (D.field "risks" (D.list riskDecoder))


bulletinDecoder : Decoder Bulletin
bulletinDecoder =
    D.map4 Bulletin
        (D.field "date" D.string)
        (Dec.optional "published_at" D.string)
        (D.field "url" D.string)
        (D.field "title" D.string)


sourceDecoder : Decoder Source
sourceDecoder =
    D.map3 Source
        (D.field "name" D.string)
        (D.field "url" D.string)
        (D.field "licence" D.string)


decoder : Decoder Alerts
decoder =
    D.map4 Alerts
        (D.field "generated_at" D.string)
        (D.field "bulletin" bulletinDecoder)
        (D.field "source" sourceDecoder)
        (D.field "alerts" (D.list alertDecoder))


byId : String -> Alerts -> Maybe Alert
byId id found =
    List.filter (\a -> a.id == id) found.alerts |> List.head


bounds : Alerts -> Maybe ( ( Float, Float ), ( Float, Float ) )
bounds found =
    case found.alerts of
        [] ->
            Nothing

        first :: rest ->
            rest
                |> List.foldl
                    (\a ( ( w, s ), ( e, n ) ) ->
                        ( ( min w a.lon, min s a.lat ), ( max e a.lon, max n a.lat ) )
                    )
                    ( ( first.lon, first.lat ), ( first.lon, first.lat ) )
                |> Just
