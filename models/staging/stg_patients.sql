-- Raw load of patients.csv. Every column read as VARCHAR so no row is rejected
-- by type detection (empty patient_id, timestamp-style dob, etc.).
-- Casting/cleaning happens in later layers, not here.
select *
from read_csv_auto(
    '{{ var("data_path") }}/patients.csv',
    header = true,
    all_varchar = true
)
