module Update exposing (Env, describe, init, update)

{-| The page's one state machine: a message and a model in, a model and a list of effects out.
Nothing here touches the browser, so every path is a test.
-}

import Alerts
import Area exposing (Area)
import Beach exposing (Beach, Selection(..))
import Board exposing (Board)
import Config
import Dict exposing (Dict)
import Effect exposing (Camera(..), Effect(..))
import FlowData
import Geo exposing (Point)
import I18n
import Language exposing (Language)
import Layer exposing (Layer)
import MapView
import Model exposing (AlertsState(..), DayEntry, MapState(..), Model, Panel(..), PlatformsState(..), Status(..), TrailsFile(..), WaterwaysState(..), WaveFeed(..), WaveRun, WaveState(..), WindState(..))
import Msg exposing (FetchError(..), Fold(..), Loaded(..), Msg(..))
import Params exposing (Query)
import Parse
import Platforms
import TrailGeo
import Trails exposing (Route, Trails)
import Tuple
import WaterFile
import WaterwayGeo
import Waterways
import WaveField
import WaveLayer
import WaveScores


{-| What the page reads from the browser before it starts.
-}
type alias Env =
    { path : String
    , query : Query
    , languages : List String
    , storedLanguage : Maybe String
    , reducedMotion : Bool
    }



-- What every part shares: the query string, the effects that bring the map up to date, and the
-- way a failed request reads in the footer.


active : Model -> Bool
active model =
    model.map == MapLoading || model.map == MapReady


setParam : Model -> String -> String -> Model
setParam model key value =
    { model | query = Params.set model.query key value }


deleteParam : Model -> String -> Model
deleteParam model key =
    { model | query = Params.delete model.query key }


url : Model -> Effect
url model =
    ReplaceUrl model.path (Params.toString model.query)


{-| The markers, raster and visibility, when there is a map to hold them.
-}
sync : Model -> List Effect -> ( Model, List Effect )
sync model more =
    if active model then
        ( model, SyncMap (MapView.syncJson model) :: more )

    else
        ( model, more )


trailEffects : Model -> List Effect
trailEffects model =
    if active model then
        [ SetTrails (TrailGeo.collection (Model.trails model) model.loc) ]

    else
        []


{-| The named waterways: one national file, drawn in every view, so the layer follows the language
and nothing else.
-}
waterwayEffects : Model -> List Effect
waterwayEffects model =
    if active model then
        [ SetWaterways (WaterwayGeo.collection (Model.waterways model) model.loc) ]

    else
        []


flowEffects : Model -> List Effect
flowEffects model =
    if active model then
        [ SetFlow (FlowData.json model)
        , SetWave (WaveLayer.json model.loc model.layer (Model.waveState model))
        ]

    else
        []


{-| A wave layer needs its artifact before it can draw: the latest pointer, then each arm's index,
then the step on screen. A failure leaves the other arm alone (MIP-0093 §7).
-}
isWave : Layer -> Bool
isWave layer =
    List.member layer [ Layer.WavesOwn, Layer.WavesGfs, Layer.WavesDiff, Layer.WavesScores ]


needsOwn : Layer -> Bool
needsOwn layer =
    layer == Layer.WavesOwn || layer == Layer.WavesDiff


needsGfs : Layer -> Bool
needsGfs layer =
    layer == Layer.WavesGfs || layer == Layer.WavesDiff


modelRefFor : String -> WaveField.Latest -> Maybe WaveField.ModelRef
modelRefFor name latest =
    List.filter (\entry -> entry.model == name) latest.models |> List.head


directoryOf : String -> String
directoryOf path =
    String.join "/" (List.take (max 0 (List.length (String.split "/" path) - 1)) (String.split "/" path))


waveFetch : Model -> List Effect
waveFetch model =
    if not (isWave model.layer) then
        []

    else
        case Model.waveState model of
            WavesReady run ->
                let
                    pathPrefix =
                        case Model.waveFeed model.layer of
                            Global ->
                                "global/"

                            Noaa ->
                                "noaa/"

                            Regional ->
                                ""

                    index name =
                        if name == "ww3-gpu" then
                            run.ownIndex

                        else
                            run.gfsIndex

                    step name =
                        if name == "ww3-gpu" then
                            run.ownStep

                        else
                            run.gfsStep

                    fetchIndex name =
                        modelRefFor name run.latest
                            |> Maybe.map (\entry -> [ FetchWaveFile (pathPrefix ++ entry.index) ])
                            |> Maybe.withDefault []

                    fetchStep name =
                        case ( modelRefFor name run.latest, index name ) of
                            ( Just entry, Just loaded ) ->
                                case WaveField.stepForLead run.lead loaded of
                                    Just ref ->
                                        [ FetchWaveFile (pathPrefix ++ directoryOf entry.index ++ "/" ++ ref.file) ]

                                    Nothing ->
                                        []

                            _ ->
                                []

                    own =
                        if needsOwn model.layer then
                            if index "ww3-gpu" == Nothing then
                                fetchIndex "ww3-gpu"

                            else if step "ww3-gpu" == Nothing then
                                fetchStep "ww3-gpu"

                            else
                                []

                        else
                            []

                    gfs =
                        if needsGfs model.layer then
                            if index "gfs-wave" == Nothing then
                                fetchIndex "gfs-wave"

                            else if step "gfs-wave" == Nothing then
                                fetchStep "gfs-wave"

                            else
                                []

                        else
                            []

                    scores =
                        if model.layer == Layer.WavesScores && run.scores == Nothing && not run.scoresMissing then
                            run.latest.scores
                                |> Maybe.map (\path -> [ FetchWaveFile path ])
                                |> Maybe.withDefault []

                        else
                            []
                in
                own ++ gfs ++ scores

            WavesPending ->
                case Model.waveFeed model.layer of
                    Global ->
                        [ FetchWaveFile "global/latest.json" ]

                    Noaa ->
                        [ FetchWaveFile "noaa/latest.json" ]

                    Regional ->
                        [ FetchWaveLatest ]

            WavesNoRun ->
                []


