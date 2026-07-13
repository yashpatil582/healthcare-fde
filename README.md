# Healthcare FDE — Data Quality & AI-Readiness Pipeline

A dbt + DuckDB pipeline that ingests four messy healthcare source extracts,
detects and reports every data-quality issue **without silently dropping rows**,
builds a clean dimensional model, and produces AI/RAG-ready retrieval documents
grounded in the reconciled data.

The entire pipeline runs end-to-end in Docker with a single command:

```bash
docker compose up --build
```

---

## Project overview

The customer provided four flat CSV extracts from multiple onboarded healthcare
systems — `patients` (5,100 rows), `encounters` (15,200), `claims` (25,000), and
`ai_documents` (8,300) — and reported four symptoms: dashboard metrics that don't
match the source, inaccurate AI recommendations, a nightly job that grew from
45 minutes to 4+ hours, and wrong financial figures.

This pipeline addresses those symptoms at the root. Its guiding principle is:
**report and flag dirty data, never silently drop it, and make every curated
table reconcile back to the source counts.** It is organised into layered dbt
models:

1. **Raw staging** — loads each CSV faithfully as text (no row is ever lost to
   type detection).
2. **DQ issue layer** — 29 validated checks emitted as issue tables + a report.
3. **Quarantine** — unkeyable / unusable rows isolated with reason codes.
4. **Marts** — a `dim_patient` / `dim_encounter` / `fact_claim` star schema with
   deterministic de-duplication, quality flags, and explicit `UNKNOWN` members so
   facts with broken links are preserved rather than dropped.
5. **AI readiness** — `patient_context` + `retrieval_documents` rebuilt from the
   clean marts with real, structured metadata for retrieval-augmented generation.

---

## Architecture

```mermaid
flowchart TD
    subgraph SRC["CSV sources (./data)"]
        P[patients.csv]
        E[encounters.csv]
        C[claims.csv]
        D[ai_documents.csv]
    end

    subgraph STG["Raw staging (table)"]
        SP[stg_patients]
        SE[stg_encounters]
        SC[stg_claims]
        SD[stg_ai_documents]
    end

    subgraph DQ["DQ issue layer (view)"]
        DQP[dq_patient_issues]
        DQE[dq_encounter_issues]
        DQC[dq_claim_issues]
        DQD[dq_document_issues]
        DQS[dq_summary_by_issue]
    end

    subgraph CURATED["Quarantine + Marts (table)"]
        QUAR[quarantine_*]
        DIMP[dim_patient]
        DIME[dim_encounter]
        FACT[fact_claim]
    end

    subgraph AI["AI readiness (table)"]
        PC[patient_context]
        RD[retrieval_documents]
    end

    subgraph OUT["Reports (./reports)"]
        RPT[DATA_QUALITY_REPORT.md]
        AIR[AI_READINESS_REVIEW.md]
    end

    SRC --> STG --> DQ
    STG --> CURATED
    DQ --> CURATED
    CURATED --> AI
    DQ --> RPT
    AI --> AIR
```

Flow: **CSV sources → raw staging → DQ issue layer → quarantine + marts → AI readiness → reports.**

---

## Technology stack

| Component | Choice | Why |
|---|---|---|
| Transformation | **dbt-core** (1.11.x) | Declarative, testable, layered SQL models with lineage |
| Engine / warehouse | **DuckDB** via **dbt-duckdb** (1.10.x) | Embedded, zero-infrastructure analytical DB; reads CSVs natively with `read_csv_auto` |
| Reporting | **Python 3.12** + `duckdb` client | Generates the data-quality report read-only from the warehouse |
| Orchestration | **Docker** + **Docker Compose** | One command runs the whole pipeline with no local setup |

DuckDB is embedded (a library, not a server), so the project runs as a **single
pipeline service** — there is no separate database container.

---

## Setup & run

Requirements: **Docker** and **Docker Compose** (Docker Desktop on macOS/Windows,
or Docker Engine + the compose plugin on Linux). Nothing else — no local Python,
dbt, or DuckDB install is needed.

```bash
git clone <repo>
cd healthcare-fde
docker compose up --build
```

