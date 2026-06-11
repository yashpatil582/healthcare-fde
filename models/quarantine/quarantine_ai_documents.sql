-- Quarantine: duplicate + orphan AI-document rows. (AI work proper is Step 4 -- kept deliberately simple.)
-- Pure projection of dq_document_issues, so this cannot drift from the DQ report:
--   * duplicate_document_id (300, high): redundant copies. NOTE we take duplicate_document_id, NOT
--       exact_duplicate_row -- they are the SAME physical rows, so adding both would double-count.
--   * orphan_patient_id (76 rows / 74 distinct docs, high): patient_id absent from patients
--       (all the literal 'UNKNOWN'); 2 of these documents are also duplicates.
-- One document can carry both reasons -> 376 rows across ~372 distinct documents.

select
    source_table,
    record_id,
    issue_type as quarantine_reason,
    severity,
    recommended_action
from {{ ref('dq_document_issues') }}
where issue_type in ('duplicate_document_id', 'orphan_patient_id')
