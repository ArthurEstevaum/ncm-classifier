# ncm-classifier

[![CI](https://github.com/ArthurEstevaum/ncm-classifier/actions/workflows/ci.yml/badge.svg)](https://github.com/ArthurEstevaum/ncm-classifier/actions/workflows/ci.yml)
[![Elixir](https://img.shields.io/badge/elixir-1.20-4B275F?logo=elixir&logoColor=white)](https://elixir-lang.org)
[![Phoenix](https://img.shields.io/badge/phoenix-1.8-FD4F00?logo=phoenixframework&logoColor=white)](https://www.phoenixframework.org)
[![PostgreSQL](https://img.shields.io/badge/postgres-17%20%2B%20pgvector-336791?logo=postgresql&logoColor=white)](https://github.com/pgvector/pgvector)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A Brazilian tax-code API in Elixir that answers **from a specific edition of an official source**, and says which one.

Given a product description in Portuguese, it will classify it into an NCM code using retrieval over the official sources, cite the passages it used, and resolve the IPI rate for a given date. Every answer carries the edition of the source it came from, so the claim can be checked against the act it cites.

> **Status:** under construction, built in the open. Ingestion, code lookup, IPI rates and candidate search work end to end, on a measured baseline; embeddings are next. See [Status](#status) for the honest breakdown.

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

Add `?date=YYYY-MM-DD` to ask what the code looked like on a given date. Dates are strict ISO 8601.

| Request | Response |
|---|---|
| `/api/v1/ncm/01012100` | `200` — the code as the current edition describes it |
| `/api/v1/ncm/0101.21.00` | `200` — dotted and undotted forms are equivalent |
| `/api/v1/ncm/01012100?date=2020-01-01` | `404` — the code exists, but was not in force then |
| `/api/v1/ncm/99999999` | `404` — no such code in the current edition |
| `/api/v1/ncm/01.X1` | `400` — not a well-formed NCM code |
| `/api/v1/ncm/01012100?date=banana` | `400` — not a valid date |

A code that is well formed but absent is a `404`; a code that cannot exist is a `400`. The distinction tells a client whether it got the call wrong or the product does not exist.

### IPI rates

```bash
curl 'http://localhost:4000/api/v1/ipi/2201.10.00'
```

```json
{
  "code": "22011000",
  "description": "-Águas minerais e águas gaseificadas",
  "chapter": 22,
  "rate": {
    "kind": "percent",
    "percent": "2.60",
    "subject_to_complementary_notes": true
  },
  "source": {
    "name": "tipi",
    "url": "https://www.gov.br/receitafederal/.../tipi.docx",
    "declared_act": "Decreto nº 11.158, de 29 de julho de 2022",
    "valid_from": "2026-09-22",
    "valid_from_basis": "inferred",
    "valid_from_act": "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026",
    "downloaded_at": "2026-12-29T18:00:28Z",
    "checksum": "f8fae1c780c163889ea81ee4516ff98378bd36f7cf7dd318c44d7be47dd94d70"
  },
  "nomenclature": { "code": "22011000", "description": "- Águas minerais e águas gaseificadas", "...": "..." },
  "notes": [
    { "citation": "Capítulo 22, Nota 1", "kind": "chapter" },
    { "citation": "Capítulo 22, NC 22-1", "kind": "complementary" }
  ],
  "exceptions": [
    {
      "description": "Ex 01 - Águas minerais naturais comercializadas em recipientes com capacidade nominal inferior a 10 (dez) litros",
      "rate": { "kind": "not_taxed", "percent": null }
    }
  ]
}
```

Four things here exist to stop the number from being more confident than the source.

**`rate.kind` has three values and none of them is zero by accident.** `percent` is a rate; `not_taxed` is a product outside the scope of the tax, which is not the same as a rate of 0%; `none` is a heading whose rate lives in its children — a third of chapter 85 is like this. A client reading only `percent` would see `null` for two different meanings, so the discriminator is explicit.

**`valid_from_basis` says `inferred`, and `valid_from_act` says why.** The TIPI does not declare its own edition — see *Not every source identifies its own edition* below. The date is the latest of the amending acts annotated in the document body, and the act that produced it is cited so the inference can be checked rather than trusted. It is a lower bound: an act's date is when it was signed, and an IPI increase still waits out the ninety days of art. 150, III, "c".

**`notes` cites the rules that decide the classification**, and `subject_to_complementary_notes` warns when a Complementary Note of the chapter can reduce the rate just returned.

**`exceptions` lists the Ex-tarifários**: specific uses of the same code with their own rate. `22011000` is taxed at 2.60% and two of its Ex-tarifários are `NT`. Returning only the 2.60% would be a correct number that a more specific rule overrides.

| Request | Response |
|---|---|
| `/api/v1/ipi/22011000` | `200` — the rate in the edition in force today |
| `/api/v1/ipi/22011000?date=2020-01-01` | `404` with `reason: "no_edition_for_date"` — no ingested edition covers it |
| `/api/v1/ipi/22029000` | `404` — the chapter is ingested and the code is not in it |
| `/api/v1/ipi/84011000` | `501` with `reason: "chapter_not_ingested"` and the chapter number |
| `/api/v1/ipi/01.X1` | `400` — not a well-formed NCM code |

The `501` is the one worth pausing on. Chapter 84 is not ingested, so there is no answer to give — and a `404` there would read as *this product has no IPI*, which is a false statement dressed as data. Not knowing is a distinct outcome, and it gets a distinct status. Both `404`s carry a machine-readable `reason`, because "the code is not in this edition" and "I have no edition for that date" share a status and say opposite things.

### Candidates for a product description

```bash
curl -X POST 'http://localhost:4000/api/v1/search' \
  -H 'content-type: application/json' \
  -d '{"query": "forno de micro-ondas de bancada", "limit": 2}'
```

```json
{
  "query": "forno de micro-ondas de bancada",
  "unsupported": false,
  "results": [
    {
      "code": "85165000",
      "code_formatted": "8516.50.00",
      "description": "- Fornos de micro-ondas",
      "path": "Máquinas, aparelhos e materiais elétricos... > Aquecedores elétricos de água... > Fornos de micro-ondas",
      "chapter": 85,
      "score": 0.0456,
      "matched_by": ["fts"],
      "notes": [
        { "citation": "Capítulo 85, Nota 1", "kind": "chapter" },
        { "citation": "Capítulo 85, Nota 2", "kind": "chapter" }
      ]
    }
  ],
  "sources": [
    { "name": "ncm",  "declared_act": "Resolução Gecex nº 948/2026",
      "downloaded_at": "2026-12-28T17:49:34Z", "indexed_at": "2026-12-29T19:30:12Z" },
    { "name": "tipi", "valid_from": "2026-09-22", "valid_from_basis": "inferred",
      "valid_from_act": "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026",
      "indexed_at": "2026-12-29T19:30:15Z" }
  ]
}
```

**Candidates, not a classification.** No model decides anything here: it is ranked retrieval, and the name says so rather than promising what it does not deliver.

**It does not return a rate.** That is the most important line in the design. A rate depends on the code being *right*, and these are ordered guesses — hanging a specific, confident number on an uncertain premise is the exact shape of the bug this project exists not to repeat. A client that picked a code calls `/ipi`.

**The notes come from a chapter lookup, not from the ranking.** A note reads *"the present Chapter does not cover..."* and never names a product, so there is no signal linking "tênis de corrida" to the text of Note 1 of Chapter 64 — and no model invents a similarity that is not there. That is exactly why `note_recall` was zero while notes and codes competed in one ranking: it was the wrong race. Retrieve the code, then look up the chapter's notes. It is what a professional does.

**`matched_by`, never a confidence score.** See *The measured baseline* below: full-text put the correct code first at 0.0737 on one query while trigram put cast-iron radiators first at 0.70. Which legs agreed is an observed fact; a percentage would be invented precision.

**`path` and `description` are separate fields because they have different owners.** One is what the source published; the other is what we derived and what was actually matched.

| Request | Response |
|---|---|
| a description that matches | `200` with ranked candidates |
| a description that matches nothing | `200` with `unsupported: true` and `results: []` |
| `{"query": ""}`, `"   "`, `"!!!"` | `400` — no term the search could use |
| `{"query": 123}`, or no `query` at all | `400` with `reason: "empty_query"` |
| `"limit"` outside 1–50, or not a number | `400` with `reason: "invalid_limit"` |
| no source indexed yet | `503` with `reason: "no_index"` |

**Finding nothing is a `200`, not a `404`.** The query was processed and the answer is "I do not know", which is an answer. A search that 404s on no results is confusing the absence of a result with the absence of a resource — and the `sources` block still matters there: knowing *which edition* found nothing is information.

---

## Sources

Every source is downloaded, checksummed and stored as a dated edition. Nothing is scraped from a rendered page.

| Source | Format | What it brings | Status |
|---|---|---|---|
| [NCM — Portal Único Siscomex](https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json) | JSON | 15,157 codes with hierarchy, validity dates and originating act | **ingested** |
| [TIPI — Receita Federal](https://www.gov.br/receitafederal/pt-br/acesso-a-informacao/legislacao/tipi-tabela-de-incidencia-do-imposto-sobre-produtos-industrializados) | DOCX | IPI rates per code, plus the interpretation rules (RGI 1–6) and section and chapter notes | **rates ingested** (chapters 22 and 85); **all 526 notes ingested**, for every chapter and section |
| [NESH — Receita Federal](https://www.gov.br/receitafederal/pt-br/assuntos/aduana-e-comercio-exterior/classificacao-fiscal-de-mercadorias/notas-explicativas-do-sistema-harmonizado) | PDF | Explanatory notes for the RGI and for each heading | planned — and the measurement now points straight at it |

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

Ingesting does not make a load searchable. Build its corpus as a second step:

```elixir
NcmClassifier.Repo.get!(NcmClassifier.Sources.DataLoad, load_id)
|> NcmClassifier.Retrieval.index_load()
```

That assembles 15,157 ancestor paths in about 400 ms and writes the chunks in
roughly 3 seconds, then stamps `indexed_at`. Until it runs, search does not answer
for that edition — deliberately.

Then measure:

```bash
mix ncm.eval                      # :fallback, the default
mix ncm.eval --strategy fts       # the lexical leg alone
mix ncm.eval --strategy hybrid    # fused with trigram
mix ncm.eval --only-failures      # just the cases to read
```

---

## How versioning works

This is the part worth reading. Tax answers go wrong in a specific way: the system keeps answering from a norm that has been superseded, confidently, and nobody notices. The design exists to make that failure impossible rather than unlikely.

### Two axes of time

| | What it is | Where it comes from |
|---|---|---|
| **Validity** | when the norm is in force in the world | `Data_Inicio` / `Data_Fim` in the published file |
| **Edition** | when *this system* learned about it | the download: its date, checksum and declared act |

Most systems carry only the first. Carrying both lets the API answer a question that is otherwise unanswerable: *what would we have said on this date, according to what we knew at the time?* It is also what makes a regression test for a changed norm possible to write at all.

Concretely: `GET /ncm/:code?date=…` has **two independent dials**. The date selects the validity; the edition selects what was known. Conflating them is the failure mode above.

### The invariant lives in the database

Within one edition, the same code must not have two overlapping validity periods. That is not validated in application code — it is a state Postgres refuses to represent:

```sql
EXCLUDE USING gist (data_load_id WITH =, code WITH =, valid_period WITH &&)
```

Validation in code is a promise someone can forget to call. A constraint is a state that cannot exist. The same reasoning puts idempotency in a unique index on `(source, checksum)`: re-ingesting an unchanged file is not prevented by the worker checking first, it is refused by the database, which is what you want from a job that may be retried.

Validity is stored as a Postgres `daterange`, half-open by convention. The off-by-one that half-open intervals invite is confined to one module: `NcmClassifier.DateRange`, a custom `Ecto.Type` that owns the convention on the way in and reverses it on the way out. No consumer needs to know about it.

### Not every source identifies its own edition

The NCM JSON says which edition it is: *"Vigente em 23/12/2026, Resolução Gecex nº 948/2026"*. The
TIPI `.docx` does not — its header cites only the decree that *instituted* the table, which is
identical in every edition ever published. The sentence that identifies the edition lives on the
Receita's web page, not in the file.

So the TIPI's edition identity is reconstructed from the content instead: the amending acts appear
as annotations on the rows each one changed, and the set of them is a fingerprint derived from the
document rather than copied from a page. It is weaker provenance, and the schema says so — the TIPI
leaves `declared_valid_on` null rather than inventing one.

The same asymmetry shows in the rows: the NCM publishes validity dates per code, the TIPI publishes
none. So for NCM the two dials are independent, and for TIPI the validity dial collapses into the
edition dial. Modelling that honestly is why `tipi_entries` has no validity column.

### An ingestion either happens or it does not

A load is opened, its rows are written, and only then is it marked complete — all in one transaction. A failure at record 4,312 leaves no load and no rows. Queries resolve the current edition as *the most recent completed download for that source*, so a partial or failed ingestion is never mistaken for the truth.

---

## Retrieval

### The corpus is the citable unit, not a token window

A chunk here is one **citable unit** of a source: an NCM code with the full text
of its ancestors, or a TIPI note with its sub-items. Cutting by token count would
destroy the citation, which is the whole deliverable.

For NCM codes that matters more than it sounds. The published description of a
code does not stand on its own:

```
0101      Cavalos, asininos e muares, vivos.
01012     - Cavalos:
01012100  -- Reprodutores de raça pura
```

The dashes are the source saying "I depend on what came before". And the extreme
case is not rare: **the entire description of 1,673 codes is the word "Outros"**,
over 3,200 counting variants. Indexing the raw column would produce thousands of
identical entries — not a quality problem, an index that cannot work.

So `content` is derived text: the ancestor path, assembled at indexing time,
with the hierarchy markers stripped because the path now carries them.

```
Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Reprodutores de raça pura
```

**15,157 codes, 15,157 distinct paths.** Zero collisions.

Stripping the markup is not cosmetic either. The Receita's JSON embeds HTML for
scientific names and formulas, and removing the tag while keeping the content
reassembles the formula: `Fe<sub>2</sub>O<sub>3</sub>` becomes `Fe2O3`, which is
what a person would actually type. Leaving the tag in makes the index store `fe`,
`2`, `o` and `3` as separate tokens, and nobody finds the compound.

### Indexed is not the same as ingested

Building the corpus cannot happen inside the ingestion transaction, which must
stay atomic and fast. So it is a second step, and `data_loads` carries a third
timestamp beside the other two:

```
downloaded_at   when the file was fetched
completed_at    when the data landed, whole
indexed_at      when it became searchable
```

Search resolves the most recently **indexed** edition of each source, not the most
recent one. An edition that is ingested and not yet indexed has no content, and
answering from the previous one without saying so would bring the wrong-edition
problem back through another door.

The chunk's foreign keys are **composite** — they include `data_load_id` — so a
chunk of one edition pointing at a row of another is not checked, it is
unrepresentable.

### Three strategies, and the reason there are three is measured

| strategy | what it covers | what it misses |
|---|---|---|
| `fts` | `tsvector` in Portuguese with accent folding; literal technical terms | spelling variants — `microondas` without the hyphen is one unknown lexeme |
| `trigram` | `word_similarity` over folded text; typos and spelling | meaning — "cafezinho em cápsula" against "café torrado" scores 0.27 |
| `hybrid` | fuses both by **RRF**, summing `1/(k + rank)` | — |
| `fallback` | FTS, and trigram **only when FTS comes back empty** — the default | — |

RRF fuses by **rank, not score**, because `ts_rank` and `word_similarity` do not
live on the same scale; adding them would let the one with the wider range decide
alone.

Accent folding happens twice, in two different ways, for a reason. For
`tsvector` it lives in a custom search configuration, because `to_tsvector` with a
constant configuration is `IMMUTABLE` and can therefore feed a generated column.
For trigram it happens in Elixir at indexing time, because `unaccent()` is
`STABLE` and Postgres refuses it in an index expression — and wrapping it in a
function declared `IMMUTABLE`, which is the workaround you find online, is a lie
about volatility that corrupts the index the day the dictionary changes.

### The measured baseline

30 scenarios with gold answers, `priv/eval/scenarios.json`. The queries are
written the way a person actually searches — brand names, slang, redundancy — and
the codes are verified against the ingested edition.

```
mix ncm.eval                    # :fallback, the default
mix ncm.eval --strategy hybrid  # to compare
```

| strategy | recall@1 | @3 | @5 | @10 | MRR |
|---|---|---|---|---|---|
| `fts` | 0.27 | 0.47 | 0.53 | **0.60** | 0.37 |
| `trigram` | 0.13 | 0.17 | 0.23 | 0.23 | 0.16 |
| `hybrid` | **0.33** | 0.47 | 0.50 | 0.53 | **0.39** |
| `fallback` | 0.27 | 0.47 | 0.53 | **0.60** | 0.37 |

`fallback` is byte-identical to `fts` here, which is itself the finding: full-text
never comes back empty on any of the 30 scenarios, so the net never fires. It is
insurance against a failure mode this set does not contain — `microondas` without
the hyphen is one unknown lexeme to full-text and nearly the same string to
trigram.

It is the default anyway, and the reason is qualitative rather than tabular.
Measuring `"ventilador de parede"`, full-text puts the correct code first at
**0.0737** and trigram puts "Radiadores de ferro fundido" first at **0.70** —
because "parede" and "partes" share trigrams. Fusing always lets that noise into
queries full-text already answers; using trigram only as a net keeps its coverage
without its cost. Hybrid buys two scenarios at rank 1 and pays for them with
demonstrated poisoning.

**Score magnitude is not a quality signal**, and that example is why: a tenth of
trigram's scale beat seventy percent of it. `ts_rank` normalizes by document
length, and these paths average 291 characters, so 0.07 is a *typical hit* here.
The API therefore reports `matched_by` — which legs agreed, an observed fact —
and never a confidence percentage, which would be invented precision.

Hybrid wins at the top of the list, FTS wins at depth. `note_recall` is **0.00**:
all 526 notes are indexed and none reaches the top 10, because a note is
normative prose that never names the product. The system classifies without
being able to justify, and that gap is structural, not a ranking failure.

**The gold answers are derived from the published nomenclature, not from a
Solução de Consulta.** For "forno de micro-ondas" the code is what the table says,
with no interpretation, and anyone can check it. What this set does not contain
is a genuinely contested case, which is what an official ruling resolves.

### Two things measuring found that reading would not

**The baseline was filtering, not ranking.** `plainto_tsquery` joins terms with
`AND`. `"forno de micro-ondas"` found the right code and `"forno de micro-ondas
para cozinha"` found **nothing**, because no chunk contains "cozinha" — and a
human product description always has a word the nomenclature does not use.
Switching to `OR` with `ts_rank` took recall@10 from 0.14 to 0.50 on the probe
set. The single largest gain of the night was one line of query semantics, not a
new technology.

**Ties made the metric unreproducible.** `ts_rank` produces large tie groups on
this corpus — in one measured query, 4 chunks shared the top score, 6 the next, 19
the next, 82 the next. With no tiebreaker, Postgres returns whichever it likes,
and the choice changes with the `LIMIT` because the planner switches sort
strategies. Measuring the same thing at limits 5, 10 and 20 gave 8, 10 and 7 hits
at rank 1. Breaking ties by **deepest code first** fixed both the stability and
the numbers: between two equally scored chunks, the more specific one is what the
task asks for, and every metric improved.

---

## Architecture

```
Oban (queue: ingestion, limit 1)
  └─ IngestionWorker          classifies failures: retry, cancel, or nothing to do
       ├─ Adapters.NcmHttp    fetch, verify, checksum  →  %Sources.Snapshot{}
       └─ Sources.ingest_ncm  transaction: open load → parse → batch insert → complete
            └─ Sources.NcmParser   pure: JSON in, rows out; aborts on the first bad record

Retrieval (second step, its own transaction)
  └─ Retrieval.index_load     reads and builds outside, writes and stamps inside
       ├─ Nomenclature.CodePath   pure: code + descriptions in, ancestor path out
       └─ Retrieval.Folding       pure: accent and case folding for trigram

Phoenix (JSON only)
  ├─ NcmController  → Sources.get_ncm_code → NcmJSON
  ├─ TipiController → Taxation.rate_for    → TipiJSON
  └─ FallbackController   maps domain errors to HTTP status

mix ncm.eval
  └─ Evaluation.run → Retrieval.search → Evaluation.metrics
```

Four things are deliberate here.

**The parser is pure.** JSON in, rows out — no HTTP, no database. It can be tested against a fixture, and it is the single place that knows the source's quirks: dotted codes, `DD/MM/YYYY` dates, and `31/12/9999` meaning "no end". None of that reaches the domain.

**HTTP is stubbed at the Req layer**, not behind a behaviour. `Req.Test` gives per-test stubs without turning the call target into a runtime value, so static analysis and the language server keep working.

**Failures are classified once, at the boundary.** The worker translates domain errors into Oban's vocabulary (`:cancel` for a changed source format, retry for a timeout, success for "nothing to do"); the fallback controller translates the same errors into HTTP status. Each layer names what it knows; the edge translates.

**Bulk writes skip changesets, so validation moves up.** `insert_all` does not cast or validate, which is why the parser is the validation gate and the database constraints are the backstop.

**Derived text is derived in exactly one place.** The ancestor path and the folded
text are pure functions, unit-tested and mutation-tested without a database, and
every write path calls the same one. `content_tsv` is not even declared in the
schema — the absence of a write path is what guarantees it can never disagree with
`content`.

---

## Status

**Working**

- Versioned ingestion of the full NCM table, idempotent by checksum, all-or-nothing per load
- Versioned ingestion of the TIPI rate table for chapters 22 and 85, read straight from the
  published `.docx` in pure Elixir — no external tooling
- Ingestion of all 526 TIPI notes — the rules that actually decide a classification — keyed by the
  citation a professional would write
- `GET /api/v1/ncm/:code` with date-aware validity and source provenance
- `GET /api/v1/ipi/:code` with rates by date, cross-checked against the nomenclature, citing the
  notes that govern the chapter and the Ex-tarifários that override the rate
- Edition resolution by **validity**, not by download time — an older edition re-ingested from an
  archived file never answers for today
- Overlapping validity forbidden by an exclusion constraint, not by application code
- Ingestion failures classified into retry / cancel / nothing-to-do, per source
- A retrievable corpus of 15,683 chunks per edition, each carrying the citation that identifies it,
  with the NCM's ancestor path assembled so that 1,673 codes described only as "Outros" become
  distinguishable
- Lexical retrieval with three strategies — Portuguese full-text, trigram, and RRF fusion — with a
  **measured** baseline over 30 gold scenarios: `recall@10 = 0.60` (full-text) and `MRR = 0.39`
  (fusion), reproducible across runs and across result limits
- `POST /api/v1/search`, returning ranked candidates with the notes that govern each one's chapter,
  the editions the answer was assembled from, and an explicit `unsupported` when it does not know
- `mix ncm.eval`, which refuses to report a number while any scenario still lacks its query
- Ingestion and indexing on a daily schedule, with the indexing sweep as a net under the chained
  job — a lost link would otherwise leave the search answering from the previous edition in silence
- 377 tests across six layers — pure functions, parsers, context, schema/migration seam, worker, and
  HTTP contract, each verified by deliberately breaking the code it defends
- CI on every push, running `mix ci`: compile with warnings as errors, formatting, unused deps, tests

**Next**

- Embeddings behind a behaviour, with pgvector, measured against the same 30 scenarios — the bar to
  beat is `recall@10 = 0.60` with `MRR = 0.39`, and the remaining failures are vocabulary and
  thresholds, not ranking
- Retrieving the notes that justify a classification, which today never reach the top 10 because
  they compete with codes in a ranking the query is not about

- `/compat` endpoints mirroring BrasilAPI's NCM shape, with contract tests and a staged routing flag
- Precision alongside recall: today's metrics all measure finding, none measures how much noise came
  with it

---

## Limits

This is not tax advice. A suggested classification must be reviewed by a competent professional — the Receita Federal says the same about the suggestions its own Classif tool produces. The IPI rates reached by this API are only as current as the edition it last ingested, and the API tells you which edition that is precisely so the claim can be checked.

**Retrieval finds the right code for about three fifths of the test queries.** That
is the measured number, not a target: `recall@10 = 0.60` means two in five natural
product descriptions do not surface the correct code at all within ten results.
The failures are concentrated in two places — vocabulary the nomenclature does not
share with everyday speech ("pasta de dente" against "Dentifrícios"), and criteria
expressed as quantities rather than words ("1200w" against "não superior a
1.500 W").

**A justification is attached, not retrieved.** `POST /search` returns the notes
that govern each candidate's chapter, which is what a professional would consult —
but it is a lookup keyed on the code, not evidence that those particular notes bear
on that particular product. Ranked retrieval of notes still scores `note_recall =
0.00`, because a note is normative prose that never names a product. The citation
is real; the claim that it is the *relevant* citation is not yet earned.

**The 30 gold answers are derived from the published nomenclature, not from
official rulings.** They are auditable — anyone can check a code against the
table — but they under-represent the genuinely contested cases that a Solução de
Consulta exists to resolve.

---

## License

MIT. See [LICENSE](LICENSE).
