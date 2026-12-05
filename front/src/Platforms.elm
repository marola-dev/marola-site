module Platforms exposing (Kind(..), Platform, Platforms, Registry, Source, bounds, byId, decoder, kindBadgeKey, kindClass, kindKey, kindOf)

{-| The ANP operating offshore platforms and FPSO registry (`site/platforms/latest.json`, served as
`platforms.json`; `PLATFORMS.md` records the source and its limits). Names, operators, fields and
classifications are ANP's own Portuguese registry values and stay verbatim.
-}

import Dec
import Json.Decode as D exposing (Decoder)


type Kind
    = Fixed
    | Fpso
    | SemiSub
    | Tlp
    | Other


type alias Platform =
    { id : String
    , code : String
    , name : String
    , kind : Kind
    , classification : String
    , basin : String
    , fields : String
    , operator : String
    , waterDepthM : Maybe Int
    , offloading : String
    , startYear : Maybe Int
    , lat : Float
    , lon : Float
    , oilCapacityBpd : Maybe Float
    , gasCapacityKm3d : Maybe Float
    }


type alias Registry =
    { updatedAt : Maybe String
    , csvUrl : String
    , pageUrl : String
    , datum : String
    }


type alias Source =
    { name : String
    , url : String
    , licence : String
    }


type alias Platforms =
    { generatedAt : String
    , registry : Registry
    , source : Source
    , platforms : List Platform
    }


kindOf : String -> Kind
kindOf value =
    case value of
        "fixed" ->
            Fixed

        "fpso" ->
            Fpso

        "semi_sub" ->
            SemiSub

        "tlp" ->
            Tlp

        _ ->
            Other


kindClass : Kind -> String
kindClass kind =
    case kind of
        Fixed ->
            "fixed"

        Fpso ->
            "fpso"

        SemiSub ->
            "semi-sub"

        Tlp ->
            "tlp"

        Other ->
            "other"


kindKey : Kind -> String
kindKey kind =
    case kind of
        Fixed ->
            "platforms.kind_fixed"

        Fpso ->
            "platforms.kind_fpso"

        SemiSub ->
            "platforms.kind_semi_sub"

        Tlp ->
            "platforms.kind_tlp"

        Other ->
            "platforms.kind_other"


kindBadgeKey : Kind -> String
kindBadgeKey kind =
    case kind of
        Fixed ->
            "platforms.badge_fixed"

        Fpso ->
            "platforms.badge_fpso"

        SemiSub ->
            "platforms.badge_semi_sub"

        Tlp ->
            "platforms.badge_tlp"

        Other ->
            "platforms.badge_other"


andMap : Decoder a -> Decoder (a -> b) -> Decoder b
andMap =
    D.map2 (|>)


platformDecoder : Decoder Platform
platformDecoder =
    D.succeed Platform
        |> andMap (D.field "id" D.string)
        |> andMap (D.field "code" D.string)
        |> andMap (D.field "name" D.string)
        |> andMap (D.field "kind" (Dec.enum kindOf))
        |> andMap (D.field "classification" D.string)
        |> andMap (D.field "basin" D.string)
        |> andMap (D.field "fields" D.string)
        |> andMap (D.field "operator" D.string)
        |> andMap (Dec.optional "water_depth_m" D.int)
        |> andMap (D.field "offloading" D.string)
        |> andMap (Dec.optional "start_year" D.int)
        |> andMap (D.field "lat" D.float)
        |> andMap (D.field "lon" D.float)
        |> andMap (Dec.optional "oil_capacity_bpd" D.float)
        |> andMap (Dec.optional "gas_capacity_km3d" D.float)


registryDecoder : Decoder Registry
registryDecoder =
    D.map4 Registry
        (Dec.optional "updated_at" D.string)
        (D.field "csv_url" D.string)
        (D.field "page_url" D.string)
        (D.field "datum" D.string)


sourceDecoder : Decoder Source
sourceDecoder =
    D.map3 Source
        (D.field "name" D.string)
        (D.field "url" D.string)
        (D.field "licence" D.string)


decoder : Decoder Platforms
decoder =
    D.map4 Platforms
        (D.field "generated_at" D.string)
        (D.field "registry" registryDecoder)
        (D.field "source" sourceDecoder)
        (D.field "platforms" (D.list platformDecoder))


byId : String -> Platforms -> Maybe Platform
byId id found =
    List.filter (\p -> p.id == id) found.platforms |> List.head


bounds : Platforms -> Maybe ( ( Float, Float ), ( Float, Float ) )
bounds found =
    case found.platforms of
        [] ->
            Nothing

        first :: rest ->
            rest
                |> List.foldl
                    (\p ( ( w, s ), ( e, n ) ) ->
                        ( ( min w p.lon, min s p.lat ), ( max e p.lon, max n p.lat ) )
                    )
                    ( ( first.lon, first.lat ), ( first.lon, first.lat ) )
                |> Just
