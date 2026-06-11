-- Raw load of claims.csv. Every column read as VARCHAR so no row is rejected
-- by type detection (negative amounts, broken foreign keys, etc.).
-- Casting/cleaning happens in later layers, not here.
select *
from read_csv_auto(
    '{{ var("data_path") }}/claims.csv',
    header = true,
    all_varchar = true
)
