module WaterwayGeo exposing (collection, tip)

{-| The waterways as GeoJSON for the map's line layer: one feature per way, with the name and kind
its popup shows.
-}

import Config
import Geo exposing (Point)
import I18n exposing (Locale)
import Icons
import Json.Encode as E
import Tree exposing (Tree)
import Waterways exposing (Waterway, Waterways)


tip : Waterway -> Locale -> Tree
tip way loc =
    Tree.el "span" [] [ Icons.icon "droplet", Tree.text (" " ++ way.name ++ " · " ++ I18n.t loc (Waterways.kindKey way.kind) []) ]


coordinates : List Point -> E.Value
coordinates line =
    E.list (\p -> E.list E.float [ p.lon, p.lat ]) line


feature : Int -> Waterway -> Locale -> Maybe E.Value
feature id way loc =
    case Waterways.drawableLines way of
        [] ->
            Nothing

        lines ->
            Just
                (E.object
                    [ ( "type", E.string "Feature" )
                    , ( "properties"
                      , E.object
                            [ ( "id", E.int id )
                            , ( "color", E.string Config.waterwayColour )
                            , ( "casing", E.string Config.waterwayCasing )

                            -- MapLibre keeps a property that is not a number or text as text anyway; the map parses it back.
                            , ( "tip", E.string (E.encode 0 (Tree.toJson (tip way loc))) )
                            ]
                      )
                    , ( "geometry", E.object [ ( "type", E.string "MultiLineString" ), ( "coordinates", E.list coordinates lines ) ] )
                    ]
                )


{-| Every national river the page has, as one FeatureCollection; a way with no drawable line is left
out.
-}
collection : List Waterways -> Locale -> String
collection files loc =
    let
        features =
            files
                |> List.concatMap .ways
                |> List.indexedMap (\id way -> feature id way loc)
                |> List.filterMap identity
    in
    E.object [ ( "type", E.string "FeatureCollection" ), ( "features", E.list identity features ) ]
        |> E.encode 0
