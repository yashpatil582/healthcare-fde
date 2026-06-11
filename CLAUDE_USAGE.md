# Claude Code Usage Report

## How I worked

I used Claude Code (Opus 4.8, plan mode) as the primary builder for the dbt + DuckDB pipeline, and treated it as a pair-engineer rather than an autopilot. I worked in **bounded, incremental steps** — raw staging, then the data-quality layer, then quarantine + clean marts, then the AI-readiness layer — and required the agent to **plan before editing** and **stop after each step** so I could review before moving on. Every plan was validated against the live `warehouse.duckdb` and **gate-checked against exact, pre-computed row counts** before I approved it. I used a separate Claude session for data profiling, root-cause analysis, and the written deliverables.

## Prompts used (examples)

The prompts that worked best were specific, bounded, and self-verifying — they stated the principle, the exact files, the disposition rules, and the expected counts so the agent could check its own work:

- **Staging:** "Load all 4 CSVs as VARCHAR via `read_csv_auto` so no row is rejected by type detection. Confirm staging tables hold 5100 / 15200 / 25000 / 8300. Stop before marts."
- **Data quality:** "Build a DQ layer that detects bad records without dropping any — report dirty data, don't fail the build. [per-table issue list with expected counts: 50 missing patient_id, 573 negative amounts, 24,894 claim/encounter patient mismatch, …]. Plan mode first."
- **Marts:** "Never silently drop a row, and every mart must reconcile to source counts. Grain-valid rows with issues stay in the mart and get flagged; broken FKs point to an `UNKNOWN` member. `fact_claim` = all 25,000, none dropped. Use the claim's own patient_id as canonical."

## Where Claude helped

- Scaffolding the dbt project and generating correct, conventional SQL quickly.
- **Validating every rule against the live database** and reproducing my expected counts — and catching subtle SQL traps I would otherwise have had to debug by hand:
  - `NOT EXISTS` instead of `NOT IN` for orphan checks (a `NULL` in a `NOT IN` set silently returns zero matches).
  - Deduplicating the encounter lookup via `MAX(patient_id)` *before* joining, so duplicate `encounter_id`s didn't fan out the join and inflate the mismatch count — keeping it at the true **24,894**.
  - Coalesce-wrapping string concatenation in DuckDB, where a bare `||` on a `NULL` nulls the whole string.
- Surfacing edge cases — e.g. one of the 40 future-DOB rows also has a blank `patient_id`, so it lands in quarantine rather than the dimension (39 flagged + 1 quarantined = 40, nothing lost).

## Where I modified or overrode Claude's output

- **Rejected an alternative `fact_claim` design.** One proposal was to canonicalize claims on the *encounter's* patient and exclude negative-amount and broken-FK claims from the fact. I rejected it: the claim's own `patient_id` is valid for 100% of claims while the encounter's patient is unresolvable for ~285, and excluding rows would have dropped `fact_claim` to 24,328 — breaking reconciliation with the 25,000 source claims, which is the exact symptom we were fixing. I kept all 25,000 and flagged the issues instead.
- **Corrected counts and scope.** I fixed a distinct-document count (374 → 372 once duplicate IDs were accounted for), tightened an underspecified empty model, and repeatedly redirected the agent to *stop* after each bounded step rather than overbuild.
- I did not take outputs on trust — I gate-checked counts against the live data and cross-checked the consequential modeling decisions before approving.

## Decisions I made independently

- **The guiding principle:** never silently drop a row, and make every curated table reconcile back to source counts. This drove the quarantine layer, the `UNKNOWN` dimension members, and the flag-don't-drop approach.
- **The canonical-patient grain** for `fact_claim` (the claim's own `patient_id`), with the encounter's patient retained for audit and the disagreement flagged — backed by the 24,894-of-24,900 mismatch finding.
- **Quarantine-vs-flag dispositions:** unkeyable rows (blank IDs, exact-duplicate copies) quarantined with reasons; recoverable quality issues (negative amounts, future DOBs, mismatches) flagged and retained so totals reconcile.
- **Architecture:** dbt + DuckDB with bounded plan-mode checkpoints; a dedicated `models/ai/` layer for RAG artifacts; and rebuilding the AI corpus from the clean marts rather than the unusable source `ai_documents`.
