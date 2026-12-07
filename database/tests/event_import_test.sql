\set ON_ERROR_STOP on
\encoding UTF8
BEGIN;
\ir ../import/load_stage.sql
-- Use a unique prefix to keep this test repeatable even after a real demo import.
UPDATE event_import_stage SET title='test-'||txid_current()||' '||title WHERE title IS NOT NULL AND btrim(title)<>'';
DO $$
DECLARE payload jsonb; bid bigint; bid2 bigint; b event_import_batches%ROWTYPE;
        expected text[] := ARRAY['DUPLICATE','TITLE','ORGANIZER_ID','VENUE_NOT_FOUND','START_DATETIME','DATE_ORDER','AGE_RATING','START_DATETIME','END_DATETIME'];
        actual text[]; before_count bigint; after_count bigint; prefix text := 'test-'||txid_current()||' ';
BEGIN
    IF (SELECT count(*) FROM event_import_stage) <> 12 THEN RAISE EXCEPTION 'Unexpected CSV fixture row count'; END IF;
    IF NOT EXISTS (SELECT 1 FROM organizers WHERE organizer_id=1) OR NOT EXISTS (SELECT 1 FROM organizers WHERE organizer_id=2)
       OR NOT EXISTS (SELECT 1 FROM venues WHERE venue_id=1) OR NOT EXISTS (SELECT 1 FROM venues WHERE venue_id=2) THEN
        RAISE EXCEPTION 'Test requires the standard seed (organizers and venues 1,2)';
    END IF;
    SELECT count(*) INTO before_count FROM events;
    SELECT jsonb_agg(to_jsonb(s)-'row_no' ORDER BY row_no) INTO payload FROM event_import_stage s;
    bid := import_event_batch('test CSV',payload);
    SELECT * INTO STRICT b FROM event_import_batches WHERE batch_id=bid;
    IF (b.total_rows,b.accepted_rows,b.rejected_rows) IS DISTINCT FROM (12,3,9) THEN RAISE EXCEPTION 'Wrong batch totals: %',b; END IF;
    SELECT array_agg(error_code ORDER BY row_no) INTO actual FROM event_import_errors WHERE batch_id=bid;
    IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Wrong error codes: %',actual; END IF;
    IF (SELECT count(*) FROM event_import_errors WHERE batch_id=bid AND raw_data ? 'title') <> 9 THEN RAISE EXCEPTION 'Raw rejected rows missing'; END IF;
    SELECT count(*) INTO after_count FROM events;
    IF after_count <> before_count+3 OR (SELECT count(*) FROM events WHERE left(title,length(prefix))=prefix AND status='draft')<>3 THEN
        RAISE EXCEPTION 'Wrong number or status of imported events'; END IF;
    IF NOT EXISTS (SELECT 1 FROM events WHERE title=prefix||'Import demo: theatre premiere' AND description='Performance, discussion')
       OR NOT EXISTS (SELECT 1 FROM events WHERE title=prefix||'Import demo: exhibition' AND end_datetime IS NULL) THEN
        RAISE EXCEPTION 'CSV quoting or optional values not preserved'; END IF;
    IF (SELECT count(*) FROM audit_log a JOIN events e ON a.record_id=e.event_id::text
        WHERE a.table_name='events' AND a.operation='INSERT' AND left(e.title,length(prefix))=prefix) <> 3 THEN
        RAISE EXCEPTION 'Imported events missing audit records'; END IF;
    RAISE NOTICE 'PASS: CSV, 3 accepted, 9 rejected, validation, audit';
    bid2 := import_event_batch('test CSV repeated',payload);
    SELECT * INTO STRICT b FROM event_import_batches WHERE batch_id=bid2;
    IF (b.total_rows,b.accepted_rows,b.rejected_rows) IS DISTINCT FROM (12,0,12)
       OR (SELECT count(*) FROM events) <> after_count
       OR (SELECT count(*) FROM event_import_errors WHERE batch_id=bid2 AND error_code='DUPLICATE') <> 4 THEN
        RAISE EXCEPTION 'Repeated import must not add events'; END IF;
    RAISE NOTICE 'PASS: repeated import, no duplicate events';
END $$;
ROLLBACK;
\echo EVENT IMPORT TEST PASSED
