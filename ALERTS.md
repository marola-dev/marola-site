# ALERTS

The sources an alerts section could stand on: what each one publishes, how fresh it is, what a page
could take from it, and what this repo may not do with it. Every claim below comes from a fetch of
the live page on 2026-11-30. The one thing not read is named at the end.

There is an alerts layer now: the map's `alertas` rail button reads `site/alerts/latest.json`, the
CEMADEN daily bulletin as one point per IBGE intermediate region, and `marola-tools alerts`
refreshes that snapshot from the source below. The rest of this note is the source list the layer
stands on, and its licence constraints.

## The rule the section would carry

marola is a companion, never the alert. The umbrella's
[FUTURE-WORK §9.2](https://docs.marola.dev/4-Research-and-plans/FUTURE-WORK/) puts a hazard agent
"alongside those official channels, not instead of them", and a news post already says it in one
line: "o marola não é salva-vidas, não é previsão oficial e não é serviço de alerta". An alerts page
therefore links out to CEMADEN and to the Civil Defense, names the date it was read, and never
restates an official warning as marola's own.

CEMADEN (MCTI) is Brazil's federal centre for this work: Centro Nacional de Monitoramento e Alertas
de Desastres Naturais. It has three public faces, the ones below.

## 1. Boletim diário de Previsão de Riscos Geo-Hidrológicos

`https://www.gov.br/cemaden/pt-br/assuntos/riscos-geo-hidrologicos/<DD-MM-YYYY>-previsao-de-riscos-geo-hidrologicos-1`

One page a day, published in the early morning; the 2026-11-30 page says 03h26 and is tagged
"atualização madrugada". It splits into Risco Hidrológico and Risco Geológico, and each half lists
the regions where an event is possible and grades them ALTA or MODERADA, with the reason: a flood
wave travelling down a basin, previous rainfall plus rapid showers, orographic rain on the coast, a
river already observed above its level. Each half has one PNG map.

It speaks in Regiões Geográficas Intermediárias (IBGE), such as Juiz de Fora (MG), Petrópolis and
Volta Redonda-Barra Mansa (RJ), São José dos Campos and Campinas (SP).

An alerts page could take the headline ("ALTA: Juiz de Fora, hydrological and geological"), the date
and the link. That sentence is what a visitor actually wants.

The limit is the shape: a new URL every day, no feed, no JSON, no API, and the trailing `-1` in the
slug looks like a republication counter, so the address is not a stable pattern (not verified
across days). Any automation is a scraper over a government CMS. The footer puts all content under
CC BY-ND 3.0: link and quote it, do not republish or redraw the maps, since no-derivatives covers a
recoloured copy too. The page also invites readers to report occurrences; that form is CEMADEN's,
not marola's.

## 2. GeoRisk, the landslide risk index

`https://georisk.cemaden.gov.br/`

A landslide-risk index on a map, per day, from the rain gauges. The header shows the age and the
provenance of the data ("Dados PCD, 30/11/26 (UTC), grade intermediária, 6 rodadas, última
atualização 11:00"), and the days run from today to three days ahead. The layers are the results
themselves, the effective accumulated rain (from CEMADEN's own pluviometers, marked "recomendado",
or from MERGE/CPTEC), the forecast rain, and the landslides already reported. A visitor can also
load a GeoJSON of their own over the risk layer. The base map is a choice among Esri World Imagery,
OpenStreetMap, two Jawg styles and cartoDB Voyager.

An alerts page could link out per area ("see the landslide risk index for this coast") with the date
of the run under the link.

There is no documented API behind it: it is a Next.js app, and its user and technical manuals are
PDFs on the same site. An index of risk is not an alert, and the page must not present it as one.

## 3. Mapa Interativo da Rede Observacional

`https://mapainterativo.cemaden.gov.br/`

The station network and the radars on a map: state limits and monitored municipalities, the radar
products by site (Natal, Petrolina, Jaraguari, Maceió, São Francisco, Salvador, Três Marias, Santa
Teresa, Almenara), the stations (automatic rain gauges, hydrological, Acqua, geotechnical) and the
legend.

Its downloads are monthly files per state, optionally one municipality, by station type. The rain
data downloads straight from the page after a security check; the other three ask for a name and an
e-mail and then send a link.

Everything is logged in UTC, and the page says so twice: rain at 12:00 local is 15:00 in the file,
because local is UTC-3 with no daylight saving. Any join with marola's own timestamps has to shift
first.

An alerts page could take "how much rain fell near this beach in the last hours" from the stations
around it, the one CEMADEN number marola could put in its own layout.

The limit is that this is a monitoring viewer and not a warning service, and the only bulk route is
a monthly file per state or municipality, downloaded by hand.

## What the repo would need before a page exists

1. A mapping from an area to an intermediate region. CEMADEN speaks IBGE intermediate regions;
   [`site/areas.json`](site/areas.json) speaks cities and coasts. Without that table the bulletin
   cannot be shown next to a beach.
2. A decision on automation. The cheapest and most honest option is a curated block of links and a
   date a person updates, because neither the bulletin nor GeoRisk offers a feed. Scraping a gov.br
   CMS or a Next.js app is maintenance debt that needs its own issue.
3. The attribution and the no-derivatives term above. The GeoRisk and Mapa Interativo data are
   CEMADEN's, and their own terms of use were not read for this note; read them before copying a
   number into a board.

## Named but not checked

These are the obvious next sources, and none of them was opened for this note: INMET's weather
warnings, the Marinha do Brasil's "avisos de mau tempo" (the one that matters most to a page about
the sea), CENAD and the national Civil Defense, and the state civil defences of the areas the site
covers (SC, RJ, SP, BA, MG). Each gets the same treatment, what it publishes plus its date and its
licence, before it is quoted anywhere.
