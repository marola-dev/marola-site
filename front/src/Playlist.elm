module Playlist exposing (first, tracks, url)

{-| GREAT RESET as saved in piabrota/room on 10 November 2026.
Spotify can return a missing page for the playlist while its tracks still work.
-}


url : String
url =
    "https://open.spotify.com/playlist/2hsuqvhCouatM8DtmKKl7U"


first : ( String, String )
first =
    ( "3wZXoE4fHQ2jwK6rScF9gM", "Brasileiro — Puro Suco, BEATDOMK" )


tracks : List ( String, String )
tracks =
    [ first
    , ( "39glDGcpBhLVMSsQhvtqHR", "I Only Smoke When I Drink — nimino" )
    , ( "1aCr3cnbGeJgOtOqS1ahKG", "NASCI PELADO, TÔ VESTIDO — Brone, Jamé" )
    , ( "750rGcrtBGUlPWh16o0r9D", "Deus Do Furdunço — Leo Gandelman, Machine Series, BK" )
    , ( "3BYG6GNJypc1bIOxSkorDh", "Julius — BK, El Lif Beatz" )
    , ( "2HkiLuom1eTh8ZEaGqQjLY", "O Jeito — Flora Matos" )
    , ( "00XfUDUYQJ2hgG0vKpdwa6", "Bora Dançar — Flora Matos" )
    , ( "7cP99Dd9VNjDpr4yYIRGK9", "Sonhos Gangsta — Flora Matos" )
    , ( "7bWZVRVczxNi7MMzFLvJkw", "Reunião — Sain, Luccas Carlos, Akira Presidente, Bril, CHS, JXNV$, BK, Pirâmide Perdida" )
    , ( "6uFYfyehWLRozy4VeOIjYX", "Avanço — Nectar Gang" )
    , ( "4f8Mh5wuWHOsfXtzjrJB3t", "I THINK — Tyler, The Creator" )
    , ( "0fv2KH6hac06J86hBUTcSf", "NEW MAGIC WAND — Tyler, The Creator" )
    , ( "5hVghJ4KaYES3BFUATCYn0", "EARFQUAKE — Tyler, The Creator" )
    , ( "0j2T0R9dR9qdJYsB7ciXhf", "Stronger — Kanye West" )
    , ( "1y5redkkyifDxFKju5VcBD", "California Uber Alles — Dead Kennedys" )
    , ( "73CgP34HUZQMvZf6TWkXQF", "Me Toca — Marina Sena" )
    , ( "0eLBf8kyaS182M4gyTfoH1", "Pelejei — Marina Sena" )
    , ( "00AAP0UYSQsvVboXEJ3n6h", "Voltei Pra Mim — Marina Sena" )
    , ( "1Bl7yB00tqTkXE7fAXQ83r", "Amiúde — Marina Sena" )
    , ( "70iK9fZYPTpxbpQ4ox8usx", "Seu Olhar — Marina Sena" )
    , ( "0MAc9pefRKSDEjq8Q85Mky", "Coisas Naturais — Marina Sena" )
    , ( "6C8H63gGFeDqAYJ75uLPA6", "Sem Lei — Marina Sena" )
    , ( "64uJ4QVY4bsS9uSquePNGV", "SENSEI — Marina Sena" )
    , ( "3CaW1cyS7f9PC8Bf0XCpZ6", "CARNAVAL — Marina Sena" )
    , ( "7D9BJEcWwRqvQVqPbj1dbF", "Sinais de fogo — Preta Gil" )
    , ( "4PCyzOTAB7zfJaxaS1uLSY", "O Vento — Los Hermanos" )
    , ( "6aboy6b50nYKU7gW7RPXU1", "ROMPEU O COURO. — Marcelo D2, Juçara Marçal, BK, Baco Exu do Blues, Anelis Assumpção" )
    , ( "2OKo7g3KfmCt3kyLvUAL0g", "The Search — NF" )
    , ( "5C90YMJ6OMaPHD7MpRGubZ", "Desenho — Filipe Ret, Mãolee" )
    , ( "6Stz1dIY7OD61gU7SdVR22", "SPINE — WesGhost" )
    , ( "3excIMe9HKY56gkXWNkQDj", "Ta Faltando Um — Wealstarcks" )
    , ( "1VkG1IcHVZfMS9CjuF3Iaq", "LOVE IN RIO — Wealstarcks" )
    , ( "55niXiXepPmABGxm28vYmA", "Copacabana 89 — Wealstarcks" )
    , ( "0eAN72pD742qdEQxGQ7bYq", "Quente ! — Akira Presidente, BK, Paulo DK, Abud" )
    , ( "7EP8iM3OAfom5hLiVvKmJM", "Asa — Djavan" )
    , ( "1mGOpXrIsTJFTeG5ITgjBF", "Melhoria Gang — Akira Presidente, El Lif Beatz" )
    , ( "096gZM7wp5GKHBwtWY3d0z", "a última dança — Link do Zap, pluglip" )
    , ( "2oSpQ7QtIKTNFfA08Cy0ku", "It's The End Of The World As We Know It (And I Feel Fine) — R.E.M." )
    , ( "04zVcQYcV9iPQVsQVVDkKD", "Human — Apashe, Wasiu" )
    , ( "23zqFHNiDYWoayPU5k0IIR", "Libertários Não Morrem — Filipe Ret, IbraBeats, Funkero" )
    , ( "7dcogxYnGecgTSnXOKgibA", "Música — Alternativo Ponto de Vista, Luiz Barata, Hariel Malay" )
    , ( "3yfqSUWxFvZELEM4PmlwIR", "The Real Slim Shady — Eminem" )
    , ( "0VyCznZeMBOKcYAbg5tBn0", "Asas — Luedji Luna" )
    , ( "5uSnNITp4UvRePHXo9vGV7", "Um Corpo no Mundo — Luedji Luna" )
    , ( "5TTWOyGAjATPEuDiTIRd62", "Acalanto — Luedji Luna" )
    , ( "1RJJN0Q4lAwh13t2keNEFK", "Banho de Folhas — Luedji Luna" )
    , ( "4TaY35s44Bf6OQnRK4R8Y5", "West Coast — The Neighbourhood" )
    , ( "4I5mAYL7q5kqCTUtcvGlTm", "TOKYO HEAT — C.H.A.Y." )
    , ( "3x4378ztiLvFmm2nuzEI0C", "The Cruel Angel's Thesis (Director's Edit Version) — 高橋 洋子" )
    , ( "6tr15ncrJk0TSHQ7V8wzSC", "O Samba Morreu — Link do Zap" )
    , ( "1YK3f7UWuW7uVTBJlsNrPC", "Pseudosocial — Froid" )
    , ( "4kDzgYkIVT1JHFpKZOPxGW", "Babylon By Gus — Black Alien" )
    , ( "6SNGzhVrisdq63Ndz58ovT", "Luv (sic) — Nujabes" )
    , ( "1mXmnRFhiJNX50L1KhIRnw", "Rio — Ugovhb, EF" )
    , ( "3GTIrQEHUadwd6RZgvBnaE", "Mar — pumapjl, Babidi" )
    , ( "6bo8PYoNd8EHwv03a5z87D", "Gypsy Woman — Levi.Sct" )
    , ( "1gWnuGAiTk3Q4yrIbwymUK", "Zoom Zoom — Polo & Pan" )
    , ( "16iyre1V8HTENspdKCaG3u", "São Paulo Sunset — Saib" )
    , ( "1qpP75RkuITWHlDo6RmMMs", "FESTA DE ADEUS — Julio Secchin" )
    , ( "5AKrqJ7RiOCfCaaCuxxGk0", "Preciso Me Encontrar — Cartola" )
    ]