currentArea : Model -> Maybe String
currentArea model =
    Maybe.map .id model.area


{-| The answer to a request for an area the visitor has left is not theirs any more.
-}
guardArea : Model -> String -> (() -> ( Model, List Effect )) -> ( Model, List Effect )
guardArea model area next =
    if currentArea model == Just area then
        next ()

    else
        ( model, [] )


guardDay : Model -> String -> String -> (() -> ( Model, List Effect )) -> ( Model, List Effect )
guardDay model area day next =
    if currentArea model == Just area && model.day == Just day then
        next ()

    else
        ( model, [] )


{-| What the footer says of a failed request: the status and the path, as the old page's
`fetchJson` did, through the catalog (in English when the catalog is what failed to load). The
flag is true for a missing file.
-}
describe : I18n.Locale -> FetchError -> String -> ( String, Bool )
describe loc error path =
    let
        say key english =
            let
                text =
                    I18n.t loc key [ I18n.arg "path" path ]
            in
            if text == key then
                english ++ " " ++ path

            else
                text
    in
    case error of
        HttpError status ->
            ( String.fromInt status ++ " " ++ path, status == 404 )

        NetworkError ->
            ( say "fail.network" "network error", False )

        BadUrl ->
            ( say "fail.bad_url" "bad address", False )

        BadData _ ->
            ( say "fail.bad_data" "bad data", False )


fail : Model -> FetchError -> String -> ( Model, List Effect )
fail model error path =
    let
        ( text, missing ) =
            describe model.loc error path
    in
    ( { model | status = Failed text missing }, [] )



-- Data arriving, and the choice of an area or a day that starts a load.


catalogLoaded : Model -> Language -> Result FetchError (Dict String String) -> ( Model, List Effect )
catalogLoaded model language result =
    let
        loc =
            model.loc

        catalog =
            case result of
                Ok messages ->
                    Dict.insert (Language.tag language) messages loc.catalog

                Err _ ->
                    loc.catalog

        pending =
            model.catalogsPending - 1

        next0 =
            { model | loc = { loc | catalog = catalog }, catalogsPending = pending }

        next =
            case result of
                Err e ->
                    { next0 | status = Failed (Tuple.first (describe next0.loc e ("i18n/" ++ Language.tag language ++ ".json"))) False }

                Ok _ ->
                    next0
    in
    if pending == 0 then
        ( next, [ SetDocument (Language.tag model.loc.language) (I18n.t next.loc "title.map" []), FetchAreas ] )

    else
        ( next, [] )


selectArea : Model -> Area -> ( Model, List Effect )
selectArea model area =
    let
        firstMap =
            model.map == MapNone

        areaLayer =
            area.layer
                |> Maybe.andThen Layer.ofKey
                |> Maybe.andThen
                    (\l ->
                        if Layer.enabled l then
                            Just l

                        else
                            Nothing
                    )

        -- The area's own layer, or the plain map: an area without one must not inherit the layer
        -- the previous area opened on. A `?layer=` in the link still wins.
        layer =
            if Params.get model.query "layer" == Nothing then
                Maybe.withDefault Layer.Off areaLayer

            else
                model.layer

        next0 =
            setParam
                { model
                    | area = Just area
                    , layer = layer
                    , status = Loading area.name
                    , trailsFile = TrailsPending
                    , waterFile = Model.WaterFilePending
                    , selectedAlert =
                        if model.area == Nothing then
                            model.selectedAlert

                        else
                            Nothing
                    , selectedPlatform =
                        if model.area == Nothing then
                            model.selectedPlatform

                        else
                            Nothing
                    , trailSelected = Nothing
                    , map =
                        if firstMap then
                            MapLoading

                        else
                            model.map
                }
                "area"
                area.id

        -- A ?alert= or ?platform= link belongs to the map, not to an area: the first area keeps it, a change clears it.
        withArea =
            if model.area == Nothing then
                next0

            else
                deleteParam (deleteParam next0 "alert") "platform"

        ( withWind, wind ) =
            if layer /= model.layer then
                windFetch withArea

            else
                ( withArea, [] )

        ( next, platformsEff ) =
            if layer /= model.layer then
                platformsFetch withWind

            else
                ( withWind, [] )

        zoom =
            area.zoom
                |> Maybe.map toFloat
                |> Maybe.withDefault Config.areaZoom

        -- National layers (alerts, platforms, global waves) keep their own camera across area switches.
        keepCamera =
            layer == Layer.Alerts || layer == Layer.Platforms || layer == Layer.WavesOwn

        mapEffect =
            if firstMap then
                [ InitMap area.lon area.lat zoom ]

            else if keepCamera then
                []

            else
                [ MoveCamera (Jump area.lon area.lat zoom) ]

        boundsEffect =
            if keepCamera then
                []

            else
                case area.bounds of
                    Just b ->
                        [ MoveCamera (Fit b.west b.south b.east b.north 40 12 True) ]

                    Nothing ->
                        []
    in
    ( next, [ url next ] ++ mapEffect ++ boundsEffect ++ wind ++ platformsEff ++ [ FetchLatest area.id, FetchTrails area.id, FetchWater area.id ] )


