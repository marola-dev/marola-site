module PlatformsTests exposing (suite)

{-| The ANP offshore platforms snapshot decoder, kind helpers and bounds, against the fixture.
-}

import Expect
import Platforms
import Support exposing (platformsSample)
import Test exposing (Test, describe, test)


all : List Expect.Expectation -> Expect.Expectation
all checks =
    Expect.all (List.map always checks) ()


suite : Test
suite =
    describe "platforms"
        [ test "decodes the ANP registry and its operating units" <|
            \_ ->
                all
                    [ Expect.equal platformsSample.registry.updatedAt (Just "2026-12-02")
                    , Expect.equal platformsSample.registry.datum "SIRGAS2000"
                    , Expect.equal platformsSample.source.name "ANP"
                    , Expect.equal (List.length platformsSample.platforms) 3
                    , Expect.equal (Maybe.map .kind (Platforms.byId "fpadg" platformsSample)) (Just Platforms.Fpso)
                    , Expect.equal (Maybe.map .kind (Platforms.byId "pce-1" platformsSample)) (Just Platforms.Fixed)
                    , Expect.equal (Maybe.map .kind (Platforms.byId "p-25" platformsSample)) (Just Platforms.SemiSub)
                    , Expect.equal (Maybe.andThen .waterDepthM (Platforms.byId "fpadg" platformsSample)) (Just 1890)
                    ]
        , test "the offshore bounds cover every unit" <|
            \_ ->
                Expect.equal (Platforms.bounds platformsSample) (Just ( ( -42.18826083, -24.55964917 ), ( -39.91692611, -22.10946389 ) ))
        , test "the wire words map to the kinds, classes and i18n keys" <|
            \_ ->
                all
                    [ Expect.equal (Platforms.kindOf "fixed") Platforms.Fixed
                    , Expect.equal (Platforms.kindOf "fpso") Platforms.Fpso
                    , Expect.equal (Platforms.kindOf "semi_sub") Platforms.SemiSub
                    , Expect.equal (Platforms.kindOf "tlp") Platforms.Tlp
                    , Expect.equal (Platforms.kindOf "mopu") Platforms.Other
                    , Expect.equal (Platforms.kindClass Platforms.Fixed) "fixed"
                    , Expect.equal (Platforms.kindClass Platforms.Fpso) "fpso"
                    , Expect.equal (Platforms.kindClass Platforms.SemiSub) "semi-sub"
                    , Expect.equal (Platforms.kindKey Platforms.Fixed) "platforms.kind_fixed"
                    , Expect.equal (Platforms.kindBadgeKey Platforms.Fpso) "platforms.badge_fpso"
                    ]
        ]
