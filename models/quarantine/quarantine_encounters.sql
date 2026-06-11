-- Quarantine: the ~200 redundant encounter rows (duplicate encounter_id "extras").
-- Pure projection of dq_encounter_issues: take the 200 duplicate_encounter_id extras and label each
-- by whether that encounter_id is ALSO an exact-row duplicate:
--   * exact_duplicate_row    (197, high): byte-identical copies.
--   * duplicate_encounter_id (3,   high): same encounter_id, CONFLICTING attributes
--       (E002477 / E006181 / E014216 -> P99999 vs a real patient).
-- The left-join labelling reproduces the DQ report (197 + 3 = 200) without double-counting, and
-- cannot drift from it.

with dup_extras as (
    -- one row per duplicate-encounter_id extra (rn_encounter_id > 1) -> 200
    select record_id
    from {{ ref('dq_encounter_issues') }}
    where issue_type = 'duplicate_encounter_id'
),

exact_ids as (
    select distinct record_id
    from {{ ref('dq_encounter_issues') }}
    where issue_type = 'exact_duplicate_row'
)

select
    'encounters' as source_table,
    d.record_id,
    case when e.record_id is not null then 'exact_duplicate_row'
         else 'duplicate_encounter_id' end as quarantine_reason,
    'high' as severity,
    case when e.record_id is not null then 'Deduplicate; keep a single canonical row'
         else 'Resolve to one record per encounter_id; investigate conflicting attributes'
         end as recommended_action
from dup_extras d
left join exact_ids e on e.record_id = d.record_id