areasLoaded : Model -> List Area -> ( Model, List Effect )
areasLoaded model areas =
    let
        wanted =
            Params.get model.query "area"

        chosen =
            case List.filter (\a -> Just a.id == wanted) areas of
                area :: _ ->
                    Just area

                [] ->
                    List.head areas
    in
    case chosen of
        Nothing ->
            ( { model | areas = areas, status = NoAreas }, [] )

        Just area ->
            selectArea { model | areas = areas } area


areaPicked : Model -> String -> ( Model, List Effect )
areaPicked model id =
    case List.filter (\a -> a.id == id) model.areas of
        [] ->
            ( model, [] )

        area :: _ ->
            let
                -- A new area starts afresh: no beach picked, the map fits its beaches.
                reset =
                    deleteParam
                        (deleteParam
                            (deleteParam
                                (deleteParam { model | fitted = False, selected = Nothing, selectedAlert = Nothing, selectedPlatform = Nothing, board = Nothing, day = Nothing } "beach")
                                "day"
                            )
                            "alert"
                        )
                        "platform"

                ( next, effects ) =
                    selectArea reset area
            in
            ( next, effects ++ Tuple.second (sync next []) )


selectDay : Model -> DayEntry -> ( Model, List Effect )
selectDay model day =
    let
        next =
            setParam { model | day = Just day.date, status = Loading day.date } "day" day.date
    in
    ( next, [ url next, FetchBoard (Maybe.withDefault "" (currentArea model)) day.date day.file ] )


last : List a -> Maybe a
last xs =
    List.head (List.reverse xs)


latestLoaded : Model -> String -> List DayEntry -> ( Model, List Effect )
latestLoaded model area days =
    guardArea model area <|
        \() ->
            let
                wanted =
                    Params.get model.query "day"

                byParam =
                    List.filter (\d -> Just d.date == wanted) days |> List.head
            in
            case
                case byParam of
                    Just d ->
                        Just d

                    Nothing ->
                        last days
            of
                Nothing ->
                    ( { model | days = days, status = Failed (I18n.t model.loc "fail.no_days" [ I18n.arg "area" area ]) False }, [] )

                Just day ->
                    selectDay { model | days = days } day


dayPicked : Model -> String -> ( Model, List Effect )
dayPicked model day =
    case List.filter (\d -> d.date == day) model.days of
        found :: _ ->
            selectDay model found

        [] ->
            ( model, [] )


{-| An area that frames itself (bounded, or pinned to a partner's place) keeps that view: the
beaches' bounds would pull the camera away from it (the Complexo Lagunar frames its lagoons around
Instituto Canto das Águas SC).
-}
pinned : Model -> Bool
pinned model =
    Maybe.map (\area -> area.pin /= Nothing || not (List.isEmpty area.pins) || area.bounds /= Nothing) model.area
        |> Maybe.withDefault False


{-| The first board of an area fits the map to its beaches; a layer that zoomed the map out keeps
its view.
-}
fit : Model -> ( Bool, List Effect )
fit model =
    case model.board of
        Just board ->
            if pinned model || model.layer == Layer.Alerts || model.layer == Layer.Platforms then
                ( model.fitted, [] )

            else if not (model.fitted || model.zoomedOut || not (active model)) then
                case MapView.beachBounds board of
                    Just ( ( w, s ), ( e, n ) ) ->
                        ( True, [ MoveCamera (Fit w s e n 40 13 True) ] )

                    Nothing ->
                        ( False, [] )

            else
                ( model.fitted, [] )

        Nothing ->
            ( model.fitted, [] )


showBoard : Model -> Board -> ( Model, List Effect )
showBoard model board =
    let
        fromUrl =
            case ( Params.get model.query "beach", model.selected ) of
                ( Just name, Nothing ) ->
                    if List.any (\b -> b.name == name) board.beaches then
                        Just name

                    else
                        Nothing

                ( _, selected ) ->
                    selected

        next0 =
            { model | board = Just board, hours = Board.hours board, selection = BestHour, selected = fromUrl, status = Idle }

        ( fitted, fitEffects ) =
            fit next0

        next =
            { next0 | fitted = fitted }
    in
    sync next (fitEffects ++ trailEffects next ++ flowEffects next)


boardLoaded : Model -> String -> String -> Result FetchError Loaded -> ( Model, List Effect )
boardLoaded model area file result =
    case result of
        Err e ->
            fail model e ("data/" ++ area ++ "/" ++ file)

        Ok (Newer schema) ->
            ( { model | status = TooNew schema }, [] )

        Ok (Read board) ->
            showBoard model board


trailsLoaded : Model -> Result FetchError Trails -> ( Model, List Effect )
trailsLoaded model result =
    let
        next =
            case result of
                Ok found ->
                    { model | trailsFile = TrailsLoaded found }

                Err _ ->
                    { model | trailsFile = TrailsMissing }
    in
    ( next, trailEffects next )


