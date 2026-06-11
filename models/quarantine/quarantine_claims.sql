-- Quarantine: NONE -- returns 0 rows by design (model exists for symmetry with the other quarantines).
--
-- Every claim has a valid claim_id (the grain) and a valid patient_id (broken_patient_fk = 0), so no
-- claim is unkeyable. Claim quality issues are KEPT and FLAGGED in fact_claim instead of quarantined,
-- so claim totals reconcile exactly to source (25,000):
--   * negative amount (573)        -> is_negative_amount flag (amount preserved, sign intact)
--   * broken encounter_fk (100)    -> encounter_id remapped to the 'UNKNOWN' dim_encounter member
--   * patient_id_mismatch (24,894) -> patient_id_mismatch_flag (claim's own patient_id kept canonical)

select
    cast(null as varchar) as source_table,
    cast(null as varchar) as record_id,
    cast(null as varchar) as quarantine_reason,
    cast(null as varchar) as severity,
    cast(null as varchar) as recommended_action
limit 0
