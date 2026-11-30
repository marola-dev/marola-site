module AlertsTests exposing (suite)

{-| The CEMADEN snapshot decoder and the national bounds, against the committed fixture.
-}

import Alerts
import Expect
import Support exposing (alertsSample)
import Test exposing (Test, describe, test)


all : List Expect.Expectation -> Expect.Expectation
all checks =
    Expect.all (List.map always checks) ()


suite : Test
suite =
    describe "alerts"
        [ test "decodes the CEMADEN bulletin and its points" <|
            \_ ->
                all
                    [ Expect.equal alertsSample.bulletin.date "2026-11-30"
                    , Expect.equal alertsSample.bulletin.publishedAt (Just "2026-11-30T03:26:00-03:00")
                    , Expect.equal (List.length alertsSample.alerts) 2
                    , Expect.equal (Maybe.map .level (Alerts.byId "3106" alertsSample)) (Just Alerts.High)
                    , Expect.equal (Maybe.map (\a -> List.length a.risks) (Alerts.byId "3106" alertsSample)) (Just 2)
                    , Expect.equal (Maybe.map .levelLabel (Alerts.byId "4304" alertsSample)) (Just "MODERADA")
                    ]
        , test "the country bounds cover every point" <|
            \_ ->
                Expect.equal (Alerts.bounds alertsSample) (Just ( ( -55.9159, -29.8823 ), ( -42.8103, -20.9981 ) ))
        , test "the wire words map to the grades and kinds the view styles" <|
            \_ ->
                all
                    [ Expect.equal (Alerts.levelOf "high") Alerts.High
                    , Expect.equal (Alerts.levelOf "moderate") Alerts.Moderate
                    , Expect.equal (Alerts.levelOf "low") Alerts.Low
                    , Expect.equal (Alerts.levelOf "unknown") Alerts.Low
                    , Expect.equal (Alerts.levelClass Alerts.High) "high"
                    , Expect.equal (Alerts.levelClass Alerts.Moderate) "moderate"
                    , Expect.equal (Alerts.kindKey Alerts.Hydrological) "alerts.kind_hydrological"
                    , Expect.equal (Alerts.kindKey Alerts.Geological) "alerts.kind_geological"
                    ]
        ]