{-| The file's points add markers no beach carries, so the map is synced again once it arrives.
-}
waterLoaded : Model -> Result FetchError WaterFile.WaterFile -> ( Model, List Effect )
waterLoaded model result =
    let
        next =
            case result of
                Ok found ->
                    { model | waterFile = Model.WaterFileLoaded found }

                Err _ ->
                    { model | waterFile = Model.WaterFileMissing }
    in
    sync next []


{-| The page draws each river whatever else is on, so every file changes the map once, and one
file failing leaves the others drawn.
-}
waterwaysLoaded : Model -> String -> Result FetchError Waterways.Waterways -> ( Model, List Effect )
waterwaysLoaded model name result =
    let
        found =
            Model.waterways model

        next =
            case result of
                Ok one ->
                    { model | waterways = WaterwaysReady (place name one found) }

                Err _ ->
                    if List.isEmpty found then
                        { model | waterways = WaterwaysMissing }

                    else
                        model
    in
    ( next, waterwayEffects next )



-- The visitor: the slider, the picked beach, the layers, the panels, the language and the map's
-- own events.


hourMoved : Model -> Int -> ( Model, List Effect )
hourMoved model index =
    let
        picked =
            if index >= 0 then
                List.drop index model.hours |> List.head

            else
                Nothing

        next =
            { model
                | selection =
                    case picked of
                        Just h ->
                            At h

                        Nothing ->
                            BestHour
            }
    in
    sync next (flowEffects next)


findBeach : Model -> String -> Maybe Beach
findBeach model name =
    Model.beaches model |> List.filter (\b -> b.name == name) |> List.head


beachPicked : Model -> String -> Bool -> ( Model, List Effect )
beachPicked model name pan =
    let
        next =
            setParam
                (deleteParam (deleteParam { model | selected = Just name, selectedAlert = Nothing, selectedPlatform = Nothing, trailSelected = Nothing } "alert") "platform")
                "beach"
                name

        camera =
            case ( pan, active next, findBeach next name ) of
                ( True, True, Just b ) ->
                    [ MoveCamera (Pan b.lon b.lat) ]

                _ ->
                    []
    in
    sync next (url next :: camera)


{-| The card of a beach or of a trail closes; a click on the empty map does the same.
-}
closeCards : Model -> ( Model, List Effect )
closeCards model =
    if model.selected == Nothing && model.trailSelected == Nothing && model.selectedAlert == Nothing && model.selectedPlatform == Nothing then
        ( model, [] )

    else
        let
            next =
                deleteParam
                    (deleteParam
                        (deleteParam { model | selected = Nothing, selectedAlert = Nothing, selectedPlatform = Nothing, trailSelected = Nothing } "beach")
                        "alert"
                    )
                    "platform"
        in
        sync next [ url next ]


windFetch : Model -> ( Model, List Effect )
windFetch model =
    if model.layer == Layer.Wind && not model.windRequest then
        ( { model | windRequest = True }, [ FetchWind ] )

    else
        ( model, [] )


setWaveState : WaveFeed -> WaveState -> Model -> Model
setWaveState feed state model =
    case feed of
        Global ->
            { model | globalWaves = state }

        Noaa ->
            { model | noaaWaves = state }

        Regional ->
            { model | waves = state }


waveLatestLoaded : WaveFeed -> Model -> Result FetchError WaveField.Latest -> ( Model, List Effect )
waveLatestLoaded feed model result =
    case result of
        Err _ ->
            ( setWaveState feed WavesNoRun model, [] )

        Ok latest ->
            let
                models =
                    case feed of
                        Global ->
                            List.filter (\entry -> entry.model == "ww3-gpu" && entry.arm == "global-1deg") latest.models

                        Noaa ->
                            List.filter (\entry -> entry.model == "gfs-wave" && entry.arm == "gsouth.0p25") latest.models

                        Regional ->
                            latest.models

                state =
                    if feed /= Regional && List.isEmpty models then
                        WavesNoRun

                    else
                        WavesReady
                            { latest = { latest | models = models }
                            , ownIndex = Nothing
                            , ownStep = Nothing
                            , gfsIndex = Nothing
                            , gfsStep = Nothing
                            , lead =
                                if feed == Noaa then
                                    6

                                else
                                    24
                            , scores = Nothing
                            , scoresMissing = False
                            }

                next =
                    setWaveState feed state model
            in
            if feed == Model.waveFeed model.layer then
                ( next, waveFetch next )

            else
                ( next, [] )


withRun : WaveFeed -> Model -> (WaveRun -> WaveRun) -> Model
withRun feed model change =
    case Model.waveStateFor feed model of
        WavesReady run ->
            setWaveState feed (WavesReady (change run)) model

        _ ->
            model


feedOfArm : String -> WaveFeed
feedOfArm arm =
    case arm of
        "global" ->
            Global

        "noaa" ->
            Noaa

        _ ->
            Regional


