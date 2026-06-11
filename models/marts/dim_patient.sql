-- dim_patient: one row per real patient_id, plus a synthetic 'UNKNOWN' member.
-- Disposition (mirrors the DQ report; never silently drops a grain-valid patient):
--   * 50 blank patient_ids  -> EXCLUDED (captured in quarantine_patients).
--   * 99 exact-row dups      -> COLLAPSED to one canonical row per patient_id (0 id-conflicts, so
--                               de-duping on patient_id == de-duping on the full row).
--   * 40 future DOBs (2099)  -> KEPT; dob set to null + dob_quality_flag = 'future_dob'.
-- => 4951 real patients + 1 'UNKNOWN' = 4952 rows.

with src as (
    select
        nullif(trim(patient_id), '') as patient_id,
        name,
        gender,
        email,
        dob as raw_dob
    from {{ ref('stg_patients') }}
    where nullif(trim(patient_id), '') is not null   -- drop the 50 blanks (quarantined)
),

deduped as (
    -- collapse exact duplicates to one deterministic canonical row per patient_id
    select * exclude (rn)
    from (
        select
            *,
            row_number() over (
                partition by patient_id
                order by name, raw_dob, gender, email
            ) as rn
        from src
    )
    where rn = 1
),

typed as (
    select
        patient_id,
        name,
        gender,
        email,
        -- future DOB (placeholder 2099-01-01) -> null value, but KEEP the patient and flag it
        case when try_cast(raw_dob as date) > current_date then null
             else try_cast(raw_dob as date) end as dob,
        case when try_cast(raw_dob as date) > current_date then 'future_dob'
             else null end as dob_quality_flag
    from deduped
)

select patient_id, name, gender, email, dob, dob_quality_flag
from typed

union all

-- synthetic catch-all member so facts with a broken patient link resolve instead of dropping
select
    'UNKNOWN' as patient_id,
    null      as name,
    null      as gender,
    null      as email,
    cast(null as date) as dob,
    null      as dob_quality_flag
