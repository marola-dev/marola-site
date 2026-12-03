module WaveTicks exposing (bearing, segments)

{-| The crest ticks of a wave field: one short segment per sampled cell, centred on the cell and
perpendicular to the wave's travel, so a visitor reads the direction the height colour cannot show
(MIP-0093 §5.3).

A tick's bearing is `dir + 90°` because `dir` is where the waves come **from**; the segment is
`0.35` of the cell diagonal long and drawn every `every` cells.

-}

import Mercator
import WaveField exposing (Grid(..), Step)


{-| The degrees of a crest line from north, clockwise.
-}
bearing : Float -> Float
bearing dir =
    let
        turned =
            dir + 90
    in
    if turned >= 360 then
        turned - 360

    else
        turned


segmentLength : Grid -> Float
segmentLength grid =
    case grid of
        Structured g ->
            0.35 * sqrt ((Mercator.x (g.lon0 + g.dx) - Mercator.x g.lon0) ^ 2 + (Mercator.y (g.lat0 + g.dy) - Mercator.y g.lat0) ^ 2)

        Unstructured _ ->
            0.35 * sqrt 2 * 0.02


{-| The segment as `[lon0, lat0, lon1, lat1]`, which is what MapLibre's line layer reads.
-}
segments : { every : Int, minHsCm : Float } -> Step -> List (List Float)
segments options step =
    let
        n =
            WaveField.pointCount step.grid

        length =
            segmentLength step.grid

        half =
            length / 2

        every =
            max 1 options.every

        one index =
            case ( WaveField.pointAt step.grid index, WaveField.reading step index ) of
                ( Just ( lon, lat ), Just reading ) ->
                    if reading.hsCm < options.minHsCm then
                        []

                    else
                        let
                            theta =
                                bearing reading.dirDeg * pi / 180

                            x =
                                Mercator.x lon

                            y =
                                Mercator.y lat

                            dx =
                                sin theta * half

                            dy =
                                negate (cos theta * half)
                        in
                        [ [ Mercator.lonOf (x - dx), Mercator.latOf (y - dy), Mercator.lonOf (x + dx), Mercator.latOf (y + dy) ] ]

                _ ->
                    []

        indexes =
            List.range 0 (n - 1) |> List.filter (\i -> modBy every i == 0)
    in
    List.concatMap one indexes
