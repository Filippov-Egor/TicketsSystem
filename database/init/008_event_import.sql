-- Batch import of event drafts. PostgreSQL 16+ (pg_input_is_valid).
BEGIN;
CREATE TABLE IF NOT EXISTS event_import_batches (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_name text NOT NULL CHECK (btrim(source_name) <> ''),
    imported_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    imported_by text NOT NULL DEFAULT current_user,
    total_rows integer NOT NULL CHECK (total_rows >= 0),
    accepted_rows integer NOT NULL DEFAULT 0 CHECK (accepted_rows >= 0),
    rejected_rows integer NOT NULL DEFAULT 0 CHECK (rejected_rows >= 0),
    CHECK (accepted_rows + rejected_rows <= total_rows)
);
CREATE TABLE IF NOT EXISTS event_import_errors (
    batch_id bigint NOT NULL REFERENCES event_import_batches(batch_id) ON DELETE CASCADE,
    row_no integer NOT NULL CHECK (row_no > 0),
    error_code text NOT NULL,
    error_message text NOT NULL,
    raw_data jsonb NOT NULL,
    PRIMARY KEY (batch_id, row_no)
);

CREATE OR REPLACE FUNCTION import_event_batch(p_source text, p_rows jsonb)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    bid bigint;
    r record;
    org_id integer;
    loc_id integer;
    event_title text;
    event_desc text;
    start_text text;
    end_text text;
    start_at timestamptz;
    end_at timestamptz;
    age text;
    code text;
    reason text;
    accepted integer := 0;
    rejected integer := 0;
BEGIN
    IF p_source IS NULL OR btrim(p_source) = '' THEN
        RAISE EXCEPTION 'Source name is required';
    END IF;
    IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN
        RAISE EXCEPTION 'Expected a JSON array of input rows';
    END IF;
    -- Serialize imports and ordinary writes to events while checking duplicates.
    LOCK TABLE events IN SHARE ROW EXCLUSIVE MODE;
    INSERT INTO event_import_batches(source_name,total_rows)
    VALUES (p_source,jsonb_array_length(p_rows)) RETURNING batch_id INTO bid;

    FOR r IN SELECT value AS raw, ordinality AS n
             FROM jsonb_array_elements(p_rows) WITH ORDINALITY
    LOOP
        code := NULL; reason := NULL;
        org_id := NULL; loc_id := NULL; start_at := NULL; end_at := NULL;
        event_title := NULLIF(btrim(r.raw->>'title'), '');
        event_desc := NULLIF(btrim(r.raw->>'description'), '');
        start_text := NULLIF(btrim(r.raw->>'start_datetime'), '');
        end_text := NULLIF(btrim(r.raw->>'end_datetime'), '');
        age := NULLIF(btrim(r.raw->>'age_rating'), '');

        IF jsonb_typeof(r.raw) <> 'object' THEN
            code := 'ROW_FORMAT'; reason := 'Expected an object';
        ELSIF event_title IS NULL OR char_length(event_title) > 250 THEN
            code := 'TITLE'; reason := 'Title must contain 1 to 250 characters';
        ELSIF COALESCE(btrim(r.raw->>'organizer_id'), '') !~ '^[0-9]+$'
              OR NOT COALESCE(pg_input_is_valid(btrim(r.raw->>'organizer_id'), 'integer'),false) THEN
            code := 'ORGANIZER_ID'; reason := 'Organizer ID must be an integer';
        ELSIF COALESCE(btrim(r.raw->>'venue_id'), '') !~ '^[0-9]+$'
              OR NOT COALESCE(pg_input_is_valid(btrim(r.raw->>'venue_id'), 'integer'),false) THEN
            code := 'VENUE_ID'; reason := 'Venue ID must be an integer';
        -- Require explicit ISO date/time and time zone; do not accept ambiguous or infinite dates.
        ELSIF start_text IS NULL OR start_text !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$'
              OR NOT COALESCE(pg_input_is_valid(start_text, 'timestamp with time zone'),false) THEN
            code := 'START_DATETIME'; reason := 'Invalid or missing ISO start date/time with timezone';
        ELSIF end_text IS NOT NULL AND (end_text !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$'
              OR NOT pg_input_is_valid(end_text, 'timestamp with time zone')) THEN
            code := 'END_DATETIME'; reason := 'Invalid ISO end date/time with timezone';
        ELSIF age IS NOT NULL AND age NOT IN ('0+','6+','12+','16+','18+') THEN
            code := 'AGE_RATING'; reason := 'Age rating must be 0+, 6+, 12+, 16+, 18+ or empty';
        ELSE
            org_id := btrim(r.raw->>'organizer_id')::integer;
            loc_id := btrim(r.raw->>'venue_id')::integer;
            start_at := start_text::timestamptz;
            end_at := end_text::timestamptz;
            IF org_id <= 0 OR NOT EXISTS (SELECT 1 FROM organizers WHERE organizer_id=org_id) THEN
                code := 'ORGANIZER_NOT_FOUND'; reason := 'Organizer does not exist';
            ELSIF loc_id <= 0 OR NOT EXISTS (SELECT 1 FROM venues WHERE venue_id=loc_id) THEN
                code := 'VENUE_NOT_FOUND'; reason := 'Venue does not exist';
            ELSIF end_at IS NOT NULL AND end_at <= start_at THEN
                code := 'DATE_ORDER'; reason := 'End must be later than start';
            ELSIF EXISTS (SELECT 1 FROM events e WHERE e.organizer_id=org_id AND e.venue_id=loc_id
                           AND lower(btrim(e.title))=lower(event_title) AND e.start_datetime=start_at) THEN
                code := 'DUPLICATE'; reason := 'Event with the same organizer, venue, title and start already exists';
            ELSE
                BEGIN
                    INSERT INTO events(organizer_id,venue_id,title,description,start_datetime,end_datetime,status,age_rating)
                    VALUES(org_id,loc_id,event_title,event_desc,start_at,end_at,'draft',age);
                EXCEPTION WHEN foreign_key_violation THEN
                    code := 'FOREIGN_KEY'; reason := SQLERRM;
                END;
            END IF;
        END IF;
        IF code IS NULL THEN
            accepted := accepted + 1;
        ELSE
            INSERT INTO event_import_errors(batch_id,row_no,error_code,error_message,raw_data)
            VALUES(bid,r.n::integer,code,reason,r.raw);
            rejected := rejected + 1;
        END IF;
    END LOOP;
    UPDATE event_import_batches SET accepted_rows=accepted,rejected_rows=rejected WHERE batch_id=bid;
    RETURN bid;
END $$;
COMMIT;
