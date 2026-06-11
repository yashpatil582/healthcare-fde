-- patient_context: one row per REAL patient (grain = patient_id), excludes the synthetic 'UNKNOWN'.
-- Built from the clean marts (dim_patient + dim_encounter + fact_claim) so every fact is real, keyed,
-- and flag-traceable. This is the grounded substrate for the RAG retrieval layer -- it replaces the
-- unusable source ai_documents (8299/8300 share ONE identical content string, 100% empty '{}' metadata).
--
-- Grain guard: each source is pre-aggregated to one-row-per-patient in its OWN CTE, then left-joined
-- onto dim_patient. Joining the raw fact/dim tables directly would fan out (encounters x claims) and
-- break the grain. All aggregates are coalesced so zero-activity patients are KEPT (not nulled out).
-- => exactly 4951 rows (4952 in dim_patient minus the 'UNKNOWN' member).

with patients as (
    select patient_id, name, gender, dob, dob_quality_flag
    from {{ ref('dim_patient') }}
    where patient_id <> 'UNKNOWN'
),

enc as (
    -- encounters per patient (drop the synthetic members; keep only real grains)
    select
        patient_id,
        count(*)                                                                              as encounter_count,
        min(encounter_date)                                                                   as first_encounter_date,
        max(encounter_date)                                                                   as last_encounter_date,
        array_agg(distinct specialty order by specialty) filter (where specialty is not null) as specialties,
        count(distinct provider)                                                              as provider_count,
        array_agg(distinct provider order by provider) filter (where provider is not null)    as providers
    from {{ ref('dim_encounter') }}
    where encounter_id <> 'UNKNOWN' and patient_id <> 'UNKNOWN'
    group by patient_id
),

claim_agg as (
    -- claim totals + dq-flag tallies per patient (the claim's own patient_id is always a real member)
    select
        patient_id,
        count(*)                                          as claim_count,
        sum(amount)                                       as total_amount,
        count(*) filter (where patient_id_mismatch_flag)  as mismatch_count,
        count(*) filter (where is_negative_amount)        as negative_count
    from {{ ref('fact_claim') }}
    where patient_id <> 'UNKNOWN'
    group by patient_id
),

claim_status as (
    -- per-(patient, status) counts; status values are not known at compile time, so roll up dynamically
    select patient_id, coalesce(status, 'unknown') as status, count(*) as n
    from {{ ref('fact_claim') }}
    where patient_id <> 'UNKNOWN'
    group by patient_id, coalesce(status, 'unknown')
),

status_rollup as (
    select
        patient_id,
        json_group_object(status, n)                          as status_breakdown_json,
        string_agg(status || ': ' || n, ', ' order by status) as status_breakdown_text
    from claim_status
    group by patient_id
),

joined as (
    select
        p.patient_id,
        p.name,
        p.gender,
        p.dob,
        p.dob_quality_flag,
        coalesce(e.encounter_count, 0)         as encounter_count,
        e.first_encounter_date,
        e.last_encounter_date,
        coalesce(e.specialties, []::varchar[]) as specialties,
        coalesce(e.provider_count, 0)          as provider_count,
        coalesce(e.providers, []::varchar[])   as providers,
        coalesce(c.claim_count, 0)             as claim_count,
        coalesce(c.total_amount, 0.0)          as total_amount,
        coalesce(c.mismatch_count, 0)          as mismatch_count,
        coalesce(c.negative_count, 0)          as negative_count,
        s.status_breakdown_json,
        s.status_breakdown_text
    from patients p
    left join enc e           on e.patient_id = p.patient_id
    left join claim_agg c     on c.patient_id = p.patient_id
    left join status_rollup s on s.patient_id = p.patient_id
)

select
    *,
    -- has_dq_flags: any data-quality caveat the RAG layer must surface to avoid misleading answers
    (dob_quality_flag is not null or mismatch_count > 0 or negative_count > 0) as has_dq_flags,
    -- date_range: compact textual span for metadata + summary; 'n/a' when the patient has no encounters
    coalesce(first_encounter_date::varchar, 'n/a') || '..' || coalesce(last_encounter_date::varchar, 'n/a') as date_range,
    -- summary: deterministic natural-language string to embed. Every nullable operand is coalesced and
    -- every numeric is cast to varchar, because '||' propagates NULL (one NULL nulls the whole string).
    'Patient ' || patient_id
        || ' (' || coalesce(name, 'name unknown')
        || ', gender ' || coalesce(gender, 'unknown')
        || ', DOB ' || coalesce(dob::varchar, 'unknown')
        || '). '
        || case when encounter_count > 0
                then encounter_count::varchar || ' encounter(s) from '
                     || coalesce(first_encounter_date::varchar, 'n/a') || ' to ' || coalesce(last_encounter_date::varchar, 'n/a')
                     || case when len(specialties) > 0 then ' across specialties: ' || array_to_string(specialties, '; ') else '' end
                     || '; seen by ' || provider_count::varchar || ' provider(s). '
                else 'No encounters recorded. '
           end
        || case when claim_count > 0
                then claim_count::varchar || ' claim(s) totaling $' || printf('%.2f', total_amount)
                     || coalesce(' (' || status_breakdown_text || ')', '') || '. '
                else 'No claims recorded. '
           end
        || case when (dob_quality_flag is not null or mismatch_count > 0 or negative_count > 0)
                then 'Data-quality flags:'
                     || case when dob_quality_flag is not null then ' dob=' || dob_quality_flag || ';' else '' end
                     || case when mismatch_count > 0 then ' ' || mismatch_count::varchar || ' claim(s) with patient/encounter mismatch;' else '' end
                     || case when negative_count > 0 then ' ' || negative_count::varchar || ' negative-amount claim(s);' else '' end
                else 'No data-quality flags.'
           end
        as summary
from joined