waveIndexLoaded : Model -> String -> Result FetchError WaveField.Index -> ( Model, List Effect )
waveIndexLoaded model arm result =
    let
        feed =
            feedOfArm arm

        loaded =
            Result.toMaybe result

        next =
            if feed == Global && not (Maybe.withDefault False (Maybe.map (\index -> index.model == "ww3-gpu" && index.arm == "global-1deg" && WaveField.isGlobal index.grid) loaded)) then
                setWaveState Global WavesNoRun model

            else
                withRun feed
                    model
                    (\run ->
                        if feed == Noaa || arm == "gfs" then
                            { run | gfsIndex = loaded }

                        else
                            { run | ownIndex = loaded }
                    )
    in
    if loaded /= Nothing && feed == Model.waveFeed model.layer then
        ( next, waveFetch next )

    else
        ( next, [] )


waveStepLoaded : Model -> String -> Result FetchError WaveField.Step -> ( Model, List Effect )
waveStepLoaded model arm result =
    let
        feed =
            feedOfArm arm

        loaded =
            Result.toMaybe result

        next =
            if feed == Global && not (Maybe.withDefault False (Maybe.map (\step -> WaveField.isGlobal step.grid) loaded)) then
                setWaveState Global WavesNoRun model

            else
                withRun feed
                    model
                    (\run ->
                        if feed == Noaa || arm == "gfs" then
                            if feed == Noaa && Maybe.map .leadH loaded /= Just run.lead then
                                run

                            else
                                { run | gfsStep = loaded }

                        else
                            { run | ownStep = loaded }
                    )
    in
    if loaded /= Nothing && feed == Model.waveFeed model.layer then
        sync next (waveFetch next ++ flowEffects next)

    else
        ( next, [] )


waveScoresLoaded : Model -> Result FetchError WaveScores.Scores -> ( Model, List Effect )
waveScoresLoaded model result =
    case result of
        Ok scores ->
            ( withRun Regional model (\run -> { run | scores = Just scores, scoresMissing = False }), [] )

        Err _ ->
            ( withRun Regional model (\run -> { run | scoresMissing = True }), [] )


waveLeadPicked : Model -> Int -> ( Model, List Effect )
waveLeadPicked model lead =
    let
        next =
            withRun (Model.waveFeed model.layer)
                model
                (\run -> { run | lead = max 0 lead, ownStep = Nothing, gfsStep = Nothing })
    in
    sync next (waveFetch next ++ flowEffects next)


waveScoresClosed : Model -> ( Model, List Effect )
waveScoresClosed model =
    if model.layer == Layer.WavesScores then
        let
            next =
                setParam { model | layer = Layer.Off } "layer" (Layer.key Layer.Off)
        in
        sync next (flowEffects next ++ [ url next ])

    else
        ( model, [] )


alertsLoaded : Model -> Result FetchError Alerts.Alerts -> ( Model, List Effect )
alertsLoaded model result =
    case result of
        Err _ ->
            ( { model | alerts = AlertsFailed }, [] )

        Ok found ->
            let
                wanted =
                    Params.get model.query "alert"

                selected =
                    wanted
                        |> Maybe.andThen (\id -> Alerts.byId id found)
                        |> Maybe.map .id

                next =
                    { model | alerts = AlertsReady found, selectedAlert = selected }
            in
            if model.layer == Layer.Alerts then
                let
                    ( fitted, effects ) =
                        fitAlerts next
                in
                sync fitted effects

            else
                ( next, [] )


{-| A national point, not the area's: the list and the map open its card and keep the area as it is.
-}
alertPicked : Model -> String -> Bool -> ( Model, List Effect )
alertPicked model id pan =
    case model.alerts of
        AlertsReady found ->
            case Alerts.byId id found of
                Nothing ->
                    ( model, [] )

                Just a ->
                    let
                        next =
                            setParam
                                (deleteParam (deleteParam { model | selectedAlert = Just id, selected = Nothing, selectedPlatform = Nothing, trailSelected = Nothing } "beach") "platform")
                                "alert"
                                id

                        camera =
                            if pan && active next then
                                [ MoveCamera (Pan a.lon a.lat) ]

                            else
                                []
                    in
                    sync next (url next :: camera)

        _ ->
            ( model, [] )


{-| The alert points are national, so their fit is the country, not the area's beaches.
-}
fitAlerts : Model -> ( Model, List Effect )
fitAlerts model =
    if model.alertsFitted then
        ( model, [] )

    else
        case model.alerts of
            AlertsReady found ->
                case Alerts.bounds found of
                    Just ( ( w, s ), ( e, n ) ) ->
                        ( { model | alertsFitted = True }, [ MoveCamera (Fit w s e n 40 5 model.reducedMotion) ] )

                    Nothing ->
                        ( model, [] )

            _ ->
                ( model, [] )


platformsFetch : Model -> ( Model, List Effect )
platformsFetch model =
    let
        ready =
            case model.platforms of
                PlatformsReady _ ->
                    True

                _ ->
                    False
    in
    if model.layer == Layer.Platforms && not ready && not model.platformsRequest then
        ( { model | platformsRequest = True }, [ FetchPlatforms ] )

    else
        ( model, [] )


platformsLoaded : Model -> Result FetchError Platforms.Platforms -> ( Model, List Effect )
platformsLoaded model result =
    case result of
        Err _ ->
            ( { model | platforms = PlatformsFailed, platformsRequest = False }, [] )

        Ok found ->
            let
                wanted =
                    Params.get model.query "platform"

                selected =
                    wanted
                        |> Maybe.andThen (\id -> Platforms.byId id found)
                        |> Maybe.map .id

                next =
                    { model | platforms = PlatformsReady found, platformsRequest = False, selectedPlatform = selected }
            in
            if model.layer == Layer.Platforms then
                let
                    ( fitted, effects ) =
                        fitPlatforms next
                in
                sync fitted effects

            else
                ( next, [] )


