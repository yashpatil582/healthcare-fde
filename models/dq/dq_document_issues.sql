-- AI document-level data quality issues (detection only).
-- One row per (record, issue_type). No source rows are dropped.

with src as (
    select
        nullif(trim(document_id), '') as document_id,
        nullif(trim(patient_id), '')  as patient_id,
        nullif(trim(content), '')     as content,
        document_id as raw_document_id,
        patient_id  as raw_patient_id,
        content     as raw_content,
        metadata    as raw_metadata
    from {{ ref('stg_ai_documents') }}
),

valid_pid as (
    select distinct nullif(trim(patient_id), '') as pid
    from {{ ref('stg_patients') }}
    where nullif(trim(patient_id), '') is not null
),

flagged as (
    select
        *,
        row_number() over (
            partition by raw_document_id, raw_patient_id, raw_content, raw_metadata
            order by raw_document_id, raw_patient_id
        ) as rn_exact,
        row_number() over (
            partition by document_id
            order by raw_patient_id, raw_content
        ) as rn_document_id,
        case when content is not null then
            row_number() over (
                partition by content
                order by raw_document_id
            )
        end as rn_content
    from src
)

select document_id as record_id, 'missing_document_id' as issue_type, 'critical' as severity,
       'document_id is null or empty' as issue_description,
       'Assign a valid document_id or quarantine the record' as recommended_action,
       'ai_documents' as source_table
from flagged
where document_id is null

union all
select document_id, 'duplicate_document_id', 'high',
       'document_id appears on more than one row',
       'Resolve to one record per document_id', 'ai_documents'
from flagged
where rn_document_id > 1

union all
select document_id, 'exact_duplicate_row', 'high',
       'Row is an exact duplicate of another document row',
       'Deduplicate; keep a single canonical row', 'ai_documents'
from flagged
where rn_exact > 1

union all
select document_id, 'missing_patient_id', 'high',
       'patient_id is null or empty',
       'Attach the document to a valid patient', 'ai_documents'
from flagged
where patient_id is null

union all
select f.document_id, 'orphan_patient_id', 'high',
       'patient_id does not exist in patients',
       'Backfill the missing patient or correct the reference', 'ai_documents'
from flagged f
where f.patient_id is not null
  and not exists (select 1 from valid_pid v where v.pid = f.patient_id)

union all
select document_id, 'empty_metadata', 'low',
       'metadata is null, empty, or an empty JSON object',
       'Populate metadata or confirm it is intentionally absent', 'ai_documents'
from flagged
where raw_metadata is null
   or trim(raw_metadata) in ('', '{}')

union all
select document_id, 'duplicate_content', 'low',
       'content is identical to another document',
       'Confirm documents are genuinely distinct; deduplicate placeholders', 'ai_documents'
from flagged
where rn_content > 1
