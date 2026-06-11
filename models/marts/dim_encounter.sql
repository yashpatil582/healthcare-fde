-- dim_encounter: one row per encounter_id, plus a synthetic 'UNKNOWN' member.
-- Dedup uses MAX(patient_id) per encounter_id -- the SAME rule dq_claim_issues.enc_lookup uses to
-- produce the validated mismatch / broken-FK counts -- so fact_claim reconciles to the DQ report.
-- The 3 conflicting encounter_ids (E002477 / E006181 / E014216) resolve to P99999 under MAX().
-- Orphan patient_ids (raw-grain 120 rows) are KEPT, not dropped: patient_id -> 'UNKNOWN' member
-- + orphan_patient_flag.
-- => 15000 encounters + 1 'UNKNOWN' = 15001 rows.

with src as (
    select
        nullif(trim(encounter_id), '') as encounter_id,
        nullif(trim(patient_id), '')   as patient_id,
        encounter_date as raw_encounter_date,
        provider,
        specialty
    from {{ ref('stg_encounters') }}
    where nullif(trim(encounter_id), '') is not null
),

deduped as (
    -- one row per encounter_id; order by patient_id desc keeps MAX(patient_id) (matches enc_lookup)
    select * exclude (rn)
    from (
        select
            *,
            row_number() over (
                partition by encounter_id
                order by patient_id desc nulls last, raw_encounter_date, provider, specialty
            ) as rn
        from src
    )
    where rn = 1
),

valid_pid as (
    -- real patient members of dim_patient -> guarantees the patient_id relationship test holds
    select patient_id from {{ ref('dim_patient') }} where patient_id <> 'UNKNOWN'
),

resolved as (
    select
        d.encounter_id,
        d.patient_id as raw_patient_id,
        try_cast(d.raw_encounter_date as date) as encounter_date,
        d.provider,
        d.specialty,
        not (d.patient_id is not null
             and exists (select 1 from valid_pid v where v.patient_id = d.patient_id))
            as orphan_patient_flag
    from deduped d
)

select
    encounter_id,
    case when orphan_patient_flag then 'UNKNOWN' else raw_patient_id end as patient_id,
    encounter_date,
    provider,
    specialty,
    orphan_patient_flag
from resolved

union all

-- synthetic catch-all member so claims with a broken encounter link resolve instead of dropping
select
    'UNKNOWN' as encounter_id,
    'UNKNOWN' as patient_id,
    cast(null as date) as encounter_date,
    null      as provider,
    null      as specialty,
    false     as orphan_patient_flag