platformPicked : Model -> String -> Bool -> ( Model, List Effect )
platformPicked model id pan =
    case model.platforms of
        PlatformsReady found ->
            case Platforms.byId id found of
                Nothing ->
                    ( model, [] )

                Just p ->
                    let
                        next =
                            setParam
                                (deleteParam (deleteParam { model | selectedPlatform = Just id, selected = Nothing, selectedAlert = Nothing, trailSelected = Nothing } "beach") "alert")
                                "platform"
                                id

                        camera =
                            if pan && active next then
                                [ MoveCamera (Pan p.lon p.lat) ]

                            else
                                []
                    in
                    sync next (url next :: camera)

        _ ->
            ( model, [] )


{-| The offshore platforms span Brazil's Atlantic basins, so their fit frames the registry.
-}
fitPlatforms : Model -> ( Model, List Effect )
fitPlatforms model =
    if model.platformsFitted then
        ( model, [] )

    else
        case model.platforms of
            PlatformsReady found ->
                case Platforms.bounds found of
                    Just ( ( w, s ), ( e, n ) ) ->
                        ( { model | platformsFitted = True }, [ MoveCamera (Fit w s e n 40 6 model.reducedMotion) ] )

                    Nothing ->
                        ( model, [] )

            _ ->
                ( model, [] )


{-| El Niño and Marola Wave use wider views below the area's minimum zoom. Alerts and platforms
frame the country. Returning from a wider layer hands the view back to the beaches.
-}
zoomForLayer : Model -> ( Model, List Effect )
zoomForLayer model =
    let
        nino =
            model.layer == Layer.Elnino

        global =
            model.layer == Layer.WavesOwn

        wide =
            nino || global

        leavingAlerts =
            model.alertsFitted && model.layer /= Layer.Alerts

        leavingPlatforms =
            model.platformsFitted && model.layer /= Layer.Platforms

        base =
            { model
                | zoomedOut = wide
                , alertsFitted = model.alertsFitted && not leavingAlerts
                , platformsFitted = model.platformsFitted && not leavingPlatforms
            }

        minZoom =
            if global || (not wide && not model.zoomedOut) then
                []

            else
                [ MoveCamera
                    (MinZoom
                        (if nino then
                            0

                         else
                            Config.areaMinZoom
                        )
                    )
                ]

        ninoView =
            if global then
                [ MoveCamera (FitWorld base.reducedMotion) ]

            else if nino then
                [ MoveCamera (Pacific base.reducedMotion) ]

            else
                []

        ( afterAlerts, alertEffects ) =
            if model.layer == Layer.Alerts then
                fitAlerts base

            else if model.layer == Layer.Platforms then
                fitPlatforms base

            else
                ( base, [] )

        beachView =
            if not wide && (leavingAlerts || leavingPlatforms || model.zoomedOut) then
                case Maybe.andThen MapView.beachBounds afterAlerts.board of
                    Just ( ( w, s ), ( e, n ) ) ->
                        [ MoveCamera (Fit w s e n 40 13 afterAlerts.reducedMotion) ]

                    Nothing ->
                        []

            else
                []
    in
    ( afterAlerts, minZoom ++ ninoView ++ alertEffects ++ beachView )


layerPressed : Model -> Layer -> ( Model, List Effect )
layerPressed model layer =
    if not (Layer.enabled layer) then
        ( model, [] )

    else
        let
            -- A pressed layer button turns its layer off again.
            picked =
                if layer == model.layer then
                    Layer.Off

                else
                    layer

            alertsReady =
                case model.alerts of
                    AlertsReady _ ->
                        True

                    _ ->
                        False

            fetch =
                if picked == Layer.Alerts && not alertsReady then
                    [ FetchAlerts ]

                else
                    []

            base0 =
                if picked == Layer.Alerts then
                    { model | alertsFitted = False }

                else if picked == Layer.Platforms then
                    { model | platformsFitted = False }

                else
                    model

            base =
                if picked /= Layer.Platforms && base0.selectedPlatform /= Nothing then
                    deleteParam { base0 | selectedPlatform = Nothing } "platform"

                else
                    base0

            ( withLayer, camera ) =
                zoomForLayer (setParam { base | layer = picked } "layer" (Layer.key picked))

            ( withWind, wind ) =
                windFetch withLayer

            ( next, platformsEff ) =
                platformsFetch withWind
        in
        sync next (fetch ++ wind ++ platformsEff ++ waveFetch next ++ camera ++ flowEffects next ++ [ url next ])


toggled : Model -> String -> Bool -> ( Model, List Effect )
toggled model key on =
    let
        flag =
            if on then
                "1"

            else
                "0"

        next0 =
            case key of
                "beaches" ->
                    { model | showBeaches = on }

                "trails" ->
                    { model | showTrails = on }

                _ ->
                    { model | scuba = on }

        next =
            setParam next0 key flag
    in
    sync next [ url next ]


panelToggled : Model -> Panel -> ( Model, List Effect )
panelToggled model panel =
    ( { model
        | panel =
            if model.panel == panel then
                Closed

            else
                panel
      }
    , []
    )


