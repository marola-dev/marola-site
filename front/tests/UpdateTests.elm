module UpdateTests exposing (suite)

{-| The state machine against the fixture board and catalogs: what a visitor's action changes, and which effects it asks for.
-}

import Array
import Beach exposing (Selection(..))
import Config
import Dict
import Effect exposing (Camera(..), Effect(..))
import Expect
import I18n
import Language
import Layer
import Model exposing (AlertsState(..), MapState(..), Panel(..), Status(..), TrailsFile(..), WindState(..))
import Msg exposing (FetchError(..), Fold(..), Loaded(..), Msg(..))
import Params
import Support exposing (alertsSample, areaNamed, browser, fixture, loaded, platformsSample, run, trailsSample)
import Test exposing (Test, describe, test)
import Update
import Waterways
import WaveField


page : String -> Model.Model
page search =
    Tuple.first (loaded search)


river : String -> Waterways.Waterways
river name =
    { name = name
    , source = "OpenStreetMap contributors"
    , licence = Just "ODbL-1.0"
    , osmBase = Nothing
    , note = Nothing
    , ways = []
    }


has : List Effect -> Effect -> Bool
has effects wanted =
    List.member wanted effects


syncs : List Effect -> List String
syncs =
    List.filterMap
        (\e ->
            case e of
                SyncMap text ->
                    Just text

                _ ->
                    Nothing
        )


isFlow : Effect -> Bool
isFlow effect =
    case effect of
        SetFlow payload ->
            payload /= "null"

        _ ->
            False


isFit : Effect -> Bool
isFit e =
    case e of
        MoveCamera (Fit _ _ _ _ _ _ _) ->
            True

        _ ->
            False


isPan : Effect -> Bool
isPan e =
    case e of
        MoveCamera (Pan _ _) ->
            True

        _ ->
            False


isSync : Effect -> Bool
isSync e =
    case e of
        SyncMap _ ->
            True

        _ ->
            False


withTrails : String -> Model.Model
withTrails search =
    Tuple.first (Update.update (TrailsFileLoaded "floripa" (Ok trailsSample)) (page search))


unchanged : Model.Model -> Msg -> Expect.Expectation
unchanged model msg =
    Update.update msg model |> Expect.equal ( model, [] )


all : List Expect.Expectation -> Expect.Expectation
all checks =
    Expect.all (List.map always checks) ()


