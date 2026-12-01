# ADR-0009: The São Francisco drawn whole, in every view

| | |
|---|---|
| **Status** | Proposed (accepted when the owner merges it) |
| **Date** | 2026-12-01 |
| **Amends** | the decisions of [#244](https://github.com/marola-dev/marola-site/issues/244) on waterways: one file per area, clipped to the area's radius, behind a `rios` toggle |
| **Relates to** | [#258](https://github.com/marola-dev/marola-site/issues/258) (the waterways decoder and line layer) and [#261](https://github.com/marola-dev/marola-site/issues/261) (the upper São Francisco) |

## Context

MG's subject is water that is not a beach: the Rio Grande, the Furnas arms, the upper São Francisco,
the Rio do Carmo. #244 planned those as per-area data files, clipped to each area's `radius_km`, and
a `rios` toggle beside praias and trilhas so a visitor can hide them.

The owner asked, on 1 December 2026, that the Rio São Francisco be marked **end to end** and
**in any view**: the whole river, from the Serra da Canastra to the sea between Sergipe and Alagoas,
always on the map, not only inside one area's circle and not behind a toggle.

That is a different subject from "the rivers of an area". The river crosses four states and runs
outside every camera the map ships today: the areas are Florianópolis, Rio de Janeiro, Salvador, the
Complexo Lagunar, Paraná and one statewide Minas Gerais. A per-area file cannot hold it, and a
toggle cannot promise "any view".

## Decision

1. **One national file, drawn always.** `front/public/data/waterways/sao-francisco.json` holds the
   river and its side channels, and the page fetches it once at start-up, not per area. Its line
   layer has no toggle, no `syncMap` field and no `?waterways=0`: the satellite, the water layer,
   the flow field and the trails never hide it. It draws above the base water and below the trails.
2. **The whole river, sourced, with the gaps named.** The geometry is the OpenStreetMap relation
   [`2737852`](https://www.openstreetmap.org/relation/2737852) (`waterway=river`, `name=Rio São
   Francisco`, `wikidata=Q142148`): its 227 `main_stream` members joined into one 2,817 km line,
   simplified to about 100 m, plus its 15 `side_stream` members as `channel` lines. Three stretches
   where the relation has no centreline (a reservoir and the delta, 9.7 km in total) are crossed by a
   straight segment, and the file's `note` says so. Nothing else is invented: no way id is dropped
   and no coordinate is moved by hand. Provenance and the query are in
   [the reference](../4-reference.md#waterway-files).
3. **The names live in the catalog, the geometry in the file.** The tooltip names the water and its
   kind (`waterway.river`, `waterway.channel`, `waterway.other`), so it follows the page language
   like every other label.
4. **The `rios` toggle of #244 stays unbuilt.** A later, per-area river layer (the Rio Grande, the
   Furnas arms, the Rio do Carmo) can still arrive with its toggle and its own issues; this ADR only
   decides that the São Francisco is not one of them.

## Consequences

- The page carries one more file: 56 KB, 2,258 points, fetched once and cached like the catalogs. It
  is the largest single data file the new page reads, and it is the same on every visit.
- The river shows in areas far from it — in Florianópolis, the line crosses the frame only when the
  visitor zooms out to the scale of the state. That is the point of "any view", and it is also its
  cost: the map is no longer only about the coast in frame.
- A partner embedding the map cannot turn the river off, because there is no toggle to pass. If an
  embed needs one, that is a new URL parameter and a new decision, not a revert of this one.
- #244's other waterways (the Rio Grande and the Furnas arms #260, the Rio do Carmo #262) keep
  their per-area shape and their toggle; only the national river is drawn whole.
