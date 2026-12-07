-- Shared CSV loader. Run from repository root with psql.
CREATE TEMP TABLE event_import_stage (
    row_no integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organizer_id text, venue_id text, title text, description text,
    start_datetime text, end_datetime text, age_rating text
) ON COMMIT DROP;
\copy event_import_stage(organizer_id,venue_id,title,description,start_datetime,end_datetime,age_rating) FROM 'database/import/events.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
