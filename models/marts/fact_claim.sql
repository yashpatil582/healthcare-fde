-- fact_claim: grain = claim_id, ALL 25,000 source rows preserved (none dropped) -> reconciles to source.
--
-- patient_id: the CLAIM'S OWN patient_id is canonical for claim-level analytics. It is always valid
--   (broken_patient_fk = 0), so it always resolves to a real dim_patient member.
-- encounter_patient_id + patient_id_mismatch_flag: claim.patient_id disagrees with the referenced
--   encounter's patient in 24,894 / 24,900 resolvable cases. We surface the encounter's patient (raw,
--   via the SAME MAX(patient_id) enc_lookup as dq_claim_issues) and FLAG the mismatch so it is visible,
--   not hidden. The flag is computed against the RAW encounter patient -- NOT dim_encounter's
--   UNKNOWN-remapped value -- so the count matches the DQ report exactly.
-- encounter_id: the 100 broken FKs are remapped to the 'UNKNOWN' dim_encounter member (not dropped).
-- amount: the 573 negatives are KEPT (is_negative_amount flag) so claim totals reconcile.

with claims_src as (
    select
        nullif(trim(claim_id), '')     as claim_id,
        nullif(trim(patient_id), '')   as patient_id,
        nullif(trim(encounter_id), '') as encounter_id,
        amount as raw_amount,
        status
    from {{ ref('stg_claims') }}
),

enc_lookup as (
    -- one patient_id per encounter_id via MAX() -- identical to dq_claim_issues (prevents drift)
    select
        nullif(trim(encounter_id), '') as encounter_id,
        max(nullif(trim(patient_id), '')) as patient_id
    from {{ ref('stg_encounters') }}
    where nullif(trim(encounter_id), '') is not null
    group by nullif(trim(encounter_id), '')
)

select
    c.claim_id,
    c.patient_id,
    -- broken encounter FK (100) -> 'UNKNOWN' member; otherwise the real encounter_id
    case when c.encounter_id is not null and lk.patient_id is null
         then 'UNKNOWN' else c.encounter_id end as encounter_id,
    lk.patient_id as encounter_patient_id,
    (lk.patient_id is not null and c.patient_id <> lk.patient_id) as patient_id_mismatch_flag,
    coalesce(try_cast(c.raw_amount as double) < 0, false) as is_negative_amount,
    try_cast(c.raw_amount as double) as amount,
    c.status
from claims_src c
left join enc_lookup lk on lk.encounter_id = c.encounter_id
