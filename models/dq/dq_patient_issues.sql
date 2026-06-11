-- Patient-level data quality issues (detection only).
-- One row per (record, issue_type). No source rows are dropped and the build
-- never fails -- dirty data is reported here, not removed.
--
-- NOTE on the empty-id asymmetry (intentional, counter-intuitive):
--   * duplicate_patient_id INCLUDES blank/null ids -> the 50 blank rows form one
--     group contributing 49 "extra" rows (99 + 49 = 148).
--   * duplicate_email EXCLUDES blanks (a blank email is not a "duplicate email").

with src as (
    select
        -- cleaned keys for null/dup logic
        nullif(trim(patient_id), '') as patient_id,
        nullif(trim(email), '')      as email,
        -- raw columns preserved for exact-duplicate (byte-identical) detection
        patient_id as raw_patient_id,
        name       as raw_name,
        dob        as raw_dob,
        gender     as raw_gender,
        email      as raw_email
    from {{ ref('stg_patients') }}
),

flagged as (
    select
        *,
        -- exact duplicate full row: every column identical
        row_number() over (
            partition by raw_patient_id, raw_name, raw_dob, raw_gender, raw_email
            order by raw_patient_id, raw_name, raw_dob, raw_gender, raw_email
        ) as rn_exact,
        -- duplicate patient_id: nulls group together (blanks counted on purpose)
        row_number() over (
            partition by patient_id
            order by raw_name, raw_dob
        ) as rn_patient_id,
        -- duplicate email: only computed for non-blank emails
        case when email is not null then
            row_number() over (
                partition by email
                order by raw_name, raw_dob
            )
        end as rn_email
    from src
)

select patient_id as record_id, 'missing_patient_id' as issue_type, 'critical' as severity,
       'patient_id is null or empty' as issue_description,
       'Assign a valid patient_id or quarantine the record' as recommended_action,
       'patients' as source_table
from flagged
where patient_id is null

union all
select patient_id, 'exact_duplicate_row', 'high',
       'Row is an exact duplicate of another patient row',
       'Deduplicate; keep a single canonical row', 'patients'
from flagged
where rn_exact > 1

union all
select patient_id, 'duplicate_patient_id', 'high',
       'patient_id appears on more than one row',
       'Resolve to one record per patient_id; investigate id reuse', 'patients'
from flagged
where rn_patient_id > 1

union all
select patient_id, 'duplicate_email', 'medium',
       'email appears on more than one patient',
       'Confirm whether patients are distinct; merge or correct contact info', 'patients'
from flagged
where rn_email > 1

union all
select patient_id, 'invalid_dob', 'low',
       'dob is present but not a parseable timestamp',
       'Correct the dob value or flag as unknown', 'patients'
from flagged
where nullif(trim(raw_dob), '') is not null
  and try_cast(raw_dob as timestamp) is null

union all
select patient_id, 'future_dob', 'medium',
       'dob is in the future (e.g. placeholder 2099-01-01)',
       'Replace placeholder with the true date of birth', 'patients'
from flagged
where try_cast(raw_dob as date) > current_date
