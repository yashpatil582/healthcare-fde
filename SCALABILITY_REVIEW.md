# Scalability Review — 10M → 500M Records

**Premise:** the current datasets represent ~10M records; the customer expects growth to ~500M (≈50×). The pipeline patterns proven on the sample — faithful load with no silent drops, DQ detection, quarantine, *dedup-before-join*, and flag-don't-drop reconciliation — must continue to hold at 50× without hitting single-node limits or runaway cost. This document covers architecture and tradeoffs only; no code.

**Current baseline:** dbt + DuckDB, single-node, full rebuilds. Excellent for development and for the ~10M tier — fast, zero-infrastructure, fully reproducible. It is the *right* starting point and the wrong ending point: a single node runs out of memory and wall-clock at 500M, and full nightly rebuilds stop being affordable. The sections below describe the staged evolution.

---

## 1. Storage Strategy

- **Move from one DuckDB file to columnar files (Parquet) on object storage** (S3 / GCS / ADLS), managed by an **open table format — Apache Iceberg or Delta Lake**.
- **Why columnar:** the workload is analytical — scans, aggregations, and joins touching a handful of columns. Columnar layout plus compression (Zstd/Snappy) cuts I/O by an order of magnitude versus row storage, which is where most of the cost lives at 500M.
- **Why a table format over raw Parquet:** ACID writes, **schema evolution** (new systems keep onboarding with varying columns), **time-travel** (audit and reproducibility — important in a healthcare/financial context), and automatic file/partition management.
- **File sizing:** target 128 MB–1 GB files and compact regularly. The DQ/quarantine outputs naturally produce many small files; left unmanaged, the *small-files problem* becomes a dominant cost.
- **Separate storage from compute:** store once, query with whatever engine fits (Spark, Trino, a cloud warehouse). Avoids lock-in and lets compute scale independently of data volume.
- **Tradeoff:** object storage + table format adds real operational complexity. It is overkill at 10M and necessary at 500M — which is exactly why the migration is staged rather than adopted up front.

---

## 2. Partitioning Strategy

- **Partition the fact tables by a date grain** (claim/encounter month). The vast majority of analytic queries are time-bounded, so partition pruning lets the engine skip most of the data.
- **Secondary partition/cluster by source system.** Data arrives per onboarded system; this enables per-source reprocessing and isolates a bad extract to one partition set.
- **Don't over-partition.** Daily partitions at 500M risk fragmenting into millions of tiny files (metadata + small-files overhead). Month-level is the reasonable balance; revisit only if a partition grows too large.
- **Skew watch — this is specific to our data.** The synthetic `UNKNOWN` dimension members and sentinel keys (e.g. `P99999`) concentrate many facts onto a single key. At scale that creates partition and join skew. Mitigate by salting the sentinel keys or isolating them into their own small partition.
- **Tradeoff:** the partition key locks in performance for the dominant access pattern (time) and penalizes others (e.g. patient-centric scans). Chosen deliberately, because time-bounded reporting is the dominant pattern.

---

## 3. Data Lake / Lakehouse Design

A **medallion architecture** that mirrors the layers already built, now on a lakehouse:

- **Bronze (raw):** faithful ingest with no drops — today's all-text staging, now landed as partitioned Parquet/Iceberg per source + load date. Supports replay and per-source troubleshooting.
- **Silver (validated):** DQ detection, quarantine, and conformed keys — the Step 2/3 logic, materialized incrementally.
- **Gold (marts + AI):** `dim_patient`, `dim_encounter`, `fact_claim`, and the `patient_context` / `retrieval_documents` layer.

- **Schema evolution** handled by the table format, so a newly onboarded system with extra columns extends bronze rather than breaking the pipeline.
- **Tradeoff:** more layers mean more storage and orchestration, but each layer is independently auditable and reprocessable — which is precisely what keeps the "nothing silently dropped / everything reconciles to source" guarantee intact at 50× volume.

---

## 4. dbt Scaling Considerations

