# Data Quality Report

_Generated: 2026-06-10 18:49:16_

This report is produced by the dbt `dq_*` models. The pipeline **does not drop or fail on** dirty data -- every issue below is recorded as a row in an issue table while the underlying source records remain intact in staging.

## Source row counts (must be unchanged)

| staging_table | expected | actual | status |
| --- | --- | --- | --- |
| stg_patients | 5100 | 5100 | PASS |
| stg_encounters | 15200 | 15200 | PASS |
| stg_claims | 25000 | 25000 | PASS |
| stg_ai_documents | 8300 | 8300 | PASS |

## Issue totals

- **Total issue rows:** 43796
- critical: 24944
- high: 2113
- medium: 140
- low: 16599

## Issues by source table

### patients

| issue_type | severity | record_count |
| --- | --- | --- |
| missing_patient_id | critical | 50 |
| duplicate_patient_id | high | 148 |
| exact_duplicate_row | high | 99 |
| duplicate_email | medium | 100 |
| future_dob | medium | 40 |

### encounters

| issue_type | severity | record_count |
| --- | --- | --- |
| duplicate_encounter_id | high | 200 |
| exact_duplicate_row | high | 197 |
| orphan_patient_id | high | 120 |

### claims

| issue_type | severity | record_count |
| --- | --- | --- |
| patient_id_mismatch | critical | 24894 |
| broken_encounter_fk | high | 100 |
| negative_amount | high | 573 |

### ai_documents

| issue_type | severity | record_count |
| --- | --- | --- |
| duplicate_document_id | high | 300 |
| exact_duplicate_row | high | 300 |
| orphan_patient_id | high | 76 |
| duplicate_content | low | 8299 |
| empty_metadata | low | 8300 |

## Sanity check vs expected counts

| source_table | issue_type | severity | expected | actual | status |
| --- | --- | --- | --- | --- | --- |
| ai_documents | duplicate_content | low | 8299 | 8299 | PASS |
| ai_documents | duplicate_document_id | high | 300 | 300 | PASS |
| ai_documents | empty_metadata | low | 8300 | 8300 | PASS |
| ai_documents | exact_duplicate_row | high | 300 | 300 | PASS |
| ai_documents | missing_document_id | - | 0 | 0 | PASS |
| ai_documents | missing_patient_id | - | 0 | 0 | PASS |
| ai_documents | orphan_patient_id | high | 76 | 76 | PASS |
| claims | broken_encounter_fk | high | 100 | 100 | PASS |
| claims | broken_patient_fk | - | 0 | 0 | PASS |
| claims | duplicate_claim_id | - | 0 | 0 | PASS |
| claims | invalid_amount | - | 0 | 0 | PASS |
| claims | missing_claim_id | - | 0 | 0 | PASS |
| claims | missing_encounter_id | - | 0 | 0 | PASS |
| claims | missing_patient_id | - | 0 | 0 | PASS |
| claims | negative_amount | high | 573 | 573 | PASS |
| claims | patient_id_mismatch | critical | 24894 | 24894 | PASS |
| encounters | duplicate_encounter_id | high | 200 | 200 | PASS |
| encounters | exact_duplicate_row | high | 197 | 197 | PASS |
| encounters | future_encounter_date | - | 0 | 0 | PASS |
| encounters | invalid_encounter_date | - | 0 | 0 | PASS |
| encounters | missing_encounter_id | - | 0 | 0 | PASS |
| encounters | missing_patient_id | - | 0 | 0 | PASS |
| encounters | orphan_patient_id | high | 120 | 120 | PASS |
| patients | duplicate_email | medium | 100 | 100 | PASS |
| patients | duplicate_patient_id | high | 148 | 148 | PASS |
| patients | exact_duplicate_row | high | 99 | 99 | PASS |
| patients | future_dob | medium | 40 | 40 | PASS |
| patients | invalid_dob | - | 0 | 0 | PASS |
| patients | missing_patient_id | critical | 50 | 50 | PASS |

## Result

**ALL CHECKS PASS**
