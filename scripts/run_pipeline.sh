#!/usr/bin/env bash
#
# End-to-end pipeline entrypoint for the healthcare FDE project.
#
# Runs, in order:
#   1. dbt debug   — validate the profile / DuckDB connection
#   2. dbt build   — build all layers (staging -> dq -> quarantine -> marts -> ai)
#                    and run the schema tests
#   3. generate_dq_report.py — write reports/DATA_QUALITY_REPORT.md
#   4. verify      — confirm the key warehouse outputs exist and print a summary
#
# `set -euo pipefail` makes the script exit non-zero if any step fails.
set -euo pipefail

echo "=================================================================="
echo " Healthcare FDE pipeline"
echo "=================================================================="

echo ""
echo ">> [1/4] dbt debug — validating profile & DuckDB connection"
dbt debug

echo ""
echo ">> [2/4] dbt build — building all models and running tests"
dbt build

echo ""
echo ">> [3/4] generating data quality report"
python scripts/generate_dq_report.py

echo ""
echo ">> [4/4] verifying key warehouse outputs"
# Read-only check that the five headline tables built. Exits non-zero if any
# is missing. This only reports — it never mutates the warehouse or any model.
python - <<'PY'
import sys
import duckdb

REQUIRED = [
    "dim_patient",
    "dim_encounter",
    "fact_claim",
    "patient_context",
    "retrieval_documents",
]

con = duckdb.connect("warehouse.duckdb", read_only=True)
missing = []
print("Key warehouse outputs:")
for table in REQUIRED:
    try:
        n = con.execute(f"select count(*) from {table}").fetchone()[0]
        print(f"  - {table:<22} {n:>8,} rows")
    except Exception:
        missing.append(table)
        print(f"  - {table:<22} MISSING")
con.close()

if missing:
    print(f"ERROR: missing expected tables: {', '.join(missing)}", file=sys.stderr)
    sys.exit(1)
PY

echo ""
echo "=================================================================="
echo " Pipeline complete."
echo "   warehouse : /app/warehouse.duckdb (in-container, rebuilt each run)"
echo "   marts     : dim_patient, dim_encounter, fact_claim"
echo "   ai layer  : patient_context, retrieval_documents"
echo "   reports   : reports/DATA_QUALITY_REPORT.md (visible on host ./reports)"
echo "=================================================================="