This builds the image and runs the full pipeline: `dbt debug` → `dbt build`
(all models + tests) → `generate_dq_report.py` → a verification of the key
outputs. The container runs to completion and exits `0`. When it finishes, the
freshly generated **`reports/DATA_QUALITY_REPORT.md`** is on your host in
`./reports`.

To re-run, just run the command again — every run rebuilds the warehouse from
scratch deterministically.

---

## Data model overview

**Staging** (`models/staging/`, materialized as tables) — `stg_patients`,
`stg_encounters`, `stg_claims`, `stg_ai_documents`. Each reads its CSV directly
via DuckDB `read_csv_auto(... , all_varchar = true)` so no source row is dropped
by type inference.

**Marts** (`models/marts/`, materialized as tables) — a star schema:

| Model | Grain | Rows | Notes |
|---|---|---|---|
| `dim_patient` | patient | ~4,952 | De-duplicated real patients + one synthetic `UNKNOWN` member |
| `dim_encounter` | encounter | ~15,001 | De-duplicated encounters + one `UNKNOWN` member |
| `fact_claim` | claim | 25,000 | Every claim kept; uses the **claim's own `patient_id` as canonical** |

Key modeling decision: a claim's own `patient_id` disagrees with its referenced
encounter's `patient_id` in **24,894** of 24,900 resolvable cases. `fact_claim`
therefore treats the claim's own `patient_id` as canonical (valid for 100% of
claims), retains the encounter's patient as `encounter_patient_id` for audit, and
exposes `patient_id_mismatch_flag` so the disagreement is visible, not hidden.
Broken links are preserved by pointing at explicit `UNKNOWN` dimension members
rather than dropping the facts — so marts reconcile back to source counts.