routeBounds : Route -> Maybe ( ( Float, Float ), ( Float, Float ) )
routeBounds route =
    case List.concat (Trails.drawableLines route) of
        [] ->
            Nothing

        first :: rest ->
            rest
                |> List.foldl (\p ( ( w, s ), ( e, n ) ) -> ( ( min w p.lon, min s p.lat ), ( max e p.lon, max n p.lat ) ))
                    ( ( first.lon, first.lat ), ( first.lon, first.lat ) )
                |> Just


trailChosen : Model -> Int -> Bool -> ( Model, List Effect )
trailChosen model id fitIt =
    case Model.trails model |> Maybe.andThen (\t -> Trails.routeAt t id) of
        Just route ->
            let
                next =
                    deleteParam
                        (deleteParam
                            (deleteParam { model | trailSelected = Just id, selected = Nothing, selectedAlert = Nothing, selectedPlatform = Nothing } "beach")
                            "alert"
                        )
                        "platform"

                camera =
                    case ( fitIt, active next, routeBounds route ) of
                        ( True, True, Just ( ( w, s ), ( e, n ) ) ) ->
                            [ MoveCamera (Fit w s e n 60 15 next.reducedMotion) ]

                        _ ->
                            []
            in
            sync next (url next :: camera)

        Nothing ->
            ( model, [] )


nearPressed : Model -> ( Model, List Effect )
nearPressed model =
    case model.here of
        Just _ ->
            sync { model | here = Nothing } []

        Nothing ->
            ( model, [ Locate ] )


foldToggled : Model -> Fold -> Model
foldToggled model fold =
    case fold of
        LoreFold ->
            { model | loreOpen = not model.loreOpen }

        BlurbFold ->
            { model | blurbOpen = not model.blurbOpen }


sosClosed : Model -> ( Model, List Effect )
sosClosed model =
    if model.sosOpen then
        ( { model | sosOpen = False }, [ Focus "sos" ] )

    else
        ( model, [] )


languagePicked : Model -> Language -> ( Model, List Effect )
languagePicked model language =
    if language == model.loc.language then
        ( model, [] )

    else
        let
            loc =
                model.loc

            ( next, effects ) =
                let
                    m =
                        setParam { model | loc = { loc | language = language } } "lang" (Language.tag language)
                in
                sync m (trailEffects m ++ waterwayEffects m)
        in
        ( next
        , [ StoreLanguage language, url next, SetDocument (Language.tag language) (I18n.t next.loc "title.map" []) ]
            ++ effects
        )


mapEvent : Model -> String -> String -> ( Model, List Effect )
mapEvent model kind arg =
    case kind of
        "ready" ->
            let
                ready =
                    { model | map = MapReady }

                ( next, effects ) =
                    if model.layer == Layer.Alerts || model.layer == Layer.Platforms || model.layer == Layer.WavesOwn then
                        zoomForLayer ready

                    else
                        ( ready, [] )
            in
            ( next, waterwayEffects next ++ flowEffects next ++ effects )

        "error" ->
            -- An error before the map loads is the style or its sprites: the list carries the
            -- page, and says why there is no map.
            if model.map == MapLoading then
                ( { model | map = MapFailed "map.failed", panel = BeachList }, [] )

            else
                ( model, [] )

        "click" ->
            closeCards model

        "beach" ->
            beachPicked model arg False

        "alert" ->
            alertPicked model arg False

        "platform" ->
            platformPicked model arg False

        "trail" ->
            case Parse.tryInt arg of
                Just id ->
                    trailChosen model id False

                Nothing ->
                    ( model, [] )

        _ ->
            ( model, [] )



-- The entry points.


init : Env -> ( Model, List Effect )
init env =
    let
        language =
            Language.resolve (Params.get env.query "lang") env.storedLanguage env.languages Language.all

        base =
            Model.initial { catalog = Dict.empty, language = language } env.path env.query env.reducedMotion

        layer =
            Params.get env.query "layer"
                |> Maybe.andThen Layer.ofKey
                |> Maybe.andThen
                    (\l ->
                        if Layer.enabled l then
                            Just l

                        else
                            Nothing
                    )
                |> Maybe.withDefault Layer.Off

        ( withWind, wind ) =
            windFetch { base | layer = layer }

        ( withLayer, platformsEff ) =
            platformsFetch withWind
    in
    ( { withLayer
        | showBeaches = Params.get env.query "beaches" /= Just "0"
        , showTrails = Params.get env.query "trails" /= Just "0"
        , scuba = Params.get env.query "scuba" == Just "1"
        , embed = Params.get env.query "embed" == Just "1"
        , zoomedOut = layer == Layer.Elnino
      }
    , List.map FetchCatalog Language.all
        ++ (FetchAlerts :: FetchWaveLatest :: List.map FetchWaterways waterwayFiles)
        ++ (case Model.waveFeed layer of
                Global ->
                    [ FetchWaveFile "global/latest.json" ]

                Noaa ->
                    [ FetchWaveFile "noaa/latest.json" ]

                Regional ->
                    []
           )
        ++ wind
        ++ platformsEff
    )


{-| The national rivers the page always draws, one file each (ADR 0009, ADR 0010).
-}
waterwayFiles : List String
waterwayFiles =
    [ "sao-francisco", "amazonas" ]


