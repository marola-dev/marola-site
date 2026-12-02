module Waterways exposing (Kind(..), Waterway, Waterways, decoder, drawableLines, kindKey)

{-| A named waterway, from `data/waterways/<file>.json`: the national rivers, one file each, drawn in
every view (ADR 0009, ADR 0010).
-}

import Dec exposing (andMap, required)
import Geo exposing (Point)
import Json.Decode as D exposing (Decoder)


{-| The OSM `waterway` value, as the file names it; a new one shows as unknown, never as a crash.
-}
type Kind
    = River
    | Channel
    | Unknown String


type alias Waterway =
    { name : String
    , kind : Kind
    , osmWays : List Int
    , lines : List (List Point)
    }


type alias Waterways =
    { name : String
    , source : String
    , licence : Maybe String
    , osmBase : Maybe String
    , note : Maybe String
    , ways : List Waterway
    }


schema : Int
schema =
    1


{-| The catalog key of a kind, for the tooltip.
-}
kindKey : Kind -> String
kindKey kind =
    case kind of
        River ->
            "waterway.river"

        Channel ->
            "waterway.channel"

        Unknown _ ->
            "waterway.other"


parseKind : String -> Kind
parseKind value =
    case value of
        "river" ->
            River

        "channel" ->
            Channel

        other ->
            Unknown other


{-| A line of one point has nothing to draw.
-}
drawableLines : Waterway -> List (List Point)
drawableLines way =
    List.filter (\line -> List.length line >= 2) way.lines


wayDecoder : Decoder Waterway
wayDecoder =
    D.succeed Waterway
        |> required "name" D.string
        |> required "kind" (Dec.enum parseKind)
        |> required "osm_ways" (D.list Dec.int)
        |> required "lines" (D.list (D.list Geo.latLonDecoder))


body : Decoder Waterways
body =
    D.succeed Waterways
        |> required "name" D.string
        |> required "source" D.string
        |> andMap (Dec.optional "licence" D.string)
        |> andMap (Dec.optional "osm_base" D.string)
        |> andMap (Dec.optional "note" D.string)
        |> required "ways" (D.list wayDecoder)


decoder : Decoder Waterways
decoder =
    D.field "schema" Dec.int
        |> D.andThen
            (\found ->
                if found == schema then
                    body

                else
                    D.fail ("Expecting schema " ++ String.fromInt schema ++ " but got " ++ String.fromInt found)
            )
