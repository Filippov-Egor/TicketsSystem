\set ON_ERROR_STOP on
\encoding UTF8
BEGIN;
\ir load_stage.sql
SELECT import_event_batch('database/import/events.csv',
    COALESCE(jsonb_agg(to_jsonb(s) - 'row_no' ORDER BY row_no),'[]'::jsonb)) AS batch_id
FROM event_import_stage s \gset
SELECT * FROM event_import_batches WHERE batch_id=:batch_id;
SELECT row_no,error_code,error_message FROM event_import_errors WHERE batch_id=:batch_id ORDER BY row_no;
COMMIT;