suite : Test
suite =
    describe "update"
        [ test "init reads the links it understands" <|
            \_ ->
                let
                    ( model, effects ) =
                        Update.init (browser "?layer=water&beaches=0&lang=en&trails=0" [ "pt-BR" ])
                in
                all
                    [ Expect.equal model.layer Layer.Water
                    , Expect.equal model.showBeaches False
                    , Expect.equal model.showTrails False
                    , Expect.equal model.loc.language Language.En
                    , Expect.equal effects [ FetchCatalog Language.PtBr, FetchCatalog Language.En, FetchCatalog Language.Ja, FetchCatalog Language.ZhHant, FetchAlerts, FetchWaterways "sao-francisco", FetchWaterways "amazonas" ]
                    ]
        , test "GFS is fetched when Wind is picked and a failed request can be retried" <|
            \_ ->
                let
                    ( started, initialEffects ) =
                        Update.init (browser "?layer=wind" [])

                    ( failed, _ ) =
                        Update.update (WindLoaded (Err NetworkError)) started

                    ( off, _ ) =
                        Update.update (LayerPressed Layer.Wind) failed

                    ( retry, retryEffects ) =
                        Update.update (LayerPressed Layer.Wind) off
                in
                all
                    [ Expect.equal started.windRequest True
                    , Expect.equal (has initialEffects FetchWind) True
                    , Expect.equal failed.wind WindMissing
                    , Expect.equal retry.windRequest True
                    , Expect.equal (has retryEffects FetchWind) True
                    ]
        , test "an area opening on Wind fetches the GFS forecast" <|
            \_ ->
                let
                    area =
                        areaNamed "floripa"

                    ( start, _ ) =
                        Update.init (browser "" [])

                    ( withArea, effects ) =
                        Update.update (AreasLoaded (Ok [ { area | layer = Just "wind" } ])) start
                in
                all
                    [ Expect.equal withArea.layer Layer.Wind
                    , Expect.equal (has effects FetchWind) True
                    ]
        , test "a valid GFS lead switches the layer while an invalid lead keeps it" <|
            \_ ->
                let
                    forecast =
                        { runInit = "2026-12-04T00:00:00Z"
                        , grid = WaveField.Structured { lon0 = -49, lat0 = -28, nx = 1, ny = 1, dx = 0.25, dy = 0.25 }
                        , steps =
                            [ { leadH = 9, validTime = "2026-12-04T09:00:00Z", east = Array.fromList [ 10 ], north = Array.fromList [ -20 ] }
                            , { leadH = 10, validTime = "2026-12-04T10:00:00Z", east = Array.fromList [ 20 ], north = Array.fromList [ 20 ] }
                            ]
                        }

                    ( ready, _ ) =
                        Update.update (WindLoaded (Ok forecast)) (page "?layer=wind")

                    ( next, effects ) =
                        Update.update (WindLeadPicked 10) ready

                    ( reopened, refreshEffects ) =
                        run next [ LayerPressed Layer.Wind, LayerPressed Layer.Wind ]

                    ( sameRun, _ ) =
                        Update.update (WindLoaded (Ok forecast)) reopened

                    tomorrow =
                        { forecast | runInit = "2026-12-05T00:00:00Z" }

                    ( newRun, _ ) =
                        Update.update (WindLoaded (Ok tomorrow)) reopened
                in
                all
                    [ Expect.equal ready.wind (WindReady forecast 9)
                    , Expect.equal next.wind (WindReady forecast 10)
                    , Expect.equal (Tuple.first (Update.update (WindLeadPicked 11) next)).wind next.wind
                    , Expect.equal (List.any isFlow effects) True
                    , Expect.equal (has refreshEffects FetchWind) True
                    , Expect.equal reopened.wind next.wind
                    , Expect.equal sameRun.wind next.wind
                    , Expect.equal sameRun.windRequest False
                    , Expect.equal newRun.wind (WindReady tomorrow 9)
                    ]
        , test "a river that fails to load leaves the ones already drawn" <|
            \_ ->
                let
                    ( one, _ ) =
                        Update.update (WaterwaysLoaded "sao-francisco" (Ok (river "Rio São Francisco"))) (page "")

                    ( failed, _ ) =
                        Update.update (WaterwaysLoaded "amazonas" (Err NetworkError)) one

                    ( both, _ ) =
                        Update.update (WaterwaysLoaded "amazonas" (Ok (river "Rio Amazonas"))) failed

                    ( amazonFirst, _ ) =
                        Update.update (WaterwaysLoaded "amazonas" (Ok (river "Rio Amazonas"))) (page "")

                    ( ordered, _ ) =
                        Update.update (WaterwaysLoaded "sao-francisco" (Ok (river "Rio São Francisco"))) amazonFirst
                in
                all
                    [ Expect.equal (List.map .name (Model.waterways one)) [ "Rio São Francisco" ]
                    , Expect.equal (List.map .name (Model.waterways failed)) [ "Rio São Francisco" ]
                    , Expect.equal (List.map .name (Model.waterways both)) [ "Rio São Francisco", "Rio Amazonas" ]
                    , Expect.equal (List.map .name (Model.waterways ordered)) [ "Rio São Francisco", "Rio Amazonas" ]
                    ]
        , test "init ignores a layer whose button is off" <|
            \_ ->
                all
                    [ Expect.equal (Tuple.first (Update.init (browser "?layer=sst" []))).layer Layer.Off
                    , Expect.equal (Tuple.first (Update.init (browser "?layer=nonsense" []))).layer Layer.Off
                    ]
        , test "the page waits for every catalog, then fetches the areas" <|
            \_ ->
                let
                    ( start, _ ) =
                        Update.init (browser "" [ "en-US" ])

                    ( one, first ) =
                        Update.update (CatalogLoaded Language.PtBr (Ok Support.emptyMessages)) start

                    ( two, _ ) =
                        Update.update (CatalogLoaded Language.En (Ok Support.emptyMessages)) one

                    ( three, _ ) =
                        Update.update (CatalogLoaded Language.Ja (Ok Support.emptyMessages)) two

                    ( all4, fourth ) =
                        Update.update (CatalogLoaded Language.ZhHant (Ok Support.emptyMessages)) three
                in
                all
                    [ Expect.equal first []
                    , Expect.equal one.catalogsPending 3
                    , Expect.equal three.catalogsPending 1
                    , Expect.equal all4.catalogsPending 0
                    , Expect.equal (has fourth FetchAreas) True
                    ]
        , test "a catalog that failed is said in the footer, and the page still goes on" <|
            \_ ->
                let
                    ( start, _ ) =
                        Update.init (browser "" [])

                    ( after, _ ) =
                        Update.update (CatalogLoaded Language.En (Err (HttpError 500))) start
                in
                all [ Expect.equal after.status (Failed "500 i18n/en.json" False), Expect.equal after.catalogsPending 3 ]
        , test "the area in the link wins over the first" <|
            \_ ->
                let
                    ( start, _ ) =
                        Update.init (browser "?area=rio" [])

                    ( model, effects ) =
                        Update.update (AreasLoaded (Ok [ areaNamed "floripa", areaNamed "rio" ])) start
                in
                all
                    [ Expect.equal model.area (Just (areaNamed "rio"))
                    , Expect.equal (has effects (FetchLatest "rio")) True
                    , Expect.equal (has effects (FetchTrails "rio")) True
                    , Expect.equal (has effects (InitMap -48.5 -27.6 Config.areaZoom)) True
                    , Expect.equal (has effects (FetchWater "rio")) True
                    , Expect.equal model.map MapLoading
                    , Expect.equal (Params.get model.query "area") (Just "rio")
                    ]
        , test "no areas is a status, not a crash" <|
            \_ ->
                let
                    ( start, _ ) =
                        Update.init (browser "" [])
                in
                Expect.equal (Tuple.first (Update.update (AreasLoaded (Ok [])) start)).status NoAreas
        , test "the newest day loads unless the link names one" <|
            \_ ->
                let
                    days =
                        [ { date = "2026-09-06", file = "a.json" }, { date = "2026-09-07", file = "b.json" } ]

                    area =
                        AreasLoaded (Ok [ areaNamed "floripa" ])

                    effectsFor search =
                        Tuple.second (run (Tuple.first (Update.init (browser search []))) [ area, LatestLoaded "floripa" (Ok days) ])
                in
                all
                    [ Expect.equal (has (effectsFor "") (FetchBoard "floripa" "2026-09-07" "b.json")) True
                    , Expect.equal (has (effectsFor "?day=2026-09-06") (FetchBoard "floripa" "2026-09-06" "a.json")) True
                    ]
        , test "an answer for an area the visitor left is dropped" <|
            \_ ->
                unchanged (page "") (BoardLoaded "rio" fixture.day "x.json" (Ok (Read fixture)))
        , test "a board newer than the page is reported" <|
            \_ ->
                Expect.equal (Tuple.first (Update.update (BoardLoaded "floripa" fixture.day "x.json" (Ok (Newer 9))) (page ""))).status (TooNew 9)
        , test "a failed board says the status and the path" <|
            \_ ->
                Expect.equal (Tuple.first (Update.update (BoardLoaded "floripa" fixture.day "x.json" (Err (HttpError 404))) (page ""))).status (Failed "404 data/floripa/x.json" True)
        , test "a loaded board shows its beaches and fits the map once" <|
            \_ ->
                let
                    ( model, effects ) =
                        loaded ""

                    ( again, more ) =
                        Update.update (BoardLoaded "floripa" fixture.day "x.json" (Ok (Read fixture))) model
                in
                all
                    [ Expect.equal model.status Idle
                    , Expect.notEqual model.hours []
                    , Expect.equal model.fitted True
                    , Expect.equal (List.any isFit effects) True
                    , case syncs effects of
                        [ text ] ->
                            Expect.equal ( String.contains "Praia da Joaquina" text, String.contains "Praia Brava" text ) ( True, True )

                        other ->
                            Expect.fail ("expected one sync, got " ++ String.fromInt (List.length other))

                    -- The second board of the same area keeps the view the visitor has.
                    , Expect.equal (List.any isFit more) False
                    , Expect.equal again.fitted True
                    ]
        , test "the first beach board cannot override the global wave map camera" <|
            \_ ->
                let
                    ( _, effects ) =
                        loaded "?layer=waves-ww3"
                in
                Expect.equal (List.any isFit effects) False
        , test "?embed=1 is the chrome-less page, off by default" <|
            \_ ->
                all
                    [ Expect.equal (Tuple.first (Update.init (browser "?embed=1" []))).embed True
                    , Expect.equal (Tuple.first (Update.init (browser "" []))).embed False
                    ]
        , test "the area's own layer is the one it opens on" <|
            \_ ->
                let
                    base =
                        areaNamed "complexo-lagunar"

                    area =
                        { base | layer = Just "water" }

                    ( start, _ ) =
                        Update.init (browser "?area=complexo-lagunar" [])

                    ( model, _ ) =
                        Update.update (AreasLoaded (Ok [ area ])) start
                in
                Expect.equal model.layer Layer.Water
        , test "an area without a layer starts on the plain map, not the previous area's layer" <|
            \_ ->
                let
                    base =
                        areaNamed "complexo-lagunar"

                    areas =
                        [ { base | layer = Just "water" }, areaNamed "rio" ]

                    switch search =
                        let
                            ( start, _ ) =
                                Update.init (browser search [])

                            ( water, _ ) =
                                Update.update (AreasLoaded (Ok areas)) start
                        in
                        Tuple.first (Update.update (AreaPicked "rio") water)
                in
                all
                    [ Expect.equal (switch "?area=complexo-lagunar").layer Layer.Off
                    , Expect.equal (switch "?area=complexo-lagunar&layer=water").layer Layer.Water
                    ]
        , test "a bounded, pinned area enters at its pin, frames its bounds and keeps them" <|
            \_ ->
                let
                    base =
                        areaNamed "complexo-lagunar"

                    pinned =
                        { base
                            | lat = -28.3287
                            , lon = -48.7973
                            , zoom = Just 9
                            , bounds = Just { west = -48.95, south = -28.63, east = -48.61, north = -28.07 }
                            , pin = Just { name = "Instituto Canto das Águas SC", names = Dict.empty, descriptions = Dict.empty, kind = "place", lat = -28.3287, lon = -48.7973, url = Nothing, labelBelow = False }
                        }

                    ( start, _ ) =
                        Update.init (browser "?area=complexo-lagunar" [])

                    ( areaModel, areaEffects ) =
                        Update.update (AreasLoaded (Ok [ pinned ])) start

                    ( model, boardEffects ) =
                        run areaModel
                            [ LatestLoaded "complexo-lagunar" (Ok [ { date = fixture.day, file = "x.json" } ])
                            , BoardLoaded "complexo-lagunar" fixture.day "x.json" (Ok (Read fixture))
                            ]
                in
                all
                    [ Expect.equal (has areaEffects (InitMap -48.7973 -28.3287 9)) True
                    , Expect.equal (has areaEffects (MoveCamera (Fit -48.95 -28.63 -48.61 -28.07 40 12 True))) True
                    , Expect.equal (List.any isFit boardEffects) False
                    , Expect.equal model.fitted False
                    ]
        , test "a beach in the link opens its card" <|
            \_ ->
                all
                    [ Expect.equal (page "?beach=Praia%20Brava").selected (Just "Praia Brava")
                    , Expect.equal (page "?beach=Nowhere").selected Nothing
                    ]
        , test "picking and closing a beach keeps the link in step" <|
            \_ ->
                let
                    ( picked, effects ) =
                        Update.update (BeachPicked "Praia Brava" True) (page "")

                    ( closed, _ ) =
                        Update.update CardClosed picked
                in
                all
                    [ Expect.equal picked.selected (Just "Praia Brava")
                    , Expect.equal (has effects (ReplaceUrl "/" (Params.toString picked.query))) True
                    , Expect.equal (Params.get picked.query "beach") (Just "Praia Brava")
                    , Expect.equal (List.any isPan effects) True
                    , Expect.equal closed.selected Nothing
                    , Expect.equal (Params.get closed.query "beach") Nothing
                    ]
        , test "closing with nothing open changes nothing" <|
            \_ -> unchanged (page "") CardClosed
        , test "the slider moves between best hour and a clock hour" <|
            \_ ->
                let
                    model =
                        page ""

                    ( moved, _ ) =
                        Update.update (HourMoved 0) model
                in
                all
                    [ Expect.equal (Just moved.selection) (List.head model.hours |> Maybe.map At)
                    , Expect.equal (Tuple.first (Update.update (HourMoved -1) moved)).selection BestHour
                    , Expect.equal (Tuple.first (Update.update (HourMoved 999) moved)).selection BestHour
                    ]
        , test "scuba toggles without turning the water layer off" <|
            \_ ->
                let
                    ( on, _ ) =
                        Update.update ScubaToggled (page "")

                    ( water, _ ) =
                        Update.update (LayerPressed Layer.Water) on

                    ( off, _ ) =
                        Update.update ScubaToggled water
                in
                Expect.all
                    [ \_ -> Expect.equal on.scuba True
                    , \_ -> Expect.equal ( water.layer, water.scuba ) ( Layer.Water, True )
                    , \_ -> Expect.equal ( off.scuba, Params.get off.query "scuba" ) ( False, Just "0" )
                    ]
                    ()
        , test "the rail ships alerts, water, clouds, wind, Marola Wave and platforms" <|
            \_ ->
                all
                    [ Expect.equal Layer.all [ Layer.Alerts, Layer.Water, Layer.Clouds, Layer.Wind, Layer.WavesOwn, Layer.Platforms ]
                    , Expect.equal (Layer.enabled Layer.Alerts) True
                    , Expect.equal (Layer.enabled Layer.Platforms) True
                    , Expect.equal (Layer.enabled Layer.Wind) True
                    , Expect.equal (Layer.enabled Layer.WavesDiff) False
                    , Expect.equal (Layer.ofKey "wind") (Just Layer.Wind)
                    ]
        , test "opening the alerts layer fetches the bulletin when it is not loaded" <|
            \_ ->
                let
                    ( model, effects ) =
                        Update.update (LayerPressed Layer.Alerts) (page "")
                in
                all
                    [ Expect.equal model.layer Layer.Alerts
                    , Expect.equal (has effects FetchAlerts) True
                    ]
        , test "opening the alerts layer after the snapshot loads fits the country and syncs the map" <|
            \_ ->
                let
                    ( loadedModel, _ ) =
                        Update.update (AlertsLoaded (Ok alertsSample)) (page "")

                    ( model, effects ) =
                        Update.update (LayerPressed Layer.Alerts) loadedModel
                in
                all
                    [ Expect.equal model.layer Layer.Alerts
                    , Expect.equal (List.any isFit effects) True
                    , Expect.equal (List.any isSync effects) True
                    ]
        , test "a ?alert= selection and AlertPicked open the alert, not a beach" <|
            \_ ->
                let
                    ( loadedModel, _ ) =
                        Update.update (AlertsLoaded (Ok alertsSample)) (page "?alert=3106")

                    ( picked, effects ) =
                        Update.update (AlertPicked "4304" True) loadedModel

                    ( closed, _ ) =
                        Update.update CardClosed picked
                in
                all
                    [ Expect.equal loadedModel.selectedAlert (Just "3106")
                    , Expect.equal picked.selectedAlert (Just "4304")
                    , Expect.equal picked.selected Nothing
                    , Expect.equal (Params.get picked.query "alert") (Just "4304")
                    , Expect.equal (List.any isPan effects) True
                    , Expect.equal closed.selectedAlert Nothing
                    , Expect.equal (Params.get closed.query "alert") Nothing
                    ]
        , test "a layer button that is off does nothing" <|
            \_ -> unchanged (page "") (LayerPressed Layer.Sst)
        , test "pressing the water layer twice turns it off" <|
            \_ ->
                let
                    ( on, _ ) =
                        Update.update (LayerPressed Layer.Water) (page "")
                in
                all
                    [ Expect.equal on.layer Layer.Water
                    , Expect.equal (Params.get on.query "layer") (Just "water")
                    , Expect.equal (Tuple.first (Update.update (LayerPressed Layer.Water) on)).layer Layer.Off
                    ]
        , test "the beach list and the trail panel never share the edge" <|
            \_ ->
                let
                    ( listOpen, _ ) =
                        Update.update ListToggled (page "")

                    ( trailsOpen, _ ) =
                        Update.update TrailPanelToggled listOpen
                in
                all
                    [ Expect.equal listOpen.panel BeachList
                    , Expect.equal trailsOpen.panel TrailList
                    , Expect.equal (Tuple.first (Update.update TrailPanelToggled trailsOpen)).panel Closed
                    ]
        , test "a style error before the map loads opens the list" <|
            \_ ->
                let
                    ( failed, _ ) =
                        Update.update (MapEvent "error" "style") (page "")
                in
                all [ Expect.equal failed.map (MapFailed "map.failed"), Expect.equal failed.panel BeachList ]
        , test "the map ready draws the river, which no toggle hides" <|
            \_ ->
                let
                    ( after, effects ) =
                        Update.update (MapEvent "ready" "") (page "")

                    isWater e =
                        case e of
                            SetWaterways _ ->
                                True

                            _ ->
                                False
                in
                all [ Expect.equal after.map MapReady, Expect.equal (List.any isWater effects) True ]
        , test "an error after the map is ready is ignored" <|
            \_ ->
                let
                    ( after, _ ) =
                        run (page "") [ MapEvent "ready" "", MapEvent "error" "tile" ]
                in
                all [ Expect.equal after.map MapReady, Expect.equal after.panel Closed ]
        , test "a click on a dot picks the beach without panning" <|
            \_ ->
                let
                    ( picked, effects ) =
                        Update.update (MapEvent "beach" "Praia Brava") (page "")
                in
                all [ Expect.equal picked.selected (Just "Praia Brava"), Expect.equal (List.any isPan effects) False ]
        , test "a click on the empty map closes the cards" <|
            \_ ->
                Expect.equal (Tuple.first (Update.update (MapEvent "click" "") (page "?beach=Praia%20Brava"))).selected Nothing
        , test "picking a language stores it and retitles the page" <|
            \_ ->
                let
                    ( after, effects ) =
                        Update.update (LanguagePicked Language.En) (page "")
                in
                all
                    [ Expect.equal after.loc.language Language.En
                    , Expect.equal (Params.get after.query "lang") (Just "en")
                    , Expect.equal (has effects (StoreLanguage Language.En)) True
                    , Expect.equal (has effects (SetDocument "en" "marola: sea conditions at every beach")) True
                    , Expect.notEqual (syncs effects) []
                    , Expect.equal
                        (List.any
                            (\e ->
                                case e of
                                    FetchBoard _ _ _ ->
                                        True

                                    _ ->
                                        False
                            )
                            effects
                        )
                        False
                    ]
        , test "the same language again changes nothing" <|
            \_ -> unchanged (page "") (LanguagePicked Language.PtBr)
        , test "a picked route closes the beach card" <|
            \_ ->
                let
                    ( picked, _ ) =
                        Update.update (TrailChosen 0 True) (withTrails "?beach=Praia%20Brava")
                in
                all
                    [ Expect.equal picked.trailSelected (Just 0)
                    , Expect.equal picked.selected Nothing
                    , Expect.equal (Params.get picked.query "beach") Nothing
                    ]
        , test "a route id that does not exist changes nothing" <|
            \_ -> unchanged (withTrails "") (TrailChosen 99999 True)
        , test "a missing trail file falls back to the board" <|
            \_ ->
                let
                    ( after, _ ) =
                        Update.update (TrailsFileLoaded "floripa" (Err NetworkError)) (page "")
                in
                all [ Expect.equal after.trailsFile TrailsMissing, Expect.notEqual (Model.trails after) Nothing ]
        , test "the location answer ranks by distance and opens the list" <|
            \_ ->
                let
                    here =
                        { lat = -27.6, lon = -48.5 }

                    ( after, _ ) =
                        Update.update (Located (Ok here)) (page "")
                in
                all
                    [ Expect.equal after.here (Just here)
                    , Expect.equal after.panel BeachList
                    , Expect.equal (Tuple.first (Update.update NearPressed after)).here Nothing
                    ]
        , test "a refused location is said in the page's language" <|
            \_ ->
                let
                    model =
                        page ""
                in
                Expect.equal (Tuple.second (Update.update (Located (Err "denied")) model)) [ Alert (I18n.t model.loc "near.denied" []) ]
        , test "the playlist button opens the player and closes it again, with no effect" <|
            \_ ->
                let
                    ( on, effects ) =
                        Update.update PlaylistPressed (page "")
                in
                all
                    [ Expect.equal on.playlistOpen True
                    , Expect.equal (Tuple.first (Update.update (TrackSelected "another") on)).trackId "another"
                    , Expect.equal effects []
                    , Expect.equal (Tuple.first (Update.update PlaylistPressed on)).playlistOpen False
                    ]
        , test "dragging the player moves it by the pointer's deltas, and the drop stills it" <|
            \_ ->
                let
                    start =
                        page ""

                    ( gripped, first ) =
                        Update.update (PlayerDragStarted 100 100) start

                    ( moved, moveEffects ) =
                        Update.update (PlayerDragged 140 90) gripped

                    ( more, moreEffects ) =
                        Update.update (PlayerDragged 60 130) moved

                    ( dropped, dropEffects ) =
                        Update.update PlayerDragEnded more
                in
                all
                    [ Expect.equal first []
                    , Expect.equal gripped.playerOffset ( 0, 0 )
                    , Expect.equal moved.playerOffset ( 40, -10 )
                    , Expect.equal moveEffects [ MovePlayer 40 -10 ]
                    , Expect.equal more.playerOffset ( -40, 30 )
                    , Expect.equal moreEffects [ MovePlayer -40 30 ]
                    , Expect.equal dropped.playerOffset ( -40, 30 )
                    , Expect.equal dropEffects []
                    ]
        , test "a pointer move with no drag on hand changes nothing" <|
            \_ ->
                let
                    ( model, effects ) =
                        Update.update (PlayerDragged 10 10) (page "")
                in
                all
                    [ Expect.equal model.playerOffset ( 0, 0 )
                    , Expect.equal effects []
                    ]
        , test "the SOS panel opens, and closing it gives the focus back" <|
            \_ ->
                let
                    ( on, _ ) =
                        Update.update SosToggled (page "")

                    ( off, effects ) =
                        Update.update SosClosed on
                in
                all
                    [ Expect.equal on.sosOpen True
                    , Expect.equal off.sosOpen False
                    , Expect.equal effects [ Focus "sos" ]
                    , unchanged off SosClosed
                    ]
        , test "the folds toggle on their own" <|
            \_ ->
                let
                    ( lore, _ ) =
                        Update.update (FoldToggled LoreFold) (page "")
                in
                all
                    [ Expect.equal ( lore.loreOpen, lore.blurbOpen ) ( True, False )
                    , Expect.equal (Tuple.first (Update.update (FoldToggled BlurbFold) lore)).blurbOpen True
                    ]
        , test "the beach and trail toggles write the link and redraw" <|
            \_ ->
                let
                    model =
                        page ""

                    ( off, effects ) =
                        Update.update BeachesToggled model
                in
                all
                    [ Expect.equal off.showBeaches False
                    , Expect.equal (Params.get off.query "beaches") (Just "0")
                    , Expect.notEqual (syncs effects) []
                    , Expect.equal (Params.get (Tuple.first (Update.update BeachesToggled off)).query "beaches") (Just "1")
                    , Expect.equal (Tuple.first (Update.update TrailsToggled model)).showTrails False
                    ]
        , test "picking an area starts afresh and fetches its data" <|
            \_ ->
                let
                    model =
                        page "?beach=Praia%20Brava"

                    ( after, effects ) =
                        Update.update (AreaPicked "rio") model

                    any pred =
                        List.any pred effects
                in
                all
                    [ Expect.equal after.area (Just (areaNamed "rio"))
                    , Expect.equal after.board Nothing
                    , Expect.equal after.selected Nothing
                    , Expect.equal (Params.get after.query "beach") Nothing
                    , Expect.equal (has effects (FetchLatest "rio")) True
                    , Expect.equal
                        (any
                            (\e ->
                                case e of
                                    InitMap _ _ _ ->
                                        True

                                    _ ->
                                        False
                            )
                        )
                        False
                    , Expect.equal
                        (any
                            (\e ->
                                case e of
                                    MoveCamera (Jump _ _ _) ->
                                        True

                                    _ ->
                                        False
                            )
                        )
                        True
                    , unchanged model (AreaPicked "nowhere")
                    ]
        , test "the hidden scorecard does not request scores.json" <|
            \_ ->
                let
                    latest : WaveField.Latest
                    latest =
                        { runInit = "2026-12-02T00Z"
                        , generated = "2026-12-02T05:10:00Z"
                        , models = []
                        , scores = Just "2026-12-02T00Z/scores.json"
                        }

                    ( opened, _ ) =
                        Update.update (LayerPressed Layer.WavesScores) (page "")

                    ( _, effects ) =
                        Update.update (WaveLatestLoaded (Ok latest)) opened
                in
                Expect.equal (has effects (FetchWaveFile "2026-12-02T00Z/scores.json")) False
        , test "the platforms layer fetches lazily, fits the offshore bounds, picks a unit and restores beaches on exit" <|
            \_ ->
                let
                    model =
                        page ""

                    ( pressed, pressEffects ) =
                        Update.update (LayerPressed Layer.Platforms) model

                    ( ready, loadEffects ) =
                        Update.update (PlatformsLoaded (Ok platformsSample)) pressed

                    ( picked, pickEffects ) =
                        Update.update (PlatformPicked "fpadg" True) ready

                    ( viaMap, mapEffects ) =
                        Update.update (MapEvent "platform" "pce-1") ready

                    ( closed, closeEffects ) =
                        Update.update CardClosed picked

                    ( left, leaveEffects ) =
                        Update.update (LayerPressed Layer.Platforms) picked

                    hasFit effs =
                        List.any
                            (\e ->
                                case e of
                                    MoveCamera (Fit _ _ _ _ _ _ _) ->
                                        True

                                    _ ->
                                        False
                            )
                            effs

                    hasPan effs =
                        List.any
                            (\e ->
                                case e of
                                    MoveCamera (Pan _ _) ->
                                        True

                                    _ ->
                                        False
                            )
                            effs
                in
                all
                    [ Expect.equal pressed.layer Layer.Platforms
                    , Expect.equal (has pressEffects FetchPlatforms) True
                    , Expect.equal (Params.get pressed.query "layer") (Just "platforms")
                    , Expect.equal ready.platformsFitted True
                    , Expect.equal (hasFit loadEffects) True
                    , Expect.equal picked.selectedPlatform (Just "fpadg")
                    , Expect.equal (Params.get picked.query "platform") (Just "fpadg")
                    , Expect.equal (hasPan pickEffects) True
                    , Expect.equal viaMap.selectedPlatform (Just "pce-1")
                    , Expect.equal (hasPan mapEffects) False
                    , Expect.equal closed.selectedPlatform Nothing
                    , Expect.equal (Params.get closed.query "platform") Nothing
                    , Expect.notEqual (syncs closeEffects) []
                    , Expect.equal left.layer Layer.Off
                    , Expect.equal left.selectedPlatform Nothing
                    , Expect.equal (Params.get left.query "platform") Nothing
                    , Expect.equal (hasFit leaveEffects) True
                    ]
        ]
