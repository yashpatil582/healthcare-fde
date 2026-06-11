-- retrieval_documents: RAG-ready documents, one per REAL patient (grain = patient_id => 4951 rows).
-- Derived 1:1 from patient_context (no joins, so the 4951 grain is preserved). This is the fix for the
-- source ai_documents' two fatal RAG defects:
--   (1) content is now UNIQUE per patient -- the source shared ONE identical string across 8299/8300 rows,
--       collapsing every embedding to ~one vector so retrieval could not discriminate between patients;
--   (2) metadata is a POPULATED JSON struct -- the source was 100% empty '{}', so no filtering/grounding.
-- Chunk granularity = patient: the natural retrieval unit for patient-level Q&A / recommendations.
-- No embeddings are computed here -- 'content' is the embedding-ready text; embedding is the next step.

select
    'doc_' || patient_id as doc_id,
    patient_id,
    summary              as content,
    to_json(struct_pack(
        patient_id      := patient_id,
        encounter_count := encounter_count,
        date_range      := date_range,
        specialties     := specialties,        -- LIST -> renders as a JSON array (supports metadata filtering)
        claim_count     := claim_count,
        total_amount    := total_amount,
        has_dq_flags    := has_dq_flags,
        source          := 'marts:dim_patient+dim_encounter+fact_claim'
    )) as metadata
from {{ ref('patient_context') }}