{-| A file's slot in `waterwayFiles`, so the layer's order never follows the network.
-}
place : String -> Waterways.Waterways -> List Waterways.Waterways -> List Waterways.Waterways
place name one found =
    let
        slot =
            waterwayFiles
                |> List.indexedMap Tuple.pair
                |> List.filter (\( _, file ) -> file == name)
                |> List.map Tuple.first
                |> List.head
                |> Maybe.withDefault (List.length waterwayFiles)
    in
    List.take slot found ++ [ one ] ++ List.drop slot found


update : Msg -> Model -> ( Model, List Effect )
update message model =
    case message of
        CatalogLoaded language result ->
            catalogLoaded model language result

        AreasLoaded (Ok areas) ->
            areasLoaded model areas

        AreasLoaded (Err e) ->
            fail model e "data/areas.json"

        LatestLoaded area (Ok days) ->
            latestLoaded model area days

        LatestLoaded area (Err e) ->
            guardArea model area (\() -> fail model e ("data/" ++ area ++ "/latest.json"))

        BoardLoaded area day file result ->
            guardDay model area day (\() -> boardLoaded model area file result)

        TrailsFileLoaded area result ->
            guardArea model area (\() -> trailsLoaded model result)

        WaterFileLoaded area result ->
            guardArea model area (\() -> waterLoaded model result)

        WaterwaysLoaded name result ->
            waterwaysLoaded model name result

        AlertsLoaded result ->
            alertsLoaded model result

        PlatformsLoaded result ->
            platformsLoaded model result

        WindLoaded result ->
            let
                next =
                    { model
                        | windRequest = False
                        , wind =
                            case result of
                                Ok forecast ->
                                    let
                                        preferred =
                                            case model.wind of
                                                WindReady old lead ->
                                                    if old.runInit == forecast.runInit then
                                                        List.filter (\step -> step.leadH == lead) forecast.steps

                                                    else
                                                        []

                                                _ ->
                                                    []
                                    in
                                    List.head (preferred ++ forecast.steps)
                                        |> Maybe.map (\step -> WindReady forecast step.leadH)
                                        |> Maybe.withDefault WindMissing

                                Err _ ->
                                    WindMissing
                    }
            in
            if model.layer == Layer.Wind then
                ( next, flowEffects next )

            else
                ( next, [] )

        WindLeadPicked lead ->
            case model.wind of
                WindReady forecast current ->
                    if lead /= current && List.any (\step -> step.leadH == lead) forecast.steps then
                        let
                            next =
                                { model | wind = WindReady forecast lead }
                        in
                        ( next, flowEffects next )

                    else
                        ( model, [] )

                _ ->
                    ( model, [] )

        WaveLatestLoaded result ->
            waveLatestLoaded Regional model result

        WaveGlobalLatestLoaded result ->
            waveLatestLoaded Global model result

        WaveNoaaLatestLoaded result ->
            waveLatestLoaded Noaa model result

        WaveIndexLoaded arm result ->
            waveIndexLoaded model arm result

        WaveStepLoaded arm result ->
            waveStepLoaded model arm result

        WaveScoresLoaded result ->
            waveScoresLoaded model result

        WaveLeadPicked lead ->
            waveLeadPicked model lead

        WaveScoresClosed ->
            waveScoresClosed model

        AreaPicked id ->
            areaPicked model id

        DayPicked day ->
            dayPicked model day

        HourMoved index ->
            hourMoved model index

        BeachPicked name pan ->
            beachPicked model name pan

        AlertPicked id pan ->
            alertPicked model id pan

        PlatformPicked id pan ->
            platformPicked model id pan

        CardClosed ->
            closeCards model

        LayerPressed layer ->
            layerPressed model layer

        BeachesToggled ->
            toggled model "beaches" (not model.showBeaches)

        TrailsToggled ->
            toggled model "trails" (not model.showTrails)

        ScubaToggled ->
            toggled model "scuba" (not model.scuba)

        ListToggled ->
            panelToggled model BeachList

        TrailPanelToggled ->
            panelToggled model TrailList

        TrailChosen id fitIt ->
            trailChosen model id fitIt

        NearPressed ->
            nearPressed model

        Located (Ok point) ->
            sync { model | here = Just point, panel = BeachList } []

        Located (Err _) ->
            ( model, [ Alert (I18n.t model.loc "near.denied" []) ] )

        FoldToggled fold ->
            ( foldToggled model fold, [] )

        SosToggled ->
            ( { model | sosOpen = not model.sosOpen }, [] )

        SosClosed ->
            sosClosed model

        LanguagePicked language ->
            languagePicked model language

        PlaylistPressed ->
            ( { model | playlistOpen = not model.playlistOpen, playerOffset = ( 0, 0 ) }, [] )

        PlayerDragStarted x y ->
            ( { model | playerDrag = Just { x = x, y = y } }, [] )

        PlayerDragged x y ->
            case model.playerDrag of
                Just at ->
                    let
                        ( dx, dy ) =
                            model.playerOffset

                        offset =
                            ( dx + (x - at.x), dy + (y - at.y) )
                    in
                    ( { model | playerDrag = Just { x = x, y = y }, playerOffset = offset }
                    , [ MovePlayer (Tuple.first offset) (Tuple.second offset) ]
                    )

                Nothing ->
                    ( model, [] )

        PlayerDragEnded ->
            ( { model | playerDrag = Nothing }, [] )

        MapEvent kind arg ->
            mapEvent model kind arg

        Ignored ->
            ( model, [] )
