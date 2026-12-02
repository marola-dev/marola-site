module WaveColour exposing (colour)

{-| A ramp stop for one value, for the unstructured arm's dots: the WebGL layer interpolates its
texture itself, but a MapLibre circle needs a colour string.
-}


component : Char -> Int
component c =
    let
        code =
            Char.toCode (Char.toLower c)
    in
    if code >= 48 && code <= 57 then
        code - 48

    else if code >= 97 && code <= 102 then
        code - 87

    else
        0


rgb : String -> ( Int, Int, Int )
rgb text =
    let
        clean =
            if String.startsWith "#" text then
                String.dropLeft 1 text

            else
                text

        chars =
            String.toList clean
    in
    case chars of
        [ r1, r2, g1, g2, b1, b2 ] ->
            ( component r1 * 16 + component r2
            , component g1 * 16 + component g2
            , component b1 * 16 + component b2
            )

        _ ->
            ( 140, 140, 140 )


pair : Int -> String
pair n =
    let
        hex =
            "0123456789abcdef"
    in
    String.slice (n // 16) (n // 16 + 1) hex ++ String.slice (modBy 16 n) (modBy 16 n + 1) hex


interpolate : ( Int, Int, Int ) -> ( Int, Int, Int ) -> Float -> String
interpolate ( r1, g1, b1 ) ( r2, g2, b2 ) t =
    let
        mix a b =
            round (toFloat a + (toFloat b - toFloat a) * clamp 0 1 t)
    in
    "#" ++ pair (mix r1 r2) ++ pair (mix g1 g2) ++ pair (mix b1 b2)


{-| `t` is 0 at the first stop and 1 at the last.
-}
colour : List String -> Float -> String
colour stops t =
    let
        list =
            case stops of
                [] ->
                    [ "#8c8c8c" ]

                [ one ] ->
                    [ one, one ]

                several ->
                    several

        last =
            List.length list - 1

        scaled =
            clamp 0 0.999999 (clamp 0 1 t) * toFloat last

        index =
            floor scaled

        fraction =
            scaled - toFloat index

        at i =
            rgb (Maybe.withDefault "#8c8c8c" (List.head (List.drop i list)))
    in
    interpolate (at index) (at (min last (index + 1))) fraction
