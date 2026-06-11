-- Roll-up of every DQ issue across all source tables.
-- Grouped by source_table / issue_type / severity with a record count.

with all_issues as (
    select source_table, issue_type, severity from {{ ref('dq_patient_issues') }}
    union all
    select source_table, issue_type, severity from {{ ref('dq_encounter_issues') }}
    union all
    select source_table, issue_type, severity from {{ ref('dq_claim_issues') }}
    union all
    select source_table, issue_type, severity from {{ ref('dq_document_issues') }}
)

select
    source_table,
    issue_type,
    severity,
    count(*) as record_count
from all_issues
group by source_table, issue_type, severity
order by
    source_table,
    case severity
        when 'critical' then 1
        when 'high'     then 2
        when 'medium'   then 3
        else 4
    end,
    issue_type
