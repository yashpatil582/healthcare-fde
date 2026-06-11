-- Quarantine: truly unkeyable / fully-redundant patient rows.
-- Pure projection of dq_patient_issues, so this CANNOT drift from the DQ report:
--   * missing_patient_id (50, critical): blank/null patient_id -> cannot key into dim_patient.
--   * exact_duplicate_row (99, high):    the redundant copies that dim_patient collapses.
-- Grain-valid patients with quality issues (e.g. future_dob) are NOT quarantined -- they are
-- kept and flagged inside dim_patient.
-- => 50 + 99 = 149 rows.

select
    source_table,
    record_id,
    issue_type as quarantine_reason,
    severity,
    recommended_action
from {{ ref('dq_patient_issues') }}
where issue_type in ('missing_patient_id', 'exact_duplicate_row')
