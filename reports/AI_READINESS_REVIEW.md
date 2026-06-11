# AI Readiness Review

_Generated: 2026-06-10_

This document accompanies the `models/ai/` layer (`patient_context`, `retrieval_documents`). It explains
why the **source `ai_documents` table is unusable for retrieval-augmented generation (RAG)**, and documents
the chunking, metadata, retrieval, and hallucination-mitigation strategy of the replacement artifacts built
from the clean marts.

---

## 1. Why the source `ai_documents` fails for RAG

The pipeline ingested 8,300 `ai_documents` rows and the `dq_document_issues` model flagged the following
(all reconciled in `DATA_QUALITY_REPORT.md`):

| issue_type | severity | record_count | share of 8,300 |
| --- | --- | --- | --- |
| duplicate_content | low | 8,299 | ~100% |
| empty_metadata | low | 8,300 | 100% |
| duplicate_document_id | high | 300 | — |
| exact_duplicate_row | high | 300 | — |
| orphan_patient_id | high | 76 | — |

Two of these are fatal for RAG:

**Identical content.** Every data row carries the same string — `"Patient follow-up note with clinical
observations."` (8,299 duplicates; effectively **one** unique document across the whole table). RAG works by
embedding each document into a vector and retrieving the documents whose vectors are nearest the question.
When the text is identical, the embeddings are identical, so **every document occupies the same point in
vector space**. Retrieval cannot rank or discriminate between patients — it returns an arbitrary row whose
content is the same generic sentence for everyone. The model is then asked to make a patient-specific
recommendation from a document that contains no patient-specific facts.

**Empty metadata.** 100% of rows have `metadata = '{}'`. With no metadata there is nothing to **filter** on
(specialty, date range, patient), nothing to **ground** an answer in, and nothing to **cite**. The retriever
cannot pre-narrow candidates and the generator cannot attribute claims to a record.

**This is the direct cause of the "AI recommendations are inaccurate" symptom.** The model is not
hallucinating from a bad prompt — it is being handed retrieved context that is (a) the same generic note for
every patient and (b) stripped of any structured anchor. Garbage retrieval in, inaccurate recommendation out.
No amount of prompt tuning fixes a corpus where all documents are indistinguishable.

**Decision: do not salvage `ai_documents`.** There is no signal to recover — the content is one repeated
sentence and the metadata is empty. Instead we **synthesize correct retrieval documents from the clean marts**
(`dim_patient`, `dim_encounter`, `fact_claim`), where every fact is real, keyed, deduplicated, and
flag-traceable. The 300 duplicate-id / 76-orphan rows are moot once we re-derive documents from the marts.

---

## 2. Chunking strategy — one document per patient

**Chunk granularity = patient** (`grain = patient_id`). `retrieval_documents` holds exactly one document per
real patient (4,951 documents — the 4,952-row `dim_patient` minus the synthetic `UNKNOWN` member).

Rationale:

- **The patient is the natural retrieval unit** for this use case (patient-level Q&A and recommendations).
  A query like "summarize this patient's claims history" should retrieve exactly one self-contained document.
- **Each patient's full context is small** — demographics + a handful of encounters + a handful of claims —
  so an entire patient comfortably fits in one chunk with no information split across boundaries.
- **No cross-patient contamination.** One patient per document means a retrieved chunk never mixes two
  patients' facts, which is the failure mode that produces confidently wrong, cross-wired answers.
- **Stable, predictable IDs.** `doc_id = 'doc_' || patient_id` is deterministic and 1:1 with the patient, so
  re-embeds and citations are stable across rebuilds.
- **Clean metadata filtering.** A patient-grain document maps to a single, unambiguous metadata record
  (Section 3).

**Alternatives considered.** Finer grains — one document per *encounter* or per *claim* — would help if each
patient accumulated large, topically distinct notes (e.g. long clinical narratives) where a single chunk
would dilute relevance. For this dataset the per-patient aggregate is the right default; the encounter/claim
grains can be layered in later (an additional `retrieval_documents`-style model selecting from `dim_encounter`
/ `fact_claim`) without changing the patient-level layer.

---

## 3. Metadata strategy

