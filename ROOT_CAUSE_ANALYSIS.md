# Root Cause Analysis — Healthcare Data Platform

**Prepared for:** Customer technical assessment & remediation
**Scope:** Source extracts from multiple onboarded healthcare systems — `patients` (5,100 rows), `encounters` (15,200), `claims` (25,000), `ai_documents` (8,300).
**Method:** Every figure below was measured directly against the source data and reconciled inside the dbt + DuckDB pipeline. No counts are estimated.

---

## 1. Executive Summary — Reported Symptoms Mapped to Root Causes

The four issues leadership reported are not four separate defects. They trace back to a small set of underlying causes in the source data and the way it was being loaded. The single most important finding: **the source systems enforce no consistency between a claim, the encounter it points to, and the patient** — a claim's own `patient_id` disagrees with its referenced encounter's `patient_id` in 24,894 of the 24,900 resolvable cases (only 6 agree).

| Reported symptom | Root cause | Evidence |
|---|---|---|
| Dashboard metrics don't match source; patient counts fluctuate | Duplicate keys and missing identifiers, combined with loads that silently dropped or inconsistently de-duplicated rows | 148 duplicate `patient_id`, 50 blank `patient_id`, 200 duplicate `encounter_id`, 300 duplicate `document_id` |
| AI-generated recommendations occasionally inaccurate | The document corpus carries no usable signal — every document is identical and has no metadata | 8,300 documents share **one** distinct `content` value; **100%** have empty `{}` metadata; 300 duplicate IDs; 76 reference non-existent patients |
| Nightly job grew from 45 min to 4+ hours | Join fan-out from duplicate keys and broken references, on tables that grew as systems were onboarded, with no de-duplication, partitioning, or incremental processing | 200 duplicate `encounter_id` (fan out claim→encounter joins), 100 + 120 + 76 broken/orphan references inflating join cardinality |
| Financial figures look wrong | No validation of business rules at load | 573 negative claim amounts loaded as-is |

---

## 2. Data Quality Issues

### Completeness
| Finding | Table | Count | Severity | Remediation |
|---|---|---|---|---|
| Blank/null `patient_id` | patients | 50 | **Critical** | Cannot be keyed — quarantined with reason `missing_patient_id`; never silently dropped |

### Uniqueness
| Finding | Table | Count | Severity | Remediation |
|---|---|---|---|---|
| Duplicate `patient_id` | patients | 148 (99 exact-row copies + 49 from the blank-ID group) | **High** | Collapse exact duplicates to one record; quarantine extras |
| Duplicate `encounter_id` | encounters | 200 (197 exact copies + 3 attribute-conflicts) | **High** | De-duplicate to one row per `encounter_id` |
| Duplicate `document_id` | ai_documents | 300 (all are exact-row copies) | **High** | Quarantine duplicate copies |
| Duplicate `email` | patients | 100 | Medium | Flag for review; not a primary key, so not blocking |

> Note on entity resolution: among real (non-blank) `patient_id`s, **0** rows are same-ID-with-conflicting-attributes. All real duplicates are exact copies, so de-duplication is unambiguous — there is no patient merge/survivorship problem to solve.

### Referential Integrity
| Finding | Direction | Count | Severity | Remediation |
|---|---|---|---|---|
| Orphan `patient_id` | encounters → patients | 120 | **High** | Keep the encounter; link to an explicit `UNKNOWN` patient member and flag |
| Broken `encounter_id` | claims → encounters | 100 | **High** | Keep the claim; link to an `UNKNOWN` encounter member |
| Orphan `patient_id` | ai_documents → patients | 76 (74 distinct docs) | Medium | Quarantine |
| Broken `patient_id` | claims → patients | 0 | — | Every claim's own `patient_id` is valid (basis for the modeling decision in §3) |

### Business Rules
| Finding | Table | Count | Severity | Remediation |
|---|---|---|---|---|
| Negative claim amount | claims | 573 | **High** | Keep the claim (so totals reconcile); flag `is_negative_amount` for downstream exclusion |
| Future date of birth (all literal `2099-01-01`) | patients | 40 | Medium | Keep the patient; null the DOB and flag `dob_quality_flag = 'future_dob'` |
| Invalid/unparseable dates | all | 0 | — | Checked and clean (DuckDB parses the timestamp format correctly) |

---

## 3. Data Modeling Issues

**3.1 Claim ↔ Encounter ↔ Patient relationship is incoherent — *Critical*.**
A claim carries its own `patient_id` *and* an `encounter_id`. For 24,894 of the 24,900 claims with a resolvable encounter, the claim's patient and the encounter's patient are **different people**; only 6 agree. This is the deepest cause of "dashboards don't match" and "patient counts fluctuate": any analytic that attributes claims to patients *via the encounter* produces a completely different result than one using the claim's own patient, and a further 185 claims point at encounters whose own patient is itself an orphan.

