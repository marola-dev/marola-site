# PLATFORMS

The source the offshore platforms and FPSO registry layer stands on: what the ANP publishes, how
fresh it is, what the map takes from it, and what it does not claim. Every claim below comes from
a live fetch of the ANP open data portal and CSV on 2026-12-04.

The map's `plataformas` rail button reads `site/platforms/latest.json`, a snapshot of the ANP's
operating maritime production units (`marola-tools platforms` refreshes it from the CSV below).

## Source

**ANP / SDP** (Agência Nacional do Petróleo, Gás Natural e Biocombustíveis — Superintendência de
Desenvolvimento e Produção), extracted from SIGEP (Sistema de Informações Gerenciais de Exploração
e Produção) and DPP (Do Poço ao Posto):

- Portal page: `https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/fase-de-desenvolvimento-e-producao`
- CSV file: `https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/arquivos/arquivos-fase-de-desenvolvimento-e-producao/lpo/dados-abertos-plataformas-operacao.csv`
- Metadata: `https://www.gov.br/anp/pt-br/centrais-de-conteudo/dados-abertos/arquivos/arquivos-fase-de-desenvolvimento-e-producao/lpo/metadadosplataformasoperacao.docx`

## Shape and cadence

The CSV is UTF-8 with BOM, updated monthly by ANP/SDP (the 2026-12-04 fetch read the 2026-12-02
release, 79 operating maritime units across 5 basins: Campos 40, Santos 33, Potiguar 3, Espírito
Santo 2, Camamu 1; by classification: 52 FPSO, 16 fixed jacket, 3 fixed caisson, 7
semi-submersible, 1 TLP).

Each row carries the installation code, official name, served fields, basin, operator,
classification, approximate water depth (m), offloading system, start year, geographic coordinates
in SIRGAS 2000 (decimal degrees with comma separator), and nominal oil (bbl/d) and natural gas
(thousand m³/d) processing capacities (blank for units without processing capacity).

## Licence and limits

The gov.br footer places portal content under CC BY-ND 3.0
(`https://creativecommons.org/licenses/by-nd/3.0/br/`). The map quotes the ANP's factual registry
fields verbatim and links back to the ANP portal; it never claims to be an official navigation or
maritime-safety chart.

Positions are the ANP's monthly registry reference coordinates (SIRGAS 2000), not live AIS vessel
tracking. Decommissioned units, onshore installations and drilling rigs (sondas) are outside this
dataset.