Each document carries a populated JSON `metadata` struct (the direct fix for the source's empty `{}`):

| field | source | purpose |
| --- | --- | --- |
| `patient_id` | dim_patient | join key / citation anchor |
| `encounter_count` | dim_encounter agg | filter / ranking signal |
| `date_range` | min..max encounter_date | temporal filtering ("patients seen in 2024") |
| `specialties` | dim_encounter (JSON array) | categorical filtering ("Cardiology patients") |
| `claim_count` | fact_claim agg | filter / ranking signal |
| `total_amount` | sum(fact_claim.amount) | numeric filtering / cohorting |
| `has_dq_flags` | derived boolean | data-quality gating + transparency |
| `source` | constant | provenance — `marts:dim_patient+dim_encounter+fact_claim` |

Why these fields: they cover the dimensions a retriever realistically pre-filters on (who, when, what
specialty, how much, how active) plus **provenance** (`source` records that the document is marts-derived, not
from the broken `ai_documents`) and a **data-quality gate** (`has_dq_flags`). Storing `specialties` as a JSON
array (rather than a delimited string) lets a vector store apply array-contains filters directly.

---

## 4. Retrieval approach — embeddings + metadata filtering

A hybrid retriever:

1. **Embed `content`.** `retrieval_documents.content` is the embedding-ready natural-language summary.
   Generate one vector per document with a dedicated embedding model. **Anthropic does not provide a native
   embeddings endpoint** — pair Claude with a dedicated embedder (e.g. Voyage AI, which Anthropic recommends).
   Embedding generation is the **next** step; this build deliberately produces the text + metadata artifact
   and computes no vectors.
2. **Filter on metadata.** Use the JSON metadata to pre-narrow (or post-rank) candidates — by `specialties`,
   `date_range`, `total_amount`/`claim_count` thresholds, or `has_dq_flags` — before/around the vector search.
   This is exactly what the empty-`{}` source made impossible.
3. **Generate / answer with Claude.** Default to **`claude-opus-4-8`** for the answering model; use
   **`claude-sonnet-4-6`** for high-volume / cost-sensitive serving or **`claude-haiku-4-5`** for the fastest,
   cheapest path. Feed the retrieved documents as the only context.

Because content is now **unique per patient** (verified: 4,951 distinct content strings, versus the source's
single effective string) and metadata is **populated** (verified: 0 empty `{}`, down from 100%), embeddings
now separate patients in vector space and the retriever can both rank and filter.

---

## 5. Hallucination mitigation

The artifacts are built so that the generator can be tightly grounded:

- **Ground only in the marts-derived documents.** Every fact in `content` traces to `dim_patient`,
  `dim_encounter`, or `fact_claim` — clean, deduplicated, keyed marts — not to free-text notes. There is no
  unverified prose for the model to over-trust.
- **Cite record ids.** Every document exposes `patient_id` (and `doc_id`); answers should cite these so each
  claim is attributable back to a source record.
- **Surface data-quality flags.** `has_dq_flags` (and the in-text "Data-quality flags:" clause) expose
  `dob_quality_flag`, patient/encounter mismatches, and negative-amount claims. The model and the end user
  both see the caveats rather than being given laundered data — **4,920 of 4,951 patients carry at least one
  flag** (driven by the 24,894 claim patient/encounter mismatches in the source), so surfacing them is
  essential, not cosmetic.
- **Restrict the model to retrieved context.** Instruct the generator to answer only from the retrieved
  documents and to say "not in the record" rather than recalling from training data — the standard guard
  against confident fabrication.

---

## Verification summary

| check | result |
| --- | --- |
| `patient_context` row count | 4,951 (real patients; `UNKNOWN` excluded) |
| `retrieval_documents` rows / distinct patient_id / distinct doc_id | 4,951 / 4,951 / 4,951 |
| null or empty `content` | 0 |
| distinct `content` strings | 4,951 — **identical-content defect fixed** (source: 1) |
| empty `'{}'` metadata | 0 — **empty-metadata defect fixed** (source: 8,300) |
| patients carrying data-quality flags | 4,920 / 4,951 |
| dbt tests (PK uniqueness / not-null / FK relationships) | 9 PASS, 0 WARN, 0 ERROR |
