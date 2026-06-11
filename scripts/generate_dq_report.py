#!/usr/bin/env python3
"""Generate reports/DATA_QUALITY_REPORT.md from the built DQ models.

Reads the DuckDB warehouse in READ-ONLY mode (never mutates it), summarises every
issue captured by the dq_* models, and checks the counts against the known
sanity-check numbers from raw profiling. Run AFTER `dbt build`.

Usage:
    python scripts/generate_dq_report.py
"""

from __future__ import annotations

from datetime import datetime
from pathlib import Path

import duckdb

PROJECT_ROOT = Path(__file__).resolve().parent.parent
DB_PATH = PROJECT_ROOT / "warehouse.duckdb"
REPORT_PATH = PROJECT_ROOT / "reports" / "DATA_QUALITY_REPORT.md"

# Expected staging row counts (must be unchanged -- DQ layer drops nothing).
EXPECTED_SOURCE_ROWS = {
    "stg_patients": 5100,
    "stg_encounters": 15200,
    "stg_claims": 25000,
    "stg_ai_documents": 8300,
}

# Expected issue counts from raw profiling. issue_types not present in the summary
# are treated as 0 (e.g. the "missing_*" rules that this dataset never triggers).
EXPECTED_ISSUE_COUNTS = {
    ("patients", "missing_patient_id"): 50,
    ("patients", "exact_duplicate_row"): 99,
    ("patients", "duplicate_patient_id"): 148,
    ("patients", "duplicate_email"): 100,
    ("patients", "invalid_dob"): 0,
    ("patients", "future_dob"): 40,
    ("encounters", "exact_duplicate_row"): 197,
    ("encounters", "duplicate_encounter_id"): 200,
    ("encounters", "missing_encounter_id"): 0,
    ("encounters", "missing_patient_id"): 0,
    ("encounters", "orphan_patient_id"): 120,
    ("encounters", "invalid_encounter_date"): 0,
    ("encounters", "future_encounter_date"): 0,
    ("claims", "missing_claim_id"): 0,
    ("claims", "duplicate_claim_id"): 0,
    ("claims", "missing_patient_id"): 0,
    ("claims", "missing_encounter_id"): 0,
    ("claims", "broken_patient_fk"): 0,
    ("claims", "broken_encounter_fk"): 100,
    ("claims", "patient_id_mismatch"): 24894,
    ("claims", "negative_amount"): 573,
    ("claims", "invalid_amount"): 0,
    ("ai_documents", "missing_document_id"): 0,
    ("ai_documents", "duplicate_document_id"): 300,
    ("ai_documents", "exact_duplicate_row"): 300,
    ("ai_documents", "missing_patient_id"): 0,
    ("ai_documents", "orphan_patient_id"): 76,
    ("ai_documents", "empty_metadata"): 8300,
    ("ai_documents", "duplicate_content"): 8299,
}

SEVERITY_ORDER = {"critical": 1, "high": 2, "medium": 3, "low": 4}


def fetch(con: duckdb.DuckDBPyConnection):
    """Pull the per-issue summary and source row counts from the warehouse."""
    summary = con.execute(
        """
        select source_table, issue_type, severity, record_count
        from dq_summary_by_issue
        """
    ).fetchall()

    source_rows = {}
    for table in EXPECTED_SOURCE_ROWS:
        source_rows[table] = con.execute(f"select count(*) from {table}").fetchone()[0]

    return summary, source_rows


def md_table(headers, rows) -> str:
    out = ["| " + " | ".join(headers) + " |",
           "| " + " | ".join("---" for _ in headers) + " |"]
    for row in rows:
        out.append("| " + " | ".join(str(c) for c in row) + " |")
    return "\n".join(out)


def build_report(summary, source_rows) -> tuple[str, bool]:
    actual = {(s, i): c for (s, i, sev, c) in summary}
    severity_for = {(s, i): sev for (s, i, sev, c) in summary}

    total_issues = sum(c for (_, _, _, c) in summary)
    by_severity: dict[str, int] = {}
    for (_, _, sev, c) in summary:
        by_severity[sev] = by_severity.get(sev, 0) + c

    lines: list[str] = []
    lines.append("# Data Quality Report")
    lines.append("")
    lines.append(f"_Generated: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}_")
    lines.append("")
    lines.append(
        "This report is produced by the dbt `dq_*` models. The pipeline **does not "
        "drop or fail on** dirty data -- every issue below is recorded as a row in an "
        "issue table while the underlying source records remain intact in staging."
    )
    lines.append("")

    # --- Source integrity (no rows dropped) ---
    lines.append("## Source row counts (must be unchanged)")
    lines.append("")
    src_rows = []
    all_src_ok = True
    for table, expected in EXPECTED_SOURCE_ROWS.items():
        got = source_rows.get(table, 0)
        ok = got == expected
        all_src_ok = all_src_ok and ok
        src_rows.append([table, expected, got, "PASS" if ok else "FAIL"])
    lines.append(md_table(["staging_table", "expected", "actual", "status"], src_rows))
    lines.append("")

    # --- Overall issue totals ---
    lines.append("## Issue totals")
    lines.append("")
    lines.append(f"- **Total issue rows:** {total_issues}")
    for sev in sorted(by_severity, key=lambda s: SEVERITY_ORDER.get(s, 99)):
        lines.append(f"- {sev}: {by_severity[sev]}")
    lines.append("")

    # --- Per-source breakdown ---
    lines.append("## Issues by source table")
    lines.append("")
    for source in ["patients", "encounters", "claims", "ai_documents"]:
        rows = [
            (i, sev, c)
            for (s, i, sev, c) in summary
            if s == source
        ]
        rows.sort(key=lambda r: (SEVERITY_ORDER.get(r[1], 99), r[0]))
        lines.append(f"### {source}")
        lines.append("")
        if rows:
            lines.append(md_table(["issue_type", "severity", "record_count"], rows))
        else:
            lines.append("_No issues detected._")
        lines.append("")

    # --- Sanity-check comparison ---
    lines.append("## Sanity check vs expected counts")
    lines.append("")
    check_rows = []
    all_checks_ok = True
    for (source, issue), expected in EXPECTED_ISSUE_COUNTS.items():
        got = actual.get((source, issue), 0)
        ok = got == expected
        all_checks_ok = all_checks_ok and ok
        check_rows.append(
            [source, issue, severity_for.get((source, issue), "-"), expected, got,
             "PASS" if ok else "FAIL"]
        )
    check_rows.sort(key=lambda r: (r[0], r[1]))
    lines.append(
        md_table(
            ["source_table", "issue_type", "severity", "expected", "actual", "status"],
            check_rows,
        )
    )
    lines.append("")

    overall_ok = all_src_ok and all_checks_ok
    lines.append("## Result")
    lines.append("")
    lines.append(
        f"**{'ALL CHECKS PASS' if overall_ok else 'CHECKS FAILED -- see FAIL rows above'}**"
    )
    lines.append("")

    return "\n".join(lines), overall_ok


def main() -> int:
    if not DB_PATH.exists():
        raise SystemExit(f"warehouse not found at {DB_PATH} -- run `dbt build` first")

    con = duckdb.connect(str(DB_PATH), read_only=True)
    try:
        summary, source_rows = fetch(con)
    finally:
        con.close()

    report, ok = build_report(summary, source_rows)

    REPORT_PATH.parent.mkdir(parents=True, exist_ok=True)
    REPORT_PATH.write_text(report)

    print(f"Wrote {REPORT_PATH}")
    print("All checks PASS" if ok else "Some checks FAILED -- see report")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
