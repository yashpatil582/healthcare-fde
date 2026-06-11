-- Claim-level data quality issues (detection only).
-- One row per (record, issue_type). No source rows are dropped.
--
-- Referential checks use a DEDUPED encounter lookup (one row per encounter_id).
-- encounters contains duplicate encounter_ids; joining claims directly to the
-- raw table would fan out and inflate the mismatch count. The group-by collapses
-- each encounter_id to a single patient_id before the join.

with claims_src as (
    select
        nullif(trim(claim_id), '')     as claim_id,
        nullif(trim(patient_id), '')   as patient_id,
        nullif(trim(encounter_id), '') as encounter_id,
        amount as raw_amount
    from {{ ref('stg_claims') }}
),

valid_pid as (
    select distinct nullif(trim(patient_id), '') as pid
    from {{ ref('stg_patients') }}
    where nullif(trim(patient_id), '') is not null
),

enc_lookup as (
    select
        nullif(trim(encounter_id), '') as encounter_id,
        max(nullif(trim(patient_id), '')) as patient_id
    from {{ ref('stg_encounters') }}
    where nullif(trim(encounter_id), '') is not null
    group by nullif(trim(encounter_id), '')
),

resolved as (
    -- one-to-one left join (enc_lookup.encounter_id is unique) -> no fan-out
    select
        c.*,
        lk.patient_id as enc_patient_id
    from claims_src c
    left join enc_lookup lk on lk.encounter_id = c.encounter_id
),

flagged as (
    select
        *,
        row_number() over (
            partition by claim_id
            order by encounter_id, raw_amount
        ) as rn_claim_id
    from resolved
)

select claim_id as record_id, 'missing_claim_id' as issue_type, 'critical' as severity,
       'claim_id is null or empty' as issue_description,
       'Assign a valid claim_id or quarantine the record' as recommended_action,
       'claims' as source_table
from flagged
where claim_id is null

union all
select claim_id, 'duplicate_claim_id', 'high',
       'claim_id appears on more than one row',
       'Resolve to one record per claim_id', 'claims'
from flagged
where rn_claim_id > 1

union all
select claim_id, 'missing_patient_id', 'high',
       'patient_id is null or empty',
       'Attach the claim to a valid patient', 'claims'
from flagged
where patient_id is null

union all
select claim_id, 'missing_encounter_id', 'high',
       'encounter_id is null or empty',
       'Attach the claim to a valid encounter', 'claims'
from flagged
where encounter_id is null

union all
select f.claim_id, 'broken_patient_fk', 'critical',
       'patient_id does not exist in patients',
       'Backfill the missing patient or correct the reference', 'claims'
from flagged f
where f.patient_id is not null
  and not exists (select 1 from valid_pid v where v.pid = f.patient_id)

union all
select claim_id, 'broken_encounter_fk', 'high',
       'encounter_id does not exist in encounters',
       'Backfill the missing encounter or correct the reference', 'claims'
from flagged
where encounter_id is not null
  and enc_patient_id is null

union all
select claim_id, 'patient_id_mismatch', 'critical',
       'claim patient_id differs from the referenced encounter''s patient_id',
       'Reconcile the claim against its encounter; one side is wrong', 'claims'
from flagged
where enc_patient_id is not null
  and patient_id <> enc_patient_id

union all
select claim_id, 'negative_amount', 'high',
       'amount is negative',
       'Verify refund/adjustment vs data error; correct sign if wrong', 'claims'
from flagged
where try_cast(raw_amount as double) < 0

union all
select claim_id, 'invalid_amount', 'medium',
       'amount is present but not a parseable number',
       'Correct the amount value', 'claims'
from flagged
where nullif(trim(raw_amount), '') is not null
  and try_cast(raw_amount as double) is null
