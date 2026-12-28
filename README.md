# ncm-classifier

[![CI](https://github.com/ArthurEstevaum/ncm-classifier/actions/workflows/ci.yml/badge.svg)](https://github.com/ArthurEstevaum/ncm-classifier/actions/workflows/ci.yml)
[![Elixir](https://img.shields.io/badge/elixir-1.20-4B275F?logo=elixir&logoColor=white)](https://elixir-lang.org)
[![Phoenix](https://img.shields.io/badge/phoenix-1.8-FD4F00?logo=phoenixframework&logoColor=white)](https://www.phoenixframework.org)
[![PostgreSQL](https://img.shields.io/badge/postgres-17%20%2B%20pgvector-336791?logo=postgresql&logoColor=white)](https://github.com/pgvector/pgvector)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A Brazilian tax-code API in Elixir that answers **from a specific edition of an official source**, and says which one.

Given a product description in Portuguese, it will classify it into an NCM code using retrieval over the official sources, cite the passages it used, and resolve the IPI rate for a given date. Every answer carries the edition of the source it came from, so the claim can be checked against the act it cites.

> **Status:** under construction, built in the open. Ingestion and code lookup work end to end; retrieval and classification are next. See [Status](#status) for the honest breakdown.

---

## What it does today

```bash
curl 'http://localhost:4000/api/v1/ncm/0101.21.00'
```

```json
{
  "code": "01012100",
  "code_formatted": "0101.21.00",
  "description": "-- Reprodutores de raça pura",
  "valid_from": "2022-04-01",
  "valid_until": null,
  "act": { "type": "Res Gecex", "number": 272, "year": 2021 },
  "source": {
    "name": "ncm",
    "url": "https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json",
    "declared_act": "Resolução Gecex nº 948/2026",
    "declared_valid_on": "2026-12-23",
    "downloaded_at": "2026-12-26T16:40:56Z"
  }
}
```

The `source` block is the point. Most APIs return the datum; this one returns the datum **and which edition of the official source it came from**.

Add `?data=YYYY-MM-DD` to ask what the code looked like on a given date. Dates are strict ISO 8601.

| Request | Response |
|---|---|
| `/api/v1/ncm/01012100` | `200` — the code as the current edition describes it |
| `/api/v1/ncm/0101.21.00` | `200` — dotted and undotted forms are equivalent |
| `/api/v1/ncm/01012100?data=2020-01-01` | `404` — the code exists, but was not in force then |
| `/api/v1/ncm/99999999` | `404` — no such code in the current edition |
| `/api/v1/ncm/01.X1` | `400` — not a well-formed NCM code |
| `/api/v1/ncm/01012100?data=banana` | `400` — not a valid date |

A code that is well formed but absent is a `404`; a code that cannot exist is a `400`. The distinction tells a client whether it got the call wrong or the product does not exist.

---

## Sources

Every source is downloaded, checksummed and stored as a dated edition. Nothing is scraped from a rendered page.

| Source | Format | What it brings | Status |
|---|---|---|---|
| [NCM — Portal Único Siscomex](https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json) | JSON | 15,157 codes with hierarchy, validity dates and originating act | **ingested** |
| [TIPI — Receita Federal](https://www.gov.br/receitafederal/pt-br/acesso-a-informacao/legislacao/tipi-tabela-de-incidencia-do-imposto-sobre-produtos-industrializados) | DOCX / PDF | General interpretation rules (RGI 1–6), section and chapter notes, IPI rates | planned |
| [NESH — Receita Federal](https://www.gov.br/receitafederal/pt-br/assuntos/aduana-e-comercio-exterior/classificacao-fiscal-de-mercadorias/notas-explicativas-do-sistema-harmonizado) | PDF | Explanatory notes for the RGI and for each heading | planned |

The edition currently ingested in development:

```
declared act       Resolução Gecex nº 948/2026
declared valid on  2026-12-23
downloaded at      2026-12-26
bytes              3,149,568
sha256             00d9b680546317619f09f824a588b1ca95acf67b3945f36cddd0caaaf2cf8b7f
records            15,157
```

### A note on the code format

The source publishes codes dotted and at six levels of depth. The dots are stripped on ingestion so that every ancestor of a code is a literal prefix of it, which makes the hierarchy queryable:

```
published    01      01.01    0101.2    0102.21    0102.29.1    0101.21.00
stored       01      0101     01012     010221     0102291      01012100
digits        2        4        5          6           7            8
codes        96      957     1024       1661         903        10516
```

Two digits is a chapter, four a heading, five and six are subheadings, seven an item, eight a subitem.

The dotted original is preserved verbatim in a `jsonb` column alongside the normalized one, so a response can show either and an auditor can compare against the published file.

---

## Running it

Requires Elixir 1.20 / OTP 28 and Docker. A Nix flake is included for the toolchain — `direnv allow` and you are set, on x86_64 Linux.

```bash
docker compose up -d        # Postgres 17 with pgvector
mix setup                   # hex, rebar, deps, database, migrations
mix phx.server
```

Then trigger an ingestion:

```elixir
%{"source" => "ncm"}
|> NcmClassifier.Sources.IngestionWorker.new()
|> Oban.insert()
```

A full ingestion downloads 3 MB from the Receita, then parses 15,157 records and writes them in batches of 1,000 — the parse and write take about 1.3 seconds; the download is whatever the Receita gives you that day.

---

## How versioning works

This is the part worth reading. Tax answers go wrong in a specific way: the system keeps answering from a norm that has been superseded, confidently, and nobody notices. The design exists to make that failure impossible rather than unlikely.

### Two axes of time

| | What it is | Where it comes from |
|---|---|---|
| **Validity** | when the norm is in force in the world | `Data_Inicio` / `Data_Fim` in the published file |
| **Edition** | when *this system* learned about it | the download: its date, checksum and declared act |

Most systems carry only the first. Carrying both lets the API answer a question that is otherwise unanswerable: *what would we have said on this date, according to what we knew at the time?* It is also what makes a regression test for a changed norm possible to write at all.

Concretely: `GET /ncm/:code?data=…` has **two independent dials**. The date selects the validity; the edition selects what was known. Conflating them is the failure mode above.

### The invariant lives in the database

Within one edition, the same code must not have two overlapping validity periods. That is not validated in application code — it is a state Postgres refuses to represent:

```sql
EXCLUDE USING gist (data_load_id WITH =, code WITH =, valid_period WITH &&)
```

Validation in code is a promise someone can forget to call. A constraint is a state that cannot exist. The same reasoning puts idempotency in a unique index on `(source, checksum)`: re-ingesting an unchanged file is not prevented by the worker checking first, it is refused by the database, which is what you want from a job that may be retried.

Validity is stored as a Postgres `daterange`, half-open by convention. The off-by-one that half-open intervals invite is confined to one module: `NcmClassifier.DateRange`, a custom `Ecto.Type` that owns the convention on the way in and reverses it on the way out. No consumer needs to know about it.

### An ingestion either happens or it does not

A load is opened, its rows are written, and only then is it marked complete — all in one transaction. A failure at record 4,312 leaves no load and no rows. Queries resolve the current edition as *the most recent completed download for that source*, so a partial or failed ingestion is never mistaken for the truth.

---

## Architecture

```
Oban (queue: ingestion, limit 1)
  └─ IngestionWorker          classifies failures: retry, cancel, or nothing to do
       ├─ Adapters.NcmHttp    fetch, verify, checksum  →  %Sources.Snapshot{}
       └─ Sources.ingest_ncm  transaction: open load → parse → batch insert → complete
            └─ Sources.NcmParser   pure: JSON in, rows out; aborts on the first bad record

Phoenix (JSON only)
  └─ NcmController → Sources.get_ncm_code → NcmJSON
                   └─ FallbackController   maps domain errors to HTTP status
```

Four things are deliberate here.

**The parser is pure.** JSON in, rows out — no HTTP, no database. It can be tested against a fixture, and it is the single place that knows the source's quirks: dotted codes, `DD/MM/YYYY` dates, and `31/12/9999` meaning "no end". None of that reaches the domain.

**HTTP is stubbed at the Req layer**, not behind a behaviour. `Req.Test` gives per-test stubs without turning the call target into a runtime value, so static analysis and the language server keep working.

**Failures are classified once, at the boundary.** The worker translates domain errors into Oban's vocabulary (`:cancel` for a changed source format, retry for a timeout, success for "nothing to do"); the fallback controller translates the same errors into HTTP status. Each layer names what it knows; the edge translates.

**Bulk writes skip changesets, so validation moves up.** `insert_all` does not cast or validate, which is why the parser is the validation gate and the database constraints are the backstop.

---

## Status

**Working**

- Versioned ingestion of the full NCM table, idempotent by checksum, all-or-nothing per load
- Parser validated against the real 15,157-record file, aborting on the first malformed record
- `GET /api/v1/ncm/:code` with date-aware validity and source provenance
- Overlapping validity forbidden by an exclusion constraint, not by application code
- Ingestion failures classified into retry / cancel / nothing-to-do across nine distinct cases
- 84 tests across five layers — pure parser, context, schema/migration seam, worker, and HTTP contract
- CI on every push, running `mix ci`: compile with warnings as errors, formatting, unused deps, tests

**Next**

- TIPI ingestion and a pure tax engine for IPI rates by date
- `/compat` endpoints mirroring BrasilAPI's NCM shape, with contract tests and a staged routing flag
- Chunking, embeddings and hybrid retrieval; answers with citations and an explicit "unsupported" result
- An evaluation suite measuring retrieval recall, code accuracy, citation precision and abstention

---

## Limits

This is not tax advice. A suggested classification must be reviewed by a competent professional — the Receita Federal says the same about the suggestions its own Classif tool produces. The IPI rates reached by this API are only as current as the edition it last ingested, and the API tells you which edition that is precisely so the claim can be checked.

---

## License

MIT. See [LICENSE](LICENSE).
