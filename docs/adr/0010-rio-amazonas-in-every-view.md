# ADR-0010: The Rio Amazonas, the same way as the São Francisco

| | |
|---|---|
| **Status** | Proposed (accepted when the owner merges it) |
| **Date** | 2026-12-02 |
| **Amends** | ADR 0009's "one national file" to "one file per national river" |
| **Relates to** | [ADR 0009](0009-sao-francisco-in-every-view.md), [#244](https://github.com/marola-dev/marola-site/issues/244) |

## Context

The owner asked, on 1 December 2026, for the Rio Amazonas added the same way the Rio São Francisco
was: drawn whole, in every view, from OpenStreetMap, with no toggle. ADR 0009 decided that shape for
one river and named the file after it; a second river makes "one national file" the wrong word, not
the wrong idea.

## Decision

1. **One file per national river, all drawn always.** `front/public/data/waterways/amazonas.json`
   joins `sao-francisco.json`; `Update.waterwayFiles` lists both, the page fetches each once at
   start-up, and the one line layer draws them together. Neither has a toggle, and a file that fails
   to load leaves the others drawn.
2. **The whole river, sourced, with what is missing named.** The geometry is the OpenStreetMap
   relation [`2295651`](https://www.openstreetmap.org/relation/2295651) (`waterway=river`,
   `name=Rio Amazonas`, `wikidata=Q3783`). Its 48 `main_stream` members form one connected graph;
   the line is the 43 ways of the shortest path from the relation's `source` node, the Marañón and
   Ucayali confluence near Nauta, Peru, to the mouth at the north channel of Marajó, 3,744 km,
   simplified to about 100 m. There is no gap to cross.
3. **What is not the main line is a channel, not silence.** The 5 `main_stream` ways off that path
   and the relation's 31 `side_stream` members are drawn as `channel` lines, with their way ids in
   the file.
4. **The Andean source is not in this file.** Above Nauta the river is other OSM relations; the file
   says so in its `note`, and nothing is extrapolated to the Apurímac.

## Consequences

- The page carries one more file: 29 KB, 816 points for the river and 287 for its channels, fetched
  once and cached like the rest.
- It is off-frame in every area the map ships today (Florianópolis, Rio, Salvador, the Complexo
  Lagunar, Paraná, Minas Gerais): the Amazon appears when a view reaches the north, which no shipped
  area does. That is the same trade ADR 0009 accepted for the São Francisco, and the same one the
  owner asked for.
- The file is a one-off copy, like the São Francisco's: OSM changes reach the page when someone
  runs the query again.
- A third river repeats this ADR instead of amending it: the list in `Update.waterwayFiles`, one
  file, one row in the reference.
