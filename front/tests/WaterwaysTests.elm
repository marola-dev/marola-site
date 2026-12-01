module WaterwaysTests exposing (suite)

import Expect
import Json.Decode as D
import Test exposing (Test, describe, test)
import Waterways


file : String
file =
    """
    {"schema":1,"name":"Rio São Francisco","source":"OpenStreetMap contributors","licence":"ODbL-1.0",
     "osm_base":"2026-12-01T13:00:57Z","ways":[
       {"name":"Rio São Francisco","kind":"river","osm_ways":[1,2],
        "lines":[[[-20.2,-46.4],[-20.1,-46.3]],[[-10.5,-36.4],[-10.4,-36.3]]]},
       {"name":"Rio São Francisco","kind":"channel","osm_ways":[3],"lines":[[[-10.4,-36.3]]]}]}
    """


suite : Test
suite =
    describe "waterways"
        [ test "a waterways file decodes, and a one-point line is not drawable" <|
            \_ ->
                case D.decodeString Waterways.decoder file of
                    Ok found ->
                        Expect.all
                            [ \_ -> Expect.equal found.name "Rio São Francisco"
                            , \_ -> Expect.equal found.source "OpenStreetMap contributors"
                            , \_ -> Expect.equal (List.map .kind found.ways) [ Waterways.River, Waterways.Channel ]
                            , \_ -> Expect.equal (List.map (Waterways.drawableLines >> List.length) found.ways) [ 2, 0 ]
                            ]
                            ()

                    Err why ->
                        Expect.fail (D.errorToString why)
        , test "a kind this page does not know decodes as unknown, not as a failure" <|
            \_ ->
                let
                    one =
                        "{\"schema\":1,\"name\":\"x\",\"source\":\"y\",\"ways\":[{\"name\":\"x\",\"kind\":\"canal\",\"osm_ways\":[1],\"lines\":[[[0,0],[1,1]]]}]}"
                in
                case D.decodeString Waterways.decoder one of
                    Ok found ->
                        Expect.equal (List.map .kind found.ways) [ Waterways.Unknown "canal" ]

                    Err why ->
                        Expect.fail (D.errorToString why)
        , test "a schema this page does not read fails in words" <|
            \_ ->
                case D.decodeString Waterways.decoder "{\"schema\":2}" of
                    Ok _ ->
                        Expect.fail "a schema 2 file decoded"

                    Err why ->
                        Expect.equal (String.contains "Expecting schema 1 but got 2" (D.errorToString why)) True
        ]