- **Swap the adapter, keep the logic.** `dbt-duckdb` (single-node) → `dbt-databricks` / `dbt-snowflake` / `dbt-bigquery` / `dbt-spark`. The SQL models port largely unchanged; compute scales out horizontally. This is the single biggest lever and the reason the dbt structure was chosen.
- **Incremental models — mandatory at 500M.** The current full rebuild does not scale. Convert facts and marts to incremental (`merge` or `insert_overwrite` by partition), keyed on natural keys + a load watermark, so each run processes only new/changed partitions instead of the full history.
- **Materialization discipline:** keep DQ/quarantine partition-scoped; don't recompute all history nightly.
- **Selective execution:** `state:modified` / slim CI to run only changed models; partition-bounded vars for controlled backfills.
- **Tests at scale:** run the 29 DQ checks as partition-scoped or sampled monitors rather than full-table every run; reserve full PK/relationship tests for the incremental partition. This controls test cost while preserving coverage.
- **Tradeoff:** incremental processing introduces real complexity — late-arriving data, restatements, idempotency — versus the simplicity of a full rebuild. Unavoidable at this scale; the watermark + merge keys must be chosen carefully.

---

## 5. Spark Optimization Opportunities

- **Where Spark earns its place:** the heavy dedup + multi-table joins at 500M — the `claim → encounter` join is the cost center.
- **Dedup-before-join becomes critical.** The fan-out fix already used in the marts (one row per `encounter_id` before joining) is a *correctness* fix at 10M and a *survival* fix at 500M: an un-deduped join on duplicate `encounter_id`s explodes shuffle volume. Pre-aggregate to one row per key first.
- **Broadcast the dimensions.** `dim_patient`/`dim_encounter` are small relative to the fact; broadcast joins avoid shuffling the large fact table across the cluster.
- **Minimize shuffle:** partition/bucket on join keys; enable **Adaptive Query Execution (AQE)** for runtime skew-join handling.
- **Handle the sentinel skew:** the `UNKNOWN`/`P99999` keys concentrate rows — use AQE skew-join or key salting.
- **Pushdown:** predicate and partition pushdown from the columnar store, plus column pruning (read only needed columns).
- **Tradeoff:** Spark adds cluster operations and cost. For many of these transforms a serverless warehouse (Snowflake / BigQuery / Databricks SQL) delivers comparable scale with far less operational burden — reserve Spark for genuinely custom or very large processing.

---

## 6. Monitoring and Observability

- **Reconciliation as a first-class metric.** Track source-vs-mart row counts every run (the "counts must reconcile" invariant) and alert on drift. This is what stops the original "dashboards don't match / counts fluctuate" symptom from ever returning silently.
- **DQ metrics as time series.** Persist the 29 check counts per run; alert on spikes — a jump in orphans or duplicates is an early signal of a bad upstream extract.
- **Quarantine-volume alerting.** A sudden rise in quarantined rows means an upstream problem; catch it before it reaches dashboards.
- **Freshness & volume:** per-source landing freshness and row-count anomaly detection.
- **Runtime & cost per model:** track per-model runtime/cost to catch regressions early — this is exactly how you'd have caught the 45-min → 4-hr slowdown before users felt it.
- **Lineage:** column-level lineage (dbt docs / data catalog) so any issue traces back to its source system and column.
- **Tradeoff:** observability infrastructure carries a cost, but at 500M it is far cheaper than undetected data corruption reaching clinical or financial decisions.

---

## Summary of Key Tradeoffs

| Dimension | 10M (today) | 500M (target) | Why the shift |
|---|---|---|---|
| Storage | Single DuckDB file | Columnar + Iceberg/Delta on object store | I/O cost, schema evolution, audit |
| Compute | Single node | Distributed warehouse / Spark | Memory + wall-clock limits |
| Processing | Full rebuild | Incremental by partition | Affordability of nightly runs |
| Joins | Dedup-before-join (correctness) | Same + broadcast + skew handling (survival) | Shuffle explosion at scale |
| Tests | Full-table, every run | Partition-scoped / sampled monitors | Test cost control |
| Observability | Verify counts manually | Reconciliation + DQ time series + alerts | Detect drift before it lands |

**The through-line:** the principles proven at 10M — faithful load, dedup-before-join, flag-don't-drop, reconcile-to-source — don't change at 500M. What changes is the *substrate* (columnar lakehouse, distributed compute, incremental processing) and the *vigilance* (observability that makes reconciliation continuous rather than a one-time fix).
