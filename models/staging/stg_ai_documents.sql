-- Raw load of ai_documents.csv. Every column read as VARCHAR so no row is rejected
-- by type detection (free-text content, JSON metadata, etc.).
-- Casting/cleaning happens in later layers, not here.
select *
from read_csv_auto(
    '{{ var("data_path") }}/ai_documents.csv',
    header = true,
    all_varchar = true
)