**AI readiness** (`models/ai/`, materialized as tables) — `patient_context` and
`retrieval_documents`, one document per real patient (~4,951 rows; `UNKNOWN`
excluded). See [AI readiness design](#ai-readiness-design).

---

## Data quality framework

The pipeline **detects and reports** issues; it does not fail or drop on dirty data.

- **Issue views** (`models/dq/`, materialized as views) — `dq_patient_issues`,
  `dq_encounter_issues`, `dq_claim_issues`, `dq_document_issues`, each emitting one
  row per detected issue (with `issue_type` and `severity`), plus
  `dq_summary_by_issue` which aggregates counts by `source_table` / `issue_type` /
  `severity`. Checks span **completeness, uniqueness, referential integrity, and
  business rules** (e.g. blank `patient_id`, duplicate keys, orphan/broken FKs,
  negative claim amounts, future DOBs).
- **Quarantine tables** (`models/quarantine/`, materialized as tables) — rows that
  cannot be keyed or used (e.g. blank-id patients, duplicate-id copies, orphan
  documents) are isolated with reason codes, so nothing is silently lost.
- **Schema tests** (`models/marts/schema.yml`, `models/ai/schema.yml`) — primary-key
  uniqueness / not-null and FK relationship tests run as part of `dbt build`.
- **Reconciliation report** — `scripts/generate_dq_report.py` reads the built DQ
  models read-only and writes `reports/DATA_QUALITY_REPORT.md`, including a
  "source row counts must be unchanged" check that proves the DQ layer dropped
  nothing, and a sanity check of every issue count against known profiling figures.

---

## AI readiness design

The source `ai_documents` corpus is **unusable for RAG**: all 8,300 rows share a
single `content` string and 100% have empty `{}` metadata — so every document
embeds to the same point in vector space and there is nothing to filter, ground,
or cite. This is the direct cause of the "inaccurate AI recommendations" symptom.

Rather than salvage it, the `models/ai/` layer **synthesises retrieval documents
from the clean marts**:

- **Chunk granularity = patient.** `retrieval_documents` holds exactly one
  self-contained document per real patient (~4,951), so a retrieved chunk never
  mixes two patients' facts. `doc_id = 'doc_' || patient_id` is deterministic.
- **Populated metadata.** Each document carries structured JSON metadata
  (`patient_id`, `encounter_count`, `date_range`, `specialties`, `claim_count`,
  `total_amount`, `has_dq_flags`, `source`) enabling pre-filtering and citation.
- **Embedding-ready content.** `content` is a unique natural-language summary per
  patient (verified 4,951 distinct strings vs the source's 1), ready for an
  embedding model (Anthropic has no native embeddings endpoint — pair Claude with
  a dedicated embedder such as Voyage AI). This build deliberately produces the
  text + metadata artifact and computes no vectors.
- **Hallucination mitigation.** Every fact traces to a clean mart, answers cite
  record ids, and `has_dq_flags` surfaces data-quality caveats (4,920 of 4,951
  patients carry at least one flag) instead of laundering them.

Full rationale is in [`reports/AI_READINESS_REVIEW.md`](reports/AI_READINESS_REVIEW.md).

---

## Assumptions

- The four CSVs in `./data` are the complete, authoritative source extracts; their
  raw row counts (5,100 / 15,200 / 25,000 / 8,300) are the reconciliation baseline.
- A claim's own `patient_id` is authoritative over the encounter's patient (it is
  valid for 100% of claims), so it is used as the canonical patient on `fact_claim`.
- Exact-duplicate rows are safe to collapse deterministically — among real
  (non-blank) ids there are no same-id-with-conflicting-attributes patients, so
  there is no survivorship/merge problem to resolve.
- `2099-01-01` DOBs and the `P99999` patient are placeholders/sentinels, not real
  data; they are flagged rather than trusted.
- The DQ sanity-check expectations encoded in `scripts/generate_dq_report.py`
  correspond to this exact dataset.

---

## Known limitations

- **Warehouse is ephemeral by design.** `warehouse.duckdb` is rebuilt fresh inside
  the container on every run and discarded on exit (deterministic, no stale state).
  It is not persisted to the host; durable evidence is the host-visible
  `reports/DATA_QUALITY_REPORT.md` plus the table-count summary printed at the end
  of the run. (To inspect the DB interactively, run the steps in a shell inside the
  container.) This choice is deliberate — both dbt and the report script hardcode
  the warehouse at the project root, so a named volume can't cleanly hold just that
  file without shadowing the app.
- **No embeddings/vectors are produced** — the AI layer emits the text + metadata
  artifact; embedding generation and the vector store are the next step.
- **No incremental processing yet** — the build is a full rebuild each run. For the
  stated growth (~10M → ~500M rows) see [`SCALABILITY_REVIEW.md`](SCALABILITY_REVIEW.md)
  (partitioning, incremental models, pushdown, observability).
- **dbt schema tests run at `warn` severity**, so they report rather than fail the
  build; the reconciliation report is the gate that proves no rows were dropped.

---

## Deliverables

| Path | What it is |
|---|---|
| `models/staging/` | Raw faithful CSV loads (4 models) |
| `models/dq/` | Data-quality issue views + summary (5 models) |
| `models/quarantine/` | Quarantined-row tables with reason codes (4 models) |
| `models/marts/` | `dim_patient`, `dim_encounter`, `fact_claim` + schema tests |
| `models/ai/` | `patient_context`, `retrieval_documents` + schema tests |
| `scripts/generate_dq_report.py` | Generates the data-quality report (read-only) |
| `scripts/run_pipeline.sh` | End-to-end pipeline entrypoint |
| `Dockerfile`, `docker-compose.yml`, `requirements.txt`, `.dockerignore` | Containerization (this step) |
| `ROOT_CAUSE_ANALYSIS.md` | Symptoms → root causes, with measured evidence |
| `SCALABILITY_REVIEW.md` | Scaling to ~500M records |
| `docs/internal/CLIENT_UPDATE.md` | Client-facing summary |
| `reports/AI_READINESS_REVIEW.md` | AI/RAG design rationale (committed) |
| `reports/DATA_QUALITY_REPORT.md` | DQ reconciliation report (generated each run) |

---

## Generated reports

After `docker compose up --build` completes, check `./reports`:

- **`reports/DATA_QUALITY_REPORT.md`** — *generated every run* by
  `scripts/generate_dq_report.py`. Source row-count integrity check, issue totals
  by severity, per-source issue breakdown, and a sanity check of every issue count
  against expected profiling figures.
- **`reports/AI_READINESS_REVIEW.md`** — *committed documentation* explaining the
  AI-readiness design (kept alongside generated reports for convenience).