*Remediation (implemented):* `fact_claim` uses the **claim's own `patient_id` as canonical** — it is valid for 100% of claims, whereas the encounter's patient is unresolvable for ~285. The encounter's patient is retained as `encounter_patient_id` for audit, and `patient_id_mismatch_flag` makes the disagreement visible (24,894 flagged) instead of hidden. This decision is documented in the model itself.

**3.2 Redundant records inflate every aggregate — *High*.**
Exact-duplicate rows (99 patients, 197 encounters, 300 documents) mean any naive `COUNT`/`SUM` over the raw tables overstates reality, and the overstatement changes depending on whether a given job de-duplicated. Remediation: a single, deterministic de-duplication rule applied in one place, so counts are reproducible.

**3.3 No conformed dimensional model / missing dimensions — *High*.**
The source is four flat extracts with no clean keys, no dimensions, and no fact table — so every consumer re-implements joins and de-duplication differently (the direct cause of fluctuating numbers). Remediation: a star schema — `dim_patient`, `dim_encounter`, `fact_claim` — with explicit `UNKNOWN` members so facts with broken links are preserved, never dropped.

**3.4 Sentinel/placeholder values not handled — *Medium*.**
`2099-01-01` DOBs and the `P99999` patient used in conflicting encounters are placeholders that masquerade as real data. Remediation: detect and flag rather than treat as valid.

---

## 4. AI Readiness Issues

**4.1 The document corpus has no retrievable signal — *Critical* for the AI use case.**
All 8,300 documents contain the **same** single `content` string ("Patient follow-up note with clinical observations."). A retrieval system over this corpus returns identical, contentless chunks for every query — which is exactly why "AI recommendations appear inaccurate." There is nothing to ground an answer in.

**4.2 Metadata is entirely absent — *High*.**
100% of documents have empty `{}` metadata. Retrieval-augmented systems depend on metadata for filtering and grounding (patient, date, encounter, document type). With none, no targeted or filtered retrieval is possible.

**4.3 Duplicate and orphaned documents — *Medium*.**
300 duplicate document IDs and 76 documents tied to non-existent patients further degrade retrieval quality and corrupt any per-patient context assembly.

*Remediation:* do not rely on the source corpus. Generate a `patient_context` representation and `retrieval_documents` **from the clean marts**, carrying rich, structured metadata (patient, encounter span, specialties, claim summary, data-quality flags) and grounding every generated statement in reconciled facts. (Detailed in `AI_READINESS_REVIEW.md`.)

---

## 5. Performance Risks

**5.1 Join fan-out from duplicate keys — *High*; primary cause of the 45-min → 4-hr regression.**
Joining `claims` to `encounters` on `encounter_id` without first de-duplicating the 200 duplicate encounter IDs multiplies output rows for every affected claim. As each onboarded system added more duplicates and broken references, join cardinality grew super-linearly — runtimes degrade far faster than row counts. Remediation: a deduplicated one-row-per-`encounter_id` lookup before any join (already applied, and it is what makes the 24,894 figure stable rather than inflated).

**5.2 No incremental processing / full rebuilds — *High*.**
Re-processing all rows every night does not scale. Remediation: incremental models keyed on natural keys + load timestamps.

**5.3 No partitioning or pruning, growing dirty-data overhead — *Medium→High at scale*.**
At the stated growth from ~10M to ~500M records, full-table scans, all-`VARCHAR` parsing of dirty values, and unpartitioned joins become the dominant cost. Remediation is covered in `SCALABILITY_REVIEW.md` (partitioning, columnar storage, pushdown, observability).

---

## 6. Remediation Summary

| Layer | What it does | Status |
|---|---|---|
| Staging | Loads all four sources faithfully as text — **no row is ever dropped** by type detection | Implemented |
| Data-quality detection | 29 validated checks across completeness, uniqueness, referential integrity, and business rules, emitted as issue tables + a report | Implemented |
| Quarantine | Unkeyable/unusable rows isolated with reason codes — nothing is silently lost | Implemented |
| Marts | `dim_patient`, `dim_encounter`, `fact_claim` with deterministic de-duplication, quality flags, and `UNKNOWN` members so facts reconcile to source counts | Implemented |
| AI readiness | `patient_context` + `retrieval_documents` rebuilt from clean marts with real metadata | In progress |
| Scale & observability | Partitioning, incremental processing, monitoring | See `SCALABILITY_REVIEW.md` |

**Guiding principle throughout:** report and flag dirty data, never silently drop it, and make every curated table reconcile back to the source counts — directly addressing the "numbers don't match / counts fluctuate" symptoms at their root.
