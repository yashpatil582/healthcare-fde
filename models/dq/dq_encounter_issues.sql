-- Encounter-level data quality issues (detection only).
-- One row per (record, issue_type). No source rows are dropped.

with src as (
    select
        nullif(trim(encounter_id), '') as encounter_id,
        nullif(trim(patient_id), '')   as patient_id,
        encounter_id   as raw_encounter_id,
        patient_id     as raw_patient_id,
        encounter_date as raw_encounter_date,
        provider       as raw_provider,
        specialty      as raw_specialty
    from {{ ref('stg_encounters') }}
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
            partition by raw_encounter_id, raw_patient_id, raw_encounter_date, raw_provider, raw_specialty
            order by raw_encounter_id, raw_patient_id, raw_encounter_date
        ) as rn_exact,
        row_number() over (
            partition by encounter_id
            order by raw_patient_id, raw_encounter_date
        ) as rn_encounter_id
    from src
)

select encounter_id as record_id, 'exact_duplicate_row' as issue_type, 'high' as severity,
       'Row is an exact duplicate of another encounter row' as issue_description,
       'Deduplicate; keep a single canonical row' as recommended_action,
       'encounters' as source_table
from flagged
where rn_exact > 1

union all
select encounter_id, 'duplicate_encounter_id', 'high',
       'encounter_id appears on more than one row',
       'Resolve to one record per encounter_id', 'encounters'
from flagged
where rn_encounter_id > 1

union all
select encounter_id, 'missing_encounter_id', 'critical',
       'encounter_id is null or empty',
       'Assign a valid encounter_id or quarantine the record', 'encounters'
from flagged
where encounter_id is null

union all
select encounter_id, 'missing_patient_id', 'critical',
       'patient_id is null or empty',
       'Attach the encounter to a valid patient', 'encounters'
from flagged
where patient_id is null

union all
select f.encounter_id, 'orphan_patient_id', 'high',
       'patient_id does not exist in patients',
       'Backfill the missing patient or correct the reference', 'encounters'
from flagged f
where f.patient_id is not null
  and not exists (select 1 from valid_pid v where v.pid = f.patient_id)

union all
select encounter_id, 'invalid_encounter_date', 'medium',
       'encounter_date is present but not a parseable timestamp',
       'Correct the encounter_date value', 'encounters'
from flagged
where nullif(trim(raw_encounter_date), '') is not null
  and try_cast(raw_encounter_date as timestamp) is null

union all
select encounter_id, 'future_encounter_date', 'low',
       'encounter_date is in the future',
       'Verify and correct the encounter_date', 'encounters'
from flagged
where try_cast(raw_encounter_date as date) > current_date
